import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:haze/player/lyrics.dart';
import 'package:haze/player/online_lyrics.dart';

void main() {
  group('cleanLyricsQuery', () {
    test('剥掉标题尾部重复艺人、音轨号与站点尾巴', () {
      final LyricsQuery q = cleanLyricsQuery(
        title: '01. Let Her Go-Passenger [music.example.cn]',
        artist: 'Passenger, Someone',
        album: 'All the Little Lights',
        duration: const Duration(seconds: 252),
      );
      expect(q.title, 'Let Her Go');
      expect(q.artist, 'Passenger');
      expect(q.album, 'All the Little Lights');
    });

    test('未知艺人/专辑清空', () {
      final LyricsQuery q = cleanLyricsQuery(
        title: 'Song (feat. X) (Remastered)',
        artist: '未知艺人',
        album: '未知专辑',
        duration: Duration.zero,
      );
      expect(q.title, 'Song');
      expect(q.artist, isEmpty);
      expect(q.album, isEmpty);
    });
  });

  group('scoreCandidate', () {
    const LyricsQuery query = LyricsQuery(
      title: 'Let Her Go',
      artist: 'Passenger',
      album: 'All the Little Lights',
      duration: Duration(seconds: 252),
    );

    test('精确匹配高分，错歌低分', () {
      const OnlineLyricsCandidate good = OnlineLyricsCandidate(
        id: 1,
        trackName: 'Let Her Go',
        artistName: 'Passenger',
        albumName: 'All the Little Lights',
        durationSeconds: 253,
        instrumental: false,
        plainLyrics: 'plain',
        syncedLyrics: '[00:01.00]line',
      );
      const OnlineLyricsCandidate bad = OnlineLyricsCandidate(
        id: 2,
        trackName: 'Other Song',
        artistName: 'Someone Else',
        albumName: 'Elsewhere',
        durationSeconds: 180,
        instrumental: false,
        plainLyrics: 'plain',
        syncedLyrics: null,
      );
      expect(scoreCandidate(query, good), greaterThan(100));
      expect(scoreCandidate(query, bad), lessThan(55));
    });
  });

  group('LrclibClient (mock 网络)', () {
    test('精确接口命中并解析同步歌词', () async {
      final List<Uri> seen = <Uri>[];
      final LrclibClient client = LrclibClient(
        fetcher: (Uri uri) async {
          seen.add(uri);
          return LyricsHttpResponse(
            200,
            jsonEncode(<String, Object?>{
              'id': 7,
              'trackName': 'Let Her Go',
              'artistName': 'Passenger',
              'albumName': 'All the Little Lights',
              'duration': 252,
              'instrumental': false,
              'plainLyrics': 'plain',
              'syncedLyrics': '[00:01.00]line',
            }),
          );
        },
      );
      final OnlineLyricsService service = OnlineLyricsService(client: client);
      final OnlineLyricsCandidate? matched = await service.match(
        const LyricsQuery(
          title: 'Let Her Go',
          artist: 'Passenger',
          album: 'All the Little Lights',
          duration: Duration(seconds: 252),
        ),
      );
      expect(matched?.id, 7);
      expect(seen.single.path, '/api/get');
      final LyricsDocument? doc = documentFromCandidate(matched!);
      expect(doc?.source, LyricsSource.online);
      expect(doc?.synced, isTrue);
    });

    test('自定义源地址带路径前缀，ping 可用', () async {
      final List<Uri> seen = <Uri>[];
      final LrclibClient client = LrclibClient(
        baseUri: Uri.parse('https://mirror.example.com/lrclib/'),
        fetcher: (Uri uri) async {
          seen.add(uri);
          return const LyricsHttpResponse(200, '[]');
        },
      );
      expect(await client.ping(), isTrue);
      expect(seen.single.toString(),
          'https://mirror.example.com/lrclib/api/search?q=test');
    });

    test('搜索无结果返回空，404 不抛', () async {
      final LrclibClient client = LrclibClient(
        fetcher: (Uri uri) async => const LyricsHttpResponse(404, ''),
      );
      expect(
        await client.search(
          const LyricsQuery(
            title: 'Nope',
            artist: 'Nobody',
            album: '',
            duration: Duration.zero,
          ),
        ),
        isEmpty,
      );
    });
  });

  group('normalizeLyricsSourceUrl', () {
    test('合法地址规范化，非法返回 null', () {
      expect(normalizeLyricsSourceUrl(' https://lrclib.net/ '),
          'https://lrclib.net');
      expect(normalizeLyricsSourceUrl('https://a.b/mirror/'),
          'https://a.b/mirror');
      expect(normalizeLyricsSourceUrl('lrclib.net'), isNull);
      expect(normalizeLyricsSourceUrl('ftp://a.b'), isNull);
      expect(normalizeLyricsSourceUrl(''), isNull);
    });
  });

  group('OnlineLyricsCache', () {
    test('候选/负缓存/抑制往返', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('lyrics_cache_test');
      addTearDown(() => dir.delete(recursive: true));
      final OnlineLyricsCache cache = OnlineLyricsCache(directory: dir);
      const OnlineLyricsCandidate candidate = OnlineLyricsCandidate(
        id: 3,
        trackName: 'Song',
        artistName: 'Artist',
        albumName: 'Album',
        durationSeconds: 200,
        instrumental: false,
        plainLyrics: 'plain',
        syncedLyrics: '[00:01.00]line',
        score: 99,
      );
      await cache.saveCandidate('entry-1', candidate, manual: true);
      CachedOnlineLyrics? read = await cache.read('entry-1');
      expect(read?.candidate?.id, 3);
      expect(read?.manual, isTrue);

      await cache.saveNegative('entry-2');
      read = await cache.read('entry-2');
      expect(read?.negativeFresh, isTrue);

      await cache.suppress('entry-1');
      read = await cache.read('entry-1');
      expect(read?.suppressed, isTrue);
      expect(read?.candidate, isNull);
    });
  });
}
