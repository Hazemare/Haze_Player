import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../platform/media_store_channel.dart';
import '../platform/storage_channel.dart';

/// 向 mpv 暴露的一个媒体条目。
///
/// 两种来源共用一套 Range 逻辑：
///   1. SAF 文档（[treeUri] + [documentId]）——用户在「浏览文件夹」里导入的目录树；
///   2. content:// URI（[contentUri]）——「发现」扫到的 MediaStore 媒体。
/// 差别只在"怎么读一段字节"，对 mpv 来说都是带长度和 Range 的普通 HTTP 资源。
class _GatewaySource {
  _GatewaySource({
    this.treeUri,
    this.documentId,
    this.contentUri,
    required this.size,
    required this.mime,
  });

  final String? treeUri;
  final String? documentId;
  final String? contentUri;
  final int size;
  final String mime;

  Future<Uint8List> readRange(int offset, int length) {
    final String? content = contentUri;
    if (content != null) {
      return MediaStoreChannel.readRangeUri(
        uri: content,
        offset: offset,
        length: length,
      );
    }
    return StorageChannel.readRange(
      treeUri: treeUri!,
      documentId: documentId!,
      offset: offset,
      length: length,
    );
  }
}

/// 本地 HTTP 网关：把 SAF 里的文件用带 `Content-Length` 与 `Range` 的 HTTP 暴露给 mpv。
///
/// **为什么必须要它。** 上一版是把 SAF 的文件描述符拼成 `fd://N` 交给 mpv，能出声，
/// 但 mpv 面对的是**无长度流**：拿不到 duration，于是进度条两端都是 0:00、拖动无效、
/// 续播也因为没有总长而算不出比例。HTTP 带上长度和 Range 之后，mpv 才能正常 seek。
///
/// 顺带解决的：这套东西本来就是投屏（把 URL 递给电视）与离线下载要用的底座。
///
/// 只监听回环地址，用一次性路径令牌挡住其他 App 的探测。
class LocalGateway {
  LocalGateway._();

  static final LocalGateway instance = LocalGateway._();

  static const int _chunkSize = 256 * 1024;

  HttpServer? _server;
  String _token = '';
  final Map<String, _GatewaySource> _sources = <String, _GatewaySource>{};

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  Future<void> ensureStarted() async {
    if (_server != null) return;
    _token = _randomHex(16);
    // 端口交给系统分配，避免与遗留进程抢固定端口（那类问题排查起来极其痛苦）。
    final HttpServer server =
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0, shared: false);
    _server = server;
    server.listen(_handle, onError: (Object e) => debugPrint('[gateway] 服务端错误：$e'));
    debugPrint('[gateway] 监听 127.0.0.1:${server.port}');
  }

  /// 登记一个 SAF 文件并返回可播放的 URL。
  Future<Uri> register({
    required String treeUri,
    required String documentId,
    required int size,
    required String mime,
  }) async {
    return _publish(_GatewaySource(
      treeUri: treeUri,
      documentId: documentId,
      size: size,
      mime: mime,
    ));
  }

  /// 登记一个 content:// 媒体（「发现」扫出来的本机媒体）。
  ///
  /// [size] 拿不到真实值时传 0：这里会补一次 stat。**这一步不能省**——
  /// 长度是 0 就没有 Content-Length，mpv 又会退化成无长度流，时长和 seek 全失效。
  Future<Uri> registerContentUri({
    required String contentUri,
    required int size,
    required String mime,
  }) async {
    int realSize = size;
    if (realSize <= 0) {
      realSize = await MediaStoreChannel.statUri(contentUri);
    }
    return _publish(_GatewaySource(
      contentUri: contentUri,
      size: realSize,
      mime: mime,
    ));
  }

  Future<Uri> _publish(_GatewaySource source) async {
    await ensureStarted();
    final String id = _randomHex(8);
    _sources[id] = source;
    return Uri.parse('http://127.0.0.1:${_server!.port}/s/$_token/$id');
  }

  void unregisterAll() {
    _sources.clear();
  }

  Future<void> _handle(HttpRequest request) async {
    final List<String> segments = request.uri.pathSegments;
    // /s/<token>/<id>
    if (segments.length != 3 || segments[0] != 's' || segments[1] != _token) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final _GatewaySource? source = _sources[segments[2]];
    if (source == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final HttpResponse response = request.response;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.contentType = ContentType.parse(source.mime);

    final int size = source.size;
    int start = 0;
    int end = size > 0 ? size - 1 : 0;

    final String? rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null) {
      final _ByteRange? range = _ByteRange.parse(rangeHeader, size);
      if (range != null) {
        start = range.start;
        end = range.end;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${size > 0 ? size : '*'}',
        );
      }
    }

    if (size > 0) {
      response.headers.contentLength = end - start + 1;
    }

    debugPrint('[gateway] ${request.method} ${request.uri.pathSegments.last} $start-$end/$size');

    if (request.method == 'HEAD' || size <= 0) {
      await response.close();
      return;
    }

    try {
      int cursor = start;
      while (cursor <= end) {
        final int want = min(_chunkSize, end - cursor + 1);
        final Uint8List bytes = await source.readRange(cursor, want);
        if (bytes.isEmpty) break;
        response.add(bytes);
        await response.flush();
        cursor += bytes.length;
        if (bytes.length < want) break; // 到文件尾了
      }
    } catch (e) {
      debugPrint('[gateway] 读取中断：$e');
    } finally {
      await response.close();
    }
  }

  static String _randomHex(int bytes) {
    final Random random = Random.secure();
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < bytes; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}

class _ByteRange {
  const _ByteRange(this.start, this.end);

  final int start;
  final int end;

  static _ByteRange? parse(String header, int size) {
    final String value = header.trim();
    if (!value.startsWith('bytes=')) return null;
    final String spec = value.substring(6).split(',').first.trim();
    final List<String> parts = spec.split('-');
    if (parts.length != 2) return null;
    try {
      if (parts[0].isEmpty) {
        // 后缀区间：bytes=-N 表示最后 N 字节
        final int suffix = int.parse(parts[1]);
        if (size <= 0) return null;
        return _ByteRange(max(0, size - suffix), size - 1);
      }
      final int start = int.parse(parts[0]);
      final int end = parts[1].isEmpty
          ? (size > 0 ? size - 1 : start)
          : int.parse(parts[1]);
      if (size > 0 && start >= size) return null;
      return _ByteRange(start, size > 0 ? min(end, size - 1) : end);
    } catch (_) {
      return null;
    }
  }
}
