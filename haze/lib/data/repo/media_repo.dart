import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/media_types.dart';
import '../../domain/enums.dart';
import '../../platform/storage_channel.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../models/media_entry.dart';

enum MediaSortOrder { recent, title, size, duration }

/// 播放列表里的一条：列表关系 + 媒体本体。
class PlaylistEntry {
  const PlaylistEntry({required this.link, required this.media});

  final PlaylistItem link;
  final MediaEntry media;
}

/// 媒体条目查询。
///
/// 所有列表都走同一套 join（媒体 + 库 + 来源 + 进度），这样"带进度显示"这件事
/// 只在 [MediaEntry] 里做一次，不必每个页面各写一遍。
class MediaRepository {
  MediaRepository(this._db);

  final HazeDatabase _db;

  JoinedSelectStatement<HasResultSet, dynamic> _baseQuery() {
    return _db.select(_db.mediaItems).join(<Join<HasResultSet, dynamic>>[
      innerJoin(_db.libraries, _db.libraries.id.equalsExp(_db.mediaItems.libraryId)),
      innerJoin(_db.sources, _db.sources.id.equalsExp(_db.libraries.sourceId)),
      leftOuterJoin(
        _db.progressEntries,
        _db.progressEntries.mediaId.equalsExp(_db.mediaItems.id),
      ),
    ]);
  }

  MediaEntry _map(TypedResult row) {
    final MediaItem item = row.readTable(_db.mediaItems);
    final Library library = row.readTable(_db.libraries);
    final Source source = row.readTable(_db.sources);
    final ProgressEntry? progress = row.readTableOrNull(_db.progressEntries);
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

  /// 主媒体列表。
  Stream<List<MediaEntry>> watchMedia({
    MediaKind? kind,
    String? libraryId,
    String query = '',
    MediaSortOrder sort = MediaSortOrder.recent,
    bool includeMissing = false,
  }) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.libraries.visible.equals(true));

    if (kind != null) {
      q.where(_db.mediaItems.kind.equalsValue(kind));
    }
    if (libraryId != null) {
      q.where(_db.mediaItems.libraryId.equals(libraryId));
    }
    if (!includeMissing) {
      q.where(_db.mediaItems.missingAt.isNull());
    }
    final String trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      q.where(_db.mediaItems.title.like('%$trimmed%'));
    }

    switch (sort) {
      case MediaSortOrder.recent:
        q.orderBy(<OrderingTerm>[OrderingTerm.desc(_db.mediaItems.addedAt)]);
      case MediaSortOrder.title:
        q.orderBy(<OrderingTerm>[OrderingTerm.asc(_db.mediaItems.title)]);
      case MediaSortOrder.size:
        q.orderBy(<OrderingTerm>[OrderingTerm.desc(_db.mediaItems.size)]);
      case MediaSortOrder.duration:
        q.orderBy(<OrderingTerm>[OrderingTerm.desc(_db.mediaItems.durationMs)]);
    }

    return q.watch().map((List<TypedResult> rows) => rows.map(_map).toList(growable: false));
  }

  /// 最近播放。
  Stream<List<MediaEntry>> watchRecent({int limit = 24}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.progressEntries.updatedAt.isNotNull())
      ..orderBy(<OrderingTerm>[OrderingTerm.desc(_db.progressEntries.updatedAt)])
      ..limit(limit);
    return q.watch().map((List<TypedResult> rows) => rows.map(_map).toList(growable: false));
  }

  /// 继续观看：有进度、没看完。
  Stream<List<MediaEntry>> watchContinueWatching({int limit = 12}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.progressEntries.updatedAt.isNotNull())
      ..where(_db.progressEntries.completed.equals(false))
      ..where(_db.progressEntries.positionMs.isBiggerThanValue(5000))
      ..where(_db.mediaItems.missingAt.isNull())
      ..orderBy(<OrderingTerm>[OrderingTerm.desc(_db.progressEntries.updatedAt)])
      ..limit(limit);
    return q.watch().map((List<TypedResult> rows) => rows.map(_map).toList(growable: false));
  }

  Future<MediaEntry?> byId(String id) async {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.mediaItems.id.equals(id));
    final List<TypedResult> rows = await q.get();
    if (rows.isEmpty) return null;
    return _map(rows.first);
  }

  /// 播放列表内容，按 position 排序。返回条目本身（含 [PlaylistItem.id]），
  /// 因为删除与拖拽排序都需要那个 id，而不只是媒体 id。
  Stream<List<PlaylistEntry>> watchPlaylistEntries(String playlistId) {
    final JoinedSelectStatement<HasResultSet, dynamic> q =
        _db.select(_db.playlistItems).join(<Join<HasResultSet, dynamic>>[
      innerJoin(_db.mediaItems, _db.mediaItems.id.equalsExp(_db.playlistItems.mediaId)),
      innerJoin(_db.libraries, _db.libraries.id.equalsExp(_db.mediaItems.libraryId)),
      innerJoin(_db.sources, _db.sources.id.equalsExp(_db.libraries.sourceId)),
      leftOuterJoin(
        _db.progressEntries,
        _db.progressEntries.mediaId.equalsExp(_db.mediaItems.id),
      ),
    ])
          ..where(_db.playlistItems.playlistId.equals(playlistId))
          ..orderBy(<OrderingTerm>[OrderingTerm.asc(_db.playlistItems.position)]);

    return q.watch().map((List<TypedResult> rows) {
      return <PlaylistEntry>[
        for (final TypedResult row in rows)
          PlaylistEntry(
            link: row.readTable(_db.playlistItems),
            media: _map(row),
          ),
      ];
    });
  }

  /// 同一专辑下的曲目，按碟号 / 音轨号排序。
  Stream<List<MediaEntry>> watchAlbumTracks(String album, {String? artist}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.mediaItems.kind.equalsValue(MediaKind.audio))
      ..where(_db.mediaItems.album.equals(album))
      ..where(_db.mediaItems.missingAt.isNull());
    if (artist != null && artist.isNotEmpty) {
      q.where(_db.mediaItems.artist.equals(artist));
    }
    q.orderBy(<OrderingTerm>[
      OrderingTerm.asc(_db.mediaItems.discNo),
      OrderingTerm.asc(_db.mediaItems.trackNo),
      OrderingTerm.asc(_db.mediaItems.title),
    ]);
    return q.watch().map((List<TypedResult> rows) => rows.map(_map).toList(growable: false));
  }

  /// 专辑聚合。在 Dart 侧分组而不是写 GROUP BY：专辑数量通常几百，代价可忽略，
  /// 但能直接复用 [_map] 的全部字段（尤其是封面需要拿到具体条目）。
  Stream<List<AlbumSummary>> watchAlbums() {
    return watchMedia(kind: MediaKind.audio, sort: MediaSortOrder.title).map(
      (List<MediaEntry> all) {
        final Map<String, List<MediaEntry>> byKey = <String, List<MediaEntry>>{};
        for (final MediaEntry e in all) {
          final String key = '${e.album}\u0000${e.artistName}';
          (byKey[key] ??= <MediaEntry>[]).add(e);
        }
        final List<AlbumSummary> out = <AlbumSummary>[];
        for (final List<MediaEntry> tracks in byKey.values) {
          int totalMs = 0;
          for (final MediaEntry t in tracks) {
            totalMs += t.duration.inMilliseconds;
          }
          tracks.sort((MediaEntry a, MediaEntry b) {
            final int d = a.discNo.compareTo(b.discNo);
            return d != 0 ? d : a.trackNo.compareTo(b.trackNo);
          });
          final MediaEntry first = tracks.first;
          out.add(
            AlbumSummary(
              name: first.album,
              artist: first.artistName,
              year: first.item.year ?? 0,
              trackCount: tracks.length,
              totalDuration: Duration(milliseconds: totalMs),
              coverItemId: first.id,
            ),
          );
        }
        out.sort((AlbumSummary a, AlbumSummary b) => a.name.compareTo(b.name));
        return out;
      },
    );
  }

  /// 扫描写库：按 (libraryId, path) 唯一约束插入或更新。
  Future<void> upsertScanned(List<MediaItemsCompanion> rows) async {
    if (rows.isEmpty) return;
    await _db.batch((Batch b) {
      b.insertAllOnConflictUpdate(_db.mediaItems, rows);
    });
  }

  /// 把本库里这次扫描没见到的条目标为缺失（不删除，保住进度与播放列表引用）。
  Future<void> markMissing({required String libraryId, required Set<String> aliveIds}) async {
    final List<MediaItem> existing = await (_db.select(_db.mediaItems)
          ..where((MediaItems t) => t.libraryId.equals(libraryId) & t.missingAt.isNull()))
        .get();
    final DateTime now = DateTime.now();
    final List<String> gone = <String>[
      for (final MediaItem item in existing)
        if (!aliveIds.contains(item.id)) item.id,
    ];
    if (gone.isEmpty) return;
    await _db.batch((Batch b) {
      for (final String id in gone) {
        b.update(
          _db.mediaItems,
          MediaItemsCompanion(missingAt: Value<DateTime>(now)),
          where: (MediaItems t) => t.id.equals(id),
        );
      }
    });
  }

  Future<int> countByKind(MediaKind kind, {String? libraryId}) async {
    final Expression<bool> predicate =
        _db.mediaItems.kind.equalsValue(kind) & _db.mediaItems.missingAt.isNull();
    final Expression<bool> full =
        libraryId == null ? predicate : predicate & _db.mediaItems.libraryId.equals(libraryId);
    final int count = await (_db.selectOnly(_db.mediaItems)..addColumns(<Expression<Object>>[countAll()])..where(full))
        .map((TypedResult row) => row.read(countAll()) ?? 0)
        .getSingle();
    return count;
  }

  /// 生成稳定 id：同一路径反复扫描会得到同一个主键，从而走更新而不是插入。
  static String stableIdFor(String libraryId, String path) {
    return '$libraryId::${path.toLowerCase()}';
  }
}

final mediaRepositoryProvider = Provider<MediaRepository>((Ref ref) {
  return MediaRepository(ref.watch(databaseProvider));
});

/// 库列表（来源 + 目录）。
final librariesProvider = StreamProvider<List<LibraryView>>((Ref ref) {
  final HazeDatabase db = ref.watch(databaseProvider);
  final JoinedSelectStatement<HasResultSet, dynamic> q =
      db.select(db.libraries).join(<Join<HasResultSet, dynamic>>[
    innerJoin(db.sources, db.sources.id.equalsExp(db.libraries.sourceId)),
  ])
        ..orderBy(<OrderingTerm>[OrderingTerm.desc(db.libraries.lastScanAt)]);
  return q.watch().map((List<TypedResult> rows) {
    return rows.map((TypedResult row) {
      final Library lib = row.readTable(db.libraries);
      final Source src = row.readTable(db.sources);
      return LibraryView(
        id: lib.id,
        name: lib.displayName,
        rootPath: lib.rootPath,
        sourceId: src.id,
        sourceName: src.name,
        sourceKind: src.kind,
        endpoint: src.endpoint,
        itemCount: lib.itemCount,
        lastScanAt: lib.lastScanAt,
      );
    }).toList(growable: false);
  });
});

/// 把一个 SAF 目录树登记成"来源 + 库"。
///
/// [rootDocumentId] 必须一起存进去：以后重新扫描时只能靠它从树根往下走，
/// 而 `treeUri` 本身只标识了"哪棵树"。
Future<LibraryView> addLocalFolder(
  HazeDatabase db,
  PickedTree tree, {
  required String rootDocumentId,
}) async {
  final DateTime now = DateTime.now();
  final String sourceId = 'src-${now.microsecondsSinceEpoch}';
  final String libraryId = 'lib-${now.microsecondsSinceEpoch}';

  await db.transaction(() async {
    await db.into(db.sources).insert(
          SourcesCompanion.insert(
            id: sourceId,
            kind: SourceKind.localFolder,
            name: tree.name,
            endpoint: Value<String>(tree.uri),
            optionsJson: Value<String>(
              jsonEncode(<String, String>{'rootDocumentId': rootDocumentId}),
            ),
            createdAt: now,
          ),
        );
    await db.into(db.libraries).insert(
          LibrariesCompanion.insert(
            id: libraryId,
            sourceId: sourceId,
            rootPath: tree.uri,
            displayName: tree.name,
          ),
        );
  });

  return LibraryView(
    id: libraryId,
    name: tree.name,
    rootPath: tree.uri,
    sourceId: sourceId,
    sourceName: tree.name,
    sourceKind: SourceKind.localFolder,
    endpoint: tree.uri,
    itemCount: 0,
    lastScanAt: null,
  );
}

/// 扫描完成后刷新库的统计信息。
Future<void> updateLibraryStats(
  HazeDatabase db, {
  required String libraryId,
  required int itemCount,
}) async {
  await (db.update(db.libraries)..where((Libraries t) => t.id.equals(libraryId))).write(
    LibrariesCompanion(
      itemCount: Value<int>(itemCount),
      lastScanAt: Value<DateTime>(DateTime.now()),
    ),
  );
}

/// 取出来源的 options（扫描时需要树根 documentId）。
Future<String> sourceOptionsOf(HazeDatabase db, String sourceId) async {
  final Source? src =
      await (db.select(db.sources)..where((Sources t) => t.id.equals(sourceId))).getSingleOrNull();
  return src?.optionsJson ?? '{}';
}

/// 判断某个 SAF 条目是否值得入库。
bool shouldIndex(SafEntry entry) => MediaTypes.kindOf(entry.name) != null;
