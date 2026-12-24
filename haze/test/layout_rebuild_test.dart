import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/db/db_provider.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/prefs/settings.dart';
import 'package:haze/data/repo/favorites_repo.dart';
import 'package:haze/data/repo/media_repo.dart';
import 'package:haze/data/repo/playlist_repo.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/features/browse/import_controller.dart';
import 'package:haze/features/home/home_page.dart';
import 'package:haze/features/library/library_page.dart';
import 'package:haze/features/settings/settings_page.dart';
import 'package:material_ui/material_ui.dart';

/// 2026-12-24 全面重构的最小安全网：资料库四分段可切换、
/// 「我的」概览卡与设置分组在位。数据全部用空流 override，
/// 不碰数据库与真机。
class _FakeSettings extends SettingsController {
  @override
  AppSettings build() => const AppSettings();
}

List<Override> _emptyOverrides() => <Override>[
  musicLibraryProvider.overrideWith((Ref ref) => Stream.value(const <MediaEntry>[])),
  videoLibraryProvider.overrideWith((Ref ref) => Stream.value(const <MediaEntry>[])),
  albumsProvider.overrideWith((Ref ref) => Stream.value(const <AlbumSummary>[])),
  continueWatchingProvider.overrideWith(
    (Ref ref) => Stream.value(const <MediaEntry>[]),
  ),
  favoritesProvider.overrideWith((Ref ref) => Stream.value(const <MediaEntry>[])),
  playlistsProvider.overrideWith((Ref ref) => Stream.value(const <Playlist>[])),
  librariesProvider.overrideWith((Ref ref) => Stream.value(const <LibraryView>[])),
  settingsProvider.overrideWith(_FakeSettings.new),
  databaseProvider.overrideWith((Ref ref) {
    final HazeDatabase db = HazeDatabase(NativeDatabase.memory());
    ref.onDispose(db.close);
    return db;
  }),
];

Future<void> _loadFonts() async {
  for (final (String family, String path) in <(String, String)>[
    ('Inter', 'assets/fonts/Inter.ttf'),
    ('NotoSansSC', 'assets/fonts/NotoSansSC-subset.ttf'),
  ]) {
    final FontLoader loader = FontLoader(family);
    final List<int> bytes = await File(path).readAsBytes();
    loader.addFont(
      Future<ByteData>.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
    );
    await loader.load();
  }
}

Widget _app(Widget home, {bool dark = false}) => ProviderScope(
  overrides: _emptyOverrides(),
  child: MaterialApp(
    theme: dark ? HazeTheme.dark() : HazeTheme.light(),
    debugShowCheckedModeBanner: false,
    home: home,
  ),
);

void main() {
  setUpAll(_loadFonts);
  testWidgets('资料库四分段可切换且空状态在位', (WidgetTester tester) async {
    await tester.pumpWidget(_app(const LibraryPage()));
    await tester.pumpAndSettle();

    expect(find.text('资料库'), findsOneWidget);
    expect(find.text('音乐'), findsWidgets);
    expect(find.text('还没有音乐'), findsOneWidget);

    await tester.tap(find.text('视频').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有视频'), findsOneWidget);

    await tester.tap(find.text('文件夹').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有添加来源'), findsOneWidget);

    await tester.tap(find.text('播放列表').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有播放列表'), findsOneWidget);
  });

  testWidgets('我的页概览卡与设置分组在位', (WidgetTester tester) async {
    await tester.pumpWidget(_app(const SettingsPage(embedded: true)));
    await tester.pumpAndSettle();

    expect(find.text('我的'), findsOneWidget);
    expect(find.text('歌曲'), findsOneWidget);
    expect(find.text('外观'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('播放'), 300);
    expect(find.text('播放'), findsOneWidget);
    // 歌词源与 Rust 分组在下方，滚动后应可达（入口不丢）。
    await tester.scrollUntilVisible(find.text('在线自动匹配歌词'), 300);
    expect(find.text('在线自动匹配歌词'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Rust 核心'), 300);
    expect(find.text('Rust 核心'), findsOneWidget);
  });

  testWidgets('新布局预览 golden（资料库/我的 · 亮暗）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const HomePage()));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(HomePage),
      matchesGoldenFile('goldens/rebuild_home_light.png'),
    );
    await tester.pumpWidget(_app(const LibraryPage()));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LibraryPage),
      matchesGoldenFile('goldens/rebuild_library_light.png'),
    );
    await tester.pumpWidget(_app(const SettingsPage(embedded: true), dark: true));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(SettingsPage),
      matchesGoldenFile('goldens/rebuild_me_dark.png'),
    );
  });
}
