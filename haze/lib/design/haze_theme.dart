import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';

/// 字体策略。
///
/// **主字体必须显式指定，不能留给系统默认。** 实测在 HyperOS 上把系统字体换成楷体后，
/// Flutter 的中文全部变成楷体：因为系统默认字体本身含有中文字形，Skia 根本不会走到
/// `fontFamilyFallback` 那一步——fallback 只在**主字体缺字**时才生效。
///
/// 这里把主字体钉到 Android 的 `sans-serif` 族，并保留一条无衬线链兜底，
/// 让 App 的观感不被用户的系统字体选择带偏。
abstract final class HazeFonts {
  /// 主字体族。Android 的 fonts.xml 里 "sans-serif" 是必定存在的通用无衬线族。
  static const String primary = 'sans-serif';

  static const List<String> cjkFallback = <String>[
    'MiSans',
    'MiSans VF',
    'HarmonyOS Sans SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Source Han Sans SC',
    'Droid Sans Fallback',
    'sans-serif',
  ];
}

/// iOS 语义字号与字重。
///
/// 用 [ThemeExtension] 而不是 Material 的 `displayLarge/bodyMedium` 那套命名，
/// 因为那套名字和"标题 / 正文 / 脚注"的实际用途对不上，读代码时反复要翻译一次。
@immutable
class HazeType extends ThemeExtension<HazeType> {
  const HazeType({
    required this.largeTitle,
    required this.title1,
    required this.title2,
    required this.title3,
    required this.headline,
    required this.body,
    required this.callout,
    required this.subheadline,
    required this.footnote,
    required this.caption,
    required this.caption2,
    required this.numeric,
  });

  final TextStyle largeTitle;
  final TextStyle title1;
  final TextStyle title2;
  final TextStyle title3;
  final TextStyle headline;
  final TextStyle body;
  final TextStyle callout;
  final TextStyle subheadline;
  final TextStyle footnote;
  final TextStyle caption;
  final TextStyle caption2;

  /// 时长、进度这类需要等宽数字的场合。用 tabular figures 避免跳字。
  final TextStyle numeric;

  static HazeType of(BuildContext context) {
    return Theme.of(context).extension<HazeType>() ?? _default(Color(0xFFFFFFFF));
  }

  static HazeType _default(Color color) {
    TextStyle s(double size, FontWeight weight, {double? height, double spacing = 0}) =>
        TextStyle(
          fontSize: size,
          fontWeight: weight,
          height: height,
          letterSpacing: spacing,
          color: color,
          fontFamily: HazeFonts.primary,
          fontFamilyFallback: HazeFonts.cjkFallback,
        );
    return HazeType(
      largeTitle: s(34, FontWeight.w700, spacing: -0.6),
      title1: s(28, FontWeight.w700, spacing: -0.4),
      title2: s(22, FontWeight.w700, spacing: -0.3),
      title3: s(20, FontWeight.w600, spacing: -0.2),
      headline: s(17, FontWeight.w600, spacing: -0.1),
      body: s(17, FontWeight.w400),
      callout: s(16, FontWeight.w400),
      subheadline: s(15, FontWeight.w400),
      footnote: s(13, FontWeight.w400),
      caption: s(12, FontWeight.w400),
      caption2: s(11, FontWeight.w400),
      numeric: s(13, FontWeight.w500).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }

  @override
  HazeType copyWith({
    TextStyle? largeTitle,
    TextStyle? title1,
    TextStyle? title2,
    TextStyle? title3,
    TextStyle? headline,
    TextStyle? body,
    TextStyle? callout,
    TextStyle? subheadline,
    TextStyle? footnote,
    TextStyle? caption,
    TextStyle? caption2,
    TextStyle? numeric,
  }) {
    return HazeType(
      largeTitle: largeTitle ?? this.largeTitle,
      title1: title1 ?? this.title1,
      title2: title2 ?? this.title2,
      title3: title3 ?? this.title3,
      headline: headline ?? this.headline,
      body: body ?? this.body,
      callout: callout ?? this.callout,
      subheadline: subheadline ?? this.subheadline,
      footnote: footnote ?? this.footnote,
      caption: caption ?? this.caption,
      caption2: caption2 ?? this.caption2,
      numeric: numeric ?? this.numeric,
    );
  }

  @override
  HazeType lerp(ThemeExtension<HazeType>? other, double t) {
    if (other is! HazeType) return this;
    TextStyle l(TextStyle a, TextStyle b) => TextStyle.lerp(a, b, t)!;
    return HazeType(
      largeTitle: l(largeTitle, other.largeTitle),
      title1: l(title1, other.title1),
      title2: l(title2, other.title2),
      title3: l(title3, other.title3),
      headline: l(headline, other.headline),
      body: l(body, other.body),
      callout: l(callout, other.callout),
      subheadline: l(subheadline, other.subheadline),
      footnote: l(footnote, other.footnote),
      caption: l(caption, other.caption),
      caption2: l(caption2, other.caption2),
      numeric: l(numeric, other.numeric),
    );
  }
}

/// 组装 Haze 的 [ThemeData]。
abstract final class HazeTheme {
  static ThemeData dark() => _build(HazeColors.dark());

  static ThemeData light() => _build(HazeColors.light());

  static ThemeData _build(HazeColors c) {
    final brightness = c.isDark ? Brightness.dark : Brightness.light;
    final scheme = ColorScheme.fromSeed(
      seedColor: c.accent,
      brightness: brightness,
    ).copyWith(
      surface: c.background,
      primary: c.accent,
      onPrimary: Colors.white,
      error: c.destructive,
    );

    final type = _type(c);

    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: c.background,
      canvasColor: c.background,
      dividerColor: c.separator,
      fontFamily: HazeFonts.primary,
      fontFamilyFallback: HazeFonts.cjkFallback,
      // iOS 没有水波纹：所有点击反馈都靠自身缩放/变暗，Material 的 splash 一律关掉。
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      textTheme: _textTheme(type),
      extensions: <ThemeExtension<dynamic>>[c, type],
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
          TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.accent,
        linearTrackColor: c.surfaceTertiary,
        circularTrackColor: Colors.transparent,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: c.label,
        inactiveTrackColor: c.labelTertiary,
        thumbColor: c.label,
        trackHeight: 3,
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.surfaceElevated,
        contentTextStyle: type.subheadline,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  static HazeType _type(HazeColors c) {
    final base = HazeType._default(c.label);
    return base.copyWith(
      largeTitle: base.largeTitle.copyWith(color: c.label),
      title1: base.title1.copyWith(color: c.label),
      title2: base.title2.copyWith(color: c.label),
      title3: base.title3.copyWith(color: c.label),
      headline: base.headline.copyWith(color: c.label),
      body: base.body.copyWith(color: c.label),
      callout: base.callout.copyWith(color: c.label),
      subheadline: base.subheadline.copyWith(color: c.labelSecondary),
      footnote: base.footnote.copyWith(color: c.labelSecondary),
      caption: base.caption.copyWith(color: c.labelTertiary),
      caption2: base.caption2.copyWith(color: c.labelTertiary),
      numeric: base.numeric.copyWith(color: c.labelSecondary),
    );
  }

  static TextTheme _textTheme(HazeType t) {
    return TextTheme(
      displayLarge: t.largeTitle,
      displayMedium: t.title1,
      displaySmall: t.title2,
      headlineLarge: t.title3,
      headlineMedium: t.headline,
      headlineSmall: t.subheadline.copyWith(fontWeight: FontWeight.w600),
      titleLarge: t.title2,
      titleMedium: t.headline,
      titleSmall: t.callout.copyWith(fontWeight: FontWeight.w500),
      bodyLarge: t.body,
      bodyMedium: t.callout,
      bodySmall: t.footnote,
      labelLarge: t.callout.copyWith(fontWeight: FontWeight.w500),
      labelMedium: t.caption,
      labelSmall: t.caption2,
    );
  }
}
