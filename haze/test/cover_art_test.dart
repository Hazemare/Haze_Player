import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/features/player/cover_art_provider.dart';
import 'package:haze/source/local/audio_tag_reader.dart';

MediaEntry _entry(
  String id, {
  String fingerprint = 'fp',
  SourceKind sourceKind = SourceKind.localFolder,
  MediaKind kind = MediaKind.audio,
  String? posterPath,
  String? docId = 'doc-1',
  String treeUri = 'content://tree',
}) {
  return MediaEntry(
    item: MediaItem(
      id: id,
      libraryId: 'lib',
      path: '$id.mp3',
      docId: docId,
      title: id,
      kind: kind,
      ext: 'mp3',
      size: 1024,
      mtimeMs: 0,
      durationMs: 0,
      width: 0,
      height: 0,
      posterPath: posterPath,
      fingerprint: fingerprint,
      addedAt: DateTime.fromMillisecondsSinceEpoch(0),
    ),
    progress: null,
    libraryName: '库',
    sourceId: 'src',
    sourceKind: sourceKind,
    treeUri: treeUri,
  );
}

void main() {
  group('内嵌封面挑选 pickCoverBytes', () {
    Picture pic(List<int> bytes, PictureType type) =>
        Picture(Uint8List.fromList(bytes), 'image/jpeg', type);

    test('优先正面封面，其次第一张非空图', () {
      expect(
        AudioTagReader.pickCoverBytes(<Picture>[
          pic(<int>[1], PictureType.coverBack),
          pic(<int>[2], PictureType.coverFront),
        ]),
        <int>[2],
      );
      expect(
        AudioTagReader.pickCoverBytes(<Picture>[
          pic(<int>[], PictureType.coverFront),
          pic(<int>[3], PictureType.other),
        ]),
        <int>[3],
      );
    });

    test('无图 / 全空时返回 null（走占位）', () {
      expect(AudioTagReader.pickCoverBytes(<Picture>[]), isNull);
      expect(
        AudioTagReader.pickCoverBytes(<Picture>[
          pic(<int>[], PictureType.coverFront),
        ]),
        isNull,
      );
    });
  });

  group('封面 provider：切歌更新 + 缓存', () {
    test('换条目换封面，同条目只读一次', () async {
      int calls = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: [
          coverArtLoaderProvider.overrideWithValue(
            (MediaEntry entry) async {
              calls++;
              return entry.id == 'a'
                  ? Uint8List.fromList(<int>[1])
                  : Uint8List.fromList(<int>[2]);
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      final MediaEntry a = _entry('a');
      final MediaEntry b = _entry('b');
      expect(await container.read(coverArtProvider(a).future), <int>[1]);
      // 切歌：新条目重新求值，封面随之更新。
      expect(await container.read(coverArtProvider(b).future), <int>[2]);
      expect(calls, 2);
      // 切回 a：命中缓存，不再读文件头。
      expect(await container.read(coverArtProvider(a).future), <int>[1]);
      expect(calls, 2);
    });

    test('无封面负缓存，不反复读', () async {
      int calls = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: [
          coverArtLoaderProvider.overrideWithValue(
            (MediaEntry entry) async {
              calls++;
              return null;
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      final MediaEntry a = _entry('a');
      expect(await container.read(coverArtProvider(a).future), isNull);
      expect(await container.read(coverArtProvider(a).future), isNull);
      expect(calls, 1);
    });

    test('文件被替换（指纹变化）后重新读', () async {
      int calls = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: [
          coverArtLoaderProvider.overrideWithValue(
            (MediaEntry entry) async {
              calls++;
              return Uint8List.fromList(<int>[calls]);
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        await container.read(coverArtProvider(_entry('a')).future),
        <int>[1],
      );
      expect(
        await container
            .read(coverArtProvider(_entry('a', fingerprint: 'fp2')).future),
        <int>[2],
      );
    });
  });

  group('loadCoverArt 来源分发', () {
    test('远程源与视频条目直接走占位', () async {
      expect(
        await loadCoverArt(_entry('a', sourceKind: SourceKind.webdav)),
        isNull,
      );
      expect(await loadCoverArt(_entry('a', kind: MediaKind.video)), isNull);
    });

    test('缺句柄时走占位，不抛错', () async {
      expect(await loadCoverArt(_entry('a', docId: null)), isNull);
      expect(await loadCoverArt(_entry('a', treeUri: '')), isNull);
      expect(
        await loadCoverArt(
          _entry('a', sourceKind: SourceKind.device, docId: ''),
        ),
        isNull,
      );
    });

    test('已有 posterPath 封面文件优先命中', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('haze_cover_test');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/poster.jpg');
      await file.writeAsBytes(<int>[9, 8, 7]);

      expect(
        await loadCoverArt(_entry('a', posterPath: file.path)),
        <int>[9, 8, 7],
      );
    });
  });
}
