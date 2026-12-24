//! Haze 业务模型与纯规则。全平台共用，不依赖任何平台 API。
//!
//! 模型与现有 drift schema（`haze/lib/data/db/database.dart`）一一对应，
//! 见 `docs/RUST-REWRITE.md` 的对应表。本阶段只有类型骨架，
//! 业务规则随渐进迁移第 4 步迁入。

/// 媒体类型。数值与 Dart `MediaKind` 的 intEnum 顺序保持一致，
/// 迁移期数据库里存的是这个整数，不得重排。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(i64)]
pub enum MediaKind {
    Video = 0,
    Audio = 1,
}

/// 来源类型。数值与 Dart `SourceKind` 对齐，不得重排。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(i64)]
pub enum SourceKind {
    LocalFolder = 0,
    Webdav = 1,
    Dlna = 2,
    HttpDir = 3,
    Smb = 4,
    Device = 5,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    pub id: String,
    pub kind: SourceKind,
    pub name: String,
    pub endpoint: Option<String>,
    pub username: Option<String>,
    /// 平台安全存储里的键引用，真实凭据不进核心、不进数据库。
    pub secret_ref: Option<String>,
    pub options_json: String,
    pub created_at_unix: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Library {
    pub id: String,
    pub source_id: String,
    pub root_path: String,
    pub display_name: String,
    pub visible: bool,
    pub last_scan_at_unix: Option<i64>,
    pub item_count: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaItem {
    pub id: String,
    pub library_id: String,
    pub path: String,
    /// 平台句柄（Android SAF documentId 等），远程/桌面源为空。
    pub doc_id: Option<String>,
    pub title: String,
    pub kind: MediaKind,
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
    /// 扫描后消失的标记时刻；文件恢复重扫时必须清回 None
    /// （高危 bug 4 的修复语义，scanner/db 迁移时保持）。
    pub missing_at_unix: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProgressEntry {
    pub media_id: String,
    pub position_ms: i64,
    pub duration_ms: i64,
    pub completed: bool,
    pub updated_at_unix: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    pub note: Option<String>,
    pub sort_order: i64,
    pub created_at_unix: i64,
    pub updated_at_unix: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistItem {
    pub id: String,
    pub playlist_id: String,
    pub media_id: String,
    pub position: i64,
    pub added_at_unix: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Favorite {
    pub media_id: String,
    pub added_at_unix: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryEntry {
    pub id: i64,
    pub media_id: String,
    pub played_at_unix: i64,
}

/// 「发现」条目 id：必须带类型前缀，音频/视频 MediaStore _ID 是独立
/// 命名空间，同号会互相覆盖（高危 bug 1 的修复语义）。
pub fn discover_item_id(kind: MediaKind, platform_id: i64) -> String {
    match kind {
        MediaKind::Audio => format!("dev-audio-{platform_id}"),
        MediaKind::Video => format!("dev-video-{platform_id}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discover_ids_do_not_collide_across_kinds() {
        assert_ne!(
            discover_item_id(MediaKind::Audio, 123),
            discover_item_id(MediaKind::Video, 123)
        );
    }
}

/// 按扩展名识别媒体类型，与 Dart `MediaTypes` 保持一致。
/// 不用 MIME：SAF 对不认识的文件一律给 octet-stream，扩展名最稳定。
pub mod media_types {
    use super::MediaKind;

    pub const VIDEO_EXTS: &[&str] = &[
        "mp4", "m4v", "mkv", "avi", "mov", "wmv", "flv", "f4v", "ts", "m2ts",
        "mts", "webm", "3gp", "3g2", "ogv", "rm", "rmvb", "asf", "mpg",
        "mpeg", "mpe", "vob", "divx", "mxf",
    ];
    pub const AUDIO_EXTS: &[&str] = &[
        "mp3", "flac", "aac", "m4a", "m4b", "ogg", "oga", "opus", "wav",
        "wma", "ape", "alac", "aiff", "aif", "mka", "mp2", "ac3", "dts",
        "amr", "mid", "midi", "wv", "tta",
    ];
    pub const SUBTITLE_EXTS: &[&str] = &[
        "srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi", "ttml",
    ];

    pub fn extension_of(name_or_path: &str) -> String {
        let base = name_or_path
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(name_or_path);
        match base.rfind('.') {
            Some(i) if i > 0 && i + 1 < base.len() => {
                base[i + 1..].to_ascii_lowercase()
            }
            _ => String::new(),
        }
    }

    pub fn kind_of(name_or_path: &str) -> Option<MediaKind> {
        let ext = extension_of(name_or_path);
        if VIDEO_EXTS.contains(&ext.as_str()) {
            Some(MediaKind::Video)
        } else if AUDIO_EXTS.contains(&ext.as_str()) {
            Some(MediaKind::Audio)
        } else {
            None
        }
    }

    pub fn is_subtitle(name_or_path: &str) -> bool {
        SUBTITLE_EXTS.contains(&extension_of(name_or_path).as_str())
    }

    pub fn title_of(name_or_path: &str) -> String {
        let base = name_or_path
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(name_or_path);
        match base.rfind('.') {
            Some(i) if i > 0 => base[..i].to_string(),
            _ => base.to_string(),
        }
    }

    pub fn mime_for(ext: &str) -> &'static str {
        match ext {
            "mp4" | "m4v" => "video/mp4",
            "mkv" => "video/x-matroska",
            "avi" => "video/x-msvideo",
            "webm" => "video/webm",
            "mov" => "video/quicktime",
            "ts" | "m2ts" => "video/mp2t",
            "mp3" => "audio/mpeg",
            "flac" => "audio/flac",
            "m4a" => "audio/mp4",
            "aac" => "audio/aac",
            "ogg" | "oga" => "audio/ogg",
            "opus" => "audio/opus",
            "wav" => "audio/wav",
            _ => "application/octet-stream",
        }
    }

    /// 库内条目稳定 id，与 Dart `MediaRepository.stableIdFor` 一致。
    /// 路径保留大小写：大小写敏感的目录里 `A.mp3` 与 `a.mp3` 是两个
    /// 文件，全小写会撞 id 互相覆盖（低危 bug 16）。存量全小写 id 在
    /// upsert 时按 (library_id, path) 命中旧行并迁移，见 haze-db。
    pub fn stable_item_id(library_id: &str, relative_path: &str) -> String {
        format!("{library_id}::{relative_path}")
    }
}

#[cfg(test)]
mod media_type_tests {
    use super::media_types::*;
    use super::MediaKind;

    #[test]
    fn kind_and_title_match_dart_rules() {
        assert_eq!(kind_of("a/b/Song.FLAC"), Some(MediaKind::Audio));
        assert_eq!(kind_of("movie.mkv"), Some(MediaKind::Video));
        assert_eq!(kind_of("notes.txt"), None);
        assert_eq!(kind_of(".hidden"), None);
        assert_eq!(title_of("a/b/Song.FLAC"), "Song");
        assert!(is_subtitle("x.ass"));
        assert_eq!(stable_item_id("lib", "A/B.mp3"), "lib::A/B.mp3");
        assert_ne!(stable_item_id("lib", "A.mp3"), stable_item_id("lib", "a.mp3"));
    }
}

/// 播放业务纯规则（渐进迁移第 4 步）：队列推进、续播决策、
/// 完成判定、续播校正代次。与 Dart `playback_controller.dart` /
/// `player_engine.dart` / `progress_repo.dart` 语义对齐。
pub mod playback {
    /// 循环方式，顺序与 Dart `LoopMode` 一致（按钮点击循环顺序）。
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    #[repr(i64)]
    pub enum LoopMode {
        Off = 0,
        One = 1,
        All = 2,
        Shuffle = 3,
    }

    impl LoopMode {
        pub fn from_i64(v: i64) -> Self {
            match v {
                1 => LoopMode::One,
                2 => LoopMode::All,
                3 => LoopMode::Shuffle,
                _ => LoopMode::Off,
            }
        }

        pub fn next_in_cycle(self) -> Self {
            match self {
                LoopMode::Off => LoopMode::One,
                LoopMode::One => LoopMode::All,
                LoopMode::All => LoopMode::Shuffle,
                LoopMode::Shuffle => LoopMode::Off,
            }
        }
    }

    /// 随机抽一个不同于当前的下标。`pick` 为调用方提供的
    /// `[0, length-1)` 随机数（核心不自带 RNG，平台注入），
    /// 抽到当前及之后往后挪一位，保证不抽到自己。
    pub fn random_other_index(length: usize, current: i64, pick: usize) -> Option<usize> {
        if length <= 1 {
            return None;
        }
        let current = current.clamp(0, length as i64 - 1) as usize;
        let pick = pick % (length - 1);
        Some(if pick >= current { pick + 1 } else { pick })
    }

    /// 「下一首」目标下标。单曲循环返回 None（不换曲，重放当前）。
    pub fn next_index(
        length: usize,
        current: i64,
        mode: LoopMode,
        shuffle_pick: usize,
    ) -> Option<usize> {
        if length == 0 {
            return None;
        }
        let current = current.clamp(0, length as i64 - 1) as usize;
        match mode {
            LoopMode::Off => {
                if current + 1 < length {
                    Some(current + 1)
                } else {
                    None
                }
            }
            LoopMode::One => None,
            LoopMode::All => Some((current + 1) % length),
            LoopMode::Shuffle => random_other_index(length, current as i64, shuffle_pick),
        }
    }

    /// 「上一首」目标下标，与 [`next_index`] 对称。
    pub fn previous_index(
        length: usize,
        current: i64,
        mode: LoopMode,
        shuffle_pick: usize,
    ) -> Option<usize> {
        if length == 0 {
            return None;
        }
        let current = current.clamp(0, length as i64 - 1) as usize;
        match mode {
            LoopMode::Off => current.checked_sub(1),
            LoopMode::One => None,
            LoopMode::All => Some((current + length - 1) % length),
            LoopMode::Shuffle => random_other_index(length, current as i64, shuffle_pick),
        }
    }

    /// 上一首按钮语义：播放超过 3 秒先回本曲开头，否则切上一首
    /// （与 Dart `previous()` 一致）。
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum PreviousAction {
        RestartCurrent,
        GoTo(usize),
        None,
    }

    pub fn previous_action(
        length: usize,
        current: i64,
        mode: LoopMode,
        position_ms: i64,
        shuffle_pick: usize,
    ) -> PreviousAction {
        if position_ms > 3000 {
            return PreviousAction::RestartCurrent;
        }
        match previous_index(length, current, mode, shuffle_pick) {
            Some(i) => PreviousAction::GoTo(i),
            None => PreviousAction::None,
        }
    }

    /// 续播决策：有未完成进度且位置 > 3 秒才续播，否则从头。
    pub fn resume_start_ms(saved: Option<(i64, bool)>) -> i64 {
        match saved {
            Some((position_ms, completed)) if !completed && position_ms > 3000 => position_ms,
            _ => 0,
        }
    }

    /// 完成判定：比例 >= 阈值，或距结尾 <= min(60 秒, 时长的 1/10)。
    /// 尾窗随总长缩放：固定 60 秒尾窗会让 <=60 秒的短音频在任何位置
    /// 都被判完成、暂停即标已播完不续播（低危 bug 18）；长片尾窗
    /// 仍是 60 秒（片尾字幕语义不变）。时长未知（<=0）不判定。
    pub fn is_completed(position_ms: i64, duration_ms: i64, threshold: f64) -> bool {
        if duration_ms <= 0 {
            return false;
        }
        let tail_window_ms = 60_000.min(duration_ms / 10);
        if duration_ms - position_ms <= tail_window_ms {
            return true;
        }
        position_ms as f64 / duration_ms as f64 >= threshold
    }

    /// 一次进度落盘计划：存哪个位置、是否已完成。
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct ProgressSavePlan {
        pub position_ms: i64,
        pub completed: bool,
    }

    /// 退出/暂停/切歌/周期落盘的统一决策。
    ///
    /// - 位置与时长都为 0（还没播起来）→ 不写，避免覆盖已有进度；
    /// - 已完成（强制或接近结尾）→ 位置清零，下次从头，且不进继续播放；
    /// - 位置钳制到 [0, 时长]（时长已知时），防引擎报出越界位置串档。
    pub fn plan_progress_save(
        position_ms: i64,
        duration_ms: i64,
        force_completed: bool,
        threshold: f64,
    ) -> Option<ProgressSavePlan> {
        if position_ms <= 0 && duration_ms <= 0 {
            return None;
        }
        let completed =
            force_completed || is_completed(position_ms, duration_ms, threshold);
        if completed {
            return Some(ProgressSavePlan {
                position_ms: 0,
                completed: true,
            });
        }
        Some(ProgressSavePlan {
            position_ms: clamp_seek_ms(position_ms, duration_ms),
            completed: false,
        })
    }

    /// 重进应用/重开条目时的续播决策（完整校验版）。
    ///
    /// 产品语义与现版一致：不自动播放，用户点开条目（或继续播放卡片）
    /// 时从记录位置续播。以下情况一律从头：自动续播关闭、条目已
    /// missing、无记录、已完成、位置 <= 3 秒、位置已接近结尾
    /// （按完成判定，含存量记录时长与条目时长取大者）。
    pub fn plan_resume_start_ms(
        auto_resume: bool,
        entry_missing: bool,
        saved: Option<(i64, i64, bool)>, // (position_ms, duration_ms, completed)
        entry_duration_ms: i64,
        threshold: f64,
    ) -> i64 {
        if !auto_resume || entry_missing {
            return 0;
        }
        let Some((position_ms, saved_duration_ms, completed)) = saved else {
            return 0;
        };
        if completed || position_ms <= 3000 {
            return 0;
        }
        let duration_ms = saved_duration_ms.max(entry_duration_ms);
        if is_completed(position_ms, duration_ms, threshold) {
            return 0;
        }
        clamp_seek_ms(position_ms, duration_ms)
    }

    /// App 生命周期状态是否应触发进度落盘。
    /// 编码与 Dart `AppLifecycleState` 顺序一致：
    /// 0=resumed 1=inactive 2=hidden 3=paused 4=detached。
    /// 除 resumed 外都落盘：inactive/hidden 是被杀前最后可靠时机，
    /// detached 尽力而为，周期落盘兜底。
    pub fn should_flush_for_lifecycle(state: i64) -> bool {
        matches!(state, 1 | 2 | 3 | 4)
    }

    /// 启动时原生快照是否应合并进数据库：快照比库里记录新才合并，
    /// 无库记录也合并，快照时间不合法（<=0）不合并。
    /// 与 Dart `ResumePolicy.shouldApplySnapshot` 同语义。
    pub fn should_apply_snapshot(snapshot_updated_at_ms: i64, db_updated_at_ms: Option<i64>) -> bool {
        if snapshot_updated_at_ms <= 0 {
            return false;
        }
        match db_updated_at_ms {
            None => true,
            Some(db) => snapshot_updated_at_ms > db,
        }
    }

    /// 进度比例，钳制到 [0, 1]，时长未知为 0。
    pub fn progress_ratio(position_ms: i64, duration_ms: i64) -> f64 {
        if duration_ms <= 0 {
            return 0.0;
        }
        (position_ms as f64 / duration_ms as f64).clamp(0.0, 1.0)
    }

    /// seek 目标钳制：不小于 0，时长已知时不超过时长。
    pub fn clamp_seek_ms(target_ms: i64, duration_ms: i64) -> i64 {
        let target = target_ms.max(0);
        if duration_ms > 0 {
            target.min(duration_ms)
        } else {
            target
        }
    }

    /// 续播校正代次（高危 bug 5 修复语义）：每次 open 递增，
    /// 旧轮询发现代次变化立刻收手，不把新歌拽到旧续播点。
    #[derive(Debug, Default)]
    pub struct OpenGeneration {
        current: std::sync::atomic::AtomicU64,
    }

    impl OpenGeneration {
        pub fn new() -> Self {
            Self::default()
        }

        /// 新一次 open，返回本轮代次。
        pub fn next(&self) -> u64 {
            self.current
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst)
                + 1
        }

        pub fn is_current(&self, generation: u64) -> bool {
            self.current.load(std::sync::atomic::Ordering::SeqCst) == generation
        }
    }

    /// 续播校正单轮决策（与 Dart `_ensureSeeked` 对齐）：
    /// 代次变化/用户手动定位 → 放弃；时长未就绪 → 继续等；
    /// 位置在容差内 → 命中；否则补 seek 一次。
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum SeekCorrection {
        Abort,
        Wait,
        Hit,
        Correct,
    }

    pub fn seek_correction(
        generation_current: bool,
        manual_seeked: bool,
        duration_ms: i64,
        position_ms: i64,
        target_ms: i64,
        tolerance_ms: i64,
    ) -> SeekCorrection {
        if !generation_current || manual_seeked {
            return SeekCorrection::Abort;
        }
        if duration_ms <= 0 {
            return SeekCorrection::Wait;
        }
        if (position_ms - target_ms).abs() < tolerance_ms {
            SeekCorrection::Hit
        } else {
            SeekCorrection::Correct
        }
    }
}

/// 收藏/播放列表/最近播放纯规则。
pub mod library_rules {
    /// 收藏切换后的新状态。
    pub fn toggle_favorite(currently_favorite: bool) -> bool {
        !currently_favorite
    }

    /// 播放列表重排校验：新顺序必须是原条目 id 的一个排列，
    /// 否则拒绝（防桥接层传错导致条目丢失/重复）。
    pub fn is_valid_reorder(existing_ids: &[String], new_order: &[String]) -> bool {
        if existing_ids.len() != new_order.len() {
            return false;
        }
        let mut a: Vec<&String> = existing_ids.iter().collect();
        let mut b: Vec<&String> = new_order.iter().collect();
        a.sort();
        b.sort();
        a == b
    }

    /// 最近播放排序键：播放时刻倒序，同刻按历史 id 倒序。
    pub fn recent_sort_key(played_at_unix: i64, history_id: i64) -> (i64, i64) {
        (-played_at_unix, -history_id)
    }

    /// 搜索匹配分：标题前缀 > 标题包含 > 艺术家/专辑包含，
    /// 不匹配返回 None。大小写不敏感（ASCII + Unicode 小写）。
    pub fn search_score(
        query: &str,
        title: &str,
        artist: Option<&str>,
        album: Option<&str>,
    ) -> Option<i64> {
        let q = query.trim().to_lowercase();
        if q.is_empty() {
            return Some(0);
        }
        let title = title.to_lowercase();
        if title.starts_with(&q) {
            return Some(100);
        }
        if title.contains(&q) {
            return Some(80);
        }
        if artist.map(|a| a.to_lowercase().contains(&q)).unwrap_or(false) {
            return Some(60);
        }
        if album.map(|a| a.to_lowercase().contains(&q)).unwrap_or(false) {
            return Some(50);
        }
        None
    }

    /// 搜索匹配与排序分（运行路径实际语义）：多关键词（空格分隔）
    /// 须全部命中标题/艺人/专辑/扩展名/库名任一字段，与 Dart
    /// `mediaMatchesQuery` 的命中集完全一致；分数只决定排序：
    /// 每词取最佳字段权重（标题前缀 100 > 标题包含 80 > 艺人 60 >
    /// 专辑 50 > 扩展名 40 > 库名 30）求和。空查询不匹配。
    pub fn search_match_score(
        query: &str,
        title: &str,
        artist: &str,
        album: &str,
        ext: &str,
        library: &str,
    ) -> Option<i64> {
        let q = query.trim().to_lowercase();
        if q.is_empty() {
            return None;
        }
        let title = title.to_lowercase();
        let artist = artist.to_lowercase();
        let album = album.to_lowercase();
        let ext = ext.to_lowercase();
        let library = library.to_lowercase();
        let mut total = 0i64;
        for token in q.split_whitespace() {
            let score = if title.starts_with(token) {
                100
            } else if title.contains(token) {
                80
            } else if artist.contains(token) {
                60
            } else if album.contains(token) {
                50
            } else if ext.contains(token) {
                40
            } else if library.contains(token) {
                30
            } else {
                return None;
            };
            total += score;
        }
        Some(total)
    }
}

#[cfg(test)]
mod playback_tests {
    use super::library_rules::*;
    use super::playback::*;

    #[test]
    fn queue_next_previous_modes() {
        assert_eq!(next_index(3, 0, LoopMode::Off, 0), Some(1));
        assert_eq!(next_index(3, 2, LoopMode::Off, 0), None);
        assert_eq!(next_index(3, 2, LoopMode::All, 0), Some(0));
        assert_eq!(next_index(3, 1, LoopMode::One, 0), None);
        assert_eq!(previous_index(3, 0, LoopMode::Off, 0), None);
        assert_eq!(previous_index(3, 0, LoopMode::All, 0), Some(2));
        assert_eq!(next_index(0, 0, LoopMode::All, 0), None);
        // 随机永不抽到自己
        for pick in 0..10 {
            assert_ne!(next_index(5, 2, LoopMode::Shuffle, pick), Some(2));
        }
        assert_eq!(next_index(1, 0, LoopMode::Shuffle, 0), None);
    }

    #[test]
    fn previous_restarts_after_three_seconds() {
        assert_eq!(
            previous_action(3, 1, LoopMode::Off, 3001, 0),
            PreviousAction::RestartCurrent
        );
        assert_eq!(
            previous_action(3, 1, LoopMode::Off, 3000, 0),
            PreviousAction::GoTo(0)
        );
    }

    #[test]
    fn resume_and_completion_rules() {
        assert_eq!(resume_start_ms(Some((60_000, false))), 60_000);
        assert_eq!(resume_start_ms(Some((60_000, true))), 0);
        assert_eq!(resume_start_ms(Some((3_000, false))), 0);
        assert_eq!(resume_start_ms(None), 0);
        assert!(is_completed(170_000, 180_000, 0.95));
        assert!(is_completed(95_000, 100_000, 0.95));
        assert!(!is_completed(10_000, 180_000, 0.95));
        assert!(!is_completed(10_000, 0, 0.95));
        // 短音频（bug 18）：30 秒曲目暂停在 5 秒不得判完成；
        // 尾窗 = min(60s, 时长/10) = 3 秒，27 秒起算完成。
        assert!(!is_completed(5_000, 30_000, 0.95));
        assert!(!is_completed(25_000, 30_000, 0.95));
        assert!(is_completed(28_000, 30_000, 0.95));
        // 90 秒：尾窗 9 秒，35 秒（剩 55 秒）不再误判。
        assert!(!is_completed(35_000, 90_000, 0.95));
        assert!(is_completed(82_000, 90_000, 0.95));
        // 长片尾窗仍 60 秒：10 分钟剩 50 秒算完成（比例 0.917 < 0.95）。
        assert!(is_completed(550_000, 600_000, 0.95));
        assert_eq!(progress_ratio(50, 100), 0.5);
        assert_eq!(clamp_seek_ms(-5, 100), 0);
        assert_eq!(clamp_seek_ms(500, 100), 100);
    }

    #[test]
    fn progress_save_and_resume_plans() {
        // 还没播起来不写，避免覆盖已有进度
        assert_eq!(plan_progress_save(0, 0, false, 0.95), None);
        // 正常落盘
        assert_eq!(
            plan_progress_save(60_000, 180_000, false, 0.95),
            Some(ProgressSavePlan { position_ms: 60_000, completed: false })
        );
        // 越界位置钳制；接近结尾判定完成并清零
        assert_eq!(
            plan_progress_save(999_000, 180_000, false, 0.95),
            Some(ProgressSavePlan { position_ms: 0, completed: true })
        );
        // 强制完成（引擎报播完）即使时长未知也清零
        assert_eq!(
            plan_progress_save(60_000, 0, true, 0.95),
            Some(ProgressSavePlan { position_ms: 0, completed: true })
        );
        // 时长未知不误判完成
        assert_eq!(
            plan_progress_save(60_000, 0, false, 0.95),
            Some(ProgressSavePlan { position_ms: 60_000, completed: false })
        );

        let saved = Some((60_000, 180_000, false));
        assert_eq!(plan_resume_start_ms(true, false, saved, 180_000, 0.95), 60_000);
        assert_eq!(plan_resume_start_ms(false, false, saved, 180_000, 0.95), 0);
        assert_eq!(plan_resume_start_ms(true, true, saved, 180_000, 0.95), 0);
        assert_eq!(plan_resume_start_ms(true, false, None, 180_000, 0.95), 0);
        assert_eq!(
            plan_resume_start_ms(true, false, Some((60_000, 180_000, true)), 180_000, 0.95),
            0
        );
        assert_eq!(
            plan_resume_start_ms(true, false, Some((3_000, 180_000, false)), 180_000, 0.95),
            0
        );
        // 接近结尾视为完成，从头
        assert_eq!(
            plan_resume_start_ms(true, false, Some((170_000, 180_000, false)), 180_000, 0.95),
            0
        );
        // 存量时长为 0 时用条目时长校验
        assert_eq!(
            plan_resume_start_ms(true, false, Some((170_000, 0, false)), 180_000, 0.95),
            0
        );

        assert!(!should_flush_for_lifecycle(0));
        for s in 1..=4 {
            assert!(should_flush_for_lifecycle(s));
        }
    }

    #[test]
    fn generation_invalidates_old_seek_correction() {
        let generation = OpenGeneration::new();
        let first = generation.next();
        assert!(generation.is_current(first));
        let second = generation.next();
        assert!(!generation.is_current(first), "切歌后旧代次失效");
        assert!(generation.is_current(second));
        assert_eq!(
            seek_correction(false, false, 180_000, 0, 60_000, 10_000),
            SeekCorrection::Abort
        );
        assert_eq!(
            seek_correction(true, false, 0, 0, 60_000, 10_000),
            SeekCorrection::Wait
        );
        assert_eq!(
            seek_correction(true, false, 180_000, 58_000, 60_000, 10_000),
            SeekCorrection::Hit
        );
        assert_eq!(
            seek_correction(true, false, 180_000, 0, 60_000, 10_000),
            SeekCorrection::Correct
        );
    }

    #[test]
    fn library_rules_basics() {
        assert!(toggle_favorite(false));
        assert!(!toggle_favorite(true));
        let ids = vec!["a".to_string(), "b".to_string()];
        assert!(is_valid_reorder(&ids, &["b".to_string(), "a".to_string()]));
        assert!(!is_valid_reorder(&ids, &["a".to_string(), "a".to_string()]));
        assert!(search_score("son", "Song", None, None).unwrap() > search_score("son", "My Song", None, None).unwrap());
        assert_eq!(search_score("xyz", "Song", Some("Singer"), None), None);
    }

    #[test]
    fn snapshot_merge_and_search_match_rules() {
        assert!(should_apply_snapshot(2000, Some(1000)));
        assert!(!should_apply_snapshot(1000, Some(1000)));
        assert!(should_apply_snapshot(1000, None));
        assert!(!should_apply_snapshot(0, None));
        assert!(!should_apply_snapshot(-5, Some(0)));

        // 多关键词可命中不同字段（与 Dart mediaMatchesQuery 同命中集）
        assert_eq!(
            search_match_score("周杰伦 叶惠美", "晴天", "周杰伦", "叶惠美", "flac", "音乐"),
            Some(60 + 50)
        );
        assert_eq!(search_match_score("晴", "晴天", "", "", "flac", ""), Some(100));
        assert_eq!(search_match_score("flac", "晴天", "", "", "flac", ""), Some(40));
        assert_eq!(search_match_score("不存在", "晴天", "周杰伦", "叶惠美", "flac", "音乐"), None);
        assert_eq!(search_match_score("  ", "晴天", "", "", "", ""), None);
        // 一词未命中整体不匹配
        assert_eq!(search_match_score("周杰伦 不存在", "晴天", "周杰伦", "叶惠美", "flac", ""), None);
    }
}
