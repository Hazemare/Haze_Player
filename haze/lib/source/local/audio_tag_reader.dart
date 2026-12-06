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
/// 现在的做法：原生侧把文件头（默认 256 KB）读成字节返回，落到应用缓存的临时文件里再解析。
/// ID3v2 / FLAC metadata / MP4 atoms 都在文件开头，这个长度足够；
/// 临时文件用完即删，不占用户空间。
abstract final class AudioTagReader {
  static Future<AudioTags?> read({
    required String treeUri,
    required String documentId,
  }) async {
    File? temp;
    try {
      final Uint8List bytes = await StorageChannel.readHead(
        treeUri: treeUri,
        documentId: documentId,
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
