import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../db/database.dart';
import '../db/db_provider.dart';

/// 播放列表的增删改与排序。
///
/// 排序不依赖数据库约束，而是每次重排后把整张列表的 position 重写一遍（在事务里）。
/// 用 `position` 唯一约束会逼着每次拖动都跑一遍临时偏移，收益不值得。
class PlaylistRepository {
  PlaylistRepository(this._db);

  final HazeDatabase _db;

  static const Uuid _uuid = Uuid();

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
    final int count = await _count();
    final String id = _uuid.v4();
    await _db.into(_db.playlists).insert(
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
    await (_db.update(_db.playlists)..where((Playlists t) => t.id.equals(id))).write(
      PlaylistsCompanion(name: Value<String>(name), updatedAt: Value<DateTime>(DateTime.now())),
    );
  }

  Future<void> delete(String id) async {
    await (_db.delete(_db.playlists)..where((Playlists t) => t.id.equals(id))).go();
  }

  Future<void> addItems(String playlistId, List<String> mediaIds) async {
    if (mediaIds.isEmpty) return;
    await _db.transaction(() async {
      final int base = await _nextPosition(playlistId);
      final DateTime now = DateTime.now();
      final List<PlaylistItemsCompanion> rows = <PlaylistItemsCompanion>[];
      for (int i = 0; i < mediaIds.length; i++) {
        rows.add(
          PlaylistItemsCompanion.insert(
            id: _uuid.v4(),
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
    await (_db.delete(_db.playlistItems)..where((PlaylistItems t) => t.id.equals(itemId))).go();
    await _compact(playlistId);
    await _touch(playlistId);
  }

  /// 按给定的条目顺序整体重排。
  Future<void> reorder(String playlistId, List<String> orderedItemIds) async {
    await _db.transaction(() async {
      for (int i = 0; i < orderedItemIds.length; i++) {
        await (_db.update(_db.playlistItems)
              ..where((PlaylistItems t) => t.id.equals(orderedItemIds[i])))
            .write(PlaylistItemsCompanion(position: Value<int>(i)));
      }
      await _touch(playlistId);
    });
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
    final List<PlaylistItem> items = await (_db.select(_db.playlistItems)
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
    await (_db.update(_db.playlists)..where((Playlists t) => t.id.equals(playlistId))).write(
      PlaylistsCompanion(updatedAt: Value<DateTime>(DateTime.now())),
    );
  }
}

final playlistRepositoryProvider = Provider<PlaylistRepository>((Ref ref) {
  return PlaylistRepository(ref.watch(databaseProvider));
});

final playlistsProvider = StreamProvider<List<Playlist>>((Ref ref) {
  return ref.watch(playlistRepositoryProvider).watchAll();
});
