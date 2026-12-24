import 'package:flutter/services.dart';

/// 划掉 App 时的进度快照（原生层兜底）。
///
/// Dart 播放中每秒把当前进度同步给原生层缓存；划掉最近任务时
/// 原生层同步落盘，下次启动读取并合并进数据库。独立小存储，
/// 不双写 drift 的 SQLite，避免锁冲突/损坏。
class ProgressSnapshot {
  const ProgressSnapshot({
    required this.mediaId,
    required this.positionMs,
    required this.durationMs,
    required this.completed,
    required this.updatedAtMs,
  });

  final String mediaId;
  final int positionMs;
  final int durationMs;
  final bool completed;
  final int updatedAtMs;

  Map<String, Object?> toMap() => <String, Object?>{
        'mediaId': mediaId,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'completed': completed,
        'updatedAtMs': updatedAtMs,
      };

  static ProgressSnapshot? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final Object? mediaId = map['mediaId'];
    if (mediaId is! String || mediaId.isEmpty) return null;
    return ProgressSnapshot(
      mediaId: mediaId,
      positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      completed: map['completed'] == true,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

abstract final class ProgressSnapshotChannel {
  static const MethodChannel _channel =
      MethodChannel('com.hazemare.pureplayer/storage');

  /// 同步快照给原生层。commit=true 时同步落盘（划掉瞬间用），
  /// 周期同步用 apply 异步落盘即可。非 Android/通道缺席时静默降级。
  static Future<void> save(ProgressSnapshot snapshot,
      {bool commit = false}) async {
    try {
      await _channel.invokeMethod<void>('saveProgressSnapshot', <String, Object?>{
        'snapshot': snapshot.toMap(),
        'commit': commit,
      });
    } on MissingPluginException {
      // 桌面/测试环境无原生层，周期落库仍在。
    } on PlatformException {
      // 快照只是兜底，失败不影响播放与落库。
    }
  }

  static Future<ProgressSnapshot?> read() async {
    try {
      final Map<Object?, Object?>? map =
          await _channel.invokeMapMethod<Object?, Object?>(
              'readProgressSnapshot');
      return ProgressSnapshot.fromMap(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clearProgressSnapshot');
    } on MissingPluginException {
      // 同上，静默降级。
    } on PlatformException {
      // 同上。
    }
  }
}
