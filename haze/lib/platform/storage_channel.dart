import 'dart:io';

import 'package:flutter/services.dart';

import '../core/media_types.dart';

/// SAF 目录树里的一项（文件或子目录）。
class SafEntry {
  const SafEntry({
    required this.documentId,
    required this.name,
    required this.mime,
    required this.isDir,
    required this.size,
    required this.mtimeMs,
  });

  final String documentId;
  final String name;
  final String mime;
  final bool isDir;
  final int size;
  final int mtimeMs;

  /// 扩展名取法与 [MediaTypes.extensionOf] 共用一份：SAF 条目名与库里的
  /// `path`/`name` 走同一套规则，才不至于同一个文件在两处被识别成两种类型。
  String get ext => MediaTypes.extensionOf(name);

  DateTime get mtime => mtimeMs <= 0
      ? DateTime.fromMillisecondsSinceEpoch(0)
      : DateTime.fromMillisecondsSinceEpoch(mtimeMs);
}

/// 用户选中的目录树。
class PickedTree {
  const PickedTree({required this.uri, required this.name, required this.documentId});

  final String uri;
  final String name;
  final String documentId;

  factory PickedTree.fromMap(Map<Object?, Object?> map) => PickedTree(
        uri: map['uri'] as String,
        name: (map['name'] as String?) ?? '已选目录',
        documentId: (map['documentId'] as String?) ?? '',
      );
}

/// 打开后的文档句柄。
///
/// [fd] 是原生的文件描述符，交给 mpv 通过 `/proc/self/fd/N` 直接读，
/// 既不用把整个文件代理一遍，seek 也由内核处理。用完必须调 [StorageChannel.releaseFd]。
class OpenedDocument {
  const OpenedDocument({required this.fd, required this.size});

  final int fd;
  final int size;

  /// mpv 的 fd 输入协议。注意不是文件路径。
  ///
  /// **不能用 `/proc/self/fd/N`。** 真机实测：分区存储下那个路径会 `errno 13` ——
  /// 内核在解析符号链接时会按真实路径重新打开，等于绕回了被拒绝的存储路径。
  /// `fd://` 是让 mpv 直接复用这个已打开的描述符，不经过路径查找。
  String get playableUri => 'fd://$fd';
}

/// 与 `MainActivity` 里的 SAF 通道对接。
abstract final class StorageChannel {
  static const MethodChannel _channel = MethodChannel('com.hazemare.pureplayer/storage');

  static bool get isSupported => Platform.isAndroid;

  /// 弹出系统目录选择器。用户取消返回 null。
  static Future<PickedTree?> pickDirectory() async {
    final Map<Object?, Object?>? result =
        await _channel.invokeMethod<Map<Object?, Object?>>('pickDirectory');
    if (result == null) return null;
    return PickedTree.fromMap(result);
  }

  /// 列出某个文档节点下的直接子项。递归由调用方自己驱动，
  /// 这样才能在扫描大目录时持续汇报进度并允许取消。
  static Future<List<SafEntry>> listChildren({
    required String treeUri,
    required String documentId,
  }) async {
    final List<Object?>? raw = await _channel.invokeMethod<List<Object?>>('listChildren', {
      'treeUri': treeUri,
      'documentId': documentId,
    });
    if (raw == null) return const <SafEntry>[];
    return raw.whereType<Map<Object?, Object?>>().map((Map<Object?, Object?> m) {
      return SafEntry(
        documentId: m['documentId']! as String,
        name: (m['name'] as String?) ?? '',
        mime: (m['mime'] as String?) ?? '',
        isDir: (m['isDir'] as bool?) ?? false,
        size: (m['size'] as num?)?.toInt() ?? 0,
        mtimeMs: (m['mtime'] as num?)?.toInt() ?? 0,
      );
    }).toList(growable: false);
  }

  /// 打开文档拿到 fd。
  static Future<OpenedDocument> openDocument({
    required String treeUri,
    required String documentId,
  }) async {
    final Map<Object?, Object?>? raw =
        await _channel.invokeMethod<Map<Object?, Object?>>('openDocument', {
      'treeUri': treeUri,
      'documentId': documentId,
    });
    if (raw == null) {
      throw StateError('无法打开文档：$documentId');
    }
    return OpenedDocument(
      fd: (raw['fd']! as num).toInt(),
      size: (raw['size'] as num?)?.toInt() ?? 0,
    );
  }

  /// 从 [offset] 起读 [length] 字节，供本地 HTTP 网关做 Range 响应。
  static Future<Uint8List> readRange({
    required String treeUri,
    required String documentId,
    required int offset,
    required int length,
  }) async {
    final Uint8List? bytes =
        await _channel.invokeMethod<Uint8List>('readRange', <String, Object?>{
      'treeUri': treeUri,
      'documentId': documentId,
      'offset': offset,
      'length': length,
    });
    return bytes ?? Uint8List(0);
  }

  static Future<void> releaseFd(int fd) async {
    await _channel.invokeMethod<void>('releaseFd', <String, Object?>{'fd': fd});
  }

  /// 读文件头 [maxBytes] 字节。
  ///
  /// 标签解析只需要开头一两百 KB。为什么不经 fd 在 Dart 里读：
  /// 分区存储下 `/proc/self/fd/N` 会被内核按真实路径重新打开并拒绝（errno 13），
  /// 所以字节必须由原生侧取出。
  static Future<Uint8List> readHead({
    required String treeUri,
    required String documentId,
    int maxBytes = 262144,
  }) async {
    final Uint8List? bytes = await _channel.invokeMethod<Uint8List>('readHead', <String, Object?>{
      'treeUri': treeUri,
      'documentId': documentId,
      'maxBytes': maxBytes,
    });
    return bytes ?? Uint8List(0);
  }

  static Future<String> treeDisplayName(String treeUri) async {
    final String? name = await _channel.invokeMethod<String>(
      'treeDisplayName',
      <String, Object?>{'treeUri': treeUri},
    );
    return name ?? '已选目录';
  }

  // ---------------------------------------------------------------- 文件操作
  // 重命名/删除/标签写回都需要目录树的可写授权。旧版本导入时只申请了
  // 只读授权，这类树 [treeHasWriteAccess] 为 false，界面要引导用户
  // 重新授权同一文件夹（pickDirectory 现在同时申请读写）。

  /// 该目录树当前是否有持久化的可写授权。
  static Future<bool> treeHasWriteAccess(String treeUri) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'treeHasWriteAccess',
      <String, Object?>{'treeUri': treeUri},
    );
    return ok ?? false;
  }

  /// 文档能力标志（DocumentsContract.Document.COLUMN_FLAGS 原值），
  /// 查不到返回 0。SUPPORTS_WRITE=2、SUPPORTS_DELETE=4、SUPPORTS_RENAME=64。
  static Future<int> documentFlags({
    required String treeUri,
    required String documentId,
  }) async {
    final int? flags = await _channel.invokeMethod<int>(
      'documentFlags',
      <String, Object?>{'treeUri': treeUri, 'documentId': documentId},
    );
    return flags ?? 0;
  }

  /// 重命名文档，返回新的 documentId（外部存储提供方的 docId 含路径，
  /// 重命名后会变；拿不到新 id 时返回入参）。失败抛 PlatformException。
  static Future<String> renameDocument({
    required String treeUri,
    required String documentId,
    required String newName,
  }) async {
    final String? newId = await _channel.invokeMethod<String>(
      'renameDocument',
      <String, Object?>{
        'treeUri': treeUri,
        'documentId': documentId,
        'newName': newName,
      },
    );
    return (newId == null || newId.isEmpty) ? documentId : newId;
  }

  /// 删除文档。返回是否真的删掉；权限不足抛 PlatformException。
  static Future<bool> deleteDocument({
    required String treeUri,
    required String documentId,
  }) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'deleteDocument',
      <String, Object?>{'treeUri': treeUri, 'documentId': documentId},
    );
    return ok ?? false;
  }

  /// 整体覆写文档字节（标签写回用，模式 "wt" 截断后写入）。
  static Future<void> writeDocumentBytes({
    required String treeUri,
    required String documentId,
    required Uint8List bytes,
  }) async {
    await _channel.invokeMethod<void>('writeDocumentBytes', <String, Object?>{
      'treeUri': treeUri,
      'documentId': documentId,
      'bytes': bytes,
    });
  }

  /// SSDP 发现期间持有 Wi-Fi 组播锁（部分机型不开锁收不到组播应答）。
  static Future<void> acquireMulticastLock() async {
    await _channel.invokeMethod<void>('acquireMulticastLock');
  }

  static Future<void> releaseMulticastLock() async {
    await _channel.invokeMethod<void>('releaseMulticastLock');
  }
}
