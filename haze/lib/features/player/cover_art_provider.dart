import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/media_entry.dart';
import '../../domain/enums.dart';
import '../../source/local/audio_tag_reader.dart';

/// 当前条目的专辑封面字节；没有封面时为 null（UI 走种子渐变占位）。
///
/// 此前播放页封面区只有占位：`posterPath` 列存在但从未写入，
/// 标签读取也不取图（`readMetadata` 默认不读内嵌图片）。
/// 这里把缺口补上，来源按序：
/// 1. [MediaEntry.posterPath] 已有封面文件（将来封面提取落盘后直接命中）；
/// 2. 内嵌封面：SAF 条目读文件头、MediaStore / 外部打开条目按 content URI
///    读文件头，共用 [AudioTagReader] 的解析（纯 Dart，不新增原生通道）；
/// 3. 远程源暂无可读句柄，返回 null 走占位（远程播放本身也未接入）。
///
/// 切歌即换条目，provider 按条目重新求值，封面随之更新；
/// 结果进 [CoverArtCache]，切回来 / 重进播放页不重复读文件头。
final coverArtProvider = FutureProvider.autoDispose.family<Uint8List?, MediaEntry>((
  Ref ref,
  MediaEntry entry,
) {
  final CoverArtLoader loader = ref.watch(coverArtLoaderProvider);
  return ref.watch(coverArtCacheProvider).fetch(entry, loader);
});

/// 封面加载函数。抽成 provider 是为了单测能注入假实现，
/// 不必真的去读 SAF / content URI。
typedef CoverArtLoader = Future<Uint8List?> Function(MediaEntry entry);

final coverArtLoaderProvider = Provider<CoverArtLoader>((Ref ref) => loadCoverArt);

final coverArtCacheProvider = Provider<CoverArtCache>((Ref ref) => CoverArtCache());

/// 按来源读封面。任何失败都返回 null——封面是装饰，
/// 读不到就占位，绝不打扰播放。
Future<Uint8List?> loadCoverArt(MediaEntry entry) async {
  if (entry.kind != MediaKind.audio) return null;

  final String? posterPath = entry.posterPath;
  if (posterPath != null && posterPath.isNotEmpty) {
    try {
      final File file = File(posterPath);
      if (await file.exists()) {
        final Uint8List bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) return bytes;
      }
    } catch (_) {
      // 已有封面文件失效就继续试内嵌封面。
    }
  }

  final String docId = entry.item.docId ?? '';
  switch (entry.sourceKind) {
    case SourceKind.localFolder:
      if (docId.isEmpty || entry.treeUri.isEmpty) return null;
      return AudioTagReader.readCover(treeUri: entry.treeUri, documentId: docId);
    case SourceKind.device:
      // 「发现」的 MediaStore 条目与外部打开条目，docId 都是 content URI。
      if (docId.isEmpty) return null;
      return AudioTagReader.readCoverFromUri(docId);
    case SourceKind.webdav:
    case SourceKind.dlna:
    case SourceKind.httpDir:
    case SourceKind.smb:
      return null;
  }
}

/// 封面内存缓存：按「条目 id + 指纹 + posterPath」键，
/// 文件被替换（指纹变化）会自动失效。存 Future 以便并发去重；
/// 无封面也缓存（负缓存），避免每次进播放页都重读几 MB 文件头。
class CoverArtCache {
  CoverArtCache({this.capacity = 16});

  /// 最多保留几条。封面字节动辄几 MB，条数封顶防内存膨胀；
  /// 超过 [_maxCachedBytes] 的大图只显示不缓存。
  final int capacity;
  static const int _maxCachedBytes = 6 * 1024 * 1024;

  final LinkedHashMap<String, Future<Uint8List?>> _entries =
      LinkedHashMap<String, Future<Uint8List?>>();

  Future<Uint8List?> fetch(MediaEntry entry, CoverArtLoader loader) {
    final String key = '${entry.id}|${entry.item.fingerprint}|${entry.posterPath ?? ''}';
    final Future<Uint8List?>? hit = _entries.remove(key);
    if (hit != null) {
      // 命中刷新顺序（LRU）：刚听过的歌切回来仍在缓存里。
      _entries[key] = hit;
      return hit;
    }
    final Future<Uint8List?> future = loader(entry).then(
      (Uint8List? bytes) {
        if (bytes != null && bytes.length > _maxCachedBytes) {
          _entries.remove(key);
        }
        return bytes;
      },
      onError: (Object _) {
        // 加载器本应自己兜底；真抛了就别把失败钉死在缓存里。
        _entries.remove(key);
        return null;
      },
    );
    _entries[key] = future;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
    return future;
  }
}
