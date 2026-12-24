import 'package:material_ui/material_ui.dart' show AppLifecycleState;

import '../core/rust_core.dart';

/// 退出记进度 / 重进续播的纯决策逻辑。
///
/// 运行路径优先走 Rust `haze-core::playback` 同名决策（同步桥接），
/// 开关关闭/初始化失败/调用抛错时回退本文件 Dart 实现；
/// 两边同语义、单测锁定。落盘触发等编排仍在 Dart 层。
abstract final class ResumePolicy {
  /// 一次落盘计划；null 表示不写（还没播起来，避免覆盖已有进度）。
  static ProgressSavePlan? planSave({
    required Duration position,
    required Duration duration,
    required bool forceCompleted,
    required double threshold,
  }) {
    final (bool viaRust, plan) = RustCore.planProgressSave(
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      forceCompleted: forceCompleted,
      threshold: threshold,
    );
    if (viaRust) {
      return plan == null
          ? null
          : ProgressSavePlan(
              position: Duration(milliseconds: plan.positionMs),
              completed: plan.completed,
            );
    }
    return planSaveDart(
      position: position,
      duration: duration,
      forceCompleted: forceCompleted,
      threshold: threshold,
    );
  }

  /// Dart 回退实现（与 Rust plan_progress_save 同语义）。
  static ProgressSavePlan? planSaveDart({
    required Duration position,
    required Duration duration,
    required bool forceCompleted,
    required double threshold,
  }) {
    if (position <= Duration.zero && duration <= Duration.zero) return null;
    final bool completed =
        forceCompleted ||
        isCompletedDart(
          position: position,
          duration: duration,
          threshold: threshold,
        );
    if (completed) {
      // 已完成清零位置：下次从头，也不进「继续播放」。
      return const ProgressSavePlan(position: Duration.zero, completed: true);
    }
    Duration clamped = position < Duration.zero ? Duration.zero : position;
    if (duration > Duration.zero && clamped > duration) clamped = duration;
    return ProgressSavePlan(position: clamped, completed: false);
  }

  /// 重开条目时的续播起始位置。
  ///
  /// 产品语义与现版一致：不自动播放，用户点开条目（或继续播放卡片）
  /// 时从记录位置续播。自动续播关闭、条目 missing、无记录、已完成、
  /// 位置 <= 3 秒、接近结尾（视为完成）时一律从头。
  static Duration planResume({
    required bool autoResume,
    required bool entryMissing,
    required Duration? savedPosition,
    required Duration savedDuration,
    required Duration entryDuration,
    required bool savedCompleted,
    required double threshold,
  }) {
    final int? rustMs = RustCore.planResumeStartMs(
      autoResume: autoResume,
      entryMissing: entryMissing,
      hasSaved: savedPosition != null,
      savedPositionMs: savedPosition?.inMilliseconds ?? 0,
      savedDurationMs: savedDuration.inMilliseconds,
      savedCompleted: savedCompleted,
      entryDurationMs: entryDuration.inMilliseconds,
      threshold: threshold,
    );
    if (rustMs != null) return Duration(milliseconds: rustMs);
    return planResumeDart(
      autoResume: autoResume,
      entryMissing: entryMissing,
      savedPosition: savedPosition,
      savedDuration: savedDuration,
      entryDuration: entryDuration,
      savedCompleted: savedCompleted,
      threshold: threshold,
    );
  }

  /// Dart 回退实现（与 Rust plan_resume_start_ms 同语义）。
  static Duration planResumeDart({
    required bool autoResume,
    required bool entryMissing,
    required Duration? savedPosition,
    required Duration savedDuration,
    required Duration entryDuration,
    required bool savedCompleted,
    required double threshold,
  }) {
    if (!autoResume || entryMissing || savedPosition == null) {
      return Duration.zero;
    }
    if (savedCompleted || savedPosition <= const Duration(seconds: 3)) {
      return Duration.zero;
    }
    final Duration duration = savedDuration > entryDuration
        ? savedDuration
        : entryDuration;
    if (isCompletedDart(
      position: savedPosition,
      duration: duration,
      threshold: threshold,
    )) {
      return Duration.zero;
    }
    if (duration > Duration.zero && savedPosition > duration) return duration;
    return savedPosition;
  }

  /// 完成判定：比例 >= 阈值，或距结尾 <= min(60 秒, 时长/10)。
  /// 尾窗随总长缩放：固定 60 秒会让短音频恒判完成（低危 bug 18）。
  /// 时长未知不判定。
  static bool isCompleted({
    required Duration position,
    required Duration duration,
    required double threshold,
  }) {
    return RustCore.isCompleted(
          positionMs: position.inMilliseconds,
          durationMs: duration.inMilliseconds,
          threshold: threshold,
        ) ??
        isCompletedDart(
          position: position,
          duration: duration,
          threshold: threshold,
        );
  }

  /// Dart 回退实现（与 Rust is_completed 同语义）。
  static bool isCompletedDart({
    required Duration position,
    required Duration duration,
    required double threshold,
  }) {
    if (duration <= Duration.zero) return false;
    final int tailWindowMs = duration.inMilliseconds ~/ 10 > 60000
        ? 60000
        : duration.inMilliseconds ~/ 10;
    if (duration.inMilliseconds - position.inMilliseconds <= tailWindowMs) {
      return true;
    }
    return position.inMilliseconds / duration.inMilliseconds >= threshold;
  }

  /// 生命周期变化是否应立即落盘。除 resumed 外都落盘：
  /// inactive/hidden 是进程被杀前最后可靠时机，detached 尽力而为，
  /// 播放中周期落盘兜底（最坏丢一个周期）。
  static bool shouldFlushForLifecycle(AppLifecycleState state) {
    // 编码与 Rust 侧约定一致，不依赖枚举下标顺序。
    final int code = switch (state) {
      AppLifecycleState.resumed => 0,
      AppLifecycleState.inactive => 1,
      AppLifecycleState.hidden => 2,
      AppLifecycleState.paused => 3,
      AppLifecycleState.detached => 4,
    };
    return RustCore.shouldFlushForLifecycle(code) ??
        shouldFlushForLifecycleDart(state);
  }

  /// Dart 回退实现（与 Rust should_flush_for_lifecycle 同语义）。
  static bool shouldFlushForLifecycleDart(AppLifecycleState state) {
    return state != AppLifecycleState.resumed;
  }

  /// 启动时原生快照是否应合并进数据库：快照比库里记录新才合并
  /// （划掉瞬间快照通常比最后一次周期落库新几秒）；无库记录也合并；
  /// 快照时间不合法（<=0）不合并，避免旧快照覆盖新进度。
  static bool shouldApplySnapshot({
    required int snapshotUpdatedAtMs,
    required int? dbUpdatedAtMs,
  }) {
    return RustCore.shouldApplySnapshot(
          snapshotUpdatedAtMs: snapshotUpdatedAtMs,
          dbUpdatedAtMs: dbUpdatedAtMs,
        ) ??
        shouldApplySnapshotDart(
          snapshotUpdatedAtMs: snapshotUpdatedAtMs,
          dbUpdatedAtMs: dbUpdatedAtMs,
        );
  }

  /// Dart 回退实现（与 Rust should_apply_snapshot 同语义）。
  static bool shouldApplySnapshotDart({
    required int snapshotUpdatedAtMs,
    required int? dbUpdatedAtMs,
  }) {
    if (snapshotUpdatedAtMs <= 0) return false;
    if (dbUpdatedAtMs == null) return true;
    return snapshotUpdatedAtMs > dbUpdatedAtMs;
  }
}

class ProgressSavePlan {
  const ProgressSavePlan({required this.position, required this.completed});

  final Duration position;
  final bool completed;
}
