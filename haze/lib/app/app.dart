import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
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
        return GlassScope(
          enabled: settings.glassEnabled,
          reduceMotion: settings.reduceMotion,
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
