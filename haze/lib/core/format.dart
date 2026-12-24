import 'dart:math' as math;

import 'rust_core.dart';

/// 把时长格式化成播放器里惯用的写法。
///
/// - 小于 1 小时：`12:34`
/// - 大于等于 1 小时：`1:02:03`
String formatDuration(Duration d, {bool forceHours = false}) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final mm = minutes.toString().padLeft(hours > 0 || forceHours ? 2 : 1, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0 || forceHours) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}

/// 剩余时长；位置已经越过总长时收敛到 0。
///
/// 这条减法原本有两份（这里和 `MediaEntry.remaining`），负数收敛那一步
/// 漏掉任何一边都会显示成 `-0:00` 或负数时长，所以收成一个函数。
Duration remainingOf(Duration position, Duration total) {
  final Duration left = total - position;
  return left.isNegative ? Duration.zero : left;
}

/// 剩余时间，用于播放器 `-12:34` 这种写法。
String formatRemaining(Duration position, Duration total) {
  return '-${formatDuration(remainingOf(position, total))}';
}

/// 人读的文件大小。
String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  final i = (math.log(bytes) / math.log(1024)).floor().clamp(0, units.length - 1);
  final value = bytes / math.pow(1024, i);
  final digits = value >= 100 || i == 0 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[i]}';
}

/// `刚刚` / `3 分钟前` / `昨天` / `2026年11月3日`
String formatRelative(DateTime time, {DateTime? now}) {
  final ref = now ?? DateTime.now();
  final diff = ref.difference(time);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24 && ref.day == time.day) return '${diff.inHours} 小时前';

  final today = DateTime(ref.year, ref.month, ref.day);
  final that = DateTime(time.year, time.month, time.day);
  final dayDiff = today.difference(that).inDays;
  if (dayDiff == 1) return '昨天';
  if (dayDiff < 7) return '$dayDiff 天前';
  if (ref.year == time.year) return '${time.month} 月 ${time.day} 日';
  return '${time.year} 年 ${time.month} 月 ${time.day} 日';
}

/// 把进度条上显示的百分比限制在 0..1。
double clampProgress(Duration position, Duration total) {
  // Rust 纯决策优先，Dart 同语义回退（见 RustCore）。
  return RustCore.progressRatio(
        positionMs: position.inMilliseconds,
        durationMs: total.inMilliseconds,
      ) ??
      clampProgressDart(position, total);
}

/// Dart 回退实现（与 Rust progress_ratio 同语义）。
double clampProgressDart(Duration position, Duration total) {
  if (total.inMilliseconds <= 0) return 0;
  return (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
}
