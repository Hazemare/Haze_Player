import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/design/components.dart';
import 'package:haze/design/haze_colors.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/design/icons.dart';
import 'package:haze/design/layout.dart';
import 'package:haze/design/list_rows.dart';
import 'package:material_ui/material_ui.dart';

/// 布局重排预览：真实主题与页面组件，手机竖屏 + 宽屏（NavigationRail），
/// 亮/暗双模式。`flutter test --update-goldens` 生成预览图。
Future<void> _loadFonts() async {
  for (final (String family, String path) in <(String, String)>[
    ('Inter', 'assets/fonts/Inter.ttf'),
    ('NotoSansSC', 'assets/fonts/NotoSansSC-subset.ttf'),
  ]) {
    final FontLoader loader = FontLoader(family);
    final List<int> bytes = await File(path).readAsBytes();
    loader.addFont(Future<ByteData>.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
    await loader.load();
  }
}

Widget _content(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return HazeContentWidth(
    child: ListView(
      padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
      children: <Widget>[
        const HazeLargeTitle(title: 'Haze', subtitle: '继续上次的播放，或从资料库开始'),
        const HazeSectionHeader(text: '继续播放'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(HazeSpacing.lg),
              child: Row(
                children: <Widget>[
                  Container(
                    width: HazeLayout.coverSize,
                    height: HazeLayout.coverSize,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(HazeRadius.md),
                    ),
                    child: HazeIcon(HazeIcons.musicNote, size: 24, color: scheme.onPrimaryContainer),
                  ),
                  const SizedBox(width: HazeSpacing.lg),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('示例歌曲', style: TextStyle(fontSize: 16)),
                        Text('剩余 2:14', style: TextStyle(fontSize: 14)),
                      ],
                    ),
                  ),
                  const HazeCircleButton(icon: HazeIcons.play, size: 40, semanticLabel: '播放'),
                ],
              ),
            ),
          ),
        ),
        const HazeSectionHeader(text: '资料库'),
        HazeMediaRow(
          leading: HazeRowCover(child: HazeIcon(HazeIcons.musicNote, size: 24, color: scheme.onSurfaceVariant)),
          title: '歌曲标题',
          meta: '歌手 · 专辑',
          onTap: () {},
          trailing: const Text('3:42'),
        ),
        const HazeDivider(indent: 80),
        HazeMediaRow(
          leading: HazeRowCover(child: HazeIcon(HazeIcons.film, size: 24, color: scheme.onSurfaceVariant)),
          title: '视频标题',
          meta: '文件夹 · MP4',
          onTap: () {},
          trailing: const Text('1:24:10'),
        ),
        const HazeSectionHeader(text: '筛选与分段'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
          child: Wrap(
            spacing: HazeSpacing.sm,
            runSpacing: HazeSpacing.sm,
            children: <Widget>[
              FilterChip(label: const Text('全部'), selected: true, showCheckmark: false, onSelected: (_) {}),
              FilterChip(label: const Text('音频'), selected: false, showCheckmark: false, onSelected: (_) {}),
              SegmentedButton<bool>(
                segments: const <ButtonSegment<bool>>[
                  ButtonSegment<bool>(value: true, label: Text('专辑')),
                  ButtonSegment<bool>(value: false, label: Text('歌曲')),
                ],
                selected: const <bool>{true},
                showSelectedIcon: false,
                onSelectionChanged: (_) {},
              ),
            ],
          ),
        ),
        const HazeSectionHeader(text: '设置'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
          child: Card(
            child: Column(
              children: <Widget>[
                ListTile(
                  title: const Text('自动续播'),
                  subtitle: const Text('记住上次看到的位置'),
                  trailing: Switch(value: true, onChanged: (_) {}),
                ),
                const Divider(indent: 16, endIndent: 16),
                ListTile(
                  title: const Text('后台播放'),
                  subtitle: const Text('退出后继续播放并在通知栏显示控制'),
                  trailing: Switch(value: false, onChanged: (_) {}),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

Widget _preview(ThemeData theme, {required bool wide}) {
  return MaterialApp(
    theme: theme,
    debugShowCheckedModeBanner: false,
    home: Builder(
      builder: (BuildContext context) {
        if (wide) {
          return Scaffold(
            body: Row(
              children: <Widget>[
                NavigationRail(
                  selectedIndex: 0,
                  destinations: const <NavigationRailDestination>[
                    NavigationRailDestination(icon: HazeIcon(HazeIcons.home, size: 24), selectedIcon: HazeIcon(HazeIcons.homeFilled, size: 24), label: Text('首页')),
                    NavigationRailDestination(icon: HazeIcon(HazeIcons.compass, size: 24), selectedIcon: HazeIcon(HazeIcons.compassFilled, size: 24), label: Text('发现')),
                    NavigationRailDestination(icon: HazeIcon(HazeIcons.search, size: 24), label: Text('搜索')),
                  ],
                ),
                Expanded(child: SafeArea(child: _content(context))),
              ],
            ),
          );
        }
        return Scaffold(
          body: SafeArea(child: _content(context)),
          bottomNavigationBar: NavigationBar(
            selectedIndex: 0,
            destinations: const <Widget>[
              NavigationDestination(icon: HazeIcon(HazeIcons.home, size: 24), selectedIcon: HazeIcon(HazeIcons.homeFilled, size: 24), label: '首页'),
              NavigationDestination(icon: HazeIcon(HazeIcons.compass, size: 24), selectedIcon: HazeIcon(HazeIcons.compassFilled, size: 24), label: '发现'),
              NavigationDestination(icon: HazeIcon(HazeIcons.search, size: 24), label: '搜索'),
            ],
          ),
        );
      },
    ),
  );
}

void main() {
  setUpAll(_loadFonts);

  Future<void> shot(WidgetTester tester, Size size, ThemeData theme, bool wide, String file) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_preview(theme, wide: wide));
    await tester.pumpAndSettle();
    await expectLater(find.byType(Scaffold), matchesGoldenFile(file));
  }

  testWidgets('布局预览 手机浅色', (WidgetTester tester) async {
    await shot(tester, const Size(420, 960), HazeTheme.light(), false, 'goldens/layout_light.png');
  });
  testWidgets('布局预览 手机深色', (WidgetTester tester) async {
    await shot(tester, const Size(420, 960), HazeTheme.dark(), false, 'goldens/layout_dark.png');
  });
  testWidgets('布局预览 宽屏浅色', (WidgetTester tester) async {
    await shot(tester, const Size(1100, 800), HazeTheme.light(), true, 'goldens/layout_wide_light.png');
  });
  testWidgets('布局预览 宽屏深色', (WidgetTester tester) async {
    await shot(tester, const Size(1100, 800), HazeTheme.dark(), true, 'goldens/layout_wide_dark.png');
  });
}
