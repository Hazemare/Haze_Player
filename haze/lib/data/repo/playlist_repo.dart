import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/rust_core.dart';
import '../../domain/library_rules.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../db/rust_db.dart';

/// 播放列表的增删改与排序。
///
/// 排序不依赖数据库约束，而是每次重排后把整张列表的 position 重写一遍（在事务里）。
/// 用 `position` 唯一约束会逼着每次拖动都跑一遍临时偏移，收益不值得。
class PlaylistRepository {
  PlaylistRepository(this._db);

  final HazeDatabase _db;

  static const Uuid _uuid = Uuid();

  Set<TableUpdate> get _updates => <TableUpdate>{
    TableUpdate.onTable(_db.playlists),
    TableUpdate.onTable(_db.playlistItems),
  };

  Stream<List<Playlist>> watchAll() {
    return (_db.select(_db.playlists)
          ..orderBy(<OrderingTerm Function($PlaylistsTable)>[
            (Playlists t) => OrderingTerm.asc(t.sortOrder),
            (Playlists t) => OrderingTerm.asc(t.createdAt),
          ]))
        .watch();
  }

  Future<String> create(String name) async {
    final DateTime now = DateTime.now();
    final String id = _uuid.v4();
    final bool viaRust = await RustDb.tryWrite(
      _db,
      _updates,
      (RustDbBackend backend, String path) =>
          backend.playlistCreate(path, id, name, RustDb.unixSeconds(now)),
      label: '新建播放列表',
    );
    if (viaRust) return id;
    final int count = await _count();
    await _db
        .into(_db.playlists)
        .insert(
          PlaylistsCompanion.insert(
            id: id,
            name: name,
            sortOrder: Value<int>(count),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  Future<void> rename(String id, String name) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      _updates,
      (RustDbBackend backend, String path) => backend.playlistRename(
        path,
        id,
        name,
        RustDb.unixSeconds(DateTime.now()),
      ),
      label: '重命名播放列表',
    );
    if (viaRust) return;
    await (_db.update(
      _db.playlists,
    )..where((Playlists t) => t.id.equals(id))).write(
      PlaylistsCompanion(
        name: Value<String>(name),
        updatedAt: Value<DateTime>(DateTime.now()),
      ),
    );
  }

  Future<void> delete(String id) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      _updates,
      (RustDbBackend backend, String path) => backend.playlistDelete(path, id),
      label: '删除播放列表',
    );
    if (viaRust) return;
    await (_db.delete(
      _db.playlists,
    )..where((Playlists t) => t.id.equals(id))).go();
  }

  Future<void> addItems(String playlistId, List<String> mediaIds) async {
    if (mediaIds.isEmpty) return;
    final List<String> itemIds = <String>[
      for (int i = 0; i < mediaIds.length; i++) _uuid.v4(),
    ];
    final bool viaRust = await RustDb.tryWrite(
      _db,
      _updates,
      (RustDbBackend backend, String path) => backend.playlistAddItems(
        path,
        playlistId,
        itemIds,
        mediaIds,
        RustDb.unixSeconds(DateTime.now()),
      ),
      label: '添加播放列表条目',
    );
    if (viaRust) return;
    await _db.transaction(() async {
      final int base = await _nextPosition(playlistId);
      final DateTime now = DateTime.now();
      final List<PlaylistItemsCompanion> rows = <PlaylistItemsCompanion>[];
      for (int i = 0; i < mediaIds.length; i++) {
        rows.add(
          PlaylistItemsCompanion.insert(
            id: itemIds[i],
            playlistId: playlistId,
            mediaId: mediaIds[i],
            position: base + i,
            addedAt: now,
          ),
        );
      }
      await _db.batch((Batch b) => b.insertAll(_db.playlistItems, rows));
      await _touch(playlistId);
    });
  }

  Future<void> removeItem(String itemId, String playlistId) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      _updates,
      (RustDbBackend backend, String path) => backend.playlistRemoveItem(
        path,
        itemId,
        playlistId,
        RustDb.unixSeconds(DateTime.now()),
      ),
      label: '移除播放列表条目',
    );
    if (viaRust) return;
    await (_db.delete(
      _db.playlistItems,
    )..where((PlaylistItems t) => t.id.equals(itemId))).go();
    await _compact(playlistId);
    await _touch(playlistId);
  }

  /// 按给定的条目顺序整体重排。
  ///
  /// 先校验新顺序是现有条目 id 的排列（Rust 纯决策优先，Dart
  /// 同语义回退）：传错（丢条目/重复/混入别表 id）直接拒绝不写，
  /// 返回 false，避免把 position 写乱。
  Future<bool> reorder(String playlistId, List<String> orderedItemIds) async {
    // 开关开时 Rust 校验+重排单事务完成；返回 false 是校验拒绝
    // （不是失败），不能再回退 Dart 重做一遍。
    bool? rustResult;
    final bool viaRust = await RustDb.tryWrite(_db, _updates, (
      RustDbBackend backend,
      String path,
    ) async {
      rustResult = await backend.playlistReorder(
        path,
        playlistId,
        orderedItemIds,
        RustDb.unixSeconds(DateTime.now()),
      );
    }, label: '重排播放列表');
    if (viaRust && rustResult != null) return rustResult!;
    final List<PlaylistItem> existing = await (_db.select(
      _db.playlistItems,
    )..where((PlaylistItems t) => t.playlistId.equals(playlistId))).get();
    final List<String> existingIds = <String>[
      for (final PlaylistItem item in existing) item.id,
    ];
    final bool valid =
        RustCore.isValidReorder(existingIds, orderedItemIds) ??
        isValidReorderDart(existingIds, orderedItemIds);
    if (!valid) return false;
    await _db.transaction(() async {
      for (int i = 0; i < orderedItemIds.length; i++) {
        await (_db.update(_db.playlistItems)
              ..where((PlaylistItems t) => t.id.equals(orderedItemIds[i])))
            .write(PlaylistItemsCompanion(position: Value<int>(i)));
      }
      await _touch(playlistId);
    });
    return true;
  }

  Future<List<String>> quickAddTargets() async {
    final List<Playlist> all = await _db.select(_db.playlists).get();
    return <String>[for (final Playlist p in all) p.id];
  }

  Future<int> _count() async {
    final int? c = await _db
        .customSelect('SELECT COUNT(*) AS c FROM playlists')
        .map((QueryRow r) => r.read<int>('c'))
        .getSingleOrNull();
    return c ?? 0;
  }

  Future<int> _nextPosition(String playlistId) async {
    final QueryRow? row = await _db
        .customSelect(
          'SELECT COALESCE(MAX(position), -1) AS m FROM playlist_items WHERE playlist_id = ?',
          variables: <Variable<Object>>[Variable<String>(playlistId)],
        )
        .getSingleOrNull();
    return (row?.read<int>('m') ?? -1) + 1;
  }

  Future<void> _compact(String playlistId) async {
    final List<PlaylistItem> items =
        await (_db.select(_db.playlistItems)
              ..where((PlaylistItems t) => t.playlistId.equals(playlistId))
              ..orderBy(<OrderingTerm Function($PlaylistItemsTable)>[
                (PlaylistItems t) => OrderingTerm.asc(t.position),
              ]))
            .get();
    for (int i = 0; i < items.length; i++) {
      if (items[i].position == i) continue;
      await (_db.update(_db.playlistItems)
            ..where((PlaylistItems t) => t.id.equals(items[i].id)))
          .write(PlaylistItemsCompanion(position: Value<int>(i)));
    }
  }

  Future<void> _touch(String playlistId) async {
    await (_db.update(_db.playlists)
          ..where((Playlists t) => t.id.equals(playlistId)))
        .write(PlaylistsCompanion(updatedAt: Value<DateTime>(DateTime.now())));
  }
}

final playlistRepositoryProvider = Provider<PlaylistRepository>((Ref ref) {
  return PlaylistRepository(ref.watch(databaseProvider));
});

final playlistsProvider = StreamProvider<List<Playlist>>((Ref ref) {
  return ref.watch(playlistRepositoryProvider).watchAll();
});
