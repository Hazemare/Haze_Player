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
}

extension SourceKindLabel on SourceKind {
  String get label => switch (this) {
        SourceKind.localFolder => '本地文件夹',
        SourceKind.webdav => 'WebDAV',
        SourceKind.dlna => 'DLNA',
        SourceKind.httpDir => 'HTTP 目录',
        SourceKind.smb => 'SMB',
      };

  bool get isRemote => this != SourceKind.localFolder;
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
