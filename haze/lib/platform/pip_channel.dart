import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Android 画中画（PiP）通道，与 MainActivity 的 pip 通道对接。
///
/// 能力边界（如实）：
/// - 仅 Android 8.0（API 26）+ 且设备声明支持 PiP 时可用；
/// - Home 手势自动进入：Android 12（API 31）+ 用系统
///   `setAutoEnterEnabled`，低版本靠 `onUserLeaveHint` 手动进入，
///   个别 ROM 可能不触发；
/// - PiP 窗口里只有播放/暂停一个系统按钮（RemoteAction），
///   点窗口本身回到全屏播放页。
abstract final class PipChannel {
  static const MethodChannel _channel =
      MethodChannel('com.hazemare.pureplayer/pip');

  /// 当前是否在 PiP 窗口里（原生 onPictureInPictureModeChanged 推送）。
  static final ValueNotifier<bool> inPip = ValueNotifier<bool>(false);

  /// 是否已向原生声明"视频播放中，Home 时自动进 PiP"。
  /// 生命周期暂停判定靠它兜底：进 PiP 时 Activity 会 paused，
  /// 不能把这一下当成"切后台"去暂停播放（回调顺序不保证）。
  static bool autoWanted = false;

  /// PiP 窗口播放/暂停按钮的回调（播放控制器注册）。
  static void Function()? onPlayPauseAction;

  static bool _handlerInstalled = false;

  static void ensureHandler() {
    if (_handlerInstalled || !Platform.isAndroid) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'onPipModeChanged':
          inPip.value = call.arguments == true;
        case 'onPipAction':
          if (call.arguments == 'playPause') onPlayPauseAction?.call();
      }
      return null;
    });
  }

  /// 设备是否支持 PiP。非 Android / 通道不可用返回 false。
  static Future<bool> isSupported() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 立即进入 PiP（播放页按钮）。失败（不支持/系统拒绝）返回 false。
  static Future<bool> enterPip({
    required (int, int) aspect,
    required bool playing,
  }) async {
    if (!Platform.isAndroid) return false;
    ensureHandler();
    try {
      return await _channel.invokeMethod<bool>('enterPip', <String, Object?>{
            'aspectNum': aspect.$1,
            'aspectDen': aspect.$2,
            'playing': playing,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 声明/取消 Home 手势自动进入 PiP（视频播放中开启，
  /// 暂停/切音频/离开播放页时关闭）。
  static Future<void> setAutoPip({
    required bool enabled,
    required (int, int) aspect,
    required bool playing,
  }) async {
    autoWanted = enabled;
    if (!Platform.isAndroid) return;
    ensureHandler();
    try {
      await _channel.invokeMethod<void>('setAutoPip', <String, Object?>{
        'enabled': enabled,
        'aspectNum': aspect.$1,
        'aspectDen': aspect.$2,
        'playing': playing,
      });
    } catch (_) {
      // PiP 不可用时静默：自动进入只是锦上添花，不能打扰播放。
    }
  }

  /// 同步播放状态到 PiP 窗口按钮图标（播放 ⇄ 暂停）。
  static Future<void> updateState({required bool playing}) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('updatePipState', <String, Object?>{
        'playing': playing,
      });
    } catch (_) {}
  }
}

/// 设备是否支持 PiP（播放页决定是否显示 PiP 按钮）。
final pipSupportedProvider = FutureProvider<bool>((Ref ref) {
  return PipChannel.isSupported();
});
