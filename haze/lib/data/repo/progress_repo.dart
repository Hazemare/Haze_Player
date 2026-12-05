import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/database.dart';
import '../db/db_provider.dart';

/// 播放进度的读写。
///
/// 写入分两条路径：播放中每 5 秒节流写一次（防崩溃丢进度），
/// 以及暂停 / 切后台 / 关闭播放器时强制写一次（保证"退出即保存"）。
class ProgressRepository {
  ProgressRepository(this._db);

  final HazeDatabase _db;

  Future<void> save({
    required String mediaId,
    required Duration position,
    required Duration duration,
    required bool completed,
  }) async {
    await _db.into(_db.progressEntries).insertOnConflictUpdate(
          ProgressEntriesCompanion.insert(
            mediaId: mediaId,
            positionMs: position.inMilliseconds,
            durationMs: duration.inMilliseconds,
            completed: Value<bool>(completed),
            updatedAt: DateTime.now(),
          ),
        );
  }

  Future<ProgressEntry?> of(String mediaId) {
    return (_db.select(_db.progressEntries)..where((ProgressEntries t) => t.mediaId.equals(mediaId)))
        .getSingleOrNull();
  }

  Future<void> recordHistory(String mediaId) async {
    await _db.into(_db.historyEntries).insert(
          HistoryEntriesCompanion.insert(
            mediaId: mediaId,
            playedAt: DateTime.now(),
          ),
        );
  }

  Future<void> clear(String mediaId) async {
    await (_db.delete(_db.progressEntries)..where((ProgressEntries t) => t.mediaId.equals(mediaId))).go();
  }

  /// 判定是否算"已看完"：看到最后一分钟以内，或超过阈值比例。
  static bool isCompleted({required Duration position, required Duration duration, required double threshold}) {
    if (duration.inSeconds <= 0) return false;
    if (duration - position <= const Duration(seconds: 60)) return true;
    return position.inMilliseconds / duration.inMilliseconds >= threshold;
  }
}

final progressRepositoryProvider = Provider<ProgressRepository>((Ref ref) {
  return ProgressRepository(ref.watch(databaseProvider));
});
