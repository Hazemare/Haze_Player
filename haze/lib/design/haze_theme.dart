import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';

/// 字体策略。
///
/// **必须内置字体，不能依赖系统字体。** 实测在 HyperOS 上把系统字体换成楷体后：
/// ① `fontFamilyFallback` 完全无效 —— 它只在**主字体缺字**时才触发，
///    而系统字体本身含有全部中文字形，永远走不到回退；
/// ② 即使显式写 `fontFamily: 'sans-serif'` 也没用 —— 换字体时替换的是整张字体表，
///    `sans-serif` 族本身也指向了楷体。
///
/// 所以这里用内置的 Inter（拉丁/数字）+ NotoSansSC（中文子集），
/// 靠"Inter 没有中文字形"这一点自然回退到中文字体，与系统字体彻底解耦。
abstract final class HazeFonts {
  /// 主字体：拉丁字母与数字。
  static const String primary = 'Inter';

  /// 中文字体（GB2312 子集，3.9 MB）。Inter 缺中文字形时回退到这里。
  static const String cjk = 'NotoSansSC';

  static const List<String> cjkFallback = <String>[cjk];
}

/// 语义字号与字重，数值对齐 Material 3 type scale
/// （headlineLarge 32 / headlineMedium 28 / headlineSmall 24 / titleLarge 22 /
/// titleMedium 16 / bodyLarge 16 / bodyMedium 14 / label 与 caption 12/11），
/// 谷歌式排版：标题克制字重、正文 16、次要信息降一档。
///
/// 用 [ThemeExtension] 保留"标题 / 正文 / 脚注"的语义命名，调用方不用翻译
/// Material 的 displayLarge/bodyMedium。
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
    // 标题 600 字重 + 轻微负字距建立层级（DESIGN.md Typography）；
    // 中文正文不加宽字距，0.5 的 tracking 在中文下会显得松散。
    return HazeType(
      largeTitle: s(32, FontWeight.w600, height: 1.25, spacing: -0.32),
      title1: s(28, FontWeight.w600, height: 1.29, spacing: -0.28),
      title2: s(24, FontWeight.w600, height: 1.33, spacing: -0.12),
      title3: s(22, FontWeight.w500, height: 1.27),
      headline: s(16, FontWeight.w600, height: 1.5, spacing: 0.15),
      body: s(16, FontWeight.w400, height: 1.5, spacing: 0.25),
      callout: s(15, FontWeight.w400, height: 1.47, spacing: 0.15),
      subheadline: s(14, FontWeight.w400, height: 1.43, spacing: 0.15),
      footnote: s(12, FontWeight.w400, height: 1.33, spacing: 0.3),
      caption: s(12, FontWeight.w400, height: 1.33, spacing: 0.3),
      caption2: s(11, FontWeight.w500, height: 1.45, spacing: 0.4),
      numeric: s(12, FontWeight.w500, spacing: 0.3).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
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

/// 组装 Haze 的 [ThemeData]（Material 3 / Material You）。
///
/// [seedColor] 来自系统动态取色（Android 12+ 壁纸色），取不到时用谷歌蓝
/// 种子色。全部组件主题在这里统一：表面靠 surface 色阶分层、圆角走
/// shape 体系、点击反馈恢复 Material 水波纹。
abstract final class HazeTheme {
  static ThemeData dark([Color seedColor = HazeColors.seed]) =>
      _build(HazeColors.dark(seedColor), seedColor);

  static ThemeData light([Color seedColor = HazeColors.seed]) =>
      _build(HazeColors.light(seedColor), seedColor);

  static ThemeData _build(HazeColors c, Color seedColor) {
    final brightness = c.isDark ? Brightness.dark : Brightness.light;
    final scheme = ColorScheme.fromSeed(seedColor: seedColor, brightness: brightness);
    final type = _type(c);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.card));
    final pill = RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.pill));

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      canvasColor: scheme.surface,
      dividerColor: scheme.outlineVariant,
      fontFamily: HazeFonts.primary,
      fontFamilyFallback: HazeFonts.cjkFallback,
      textTheme: _textTheme(type),
      extensions: <ThemeExtension<dynamic>>[c, type],
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: type.title3.copyWith(fontWeight: FontWeight.w600),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.secondaryContainer,
        indicatorShape: pill,
        elevation: 0,
        height: 80,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return type.caption2.copyWith(
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
            size: 24,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: scheme.secondaryContainer,
        indicatorShape: pill,
        labelType: NavigationRailLabelType.all,
        minWidth: 80,
        selectedIconTheme: IconThemeData(color: scheme.onSecondaryContainer, size: 24),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 24),
        selectedLabelTextStyle: type.caption2.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w600),
        unselectedLabelTextStyle: type.caption2.copyWith(color: scheme.onSurfaceVariant),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          minimumSize: const Size(0, 48),
          textStyle: type.subheadline.copyWith(fontWeight: FontWeight.w500),
          side: BorderSide(color: scheme.outlineVariant),
          selectedBackgroundColor: scheme.secondaryContainer,
          selectedForegroundColor: scheme.onSecondaryContainer,
          shape: pill,
        ),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: shape,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl),
          shape: pill,
          textStyle: type.callout.copyWith(fontWeight: FontWeight.w500),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl),
          shape: pill,
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: type.callout.copyWith(fontWeight: FontWeight.w500),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
          shape: pill,
          textStyle: type.callout.copyWith(fontWeight: FontWeight.w500),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: scheme.onSurfaceVariant,
          minimumSize: const Size(48, 48),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.secondaryContainer,
        checkmarkColor: scheme.onSecondaryContainer,
        // 选中靠填充区分、不再描边；未选中保留 outlineVariant 边。
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return BorderSide.none;
          return BorderSide(color: scheme.outlineVariant);
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.md)),
        labelStyle: type.subheadline.copyWith(fontWeight: FontWeight.w500),
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.md, vertical: HazeSpacing.sm),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        titleTextStyle: type.body.copyWith(fontWeight: FontWeight.w500),
        subtitleTextStyle: type.subheadline.copyWith(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
        minTileHeight: 72,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.md)),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.xl)),
        titleTextStyle: type.title3,
        contentTextStyle: type.subheadline.copyWith(color: scheme.onSurfaceVariant),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        showDragHandle: true,
        dragHandleColor: scheme.outline,
        dragHandleSize: const Size(32, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(HazeRadius.xl)),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.onPrimary;
          return scheme.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.primary;
          return scheme.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return scheme.outline;
        }),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.surfaceContainerHighest,
        thumbColor: scheme.primary,
        overlayColor: scheme.primary.withValues(alpha: 0.12),
        // M3 Expressive 粗轨道 + 圆角端点，拖动目标更明确。
        trackHeight: 6,
        trackShape: const RoundedRectSliderTrackShape(),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 22),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHighest,
        circularTrackColor: scheme.surfaceContainerHighest,
        linearMinHeight: 6,
        borderRadius: BorderRadius.circular(HazeRadius.pill),
      ),
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(pill),
        textStyle: WidgetStatePropertyAll(type.body),
        hintStyle: WidgetStatePropertyAll(
          type.body.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHigh,
        contentPadding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: HazeSpacing.md),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HazeRadius.lg),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HazeRadius.lg),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HazeRadius.lg),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        hintStyle: type.body.copyWith(color: scheme.onSurfaceVariant),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: type.subheadline.copyWith(color: scheme.onInverseSurface),
        actionTextColor: scheme.inversePrimary,
        behavior: SnackBarBehavior.floating,
        insetPadding: const EdgeInsets.fromLTRB(HazeSpacing.lg, 0, HazeSpacing.lg, HazeSpacing.lg),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.md)),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.lg)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.lg)),
        textStyle: type.callout,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(HazeRadius.sm),
        ),
        textStyle: type.caption.copyWith(color: scheme.onInverseSurface),
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm, vertical: HazeSpacing.xs),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: type.callout.copyWith(fontWeight: FontWeight.w600),
        unselectedLabelStyle: type.callout.copyWith(fontWeight: FontWeight.w500),
        indicatorColor: scheme.primary,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: scheme.error,
        textColor: scheme.onError,
        textStyle: type.caption2,
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HazeRadius.xs)),
        side: BorderSide(color: scheme.outline, width: 2),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.primary;
          return scheme.onSurfaceVariant;
        }),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        collapsedIconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        collapsedTextColor: scheme.onSurface,
        shape: const Border(),
        collapsedShape: const Border(),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.horizontal(right: Radius.circular(HazeRadius.lg)),
        ),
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
