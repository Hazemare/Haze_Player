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
import '../../player/equalizer.dart';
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

class _PlayerPageState extends ConsumerState<PlayerPage> with WidgetsBindingObserver {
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

            _Controls(
              state: state,
              entry: entry,
              isLandscape: isLandscape,
              onBack: () => Navigator.of(context).maybePop(),
              onTogglePlay: () => ref.read(playbackControllerProvider.notifier).togglePlay(),
              onNext: () => ref.read(playbackControllerProvider.notifier).next(),
              onPrevious: () => ref.read(playbackControllerProvider.notifier).previous(),
              onSeek: (Duration d) => ref.read(playbackControllerProvider.notifier).seek(d),
              onSeekBy: (Duration d) => ref.read(playbackControllerProvider.notifier).seekBy(d),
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
    final AppSettings settings = ProviderScope.containerOf(context).read(settingsProvider);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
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
    required this.onSeekBy,
  });

  final PlaybackState state;
  final MediaEntry entry;
  final bool isLandscape;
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
                  // 顶栏右侧原来那颗「更多」已经删掉：同一个功能只留进度条上方那排里
                  // 的一个入口（第 4 颗），顶栏只负责返回与标题。
                ],
              ),
            ),
            const Spacer(),

            // 底部控制区。自上而下：快捷入口排 → 进度条 → 传输键。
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
                  _QuickActionRow(
                    onRate: () => _showRateSheet(
                      context,
                      ref,
                      ref.read(playbackControllerProvider.notifier),
                      state.rate,
                    ),
                    onEqualizer: () => _showEqualizerSheet(context, ref),
                    onPlaylist: () => _showQueueSheet(context, ref),
                    onMore: () => _showMoreSheet(context, ref),
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _SeekBar(
                    position: state.position,
                    duration: state.duration > Duration.zero ? state.duration : entry.duration,
                    onSeek: onSeek,
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _TransportRow(
                    state: state,
                    canPrevious: canPrevious,
                    canNext: canNext,
                    onTogglePlay: onTogglePlay,
                    onNext: onNext,
                    onPrevious: onPrevious,
                    onSeekBy: onSeekBy,
                  ),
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

  /// 相对跳转。±10 秒按钮传的是偏移量，不是目标位置（见 [_Controls.onSeekBy]）。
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
          icon: HazeIcons.seekBack10,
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
          icon: HazeIcons.seekForward10,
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
    required this.icon,
    required this.size,
    this.onTap,
  });

  final HazeIconData icon;
  final double size;

  /// 为空表示当前不可用（队首/队尾），图标压暗且不响应点击。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: HazeIcon(
          icon,
          size: size,
          color: onTap == null ? Colors.white24 : Colors.white,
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
    required this.onRate,
    required this.onEqualizer,
    required this.onPlaylist,
    required this.onMore,
  });

  final VoidCallback onRate;
  final VoidCallback onEqualizer;
  final VoidCallback onPlaylist;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    // 四颗各占四分之一行宽：间距是"均分"算出来的，不是靠 spaceEvenly 撞出来的，
    // 所以图标中心永远落在 1/8、3/8、5/8、7/8 上，与进度条的整条宽度对齐。
    return Row(
      children: <Widget>[
        Expanded(child: _QuickAction(icon: HazeIcons.speed, label: '倍速', onTap: onRate)),
        Expanded(
          child: _QuickAction(icon: HazeIcons.equalizer, label: '均衡器', onTap: onEqualizer),
        ),
        Expanded(
          child: _QuickAction(icon: HazeIcons.playlist, label: '播放列表', onTap: onPlaylist),
        ),
        Expanded(child: _QuickAction(icon: HazeIcons.more, label: '更多', onTap: onMore)),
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
  });

  final HazeIconData icon;

  /// 中文名。**不再画出来**，只交给 [Semantics]：读屏与长按提示靠它。
  final String label;

  final VoidCallback onTap;

  /// 最小点击热区（逻辑像素）。
  static const double minTapTarget = 44;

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
          child: Center(
            child: HazeIcon(icon, size: 22, color: Colors.white),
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
Future<void> _showMoreSheet(BuildContext context, WidgetRef ref) async {
  final PlaybackState state = ref.read(playbackControllerProvider);
  final LoopMode loop = ref.read(settingsProvider).loopMode;
  final Duration? sleep = state.sleepRemaining;

  final String? picked = await showHazeGlassSheet<String>(
    context,
    title: '更多',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    children: <Widget>[
      HazeSheetRow(
        label: '字幕',
        onTap: () => Navigator.of(context).pop('subtitle'),
      ),
      // 音轨：有意不开放（原来的 chip 与弹层入口都已删除）。绝大多数文件只有一条默认
      // 音轨，切了看不出变化；等能做到"按文件类型筛选"再放出来，引擎能力仍在
      // PlayerEngine.audioChoices。
      //
      // 循环：点一下换下一种，文案与勾选跟着当前模式走。
      // 「顺序播放」是默认状态，不勾（就是没开循环）。
      HazeSheetRow(
        label: '循环播放 · ${_loopShortLabel(loop)}',
        selected: loop != LoopMode.off,
        onTap: () => Navigator.of(context).pop('loop'),
      ),
      HazeSheetRow(
        label: sleep == null ? '睡眠定时' : '睡眠定时 · ${formatDuration(sleep)}',
        selected: sleep != null,
        onTap: () => Navigator.of(context).pop('sleep'),
      ),
    ],
  );
  if (picked == null || !context.mounted) return;

  if (picked == 'subtitle') {
    await _showSubtitleSheet(context, ref);
  } else if (picked == 'loop') {
    // 循环是"状态"而不是"弹层"：这一行点一下直接切到下一种模式，
    // 不再弹第二层让用户确认。四种模式转一圈回到原点是刻意的取舍——
    // 循环方式只有 4 个值，多一层确认比转一圈更烦。
    final LoopMode next =
        LoopMode.values[(loop.index + 1) % LoopMode.values.length];
    ref.read(settingsProvider.notifier).setLoopMode(next);
  } else if (picked == 'sleep') {
    await _showSleepSheet(context, ref.read(playbackControllerProvider.notifier));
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
    maxHeightFactor: 0.5,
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

/// 预设表本体。返回值是预设 id；[_kEqualizerCustomEdit] 表示"去编辑自定义曲线"。
Future<String?> _showEqualizerPresetSheet(BuildContext context, WidgetRef ref) {
  final AppSettings settings = ref.read(settingsProvider);
  return showHazeGlassSheet<String>(
    context,
    title: '均衡器',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    subtitle: '点一下立即生效',
    action: _SheetAction(
      label: equalizerCustomLabel,
      color: Colors.white,
      // 标题行这颗是"去编辑"，与下面列表里的「自定义」不是同一件事：
      // 那颗是"选它"——把已经存下来的曲线重新挂上。
      onTap: () => Navigator.of(context).pop(_kEqualizerCustomEdit),
    ),
    children: <Widget>[
      for (final EqualizerPreset preset in equalizerPresets)
        HazeSheetRow(
          label: preset.label,
          selected: preset.id == settings.equalizerPreset,
          onTap: () => Navigator.of(context).pop(preset.id),
        ),
      // 「自定义」排在最后：它跟上面那几个不是一类——增益存在设置里，随时能改。
      HazeSheetRow(
        label: equalizerCustomLabel,
        selected: settings.equalizerPreset == equalizerCustomId,
        onTap: () => Navigator.of(context).pop(equalizerCustomId),
      ),
    ],
  );
}

/// 自定义曲线：10 段增益编辑器。保存返回 10 个整数，取消返回 null。
///
/// **拖动过程中一个字节都不写播放器。** 每动一格就重建整条 `af` 链既没必要
/// （手机扬声器听不出单段微调），也会让滤镜链在拖动时反复重建；真正挂链只有
/// 「保存并应用」这一下。
Future<void> _showEqualizerBandSheet(BuildContext context, WidgetRef ref) async {
  final List<int> saved = ref.read(settingsProvider).equalizerCustomGains;
  final List<int>? gains = await showHazeGlassSheet<List<int>>(
    context,
    title: '自定义均衡器',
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
Future<void> _applyEqualizerById(BuildContext context, WidgetRef ref, String id) async {
  final List<int> customGains = ref.read(settingsProvider).equalizerCustomGains;
  await _applyEqualizer(context, ref, equalizerPresetFor(id, customGains: customGains));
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
  final PlayerEngine engine = ref.read(engineProvider);
  final bool applied = await applyEqualizerPreset(engine.player, preset);
  if (!applied) {
    // 内核不给写 `af`（或拿不到 NativePlayer）时只提示一句，别崩、也别假装成功：
    // 用户以为开了均衡器却听不出变化，比直接说"不支持"更糟。
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这个内核不支持均衡器')),
      );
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
