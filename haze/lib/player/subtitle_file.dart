/// 外挂字幕文件的纯判定：支持哪些扩展名。
///
/// mpv（libass + FFmpeg 解复用）能加载的外挂字幕格式。
/// 文件选择器按这个清单过滤；用户从别的入口塞进来不支持的
/// 扩展名时，加载前先拦下来给一句人话，而不是让 mpv 静默失败。
library;

/// 支持的外挂字幕扩展名（小写、不含点）。
const List<String> externalSubtitleExtensions = <String>[
  'srt',
  'ass',
  'ssa',
  'vtt',
  'sub',
  'sbv',
  'ttml',
  'dfxp',
  'smi',
  'sami',
  'lrc',
];

/// [fileName] 是否是支持的外挂字幕文件（大小写不敏感）。
bool isSupportedSubtitleFile(String fileName) {
  final int dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot == fileName.length - 1) return false;
  return externalSubtitleExtensions
      .contains(fileName.substring(dot + 1).toLowerCase());
}
