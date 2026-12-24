import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';

/// 全局外观开关（历史接口保留）。
///
/// Material 3 重设计后表面改用 surface 色阶，不再做毛玻璃模糊；
/// [enabled] 不再影响渲染，只保留给设置项与旧调用方兼容。
/// [reduceMotion] 仍由动效组件读取。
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

/// Material 3 色阶表面容器（原毛玻璃容器的替代实现，API 不变）。
///
/// 层次靠 surfaceContainer 色阶区分，不用模糊、渐变、重阴影：
/// 默认 [HazeColors.surface]（containerLow），[tint] 可指定染色，
/// [opacity] 不再产生透明叠加，仅在传 tint 时决定染色强度。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.blur = 24,
    this.radius = HazeRadius.lg,
    this.opacity = 0.10,
    this.borderOpacity = 0.14,
    this.padding,
    this.margin,
    this.enabled,
    this.tint,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;

  /// 历史参数：M3 表面不做模糊，保留仅为兼容调用方。
  final double blur;
  final double radius;

  /// 历史参数：仅影响 [tint] 染色混合比例。
  final double opacity;
  final double borderOpacity;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool? enabled;
  final Color? tint;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final borderRadius = BorderRadius.circular(radius);
    final Color base = tint == null
        ? haze.surface
        : Color.alphaBlend(tint!.withValues(alpha: opacity.clamp(0.0, 1.0)), haze.surface);

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }

    Widget result = ClipRRect(
      borderRadius: borderRadius,
      clipBehavior: clipBehavior,
      child: DecoratedBox(
        decoration: BoxDecoration(color: base, borderRadius: borderRadius),
        child: content,
      ),
    );

    if (margin != null) {
      result = Padding(padding: margin!, child: result);
    }
    return result;
  }
}

/// 贴在屏幕边缘的色阶条（底部导航、迷你播放条、顶部标题栏用）。
///
/// Material 3 导航栏标准底色 surfaceContainer，不做模糊与渐隐。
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

  /// 历史参数：M3 表面不做模糊，保留仅为兼容调用方。
  final double blur;
  final bool? enabled;
  final BorderSide border;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }
    final radius = BorderRadius.vertical(top: Radius.circular(topRadius));
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: radius,
        border: border == const BorderSide(width: 0) ? null : Border.fromBorderSide(border),
      ),
      child: content,
    );
  }
}
