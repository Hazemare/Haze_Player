import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show Player;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/format.dart';
import '../../core/rust_core.dart';
import '../../data/models/media_entry.dart';
import '../../data/prefs/settings.dart';
import '../../data/repo/favorites_repo.dart';
import '../../design/components.dart';
import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/sheets.dart';
import '../../design/wave_visualizer.dart';
import '../../domain/enums.dart';
import '../../platform/external_intent.dart';
import '../../platform/pip_channel.dart';
import '../../player/chapters.dart';
import '../../player/equalizer.dart';
import '../../player/pip_policy.dart';
import '../../player/playback_controller.dart';
import '../../player/player_engine.dart';
import '../../player/sound_effects.dart';
import '../../player/subtitle_file.dart';
import '../../cast/dlna_cast.dart';
import '../entry/entry_actions.dart';
import 'cast_sheet.dart';
import 'chapters_provider.dart';
import 'cover_art_provider.dart';
import 'lyrics_provider.dart';
import 'lyrics_view.dart';

/// 打开全屏播放页。
///
/// **必须走 rootNavigator。** 走分支 Navigator 的话，播放页只占外壳 Scaffold 的 body 区域，
/// 底部的迷你播放条与 Tab 栏仍然露在下面（真机实测过，就是这个样子）。
Future<void> openPlayer(
  BuildContext context,
  MediaEntry entry,
  List<MediaEntry> queue,
) {
  // 应用内点开播放是正常会话：返回回上一页，不退出应用。
  ProviderScope.containerOf(context)
      .read(externalLaunchProvider.notifier)
      .leave();
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PlayerPage(entry: entry, queue: queue),
    ),
  );
}

/// 全屏播放页。
///
/// 控制层自己画（不用 media_kit 自带的 controls），因为这套 UI 需要苹果味、
/// 需要毛玻璃、需要手势与倍速长按联动，用现成控件反而要被它的结构绑住。
///
/// **控制层常驻显示，不做自动隐藏，也不做点按切换。** 早先的版本 4 秒后淡出、
/// 点一下再淡入，但播放页要用的东西（进度条、±10 秒、倍速、均衡器）全在这一层，
/// 淡出之后得先把它叫回来才能用，反而多一步；而且上下两个淡出时机一错，
/// 想暂停时会先点到视频上。所以控制层一直在，点按手势只负责双击跳转、
/// 长按 2×、竖滑亮度/音量、横滑拖进度——别再把"点一下隐藏控制层"加回来。
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key, required this.entry, this.queue});

  final MediaEntry entry;
  final List<MediaEntry>? queue;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver {
  /// 音频舞台是否切到歌词视图（切歌保持，视频条目不显示）。
  bool _showLyrics = false;

  /// 是否在画中画窗口里：在 PiP 中只画视频画面，
  /// 控制层/手势层全部隐藏（系统 PiP 窗口自带播放/暂停按钮）。
  bool _inPip = false;

  /// 上次向原生声明的自动 PiP 状态键，避免每帧重复发通道调用。
  String? _autoPipKey;

  Timer? _chaptersPrefetchTimer;

  void _onPipChanged() {
    if (mounted) setState(() => _inPip = PipChannel.inPip.value);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PipChannel.ensureHandler();
    _inPip = PipChannel.inPip.value;
    PipChannel.inPip.addListener(_onPipChanged);
    unawaited(_applySystemBars());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref
          .read(playbackControllerProvider.notifier)
          .playEntry(widget.entry, queue: widget.queue);
      // 章节预读延迟到转场之后：进页首帧不跟打开文件/封面解码抢资源，
      // 打开「更多」前仍大概率已就绪。
      _chaptersPrefetchTimer = Timer(const Duration(milliseconds: 700), () {
        if (mounted) {
          unawaited(ref.read(chaptersProvider(widget.entry.id).future));
        }
      });
      if (ref.read(settingsProvider).screenAwakeWhilePlaying) {
        unawaited(WakelockPlus.enable());
      }
    });
  }

  /// 进入播放页时的系统栏策略。
  ///
  /// 视频要真全屏：隐藏状态栏与导航栏，边缘滑动临时唤出（immersiveSticky）。
  /// 音频页保留状态栏——音乐播放器把时钟藏掉没有意义。
  Future<void> _applySystemBars() async {
    final bool isVideo = widget.entry.kind != MediaKind.audio;
    await SystemChrome.setEnabledSystemUIMode(
      isVideo ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  @override
  void dispose() {
    _chaptersPrefetchTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    PipChannel.inPip.removeListener(_onPipChanged);
    // 离开播放页就取消 Home 自动进 PiP，别在列表页按 Home 还弹小窗。
    unawaited(
      PipChannel.setAutoPip(enabled: false, aspect: (16, 9), playing: false),
    );
    unawaited(WakelockPlus.disable());
    unawaited(_restoreSystemBars());
    super.dispose();
  }

  /// 同步 Home 自动进 PiP 声明：视频 + 播放中才开，
  /// 暂停/切音频立即关（暂停时按 Home 不该弹一个静止小窗）。
  void _syncAutoPip(MediaEntry entry, bool playing) {
    final (int, int) size = ref.read(engineProvider).videoSize;
    final int width = size.$1 > 0 ? size.$1 : entry.width;
    final int height = size.$2 > 0 ? size.$2 : entry.height;
    final bool want =
        pipEligible(
          isVideo: entry.kind != MediaKind.audio,
          inPlayerPage: true,
        ) &&
        playing;
    final String key = '$want|${entry.id}|${width}x$height|$playing';
    if (key == _autoPipKey) return;
    _autoPipKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        PipChannel.setAutoPip(
          enabled: want,
          aspect: pipAspectRatio(width, height),
          playing: playing,
        ),
      );
    });
  }

  Future<void> _enterPip(MediaEntry entry, bool playing) async {
    final (int, int) size = ref.read(engineProvider).videoSize;
    final int width = size.$1 > 0 ? size.$1 : entry.width;
    final int height = size.$2 > 0 ? size.$2 : entry.height;
    final bool ok = await PipChannel.enterPip(
      aspect: pipAspectRatio(width, height),
      playing: playing,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('进入画中画失败：设备或系统设置不支持')));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切后台 / 被系统回收前，进度必须落库——这正是"退出自动保存"的核心。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(ref.read(playbackControllerProvider.notifier).flushProgress());
    }
  }

  Future<void> _restoreSystemBars() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final MediaEntry entry = state.current ?? widget.entry;
    // 音频舞台不需要 VideoController。无条件 watch 会在 build 时
    // 提前构造 mpv；MediaKit 初始化失败时还会把整页打成错误页。
    final VideoController? controller = entry.kind == MediaKind.audio
        ? null
        : ref.watch(videoControllerProvider);
    final Size size = MediaQuery.sizeOf(context);
    final bool isLandscape = size.width > size.height;
    _syncAutoPip(entry, state.playing);
    final bool pipSupported =
        ref.watch(pipSupportedProvider).asData?.value ?? false;

    // 屏幕常亮跟随「设置开关 × 是否正在播放」实时同步，
    // 此前只在进页面时读一次，暂停/改设置都不更新。
    ref.listen<bool>(
      playbackControllerProvider.select((PlaybackState s) => s.playing),
      (bool? prev, bool playing) {
        if (playing && ref.read(settingsProvider).screenAwakeWhilePlaying) {
          unawaited(WakelockPlus.enable());
        } else {
          unawaited(WakelockPlus.disable());
        }
      },
    );
    ref.listen<PlaybackState>(playbackControllerProvider, (
      PlaybackState? prev,
      PlaybackState next,
    ) {
      final String? err = next.error;
      if (err != null && err != prev?.error && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(err)));
      }
    });

    // 外部打开进入：返回键/手势/返回按钮一律退出应用；
    // 正常打开：返回上一页。决策走 backActionFor 纯函数。
    final bool externalLaunch = ref.watch(externalLaunchProvider);
    Future<void> handleBack() async {
      if (backActionFor(externalLaunch: externalLaunch) == BackAction.exitApp) {
        await ref.read(playbackControllerProvider.notifier).flushProgress();
        await ref.read(playbackControllerProvider.notifier).stopAndClear();
        await ExternalIntentChannel.exitApp();
      } else if (mounted) {
        await Navigator.of(context).maybePop();
      }
    }

    return PopScope(
      canPop: !externalLaunch,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          unawaited(
            ref.read(playbackControllerProvider.notifier).flushProgress(),
          );
        } else if (externalLaunch) {
          unawaited(handleBack());
        }
      },
      // 播放页整屏都是黑的，状态栏图标必须强制用浅色；
      // 否则浅色主题下全局给的是深色图标，在黑色画面上一片看不见。
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: <Widget>[
              Positioned.fill(
                child: entry.kind == MediaKind.audio
                    ? (_showLyrics
                          ? _LyricsStage(entry: entry, isLandscape: isLandscape)
                          : _AudioStage(entry: entry))
                    : controller == null
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            '播放引擎未就绪',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white70),
                          ),
                        ),
                      )
                    : Video(
                        controller: controller,
                        controls: (VideoState s) => const SizedBox.shrink(),
                        fit: BoxFit.contain,
                        fill: Colors.black,
                      ),
              ),

              // 手势层在最底下那层画面之上、控制层之下。
              // 歌词视图时不挂手势层：滚动与点行跳转要自己接手势，
              // 双击/横滑 seek 在歌词模式下让位（进度条与传输键仍可用）。
              // 画中画里同样不挂：小窗只有画面 + 系统播放/暂停按钮。
              if (!_inPip && !(entry.kind == MediaKind.audio && _showLyrics))
                Positioned.fill(
                  child: _GestureLayer(
                    onSeekBy: (Duration d) =>
                        ref.read(playbackControllerProvider.notifier).seekBy(d),
                    onScrubbing: (Duration target) {
                      ref
                          .read(playbackControllerProvider.notifier)
                          .seek(target);
                    },
                    onBoostStart: () => ref
                        .read(playbackControllerProvider.notifier)
                        .beginTemporaryBoost(2.0),
                    onBoostEnd: () => ref
                        .read(playbackControllerProvider.notifier)
                        .endTemporaryBoost(),
                  ),
                ),

              if (!_inPip && state.buffering && state.playing)
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),

              if (!_inPip)
                _Controls(
                  state: state,
                  entry: entry,
                  isLandscape: isLandscape,
                  showLyrics: _showLyrics,
                  onToggleLyrics: () =>
                      setState(() => _showLyrics = !_showLyrics),
                  showPip: pipSupported && entry.kind != MediaKind.audio,
                  onEnterPip: () => unawaited(_enterPip(entry, state.playing)),
                  onBack: () => unawaited(handleBack()),
                  onTogglePlay: () => ref
                      .read(playbackControllerProvider.notifier)
                      .togglePlay(),
                  onNext: () =>
                      ref.read(playbackControllerProvider.notifier).next(),
                  onPrevious: () =>
                      ref.read(playbackControllerProvider.notifier).previous(),
                  onSeek: (Duration d) =>
                      ref.read(playbackControllerProvider.notifier).seek(d),
                  onSeekBy: (Duration d) =>
                      ref.read(playbackControllerProvider.notifier).seekBy(d),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 音频播放时的舞台：没有画面，用封面与标题铺满整屏，避免一大片死黑。
///
/// 这里的文字颜色**必须显式写白**。主题是浅色的，`HazeType` 里的颜色都是
/// 近黑色，直接拿来画在黑底上等于没写字（截图里标题就是这样消失的）。
class _AudioStage extends ConsumerStatefulWidget {
  const _AudioStage({required this.entry});

  /// 当前条目（切歌时由播放状态换新，封面与种子随之更新）。
  final MediaEntry entry;

  @override
  ConsumerState<_AudioStage> createState() => _AudioStageState();
}

class _AudioStageState extends ConsumerState<_AudioStage>
    with WidgetsBindingObserver {
  /// 真频谱分析图是否已按本页要求挂上。只在非经典样式、未开
  /// 减少动态效果、且在前台时挂：分析图每秒约 500 行日志 +
  /// 16 路带通，经典样式/静态帧/后台挂着纯属耗电。离开页面、
  /// 切经典、切后台都摘；切歌重挂由控制器打开后统一处理
  /// （状态记在 equalizer.dart 的 af 管理里）。
  bool _spectrumWanted = false;
  bool _foreground = true;
  late final PlayerEngine _engine;
  Timer? _spectrumTimer;
  Timer? _spectrumDiagTimer;
  Uint8List? _coverBytesCache;
  MemoryImage? _coverImageCache;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _engine = ref.read(engineProvider);
    // 频谱图延迟挂：进页转场 + 打开文件 + 封面解码已经够忙，
    // af 重写（16 路带通建图）挤在首帧就是那一下顿。延迟 450ms
    // 后再挂，动效先模拟律动、真电平到后平滑混入，无感切换。
    _scheduleSpectrumSync(const Duration(milliseconds: 450));
  }

  void _scheduleSpectrumSync(Duration delay) {
    _spectrumTimer?.cancel();
    _spectrumTimer = Timer(delay, () {
      if (mounted) _syncSpectrum();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // 回前台同样延迟挂图；切后台立即摘（省电优先）。
    if (_foreground) {
      _scheduleSpectrumSync(const Duration(milliseconds: 300));
    } else {
      _spectrumTimer?.cancel();
      _syncSpectrum();
    }
  }

  @override
  void dispose() {
    _spectrumTimer?.cancel();
    _spectrumDiagTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_spectrumWanted) {
      _spectrumWanted = false;
      final Player? player = _engine.player;
      if (player != null) {
        unawaited(setSpectrumEnabled(player, false));
      }
      _engine.clearSpectrum();
    }
    super.dispose();
  }

  void _syncSpectrum() {
    final AppSettings settings = ref.read(settingsProvider);
    final bool want =
        _foreground &&
        settings.waveStyle != WaveStyle.classic &&
        !settings.reduceMotion;
    if (want == _spectrumWanted) return;
    final Player? player = _engine.player;
    if (player == null) {
      // 引擎还没因 open 构造出来时不为频谱提前构造；播放状态变化
      // 触发 rebuild 后会再次同步。初始化失败则保持模拟律动。
      _spectrumWanted = false;
      _engine.clearSpectrum();
      return;
    }
    _spectrumWanted = want;
    if (!want) _engine.clearSpectrum();
    unawaited(setSpectrumEnabled(player, want));
    if (want) {
      // 挂图 3 秒仍无真电平帧：打一条明确诊断，区分「图没挂上/
      // 日志没回来」与「电平太小」，不再靠猜幅度问题。
      _spectrumDiagTimer?.cancel();
      _spectrumDiagTimer = Timer(const Duration(seconds: 3), () {
        if (mounted &&
            _spectrumWanted &&
            _engine.spectrumLevels.value == null) {
          debugPrint('[spectrum] 挂图 3 秒未收到真电平帧，动效走模拟律动');
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final MediaEntry entry = widget.entry;
    final WaveStyle waveStyle = ref.watch(
      settingsProvider.select((AppSettings s) => s.waveStyle),
    );
    // 专辑封面：posterPath 已有文件优先，其次内嵌封面；
    // 还在读 / 没有封面时为 null，WaveArtwork 走种子渐变占位，
    // 读到后淡入中心圆。切歌换条目，provider 自动重读（有缓存）。
    final Uint8List? coverBytes = ref
        .watch(coverArtProvider(entry))
        .asData
        ?.value;
    final bool reduceMotion = ref.watch(
      settingsProvider.select((AppSettings s) => s.reduceMotion),
    );
    final bool playing = ref.watch(
      playbackControllerProvider.select((PlaybackState s) => s.playing),
    );
    // 不 watch position：它每秒变多次，整舞台跟着重建是进页/播放
    // 卡顿来源之一；律动相位由 WaveArtwork 自己的 ticker 推进，
    // 位置调制包络那点收益不值得整页重建。
    final double rate = ref.watch(
      playbackControllerProvider.select((PlaybackState s) => s.rate),
    );
    // 样式/减少动态效果变化后同步挂摘；只在变化时排一次，
    // 不再每次 build 都 addPostFrameCallback。
    ref.listen<WaveStyle>(
      settingsProvider.select((AppSettings s) => s.waveStyle),
      (WaveStyle? prev, WaveStyle next) => _scheduleSpectrumSync(Duration.zero),
    );
    ref.listen<bool>(
      settingsProvider.select((AppSettings s) => s.reduceMotion),
      (bool? prev, bool next) => _scheduleSpectrumSync(Duration.zero),
    );
    // 封面 provider 缓存：同字节复用同一 MemoryImage，
    // 避免重建时新 provider 触发图片缓存未命中/重解码。
    if (!identical(coverBytes, _coverBytesCache)) {
      _coverBytesCache = coverBytes;
      _coverImageCache = coverBytes == null ? null : MemoryImage(coverBytes);
    }
    final HazeColors haze = HazeColors.of(context);
    final Size size = MediaQuery.sizeOf(context);
    final bool landscape = size.width > size.height;
    // 封面/动效圆放大到参考占比：竖屏占宽 96%（上限 460），中心封面占舞台 88–92%，约屏幕宽 82–86%，并按
    // 舞台实际可用宽高收口（HazeLayout.playerArtworkSide），底部给
    // 标题+进度+传输键留出单手区，永不溢出。标题只在底部控制区
    // 出现一次（见 _Controls），舞台不再重复。

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          haze.accent.withValues(alpha: 0.14),
          const Color(0xFF101014),
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            HazeSpacing.lg,
            HazeSpacing.xl,
            HazeSpacing.lg,
            landscape ? HazeSpacing.xl : 336,
          ),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double side = HazeLayout.playerArtworkSide(
                screen: size,
                available: Size(constraints.maxWidth, constraints.maxHeight),
              );
              return Center(
                child: SizedBox(
                  width: side,
                  height: side,
                  child: WaveArtwork(
                    style: waveStyle,
                    seed: entry.title,
                    playing: playing,
                    rate: rate,
                    reduceMotion: reduceMotion,
                    borderRadius: HazeRadius.xl,
                    coverImage: _coverImageCache,
                    spectrum: _engine.spectrumLevels,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 歌词舞台：与音频封面舞台同底色，底部给标题+进度+传输键留位。
///
/// 本地优先，无本地歌词时按设置在线自动匹配（LRCLIB）。
class _LyricsStage extends ConsumerWidget {
  const _LyricsStage({required this.entry, required this.isLandscape});

  final MediaEntry entry;
  final bool isLandscape;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeColors haze = HazeColors.of(context);
    final AsyncValue<LyricsLoadResult> lyrics = ref.watch(
      lyricsProvider(entry),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          haze.accent.withValues(alpha: 0.14),
          const Color(0xFF101014),
        ),
      ),
      child: SafeArea(
        child: Padding(
          // 顶栏返回按钮占一行；底部控制区实测约 300 高
          // （标题+艺人+快捷排+进度+传输键+底边距，标题两行时更高），
          // 歌词区必须整体收在标题上方，预留不足就会与标题重叠
          // （真机截图：当前行被标题压住）。横屏同样有完整控制区，
          // 不能按旧估算只留 176。
          padding: EdgeInsets.only(top: 56, bottom: isLandscape ? 308 : 372),
          child: lyrics.when(
            data: (LyricsLoadResult result) => result.document == null
                ? LyricsEmptyView(entry: entry, message: result.message)
                : LyricsView(entry: entry, document: result.document!),
            loading: () => const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: HazeSpacing.lg),
                  Text('正在查找歌词…', style: TextStyle(color: Colors.white60)),
                ],
              ),
            ),
            error: (Object _, StackTrace _) => LyricsEmptyView(entry: entry),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 手势
class _GestureLayer extends StatefulWidget {
  const _GestureLayer({
    required this.onSeekBy,
    required this.onScrubbing,
    required this.onBoostStart,
    required this.onBoostEnd,
  });

  /// 相对跳转（双击左右两侧）。**传偏移量**：控制器自己把它加到当前位置上。
  final void Function(Duration) onSeekBy;

  final void Function(Duration) onScrubbing;
  final VoidCallback onBoostStart;
  final VoidCallback onBoostEnd;

  @override
  State<_GestureLayer> createState() => _GestureLayerState();
}

class _GestureLayerState extends State<_GestureLayer> {
  Offset? _doubleTapPosition;
  double _verticalStartValue = 0;
  double _verticalAccum = 0;
  bool _adjustingBrightness = false;
  bool _adjustingVolume = false;
  Duration _scrubTarget = Duration.zero;
  bool _scrubbing = false;
  double _scrubStartX = 0;
  Duration _scrubStartPosition = Duration.zero;
  bool _boosting = false;

  @override
  Widget build(BuildContext context) {
    final AppSettings settings = ProviderScope.containerOf(context)
        .read(settingsProvider);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTapDown: (TapDownDetails d) =>
          _doubleTapPosition = d.localPosition,
      onDoubleTap: () {
        final Offset? pos = _doubleTapPosition;
        if (pos == null) return;
        final double w = MediaQuery.sizeOf(context).width;
        final int seconds = settings.doubleTapSeekSeconds;
        if (pos.dx < w * 0.35) {
          widget.onSeekBy(Duration(seconds: -seconds));
        } else if (pos.dx > w * 0.65) {
          widget.onSeekBy(Duration(seconds: seconds));
        }
      },
      onLongPressStart: (_) {
        _boosting = true;
        widget.onBoostStart();
      },
      onLongPressEnd: (_) {
        _boosting = false;
        widget.onBoostEnd();
      },
      onVerticalDragStart: (DragStartDetails d) async {
        final double w = MediaQuery.sizeOf(context).width;
        _verticalAccum = 0;
        if (d.localPosition.dx < w / 2 && settings.gestureBrightness) {
          _adjustingBrightness = true;
          _adjustingVolume = false;
          _verticalStartValue = await ScreenBrightness.instance.application;
        } else if (settings.gestureVolume) {
          _adjustingVolume = true;
          _adjustingBrightness = false;
          _verticalStartValue = await VolumeController.instance.getVolume();
        }
      },
      onVerticalDragUpdate: (DragUpdateDetails d) async {
        final double h = MediaQuery.sizeOf(context).height;
        _verticalAccum += -d.delta.dy / (h * 0.7);
        final double target = (_verticalStartValue + _verticalAccum).clamp(
          0.0,
          1.0,
        );
        if (_adjustingBrightness) {
          await ScreenBrightness.instance.setApplicationScreenBrightness(
            target,
          );
        } else if (_adjustingVolume) {
          VolumeController.instance.setVolume(target);
        }
      },
      onVerticalDragEnd: (_) {
        _adjustingBrightness = false;
        _adjustingVolume = false;
      },
      onHorizontalDragStart: (DragStartDetails d) {
        if (!settings.gestureSeek) return;
        final PlaybackState st = ProviderScope.containerOf(context)
            .read(playbackControllerProvider);
        _scrubbing = true;
        _scrubStartX = d.localPosition.dx;
        _scrubStartPosition = st.position;
        _scrubTarget = st.position;
      },
      onHorizontalDragUpdate: (DragUpdateDetails d) {
        if (!_scrubbing) return;
        final double w = MediaQuery.sizeOf(context).width;
        // 整屏宽度横滑 ≈ 90 秒，跟主流播放器手感接近。
        final double deltaSeconds =
            (d.localPosition.dx - _scrubStartX) / w * 90;
        _scrubTarget =
            _scrubStartPosition + Duration(seconds: deltaSeconds.round());
        setState(() {});
      },
      onHorizontalDragEnd: (_) {
        if (!_scrubbing) return;
        _scrubbing = false;
        widget.onScrubbing(_scrubTarget);
        setState(() {});
      },
      child: _scrubbing
          ? Center(
              child: _ScrubIndicator(
                target: _scrubTarget,
                total: ProviderScope.containerOf(context)
                    .read(playbackControllerProvider)
                    .duration,
              ),
            )
          : (_boosting
                ? Center(
                    child: GlassSurface(
                      radius: HazeRadius.pill,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      child: Text(
                        '2× 加速播放中',
                        style: HazeType.of(context).headline,
                      ),
                    ),
                  )
                : const SizedBox.expand()),
    );
  }
}

class _ScrubIndicator extends StatelessWidget {
  const _ScrubIndicator({required this.target, required this.total});

  final Duration target;
  final Duration total;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    return GlassSurface(
      radius: HazeRadius.lg,
      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl, vertical: HazeSpacing.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '${formatDuration(target)} / ${formatDuration(total)}',
            style: type.title3.copyWith(color: Colors.white),
          ),
          const SizedBox(height: 6),
          Text('松手跳转', style: type.caption.copyWith(color: Colors.white60)),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ 控制层

class _Controls extends ConsumerWidget {
  const _Controls({
    required this.state,
    required this.entry,
    required this.isLandscape,
    required this.showLyrics,
    required this.onToggleLyrics,
    required this.showPip,
    required this.onEnterPip,
    required this.onBack,
    required this.onTogglePlay,
    required this.onNext,
    required this.onPrevious,
    required this.onSeek,
    required this.onSeekBy,
  });

  final PlaybackState state;
  final MediaEntry entry;
  final bool isLandscape;

  /// 歌词视图开关状态（仅音频显示入口）。
  final bool showLyrics;
  final VoidCallback onToggleLyrics;

  /// 画中画入口（仅视频且设备支持时显示在顶栏右侧）。
  final bool showPip;
  final VoidCallback onEnterPip;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final VoidCallback onNext;
  final VoidCallback onPrevious;

  /// 绝对定位：拖进度条、点轨道。
  final void Function(Duration) onSeek;

  /// 相对跳转：±10 秒那两颗按钮。
  ///
  /// **必须和 [onSeek] 是两个回调。** 上一版把这两颗按钮接到了 [onSeek] 上，
  /// 而它们传进来的是 `Duration(seconds: ±10)` 这种偏移量，于是变成
  /// "跳到第 -10 秒 / 第 +10 秒"，被控制器夹到 0 之后两颗按钮都回到开头。
  /// 接线错在参数语义，不在按钮也不在控制器。
  final void Function(Duration) onSeekBy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeType type = HazeType.of(context);
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
    // 手动切歌恒绕回：队首上一首→队尾、队尾下一首→队首，
    // 与循环模式无关（自动播完才按循环模式停/重放）。
    // 章节预读在页面 initState 延迟触发（见 _PlayerPageState），
    // 不在这里 watch：控制层随进度每秒重建，不该连带订阅章节。
    final bool canPrevious =
        state.canWrapNavigate || state.position > Duration.zero;
    final bool canNext = state.canWrapNavigate;

    // 渐变底必须 IgnorePointer：带 decoration 的 Container 全屏
    // 命中测试不透明，会把歌词的滚动/点行、视频手势层全部吞掉
    // （真机反馈歌词不能互动即源于此）。控制控件本身照常接手势，
    // 中间 Spacer 区不命中，触摸穿透到歌词/手势层。
    return Stack(
      children: <Widget>[
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Color(0x99000000),
                    Color(0x00000000),
                    Color(0x00000000),
                    Color(0xCC000000),
                  ],
                  stops: <double>[0, 0.25, 0.62, 1],
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Column(
            children: <Widget>[
              // 顶栏
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HazeSpacing.sm,
                  vertical: HazeSpacing.xs,
                ),
                child: Row(
                  children: <Widget>[
                    HazeCircleButton(
                      icon: HazeIcons.chevronLeft,
                      size: 40,
                      semanticLabel: '返回',
                      // 播放器背后永远是深色画面，所以底色用淡白玻璃、图标用纯白。
                      // 之前这里写的是黑色 scrim + 主题图标色（浅色主题下是近黑），
                      // 黑图标压黑底，按钮直接消失。
                      scrim: Colors.white.withValues(alpha: 0.16),
                      iconColor: Colors.white,
                      onTap: onBack,
                    ),
                    const SizedBox(width: HazeSpacing.sm),
                    // 音频的标题在底部控制区（封面下方、进度上方），顶栏只留返回；
                    // 视频顶栏保留标题/艺人。
                    Expanded(
                      child: entry.kind == MediaKind.audio
                          ? const SizedBox.shrink()
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: type.headline.copyWith(
                                    color: Colors.white,
                                  ),
                                ),
                                if (entry.artistName.isNotEmpty)
                                  Text(
                                    entry.artistName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: type.subheadline.copyWith(
                                      color: Colors.white70,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    // 顶栏右侧原来那颗「更多」已经删掉：同一个功能只留进度条上方那排里
                    // 的一个入口（第 4 颗），顶栏只负责返回与标题。
                    // 画中画是例外：它属于"离开这个页面"的动作，
                    // 放在顶栏右侧与返回对称，视频时才出现。
                    if (showPip)
                      HazeCircleButton(
                        icon: HazeIcons.pip,
                        size: 40,
                        semanticLabel: '画中画',
                        scrim: Colors.white.withValues(alpha: 0.16),
                        iconColor: Colors.white,
                        onTap: onEnterPip,
                      ),
                  ],
                ),
              ),
              const Spacer(),

              // 底部控制坞（2026-12-24 重构）：一块圆角面板收齐
              // 标题+当前音效设置 → 进度 → 传输键 → 动作坞。
              // 面板半透明深色，压在视频/动效上都立得住；总高与旧
              // 控制区相当，舞台/歌词底部预留已同步校准（竖屏）。
              Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: HazeLayout.playerControlsMaxWidth,
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      HazeSpacing.md,
                      0,
                      HazeSpacing.md,
                      padding.bottom > 0 ? padding.bottom : HazeSpacing.md,
                    ),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(
                        HazeSpacing.lg,
                        HazeSpacing.lg,
                        HazeSpacing.lg,
                        HazeSpacing.sm,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xD91B1B1F),
                        borderRadius: BorderRadius.circular(HazeRadius.xl),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.10),
                          width: 0.5,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (entry.kind == MediaKind.audio)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        entry.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: type.title3.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (entry.artistName.isNotEmpty ||
                                          entry.album.isNotEmpty) ...<Widget>[
                                        const SizedBox(height: HazeSpacing.xs),
                                        Text(
                                          <String>[
                                            if (entry.artistName.isNotEmpty)
                                              entry.artistName,
                                            if (entry.album.isNotEmpty)
                                              entry.album,
                                          ].join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: type.subheadline.copyWith(
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                // 当前音效附加设置：只有当前开启的音效有
                                // 附加设置时才显示，没有自动隐藏不占位。
                                if (_currentEffectHasSettings(
                                  ref.watch(settingsProvider),
                                ))
                                  HazeCircleButton(
                                    icon: HazeIcons.equalizer,
                                    size: 44,
                                    semanticLabel: '当前音效设置',
                                    scrim: Colors.white.withValues(alpha: 0.16),
                                    iconColor: Colors.white,
                                    onTap: () => unawaited(
                                      _showCurrentEffectSettings(context, ref),
                                    ),
                                  ),
                              ],
                            ),
                          _SeekBar(
                            position: state.position,
                            duration: state.duration > Duration.zero
                                ? state.duration
                                : entry.duration,
                            onSeek: onSeek,
                          ),
                          _TransportRow(
                            state: state,
                            canPrevious: canPrevious,
                            canNext: canNext,
                            onTogglePlay: onTogglePlay,
                            onNext: onNext,
                            onPrevious: onPrevious,
                            onSeekBy: onSeekBy,
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: HazeSpacing.xs,
                            ),
                            child: SizedBox(
                              height: 0.5,
                              child: ColoredBox(color: Color(0x2EFFFFFF)),
                            ),
                          ),
                          _QuickActionRow(
                            isAudio: entry.kind == MediaKind.audio,
                            showLyrics: showLyrics,
                            onLyrics: onToggleLyrics,
                            onRate: () => _showRateSheet(
                              context,
                              ref,
                              ref.read(playbackControllerProvider.notifier),
                              state.rate,
                            ),
                            onEqualizer: () => _showEqualizerSheet(context, ref),
                            onPlaylist: () => _showQueueSheet(context, ref),
                            onMore: () => _showMoreSheet(
                              context,
                              ref,
                              showLyrics: showLyrics,
                              onToggleLyrics: onToggleLyrics,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SeekBar extends StatefulWidget {
  const _SeekBar({
    required this.position,
    required this.duration,
    required this.onSeek,
  });

  final Duration position;
  final Duration duration;
  final void Function(Duration) onSeek;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _dragRatio;

  @override
  Widget build(BuildContext context) {
    final HazeType type = HazeType.of(context);
    final Duration total = widget.duration;
    final double progress = _dragRatio ?? clampProgress(widget.position, total);
    final Duration shown = _dragRatio == null
        ? widget.position
        : Duration(milliseconds: (total.inMilliseconds * _dragRatio!).round());

    return Column(
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            void update(double dx) {
              final double ratio = (dx / constraints.maxWidth).clamp(0.0, 1.0);
              setState(() => _dragRatio = ratio);
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (DragStartDetails d) =>
                  update(d.localPosition.dx),
              onHorizontalDragUpdate: (DragUpdateDetails d) =>
                  update(d.localPosition.dx),
              onHorizontalDragEnd: (_) {
                final double? ratio = _dragRatio;
                if (ratio != null) {
                  widget.onSeek(
                    Duration(
                      milliseconds: (total.inMilliseconds * ratio).round(),
                    ),
                  );
                }
                setState(() => _dragRatio = null);
              },
              onTapDown: (TapDownDetails d) => update(d.localPosition.dx),
              onTapUp: (_) {
                final double? ratio = _dragRatio;
                if (ratio != null) {
                  widget.onSeek(
                    Duration(
                      milliseconds: (total.inMilliseconds * ratio).round(),
                    ),
                  );
                }
                setState(() => _dragRatio = null);
              },
              child: SizedBox(
                height: HazeLayout.minTouchTarget,
                child: Center(
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: <Widget>[
                      Container(
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: progress,
                        child: Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment(progress * 2 - 1, 0),
                        child: Container(
                          width: _dragRatio == null ? 10 : 16,
                          height: _dragRatio == null ? 10 : 16,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              formatDuration(shown),
              style: type.numeric.copyWith(color: Colors.white70),
            ),
            Text(
              formatDuration(total),
              style: type.numeric.copyWith(color: Colors.white70),
            ),
          ],
        ),
      ],
    );
  }
}

class _TransportRow extends StatelessWidget {
  const _TransportRow({
    required this.state,
    required this.canPrevious,
    required this.canNext,
    required this.onTogglePlay,
    required this.onNext,
    required this.onPrevious,
    required this.onSeekBy,
  });

  final PlaybackState state;

  /// 是否允许前后切歌。由 [_Controls] 按循环模式算好传进来：
  /// 队列首尾能不能绕，取决于用户选的循环方式，而不是队列本身。
  final bool canPrevious;
  final bool canNext;

  final VoidCallback onTogglePlay;
  final VoidCallback onNext;
  final VoidCallback onPrevious;

  /// 相对跳转。±10 秒按钮传的是偏移量，不是目标位置（见 [_Controls.onSeekBy]）。
  final void Function(Duration) onSeekBy;

  @override
  Widget build(BuildContext context) {
    // 传输键：播放 72 主键，跳过/±10 各 56 触控目标；
    // 窄屏收间距，保证 320 宽不溢出。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double gap = constraints.maxWidth < 360
            ? HazeSpacing.xs
            : HazeSpacing.lg;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            _RoundIcon(
              icon: HazeIcons.skipPrevious,
              size: 30,
              semanticLabel: '上一首',
              onTap: canPrevious ? onPrevious : null,
            ),
            SizedBox(width: gap),
            _RoundIcon(
              icon: HazeIcons.seekBack10,
              size: 28,
              semanticLabel: '后退 10 秒',
              onTap: () => onSeekBy(const Duration(seconds: -10)),
            ),
            SizedBox(width: gap),
            Semantics(
              label: state.playing ? '暂停' : '播放',
              button: true,
              child: GestureDetector(
                onTap: onTogglePlay,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: HazeIcon(
                    state.playing ? HazeIcons.pause : HazeIcons.play,
                    size: 36,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
            _RoundIcon(
              icon: HazeIcons.seekForward10,
              size: 28,
              semanticLabel: '前进 10 秒',
              onTap: () => onSeekBy(const Duration(seconds: 10)),
            ),
            SizedBox(width: gap),
            _RoundIcon(
              icon: HazeIcons.skipNext,
              size: 30,
              semanticLabel: '下一首',
              onTap: canNext ? onNext : null,
            ),
          ],
        );
      },
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({
    required this.icon,
    required this.size,
    this.onTap,
    this.semanticLabel,
  });

  final HazeIconData icon;
  final double size;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      button: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 56,
          height: 56,
          child: Center(
            child: HazeIcon(
              icon,
              size: size,
              color: onTap == null ? Colors.white24 : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// 进度条正上方那排快捷入口：倍速 · 均衡器 · 播放列表 · 更多。
///
/// 这一排**取代**了原来底部那行 chip（1.0× / 字幕 / 音轨 / 定时 / 循环）：
/// 同一个功能只许有一个入口，所以字幕、睡眠定时、循环都收进「更多」，
/// 而倍速与播放列表升格成独立按钮。
///
/// **只有图标，没有文字。** 那行小字去掉之后，名字改由 [Semantics] 的 label 承担——
/// 看得见的字没了，不等于这个按钮没有名字（读屏与长按提示读的都是那个 label）。
/// 行高不再由小字撑，而是按 44 的热区来定，图标在热区里居中，
/// 所以这一排和进度条之间仍是一段干净的留白。
///
/// 仍然不用玻璃胶囊：这一排压在纯黑画面上，胶囊的半透明底会在黑底上糊成一团，
/// 纯白图标反而最清楚，也正好和传输键那一排的重量感对齐。
class _QuickActionRow extends StatelessWidget {
  const _QuickActionRow({
    required this.isAudio,
    required this.showLyrics,
    required this.onLyrics,
    required this.onRate,
    required this.onEqualizer,
    required this.onPlaylist,
    required this.onMore,
  });

  /// 音频多一颗「歌词」（本地 .lrc / 内嵌）；视频没有歌词入口。
  final bool isAudio;
  final bool showLyrics;
  final VoidCallback onLyrics;
  final VoidCallback onRate;
  final VoidCallback onEqualizer;
  final VoidCallback onPlaylist;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    // 每颗均分行宽：间距是"均分"算出来的，不是靠 spaceEvenly 撞出来的，
    // 图标中心与进度条整条宽度对齐。音频 5 颗、视频 4 颗。
    return Row(
      children: <Widget>[
        Expanded(
          child: _QuickAction(
            icon: HazeIcons.speed,
            label: '倍速',
            onTap: onRate,
          ),
        ),
        Expanded(
          child: _QuickAction(
            icon: HazeIcons.equalizer,
            label: '音效',
            onTap: onEqualizer,
          ),
        ),
        if (isAudio)
          Expanded(
            child: _QuickAction(
              icon: HazeIcons.lyrics,
              label: '歌词',
              selected: showLyrics,
              onTap: onLyrics,
            ),
          ),
        Expanded(
          child: _QuickAction(
            icon: HazeIcons.playlist,
            label: '播放列表',
            onTap: onPlaylist,
          ),
        ),
        Expanded(
          child: _QuickAction(icon: HazeIcons.more, label: '更多', onTap: onMore),
        ),
      ],
    );
  }
}

/// 快捷入口里的一颗：只有图标。
///
/// 图标仍是 22，热区却要独立成立：文字没了之后，再没有别的东西替它兜住手指的范围。
/// 高度由 [minTapTarget] 钉住（44），宽度来自外层 [Expanded] 给的四分之一行宽
/// （最窄的手机上也有 70 多），图标在其中居中——上下各留 11，看着不挤，也够按。
class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final HazeIconData icon;

  /// 中文名。**不再画出来**，只交给 [Semantics]：读屏与长按提示靠它。
  final String label;

  final VoidCallback onTap;

  /// 开关型入口（如歌词）的选中态：图标转强调色 + 底部小点。
  final bool selected;

  /// 最小点击热区（逻辑像素）。
  static const double minTapTarget = 56;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      button: true,
      child: PressableScale(
        onTap: onTap,
        scale: 0.92,
        child: SizedBox(
          height: minTapTarget,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              HazeIcon(
                icon,
                size: 24,
                color: selected ? HazeColors.of(context).accent : Colors.white,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              Text(
                label,
                style: HazeType.of(context).caption2.copyWith(
                  color: selected
                      ? HazeColors.of(context).accent
                      : Colors.white70,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「更多」弹层里那颗循环按钮的短文案（两个字，跟在"循环播放 · "后面）。
String _loopShortLabel(LoopMode mode) => switch (mode) {
  LoopMode.off => '顺序',
  LoopMode.one => '单曲',
  LoopMode.all => '列表',
  LoopMode.shuffle => '随机',
};

// ------------------------------------------------------------------ 弹层

/// 进度条上方那排里第 4 颗「更多」打开的弹层。
///
/// 屏幕旋转按钮换成了它：旋转在手机上是系统自己会做的事，而字幕、睡眠定时、
/// 循环这些入口原先散在底部工具行与顶栏两处。顶栏那颗「更多」已经删掉，
/// 现在这是唯一入口，里面按"轨道类 → 怎么播 → 离开时才用"的顺序排列。
///
/// 弹层里的文字必须显式给白色：浅色主题下 [HazeType] 是近黑色，
/// 压在黑色画面上等于没写字。
///
/// **这里不再放倍速与播放列表。** 它们已经升格成进度条上方那排的独立按钮，
/// 同一个功能留两个入口，用户就得先猜"哪个才是真的"。
Future<void> _showMoreSheet(
  BuildContext context,
  WidgetRef ref, {
  required bool showLyrics,
  required VoidCallback onToggleLyrics,
}) async {
  final PlaybackState state = ref.read(playbackControllerProvider);
  final LoopMode loop = ref.read(settingsProvider).loopMode;
  final Duration? sleep = state.sleepRemaining;
  final int audioTrackCount = ref.read(audioTracksProvider).length;
  final AsyncValue<List<MediaChapter>> chapters = state.current == null
      ? const AsyncValue<List<MediaChapter>>.data(<MediaChapter>[])
      : ref.read(chaptersProvider(state.current!.id));
  final bool isFavorite =
      state.current != null &&
      (ref
              .read(favoriteIdsProvider)
              .asData
              ?.value
              .contains(state.current!.id) ??
          false);
  final CastState cast = ref.read(castControllerProvider);
  final bool inLibrary = state.current != null && !state.current!.isExternal;

  final String? picked = await showHazeGlassSheet<String>(
    context,
    title: '更多',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    children: <Widget>[
      HazeSheetRow(
        label: isFavorite ? '取消收藏' : '收藏',
        selected: isFavorite,
        onTap: () => Navigator.of(context).pop('favorite'),
      ),
      HazeSheetRow(
        label: '字幕',
        onTap: () => Navigator.of(context).pop('subtitle'),
      ),
      // 歌词只有本地来源（同目录 .lrc / 内嵌），文案如实标注。
      if (state.current?.kind == MediaKind.audio)
        HazeSheetRow(
          label: '歌词（本地）',
          selected: showLyrics,
          onTap: () => Navigator.of(context).pop('lyrics'),
        ),
      // 章节：有章节显示计数可点；确认无章节时禁用并说明；
      // 还在读取时也可点（弹层里等结果），不让入口凭空消失。
      HazeSheetRow(
        label: chapters.when(
          data: (List<MediaChapter> list) =>
              list.isEmpty ? '章节 · 无章节' : '章节 · ${list.length} 章',
          loading: () => '章节 · 读取中…',
          error: (Object _, StackTrace _) => '章节 · 无章节',
        ),
        color: chapters.asData?.value.isEmpty ?? false ? Colors.white38 : null,
        onTap: () => Navigator.of(context).pop('chapters'),
      ),
      // 音轨：多于一条时才出现（单音轨文件点了没变化，只会让人困惑）。
      if (audioTrackCount > 1)
        HazeSheetRow(
          label: '音轨 · $audioTrackCount 条',
          onTap: () => Navigator.of(context).pop('audio'),
        ),
      HazeSheetRow(
        label: state.abLoop.label,
        selected: state.abLoop.isActive,
        onTap: () => Navigator.of(context).pop('ab'),
      ),
      //
      // 循环：点一下换下一种，文案与勾选跟着当前模式走。
      // 「顺序播放」是默认状态，不勾（就是没开循环）。
      HazeSheetRow(
        label: '循环播放 · ${_loopShortLabel(loop)}',
        selected: loop != LoopMode.off,
        onTap: () => Navigator.of(context).pop('loop'),
      ),
      HazeSheetRow(
        label: state.sleepAtTrackEnd
            ? '睡眠定时 · 播完这一集'
            : (sleep == null ? '睡眠定时' : '睡眠定时 · ${formatDuration(sleep)}'),
        selected: sleep != null || state.sleepAtTrackEnd,
        onTap: () => Navigator.of(context).pop('sleep'),
      ),
      // 投屏（DLNA）：会话中显示设备名，点进去可控制/停止。
      if (inLibrary)
        HazeSheetRow(
          label: cast.active ? '投屏中 · ${cast.renderer!.name}' : '投屏（DLNA）',
          selected: cast.active,
          onTap: () => Navigator.of(context).pop('cast'),
        ),
      if (inLibrary)
        HazeSheetRow(
          label: '编辑信息',
          onTap: () => Navigator.of(context).pop('edit'),
        ),
      if (inLibrary)
        HazeSheetRow(
          label: '重命名源文件',
          onTap: () => Navigator.of(context).pop('rename'),
        ),
      if (inLibrary)
        HazeSheetRow(
          label: '删除源文件',
          color: Colors.redAccent,
          onTap: () => Navigator.of(context).pop('delete'),
        ),
    ],
  );
  if (picked == null || !context.mounted) return;

  if (picked == 'favorite') {
    final MediaEntry? current = state.current;
    if (current != null) {
      final bool now = await ref
          .read(favoritesRepositoryProvider)
          .toggle(current.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(now ? '已加入收藏' : '已取消收藏')));
      }
    }
  } else if (picked == 'ab') {
    ref.read(playbackControllerProvider.notifier).advanceAbLoop();
  } else if (picked == 'audio') {
    await _showAudioTrackSheet(context, ref);
  } else if (picked == 'subtitle') {
    await _showSubtitleSheet(context, ref);
  } else if (picked == 'lyrics') {
    onToggleLyrics();
  } else if (picked == 'chapters') {
    await _showChapterSheet(context, ref);
  } else if (picked == 'loop') {
    // 循环是"状态"而不是"弹层"：这一行点一下直接切到下一种模式，
    // 不再弹第二层让用户确认。四种模式转一圈回到原点是刻意的取舍——
    // 循环方式只有 4 个值，多一层确认比转一圈更烦。
    // 循环顺序决策走 Rust 纯函数，Dart 同语义回退。
    final int nextIndex =
        RustCore.loopModeNext(loop.index) ??
        (loop.index + 1) % LoopMode.values.length;
    final LoopMode next = LoopMode.values[nextIndex];
    ref.read(settingsProvider.notifier).setLoopMode(next);
  } else if (picked == 'sleep') {
    await _showSleepSheet(
      context,
      ref.read(playbackControllerProvider.notifier),
      sleepAtTrackEnd: state.sleepAtTrackEnd,
    );
  } else if (picked == 'cast' && state.current != null) {
    await showCastSheet(context, ref, state.current!);
  } else if (picked == 'edit' && state.current != null) {
    await editMetadataFlow(context, ref, state.current!);
  } else if (picked == 'rename' && state.current != null) {
    await renameSourceFlow(context, ref, state.current!);
    // 重命名正在播的条目会停播清状态：退出播放页回列表续播。
    if (context.mounted &&
        ref.read(playbackControllerProvider).current == null) {
      await Navigator.of(context).maybePop();
    }
  } else if (picked == 'delete' && state.current != null) {
    await deleteSourceFlow(context, ref, state.current!);
    // 当前条目已删除停播：退出播放页回列表，别留在一个无条目的页面。
    if (context.mounted &&
        ref.read(playbackControllerProvider).current == null) {
      await Navigator.of(context).maybePop();
    }
  }
}

/// 播放列表：当前队列。点某一条直接跳过去，队列本身不丢。
///
/// **只占半屏。** 队列动不动几十条，不封顶的话这张表会一路顶到屏幕上方，
/// 把正在播的画面整块盖住；封到一半之后，超出部分在弹层里滚，
/// 勾选（当前项）与"点一条就跳"的行为都由 [HazeSheetRow] 原样保留。
Future<void> _showQueueSheet(BuildContext context, WidgetRef ref) async {
  final PlaybackState state = ref.read(playbackControllerProvider);
  final List<MediaEntry> queue = state.queue;
  if (queue.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('播放列表是空的')));
    return;
  }
  await showHazeGlassSheet<MediaEntry>(
    context,
    title: '播放列表',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '共 ${queue.length} 项 · 正在播放第 ${state.index + 1} 项',
    maxHeightFactor: 0.5,
    children: <Widget>[
      for (int i = 0; i < queue.length; i++)
        HazeSheetRow(
          label: queue[i].title,
          subtitle:
              '第 ${i + 1} 项${queue[i].artistName.isEmpty ? '' : ' · ${queue[i].artistName}'}',
          trailingText: queue[i].duration > Duration.zero
              ? formatDuration(queue[i].duration)
              : null,
          selected: i == state.index,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          onTap: () => Navigator.of(context).pop(queue[i]),
        ),
    ],
  ).then((MediaEntry? picked) async {
    // 点当前正在播的那条只是关弹层，不要从头重播。
    if (picked == null || picked.id == state.current?.id) return;
    await ref
        .read(playbackControllerProvider.notifier)
        .playEntry(picked, queue: queue);
  });
}

/// 倍速弹层：一条带刻度的滑杆。
///
/// **只有用户真正确认（拖动后按「完成」/「恢复 1.0×」）时才回写设置。**
/// 上一版在弹层打开的一瞬间就把"当前倍速"写进 `settings.defaultRate`，
/// 于是取消也照样生效；再叠上"每次打开文件都重新 setRate"，换一首歌倍速
/// 就自己变了。现在 defaultRate 只表示"应用启动后的初始倍速"。
Future<void> _showRateSheet(
  BuildContext context,
  WidgetRef ref,
  PlaybackController controller,
  double current,
) async {
  await showHazeGlassSheet<double>(
    context,
    title: '播放速度',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '0.5× – 3.0×，每档 0.1×',
    children: <Widget>[_RatePanel(initial: current)],
  ).then((double? value) async {
    if (value == null) return;
    await controller.setRate(value);
    ref.read(settingsProvider.notifier).setDefaultRate(value);
  });
}

/// 倍速滑杆本体：大号当前值 + 带刻度的滑杆 + 三个动作。
class _RatePanel extends StatefulWidget {
  const _RatePanel({required this.initial});

  final double initial;

  @override
  State<_RatePanel> createState() => _RatePanelState();
}

class _RatePanelState extends State<_RatePanel> {
  /// 状态存"第几个 0.1 档"，不存 double：
  /// 刻度本来就是整数档，这样不会攒出 1.4000000000000001 这种浮点噪声。
  late int _step = _snap(widget.initial);

  static int _snap(double rate) {
    final int step = (rate * 10).round();
    // 旧版本允许 0.25× / 4×，落在新刻度之外。夹回来，别让滑块一开始就顶死在一端。
    return step < _RateTrack.minStep
        ? _RateTrack.minStep
        : (step > _RateTrack.maxStep ? _RateTrack.maxStep : step);
  }

  double get _value => _step / 10;

  @override
  Widget build(BuildContext context) {
    final HazeType type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.xl,
        0,
        HazeSpacing.xl,
        HazeSpacing.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '${_value.toStringAsFixed(1)}×',
            textAlign: TextAlign.center,
            // numeric 自带等宽数字：拖动时数字不会左右跳。
            style: type.numeric.copyWith(
              fontSize: 34,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: HazeSpacing.lg),
          _RateTrack(
            step: _step,
            onChanged: (int step) => setState(() => _step = step),
          ),
          const SizedBox(height: HazeSpacing.md),
          Row(
            children: <Widget>[
              _SheetAction(
                label: '恢复 1.0×',
                color: Colors.white70,
                // 重置本身就是一次明确的确认：直接按 1.0× 收工，
                // 不必让人先点它再点「完成」。
                onTap: () => Navigator.of(context).pop(1.0),
              ),
              const Spacer(),
              _SheetAction(
                label: '取消',
                color: Colors.white70,
                onTap: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: HazeSpacing.lg),
              _SheetAction(
                label: '完成',
                color: Colors.black,
                filled: true,
                onTap: () => Navigator.of(context).pop(_value),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 弹层底部的一个文字动作。[filled] 为真时是实心白胶囊（主操作）。
class _SheetAction extends StatelessWidget {
  const _SheetAction({
    required this.label,
    required this.color,
    required this.onTap,
    this.filled = false,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final Widget text = Text(
      label,
      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color),
    );
    return PressableScale(
      onTap: onTap,
      child: filled
          ? Container(
              padding: const EdgeInsets.symmetric(
                horizontal: HazeSpacing.xl,
                vertical: HazeSpacing.md,
              ),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(HazeRadius.pill),
              ),
              child: text,
            )
          : Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HazeSpacing.sm,
                vertical: HazeSpacing.md,
              ),
              child: text,
            ),
    );
  }
}

/// 带刻度的倍速滑杆。
///
/// 没有用 Material 的 `Slider`：它的可视轨道左右各缩进半个滑块的宽度，
/// 刻度线要和轨道严格对齐，就得把那套内缩计算再抄一遍（而且随主题变）。
/// 这里轨道、滑块、刻度共用同一段"滑块中心可走的区间"，
/// 对齐是几何上的必然，不靠凑数。
class _RateTrack extends StatelessWidget {
  const _RateTrack({required this.step, required this.onChanged});

  /// 0.1× 为一档：5 = 0.5×，30 = 3.0×。
  static const int minStep = 5;
  static const int maxStep = 30;

  /// 滑块半径。轨道两端各留出这么多，滑块中心才能压到首尾刻度上。
  static const double thumbRadius = 10;

  final int step;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final double span = width - thumbRadius * 2;
        if (span <= 0) return const SizedBox.shrink();
        final double fraction = (step - minStep) / (maxStep - minStep);

        void emit(double dx) {
          final double ratio = ((dx - thumbRadius) / span).clamp(0.0, 1.0);
          final int next = (minStep + ratio * (maxStep - minStep)).round();
          if (next != step) onChanged(next);
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          // 滑杆与刻度都按整行宽度铺开，两者的起点和终点必须重合。
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              height: HazeLayout.minTouchTarget,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (TapDownDetails d) => emit(d.localPosition.dx),
                onHorizontalDragStart: (DragStartDetails d) =>
                    emit(d.localPosition.dx),
                onHorizontalDragUpdate: (DragUpdateDetails d) =>
                    emit(d.localPosition.dx),
                child: Stack(
                  children: <Widget>[
                    // 槽
                    Positioned(
                      left: thumbRadius,
                      right: thumbRadius,
                      top: 16,
                      height: 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    // 已走过的一段
                    Positioned(
                      left: thumbRadius,
                      top: 16,
                      height: 4,
                      width: span * fraction,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    // 滑块：盒子左边缘 = 已走过的一段，所以中心正好落在
                    // thumbRadius + span * fraction 上，与刻度同源。
                    Positioned(
                      left: span * fraction,
                      top: 8,
                      width: thumbRadius * 2,
                      height: thumbRadius * 2,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              height: 26,
              width: double.infinity,
              child: CustomPaint(
                painter: const _RateTicksPainter(inset: thumbRadius),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 滑杆下面的刻度尺。
///
/// 长刻度（带数字）落在 0.5× / 1.0× / 2.0× / 3.0×——起点 0.5× 也算一个，
/// 否则第一格没有标签，看着像少画了一根。其余每 0.1× 一格短线。
class _RateTicksPainter extends CustomPainter {
  const _RateTicksPainter({required this.inset});

  /// 与 [_RateTrack.thumbRadius] 一致：刻度必须从滑块中心可达的位置起算。
  final double inset;

  static const List<int> _majorSteps = <int>[5, 10, 20, 30];

  @override
  void paint(Canvas canvas, Size size) {
    final double span = size.width - inset * 2;
    if (span <= 0) return;
    final Paint minor = Paint()
      ..color = Colors.white24
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    final Paint major = Paint()
      ..color = Colors.white54
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;

    for (int step = _RateTrack.minStep; step <= _RateTrack.maxStep; step++) {
      final double x =
          inset +
          span *
              ((step - _RateTrack.minStep) /
                  (_RateTrack.maxStep - _RateTrack.minStep));
      final bool isMajor = _majorSteps.contains(step);
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, isMajor ? 8 : 4),
        isMajor ? major : minor,
      );
      if (!isMajor) continue;
      final TextPainter label = TextPainter(
        text: TextSpan(
          text: (step / 10).toStringAsFixed(1),
          style: const TextStyle(
            fontSize: 10,
            height: 1,
            color: Colors.white70,
            fontFamily: HazeFonts.primary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      // 两端的标签（0.5× 与 3.0×）居中会顶出画布，夹回可视范围内。
      final double dx = (x - label.width / 2).clamp(
        0.0,
        size.width - label.width,
      );
      label.paint(canvas, Offset(dx, 12));
    }
  }

  @override
  bool shouldRepaint(_RateTicksPainter oldDelegate) =>
      oldDelegate.inset != inset;
}

/// 章节弹层：当前章节高亮、点一章跳转。无章节时如实说明
/// （入口行已禁用样式，这里再兜底一句，读取中点进来也能等到结果）。
Future<void> _showChapterSheet(BuildContext context, WidgetRef ref) async {
  final MediaEntry? current = ref.read(playbackControllerProvider).current;
  if (current == null) return;
  final MediaChapter? picked = await showHazeGlassSheet<MediaChapter>(
    context,
    title: '章节',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    maxHeightFactor: 0.5,
    children: <Widget>[_ChapterList(entryId: current.id)],
  );
  if (picked != null && context.mounted) {
    await ref.read(playbackControllerProvider.notifier).seek(picked.start);
  }
}

class _ChapterList extends ConsumerWidget {
  const _ChapterList({required this.entryId});

  final String entryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<MediaChapter>> chapters = ref.watch(
      chaptersProvider(entryId),
    );
    final Duration position = ref.watch(
      playbackControllerProvider.select((PlaybackState s) => s.position),
    );
    return chapters.when(
      data: (List<MediaChapter> list) {
        if (list.isEmpty) {
          return const Padding(
            padding: EdgeInsets.fromLTRB(
              HazeSpacing.xl,
              HazeSpacing.md,
              HazeSpacing.xl,
              HazeSpacing.lg,
            ),
            child: Text('这个文件没有章节信息。', style: TextStyle(color: Colors.white60)),
          );
        }
        final int active = currentChapterIndex(list, position);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final MediaChapter chapter in list)
              HazeSheetRow(
                label: chapter.title,
                subtitle: '第 ${chapter.index + 1} 章',
                trailingText: formatDuration(chapter.start),
                selected: chapter.index == active,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                onTap: () => Navigator.of(context).pop(chapter),
              ),
          ],
        );
      },
      loading: () => const Padding(
        padding: EdgeInsets.all(HazeSpacing.xl),
        child: Center(child: CircularProgressIndicator(color: Colors.white)),
      ),
      error: (Object _, StackTrace _) => const Padding(
        padding: EdgeInsets.fromLTRB(
          HazeSpacing.xl,
          HazeSpacing.md,
          HazeSpacing.xl,
          HazeSpacing.lg,
        ),
        child: Text('这个文件没有章节信息。', style: TextStyle(color: Colors.white60)),
      ),
    );
  }
}

/// 字幕弹层：关闭字幕 / 内嵌轨 / 已加载外挂轨 / 加载外挂字幕文件。
///
/// 没有任何字幕轨时也打开弹层——「加载外挂字幕文件」正是给
/// 这种文件用的，此前直接提示"没有可切换的字幕轨"就把路堵死了。
Future<void> _showSubtitleSheet(BuildContext context, WidgetRef ref) async {
  final List<TrackChoice> tracks = ref.read(subtitleTracksProvider);
  final PlayerEngine engine = ref.read(engineProvider);
  final Object? choice = await showHazeGlassSheet<Object>(
    context,
    title: '字幕',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: tracks.isEmpty ? '这个文件没有内嵌字幕轨，可加载外挂字幕' : null,
    children: <Widget>[
      HazeSheetRow(
        label: '关闭字幕',
        selected: engine.subtitleOff,
        color: Colors.white70,
        // 用哨兵值区分「关闭字幕」与「划掉弹层」（后者返回 null）。
        onTap: () => Navigator.of(context).pop('__off__'),
      ),
      for (final TrackChoice t in tracks)
        HazeSheetRow(
          label: t.isExternal ? '${t.label}（外挂）' : t.label,
          selected: t.isDefault,
          onTap: () => Navigator.of(context).pop(t),
        ),
      HazeSheetRow(
        label: '加载外挂字幕文件…',
        subtitle: '支持 srt / ass / vtt 等',
        onTap: () => Navigator.of(context).pop('__load__'),
      ),
    ],
  );
  if (!context.mounted || choice == null) return;
  if (choice == '__off__') {
    await engine.disableSubtitle();
  } else if (choice == '__load__') {
    await _loadExternalSubtitle(context, ref);
  } else if (choice is TrackChoice) {
    await engine.selectSubtitleTrack(choice.id);
  }
}

/// 系统文件选择器选外挂字幕 → 加载到 mpv 并选中。
///
/// file_picker 在 Android 上把选中文件拷到应用缓存并给本地路径，
/// mpv 直接读；个别平台只给 content URI 时把字节落到临时文件。
/// 加载结果以引擎轮询轨道列表为准，如实提示成功/失败。
Future<void> _loadExternalSubtitle(BuildContext context, WidgetRef ref) async {
  final PlayerEngine engine = ref.read(engineProvider);
  PlatformFile? picked;
  try {
    picked = await FilePicker.pickFile(
      dialogTitle: '选择字幕文件',
      type: FileType.custom,
      allowedExtensions: externalSubtitleExtensions,
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法打开文件选择器：$e')));
    }
    return;
  }
  if (picked == null || !context.mounted) return; // 用户取消
  if (!isSupportedSubtitleFile(picked.name)) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('不支持的字幕格式，请选择 srt / ass / vtt 等文件')),
    );
    return;
  }

  String? path = picked.path;
  if (path == null) {
    try {
      final List<int> bytes = await picked.xFile.readAsBytes();
      final Directory dir = await getTemporaryDirectory();
      final File temp = File(
        '${dir.path}/haze_subtitle_${DateTime.now().millisecondsSinceEpoch}_${picked.name}',
      );
      await temp.writeAsBytes(bytes, flush: true);
      path = temp.path;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('读取字幕文件失败：$e')));
      }
      return;
    }
  }
  if (!context.mounted) return;

  final bool loaded = await engine.addExternalSubtitle(
    path,
    title: picked.name,
  );
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        loaded ? '已加载外挂字幕：${picked.name}' : '字幕加载失败：文件可能已损坏或格式不受支持',
      ),
    ),
  );
}

Future<void> _showAudioTrackSheet(BuildContext context, WidgetRef ref) async {
  final List<TrackChoice> tracks = ref.read(audioTracksProvider);
  await showHazeGlassSheet<TrackChoice>(
    context,
    title: '音轨',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    children: <Widget>[
      for (final TrackChoice t in tracks)
        HazeSheetRow(
          label: t.label,
          selected: t.isDefault,
          onTap: () => Navigator.of(context).pop(t),
        ),
    ],
  ).then((TrackChoice? choice) async {
    if (choice != null) {
      await ref
          .read(playbackControllerProvider.notifier)
          .selectAudioTrack(choice.id);
    }
  });
}

/// 预设表弹层的返回值：表示"去编辑自定义曲线"，不是某个预设 id。
///
/// 预设 id 都是纯字母（off / pop / rock …），不会跟这个值撞上。
const String _kEqualizerCustomEdit = '__custom_edit__';

/// 均衡器弹层：预设列表，右上角进「自定义」的 10 段编辑器。
///
/// 列表里点一项立刻生效。仍然保持"一档预设、一次写入"的节奏：mpv 的 `af` 是
/// 一条滤镜串，滑块每动一格就得重建整条链（见 [equalizerAfValue]），而手机扬声器
/// 上人也听不出单段的微调——所以自定义的那 10 段也只在你按下「保存并应用」时
/// 重建一次。
///
/// **编辑器的两条出口都回到这张预设表**（保存 → 勾选落到「自定义」上；
/// 取消 → 什么都不存），所以"返回"只有一条路：预设表 → 播放页。
/// 不会出现"存了但没勾上，退出后不知道到底哪一档在生效"。
Future<void> _showEqualizerSheet(BuildContext context, WidgetRef ref) async {
  while (true) {
    // 循环里每一圈都是一次新的 await 之后的续跑，所以在用 context 之前先确认它还在。
    if (!context.mounted) return;
    final String? picked = await _showEqualizerPresetSheet(context, ref);
    if (!context.mounted || picked == null) return;
    if (picked == _kEqualizerCustomEdit) {
      await _showEqualizerBandSheet(context, ref);
      if (!context.mounted) return;
      // 无论保存还是取消都回到预设表：用户可以立刻改选别的预设，也可以从预设表
      // 退出。弹层一层只做一件事，比"关掉再点一次均衡器"少一步。
      continue;
    }
    await _applyEqualizerById(context, ref, picked);
    return;
  }
}

/// 音效表本体。返回值是预设 id；[_kEqualizerCustomEdit] 表示"去编辑自定义曲线"。
///
/// **音效单选互斥**：关 / 3D 环绕 / 各均衡器预设 / 自定义只能同时
/// 开一种，选新的自动关旧的（设置层 setter 强制，挂链时同步清
/// 对方状态）。点 3D 环绕不关弹层，下方展开强度/旋转速度调节；
/// 点预设/关立即生效并关弹层。
Future<String?> _showEqualizerPresetSheet(BuildContext context, WidgetRef ref) {
  return showHazeGlassSheet<String>(
    context,
    title: '音效',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '只能同时开一种，点一下立即生效',
    action: _SheetAction(
      label: equalizerCustomLabel,
      color: Colors.white,
      // 标题行这颗是"去编辑"，与下面列表里的「自定义」不是同一件事：
      // 那颗是"选它"——把已经存下来的曲线重新挂上。
      onTap: () => Navigator.of(context).pop(_kEqualizerCustomEdit),
    ),
    children: const <Widget>[_SoundEffectSheetBody()],
  );
}

class _SoundEffectSheetBody extends ConsumerWidget {
  const _SoundEffectSheetBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppSettings settings = ref.watch(settingsProvider);
    final bool surround = settings.surroundEnabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        HazeSheetRow(
          label: '关',
          selected: !surround && settings.equalizerPreset == equalizerOffId,
          onTap: () => Navigator.of(context).pop(equalizerOffId),
        ),
        HazeSheetRow(
          label: '3D 环绕',
          selected: surround,
          // 选中即关弹层；强度/旋转速度等附加设置不在这里，
          // 在播放页右侧按钮点开的面板里（只显示当前音效的设置）。
          onTap: () async {
            await _selectSurround(context, ref);
            if (context.mounted) Navigator.of(context).pop();
          },
        ),
        const _SheetSectionLabel('均衡器预设'),
        for (final EqualizerPreset preset in equalizerPresets)
          if (preset.id != equalizerOffId)
            HazeSheetRow(
              label: preset.label,
              selected: !surround && preset.id == settings.equalizerPreset,
              onTap: () => Navigator.of(context).pop(preset.id),
            ),
        // 「自定义」排在最后：它跟上面那几个不是一类——增益存在设置里，随时能改。
        HazeSheetRow(
          label: equalizerCustomLabel,
          selected: !surround && settings.equalizerPreset == equalizerCustomId,
          onTap: () => Navigator.of(context).pop(equalizerCustomId),
        ),
      ],
    );
  }
}

/// 选中 3D 环绕：设置层自动把预设落回「关」，挂链时先清均衡器
/// 增益再挂环绕，保证 af 链里只有环绕一种音效。
Future<void> _selectSurround(BuildContext context, WidgetRef ref) async {
  final settings = ref.read(settingsProvider.notifier);
  settings.setSurroundEnabled(true);
  final AppSettings s = ref.read(settingsProvider);
  final Player? player = ref.read(engineProvider).player;
  if (player == null) return;
  await applyEqualizerPreset(player, equalizerPresetById(equalizerOffId));
  final bool ok = await setSurround(
    player,
    enabled: true,
    intensity: s.surroundIntensity,
    rotationHz: s.surroundRotationHz,
  );
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('这个内核不支持 3D 环绕')));
  }
}

/// 自定义曲线：10 段增益编辑器。保存返回 10 个整数，取消返回 null。
///
/// **拖动过程中一个字节都不写播放器。** 每动一格就重建整条 `af` 链既没必要
/// （手机扬声器听不出单段微调），也会让滤镜链在拖动时反复重建；真正挂链只有
/// 「保存并应用」这一下。
Future<void> _showEqualizerBandSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final List<int> saved = ref.read(settingsProvider).equalizerCustomGains;
  final List<int>? gains = await showHazeGlassSheet<List<int>>(
    context,
    title: '自定义音效',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '-12 dB ～ +12 dB，每档 1 dB',
    children: <Widget>[_EqualizerBandPanel(initial: saved)],
  );
  if (gains == null || !context.mounted) return;
  // 先落盘再挂链：这次内核就算写不进 `af`，用户调好的曲线也不该跟着丢。
  ref.read(settingsProvider.notifier).setEqualizerCustomGains(gains);
  await _applyEqualizer(context, ref, customEqualizerPreset(gains));
}

/// 挂上设置里记着的那一档（`custom` 会按设置里的曲线现场拼出来）。
Future<void> _applyEqualizerById(
  BuildContext context,
  WidgetRef ref,
  String id,
) async {
  final List<int> customGains = ref.read(settingsProvider).equalizerCustomGains;
  await _applyEqualizer(
    context,
    ref,
    equalizerPresetFor(id, customGains: customGains),
  );
}

/// 把一档均衡器真正挂到 mpv 上，成功之后才写回设置。
///
/// **预设与自定义共用这一条。** 写 `af`、回读校验、失败提示、写回设置这四步
/// 各写一遍早晚会漏一份，而漏掉的那份会表现成"看着开了却听不出变化"，最难查。
Future<void> _applyEqualizer(
  BuildContext context,
  WidgetRef ref,
  EqualizerPreset preset,
) async {
  // 音效互斥：选任何均衡器档（含「关」/自定义）都关掉 3D 环绕，
  // 设置与 af 链状态同步清，不留「界面关了链里还在」的半状态。
  ref.read(settingsProvider.notifier).setSurroundEnabled(false);
  final PlayerEngine engine = ref.read(engineProvider);
  final Player? player = engine.player;
  if (player != null) {
    final AppSettings s = ref.read(settingsProvider);
    await setSurround(
      player,
      enabled: false,
      intensity: s.surroundIntensity,
      rotationHz: s.surroundRotationHz,
    );
  }
  final bool applied =
      player != null && await applyEqualizerPreset(player, preset);
  if (!applied) {
    // 内核不给写 `af`（或拿不到 NativePlayer）时只提示一句，别崩、也别假装成功：
    // 用户以为开了均衡器却听不出变化，比直接说"不支持"更糟。
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这个内核不支持音效')));
    }
    return;
  }
  // 只有真生效了才记住。否则换文件时又会去挂一次注定失败的滤镜，
  // 而那条路径只会打一行日志、界面毫无反馈——存下来等于留了个哑雷。
  ref.read(settingsProvider.notifier).setEqualizerPreset(preset.id);
}

/// 10 段增益本体：每段一行「频率 · 滑杆 · 当前增益」，底下一个「保存并应用」。
///
/// 用横排而不是 10 根竖滑杆：竖滑杆得把 [Slider] 转 90°（`RotatedBox`），
/// 手势方向、热区、数值文字全要跟着转一遍，出问题时很难判断是哪一层拧的；
/// 10 行横滑杆在弹层里本来就能滚，代价只是"往下滑一下"。
class _EqualizerBandPanel extends StatefulWidget {
  const _EqualizerBandPanel({required this.initial});

  final List<int> initial;

  @override
  State<_EqualizerBandPanel> createState() => _EqualizerBandPanelState();
}

class _EqualizerBandPanelState extends State<_EqualizerBandPanel> {
  /// 存整数档而不是 double：滑杆本来就是一档 1 dB，整数不会攒出 -3.0000000000000004。
  late final List<int> _gains = <int>[
    for (int i = 0; i < equalizerBands.length; i++)
      clampEqualizerGain(i < widget.initial.length ? widget.initial[i] : 0),
  ];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.lg,
        0,
        HazeSpacing.lg,
        HazeSpacing.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < equalizerBands.length; i++)
            _EqualizerBandRow(
              label: equalizerBandLabel(equalizerBands[i]),
              gain: _gains[i],
              onChanged: (int value) => setState(() => _gains[i] = value),
            ),
          const SizedBox(height: HazeSpacing.md),
          Row(
            children: <Widget>[
              // 「取消」与「保存并应用」并排：前者什么都不存（曲线回到上一次保存的），
              // 后者才落盘 + 挂链。没有"恢复预设"那一档——预设表就在上一层，
              // 想要预设直接在那里选，编辑器里只负责"这条自定义曲线"。
              _SheetAction(
                label: '取消',
                color: Colors.white70,
                onTap: () => Navigator.of(context).pop(),
              ),
              const Spacer(),
              _SheetAction(
                label: '保存并应用',
                color: Colors.black,
                filled: true,
                onTap: () => Navigator.of(context).pop(List<int>.of(_gains)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 编辑器里的一段：左边频率、中间滑杆、右边实时增益。
class _EqualizerBandRow extends StatelessWidget {
  const _EqualizerBandRow({
    required this.label,
    required this.gain,
    required this.onChanged,
  });

  final String label;
  final int gain;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final HazeType type = HazeType.of(context);
    // 正数补个 +：一排数字竖着对齐之后，"+3" 与 "-3" 一眼能看出是抬还是压。
    final String readout = gain > 0 ? '+$gain dB' : '$gain dB';
    return Row(
      children: <Widget>[
        SizedBox(
          width: 46,
          child: Text(
            label,
            textAlign: TextAlign.right,
            style: type.caption.copyWith(color: Colors.white70),
          ),
        ),
        Expanded(
          child: SliderTheme(
            // 滑杆颜色必须显式给白。主题是浅色的（`sliderTheme` 取的是 `haze.label`），
            // 跟着主题走会在黑色弹层上画出近黑的轨道，等于看不见。
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
              overlayColor: Colors.white24,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: gain.toDouble(),
              min: equalizerMinGainDb.toDouble(),
              max: equalizerMaxGainDb.toDouble(),
              // 24 格 = -12…+12 每档 1 dB。不设 divisions 的话滑杆是连续的，
              // 拖出来的值还得自己取整，滑块会跟着跳。
              divisions: equalizerMaxGainDb - equalizerMinGainDb,
              onChanged: (double value) => onChanged(value.round()),
            ),
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(
            readout,
            textAlign: TextAlign.right,
            // numeric 自带等宽数字：拖到 +10 与 -10 时这一列不会左右抖。
            style: type.numeric.copyWith(color: Colors.white),
          ),
        ),
      ],
    );
  }
}

Future<void> _showSleepSheet(
  BuildContext context,
  PlaybackController controller, {
  bool sleepAtTrackEnd = false,
}) async {
  const Map<String, Duration?> options = <String, Duration?>{
    '关闭定时': null,
    '15 分钟': Duration(minutes: 15),
    '30 分钟': Duration(minutes: 30),
    '45 分钟': Duration(minutes: 45),
    '60 分钟': Duration(minutes: 60),
  };
  await showHazeGlassSheet<String>(
    context,
    title: '睡眠定时',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    children: <Widget>[
      for (final String key in options.keys)
        HazeSheetRow(
          label: key,
          selected: false,
          color: key == '关闭定时' ? Colors.white70 : null,
          onTap: () => Navigator.of(context).pop(key),
        ),
      HazeSheetRow(
        label: '播完这一集',
        selected: sleepAtTrackEnd,
        onTap: () => Navigator.of(context).pop('__track_end__'),
      ),
    ],
  ).then((String? key) {
    if (key == null) return;
    if (key == '__track_end__') {
      controller.setSleepAtTrackEnd();
    } else {
      controller.setSleepTimer(options[key]);
    }
  });
}

/// 音效弹层小节标题。
class _SheetSectionLabel extends StatelessWidget {
  const _SheetSectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.lg,
        HazeSpacing.md,
        HazeSpacing.lg,
        HazeSpacing.xs,
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white70, fontSize: 13),
      ),
    );
  }
}

/// 当前开启的音效是否有附加设置（决定播放页右侧按钮显隐）：
/// 3D 环绕（强度/旋转速度）与自定义曲线有；预设与「关」没有。
bool _currentEffectHasSettings(AppSettings s) =>
    s.surroundEnabled || s.equalizerPreset == equalizerCustomId;

/// 右侧按钮点开的面板：**只显示现在打开的音效的相关设置**，
/// 不显示其他音效的设置项。
Future<void> _showCurrentEffectSettings(
  BuildContext context,
  WidgetRef ref,
) async {
  final AppSettings s = ref.read(settingsProvider);
  if (s.surroundEnabled) {
    await showHazeGlassSheet<void>(
      context,
      title: '3D 环绕',
      foreground: Colors.white,
      secondaryForeground: Colors.white70,
      subtitle: '当前音效的设置',
      children: const <Widget>[_SurroundPanel()],
    );
  } else if (s.equalizerPreset == equalizerCustomId) {
    await _showEqualizerBandSheet(context, ref);
  }
}

/// 3D 环绕附加设置面板（右侧按钮面板内，只在环绕开启时出现）。
///
/// 只剩强度 + 旋转速度（上限 0.4 Hz）；速度/左右/距离已按
/// 用户反馈去掉。多音轨时每条轨可独立设旋转速度（未设跟随
/// 全局），切换音轨自动应用。
class _SurroundPanel extends ConsumerStatefulWidget {
  const _SurroundPanel();

  @override
  ConsumerState<_SurroundPanel> createState() => _SurroundPanelState();
}

class _SurroundPanelState extends ConsumerState<_SurroundPanel> {
  String? _editingTrackId;
  TrackSoundParams _draft = const TrackSoundParams();

  Future<void> _applySurround() async {
    final AppSettings s = ref.read(settingsProvider);
    final Player? player = ref.read(engineProvider).player;
    if (player != null) {
      await setSurround(
        player,
        enabled: true,
        intensity: s.surroundIntensity,
        rotationHz: s.surroundRotationHz,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppSettings settings = ref.watch(settingsProvider);
    final List<TrackChoice> tracks = ref.watch(audioTracksProvider);
    final PlaybackState playback = ref.watch(playbackControllerProvider);
    final Map<String, TrackSoundParams> saved = parseTrackSoundParams(
      settings.trackSoundParamsJson,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _SoundSliderRow(
            label: '强度',
            value: settings.surroundIntensity,
            min: 0,
            max: 1,
            readout: '${(settings.surroundIntensity * 100).round()}%',
            onChanged: (double v) =>
                ref.read(settingsProvider.notifier).setSurroundIntensity(v),
            onChangeEnd: (_) => unawaited(_applySurround()),
          ),
          _SoundSliderRow(
            label: '旋转速度',
            value: settings.surroundRotationHz,
            min: 0,
            max: maxSurroundRotationHz,
            divisions: 40,
            readout: settings.surroundRotationHz == 0
                ? '关'
                : '${settings.surroundRotationHz.toStringAsFixed(2)} Hz',
            onChanged: (double v) =>
                ref.read(settingsProvider.notifier).setSurroundRotationHz(v),
            onChangeEnd: (_) => unawaited(_applySurround()),
          ),
          if (tracks.length > 1) ...<Widget>[
            const _SheetSectionLabel('多音轨独立旋转速度'),
            Wrap(
              spacing: 8,
              children: <Widget>[
                for (final TrackChoice t in tracks)
                  ChoiceChip(
                    label: Text(t.label),
                    selected: _editingTrackId == t.id,
                    onSelected: (_) {
                      setState(() {
                        _editingTrackId = t.id;
                        _draft =
                            saved[trackSoundKey(
                              playback.current?.id ?? '',
                              t.id,
                            )] ??
                            const TrackSoundParams();
                      });
                    },
                  ),
              ],
            ),
            if (_editingTrackId != null) ...<Widget>[
              _SoundSliderRow(
                label: '旋转速度',
                value: _draft.rotationHz ?? settings.surroundRotationHz,
                min: 0,
                max: maxSurroundRotationHz,
                divisions: 40,
                readout: _draft.rotationHz == null
                    ? '跟随全局'
                    : (_draft.rotationHz == 0
                          ? '关'
                          : '${_draft.rotationHz!.toStringAsFixed(2)} Hz'),
                onChanged: (double v) =>
                    setState(() => _draft = _draft.copyWith(rotationHz: v)),
                onChangeEnd: (_) => _saveDraft(),
              ),
              if (_draft.rotationHz != null)
                TextButton(
                  onPressed: () {
                    setState(
                      () => _draft = _draft.copyWith(clearRotation: true),
                    );
                    _saveDraft();
                  },
                  child: const Text('恢复跟随全局'),
                ),
            ],
          ],
        ],
      ),
    );
  }

  void _saveDraft() {
    final String? trackId = _editingTrackId;
    if (trackId == null) return;
    unawaited(
      ref
          .read(playbackControllerProvider.notifier)
          .updateTrackSoundParams(trackId, _draft),
    );
  }
}

class _SoundSliderRow extends StatelessWidget {
  const _SoundSliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.readout,
    required this.onChanged,
    required this.onChangeEnd,
    this.divisions,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final String readout;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final int? divisions;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 56,
          child: Text(label, style: const TextStyle(color: Colors.white)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 64,
          child: Text(
            readout,
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ],
    );
  }
}
