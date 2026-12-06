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

  Future<void> _toggleOrientation(Size size) async {
    final bool isLandscape = size.width > size.height;
    if (!isLandscape) {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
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
                  onRotate: () => _toggleOrientation(size),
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
    required this.onRotate,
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
  final VoidCallback onRotate;
  final VoidCallback onInteraction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeType type = HazeType.of(context);
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context);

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
                    icon: HazeIcons.rotate,
                    size: 40,
                    scrim: Colors.white.withValues(alpha: 0.16),
                    iconColor: Colors.white,
                    onTap: onRotate,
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
    final double progress = _dragRatio ??
        (total.inMilliseconds <= 0
            ? 0
            : (widget.position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0));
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
    required this.onTogglePlay,
    required this.onNext,
    required this.onPrevious,
    required this.onSeekBy,
  });

  final PlaybackState state;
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
          onTap: state.canPrevious || state.position > Duration.zero ? onPrevious : null,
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
          onTap: state.canNext ? onNext : null,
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

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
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
      ].map((Widget w) => DefaultTextStyle.merge(style: type.caption, child: w)).toList(),
    );
  }

  static String _formatRate(double rate) {
    final String s = rate.toStringAsFixed(2);
    return '${s.endsWith('0') ? s.substring(0, s.length - 1) : s}×';
  }
}

class _ToolChip extends StatelessWidget {
  const _ToolChip({required this.label, this.onTap, this.active = false});

  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: GlassSurface(
        radius: HazeRadius.pill,
        blur: 14,
        opacity: active ? 0.24 : 0.10,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: active ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 弹层

Future<void> _showRateSheet(
  BuildContext context,
  WidgetRef ref,
  PlaybackController controller,
  double current,
) async {
  const List<double> rates = <double>[0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0];
  await _showGlassSheet<double>(
    context,
    title: '播放速度',
    children: <Widget>[
      for (final double r in rates)
        _SheetRow(
          label: r == 1.0 ? '正常 1×' : '$r×',
          selected: (current - r).abs() < 0.001,
          onTap: () => Navigator.of(context).pop(r),
        ),
    ],
  ).then((double? value) async {
    if (value != null) await controller.setRate(value);
  });
  ref.read(settingsProvider.notifier).setDefaultRate(current);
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
  await _showGlassSheet<TrackChoice>(
    context,
    title: '字幕',
    children: <Widget>[
      _SheetRow(
        label: '关闭字幕',
        selected: false,
        onTap: () => Navigator.of(context).pop(),
      ),
      for (final TrackChoice t in tracks)
        _SheetRow(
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
  await _showGlassSheet<TrackChoice>(
    context,
    title: '音轨',
    children: <Widget>[
      for (final TrackChoice t in tracks)
        _SheetRow(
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
  await _showGlassSheet<String>(
    context,
    title: '睡眠定时',
    children: <Widget>[
      for (final String key in options.keys)
        _SheetRow(
          label: key,
          selected: false,
          onTap: () => Navigator.of(context).pop(key),
        ),
    ],
  ).then((String? key) {
    if (key == null) return;
    controller.setSleepTimer(options[key]);
  });
}

/// 统一的玻璃底部弹层。用 `showModalBottomSheet` 但底色透明，
/// 让下面的画面透出来形成真正的模糊，而不是糊一块灰。
Future<T?> _showGlassSheet<T>(
  BuildContext context, {
  required String title,
  required List<Widget> children,
}) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black38,
    isScrollControlled: true,
    builder: (BuildContext context) {
      final HazeType type = HazeType.of(context);
      final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
      return Padding(
        padding: EdgeInsets.only(bottom: padding.bottom),
        child: GlassSurface(
          radius: HazeRadius.xl,
          blur: 30,
          margin: const EdgeInsets.all(HazeSpacing.sm),
          padding: const EdgeInsets.symmetric(vertical: HazeSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                ),
                child: Text(title, style: type.headline),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: children),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final HazeColors haze = HazeColors.of(context);
    final HazeType type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xl, vertical: HazeSpacing.md),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(label, style: type.body.copyWith(fontSize: 16))),
            if (selected) HazeIcon(HazeIcons.check, size: 18, color: haze.accent),
          ],
        ),
      ),
    );
  }
}
