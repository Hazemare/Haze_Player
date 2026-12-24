import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/repo/favorites_repo.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/domain/media_query.dart';
import 'package:haze/player/ab_loop.dart';
import 'package:haze/player/audio_focus_policy.dart';

MediaEntry _entry(String title, {String artist = '', String album = '', int durMs = 0, int size = 0}) {
  return MediaEntry(
    item: MediaItem(
      id: title,
      libraryId: 'lib',
      path: '/$title.mp3',
      title: title,
      kind: MediaKind.audio,
      ext: 'mp3',
      size: size,
      mtimeMs: 0,
      durationMs: durMs,
      width: 0,
      height: 0,
      artist: artist,
      album: album,
      fingerprint: title,
      addedAt: DateTime(2026),
    ),
    progress: null,
    libraryName: '音乐库',
    sourceId: 'src',
    sourceKind: SourceKind.localFolder,
    treeUri: '',
    album: album,
  );
}

void main() {
  group('AB 循环', () {
    test('设 A → 设 B → 到 B 跳回 → 再点清除', () {
      AbLoop loop = const AbLoop().advance(const Duration(seconds: 10));
      expect(loop.awaitingB, isTrue);
      loop = loop.advance(const Duration(seconds: 20));
      expect(loop.isActive, isTrue);
      expect(loop.shouldJumpBack(const Duration(seconds: 19)), isFalse);
      expect(loop.shouldJumpBack(const Duration(seconds: 20)), isTrue);
      expect(loop.advance(const Duration(seconds: 15)).a, isNull);
    });

    test('B 不在 A 之后视为误触，重新设 A', () {
      final AbLoop loop = const AbLoop()
          .advance(const Duration(seconds: 10))
          .advance(const Duration(seconds: 10));
      expect(loop.awaitingB, isTrue);
      expect(loop.a, const Duration(seconds: 10));
    });
  });

  group('音频焦点策略', () {
    test('焦点被抢暂停，回来且之前在播则恢复', () {
      expect(
        audioFocusAction(interruptionBegin: true, isDuck: false, wasPlayingBeforeInterruption: false),
        AudioFocusAction.pause,
      );
      expect(
        audioFocusAction(interruptionBegin: false, isDuck: false, wasPlayingBeforeInterruption: true),
        AudioFocusAction.resume,
      );
      expect(
        audioFocusAction(interruptionBegin: false, isDuck: false, wasPlayingBeforeInterruption: false),
        AudioFocusAction.none,
      );
      expect(
        audioFocusAction(interruptionBegin: true, isDuck: true, wasPlayingBeforeInterruption: true),
        AudioFocusAction.none,
      );
    });
  });

  group('搜索与排序', () {
    final List<MediaEntry> pool = <MediaEntry>[
      _entry('晴天', artist: '周杰伦', album: '叶惠美', durMs: 269000, size: 10),
      _entry('夜曲', artist: '周杰伦', album: '十一月的萧邦', durMs: 226000, size: 30),
      _entry('稻香', artist: '周杰伦', album: '魔杰座', durMs: 223000, size: 20),
    ];

    test('可搜艺人/专辑，多关键词全部命中', () {
      expect(searchMediaEntries(pool, '周杰伦').length, 3);
      expect(searchMediaEntries(pool, '周杰伦 叶惠美').single.title, '晴天');
      expect(searchMediaEntries(pool, '不存在'), isEmpty);
    });

    test('按时长/大小降序、标题升序', () {
      expect(sortMediaEntries(pool, MediaListSort.duration).first.title, '晴天');
      expect(sortMediaEntries(pool, MediaListSort.size).first.title, '夜曲');
      expect(sortMediaEntries(pool, MediaListSort.title).first.title, isNotEmpty);
    });
  });

  group('收藏仓库', () {
    test('toggle 增删且列表可见', () async {
      final HazeDatabase db = HazeDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.into(db.sources).insert(SourcesCompanion.insert(
            id: 'src',
            kind: SourceKind.localFolder,
            name: '本地',
            createdAt: DateTime(2026),
          ));
      await db.into(db.libraries).insert(LibrariesCompanion.insert(
            id: 'lib',
            sourceId: 'src',
            rootPath: '/',
            displayName: '音乐库',
          ));
      await db.into(db.mediaItems).insert(MediaItemsCompanion.insert(
            id: 'm1',
            libraryId: 'lib',
            path: '/a.mp3',
            title: '晴天',
            kind: MediaKind.audio,
            ext: 'mp3',
            size: 1,
            mtimeMs: 0,
            fingerprint: 'f1',
            addedAt: DateTime(2026),
          ));
      final FavoritesRepository repo = FavoritesRepository(db);
      expect(await repo.toggle('m1'), isTrue);
      expect(await repo.isFavorite('m1'), isTrue);
      expect((await repo.watchFavorites().first).single.title, '晴天');
      expect(await repo.toggle('m1'), isFalse);
      expect(await repo.watchFavorites().first, isEmpty);
    });
  });
}
