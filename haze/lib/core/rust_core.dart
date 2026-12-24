import 'dart:async';

import 'package:flutter/foundation.dart';

import '../src/rust/api.dart' as rust_api;
import '../src/rust/frb_generated.dart';

/// Rust 核心门面：初始化、开关与纯决策的同步桥接。
///
/// 纯决策（队列推进、续播、完成判定、进度落盘计划、搜索评分、
/// 重排校验等）运行路径优先走 Rust haze-core；以下情况自动回退
/// Dart 同语义实现，行为不变：
/// - 设置里关掉「Rust 纯决策」（[rulesEnabled]，默认开）；
/// - Rust 库初始化失败（.so 缺失/损坏）或尚未初始化完成；
/// - 某次桥接调用抛错（此后本会话内停用 Rust 决策，避免反复抛）。
///
/// 每个决策方法返回 null 表示「Rust 不可用，调用方用 Dart 实现」。
/// 两边语义由各自单测锁定（Rust: haze-core tests；
/// Dart: resume_policy_test / rust_core_fallback_test）。
abstract final class RustCore {
  /// 纯决策开关，由设置同步（settings.rustCoreRulesEnabled，默认开）。
  static bool rulesEnabled = true;

  static bool _initialized = false;
  static bool _failed = false;
  static Future<bool>? _initFuture;

  /// Rust 决策当前是否可用。
  static bool get available => rulesEnabled && _initialized && !_failed;

  /// 是否已初始化成功（网关/扫描不看 [rulesEnabled]，只看这个）。
  static bool get initialized => _initialized && !_failed;

  /// 初始化 Rust 核心（幂等）。失败返回 false 并记住，
  /// 后续决策全部走 Dart 回退，不反复重试加载。
  static Future<bool> ensureInitialized() {
    if (_initialized) return Future<bool>.value(!_failed);
    return _initFuture ??= () async {
      try {
        await RustLib.init();
        _initialized = true;
        return true;
      } catch (e) {
        // 已被别处初始化（FRB 不允许二次 init）：库是好的，
        // 不能误标失败让全部决策回退。
        if (e.toString().contains('initialize flutter_rust_bridge twice')) {
          _initialized = true;
          _failed = false;
          return true;
        }
        _initialized = true;
        _failed = true;
        debugPrint('[rust] 核心初始化失败，回退 Dart 实现：$e');
        return false;
      }
    }();
  }

  static T? _try<T>(T Function() call) {
    if (!available) return null;
    try {
      return call();
    } catch (e) {
      // 桥接层出错说明 .so 与生成代码对不上之类的问题，
      // 本会话停用 Rust 决策，Dart 回退保证功能不受影响。
      _failed = true;
      debugPrint('[rust] 决策调用失败，本会话回退 Dart 实现：$e');
      return null;
    }
  }

  /// 队列「下一首」下标；-1 表示无目标。loopMode 为 LoopMode.index。
  static int? queueNextIndex({
    required int length,
    required int current,
    required int loopMode,
    required int shufflePick,
  }) => _try(
    () => rust_api.queueNextIndex(
      length: length,
      current: current,
      loopMode: loopMode,
      shufflePick: shufflePick,
    ),
  );

  static int? queuePreviousIndex({
    required int length,
    required int current,
    required int loopMode,
    required int shufflePick,
  }) => _try(
    () => rust_api.queuePreviousIndex(
      length: length,
      current: current,
      loopMode: loopMode,
      shufflePick: shufflePick,
    ),
  );

  /// 「上一首」决策编码：-2 回本曲开头，-1 无处可去，>=0 目标下标。
  static int? queuePreviousAction({
    required int length,
    required int current,
    required int loopMode,
    required int positionMs,
    required int shufflePick,
  }) => _try(
    () => rust_api.queuePreviousAction(
      length: length,
      current: current,
      loopMode: loopMode,
      positionMs: positionMs,
      shufflePick: shufflePick,
    ),
  );

  /// 循环模式点击循环的下一个下标。
  static int? loopModeNext(int current) =>
      _try(() => rust_api.loopModeNext(current: current));

  /// 续播起始位置（毫秒，完整校验版）。
  static int? planResumeStartMs({
    required bool autoResume,
    required bool entryMissing,
    required bool hasSaved,
    required int savedPositionMs,
    required int savedDurationMs,
    required bool savedCompleted,
    required int entryDurationMs,
    required double threshold,
  }) => _try(
    () => rust_api.planResumeStartMs(
      autoResume: autoResume,
      entryMissing: entryMissing,
      hasSaved: hasSaved,
      savedPositionMs: savedPositionMs,
      savedDurationMs: savedDurationMs,
      savedCompleted: savedCompleted,
      entryDurationMs: entryDurationMs,
      threshold: threshold,
    ),
  );

  /// 进度落盘计划。返回 (是否走了 Rust, 计划)；
  /// 计划为 null 且走了 Rust 表示「不写」。
  static (bool, rust_api.ProgressSaveDecision?) planProgressSave({
    required int positionMs,
    required int durationMs,
    required bool forceCompleted,
    required double threshold,
  }) {
    if (!available) return (false, null);
    try {
      return (
        true,
        rust_api.planProgressSave(
          positionMs: positionMs,
          durationMs: durationMs,
          forceCompleted: forceCompleted,
          threshold: threshold,
        ),
      );
    } catch (e) {
      _failed = true;
      debugPrint('[rust] 决策调用失败，本会话回退 Dart 实现：$e');
      return (false, null);
    }
  }

  static bool? isCompleted({
    required int positionMs,
    required int durationMs,
    required double threshold,
  }) => _try(
    () => rust_api.isCompleted(
      positionMs: positionMs,
      durationMs: durationMs,
      threshold: threshold,
    ),
  );

  /// 生命周期是否落盘。state 编码与 Rust 侧约定一致：
  /// 0=resumed 1=inactive 2=hidden 3=paused 4=detached。
  static bool? shouldFlushForLifecycle(int state) =>
      _try(() => rust_api.shouldFlushForLifecycle(state: state));

  static bool? shouldApplySnapshot({
    required int snapshotUpdatedAtMs,
    required int? dbUpdatedAtMs,
  }) => _try(
    () => rust_api.shouldApplySnapshot(
      snapshotUpdatedAtMs: snapshotUpdatedAtMs,
      hasDb: dbUpdatedAtMs != null,
      dbUpdatedAtMs: dbUpdatedAtMs ?? 0,
    ),
  );

  static int? clampSeekMs({required int targetMs, required int durationMs}) =>
      _try(
        () => rust_api.clampSeekMs(targetMs: targetMs, durationMs: durationMs),
      );

  static double? progressRatio({
    required int positionMs,
    required int durationMs,
  }) => _try(
    () =>
        rust_api.progressRatio(positionMs: positionMs, durationMs: durationMs),
  );

  /// 搜索批量评分（-1 不匹配）。各数组等长对位。
  static List<int>? searchScores({
    required String query,
    required List<String> titles,
    required List<String> artists,
    required List<String> albums,
    required List<String> exts,
    required List<String> libraries,
  }) => _try(
    () => <int>[
      for (final v in rust_api.searchScores(
        query: query,
        titles: titles,
        artists: artists,
        albums: albums,
        exts: exts,
        libraries: libraries,
      ))
        v.toInt(),
    ],
  );

  static bool? isValidReorder(
    List<String> existingIds,
    List<String> newOrder,
  ) => _try(
    () => rust_api.isValidReorder(existingIds: existingIds, newOrder: newOrder),
  );

  static bool? toggleFavorite(bool currentlyFavorite) =>
      _try(() => rust_api.toggleFavorite(currentlyFavorite: currentlyFavorite));
}
