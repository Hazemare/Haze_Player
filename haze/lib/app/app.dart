import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart' show MethodChannel, SystemUiOverlayStyle;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/prefs/settings.dart';
import '../design/glass.dart';
import '../design/haze_colors.dart';
import '../design/haze_theme.dart';
import '../features/player/player_page.dart';
import '../platform/external_intent.dart';
import '../player/playback_controller.dart';
import 'router.dart';

/// 滚动行为：不显示常驻滚动条（Material 3 简约风，内容优先）。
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

class HazeApp extends ConsumerStatefulWidget {
  const HazeApp({super.key});

  @override
  ConsumerState<HazeApp> createState() => _HazeAppState();
}

class _HazeAppState extends ConsumerState<HazeApp> {
  static const MethodChannel _channel = MethodChannel('com.hazemare.pureplayer/storage');

  /// Material You 动态取色种子；取不到（低版本系统/非 Android）时为 null，
  /// 主题回退谷歌蓝种子色。
  Color? _seedColor;

  /// 播放页是否已在根栈上（外部打开热启动时避免重复推页）。
  bool _playerOpen = false;

  @override
  void initState() {
    super.initState();
    _loadDynamicColor();
    // 「打开方式」：冷启动取初始文件，热启动听原生回调。
    ExternalIntentChannel.listen(_handleExternalIntent);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final ExternalMediaIntent? initial =
          await ExternalIntentChannel.takeInitial();
      if (initial != null && mounted) _handleExternalIntent(initial);
    });
  }

  /// 外部打开一个文件：标记外部会话（返回即退出），直达播放页播放。
  /// 播放页已打开时只切换播放，不重复推页。
  void _handleExternalIntent(ExternalMediaIntent intent) {
    ref.read(externalLaunchProvider.notifier).enter();
    final entry = intent.toEntry();
    if (_playerOpen) {
      ref.read(playbackControllerProvider.notifier).playEntry(entry);
      return;
    }
    final NavigatorState? nav = rootNavigatorKey.currentState;
    if (nav == null) return;
    _playerOpen = true;
    nav
        .push(
          MaterialPageRoute<void>(
            fullscreenDialog: true,
            builder: (_) => PlayerPage(entry: entry),
          ),
        )
        .whenComplete(() => _playerOpen = false);
  }

  Future<void> _loadDynamicColor() async {
    try {
      final int? argb = await _channel.invokeMethod<int>('dynamicColorSeed');
      if (argb != null && mounted) {
        setState(() => _seedColor = Color(argb));
      }
    } catch (_) {
      // 动态取色只是锦上添花，失败静默回退种子色。
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final Color seed = _seedColor ?? HazeColors.seed;

    return MaterialApp.router(
      title: 'Haze',
      debugShowCheckedModeBanner: false,
      theme: HazeTheme.light(seed),
      darkTheme: HazeTheme.dark(seed),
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
