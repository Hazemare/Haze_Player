import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/media_types.dart';
import '../data/db/database.dart';
import '../data/models/media_entry.dart';
import '../domain/enums.dart';

/// 「打开方式」从外部应用带进来的一个媒体文件。
///
/// 原生层（MainActivity）解析 VIEW intent 后经 storage 通道送来：
/// 冷启动存 pending、Dart 用 [ExternalIntentChannel.takeInitial] 取；
/// 热启动直接回调 [ExternalIntentChannel.onExternal]。
class ExternalMediaIntent {
  const ExternalMediaIntent({
    required this.uri,
    required this.name,
    this.mime,
    this.size = 0,
  });

  final String uri;
  final String name;
  final String? mime;
  final int size;

  /// 媒体大类：先看 MIME，再按扩展名兜底；都判不出按音频处理
  /// （播放页音频舞台对视频也能出声，判错代价比崩掉小）。
  MediaKind get kind {
    final String? m = mime;
    if (m != null) {
      if (m.startsWith('video/') || m == 'application/x-matroska') {
        return MediaKind.video;
      }
      if (m.startsWith('audio/') || m == 'application/ogg') {
        return MediaKind.audio;
      }
    }
    return MediaTypes.kindOf(name) ?? MediaTypes.kindOf(uri) ?? MediaKind.audio;
  }

  String get ext => MediaTypes.extensionOf(name).isNotEmpty
      ? MediaTypes.extensionOf(name)
      : MediaTypes.extensionOf(uri);

  /// 转成播放器能直接播的条目。
  ///
  /// 不入库：外部打开是一次性播放，条目标记 [MediaEntry.isExternal]，
  /// 播放控制器据此跳过进度/历史落盘（库里没有这一行，写了会撞外键）。
  /// 播放走 device 源的 content URI 网关路径，file:// 同样能被
  /// ContentResolver 按区间读，网关回源不区分 scheme。
  MediaEntry toEntry() {
    final DateTime now = DateTime.now();
    return MediaEntry(
      item: MediaItem(
        id: 'ext-${uri.hashCode.abs()}',
        libraryId: 'external',
        path: name,
        docId: uri,
        title: MediaTypes.titleOf(name),
        kind: kind,
        ext: ext,
        size: size,
        mtimeMs: now.millisecondsSinceEpoch,
        durationMs: 0,
        width: 0,
        height: 0,
        fingerprint: uri,
        addedAt: now,
      ),
      progress: null,
      libraryName: '外部打开',
      sourceId: 'external',
      sourceKind: SourceKind.device,
      treeUri: '',
      isExternal: true,
    );
  }

  static ExternalMediaIntent? parse(Object? raw) {
    if (raw is! Map) return null;
    final Object? uri = raw['uri'];
    if (uri is! String || uri.isEmpty) return null;
    final Object? name = raw['name'];
    final Object? mime = raw['mime'];
    final Object? size = raw['size'];
    return ExternalMediaIntent(
      uri: uri,
      name: (name is String && name.isNotEmpty) ? name : '外部文件',
      mime: mime is String ? mime : null,
      size: size is num ? size.toInt() : 0,
    );
  }
}

/// 当前是否处于「外部打开」会话：返回键/返回按钮直接退出应用，
/// 而不是回到应用内上一页。正常启动/应用内点开播放时为 false。
///
/// 用 Notifier 而不是 StateProvider：与项目其余 provider 风格一致。
class ExternalLaunchController extends Notifier<bool> {
  @override
  bool build() => false;

  void enter() => state = true;
  void leave() => state = false;
}

final externalLaunchProvider =
    NotifierProvider<ExternalLaunchController, bool>(
  ExternalLaunchController.new,
);

/// 返回行为决策（纯函数，单测锁定）：
/// 外部打开进入 → 退出应用；正常进入 → 回上一页。
enum BackAction { exitApp, popPage }

BackAction backActionFor({required bool externalLaunch}) =>
    externalLaunch ? BackAction.exitApp : BackAction.popPage;

abstract final class ExternalIntentChannel {
  static const MethodChannel _channel =
      MethodChannel('com.hazemare.pureplayer/storage');

  /// 取冷启动带进来的文件（取走即清，原生侧保证不重复）。
  static Future<ExternalMediaIntent?> takeInitial() async {
    try {
      final Object? raw =
          await _channel.invokeMethod<Object?>('getInitialExternalIntent');
      return ExternalMediaIntent.parse(raw);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 热启动回调注册。注意 storage 通道同时被其他模块用，
  /// 这里只处理 onExternalIntent，其余方法名忽略。
  static void listen(void Function(ExternalMediaIntent intent) onExternal) {
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onExternalIntent') {
        final ExternalMediaIntent? intent =
            ExternalMediaIntent.parse(call.arguments);
        if (intent != null) onExternal(intent);
      }
      return null;
    });
  }

  /// 退出应用（finishAndRemoveTask）。外部打开返回时用。
  static Future<void> exitApp() async {
    try {
      await _channel.invokeMethod<bool>('exitApp');
    } on PlatformException {
      await SystemNavigator.pop();
    } on MissingPluginException {
      await SystemNavigator.pop();
    }
  }
}
