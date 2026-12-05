import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import 'mini_player.dart';

class _TabSpec {
  const _TabSpec({required this.label, required this.icon, required this.activeIcon});
  final String label;
  final IconData icon;
  final IconData activeIcon;
}

const List<_TabSpec> _tabs = <_TabSpec>[
  _TabSpec(label: '视频', icon: Icons.video_library_outlined, activeIcon: Icons.video_library_rounded),
  _TabSpec(label: '音乐', icon: Icons.library_music_outlined, activeIcon: Icons.library_music_rounded),
  _TabSpec(label: '列表', icon: Icons.queue_music_outlined, activeIcon: Icons.queue_music_rounded),
  _TabSpec(label: '浏览', icon: Icons.folder_outlined, activeIcon: Icons.folder_rounded),
  _TabSpec(label: '设置', icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded),
];

/// 应用外壳：内容区 + 底部玻璃 Tab 栏。
///
/// 迷你播放条还没接上，等播放控制器就位后插在 [bottomNavigationBar] 的 Column 里。
class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  void _onTap(int index) {
    // 再次点击当前 Tab 时回到该分支的根页面，与 iOS 行为一致。
    navigationShell.goBranch(
      index,
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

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
              padding: EdgeInsets.only(bottom: bottomInset > 0 ? bottomInset - 4 : HazeSpacing.sm),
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
    final color = selected ? haze.accent : haze.labelTertiary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          AnimatedSwitcher(
            duration: HazeDuration.fast,
            child: Icon(
              selected ? spec.activeIcon : spec.icon,
              key: ValueKey<bool>(selected),
              size: 24,
              color: color,
            ),
          ),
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
