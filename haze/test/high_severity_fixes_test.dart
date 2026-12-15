import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/repo/discover_repo.dart';
import 'package:haze/data/repo/media_repo.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/platform/media_store_channel.dart';
import 'package:haze/platform/storage_channel.dart';
import 'package:haze/player/player_engine.dart';
import 'package:haze/source/local/folder_scanner.dart';

/// 5 个高危 bug 修复的回归测试（2026-12-14）：
/// 1. 发现页音视频 MediaStore _ID 同号冲突
/// 2. 扫描取消/目录失败批量误标 missing
/// 3. 只授权一种媒体类型时另一种被误标 missing
/// 4. missingAt 永不清除
/// 5. 续播校正串歌（代次校验）

DeviceMediaFile deviceFile({
  required String id,
  required MediaKind kind,
  String? name,
}) {
  final String ext = kind == MediaKind.audio ? 'mp3' : 'mp4';
  final String fileName = name ?? 'file-$id.$ext';
  return DeviceMediaFile(
    id: id,
    uri: 'content://media/external/${kind.name}/media/$id',
    name: fileName,
    path: '/storage/emulated/0/${kind.name}/$fileName',
    size: 1024,
    durationMs: 60000,
    mime: kind == MediaKind.audio ? 'audio/mpeg' : 'video/mp4',
    modifiedMs: 1700000000,
    kind: kind,
  );
}

Future<void> insertMedia(
  HazeDatabase db, {
  required String id,
  required String libraryId,
  required MediaKind kind,
  String? path,
  DateTime? missingAt,
}) {
  return db
      .into(db.mediaItems)
      .insert(
        MediaItemsCompanion.insert(
          id: id,
          libraryId: libraryId,
          path: path ?? '/storage/$id',
          title: id,
          kind: kind,
          ext: kind == MediaKind.audio ? 'mp3' : 'mp4',
          size: 1024,
          mtimeMs: 1700000000,
          fingerprint: 'fp-$id',
          addedAt: DateTime(2026),
          missingAt: Value<DateTime?>(missingAt),
        ),
      );
}

Future<MediaItem?> mediaById(HazeDatabase db, String id) {
  return (db.select(
    db.mediaItems,
  )..where((MediaItems t) => t.id.equals(id))).getSingleOrNull();
}

void main() {
  late HazeDatabase db;

  setUp(() {
    db = HazeDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  group('发现页同步（bug 1/3/4）', () {
    DiscoverRepository repoWith(Map<MediaKind, List<DeviceMediaFile>> files) {
      return DiscoverRepository(
        db,
        queryMedia: (MediaKind kind) async =>
            files[kind] ?? const <DeviceMediaFile>[],
        statMedia: (String uri) async => 2048,
      );
    }

    test('bug1：音频与视频 _ID 同号不互相覆盖', () async {
      final DiscoverRepository repo = repoWith(
        <MediaKind, List<DeviceMediaFile>>{
          MediaKind.audio: <DeviceMediaFile>[
            deviceFile(id: '123', kind: MediaKind.audio, name: 'song.mp3'),
          ],
          MediaKind.video: <DeviceMediaFile>[
            deviceFile(id: '123', kind: MediaKind.video, name: 'movie.mp4'),
          ],
        },
      );

      final SyncResult result = await repo.sync();

      expect(result.total, 2);
      final MediaItem? audio = await mediaById(db, 'dev-audio-123');
      final MediaItem? video = await mediaById(db, 'dev-video-123');
      expect(audio, isNotNull);
      expect(video, isNotNull);
      expect(audio!.title, 'song');
      expect(video!.title, 'movie');
      expect(await mediaById(db, 'dev-123'), isNull);
    });

    test('bug1 存量：旧 dev-<id> 迁移到新 id，进度/收藏/列表/历史保留', () async {
      final DiscoverRepository repo = repoWith(
        <MediaKind, List<DeviceMediaFile>>{
          MediaKind.audio: <DeviceMediaFile>[
            deviceFile(id: '123', kind: MediaKind.audio, name: 'song.mp3'),
          ],
          MediaKind.video: <DeviceMediaFile>[
            deviceFile(id: '123', kind: MediaKind.video, name: 'movie.mp4'),
          ],
        },
      );
      await repo.ensureLibrary();
      // 旧版本留下的行：音频 123（视频同号当时被它覆盖，没进库）。
      await insertMedia(
        db,
        id: 'dev-123',
        libraryId: 'lib-device',
        kind: MediaKind.audio,
        path: '/storage/emulated/0/audio/song.mp3',
      );
      await db
          .into(db.progressEntries)
          .insert(
            ProgressEntriesCompanion.insert(
              mediaId: 'dev-123',
              positionMs: 42000,
              durationMs: 60000,
              updatedAt: DateTime(2026, 12),
            ),
          );
      await db
          .into(db.favorites)
          .insert(
            FavoritesCompanion.insert(
              mediaId: 'dev-123',
              addedAt: DateTime(2026, 12),
            ),
          );
      await db
          .into(db.playlists)
          .insert(
            PlaylistsCompanion.insert(
              id: 'pl-1',
              name: '我的列表',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          );
      await db
          .into(db.playlistItems)
          .insert(
            PlaylistItemsCompanion.insert(
              id: 'pli-1',
              playlistId: 'pl-1',
              mediaId: 'dev-123',
              position: 0,
              addedAt: DateTime(2026),
            ),
          );
      await db
          .into(db.historyEntries)
          .insert(
            HistoryEntriesCompanion.insert(
              mediaId: 'dev-123',
              playedAt: DateTime(2026, 12),
            ),
          );

      await repo.sync();

      expect(await mediaById(db, 'dev-123'), isNull);
      expect(await mediaById(db, 'dev-audio-123'), isNotNull);
      expect(await mediaById(db, 'dev-video-123'), isNotNull);
      final ProgressEntry? progress =
          await (db.select(db.progressEntries)..where(
                (ProgressEntries t) => t.mediaId.equals('dev-audio-123'),
              ))
              .getSingleOrNull();
      expect(progress?.positionMs, 42000);
      final List<Favorite> favorites = await db.select(db.favorites).get();
      expect(favorites.single.mediaId, 'dev-audio-123');
      final List<PlaylistItem> items = await db.select(db.playlistItems).get();
      expect(items.single.mediaId, 'dev-audio-123');
      final List<HistoryEntry> history = await db
          .select(db.historyEntries)
          .get();
      expect(history.single.mediaId, 'dev-audio-123');
    });

    test('bug3：只授权音频时视频条目不被标 missing', () async {
      final DiscoverRepository repo = repoWith(
        <MediaKind, List<DeviceMediaFile>>{
          MediaKind.audio: <DeviceMediaFile>[
            deviceFile(id: '1', kind: MediaKind.audio),
          ],
          // 未授权时原生查询返回空集；sync 根本不该查视频。
          MediaKind.video: const <DeviceMediaFile>[],
        },
      );
      await repo.ensureLibrary();
      await insertMedia(
        db,
        id: 'dev-video-9',
        libraryId: 'lib-device',
        kind: MediaKind.video,
      );

      await repo.sync(grantedKinds: const <MediaKind>{MediaKind.audio});

      final MediaItem? video = await mediaById(db, 'dev-video-9');
      expect(video, isNotNull);
      expect(video!.missingAt, isNull);
    });

    test('bug4：曾标 missing 的条目重扫后 missingAt 被清除', () async {
      final DiscoverRepository repo = repoWith(
        <MediaKind, List<DeviceMediaFile>>{
          MediaKind.audio: <DeviceMediaFile>[
            deviceFile(id: '7', kind: MediaKind.audio),
          ],
        },
      );
      await repo.ensureLibrary();
      await insertMedia(
        db,
        id: 'dev-audio-7',
        libraryId: 'lib-device',
        kind: MediaKind.audio,
        path: '/storage/emulated/0/audio/file-7.mp3',
        missingAt: DateTime(2026, 12),
      );

      await repo.sync(grantedKinds: const <MediaKind>{MediaKind.audio});

      final MediaItem? item = await mediaById(db, 'dev-audio-7');
      expect(item, isNotNull);
      expect(item!.missingAt, isNull);
    });
  });

  group('文件夹扫描（bug 2/4）', () {
    const String libraryId = 'lib-test';

    Future<void> seedLibrary() async {
      await db
          .into(db.sources)
          .insert(
            SourcesCompanion.insert(
              id: 'src-test',
              kind: SourceKind.localFolder,
              name: '测试',
              createdAt: DateTime(2026),
            ),
          );
      await db
          .into(db.libraries)
          .insert(
            LibrariesCompanion.insert(
              id: libraryId,
              sourceId: 'src-test',
              rootPath: 'content://tree/root',
              displayName: '测试',
            ),
          );
    }

    SafEntry entry(String documentId, String name, {bool isDir = false}) {
      return SafEntry(
        documentId: documentId,
        name: name,
        mime: isDir ? 'vnd.android.document/directory' : 'audio/mpeg',
        isDir: isDir,
        size: 1024,
        mtimeMs: 1700000000000,
      );
    }

    FolderScanner scannerWith(
      Map<String, List<SafEntry>> tree, {
      Set<String> failingDirs = const <String>{},
    }) {
      return FolderScanner(
        MediaRepository(db),
        listChildren:
            ({required String treeUri, required String documentId}) async {
              if (failingDirs.contains(documentId)) {
                throw StateError('目录读失败');
              }
              return tree[documentId] ?? const <SafEntry>[];
            },
        readTags: ({
          required String treeUri,
          required String documentId,
        }) async => null,
      );
    }

    Future<int> scan(FolderScanner scanner, {bool Function()? isCancelled}) {
      return scanner.scan(
        libraryId: libraryId,
        treeUri: 'content://tree/root',
        rootDocumentId: 'root',
        isCancelled: isCancelled,
      );
    }

    test('bug2：子目录读失败时未扫到的文件不被标 missing', () async {
      await seedLibrary();
      // 库里已有的、位于坏目录下的文件。
      final String hiddenId = MediaRepository.stableIdFor(
        libraryId,
        'bad/hidden.mp3',
      );
      await insertMedia(
        db,
        id: hiddenId,
        libraryId: libraryId,
        kind: MediaKind.audio,
        path: 'bad/hidden.mp3',
      );
      final FolderScanner scanner = scannerWith(
        <String, List<SafEntry>>{
          'root': <SafEntry>[
            entry('doc-a', 'a.mp3'),
            entry('bad', 'bad', isDir: true),
          ],
        },
        failingDirs: const <String>{'bad'},
      );

      final int written = await scan(scanner);

      expect(written, 1);
      final MediaItem? hidden = await mediaById(db, hiddenId);
      expect(hidden, isNotNull);
      expect(hidden!.missingAt, isNull);
    });

    test('bug2：扫描取消时未扫到的文件不被标 missing', () async {
      await seedLibrary();
      final String laterId = MediaRepository.stableIdFor(
        libraryId,
        'later/b.mp3',
      );
      await insertMedia(
        db,
        id: laterId,
        libraryId: libraryId,
        kind: MediaKind.audio,
        path: 'later/b.mp3',
      );
      final FolderScanner scanner = scannerWith(<String, List<SafEntry>>{
        'root': <SafEntry>[
          entry('doc-a', 'a.mp3'),
          entry('later', 'later', isDir: true),
        ],
        'later': <SafEntry>[entry('doc-b', 'b.mp3')],
      });
      int checks = 0;
      // 放行到第一个文件入库后取消（while 检查 + 首个条目检查之后）。
      final int written = await scan(scanner, isCancelled: () => ++checks > 2);

      expect(written, 1);
      final MediaItem? later = await mediaById(db, laterId);
      expect(later, isNotNull);
      expect(later!.missingAt, isNull);
    });

    test('对照：完整扫描时真正消失的文件仍被标 missing', () async {
      await seedLibrary();
      final String goneId = MediaRepository.stableIdFor(libraryId, 'gone.mp3');
      await insertMedia(
        db,
        id: goneId,
        libraryId: libraryId,
        kind: MediaKind.audio,
        path: 'gone.mp3',
      );
      final FolderScanner scanner = scannerWith(<String, List<SafEntry>>{
        'root': <SafEntry>[entry('doc-a', 'a.mp3')],
      });

      await scan(scanner);

      final MediaItem? gone = await mediaById(db, goneId);
      expect(gone, isNotNull);
      expect(gone!.missingAt, isNotNull);
    });

    test('bug4：曾标 missing 的文件重扫后 missingAt 被清除', () async {
      await seedLibrary();
      final String id = MediaRepository.stableIdFor(libraryId, 'a.mp3');
      await insertMedia(
        db,
        id: id,
        libraryId: libraryId,
        kind: MediaKind.audio,
        path: 'a.mp3',
        missingAt: DateTime(2026, 12),
      );
      final FolderScanner scanner = scannerWith(<String, List<SafEntry>>{
        'root': <SafEntry>[entry('doc-a', 'a.mp3')],
      });

      await scan(scanner);

      final MediaItem? item = await mediaById(db, id);
      expect(item, isNotNull);
      expect(item!.missingAt, isNull);
    });
  });

  group('续播代次（bug 5）', () {
    test('切歌后旧代次失效，新代次有效', () {
      final OpenGeneration generation = OpenGeneration();
      final int first = generation.next();
      expect(generation.isCurrent(first), isTrue);

      // 12 秒校正窗口内切歌：第二次 open 递增代次。
      final int second = generation.next();
      expect(generation.isCurrent(first), isFalse);
      expect(generation.isCurrent(second), isTrue);
    });
  });
}
