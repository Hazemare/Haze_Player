import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/design/components.dart';
import 'package:haze/design/haze_colors.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/design/icons.dart';
import 'package:haze/design/list_rows.dart';
import 'package:material_ui/material_ui.dart';

/// Material 3 重设计预览：用真实主题与组件拼出主要表面，
/// 跑 `flutter test --update-goldens` 得到预览图（亮/暗各一张）。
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

void main() {
  setUpAll(_loadFonts);
  Widget preview(ThemeData theme) {
    return MaterialApp(
      theme: theme,
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: <Widget>[
              const HazeLargeTitle(title: '首页', subtitle: 'Material 3 简约风预览'),
              const HazeSectionHeader(text: '继续播放'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(HazeSpacing.lg),
                    child: Row(
                      children: <Widget>[
                        Builder(
                          builder: (context) => Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(HazeRadius.md),
                            ),
                            child: HazeIcon(
                              HazeIcons.musicNote,
                              size: 26,
                              color: Theme.of(context).colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                        const SizedBox(width: HazeSpacing.lg),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text('示例歌曲', style: TextStyle(fontSize: 16)),
                              Text('示例歌手 · 专辑', style: TextStyle(fontSize: 14)),
                            ],
                          ),
                        ),
                        const HazeCircleButton(icon: HazeIcons.play, size: 40),
                      ],
                    ),
                  ),
                ),
              ),
              const HazeSectionHeader(text: '资料库'),
              HazeMediaRow(
                leading: const HazeCircleButton(icon: HazeIcons.musicNote, size: 44),
                title: '歌曲标题',
                meta: '歌手 · 3:42',
                onTap: () {},
                trailing: const Text('3:42'),
              ),
              HazeMediaRow(
                leading: const HazeCircleButton(icon: HazeIcons.film, size: 44),
                title: '视频标题',
                meta: '文件夹 · 1:24:10',
                onTap: () {},
                trailing: const Text('1:24:10'),
              ),
              const HazeSectionHeader(text: '筛选与按钮'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                child: Wrap(
                  spacing: HazeSpacing.sm,
                  runSpacing: HazeSpacing.sm,
                  children: <Widget>[
                    FilterChip(
                      label: const Text('全部'),
                      selected: true,
                      showCheckmark: false,
                      onSelected: (_) {},
                    ),
                    FilterChip(
                      label: const Text('音频'),
                      selected: false,
                      showCheckmark: false,
                      onSelected: (_) {},
                    ),
                    ChoiceChip(
                      label: const Text('1×'),
                      selected: true,
                      showCheckmark: false,
                      onSelected: (_) {},
                    ),
                    HazePrimaryButton(label: '授权读取', icon: HazeIcons.folderOpen, onTap: () {}),
                    HazeSecondaryButton(label: '取消', onTap: () {}),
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
                        title: const Text('动态取色'),
                        subtitle: const Text('跟随系统壁纸'),
                        trailing: Switch(value: false, onChanged: (_) {}),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: HazeSpacing.xl),
              const HazeEmptyState(
                icon: HazeIcons.searchOff,
                title: '没有结果',
                description: '换个关键词试试',
              ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: 0,
          destinations: const <Widget>[
            NavigationDestination(
              icon: HazeIcon(HazeIcons.home, size: 24),
              selectedIcon: HazeIcon(HazeIcons.homeFilled, size: 24),
              label: '首页',
            ),
            NavigationDestination(
              icon: HazeIcon(HazeIcons.compass, size: 24),
              selectedIcon: HazeIcon(HazeIcons.compassFilled, size: 24),
              label: '发现',
            ),
            NavigationDestination(
              icon: HazeIcon(HazeIcons.search, size: 24),
              label: '搜索',
            ),
          ],
        ),
      ),
    );
  }

  testWidgets('M3 预览 浅色', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1180));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(preview(HazeTheme.light()));
    await tester.pumpAndSettle();
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/ui_light.png'));
  });

  testWidgets('M3 预览 深色', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1180));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(preview(HazeTheme.dark()));
    await tester.pumpAndSettle();
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/ui_dark.png'));
  });
}
