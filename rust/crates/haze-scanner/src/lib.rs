//! 文件夹扫描、增量比对与 missing 判定（渐进迁移第 2 步）。
//!
//! 平台差异经 trait 注入：目录列举 [`DirectoryLister`]（桌面/主机
//! `FsLister`，Android SAF 后补平台通道实现）、音频标签 [`TagReader`]
//! （主机 `LoftyTagReader`，Android 后补）。核心保持高危修复语义：
//! - 扫描取消/局部失败不批量误标 missing（bug 2）：只有
//!   `complete == true` 的结果才允许判定缺失；
//! - 只判定已授权类型（bug 3）：授权判定在平台层，核心只收已授权集；
//! - 文件恢复重扫清 missingAt（bug 4）：扫描产出的条目
//!   `missing_at_unix` 恒为 `None`，upsert 时显式写回；
//! - 「发现」id 带 kind（bug 1）：见 [`plan_discover_sync`]。
//!
//! 并行遍历用 std 线程按层并行列举目录，不引入 rayon：目录列举是
//! IO 密集，std 线程足够，避免给 .so 增加依赖体积。

use std::collections::HashSet;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use haze_core::media_types;

pub use haze_core::MediaKind;

/// 目录中的一个条目（平台列举结果的统一形态）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ListedEntry {
    /// 条目名（不含父路径）。
    pub name: String,
    /// 平台句柄（SAF documentId 等），桌面为空。
    pub doc_id: Option<String>,
    pub is_dir: bool,
    pub size: i64,
    pub mtime_ms: i64,
}

/// 平台目录列举抽象。实现方负责权限与句柄，核心不碰平台 API。
/// `relative_dir` 为相对库根的路径，根目录为空串。
pub trait DirectoryLister: Send + Sync {
    fn list(&self, relative_dir: &str) -> io::Result<Vec<ListedEntry>>;
}

/// 主机/桌面文件系统列举实现。
pub struct FsLister {
    root: PathBuf,
}

impl FsLister {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }
}

impl DirectoryLister for FsLister {
    fn list(&self, relative_dir: &str) -> io::Result<Vec<ListedEntry>> {
        let dir = if relative_dir.is_empty() {
            self.root.clone()
        } else {
            self.root.join(relative_dir)
        };
        let mut out = Vec::new();
        for entry in std::fs::read_dir(&dir)? {
            let entry = entry?;
            let meta = entry.metadata()?;
            let mtime_ms = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            out.push(ListedEntry {
                name: entry.file_name().to_string_lossy().into_owned(),
                doc_id: None,
                is_dir: meta.is_dir(),
                size: if meta.is_dir() { 0 } else { meta.len() as i64 },
                mtime_ms,
            });
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(out)
    }
}

/// 音频标签（与 Dart `AudioTags` 对应字段）。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AudioTags {
    pub title: Option<String>,
    pub album: Option<String>,
    pub artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<i64>,
    pub track_no: Option<i64>,
    pub duration_ms: i64,
}

/// 标签读取抽象。`relative_path` 相对库根，`doc_id` 为平台句柄
/// （SAF documentId，桌面为空）；读不到返回 `None`，
/// 不得让单个文件标签失败中断整次扫描。
pub trait TagReader: Send + Sync {
    fn read_tags(&self, relative_path: &str, doc_id: Option<&str>) -> Option<AudioTags>;
}

/// 用 lofty 从文件头字节解析标签（SAF 场景：平台通道读头供数，
/// 无文件路径可用）。按内容嗅探格式，不依赖扩展名；字节截断时
/// 标题/专辑等仍可读，时长可能为 0（播放/补读时再校正）。
pub fn read_tags_from_bytes(bytes: Vec<u8>) -> Option<AudioTags> {
    use lofty::file::{AudioFile, TaggedFileExt};
    use lofty::probe::Probe;
    use lofty::tag::Accessor;

    if bytes.is_empty() {
        return None;
    }
    // 文件头是截断的：先试完整解析（能拿到时长），失败再关掉
    // 属性解析只读标签——lofty 对截断的 MP3 帧流会整体报错，
    // 不兜底的话 SAF 扫描的标题/专辑会大面积丢失。
    let tagged = Probe::new(std::io::Cursor::new(bytes.clone()))
        .guess_file_type()
        .ok()
        .and_then(|probe| probe.read().ok())
        .or_else(|| {
            Probe::new(std::io::Cursor::new(bytes))
                .options(
                    lofty::config::ParseOptions::new()
                        .read_properties(false)
                        .parsing_mode(lofty::config::ParsingMode::Relaxed),
                )
                .guess_file_type()
                .ok()
                .and_then(|probe| probe.read().ok())
        })?;
    let duration_ms = tagged.properties().duration().as_millis() as i64;
    let tag = tagged.primary_tag().or_else(|| tagged.first_tag());
    let mut tags = AudioTags {
        duration_ms,
        ..Default::default()
    };
    if let Some(tag) = tag {
        tags.title = tag.title().map(|s| s.into_owned());
        tags.album = tag.album().map(|s| s.into_owned());
        tags.artist = tag.artist().map(|s| s.into_owned());
        tags.genre = tag.genre().map(|s| s.into_owned());
        tags.year = tag.date().map(|d| d.year as i64);
        tags.track_no = tag.track().map(|t| t as i64);
    }
    Some(tags)
}

/// 基于 lofty 的主机/桌面标签实现（ID3/Vorbis/MP4 等）。
pub struct LoftyTagReader {
    root: PathBuf,
}

impl LoftyTagReader {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }
}

impl TagReader for LoftyTagReader {
    fn read_tags(&self, relative_path: &str, _doc_id: Option<&str>) -> Option<AudioTags> {
        use lofty::file::{AudioFile, TaggedFileExt};
        use lofty::probe::Probe;
        use lofty::tag::Accessor;

        let path = self.root.join(relative_path);
        let tagged = Probe::open(&path).ok()?.read().ok()?;
        let duration_ms = tagged.properties().duration().as_millis() as i64;
        let tag = tagged.primary_tag().or_else(|| tagged.first_tag());
        let mut tags = AudioTags {
            duration_ms,
            ..Default::default()
        };
        if let Some(tag) = tag {
            tags.title = tag.title().map(|s| s.into_owned());
            tags.album = tag.album().map(|s| s.into_owned());
            tags.artist = tag.artist().map(|s| s.into_owned());
            tags.genre = tag.genre().map(|s| s.into_owned());
            tags.year = tag.date().map(|d| d.year as i64);
            tags.track_no = tag.track().map(|t| t as i64);
        }
        Some(tags)
    }
}

/// 扫描产出的一个媒体条目（待 upsert 的行，字段与 media_items 对应）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScannedItem {
    pub id: String,
    pub library_id: String,
    pub path: String,
    pub doc_id: Option<String>,
    pub title: String,
    pub kind: MediaKind,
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
    /// 恒为 None：这次扫到了就不是缺失（bug 4 修复语义）。
    pub missing_at_unix: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ScanOutcome {
    pub items: Vec<ScannedItem>,
    /// 本次实际见到的条目 id 集（判定 missing 的 alive 集）。
    pub alive_ids: HashSet<String>,
    /// 是否完整遍历整棵树。false 时禁止判定任何文件缺失（bug 2）。
    pub complete: bool,
    pub directories_seen: u64,
    pub files_seen: u64,
    pub media_found: u64,
    /// 目录读失败次数（>0 则 complete=false）。
    pub directory_errors: u64,
}

/// 扫描进度快照（每扫完一个目录回调一次，供 UI 汇报）。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ScanProgressSnapshot {
    pub directories_seen: u64,
    pub files_seen: u64,
    pub media_found: u64,
    pub current_path: String,
}

pub struct ScanOptions<'a> {
    pub library_id: &'a str,
    /// 已授权类型；未授权类型不产出条目、不参与 missing 判定（bug 3）。
    pub granted_kinds: &'a [MediaKind],
    pub tag_reader: Option<&'a dyn TagReader>,
    /// 并行列举线程数上限（1 = 串行）。
    pub max_workers: usize,
    /// 进度回调（可选）：每扫完一个目录调用一次。
    pub progress: Option<&'a (dyn Fn(&ScanProgressSnapshot) + Send + Sync)>,
}

impl<'a> ScanOptions<'a> {
    pub fn new(library_id: &'a str, granted_kinds: &'a [MediaKind]) -> Self {
        Self {
            library_id,
            granted_kinds,
            tag_reader: None,
            max_workers: 4,
            progress: None,
        }
    }
}

/// 递归扫描一个库。取消经 `cancelled` 标志（平台层置位）；
/// 取消或任一目录读失败都会把 `complete` 置 false，已扫到的条目
/// 照常返回，只是这次不许判定缺失。
pub fn scan_library(
    lister: &dyn DirectoryLister,
    options: &ScanOptions<'_>,
    cancelled: &AtomicBool,
) -> ScanOutcome {
    let granted: HashSet<MediaKind> = options.granted_kinds.iter().copied().collect();
    let mut outcome = ScanOutcome {
        complete: true,
        ..Default::default()
    };
    // 按层 BFS：同层目录并行列举，结果顺序确定（层内按路径排序）。
    let mut level: Vec<String> = vec![String::new()];
    while !level.is_empty() {
        if cancelled.load(Ordering::Relaxed) {
            outcome.complete = false;
            break;
        }
        let results = list_level(lister, &level, options.max_workers.max(1));
        let mut next_level: Vec<String> = Vec::new();
        for (dir, result) in level.iter().zip(results) {
            outcome.directories_seen += 1;
            let children = match result {
                Ok(c) => c,
                Err(_) => {
                    // 单个目录读失败不中断整次扫描，但扫描不再完整。
                    outcome.complete = false;
                    outcome.directory_errors += 1;
                    continue;
                }
            };
            for entry in children {
                if cancelled.load(Ordering::Relaxed) {
                    outcome.complete = false;
                    break;
                }
                outcome.files_seen += 1;
                let relative = if dir.is_empty() {
                    entry.name.clone()
                } else {
                    format!("{dir}/{}", entry.name)
                };
                if entry.is_dir {
                    next_level.push(relative);
                    continue;
                }
                let Some(kind) = media_types::kind_of(&entry.name) else {
                    continue;
                };
                if !granted.contains(&kind) {
                    continue;
                }
                outcome.media_found += 1;
                let id = media_types::stable_item_id(options.library_id, &relative);
                outcome.alive_ids.insert(id.clone());
                // 音频才读标签，视频不付这个代价（与 Dart 版一致）。
                let tags = if kind == MediaKind::Audio {
                    options
                        .tag_reader
                        .and_then(|r| r.read_tags(&relative, entry.doc_id.as_deref()))
                } else {
                    None
                };
                outcome.items.push(ScannedItem {
                    id,
                    library_id: options.library_id.to_string(),
                    title: tags
                        .as_ref()
                        .and_then(|t| t.title.clone())
                        .unwrap_or_else(|| media_types::title_of(&entry.name)),
                    path: relative,
                    doc_id: entry.doc_id,
                    kind,
                    ext: media_types::extension_of(&entry.name),
                    size: entry.size,
                    mtime_ms: entry.mtime_ms,
                    duration_ms: tags.as_ref().map(|t| t.duration_ms).unwrap_or(0),
                    album: tags.as_ref().and_then(|t| t.album.clone()),
                    artist: tags.as_ref().and_then(|t| t.artist.clone()),
                    genre: tags.as_ref().and_then(|t| t.genre.clone()),
                    year: tags.as_ref().and_then(|t| t.year),
                    track_no: tags.as_ref().and_then(|t| t.track_no),
                    fingerprint: format!("{}-{}", entry.size, entry.mtime_ms),
                    missing_at_unix: None,
                });
            }
            if let Some(progress) = options.progress {
                progress(&ScanProgressSnapshot {
                    directories_seen: outcome.directories_seen,
                    files_seen: outcome.files_seen,
                    media_found: outcome.media_found,
                    current_path: dir.clone(),
                });
            }
        }
        next_level.sort();
        level = next_level;
    }
    outcome.items.sort_by(|a, b| a.path.cmp(&b.path));
    outcome
}

/// 并行列举同一层目录，保持输入顺序返回。
fn list_level(
    lister: &dyn DirectoryLister,
    dirs: &[String],
    max_workers: usize,
) -> Vec<io::Result<Vec<ListedEntry>>> {
    if max_workers <= 1 || dirs.len() <= 1 {
        return dirs.iter().map(|d| lister.list(d)).collect();
    }
    let workers = max_workers.min(dirs.len());
    let chunk = dirs.len().div_ceil(workers);
    std::thread::scope(|scope| {
        let handles: Vec<_> = dirs
            .chunks(chunk)
            .map(|part| {
                scope.spawn(move || {
                    part.iter().map(|d| lister.list(d)).collect::<Vec<_>>()
                })
            })
            .collect();
        let mut out = Vec::with_capacity(dirs.len());
        for h in handles {
            match h.join() {
                Ok(part) => out.extend(part),
                Err(_) => {
                    // 线程 panic 按目录读失败处理，扫描不再完整。
                    let missing = dirs.len() - out.len();
                    out.extend((0..missing).map(|_| {
                        Err(io::Error::new(io::ErrorKind::Other, "lister thread panicked"))
                    }));
                    break;
                }
            }
        }
        out
    })
}

/// 已有条目的最小视图（missing 判定用）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExistingItem {
    pub id: String,
    pub kind: MediaKind,
    pub already_missing: bool,
}

/// 计算应标 missing 的 id。规则（高危修复语义）：
/// - 扫描不完整（取消/局部失败）→ 谁都不标（bug 2）；
/// - 未授权类型不判定（bug 3）；
/// - 已是 missing 的不重复标。
pub fn missing_ids(
    existing: &[ExistingItem],
    alive_ids: &HashSet<String>,
    complete: bool,
    granted_kinds: &[MediaKind],
) -> Vec<String> {
    if !complete {
        return Vec::new();
    }
    let granted: HashSet<MediaKind> = granted_kinds.iter().copied().collect();
    existing
        .iter()
        .filter(|item| {
            granted.contains(&item.kind)
                && !item.already_missing
                && !alive_ids.contains(&item.id)
        })
        .map(|item| item.id.clone())
        .collect()
}

/// 「发现」同步计划：平台媒体（MediaStore 等）一条。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredItem {
    pub kind: MediaKind,
    pub platform_id: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoverUpsert {
    /// 新 id，带 kind 前缀（bug 1）。
    pub id: String,
    pub kind: MediaKind,
    pub platform_id: i64,
    /// 存量旧式 `dev-<id>` 行存在且 kind 一致时，迁移来源 id；
    /// 进度/收藏/播放列表/历史引用随之改指（由 db 层执行）。
    pub migrate_from: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DiscoverSyncPlan {
    pub upserts: Vec<DiscoverUpsert>,
    pub missing_ids: Vec<String>,
}

/// 规划「发现」同步：只处理已授权类型；同号音视频生成不同 id；
/// 旧式 id 仅在 kind 一致时迁移（kind 不一致说明旧行属于另一类型，
/// 不能把进度/收藏串过去）。`existing` 为 (id, kind, already_missing)。
pub fn plan_discover_sync(
    existing: &[ExistingItem],
    discovered: &[DiscoveredItem],
    granted_kinds: &[MediaKind],
) -> DiscoverSyncPlan {
    let granted: HashSet<MediaKind> = granted_kinds.iter().copied().collect();
    let existing_by_id: std::collections::HashMap<&str, &ExistingItem> =
        existing.iter().map(|e| (e.id.as_str(), e)).collect();
    let mut plan = DiscoverSyncPlan::default();
    let mut alive: HashSet<String> = HashSet::new();
    for item in discovered {
        if !granted.contains(&item.kind) {
            continue;
        }
        let id = haze_core::discover_item_id(item.kind, item.platform_id);
        alive.insert(id.clone());
        let legacy_id = format!("dev-{}", item.platform_id);
        let migrate_from = match existing_by_id.get(legacy_id.as_str()) {
            Some(old) if old.kind == item.kind && !existing_by_id.contains_key(id.as_str()) => {
                alive.insert(legacy_id.clone());
                Some(legacy_id)
            }
            _ => None,
        };
        plan.upserts.push(DiscoverUpsert {
            id,
            kind: item.kind,
            platform_id: item.platform_id,
            migrate_from,
        });
    }
    // 发现同步是完整枚举（平台查询返回全集），complete=true；
    // 但只判定已授权类型（bug 3）。
    plan.missing_ids = missing_ids(existing, &alive, true, granted_kinds)
        .into_iter()
        .filter(|id| {
            // 旧式 id 行若未被迁移且其 kind 已授权，照常判定；
            // 已迁移的已在 alive 中，不会进来。
            !plan
                .upserts
                .iter()
                .any(|u| u.migrate_from.as_deref() == Some(id.as_str()))
        })
        .collect();
    plan
}

/// 便捷入口：扫描主机目录（桌面/测试用）。
pub fn scan_directory(
    root: &Path,
    library_id: &str,
    granted_kinds: &[MediaKind],
    with_tags: bool,
) -> ScanOutcome {
    let lister = FsLister::new(root.to_path_buf());
    let tag_reader = LoftyTagReader::new(root.to_path_buf());
    let mut options = ScanOptions::new(library_id, granted_kinds);
    if with_tags {
        options.tag_reader = Some(&tag_reader);
    }
    scan_library(&lister, &options, &AtomicBool::new(false))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    struct FakeLister {
        dirs: HashMap<String, io::Result<Vec<ListedEntry>>>,
    }

    fn entry(name: &str, is_dir: bool) -> ListedEntry {
        ListedEntry {
            name: name.to_string(),
            doc_id: Some(format!("doc-{name}")),
            is_dir,
            size: 100,
            mtime_ms: 42,
        }
    }

    impl DirectoryLister for FakeLister {
        fn list(&self, relative_dir: &str) -> io::Result<Vec<ListedEntry>> {
            match self.dirs.get(relative_dir) {
                Some(Ok(v)) => Ok(v.clone()),
                Some(Err(e)) => Err(io::Error::new(e.kind(), e.to_string())),
                None => Ok(Vec::new()),
            }
        }
    }

    fn fake_tree() -> FakeLister {
        let mut dirs = HashMap::new();
        dirs.insert(
            String::new(),
            Ok(vec![
                entry("a.mp3", false),
                entry("b.mkv", false),
                entry("notes.txt", false),
                entry("sub", true),
            ]),
        );
        dirs.insert("sub".to_string(), Ok(vec![entry("c.flac", false)]));
        FakeLister { dirs }
    }

    const BOTH: &[MediaKind] = &[MediaKind::Audio, MediaKind::Video];

    #[test]
    fn scans_media_recursively_and_clears_missing() {
        let outcome = scan_library(
            &fake_tree(),
            &ScanOptions::new("lib", BOTH),
            &AtomicBool::new(false),
        );
        assert!(outcome.complete);
        assert_eq!(outcome.media_found, 3);
        assert_eq!(outcome.items.len(), 3);
        assert!(outcome.items.iter().all(|i| i.missing_at_unix.is_none()));
        assert!(outcome.alive_ids.contains("lib::sub/c.flac"));
    }

    #[test]
    fn cancelled_scan_is_incomplete_and_marks_nothing_missing() {
        let outcome = scan_library(
            &fake_tree(),
            &ScanOptions::new("lib", BOTH),
            &AtomicBool::new(true),
        );
        assert!(!outcome.complete);
        let existing = vec![ExistingItem {
            id: "lib::gone.mp3".into(),
            kind: MediaKind::Audio,
            already_missing: false,
        }];
        assert!(missing_ids(&existing, &outcome.alive_ids, outcome.complete, BOTH).is_empty());
    }

    #[test]
    fn directory_failure_is_incomplete_and_marks_nothing_missing() {
        let mut lister = fake_tree();
        lister.dirs.insert(
            "sub".to_string(),
            Err(io::Error::new(io::ErrorKind::PermissionDenied, "denied")),
        );
        let outcome = scan_library(
            &lister,
            &ScanOptions::new("lib", BOTH),
            &AtomicBool::new(false),
        );
        assert!(!outcome.complete);
        assert_eq!(outcome.directory_errors, 1);
        assert_eq!(outcome.items.len(), 2, "已扫到的条目照常保留");
        let existing = vec![ExistingItem {
            id: "lib::sub/c.flac".into(),
            kind: MediaKind::Audio,
            already_missing: false,
        }];
        assert!(missing_ids(&existing, &outcome.alive_ids, outcome.complete, BOTH).is_empty());
    }

    #[test]
    fn single_permission_does_not_mark_other_kind_missing() {
        // 只授权音频：视频不产出、也不判定缺失（bug 3）。
        let outcome = scan_library(
            &fake_tree(),
            &ScanOptions::new("lib", &[MediaKind::Audio]),
            &AtomicBool::new(false),
        );
        assert!(outcome.items.iter().all(|i| i.kind == MediaKind::Audio));
        let existing = vec![
            ExistingItem {
                id: "lib::b.mkv".into(),
                kind: MediaKind::Video,
                already_missing: false,
            },
            ExistingItem {
                id: "lib::gone.mp3".into(),
                kind: MediaKind::Audio,
                already_missing: false,
            },
        ];
        let missing = missing_ids(
            &existing,
            &outcome.alive_ids,
            outcome.complete,
            &[MediaKind::Audio],
        );
        assert_eq!(missing, vec!["lib::gone.mp3".to_string()]);
    }

    #[test]
    fn complete_scan_marks_only_unseen_not_already_missing() {
        let alive: HashSet<String> = ["lib::a.mp3".to_string()].into_iter().collect();
        let existing = vec![
            ExistingItem { id: "lib::a.mp3".into(), kind: MediaKind::Audio, already_missing: false },
            ExistingItem { id: "lib::gone.mp3".into(), kind: MediaKind::Audio, already_missing: false },
            ExistingItem { id: "lib::old.mp3".into(), kind: MediaKind::Audio, already_missing: true },
        ];
        assert_eq!(
            missing_ids(&existing, &alive, true, BOTH),
            vec!["lib::gone.mp3".to_string()]
        );
    }

    #[test]
    fn discover_ids_do_not_collide_and_legacy_migrates_only_same_kind() {
        let existing = vec![
            ExistingItem { id: "dev-123".into(), kind: MediaKind::Audio, already_missing: false },
            ExistingItem { id: "dev-video-9".into(), kind: MediaKind::Video, already_missing: false },
        ];
        let discovered = vec![
            DiscoveredItem { kind: MediaKind::Audio, platform_id: 123 },
            DiscoveredItem { kind: MediaKind::Video, platform_id: 123 },
        ];
        let plan = plan_discover_sync(&existing, &discovered, BOTH);
        assert_eq!(plan.upserts[0].id, "dev-audio-123");
        assert_eq!(plan.upserts[0].migrate_from.as_deref(), Some("dev-123"));
        assert_eq!(plan.upserts[1].id, "dev-video-123");
        assert_eq!(plan.upserts[1].migrate_from, None, "旧行是音频，不能迁给视频");
        assert_eq!(plan.missing_ids, vec!["dev-video-9".to_string()]);
    }

    #[test]
    fn discover_single_permission_keeps_other_kind() {
        let existing = vec![ExistingItem {
            id: "dev-video-1".into(),
            kind: MediaKind::Video,
            already_missing: false,
        }];
        let plan = plan_discover_sync(&existing, &[], &[MediaKind::Audio]);
        assert!(plan.missing_ids.is_empty());
    }

    #[test]
    fn progress_callback_reports_per_directory() {
        let seen = std::sync::Mutex::new(Vec::new());
        let mut options = ScanOptions::new("lib", BOTH);
        let cb = |snap: &ScanProgressSnapshot| {
            seen.lock().unwrap().push(snap.clone());
        };
        options.progress = Some(&cb);
        let outcome = scan_library(&fake_tree(), &options, &AtomicBool::new(false));
        assert!(outcome.complete);
        let seen = seen.into_inner().unwrap();
        assert_eq!(seen.len(), 2, "根目录 + sub 各汇报一次");
        assert_eq!(seen.last().unwrap().media_found, 3);
        assert_eq!(seen.last().unwrap().current_path, "sub");
    }

    #[test]
    fn tags_from_bytes_reads_id3_from_truncated_head() {
        // ID3v2.3 TIT2=Hello + 一帧 MPEG 头后截断：完整解析会失败，
        // 标签兜底路径必须仍读出标题（SAF 读头场景）。
        let frame_text = b"\x00Hello";
        let mut frame = Vec::new();
        frame.extend_from_slice(b"TIT2");
        frame.extend_from_slice(&(frame_text.len() as u32).to_be_bytes());
        frame.extend_from_slice(&[0, 0]);
        frame.extend_from_slice(frame_text);
        let size = frame.len();
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"ID3\x03\x00\x00");
        bytes.extend_from_slice(&[
            ((size >> 21) as u8) & 0x7f,
            ((size >> 14) as u8) & 0x7f,
            ((size >> 7) as u8) & 0x7f,
            (size as u8) & 0x7f,
        ]);
        bytes.extend_from_slice(&frame);
        bytes.extend_from_slice(&[0xFF, 0xFB, 0x90, 0x00]);
        bytes.extend(std::iter::repeat(0u8).take(417));
        let tags = read_tags_from_bytes(bytes).expect("截断头仍应读出标签");
        assert_eq!(tags.title.as_deref(), Some("Hello"));
        assert!(read_tags_from_bytes(Vec::new()).is_none());
        assert!(read_tags_from_bytes(b"not audio at all".to_vec()).is_none());
    }

    #[test]
    fn fs_scan_and_lofty_tags_on_real_files() {
        let dir = std::env::temp_dir().join(format!("haze-scan-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        // 最小 WAV（44 字节头 + 静音），lofty 能读时长。
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&36u32.to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&8000u32.to_le_bytes());
        wav.extend_from_slice(&16000u32.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&0u32.to_le_bytes());
        std::fs::write(dir.join("tone.wav"), &wav).unwrap();
        std::fs::write(dir.join("sub/movie.mkv"), b"not really mkv").unwrap();

        let outcome = scan_directory(&dir, "lib", BOTH, true);
        assert!(outcome.complete);
        assert_eq!(outcome.items.len(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
