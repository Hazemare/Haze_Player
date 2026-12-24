import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/core/rust_core.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/db/rust_db.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/repo/discover_repo.dart';
import 'package:haze/data/repo/favorites_repo.dart';
import 'package:haze/data/repo/media_repo.dart';
import 'package:haze/data/repo/playlist_repo.dart';
import 'package:haze/data/repo/progress_repo.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/platform/media_store_channel.dart';
import 'package:haze/platform/storage_channel.dart';
import 'package:haze/src/rust/frb_generated.dart';

/// Rust 数据库真实集成验证（阶段4）：drift 建存量库文件 →
/// 开关开、repo 写走真实 Rust haze-db（同一文件）→ drift 读回。
///
/// 需要主机版 libhaze_bridge.so（`cargo build -p haze-bridge`），
/// 通过环境变量 HAZE_RUST_BRIDGE_SO 指定路径；未设时跳过，
/// 不影响无 Rust 工具链的 CI：
///   HAZE_RUST_BRIDGE_SO=../rust/target/debug/libhaze_bridge.so \
///     flutter test test/rust_db_integration_test.dart
void main() {
  final String? soPath = Platform.environment['HAZE_RUST_BRIDGE_SO'];

  test(
    'drift 存量库 → Rust repo 写 → drift 读回（同一文件）',
    () async {
      await RustLib.init(
        externalLibrary: ExternalLibrary.open(soPath!),
      );
      expect(await RustCore.ensureInitialized(), isTrue);

      final Directory dir =
          await Directory.systemTemp.createTemp('haze-rust-db-it');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/haze.sqlite');
      final HazeDatabase db = HazeDatabase(NativeDatabase(file));
      addTearDown(db.close);

      // drift 建库并写入存量数据（模拟用户现有库）。
      await db.into(db.sources).insert(SourcesCompanion.insert(
            id: 'src-device',
            kind: SourceKind.device,
            name: '本机媒体',
            createdAt: DateTime(2026),
          ));
      await db.into(db.libraries).insert(LibrariesCompanion.insert(
            id: 'lib-device',
            sourceId: 'src-device',
            rootPath: '/',
            displayName: '本机媒体',
          ));
      // 旧格式发现 id（bug 1 存量）+ 进度。
      await db.into(db.mediaItems).insert(MediaItemsCompanion.insert(
            id: 'dev-7',
            libraryId: 'lib-device',
            path: '/a.mp3',
            docId: const Value<String>('content://media/7'),
            title: 'a',
            kind: MediaKind.audio,
            ext: 'mp3',
            size: 10,
            mtimeMs: 1700000000000,
            durationMs: const Value<int>(180000),
            fingerprint: 'media-store:audio:7',
            addedAt: DateTime(2025, 1, 1),
          ));
      await db.into(db.progressEntries).insert(
            ProgressEntriesCompanion.insert(
              mediaId: 'dev-7',
              positionMs: 60000,
              durationMs: 180000,
              updatedAt: DateTime(2026),
            ),
          );
      await db.into(db.favorites).insert(FavoritesCompanion.insert(
            mediaId: 'dev-7',
            addedAt: DateTime(2026),
          ));

      // 开实验开关：写走 Rust，同一文件。
      RustDb.enabled = true;
      RustDb.backendOverride = null;
      RustDb.pathOverride = file.path;
      addTearDown(() {
        RustDb.enabled = false;
        RustDb.pathOverride = null;
      });

      // 发现同步走 Rust：旧 id 迁移、进度/收藏保留、addedAt 不刷新。
      final DiscoverRepository discover = DiscoverRepository(
        db,
        queryMedia: (MediaKind kind) async => kind == MediaKind.audio
            ? <DeviceMediaFile>[
                const DeviceMediaFile(
                  id: '7',
                  uri: 'content://media/7',
                  name: 'a.mp3',
                  path: '/a.mp3',
                  size: 10,
                  durationMs: 180000,
                  mime: 'audio/mpeg',
                  modifiedMs: 1700000000000,
                  kind: MediaKind.audio,
                ),
              ]
            : const <DeviceMediaFile>[],
        statMedia: (String uri) async => 10,
      );
      await discover.sync(grantedKinds: <MediaKind>{MediaKind.audio});
      final MediaItem? migrated = await (db.select(db.mediaItems)
            ..where((MediaItems t) => t.id.equals('dev-audio-7')))
          .getSingleOrNull();
      expect(migrated, isNotNull);
      expect(migrated!.addedAt, DateTime(2025, 1, 1));
      final ProgressEntry? progress = await (db.select(db.progressEntries)
            ..where(
                (ProgressEntries t) => t.mediaId.equals('dev-audio-7')))
          .getSingleOrNull();
      expect(progress?.positionMs, 60000);
      expect(await FavoritesRepository(db).isFavorite('dev-audio-7'), isTrue);

      // 进度保存走 Rust，drift 读回新值。
      await ProgressRepository(db).save(
        mediaId: 'dev-audio-7',
        position: const Duration(seconds: 90),
        duration: const Duration(seconds: 180),
        completed: false,
      );
      final ProgressEntry? saved = await (db.select(db.progressEntries)
            ..where(
                (ProgressEntries t) => t.mediaId.equals('dev-audio-7')))
          .getSingleOrNull();
      expect(saved?.positionMs, 90000);
      expect(
          (await ProgressRepository(db).of('dev-audio-7'))?.positionMs, 90000);

      // 收藏切换、播放列表、历史走 Rust。
      expect(await FavoritesRepository(db).toggle('dev-audio-7'), isFalse);
      expect(await db.select(db.favorites).get(), isEmpty);
      final PlaylistRepository playlists = PlaylistRepository(db);
      final String playlistId = await playlists.create('最爱');
      await playlists.addItems(playlistId, <String>['dev-audio-7']);
      expect(await db.select(db.playlists).get(), hasLength(1));
      expect(await db.select(db.playlistItems).get(), hasLength(1));
      await ProgressRepository(db).recordHistory('dev-audio-7');
      expect(await db.select(db.historyEntries).get(), hasLength(1));

      // 重复导入同一文件夹走 Rust 去重。
      const PickedTree tree =
          PickedTree(uri: 'tree://music', name: '音乐', documentId: 'root1');
      final LibraryView first =
          await addLocalFolder(db, tree, rootDocumentId: 'root1');
      final LibraryView second =
          await addLocalFolder(db, tree, rootDocumentId: 'root1');
      expect(second.id, first.id);

      // 结构未被 Rust 改动：schema 版本仍为 1。
      final QueryRow versionRow =
          await db.customSelect('PRAGMA user_version').getSingle();
      expect(versionRow.read<int>('user_version'), 1);
    },
    skip: soPath == null
        ? '未设 HAZE_RUST_BRIDGE_SO，跳过真实 Rust 集成验证'
        : false,
  );
}
