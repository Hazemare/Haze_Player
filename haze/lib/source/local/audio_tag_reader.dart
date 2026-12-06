import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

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

/// 读音频标签。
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

  /// 读取上限。ID3v2 标签常常内嵌封面，几十万字节起步，8 MB 已经能兜住绝大多数。
  static const int _maxHeadBytes = 8 * 1024 * 1024;

  /// 按 ID3v2 头声明的标签长度决定这次要读多少。
  ///
  /// **只读固定的 256 KB 会把标签从中间切断**：解析器报
  /// `MetadataParserException: Expected more data in file`，
  /// 于是 230 个文件里有 135 个"读不到标签"——它们并不是没有标签，
  /// 只是标签比 256 KB 长（实测一个文件的 ID3v2 头就宣告了 341 KB）。
  static Future<int> _headSize(String treeUri, String documentId) async {
    try {
      final Uint8List probe = await StorageChannel.readHead(
        treeUri: treeUri,
        documentId: documentId,
        maxBytes: 16,
      );
      if (probe.length < 10 || probe[0] != 0x49 || probe[1] != 0x44 || probe[2] != 0x33) {
        return _probeBytes;
      }
      // ID3v2 的长度字段是"同步安全整数"：每字节只用低 7 位。
      final int tagSize = ((probe[6] & 0x7f) << 21) |
          ((probe[7] & 0x7f) << 14) |
          ((probe[8] & 0x7f) << 7) |
          (probe[9] & 0x7f);
      final int want = tagSize + _probeBytes;
      return want > _maxHeadBytes ? _maxHeadBytes : want;
    } catch (_) {
      return _probeBytes;
    }
  }

  static Future<AudioTags?> read({
    required String treeUri,
    required String documentId,
  }) async {
    File? temp;
    try {
      final int headBytes = await _headSize(treeUri, documentId);
      final Uint8List bytes = await StorageChannel.readHead(
        treeUri: treeUri,
        documentId: documentId,
        maxBytes: headBytes,
      );
      if (bytes.isEmpty) return null;

      final Directory dir = await getTemporaryDirectory();
      temp = File('${dir.path}/haze_tag_${DateTime.now().microsecondsSinceEpoch}.bin');
      await temp.writeAsBytes(bytes, flush: true);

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
    } catch (e) {
      debugPrint('[tags] 读取失败 $documentId → $e');
      return null;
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

  static String? _clean(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
