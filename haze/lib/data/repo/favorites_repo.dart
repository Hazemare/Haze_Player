import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/rust_core.dart';
import '../../domain/library_rules.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../db/rust_db.dart';
import '../models/media_entry.dart';
import 'media_entry_mapper.dart';

/// 收藏：`favorites` 表早已建好，本批补齐仓库与 UI 接入。
class FavoritesRepository {
  FavoritesRepository(this._db);

  final HazeDatabase _db;

  Stream<List<MediaEntry>> watchFavorites() {
    final JoinedSelectStatement<HasResultSet, dynamic> q =
        _db.select(_db.favorites).join(<Join<HasResultSet, dynamic>>[
            innerJoin(
              _db.mediaItems,
              _db.mediaItems.id.equalsExp(_db.favorites.mediaId),
            ),
            ...mediaEntryJoins(_db),
          ])
          ..where(_db.mediaItems.missingAt.isNull())
          ..where(_db.libraries.visible.equals(true))
          ..orderBy(<OrderingTerm>[OrderingTerm.desc(_db.favorites.addedAt)]);
    return q.watch().map(
      (List<TypedResult> rows) => rows
          .map((TypedResult r) => mapMediaEntryRow(_db, r))
          .toList(growable: false),
    );
  }

  Stream<Set<String>> watchFavoriteIds() {
    return _db
        .select(_db.favorites)
        .watch()
        .map(
          (List<Favorite> rows) => <String>{
            for (final Favorite r in rows) r.mediaId,
          },
        );
  }

  Future<bool> isFavorite(String mediaId) async {
    final bool? rust = await RustDb.tryRead(
      (RustDbBackend backend, String path) => backend.favoriteIs(path, mediaId),
      label: '读取收藏',
    );
    if (rust != null) return rust;
    final Favorite? row =
        await (_db.select(_db.favorites)
              ..where(($FavoritesTable t) => t.mediaId.equals(mediaId)))
            .getSingleOrNull();
    return row != null;
  }

  /// 切换收藏，返回切换后的状态。
  Future<bool> toggle(String mediaId) async {
    // 阶段4：开关开时 Rust 原子切换（单事务读+写），失败回退下面。
    bool? rustResult;
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.favorites)},
      (RustDbBackend backend, String path) async {
        rustResult = await backend.favoriteToggle(
          path,
          mediaId,
          RustDb.unixSeconds(DateTime.now()),
        );
      },
      label: '切换收藏',
    );
    if (viaRust && rustResult != null) return rustResult!;
    // 切换决策走 Rust 纯函数，Dart 同语义回退。
    final bool current = await isFavorite(mediaId);
    final bool next =
        RustCore.toggleFavorite(current) ?? toggleFavoriteDart(current);
    if (!next) {
      await (_db.delete(
        _db.favorites,
      )..where(($FavoritesTable t) => t.mediaId.equals(mediaId))).go();
      return false;
    }
    await _db
        .into(_db.favorites)
        .insert(
          FavoritesCompanion.insert(mediaId: mediaId, addedAt: DateTime.now()),
          mode: InsertMode.insertOrIgnore,
        );
    return true;
  }
}

final favoritesRepositoryProvider = Provider<FavoritesRepository>((Ref ref) {
  return FavoritesRepository(ref.watch(databaseProvider));
});

final favoritesProvider = StreamProvider<List<MediaEntry>>((Ref ref) {
  return ref.watch(favoritesRepositoryProvider).watchFavorites();
});

final favoriteIdsProvider = StreamProvider<Set<String>>((Ref ref) {
  return ref.watch(favoritesRepositoryProvider).watchFavoriteIds();
});
