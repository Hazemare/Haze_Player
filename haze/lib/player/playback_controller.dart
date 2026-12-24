import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show Player, Tracks;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:audio_session/audio_session.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/format.dart';
import '../core/rust_core.dart';
import '../core/media_types.dart';
import '../data/db/database.dart';
import '../data/models/media_entry.dart';
import '../data/prefs/settings.dart';
import '../data/repo/progress_repo.dart';
import '../domain/enums.dart';
import '../domain/library_rules.dart';
import '../gateway/local_gateway.dart';
import '../gateway/rust_gateway.dart';
import '../platform/media_store_channel.dart';
import '../platform/pip_channel.dart';
import '../platform/progress_snapshot_channel.dart';
import 'ab_loop.dart';
import 'audio_focus_policy.dart';
import 'equalizer.dart';
import 'haze_audio_handler.dart';
import 'player_engine.dart';
import 'resume_policy.dart';
import 'sound_effects.dart';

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
    this.abLoop = const AbLoop(),
    this.sleepAtTrackEnd = false,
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

  /// AB 循环状态（切歌自动清除）。
  final AbLoop abLoop;

  /// 睡眠定时「播完这一集」：当前条目播完后暂停，不进下一首。
  final bool sleepAtTrackEnd;

  bool get hasMedia => current != null;
  bool get canNext => index + 1 < queue.length;
  bool get canPrevious => index > 0;

  /// 手动切歌可绕回：队列多于一条时上一首/下一首恒可用
  /// （队首上一首→队尾，队尾下一首→队首）。
  bool get canWrapNavigate => queue.length > 1;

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
    AbLoop? abLoop,
    bool? sleepAtTrackEnd,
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
      sleepRemaining: clearSleep
          ? null
          : (sleepRemaining ?? this.sleepRemaining),
      rateBoost: rateBoost ?? this.rateBoost,
      abLoop: abLoop ?? this.abLoop,
      sleepAtTrackEnd: sleepAtTrackEnd ?? this.sleepAtTrackEnd,
    );
  }
}

/// 播放业务逻辑：队列、续播、进度落库、倍速、睡眠定时。
///
/// 刻意把 mpv 相关的东西全部压在 [PlayerEngine] 后面：这里只处理"该播什么、
/// 从哪开始、播完存哪"，将来若要换内核或加投屏，这一层不用动。
class PlaybackController extends Notifier<PlaybackState>
    with WidgetsBindingObserver
    implements HazePlaybackBridge {
  late final PlayerEngine _engine;
  Timer? _progressTimer;

  /// 原生快照同步定时器：播放中每秒把进度同步给原生层缓存，
  /// 划掉 App 时原生层同步落盘。只写小快照不写库，IO 可忽略；
  /// 数据库周期落盘仍保持 5 秒（见 _startProgressTimer）。
  Timer? _snapshotTimer;

  /// 进度落盘串行链：所有 flush 排队执行，旧条目的落盘不会被新条目
  /// 的落盘越过或覆盖（快照在调用时捕获，写入顺序与调用顺序一致）。
  Future<void> _flushChain = Future<void>.value();

  /// 上次已落盘的签名（条目|位置|时长|完成），相同快照不重复写库
  /// （生命周期与播放页会重复触发 flush）。
  String? _lastSavedKey;
  Timer? _sleepTimer;
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  double _rateBeforeBoost = 1.0;

  /// 会话基础倍速（用户调的那档）。实际下发引擎的是
  /// 基础倍速 × 当前音轨独立速度倍率。
  double _baseRate = 1.0;
  bool _wasPlayingBeforeInterruption = false;

  /// 随机播放用的随机源。放在控制器里而不是每次现造，省得同一毫秒内连续点两次
  /// 「下一首」抽到同一个下标。
  final math.Random _random = math.Random();

  /// 正在打开新条目。这段时间忽略引擎推来的位置事件，避免上一段的位置串进来。
  bool _opening = false;

  /// 打开代次（中危 bug 7）：playEntry/next/previous 并发进入时
  /// （快速连点、通知栏连按），只有最新一次的结果能落到状态上；
  /// 先发起后完成的旧打开在每个 await 后校验代次并收手，
  /// 不覆盖新播放、不记历史、不清 _opening。
  final OpenGeneration _openGeneration = OpenGeneration();

  /// 媒体会话。可能为空（系统不给前台服务时降级），所有调用都要容忍。
  HazeAudioHandler? _audio;

  /// dispose 时不能再读 Riverpod 的 state/ref（debug 下直接断言），
  /// 因此平时缓存最后状态与落盘所需依赖，onDispose 只用缓存尽力保存。
  PlaybackState _lastKnownState = const PlaybackState();
  ProgressRepository? _progressRepo;
  double _resumeThreshold = 0.95;

  /// 通知权限只问一次，别每次播放都弹。
  static bool _askedNotificationPermission = false;

  PlayerEngine get engine => _engine;

  @override
  PlaybackState build() {
    _engine = ref.watch(engineProvider);
    // 生命周期落盘挂在控制器上而不是播放页：退到后台/划掉应用时
    // 无论当前在哪个页面（迷你播放器、列表页）都能保存进度。
    WidgetsBinding.instance.addObserver(this);

    // **默认倍速只在构建时应用这一次，之后不再按曲重置。**
    // mpv 的 speed 属性在 loadfile 之间是保留的，所以"这次会话里调好的倍速"会
    // 自然跟着下一首歌走。反过来，每次 open 都写一遍 settings.defaultRate，就会把
    // 用户刚拖好的倍速冲掉——"换歌时倍速自己变回 1.0×"就是这么来的。
    // 想改启动倍速，只能在倍速弹层里确认（那时才回写 settings.defaultRate）。
    _baseRate = ref.read(settingsProvider).defaultRate;
    unawaited(_engine.setRate(_baseRate));

    _audio = ref.watch(audioHandlerProvider);
    // 把系统来的命令（通知栏、锁屏、耳机线控）接到本控制器上。
    _audio?.attach(this);

    // 启动合并划掉时留下的原生快照：比库里新就写进库。
    unawaited(_mergeNativeSnapshot());

    // PiP 窗口播放/暂停按钮（RemoteAction 广播回来）。
    PipChannel.ensureHandler();
    PipChannel.onPlayPauseAction = () => unawaited(togglePlay());

    _subs.add(
      _engine.playingStream.listen((bool v) {
        state = state.copyWith(playing: v);
        unawaited(PipChannel.updateState(playing: v));
        _publishAudio();
        if (!v) {
          unawaited(flushProgress());
        }
      }),
    );
    _subs.add(
      _engine.bufferingStream.listen((bool v) {
        state = state.copyWith(buffering: v);
        _publishAudio();
      }),
    );
    _subs.add(
      _engine.positionStream.listen((Duration v) {
        // 换媒体的过程中，引擎流里还带着上一段的位置。放进来就会把进度条
        // 直接甩到上一首的末尾（实测显示过 1:32:47，而实际续播点是 23:09）。
        if (_opening) return;
        state = state.copyWith(position: v);
        if (state.abLoop.shouldJumpBack(v)) {
          unawaited(seek(state.abLoop.a!));
        }
        // 这里**不**推媒体会话：位置每 200 毫秒变一次，推给系统只是白耗电，
        // 系统会按 playbackState.speed 从 updatePosition 自己往前推。
      }),
    );
    _subs.add(
      _engine.durationStream.listen((Duration v) {
        if (v > Duration.zero) state = state.copyWith(duration: v);
      }),
    );
    _subs.add(
      _engine.rateStream.listen((double v) {
        state = state.copyWith(rate: v);
        _publishAudio();
      }),
    );
    _subs.add(
      _engine.completedStream.listen((bool done) {
        if (done) {
          unawaited(_onCompleted());
        }
      }),
    );
    _subs.add(
      _engine.errors.listen((String message) {
        state = state.copyWith(error: message);
      }),
    );

    listenSelf((PlaybackState? _, PlaybackState next) {
      _lastKnownState = next;
    });

    // 音频焦点与耳机拔出：audio_session 依赖早已引入但从未接线。
    unawaited(_initAudioFocus());

    ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(this);
      // dispose 时尽力落盘（不能 await，靠串行链与周期落盘兜底）。
      // 这里禁止读 state/ref，只用平时缓存的快照与 repo。
      final ProgressRepository? repo = _progressRepo;
      final MediaEntry? entry = _lastKnownState.current;
      if (repo != null && entry != null && !entry.isExternal) {
        unawaited(
          _enqueueFlush(
            entry: entry,
            position: _lastKnownState.position,
            total: _lastKnownState.duration > Duration.zero
                ? _lastKnownState.duration
                : entry.duration,
            threshold: _resumeThreshold,
            repo: repo,
          ),
        );
      }
      for (final StreamSubscription<dynamic> s in _subs) {
        unawaited(s.cancel());
      }
      _progressTimer?.cancel();
      _snapshotTimer?.cancel();
      _sleepTimer?.cancel();
    });

    return const PlaybackState();
  }

  Future<void> _initAudioFocus() async {
    try {
      final AudioSession session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      _subs.add(
        session.becomingNoisyEventStream.listen((_) {
          // 耳机拔出/蓝牙断开：立即暂停，避免外放。
          if (state.playing) unawaited(pause());
        }),
      );
      _subs.add(
        session.interruptionEventStream.listen((AudioInterruptionEvent event) {
          final AudioFocusAction action = audioFocusAction(
            interruptionBegin: event.begin,
            isDuck: event.type == AudioInterruptionType.duck,
            wasPlayingBeforeInterruption: _wasPlayingBeforeInterruption,
          );
          switch (action) {
            case AudioFocusAction.pause:
              _wasPlayingBeforeInterruption = state.playing;
              if (state.playing) unawaited(pause());
            case AudioFocusAction.resume:
              _wasPlayingBeforeInterruption = false;
              unawaited(resume());
            case AudioFocusAction.none:
              break;
          }
        }),
      );
    } catch (e) {
      debugPrint('[audio] 音频焦点初始化失败：$e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 「后台播放」开关关时，切后台立即暂停（此前开关从未被读取）。
    // 但进画中画时 Activity 同样会 paused——那不是切后台，
    // PiP 里必须继续播。autoWanted 兜底回调顺序（paused 可能
    // 先于 onPictureInPictureModeChanged 到达）。
    if (state == AppLifecycleState.paused &&
        !PipChannel.inPip.value &&
        !PipChannel.autoWanted &&
        !ref.read(settingsProvider).backgroundPlayback &&
        this.state.playing) {
      unawaited(pause());
    }
    if (ResumePolicy.shouldFlushForLifecycle(state)) {
      unawaited(flushProgress());
    }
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

  /// 划掉最近任务的一瞬间：立即 flush 落库并把快照同步落盘，
  /// 给保存留最多 2 秒窗口，超时就放行让系统回收（快照已同步
  /// 落盘的那份仍会在下次启动合并）。强行停止/系统直接杀进程时
  /// 本回调不保证执行，最坏靠 5 秒周期落盘。
  @override
  Future<void> bridgeTaskRemoved() async {
    try {
      await flushProgress().timeout(const Duration(seconds: 2));
    } on TimeoutException {
      // 落库没赶上，快照兜底。
    }
    await _syncSnapshot(commit: true);
    // 不清快照：万一落库超时，快照是下次启动合并的唯一依据；
    // 落库成功时快照与库一致，合并判定会因时间不新而跳过。
    await stopAndClear(clearSnapshot: false);
  }

  // ------------------------------------------------------------ 播放控制

  /// 播放单个条目。传入 [queue] 时会替换整个队列，用于"从列表里点开某一条"。
  /// AB 循环：在当前位置推进（设 A → 设 B → 清除）。
  void advanceAbLoop() {
    state = state.copyWith(abLoop: state.abLoop.advance(state.position));
  }

  Future<void> playEntry(MediaEntry entry, {List<MediaEntry>? queue}) async {
    final int generation = _openGeneration.next();
    // 切到新条目前先把当前进度落盘（中危 6）：状态马上会被新条目
    // 覆盖，之后再 flush 就只能写到新条目头上了。
    await flushProgress();
    // flush 期间又有新的打开请求：本次已过期，收手（bug 7）。
    if (!_openGeneration.isCurrent(generation)) return;
    unawaited(_ensureNotificationPermission());
    final ({List<MediaEntry> queue, int index}) normalized =
        normalizePlayQueue<MediaEntry>(entry, queue, (MediaEntry e) => e.id);

    state = state.copyWith(
      current: entry,
      queue: normalized.queue,
      index: normalized.index,
      position: Duration.zero,
      abLoop: const AbLoop(),
      duration: entry.duration,
      clearError: true,
    );

    await _openAndPlay(entry, generation);
  }

  Future<void> _openAndPlay(MediaEntry entry, int generation) async {
    // AB 循环是针对当前条目的，切歌即清除。
    if (state.abLoop.a != null) state = state.copyWith(abLoop: const AbLoop());
    final AppSettings settings = ref.read(settingsProvider);
    final ProgressRepository progressRepo = ref.read(
      progressRepositoryProvider,
    );
    _progressRepo = progressRepo;
    _resumeThreshold = settings.resumeThreshold;

    _opening = true;
    try {
      final PlayableTarget target = await _resolveTarget(entry);
      if (!_openGeneration.isCurrent(generation)) return;

      // 续播决策走 ResumePolicy（与 Rust haze-core 同语义）：
      // missing/已完成/接近结尾/位置太靠前一律从头。
      final ProgressEntrySnapshot? saved = await _savedProgress(entry.id);
      if (!_openGeneration.isCurrent(generation)) return;
      final Duration startAt = ResumePolicy.planResume(
        autoResume: settings.autoResume,
        entryMissing: entry.isMissing,
        savedPosition: saved?.position,
        savedDuration: saved?.duration ?? Duration.zero,
        entryDuration: entry.duration,
        savedCompleted: saved?.completed ?? false,
        threshold: settings.resumeThreshold,
      );

      await _engine.open(
        target,
        startAt: startAt,
        autoPlay: true,
        entryId: entry.id,
      );
      // 打开期间被更新的请求取代：状态/历史/定时器都归新请求，
      // 本次收手；_opening 也由新请求负责清（bug 7）。
      if (!_openGeneration.isCurrent(generation)) return;
      _opening = false;
      // 均衡器挂在 mpv 的 `af` 上，属于"跟着当前文件走"的状态：loadfile 之后
      // 旧滤镜链就没了，所以每打开一条都要按设置里记住的那一档重挂一次。
      // 「自定义」的 10 段也存在设置里，必须一起传进去，否则换歌就退回平线。
      // 失败不会抛（内核不支持时只留一条日志），不能让它影响播放。
      final Player? player = _engine.player;
      if (player != null) {
        // 当前音轨的独立参数（速度/位置）：打开后默认音轨即
        // 当前选中轨，按条目+音轨键查表。
        final TrackSoundParams trackParams = _paramsForCurrentTrack(entry.id);
        storeSoundEffectState(
          surroundEnabled: settings.surroundEnabled,
          surroundIntensity: settings.surroundIntensity,
          surroundRotationHz: settings.surroundRotationHz,
          trackParams: trackParams,
        );
        await reapplyStoredEqualizer(
          player,
          settings.equalizerPreset,
          customGains: settings.equalizerCustomGains,
        );
      }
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
      // 外部打开的一次性条目不在库里，历史/进度落盘会撞外键，跳过。
      if (!entry.isExternal) await progressRepo.recordHistory(entry.id);
      if (!_openGeneration.isCurrent(generation)) return;
      _startProgressTimer();
      // 通知栏在"打开完成"之后才推：太早推会先闪一条没有时长的空条目。
      _publishAudio();
    } catch (e) {
      // 过期请求的失败不覆盖新播放的状态（bug 7）。
      if (!_openGeneration.isCurrent(generation)) return;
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
        // Rust 网关开关开时优先 Rust（字节经平台回调供数），
        // 登记失败自动回退 Dart 网关，播放不受影响。
        if (ref.read(settingsProvider).rustGatewayEnabled) {
          try {
            final Uri url = await RustGateway.registerSaf(
              treeUri: entry.treeUri,
              documentId: docId,
              size: entry.sizeBytes,
              mime: MediaTypes.mimeFor(entry.ext),
            );
            return PlayableTarget(uri: url.toString());
          } catch (e) {
            debugPrint('[gateway] Rust 网关登记失败，回退 Dart 网关：$e');
          }
        }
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
        if (ref.read(settingsProvider).rustGatewayEnabled) {
          try {
            int size = entry.sizeBytes;
            if (size <= 0) size = await MediaStoreChannel.statUri(contentUri);
            final Uri url = await RustGateway.registerContentUri(
              contentUri: contentUri,
              size: size,
              mime: MediaTypes.mimeFor(entry.ext),
            );
            return PlayableTarget(uri: url.toString());
          } catch (e) {
            debugPrint('[gateway] Rust 网关登记失败，回退 Dart 网关：$e');
          }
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
      duration: Duration(milliseconds: row.durationMs),
      completed: row.completed,
    );
  }

  Future<void> togglePlay() async {
    if (!state.hasMedia) return;
    await _engine.toggle();
  }

  Future<void> pause() async {
    await _engine.pause();
    await flushProgress();
  }

  Future<void> resume() => _engine.play();

  Future<void> seek(Duration to) async {
    // **时长未知时不能夹上界。** 上界取 0 会把每次 seek 都压回 0:00，
    // 「快退/快进 10 秒」于是完全没反应（流式源、无长度流拿不到时长时就是这样）。
    // 所以：下界永远夹在 0；上界只在"确实知道时长"时才夹，
    // 两个来源里取更大的那个——状态里的时长，或条目自带的元数据时长。
    final Duration entryDuration = state.current?.duration ?? Duration.zero;
    final Duration known = state.duration > entryDuration
        ? state.duration
        : entryDuration;
    final int lower = to.inMilliseconds < 0 ? 0 : to.inMilliseconds;
    final int upper = known.inMilliseconds;
    // 时长未知（upper == 0）就原样交给 mpv，它自己会把位置夹在 [0, 文件长度] 里。
    // 钳制决策走 Rust 纯函数，Dart 同语义回退。
    final int clamped =
        RustCore.clampSeekMs(targetMs: to.inMilliseconds, durationMs: upper) ??
        (upper > 0 && lower > upper ? upper : lower);
    final Duration target = Duration(milliseconds: clamped);
    state = state.copyWith(position: target);
    await _engine.seek(target);
    _publishAudio();
    unawaited(flushProgress());
  }

  Future<void> seekBy(Duration delta) => seek(state.position + delta);

  Future<void> setRate(double rate) async {
    _baseRate = rate;
    state = state.copyWith(rate: rate);
    await _engine.setRate(rate);
  }

  /// 当前条目当前音轨的独立参数（无记录 = 默认）。
  TrackSoundParams _paramsForCurrentTrack(String entryId) {
    final AppSettings settings = ref.read(settingsProvider);
    final Map<String, TrackSoundParams> map = parseTrackSoundParams(
      settings.trackSoundParamsJson,
    );
    for (final TrackChoice t in _engine.audioChoices) {
      if (t.isDefault) {
        return map[trackSoundKey(entryId, t.id)] ?? const TrackSoundParams();
      }
    }
    return const TrackSoundParams();
  }

  /// 切换音轨并应用该轨独立旋转速度。
  Future<void> selectAudioTrack(String trackId) async {
    await _engine.selectAudioTrack(trackId);
    final MediaEntry? entry = state.current;
    if (entry == null) return;
    final AppSettings settings = ref.read(settingsProvider);
    final TrackSoundParams params =
        parseTrackSoundParams(settings.trackSoundParamsJson)[trackSoundKey(
          entry.id,
          trackId,
        )] ??
        const TrackSoundParams();
    final Player? player = _engine.player;
    if (player != null) await setTrackSoundParams(player, params);
  }

  /// 保存并应用某条音轨的独立参数（音效弹层调参入口）。
  Future<void> updateTrackSoundParams(
    String trackId,
    TrackSoundParams params,
  ) async {
    final MediaEntry? entry = state.current;
    if (entry == null) return;
    final AppSettings settings = ref.read(settingsProvider);
    final Map<String, TrackSoundParams> map = parseTrackSoundParams(
      settings.trackSoundParamsJson,
    );
    map[trackSoundKey(entry.id, trackId)] = params;
    ref
        .read(settingsProvider.notifier)
        .setTrackSoundParamsJson(encodeTrackSoundParams(map));
    // 只有当前正在播的音轨才立即应用，调别的轨只存档。
    final bool isCurrent = _engine.audioChoices.any(
      (TrackChoice t) => t.id == trackId && t.isDefault,
    );
    if (isCurrent) {
      final Player? player = _engine.player;
      if (player != null) await setTrackSoundParams(player, params);
    }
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

  /// 手动下一首（按钮/通知栏/线控）：队尾绕回第一首。
  /// 自动播完走 [_onCompleted] → [next] 的非手动路径，
  /// 顺序播放到队尾仍停住，不绕回。
  Future<void> next({bool alreadyFlushed = false, bool manual = true}) async {
    final int generation = _openGeneration.next();
    final int? target = manual
        ? manualNextIndex(
            length: state.queue.length,
            current: state.index,
            mode: _loopMode,
            shufflePick: state.queue.length > 1
                ? _random.nextInt(state.queue.length - 1)
                : 0,
          )
        : _nextIndexRustFirst(_loopMode);
    if (target == null) return;
    final MediaEntry entry = state.queue[target];
    if (!alreadyFlushed) await flushProgress();
    if (!_openGeneration.isCurrent(generation)) return;
    _startProgressTimerStop();
    state = state.copyWith(index: target);
    await _openAndPlay(entry, generation);
  }

  /// 手动上一首：播放超过 3 秒先回本曲开头；否则切上一首，
  /// 队首绕回最后一首（随机模式抽不同于当前的一首）。
  /// 队列只有一条时回开头。
  Future<void> previous() async {
    if (state.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final int length = state.queue.length;
    final int? target = manualPreviousIndex(
      length: length,
      current: state.index,
      mode: _loopMode,
      shufflePick: length > 1 ? _random.nextInt(length - 1) : 0,
    );
    if (target == null) {
      await seek(Duration.zero);
      return;
    }
    final MediaEntry entry = state.queue[target];
    final int generation = _openGeneration.next();
    await flushProgress();
    if (!_openGeneration.isCurrent(generation)) return;
    _startProgressTimerStop();
    state = state.copyWith(index: target);
    await _openAndPlay(entry, generation);
  }

  Future<void> _onCompleted() async {
    if (state.sleepAtTrackEnd) {
      state = state.copyWith(sleepAtTrackEnd: false);
      await flushProgress(forceCompleted: true);
      await _engine.pause();
      _publishAudio(completed: true);
      return;
    }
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
    // 已 forceCompleted 落盘，不要再 flush 覆盖完成状态。
    await next(alreadyFlushed: true, manual: false);
  }

  // ------------------------------------------------------------ 循环

  /// 当前的播放循环方式。
  ///
  /// 从设置里读，而不是塞进 [PlaybackState]：它是用户偏好，与"正在播哪一条"无关，
  /// 放进状态反而要在设置变化时手动同步一份。
  LoopMode get _loopMode => ref.read(settingsProvider).loopMode;

  /// [next] 的目标下标：Rust 纯决策优先，Dart 同语义回退。
  int? _nextIndexRustFirst(LoopMode mode) {
    final int length = state.queue.length;
    final int? rust = RustCore.queueNextIndex(
      length: length,
      current: state.index,
      loopMode: mode.index,
      shufflePick: length > 1 ? _random.nextInt(length - 1) : 0,
    );
    if (rust != null) return rust < 0 ? null : rust;
    return _nextIndex(mode);
  }

  /// Dart 回退实现（与 Rust next_index 同语义）。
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
    // 数据库落盘保持 5 秒：更短间隔收益低（划掉有快照+onTaskRemoved
    // 兜底），且增加唤醒与写库。快照同步单独 1 秒，只写小文件。
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(flushProgress());
    });
    _snapshotTimer?.cancel();
    _snapshotTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (state.playing) unawaited(_syncSnapshot());
    });
    unawaited(_syncSnapshot());
  }

  void _startProgressTimerStop() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _snapshotTimer?.cancel();
    _snapshotTimer = null;
  }

  /// 把当前进度快照同步给原生层缓存（划掉时落盘合并）。
  Future<void> _syncSnapshot({bool commit = false}) async {
    final MediaEntry? entry = state.current;
    if (entry == null || entry.isExternal) return;
    final Duration total = state.duration > Duration.zero
        ? state.duration
        : entry.duration;
    final ProgressSavePlan? plan = ResumePolicy.planSave(
      position: state.position,
      duration: total,
      forceCompleted: false,
      threshold: ref.read(settingsProvider).resumeThreshold,
    );
    if (plan == null) return;
    await ProgressSnapshotChannel.save(
      ProgressSnapshot(
        mediaId: entry.id,
        positionMs: plan.position.inMilliseconds,
        durationMs: total.inMilliseconds,
        completed: plan.completed,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
      commit: commit,
    );
  }

  /// 启动时合并原生快照：划掉瞬间快照通常比最后一次周期落库新。
  Future<void> _mergeNativeSnapshot() async {
    final ProgressSnapshot? snapshot = await ProgressSnapshotChannel.read();
    if (snapshot == null) return;
    final ProgressRepository repo = ref.read(progressRepositoryProvider);
    final ProgressEntry? row = await repo.of(snapshot.mediaId);
    if (ResumePolicy.shouldApplySnapshot(
      snapshotUpdatedAtMs: snapshot.updatedAtMs,
      dbUpdatedAtMs: row?.updatedAt.millisecondsSinceEpoch,
    )) {
      await repo.save(
        mediaId: snapshot.mediaId,
        position: Duration(milliseconds: snapshot.positionMs),
        duration: Duration(milliseconds: snapshot.durationMs),
        completed: snapshot.completed,
      );
    }
    await ProgressSnapshotChannel.clear();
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
  Future<void> flushProgress({bool forceCompleted = false}) {
    // 调用时捕获快照：之后切歌改了 state，这次落盘仍写旧条目，
    // 不会把旧位置串到新条目上。写入经串行链排队，顺序与调用一致。
    final MediaEntry? entry = state.current;
    if (entry == null || entry.isExternal) return Future<void>.value();
    final Duration position = state.position;
    final Duration total = state.duration > Duration.zero
        ? state.duration
        : entry.duration;
    final AppSettings settings = ref.read(settingsProvider);
    final ProgressRepository repo = ref.read(progressRepositoryProvider);
    _progressRepo = repo;
    _resumeThreshold = settings.resumeThreshold;
    return _enqueueFlush(
      entry: entry,
      position: position,
      total: total,
      threshold: settings.resumeThreshold,
      repo: repo,
      forceCompleted: forceCompleted,
    );
  }

  Future<void> _enqueueFlush({
    required MediaEntry entry,
    required Duration position,
    required Duration total,
    required double threshold,
    required ProgressRepository repo,
    bool forceCompleted = false,
  }) {
    final Future<void> task = _flushChain.then((_) async {
      final ProgressSavePlan? plan = ResumePolicy.planSave(
        position: position,
        duration: total,
        forceCompleted: forceCompleted,
        threshold: threshold,
      );
      if (plan == null) return;
      final String key =
          '${entry.id}|${plan.position.inMilliseconds}|${total.inMilliseconds}|${plan.completed}';
      if (key == _lastSavedKey) return;
      _lastSavedKey = key;
      await repo.save(
        mediaId: entry.id,
        position: plan.position,
        duration: total,
        completed: plan.completed,
      );
    });
    // 链上单次失败不毒化后续落盘。
    _flushChain = task.catchError((Object _) {});
    return task;
  }

  // ------------------------------------------------------------ 睡眠定时

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (duration == null) {
      state = state.copyWith(clearSleep: true, sleepAtTrackEnd: false);
      return;
    }
    state = state.copyWith(sleepAtTrackEnd: false);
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

  /// 睡眠定时「播完这一集」。
  void setSleepAtTrackEnd() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    state = state.copyWith(clearSleep: true, sleepAtTrackEnd: true);
  }

  /// 元数据编辑/重命名后同步播放状态里的条目快照：当前条目与队列里
  /// 同 id 的都换成新条目，播放页标题/通知栏即时反映，不打断播放。
  /// 重命名迁移了 id 时传 [oldId]，按旧 id 匹配。
  void applyEntryUpdate(MediaEntry updated, {String? oldId}) {
    final String matchId = oldId ?? updated.id;
    final bool isCurrent = state.current?.id == matchId;
    final bool inQueue = state.queue.any((MediaEntry e) => e.id == matchId);
    if (!isCurrent && !inQueue) return;
    state = state.copyWith(
      current: isCurrent ? updated : state.current,
      queue: <MediaEntry>[
        for (final MediaEntry e in state.queue)
          if (e.id == matchId) updated else e,
      ],
    );
    if (isCurrent) _publishAudio();
  }

  /// 源文件删除前调用：正在播这条就先停播清状态（不落进度——
  /// 条目马上整行删除，落了也会被级联清掉）；只在队列里则移出队列，
  /// 当前下标随之修正。
  Future<void> handleEntryDeleted(String id) async {
    if (state.current?.id == id) {
      _startProgressTimerStop();
      await _engine.pause();
      state = const PlaybackState();
      _audio?.publishIdle();
      await ProgressSnapshotChannel.clear();
      return;
    }
    final int at = state.queue.indexWhere((MediaEntry e) => e.id == id);
    if (at < 0) return;
    final List<MediaEntry> queue = <MediaEntry>[...state.queue]..removeAt(at);
    state = state.copyWith(
      queue: queue,
      index: at < state.index ? state.index - 1 : state.index,
    );
  }

  Future<void> stopAndClear({bool clearSnapshot = true}) async {
    await flushProgress();
    RustGateway.unregisterCurrent();
    LocalGateway.instance.unregisterPlayback();
    _startProgressTimerStop();
    await _engine.pause();
    state = const PlaybackState();
    _audio?.publishIdle();
    if (clearSnapshot) await ProgressSnapshotChannel.clear();
  }
}

class ProgressEntrySnapshot {
  const ProgressEntrySnapshot({
    required this.position,
    required this.duration,
    required this.completed,
  });

  final Duration position;
  final Duration duration;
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

/// mpv 轨道列表变化流。外挂字幕 sub-add 后轨道列表是异步更新的，
/// 只依赖"当前条目 id"的话，字幕弹层重开时看不到刚加载的外挂轨。
final _tracksStreamProvider = StreamProvider<Tracks>((Ref ref) {
  return ref.watch(engineProvider).tracksStream;
});

/// 音轨 / 字幕轨列表，随播放器状态变化。
final audioTracksProvider = Provider<List<TrackChoice>>((Ref ref) {
  ref.watch(_tracksStreamProvider);
  ref.watch(
    playbackControllerProvider.select((PlaybackState s) => s.current?.id),
  );
  return ref.watch(engineProvider).audioChoices;
});

final subtitleTracksProvider = Provider<List<TrackChoice>>((Ref ref) {
  ref.watch(_tracksStreamProvider);
  ref.watch(
    playbackControllerProvider.select((PlaybackState s) => s.current?.id),
  );
  return ref.watch(engineProvider).subtitleChoices;
});

/// 供 Video 组件使用的控制器。引擎初始化失败时为 null，
/// 播放页显示占位，provider 本身绝不抛 ProviderException。
final videoControllerProvider = Provider<VideoController?>((Ref ref) {
  return ref.watch(engineProvider).videoOrNull;
});
