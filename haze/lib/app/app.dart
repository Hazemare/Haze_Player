import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/prefs/settings.dart';
import '../design/glass.dart';
import '../design/haze_theme.dart';
import 'router.dart';

/// iOS 风格的滚动行为：不显示常驻滚动条，也不做过度的 overscroll 拉伸。
///
/// 默认的 [MaterialScrollBehavior] 在 Android 上会给所有可滚动区域挂一根滚动条，
/// 空状态页上会看到贴着左边缘的一条竖线，很破坏观感。
class HazeScrollBehavior extends MaterialScrollBehavior {
  const HazeScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const ClampingScrollPhysics();
  }
}

class HazeApp extends ConsumerWidget {
  const HazeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);

    return MaterialApp.router(
      title: 'Haze',
      debugShowCheckedModeBanner: false,
      theme: HazeTheme.light(),
      darkTheme: HazeTheme.dark(),
      themeMode: settings.materialThemeMode,
      routerConfig: ref.watch(routerProvider),
      scrollBehavior: const HazeScrollBehavior(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (BuildContext context, Widget? child) {
        // 状态栏图标明暗跟着主题走。
        //
        // 之前是在 main() 里一次性写死白色图标，于是浅色页面（首页、搜索）
        // 的状态栏变成白字压白底，等于看不见。用 AnnotatedRegion 让每个路由
        // 自己决定：播放页整屏黑底会在自己的子树里再覆盖成白色图标。
        final Brightness platform = MediaQuery.platformBrightnessOf(context);
        final Brightness effective = switch (settings.materialThemeMode) {
          ThemeMode.dark => Brightness.dark,
          ThemeMode.light => Brightness.light,
          ThemeMode.system => platform,
        };
        final bool dark = effective == Brightness.dark;
        final SystemUiOverlayStyle overlay = (dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: GlassScope(
            enabled: settings.glassEnabled,
            reduceMotion: settings.reduceMotion,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }
}
