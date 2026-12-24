//! SQLite 持久化（渐进迁移第 3 步）：rusqlite 接管与 drift 相同的
//! 数据库文件。表名/列名/类型与 `haze/lib/data/db/database.dart`
//! 一一对应（snake_case 列名、枚举存整数、bool 存 0/1、DateTime
//! 存 Unix 秒整数——drift 默认格式），存量库可被两套实现先后打开。
//!
//! 语义保持：
//! - upsert 扫描条目显式清 `missing_at`（bug 4）；
//! - mark_missing 只在完整扫描且只判定已授权类型（bug 2/3）；
//! - 旧式发现 id 迁移保留进度/收藏/播放列表/历史引用（bug 1）。
//! 一处有意改进：冲突更新时保留原 `added_at`（Dart 版每次重扫刷新，
//! 会打乱「最近加入」顺序，属中危 bug 12，Rust 版顺带根治；Dart
//! 回退路径已同语义对齐）。
//!
//! 阶段4 repo 切换：本 crate 提供 repo 级事务操作（progress /
//! favorites / playlists / media / discover / folder），桥接层在
//! 全局写锁内逐个调用，Dart 侧开关默认关、失败回退 drift 路径。
//! 同一 SQLite 文件、单一写入方：开关开时所有写走这里，drift
//! 只读（watch 流靠 Dart 侧 notifyUpdates 刷新）。

use std::collections::HashSet;
use std::path::Path;

use haze_core::{
    Favorite, HistoryEntry, Library, MediaItem, MediaKind, Playlist, PlaylistItem,
    ProgressEntry, Source, SourceKind,
};
use rusqlite::{params, Connection, OptionalExtension};

pub use haze_core::{MediaItem as MediaItemModel, Source as SourceModel};

pub const TARGET_SCHEMA_TABLES: &[&str] = &[
    "sources",
    "libraries",
    "media_items",
    "progress_entries",
    "playlists",
    "playlist_items",
    "favorites",
    "history_entries",
];

/// 与 drift `schemaVersion` 对齐。
pub const SCHEMA_VERSION: i64 = 1;

/// 播放历史保留上限（低危 bug 20：此前无上限增长）。
/// 与 Dart `ProgressRepository.historyLimit` 对齐。
pub const HISTORY_LIMIT: i64 = 1000;

const SCHEMA_SQL: &str = r#"
CREATE TABLE IF NOT EXISTS sources (
  id TEXT NOT NULL PRIMARY KEY,
  kind INTEGER NOT NULL,
  name TEXT NOT NULL,
  endpoint TEXT,
  username TEXT,
  secret_ref TEXT,
  options_json TEXT NOT NULL DEFAULT '{}',
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS libraries (
  id TEXT NOT NULL PRIMARY KEY,
  source_id TEXT NOT NULL REFERENCES sources (id) ON DELETE CASCADE,
  root_path TEXT NOT NULL,
  display_name TEXT NOT NULL,
  visible INTEGER NOT NULL DEFAULT 1,
  last_scan_at INTEGER,
  item_count INTEGER NOT NULL DEFAULT 0,
  UNIQUE (source_id, root_path)
);
CREATE TABLE IF NOT EXISTS media_items (
  id TEXT NOT NULL PRIMARY KEY,
  library_id TEXT NOT NULL REFERENCES libraries (id) ON DELETE CASCADE,
  path TEXT NOT NULL,
  doc_id TEXT,
  title TEXT NOT NULL,
  kind INTEGER NOT NULL,
  ext TEXT NOT NULL,
  size INTEGER NOT NULL,
  mtime_ms INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL DEFAULT 0,
  width INTEGER NOT NULL DEFAULT 0,
  height INTEGER NOT NULL DEFAULT 0,
  video_codec TEXT,
  audio_codec TEXT,
  album TEXT,
  artist TEXT,
  track_no INTEGER,
  disc_no INTEGER,
  year INTEGER,
  genre TEXT,
  poster_path TEXT,
  fingerprint TEXT NOT NULL,
  added_at INTEGER NOT NULL,
  missing_at INTEGER,
  UNIQUE (library_id, path)
);
CREATE TABLE IF NOT EXISTS progress_entries (
  media_id TEXT NOT NULL PRIMARY KEY REFERENCES media_items (id) ON DELETE CASCADE,
  position_ms INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL,
  completed INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS playlists (
  id TEXT NOT NULL PRIMARY KEY,
  name TEXT NOT NULL,
  note TEXT,
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS playlist_items (
  id TEXT NOT NULL PRIMARY KEY,
  playlist_id TEXT NOT NULL REFERENCES playlists (id) ON DELETE CASCADE,
  media_id TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  added_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS favorites (
  media_id TEXT NOT NULL PRIMARY KEY REFERENCES media_items (id) ON DELETE CASCADE,
  added_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS history_entries (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  media_id TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE,
  played_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_media_library_kind ON media_items(library_id, kind);
CREATE INDEX IF NOT EXISTS idx_media_title ON media_items(title);
CREATE INDEX IF NOT EXISTS idx_media_missing ON media_items(missing_at);
CREATE INDEX IF NOT EXISTS idx_progress_updated ON progress_entries(updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_history_played ON history_entries(played_at DESC);
CREATE INDEX IF NOT EXISTS idx_playlist_items_pos ON playlist_items(playlist_id, position);
"#;

pub type DbResult<T> = Result<T, rusqlite::Error>;

const UPSERT_MEDIA_SQL: &str = "INSERT INTO media_items (
                   id, library_id, path, doc_id, title, kind, ext, size, mtime_ms,
                   duration_ms, width, height, video_codec, audio_codec, album,
                   artist, track_no, disc_no, year, genre, poster_path,
                   fingerprint, added_at, missing_at)
                 VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,
                         ?16,?17,?18,?19,?20,?21,?22,?23,?24)
                 ON CONFLICT(id) DO UPDATE SET
                   library_id=excluded.library_id, path=excluded.path,
                   doc_id=excluded.doc_id, title=excluded.title,
                   kind=excluded.kind, ext=excluded.ext, size=excluded.size,
                   mtime_ms=excluded.mtime_ms,
                   duration_ms=CASE WHEN excluded.duration_ms > 0
                     THEN excluded.duration_ms ELSE media_items.duration_ms END,
                   width=excluded.width, height=excluded.height,
                   video_codec=excluded.video_codec,
                   audio_codec=excluded.audio_codec, album=excluded.album,
                   artist=excluded.artist, track_no=excluded.track_no,
                   disc_no=excluded.disc_no, year=excluded.year,
                   genre=excluded.genre, poster_path=excluded.poster_path,
                   fingerprint=excluded.fingerprint, missing_at=NULL";

/// 「发现」同步的一条：媒体本体 + 存量旧 id（`dev-<id>`，无则 None）。
pub struct DiscoverSyncItem {
    pub item: MediaItem,
    pub legacy_id: Option<String>,
}

pub struct Database {
    conn: Connection,
}

fn kind_to_i64(kind: MediaKind) -> i64 {
    kind as i64
}

fn kind_from_i64(v: i64) -> MediaKind {
    if v == MediaKind::Audio as i64 {
        MediaKind::Audio
    } else {
        MediaKind::Video
    }
}

fn source_kind_from_i64(v: i64) -> SourceKind {
    match v {
        1 => SourceKind::Webdav,
        2 => SourceKind::Dlna,
        3 => SourceKind::HttpDir,
        4 => SourceKind::Smb,
        5 => SourceKind::Device,
        _ => SourceKind::LocalFolder,
    }
}

impl Database {
    /// 打开（或创建）数据库文件。存量 drift 库直接打开，不改结构；
    /// 新库建表并写 `user_version = 1` 与 drift 对齐。
    pub fn open(path: &Path) -> DbResult<Self> {
        let conn = Connection::open(path)?;
        Self::init(conn)
    }

    pub fn open_in_memory() -> DbResult<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> DbResult<Self> {
        // 与 drift 连接共存同一文件：写锁竞争时等 5 秒而不是立刻
        // SQLITE_BUSY 失败回退。drift 侧同样设了 busy_timeout。
        conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;")?;
        // 存量库（drift 建好）不重跑 DDL：每次 repo 操作都开新连接，
        // CREATE IF NOT EXISTS 也要拿写锁，纯浪费且增加锁竞争。
        let table_count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name IN \
             ('sources','libraries','media_items','progress_entries','playlists',\
              'playlist_items','favorites','history_entries')",
            [],
            |r| r.get(0),
        )?;
        if table_count < TARGET_SCHEMA_TABLES.len() as i64 {
            conn.execute_batch(SCHEMA_SQL)?;
        }
        let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if version == 0 {
            conn.execute_batch(&format!("PRAGMA user_version = {SCHEMA_VERSION};"))?;
        }
        Ok(Self { conn })
    }

    /// 写操作前的 schema 守卫：版本与本实现不一致（drift 将来
    /// 迁移到更高版本）时拒绝写入，Dart 侧据此回退 drift 路径，
    /// 避免用旧 schema 理解新库写坏数据。
    pub fn ensure_supported_schema(&self) -> DbResult<()> {
        let version = self.schema_version()?;
        if version != SCHEMA_VERSION {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(())
    }

    pub fn schema_version(&self) -> DbResult<i64> {
        self.conn.query_row("PRAGMA user_version", [], |r| r.get(0))
    }

    pub fn table_names(&self) -> DbResult<Vec<String>> {
        let mut stmt = self.conn.prepare(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        rows.collect()
    }

    pub fn upsert_source(&mut self, source: &Source) -> DbResult<()> {
        self.conn.execute(
            "INSERT INTO sources (id, kind, name, endpoint, username, secret_ref, options_json, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT(id) DO UPDATE SET kind=excluded.kind, name=excluded.name,
               endpoint=excluded.endpoint, username=excluded.username,
               secret_ref=excluded.secret_ref, options_json=excluded.options_json",
            params![
                source.id,
                source.kind as i64,
                source.name,
                source.endpoint,
                source.username,
                source.secret_ref,
                source.options_json,
                source.created_at_unix,
            ],
        )?;
        Ok(())
    }

    pub fn get_source(&self, id: &str) -> DbResult<Option<Source>> {
        self.conn
            .query_row(
                "SELECT id, kind, name, endpoint, username, secret_ref, options_json, created_at
                 FROM sources WHERE id = ?1",
                params![id],
                |r| {
                    Ok(Source {
                        id: r.get(0)?,
                        kind: source_kind_from_i64(r.get(1)?),
                        name: r.get(2)?,
                        endpoint: r.get(3)?,
                        username: r.get(4)?,
                        secret_ref: r.get(5)?,
                        options_json: r.get(6)?,
                        created_at_unix: r.get(7)?,
                    })
                },
            )
            .optional()
    }

    pub fn upsert_library(&mut self, library: &Library) -> DbResult<()> {
        self.conn.execute(
            "INSERT INTO libraries (id, source_id, root_path, display_name, visible, last_scan_at, item_count)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(id) DO UPDATE SET source_id=excluded.source_id,
               root_path=excluded.root_path, display_name=excluded.display_name,
               visible=excluded.visible, last_scan_at=excluded.last_scan_at,
               item_count=excluded.item_count",
            params![
                library.id,
                library.source_id,
                library.root_path,
                library.display_name,
                library.visible as i64,
                library.last_scan_at_unix,
                library.item_count,
            ],
        )?;
        Ok(())
    }

    /// 批量 upsert 扫描条目（单事务）。冲突时更新元数据并显式清
    /// `missing_at`（bug 4），保留原 `added_at`。
    pub fn upsert_media_items(&mut self, items: &[MediaItem]) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        // 稳定 id 大小写修复（bug 16）后，存量行 id 是全小写路径、
        // 新扫描 id 保留大小写：按 (library_id, path) 命中旧行时先
        // 迁移 id（保进度/收藏/列表/历史），否则会撞
        // UNIQUE(library_id, path) 或生成重复行、旧行被标 missing。
        for item in items {
            let existing: Option<String> = tx
                .query_row(
                    "SELECT id FROM media_items WHERE library_id = ?1 AND path = ?2",
                    params![item.library_id, item.path],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(old_id) = existing {
                if old_id != item.id {
                    Self::migrate_media_id_tx(&tx, &old_id, &item.id)?;
                }
            }
        }
        {
            let mut stmt = tx.prepare(UPSERT_MEDIA_SQL)?;
            for item in items {
                stmt.execute(params![
                    item.id,
                    item.library_id,
                    item.path,
                    item.doc_id,
                    item.title,
                    kind_to_i64(item.kind),
                    item.ext,
                    item.size,
                    item.mtime_ms,
                    item.duration_ms,
                    item.width,
                    item.height,
                    item.video_codec,
                    item.audio_codec,
                    item.album,
                    item.artist,
                    item.track_no,
                    item.disc_no,
                    item.year,
                    item.genre,
                    item.poster_path,
                    item.fingerprint,
                    item.added_at_unix,
                    item.missing_at_unix,
                ])?;
            }
        }
        tx.commit()
    }

    fn row_to_media(row: &rusqlite::Row<'_>) -> rusqlite::Result<MediaItem> {
        Ok(MediaItem {
            id: row.get(0)?,
            library_id: row.get(1)?,
            path: row.get(2)?,
            doc_id: row.get(3)?,
            title: row.get(4)?,
            kind: kind_from_i64(row.get(5)?),
            ext: row.get(6)?,
            size: row.get(7)?,
            mtime_ms: row.get(8)?,
            duration_ms: row.get(9)?,
            width: row.get(10)?,
            height: row.get(11)?,
            video_codec: row.get(12)?,
            audio_codec: row.get(13)?,
            album: row.get(14)?,
            artist: row.get(15)?,
            track_no: row.get(16)?,
            disc_no: row.get(17)?,
            year: row.get(18)?,
            genre: row.get(19)?,
            poster_path: row.get(20)?,
            fingerprint: row.get(21)?,
            added_at_unix: row.get(22)?,
            missing_at_unix: row.get(23)?,
        })
    }

    const MEDIA_COLUMNS: &'static str = "id, library_id, path, doc_id, title, kind, ext, size, \
        mtime_ms, duration_ms, width, height, video_codec, audio_codec, album, artist, \
        track_no, disc_no, year, genre, poster_path, fingerprint, added_at, missing_at";

    pub fn get_media(&self, id: &str) -> DbResult<Option<MediaItem>> {
        self.conn
            .query_row(
                &format!(
                    "SELECT {} FROM media_items WHERE id = ?1",
                    Self::MEDIA_COLUMNS
                ),
                params![id],
                Self::row_to_media,
            )
            .optional()
    }

    pub fn list_media(
        &self,
        library_id: &str,
        kind: Option<MediaKind>,
        include_missing: bool,
    ) -> DbResult<Vec<MediaItem>> {
        let mut sql = format!(
            "SELECT {} FROM media_items WHERE library_id = ?1",
            Self::MEDIA_COLUMNS
        );
        if kind.is_some() {
            sql += " AND kind = ?2";
        }
        if !include_missing {
            sql += " AND missing_at IS NULL";
        }
        sql += " ORDER BY title";
        let mut stmt = self.conn.prepare(&sql)?;
        let rows = match kind {
            Some(k) => stmt.query_map(params![library_id, kind_to_i64(k)], Self::row_to_media)?,
            None => stmt.query_map(params![library_id], Self::row_to_media)?,
        };
        rows.collect()
    }

    pub fn media_count(&self, library_id: Option<&str>) -> DbResult<i64> {
        match library_id {
            Some(id) => self.conn.query_row(
                "SELECT COUNT(*) FROM media_items WHERE library_id = ?1 AND missing_at IS NULL",
                params![id],
                |r| r.get(0),
            ),
            None => self.conn.query_row(
                "SELECT COUNT(*) FROM media_items WHERE missing_at IS NULL",
                [],
                |r| r.get(0),
            ),
        }
    }

    /// 标记缺失：仅完整扫描（`complete`）且只判定已授权类型
    /// （bug 2/3）。返回新标 missing 的条数。
    pub fn mark_missing(
        &mut self,
        library_id: &str,
        alive_ids: &HashSet<String>,
        complete: bool,
        granted_kinds: &[MediaKind],
        now_unix: i64,
    ) -> DbResult<usize> {
        if !complete || granted_kinds.is_empty() {
            return Ok(0);
        }
        let granted: HashSet<i64> = granted_kinds.iter().map(|k| kind_to_i64(*k)).collect();
        let existing: Vec<(String, i64)> = {
            let mut stmt = self.conn.prepare(
                "SELECT id, kind FROM media_items
                 WHERE library_id = ?1 AND missing_at IS NULL",
            )?;
            let rows = stmt.query_map(params![library_id], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
            })?;
            rows.collect::<DbResult<Vec<_>>>()?
        };
        let gone: Vec<String> = existing
            .into_iter()
            .filter(|(id, kind)| granted.contains(kind) && !alive_ids.contains(id))
            .map(|(id, _)| id)
            .collect();
        let tx = self.conn.transaction()?;
        for id in &gone {
            tx.execute(
                "UPDATE media_items SET missing_at = ?1 WHERE id = ?2",
                params![now_unix, id],
            )?;
        }
        tx.commit()?;
        Ok(gone.len())
    }

    /// 旧式发现 id 迁移：改 media 主键并把进度/收藏/播放列表/历史
    /// 引用一并改指。新 id 已存在时合并（引用改指后删旧行，
    /// 进度/收藏主键冲突时保留新行已有记录）。
    pub fn migrate_media_id(&mut self, old_id: &str, new_id: &str) -> DbResult<bool> {
        let tx = self.conn.transaction()?;
        let done = Self::migrate_media_id_tx(&tx, old_id, new_id)?;
        tx.commit()?;
        Ok(done)
    }

    /// 旧 id 迁移（事务内版，供 upsert / discover sync / 重命名复用）：
    /// 改 media 主键并把进度/收藏/播放列表/历史引用一并改指。
    /// 新 id 已存在时合并后删旧行：进度保留更新时间较新的一条
    /// （与 Dart discover 迁移同语义），收藏保留新行已有的。
    fn migrate_media_id_tx(
        tx: &rusqlite::Transaction<'_>,
        old_id: &str,
        new_id: &str,
    ) -> DbResult<bool> {
        if old_id == new_id {
            return Ok(false);
        }
        let old_exists: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?1)",
            params![old_id],
            |r| r.get(0),
        )?;
        if !old_exists {
            return Ok(false);
        }
        let new_exists: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?1)",
            params![new_id],
            |r| r.get(0),
        )?;
        tx.execute_batch("PRAGMA defer_foreign_keys = ON;")?;
        if !new_exists {
            tx.execute(
                "UPDATE media_items SET id = ?1 WHERE id = ?2",
                params![new_id, old_id],
            )?;
        } else {
            // 进度两边都有：删较旧的一条，剩下的改指新 id。
            tx.execute(
                "DELETE FROM progress_entries WHERE media_id = ?1 AND EXISTS \
                 (SELECT 1 FROM progress_entries p2 WHERE p2.media_id = ?2 \
                  AND p2.updated_at >= progress_entries.updated_at)",
                params![old_id, new_id],
            )?;
            tx.execute(
                "DELETE FROM progress_entries WHERE media_id = ?1 AND EXISTS \
                 (SELECT 1 FROM progress_entries p2 WHERE p2.media_id = ?2 \
                  AND p2.updated_at < progress_entries.updated_at)",
                params![new_id, old_id],
            )?;
            // 收藏主键冲突时保留新行已有的。
            tx.execute(
                "DELETE FROM favorites WHERE media_id = ?1 AND EXISTS \
                 (SELECT 1 FROM favorites WHERE media_id = ?2)",
                params![old_id, new_id],
            )?;
        }
        for table in ["progress_entries", "favorites", "playlist_items", "history_entries"] {
            tx.execute(
                &format!("UPDATE {table} SET media_id = ?1 WHERE media_id = ?2"),
                params![new_id, old_id],
            )?;
        }
        if new_exists {
            tx.execute("DELETE FROM media_items WHERE id = ?1", params![old_id])?;
        }
        Ok(true)
    }

    pub fn upsert_progress(&mut self, progress: &ProgressEntry) -> DbResult<()> {
        self.conn.execute(
            "INSERT INTO progress_entries (media_id, position_ms, duration_ms, completed, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(media_id) DO UPDATE SET position_ms=excluded.position_ms,
               duration_ms=excluded.duration_ms, completed=excluded.completed,
               updated_at=excluded.updated_at",
            params![
                progress.media_id,
                progress.position_ms,
                progress.duration_ms,
                progress.completed as i64,
                progress.updated_at_unix,
            ],
        )?;
        Ok(())
    }

    pub fn get_progress(&self, media_id: &str) -> DbResult<Option<ProgressEntry>> {
        self.conn
            .query_row(
                "SELECT media_id, position_ms, duration_ms, completed, updated_at
                 FROM progress_entries WHERE media_id = ?1",
                params![media_id],
                |r| {
                    Ok(ProgressEntry {
                        media_id: r.get(0)?,
                        position_ms: r.get(1)?,
                        duration_ms: r.get(2)?,
                        completed: r.get::<_, i64>(3)? != 0,
                        updated_at_unix: r.get(4)?,
                    })
                },
            )
            .optional()
    }

    pub fn set_favorite(&mut self, media_id: &str, favorite: bool, now_unix: i64) -> DbResult<()> {
        if favorite {
            self.conn.execute(
                "INSERT INTO favorites (media_id, added_at) VALUES (?1, ?2)
                 ON CONFLICT(media_id) DO NOTHING",
                params![media_id, now_unix],
            )?;
        } else {
            self.conn
                .execute("DELETE FROM favorites WHERE media_id = ?1", params![media_id])?;
        }
        Ok(())
    }

    pub fn list_favorites(&self) -> DbResult<Vec<Favorite>> {
        let mut stmt = self
            .conn
            .prepare("SELECT media_id, added_at FROM favorites ORDER BY added_at DESC")?;
        let rows = stmt.query_map([], |r| {
            Ok(Favorite {
                media_id: r.get(0)?,
                added_at_unix: r.get(1)?,
            })
        })?;
        rows.collect()
    }

    pub fn upsert_playlist(&mut self, playlist: &Playlist) -> DbResult<()> {
        self.conn.execute(
            "INSERT INTO playlists (id, name, note, sort_order, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(id) DO UPDATE SET name=excluded.name, note=excluded.note,
               sort_order=excluded.sort_order, updated_at=excluded.updated_at",
            params![
                playlist.id,
                playlist.name,
                playlist.note,
                playlist.sort_order,
                playlist.created_at_unix,
                playlist.updated_at_unix,
            ],
        )?;
        Ok(())
    }

    pub fn list_playlists(&self) -> DbResult<Vec<Playlist>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, name, note, sort_order, created_at, updated_at
             FROM playlists ORDER BY sort_order, created_at",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(Playlist {
                id: r.get(0)?,
                name: r.get(1)?,
                note: r.get(2)?,
                sort_order: r.get(3)?,
                created_at_unix: r.get(4)?,
                updated_at_unix: r.get(5)?,
            })
        })?;
        rows.collect()
    }

    /// 追加条目到播放列表尾部，position 自动接续。
    pub fn append_playlist_item(&mut self, item: &PlaylistItem) -> DbResult<i64> {
        let next: i64 = self.conn.query_row(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_items WHERE playlist_id = ?1",
            params![item.playlist_id],
            |r| r.get(0),
        )?;
        self.conn.execute(
            "INSERT INTO playlist_items (id, playlist_id, media_id, position, added_at)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![item.id, item.playlist_id, item.media_id, next, item.added_at_unix],
        )?;
        Ok(next)
    }

    pub fn list_playlist_items(&self, playlist_id: &str) -> DbResult<Vec<PlaylistItem>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, playlist_id, media_id, position, added_at
             FROM playlist_items WHERE playlist_id = ?1 ORDER BY position",
        )?;
        let rows = stmt.query_map(params![playlist_id], |r| {
            Ok(PlaylistItem {
                id: r.get(0)?,
                playlist_id: r.get(1)?,
                media_id: r.get(2)?,
                position: r.get(3)?,
                added_at_unix: r.get(4)?,
            })
        })?;
        rows.collect()
    }

    /// 整体重排：按给定条目 id 顺序重写 position（单事务）。
    pub fn reorder_playlist(&mut self, playlist_id: &str, item_ids: &[String]) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        for (i, id) in item_ids.iter().enumerate() {
            tx.execute(
                "UPDATE playlist_items SET position = ?1 WHERE id = ?2 AND playlist_id = ?3",
                params![i as i64, id, playlist_id],
            )?;
        }
        tx.commit()
    }

    pub fn add_history(&mut self, media_id: &str, played_at_unix: i64) -> DbResult<i64> {
        self.conn.execute(
            "INSERT INTO history_entries (media_id, played_at) VALUES (?1, ?2)",
            params![media_id, played_at_unix],
        )?;
        Ok(self.conn.last_insert_rowid())
    }

    pub fn recent_history(&self, limit: i64) -> DbResult<Vec<HistoryEntry>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, media_id, played_at FROM history_entries
             ORDER BY played_at DESC, id DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![limit], |r| {
            Ok(HistoryEntry {
                id: r.get(0)?,
                media_id: r.get(1)?,
                played_at_unix: r.get(2)?,
            })
        })?;
        rows.collect()
    }

    // ------------------------------------------------------------ repo 级操作（阶段4）
    //
    // 与 Dart repo 一一对应，全部单事务或单语句原子：桥接层报错时
    // Dart 回退 drift 路径重做，不会出现两边各写一半。

    pub fn clear_progress(&mut self, media_id: &str) -> DbResult<()> {
        self.conn.execute(
            "DELETE FROM progress_entries WHERE media_id = ?1",
            params![media_id],
        )?;
        Ok(())
    }

    /// 记一条播放历史并裁剪到上限（bug 20）。裁剪按 played_at/id
    /// 倒序保留最新 `limit` 条，与 Dart 回退同语义。
    pub fn add_history_pruned(
        &mut self,
        media_id: &str,
        played_at_unix: i64,
        limit: i64,
    ) -> DbResult<i64> {
        let tx = self.conn.transaction()?;
        tx.execute(
            "INSERT INTO history_entries (media_id, played_at) VALUES (?1, ?2)",
            params![media_id, played_at_unix],
        )?;
        let id = tx.last_insert_rowid();
        if limit > 0 {
            tx.execute(
                "DELETE FROM history_entries WHERE id NOT IN \
                 (SELECT id FROM history_entries ORDER BY played_at DESC, id DESC LIMIT ?1)",
                params![limit],
            )?;
        }
        tx.commit()?;
        Ok(id)
    }

    pub fn is_favorite(&self, media_id: &str) -> DbResult<bool> {
        self.conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM favorites WHERE media_id = ?1)",
            params![media_id],
            |r| r.get(0),
        )
    }

    /// 原子切换收藏，返回切换后的状态。单事务内读+写，避免
    /// Dart 先查后写在并发点击时读到旧状态。
    pub fn toggle_favorite(&mut self, media_id: &str, now_unix: i64) -> DbResult<bool> {
        let tx = self.conn.transaction()?;
        let current: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM favorites WHERE media_id = ?1)",
            params![media_id],
            |r| r.get(0),
        )?;
        if current {
            tx.execute("DELETE FROM favorites WHERE media_id = ?1", params![media_id])?;
        } else {
            tx.execute(
                "INSERT INTO favorites (media_id, added_at) VALUES (?1, ?2) \
                 ON CONFLICT(media_id) DO NOTHING",
                params![media_id, now_unix],
            )?;
        }
        tx.commit()?;
        Ok(!current)
    }

    pub fn create_playlist(&mut self, id: &str, name: &str, now_unix: i64) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        let count: i64 =
            tx.query_row("SELECT COUNT(*) FROM playlists", [], |r| r.get(0))?;
        tx.execute(
            "INSERT INTO playlists (id, name, note, sort_order, created_at, updated_at) \
             VALUES (?1, ?2, NULL, ?3, ?4, ?4)",
            params![id, name, count, now_unix],
        )?;
        tx.commit()
    }

    pub fn rename_playlist(&mut self, id: &str, name: &str, now_unix: i64) -> DbResult<()> {
        self.conn.execute(
            "UPDATE playlists SET name = ?1, updated_at = ?2 WHERE id = ?3",
            params![name, now_unix, id],
        )?;
        Ok(())
    }

    pub fn delete_playlist(&mut self, id: &str) -> DbResult<()> {
        self.conn
            .execute("DELETE FROM playlists WHERE id = ?1", params![id])?;
        Ok(())
    }

    /// 批量追加条目（position 接续）并 touch 列表，单事务。
    pub fn add_playlist_items(
        &mut self,
        playlist_id: &str,
        items: &[(String, String)], // (item_id, media_id)
        now_unix: i64,
    ) -> DbResult<()> {
        if items.is_empty() {
            return Ok(());
        }
        let tx = self.conn.transaction()?;
        let base: i64 = tx.query_row(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_items WHERE playlist_id = ?1",
            params![playlist_id],
            |r| r.get(0),
        )?;
        for (i, (item_id, media_id)) in items.iter().enumerate() {
            tx.execute(
                "INSERT INTO playlist_items (id, playlist_id, media_id, position, added_at) \
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![item_id, playlist_id, media_id, base + i as i64, now_unix],
            )?;
        }
        tx.execute(
            "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
            params![now_unix, playlist_id],
        )?;
        tx.commit()
    }

    /// 删除一条并压紧 position、touch 列表，单事务。
    pub fn remove_playlist_item(
        &mut self,
        item_id: &str,
        playlist_id: &str,
        now_unix: i64,
    ) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        tx.execute("DELETE FROM playlist_items WHERE id = ?1", params![item_id])?;
        let ids: Vec<String> = {
            let mut stmt = tx.prepare(
                "SELECT id FROM playlist_items WHERE playlist_id = ?1 ORDER BY position",
            )?;
            let rows = stmt.query_map(params![playlist_id], |r| r.get::<_, String>(0))?;
            rows.collect::<DbResult<Vec<_>>>()?
        };
        for (i, id) in ids.iter().enumerate() {
            tx.execute(
                "UPDATE playlist_items SET position = ?1 WHERE id = ?2",
                params![i as i64, id],
            )?;
        }
        tx.execute(
            "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
            params![now_unix, playlist_id],
        )?;
        tx.commit()
    }

    /// 整体重排：先校验新顺序是现有条目 id 的排列，非法返回
    /// false 且不写（与 Dart PlaylistRepository.reorder 同语义）。
    pub fn reorder_playlist_items(
        &mut self,
        playlist_id: &str,
        item_ids: &[String],
        now_unix: i64,
    ) -> DbResult<bool> {
        let tx = self.conn.transaction()?;
        let existing: Vec<String> = {
            let mut stmt =
                tx.prepare("SELECT id FROM playlist_items WHERE playlist_id = ?1")?;
            let rows = stmt.query_map(params![playlist_id], |r| r.get::<_, String>(0))?;
            rows.collect::<DbResult<Vec<_>>>()?
        };
        let existing_set: HashSet<&String> = existing.iter().collect();
        let new_set: HashSet<&String> = item_ids.iter().collect();
        if existing.len() != item_ids.len() || existing_set != new_set {
            return Ok(false);
        }
        for (i, id) in item_ids.iter().enumerate() {
            tx.execute(
                "UPDATE playlist_items SET position = ?1 WHERE id = ?2 AND playlist_id = ?3",
                params![i as i64, id, playlist_id],
            )?;
        }
        tx.execute(
            "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
            params![now_unix, playlist_id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// 用户编辑元数据写库（与 Dart MediaRepository.updateMetadata 对应）。
    #[allow(clippy::too_many_arguments)]
    pub fn update_media_metadata(
        &mut self,
        id: &str,
        title: &str,
        artist: Option<&str>,
        album: Option<&str>,
        genre: Option<&str>,
        year: Option<i64>,
        track_no: Option<i64>,
        disc_no: Option<i64>,
    ) -> DbResult<()> {
        self.conn.execute(
            "UPDATE media_items SET title = ?1, artist = ?2, album = ?3, genre = ?4, \
             year = ?5, track_no = ?6, disc_no = ?7 WHERE id = ?8",
            params![title, artist, album, genre, year, track_no, disc_no, id],
        )?;
        Ok(())
    }

    /// 标签补读回填（MetadataBackfill）：title 为 None 时保留原值，
    /// duration_ms <= 0 时保留原值，其余字段照写（含写 null）。
    #[allow(clippy::too_many_arguments)]
    pub fn update_media_tags(
        &mut self,
        id: &str,
        title: Option<&str>,
        album: Option<&str>,
        artist: Option<&str>,
        genre: Option<&str>,
        year: Option<i64>,
        track_no: Option<i64>,
        duration_ms: i64,
    ) -> DbResult<()> {
        self.conn.execute(
            "UPDATE media_items SET title = COALESCE(?1, title), album = ?2, \
             artist = ?3, genre = ?4, year = ?5, track_no = ?6, \
             duration_ms = CASE WHEN ?7 > 0 THEN ?7 ELSE duration_ms END \
             WHERE id = ?8",
            params![title, album, artist, genre, year, track_no, duration_ms, id],
        )?;
        Ok(())
    }

    /// 用户明确删源文件后整行删除（子表外键级联）。
    pub fn delete_media(&mut self, id: &str) -> DbResult<()> {
        self.conn
            .execute("DELETE FROM media_items WHERE id = ?1", params![id])?;
        Ok(())
    }

    /// SAF 重命名同步：id 随新路径迁移 + path/docId/标题更新，
    /// 单事务。目标 id 已被别的条目占用返回 false 且不写，
    /// Dart 侧据此抛 StateError（与回退路径同语义）。
    pub fn rename_media_saf(
        &mut self,
        old_id: &str,
        new_id: &str,
        new_path: &str,
        new_doc_id: Option<&str>,
        new_title: &str,
    ) -> DbResult<bool> {
        let tx = self.conn.transaction()?;
        if new_id != old_id {
            let taken: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?1)",
                params![new_id],
                |r| r.get(0),
            )?;
            if taken {
                return Ok(false);
            }
            Self::migrate_media_id_tx(&tx, old_id, new_id)?;
        }
        tx.execute(
            "UPDATE media_items SET path = ?1, doc_id = COALESCE(?2, doc_id), \
             title = ?3 WHERE id = ?4",
            params![new_path, new_doc_id, new_title, new_id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// MediaStore 重命名同步：id/docId 不变，只改路径与标题。
    pub fn rename_media_device(
        &mut self,
        id: &str,
        new_path: &str,
        new_title: &str,
    ) -> DbResult<()> {
        self.conn.execute(
            "UPDATE media_items SET path = ?1, title = ?2 WHERE id = ?3",
            params![new_path, new_title, id],
        )?;
        Ok(())
    }

    pub fn update_source_tree(
        &mut self,
        source_id: &str,
        tree_uri: &str,
        options_json: &str,
    ) -> DbResult<()> {
        self.conn.execute(
            "UPDATE sources SET endpoint = ?1, options_json = ?2 WHERE id = ?3",
            params![tree_uri, options_json, source_id],
        )?;
        Ok(())
    }

    pub fn source_options(&self, source_id: &str) -> DbResult<Option<String>> {
        self.conn
            .query_row(
                "SELECT options_json FROM sources WHERE id = ?1",
                params![source_id],
                |r| r.get(0),
            )
            .optional()
    }

    /// 登记 SAF 文件夹为来源+库；同一棵树重复导入复用已有库
    /// （中危 bug 13），只刷新 options（树根 documentId）。
    /// 返回 (库, 来源名, endpoint, 是否新建)。
    #[allow(clippy::too_many_arguments)]
    pub fn add_local_folder(
        &mut self,
        source_id: &str,
        library_id: &str,
        name: &str,
        tree_uri: &str,
        options_json: &str,
        now_unix: i64,
    ) -> DbResult<(Library, String, Option<String>, bool)> {
        let tx = self.conn.transaction()?;
        let existing: Option<(String, String, String, String, Option<String>, i64, Option<i64>)> =
            tx.query_row(
                "SELECT l.id, l.source_id, l.root_path, l.display_name, s.endpoint, \
                        l.item_count, l.last_scan_at \
                 FROM libraries l JOIN sources s ON s.id = l.source_id \
                 WHERE s.kind = 0 AND s.endpoint = ?1 AND l.root_path = ?1 \
                 ORDER BY s.created_at LIMIT 1",
                params![tree_uri],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                        r.get(6)?,
                    ))
                },
            )
            .optional()?;
        if let Some((lib_id, src_id, root, display, endpoint, count, last_scan)) = existing {
            tx.execute(
                "UPDATE sources SET options_json = ?1 WHERE id = ?2",
                params![options_json, src_id],
            )?;
            let source_name: String = tx.query_row(
                "SELECT name FROM sources WHERE id = ?1",
                params![src_id],
                |r| r.get(0),
            )?;
            tx.commit()?;
            return Ok((
                Library {
                    id: lib_id,
                    source_id: src_id,
                    root_path: root,
                    display_name: display,
                    visible: true,
                    last_scan_at_unix: last_scan,
                    item_count: count,
                },
                source_name,
                endpoint,
                false,
            ));
        }
        tx.execute(
            "INSERT INTO sources (id, kind, name, endpoint, username, secret_ref, \
             options_json, created_at) VALUES (?1, 0, ?2, ?3, NULL, NULL, ?4, ?5)",
            params![source_id, name, tree_uri, options_json, now_unix],
        )?;
        tx.execute(
            "INSERT INTO libraries (id, source_id, root_path, display_name, visible, \
             last_scan_at, item_count) VALUES (?1, ?2, ?3, ?4, 1, NULL, 0)",
            params![library_id, source_id, tree_uri, name],
        )?;
        tx.commit()?;
        Ok((
            Library {
                id: library_id.to_string(),
                source_id: source_id.to_string(),
                root_path: tree_uri.to_string(),
                display_name: name.to_string(),
                visible: true,
                last_scan_at_unix: None,
                item_count: 0,
            },
            name.to_string(),
            Some(tree_uri.to_string()),
            true,
        ))
    }

    /// 扫描后刷新库统计：条目数按库内实际未缺失条目算（不是本次
    /// 写入数，取消/局部扫描时写入数只是子集），返回该计数。
    pub fn update_library_stats(
        &mut self,
        library_id: &str,
        now_unix: i64,
    ) -> DbResult<i64> {
        let tx = self.conn.transaction()?;
        let count: i64 = tx.query_row(
            "SELECT COUNT(*) FROM media_items WHERE library_id = ?1 AND missing_at IS NULL",
            params![library_id],
            |r| r.get(0),
        )?;
        tx.execute(
            "UPDATE libraries SET item_count = ?1, last_scan_at = ?2 WHERE id = ?3",
            params![count, now_unix, library_id],
        )?;
        tx.commit()?;
        Ok(count)
    }

    pub fn count_by_kind(
        &self,
        kind: MediaKind,
        library_id: Option<&str>,
    ) -> DbResult<i64> {
        match library_id {
            Some(id) => self.conn.query_row(
                "SELECT COUNT(*) FROM media_items \
                 WHERE kind = ?1 AND missing_at IS NULL AND library_id = ?2",
                params![kind_to_i64(kind), id],
                |r| r.get(0),
            ),
            None => self.conn.query_row(
                "SELECT COUNT(*) FROM media_items WHERE kind = ?1 AND missing_at IS NULL",
                params![kind_to_i64(kind)],
                |r| r.get(0),
            ),
        }
    }

    /// 「发现」整轮同步，单事务：确保本机库存在 → 旧 id 迁移 →
    /// 批量 upsert（保留 added_at、清 missing_at）→ 已授权类型
    /// 的消失条目标 missing → 刷新库统计。返回未缺失条目数。
    /// 任一步失败整轮回滚，Dart 回退路径重做不会重复入库。
    pub fn discover_sync(
        &mut self,
        items: &[DiscoverSyncItem],
        granted_kinds: &[MediaKind],
        now_unix: i64,
    ) -> DbResult<i64> {
        let tx = self.conn.transaction()?;
        tx.execute(
            "INSERT INTO sources (id, kind, name, endpoint, username, secret_ref, \
             options_json, created_at) VALUES ('src-device', 5, '本机媒体', NULL, \
             NULL, NULL, '{}', ?1) ON CONFLICT(id) DO NOTHING",
            params![now_unix],
        )?;
        tx.execute(
            "INSERT INTO libraries (id, source_id, root_path, display_name, visible, \
             last_scan_at, item_count) VALUES ('lib-device', 'src-device', '/', \
             '本机媒体', 1, NULL, 0) ON CONFLICT(id) DO NOTHING",
            [],
        )?;
        let mut seen: HashSet<String> = HashSet::new();
        for entry in items {
            seen.insert(entry.item.id.clone());
            if let Some(legacy_id) = &entry.legacy_id {
                // 旧 id 行的 kind 与本次文件一致才迁移（同号另一类
                // 文件的行等它自己那类同步时再迁，bug 1 语义）。
                let legacy_kind: Option<i64> = tx
                    .query_row(
                        "SELECT kind FROM media_items WHERE id = ?1 AND library_id = 'lib-device'",
                        params![legacy_id],
                        |r| r.get(0),
                    )
                    .optional()?;
                if legacy_kind == Some(kind_to_i64(entry.item.kind)) {
                    Self::migrate_media_id_tx(&tx, legacy_id, &entry.item.id)?;
                }
            }
        }
        // upsert 与 upsert_media_items 同 SQL 语义；这里在同一事务内
        // 逐条执行（prepare 一次）。(library_id,path) 命中异 id 行
        // 时先迁移，避免撞唯一约束。
        for entry in items {
            let existing: Option<String> = tx
                .query_row(
                    "SELECT id FROM media_items WHERE library_id = ?1 AND path = ?2",
                    params![entry.item.library_id, entry.item.path],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(old_id) = existing {
                if old_id != entry.item.id {
                    Self::migrate_media_id_tx(&tx, &old_id, &entry.item.id)?;
                }
            }
        }
        {
            let mut stmt = tx.prepare(UPSERT_MEDIA_SQL)?;
            for entry in items {
                let item = &entry.item;
                stmt.execute(params![
                    item.id, item.library_id, item.path, item.doc_id, item.title,
                    kind_to_i64(item.kind), item.ext, item.size, item.mtime_ms,
                    item.duration_ms, item.width, item.height, item.video_codec,
                    item.audio_codec, item.album, item.artist, item.track_no,
                    item.disc_no, item.year, item.genre, item.poster_path,
                    item.fingerprint, item.added_at_unix, item.missing_at_unix,
                ])?;
            }
        }
        // 消失判定：只判定已授权类型（bug 3）。
        if !granted_kinds.is_empty() {
            let granted: HashSet<i64> =
                granted_kinds.iter().map(|k| kind_to_i64(*k)).collect();
            let known: Vec<(String, i64)> = {
                let mut stmt = tx.prepare(
                    "SELECT id, kind FROM media_items \
                     WHERE library_id = 'lib-device' AND missing_at IS NULL",
                )?;
                let rows = stmt.query_map([], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
                })?;
                rows.collect::<DbResult<Vec<_>>>()?
            };
            for (id, kind) in known {
                if granted.contains(&kind) && !seen.contains(&id) {
                    tx.execute(
                        "UPDATE media_items SET missing_at = ?1 WHERE id = ?2",
                        params![now_unix, id],
                    )?;
                }
            }
        }
        let alive: i64 = tx.query_row(
            "SELECT COUNT(*) FROM media_items \
             WHERE library_id = 'lib-device' AND missing_at IS NULL",
            [],
            |r| r.get(0),
        )?;
        tx.execute(
            "UPDATE libraries SET last_scan_at = ?1, item_count = ?2 WHERE id = 'lib-device'",
            params![now_unix, alive],
        )?;
        tx.commit()?;
        Ok(alive)
    }

    /// 确保本机媒体来源+库存在（DiscoverRepository.ensureLibrary）。
    pub fn ensure_device_library(&mut self, now_unix: i64) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        tx.execute(
            "INSERT INTO sources (id, kind, name, endpoint, username, secret_ref, \
             options_json, created_at) VALUES ('src-device', 5, '本机媒体', NULL, \
             NULL, NULL, '{}', ?1) ON CONFLICT(id) DO NOTHING",
            params![now_unix],
        )?;
        tx.execute(
            "INSERT INTO libraries (id, source_id, root_path, display_name, visible, \
             last_scan_at, item_count) VALUES ('lib-device', 'src-device', '/', \
             '本机媒体', 1, NULL, 0) ON CONFLICT(id) DO NOTHING",
            [],
        )?;
        tx.commit()
    }

}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_media(id: &str, kind: MediaKind) -> MediaItem {
        MediaItem {
            id: id.to_string(),
            library_id: "lib-device".to_string(),
            path: format!("/music/{id}.mp3"),
            doc_id: None,
            title: id.to_string(),
            kind,
            ext: "mp3".to_string(),
            size: 1000,
            mtime_ms: 42,
            duration_ms: 180_000,
            width: 0,
            height: 0,
            video_codec: None,
            audio_codec: None,
            album: None,
            artist: None,
            track_no: None,
            disc_no: None,
            year: None,
            genre: None,
            poster_path: None,
            fingerprint: "1000-42".to_string(),
            added_at_unix: 1_700_000_000,
            missing_at_unix: None,
        }
    }

    fn seeded() -> Database {
        let mut db = Database::open_in_memory().unwrap();
        db.upsert_source(&Source {
            id: "src-device".into(),
            kind: SourceKind::Device,
            name: "本机媒体".into(),
            endpoint: None,
            username: None,
            secret_ref: None,
            options_json: "{}".into(),
            created_at_unix: 1_700_000_000,
        })
        .unwrap();
        db.upsert_library(&Library {
            id: "lib-device".into(),
            source_id: "src-device".into(),
            root_path: "/".into(),
            display_name: "本机媒体".into(),
            visible: true,
            last_scan_at_unix: None,
            item_count: 0,
        })
        .unwrap();
        db
    }

    #[test]
    fn schema_matches_drift_tables_and_version() {
        let db = seeded();
        assert_eq!(db.schema_version().unwrap(), 1);
        let tables = db.table_names().unwrap();
        for expected in TARGET_SCHEMA_TABLES {
            assert!(tables.iter().any(|t| t == expected), "missing {expected}");
        }
    }

    #[test]
    fn crud_progress_favorites_playlists_history() {
        let mut db = seeded();
        db.upsert_media_items(&[
            sample_media("dev-audio-1", MediaKind::Audio),
            sample_media("dev-video-1", MediaKind::Video),
        ])
        .unwrap();
        assert_eq!(db.media_count(None).unwrap(), 2);
        db.upsert_progress(&ProgressEntry {
            media_id: "dev-audio-1".into(),
            position_ms: 60_000,
            duration_ms: 180_000,
            completed: false,
            updated_at_unix: 1_700_000_100,
        })
        .unwrap();
        assert_eq!(db.get_progress("dev-audio-1").unwrap().unwrap().position_ms, 60_000);
        db.set_favorite("dev-audio-1", true, 1_700_000_100).unwrap();
        assert_eq!(db.list_favorites().unwrap().len(), 1);
        db.upsert_playlist(&Playlist {
            id: "pl1".into(),
            name: "最爱".into(),
            note: None,
            sort_order: 0,
            created_at_unix: 1,
            updated_at_unix: 1,
        })
        .unwrap();
        for (id, media) in [("i1", "dev-audio-1"), ("i2", "dev-video-1")] {
            db.append_playlist_item(&PlaylistItem {
                id: id.into(),
                playlist_id: "pl1".into(),
                media_id: media.into(),
                position: 0,
                added_at_unix: 1,
            })
            .unwrap();
        }
        db.reorder_playlist("pl1", &["i2".to_string(), "i1".to_string()]).unwrap();
        let items = db.list_playlist_items("pl1").unwrap();
        assert_eq!(items[0].id, "i2");
        db.add_history("dev-audio-1", 1_700_000_200).unwrap();
        assert_eq!(db.recent_history(10).unwrap().len(), 1);
    }

    #[test]
    fn mark_missing_respects_complete_and_granted_kinds() {
        let mut db = seeded();
        db.upsert_media_items(&[
            sample_media("dev-audio-1", MediaKind::Audio),
            sample_media("dev-video-1", MediaKind::Video),
        ])
        .unwrap();
        let alive: HashSet<String> = HashSet::new();
        // 不完整扫描：谁都不标（bug 2）。
        assert_eq!(
            db.mark_missing("lib-device", &alive, false, &[MediaKind::Audio, MediaKind::Video], 99)
                .unwrap(),
            0
        );
        // 只授权音频：视频不标（bug 3）。
        assert_eq!(
            db.mark_missing("lib-device", &alive, true, &[MediaKind::Audio], 99)
                .unwrap(),
            1
        );
        assert!(db.get_media("dev-audio-1").unwrap().unwrap().missing_at_unix.is_some());
        assert!(db.get_media("dev-video-1").unwrap().unwrap().missing_at_unix.is_none());
        // 重扫 upsert 清 missingAt（bug 4），且保留 added_at。
        let mut again = sample_media("dev-audio-1", MediaKind::Audio);
        again.added_at_unix = 1_800_000_000;
        db.upsert_media_items(&[again]).unwrap();
        let restored = db.get_media("dev-audio-1").unwrap().unwrap();
        assert!(restored.missing_at_unix.is_none());
        assert_eq!(restored.added_at_unix, 1_700_000_000);
    }

    #[test]
    fn legacy_id_migration_preserves_references() {
        let mut db = seeded();
        db.upsert_media_items(&[sample_media("dev-123", MediaKind::Audio)]).unwrap();
        db.upsert_progress(&ProgressEntry {
            media_id: "dev-123".into(),
            position_ms: 5000,
            duration_ms: 180_000,
            completed: false,
            updated_at_unix: 1,
        })
        .unwrap();
        db.set_favorite("dev-123", true, 1).unwrap();
        assert!(db.migrate_media_id("dev-123", "dev-audio-123").unwrap());
        assert!(db.get_media("dev-123").unwrap().is_none());
        assert_eq!(
            db.get_progress("dev-audio-123").unwrap().unwrap().position_ms,
            5000
        );
        assert_eq!(db.list_favorites().unwrap()[0].media_id, "dev-audio-123");
    }

    #[test]
    fn opens_existing_drift_style_database_file() {
        // 模拟 drift 已建好的存量库：同表名/列名/整数时间，user_version=1。
        let dir = std::env::temp_dir().join(format!("haze-db-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("haze.sqlite");
        let _ = std::fs::remove_file(&path);
        {
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch(SCHEMA_SQL).unwrap();
            conn.execute_batch("PRAGMA user_version = 1;").unwrap();
            conn.execute(
                "INSERT INTO sources VALUES ('src-device', 5, '本机媒体', NULL, NULL, NULL, '{}', 1700000000)",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO libraries VALUES ('lib-device', 'src-device', '/', '本机媒体', 1, NULL, 1)",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO media_items (id, library_id, path, title, kind, ext, size, mtime_ms,
                   fingerprint, added_at)
                 VALUES ('dev-audio-7', 'lib-device', '/a.mp3', 'a', 1, 'mp3', 10, 42, '10-42', 1700000000)",
                [],
            )
            .unwrap();
        }
        let db = Database::open(&path).unwrap();
        assert_eq!(db.schema_version().unwrap(), 1);
        let media = db.get_media("dev-audio-7").unwrap().unwrap();
        assert_eq!(media.kind, MediaKind::Audio);
        assert_eq!(media.added_at_unix, 1_700_000_000);
        assert_eq!(db.get_source("src-device").unwrap().unwrap().kind, SourceKind::Device);
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }
    #[test]
    fn repo_ops_progress_favorite_playlist_history() {
        let mut db = seeded();
        db.upsert_media_items(&[
            sample_media("dev-audio-1", MediaKind::Audio),
            sample_media("dev-video-1", MediaKind::Video),
        ])
        .unwrap();
        // 收藏原子切换。
        assert!(db.toggle_favorite("dev-audio-1", 100).unwrap());
        assert!(db.is_favorite("dev-audio-1").unwrap());
        assert!(!db.toggle_favorite("dev-audio-1", 101).unwrap());
        assert!(!db.is_favorite("dev-audio-1").unwrap());
        // 播放列表 repo 操作：建/追加/重排校验/删除条目压紧/改名/删列表。
        db.create_playlist("pl1", "最爱", 100).unwrap();
        db.add_playlist_items(
            "pl1",
            &[
                ("i1".into(), "dev-audio-1".into()),
                ("i2".into(), "dev-video-1".into()),
            ],
            101,
        )
        .unwrap();
        assert!(!db
            .reorder_playlist_items("pl1", &["i1".into()], 102)
            .unwrap());
        assert!(db
            .reorder_playlist_items("pl1", &["i2".into(), "i1".into()], 102)
            .unwrap());
        db.remove_playlist_item("i2", "pl1", 103).unwrap();
        let items = db.list_playlist_items("pl1").unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].position, 0);
        db.rename_playlist("pl1", "新名字", 104).unwrap();
        assert_eq!(db.list_playlists().unwrap()[0].name, "新名字");
        db.delete_playlist("pl1").unwrap();
        assert!(db.list_playlists().unwrap().is_empty());
        // 历史上限裁剪（bug 20）。
        for t in 0..5 {
            db.add_history_pruned("dev-audio-1", 1000 + t, 3).unwrap();
        }
        let history = db.recent_history(10).unwrap();
        assert_eq!(history.len(), 3);
        assert_eq!(history[0].played_at_unix, 1004);
        // 进度清除。
        db.upsert_progress(&ProgressEntry {
            media_id: "dev-audio-1".into(),
            position_ms: 1,
            duration_ms: 2,
            completed: false,
            updated_at_unix: 1,
        })
        .unwrap();
        db.clear_progress("dev-audio-1").unwrap();
        assert!(db.get_progress("dev-audio-1").unwrap().is_none());
    }

    #[test]
    fn add_local_folder_dedupes_same_tree() {
        let mut db = Database::open_in_memory().unwrap();
        let (lib1, _, _, created1) = db
            .add_local_folder("src-1", "lib-1", "音乐", "tree://a", "{\"rootDocumentId\":\"r1\"}", 100)
            .unwrap();
        assert!(created1);
        // 重复导入同一棵树（bug 13）：复用已有库，只刷新 options。
        let (lib2, _, _, created2) = db
            .add_local_folder("src-2", "lib-2", "音乐", "tree://a", "{\"rootDocumentId\":\"r2\"}", 200)
            .unwrap();
        assert!(!created2);
        assert_eq!(lib1.id, lib2.id);
        assert_eq!(lib1.source_id, lib2.source_id);
        assert_eq!(
            db.source_options(&lib1.source_id).unwrap().unwrap(),
            "{\"rootDocumentId\":\"r2\"}"
        );
        // 不同树正常新建。
        let (_, _, _, created3) = db
            .add_local_folder("src-3", "lib-3", "视频", "tree://b", "{}", 300)
            .unwrap();
        assert!(created3);
    }

    #[test]
    fn upsert_migrates_legacy_lowercase_id() {
        // bug 16 存量：旧 id 全小写路径，新扫描 id 保留大小写。
        let mut db = seeded();
        let mut old = sample_media("lib-device::music/song.mp3", MediaKind::Audio);
        old.path = "Music/Song.mp3".into();
        db.upsert_media_items(&[old]).unwrap();
        db.upsert_progress(&ProgressEntry {
            media_id: "lib-device::music/song.mp3".into(),
            position_ms: 5000,
            duration_ms: 180_000,
            completed: false,
            updated_at_unix: 1,
        })
        .unwrap();
        let mut new = sample_media("lib-device::Music/Song.mp3", MediaKind::Audio);
        new.path = "Music/Song.mp3".into();
        new.added_at_unix = 1_800_000_000;
        db.upsert_media_items(&[new]).unwrap();
        assert!(db.get_media("lib-device::music/song.mp3").unwrap().is_none());
        let migrated = db.get_media("lib-device::Music/Song.mp3").unwrap().unwrap();
        // added_at 保留原值（bug 12），进度引用跟随迁移。
        assert_eq!(migrated.added_at_unix, 1_700_000_000);
        assert_eq!(
            db.get_progress("lib-device::Music/Song.mp3").unwrap().unwrap().position_ms,
            5000
        );
        // 大小写不同的同名文件是两条（bug 16 本体）。
        let mut lower = sample_media("lib-device::Music/song.mp3", MediaKind::Audio);
        lower.path = "Music/song.mp3".into();
        db.upsert_media_items(&[lower]).unwrap();
        assert_eq!(db.media_count(None).unwrap(), 2);
    }

    #[test]
    fn discover_sync_full_round() {
        let mut db = Database::open_in_memory().unwrap();
        let audio = sample_media("dev-audio-1", MediaKind::Audio);
        let video = sample_media("dev-video-1", MediaKind::Video);
        let alive = db
            .discover_sync(
                &[
                    DiscoverSyncItem { item: audio.clone(), legacy_id: Some("dev-1".into()) },
                    DiscoverSyncItem { item: video.clone(), legacy_id: Some("dev-1".into()) },
                ],
                &[MediaKind::Audio, MediaKind::Video],
                100,
            )
            .unwrap();
        assert_eq!(alive, 2);
        // 只授权音频再同步且音频消失：视频不标 missing（bug 3）。
        let alive = db.discover_sync(&[], &[MediaKind::Audio], 200).unwrap();
        assert_eq!(alive, 1);
        assert!(db.get_media("dev-audio-1").unwrap().unwrap().missing_at_unix.is_some());
        assert!(db.get_media("dev-video-1").unwrap().unwrap().missing_at_unix.is_none());
        // 音频回来：missing 清除（bug 4），added_at 不刷新（bug 12）。
        let mut back = audio.clone();
        back.added_at_unix = 999;
        db.discover_sync(
            &[DiscoverSyncItem { item: back, legacy_id: Some("dev-1".into()) }],
            &[MediaKind::Audio],
            300,
        )
        .unwrap();
        let restored = db.get_media("dev-audio-1").unwrap().unwrap();
        assert!(restored.missing_at_unix.is_none());
        assert_eq!(restored.added_at_unix, 1_700_000_000);
    }

    #[test]
    fn rename_saf_migrates_id_and_rejects_conflict() {
        let mut db = seeded();
        let mut item = sample_media("lib-device::a.mp3", MediaKind::Audio);
        item.path = "a.mp3".into();
        db.upsert_media_items(&[item]).unwrap();
        db.set_favorite("lib-device::a.mp3", true, 1).unwrap();
        assert!(db
            .rename_media_saf(
                "lib-device::a.mp3",
                "lib-device::b.mp3",
                "b.mp3",
                Some("doc-b"),
                "b",
            )
            .unwrap());
        let renamed = db.get_media("lib-device::b.mp3").unwrap().unwrap();
        assert_eq!(renamed.path, "b.mp3");
        assert_eq!(renamed.doc_id.as_deref(), Some("doc-b"));
        assert!(db.is_favorite("lib-device::b.mp3").unwrap());
        // 目标 id 已占用：拒绝且不写。
        let mut other = sample_media("lib-device::c.mp3", MediaKind::Audio);
        other.path = "c.mp3".into();
        db.upsert_media_items(&[other]).unwrap();
        assert!(!db
            .rename_media_saf("lib-device::b.mp3", "lib-device::c.mp3", "c.mp3", None, "c")
            .unwrap());
        assert!(db.get_media("lib-device::b.mp3").unwrap().is_some());
    }

    /// 存量 drift 库样本：DDL 为 drift 2.36 实际生成的原文
    /// （2026-12-15 本机用 HazeDatabase(NativeDatabase(file)) 建库后
    /// 从 sqlite_master 导出），user_version=1，DateTime 存 Unix 秒。
    /// Rust 打开后跑 repo 操作，再以原始连接核对落盘结果，
    /// 证明同一文件可被两套实现先后读写。
    #[test]
    fn opens_real_drift_ddl_database_and_writes_back() {
        const DRIFT_DDL: &str = r#"
CREATE TABLE "sources" ("id" TEXT NOT NULL, "kind" INTEGER NOT NULL, "name" TEXT NOT NULL, "endpoint" TEXT NULL, "username" TEXT NULL, "secret_ref" TEXT NULL, "options_json" TEXT NOT NULL DEFAULT '{}', "created_at" INTEGER NOT NULL, PRIMARY KEY ("id"));
CREATE TABLE "libraries" ("id" TEXT NOT NULL, "source_id" TEXT NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "root_path" TEXT NOT NULL, "display_name" TEXT NOT NULL, "visible" INTEGER NOT NULL DEFAULT 1 CHECK ("visible" IN (0, 1)), "last_scan_at" INTEGER NULL, "item_count" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("id"), UNIQUE ("source_id", "root_path"));
CREATE TABLE "media_items" ("id" TEXT NOT NULL, "library_id" TEXT NOT NULL REFERENCES libraries (id) ON DELETE CASCADE, "path" TEXT NOT NULL, "doc_id" TEXT NULL, "title" TEXT NOT NULL, "kind" INTEGER NOT NULL, "ext" TEXT NOT NULL, "size" INTEGER NOT NULL, "mtime_ms" INTEGER NOT NULL, "duration_ms" INTEGER NOT NULL DEFAULT 0, "width" INTEGER NOT NULL DEFAULT 0, "height" INTEGER NOT NULL DEFAULT 0, "video_codec" TEXT NULL, "audio_codec" TEXT NULL, "album" TEXT NULL, "artist" TEXT NULL, "track_no" INTEGER NULL, "disc_no" INTEGER NULL, "year" INTEGER NULL, "genre" TEXT NULL, "poster_path" TEXT NULL, "fingerprint" TEXT NOT NULL, "added_at" INTEGER NOT NULL, "missing_at" INTEGER NULL, PRIMARY KEY ("id"), UNIQUE ("library_id", "path"));
CREATE TABLE "progress_entries" ("media_id" TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE, "position_ms" INTEGER NOT NULL, "duration_ms" INTEGER NOT NULL, "completed" INTEGER NOT NULL DEFAULT 0 CHECK ("completed" IN (0, 1)), "updated_at" INTEGER NOT NULL, PRIMARY KEY ("media_id"));
CREATE TABLE "playlists" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, "note" TEXT NULL, "sort_order" INTEGER NOT NULL DEFAULT 0, "created_at" INTEGER NOT NULL, "updated_at" INTEGER NOT NULL, PRIMARY KEY ("id"));
CREATE TABLE "playlist_items" ("id" TEXT NOT NULL, "playlist_id" TEXT NOT NULL REFERENCES playlists (id) ON DELETE CASCADE, "media_id" TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE, "position" INTEGER NOT NULL, "added_at" INTEGER NOT NULL, PRIMARY KEY ("id"));
CREATE TABLE "favorites" ("media_id" TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE, "added_at" INTEGER NOT NULL, PRIMARY KEY ("media_id"));
CREATE TABLE "history_entries" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "media_id" TEXT NOT NULL REFERENCES media_items (id) ON DELETE CASCADE, "played_at" INTEGER NOT NULL);
CREATE INDEX idx_media_library_kind ON media_items(library_id, kind);
CREATE INDEX idx_media_title ON media_items(title);
CREATE INDEX idx_media_missing ON media_items(missing_at);
CREATE INDEX idx_progress_updated ON progress_entries(updated_at DESC);
CREATE INDEX idx_history_played ON history_entries(played_at DESC);
CREATE INDEX idx_playlist_items_pos ON playlist_items(playlist_id, position);
PRAGMA user_version = 1;
INSERT INTO sources VALUES ('src-device', 5, '本机媒体', NULL, NULL, NULL, '{}', 1700000000);
INSERT INTO libraries VALUES ('lib-device', 'src-device', '/', '本机媒体', 1, NULL, 1);
INSERT INTO media_items (id, library_id, path, doc_id, title, kind, ext, size, mtime_ms, duration_ms, fingerprint, added_at, missing_at)
  VALUES ('dev-audio-7', 'lib-device', '/a.mp3', 'content://media/7', 'a', 1, 'mp3', 10, 1700000000000, 180000, 'media-store:audio:7', 1700000000, NULL);
INSERT INTO progress_entries VALUES ('dev-audio-7', 60000, 180000, 0, 1700000100);
INSERT INTO favorites VALUES ('dev-audio-7', 1700000100);
INSERT INTO playlists VALUES ('pl1', '最爱', NULL, 0, 1700000000, 1700000000);
INSERT INTO playlist_items VALUES ('i1', 'pl1', 'dev-audio-7', 0, 1700000000);
INSERT INTO history_entries (media_id, played_at) VALUES ('dev-audio-7', 1700000100);
"#;
        let dir = std::env::temp_dir().join(format!("haze-db-drift-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("haze.sqlite");
        let _ = std::fs::remove_file(&path);
        {
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch(DRIFT_DDL).unwrap();
        }
        let mut db = Database::open(&path).unwrap();
        db.ensure_supported_schema().unwrap();
        assert_eq!(db.schema_version().unwrap(), 1);
        let media = db.get_media("dev-audio-7").unwrap().unwrap();
        assert_eq!(media.mtime_ms, 1_700_000_000_000);
        assert_eq!(db.get_progress("dev-audio-7").unwrap().unwrap().position_ms, 60_000);
        assert!(db.is_favorite("dev-audio-7").unwrap());
        // repo 写操作落到同一文件。
        db.upsert_progress(&ProgressEntry {
            media_id: "dev-audio-7".into(),
            position_ms: 90_000,
            duration_ms: 180_000,
            completed: false,
            updated_at_unix: 1_700_000_200,
        })
        .unwrap();
        assert!(!db.toggle_favorite("dev-audio-7", 1_700_000_200).unwrap());
        db.add_history_pruned("dev-audio-7", 1_700_000_200, HISTORY_LIMIT).unwrap();
        drop(db);
        // 原始连接（模拟 drift 再打开）核对：结构未被改动、数据在。
        let conn = Connection::open(&path).unwrap();
        let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0)).unwrap();
        assert_eq!(version, 1);
        let pos: i64 = conn
            .query_row(
                "SELECT position_ms FROM progress_entries WHERE media_id = 'dev-audio-7'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(pos, 90_000);
        let favs: i64 = conn
            .query_row("SELECT COUNT(*) FROM favorites", [], |r| r.get(0))
            .unwrap();
        assert_eq!(favs, 0);
        let history: i64 = conn
            .query_row("SELECT COUNT(*) FROM history_entries", [], |r| r.get(0))
            .unwrap();
        assert_eq!(history, 2);
        drop(conn);
        let _ = std::fs::remove_dir_all(&dir);
    }

}
