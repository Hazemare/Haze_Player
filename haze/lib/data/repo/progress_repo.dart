import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../player/resume_policy.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../db/rust_db.dart';

/// 播放进度的读写。
///
/// 写入分两条路径：播放中每 5 秒节流写一次（防崩溃丢进度），
/// 以及暂停 / 切后台 / 关闭播放器时强制写一次（保证"退出即保存"）。
///
/// 阶段4：实验开关开时写走 Rust haze-db（同一文件、单一写入方），
/// 失败回退下面的 drift 路径；开关关时行为与切换前一致。
class ProgressRepository {
  ProgressRepository(this._db);

  final HazeDatabase _db;

  /// 播放历史保留上限（低危 bug 20：此前无上限增长）。
  /// 与 Rust `haze_db::HISTORY_LIMIT` 对齐。
  static const int historyLimit = 1000;

  Future<void> save({
    required String mediaId,
    required Duration position,
    required Duration duration,
    required bool completed,
  }) async {
    final DateTime now = DateTime.now();
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.progressEntries)},
      (RustDbBackend backend, String path) => backend.progressSave(
        path,
        mediaId,
        position.inMilliseconds,
        duration.inMilliseconds,
        completed,
        RustDb.unixSeconds(now),
      ),
      label: '保存进度',
    );
    if (viaRust) return;
    await _db
        .into(_db.progressEntries)
        .insertOnConflictUpdate(
          ProgressEntriesCompanion.insert(
            mediaId: mediaId,
            positionMs: position.inMilliseconds,
            durationMs: duration.inMilliseconds,
            completed: Value<bool>(completed),
            updatedAt: now,
          ),
        );
  }

  Future<ProgressEntry?> of(String mediaId) async {
    // 开关开时优先 Rust 读（与写入方同连接语义），失败回退 drift。
    // tryRead 返回 null 有两种含义（Rust 不可用 / 无记录），用
    // 外层 record 区分：读成功时结果非空壳。
    final ({ProgressEntry? row})? rust = await RustDb.tryRead((
      RustDbBackend backend,
      String path,
    ) async {
      final row = await backend.progressGet(path, mediaId);
      return (
        row: row == null
            ? null
            : ProgressEntry(
                mediaId: row.mediaId,
                positionMs: row.positionMs,
                durationMs: row.durationMs,
                completed: row.completed,
                updatedAt: DateTime.fromMillisecondsSinceEpoch(
                  row.updatedAtUnix * 1000,
                ),
              ),
      );
    }, label: '读取进度');
    if (rust != null) return rust.row;
    return (_db.select(_db.progressEntries)
          ..where((ProgressEntries t) => t.mediaId.equals(mediaId)))
        .getSingleOrNull();
  }

  Future<void> recordHistory(String mediaId) async {
    final DateTime now = DateTime.now();
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.historyEntries)},
      (RustDbBackend backend, String path) => backend.historyAdd(
        path,
        mediaId,
        RustDb.unixSeconds(now),
        historyLimit,
      ),
      label: '记录历史',
    );
    if (viaRust) return;
    await _db.transaction(() async {
      await _db
          .into(_db.historyEntries)
          .insert(
            HistoryEntriesCompanion.insert(mediaId: mediaId, playedAt: now),
          );
      // 裁剪到上限，保留最新 historyLimit 条（bug 20）。
      await _db.customStatement(
        'DELETE FROM history_entries WHERE id NOT IN '
        '(SELECT id FROM history_entries ORDER BY played_at DESC, id DESC LIMIT ?)',
        <Object?>[historyLimit],
      );
    });
  }

  Future<void> clear(String mediaId) async {
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{TableUpdate.onTable(_db.progressEntries)},
      (RustDbBackend backend, String path) =>
          backend.progressClear(path, mediaId),
      label: '清除进度',
    );
    if (viaRust) return;
    await (_db.delete(
      _db.progressEntries,
    )..where((ProgressEntries t) => t.mediaId.equals(mediaId))).go();
  }

  /// 判定是否算"已看完"：比例达阈值，或距结尾 <= min(60 秒, 时长/10)。
  /// 尾窗随总长缩放，短音频不再恒判完成（低危 bug 18）。
  /// 实现统一在 [ResumePolicy.isCompleted]（Rust 优先、Dart 回退），
  /// 这里只转发，避免两份同语义代码漂移。
  static bool isCompleted({
    required Duration position,
    required Duration duration,
    required double threshold,
  }) {
    return ResumePolicy.isCompleted(
      position: position,
      duration: duration,
      threshold: threshold,
    );
  }
}

final progressRepositoryProvider = Provider<ProgressRepository>((Ref ref) {
  return ProgressRepository(ref.watch(databaseProvider));
});
