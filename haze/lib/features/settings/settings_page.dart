import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/prefs/settings.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final settings = ref.watch(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 120),
          children: <Widget>[
            const HazeLargeTitle(title: '设置'),

            const HazeSectionHeader(text: '外观'),
            _Group(children: <Widget>[
              _ChoiceRow<HazeThemeMode>(
                label: '主题',
                value: settings.themeMode,
                options: const <HazeThemeMode, String>{
                  HazeThemeMode.system: '跟随系统',
                  HazeThemeMode.light: '浅色',
                  HazeThemeMode.dark: '深色',
                },
                onChanged: controller.setThemeMode,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '毛玻璃效果',
                description: '关闭可提升滚动流畅度',
                value: settings.glassEnabled,
                onChanged: controller.setGlassEnabled,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '减少动效',
                value: settings.reduceMotion,
                onChanged: controller.setReduceMotion,
              ),
            ]),

            const HazeSectionHeader(text: '播放'),
            _Group(children: <Widget>[
              _ChoiceRow<double>(
                label: '默认倍速',
                value: settings.defaultRate,
                options: <double, String>{
                  0.75: '0.75×',
                  1.0: '1×',
                  1.25: '1.25×',
                  1.5: '1.5×',
                },
                onChanged: controller.setDefaultRate,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _ChoiceRow<int>(
                label: '双击跳转',
                value: settings.doubleTapSeekSeconds,
                options: const <int, String>{5: '5 秒', 10: '10 秒', 15: '15 秒', 30: '30 秒'},
                onChanged: controller.setDoubleTapSeekSeconds,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '自动续播',
                description: '记住上次看到的位置',
                value: settings.autoResume,
                onChanged: controller.setAutoResume,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '后台播放',
                description: '退出后继续播放并在通知栏显示控制',
                value: settings.backgroundPlayback,
                onChanged: controller.setBackgroundPlayback,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '播放时保持屏幕常亮',
                value: settings.screenAwakeWhilePlaying,
                onChanged: controller.setScreenAwake,
              ),
            ]),

            const HazeSectionHeader(text: '手势'),
            _Group(children: <Widget>[
              _SwitchRow(
                label: '左半屏上下滑动调亮度',
                value: settings.gestureBrightness,
                onChanged: controller.setGestureBrightness,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '右半屏上下滑动调音量',
                value: settings.gestureVolume,
                onChanged: controller.setGestureVolume,
              ),
              const HazeDivider(indent: HazeSpacing.lg),
              _SwitchRow(
                label: '横向滑动调整进度',
                value: settings.gestureSeek,
                onChanged: controller.setGestureSeek,
              ),
            ]),

            const HazeSectionHeader(text: '关于'),
            _Group(children: <Widget>[
              _InfoRow(label: '版本', value: '0.1.0'),
              const HazeDivider(indent: HazeSpacing.lg),
              _InfoRow(label: '播放内核', value: 'libmpv / FFmpeg'),
            ]),
          ],
        ),
      ),
    );
  }
}

/// iOS 设置页那种成组卡片。
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
      decoration: BoxDecoration(
        color: haze.isDark ? haze.surface.withValues(alpha: 0.9) : haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.md),
      ),
      child: Column(children: children),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.value,
    required this.onChanged,
    this.description,
  });

  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, HazeSpacing.md, HazeSpacing.md, HazeSpacing.md),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: type.body.copyWith(fontSize: 16)),
                if (description != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(description!, style: type.caption.copyWith(color: haze.labelTertiary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: HazeSpacing.md),
          Transform.scale(
            scale: 0.86,
            child: CupertinoSwitch(
              value: value,
              activeTrackColor: haze.accent,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, HazeSpacing.md, HazeSpacing.md, HazeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: type.body.copyWith(fontSize: 16)),
          const SizedBox(height: HazeSpacing.sm),
          Wrap(
            spacing: HazeSpacing.sm,
            runSpacing: HazeSpacing.sm,
            children: <Widget>[
              for (final MapEntry<T, String> entry in options.entries)
                GestureDetector(
                  onTap: () => onChanged(entry.key),
                  child: AnimatedContainer(
                    duration: HazeDuration.fast,
                    padding: const EdgeInsets.symmetric(
                      horizontal: HazeSpacing.lg,
                      vertical: HazeSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      color: entry.key == value ? haze.accent : haze.surfaceTertiary,
                      borderRadius: BorderRadius.circular(HazeRadius.pill),
                    ),
                    child: Text(
                      entry.value,
                      style: type.caption.copyWith(
                        fontSize: 13,
                        color: entry.key == value ? Colors.white : haze.labelSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: HazeSpacing.md),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: type.body.copyWith(fontSize: 16))),
          Text(value, style: type.subheadline.copyWith(color: haze.labelTertiary)),
        ],
      ),
    );
  }
}
