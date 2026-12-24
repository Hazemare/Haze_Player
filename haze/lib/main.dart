import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'app/bootstrap.dart';
import 'core/rust_core.dart';
import 'data/prefs/settings.dart';
import 'player/haze_audio_handler.dart';

/// 黑屏修复：main 里不再 await 任何初始化。
/// 立即 runApp 可见启动页，全部初始化移首帧后、逐项超时降级——
/// 任一子系统（媒体服务/libmpv/Rust/偏好）挂起或失败，
/// 用户看到的都是启动页/错误页/降级后的主界面，不再是黑屏。
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorWidget.builder = hazeErrorWidget;
  FlutterError.onError = (FlutterErrorDetails details) {
    bootLog('FlutterError: ${details.exception}');
    FlutterError.presentError(details);
  };
  bootLog('main 进入，runApp 启动页');
  runApp(const HazeBootstrap(initializer: _bootstrap));
}

Future<Widget> _bootstrap() async {
  // MediaKit 同步初始化：失败只降级（播放不可用），不挡界面。
  await runBootStep('MediaKit', MediaKit.ensureInitialized,
      timeout: const Duration(seconds: 10));

  await runBootStep(
    'SystemChrome',
    () => SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
    timeout: const Duration(seconds: 2),
  );

  // 媒体会话：无超时 await 是黑屏头号嫌疑（HyperOS 前台服务
  // 绑定回调不回来时 runApp 永远等不到）。5 秒超时降级为无通知层。
  HazeAudioHandler? audioHandler;
  await runBootStep('AudioService', () async {
    audioHandler = await _initAudioSession();
  });

  // SharedPreferences 是设置地基：失败/超时抛给启动页显示错误+重试，
  // 不静默用假数据（设置写不进去比报错更难查）。
  bootLog('SharedPreferences 开始');
  final SharedPreferences prefs = await SharedPreferences.getInstance()
      .timeout(const Duration(seconds: 5));
  bootLog('SharedPreferences 完成');

  // Rust 预初始化不等待：后台完成，期间决策回退 Dart 实现。
  unawaited(() async {
    await runBootStep('RustCore', RustCore.ensureInitialized,
        timeout: const Duration(seconds: 10));
  }());

  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      audioHandlerProvider.overrideWithValue(audioHandler),
    ],
    child: const HazeApp(),
  );
}

/// 起媒体会话（前台 Service + MediaSession + 常驻通知）。
/// 失败/超时返回 null，通知层缺席，播放不受影响。
Future<HazeAudioHandler?> _initAudioSession() async {
  try {
    return await AudioService.init(
      builder: HazeAudioHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.hazemare.pureplayer.playback',
        androidNotificationChannelName: '播放控制',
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
