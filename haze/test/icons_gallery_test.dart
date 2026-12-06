import 'package:flutter_test/flutter_test.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/design/icons.dart';
import 'package:material_ui/material_ui.dart';

/// 图标全集的可视化回归。
///
/// 这不是为了断言像素，而是为了**看见**：一套 27 个自绘 SVG，任何一条路径写错
/// （缺 M、弧线半径不够、粗细失衡）在真机上都要翻来覆去找页面才看得出来。
/// 这里一次铺开，跑 `flutter test --update-goldens` 就得到一张对照图。
void main() {
  const Map<String, HazeIconData> all = <String, HazeIconData>{
    'home': HazeIcons.home,
    'homeFilled': HazeIcons.homeFilled,
    'search': HazeIcons.search,
    'searchOff': HazeIcons.searchOff,
    'settings': HazeIcons.settings,
    'info': HazeIcons.info,
    'chevronLeft': HazeIcons.chevronLeft,
    'chevronRight': HazeIcons.chevronRight,
    'rotate': HazeIcons.rotate,
    'play': HazeIcons.play,
    'pause': HazeIcons.pause,
    'skipPrev': HazeIcons.skipPrevious,
    'skipNext': HazeIcons.skipNext,
    'rotateArrow': HazeIcons.rotateArrow,
    'musicNote': HazeIcons.musicNote,
    'film': HazeIcons.film,
    'folder': HazeIcons.folder,
    'folderOpen': HazeIcons.folderOpen,
    'plus': HazeIcons.plus,
    'check': HazeIcons.check,
    'close': HazeIcons.close,
    'trash': HazeIcons.trash,
    'dragHandle': HazeIcons.dragHandle,
    'playlist': HazeIcons.playlist,
    'playlistAdd': HazeIcons.playlistAdd,
    'musicLibrary': HazeIcons.musicLibrary,
    'videoLibrary': HazeIcons.videoLibrary,
  };

  testWidgets('图标全集渲染', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(700, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: HazeTheme.light(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: Colors.white,
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 10,
                  runSpacing: 12,
                  children: <Widget>[
                    for (final MapEntry<String, HazeIconData> e in all.entries)
                      SizedBox(
                        width: 86,
                        child: Column(
                          children: <Widget>[
                            HazeIcon(e.value, size: 28, color: Colors.black87),
                            const SizedBox(height: 4),
                            Text(e.key, style: const TextStyle(fontSize: 9, color: Colors.black54)),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                // 圆内 0.44 缩放后的实际观感（HazeCircleButton 用的就是它）
                Row(
                  children: <Widget>[
                    for (final HazeIconData i in <HazeIconData>[
                      HazeIcons.chevronLeft,
                      HazeIcons.rotate,
                      HazeIcons.play,
                      HazeIcons.pause,
                      HazeIcons.skipPrevious,
                      HazeIcons.skipNext,
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: const BoxDecoration(
                            color: Colors.black87,
                            shape: BoxShape.circle,
                          ),
                          child: Center(child: HazeIcon(i, size: 40 * 0.44, color: Colors.white)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                // 10 秒快退/快进：环形箭头 + 文本数字
                Row(
                  children: <Widget>[
                    HazeSeek10Icon(seconds: 10, forward: false, size: 48, color: Colors.black87),
                    const SizedBox(width: 16),
                    HazeSeek10Icon(seconds: 10, forward: true, size: 48, color: Colors.black87),
                    const SizedBox(width: 24),
                    HazeSeek10Icon(seconds: 10, forward: false, size: 28, color: Colors.black87),
                    const SizedBox(width: 12),
                    HazeSeek10Icon(seconds: 10, forward: true, size: 28, color: Colors.black87),
                  ],
                ),
                const SizedBox(height: 18),
                // 汉堡 → 箭头：0 / 0.5 / 1 三帧
                Row(
                  children: <Widget>[
                    for (final double t in <double>[0, 0.25, 0.5, 0.75, 1])
                      Padding(
                        padding: const EdgeInsets.only(right: 18),
                        child: HazeMenuMorph(
                          progress: AlwaysStoppedAnimation<double>(t),
                          size: 32,
                          color: Colors.black87,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/icons.png'),
    );
  });
}
