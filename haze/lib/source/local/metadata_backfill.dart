import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../data/db/database.dart';
import '../../data/db/rust_db.dart';
import '../../domain/enums.dart';
import 'audio_tag_reader.dart';

/// 给已经入库、但还没有专辑/艺术家信息的音频补读标签。
///
/// 为什么需要：标签读取是后加的。在这次改动之前入库的条目
/// `album` 全是 null，用户不会为了补标签把整个文件夹重扫一遍。
/// 这里在启动后跑一次"只补空缺"的批量任务，成本低且幂等。
class MetadataBackfill {
  MetadataBackfill(this._db);

  final HazeDatabase _db;

  static bool _alreadyRan = false;

  /// 返回实际补上标签的条数。
  Future<int> run({int batchLimit = 500}) async {
    if (_alreadyRan) return 0;
    _alreadyRan = true;

    final JoinedSelectStatement<HasResultSet, dynamic> q =
        _db.select(_db.mediaItems).join(<Join<HasResultSet, dynamic>>[
            innerJoin(
              _db.libraries,
              _db.libraries.id.equalsExp(_db.mediaItems.libraryId),
            ),
            innerJoin(
              _db.sources,
              _db.sources.id.equalsExp(_db.libraries.sourceId),
            ),
          ])
          ..where(_db.mediaItems.kind.equalsValue(MediaKind.audio))
          ..where(_db.mediaItems.album.isNull())
          ..where(_db.mediaItems.docId.isNotNull())
          ..where(_db.mediaItems.missingAt.isNull())
          ..limit(batchLimit);

    final List<TypedResult> rows = await q.get();
    if (rows.isEmpty) return 0;

    debugPrint('[backfill] 需要补标签的音频：${rows.length}');

    int ok = 0;
    int failed = 0;
    int index = 0;

    for (final TypedResult row in rows) {
      index++;
      final MediaItem item = row.readTable(_db.mediaItems);
      final Source source = row.readTable(_db.sources);
      final String treeUri = source.endpoint ?? '';
      final String docId = item.docId ?? '';
      if (treeUri.isEmpty || docId.isEmpty) {
        failed++;
        continue;
      }

      final AudioTags? tags = await AudioTagReader.read(
        treeUri: treeUri,
        documentId: docId,
      );
      if (tags == null) {
        failed++;
      } else {
        // 阶段4：开关开时写走 Rust，失败回退 drift。
        final bool viaRust = await RustDb.tryWrite(
          _db,
          <TableUpdate>{TableUpdate.onTable(_db.mediaItems)},
          (RustDbBackend backend, String path) => backend.mediaUpdateTags(
            path,
            item.id,
            tags.title,
            tags.album,
            tags.artist,
            tags.genre,
            tags.year,
            tags.trackNo,
            tags.durationMs ?? 0,
          ),
          label: '标签回填',
        );
        if (!viaRust) {
          await (_db.update(
            _db.mediaItems,
          )..where((MediaItems t) => t.id.equals(item.id))).write(
            MediaItemsCompanion(
              title: tags.title == null
                  ? const Value.absent()
                  : Value<String>(tags.title!),
              album: Value<String?>(tags.album),
              artist: Value<String?>(tags.artist),
              genre: Value<String?>(tags.genre),
              year: Value<int?>(tags.year),
              trackNo: Value<int?>(tags.trackNo),
              durationMs: (tags.durationMs ?? 0) > 0
                  ? Value<int>(tags.durationMs!)
                  : const Value.absent(),
            ),
          );
        }
        ok++;
      }

      if (index % 20 == 0) {
        debugPrint('[backfill] 进度 $index/${rows.length} · 成功 $ok · 失败 $failed');
      }
    }

    debugPrint('[backfill] 完成：成功 $ok · 失败 $failed · 合计 ${rows.length}');
    return ok;
  }
}
