/// 媒体来源类型。值会写进数据库，新增时只能往后追加，不要改动已有顺序。
enum SourceKind {
  /// 用户手动选中的本地文件夹（SAF 目录树）。
  localFolder,

  /// WebDAV 服务器。
  webdav,

  /// DLNA / UPnP 媒体服务器（仅作为内容来源）。
  dlna,

  /// 普通 HTTP 目录列表（nginx autoindex、alist 等）。
  httpDir,

  /// SMB / Samba 共享，经由原生插件。
  smb,

  /// 手机媒体库（MediaStore）。条目不是 SAF 文档，而是 content:// URI，
  /// 由「发现」扫描后写入；读写都走 ContentResolver，不需要目录授权。
  device,
}

extension SourceKindLabel on SourceKind {
  String get label => switch (this) {
        SourceKind.localFolder => '本地文件夹',
        SourceKind.webdav => 'WebDAV',
        SourceKind.dlna => 'DLNA',
        SourceKind.httpDir => 'HTTP 目录',
        SourceKind.smb => 'SMB',
        SourceKind.device => '本机媒体',
      };

  bool get isRemote =>
      this != SourceKind.localFolder && this != SourceKind.device;
}

/// 媒体大类。视频与音频在 UI 上完全分开，但共用一张表与同一套播放内核。
enum MediaKind {
  video,
  audio,
}

extension MediaKindLabel on MediaKind {
  String get label => switch (this) {
        MediaKind.video => '视频',
        MediaKind.audio => '音乐',
      };
}

/// 离线下载任务状态（P2 使用）。
enum DownloadState {
  queued,
  downloading,
  paused,
  done,
  failed,
}

/// 播放循环方式。
///
/// 值会按 [name] 写进 SharedPreferences，新增时只能往后追加。
/// 这里的顺序同时也是播放页那颗按钮的点击循环顺序：
/// 顺序播放 → 单曲循环 → 列表循环 → 随机播放。
enum LoopMode {
  /// 顺序播放：放到队尾就停。
  off,

  /// 单曲循环：播完从头再放这一条。
  one,

  /// 列表循环：放到队尾回第一条。
  all,

  /// 随机播放：每次都抽一个不同于当前的条目。
  shuffle,
}

extension LoopModeLabel on LoopMode {
  /// 带"播放"二字的完整说法，用在菜单副标题这类有地方展开的地方。
  String get label => switch (this) {
        LoopMode.off => '顺序播放',
        LoopMode.one => '单曲循环',
        LoopMode.all => '列表循环',
        LoopMode.shuffle => '随机播放',
      };
}
