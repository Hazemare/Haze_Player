import 'package:material_ui/material_ui.dart';

import 'glass.dart';
import 'haze_colors.dart';
import 'haze_theme.dart';
import 'icons.dart';

/// iOS 式点击反馈：按下轻微缩小 + 变暗，抬手回弹。没有水波纹。
class PressableScale extends StatefulWidget {
  const PressableScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.96,
    this.behavior = HitTestBehavior.opaque,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final HitTestBehavior behavior;

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;

  void _set(bool v) {
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: widget.behavior,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: enabled ? (_) => _set(true) : null,
      onTapUp: enabled ? (_) => _set(false) : null,
      onTapCancel: enabled ? () => _set(false) : null,
      child: AnimatedScale(
        scale: _pressed ? widget.scale : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedOpacity(
          opacity: _pressed ? 0.72 : 1,
          duration: const Duration(milliseconds: 120),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 大标题页头。随内容一起滚动（不做 pinned），与 iOS 一致。
class HazeLargeTitle extends StatelessWidget {
  const HazeLargeTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.lg,
        HazeSpacing.sm,
        HazeSpacing.lg,
        HazeSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(title, style: type.largeTitle),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: type.footnote.copyWith(color: haze.labelTertiary)),
                ],
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// 分组小标题（全大写、小字号、宽字距），iOS 设置页那种。
class HazeSectionHeader extends StatelessWidget {
  const HazeSectionHeader({
    super.key,
    required this.text,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(HazeSpacing.lg, HazeSpacing.lg, HazeSpacing.lg, HazeSpacing.sm),
  });

  final String text;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: type.caption2.copyWith(
                color: haze.labelTertiary,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 1px 分隔线，左侧缩进与内容对齐。
class HazeDivider extends StatelessWidget {
  const HazeDivider({super.key, this.indent = 0, this.endIndent = 0});

  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Padding(
      padding: EdgeInsets.only(left: indent, right: endIndent),
      child: SizedBox(
        height: 0.5,
        child: ColoredBox(color: haze.separator),
      ),
    );
  }
}

/// 圆形玻璃图标按钮（后退、更多、关闭）。
///
/// [scrim] 用于"背后是深色画面"的场合（如全屏播放器）：毛玻璃叠在纯黑视频上
/// 几乎不可见，必须压一层实色半透明底，图标才立得起来。
class HazeCircleButton extends StatelessWidget {
  const HazeCircleButton({
    super.key,
    required this.icon,
    this.onTap,
    this.size = 32,
    this.glass = true,
    this.scrim,
    this.iconColor,
  });

  final HazeIconData icon;
  final VoidCallback? onTap;
  final double size;
  final bool glass;
  final Color? scrim;

  /// 图标颜色。**播放器里必须显式传白色**：默认取 `haze.label`，
  /// 浅色主题下是近黑色，压在黑色视频上等于没有图标（真机截图确认过）。
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final iconWidget = SizedBox(
      width: size,
      height: size,
      child: Center(
        child: HazeIcon(icon, size: size * 0.44, color: iconColor ?? haze.label),
      ),
    );

    Widget body;
    if (scrim != null) {
      body = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: scrim, shape: BoxShape.circle),
        child: iconWidget,
      );
    } else if (glass) {
      body = GlassSurface(
        radius: size / 2,
        blur: 18,
        opacity: 0.12,
        child: iconWidget,
      );
    } else {
      body = iconWidget;
    }

    return PressableScale(onTap: onTap, scale: 0.9, child: body);
  }
}

/// 空状态占位。
class HazeEmptyState extends StatelessWidget {
  const HazeEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  final HazeIconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(HazeSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: haze.surface.withValues(alpha: haze.isDark ? 0.6 : 1),
              ),
              child: HazeIcon(icon, size: 30, color: haze.labelTertiary),
            ),
            const SizedBox(height: HazeSpacing.lg),
            Text(title, style: type.headline, textAlign: TextAlign.center),
            if (description != null) ...<Widget>[
              const SizedBox(height: HazeSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  description!,
                  style: type.footnote,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            if (action != null) ...<Widget>[
              const SizedBox(height: HazeSpacing.xl),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 主要按钮（iOS 填充胶囊）。
class HazePrimaryButton extends StatelessWidget {
  const HazePrimaryButton({
    super.key,
    required this.label,
    this.onTap,
    this.icon,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onTap;
  final HazeIconData? icon;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    final button = PressableScale(
      onTap: onTap,
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl),
        decoration: BoxDecoration(
          color: haze.accent,
          borderRadius: BorderRadius.circular(HazeRadius.pill),
        ),
        child: Row(
          mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              HazeIcon(icon!, size: 17, color: Colors.white),
              const SizedBox(width: HazeSpacing.sm),
            ],
            Text(
              label,
              style: type.headline.copyWith(color: Colors.white, fontSize: 16),
            ),
          ],
        ),
      ),
    );
    return expanded ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// 次要按钮（玻璃底、描边）。
class HazeSecondaryButton extends StatelessWidget {
  const HazeSecondaryButton({
    super.key,
    required this.label,
    this.onTap,
    this.icon,
  });

  final String label;
  final VoidCallback? onTap;
  final HazeIconData? icon;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    return PressableScale(
      onTap: onTap,
      child: GlassSurface(
        radius: HazeRadius.pill,
        blur: 16,
        opacity: 0.10,
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl),
        child: SizedBox(
          height: 44,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                HazeIcon(icon!, size: 17, color: haze.label),
                const SizedBox(width: HazeSpacing.sm),
              ],
              Text(label, style: type.headline.copyWith(fontSize: 16)),
            ],
          ),
        ),
      ),
    );
  }
}
