import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';

import '../../platform/storage_channel.dart';

/// 从音频文件里读出来的标签。
///
/// 只保留 UI 真正会用的字段：专辑视图靠 album/artist/year，
/// 曲目排序靠 disc/track，时长用来在列表里显示而不是等播放后才知道。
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

/// 通过 SAF 打开文档拿到 fd，再用 `/proc/self/fd/N` 交给纯 Dart 的标签解析器。
///
/// 这样不需要额外的存储权限，也不用把文件复制到缓存——
/// `readMetadata` 自己是流式 seek 读的，几百 KB 的头部而已。
abstract final class AudioTagReader {
  static Future<AudioTags?> read({
    required String treeUri,
    required String documentId,
  }) async {
    OpenedDocument? doc;
    try {
      doc = await StorageChannel.openDocument(treeUri: treeUri, documentId: documentId);
      final AudioMetadata meta = readMetadata(File('/proc/self/fd/${doc.fd}'));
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
      // 标签解析失败不该影响入库：文件照收，只是没有专辑/艺术家信息。
      // 但要留下可诊断的痕迹，否则"全部失败"会变成一个没有线索的黑盒。
      debugPrint('[tags] 读取失败 $documentId → $e');
      return null;
    } finally {
      if (doc != null) {
        await StorageChannel.releaseFd(doc.fd);
      }
    }
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
