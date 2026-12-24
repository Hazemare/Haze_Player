import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../gateway/local_gateway.dart';
import '../platform/storage_channel.dart';
import 'chapters.dart';
import 'lyrics.dart';
import 'spectrum.dart';

/// 一次播放请求解析出来的可播放目标。
class PlayableTarget {
  const PlayableTarget({required this.uri, this.releaseFd});

  /// 交给 mpv 的地址。本地 SAF 文件是 `/proc/self/fd/N`，远程源是 HTTP(S) 或 content 地址。
  final String uri;

  /// 本地 SAF 打开出来的 fd，播放结束必须释放，否则文件句柄会泄漏。
  final int? releaseFd;
}

/// 音轨 / 字幕轨的可读描述，UI 用它渲染选择菜单。
class TrackChoice {
  const TrackChoice({
    required this.id,
    required this.label,
    this.language,
    this.isDefault = false,
    this.isExternal = false,
  });

  final String id;
  final String label;
  final String? language;

  /// 是否为当前选中的轨道（名字沿用早期叫法，语义是"正在用这条"）。
  final bool isDefault;

  /// 是否为用户加载的外挂字幕轨（media_kit 不暴露 mpv 的
  /// `external` 标记，靠引擎自己记的标题集合判定）。
  final bool isExternal;
}

/// 对 `media_kit` 的 `Player` 做一层薄封装。
///
/// 只做三件 mpv 之外必须有人做的事：持有 [VideoController]、管理 fd 生命周期、
/// 把 mpv 的原始轨道信息翻译成 UI 能直接用的 [TrackChoice]。
/// 播放队列、进度落库、睡眠定时这些业务逻辑都在 [PlaybackController] 里，
/// 这样换内核时不必重写业务。
/// 打开代次计数：每次 open 递增，异步续播校正靠它判断自己是否已过期。
///
/// 抽成独立小类是为了能在主机单测里验证代次逻辑——[PlayerEngine] 本体
/// 持有 media_kit 原生 Player，主机测试里构造不了。
class OpenGeneration {
  int _current = 0;

  /// 开始一次新的 open，返回这次的代次号。
  int next() => ++_current;

  /// [generation] 是否仍是最近一次 open（期间没切过歌）。
  bool isCurrent(int generation) => generation == _current;
}

/// MediaKit/libmpv 初始化或 Player 构造失败时抛出的明确降级异常。
///
/// 播放控制器会把它转成页面内错误提示；build 路径则通过
/// [PlayerEngine.videoOrNull] 拿到 null 显示占位，绝不能让
/// media_kit 的原始异常冒泡成 ProviderException 整页出错。
class PlayerEngineUnavailableException implements Exception {
  const PlayerEngineUnavailableException(this.cause);

  final Object cause;

  @override
  String toString() => '播放引擎初始化失败：$cause';
}

class PlayerEngine {
  /// 懒构造：构造引擎本身不碰 mpv。首帧 MiniPlayerBar 会 watch
  /// 播放控制器 -> 构造引擎，若这里同步建 Player（自编 libmpv
  /// 初始化），挂起即首帧不出 = 黑屏。真正的 Player 等首次
  /// open/video 访问时才建；构造前由本类同步、幂等地确保
  /// MediaKit 已初始化，不依赖启动流程那一步是否成功。
  PlayerEngine({
    void Function()? mediaKitInitializer,
    Player Function()? playerFactory,
    VideoController Function(Player player)? videoControllerFactory,
  }) : _mediaKitInitializer = mediaKitInitializer ?? MediaKit.ensureInitialized,
       _playerFactory = playerFactory ?? _createPlayer,
       _videoControllerFactory = videoControllerFactory ?? VideoController.new;

  static Player _createPlayer() =>
      Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.v));

  final void Function() _mediaKitInitializer;
  final Player Function() _playerFactory;
  final VideoController Function(Player player) _videoControllerFactory;
  Object? _initializationError;

  Player? _playerOrNull;
  VideoController? _videoOrNull;
  double? _pendingRate;
  final List<StreamSubscription<dynamic>> _forwardSubs =
      <StreamSubscription<dynamic>>[];
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _bufferingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<bool> _completedCtrl =
      StreamController<bool>.broadcast();
  final StreamController<double> _rateCtrl =
      StreamController<double>.broadcast();
  final StreamController<Tracks> _tracksCtrl =
      StreamController<Tracks>.broadcast();

  bool get isCreated => _playerOrNull != null;

  /// 最近一次 MediaKit/Player 初始化失败原因；成功构造后清空。
  Object? get initializationError => _initializationError;

  Player _ensurePlayer() {
    final Player? existing = _playerOrNull;
    if (existing != null) return existing;
    Player? created;
    try {
      // 启动流程的 MediaKit 步骤允许失败降级，因此这里不能假设它
      // 已成功。ensureInitialized 本身幂等；同步调用保证紧接着的
      // Player 构造不会再撞上 NativeLibrary 未初始化。
      _mediaKitInitializer();
      debugPrint('[boot] PlayerEngine 首次构造 mpv Player');
      // logLevel 必须开到 v：真频谱电平走 ffmpeg verbose 日志
      // （ametadata print），media_kit 默认只请求 error 级。
      created = _playerFactory();
      final VideoController video = _videoControllerFactory(created);
      _errorSub = created.stream.error.listen((String message) {
        debugPrint('[mpv] ERROR: ${redactGatewayToken(message)}');
        _errors.add(message);
      });
      _logSub = created.stream.log.listen(_onLog);
      _forwardSubs.addAll(<StreamSubscription<dynamic>>[
        created.stream.playing.listen(_playingCtrl.add),
        created.stream.position.listen(_positionCtrl.add),
        created.stream.duration.listen(_durationCtrl.add),
        created.stream.buffering.listen(_bufferingCtrl.add),
        created.stream.completed.listen(_completedCtrl.add),
        created.stream.rate.listen(_rateCtrl.add),
        created.stream.tracks.listen(_tracksCtrl.add),
      ]);
      // 全部构造成功后才发布，避免失败时留下一个半初始化 Player，
      // 后续访问误以为引擎可用。
      _playerOrNull = created;
      _videoOrNull = video;
      _initializationError = null;
      final double? rate = _pendingRate;
      if (rate != null) unawaited(created.setRate(rate));
      return created;
    } catch (e) {
      _initializationError = e;
      debugPrint('[boot] MediaKit/Player 初始化失败，播放降级：$e');
      // media_kit 把 dlopen 的真实错误吞掉，只报 "Cannot find
      // libmpv.so"。这里自己 dlopen 一次，把 linker 的原始报错
      // （缺哪个符号/依赖）打进日志，下次不用靠猜。
      if (Platform.isAndroid) {
        try {
          DynamicLibrary.open('libmpv.so');
          debugPrint('[boot] dlopen libmpv.so 实际成功，失败在别处');
        } catch (dlError) {
          debugPrint('[boot] dlopen libmpv.so 原始错误：$dlError');
        }
      }
      if (created != null) unawaited(created.dispose());
      throw PlayerEngineUnavailableException(e);
    }
  }

  /// build/可选功能路径用：初始化失败返回 null，不抛异常。
  Player? get playerOrNull {
    try {
      return _ensurePlayer();
    } on PlayerEngineUnavailableException {
      return null;
    }
  }

  final SpectrumAssembler _spectrumAssembler = SpectrumAssembler();
  final Stopwatch _spectrumClock = Stopwatch()..start();

  /// 真频谱 16 段电平（0..1）；null = 还没收到 / 已摘图，
  /// 波浪动效据此回退模拟律动。挂图后约 15.6 帧/秒更新。
  final ValueNotifier<List<double>?> spectrumLevels =
      ValueNotifier<List<double>?>(null);

  int _spectrumFrames = 0;
  int _lastSpectrumDiagMs = 0;

  void _onLog(PlayerLog log) {
    // 频谱电平行：解析组装，不打印（每秒约 500 行，打印即淹没 logcat）。
    final SpectrumSample? sample = parseSpectrumLogLine(log.prefix, log.text);
    if (sample != null) {
      final int nowMs = _spectrumClock.elapsedMilliseconds;
      final List<double>? frame = _spectrumAssembler.add(sample, nowMs);
      if (frame != null) {
        spectrumLevels.value = frame;
        _spectrumFrames++;
        // 诊断：首帧 + 每 5 秒一条汇总，证明真数据在回传且电平
        // 量级合理；没有这类日志 = 图没挂上/日志没回来，走模拟。
        if (_spectrumFrames == 1 || nowMs - _lastSpectrumDiagMs >= 5000) {
          _lastSpectrumDiagMs = nowMs;
          double mx = 0;
          double sum = 0;
          for (final double v in frame) {
            if (v > mx) mx = v;
            sum += v;
          }
          debugPrint(
            '[spectrum] 真电平帧#$_spectrumFrames '
            'max=${mx.toStringAsFixed(2)} '
            'mean=${(sum / frame.length).toStringAsFixed(2)}',
          );
        }
      }
      return;
    }
    // ametadata 的 frame 头行与其它 verbose 行同样不打印；
    // warn/error/info 保留，排查打开失败靠它们。
    if (log.level == 'v' || log.level == 'debug' || log.level == 'trace') {
      return;
    }
    debugPrint('[mpv] ${log.prefix}: ${redactGatewayToken(log.text)}');
  }

  /// 清掉频谱状态（摘图 / 切歌时）：旧电平不串到新歌，
  /// 波浪在新电平到达前回退模拟律动。
  void clearSpectrum() {
    _spectrumAssembler.reset();
    _spectrumFrames = 0;
    spectrumLevels.value = null;
  }

  Player get _player => _ensurePlayer();

  /// 视频控制器；引擎未就绪/初始化失败时为 null，页面显示占位。
  VideoController? get videoOrNull {
    return playerOrNull == null ? null : _videoOrNull;
  }

  final StreamController<String> _errors = StreamController<String>.broadcast();
  StreamSubscription<String>? _errorSub;
  StreamSubscription<PlayerLog>? _logSub;

  int? _openFd;

  /// 用户在这次播放里手动拖过进度条。续播校正一旦看到它就必须收手，
  /// 否则会把用户刚拖到的位置拽回续播点。
  bool _manualSeeked = false;

  /// open 代次。续播校正轮询最长 12 秒，期间切歌后旧轮询必须收手，
  /// 否则会拿旧歌的续播点去 seek 新歌。[_manualSeeked] 在每次 open
  /// 时重置，挡不住旧轮询，所以靠代次区分。
  final OpenGeneration _generation = OpenGeneration();

  /// 已构造的 Player；尚未构造时不触发构造，返回 null。
  ///
  /// 频谱/均衡器等可选功能必须走这里，避免在播放页 build 或
  /// 设置同步时为了装饰/滤镜提前构造 mpv。
  Player? get player => _playerOrNull;

  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<bool> get completedStream => _completedCtrl.stream;
  Stream<double> get rateStream => _rateCtrl.stream;
  Stream<Tracks> get tracksStream => _tracksCtrl.stream;
  Stream<String> get errors => _errors.stream;

  bool get playing => _playerOrNull?.state.playing ?? false;

  /// 当前视频实际尺寸（解复用后才有，未知为 0）。PiP 宽高比用它，
  /// 比条目元数据里的宽高可靠（标签经常没读到）。
  (int, int) get videoSize =>
      (_playerOrNull?.state.width ?? 0, _playerOrNull?.state.height ?? 0);

  Duration get position => _playerOrNull?.state.position ?? Duration.zero;
  Duration get duration => _playerOrNull?.state.duration ?? Duration.zero;
  double get rate => _playerOrNull?.state.rate ?? _pendingRate ?? 1.0;
  bool get buffering => _playerOrNull?.state.buffering ?? false;

  /// 当前打开的条目 id（控制器 open 时传入）。
  ///
  /// 歌词/章节这类"打开后异步补读 mpv 属性"的逻辑靠它确认
  /// 读到的还是当前条目：切歌后旧条目的补读必须收手，
  /// 不能把新歌的 metadata 记到旧条目头上。
  String? openedEntryId;

  /// 本次播放里用户加载过的外挂字幕标题（文件名）。
  /// 切歌（open）即清空：mpv 的外挂轨随文件卸载。
  final Set<String> _externalSubtitleTitles = <String>{};

  Future<void> open(
    PlayableTarget target, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
    String? entryId,
  }) async {
    final int generation = _generation.next();
    _releaseFd();
    _openFd = target.releaseFd;
    _manualSeeked = false;
    openedEntryId = entryId;
    _externalSubtitleTitles.clear();
    clearSpectrum();
    debugPrint(
      '[engine] open uri=${redactGatewayToken(target.uri)} '
      'fd=${target.releaseFd} startAt=$startAt',
    );
    try {
      // 续播位置交给 mpv 自己的 `start` 属性：media_kit 在 playlist-pos 变化时写入它，
      // mpv 会在解复用器准备好之后应用，比"打开后立刻 seek"可靠得多。
      await _player.open(
        Media(target.uri, start: startAt > Duration.zero ? startAt : null),
        play: autoPlay,
      );
    } catch (_) {
      // 初始化/open 失败时立即释放本次 fd，不能等下一次 open/dispose。
      _releaseFd();
      rethrow;
    }
    debugPrint(
      '[engine] open 返回 · duration=${_player.state.duration} playing=${_player.state.playing}',
    );
    if (startAt > Duration.zero) {
      unawaited(_ensureSeeked(startAt, generation));
    }
  }

  /// 校验续播是否真的落到了目标位置；没落到就补一次 seek。
  ///
  /// **必须等 duration 出现再判断。** mpv 刚读到 `start` 时会把 `time-pos`
  /// 直接回显成目标值，这时候"位置 == 目标"是假的；等解复用器就绪、时长报上来
  /// 之后才知道它到底落到了哪。上一版在第 200 毫秒就判定"命中"并返回了。
  ///
  /// **也不能阻塞 `open()`**：状态更新会被拖后，进度条先闪一下 0:00。
  Future<void> _ensureSeeked(Duration target, int generation) async {
    const Duration tolerance = Duration(seconds: 10);
    final Stopwatch wait = Stopwatch()..start();
    while (wait.elapsed < const Duration(seconds: 12)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      // 期间切了歌：这轮校正属于上一首，立刻收手，别把新歌拽到旧续播点。
      if (!_generation.isCurrent(generation)) {
        debugPrint('[engine] 已切歌，放弃上一首的续播校正');
        return;
      }
      if (_manualSeeked) {
        debugPrint('[engine] 用户已手动定位，放弃续播校正');
        return;
      }
      if (_player.state.duration <= Duration.zero) continue; // 解复用器还没就绪
      final Duration position = _player.state.position;
      if ((position - target).abs() < tolerance) {
        debugPrint('[engine] 续播命中 position=$position / target=$target');
        return;
      }
      debugPrint('[engine] 续播偏差 position=$position / target=$target，补 seek');
      await _player.seek(target);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      debugPrint(
        '[engine] 补 seek 之后 position=${_player.state.position} '
        'duration=${_player.state.duration}',
      );
      return;
    }
    debugPrint('[engine] 12 秒内没等到时长，放弃续播定位（target=$target）');
  }

  Future<void> play() async { if (isCreated) await _player.play(); }
  Future<void> pause() async { if (isCreated) await _player.pause(); }

  Future<void> toggle() async {
    if (!isCreated) return;
    if (_player.state.playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  Future<void> seek(Duration to) async {
    _manualSeeked = true;
    if (isCreated) await _player.seek(to);
  }

  Future<void> setRate(double rate) async { _pendingRate = rate; if (isCreated) await _player.setRate(rate); }
  Future<void> setVolume(double volume) async { if (isCreated) await _player.setVolume(volume); }

  /// 加载外挂字幕文件并选中。传入可被 mpv 打开的本地文件路径。
  ///
  /// media_kit 的 `setSubtitleTrack(SubtitleTrack.uri(...))` 底层是
  /// mpv `sub-add <uri> select <title> auto`，但命令失败（文件坏了、
  /// 格式不支持）时它不抛错、状态还假装已选中。所以加载后轮询
  /// 轨道列表确认这条轨真的出现了：出现返回 true，
  /// 约 2 秒还没出现返回 false，由调用方如实提示用户。
  Future<bool> addExternalSubtitle(String path, {required String title}) async {
    if (!isCreated) return false;
    _externalSubtitleTitles.add(title);
    await _player.setSubtitleTrack(SubtitleTrack.uri(path, title: title));
    for (int i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final bool present = _player.state.tracks.subtitle.any(
        (SubtitleTrack t) => t.title == title,
      );
      if (present) return true;
    }
    // 没加载上就别把标题留在集合里，免得以后同名内嵌轨被误标外挂。
    _externalSubtitleTitles.remove(title);
    return false;
  }

  /// 当前是否处于"关闭字幕"状态（sid = no，或还没有任何字幕轨被选中）。
  bool get subtitleOff {
    if (!isCreated) return true;
    final String currentId = _player.state.track.subtitle.id;
    if (currentId == 'no') return true;
    return !_player.state.tracks.subtitle
        .any((SubtitleTrack t) => t.id == currentId);
  }

  /// 读 mpv `chapter-list`。没章节/读不到返回空列表（不抛）。
  Future<List<MediaChapter>> fetchChapters() async {
    if (!isCreated) return const <MediaChapter>[];
    try {
      final PlatformPlayer? platform = _player.platform;
      if (platform is! NativePlayer) return const <MediaChapter>[];
      return parseChapterListJson(await platform.getProperty('chapter-list'));
    } catch (e) {
      debugPrint('[engine] 读取章节失败：$e');
      return const <MediaChapter>[];
    }
  }

  /// 读 mpv `metadata` 里的内嵌歌词文本；没有返回 null（不抛）。
  Future<String?> metadataLyricsText() async {
    if (!isCreated) return null;
    try {
      final PlatformPlayer? platform = _player.platform;
      if (platform is! NativePlayer) return null;
      return lyricsFromMpvMetadataJson(
        await platform.getProperty('metadata'),
      );
    } catch (e) {
      debugPrint('[engine] 读取 metadata 歌词失败：$e');
      return null;
    }
  }

  Future<void> selectAudioTrack(String id) async {
    final AudioTrack? track = _findAudioTrack(id);
    if (track != null) await _player.setAudioTrack(track);
  }

  Future<void> selectSubtitleTrack(String id) async {
    final SubtitleTrack? track = _findSubtitleTrack(id);
    if (track != null) await _player.setSubtitleTrack(track);
  }

  Future<void> disableSubtitle() async {
    if (isCreated) await _player.setSubtitleTrack(SubtitleTrack.no());
  }

  AudioTrack? _findAudioTrack(String id) {
    if (!isCreated) return null;
    for (final AudioTrack t in _player.state.tracks.audio) {
      if (t.id == id) return t;
    }
    return null;
  }

  SubtitleTrack? _findSubtitleTrack(String id) {
    if (!isCreated) return null;
    for (final SubtitleTrack t in _player.state.tracks.subtitle) {
      if (t.id == id) return t;
    }
    return null;
  }

  List<TrackChoice> get audioChoices {
    if (!isCreated) return const <TrackChoice>[];
    final List<AudioTrack> tracks = _player.state.tracks.audio;
    return <TrackChoice>[
      for (int i = 0; i < tracks.length; i++)
        TrackChoice(
          id: tracks[i].id,
          label: _labelFor(i, tracks[i].title, tracks[i].language),
          language: tracks[i].language,
          isDefault: tracks[i].id == _player.state.track.audio.id,
        ),
    ];
  }

  List<TrackChoice> get subtitleChoices {
    if (!isCreated) return const <TrackChoice>[];
    final List<SubtitleTrack> tracks = _player.state.tracks.subtitle;
    final SubtitleTrack current = _player.state.track.subtitle;
    return <TrackChoice>[
      for (int i = 0; i < tracks.length; i++)
        TrackChoice(
          id: tracks[i].id,
          label: _labelFor(i, tracks[i].title, tracks[i].language),
          language: tracks[i].language,
          // 选中判定：id 对上，或（外挂轨刚 sub-add 时 media_kit
          // 状态里的 id 还是文件路径、轨道列表里是数字 sid）
          // 标题与当前外挂轨一致。
          isDefault: tracks[i].id == current.id ||
              (current.uri &&
                  tracks[i].title != null &&
                  tracks[i].title == current.title),
          isExternal: tracks[i].title != null &&
              _externalSubtitleTitles.contains(tracks[i].title),
        ),
    ];
  }

  static String _labelFor(int index, String? title, String? language) {
    final String name = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (language != null && language.trim().isNotEmpty
              ? language.trim()
              : '轨道 ${index + 1}');
    final String? lang =
        (language != null && language.trim().isNotEmpty && name != language)
        ? language.trim()
        : null;
    return lang == null ? name : '$name · $lang';
  }

  void _releaseFd() {
    final int? fd = _openFd;
    _openFd = null;
    if (fd != null) {
      // 释放失败不影响播放，只是句柄会晚一点被系统回收。
      unawaited(StorageChannel.releaseFd(fd).catchError((Object _) {}));
    }
  }

  Future<void> dispose() async {
    _releaseFd();
    await _errorSub?.cancel();
    await _logSub?.cancel();
    spectrumLevels.dispose();
    for (final StreamSubscription<dynamic> sub in _forwardSubs) {
      await sub.cancel();
    }
    // broadcast controller 的 close future 只表示 done 已送达监听者，
    // 不是需要等待的资源释放；个别状态下它可能长期不完成，dispose
    // 不能因此挂住。真正的原生资源释放是下面的 Player.dispose。
    unawaited(_errors.close());
    unawaited(_playingCtrl.close());
    unawaited(_positionCtrl.close());
    unawaited(_durationCtrl.close());
    unawaited(_bufferingCtrl.close());
    unawaited(_completedCtrl.close());
    unawaited(_rateCtrl.close());
    unawaited(_tracksCtrl.close());
    await _playerOrNull?.dispose();
  }
}
