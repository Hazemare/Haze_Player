import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/media_types.dart';
import '../../data/db/database.dart';
import '../../data/repo/media_repo.dart';
import '../../domain/enums.dart';
import '../../platform/storage_channel.dart';
import 'audio_tag_reader.dart';

/// 扫描过程中汇报给 UI 的进度。
class ScanProgress {
  const ScanProgress({
    required this.directoriesSeen,
    required this.filesSeen,
    required this.mediaFound,
    required this.currentPath,
  });

  final int directoriesSeen;
  final int filesSeen;
  final int mediaFound;
  final String currentPath;
}

/// 递归扫描一个 SAF 目录树并写入媒体库。
///
/// 刻意由 Dart 逐层驱动（而不是在原生侧一次性递归返回全量）：这样每扫完一个目录
/// 就能把结果写库并汇报进度，用户能看见"正在扫描 / 已找到 237 个"，也能中途取消。
class FolderScanner {
  FolderScanner(this._repo);

  final MediaRepository _repo;

  static const int _batchSize = 200;

  /// 返回入库的媒体条数。取消时返回已写入的数量。
  Future<int> scan({
    required String libraryId,
    required String treeUri,
    required String rootDocumentId,
    void Function(ScanProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final Set<String> aliveIds = <String>{};
    final List<MediaItemsCompanion> pending = <MediaItemsCompanion>[];
    final List<(String documentId, String path)> queue = <(String, String)>[
      (rootDocumentId, ''),
    ];

    int directoriesSeen = 0;
    int filesSeen = 0;
    int mediaFound = 0;
    int written = 0;

    while (queue.isNotEmpty) {
      if (isCancelled?.call() ?? false) break;

      final (String documentId, String parentPath) = queue.removeAt(0);
      directoriesSeen++;

      List<SafEntry> children;
      try {
        children = await StorageChannel.listChildren(treeUri: treeUri, documentId: documentId);
      } catch (_) {
        // 单个目录读失败（权限、被拔掉的 SD 卡）不应该中断整次扫描。
        continue;
      }

      for (final SafEntry entry in children) {
        if (isCancelled?.call() ?? false) break;
        filesSeen++;

        final String relative =
            parentPath.isEmpty ? entry.name : '$parentPath/${entry.name}';

        if (entry.isDir) {
          queue.add((entry.documentId, relative));
          continue;
        }

        final MediaKind? kind = MediaTypes.kindOf(entry.name);
        if (kind == null) continue;

        mediaFound++;
        final String id = MediaRepository.stableIdFor(libraryId, relative);
        aliveIds.add(id);

        // 音频才去读标签：视频容器里没有可用的专辑/艺术家信息，
        // 而每个文件都要 open fd + 解析头部，不该给视频付这个代价。
        AudioTags? tags;
        if (kind == MediaKind.audio) {
          tags = await AudioTagReader.read(
            treeUri: treeUri,
            documentId: entry.documentId,
          );
        }

        pending.add(
          MediaItemsCompanion.insert(
            id: id,
            libraryId: libraryId,
            path: relative,
            docId: Value<String?>(entry.documentId),
            title: tags?.title ?? MediaTypes.titleOf(entry.name),
            kind: kind,
            ext: entry.ext,
            size: entry.size,
            mtimeMs: entry.mtimeMs,
            durationMs: Value<int>(tags?.durationMs ?? 0),
            album: Value<String?>(tags?.album),
            artist: Value<String?>(tags?.artist),
            genre: Value<String?>(tags?.genre),
            year: Value<int?>(tags?.year),
            trackNo: Value<int?>(tags?.trackNo),
            fingerprint: '${entry.size}-${entry.mtimeMs}',
            addedAt: DateTime.now(),
          ),
        );

        if (pending.length >= _batchSize) {
          await _repo.upsertScanned(pending);
          written += pending.length;
          pending.clear();
        }
      }

      onProgress?.call(
        ScanProgress(
          directoriesSeen: directoriesSeen,
          filesSeen: filesSeen,
          mediaFound: mediaFound,
          currentPath: parentPath,
        ),
      );
    }

    if (pending.isNotEmpty) {
      await _repo.upsertScanned(pending);
      written += pending.length;
    }

    if (written > 0) {
      await _repo.markMissing(libraryId: libraryId, aliveIds: aliveIds);
    }

    return written;
  }

  /// 从来源的 options 里取回树根 documentId。
  static String rootDocumentIdOf(Source source) {
    final String raw = source.optionsJson;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final Object? id = decoded['rootDocumentId'];
        if (id is String) return id;
      }
    } catch (_) {
      // 旧数据或空串，交给上层重新选目录。
    }
    return '';
  }

  static String encodeOptions({required String rootDocumentId}) {
    return jsonEncode(<String, String>{'rootDocumentId': rootDocumentId});
  }
}
