import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/paths.dart';
import '../domain/enums.dart';

/// MediaStore 里的一条媒体记录。
///
/// 刻意不持有 fd 或 File 对象：播放要走本地 HTTP 网关拿 Range，
/// 而 content:// URI 才是分区存储下官方允许的读法。真实路径只用来做文件夹归类与展示
/// （部分设备/部分目录下 `_data` 可能为空，所以它不能是唯一依据）。
@immutable
class DeviceMediaFile {
  const DeviceMediaFile({
    required this.id,
    required this.uri,
    required this.name,
    required this.path,
    required this.size,
    required this.durationMs,
    required this.mime,
    required this.modifiedMs,
    required this.kind,
    this.album,
    this.artist,
  });

  /// MediaStore 的 `_ID`。
  final String id;

  /// `content://media/external/audio/media/<id>`，读写都靠它。
  final String uri;

  /// 显示名，带扩展名。
  final String name;

  /// `_data` 列的绝对路径，可能为空。
  final String path;

  final int size;
  final int durationMs;
  final String mime;
  final int modifiedMs;
  final MediaKind kind;
  final String? album;
  final String? artist;

  /// 扩展名（小写、不含点）。取不到时按 kind 兜底。
  String get ext {
    final int dot = name.lastIndexOf('.');
    if (dot > 0 && dot < name.length - 1) {
      return name.substring(dot + 1).toLowerCase();
    }
    return kind == MediaKind.audio ? 'mp3' : 'mp4';
  }

  /// 不含扩展名的标题。
  String get title {
    final int dot = name.lastIndexOf('.');
    final String base = dot > 0 ? name.substring(0, dot) : name;
    return base.trim().isEmpty ? name : base;
  }

  /// 所在文件夹的绝对路径；没有 _data 时返回空串。
  ///
  /// 与「发现」页分组用的是同一份推导（[HazePath]）：这里若各算一套，
  /// 分组 key 与显示名迟早对不上。
  String get folderPath => HazePath.folderOf(path);

  /// 文件夹显示名。
  String get folderName => HazePath.folderNameOf(folderPath);

  static DeviceMediaFile? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final String uri = (raw['uri'] as String?) ?? '';
    final String id = (raw['id'] as String?) ?? '';
    if (uri.isEmpty || id.isEmpty) return null;
    return DeviceMediaFile(
      id: id,
      uri: uri,
      name: (raw['name'] as String?) ?? id,
      path: (raw['path'] as String?) ?? '',
      size: (raw['size'] as num?)?.toInt() ?? 0,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      mime: (raw['mime'] as String?) ?? '',
      // MediaStore date_modified 是 Unix 秒，列名 mtimeMs 是毫秒：
      // 入口处统一换算（低危 bug 17），库里与 SAF 的毫秒 mtime 可比。
      modifiedMs: ((raw['dateModified'] as num?)?.toInt() ?? 0) * 1000,
      kind: (raw['kind'] as String?) == 'video'
          ? MediaKind.video
          : MediaKind.audio,
      album: _blankToNull(raw['album'] as String?),
      artist: _blankToNull(raw['artist'] as String?),
    );
  }

  static String? _blankToNull(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    // 有些 MediaStore 会把"未知"写成 <unknown>，别把它当专辑名显示。
    if (trimmed.isEmpty || trimmed == '<unknown>') return null;
    return trimmed;
  }
}

/// 复用 Storage 通道（同一个 MethodChannel 名，注册在 MainActivity 里）。
///
/// 新增的三个方法都是围绕 content:// URI 的：
/// `queryMediaStore` 出清单、`readRangeUri` 给网关回源、`statUri` 补文件长度。
abstract final class MediaStoreChannel {
  static const MethodChannel _channel = MethodChannel(
    'com.hazemare.pureplayer/storage',
  );

  /// 扫出本机全部音频或视频。失败时抛 [PlatformException]，由调用方决定怎么提示。
  static Future<List<DeviceMediaFile>> query(MediaKind kind) async {
    final List<Object?>? rows = await _channel.invokeMethod<List<Object?>>(
      'queryMediaStore',
      <String, Object?>{'kind': kind == MediaKind.audio ? 'audio' : 'video'},
    );
    if (rows == null) return const <DeviceMediaFile>[];
    return <DeviceMediaFile>[
      for (final Object? row in rows)
        if (DeviceMediaFile.fromMap(row) case final DeviceMediaFile file) file,
    ];
  }

  /// 按 content URI 读一段字节。
  static Future<Uint8List> readRangeUri({
    required String uri,
    required int offset,
    required int length,
  }) async {
    final Uint8List? bytes = await _channel.invokeMethod<Uint8List>(
      'readRangeUri',
      <String, Object?>{'uri': uri, 'offset': offset, 'length': length},
    );
    return bytes ?? Uint8List(0);
  }

  /// content URI 的文件长度。MediaStore 的 `_size` 是 0 时用它补。
  static Future<int> statUri(String uri) async {
    final int? size = await _channel.invokeMethod<int>(
      'statUri',
      <String, Object?>{'uri': uri},
    );
    return size ?? 0;
  }

  // ---------------------------------------------------------------- 文件操作
  // MediaStore 条目不是本应用创建的时，改名/删除/写回都要用户授权：
  // API 30+ 走 MediaStore.createWriteRequest/createDeleteRequest 系统弹窗，
  // 用户拒绝时返回 false（不是异常），界面据此提示「未授权，未做任何修改」。

  /// 重命名 MediaStore 条目（改 DISPLAY_NAME）。用户拒绝授权返回 false。
  static Future<bool> renameUri({
    required String uri,
    required String newName,
  }) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'renameMediaStore',
      <String, Object?>{'uri': uri, 'newName': newName},
    );
    return ok ?? false;
  }

  /// 删除 MediaStore 条目。用户拒绝授权返回 false。
  static Future<bool> deleteUri(String uri) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'deleteMediaStore',
      <String, Object?>{'uri': uri},
    );
    return ok ?? false;
  }

  /// 整体覆写 MediaStore 条目字节（标签写回）。用户拒绝授权返回 false。
  static Future<bool> writeUriBytes({
    required String uri,
    required Uint8List bytes,
  }) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'writeMediaStoreBytes',
      <String, Object?>{'uri': uri, 'bytes': bytes},
    );
    return ok ?? false;
  }
}
