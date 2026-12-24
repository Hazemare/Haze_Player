import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/rust_core.dart';
import '../platform/media_store_channel.dart';
import '../platform/storage_channel.dart';
import '../src/rust/api.dart' as rust_api;

/// Rust 本地网关的 Dart 入口（Range HTTP 在 Rust haze-gateway）。
///
/// 字节供数：Rust 网关线程读一段字节时经 FRB StreamSink 发请求，
/// 这里转发已有 Kotlin 通道（SAF `readRange` / content URI
/// `readRangeUri`）再同步交回。每 256KB 一次通道往返，与 Dart
/// 网关同一模型；大码率 seek 吞吐未经真机验收，故设置默认关，
/// 开启后登记失败由调用方回退 Dart `LocalGateway`。
/// DLNA 投屏的局域网监听仍走 Dart 网关，不受影响。
abstract final class RustGateway {
  static StreamSubscription<rust_api.GatewayByteRequest>? _providerSub;
  static String? _currentSourceId;

  /// 确保 Rust 核心已初始化且字节供数订阅就绪。失败抛错，
  /// 调用方回退 Dart 网关。
  static Future<void> _ensureProvider() async {
    if (!await RustCore.ensureInitialized()) {
      throw StateError('Rust 核心初始化失败');
    }
    _providerSub ??= rust_api.gatewayByteRequests().listen(
      _serveByteRequest,
      onError: (Object e) => debugPrint('[gateway] Rust 字节请求流错误：$e'),
    );
  }

  static Future<void> _serveByteRequest(rust_api.GatewayByteRequest req) async {
    try {
      final Uint8List bytes = req.sourceKind == 1
          ? await MediaStoreChannel.readRangeUri(
              uri: req.contentUri,
              offset: req.offset,
              length: req.length,
            )
          : await StorageChannel.readRange(
              treeUri: req.treeUri,
              documentId: req.documentId,
              offset: req.offset,
              length: req.length,
            );
      rust_api.gatewayProvideBytes(
        requestId: req.requestId,
        bytes: bytes,
        error: '',
      );
    } catch (e) {
      // 平台读取失败（权限收回等）：把错误交回 Rust，连接中断，
      // 与 Dart 网关读失败时断开响应同语义。
      rust_api.gatewayProvideBytes(
        requestId: req.requestId,
        bytes: const <int>[],
        error: '$e',
      );
    }
  }

  /// 登记 SAF 文档，返回可播放 URL。登记成功后注销上一个源
  /// （切歌后旧 URL 不再需要，避免源只增不删）。
  static Future<Uri> registerSaf({
    required String treeUri,
    required String documentId,
    required int size,
    required String mime,
  }) async {
    await _ensureProvider();
    final rust_api.GatewayRegistration reg = await rust_api.gatewayRegisterSaf(
      treeUri: treeUri,
      documentId: documentId,
      size: size,
      mime: mime,
    );
    _replaceCurrent(reg.id);
    return Uri.parse(reg.url);
  }

  /// 登记 content:// 媒体（「发现」条目）。[size] 须为真实长度，
  /// 调用方负责 stat 补齐（与 Dart 网关同一要求）。
  static Future<Uri> registerContentUri({
    required String contentUri,
    required int size,
    required String mime,
  }) async {
    await _ensureProvider();
    final rust_api.GatewayRegistration reg = await rust_api
        .gatewayRegisterContentUri(
          contentUri: contentUri,
          size: size,
          mime: mime,
        );
    _replaceCurrent(reg.id);
    return Uri.parse(reg.url);
  }

  static void _replaceCurrent(String newId) {
    final String? old = _currentSourceId;
    _currentSourceId = newId;
    if (old != null && old != newId) {
      unawaited(rust_api.gatewayUnregister(id: old));
    }
  }

  /// 注销当前源（停止播放时）。未初始化时无操作。
  static void unregisterCurrent() {
    final String? old = _currentSourceId;
    _currentSourceId = null;
    if (old != null && RustCore.initialized) {
      unawaited(rust_api.gatewayUnregister(id: old));
    }
  }

  /// 桥接冒烟：返回 Rust 核心版本串。
  static Future<String> coreVersion() async {
    if (!await RustCore.ensureInitialized()) {
      throw StateError('Rust 核心初始化失败');
    }
    return rust_api.rustCoreVersion();
  }
}
