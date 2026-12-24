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
/// 默认只监听回环地址，用一次性路径令牌挡住其他 App 的探测。
///
/// 投屏时另开一个局域网监听（[registerForCast]）：电视要能回连拉流，
/// 回环地址它够不着。局域网监听只在投屏会话期间存在，停止投屏即关，
/// 且 URL 仍带同一令牌，局域网里别人猜不到路径。
class LocalGateway {
  LocalGateway._();

  static final LocalGateway instance = LocalGateway._();

  static const int _chunkSize = 256 * 1024;

  HttpServer? _server;
  HttpServer? _lanServer;
  String _token = '';
  final Map<String, _GatewaySource> _sources = <String, _GatewaySource>{};

  /// 当前播放源 / 投屏源 id。登记新源时注销旧源（中危 bug 8：
  /// 此前只增不删，旧 URL 在进程生命周期内一直有效）。
  String? _playbackSourceId;
  String? _castSourceId;

  /// 启动中的 Future：并发 ensureStarted 只 bind 一次
  /// （此前竞态下后者覆盖 _token/_server，先返回的 URL 可能 404）。
  Future<void>? _starting;
  Future<void>? _lanStarting;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  /// 已登记源数量（单测与诊断用）。
  int get sourceCount => _sources.length;

  Future<void> ensureStarted() {
    if (_server != null) return Future<void>.value();
    return _starting ??= () async {
      _token = _randomHex(16);
      // 端口交给系统分配，避免与遗留进程抢固定端口（那类问题排查起来极其痛苦）。
      final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4, 0,
          shared: false);
      _server = server;
      server.listen(_handle,
          onError: (Object e) => debugPrint('[gateway] 服务端错误：$e'));
      debugPrint('[gateway] 监听 127.0.0.1:${server.port}');
    }().whenComplete(() => _starting = null);
  }

  Future<void> _ensureLanStarted() {
    if (_lanServer != null) return Future<void>.value();
    return _lanStarting ??= () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: false);
      _lanServer = server;
      server.listen(
        _handle,
        onError: (Object e) => debugPrint('[gateway] 局域网服务端错误：$e'),
      );
      debugPrint('[gateway] 投屏监听 0.0.0.0:${server.port}');
    }().whenComplete(() => _lanStarting = null);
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
    // 切歌登记新源后注销上一个播放源，旧 URL 立即失效。
    final String? old = _playbackSourceId;
    _playbackSourceId = id;
    if (old != null && old != id) _sources.remove(old);
    return Uri.parse('http://127.0.0.1:${_server!.port}/s/$_token/$id');
  }

  /// 注销当前播放源（停止播放时）。投屏源不受影响。
  void unregisterPlayback() {
    final String? old = _playbackSourceId;
    _playbackSourceId = null;
    if (old != null) _sources.remove(old);
  }

  /// 投屏登记：局域网监听 + 带文件名的 URL（部分电视按扩展名判类型）。
  /// [lanIp] 由调用方挑好（见 dlna_protocol.pickLanIpv4）。
  /// 返回 (url, sourceId)，停止投屏时用 [unregisterCast] 注销并关监听。
  Future<(Uri, String)> registerForCast({
    required String lanIp,
    required String fileName,
    required int size,
    required String mime,
    String? treeUri,
    String? documentId,
    String? contentUri,
  }) async {
    await ensureStarted();
    await _ensureLanStarted();
    int realSize = size;
    if (realSize <= 0 && contentUri != null) {
      realSize = await MediaStoreChannel.statUri(contentUri);
    }
    final String id = _randomHex(8);
    _sources[id] = _GatewaySource(
      treeUri: treeUri,
      documentId: documentId,
      contentUri: contentUri,
      size: realSize,
      mime: mime,
    );
    // 新投屏会话注销旧投屏源（播放源不受影响）。
    final String? oldCast = _castSourceId;
    _castSourceId = id;
    if (oldCast != null && oldCast != id) _sources.remove(oldCast);
    final Uri url = Uri.parse(
      'http://$lanIp:${_lanServer!.port}/s/$_token/$id/${Uri.encodeComponent(fileName)}',
    );
    return (url, id);
  }

  /// 停止投屏：注销该源并关闭局域网监听（回环监听不受影响）。
  Future<void> unregisterCast(String sourceId) async {
    _sources.remove(sourceId);
    if (_castSourceId == sourceId) _castSourceId = null;
    final HttpServer? server = _lanServer;
    _lanServer = null;
    await server?.close(force: true);
  }

  void unregisterAll() {
    _sources.clear();
    _playbackSourceId = null;
    _castSourceId = null;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      await _handleInner(request);
    } catch (e) {
      // 任何处理异常都不能让请求挂起：尽力关掉响应。
      debugPrint('[gateway] 请求处理失败：$e');
      try {
        await request.response.close();
      } catch (_) {
        // 响应可能已关闭，忽略。
      }
    }
  }

  Future<void> _handleInner(HttpRequest request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      request.response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      await request.response.close();
      return;
    }
    final List<String> segments = request.uri.pathSegments;
    // /s/<token>/<id>[/<文件名>]（投屏 URL 带文件名给电视判类型）
    if (segments.length < 3 || segments[0] != 's' || segments[1] != _token) {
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
    // DLNA 渲染器靠这两个头确认可 Range 拉流（OP=01 表示支持 seek 字节定位）。
    // 本机 mpv 忽略未知头，加了无副作用。
    response.headers.set(
      'contentFeatures.dlna.org',
      'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000',
    );
    response.headers.set('transferMode.dlna.org', 'Streaming');

    final int size = source.size;
    int start = 0;
    int end = size > 0 ? size - 1 : 0;

    final String? rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null) {
      final ByteRange range = parseByteRange(rangeHeader, size);
      if (range.kind == ByteRangeKind.unsatisfiable) {
        // 非法/越界 Range 回 416（中危 bug 9：此前按 200 全量发送，
        // end<start 还会算出负长度抛错挂起请求）。
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$size',
        );
        response.headers.contentLength = 0;
        await response.close();
        return;
      }
      if (range.kind == ByteRangeKind.range) {
        start = range.start;
        end = range.end;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${size > 0 ? size : '*'}',
        );
      }
      // ignore：Range 头格式不合法，按 RFC 忽略并全量发送。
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

/// Range 解析结果分类。
enum ByteRangeKind {
  /// 合法区间，按 206 返回 [ByteRange.start]..[ByteRange.end]。
  range,

  /// 区间合法但无法满足（越界/end<start/后缀为 0），回 416。
  unsatisfiable,

  /// Range 头格式不合法，按 RFC 忽略并全量发送。
  ignore,
}

class ByteRange {
  const ByteRange(this.kind, this.start, this.end);

  final ByteRangeKind kind;
  final int start;
  final int end;
}

/// 解析单区间 Range 头（多区间只取第一个，与既有行为一致）。
///
/// 中危 bug 9 修复：`bytes=100-50`（end<start）、`bytes=-0`、
/// start>=size 此前或算出负长度抛错挂起、或按 200 全量发送；
/// 现在统一判 unsatisfiable 由调用方回 416。
ByteRange parseByteRange(String header, int size) {
  const ByteRange ignore = ByteRange(ByteRangeKind.ignore, 0, 0);
  const ByteRange unsatisfiable =
      ByteRange(ByteRangeKind.unsatisfiable, 0, 0);
  final String value = header.trim();
  if (!value.startsWith('bytes=')) return ignore;
  final String spec = value.substring(6).split(',').first.trim();
  final List<String> parts = spec.split('-');
  if (parts.length != 2) return ignore;
  final int? first = parts[0].isEmpty ? null : int.tryParse(parts[0]);
  final int? second = parts[1].isEmpty ? null : int.tryParse(parts[1]);
  if (parts[0].isNotEmpty && first == null) return ignore;
  if (parts[1].isNotEmpty && second == null) return ignore;
  if (parts[0].isEmpty && parts[1].isEmpty) return ignore;

  if (parts[0].isEmpty) {
    // 后缀区间：bytes=-N 表示最后 N 字节。
    final int suffix = second!;
    if (suffix <= 0) return unsatisfiable;
    if (size <= 0) return ignore; // 总长未知，无法定位后缀，忽略全量。
    return ByteRange(
        ByteRangeKind.range, max(0, size - suffix), size - 1);
  }
  final int start = first!;
  if (start < 0) return ignore;
  if (size > 0 && start >= size) return unsatisfiable;
  final int end = second ?? (size > 0 ? size - 1 : start);
  if (end < start) return unsatisfiable;
  return ByteRange(
      ByteRangeKind.range, start, size > 0 ? min(end, size - 1) : end);
}

/// 把文本里网关 URL 的令牌段脱敏（中危 bug 8：完整 uri 曾进日志）。
/// `/s/<token>/<id>` → `/s/***/<id>`，其余内容不变。
String redactGatewayToken(String text) {
  return text.replaceAllMapped(
    RegExp(r'/s/[0-9a-fA-F]{16,}/'),
    (Match m) => '/s/***/',
  );
}
