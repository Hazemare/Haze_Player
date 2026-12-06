import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import 'mini_player.dart';

class _TabSpec {
  const _TabSpec({required this.label, required this.icon, required this.activeIcon});
  final String label;
  final HazeIconData icon;
  final HazeIconData activeIcon;
}

/// v2 的 Tab：首页、发现、搜索。设置/关于进抽屉，浏览从首页进，
/// 视频不再有独立入口（视频只从浏览、发现与系统调用进来）。
const List<_TabSpec> _tabs = <_TabSpec>[
  _TabSpec(label: '首页', icon: HazeIcons.home, activeIcon: HazeIcons.homeFilled),
  _TabSpec(label: '发现', icon: HazeIcons.compass, activeIcon: HazeIcons.compassFilled),
  _TabSpec(label: '搜索', icon: HazeIcons.search, activeIcon: HazeIcons.search),
];

class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  void _onTap(int index) {
    navigationShell.goBranch(
      index,
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final double bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Scaffold(
      backgroundColor: haze.background,
      body: navigationShell,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const MiniPlayerBar(),
          GlassBar(
            blur: 32,
            border: BorderSide(color: haze.separator, width: 0.5),
            child: Padding(
              padding: EdgeInsets.only(
                bottom: bottomInset > 0 ? bottomInset - 4 : HazeSpacing.sm,
              ),
              child: SizedBox(
                height: 52,
                child: Row(
                  children: <Widget>[
                    for (int i = 0; i < _tabs.length; i++)
                      Expanded(
                        child: _TabButton(
                          spec: _tabs[i],
                          selected: navigationShell.currentIndex == i,
                          onTap: () => _onTap(i),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({required this.spec, required this.selected, required this.onTap});

  final _TabSpec spec;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final Color color = selected ? haze.accent : haze.labelTertiary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          HazeIcon(selected ? spec.activeIcon : spec.icon, size: 23, color: color),
          const SizedBox(height: 3),
          Text(
            spec.label,
            style: type.caption2.copyWith(
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}
