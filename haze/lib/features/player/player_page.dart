import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../data/prefs/settings.dart';
import '../../design/components.dart';
import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/sheets.dart';
import '../../domain/enums.dart';
import '../../player/playback_controller.dart';
import '../../player/player_engine.dart';

/// 打开全屏播放页。
///
/// **必须走 rootNavigator。** 走分支 Navigator 的话，播放页只占外壳 Scaffold 的 body 区域，
/// 底部的迷你播放条与 Tab 栏仍然露在下面（真机实测过，就是这个样子）。
Future<void> openPlayer(
  BuildContext context,
  MediaEntry entry,
  List<MediaEntry> queue,
) {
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
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key, required this.entry, this.queue});

  final MediaEntry entry;
  final List<MediaEntry>? queue;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> with WidgetsBindingObserver {
  bool _controlsVisible = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_applySystemBars());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(playbackControllerProvider.notifier).playEntry(
            widget.entry,
            queue: widget.queue,
          );
      _scheduleHide();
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
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    unawaited(WakelockPlus.disable());
    unawaited(_restoreSystemBars());
    super.dispose();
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

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _controlsVisible = false);
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final VideoController controller = ref.watch(videoControllerProvider);
    final MediaEntry entry = state.current ?? widget.entry;
    final Size size = MediaQuery.sizeOf(context);
    final bool isLandscape = size.width > size.height;

    ref.listen<PlaybackState>(playbackControllerProvider, (PlaybackState? prev, PlaybackState next) {
      final String? err = next.error;
      if (err != null && err != prev?.error && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    });

    return PopScope(
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          unawaited(ref.read(playbackControllerProvider.notifier).flushProgress());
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
                  ? _AudioStage(title: entry.title, subtitle: entry.artistName)
                  : Video(
                      controller: controller,
                      controls: (VideoState s) => const SizedBox.shrink(),
                      fit: BoxFit.contain,
                      fill: Colors.black,
                    ),
            ),

            // 手势层在最底下那层画面之上、控制层之下。
            Positioned.fill(
              child: _GestureLayer(
                onTap: _toggleControls,
                onSeekBy: (Duration d) => ref.read(playbackControllerProvider.notifier).seekBy(d),
                onScrubbing: (Duration target) {
                  ref.read(playbackControllerProvider.notifier).seek(target);
                },
                onBoostStart: () =>
                    ref.read(playbackControllerProvider.notifier).beginTemporaryBoost(2.0),
                onBoostEnd: () =>
                    ref.read(playbackControllerProvider.notifier).endTemporaryBoost(),
              ),
            ),

            if (state.buffering && state.playing)
              const Center(child: CupertinoActivityIndicator(radius: 14, color: Colors.white)),

            AnimatedOpacity(
              opacity: _controlsVisible ? 1 : 0,
              duration: HazeDuration.base,
              child: IgnorePointer(
                ignoring: !_controlsVisible,
                child: _Controls(
                  state: state,
                  entry: entry,
                  isLandscape: isLandscape,
                  onBack: () => Navigator.of(context).maybePop(),
                  onTogglePlay: () => ref.read(playbackControllerProvider.notifier).togglePlay(),
                  onNext: () => ref.read(playbackControllerProvider.notifier).next(),
                  onPrevious: () => ref.read(playbackControllerProvider.notifier).previous(),
                  onSeek: (Duration d) => ref.read(playbackControllerProvider.notifier).seek(d),
                  onInteraction: _scheduleHide,
                ),
              ),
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
class _AudioStage extends StatelessWidget {
  const _AudioStage({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final HazeColors haze = HazeColors.of(context);
    final HazeType type = HazeType.of(context);
    final double side = MediaQuery.sizeOf(context).width;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0, -0.35),
          radius: 1.1,
          colors: <Color>[
            Color.alphaBlend(haze.accent.withValues(alpha: 0.22), const Color(0xFF17171C)),
            const Color(0xFF0A0A0C),
          ],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xxl),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: side * 0.66, maxHeight: side * 0.66),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(HazeRadius.xl),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          haze.accent.withValues(alpha: 0.75),
                          haze.accent.withValues(alpha: 0.18),
                        ],
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.55),
                          blurRadius: 32,
                          offset: const Offset(0, 14),
                        ),
                      ],
                    ),
                    child: HazeIcon(
                      HazeIcons.musicNote,
                      size: 72,
                      color: Colors.white.withValues(alpha: 0.34),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: HazeSpacing.xxl),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: type.title3.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
              ),
              if (subtitle.isNotEmpty) ...<Widget>[
                const SizedBox(height: HazeSpacing.xs),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.subheadline.copyWith(color: Colors.white60),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 手势
class _GestureLayer extends StatefulWidget {
  const _GestureLayer({
    required this.onTap,
    required this.onSeekBy,
    required this.onScrubbing,
    required this.onBoostStart,
    required this.onBoostEnd,
  });

  final VoidCallback onTap;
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
    final AppSettings settings = ProviderScope.containerOf(context).read(settingsProvider);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (TapDownDetails d) => _doubleTapPosition = d.localPosition,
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
        final double target = (_verticalStartValue + _verticalAccum).clamp(0.0, 1.0);
        if (_adjustingBrightness) {
          await ScreenBrightness.instance.setApplicationScreenBrightness(target);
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
        final PlaybackState st = ProviderScope.containerOf(context).read(playbackControllerProvider);
        _scrubbing = true;
        _scrubStartX = d.localPosition.dx;
        _scrubStartPosition = st.position;
        _scrubTarget = st.position;
      },
      onHorizontalDragUpdate: (DragUpdateDetails d) {
        if (!_scrubbing) return;
        final double w = MediaQuery.sizeOf(context).width;
        // 整屏宽度横滑 ≈ 90 秒，跟主流播放器手感接近。
        final double deltaSeconds = (d.localPosition.dx - _scrubStartX) / w * 90;
        _scrubTarget = _scrubStartPosition + Duration(seconds: deltaSeconds.round());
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
                total: ProviderScope.containerOf(context).read(playbackControllerProvider).duration,
              ),
            )
          : (_boosting
              ? Center(
                  child: GlassSurface(
                    radius: HazeRadius.pill,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                    child: Text('2× 加速播放中', style: HazeType.of(context).headline),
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
      radius: HazeRadius.md,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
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
    required this.onBack,
    required this.onTogglePlay,
    required this.onNext,
    required this.onPrevious,
    required this.onSeek,
    required this.onInteraction,
  });

  final PlaybackState state;
  final MediaEntry entry;
  final bool isLandscape;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final void Function(Duration) onSeek;
  final VoidCallback onInteraction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeType type = HazeType.of(context);
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
    // 列表循环 / 随机播放时，队首的"上一首"和队尾的"下一首"仍然是可用的：
    // 它们会绕到另一端。顺序播放保持原样——到底就是到底。
    final LoopMode loop = ref.watch(settingsProvider.select((AppSettings s) => s.loopMode));
    final bool canPrevious =
        state.canPrevious || state.position > Duration.zero || loop != LoopMode.off;
    final bool canNext = state.canNext || loop != LoopMode.off;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0x99000000), Color(0x00000000), Color(0x00000000), Color(0xCC000000)],
          stops: <double>[0, 0.25, 0.62, 1],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: <Widget>[
            // 顶栏
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm, vertical: HazeSpacing.xs),
              child: Row(
                children: <Widget>[
                  HazeCircleButton(
                    icon: HazeIcons.chevronLeft,
                    size: 40,
                    // 播放器背后永远是深色画面，所以底色用淡白玻璃、图标用纯白。
                    // 之前这里写的是黑色 scrim + 主题图标色（浅色主题下是近黑），
                    // 黑图标压黑底，按钮直接消失。
                    scrim: Colors.white.withValues(alpha: 0.16),
                    iconColor: Colors.white,
                    onTap: onBack,
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.headline.copyWith(color: Colors.white),
                        ),
                        if (entry.album.isNotEmpty && entry.kind.name == 'audio')
                          Text(
                            entry.artistName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.caption.copyWith(color: Colors.white60),
                          ),
                      ],
                    ),
                  ),
                  HazeCircleButton(
                    icon: HazeIcons.more,
                    size: 40,
                    scrim: Colors.white.withValues(alpha: 0.16),
                    iconColor: Colors.white,
                    onTap: () => _showMoreSheet(context, ref),
                  ),
                ],
              ),
            ),
            const Spacer(),

            // 底部控制区
            Padding(
              padding: EdgeInsets.fromLTRB(
                HazeSpacing.lg,
                0,
                HazeSpacing.lg,
                padding.bottom > 0 ? padding.bottom : HazeSpacing.lg,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _SeekBar(
                    position: state.position,
                    duration: state.duration > Duration.zero ? state.duration : entry.duration,
                    onSeek: onSeek,
                    onInteraction: onInteraction,
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _TransportRow(
                    state: state,
                    canPrevious: canPrevious,
                    canNext: canNext,
                    onTogglePlay: onTogglePlay,
                    onNext: onNext,
                    onPrevious: onPrevious,
                    onSeekBy: onSeek,
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _ToolRow(entry: entry, state: state),
                  if (isLandscape) const SizedBox(height: HazeSpacing.sm),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SeekBar extends StatefulWidget {
  const _SeekBar({
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.onInteraction,
  });

  final Duration position;
  final Duration duration;
  final void Function(Duration) onSeek;
  final VoidCallback onInteraction;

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
              widget.onInteraction();
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (DragStartDetails d) => update(d.localPosition.dx),
              onHorizontalDragUpdate: (DragUpdateDetails d) => update(d.localPosition.dx),
              onHorizontalDragEnd: (_) {
                final double? ratio = _dragRatio;
                if (ratio != null) {
                  widget.onSeek(Duration(milliseconds: (total.inMilliseconds * ratio).round()));
                }
                setState(() => _dragRatio = null);
              },
              onTapDown: (TapDownDetails d) => update(d.localPosition.dx),
              onTapUp: (_) {
                final double? ratio = _dragRatio;
                if (ratio != null) {
                  widget.onSeek(Duration(milliseconds: (total.inMilliseconds * ratio).round()));
                }
                setState(() => _dragRatio = null);
              },
              child: SizedBox(
                height: 28,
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
            Text(formatDuration(shown), style: type.numeric.copyWith(color: Colors.white70)),
            Text(formatDuration(total), style: type.numeric.copyWith(color: Colors.white70)),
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
  final void Function(Duration) onSeekBy;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        _RoundIcon(
          icon: HazeIcons.skipPrevious,
          size: 30,
          onTap: canPrevious ? onPrevious : null,
        ),
        const SizedBox(width: 24),
        _RoundIcon(
          seekForward: false,
          size: 28,
          onTap: () => onSeekBy(const Duration(seconds: -10)),
        ),
        const SizedBox(width: 16),
        GestureDetector(
          onTap: onTogglePlay,
          child: Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
            child: HazeIcon(
              state.playing ? HazeIcons.pause : HazeIcons.play,
              size: 36,
              color: Colors.black,
            ),
          ),
        ),
        const SizedBox(width: 16),
        _RoundIcon(
          seekForward: true,
          size: 28,
          onTap: () => onSeekBy(const Duration(seconds: 10)),
        ),
        const SizedBox(width: 24),
        _RoundIcon(
          icon: HazeIcons.skipNext,
          size: 30,
          onTap: canNext ? onNext : null,
        ),
      ],
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({
    required this.size,
    this.icon,
    this.seekForward,
    this.onTap,
  });

  final double size;

  /// 普通图标。与 [seekForward] 二选一。
  final HazeIconData? icon;

  /// 非空时改画"快进/快退 10 秒"图标，true 表示快进（正放）。
  ///
  /// 单独一个开关是必要的：这类图标不是 [HazeIconData]（环里还要排秒数），
  /// 但染色规则与 [onTap] 的禁用态绑定，只能留在本组件里统一决定。
  final bool? seekForward;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Color color = onTap == null ? Colors.white24 : Colors.white;
    final HazeIconData? glyph = icon;
    final bool? seek = seekForward;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: seek == null
            ? HazeIcon(glyph!, size: size, color: color)
            : HazeSeek10Icon(seconds: 10, forward: seek, size: size, color: color),
      ),
    );
  }
}

class _ToolRow extends ConsumerWidget {
  const _ToolRow({required this.entry, required this.state});

  final MediaEntry entry;
  final PlaybackState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeType type = HazeType.of(context);
    final PlaybackController controller = ref.read(playbackControllerProvider.notifier);
    final LoopMode loop = ref.watch(settingsProvider.select((AppSettings s) => s.loopMode));

    // 用 Wrap 而不是 Row：多了"循环"这一颗之后，窄屏（或"2× · 加速"+"60:00"
    // 这种长文案同时出现时）一行排不下。放得下时 Wrap 的 spaceEvenly 与原来的
    // Row 一致，放不下时折行，不会溢出。
    //
    // `width: double.infinity` 不能省：Wrap 在松约束下会收缩到内容宽度，
    // 那样 spaceEvenly 就没有富余空间可分了，几颗 chip 会挤在中间一小坨。
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: HazeSpacing.xs,
        runSpacing: HazeSpacing.xs,
        children: <Widget>[
          _ToolChip(
            label: state.rateBoost ? '2× · 加速' : _formatRate(state.rate),
            onTap: () => _showRateSheet(context, ref, controller, state.rate),
          ),
          _ToolChip(
            label: '字幕',
            onTap: () => _showSubtitleSheet(context, ref),
          ),
          _ToolChip(
            label: '音轨',
            onTap: () => _showAudioSheet(context, ref),
          ),
          _ToolChip(
            label: state.sleepRemaining == null
                ? '定时'
                : formatDuration(state.sleepRemaining!),
            active: state.sleepRemaining != null,
            onTap: () => _showSleepSheet(context, controller),
          ),
          // 循环：点一下换下一种，图标+文案跟着变。
          // 「顺序播放」是默认状态，用同一枚 repeat 图标压暗表示"没开"；
          // 另外三种都是用户主动开起来的，亮着，且各有自己的图标。
          _ToolChip(
            icon: _loopIcon(loop),
            label: _loopShortLabel(loop),
            active: loop != LoopMode.off,
            onTap: () {
              final LoopMode nextMode =
                  LoopMode.values[(loop.index + 1) % LoopMode.values.length];
              ref.read(settingsProvider.notifier).setLoopMode(nextMode);
            },
          ),
        ].map((Widget w) => DefaultTextStyle.merge(style: type.caption, child: w)).toList(),
      ),
    );
  }
}

/// 底部工具行里那颗按钮的短文案（两个字，尽量不挤动别的 chip）。
String _loopShortLabel(LoopMode mode) => switch (mode) {
      LoopMode.off => '顺序',
      LoopMode.one => '单曲',
      LoopMode.all => '列表',
      LoopMode.shuffle => '随机',
    };

HazeIconData _loopIcon(LoopMode mode) => switch (mode) {
      // 顺序播放没有专门的图标：用 repeat 压暗（active = false）表达"未开启"，
      // 比再造一枚"禁止循环"的斜杠图标干净。
      LoopMode.off => HazeIcons.repeat,
      LoopMode.one => HazeIcons.repeatOne,
      LoopMode.all => HazeIcons.repeat,
      LoopMode.shuffle => HazeIcons.shuffle,
    };

String _formatRate(double rate) {
  final String s = rate.toStringAsFixed(2);
  return '${s.endsWith('0') ? s.substring(0, s.length - 1) : s}×';
}

class _ToolChip extends StatelessWidget {
  const _ToolChip({required this.label, this.onTap, this.active = false, this.icon});

  final String label;
  final VoidCallback? onTap;
  final bool active;

  /// 行首的小图标。为空时只排文字——原有那几颗 chip 的渲染因此逐像素不变。
  final HazeIconData? icon;

  @override
  Widget build(BuildContext context) {
    final Color foreground = active ? Colors.white : Colors.white70;
    final Widget text = Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: foreground,
      ),
    );
    return GestureDetector(
      onTap: onTap,
      child: GlassSurface(
        radius: HazeRadius.pill,
        blur: 14,
        opacity: active ? 0.24 : 0.10,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: icon == null
            ? text
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  HazeIcon(icon!, size: 15, color: foreground),
                  const SizedBox(width: 5),
                  text,
                ],
              ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 弹层

/// 右上角「更多」。
///
/// 屏幕旋转按钮换成了它：旋转在手机上是系统自己会做的事，而倍速、字幕、音轨、
/// 定时这些入口原先散在底部工具行与顶栏两处。现在顶栏只留一个入口，
/// 里面按"这一批是什么 → 最常调 → 轨道类 → 离开时才用"的顺序排列。
///
/// 弹层里的文字必须显式给白色：浅色主题下 [HazeType] 是近黑色，
/// 压在黑色画面上等于没写字。
Future<void> _showMoreSheet(BuildContext context, WidgetRef ref) async {
  const Map<String, String> entries = <String, String>{
    'playlist': '播放列表',
    'rate': '倍速',
    'subtitle': '字幕',
    'audio': '音轨',
    'sleep': '睡眠定时',
  };
  final PlaybackState state = ref.read(playbackControllerProvider);
  final AppSettings settings = ref.read(settingsProvider);

  final String? picked = await showHazeGlassSheet<String>(
    context,
    title: '更多',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '${_formatRate(state.rate)} · ${settings.loopMode.label}',
    children: <Widget>[
      for (final MapEntry<String, String> e in entries.entries)
        HazeSheetRow(
          label: e.value,
          onTap: () => Navigator.of(context).pop(e.key),
        ),
    ],
  );
  if (picked == null || !context.mounted) return;

  final PlaybackController controller =
      ref.read(playbackControllerProvider.notifier);
  if (picked == 'playlist') {
    await _showQueueSheet(context, ref);
  } else if (picked == 'rate') {
    await _showRateSheet(context, ref, controller, state.rate);
  } else if (picked == 'subtitle') {
    await _showSubtitleSheet(context, ref);
  } else if (picked == 'audio') {
    await _showAudioSheet(context, ref);
  } else if (picked == 'sleep') {
    await _showSleepSheet(context, controller);
  }
}

/// 播放列表：当前队列。点某一条直接跳过去，队列本身不丢。
Future<void> _showQueueSheet(BuildContext context, WidgetRef ref) async {
  final PlaybackState state = ref.read(playbackControllerProvider);
  final List<MediaEntry> queue = state.queue;
  if (queue.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('播放列表是空的')),
    );
    return;
  }
  await showHazeGlassSheet<MediaEntry>(
    context,
    title: '播放列表',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '共 ${queue.length} 项 · 正在播放第 ${state.index + 1} 项',
    children: <Widget>[
      for (int i = 0; i < queue.length; i++)
        HazeSheetRow(
          label: queue[i].title,
          selected: i == state.index,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          onTap: () => Navigator.of(context).pop(queue[i]),
        ),
    ],
  ).then((MediaEntry? picked) async {
    if (picked == null) return;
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
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(HazeRadius.pill),
              ),
              child: text,
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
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
              height: 36,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (TapDownDetails d) => emit(d.localPosition.dx),
                onHorizontalDragStart: (DragStartDetails d) => emit(d.localPosition.dx),
                onHorizontalDragUpdate: (DragUpdateDetails d) => emit(d.localPosition.dx),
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
      final double x = inset +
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
      final double dx =
          (x - label.width / 2).clamp(0.0, size.width - label.width);
      label.paint(canvas, Offset(dx, 12));
    }
  }

  @override
  bool shouldRepaint(_RateTicksPainter oldDelegate) => oldDelegate.inset != inset;
}

Future<void> _showSubtitleSheet(BuildContext context, WidgetRef ref) async {
  final List<TrackChoice> tracks = ref.read(subtitleTracksProvider);
  final PlayerEngine engine = ref.read(engineProvider);
  if (tracks.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('这个文件没有可切换的字幕轨')),
    );
    return;
  }
  await showHazeGlassSheet<TrackChoice>(
    context,
    title: '字幕',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    children: <Widget>[
      HazeSheetRow(
        label: '关闭字幕',
        selected: false,
        color: Colors.white70,
        onTap: () => Navigator.of(context).pop(),
      ),
      for (final TrackChoice t in tracks)
        HazeSheetRow(
          label: t.label,
          selected: t.isDefault,
          onTap: () => Navigator.of(context).pop(t),
        ),
    ],
  ).then((TrackChoice? choice) async {
    if (choice != null) await engine.selectSubtitleTrack(choice.id);
  });
}

Future<void> _showAudioSheet(BuildContext context, WidgetRef ref) async {
  final List<TrackChoice> tracks = ref.read(audioTracksProvider);
  final PlayerEngine engine = ref.read(engineProvider);
  if (tracks.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('这个文件没有可切换的音轨')),
    );
    return;
  }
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
    if (choice != null) await engine.selectAudioTrack(choice.id);
  });
}

Future<void> _showSleepSheet(BuildContext context, PlaybackController controller) async {
  const Map<String, Duration?> options = <String, Duration?>{
    '关闭定时': null,
    '15 分钟': Duration(minutes: 15),
    '30 分钟': Duration(minutes: 30),
    '45 分钟': Duration(minutes: 45),
    '60 分钟': Duration(minutes: 60),
    '播完这一集': null,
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
    ],
  ).then((String? key) {
    if (key == null) return;
    controller.setSleepTimer(options[key]);
  });
}
