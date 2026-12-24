import 'package:flutter_test/flutter_test.dart';
import 'package:haze/player/resume_policy.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

void main() {
  group('ResumePolicy.planSave', () {
    test('还没播起来不写，避免覆盖已有进度', () {
      expect(
        ResumePolicy.planSave(
          position: Duration.zero,
          duration: Duration.zero,
          forceCompleted: false,
          threshold: 0.95,
        ),
        isNull,
      );
    });

    test('正常落盘保留位置', () {
      final plan = ResumePolicy.planSave(
        position: const Duration(seconds: 60),
        duration: const Duration(seconds: 180),
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(plan?.position, const Duration(seconds: 60));
      expect(plan?.completed, isFalse);
    });

    test('接近结尾判定完成并清零', () {
      final plan = ResumePolicy.planSave(
        position: const Duration(seconds: 170),
        duration: const Duration(seconds: 180),
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(plan?.position, Duration.zero);
      expect(plan?.completed, isTrue);
    });

    test('强制完成即使时长未知也清零；时长未知不误判', () {
      expect(
        ResumePolicy.planSave(
          position: const Duration(seconds: 60),
          duration: Duration.zero,
          forceCompleted: true,
          threshold: 0.95,
        )?.completed,
        isTrue,
      );
      expect(
        ResumePolicy.planSave(
          position: const Duration(seconds: 60),
          duration: Duration.zero,
          forceCompleted: false,
          threshold: 0.95,
        )?.position,
        const Duration(seconds: 60),
      );
    });
  });

  group('ResumePolicy.planResume', () {
    Duration plan({
      bool autoResume = true,
      bool entryMissing = false,
      Duration? savedPosition = const Duration(seconds: 60),
      Duration savedDuration = const Duration(seconds: 180),
      Duration entryDuration = const Duration(seconds: 180),
      bool savedCompleted = false,
    }) {
      return ResumePolicy.planResume(
        autoResume: autoResume,
        entryMissing: entryMissing,
        savedPosition: savedPosition,
        savedDuration: savedDuration,
        entryDuration: entryDuration,
        savedCompleted: savedCompleted,
        threshold: 0.95,
      );
    }

    test('正常续播', () => expect(plan(), const Duration(seconds: 60)));
    test('关闭自动续播从头', () => expect(plan(autoResume: false), Duration.zero));
    test('条目 missing 从头', () => expect(plan(entryMissing: true), Duration.zero));
    test('无记录从头', () => expect(plan(savedPosition: null), Duration.zero));
    test('已完成从头', () => expect(plan(savedCompleted: true), Duration.zero));
    test('位置太靠前从头', () {
      expect(plan(savedPosition: const Duration(seconds: 3)), Duration.zero);
    });
    test('接近结尾视为完成从头', () {
      expect(plan(savedPosition: const Duration(seconds: 170)), Duration.zero);
    });
    test('存量时长为 0 时用条目时长校验', () {
      expect(
        plan(
          savedPosition: const Duration(seconds: 170),
          savedDuration: Duration.zero,
        ),
        Duration.zero,
      );
    });
  });

  test('生命周期除 resumed 外都落盘', () {
    expect(ResumePolicy.shouldFlushForLifecycle(AppLifecycleState.resumed), isFalse);
    for (final s in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      expect(ResumePolicy.shouldFlushForLifecycle(s), isTrue, reason: '$s');
    }
  });

  group('划掉快照合并判定', () {
    test('快照比库新才合并', () {
      expect(
        ResumePolicy.shouldApplySnapshot(
            snapshotUpdatedAtMs: 2000, dbUpdatedAtMs: 1000),
        isTrue,
      );
      expect(
        ResumePolicy.shouldApplySnapshot(
            snapshotUpdatedAtMs: 1000, dbUpdatedAtMs: 1000),
        isFalse,
      );
      expect(
        ResumePolicy.shouldApplySnapshot(
            snapshotUpdatedAtMs: 500, dbUpdatedAtMs: 1000),
        isFalse,
      );
    });

    test('无库记录合并，非法时间不合并', () {
      expect(
        ResumePolicy.shouldApplySnapshot(
            snapshotUpdatedAtMs: 2000, dbUpdatedAtMs: null),
        isTrue,
      );
      expect(
        ResumePolicy.shouldApplySnapshot(
            snapshotUpdatedAtMs: 0, dbUpdatedAtMs: null),
        isFalse,
      );
    });
  });
}
