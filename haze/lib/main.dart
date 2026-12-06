import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'data/prefs/settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 必须在任何播放相关调用之前完成，否则 Player() 构造会直接抛异常。
  MediaKit.ensureInitialized();

  // 只设定沉浸式边缘布局；图标明暗交给各页面的 AnnotatedRegion 决定。
  // 早期在这里全局写死 `SystemUiOverlayStyle.light`（白图标），浅色页面
  // 上状态栏就变成白字压白底——真机截图里几乎看不见。
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  final SharedPreferences prefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: const HazeApp(),
    ),
  );
}
