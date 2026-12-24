import '../core/media_types.dart';
import 'enums.dart';

/// 条目元数据编辑草稿（纯数据 + 校验，不碰数据库/文件）。
///
/// 字段语义与 `media_items` 表一致：空字符串表示「清空该字段」，
/// [year]/[trackNo]/[discNo] 为 null 表示清空。标题不允许为空——
/// 列表与播放页都靠它识别条目，空标题只会制造无名条目。
class MetadataDraft {
  const MetadataDraft({
    required this.title,
    this.artist = '',
    this.album = '',
    this.genre = '',
    this.year,
    this.trackNo,
    this.discNo,
  });

  final String title;
  final String artist;
  final String album;
  final String genre;
  final int? year;
  final int? trackNo;
  final int? discNo;

  /// 归一化：去首尾空白。写库与写文件标签都用归一后的值，
  /// 避免「库里是 A、文件里是 A␣」这种对不上的状态。
  MetadataDraft normalized() => MetadataDraft(
        title: title.trim(),
        artist: artist.trim(),
        album: album.trim(),
        genre: genre.trim(),
        year: year,
        trackNo: trackNo,
        discNo: discNo,
      );

  /// 校验不通过返回人话原因，通过返回 null。
  String? validate() {
    final MetadataDraft d = normalized();
    if (d.title.isEmpty) return '标题不能为空';
    if (d.title.length > 200) return '标题太长（最多 200 字）';
    for (final (String label, String value) in <(String, String)>[
      ('艺人', d.artist),
      ('专辑', d.album),
      ('流派', d.genre),
    ]) {
      if (value.length > 200) return '$label太长（最多 200 字）';
    }
    if (d.year != null && (d.year! < 1000 || d.year! > 2100)) {
      return '年份应在 1000–2100 之间';
    }
    if (d.trackNo != null && (d.trackNo! < 1 || d.trackNo! > 9999)) {
      return '音轨号应在 1–9999 之间';
    }
    if (d.discNo != null && (d.discNo! < 1 || d.discNo! > 999)) {
      return '碟号应在 1–999 之间';
    }
    return null;
  }

  /// 从表单文本解析数字字段：空串 = 清空（null），非数字返回哨兵 -1
  /// 交给 [validate] 报错，而不是在解析层抛异常。
  static int? parseOptionalInt(String raw) {
    final String text = raw.trim();
    if (text.isEmpty) return null;
    return int.tryParse(text) ?? -1;
  }
}

/// 文件标签可写回的音频容器（audio_metadata_reader 的 writer 覆盖面）：
/// ID3（mp3）、FLAC/Vorbis、MP4（m4a 等）、RIFF（wav）、APE。
/// OGG 只有 FLAC 容器 writer，裸 OGG Vorbis 写不了；视频容器一律不写，
/// 界面据此如实说明「只改库内」。
bool tagWriteSupported(String ext) =>
    const <String>{'mp3', 'flac', 'm4a', 'm4b', 'mp4', 'wav', 'ape', 'aif', 'aiff'}
        .contains(ext.toLowerCase());

/// 标签写回的体积上限：写回要把整个文件拷进临时文件改标签再整体写回，
/// 太大的文件内存与耗时都不划算，超限时只改库内并如实提示。
const int tagWriteMaxBytes = 128 * 1024 * 1024;

/// 重命名校验：只改文件名本身，不允许路径分隔符与系统保留字符，
/// 扩展名必须保持不变（改扩展名等于改类型识别与播放路径，
/// 那是另一个功能，不在重命名里偷偷做）。
String? validateRename({
  required String oldName,
  required String newName,
}) {
  final String name = newName.trim();
  if (name.isEmpty) return '文件名不能为空';
  if (name == oldName) return '新文件名与原来相同';
  if (name.length > 200) return '文件名太长（最多 200 字）';
  if (name.contains('/') || name.contains(r'\')) return '文件名不能包含路径分隔符';
  if (RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(name)) {
    return '文件名包含系统不允许的字符';
  }
  if (name.startsWith('.')) return '文件名不能以点开头';
  final String oldExt = MediaTypes.extensionOf(oldName);
  final String newExt = MediaTypes.extensionOf(name);
  if (oldExt.isNotEmpty && newExt != oldExt) {
    return '扩展名必须保持 .$oldExt 不变';
  }
  if (MediaTypes.titleOf(name).trim().isEmpty) return '文件名不能为空';
  return null;
}

/// 条目当前显示的文件名：SAF 条目取相对路径末段，
/// MediaStore 条目取真实路径末段，路径为空时用标题+扩展名兜底。
String entryFileName({
  required String path,
  required String title,
  required String ext,
}) {
  final String base = path.split('/').last.split(r'\').last.trim();
  if (base.isNotEmpty && base.contains('.')) return base;
  return ext.isEmpty ? title : '$title.$ext';
}

/// 重命名后标题是否跟随：标题原本就是旧文件名（扫描时从文件名派生）
/// 才跟随新文件名；用户改过/标签里来的标题不动，避免重命名冲掉标签标题。
String titleAfterRename({
  required String currentTitle,
  required String oldName,
  required String newName,
}) {
  if (currentTitle.trim() == MediaTypes.titleOf(oldName).trim()) {
    return MediaTypes.titleOf(newName);
  }
  return currentTitle;
}

/// SAF 条目重命名后的新相对路径：只换末段，目录部分不变。
String renamedRelativePath(String path, String newName) {
  final int slash = path.lastIndexOf('/');
  if (slash < 0) return newName;
  return '${path.substring(0, slash + 1)}$newName';
}

/// 条目来源是否支持源文件操作（重命名/删除）。
/// 远程源（WebDAV/DLNA/SMB/HTTP）本版没有写通道，如实禁用。
bool sourceFileOpsSupported(SourceKind kind) =>
    kind == SourceKind.localFolder || kind == SourceKind.device;
