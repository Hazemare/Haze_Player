package com.hazemare.pureplayer

import android.content.Context

/**
 * 划掉 App 时的进度快照兜底存储。
 *
 * Dart 播放中每秒把当前条目+位置同步到这里（内存缓存 + SharedPreferences
 * apply 异步落盘）。划掉最近任务时 Dart 侧 onTaskRemoved 会立即 flush
 * 数据库并要求同步 commit 本快照；即便 Dart 已来不及跑，Activity
 * onDestroy 也会把内存缓存 commit 到磁盘。下次启动 Dart 读取快照，
 * 若比数据库记录新则合并进 progress_entries 后清除。
 *
 * 刻意不直接写 drift 的 SQLite：双写同一库有损坏/锁冲突风险，
 * 独立小文件合并更安全。
 */
object ProgressSnapshotStore {
    private const val PREFS = "progress_snapshot"
    private var cached: Map<String, Any?>? = null

    @Synchronized
    fun save(context: Context, snapshot: Map<String, Any?>, commit: Boolean) {
        cached = snapshot
        val editor = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        editor.putString("mediaId", snapshot["mediaId"] as? String)
        editor.putLong("positionMs", (snapshot["positionMs"] as? Number)?.toLong() ?: 0L)
        editor.putLong("durationMs", (snapshot["durationMs"] as? Number)?.toLong() ?: 0L)
        editor.putBoolean("completed", snapshot["completed"] as? Boolean ?: false)
        editor.putLong("updatedAtMs", (snapshot["updatedAtMs"] as? Number)?.toLong() ?: 0L)
        if (commit) editor.commit() else editor.apply()
    }

    @Synchronized
    fun read(context: Context): Map<String, Any?>? {
        cached?.let { return it }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val mediaId = prefs.getString("mediaId", null) ?: return null
        return mapOf(
            "mediaId" to mediaId,
            "positionMs" to prefs.getLong("positionMs", 0L),
            "durationMs" to prefs.getLong("durationMs", 0L),
            "completed" to prefs.getBoolean("completed", false),
            "updatedAtMs" to prefs.getLong("updatedAtMs", 0L)
        )
    }

    @Synchronized
    fun clear(context: Context) {
        cached = null
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().commit()
    }

    /** 划掉/销毁时把内存缓存同步落盘。无缓存时无事发生。 */
    @Synchronized
    fun commitCached(context: Context) {
        val snapshot = cached ?: return
        save(context, snapshot, commit = true)
    }
}
