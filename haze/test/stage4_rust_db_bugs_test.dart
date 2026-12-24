import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/db/rust_db.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/repo/discover_repo.dart';
import 'package:haze/data/repo/favorites_repo.dart';
import 'package:haze/data/repo/media_repo.dart';
import 'package:haze/data/repo/playlist_repo.dart';
import 'package:haze/data/repo/progress_repo.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/domain/library_rules.dart';
import 'package:haze/gateway/local_gateway.dart';
import 'package:haze/platform/media_store_channel.dart';
import 'package:haze/platform/storage_channel.dart';
import 'package:haze/player/player_engine.dart';
import 'package:haze/player/resume_policy.dart';
import 'package:haze/source/local/audio_tag_reader.dart';
import 'package:haze/source/local/folder_scanner.dart';
import 'package:haze/src/rust/api.dart' as rust_api;

/// 阶段4 回归：Rust 数据库 repo 切换路由 + 中低危 bug 7/8/9/12/13/
/// 14/15/16/17/18/19/20/21 的 Dart 侧修复。
/// Rust 侧同语义由 cargo test 锁定（haze-db/haze-core）。

/// 记录调用的假 Rust backend：可配置返回值与失败。
class FakeRustDbBackend implements RustDbBackend {
  final List<String> calls = <String>[];
  bool fail = false;
  bool favoriteToggleResult = true;
  bool playlistReorderResult = true;
  bool renameSafResult = true;

  void _record(String name) {
    calls.add(name);
    if (fail) throw StateError('fake rust failure');
  }

  @override
  Future<void> progressSave(String path, String mediaId, int positionMs,
      int durationMs, bool completed, int updatedAtUnix) async {
    _record('progressSave:$mediaId:$positionMs');
  }

  @override
  Future<rust_api.DbProgress?> progressGet(String path, String mediaId) async {
    _record('progressGet:$mediaId');
    return rust_api.DbProgress(
      mediaId: mediaId,
      positionMs: 42000,
      durationMs: 180000,
      completed: false,
      updatedAtUnix: 1700000000,
    );
  }

  @override
  Future<void> progressClear(String path, String mediaId) async =>
      _record('progressClear');

  @override
  Future<void> historyAdd(
          String path, String mediaId, int playedAtUnix, int limit) async =>
      _record('historyAdd:$limit');

  @override
  Future<bool> favoriteToggle(String path, String mediaId, int nowUnix) async {
    _record('favoriteToggle');
    return favoriteToggleResult;
  }

  @override
  Future<bool> favoriteIs(String path, String mediaId) async {
    _record('favoriteIs');
    return true;
  }

  @override
  Future<void> playlistCreate(
          String path, String id, String name, int nowUnix) async =>
      _record('playlistCreate:$name');

  @override
  Future<void> playlistRename(
          String path, String id, String name, int nowUnix) async =>
      _record('playlistRename');

  @override
  Future<void> playlistDelete(String path, String id) async =>
      _record('playlistDelete');

  @override
  Future<void> playlistAddItems(String path, String playlistId,
          List<String> itemIds, List<String> mediaIds, int nowUnix) async =>
      _record('playlistAddItems:${mediaIds.length}');

  @override
  Future<void> playlistRemoveItem(
          String path, String itemId, String playlistId, int nowUnix) async =>
      _record('playlistRemoveItem');

  @override
  Future<bool> playlistReorder(String path, String playlistId,
      List<String> itemIds, int nowUnix) async {
    _record('playlistReorder');
    return playlistReorderResult;
  }

  @override
  Future<void> mediaUpsert(
          String path, List<rust_api.DbMediaItem> items) async =>
      _record('mediaUpsert:${items.length}');

  @override
  Future<int> mediaMarkMissing(String path, String libraryId,
      List<String> aliveIds, List<int> grantedKinds, int nowUnix) async {
    _record('mediaMarkMissing');
    return 0;
  }

  @override
  Future<void> mediaUpdateMetadata(
      String path,
      String id,
      String title,
      String? artist,
      String? album,
      String? genre,
      int? year,
      int? trackNo,
      int? discNo) async => _record('mediaUpdateMetadata');

  @override
  Future<void> mediaUpdateTags(
      String path,
      String id,
      String? title,
      String? album,
      String? artist,
      String? genre,
      int? year,
      int? trackNo,
      int durationMs) async => _record('mediaUpdateTags');

  @override
  Future<void> mediaDelete(String path, String id) async =>
      _record('mediaDelete');

  @override
  Future<bool> mediaRenameSaf(String path, String oldId, String newId,
      String newPath, String? newDocId, String newTitle) async {
    _record('mediaRenameSaf');
    return renameSafResult;
  }

  @override
  Future<void> mediaRenameDevice(
          String path, String id, String newPath, String newTitle) async =>
      _record('mediaRenameDevice');

  @override
  Future<void> sourceUpdateTree(
          String path, String sourceId, String treeUri, String optionsJson) async =>
      _record('sourceUpdateTree');

  @override
  Future<rust_api.DbLibraryRef> addLocalFolder(
      String path,
      String sourceId,
      String libraryId,
      String name,
      String treeUri,
      String optionsJson,
      int nowUnix) async {
    _record('addLocalFolder');
    return rust_api.DbLibraryRef(
      id: 'lib-rust',
      sourceId: 'src-rust',
      name: name,
      rootPath: treeUri,
      sourceName: name,
      endpoint: treeUri,
      itemCount: 3,
      lastScanAtUnix: null,
      created: false,
    );
  }

  @override
  Future<int> libraryUpdateStats(
      String path, String libraryId, int nowUnix) async {
    _record('libraryUpdateStats');
    return 0;
  }

  @override
  Future<void> ensureDeviceLibrary(String path, int nowUnix) async =>
      _record('ensureDeviceLibrary');

  @override
  Future<int> discoverSync(
      String path,
      List<rust_api.DbMediaItem> items,
      List<String> legacyIds,
      List<int> grantedKinds,
      int nowUnix) async {
    _record('discoverSync:${items.length}:${legacyIds.length}');
    return items.length;
  }
}

void main() {
  late HazeDatabase db;
  late FakeRustDbBackend fake;

  Future<void> seedLibrary({bool visible = true}) async {
    await db.into(db.sources).insert(SourcesCompanion.insert(
          id: 'src-1',
          kind: SourceKind.localFolder,
          name: '本地',
          endpoint: const Value<String>('tree://1'),
          createdAt: DateTime(2026),
        ));
    await db.into(db.libraries).insert(LibrariesCompanion.insert(
          id: 'lib-1',
          sourceId: 'src-1',
          rootPath: 'tree://1',
          displayName: '本地',
          visible: Value<bool>(visible),
        ));
  }

  Future<void> seedMedia(
    String id, {
    String title = 'song',
    String path = 'song.mp3',
    DateTime? missingAt,
    DateTime? addedAt,
  }) async {
    await db.into(db.mediaItems).insert(MediaItemsCompanion.insert(
          id: id,
          libraryId: 'lib-1',
          path: path,
          title: title,
          kind: MediaKind.audio,
          ext: 'mp3',
          size: 1024,
          mtimeMs: 1700000000000,
          durationMs: const Value<int>(180000),
          fingerprint: 'fp-$id',
          addedAt: addedAt ?? DateTime(2026),
          missingAt: Value<DateTime?>(missingAt),
        ));
  }

  setUp(() {
    db = HazeDatabase(NativeDatabase.memory());
    fake = FakeRustDbBackend();
    RustDb.enabled = false;
    RustDb.backendOverride = null;
    RustDb.pathOverride = '/tmp/fake-haze.sqlite';
  });

  tearDown(() async {
    RustDb.enabled = false;
    RustDb.backendOverride = null;
    RustDb.pathOverride = null;
    await db.close();
  });

  void enableRust() {
    RustDb.enabled = true;
    RustDb.backendOverride = fake;
  }

  group('Rust 数据库 repo 切换路由', () {
    test('开关开：progress/favorite/playlist/media/discover 写走 Rust，drift 不写',
        () async {
      await seedLibrary();
      await seedMedia('m1');
      enableRust();

      final ProgressRepository progress = ProgressRepository(db);
      await progress.save(
        mediaId: 'm1',
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 180),
        completed: false,
      );
      await progress.recordHistory('m1');
      // 单一写入方：drift 侧没有被写（假 backend 不落库）。
      expect(await db.select(db.progressEntries).get(), isEmpty);
      expect(await db.select(db.historyEntries).get(), isEmpty);
      // 读也走 Rust。
      final ProgressEntry? row = await progress.of('m1');
      expect(row?.positionMs, 42000);

      final FavoritesRepository favorites = FavoritesRepository(db);
      expect(await favorites.toggle('m1'), isTrue);
      expect(await db.select(db.favorites).get(), isEmpty);

      final PlaylistRepository playlists = PlaylistRepository(db);
      final String playlistId = await playlists.create('最爱');
      await playlists.addItems(playlistId, <String>['m1']);
      fake.playlistReorderResult = false;
      // Rust 校验拒绝（false）不是失败，不得回退 Dart 重做。
      expect(await playlists.reorder(playlistId, <String>['x']), isFalse);
      expect(await db.select(db.playlists).get(), isEmpty);
      expect(await db.select(db.playlistItems).get(), isEmpty);

      final MediaRepository media = MediaRepository(db);
      await media.upsertScanned(<MediaItemsCompanion>[
        MediaItemsCompanion.insert(
          id: 'm2',
          libraryId: 'lib-1',
          path: 'b.mp3',
          title: 'b',
          kind: MediaKind.audio,
          ext: 'mp3',
          size: 1,
          mtimeMs: 1,
          fingerprint: 'fp',
          addedAt: DateTime(2026),
        ),
      ]);
      expect(
        await (db.select(db.mediaItems)
              ..where((MediaItems t) => t.id.equals('m2')))
            .getSingleOrNull(),
        isNull,
      );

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
                  durationMs: 1000,
                  mime: 'audio/mpeg',
                  modifiedMs: 1700000000000,
                  kind: MediaKind.audio,
                ),
              ]
            : const <DeviceMediaFile>[],
        statMedia: (String uri) async => 10,
      );
      final SyncResult result = await discover.sync();
      expect(result.total, 1);

      expect(
        fake.calls,
        containsAll(<String>[
          'progressSave:m1:30000',
          'historyAdd:1000',
          'progressGet:m1',
          'favoriteToggle',
          'playlistCreate:最爱',
          'playlistAddItems:1',
          'playlistReorder',
          'mediaUpsert:1',
          'discoverSync:1:1',
        ]),
      );
    });

    test('开关开但 Rust 失败：回退 Dart 路径且数据落库', () async {
      await seedLibrary();
      await seedMedia('m1');
      enableRust();
      fake.fail = true;

      final ProgressRepository progress = ProgressRepository(db);
      await progress.save(
        mediaId: 'm1',
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 180),
        completed: false,
      );
      final ProgressEntry? row = await (db.select(db.progressEntries)
            ..where((ProgressEntries t) => t.mediaId.equals('m1')))
          .getSingleOrNull();
      expect(row?.positionMs, 30000);

      final FavoritesRepository favorites = FavoritesRepository(db);
      expect(await favorites.toggle('m1'), isTrue);
      expect(await db.select(db.favorites).get(), hasLength(1));
    });

    test('开关关：不碰 Rust backend，drift 正常写', () async {
      await seedLibrary();
      await seedMedia('m1');
      RustDb.backendOverride = fake; // enabled 仍为 false
      final ProgressRepository progress = ProgressRepository(db);
      await progress.save(
        mediaId: 'm1',
        position: const Duration(seconds: 5),
        duration: const Duration(seconds: 180),
        completed: false,
      );
      expect(fake.calls, isEmpty);
      expect(await db.select(db.progressEntries).get(), hasLength(1));
    });

    test('Rust 写后通知 drift 流刷新', () async {
      await seedLibrary();
      await seedMedia('m1');
      enableRust();
      final FavoritesRepository favorites = FavoritesRepository(db);
      final List<Set<String>> emissions = <Set<String>>[];
      final StreamSubscription<Set<String>> sub =
          favorites.watchFavoriteIds().listen(emissions.add);
      addTearDown(sub.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final int before = emissions.length;
      await favorites.toggle('m1');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(emissions.length, greaterThan(before));
    });
  });

  group('中低危 bug Dart 修复', () {
    test('bug12/16/4：upsert 保留 addedAt、清 missing、存量小写 id 迁移',
        () async {
      await seedLibrary();
      final DateTime added = DateTime(2025, 1, 1);
      await seedMedia(
        'lib-1::music/song.mp3',
        path: 'Music/Song.mp3',
        missingAt: DateTime(2026, 6, 1),
        addedAt: added,
      );
      await db.into(db.progressEntries).insert(
            ProgressEntriesCompanion.insert(
              mediaId: 'lib-1::music/song.mp3',
              positionMs: 5000,
              durationMs: 180000,
              updatedAt: DateTime(2026),
            ),
          );
      final MediaRepository media = MediaRepository(db);
      await media.upsertScanned(<MediaItemsCompanion>[
        MediaItemsCompanion.insert(
          id: MediaRepository.stableIdFor('lib-1', 'Music/Song.mp3'),
          libraryId: 'lib-1',
          path: 'Music/Song.mp3',
          title: 'Song',
          kind: MediaKind.audio,
          ext: 'mp3',
          size: 2048,
          mtimeMs: 1700000000000,
          // 标签没读到时长：0 不得覆盖已知时长。
          durationMs: const Value<int>(0),
          fingerprint: 'fp2',
          addedAt: DateTime(2026, 12, 1),
        ),
      ]);
      final MediaItem? migrated = await (db.select(db.mediaItems)
            ..where(
                (MediaItems t) => t.id.equals('lib-1::Music/Song.mp3')))
          .getSingleOrNull();
      expect(migrated, isNotNull);
      expect(migrated!.addedAt, added);
      expect(migrated.missingAt, isNull);
      expect(migrated.durationMs, 180000);
      expect(migrated.size, 2048);
      final ProgressEntry? progress = await (db.select(db.progressEntries)
            ..where((ProgressEntries t) =>
                t.mediaId.equals('lib-1::Music/Song.mp3')))
          .getSingleOrNull();
      expect(progress?.positionMs, 5000);
      // 大小写不同的同名文件是两条。
      expect(MediaRepository.stableIdFor('lib-1', 'A.mp3'),
          isNot(MediaRepository.stableIdFor('lib-1', 'a.mp3')));
    });

    test('bug13：重复导入同一文件夹复用已有库', () async {
      const PickedTree tree =
          PickedTree(uri: 'tree://music', name: '音乐', documentId: 'root1');
      final LibraryView first =
          await addLocalFolder(db, tree, rootDocumentId: 'root1');
      final LibraryView second =
          await addLocalFolder(db, tree, rootDocumentId: 'root1');
      expect(second.id, first.id);
      expect(second.sourceId, first.sourceId);
      expect(await db.select(db.sources).get(), hasLength(1));
      expect(await db.select(db.libraries).get(), hasLength(1));
    });

    test('bug14：最近播放/播放列表过滤 missing', () async {
      await seedLibrary();
      await seedMedia('gone', path: 'gone.mp3', missingAt: DateTime(2026));
      await seedMedia('alive', path: 'alive.mp3');
      for (final String id in <String>['gone', 'alive']) {
        await db.into(db.progressEntries).insert(
              ProgressEntriesCompanion.insert(
                mediaId: id,
                positionMs: 1000,
                durationMs: 180000,
                updatedAt: DateTime(2026),
              ),
            );
      }
      await db.into(db.playlists).insert(PlaylistsCompanion.insert(
            id: 'pl1',
            name: '列表',
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ));
      for (final (String, String) item in <(String, String)>[
        ('i1', 'gone'),
        ('i2', 'alive'),
      ]) {
        await db.into(db.playlistItems).insert(PlaylistItemsCompanion.insert(
              id: item.$1,
              playlistId: 'pl1',
              mediaId: item.$2,
              position: item.$1 == 'i1' ? 0 : 1,
              addedAt: DateTime(2026),
            ));
      }
      final MediaRepository media = MediaRepository(db);
      final List<MediaEntry> recent = await media.watchRecent().first;
      expect(recent.map((MediaEntry e) => e.id), <String>['alive']);
      final List<PlaylistEntry> entries =
          await media.watchPlaylistEntries('pl1').first;
      expect(entries.map((PlaylistEntry e) => e.media.id), <String>['alive']);
    });

    test('bug15：搜索 LIKE 转义 %/_', () async {
      await seedLibrary();
      await seedMedia('m1', title: 'a_b', path: 'a_b.mp3');
      await seedMedia('m2', title: 'axb', path: 'axb.mp3');
      await seedMedia('m3', title: 'a%b', path: 'a%b.mp3');
      final MediaRepository media = MediaRepository(db);
      final List<MediaEntry> underscore =
          await media.watchMedia(query: 'a_b').first;
      expect(underscore.map((MediaEntry e) => e.id), <String>['m1']);
      final List<MediaEntry> percent =
          await media.watchMedia(query: '%').first;
      expect(percent.map((MediaEntry e) => e.id), <String>['m3']);
      expect(escapeLikePattern(r'a_b%c\d'), r'a\_b\%c\\d');
    });

    test('bug17：MediaStore date_modified 秒转毫秒', () {
      final DeviceMediaFile? file = DeviceMediaFile.fromMap(<String, Object?>{
        'id': '7',
        'uri': 'content://media/7',
        'name': 'a.mp3',
        'path': '/a.mp3',
        'size': 10,
        'durationMs': 1000,
        'mime': 'audio/mpeg',
        'dateModified': 1700000000,
        'kind': 'audio',
      });
      expect(file?.modifiedMs, 1700000000000);
    });

    test('bug18：短音频不恒判完成', () {
      expect(
        ProgressRepository.isCompleted(
          position: const Duration(seconds: 5),
          duration: const Duration(seconds: 30),
          threshold: 0.95,
        ),
        isFalse,
      );
      expect(
        ProgressRepository.isCompleted(
          position: const Duration(seconds: 28),
          duration: const Duration(seconds: 30),
          threshold: 0.95,
        ),
        isTrue,
      );
      // 长片尾窗仍 60 秒。
      expect(
        ResumePolicy.isCompletedDart(
          position: const Duration(seconds: 550),
          duration: const Duration(seconds: 600),
          threshold: 0.95,
        ),
        isTrue,
      );
      // 落盘计划：短曲暂停不标完成、不清零位置。
      final ProgressSavePlan? plan = ResumePolicy.planSaveDart(
        position: const Duration(seconds: 5),
        duration: const Duration(seconds: 30),
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(plan?.completed, isFalse);
      expect(plan?.position, const Duration(seconds: 5));
    });

    test('bug19：队列不含条目时插队首，next 不跳过原队首', () {
      final ({List<String> queue, int index}) normalized =
          normalizePlayQueue<String>('x', <String>['a', 'b'], (String e) => e);
      expect(normalized.queue, <String>['x', 'a', 'b']);
      expect(normalized.index, 0);
      final ({List<String> queue, int index}) contained =
          normalizePlayQueue<String>('b', <String>['a', 'b'], (String e) => e);
      expect(contained.index, 1);
      final ({List<String> queue, int index}) single =
          normalizePlayQueue<String>('x', null, (String e) => e);
      expect(single.queue, <String>['x']);
    });

    test('bug7：打开代次只有最新有效', () {
      final OpenGeneration gate = OpenGeneration();
      final int first = gate.next();
      final int second = gate.next();
      expect(gate.isCurrent(first), isFalse);
      expect(gate.isCurrent(second), isTrue);
    });

    test('bug20：历史裁剪到上限', () async {
      await seedLibrary();
      await seedMedia('m1');
      await db.batch((Batch b) {
        b.insertAll(db.historyEntries, <HistoryEntriesCompanion>[
          for (int i = 0; i < ProgressRepository.historyLimit; i++)
            HistoryEntriesCompanion.insert(
              mediaId: 'm1',
              playedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i * 1000),
            ),
        ]);
      });
      await ProgressRepository(db).recordHistory('m1');
      final List<HistoryEntry> history =
          await db.select(db.historyEntries).get();
      expect(history, hasLength(ProgressRepository.historyLimit));
    });

    test('bug21：扫描标签有界并行；空目录完整扫描标 missing', () async {
      await seedLibrary();
      await seedMedia('lib-1::old.mp3', path: 'old.mp3');
      int concurrent = 0;
      int maxConcurrent = 0;
      final FolderScanner scanner = FolderScanner(
        MediaRepository(db),
        listChildren: (
            {required String treeUri, required String documentId}) async {
          if (documentId != 'root') return const <SafEntry>[];
          return <SafEntry>[
            for (int i = 0; i < 8; i++)
              SafEntry(
                documentId: 'doc$i',
                name: 'song$i.mp3',
                mime: 'audio/mpeg',
                isDir: false,
                size: 100,
                mtimeMs: 1700000000000,
              ),
          ];
        },
        readTags: (
            {required String treeUri, required String documentId}) async {
          concurrent++;
          maxConcurrent =
              concurrent > maxConcurrent ? concurrent : maxConcurrent;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          concurrent--;
          return const AudioTags(durationMs: 1000);
        },
      );
      final int written = await scanner.scan(
        libraryId: 'lib-1',
        treeUri: 'tree://1',
        rootDocumentId: 'root',
      );
      expect(written, 8);
      expect(maxConcurrent, greaterThan(1));
      expect(maxConcurrent, lessThanOrEqualTo(4));
      // old.mp3 这次没扫到且扫描完整：标 missing。
      final MediaItem? old = await (db.select(db.mediaItems)
            ..where((MediaItems t) => t.id.equals('lib-1::old.mp3')))
          .getSingleOrNull();
      expect(old?.missingAt, isNotNull);

      // 目录删空：完整扫描 0 写入也要把剩余条目标 missing。
      final FolderScanner emptyScanner = FolderScanner(
        MediaRepository(db),
        listChildren: (
                {required String treeUri, required String documentId}) async =>
            const <SafEntry>[],
        readTags: (
                {required String treeUri, required String documentId}) async =>
            null,
      );
      expect(
        await emptyScanner.scan(
            libraryId: 'lib-1', treeUri: 'tree://1', rootDocumentId: 'root'),
        0,
      );
      final List<MediaItem> alive = await (db.select(db.mediaItems)
            ..where((MediaItems t) => t.missingAt.isNull()))
          .get();
      expect(alive, isEmpty);
    });
  });

  group('网关 bug8/9', () {
    test('Range 解析：非法/越界判 unsatisfiable，格式错误忽略', () {
      expect(parseByteRange('bytes=0-99', 1000).kind, ByteRangeKind.range);
      expect(parseByteRange('bytes=100-', 1000).end, 999);
      expect(parseByteRange('bytes=-100', 1000).start, 900);
      expect(parseByteRange('bytes=0-99999', 1000).end, 999);
      expect(parseByteRange('bytes=100-50', 1000).kind,
          ByteRangeKind.unsatisfiable);
      expect(parseByteRange('bytes=-0', 1000).kind,
          ByteRangeKind.unsatisfiable);
      expect(parseByteRange('bytes=1000-', 1000).kind,
          ByteRangeKind.unsatisfiable);
      expect(parseByteRange('bytes=abc-def', 1000).kind,
          ByteRangeKind.ignore);
      expect(parseByteRange('items=0-1', 1000).kind, ByteRangeKind.ignore);
    });

    test('令牌脱敏', () {
      expect(
        redactGatewayToken(
            'Failed to open http://127.0.0.1:1234/s/0123456789abcdef0123456789abcdef/abc123'),
        'Failed to open http://127.0.0.1:1234/s/***/abc123',
      );
    });

    test('登记新播放源注销旧源；旧 URL 404、非法 Range 416、POST 405',
        () async {
      final LocalGateway gateway = LocalGateway.instance;
      final Uri first = await gateway.register(
          treeUri: 'tree://1', documentId: 'doc1', size: 1000, mime: 'audio/mpeg');
      final Uri second = await gateway.register(
          treeUri: 'tree://1', documentId: 'doc2', size: 1000, mime: 'audio/mpeg');
      expect(gateway.sourceCount, 1);

      final HttpClient client = HttpClient();
      addTearDown(client.close);
      Future<int> status(Uri uri, String method,
          {String? range}) async {
        final HttpClientRequest request =
            await client.openUrl(method, uri);
        if (range != null) request.headers.set('range', range);
        final HttpClientResponse response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }

      expect(await status(first, 'HEAD'), 404);
      expect(await status(second, 'HEAD'), 200);
      expect(await status(second, 'HEAD', range: 'bytes=100-50'), 416);
      expect(await status(second, 'HEAD', range: 'bytes=2000-'), 416);
      expect(await status(second, 'POST'), 405);
      gateway.unregisterPlayback();
      expect(gateway.sourceCount, 0);
      expect(await status(second, 'HEAD'), 404);
    });
  });
}
