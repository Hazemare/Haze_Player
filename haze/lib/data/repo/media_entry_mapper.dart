import 'package:drift/drift.dart';

import '../db/database.dart';
import '../models/media_entry.dart';

/// 媒体 + 库 + 来源 + 进度：所有媒体列表共用的四表 join。
///
/// `MediaRepository` 与 `DiscoverRepository` 各写过一份，三处调用点都逐字节相同
/// （媒体左连库、库连来源、进度可选左连）。放在这里而不是某个仓库里，
/// 是因为两个仓库都不该依赖对方的其他方法，只需要这一条 SQL 骨架。
List<Join<HasResultSet, dynamic>> mediaEntryJoins(HazeDatabase db) {
  return <Join<HasResultSet, dynamic>>[
    innerJoin(db.libraries, db.libraries.id.equalsExp(db.mediaItems.libraryId)),
    innerJoin(db.sources, db.sources.id.equalsExp(db.libraries.sourceId)),
    leftOuterJoin(
      db.progressEntries,
      db.progressEntries.mediaId.equalsExp(db.mediaItems.id),
    ),
  ];
}

/// 把一行 join 结果映射成 [MediaEntry]。
///
/// 「树 URI 取自 `sources.endpoint`」和「专辑名兜底成『未知专辑』」这两条规则
/// 只该有一份：两个仓库各写一遍时，任何一边改了兜底文案，列表与播放器
/// 就会显示成两种东西。
MediaEntry mapMediaEntryRow(HazeDatabase db, TypedResult row) {
  final MediaItem item = row.readTable(db.mediaItems);
  final Library library = row.readTable(db.libraries);
  final Source source = row.readTable(db.sources);
  final ProgressEntry? progress = row.readTableOrNull(db.progressEntries);
  return MediaEntry(
    item: item,
    progress: progress,
    libraryName: library.displayName,
    sourceId: source.id,
    sourceKind: source.kind,
    treeUri: source.endpoint ?? '',
    album: item.album ?? '未知专辑',
  );
}
