import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';

/// 全局外观开关：是否启用毛玻璃、是否减少动效。
///
/// 用 [InheritedWidget] 而不是 Provider，是因为设计系统组件（比如 [GlassSurface]）
/// 不该知道状态管理框架的存在——它只需要在树上方读到这两个布尔值。
class GlassScope extends InheritedWidget {
  const GlassScope({
    super.key,
    required this.enabled,
    required this.reduceMotion,
    required super.child,
  });

  final bool enabled;
  final bool reduceMotion;

  static GlassScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<GlassScope>();
    return scope ?? const GlassScope(enabled: true, reduceMotion: false, child: SizedBox.shrink());
  }

  @override
  bool updateShouldNotify(GlassScope oldWidget) =>
      oldWidget.enabled != enabled || oldWidget.reduceMotion != reduceMotion;
}

/// 毛玻璃容器。
///
/// 没有用现成的第三方玻璃包：它们大多把模糊、渐变、描边、阴影糊在一起，
/// 而这里需要单独控制每一层——因为**性能闸门要求能随时退化成不透明**，
/// 而且列表里必须禁用模糊（[GlassSurface] 在 [enabled] 为 false 时零开销）。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.blur = 24,
    this.radius = HazeRadius.xl,
    this.opacity = 0.10,
    this.borderOpacity = 0.14,
    this.padding,
    this.margin,
    this.enabled,
    this.tint,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final double blur;
  final double radius;
  final double opacity;
  final double borderOpacity;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;

  /// 显式覆盖全局开关；为空时读 [GlassScope]。
  final bool? enabled;

  /// 覆盖叠加底色（例如用封面主色染色）。
  final Color? tint;

  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final scope = GlassScope.of(context);
    final isOn = enabled ?? scope.enabled;

    final borderRadius = BorderRadius.circular(radius);

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }

    Widget surface;
    if (!isOn) {
      // 退化路径：一层纯色。这样关闭毛玻璃后不会残留任何模糊开销。
      surface = DecoratedBox(
        decoration: BoxDecoration(
          color: haze.isDark ? haze.surfaceElevated : haze.surface,
          borderRadius: borderRadius,
          border: Border.all(color: haze.separator, width: 0.5),
        ),
        child: content,
      );
    } else {
      final base = tint ?? (haze.isDark ? Colors.white : Colors.white);
      surface = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              base.withValues(alpha: opacity + 0.04),
              base.withValues(alpha: opacity * 0.6),
            ],
          ),
          border: Border.all(color: base.withValues(alpha: borderOpacity), width: 0.5),
        ),
        child: content,
      );

      surface = BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: surface,
      );
    }

    Widget result = ClipRRect(
      borderRadius: borderRadius,
      clipBehavior: clipBehavior,
      child: surface,
    );

    if (margin != null) {
      result = Padding(padding: margin!, child: result);
    }
    return result;
  }
}

/// 贴在屏幕边缘的玻璃条（底部 Tab 栏、迷你播放条、顶部标题栏用）。
///
/// 与 [GlassSurface] 的区别：只有三面圆角可配、背景自带一层渐隐，
/// 让内容滚到下面时不会硬切。
class GlassBar extends StatelessWidget {
  const GlassBar({
    super.key,
    required this.child,
    this.topRadius = 0,
    this.blur = 30,
    this.enabled,
    this.border = const BorderSide(width: 0),
    this.padding,
  });

  final Widget child;
  final double topRadius;
  final double blur;
  final bool? enabled;
  final BorderSide border;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final scope = GlassScope.of(context);
    final isOn = enabled ?? scope.enabled;

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }

    final radius = BorderRadius.vertical(top: Radius.circular(topRadius));

    if (!isOn) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: haze.isDark ? const Color(0xFF161618) : haze.surface,
          borderRadius: radius,
          border: border == const BorderSide(width: 0) ? null : Border.fromBorderSide(border),
        ),
        child: content,
      );
    }

    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (haze.isDark ? const Color(0xFF0E0E10) : Colors.white).withValues(alpha: 0.72),
            borderRadius: radius,
            border: border == const BorderSide(width: 0) ? null : Border.fromBorderSide(border),
          ),
          child: content,
        ),
      ),
    );
  }
}
