import 'package:flutter_test/flutter_test.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/platform/external_intent.dart';

void main() {
  group('ExternalMediaIntent.parse', () {
    test('解析 content URI 音频', () {
      final ExternalMediaIntent? intent = ExternalMediaIntent.parse(
        <String, Object?>{
          'uri': 'content://media/external/audio/media/123',
          'name': 'song.flac',
          'mime': 'audio/flac',
          'size': 1024,
        },
      );
      expect(intent, isNotNull);
      expect(intent!.kind, MediaKind.audio);
      expect(intent.ext, 'flac');
      expect(intent.size, 1024);
    });

    test('mime 缺失时按扩展名判视频', () {
      final ExternalMediaIntent? intent = ExternalMediaIntent.parse(
        <String, Object?>{
          'uri': 'file:///storage/emulated/0/Movies/a.mkv',
          'name': 'a.mkv',
          'mime': null,
          'size': 0,
        },
      );
      expect(intent!.kind, MediaKind.video);
    });

    test('octet-stream 兜底扩展名仍判对', () {
      final ExternalMediaIntent? intent = ExternalMediaIntent.parse(
        <String, Object?>{
          'uri': 'content://com.example.documents/document/9',
          'name': 'movie.rmvb',
          'mime': 'application/octet-stream',
          'size': 5,
        },
      );
      expect(intent!.kind, MediaKind.video);
    });

    test('非法输入返回 null', () {
      expect(ExternalMediaIntent.parse(null), isNull);
      expect(ExternalMediaIntent.parse('x'), isNull);
      expect(
        ExternalMediaIntent.parse(<String, Object?>{'uri': ''}),
        isNull,
      );
    });

    test('toEntry 标记外部且不入库', () {
      final ExternalMediaIntent intent = ExternalMediaIntent.parse(
        <String, Object?>{
          'uri': 'content://media/external/audio/media/7',
          'name': '告五人 - 运气.mp3',
          'mime': 'audio/mpeg',
          'size': 2048,
        },
      )!;
      final entry = intent.toEntry();
      expect(entry.isExternal, isTrue);
      expect(entry.item.docId, intent.uri);
      expect(entry.sourceKind, SourceKind.device);
      expect(entry.title, '告五人 - 运气');
    });
  });

  group('backActionFor', () {
    test('外部打开返回退出应用', () {
      expect(backActionFor(externalLaunch: true), BackAction.exitApp);
    });
    test('正常打开返回上一页', () {
      expect(backActionFor(externalLaunch: false), BackAction.popPage);
    });
  });
}
