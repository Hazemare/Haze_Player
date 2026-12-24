import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/features/player/lyrics_view.dart';
import 'package:haze/player/lyrics.dart';
import 'package:haze/player/playback_controller.dart';
import 'package:material_ui/material_ui.dart';

class _FakeController extends PlaybackController {
  Duration? soughtTo;

  @override
  PlaybackState build() =>
      const PlaybackState(position: Duration(seconds: 62), playing: true);

  @override
  Future<void> seek(Duration to) async {
    soughtTo = to;
  }
}

MediaEntry _entry() => MediaEntry(
  item: MediaItem(
    id: 'song-1',
    libraryId: 'lib',
    path: 'song.mp3',
    docId: 'doc-1',
    title: 'Let Her Go-Passenger',
    kind: MediaKind.audio,
    ext: 'mp3',
    size: 1024,
    mtimeMs: 0,
    durationMs: 252000,
    width: 0,
    height: 0,
    fingerprint: 'fp',
    addedAt: DateTime.fromMillisecondsSinceEpoch(0),
  ),
  progress: null,
  libraryName: '库',
  sourceId: 'src',
  sourceKind: SourceKind.localFolder,
  treeUri: 'content://tree',
);

LyricsDocument _doc() {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < 30; i++) {
    final int sec = i * 5;
    final String mm = (sec ~/ 60).toString().padLeft(2, '0');
    final String ss = (sec % 60).toString().padLeft(2, '0');
    // 当前行（60s）放长行，验证两行不被行高裁掉。
    final String text = sec == 60
        ? 'Only know you love her when you let her go, and you let her go'
        : 'Lyric line number $i';
    b.writeln('[$mm:$ss.00]$text');
  }
  return parseLyricsText(b.toString(), source: LyricsSource.online)!;
}

Future<_FakeController> _pump(WidgetTester tester) async {
  final _FakeController fake = _FakeController();
  tester.view.physicalSize = const Size(420, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [playbackControllerProvider.overrideWith(() => fake)],
      child: MaterialApp(
        theme: HazeTheme.dark(),
        home: Scaffold(
          backgroundColor: const Color(0xFF101014),
          body: LyricsView(entry: _entry(), document: _doc()),
        ),
      ),
    ),
  );
  await tester.pump();
  // 等自动跟随动画结束，当前行滚到中部。
  await tester.pumpAndSettle();
  return fake;
}

void main() {
  testWidgets('当前行居中高亮、长行完整显示', (WidgetTester tester) async {
    await _pump(tester);
    final Finder active = find.textContaining('Only know you love her');
    expect(active, findsOneWidget);
    final double centerY = tester.getCenter(active).dy;
    // 视图高 760，来源行约 48，当前行应在歌词区中部附近。
    expect(centerY, inInclusiveRange(300, 480));
    // 长行两行高不超过行高 56，不被裁。
    expect(tester.getSize(active).height, lessThanOrEqualTo(56));
  });

  testWidgets('点行边缘也能跳转 seek', (WidgetTester tester) async {
    final _FakeController fake = await _pump(tester);
    // 点当前行所在行的最左边缘（文字之外），整行热区应接住。
    final Offset center = tester.getCenter(
      find.textContaining('Only know you love her'),
    );
    await tester.tapAt(Offset(30, center.dy));
    await tester.pump();
    expect(fake.soughtTo, const Duration(seconds: 60));
  });

  testWidgets('手动滚动可拖动歌词列表', (WidgetTester tester) async {
    await _pump(tester);
    final ScrollableState scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable),
    );
    final double before = scrollable.position.pixels;
    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pump(const Duration(milliseconds: 300));
    expect(scrollable.position.pixels, greaterThan(before + 50));
  });

  testWidgets('歌词页 golden', (WidgetTester tester) async {
    await _pump(tester);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/lyrics_view.png'),
    );
  });
}
