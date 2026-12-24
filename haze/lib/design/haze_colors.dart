import 'package:material_ui/material_ui.dart';

/// Haze 的语义色板，挂在 [Theme] 上，深浅两套共用同一组语义名。
///
/// Material 3 / Material You 风格：所有语义色都从 [ColorScheme] 的
/// surface 色阶派生（surface → containerLow → container → containerHighest），
/// 层次靠色阶而不是阴影、模糊或描边。动态取色可用时 scheme 来自系统壁纸，
/// 取不到时用谷歌蓝种子色生成，见 HazeTheme。
@immutable
class HazeColors extends ThemeExtension<HazeColors> {
  const HazeColors({
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceTertiary,
    required this.separator,
    required this.label,
    required this.labelSecondary,
    required this.labelTertiary,
    required this.accent,
    required this.destructive,
    required this.glassTint,
    required this.glassBorder,
    required this.isDark,
  });

  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceTertiary;
  final Color separator;

  final Color label;
  final Color labelSecondary;
  final Color labelTertiary;

  final Color accent;
  final Color destructive;

  /// 毛玻璃叠加层的底色（通常为白色 + 极低透明度）。
  final Color glassTint;

  /// 毛玻璃边缘的 1px 高光。
  final Color glassBorder;

  final bool isDark;

  /// 谷歌蓝种子色：动态取色不可用时的回退。
  static const Color seed = Color(0xFF0B57D0);

  static HazeColors dark([Color seedColor = seed]) =>
      HazeColors.fromScheme(ColorScheme.fromSeed(seedColor: seedColor, brightness: Brightness.dark));

  static HazeColors light([Color seedColor = seed]) =>
      HazeColors.fromScheme(ColorScheme.fromSeed(seedColor: seedColor, brightness: Brightness.light));

  /// 从 Material 3 [ColorScheme] 派生全部语义色。
  factory HazeColors.fromScheme(ColorScheme scheme) {
    final bool dark = scheme.brightness == Brightness.dark;
    return HazeColors(
      background: scheme.surface,
      surface: scheme.surfaceContainerLow,
      surfaceElevated: scheme.surfaceContainer,
      surfaceTertiary: scheme.surfaceContainerHighest,
      separator: scheme.outlineVariant,
      label: scheme.onSurface,
      labelSecondary: scheme.onSurfaceVariant,
      labelTertiary: scheme.outline,
      accent: scheme.primary,
      destructive: scheme.error,
      glassTint: scheme.surfaceContainer,
      glassBorder: scheme.outlineVariant,
      isDark: dark,
    );
  }

  /// 当前主题下的语义色；不在 Haze 主题里时退化为深色。
  static HazeColors of(BuildContext context) {
    final ext = Theme.of(context).extension<HazeColors>();
    return ext ?? dark();
  }

  @override
  HazeColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceTertiary,
    Color? separator,
    Color? label,
    Color? labelSecondary,
    Color? labelTertiary,
    Color? accent,
    Color? destructive,
    Color? glassTint,
    Color? glassBorder,
    bool? isDark,
  }) {
    return HazeColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceTertiary: surfaceTertiary ?? this.surfaceTertiary,
      separator: separator ?? this.separator,
      label: label ?? this.label,
      labelSecondary: labelSecondary ?? this.labelSecondary,
      labelTertiary: labelTertiary ?? this.labelTertiary,
      accent: accent ?? this.accent,
      destructive: destructive ?? this.destructive,
      glassTint: glassTint ?? this.glassTint,
      glassBorder: glassBorder ?? this.glassBorder,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  HazeColors lerp(ThemeExtension<HazeColors>? other, double t) {
    if (other is! HazeColors) return this;
    return HazeColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceTertiary: Color.lerp(surfaceTertiary, other.surfaceTertiary, t)!,
      separator: Color.lerp(separator, other.separator, t)!,
      label: Color.lerp(label, other.label, t)!,
      labelSecondary: Color.lerp(labelSecondary, other.labelSecondary, t)!,
      labelTertiary: Color.lerp(labelTertiary, other.labelTertiary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      destructive: Color.lerp(destructive, other.destructive, t)!,
      glassTint: Color.lerp(glassTint, other.glassTint, t)!,
      glassBorder: Color.lerp(glassBorder, other.glassBorder, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

/// 间距阶梯（4 的倍数），避免各页面各写一套魔法数字。
abstract final class HazeSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
}

/// 圆角阶梯（Material 3 shape 体系：extraSmall 4 / small 8 / medium 12 /
/// large 16 / extraLarge 28，按钮与指示器用 pill）。
/// [card] 20 是卡片专用档（M3 Expressive 的大圆角卡面），
/// [cover] 14 是封面位专用档；令牌出处见仓库根 DESIGN.md。
abstract final class HazeRadius {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double cover = 14;
  static const double lg = 16;
  static const double card = 20;
  static const double xl = 28;
  static const double pill = 999;
}

/// 动效时长。
abstract final class HazeDuration {
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration base = Duration(milliseconds: 250);
  static const Duration slow = Duration(milliseconds: 400);
}

/// 动效曲线（Material 标准缓动）。交互过渡只用这三条，
/// 不用 ease-in、不做闲置循环动画。
abstract final class HazeMotion {
  /// 标准：进出同屏的元素。
  static const Curve standard = Curves.easeOutCubic;

  /// 强调减速：新元素入场（弹层、卡片展开）。
  static const Curve emphasizedDecelerate = Cubic(0.05, 0.7, 0.1, 1);

  /// 强调加速：元素离场。
  static const Curve emphasizedAccelerate = Cubic(0.3, 0, 0.8, 0.15);
}
