import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/media_types.dart';
import '../data/models/media_entry.dart';
import '../domain/entry_edit.dart';
import '../domain/enums.dart';
import '../gateway/local_gateway.dart';
import '../platform/storage_channel.dart';
import 'dlna_protocol.dart';

/// DLNA 投屏：SSDP 发现 MediaRenderer，把本地网关的局域网 URL
/// 经 AVTransport 推给电视/盒子播放。
///
/// 权限现状：Manifest 已有 INTERNET / ACCESS_NETWORK_STATE /
/// ACCESS_WIFI_STATE / CHANGE_WIFI_MULTICAST_STATE（为 DLNA 预留），
/// 都是普通权限，不新增敏感权限、不弹运行时授权。
///
/// Chromecast 不在此列：它需要 Google Cast SDK（GMS 服务 +
/// Cast 应用注册），与 DLNA 是两套协议，本版未接入，
/// 界面与报告如实标注，不假装支持。
abstract final class DlnaDiscovery {
  /// 发现局域网内的渲染器。[timeout] 内收集 SSDP 应答，
  /// 再逐个拉设备描述确认有 AVTransport。
  static Future<List<DlnaRenderer>> discover({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final Map<String, SsdpResponse> found = <String, SsdpResponse>{};
    RawDatagramSocket? socket;
    try {
      await StorageChannel.acquireMulticastLock();
    } catch (_) {
      // 非 Android/通道不可用时继续：部分环境无锁也能收到应答。
    }
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      final InternetAddress group =
          InternetAddress(ssdpMulticastAddress);
      final List<int> payload = utf8.encode(buildSsdpSearch());
      // 发两遍：UDP 无重传，电视休眠唤醒慢时第一遍常丢。
      socket.send(payload, group, ssdpPort);
      Timer(const Duration(milliseconds: 700), () {
        try {
          socket?.send(payload, group, ssdpPort);
        } catch (_) {}
      });
      final Completer<void> done = Completer<void>();
      final StreamSubscription<RawSocketEvent> sub =
          socket.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        Datagram? dg;
        while ((dg = socket!.receive()) != null) {
          final SsdpResponse? resp =
              parseSsdpResponse(utf8.decode(dg!.data, allowMalformed: true));
          if (resp != null) {
            found[resp.location.toString()] = resp;
          }
        }
      });
      await Future<void>.delayed(timeout);
      await sub.cancel();
      if (!done.isCompleted) done.complete();
    } finally {
      socket?.close();
      try {
        await StorageChannel.releaseMulticastLock();
      } catch (_) {}
    }

    final List<DlnaRenderer> renderers = <DlnaRenderer>[];
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      for (final SsdpResponse resp in found.values) {
        try {
          final HttpClientRequest req = await client.getUrl(resp.location);
          final HttpClientResponse res = await req.close();
          if (res.statusCode != 200) continue;
          final String xml = await res.transform(utf8.decoder).join();
          final DlnaRenderer? renderer =
              parseDeviceDescription(xml, resp.location);
          if (renderer != null && !renderers.contains(renderer)) {
            renderers.add(renderer);
          }
        } catch (e) {
          debugPrint('[dlna] 设备描述拉取失败 ${resp.location}：$e');
        }
      }
    } finally {
      client.close(force: true);
    }
    renderers.sort(
      (DlnaRenderer a, DlnaRenderer b) => a.name.compareTo(b.name),
    );
    return renderers;
  }

  /// 本机局域网 IPv4（电视回连拉流用），没有返回 null。
  static Future<String?> lanIp() async {
    try {
      final List<NetworkInterface> interfaces =
          await NetworkInterface.list(type: InternetAddressType.IPv4);
      return pickLanIpv4(<String>[
        for (final NetworkInterface i in interfaces)
          for (final InternetAddress a in i.addresses) a.address,
      ]);
    } catch (_) {
      return null;
    }
  }
}

/// 一次投屏会话的状态（给界面画控制条）。
@immutable
class CastState {
  const CastState({
    this.renderer,
    this.entry,
    this.playing = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.busy = false,
    this.error,
  });

  final DlnaRenderer? renderer;
  final MediaEntry? entry;
  final bool playing;
  final Duration position;
  final Duration duration;
  final bool busy;
  final String? error;

  bool get active => renderer != null && entry != null;

  CastState copyWith({
    DlnaRenderer? renderer,
    MediaEntry? entry,
    bool? playing,
    Duration? position,
    Duration? duration,
    bool? busy,
    String? error,
    bool clearError = false,
  }) {
    return CastState(
      renderer: renderer ?? this.renderer,
      entry: entry ?? this.entry,
      playing: playing ?? this.playing,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// 投屏会话控制器：推送/播放/暂停/停止/拖动 + 位置轮询。
///
/// 本机播放与投屏互斥由界面层处理（开始投屏先暂停本机），
/// 这里只管远端。停止投屏会注销网关局域网监听，URL 立即失效。
class CastController extends Notifier<CastState> {
  Timer? _pollTimer;
  String? _gatewaySourceId;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5);

  @override
  CastState build() {
    ref.onDispose(() {
      _pollTimer?.cancel();
      _client.close(force: true);
    });
    return const CastState();
  }

  Future<void> start(DlnaRenderer renderer, MediaEntry entry) async {
    if (entry.isExternal ||
        (entry.sourceKind != SourceKind.localFolder &&
            entry.sourceKind != SourceKind.device)) {
      state = state.copyWith(error: '该来源暂不支持投屏');
      return;
    }
    final String? docId = entry.item.docId;
    if (docId == null || docId.isEmpty) {
      state = state.copyWith(error: '条目缺少文件句柄，无法投屏');
      return;
    }
    state = state.copyWith(busy: true, clearError: true);
    try {
      final String? ip = await DlnaDiscovery.lanIp();
      if (ip == null) {
        throw StateError('未连上局域网（Wi-Fi），无法投屏');
      }
      await _teardownGateway();
      final String fileName = entryFileName(
        path: entry.item.path,
        title: entry.title,
        ext: entry.ext,
      );
      final (Uri url, String sourceId) =
          await LocalGateway.instance.registerForCast(
        lanIp: ip,
        fileName: fileName,
        size: entry.sizeBytes,
        mime: MediaTypes.mimeFor(entry.ext),
        treeUri:
            entry.sourceKind == SourceKind.localFolder ? entry.treeUri : null,
        documentId:
            entry.sourceKind == SourceKind.localFolder ? docId : null,
        contentUri: entry.sourceKind == SourceKind.device ? docId : null,
      );
      _gatewaySourceId = sourceId;
      await _soap(
        renderer,
        AvTransportAction.setUri,
        buildSetUriEnvelope(
          url: url.toString(),
          title: entry.title,
          mime: MediaTypes.mimeFor(entry.ext),
          isVideo: entry.kind == MediaKind.video,
          artist: entry.artistName,
          album: entry.item.album ?? '',
        ),
      );
      await _soap(renderer, AvTransportAction.play, buildPlayEnvelope());
      state = CastState(
        renderer: renderer,
        entry: entry,
        playing: true,
        duration: entry.duration,
      );
      _startPolling();
    } catch (e) {
      await _teardownGateway();
      state = state.copyWith(busy: false, error: '投屏失败：$e');
    }
  }

  Future<void> togglePlay() async {
    final DlnaRenderer? renderer = state.renderer;
    if (renderer == null) return;
    try {
      if (state.playing) {
        await _soap(renderer, AvTransportAction.pause, buildPauseEnvelope());
        state = state.copyWith(playing: false);
      } else {
        await _soap(renderer, AvTransportAction.play, buildPlayEnvelope());
        state = state.copyWith(playing: true);
      }
    } catch (e) {
      state = state.copyWith(error: '控制失败：$e');
    }
  }

  Future<void> seek(Duration target) async {
    final DlnaRenderer? renderer = state.renderer;
    if (renderer == null) return;
    try {
      await _soap(
        renderer,
        AvTransportAction.seek,
        buildSeekEnvelope(target),
      );
      state = state.copyWith(position: target);
    } catch (e) {
      state = state.copyWith(error: '拖动失败（设备可能不支持）：$e');
    }
  }

  /// 停止投屏：通知设备停、关网关局域网监听、清状态。
  Future<void> stop() async {
    final DlnaRenderer? renderer = state.renderer;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (renderer != null) {
      try {
        await _soap(renderer, AvTransportAction.stop, buildStopEnvelope());
      } catch (_) {
        // 设备已关机/断网时停不掉也无妨，本地清理照常。
      }
    }
    await _teardownGateway();
    state = const CastState();
  }

  Future<void> _teardownGateway() async {
    final String? id = _gatewaySourceId;
    _gatewaySourceId = null;
    if (id != null) await LocalGateway.instance.unregisterCast(id);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final DlnaRenderer? renderer = state.renderer;
      if (renderer == null) return;
      try {
        final String posXml = await _soap(
          renderer,
          AvTransportAction.getPositionInfo,
          buildGetPositionEnvelope(),
        );
        final DlnaPosition pos = parsePositionInfo(posXml);
        final String stateXml = await _soap(
          renderer,
          AvTransportAction.getTransportInfo,
          buildGetTransportEnvelope(),
        );
        final String transport = parseTransportState(stateXml);
        if (!state.active) return;
        state = state.copyWith(
          position: pos.position ?? state.position,
          duration: (pos.duration != null && pos.duration! > Duration.zero)
              ? pos.duration
              : state.duration,
          playing: transport == 'PLAYING' || transport == 'TRANSITIONING'
              ? true
              : (transport.isEmpty ? state.playing : false),
        );
      } catch (_) {
        // 轮询失败不打扰用户，下个周期再试；设备真掉线时控制操作会报错。
      }
    });
  }

  Future<String> _soap(
    DlnaRenderer renderer,
    AvTransportAction action,
    String envelope,
  ) async {
    final HttpClientRequest req =
        await _client.postUrl(renderer.controlUrl);
    req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"');
    req.headers.set('SOAPACTION', action.soapAction);
    final List<int> bytes = utf8.encode(envelope);
    req.contentLength = bytes.length;
    req.add(bytes);
    final HttpClientResponse res = await req.close();
    final String body = await res.transform(utf8.decoder).join();
    final String? fault = parseSoapFault(body);
    if (res.statusCode != 200 || fault != null) {
      throw StateError(fault ?? '设备返回 HTTP ${res.statusCode}');
    }
    return body;
  }
}

final castControllerProvider =
    NotifierProvider<CastController, CastState>(CastController.new);
