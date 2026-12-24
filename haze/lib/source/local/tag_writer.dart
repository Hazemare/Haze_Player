import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/models/media_entry.dart';
import '../../domain/entry_edit.dart';
import '../../domain/enums.dart';
import '../../platform/media_store_channel.dart';
import '../../platform/storage_channel.dart';

/// 标签写回结果。写不回去时 [written] 为 false 且 [reason] 说明原因，
/// 界面必须如实提示「只改了库内」——绝不假装写了文件。
class TagWriteResult {
  const TagWriteResult.written()
      : written = true,
        reason = null;
  const TagWriteResult.skipped(this.reason) : written = false;

  final bool written;
  final String? reason;
}

/// 把编辑后的元数据写回音频文件标签。
///
/// 流程：整文件读进临时文件 → audio_metadata_reader 的 writer 改标签 →
/// 回读校验标题确实变了（无标签的 mp3 等 writer 会静默不写，必须验）→
/// 整体写回源文件。任何一步失败都返回 skipped，源文件保持原样
/// （写回是最后一步，且写回前已在临时文件上验证过）。
///
/// 边界：
/// - 只支持 [tagWriteSupported] 的容器；视频/OGG 等只改库内。
/// - 超过 [tagWriteMaxBytes] 不写回（整文件拷贝成本）。
/// - SAF 需要目录树可写授权；MediaStore 非本应用文件会弹系统授权，
///   用户拒绝则只改库内。
abstract final class TagWriter {
  static Future<TagWriteResult> writeBack(
    MediaEntry entry,
    MetadataDraft draft,
  ) async {
    final MetadataDraft d = draft.normalized();
    if (entry.kind != MediaKind.audio) {
      return const TagWriteResult.skipped('视频文件不写回标签');
    }
    if (!tagWriteSupported(entry.ext)) {
      return TagWriteResult.skipped(
        '.${entry.ext} 格式暂不支持写回文件标签',
      );
    }
    if (entry.sizeBytes > tagWriteMaxBytes) {
      return const TagWriteResult.skipped('文件过大，未写回文件标签');
    }
    final String? docId = entry.item.docId;
    if (docId == null || docId.isEmpty) {
      return const TagWriteResult.skipped('条目缺少文件句柄，未写回');
    }
    if (entry.sourceKind == SourceKind.localFolder &&
        !await StorageChannel.treeHasWriteAccess(entry.treeUri)) {
      return const TagWriteResult.skipped('该文件夹只有只读授权，未写回文件');
    }
    if (entry.sourceKind != SourceKind.localFolder &&
        entry.sourceKind != SourceKind.device) {
      return const TagWriteResult.skipped('该来源不支持写回文件标签');
    }

    File? temp;
    try {
      final Uint8List original = await _readWhole(entry, docId);
      if (original.isEmpty) {
        return const TagWriteResult.skipped('读不到源文件，未写回');
      }
      final Directory dir = await getTemporaryDirectory();
      temp = File(
        '${dir.path}/haze_tagwrite_${DateTime.now().microsecondsSinceEpoch}.${entry.ext}',
      );
      await temp.writeAsBytes(original, flush: true);

      updateMetadata(temp, (metadata) {
        metadata.setTitle(d.title);
        metadata.setArtist(d.artist.isEmpty ? null : d.artist);
        metadata.setAlbum(d.album.isEmpty ? null : d.album);
        // genre/year/track 的 setter 各容器不齐，逐个尽力；
        // 校验只认标题（核心字段），其余写不上不算整体失败。
        try {
          metadata.setGenres(
            d.genre.isEmpty ? <String>[] : <String>[d.genre],
          );
        } catch (_) {}
        try {
          metadata.setYear(d.year == null ? null : DateTime(d.year!));
        } catch (_) {}
        try {
          metadata.setCD(d.discNo, null);
        } catch (_) {}
        try {
          metadata.setTrackNumber(d.trackNo);
        } catch (_) {}
      });

      // 回读校验：writer 对无标签文件可能静默不写（replaceMetadata
      // 找不到匹配 writer 时什么都不做），不验就会假装写成功。
      final AudioMetadata check = readMetadata(temp, getImage: false);
      if ((check.title ?? '').trim() != d.title) {
        return const TagWriteResult.skipped(
          '该文件没有可写回的标签结构，只改了库内',
        );
      }

      final Uint8List updated = await temp.readAsBytes();
      if (entry.sourceKind == SourceKind.localFolder) {
        await StorageChannel.writeDocumentBytes(
          treeUri: entry.treeUri,
          documentId: docId,
          bytes: updated,
        );
      } else {
        final bool ok = await MediaStoreChannel.writeUriBytes(
          uri: docId,
          bytes: updated,
        );
        if (!ok) {
          return const TagWriteResult.skipped('未获得系统写授权，只改了库内');
        }
      }
      return const TagWriteResult.written();
    } catch (e) {
      debugPrint('[tagwrite] 写回失败：$e');
      return TagWriteResult.skipped('写回文件标签失败，只改了库内（$e）');
    } finally {
      if (temp != null) {
        try {
          await temp.delete();
        } catch (_) {}
      }
    }
  }

  static Future<Uint8List> _readWhole(MediaEntry entry, String docId) async {
    const int chunk = 1024 * 1024;
    final BytesBuilder builder = BytesBuilder(copy: false);
    int offset = 0;
    while (true) {
      final Uint8List part = entry.sourceKind == SourceKind.localFolder
          ? await StorageChannel.readRange(
              treeUri: entry.treeUri,
              documentId: docId,
              offset: offset,
              length: chunk,
            )
          : await MediaStoreChannel.readRangeUri(
              uri: docId,
              offset: offset,
              length: chunk,
            );
      if (part.isEmpty) break;
      builder.add(part);
      offset += part.length;
      if (part.length < chunk) break;
      if (offset > tagWriteMaxBytes) break;
    }
    return builder.takeBytes();
  }
}
