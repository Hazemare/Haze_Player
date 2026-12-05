import '../domain/enums.dart';

/// 按扩展名识别媒体类型。
///
/// 为什么不用 MIME：SAF 对不认识的文件一律给 `application/octet-stream`，
/// 而 Windows 共享与 DLNA 返回的 MIME 又常常和实际内容不符。扩展名是这里唯一
/// 稳定且便宜的判据；真正准确的编码信息由 mpv 在打开时给出。
abstract final class MediaTypes {
  static const Set<String> video = <String>{
    'mp4', 'm4v', 'mkv', 'avi', 'mov', 'wmv', 'flv', 'f4v',
    'ts', 'm2ts', 'mts', 'webm', '3gp', '3g2', 'ogv',
    'rm', 'rmvb', 'asf', 'mpg', 'mpeg', 'mpe', 'vob', 'divx', 'mxf',
  };

  static const Set<String> audio = <String>{
    'mp3', 'flac', 'aac', 'm4a', 'm4b', 'ogg', 'oga', 'opus',
    'wav', 'wma', 'ape', 'alac', 'aiff', 'aif', 'mka', 'mp2',
    'ac3', 'dts', 'amr', 'mid', 'midi', 'wv', 'tta',
  };

  static const Set<String> subtitle = <String>{
    'srt', 'ass', 'ssa', 'vtt', 'sub', 'idx', 'sup', 'smi', 'ttml',
  };

  /// 从文件名或路径推断媒体大类；不是媒体则返回 null。
  static MediaKind? kindOf(String nameOrPath) {
    final String ext = extensionOf(nameOrPath);
    if (video.contains(ext)) return MediaKind.video;
    if (audio.contains(ext)) return MediaKind.audio;
    return null;
  }

  static bool isSubtitle(String nameOrPath) => subtitle.contains(extensionOf(nameOrPath));

  static String extensionOf(String nameOrPath) {
    final String base = nameOrPath.split('/').last.split(r'\').last;
    final int i = base.lastIndexOf('.');
    if (i <= 0 || i == base.length - 1) return '';
    return base.substring(i + 1).toLowerCase();
  }

  /// 去掉扩展名，作为标题的默认值。
  static String titleOf(String nameOrPath) {
    final String base = nameOrPath.split('/').last.split(r'\').last;
    final int i = base.lastIndexOf('.');
    if (i <= 0) return base;
    return base.substring(0, i);
  }

  /// 常见扩展名对应的 MIME，投屏时的 DIDL-Lite 元数据要用。
  static String mimeFor(String ext) {
    switch (ext) {
      case 'mp4':
      case 'm4v':
        return 'video/mp4';
      case 'mkv':
        return 'video/x-matroska';
      case 'avi':
        return 'video/x-msvideo';
      case 'webm':
        return 'video/webm';
      case 'mov':
        return 'video/quicktime';
      case 'ts':
      case 'm2ts':
        return 'video/mp2t';
      case 'mp3':
        return 'audio/mpeg';
      case 'flac':
        return 'audio/flac';
      case 'm4a':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'ogg':
      case 'oga':
        return 'audio/ogg';
      case 'opus':
        return 'audio/opus';
      case 'wav':
        return 'audio/wav';
      default:
        return 'application/octet-stream';
    }
  }
}
