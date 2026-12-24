import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'haze_theme.dart';
import 'icons.dart';
import 'layout.dart';

/// 点击反馈：按下轻微缩小 + 变暗，抬手回弹（卡片类表面用；
/// 按钮类已改走 Material 水波纹）。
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
        duration: HazeDuration.fast,
        curve: HazeMotion.standard,
        child: AnimatedOpacity(
          opacity: _pressed ? 0.72 : 1,
          duration: HazeDuration.fast,
          curve: HazeMotion.standard,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 大标题页头（Material 3 headlineMedium 28）。随内容一起滚动，不做 pinned。
/// 各一级页面共用同一字号与边距；[leading] 放汉堡/返回（48 触控目标），
/// [actions] 放右侧操作。
class HazeLargeTitle extends StatelessWidget {
  const HazeLargeTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, HazeSpacing.xl, margin, HazeSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          if (leading != null) ...<Widget>[leading!, const SizedBox(width: HazeSpacing.sm)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(title, style: type.title1, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: HazeSpacing.xs),
                  Text(
                    subtitle!,
                    style: type.subheadline.copyWith(color: haze.labelSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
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

/// 分组标题（Material 3 titleMedium 16 半粗）：层级靠字号字重，
/// 不再用主色小字——主色只留给可操作元素。
class HazeSectionHeader extends StatelessWidget {
  const HazeSectionHeader({super.key, required this.text, this.trailing, this.padding});

  final String text;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: padding ?? EdgeInsets.fromLTRB(margin, HazeSpacing.xl, margin, HazeSpacing.sm),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text,
              style: type.headline.copyWith(fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 1px 分隔线，左侧缩进与内容对齐。颜色降一档透明度，
/// 分隔靠留白与色阶，线本身退后（DESIGN.md Elevation）。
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
        child: ColoredBox(color: haze.separator.withValues(alpha: 0.55)),
      ),
    );
  }
}

/// 圆形色阶图标按钮（后退、更多、关闭）：surfaceContainerHigh 底。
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
    this.semanticLabel,
  });

  final HazeIconData icon;
  final VoidCallback? onTap;
  final double size;
  final bool glass;
  final Color? scrim;

  /// 图标颜色。**播放器里必须显式传白色**：默认取 `haze.label`，
  /// 浅色主题下是近黑色，压在黑色视频上等于没有图标（真机截图确认过）。
  final Color? iconColor;

  /// 无障碍标签（图标按钮没有可见文字时必填）。
  final String? semanticLabel;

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
      body = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          shape: BoxShape.circle,
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.5,
          ),
        ),
        child: iconWidget,
      );
    } else {
      body = iconWidget;
    }

    // 视觉圆可以是 32/40，但触控目标一律补到 48（M3 最小目标）。
    final Widget target = SizedBox(
      width: HazeLayout.minTouchTarget,
      height: HazeLayout.minTouchTarget,
      child: Center(child: body),
    );
    return Semantics(
      label: semanticLabel,
      button: onTap != null,
      child: PressableScale(onTap: onTap, scale: 0.9, child: target),
    );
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
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl, vertical: HazeSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.55),
              ),
              child: Center(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Theme.of(context).colorScheme.secondaryContainer,
                  ),
                  child: HazeIcon(
                    icon,
                    size: 28,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
            const SizedBox(height: HazeSpacing.xl),
            Text(title, style: type.headline, textAlign: TextAlign.center),
            if (description != null) ...<Widget>[
              const SizedBox(height: HazeSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  description!,
                  style: type.subheadline.copyWith(color: haze.labelSecondary),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            if (action != null) ...<Widget>[const SizedBox(height: HazeSpacing.xl), action!],
          ],
        ),
      ),
    );
  }
}

/// 主要按钮（Material 3 FilledButton，胶囊形）。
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
    final scheme = Theme.of(context).colorScheme;
    final button = FilledButton(
      onPressed: onTap,
      child: Row(
        mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            HazeIcon(icon!, size: 18, color: scheme.onPrimary),
            const SizedBox(width: HazeSpacing.sm),
          ],
          Text(label),
        ],
      ),
    );
    return expanded ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// 次要按钮（Material 3 OutlinedButton，胶囊形）。
class HazeSecondaryButton extends StatelessWidget {
  const HazeSecondaryButton({super.key, required this.label, this.onTap, this.icon});

  final String label;
  final VoidCallback? onTap;
  final HazeIconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return OutlinedButton(
      onPressed: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            HazeIcon(icon!, size: 18, color: scheme.primary),
            const SizedBox(width: HazeSpacing.sm),
          ],
          Text(label),
        ],
      ),
    );
  }
}

/// 一级页顶部搜索胶囊（2026-12-24 重构：搜索不再占 Tab）。
/// 点击推入搜索页；本身不是输入框，避免一级页弹键盘。
class HazeSearchPill extends StatelessWidget {
  const HazeSearchPill({super.key, required this.onTap, this.hint = '搜索歌曲、视频、专辑'});

  final VoidCallback onTap;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, HazeSpacing.sm, margin, HazeSpacing.md),
      child: Semantics(
        label: '搜索',
        button: true,
        child: PressableScale(
          onTap: onTap,
          scale: 0.98,
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(HazeRadius.pill),
            ),
            child: Row(
              children: <Widget>[
                HazeIcon(HazeIcons.search, size: 22, color: haze.labelSecondary),
                const SizedBox(width: HazeSpacing.md),
                Expanded(
                  child: Text(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.body.copyWith(color: haze.labelSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一级页页头：小品牌行 + 大标题 + 副标题，右侧操作。
/// 与旧 HazeLargeTitle 的区别：标题上方有品牌/上下文小字，
/// 页面层级一眼可辨；搜索胶囊紧随其下（页面自行放置）。
class HazePageHeader extends StatelessWidget {
  const HazePageHeader({
    super.key,
    required this.title,
    this.eyebrow,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? eyebrow;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, HazeSpacing.xl, margin, HazeSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (eyebrow != null) ...<Widget>[
                  Text(
                    eyebrow!,
                    style: type.caption2.copyWith(
                      color: haze.accent,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.xs),
                ],
                Text(title, style: type.largeTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: HazeSpacing.xs),
                  Text(
                    subtitle!,
                    style: type.subheadline.copyWith(color: haze.labelSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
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
