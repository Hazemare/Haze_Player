import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/media_types.dart';
import '../../domain/entry_edit.dart';
import '../../domain/enums.dart';
import '../../platform/storage_channel.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../db/rust_db.dart';
import '../../src/rust/api.dart' as rust_api;
import '../models/media_entry.dart';
import 'media_entry_mapper.dart';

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
    return _db.select(_db.mediaItems).join(mediaEntryJoins(_db));
  }

  /// 行 → [MediaEntry] 的映射在 [mapMediaEntryRow] 里，与「发现」共用一份。
  MediaEntry _map(TypedResult row) => mapMediaEntryRow(_db, row);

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
      q.where(
        _db.mediaItems.title.like(
          '%${escapeLikePattern(trimmed)}%',
          escapeChar: r'\',
        ),
      );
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

    return q.watch().map(
      (List<TypedResult> rows) => rows.map(_map).toList(growable: false),
    );
  }

  /// 最近播放。
  Stream<List<MediaEntry>> watchRecent({int limit = 24}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.progressEntries.updatedAt.isNotNull())
      // 与主列表一致过滤 missing/不可见库（中危 bug 14）：
      // 缺失条目点开只会报错，不该出现在最近播放里。
      ..where(_db.mediaItems.missingAt.isNull())
      ..where(_db.libraries.visible.equals(true))
      ..orderBy(<OrderingTerm>[
        OrderingTerm.desc(_db.progressEntries.updatedAt),
      ])
      ..limit(limit);
    return q.watch().map(
      (List<TypedResult> rows) => rows.map(_map).toList(growable: false),
    );
  }

  /// 继续观看：有进度、没看完。
  Stream<List<MediaEntry>> watchContinueWatching({int limit = 12}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q = _baseQuery()
      ..where(_db.progressEntries.updatedAt.isNotNull())
      ..where(_db.progressEntries.completed.equals(false))
      ..where(_db.progressEntries.positionMs.isBiggerThanValue(5000))
      ..where(_db.mediaItems.missingAt.isNull())
      ..where(_db.libraries.visible.equals(true))
      ..orderBy(<OrderingTerm>[
        OrderingTerm.desc(_db.progressEntries.updatedAt),
      ])
      ..limit(limit);
    return q.watch().map(
      (List<TypedResult> rows) => rows.map(_map).toList(growable: false),
    );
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
            innerJoin(
              _db.mediaItems,
              _db.mediaItems.id.equalsExp(_db.playlistItems.mediaId),
            ),
            ...mediaEntryJoins(_db),
          ])
          ..where(_db.playlistItems.playlistId.equals(playlistId))
          // 缺失条目不展示（中危 bug 14），与主列表一致；
          // 列表关系本身保留，文件回来重扫后自动恢复显示。
          ..where(_db.mediaItems.missingAt.isNull())
          ..where(_db.libraries.visible.equals(true))
          ..orderBy(<OrderingTerm>[
            OrderingTerm.asc(_db.playlistItems.position),
          ]);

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
    return q.watch().map(
      (List<TypedResult> rows) => rows.map(_map).toList(growable: false),
    );
  }

  /// 专辑聚合。在 Dart 侧分组而不是写 GROUP BY：专辑数量通常几百，代价可忽略，
  /// 但能直接复用 [_map] 的全部字段（尤其是封面需要拿到具体条目）。
  Stream<List<AlbumSummary>> watchAlbums() {
    return watchMedia(kind: MediaKind.audio, sort: MediaSortOrder.title).map((
      List<MediaEntry> all,
    ) {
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
    });
  }

  /// 扫描写库：插入或更新。冲突语义与 Rust haze-db 一致：
  /// - 保留原 `addedAt`（中危 bug 12：每次重扫刷新会打乱最近加入）；
  /// - 显式清 `missingAt`（高危 bug 4）；
  /// - 新时长为 0 时保留旧时长（标签没读到不该抹掉已知时长）；
  /// - 按 (libraryId, path) 命中异 id 旧行时先迁移 id
  ///   （稳定 id 大小写修复 bug 16 的存量迁移，保进度/收藏引用）。
  Future<void> upsertScanned(List<MediaItemsCompanion> rows) async {
    if (rows.isEmpty) return;
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{
        TableUpdate.onTable(_db.mediaItems),
        TableUpdate.onTable(_db.progressEntries),
        TableUpdate.onTable(_db.favorites),
        TableUpdate.onTable(_db.playlistItems),
        TableUpdate.onTable(_db.historyEntries),
      },
      (RustDbBackend backend, String path) =>
          backend.mediaUpsert(path, <rust_api.DbMediaItem>[
            for (final MediaItemsCompanion row in rows) dbMediaItemOf(row),
          ]),
      label: '扫描入库',
    );
    if (viaRust) return;
    await upsertMediaRowsDart(_db, rows);
  }

  /// 把本库里这次扫描没见到的条目标为缺失（不删除，保住进度与播放列表引用）。
  /// 调用方保证这是完整扫描（取消/局部失败时不调用，见 FolderScanner）。
  Future<void> markMissing({
    required String libraryId,
    required Set<String> aliveIds,
  }) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.mediaItems)},
      (RustDbBackend backend, String path) async {
        await backend.mediaMarkMissing(
          path,
          libraryId,
          aliveIds.toList(growable: false),
          <int>[MediaKind.video.index, MediaKind.audio.index],
          RustDb.unixSeconds(DateTime.now()),
        );
      },
      label: '标记缺失',
    );
    if (viaRust) return;
    final List<MediaItem> existing =
        await (_db.select(_db.mediaItems)..where(
              (MediaItems t) =>
                  t.libraryId.equals(libraryId) & t.missingAt.isNull(),
            ))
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
        _db.mediaItems.kind.equalsValue(kind) &
        _db.mediaItems.missingAt.isNull();
    final Expression<bool> full = libraryId == null
        ? predicate
        : predicate & _db.mediaItems.libraryId.equals(libraryId);
    final int count =
        await (_db.selectOnly(_db.mediaItems)
              ..addColumns(<Expression<Object>>[countAll()])
              ..where(full))
            .map((TypedResult row) => row.read(countAll()) ?? 0)
            .getSingle();
    return count;
  }

  /// 生成稳定 id：同一路径反复扫描会得到同一个主键，从而走更新而不是插入。
  ///
  /// 路径保留大小写：大小写敏感目录里 `A.mp3`/`a.mp3` 是两个文件，
  /// 全小写会撞 id 互相覆盖（低危 bug 16）。存量全小写 id 在
  /// upsert 时按 (libraryId, path) 命中旧行并迁移，进度不丢。
  static String stableIdFor(String libraryId, String path) {
    return '$libraryId::$path';
  }

  /// 用户编辑元数据写库。列表都是 drift stream，写完自动刷新；
  /// 播放页的当前条目是快照，由控制器 applyEntryUpdate 同步。
  ///
  /// 注意边界：只改库内时，重新扫描会用文件标签/文件名覆盖
  /// （扫描 upsert 不区分「用户改过」），界面文案必须如实说明；
  /// 写回文件标签成功则扫描读到的就是新值，不会被覆盖。
  Future<void> updateMetadata(String id, MetadataDraft draft) async {
    final MetadataDraft d = draft.normalized();
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.mediaItems)},
      (RustDbBackend backend, String path) => backend.mediaUpdateMetadata(
        path,
        id,
        d.title,
        d.artist.isEmpty ? null : d.artist,
        d.album.isEmpty ? null : d.album,
        d.genre.isEmpty ? null : d.genre,
        d.year,
        d.trackNo,
        d.discNo,
      ),
      label: '更新元数据',
    );
    if (viaRust) return;
    await (_db.update(
      _db.mediaItems,
    )..where((MediaItems t) => t.id.equals(id))).write(
      MediaItemsCompanion(
        title: Value<String>(d.title),
        artist: Value<String?>(d.artist.isEmpty ? null : d.artist),
        album: Value<String?>(d.album.isEmpty ? null : d.album),
        genre: Value<String?>(d.genre.isEmpty ? null : d.genre),
        year: Value<int?>(d.year),
        trackNo: Value<int?>(d.trackNo),
        discNo: Value<int?>(d.discNo),
      ),
    );
  }

  /// 源文件已删除后清理库内条目：整行删除，进度/收藏/播放列表/历史
  /// 靠外键级联一并清掉。这是用户明确删源文件的语义，
  /// 与「扫描发现文件不见了」标 missing（保引用）刻意不同。
  Future<void> deleteEntryRow(String id) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{
        TableUpdate.onTable(_db.mediaItems),
        TableUpdate.onTable(_db.progressEntries),
        TableUpdate.onTable(_db.favorites),
        TableUpdate.onTable(_db.playlistItems),
        TableUpdate.onTable(_db.historyEntries),
      },
      (RustDbBackend backend, String path) => backend.mediaDelete(path, id),
      label: '删除条目',
    );
    if (viaRust) return;
    await (_db.delete(
      _db.mediaItems,
    )..where((MediaItems t) => t.id.equals(id))).go();
  }

  Future<bool> entryExists(String id) async {
    final MediaItem? row = await (_db.select(
      _db.mediaItems,
    )..where((MediaItems t) => t.id.equals(id))).getSingleOrNull();
    return row != null;
  }

  /// SAF 源文件重命名后同步库内：path/docId/标题更新，
  /// 且 id 随新路径迁移（id 是 libraryId::path 派生的稳定 id，
  /// 不迁移的话下次扫描会生成新行、旧行标 missing，进度与收藏全断）。
  /// 子表引用（进度/收藏/播放列表/历史）一并改指新 id。
  /// 目标 id 已被别的条目占用时抛 [StateError]，调用方应在
  /// 真正重命名文件之前先查 [entryExists] 拦截。
  Future<String> applySafRename({
    required MediaEntry entry,
    required String newPath,
    required String? newDocId,
    required String newTitle,
  }) async {
    final String oldId = entry.id;
    final String newId = stableIdFor(entry.item.libraryId, newPath);
    if (newId != oldId && await entryExists(newId)) {
      throw StateError('库里已有同名条目，未重命名');
    }
    bool? rustOk;
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{
        TableUpdate.onTable(_db.mediaItems),
        TableUpdate.onTable(_db.progressEntries),
        TableUpdate.onTable(_db.favorites),
        TableUpdate.onTable(_db.playlistItems),
        TableUpdate.onTable(_db.historyEntries),
      },
      (RustDbBackend backend, String path) async {
        rustOk = await backend.mediaRenameSaf(
          path,
          oldId,
          newId,
          newPath,
          newDocId,
          newTitle,
        );
      },
      label: '重命名条目',
    );
    if (viaRust) {
      if (rustOk == false) {
        throw StateError('库里已有同名条目，未重命名');
      }
      return newId;
    }
    await _db.transaction(() async {
      if (newId != oldId) {
        await migrateMediaIdDart(_db, oldId, newId);
      }
      await (_db.update(
        _db.mediaItems,
      )..where((MediaItems t) => t.id.equals(newId))).write(
        MediaItemsCompanion(
          path: Value<String>(newPath),
          docId: Value<String?>(newDocId ?? entry.item.docId),
          title: Value<String>(newTitle),
        ),
      );
    });
    return newId;
  }

  /// MediaStore 条目重命名后同步库内：id/docId（content URI）不变，
  /// 只更新真实路径与（跟随文件名的）标题。
  Future<void> applyDeviceRename({
    required String id,
    required String newPath,
    required String newTitle,
  }) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.mediaItems)},
      (RustDbBackend backend, String path) =>
          backend.mediaRenameDevice(path, id, newPath, newTitle),
      label: '重命名条目',
    );
    if (viaRust) return;
    await (_db.update(
      _db.mediaItems,
    )..where((MediaItems t) => t.id.equals(id))).write(
      MediaItemsCompanion(
        path: Value<String>(newPath),
        title: Value<String>(newTitle),
      ),
    );
  }

  /// 重新授权文件夹（升级为可写）后，把来源指向新授权的树。
  /// 用户必须选回同一个文件夹；选错文件夹时旧条目的 docId 在新树里
  /// 对不上，扫描会标 missing——界面文案要把这点说清。
  Future<void> updateSourceTree({
    required String sourceId,
    required String treeUri,
    required String rootDocumentId,
  }) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.sources)},
      (RustDbBackend backend, String path) => backend.sourceUpdateTree(
        path,
        sourceId,
        treeUri,
        encodeSourceOptions(rootDocumentId: rootDocumentId),
      ),
      label: '更新来源目录',
    );
    if (viaRust) return;
    await (_db.update(
      _db.sources,
    )..where((Sources t) => t.id.equals(sourceId))).write(
      SourcesCompanion(
        endpoint: Value<String>(treeUri),
        optionsJson: Value<String>(
          encodeSourceOptions(rootDocumentId: rootDocumentId),
        ),
      ),
    );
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
      ])..orderBy(<OrderingTerm>[OrderingTerm.desc(db.libraries.lastScanAt)]);
  return q.watch().map((List<TypedResult> rows) {
    return rows
        .map((TypedResult row) {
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
        })
        .toList(growable: false);
  });
});

/// 把一个 SAF 目录树登记成"来源 + 库"。
///
/// [rootDocumentId] 必须一起存进去：以后重新扫描时只能靠它从树根往下走，
/// 而 `treeUri` 本身只标识了"哪棵树"。
///
/// 同一棵树重复导入复用已有库（中危 bug 13：此前每次生成新
/// sourceId/libraryId，重复导入建重复库、条目翻倍），只刷新
/// options 里的树根 documentId；调用方随后照常扫描该库。
Future<LibraryView> addLocalFolder(
  HazeDatabase db,
  PickedTree tree, {
  required String rootDocumentId,
}) async {
  final DateTime now = DateTime.now();
  final String sourceId = 'src-${now.microsecondsSinceEpoch}';
  final String libraryId = 'lib-${now.microsecondsSinceEpoch}';
  final String optionsJson = encodeSourceOptions(
    rootDocumentId: rootDocumentId,
  );

  rust_api.DbLibraryRef? rustRef;
  final bool viaRust = await RustDb.tryWrite(
    db,
    <TableUpdate>{
      TableUpdate.onTable(db.sources),
      TableUpdate.onTable(db.libraries),
    },
    (RustDbBackend backend, String path) async {
      rustRef = await backend.addLocalFolder(
        path,
        sourceId,
        libraryId,
        tree.name,
        tree.uri,
        optionsJson,
        RustDb.unixSeconds(now),
      );
    },
    label: '添加文件夹',
  );
  if (viaRust && rustRef != null) {
    final rust_api.DbLibraryRef ref = rustRef!;
    return LibraryView(
      id: ref.id,
      name: ref.name,
      rootPath: ref.rootPath,
      sourceId: ref.sourceId,
      sourceName: ref.sourceName,
      sourceKind: SourceKind.localFolder,
      endpoint: ref.endpoint,
      itemCount: ref.itemCount,
      lastScanAt: ref.lastScanAtUnix == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(ref.lastScanAtUnix! * 1000),
    );
  }

  // Dart 回退：先按树 URI 查已有库，存在则复用。
  final JoinedSelectStatement<HasResultSet, dynamic> existingQuery =
      db.select(db.libraries).join(<Join<HasResultSet, dynamic>>[
          innerJoin(db.sources, db.sources.id.equalsExp(db.libraries.sourceId)),
        ])
        ..where(db.sources.kind.equalsValue(SourceKind.localFolder))
        ..where(db.sources.endpoint.equals(tree.uri))
        ..where(db.libraries.rootPath.equals(tree.uri))
        ..orderBy(<OrderingTerm>[OrderingTerm.asc(db.sources.createdAt)])
        ..limit(1);
  final List<TypedResult> existingRows = await existingQuery.get();
  if (existingRows.isNotEmpty) {
    final Library lib = existingRows.first.readTable(db.libraries);
    final Source src = existingRows.first.readTable(db.sources);
    await (db.update(db.sources)..where((Sources t) => t.id.equals(src.id)))
        .write(SourcesCompanion(optionsJson: Value<String>(optionsJson)));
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
  }

  await db.transaction(() async {
    await db
        .into(db.sources)
        .insert(
          SourcesCompanion.insert(
            id: sourceId,
            kind: SourceKind.localFolder,
            name: tree.name,
            endpoint: Value<String>(tree.uri),
            optionsJson: Value<String>(optionsJson),
            createdAt: now,
          ),
        );
    await db
        .into(db.libraries)
        .insert(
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

/// 扫描完成后刷新库的统计信息。条目数按库内实际未缺失条目算，
/// 不是本次写入数（取消/局部扫描时写入数只是子集，写进去会把
/// 库条目数抹小）。
Future<void> updateLibraryStats(
  HazeDatabase db, {
  required String libraryId,
}) async {
  final bool viaRust = await RustDb.tryWrite(
    db,
    <TableUpdate>{TableUpdate.onTable(db.libraries)},
    (RustDbBackend backend, String path) async {
      await backend.libraryUpdateStats(
        path,
        libraryId,
        RustDb.unixSeconds(DateTime.now()),
      );
    },
    label: '刷新库统计',
  );
  if (viaRust) return;
  final int count =
      await (db.selectOnly(db.mediaItems)
            ..addColumns(<Expression<Object>>[countAll()])
            ..where(
              db.mediaItems.libraryId.equals(libraryId) &
                  db.mediaItems.missingAt.isNull(),
            ))
          .map((TypedResult row) => row.read(countAll()) ?? 0)
          .getSingle();
  await (db.update(
    db.libraries,
  )..where((Libraries t) => t.id.equals(libraryId))).write(
    LibrariesCompanion(
      itemCount: Value<int>(count),
      lastScanAt: Value<DateTime>(DateTime.now()),
    ),
  );
}

/// 取出来源的 options（扫描时需要树根 documentId）。
Future<String> sourceOptionsOf(HazeDatabase db, String sourceId) async {
  final Source? src = await (db.select(
    db.sources,
  )..where((Sources t) => t.id.equals(sourceId))).getSingleOrNull();
  return src?.optionsJson ?? '{}';
}

/// 写进 `sources.optionsJson` 的内容。
///
/// 编码与解析各只有这一份：写入端（[addLocalFolder]）与读取端（重新扫描）
/// 一旦对不上键名，库就再也扫不动，而那时只能靠用户重新添加文件夹来救。
String encodeSourceOptions({required String rootDocumentId}) {
  return jsonEncode(<String, String>{'rootDocumentId': rootDocumentId});
}

/// 从 options JSON 里取树根 documentId；老数据没有这个字段时返回空串。
String rootDocumentIdOf(String optionsJson) {
  try {
    final Object? decoded = jsonDecode(optionsJson);
    if (decoded is Map<String, dynamic>) {
      final Object? id = decoded['rootDocumentId'];
      if (id is String) return id;
    }
  } catch (_) {
    // 老数据里可能是空串或别的格式，交给上层提示"重新选目录"。
  }
  return '';
}

/// 判断某个 SAF 条目是否值得入库。
bool shouldIndex(SafEntry entry) => MediaTypes.kindOf(entry.name) != null;

/// LIKE 模式转义（低危 bug 15）：用户输入里的 `%`/`_`/`\` 是字面量，
/// 不转义时搜含下划线的标题会匹配到一堆无关条目。
/// 配合 `like(pattern, escapeChar: r'\')` 使用。
String escapeLikePattern(String input) {
  return input
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');
}

/// companion → Rust DTO。缺省字段按表默认值补齐
/// （扫描/发现两条写路径都构造完整 companion，这里只兜底）。
rust_api.DbMediaItem dbMediaItemOf(MediaItemsCompanion row) {
  return rust_api.DbMediaItem(
    id: row.id.value,
    libraryId: row.libraryId.value,
    path: row.path.value,
    docId: row.docId.present ? row.docId.value : null,
    title: row.title.value,
    kind: row.kind.value.index,
    ext: row.ext.value,
    size: row.size.value,
    mtimeMs: row.mtimeMs.value,
    durationMs: row.durationMs.present ? row.durationMs.value : 0,
    width: row.width.present ? row.width.value : 0,
    height: row.height.present ? row.height.value : 0,
    videoCodec: row.videoCodec.present ? row.videoCodec.value : null,
    audioCodec: row.audioCodec.present ? row.audioCodec.value : null,
    album: row.album.present ? row.album.value : null,
    artist: row.artist.present ? row.artist.value : null,
    trackNo: row.trackNo.present ? row.trackNo.value : null,
    discNo: row.discNo.present ? row.discNo.value : null,
    year: row.year.present ? row.year.value : null,
    genre: row.genre.present ? row.genre.value : null,
    posterPath: row.posterPath.present ? row.posterPath.value : null,
    fingerprint: row.fingerprint.value,
    addedAtUnix: RustDb.unixSeconds(row.addedAt.value),
    missingAtUnix: row.missingAt.present && row.missingAt.value != null
        ? RustDb.unixSeconds(row.missingAt.value!)
        : null,
  );
}

/// Dart 回退版扫描 upsert，与 Rust `upsert_media_items` 同语义
/// （保留 addedAt、清 missingAt、时长 0 不覆盖、异 id 先迁移）。
/// 单事务：中途失败整批回滚，调用方重试不会重复入库。
Future<void> upsertMediaRowsDart(
  HazeDatabase db,
  List<MediaItemsCompanion> rows,
) async {
  if (rows.isEmpty) return;
  await db.transaction(() async {
    for (final MediaItemsCompanion row in rows) {
      final QueryRow? existing = await db
          .customSelect(
            'SELECT id FROM media_items WHERE library_id = ? AND path = ?',
            variables: <Variable<Object>>[
              Variable<String>(row.libraryId.value),
              Variable<String>(row.path.value),
            ],
          )
          .getSingleOrNull();
      final String? oldId = existing?.read<String>('id');
      if (oldId != null && oldId != row.id.value) {
        await migrateMediaIdDart(db, oldId, row.id.value);
      }
    }
    for (final MediaItemsCompanion row in rows) {
      final rust_api.DbMediaItem item = dbMediaItemOf(row);
      await db.customStatement(
        'INSERT INTO media_items ('
        'id, library_id, path, doc_id, title, kind, ext, size, mtime_ms, '
        'duration_ms, width, height, video_codec, audio_codec, album, '
        'artist, track_no, disc_no, year, genre, poster_path, '
        'fingerprint, added_at, missing_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
        '?, ?, ?, ?, ?) '
        'ON CONFLICT(id) DO UPDATE SET '
        'library_id = excluded.library_id, path = excluded.path, '
        'doc_id = excluded.doc_id, title = excluded.title, '
        'kind = excluded.kind, ext = excluded.ext, size = excluded.size, '
        'mtime_ms = excluded.mtime_ms, '
        'duration_ms = CASE WHEN excluded.duration_ms > 0 '
        'THEN excluded.duration_ms ELSE media_items.duration_ms END, '
        'width = excluded.width, height = excluded.height, '
        'video_codec = excluded.video_codec, '
        'audio_codec = excluded.audio_codec, album = excluded.album, '
        'artist = excluded.artist, track_no = excluded.track_no, '
        'disc_no = excluded.disc_no, year = excluded.year, '
        'genre = excluded.genre, poster_path = excluded.poster_path, '
        'fingerprint = excluded.fingerprint, missing_at = NULL',
        <Object?>[
          item.id,
          item.libraryId,
          item.path,
          item.docId,
          item.title,
          item.kind,
          item.ext,
          item.size,
          item.mtimeMs,
          item.durationMs,
          item.width,
          item.height,
          item.videoCodec,
          item.audioCodec,
          item.album,
          item.artist,
          item.trackNo,
          item.discNo,
          item.year,
          item.genre,
          item.posterPath,
          item.fingerprint,
          item.addedAtUnix,
          item.missingAtUnix,
        ],
      );
    }
    // 原生 SQL 不经过 drift 的表更新通知，手动通知 watch 流。
    db.notifyUpdates(<TableUpdate>{
      TableUpdate.onTable(db.mediaItems),
      TableUpdate.onTable(db.progressEntries),
      TableUpdate.onTable(db.favorites),
      TableUpdate.onTable(db.playlistItems),
      TableUpdate.onTable(db.historyEntries),
    });
  });
}

/// 媒体 id 迁移（Dart 回退版，与 Rust `migrate_media_id_tx` 同语义）：
/// 改主键并把进度/收藏/播放列表/历史引用一并改指；新 id 已存在时
/// 合并后删旧行（进度保留较新一条，收藏保留新行已有的）。
/// 必须在事务内调用。
Future<void> migrateMediaIdDart(
  HazeDatabase db,
  String oldId,
  String newId,
) async {
  if (oldId == newId) return;
  final MediaItem? legacy = await (db.select(
    db.mediaItems,
  )..where((MediaItems t) => t.id.equals(oldId))).getSingleOrNull();
  if (legacy == null) return;
  final MediaItem? existing = await (db.select(
    db.mediaItems,
  )..where((MediaItems t) => t.id.equals(newId))).getSingleOrNull();
  await db.customStatement('PRAGMA defer_foreign_keys = ON');
  if (existing == null) {
    await db.customUpdate(
      'UPDATE media_items SET id = ? WHERE id = ?',
      variables: <Variable<Object>>[
        Variable<String>(newId),
        Variable<String>(oldId),
      ],
      updates: <TableInfo<Table, Object?>>{db.mediaItems},
    );
  } else {
    final ProgressEntry? legacyProgress = await (db.select(
      db.progressEntries,
    )..where((ProgressEntries t) => t.mediaId.equals(oldId))).getSingleOrNull();
    final ProgressEntry? newProgress = await (db.select(
      db.progressEntries,
    )..where((ProgressEntries t) => t.mediaId.equals(newId))).getSingleOrNull();
    if (legacyProgress != null && newProgress != null) {
      final String dropId =
          legacyProgress.updatedAt.isAfter(newProgress.updatedAt)
          ? newId
          : oldId;
      await (db.delete(
        db.progressEntries,
      )..where((ProgressEntries t) => t.mediaId.equals(dropId))).go();
    }
    final Favorite? newFavorite = await (db.select(
      db.favorites,
    )..where((Favorites t) => t.mediaId.equals(newId))).getSingleOrNull();
    if (newFavorite != null) {
      await (db.delete(
        db.favorites,
      )..where((Favorites t) => t.mediaId.equals(oldId))).go();
    }
  }
  for (final String table in const <String>[
    'progress_entries',
    'favorites',
    'playlist_items',
    'history_entries',
  ]) {
    await db.customUpdate(
      'UPDATE $table SET media_id = ? WHERE media_id = ?',
      variables: <Variable<Object>>[
        Variable<String>(newId),
        Variable<String>(oldId),
      ],
      updates: <TableInfo<Table, Object?>>{
        db.progressEntries,
        db.favorites,
        db.playlistItems,
        db.historyEntries,
      },
    );
  }
  if (existing != null) {
    await (db.delete(
      db.mediaItems,
    )..where((MediaItems t) => t.id.equals(oldId))).go();
  }
}
