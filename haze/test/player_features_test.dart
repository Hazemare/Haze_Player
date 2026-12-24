import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haze/features/player/lyrics_provider.dart';
import 'package:haze/player/chapters.dart';
import 'package:haze/player/lyrics.dart';
import 'package:haze/player/pip_policy.dart';
import 'package:haze/player/subtitle_file.dart';

void main() {
  group('parseLyricsText LRC', () {
    test('基本时间标签与高亮行', () {
      final LyricsDocument? doc = parseLyricsText(
        '[00:01.00]第一行\n[00:05.50]第二行\n[01:00.00]第三行',
        source: LyricsSource.localFile,
      );
      expect(doc, isNotNull);
      expect(doc!.synced, isTrue);
      expect(doc.lines.length, 3);
      expect(doc.lines[1].time, const Duration(milliseconds: 5500));
      expect(doc.activeIndexAt(Duration.zero), -1);
      expect(doc.activeIndexAt(const Duration(seconds: 1)), 0);
      expect(doc.activeIndexAt(const Duration(seconds: 59)), 1);
      expect(doc.activeIndexAt(const Duration(minutes: 5)), 2);
    });

    test('一行多标签展开、元数据标签忽略、乱序排序', () {
      final LyricsDocument? doc = parseLyricsText(
        '[ti:标题]\n[ar:艺人]\n[00:10.00][00:30.00]副歌\n[00:05.00]主歌',
        source: LyricsSource.localFile,
      );
      expect(doc!.lines.map((LyricLine l) => l.text),
          <String>['主歌', '副歌', '副歌']);
      expect(doc.lines[2].time, const Duration(seconds: 30));
    });

    test('offset 整体偏移、空行丢弃、逐字标签剥掉', () {
      final LyricsDocument? doc = parseLyricsText(
        '[offset:+500]\n[00:10.00]<00:10.00>逐<00:10.50>字\n[00:20.00]\n[00:25.00]下一行',
        source: LyricsSource.localFile,
      );
      expect(doc!.lines.length, 2);
      expect(doc.lines[0].text, '逐字');
      expect(doc.lines[0].time, const Duration(milliseconds: 10500));
      expect(doc.lines[1].time, const Duration(milliseconds: 25500));
    });

    test('分钟超过 59 与毫秒位数补齐', () {
      final LyricsDocument? doc = parseLyricsText(
        '[75:20.5]长音频\n[00:01.05]短',
        source: LyricsSource.embeddedTag,
      );
      expect(doc!.lines[0].time, const Duration(milliseconds: 1050));
      expect(
        doc.lines[1].time,
        const Duration(minutes: 75, seconds: 20, milliseconds: 500),
      );
    });

    test('纯文本歌词：保留段落空行、无高亮', () {
      final LyricsDocument? doc = parseLyricsText(
        '\n第一段第一行\n第一段第二行\n\n\n第二段\n',
        source: LyricsSource.embeddedTag,
      );
      expect(doc!.synced, isFalse);
      expect(doc.lines.map((LyricLine l) => l.text),
          <String>['第一段第一行', '第一段第二行', '', '第二段']);
      expect(doc.activeIndexAt(const Duration(minutes: 1)), -1);
    });

    test('空文本返回 null', () {
      expect(parseLyricsText('  \n ', source: LyricsSource.localFile), isNull);
      expect(parseLyricsText('[ti:只有标题]', source: LyricsSource.localFile),
          isNull);
    });
  });

  group('decodeLyricsBytes', () {
    test('UTF-8 与 BOM', () {
      expect(decodeLyricsBytes(Uint8List.fromList(utf8.encode('歌词'))), '歌词');
      expect(
        decodeLyricsBytes(
          Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode('歌词')]),
        ),
        '歌词',
      );
    });

    test('UTF-16 LE BOM', () {
      final List<int> bytes = <int>[0xFF, 0xFE];
      for (final int unit in '歌词'.codeUnits) {
        bytes.addAll(<int>[unit & 0xFF, unit >> 8]);
      }
      expect(decodeLyricsBytes(Uint8List.fromList(bytes)), '歌词');
    });

    test('非法 UTF-8 回退 Latin-1 不崩', () {
      expect(
        decodeLyricsBytes(Uint8List.fromList(<int>[0xE9])),
        'é',
      );
    });
  });

  group('同名 .lrc 匹配', () {
    test('lyricFileNameFor', () {
      expect(lyricFileNameFor('song.flac'), 'song.lrc');
      expect(lyricFileNameFor('my.song.mp3'), 'my.song.lrc');
      expect(lyricFileNameFor('noext'), 'noext.lrc');
    });

    test('同名优先于变体、大小写不敏感', () {
      expect(
        pickSiblingLyricName(
          'Song.flac',
          <String>['song.zh.lrc', 'SONG.LRC', 'other.lrc'],
        ),
        'SONG.LRC',
      );
      expect(
        pickSiblingLyricName('song.flac', <String>['song.zh.lrc']),
        'song.zh.lrc',
      );
      expect(pickSiblingLyricName('song.flac', <String>['other.lrc']), isNull);
    });
  });

  group('lyricsFromMpvMetadataJson', () {
    test('常见键名大小写不敏感', () {
      expect(lyricsFromMpvMetadataJson('{"title":"x","LYRICS":"词"}'), '词');
      expect(
        lyricsFromMpvMetadataJson('{"unsyncedlyrics":"词2"}'),
        '词2',
      );
    });

    test('无歌词/坏 JSON 返回 null', () {
      expect(lyricsFromMpvMetadataJson('{"title":"x"}'), isNull);
      expect(lyricsFromMpvMetadataJson('not json'), isNull);
      expect(lyricsFromMpvMetadataJson(''), isNull);
      expect(lyricsFromMpvMetadataJson(null), isNull);
    });
  });

  group('SAF 路径推导', () {
    test('父目录 documentId', () {
      expect(safParentDocumentId('primary:Music/Album/song.flac'),
          'primary:Music/Album');
      expect(safParentDocumentId('primary:song.flac'), 'primary:');
      expect(safParentDocumentId('opaque-id'), isNull);
    });

    test('tree URI 根 documentId', () {
      expect(
        safTreeRootDocumentId(
          'content://com.android.externalstorage.documents/tree/primary%3AMusic',
        ),
        'primary:Music',
      );
      expect(safTreeRootDocumentId('content://x/document/primary%3Aa'), isNull);
    });
  });

  group('parseChapterListJson', () {
    test('正常章节、空标题补名、排序', () {
      final List<MediaChapter> chapters = parseChapterListJson(
        '[{"title":"Part 1","time":90.5},{"title":"","time":0},'
        '{"title":"ED","time":1320}]',
      );
      expect(chapters.length, 3);
      expect(chapters[0].title, '章节 1');
      expect(chapters[0].start, Duration.zero);
      expect(chapters[1].title, 'Part 1');
      expect(chapters[1].start, const Duration(milliseconds: 90500));
      expect(chapters[2].index, 2);
    });

    test('无章节/坏数据返回空', () {
      expect(parseChapterListJson('[]'), isEmpty);
      expect(parseChapterListJson(''), isEmpty);
      expect(parseChapterListJson(null), isEmpty);
      expect(parseChapterListJson('oops'), isEmpty);
      expect(parseChapterListJson('[{"title":"x"}]'), isEmpty);
    });

    test('currentChapterIndex', () {
      final List<MediaChapter> chapters = parseChapterListJson(
        '[{"title":"A","time":10},{"title":"B","time":20}]',
      );
      expect(currentChapterIndex(chapters, Duration.zero), -1);
      expect(currentChapterIndex(chapters, const Duration(seconds: 10)), 0);
      expect(currentChapterIndex(chapters, const Duration(seconds: 99)), 1);
    });
  });

  group('pipAspectRatio', () {
    test('常规比例原样缩放', () {
      expect(pipAspectRatio(1920, 1080), (1778, 1000));
      expect(pipAspectRatio(1080, 1080), (1000, 1000));
    });

    test('超宽/超高钳到 Android PiP 区间', () {
      expect(pipAspectRatio(2560, 1080), (2370, 1000));
      expect(pipAspectRatio(1080, 2400), (450, 1000));
      expect(pipAspectRatio(4000, 1000), (2390, 1000));
      expect(pipAspectRatio(1000, 4000), (420, 1000));
    });

    test('尺寸未知回退 16:9', () {
      expect(pipAspectRatio(0, 0), (16, 9));
      expect(pipAspectRatio(-1, 720), (16, 9));
    });

    test('pipEligible 只给视频播放页', () {
      expect(pipEligible(isVideo: true, inPlayerPage: true), isTrue);
      expect(pipEligible(isVideo: false, inPlayerPage: true), isFalse);
      expect(pipEligible(isVideo: true, inPlayerPage: false), isFalse);
    });
  });

  group('isSupportedSubtitleFile', () {
    test('支持清单大小写不敏感', () {
      expect(isSupportedSubtitleFile('movie.srt'), isTrue);
      expect(isSupportedSubtitleFile('movie.ASS'), isTrue);
      expect(isSupportedSubtitleFile('movie.zh.vtt'), isTrue);
      expect(isSupportedSubtitleFile('movie.mp4'), isFalse);
      expect(isSupportedSubtitleFile('movie'), isFalse);
      expect(isSupportedSubtitleFile('.srt'), isFalse);
    });
  });
}
