import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/haze_colors.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import 'mini_player.dart';

class _TabSpec {
  const _TabSpec({required this.label, required this.icon, required this.activeIcon});
  final String label;
  final HazeIconData icon;
  final HazeIconData activeIcon;
}

/// Tab（2026-12-24 重构）：首页 / 资料库 / 发现 / 我的。
/// 搜索从各页顶部胶囊推入；设置收进「我的」；抽屉退役。
///
/// Material 3 NavigationBar：选中态是 secondaryContainer 药丸指示器 +
/// 填充图标，未选中是描边图标 + onSurfaceVariant——图标填充/描边二分
/// 正是 Material Symbols 的选中语义，不混排。
const List<_TabSpec> _tabs = <_TabSpec>[
  _TabSpec(label: '首页', icon: HazeIcons.home, activeIcon: HazeIcons.homeFilled),
  _TabSpec(label: '资料库', icon: HazeIcons.musicLibrary, activeIcon: HazeIcons.musicLibrary),
  _TabSpec(label: '发现', icon: HazeIcons.compass, activeIcon: HazeIcons.compassFilled),
  _TabSpec(label: '我的', icon: HazeIcons.settings, activeIcon: HazeIcons.settings),
];

class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  void _onTap(int index) {
    navigationShell.goBranch(index, initialLocation: index == navigationShell.currentIndex);
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bool wide = HazeLayout.isExpanded(MediaQuery.sizeOf(context).width);

    // 宽屏（折叠屏展开/平板）：M3 NavigationRail 在左，内容列居中限宽，
    // 迷你播放器贴内容列底部；窄屏保持底部 NavigationBar。
    if (wide) {
      return Scaffold(
        backgroundColor: haze.background,
        body: Row(
          children: <Widget>[
            NavigationRail(
              selectedIndex: navigationShell.currentIndex,
              onDestinationSelected: _onTap,
              destinations: <NavigationRailDestination>[
                for (final _TabSpec tab in _tabs)
                  NavigationRailDestination(
                    icon: HazeIcon(tab.icon, size: 24, color: scheme.onSurfaceVariant),
                    selectedIcon: HazeIcon(
                      tab.activeIcon,
                      size: 24,
                      color: scheme.onSecondaryContainer,
                    ),
                    label: Text(tab.label),
                  ),
              ],
            ),
            Expanded(
              child: Column(
                children: <Widget>[
                  Expanded(child: navigationShell),
                  const MiniPlayerBar(),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: haze.background,
      body: navigationShell,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const MiniPlayerBar(),
          NavigationBar(
            selectedIndex: navigationShell.currentIndex,
            onDestinationSelected: _onTap,
            destinations: <Widget>[
              for (final _TabSpec tab in _tabs)
                NavigationDestination(
                  icon: HazeIcon(tab.icon, size: 24, color: scheme.onSurfaceVariant),
                  selectedIcon: HazeIcon(
                    tab.activeIcon,
                    size: 24,
                    color: scheme.onSecondaryContainer,
                  ),
                  label: tab.label,
                  tooltip: tab.label,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
