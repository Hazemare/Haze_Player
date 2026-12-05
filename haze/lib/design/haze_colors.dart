import 'package:material_ui/material_ui.dart';

/// Haze 的语义色板，挂在 [Theme] 上，深浅两套共用同一组语义名。
///
/// 取色参照 iOS 深色/浅色的系统语义色（label / secondaryLabel / tertiaryLabel
/// / separator / systemBackground ...），这样毛玻璃叠上去之后的层次感是对的。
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

  static HazeColors dark() => const HazeColors(
        background: Color(0xFF000000),
        surface: Color(0xFF1C1C1E),
        surfaceElevated: Color(0xFF2C2C2E),
        surfaceTertiary: Color(0xFF3A3A3C),
        separator: Color(0x1FFFFFFF),
        label: Color(0xFFFFFFFF),
        labelSecondary: Color(0x99EBEBF5),
        labelTertiary: Color(0x4DEBEBF5),
        accent: Color(0xFFFA2D48),
        destructive: Color(0xFFFF453A),
        glassTint: Color(0xFF1C1C1E),
        glassBorder: Color(0x24FFFFFF),
        isDark: true,
      );

  static HazeColors light() => const HazeColors(
        background: Color(0xFFF2F2F7),
        surface: Color(0xFFFFFFFF),
        surfaceElevated: Color(0xFFFFFFFF),
        surfaceTertiary: Color(0xFFE5E5EA),
        separator: Color(0x1F000000),
        label: Color(0xFF000000),
        labelSecondary: Color(0x993C3C43),
        labelTertiary: Color(0x4D3C3C43),
        accent: Color(0xFFE8213E),
        destructive: Color(0xFFFF3B30),
        glassTint: Color(0xFFFFFFFF),
        glassBorder: Color(0x33FFFFFF),
        isDark: false,
      );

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

/// 圆角阶梯。
abstract final class HazeRadius {
  static const double xs = 6;
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double xl = 28;
  static const double pill = 999;
}

/// 动效时长。
abstract final class HazeDuration {
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration base = Duration(milliseconds: 250);
  static const Duration slow = Duration(milliseconds: 400);
}
