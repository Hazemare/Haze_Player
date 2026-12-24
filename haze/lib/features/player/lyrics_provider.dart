import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/media_entry.dart';
import '../../data/prefs/settings.dart';
import '../../domain/enums.dart';
import '../../platform/storage_channel.dart';
import '../../player/lyrics.dart';
import '../../player/online_lyrics.dart';
import '../../player/playback_controller.dart';
import '../../player/player_engine.dart';
import '../../source/local/audio_tag_reader.dart';

/// 歌词加载结果：文档 + 给用户看的状态说明（在线无结果/网络失败等）。
class LyricsLoadResult {
  const LyricsLoadResult({this.document, this.message});
  final LyricsDocument? document;
  final String? message;
}

final onlineLyricsServiceProvider = Provider<OnlineLyricsService>((Ref ref) {
  final String url = ref.watch(
    settingsProvider.select((AppSettings s) => s.lyricsSourceUrl),
  );
  return OnlineLyricsService(baseUri: Uri.tryParse(url));
});

/// 手动重搜/选候选/清除后递增，触发歌词重新加载。
class LyricsRefreshController extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final lyricsRefreshProvider = NotifierProvider<LyricsRefreshController, int>(
  LyricsRefreshController.new,
);

/// 当前条目的歌词。只在歌词舞台打开时被 watch，因此在线请求
/// 是按需的，不会后台批量扫库。
///
/// 顺序：手动选择的在线歌词 > 本地 .lrc > 内嵌 > mpv metadata >
/// 在线缓存 > LRCLIB 自动匹配（设置可关）。
final lyricsProvider = FutureProvider.autoDispose
    .family<LyricsLoadResult, MediaEntry>((Ref ref, MediaEntry entry) {
      ref.watch(lyricsRefreshProvider);
      final bool auto = ref.watch(
        settingsProvider.select((AppSettings s) => s.autoLyricsEnabled),
      );
      return loadLyrics(
        entry,
        ref.watch(engineProvider),
        service: ref.watch(onlineLyricsServiceProvider),
        autoOnline: auto,
      );
    });

LyricsQuery lyricsQueryFor(MediaEntry entry) => cleanLyricsQuery(
  title: entry.title,
  artist: entry.artistName,
  album: entry.album,
  duration: entry.duration,
);

/// 歌词文件读取上限。LRC 一般几十 KB，1 MB 绰绰有余，
/// 也防止误把大文件当歌词读爆内存。
const int _maxLyricsBytes = 1024 * 1024;

Future<LyricsLoadResult> loadLyrics(
  MediaEntry entry,
  PlayerEngine engine, {
  OnlineLyricsService? service,
  bool autoOnline = true,
}) async {
  final OnlineLyricsService online = service ?? OnlineLyricsService();
  CachedOnlineLyrics? cached;
  try {
    cached = await online.cache.read(entry.id);
  } catch (_) {}
  // 手动选过的在线歌词优先（用户明确纠正过匹配）。
  if (cached?.manual == true && cached?.candidate != null) {
    final LyricsDocument? doc = documentFromCandidate(cached!.candidate!);
    if (doc != null) return LyricsLoadResult(document: doc);
  }

  // 1. 同目录同名 .lrc
  try {
    final LyricsDocument? sibling = await _siblingLrc(entry);
    if (sibling != null) return LyricsLoadResult(document: sibling);
  } catch (e) {
    debugPrint('[lyrics] 同目录 .lrc 查找失败：$e');
  }

  // 2. 内嵌标签
  try {
    final String? embedded = await _embeddedTagLyrics(entry);
    if (embedded != null) {
      final LyricsDocument? doc = parseLyricsText(
        embedded,
        source: LyricsSource.embeddedTag,
      );
      if (doc != null) return LyricsLoadResult(document: doc);
    }
  } catch (e) {
    debugPrint('[lyrics] 内嵌标签歌词读取失败：$e');
  }

  // 3. mpv metadata（等解复用器就绪，短暂重试；切歌立即放弃）
  if (engine.openedEntryId == entry.id) {
    for (int i = 0; i < 6; i++) {
      if (engine.openedEntryId != entry.id) break;
      final String? text = await engine.metadataLyricsText();
      if (text != null) {
        final LyricsDocument? doc = parseLyricsText(
          text,
          source: LyricsSource.mpvMetadata,
        );
        if (doc != null) return LyricsLoadResult(document: doc);
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  // 4. 在线缓存（自动匹配过的直接用，不重复请求）
  if (cached?.candidate != null) {
    final LyricsDocument? doc = documentFromCandidate(cached!.candidate!);
    if (doc != null) return LyricsLoadResult(document: doc);
  }
  if (cached?.suppressed == true) {
    return const LyricsLoadResult(message: '在线歌词已清除，可手动重新搜索。');
  }
  if (!autoOnline) {
    return const LyricsLoadResult(message: '本地没有歌词，在线自动匹配已关闭，可手动搜索。');
  }
  if (cached?.negativeFresh == true) {
    return const LyricsLoadResult(message: '在线也没有匹配到歌词，可手动重新搜索。');
  }

  // 5. LRCLIB 自动匹配
  final LyricsQuery query = lyricsQueryFor(entry);
  if (!query.isUsable) {
    return const LyricsLoadResult(message: '歌名为空，无法在线匹配歌词。');
  }
  try {
    final OnlineLyricsCandidate? matched = await online.match(query);
    if (matched == null) {
      await online.cache.saveNegative(entry.id);
      return const LyricsLoadResult(message: '在线也没有匹配到歌词，可手动重新搜索。');
    }
    await online.cache.saveCandidate(entry.id, matched, manual: false);
    return LyricsLoadResult(document: documentFromCandidate(matched));
  } catch (e) {
    debugPrint('[lyrics] 在线匹配失败：$e');
    return const LyricsLoadResult(message: '在线匹配失败（网络或服务异常），本地歌词仍可放同目录 .lrc。');
  }
}

Future<LyricsDocument?> _siblingLrc(MediaEntry entry) async {
  switch (entry.sourceKind) {
    case SourceKind.localFolder:
      return _siblingLrcSaf(entry);
    case SourceKind.device:
      return _siblingLrcDevice(entry);
    case SourceKind.webdav:
    case SourceKind.dlna:
    case SourceKind.httpDir:
    case SourceKind.smb:
      // 远程源播放本身未接入，歌词自然无从找起。
      return null;
  }
}

/// SAF：在条目所在目录里找同名 .lrc。
///
/// 父目录 documentId 的推导：外部存储提供方的 docId 形如
/// `primary:Music/Album/song.flac`，剥掉最后一段就是父目录；
/// 其它提供方 docId 可能不透明（无 `/`），那就退回树根目录找
/// （歌词和歌曲都在根目录时仍能命中）。两个候选都试，
/// 列目录失败（权限/提供方不支持）就跳过，不抛。
Future<LyricsDocument?> _siblingLrcSaf(MediaEntry entry) async {
  final String docId = entry.item.docId ?? '';
  if (docId.isEmpty || entry.treeUri.isEmpty) return null;
  final String mediaName = entry.item.path.split('/').last;
  if (mediaName.isEmpty) return null;

  final List<String> parents = <String>[
    if (safParentDocumentId(docId) case final String parent) parent,
    if (safTreeRootDocumentId(entry.treeUri) case final String root) root,
  ];
  for (final String parent in parents.toSet()) {
    try {
      final List<SafEntry> children = await StorageChannel.listChildren(
        treeUri: entry.treeUri,
        documentId: parent,
      );
      final Map<String, SafEntry> byName = <String, SafEntry>{
        for (final SafEntry c in children)
          if (!c.isDir) c.name: c,
      };
      final String? picked = pickSiblingLyricName(mediaName, byName.keys);
      if (picked == null) continue;
      final Uint8List bytes = await StorageChannel.readHead(
        treeUri: entry.treeUri,
        documentId: byName[picked]!.documentId,
        maxBytes: _maxLyricsBytes,
      );
      if (bytes.isEmpty) continue;
      final LyricsDocument? doc = parseLyricsText(
        decodeLyricsBytes(bytes),
        source: LyricsSource.localFile,
      );
      if (doc != null) return doc;
    } catch (e) {
      debugPrint('[lyrics] SAF 目录 $parent 查找 .lrc 失败：$e');
    }
  }
  return null;
}

/// MediaStore 条目：按真实路径（`_data`）找同目录 .lrc。
///
/// 分区存储下直接 File 读同目录文件不一定有权限（没给存储权限时
/// 会被拒），所以全部 try/catch：读不到就当没有，继续走内嵌歌词。
/// 外部打开条目的 path 只有文件名、不是绝对路径，直接跳过。
Future<LyricsDocument?> _siblingLrcDevice(MediaEntry entry) async {
  final String path = entry.item.path;
  if (!path.startsWith('/')) return null;
  final int slash = path.lastIndexOf('/');
  final String dir = path.substring(0, slash);
  final String mediaName = path.substring(slash + 1);

  // 先试同名精确路径（最常见，一次 exists 就够）。
  final File exact = File('$dir/${lyricFileNameFor(mediaName)}');
  try {
    if (await exact.exists()) {
      final LyricsDocument? doc = await _readLrcFile(exact);
      if (doc != null) return doc;
    }
  } catch (_) {
    // 没权限读同目录，走内嵌歌词。
    return null;
  }
  // 再扫目录找 `song.zh.lrc` 这类变体。
  try {
    final List<FileSystemEntity> entities = await Directory(dir)
        .list(followLinks: false)
        .toList();
    final Map<String, File> byName = <String, File>{
      for (final FileSystemEntity e in entities)
        if (e is File) e.path.split('/').last: e,
    };
    final String? picked = pickSiblingLyricName(mediaName, byName.keys);
    if (picked != null) return await _readLrcFile(byName[picked]!);
  } catch (_) {
    // 列目录被拒同上。
  }
  return null;
}

Future<LyricsDocument?> _readLrcFile(File file) async {
  final int length = await file.length();
  if (length <= 0 || length > _maxLyricsBytes) return null;
  final Uint8List bytes = await file.readAsBytes();
  return parseLyricsText(
    decodeLyricsBytes(bytes),
    source: LyricsSource.localFile,
  );
}

Future<String?> _embeddedTagLyrics(MediaEntry entry) async {
  final String docId = entry.item.docId ?? '';
  switch (entry.sourceKind) {
    case SourceKind.localFolder:
      if (docId.isEmpty || entry.treeUri.isEmpty) return null;
      return AudioTagReader.readLyrics(
        treeUri: entry.treeUri,
        documentId: docId,
      );
    case SourceKind.device:
      if (docId.isEmpty) return null;
      return AudioTagReader.readLyricsFromUri(docId);
    case SourceKind.webdav:
    case SourceKind.dlna:
    case SourceKind.httpDir:
    case SourceKind.smb:
      return null;
  }
}

/// SAF documentId 的父目录：`primary:Music/song.flac` →
/// `primary:Music`；`primary:song.flac`（根目录文件）→
/// `primary:`（树根）。不含 `/` 且不含 `:` 的不透明 id 返回 null。
String? safParentDocumentId(String documentId) {
  final int slash = documentId.lastIndexOf('/');
  if (slash > 0) return documentId.substring(0, slash);
  if (slash == 0) return null;
  final int colon = documentId.indexOf(':');
  if (colon > 0) return documentId.substring(0, colon + 1);
  return null;
}

/// 从 SAF tree URI 里解析树根 documentId：
/// `content://…/tree/primary%3AMusic` → `primary:Music`。
/// 解析不出返回 null。
String? safTreeRootDocumentId(String treeUri) {
  try {
    final List<String> segments = Uri.parse(treeUri).pathSegments;
    final int treeIndex = segments.indexOf('tree');
    if (treeIndex < 0 || treeIndex + 1 >= segments.length) return null;
    final String root = segments[treeIndex + 1];
    return root.isEmpty ? null : root;
  } catch (_) {
    return null;
  }
}
