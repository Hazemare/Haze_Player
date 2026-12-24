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
/// 目录列举/音频标签读取函数。默认走原生通道，单测可注入假实现。
typedef SafListChildren = Future<List<SafEntry>> Function({
  required String treeUri,
  required String documentId,
});
typedef SafReadTags = Future<AudioTags?> Function({
  required String treeUri,
  required String documentId,
});

class FolderScanner {
  FolderScanner(
    this._repo, {
    SafListChildren? listChildren,
    SafReadTags? readTags,
  }) : _listChildren = listChildren ?? StorageChannel.listChildren,
       _readTags = readTags ?? AudioTagReader.read;

  final MediaRepository _repo;
  final SafListChildren _listChildren;
  final SafReadTags _readTags;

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
    // 扫描是否完整遍历了整棵树。只有完整扫描才能判定缺失：取消或某个
    // 目录读失败时 aliveIds 只是子集，拿它 markMissing 会把未扫目录里
    // 的正常文件批量标 missing、从列表消失。
    bool complete = true;

    // 队列用下标推进而不是 removeAt(0)（O(n²)，低危 bug 21）。
    int queueIndex = 0;
    while (queueIndex < queue.length) {
      if (isCancelled?.call() ?? false) {
        complete = false;
        break;
      }

      final (String documentId, String parentPath) = queue[queueIndex++];
      directoriesSeen++;

      List<SafEntry> children;
      try {
        children = await _listChildren(
          treeUri: treeUri,
          documentId: documentId,
        );
      } catch (_) {
        // 单个目录读失败（权限、被拔掉的 SD 卡）不应该中断整次扫描，
        // 但这次扫描不再完整，不能据此判定任何文件缺失。
        complete = false;
        continue;
      }

      // 先分拣子项：目录入队，媒体收集后有界并行读标签
      // （此前逐个串行 await，大库扫描慢，低危 bug 21）。
      final List<({SafEntry entry, String relative, MediaKind kind, String id})>
          media = <({SafEntry entry, String relative, MediaKind kind, String id})>[];
      for (final SafEntry entry in children) {
        if (isCancelled?.call() ?? false) {
          complete = false;
          break;
        }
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
        media.add((entry: entry, relative: relative, kind: kind, id: id));
      }

      // 音频才读标签：视频容器里没有可用的专辑/艺术家信息，
      // 而每个文件都要 open fd + 解析头部，不该给视频付这个代价。
      // 4 路并行，结果按原顺序对位。
      final List<AudioTags?> tagsByIndex =
          List<AudioTags?>.filled(media.length, null);
      final List<int> audioIndexes = <int>[
        for (int i = 0; i < media.length; i++)
          if (media[i].kind == MediaKind.audio) i,
      ];
      const int tagConcurrency = 4;
      for (int start = 0;
          start < audioIndexes.length;
          start += tagConcurrency) {
        if (isCancelled?.call() ?? false) {
          complete = false;
          break;
        }
        final List<int> chunk = audioIndexes.sublist(
          start,
          start + tagConcurrency > audioIndexes.length
              ? audioIndexes.length
              : start + tagConcurrency,
        );
        final List<AudioTags?> results = await Future.wait(<Future<AudioTags?>>[
          for (final int i in chunk)
            _readTags(treeUri: treeUri, documentId: media[i].entry.documentId),
        ]);
        for (int j = 0; j < chunk.length; j++) {
          tagsByIndex[chunk[j]] = results[j];
        }
      }

      for (int i = 0; i < media.length; i++) {
        final ({SafEntry entry, String relative, MediaKind kind, String id}) m =
            media[i];
        final AudioTags? tags = tagsByIndex[i];
        pending.add(
          MediaItemsCompanion.insert(
            id: m.id,
            libraryId: libraryId,
            path: m.relative,
            docId: Value<String?>(m.entry.documentId),
            title: tags?.title ?? MediaTypes.titleOf(m.entry.name),
            kind: m.kind,
            ext: m.entry.ext,
            size: m.entry.size,
            mtimeMs: m.entry.mtimeMs,
            durationMs: Value<int>(tags?.durationMs ?? 0),
            album: Value<String?>(tags?.album),
            artist: Value<String?>(tags?.artist),
            genre: Value<String?>(tags?.genre),
            year: Value<int?>(tags?.year),
            trackNo: Value<int?>(tags?.trackNo),
            fingerprint: '${m.entry.size}-${m.entry.mtimeMs}',
            addedAt: DateTime.now(),
            // 文件这次扫到了就不是缺失：显式清 missingAt，否则曾被标
            // missing 的条目重扫成功也永远被过滤隐藏。
            missingAt: const Value<DateTime?>(null),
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

    // 仅完整扫描才判定缺失（见 complete 的说明）；取消/局部失败时已
    // 写入的条目照常保留，只是这次不标任何文件 missing。
    // 完整扫描但一个文件都没扫到（目录被清空）也要标：此前
    // written > 0 的附加条件会让整库删空后条目永远留着。
    if (complete) {
      await _repo.markMissing(libraryId: libraryId, aliveIds: aliveIds);
    }

    return written;
  }
}
