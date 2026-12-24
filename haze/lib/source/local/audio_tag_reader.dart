import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../platform/media_store_channel.dart';
import '../../platform/storage_channel.dart';

/// 从音频文件里读出来的标签。
///
/// 只保留 UI 真正会用的字段：专辑视图靠 album/artist/year，
/// 曲目排序靠 track，时长用来在列表里显示而不是等播放后才知道。
class AudioTags {
  const AudioTags({
    this.title,
    this.artist,
    this.album,
    this.genre,
    this.year,
    this.trackNo,
    this.durationMs,
  });

  final String? title;
  final String? artist;
  final String? album;
  final String? genre;
  final int? year;
  final int? trackNo;
  final int? durationMs;
}

/// 按上限读文件头的函数：SAF 走 [StorageChannel.readHead]，
/// MediaStore / 外部打开的 content URI 走 [MediaStoreChannel.readRangeUri]。
typedef _HeadReader = Future<Uint8List> Function(int maxBytes);

/// 读音频标签与内嵌封面。
///
/// **实现演进（重要）**：最初是把 SAF 的 fd 拼成 `/proc/self/fd/N` 交给 `readMetadata`，
/// 真机测试直接失败：
/// ```
/// PathAccessException: Cannot open file '/proc/self/fd/312' (errno = 13)
/// ```
/// 原因是那个路径是符号链接，内核解析时按**真实路径**重新打开，正好撞上分区存储的拒绝。
///
/// 现在的做法：原生侧把文件头读成字节返回，落到应用缓存的临时文件里再解析。
/// ID3v2 / FLAC metadata / MP4 atoms 都在文件开头；
/// 临时文件用完即删，不占用户空间。
abstract final class AudioTagReader {
  /// 没读到 ID3v2 头时的默认长度。足够覆盖 FLAC picture 前的一般情况。
  static const int _probeBytes = 262144;

  /// 读封面时没读到 ID3v2 头的默认长度。
  ///
  /// 比读标签时大：FLAC / OGG 的 picture 块排在注释块之后，
  /// 256 KB 容易把封面从中间切断；1 MB 能兜住绝大多数，
  /// 代价是切歌时多传一段字节（有缓存，只读一次）。
  static const int _coverProbeBytes = 1024 * 1024;

  /// 读取上限。ID3v2 标签常常内嵌封面，几十万字节起步，8 MB 已经能兜住绝大多数。
  static const int _maxHeadBytes = 8 * 1024 * 1024;

  /// 按 ID3v2 头声明的标签长度决定这次要读多少。
  ///
  /// **只读固定的 256 KB 会把标签从中间切断**：解析器报
  /// `MetadataParserException: Expected more data in file`，
  /// 于是 230 个文件里有 135 个"读不到标签"——它们并不是没有标签，
  /// 只是标签比 256 KB 长（实测一个文件的 ID3v2 头就宣告了 341 KB）。
  static Future<int> _headSize(_HeadReader readHead, {int fallbackBytes = _probeBytes}) async {
    try {
      final Uint8List probe = await readHead(16);
      if (probe.length < 10 || probe[0] != 0x49 || probe[1] != 0x44 || probe[2] != 0x33) {
        return fallbackBytes;
      }
      // ID3v2 的长度字段是"同步安全整数"：每字节只用低 7 位。
      final int tagSize =
          ((probe[6] & 0x7f) << 21) |
          ((probe[7] & 0x7f) << 14) |
          ((probe[8] & 0x7f) << 7) |
          (probe[9] & 0x7f);
      final int want = tagSize + _probeBytes;
      return want > _maxHeadBytes ? _maxHeadBytes : want;
    } catch (_) {
      return fallbackBytes;
    }
  }

  /// 把文件头落成临时文件交给解析器；读不到字节时返回 null。
  /// 调用方用完必须删（见 [_withHeadFile]）。
  static Future<File?> _headFile(_HeadReader readHead, {int fallbackBytes = _probeBytes}) async {
    final int headBytes = await _headSize(readHead, fallbackBytes: fallbackBytes);
    final Uint8List bytes = await readHead(headBytes);
    if (bytes.isEmpty) return null;
    final Directory dir = await getTemporaryDirectory();
    final File temp = File('${dir.path}/haze_tag_${DateTime.now().microsecondsSinceEpoch}.bin');
    // 不 flush：临时文件马上自用自删，fsync 只会拖慢进播放页。
    await temp.writeAsBytes(bytes);
    return temp;
  }

  static Future<T?> _withHeadFile<T>(
    _HeadReader readHead, {
    int fallbackBytes = _probeBytes,
    required T? Function(File file) parse,
    bool inIsolate = false,
  }) async {
    File? temp;
    try {
      temp = await _headFile(readHead, fallbackBytes: fallbackBytes);
      if (temp == null) return null;
      if (!inIsolate) return parse(temp);
      // 封面/歌词解析移出主 isolate：文件头可达数 MB，同步解析
      // 压在进播放页首帧上就是一下顿。只传路径字符串进 isolate。
      final String path = temp.path;
      return await Isolate.run<T?>(() => parse(File(path)));
    } finally {
      if (temp != null) {
        try {
          await temp.delete();
        } catch (_) {
          // 删不掉只是留下一个几百 KB 的临时文件，系统会自己清。
        }
      }
    }
  }

  static Future<AudioTags?> read({required String treeUri, required String documentId}) async {
    try {
      return await _withHeadFile<AudioTags>(
        (int maxBytes) =>
            StorageChannel.readHead(treeUri: treeUri, documentId: documentId, maxBytes: maxBytes),
        parse: (File temp) {
          // 不取图：扫描/补标签是批量任务，内嵌封面动辄几 MB，
          // 批量读图只会拖慢扫描；封面在播放时按需单独读（readCover）。
          final AudioMetadata meta = readMetadata(temp);
          return AudioTags(
            title: _clean(meta.title),
            artist: _clean(meta.artist),
            album: _clean(meta.album),
            genre: meta.genres.isEmpty ? null : meta.genres.first,
            year: meta.year?.year,
            trackNo: meta.trackNumber,
            durationMs: meta.duration?.inMilliseconds,
          );
        },
      );
    } catch (e) {
      debugPrint('[tags] 读取失败 $documentId → $e');
      return null;
    }
  }

  /// 读 SAF 条目的内嵌封面字节；没有封面或读不到时返回 null（UI 走占位）。
  static Future<Uint8List?> readCover({required String treeUri, required String documentId}) {
    return _readCover(
      (int maxBytes) =>
          StorageChannel.readHead(treeUri: treeUri, documentId: documentId, maxBytes: maxBytes),
      debugId: documentId,
    );
  }

  /// 读 content URI 条目（MediaStore「发现」/ 外部打开）的内嵌封面字节。
  static Future<Uint8List?> readCoverFromUri(String uri) {
    return _readCover(
      (int maxBytes) => MediaStoreChannel.readRangeUri(uri: uri, offset: 0, length: maxBytes),
      debugId: uri,
    );
  }

  static Future<Uint8List?> _readCover(_HeadReader readHead, {required String debugId}) async {
    try {
      return await _withHeadFile<Uint8List>(
        readHead,
        fallbackBytes: _coverProbeBytes,
        inIsolate: true,
        parse: (File temp) => pickCoverBytes(readMetadata(temp, getImage: true).pictures),
      );
    } catch (e) {
      // 没封面、标签截断、格式不支持都走占位，不打扰播放。
      debugPrint('[cover] 读取失败 $debugId → $e');
      return null;
    }
  }

  /// 读 SAF 条目的内嵌歌词文本（ID3 USLT / FLAC LYRICS / MP4 ©lyr 等）；
  /// 没有歌词或读不到时返回 null。
  static Future<String?> readLyrics({
    required String treeUri,
    required String documentId,
  }) {
    return _readLyrics(
      (int maxBytes) =>
          StorageChannel.readHead(treeUri: treeUri, documentId: documentId, maxBytes: maxBytes),
      debugId: documentId,
    );
  }

  /// 读 content URI 条目（MediaStore「发现」/ 外部打开）的内嵌歌词文本。
  static Future<String?> readLyricsFromUri(String uri) {
    return _readLyrics(
      (int maxBytes) => MediaStoreChannel.readRangeUri(uri: uri, offset: 0, length: maxBytes),
      debugId: uri,
    );
  }

  static Future<String?> _readLyrics(
    _HeadReader readHead, {
    required String debugId,
  }) async {
    try {
      return await _withHeadFile<String>(
        readHead,
        fallbackBytes: _coverProbeBytes,
        inIsolate: true,
        parse: (File temp) => extractEmbeddedLyrics(readMetadata(temp)),
      );
    } catch (e) {
      debugPrint('[lyrics] 内嵌歌词读取失败 $debugId → $e');
      return null;
    }
  }

  /// 从解析好的标签里取歌词。audio_metadata_reader 的统一模型
  /// 只有 setLyrics 没有 getter，只能按容器子类型分别取字段：
  /// MP3 是 `lyric`（USLT）、MP4 是 `lyrics`（©lyr）、
  /// Vorbis/FLAC 与 APE 是 `lyric`；RIFF/WAV 无歌词字段。
  static String? extractEmbeddedLyrics(AudioMetadata meta) {
    final String? raw = switch (meta) {
      Mp3Metadata m => m.lyric,
      Mp4Metadata m => m.lyrics,
      VorbisMetadata m => m.lyric,
      ApeMetadata m => m.lyric,
      RiffMetadata() => null,
      _ => null,
    };
    final String? trimmed = raw?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// 从内嵌图片里挑封面：优先正面封面（coverFront），
  /// 否则第一张非空图。空字节与过大的图（>12 MB，解码也吃力）跳过。
  static Uint8List? pickCoverBytes(List<Picture> pictures) {
    const int maxCoverBytes = 12 * 1024 * 1024;
    Uint8List? fallback;
    for (final Picture picture in pictures) {
      final Uint8List bytes = picture.bytes;
      if (bytes.isEmpty || bytes.length > maxCoverBytes) continue;
      if (picture.pictureType == PictureType.coverFront) return bytes;
      fallback ??= bytes;
    }
    return fallback;
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
