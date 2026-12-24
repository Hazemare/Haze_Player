use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use flutter_rust_bridge::frb;

use crate::frb_generated::StreamSink;
use haze_gateway::{ByteSource, FsSource, Gateway};

use crate::platform::Pending;

// ---------------------------------------------------------------- 网关

static GATEWAY: OnceLock<Gateway> = OnceLock::new();

fn gateway() -> Result<&'static Gateway, String> {
    if let Some(g) = GATEWAY.get() {
        return Ok(g);
    }
    let created = Gateway::new().map_err(|e| e.to_string())?;
    // 并发初始化时以先到者为准，后到者丢弃自己创建的实例。
    let _ = GATEWAY.set(created);
    Ok(GATEWAY.get().expect("gateway just set"))
}

pub struct GatewayRegistration {
    pub id: String,
    pub url: String,
}

/// Rust 核心版本串，桥接冒烟用。
pub fn rust_core_version() -> String {
    format!("haze-rust-core {}", env!("CARGO_PKG_VERSION"))
}

/// 启动 Rust 网关（幂等），返回端口。只绑 127.0.0.1。
pub fn gateway_start() -> Result<u16, String> {
    gateway()?.ensure_started().map_err(|e| e.to_string())
}

pub fn gateway_stop() {
    if let Some(g) = GATEWAY.get() {
        g.stop();
    }
}

/// 登记一个普通文件（桌面/主机路径）。
pub fn gateway_register_file(path: String, mime: String) -> Result<GatewayRegistration, String> {
    let source = FsSource::new(PathBuf::from(path), mime).map_err(|e| e.to_string())?;
    let (id, url) = gateway()?
        .register(Arc::new(source))
        .map_err(|e| e.to_string())?;
    Ok(GatewayRegistration { id, url })
}

pub fn gateway_unregister(id: String) -> bool {
    GATEWAY.get().map(|g| g.unregister(&id)).unwrap_or(false)
}

pub fn gateway_source_count() -> u64 {
    GATEWAY.get().map(|g| g.source_count() as u64).unwrap_or(0)
}

/// Rust 网关读一段字节的平台请求：Dart 收到后转发 Kotlin 通道
/// （SAF 走 readRange，content URI 走 readRangeUri），再用
/// [gateway_provide_bytes] 把字节交回。source_kind: 0=SAF 1=content URI。
#[derive(Clone)]
pub struct GatewayByteRequest {
    pub request_id: i64,
    pub source_kind: i64,
    pub tree_uri: String,
    pub document_id: String,
    pub content_uri: String,
    pub offset: i64,
    pub length: i64,
}

type ByteResult = Result<Vec<u8>, String>;

fn byte_pending() -> &'static Pending<ByteResult> {
    static PENDING: OnceLock<Pending<ByteResult>> = OnceLock::new();
    PENDING.get_or_init(Pending::new)
}

fn byte_sink() -> &'static Mutex<Option<StreamSink<GatewayByteRequest>>> {
    static SINK: OnceLock<Mutex<Option<StreamSink<GatewayByteRequest>>>> = OnceLock::new();
    SINK.get_or_init(|| Mutex::new(None))
}

/// 订阅网关字节请求（Dart 侧在首次启用 Rust 网关时调用一次；
/// 重复订阅替换旧 sink，适配热重启）。未订阅时登记 SAF/content
/// 源会直接报错，Dart 侧据此回退 Dart 网关。
pub fn gateway_byte_requests(sink: StreamSink<GatewayByteRequest>) {
    *byte_sink().lock().unwrap() = Some(sink);
}

/// Dart 供数回交。error 非空表示平台读取失败（权限收回等）。
#[frb(sync)]
pub fn gateway_provide_bytes(request_id: i64, bytes: Vec<u8>, error: String) -> bool {
    let result = if error.is_empty() {
        Ok(bytes)
    } else {
        Err(error)
    };
    byte_pending().complete(request_id, result)
}

/// 经平台回调供数的 ByteSource：SAF 文档或 content URI。
/// 读请求阻塞在网关连接线程上等 Dart/Kotlin 供数（30 秒超时），
/// 与现版 Dart 网关每 256KB 一次 MethodChannel 往返同模型。
struct CallbackSource {
    source_kind: i64,
    tree_uri: String,
    document_id: String,
    content_uri: String,
    size: u64,
    mime: String,
}

impl ByteSource for CallbackSource {
    fn size(&self) -> u64 {
        self.size
    }
    fn mime(&self) -> &str {
        &self.mime
    }
    fn read_range(&self, offset: u64, len: usize) -> std::io::Result<Vec<u8>> {
        let sink = byte_sink()
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| std::io::Error::other("gateway byte provider not subscribed"))?;
        let (request_id, rx) = byte_pending().begin();
        sink.add(GatewayByteRequest {
            request_id,
            source_kind: self.source_kind,
            tree_uri: self.tree_uri.clone(),
            document_id: self.document_id.clone(),
            content_uri: self.content_uri.clone(),
            offset: offset as i64,
            length: len as i64,
        })
        .map_err(|e| std::io::Error::other(format!("byte request send failed: {e:?}")))?;
        byte_pending()
            .wait(request_id, rx, Duration::from_secs(30))
            .map_err(std::io::Error::other)?
            .map_err(std::io::Error::other)
    }
}

fn register_callback_source(source: CallbackSource) -> Result<GatewayRegistration, String> {
    if byte_sink().lock().unwrap().is_none() {
        return Err("gateway byte provider not subscribed".to_string());
    }
    let (id, url) = gateway()?
        .register(Arc::new(source))
        .map_err(|e| e.to_string())?;
    Ok(GatewayRegistration { id, url })
}

/// 登记 SAF 文档（目录树 + documentId），字节经平台回调供数。
pub fn gateway_register_saf(
    tree_uri: String,
    document_id: String,
    size: i64,
    mime: String,
) -> Result<GatewayRegistration, String> {
    register_callback_source(CallbackSource {
        source_kind: 0,
        tree_uri,
        document_id,
        content_uri: String::new(),
        size: size.max(0) as u64,
        mime,
    })
}

/// 登记 content:// 媒体（MediaStore「发现」条目）。
pub fn gateway_register_content_uri(
    content_uri: String,
    size: i64,
    mime: String,
) -> Result<GatewayRegistration, String> {
    register_callback_source(CallbackSource {
        source_kind: 1,
        tree_uri: String::new(),
        document_id: String::new(),
        content_uri,
        size: size.max(0) as u64,
        mime,
    })
}

// ---------------------------------------------------------------- 扫描

#[derive(Clone)]
pub struct ScannedMedia {
    pub id: String,
    pub path: String,
    pub doc_id: Option<String>,
    pub title: String,
    /// 0=video, 1=audio（与 MediaKind 数值一致）。
    pub kind: i64,
    pub ext: String,
    pub size: i64,
    pub mtime_ms: i64,
    pub duration_ms: i64,
    pub album: Option<String>,
    pub artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<i64>,
    pub track_no: Option<i64>,
    pub fingerprint: String,
}

#[derive(Clone)]
pub struct ScanReport {
    pub items: Vec<ScannedMedia>,
    pub complete: bool,
    pub directories_seen: u64,
    pub files_seen: u64,
    pub media_found: u64,
    pub directory_errors: u64,
}

fn to_report(outcome: haze_scanner::ScanOutcome) -> ScanReport {
    ScanReport {
        items: outcome
            .items
            .into_iter()
            .map(|item| ScannedMedia {
                id: item.id,
                path: item.path,
                doc_id: item.doc_id,
                title: item.title,
                kind: item.kind as i64,
                ext: item.ext,
                size: item.size,
                mtime_ms: item.mtime_ms,
                duration_ms: item.duration_ms,
                album: item.album,
                artist: item.artist,
                genre: item.genre,
                year: item.year,
                track_no: item.track_no,
                fingerprint: item.fingerprint,
            })
            .collect(),
        complete: outcome.complete,
        directories_seen: outcome.directories_seen,
        files_seen: outcome.files_seen,
        media_found: outcome.media_found,
        directory_errors: outcome.directory_errors,
    }
}

/// 扫描主机/桌面目录（Rust scanner）。Android SAF 目录走
/// [scan_saf_library]（平台列举回调供数）。
pub fn scan_directory(
    root_path: String,
    library_id: String,
    audio_granted: bool,
    video_granted: bool,
    with_tags: bool,
) -> ScanReport {
    let outcome = haze_scanner::scan_directory(
        std::path::Path::new(&root_path),
        &library_id,
        &granted_kinds(audio_granted, video_granted),
        with_tags,
    );
    to_report(outcome)
}

fn granted_kinds(audio: bool, video: bool) -> Vec<haze_scanner::MediaKind> {
    let mut kinds = Vec::new();
    if audio {
        kinds.push(haze_scanner::MediaKind::Audio);
    }
    if video {
        kinds.push(haze_scanner::MediaKind::Video);
    }
    kinds
}

/// SAF 列举回交的一条子项（Dart 转发 StorageChannel.listChildren）。
#[derive(Clone)]
pub struct SafListedEntry {
    pub document_id: String,
    pub name: String,
    pub is_dir: bool,
    pub size: i64,
    pub mtime_ms: i64,
}

/// SAF 扫描事件流（判别字段结构体，避免引入 freezed 依赖）：
/// kind 0=列举请求 1=读头请求 2=进度 3=完成（report 非空）。
/// 列举/读头请求等 Dart 供数，进度供 UI；Finished 的
/// complete=false 表示取消/局部失败，已扫条目照常在 items 里，
/// 但不得据此判定 missing。
#[derive(Clone)]
pub struct ScanEvent {
    pub kind: i64,
    pub request_id: i64,
    pub tree_uri: String,
    pub document_id: String,
    pub max_bytes: i64,
    pub directories_seen: i64,
    pub files_seen: i64,
    pub media_found: i64,
    pub current_path: String,
    pub report: Option<ScanReport>,
}

fn scan_event(kind: i64) -> ScanEvent {
    ScanEvent {
        kind,
        request_id: 0,
        tree_uri: String::new(),
        document_id: String::new(),
        max_bytes: 0,
        directories_seen: 0,
        files_seen: 0,
        media_found: 0,
        current_path: String::new(),
        report: None,
    }
}

type ListResult = Result<Vec<SafListedEntry>, String>;
type HeadResult = Result<Vec<u8>, String>;

fn list_pending() -> &'static Pending<ListResult> {
    static PENDING: OnceLock<Pending<ListResult>> = OnceLock::new();
    PENDING.get_or_init(Pending::new)
}

fn head_pending() -> &'static Pending<HeadResult> {
    static PENDING: OnceLock<Pending<HeadResult>> = OnceLock::new();
    PENDING.get_or_init(Pending::new)
}

fn scan_cancels() -> &'static Mutex<HashMap<String, Arc<AtomicBool>>> {
    static CANCELS: OnceLock<Mutex<HashMap<String, Arc<AtomicBool>>>> = OnceLock::new();
    CANCELS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Dart 回交目录列举结果。error 非空表示该目录读失败
/// （扫描不完整，不判定 missing，与 Dart FolderScanner 同语义）。
#[frb(sync)]
pub fn scan_provide_list(request_id: i64, entries: Vec<SafListedEntry>, error: String) -> bool {
    let result = if error.is_empty() {
        Ok(entries)
    } else {
        Err(error)
    };
    list_pending().complete(request_id, result)
}

/// Dart 回交文件头字节（标签解析用）。
#[frb(sync)]
pub fn scan_provide_head(request_id: i64, bytes: Vec<u8>, error: String) -> bool {
    let result = if error.is_empty() {
        Ok(bytes)
    } else {
        Err(error)
    };
    head_pending().complete(request_id, result)
}

/// 请求取消一次 SAF 扫描（token 与 scan_saf_library 入参一致）。
#[frb(sync)]
pub fn scan_cancel(cancel_token: String) -> bool {
    match scan_cancels().lock().unwrap().get(&cancel_token) {
        Some(flag) => {
            flag.store(true, Ordering::Relaxed);
            true
        }
        None => false,
    }
}

/// SAF DirectoryLister：相对目录路径 → documentId 映射在列举时
/// 逐层登记（根目录由入参给出），列举本身经 Dart/Kotlin 回调。
struct SafLister {
    sink: StreamSink<ScanEvent>,
    tree_uri: String,
    dir_doc_ids: Mutex<HashMap<String, String>>,
}

impl haze_scanner::DirectoryLister for SafLister {
    fn list(
        &self,
        relative_dir: &str,
    ) -> std::io::Result<Vec<haze_scanner::ListedEntry>> {
        let document_id = self
            .dir_doc_ids
            .lock()
            .unwrap()
            .get(relative_dir)
            .cloned()
            .ok_or_else(|| {
                std::io::Error::new(
                    std::io::ErrorKind::NotFound,
                    format!("unknown directory: {relative_dir}"),
                )
            })?;
        let (request_id, rx) = list_pending().begin();
        self.sink
            .add(ScanEvent {
                request_id,
                tree_uri: self.tree_uri.clone(),
                document_id,
                ..scan_event(0)
            })
            .map_err(|e| std::io::Error::other(format!("list request send failed: {e:?}")))?;
        let entries = list_pending()
            .wait(request_id, rx, Duration::from_secs(60))
            .map_err(std::io::Error::other)?
            .map_err(std::io::Error::other)?;
        // 登记子目录句柄，供下一层列举按相对路径查找。
        {
            let mut map = self.dir_doc_ids.lock().unwrap();
            for entry in &entries {
                if entry.is_dir {
                    let relative = if relative_dir.is_empty() {
                        entry.name.clone()
                    } else {
                        format!("{relative_dir}/{}", entry.name)
                    };
                    map.insert(relative, entry.document_id.clone());
                }
            }
        }
        Ok(entries
            .into_iter()
            .map(|e| haze_scanner::ListedEntry {
                name: e.name,
                doc_id: Some(e.document_id),
                is_dir: e.is_dir,
                size: e.size,
                mtime_ms: e.mtime_ms,
            })
            .collect())
    }
}

/// SAF 标签读取：文件头字节经 Dart/Kotlin 回调供数，lofty 解析。
/// 读头长度与 Dart AudioTagReader 同策略：先探 16 字节看 ID3v2
/// 声明长度，再按 tagSize+256KB（上限 8MB）取头，无 ID3 取 256KB。
struct SafTagReader {
    sink: StreamSink<ScanEvent>,
    tree_uri: String,
}

impl SafTagReader {
    fn read_head(&self, document_id: &str, max_bytes: i64) -> Option<Vec<u8>> {
        let (request_id, rx) = head_pending().begin();
        self.sink
            .add(ScanEvent {
                request_id,
                tree_uri: self.tree_uri.clone(),
                document_id: document_id.to_string(),
                max_bytes,
                ..scan_event(1)
            })
            .ok()?;
        head_pending()
            .wait(request_id, rx, Duration::from_secs(30))
            .ok()?
            .ok()
    }
}

impl haze_scanner::TagReader for SafTagReader {
    fn read_tags(
        &self,
        _relative_path: &str,
        doc_id: Option<&str>,
    ) -> Option<haze_scanner::AudioTags> {
        let document_id = doc_id?;
        const PROBE: i64 = 262_144;
        const MAX_HEAD: i64 = 8 * 1024 * 1024;
        let probe = self.read_head(document_id, 16)?;
        let want = if probe.len() >= 10 && &probe[0..3] == b"ID3" {
            let tag_size = ((probe[6] as i64 & 0x7f) << 21)
                | ((probe[7] as i64 & 0x7f) << 14)
                | ((probe[8] as i64 & 0x7f) << 7)
                | (probe[9] as i64 & 0x7f);
            (tag_size + PROBE).min(MAX_HEAD)
        } else {
            PROBE
        };
        let bytes = self.read_head(document_id, want)?;
        haze_scanner::read_tags_from_bytes(bytes)
    }
}

/// 扫描 SAF 目录树（Rust scanner + 平台列举/读头回调 + lofty 标签）。
/// 事件经 sink 流回 Dart，最终报告在 Finished 事件里。
/// cancel_token 供 [scan_cancel] 取消；取消后 complete=false。
#[allow(clippy::too_many_arguments)]
pub fn scan_saf_library(
    sink: StreamSink<ScanEvent>,
    cancel_token: String,
    library_id: String,
    tree_uri: String,
    root_document_id: String,
    audio_granted: bool,
    video_granted: bool,
    with_tags: bool,
) {
    let cancelled = Arc::new(AtomicBool::new(false));
    scan_cancels()
        .lock()
        .unwrap()
        .insert(cancel_token.clone(), Arc::clone(&cancelled));

    let mut dir_doc_ids = HashMap::new();
    dir_doc_ids.insert(String::new(), root_document_id);
    let lister = SafLister {
        sink: sink.clone(),
        tree_uri: tree_uri.clone(),
        dir_doc_ids: Mutex::new(dir_doc_ids),
    };
    let tag_reader = SafTagReader {
        sink: sink.clone(),
        tree_uri,
    };
    let kinds = granted_kinds(audio_granted, video_granted);
    let progress_sink = sink.clone();
    let progress = move |snap: &haze_scanner::ScanProgressSnapshot| {
        let _ = progress_sink.add(ScanEvent {
            directories_seen: snap.directories_seen as i64,
            files_seen: snap.files_seen as i64,
            media_found: snap.media_found as i64,
            current_path: snap.current_path.clone(),
            ..scan_event(2)
        });
    };
    let mut options = haze_scanner::ScanOptions::new(&library_id, &kinds);
    if with_tags {
        options.tag_reader = Some(&tag_reader);
    }
    options.progress = Some(&progress);
    let outcome = haze_scanner::scan_library(&lister, &options, &cancelled);

    scan_cancels().lock().unwrap().remove(&cancel_token);
    let _ = sink.add(ScanEvent {
        report: Some(to_report(outcome)),
        ..scan_event(3)
    });
}

// ---------------------------------------------------------------- 数据库探针

pub struct DbProbe {
    pub schema_version: i64,
    pub tables: Vec<String>,
    pub media_count: i64,
    pub playlist_count: u64,
    pub favorite_count: u64,
}

/// 以 Rust haze-db 打开现有数据库文件做只读探针（渐进迁移第 3 步）。
/// 与 drift 同 schema/同文件；Dart 侧默认仍走 drift，本接口并行存在，
/// 真机存量库验收通过后再切默认。
pub fn db_probe(path: String) -> Result<DbProbe, String> {
    let db = haze_db::Database::open(std::path::Path::new(&path))
        .map_err(|e| e.to_string())?;
    Ok(DbProbe {
        schema_version: db.schema_version().map_err(|e| e.to_string())?,
        tables: db.table_names().map_err(|e| e.to_string())?,
        media_count: db.media_count(None).map_err(|e| e.to_string())?,
        playlist_count: db.list_playlists().map_err(|e| e.to_string())?.len() as u64,
        favorite_count: db.list_favorites().map_err(|e| e.to_string())?.len() as u64,
    })
}


// ---------------------------------------------------------------- 数据库 repo（阶段4）
//
// repo 层逐个切换的桥接面：每个函数对应一个 Dart repo 操作，
// 打开同一 SQLite 文件（drift 的 haze.sqlite）、全局写锁串行化
// （单一写入方），haze-db 内单事务/单语句原子。Dart 侧开关
// 默认关；开启后任一函数报错，Dart 回退 drift 路径重做该操作。
// drift 在开关开时只读（watch 流），写后由 Dart notifyUpdates 刷新。

fn db_write_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn open_db(path: &str) -> Result<haze_db::Database, String> {
    let db = haze_db::Database::open(std::path::Path::new(path)).map_err(|e| e.to_string())?;
    db.ensure_supported_schema()
        .map_err(|_| "unsupported schema version".to_string())?;
    Ok(db)
}

/// 媒体条目 DTO，字段与 media_items 列一一对应（kind: 0=video 1=audio，
/// 时间为 Unix 秒，与 drift 存储格式一致）。
pub struct DbMediaItem {
    pub id: String,
    pub library_id: String,
    pub path: String,
    pub doc_id: Option<String>,
    pub title: String,
    pub kind: i64,
    pub ext: String,
    pub size: i64,
    pub mtime_ms: i64,
    pub duration_ms: i64,
    pub width: i64,
    pub height: i64,
    pub video_codec: Option<String>,
    pub audio_codec: Option<String>,
    pub album: Option<String>,
    pub artist: Option<String>,
    pub track_no: Option<i64>,
    pub disc_no: Option<i64>,
    pub year: Option<i64>,
    pub genre: Option<String>,
    pub poster_path: Option<String>,
    pub fingerprint: String,
    pub added_at_unix: i64,
    pub missing_at_unix: Option<i64>,
}

fn to_media_item(dto: DbMediaItem) -> haze_core::MediaItem {
    haze_core::MediaItem {
        id: dto.id,
        library_id: dto.library_id,
        path: dto.path,
        doc_id: dto.doc_id,
        title: dto.title,
        kind: if dto.kind == 1 {
            haze_core::MediaKind::Audio
        } else {
            haze_core::MediaKind::Video
        },
        ext: dto.ext,
        size: dto.size,
        mtime_ms: dto.mtime_ms,
        duration_ms: dto.duration_ms,
        width: dto.width,
        height: dto.height,
        video_codec: dto.video_codec,
        audio_codec: dto.audio_codec,
        album: dto.album,
        artist: dto.artist,
        track_no: dto.track_no,
        disc_no: dto.disc_no,
        year: dto.year,
        genre: dto.genre,
        poster_path: dto.poster_path,
        fingerprint: dto.fingerprint,
        added_at_unix: dto.added_at_unix,
        missing_at_unix: dto.missing_at_unix,
    }
}

pub struct DbProgress {
    pub media_id: String,
    pub position_ms: i64,
    pub duration_ms: i64,
    pub completed: bool,
    pub updated_at_unix: i64,
}

pub fn db_progress_save(
    path: String,
    media_id: String,
    position_ms: i64,
    duration_ms: i64,
    completed: bool,
    updated_at_unix: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.upsert_progress(&haze_core::ProgressEntry {
        media_id,
        position_ms,
        duration_ms,
        completed,
        updated_at_unix,
    })
    .map_err(|e| e.to_string())
}

pub fn db_progress_get(path: String, media_id: String) -> Result<Option<DbProgress>, String> {
    let _guard = db_write_lock().lock().unwrap();
    let db = open_db(&path)?;
    Ok(db
        .get_progress(&media_id)
        .map_err(|e| e.to_string())?
        .map(|p| DbProgress {
            media_id: p.media_id,
            position_ms: p.position_ms,
            duration_ms: p.duration_ms,
            completed: p.completed,
            updated_at_unix: p.updated_at_unix,
        }))
}

pub fn db_progress_clear(path: String, media_id: String) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.clear_progress(&media_id).map_err(|e| e.to_string())
}

pub fn db_history_add(
    path: String,
    media_id: String,
    played_at_unix: i64,
    limit: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.add_history_pruned(&media_id, played_at_unix, limit)
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn db_favorite_toggle(path: String, media_id: String, now_unix: i64) -> Result<bool, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.toggle_favorite(&media_id, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_favorite_is(path: String, media_id: String) -> Result<bool, String> {
    let _guard = db_write_lock().lock().unwrap();
    let db = open_db(&path)?;
    db.is_favorite(&media_id).map_err(|e| e.to_string())
}

pub fn db_playlist_create(
    path: String,
    id: String,
    name: String,
    now_unix: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.create_playlist(&id, &name, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_playlist_rename(
    path: String,
    id: String,
    name: String,
    now_unix: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.rename_playlist(&id, &name, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_playlist_delete(path: String, id: String) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.delete_playlist(&id).map_err(|e| e.to_string())
}

pub fn db_playlist_add_items(
    path: String,
    playlist_id: String,
    item_ids: Vec<String>,
    media_ids: Vec<String>,
    now_unix: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    let items: Vec<(String, String)> = item_ids.into_iter().zip(media_ids).collect();
    db.add_playlist_items(&playlist_id, &items, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_playlist_remove_item(
    path: String,
    item_id: String,
    playlist_id: String,
    now_unix: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.remove_playlist_item(&item_id, &playlist_id, now_unix)
        .map_err(|e| e.to_string())
}

/// 返回 false 表示新顺序不是现有条目的排列（未写）。
pub fn db_playlist_reorder(
    path: String,
    playlist_id: String,
    item_ids: Vec<String>,
    now_unix: i64,
) -> Result<bool, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.reorder_playlist_items(&playlist_id, &item_ids, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_media_upsert(path: String, items: Vec<DbMediaItem>) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    let items: Vec<haze_core::MediaItem> = items.into_iter().map(to_media_item).collect();
    db.upsert_media_items(&items).map_err(|e| e.to_string())
}

/// granted_kinds_mask: bit0=video bit1=audio（与 MediaKind 编码对位）。
fn kinds_from_mask(mask: i64) -> Vec<haze_core::MediaKind> {
    let mut kinds = Vec::new();
    if mask & 1 != 0 {
        kinds.push(haze_core::MediaKind::Video);
    }
    if mask & 2 != 0 {
        kinds.push(haze_core::MediaKind::Audio);
    }
    kinds
}

/// 完整扫描后标 missing；granted_kinds_mask 为已授权类型位掩码。
pub fn db_media_mark_missing(
    path: String,
    library_id: String,
    alive_ids: Vec<String>,
    granted_kinds_mask: i64,
    now_unix: i64,
) -> Result<i64, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    let alive: std::collections::HashSet<String> = alive_ids.into_iter().collect();
    let kinds = kinds_from_mask(granted_kinds_mask);
    db.mark_missing(&library_id, &alive, true, &kinds, now_unix)
        .map(|n| n as i64)
        .map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub fn db_media_update_metadata(
    path: String,
    id: String,
    title: String,
    artist: Option<String>,
    album: Option<String>,
    genre: Option<String>,
    year: Option<i64>,
    track_no: Option<i64>,
    disc_no: Option<i64>,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.update_media_metadata(
        &id,
        &title,
        artist.as_deref(),
        album.as_deref(),
        genre.as_deref(),
        year,
        track_no,
        disc_no,
    )
    .map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub fn db_media_update_tags(
    path: String,
    id: String,
    title: Option<String>,
    album: Option<String>,
    artist: Option<String>,
    genre: Option<String>,
    year: Option<i64>,
    track_no: Option<i64>,
    duration_ms: i64,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.update_media_tags(
        &id,
        title.as_deref(),
        album.as_deref(),
        artist.as_deref(),
        genre.as_deref(),
        year,
        track_no,
        duration_ms,
    )
    .map_err(|e| e.to_string())
}

pub fn db_media_delete(path: String, id: String) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.delete_media(&id).map_err(|e| e.to_string())
}

/// 返回 false 表示目标 id 已被占用（未写）。
pub fn db_media_rename_saf(
    path: String,
    old_id: String,
    new_id: String,
    new_path: String,
    new_doc_id: Option<String>,
    new_title: String,
) -> Result<bool, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.rename_media_saf(&old_id, &new_id, &new_path, new_doc_id.as_deref(), &new_title)
        .map_err(|e| e.to_string())
}

pub fn db_media_rename_device(
    path: String,
    id: String,
    new_path: String,
    new_title: String,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.rename_media_device(&id, &new_path, &new_title)
        .map_err(|e| e.to_string())
}

pub fn db_source_update_tree(
    path: String,
    source_id: String,
    tree_uri: String,
    options_json: String,
) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.update_source_tree(&source_id, &tree_uri, &options_json)
        .map_err(|e| e.to_string())
}

pub struct DbLibraryRef {
    pub id: String,
    pub source_id: String,
    pub name: String,
    pub root_path: String,
    pub source_name: String,
    pub endpoint: Option<String>,
    pub item_count: i64,
    pub last_scan_at_unix: Option<i64>,
    pub created: bool,
}

#[allow(clippy::too_many_arguments)]
pub fn db_add_local_folder(
    path: String,
    source_id: String,
    library_id: String,
    name: String,
    tree_uri: String,
    options_json: String,
    now_unix: i64,
) -> Result<DbLibraryRef, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    let (library, source_name, endpoint, created) = db
        .add_local_folder(&source_id, &library_id, &name, &tree_uri, &options_json, now_unix)
        .map_err(|e| e.to_string())?;
    Ok(DbLibraryRef {
        id: library.id,
        source_id: library.source_id,
        name: library.display_name,
        root_path: library.root_path,
        source_name,
        endpoint,
        item_count: library.item_count,
        last_scan_at_unix: library.last_scan_at_unix,
        created,
    })
}

pub fn db_library_update_stats(
    path: String,
    library_id: String,
    now_unix: i64,
) -> Result<i64, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.update_library_stats(&library_id, now_unix)
        .map_err(|e| e.to_string())
}

pub fn db_ensure_device_library(path: String, now_unix: i64) -> Result<(), String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    db.ensure_device_library(now_unix).map_err(|e| e.to_string())
}

/// 「发现」整轮同步。legacy_ids 与 items 等长对位（空串表示无旧 id）。
/// 返回同步后未缺失条目数。
pub fn db_discover_sync(
    path: String,
    items: Vec<DbMediaItem>,
    legacy_ids: Vec<String>,
    granted_kinds_mask: i64,
    now_unix: i64,
) -> Result<i64, String> {
    let _guard = db_write_lock().lock().unwrap();
    let mut db = open_db(&path)?;
    let entries: Vec<haze_db::DiscoverSyncItem> = items
        .into_iter()
        .zip(legacy_ids)
        .map(|(item, legacy)| haze_db::DiscoverSyncItem {
            item: to_media_item(item),
            legacy_id: if legacy.is_empty() { None } else { Some(legacy) },
        })
        .collect();
    let kinds = kinds_from_mask(granted_kinds_mask);
    db.discover_sync(&entries, &kinds, now_unix)
        .map_err(|e| e.to_string())
}

// ---------------------------------------------------------------- 纯决策（同步）
//
// 全部 #[frb(sync)]：Dart 运行路径在同步上下文里做决策（生命周期
// 回调、搜索 build、队列推进），不能等 Future。Dart 侧门面
// （lib/core/rust_core.dart）在开关关闭/初始化失败/调用抛错时
// 回退 Dart 同语义实现，两边单测锁定。

/// 队列「下一首」下标；loop_mode: 0=off 1=one 2=all 3=shuffle；
/// 无目标返回 -1。shuffle_pick 由 Dart 随机源提供。
#[frb(sync)]
pub fn queue_next_index(length: i64, current: i64, loop_mode: i64, shuffle_pick: i64) -> i64 {
    if length <= 0 {
        return -1;
    }
    haze_core::playback::next_index(
        length as usize,
        current,
        haze_core::playback::LoopMode::from_i64(loop_mode),
        shuffle_pick.max(0) as usize,
    )
    .map(|i| i as i64)
    .unwrap_or(-1)
}

#[frb(sync)]
pub fn queue_previous_index(length: i64, current: i64, loop_mode: i64, shuffle_pick: i64) -> i64 {
    if length <= 0 {
        return -1;
    }
    haze_core::playback::previous_index(
        length as usize,
        current,
        haze_core::playback::LoopMode::from_i64(loop_mode),
        shuffle_pick.max(0) as usize,
    )
    .map(|i| i as i64)
    .unwrap_or(-1)
}

/// 「上一首」按钮决策编码：-2=回本曲开头（播放 >3 秒），
/// -1=无处可去（调用方回开头），>=0=目标下标。
#[frb(sync)]
pub fn queue_previous_action(
    length: i64,
    current: i64,
    loop_mode: i64,
    position_ms: i64,
    shuffle_pick: i64,
) -> i64 {
    if length <= 0 {
        return if position_ms > 3000 { -2 } else { -1 };
    }
    match haze_core::playback::previous_action(
        length as usize,
        current,
        haze_core::playback::LoopMode::from_i64(loop_mode),
        position_ms,
        shuffle_pick.max(0) as usize,
    ) {
        haze_core::playback::PreviousAction::RestartCurrent => -2,
        haze_core::playback::PreviousAction::GoTo(i) => i as i64,
        haze_core::playback::PreviousAction::None => -1,
    }
}

/// 循环模式点击循环的下一个：0→1→2→3→0。
#[frb(sync)]
pub fn loop_mode_next(current: i64) -> i64 {
    haze_core::playback::LoopMode::from_i64(current).next_in_cycle() as i64
}

/// 续播起始位置（毫秒，简版）：未完成且 >3 秒才续播，否则 0。
#[frb(sync)]
pub fn resume_start_ms(has_saved: bool, position_ms: i64, completed: bool) -> i64 {
    haze_core::playback::resume_start_ms(if has_saved {
        Some((position_ms, completed))
    } else {
        None
    })
}

/// 续播决策（完整校验版，与 Dart ResumePolicy.planResume 同语义）。
#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn plan_resume_start_ms(
    auto_resume: bool,
    entry_missing: bool,
    has_saved: bool,
    saved_position_ms: i64,
    saved_duration_ms: i64,
    saved_completed: bool,
    entry_duration_ms: i64,
    threshold: f64,
) -> i64 {
    haze_core::playback::plan_resume_start_ms(
        auto_resume,
        entry_missing,
        if has_saved {
            Some((saved_position_ms, saved_duration_ms, saved_completed))
        } else {
            None
        },
        entry_duration_ms,
        threshold,
    )
}

pub struct ProgressSaveDecision {
    pub position_ms: i64,
    pub completed: bool,
}

/// 进度落盘计划；None 表示不写（还没播起来）。
/// 与 Dart ResumePolicy.planSave 同语义。
#[frb(sync)]
pub fn plan_progress_save(
    position_ms: i64,
    duration_ms: i64,
    force_completed: bool,
    threshold: f64,
) -> Option<ProgressSaveDecision> {
    haze_core::playback::plan_progress_save(position_ms, duration_ms, force_completed, threshold)
        .map(|plan| ProgressSaveDecision {
            position_ms: plan.position_ms,
            completed: plan.completed,
        })
}

#[frb(sync)]
pub fn is_completed(position_ms: i64, duration_ms: i64, threshold: f64) -> bool {
    haze_core::playback::is_completed(position_ms, duration_ms, threshold)
}

/// 生命周期是否落盘。state: 0=resumed 1=inactive 2=hidden 3=paused 4=detached。
#[frb(sync)]
pub fn should_flush_for_lifecycle(state: i64) -> bool {
    haze_core::playback::should_flush_for_lifecycle(state)
}

/// 原生快照是否合并进库（has_db=false 表示库里无记录）。
#[frb(sync)]
pub fn should_apply_snapshot(
    snapshot_updated_at_ms: i64,
    has_db: bool,
    db_updated_at_ms: i64,
) -> bool {
    haze_core::playback::should_apply_snapshot(
        snapshot_updated_at_ms,
        if has_db { Some(db_updated_at_ms) } else { None },
    )
}

#[frb(sync)]
pub fn clamp_seek_ms(target_ms: i64, duration_ms: i64) -> i64 {
    haze_core::playback::clamp_seek_ms(target_ms, duration_ms)
}

#[frb(sync)]
pub fn progress_ratio(position_ms: i64, duration_ms: i64) -> f64 {
    haze_core::playback::progress_ratio(position_ms, duration_ms)
}

/// 搜索批量评分：各字段数组等长对位，返回每条分数，-1=不匹配。
/// 命中集与 Dart mediaMatchesQuery 一致，分数只决定排序。
#[frb(sync)]
pub fn search_scores(
    query: String,
    titles: Vec<String>,
    artists: Vec<String>,
    albums: Vec<String>,
    exts: Vec<String>,
    libraries: Vec<String>,
) -> Vec<i64> {
    let n = titles
        .len()
        .min(artists.len())
        .min(albums.len())
        .min(exts.len())
        .min(libraries.len());
    (0..n)
        .map(|i| {
            haze_core::library_rules::search_match_score(
                &query,
                &titles[i],
                &artists[i],
                &albums[i],
                &exts[i],
                &libraries[i],
            )
            .unwrap_or(-1)
        })
        .collect()
}

/// 播放列表重排校验：新顺序必须是原条目 id 的排列。
#[frb(sync)]
pub fn is_valid_reorder(existing_ids: Vec<String>, new_order: Vec<String>) -> bool {
    haze_core::library_rules::is_valid_reorder(&existing_ids, &new_order)
}

/// 收藏切换后的新状态。
#[frb(sync)]
pub fn toggle_favorite(currently_favorite: bool) -> bool {
    haze_core::library_rules::toggle_favorite(currently_favorite)
}
