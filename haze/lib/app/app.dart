import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/prefs/settings.dart';
import '../design/glass.dart';
import '../design/haze_theme.dart';
import 'router.dart';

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
