import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'data/prefs/settings.dart';
import 'player/haze_audio_handler.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 必须在任何播放相关调用之前完成，否则 Player() 构造会直接抛异常。
  MediaKit.ensureInitialized();

  // 只设定沉浸式边缘布局；图标明暗交给各页面的 AnnotatedRegion 决定。
  // 早期在这里全局写死 `SystemUiOverlayStyle.light`（白图标），浅色页面
  // 上状态栏就变成白字压白底——真机截图里几乎看不见。
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  final HazeAudioHandler? audioHandler = await _initAudioSession();
  final SharedPreferences prefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        audioHandlerProvider.overrideWithValue(audioHandler),
      ],
      child: const HazeApp(),
    ),
  );
}

/// 起媒体会话（前台 Service + MediaSession + 常驻通知）。
///
/// **失败必须可降级。** 这层挂在系统前台服务上，厂商 ROM 对它的策略各不相同，
/// 起不来时用户仍然要能听歌——所以返回 null 就让通知层整个缺席，
/// 播放、进度、续播一律不受影响。
Future<HazeAudioHandler?> _initAudioSession() async {
  try {
    return await AudioService.init(
      builder: HazeAudioHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.hazemare.pureplayer.playback',
        androidNotificationChannelName: '播放控制',
        // 播放中常驻、暂停后允许划掉：和主流播放器一致。
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
        androidNotificationClickStartsActivity: true,
        androidNotificationIcon: 'mipmap/ic_launcher',
        androidShowNotificationBadge: false,
      ),
    );
  } catch (e) {
    debugPrint('[audio] 媒体会话初始化失败，通知栏将不可用：$e');
    return null;
  }
}
