import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/format.dart';
import '../core/media_types.dart';
import '../data/db/database.dart';
import '../data/models/media_entry.dart';
import '../data/prefs/settings.dart';
import '../data/repo/progress_repo.dart';
import '../domain/enums.dart';
import '../gateway/local_gateway.dart';
import '../platform/media_store_channel.dart';
import 'equalizer.dart';
import 'haze_audio_handler.dart';
import 'player_engine.dart';

final engineProvider = Provider<PlayerEngine>((Ref ref) {
  final PlayerEngine engine = PlayerEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

@immutable
class PlaybackState {
  const PlaybackState({
    this.current,
    this.queue = const <MediaEntry>[],
    this.index = 0,
    this.playing = false,
    this.buffering = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.rate = 1.0,
    this.error,
    this.sleepRemaining,
    this.rateBoost = false,
  });

  final MediaEntry? current;
  final List<MediaEntry> queue;
  final int index;
  final bool playing;
  final bool buffering;
  final Duration position;
  final Duration duration;
  final double rate;
  final String? error;

  /// 睡眠定时剩余时间；null 表示未开启。
  final Duration? sleepRemaining;

  /// 长按临时加速中。
  final bool rateBoost;

  bool get hasMedia => current != null;
  bool get canNext => index + 1 < queue.length;
  bool get canPrevious => index > 0;

  /// 播放比例。与 [MediaEntry.progressRatio] 同一套边界（总长为 0 → 0）。
  double get progressRatio => clampProgress(position, duration);

  PlaybackState copyWith({
    MediaEntry? current,
    List<MediaEntry>? queue,
    int? index,
    bool? playing,
    bool? buffering,
    Duration? position,
    Duration? duration,
    double? rate,
    String? error,
    Duration? sleepRemaining,
    bool? rateBoost,
    bool clearError = false,
    bool clearSleep = false,
  }) {
    return PlaybackState(
      current: current ?? this.current,
      queue: queue ?? this.queue,
      index: index ?? this.index,
      playing: playing ?? this.playing,
      buffering: buffering ?? this.buffering,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      rate: rate ?? this.rate,
      error: clearError ? null : (error ?? this.error),
      sleepRemaining: clearSleep ? null : (sleepRemaining ?? this.sleepRemaining),
      rateBoost: rateBoost ?? this.rateBoost,
    );
  }
}

/// 播放业务逻辑：队列、续播、进度落库、倍速、睡眠定时。
///
/// 刻意把 mpv 相关的东西全部压在 [PlayerEngine] 后面：这里只处理"该播什么、
/// 从哪开始、播完存哪"，将来若要换内核或加投屏，这一层不用动。
class PlaybackController extends Notifier<PlaybackState>
    implements HazePlaybackBridge {
  late final PlayerEngine _engine;
  Timer? _progressTimer;
  Timer? _sleepTimer;
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];
  double _rateBeforeBoost = 1.0;

  /// 随机播放用的随机源。放在控制器里而不是每次现造，省得同一毫秒内连续点两次
  /// 「下一首」抽到同一个下标。
  final math.Random _random = math.Random();

  /// 正在打开新条目。这段时间忽略引擎推来的位置事件，避免上一段的位置串进来。
  bool _opening = false;

  /// 媒体会话。可能为空（系统不给前台服务时降级），所有调用都要容忍。
  HazeAudioHandler? _audio;

  /// 通知权限只问一次，别每次播放都弹。
  static bool _askedNotificationPermission = false;

  PlayerEngine get engine => _engine;

  @override
  PlaybackState build() {
    _engine = ref.watch(engineProvider);

    // **默认倍速只在构建时应用这一次，之后不再按曲重置。**
    // mpv 的 speed 属性在 loadfile 之间是保留的，所以"这次会话里调好的倍速"会
    // 自然跟着下一首歌走。反过来，每次 open 都写一遍 settings.defaultRate，就会把
    // 用户刚拖好的倍速冲掉——"换歌时倍速自己变回 1.0×"就是这么来的。
    // 想改启动倍速，只能在倍速弹层里确认（那时才回写 settings.defaultRate）。
    unawaited(_engine.setRate(ref.read(settingsProvider).defaultRate));

    _audio = ref.watch(audioHandlerProvider);
    // 把系统来的命令（通知栏、锁屏、耳机线控）接到本控制器上。
    _audio?.attach(this);

    _subs.add(_engine.playingStream.listen((bool v) {
      state = state.copyWith(playing: v);
      _publishAudio();
      if (!v) {
        unawaited(flushProgress());
      }
    }));
    _subs.add(_engine.bufferingStream.listen((bool v) {
      state = state.copyWith(buffering: v);
      _publishAudio();
    }));
    _subs.add(_engine.positionStream.listen((Duration v) {
      // 换媒体的过程中，引擎流里还带着上一段的位置。放进来就会把进度条
      // 直接甩到上一首的末尾（实测显示过 1:32:47，而实际续播点是 23:09）。
      if (_opening) return;
      state = state.copyWith(position: v);
      // 这里**不**推媒体会话：位置每 200 毫秒变一次，推给系统只是白耗电，
      // 系统会按 playbackState.speed 从 updatePosition 自己往前推。
    }));
    _subs.add(_engine.durationStream.listen((Duration v) {
      if (v > Duration.zero) state = state.copyWith(duration: v);
    }));
    _subs.add(_engine.rateStream.listen((double v) {
      state = state.copyWith(rate: v);
      _publishAudio();
    }));
    _subs.add(_engine.completedStream.listen((bool done) {
      if (done) {
        unawaited(_onCompleted());
      }
    }));
    _subs.add(_engine.errors.listen((String message) {
      state = state.copyWith(error: message);
    }));

    ref.onDispose(() {
      for (final StreamSubscription<dynamic> s in _subs) {
        unawaited(s.cancel());
      }
      _progressTimer?.cancel();
      _sleepTimer?.cancel();
    });

    return const PlaybackState();
  }

  // ------------------------------------------------------------ 媒体会话

  /// 把当前条目与播放状态推给系统。切歌、播放/暂停、拖动、倍速时调。
  void _publishAudio({bool completed = false}) {
    final HazeAudioHandler? audio = _audio;
    if (audio == null) return;
    final MediaEntry? entry = state.current;
    if (entry == null) {
      audio.publishIdle();
      return;
    }
    audio.publishItem(entry);
    audio.publishState(
      playing: state.playing,
      position: state.position,
      speed: state.rate,
      buffering: state.buffering,
      completed: completed,
    );
  }

  /// Android 13+ 没有通知权限就没有媒体通知，顺手问一次。
  Future<void> _ensureNotificationPermission() async {
    if (_askedNotificationPermission || _audio == null) return;
    _askedNotificationPermission = true;
    try {
      await Permission.notification.request();
    } catch (e) {
      debugPrint('[audio] 通知权限申请失败：$e');
    }
  }

  // 系统 → 应用（通知栏按钮、锁屏、耳机线控、蓝牙）
  @override
  Future<void> bridgePlay() => resume();

  @override
  Future<void> bridgePause() => pause();

  @override
  Future<void> bridgeSeek(Duration to) => seek(to);

  @override
  Future<void> bridgeNext() => next();

  @override
  Future<void> bridgePrevious() => previous();

  @override
  Future<void> bridgeStop() => stopAndClear();

  // ------------------------------------------------------------ 播放控制

  /// 播放单个条目。传入 [queue] 时会替换整个队列，用于"从列表里点开某一条"。
  Future<void> playEntry(MediaEntry entry, {List<MediaEntry>? queue}) async {
    unawaited(_ensureNotificationPermission());
    final List<MediaEntry> nextQueue = queue ?? <MediaEntry>[entry];
    int index = nextQueue.indexWhere((MediaEntry e) => e.id == entry.id);
    if (index < 0) {
      index = 0;
    }

    state = state.copyWith(
      current: entry,
      queue: nextQueue,
      index: index,
      position: Duration.zero,
      duration: entry.duration,
      clearError: true,
    );

    await _openAndPlay(entry);
  }

  Future<void> _openAndPlay(MediaEntry entry) async {
    final AppSettings settings = ref.read(settingsProvider);
    final ProgressRepository progressRepo = ref.read(progressRepositoryProvider);

    _opening = true;
    try {
      final PlayableTarget target = await _resolveTarget(entry);

      Duration startAt = Duration.zero;
      if (settings.autoResume) {
        final ProgressEntrySnapshot? saved = await _savedProgress(entry.id);
        if (saved != null && !saved.completed && saved.position > const Duration(seconds: 3)) {
          startAt = saved.position;
        }
      }

      await _engine.open(target, startAt: startAt, autoPlay: true);
      _opening = false;
      // 均衡器挂在 mpv 的 `af` 上，属于"跟着当前文件走"的状态：loadfile 之后
      // 旧滤镜链就没了，所以每打开一条都要按设置里记住的那一档重挂一次。
      // 「自定义」的 10 段也存在设置里，必须一起传进去，否则换歌就退回平线。
      // 失败不会抛（内核不支持时只留一条日志），不能让它影响播放。
      await reapplyStoredEqualizer(
        _engine.player,
        settings.equalizerPreset,
        customGains: settings.equalizerCustomGains,
      );
      // 这里**不重设倍速**（原来是 `await _engine.setRate(settings.defaultRate)`）：
      // mpv 在 loadfile 之间保留 speed，什么都不做就能让倍速跨歌曲保持；
      // 每次打开都写一次反而会把用户当次调好的倍速冲掉。

      // **时长只能往上取，不能覆盖。** open() 期间 mpv 已经把真实时长报上来了，
      // 这里若直接写 entry.duration（未读到标签的文件是 0），会把刚拿到的时长
      // 碾回 0:00，进度条随之消失、拖不动——上一版就是这么坏的。
      final Duration bestDuration = state.duration > entry.duration
          ? state.duration
          : entry.duration;
      // 位置以续播点为准；引擎随后的真实位置事件会把它校正过来。
      // rate 同样不动：它是"这次会话的倍速"，不属于单条媒体。
      state = state.copyWith(
        current: entry,
        position: startAt,
        duration: bestDuration,
        playing: true,
        clearError: true,
      );
      debugPrint(
        '[play] 打开完成 id=${entry.id} startAt=$startAt '
        'duration=${state.duration} position=${state.position}',
      );
      await progressRepo.recordHistory(entry.id);
      _startProgressTimer();
      // 通知栏在"打开完成"之后才推：太早推会先闪一条没有时长的空条目。
      _publishAudio();
    } catch (e) {
      _opening = false;
      // 权限被收回时给一句能照做的话，不要拼上 "无法打开：" 这种前缀。
      state = state.copyWith(
        error: e is MediaAccessRevoked ? e.message : '无法打开：$e',
        playing: false,
      );
    }
  }

  Future<PlayableTarget> _resolveTarget(MediaEntry entry) async {
    switch (entry.sourceKind) {
      case SourceKind.localFolder:
        final String docId = entry.item.docId ?? '';
        if (docId.isEmpty) {
          throw StateError('条目缺少文档句柄，请重新扫描该文件夹');
        }
        // 走本地 HTTP 网关而不是 fd://：只有带 Content-Length 与 Range 的 URL
        // 才能让 mpv 拿到时长并 seek（fd:// 是无长度流，进度条会永远 0:00）。
        final Uri url = await LocalGateway.instance.register(
          treeUri: entry.treeUri,
          documentId: docId,
          size: entry.sizeBytes,
          mime: MediaTypes.mimeFor(entry.ext),
        );
        return PlayableTarget(uri: url.toString());
      case SourceKind.device:
        // 「发现」扫来的本机媒体：条目里存的是 content:// URI（docId 列）。
        // 同样交给网关，理由与 SAF 一致——content:// 直接给 mpv 也拿不到长度。
        final String contentUri = entry.item.docId ?? '';
        if (contentUri.isEmpty) {
          throw StateError('条目缺少媒体句柄，请重新扫描媒体库');
        }
        // 先试读 1 个字节确认还有访问权。
        //
        // 权限是可以在系统设置里被收回的（或被别的清理工具收掉），而数据库里的条目
        // 不会因此消失。不先探一下的话，失败会以 mpv 的
        // "Failed to open http://127.0.0.1:xxxxx/s/..." 出现在用户面前——那条信息
        // 既不像人话，也指不出该做什么。多一次一字节读取，换来一句能照做的话。
        try {
          await MediaStoreChannel.readRangeUri(
            uri: contentUri,
            offset: 0,
            length: 1,
          );
        } on PlatformException {
          throw const MediaAccessRevoked();
        }
        final Uri url = await LocalGateway.instance.registerContentUri(
          contentUri: contentUri,
          size: entry.sizeBytes,
          mime: MediaTypes.mimeFor(entry.ext),
        );
        return PlayableTarget(uri: url.toString());
      case SourceKind.webdav:
      case SourceKind.dlna:
      case SourceKind.httpDir:
      case SourceKind.smb:
        // P2 接入：远程源将经由 LocalGateway 转成带 Range 的 URL。
        throw UnsupportedError('${entry.sourceKind.label} 播放将在网络模块完成后接入');
    }
  }

  Future<ProgressEntrySnapshot?> _savedProgress(String mediaId) async {
    final ProgressRepository repo = ref.read(progressRepositoryProvider);
    final ProgressEntry? row = await repo.of(mediaId);
    if (row == null) return null;
    return ProgressEntrySnapshot(
      position: Duration(milliseconds: row.positionMs),
      completed: row.completed,
    );
  }

  Future<void> togglePlay() async {
    if (!state.hasMedia) return;
    await _engine.toggle();
  }

  Future<void> pause() => _engine.pause();
  Future<void> resume() => _engine.play();

  Future<void> seek(Duration to) async {
    // **时长未知时不能夹上界。** 上界取 0 会把每次 seek 都压回 0:00，
    // 「快退/快进 10 秒」于是完全没反应（流式源、无长度流拿不到时长时就是这样）。
    // 所以：下界永远夹在 0；上界只在"确实知道时长"时才夹，
    // 两个来源里取更大的那个——状态里的时长，或条目自带的元数据时长。
    final Duration entryDuration = state.current?.duration ?? Duration.zero;
    final Duration known =
        state.duration > entryDuration ? state.duration : entryDuration;
    final int lower = to.inMilliseconds < 0 ? 0 : to.inMilliseconds;
    final int upper = known.inMilliseconds;
    // 时长未知（upper == 0）就原样交给 mpv，它自己会把位置夹在 [0, 文件长度] 里。
    final Duration target =
        Duration(milliseconds: upper > 0 && lower > upper ? upper : lower);
    state = state.copyWith(position: target);
    await _engine.seek(target);
    _publishAudio();
    unawaited(flushProgress());
  }

  Future<void> seekBy(Duration delta) => seek(state.position + delta);

  Future<void> setRate(double rate) async {
    state = state.copyWith(rate: rate);
    await _engine.setRate(rate);
  }

  /// 长按临时 2×，抬手恢复。
  Future<void> beginTemporaryBoost(double rate) async {
    if (state.rateBoost) return;
    _rateBeforeBoost = state.rate;
    state = state.copyWith(rateBoost: true, rate: rate);
    await _engine.setRate(rate);
  }

  Future<void> endTemporaryBoost() async {
    if (!state.rateBoost) return;
    state = state.copyWith(rateBoost: false, rate: _rateBeforeBoost);
    await _engine.setRate(_rateBeforeBoost);
  }

  Future<void> next() async {
    final int? target = _nextIndex(_loopMode);
    if (target == null) return;
    final MediaEntry entry = state.queue[target];
    _startProgressTimerStop();
    state = state.copyWith(index: target);
    await _openAndPlay(entry);
  }

  Future<void> previous() async {
    // 与 iOS 一致：播放超过 3 秒时，"上一个"先回到开头。
    if (state.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final int? target = _previousIndex(_loopMode);
    if (target == null) {
      // 没有上一首可去（队首且没开列表循环/随机、或单曲循环）：回到本曲开头，
      // 与改动之前的行为一致。
      await seek(Duration.zero);
      return;
    }
    final MediaEntry entry = state.queue[target];
    _startProgressTimerStop();
    state = state.copyWith(index: target);
    await _openAndPlay(entry);
  }

  Future<void> _onCompleted() async {
    await flushProgress(forceCompleted: true);
    _publishAudio(completed: true);
    if (_loopMode == LoopMode.one) {
      // 单曲循环：回到开头重放同一条。走 seek(0) 而不是重新 open——
      // mpv 是用 keep-open 打开的，播完文件仍在，seek 之后 play 就能重放；
      // 重新 open 会把续播逻辑再跑一遍，也白白多解析一次文件。
      await seek(Duration.zero);
      await _engine.play();
      return;
    }
    // 顺序 / 列表循环 / 随机都交给 next()：它按当前模式决定去哪儿。
    // 顺序播放走到队尾时 next() 返回 null，于是自然停住，不进下一首。
    await next();
  }

  // ------------------------------------------------------------ 循环

  /// 当前的播放循环方式。
  ///
  /// 从设置里读，而不是塞进 [PlaybackState]：它是用户偏好，与"正在播哪一条"无关，
  /// 放进状态反而要在设置变化时手动同步一份。
  LoopMode get _loopMode => ref.read(settingsProvider).loopMode;

  /// [next] 的目标下标；没有可去的地方（队列为空、已到队尾且未开环绕）返回 null。
  int? _nextIndex(LoopMode mode) {
    final int length = state.queue.length;
    if (length == 0) return null;
    switch (mode) {
      case LoopMode.off:
        return state.canNext ? state.index + 1 : null;
      case LoopMode.one:
        // 单曲循环下"下一首"不换曲：用户要的是把当前这条再放一遍。
        return null;
      case LoopMode.all:
        return (state.index + 1) % length;
      case LoopMode.shuffle:
        return _randomOtherIndex(length);
    }
  }

  /// [previous] 的目标下标；语义与 [_nextIndex] 对称。
  int? _previousIndex(LoopMode mode) {
    final int length = state.queue.length;
    if (length == 0) return null;
    switch (mode) {
      case LoopMode.off:
        return state.canPrevious ? state.index - 1 : null;
      case LoopMode.one:
        return null;
      case LoopMode.all:
        return (state.index - 1 + length) % length;
      case LoopMode.shuffle:
        return _randomOtherIndex(length);
    }
  }

  /// 抽一个"不同于当前"的下标。
  ///
  /// 在 `[0, length - 2]` 里抽，抽到当前下标及之后的一律往后挪一位：
  /// 这样既不用 while 重试，也不会抽到自己。队列只剩一条时没什么可换，返回 null。
  int? _randomOtherIndex(int length) {
    if (length <= 1) return null;
    final int current = state.index < 0
        ? 0
        : (state.index >= length ? length - 1 : state.index);
    final int pick = _random.nextInt(length - 1);
    return pick >= current ? pick + 1 : pick;
  }

  // ------------------------------------------------------------ 进度

  void _startProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(flushProgress());
    });
  }

  void _startProgressTimerStop() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  /// 把当前位置写进数据库。暂停、切后台、关闭播放器、播放完成时都必须调它，
  /// 否则"退出应用自动保存进度"这条需求会在进程被系统杀掉时失效。
  ///
  /// **不能因为"时长未知"就不保存。** 早期版本这里有一句
  /// `if (total <= 0) return;`，而 `fd://` 给 mpv 的是无长度流、常常拿不到时长，
  /// 结果只有第一次（恰好有 duration 时）存成功，之后再退出全部丢失。
  ///
  /// **也不能拿 position 冒充总时长。** 曾经这里把 `max(duration, position)` 当总长，
  /// 于是"时长未知"时总长恰好等于位置、算出的比例是 100%，每一行刚存下就被标成
  /// 「已看完」——之后再也不续播。总长未知就诚实地存 0，完成状态只由真实时长
  /// 或播放器自己报的"播完"决定。
  Future<void> flushProgress({bool forceCompleted = false}) async {
    final MediaEntry? entry = state.current;
    if (entry == null) return;

    // 位置和时长都还是 0，说明一次都没播起来，没有可存的进度。
    if (state.position <= Duration.zero && state.duration <= Duration.zero) return;

    final AppSettings settings = ref.read(settingsProvider);
    final Duration total = state.duration > Duration.zero ? state.duration : entry.duration;
    final bool knownTotal = total > Duration.zero;
    final bool completed = forceCompleted ||
        (knownTotal &&
            ProgressRepository.isCompleted(
              position: state.position,
              duration: total,
              threshold: settings.resumeThreshold,
            ));

    await ref.read(progressRepositoryProvider).save(
          mediaId: entry.id,
          position: state.position,
          duration: knownTotal ? total : Duration.zero,
          completed: completed,
        );
  }

  // ------------------------------------------------------------ 睡眠定时

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (duration == null) {
      state = state.copyWith(clearSleep: true);
      return;
    }
    state = state.copyWith(sleepRemaining: duration);
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      final Duration? remaining = state.sleepRemaining;
      if (remaining == null) {
        timer.cancel();
        return;
      }
      final Duration next = remaining - const Duration(seconds: 1);
      if (next <= Duration.zero) {
        timer.cancel();
        _sleepTimer = null;
        state = state.copyWith(clearSleep: true);
        unawaited(_engine.pause());
      } else {
        state = state.copyWith(sleepRemaining: next);
      }
    });
  }

  Future<void> stopAndClear() async {
    await flushProgress();
    _startProgressTimerStop();
    await _engine.pause();
    state = const PlaybackState();
    _audio?.publishIdle();
  }
}

class ProgressEntrySnapshot {
  const ProgressEntrySnapshot({required this.position, required this.completed});

  final Duration position;
  final bool completed;
}

/// 本机媒体的读取权限没了（DB 里还有条目，但 ContentResolver 已经拒绝）。
///
/// 单独一个类型，是因为这种失败和"文件坏了""格式不支持"完全不是一回事：
/// 用户能修，而且只有一种修法。文案直接给动作，不要让人去猜。
class MediaAccessRevoked implements Exception {
  const MediaAccessRevoked();

  String get message => '读不到这个文件：媒体库权限已失效。打开「发现」重新授权即可。';

  @override
  String toString() => message;
}

final playbackControllerProvider =
    NotifierProvider<PlaybackController, PlaybackState>(PlaybackController.new);

/// 音轨 / 字幕轨列表，随播放器状态变化。
final audioTracksProvider = Provider<List<TrackChoice>>((Ref ref) {
  // 依赖 playbackControllerProvider 让它在切轨道后重建。
  ref.watch(playbackControllerProvider.select((PlaybackState s) => s.current?.id));
  return ref.watch(engineProvider).audioChoices;
});

final subtitleTracksProvider = Provider<List<TrackChoice>>((Ref ref) {
  ref.watch(playbackControllerProvider.select((PlaybackState s) => s.current?.id));
  return ref.watch(engineProvider).subtitleChoices;
});

/// 供 Video 组件使用的控制器。
final videoControllerProvider = Provider<VideoController>((Ref ref) {
  return ref.watch(engineProvider).video;
});
