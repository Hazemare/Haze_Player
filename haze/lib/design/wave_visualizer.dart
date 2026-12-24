import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';

import '../player/spectrum.dart' show SpectrumDynamics, spectrumLevelAt;

import 'package:material_ui/material_ui.dart';

import '../domain/enums.dart';
import 'artwork.dart';
import 'haze_colors.dart';
import 'icons.dart';

/// 播放页律动波浪。
///
/// **律动来源：真实频谱优先，种子模拟回退。** 自编 libmpv 带
/// astats/bandpass 等滤镜后，播放页挂分析图可拿到 16 段真实电平
/// （见 player/spectrum.dart），经 [WaveArtwork.spectrum] 传入驱动
/// 律动。拿不到（经典样式不挂图、旧库、刚切歌、暂停后电平过期）
/// 时回退「条目种子 + 播放相位」拟真律动：节奏包络（种子派生 BPM
/// 的脉冲）叠加平滑正弦噪声，每首歌律动形态不同、稳定可复现。
/// 两者之间平滑混合，不硬切；暂停时振幅平滑回落静止，seek 不跳变
/// （相位连续，位置只缓慢调制包络），切歌换种子。
///
/// 性能：单个 Ticker 驱动 CustomPainter 重绘，RepaintBoundary 隔离；
/// 暂停且振幅回落完成后停 Ticker，后台（paused/hidden/detached）停
/// Ticker，reduceMotion 时静态一帧不启动画。
class WaveRhythm {
  WaveRhythm(String seed) : _seed = _stableHash(seed);

  final int _seed;

  static int _stableHash(String s) {
    int h = 2166136261;
    for (final int c in s.codeUnits) {
      h = ((h ^ c) * 16777619) & 0x7fffffff;
    }
    return h;
  }

  /// 种子派生节奏：72–124 BPM。
  double get bpm => 72 + (_seed % 53);

  double _phaseOf(int i) => ((_seed >> (i % 16)) & 0xff) / 255.0 * math.pi * 2;

  /// 第 [i] 根柱/采样点在相位 [phase]（秒）时的律动电平 0..1。
  ///
  /// 纯函数、确定性：同种子同相位同结果，单测锁定。
  double level(int i, double phase) {
    final double beat = phase * bpm / 60.0;
    // 节奏包络：每拍一个衰减脉冲，强弱拍交替。
    final double beatFrac = beat - beat.floorToDouble();
    final bool strong = beat.floor() % 2 == 0;
    final double pulse = math.exp(-beatFrac * 5.0) * (strong ? 1.0 : 0.62);
    final double a = math.sin(phase * 2.1 + _phaseOf(i) + i * 0.55);
    final double b = math.sin(phase * 3.7 + _phaseOf(i + 7) - i * 0.31);
    final double c = math.sin(phase * 0.9 + _phaseOf(i + 13) + i * 0.13);
    final double noise = (a * 0.5 + b * 0.3 + c * 0.2) * 0.5 + 0.5;
    return (0.18 + 0.82 * noise * (0.45 + 0.55 * pulse)).clamp(0.0, 1.0);
  }

  List<double> levels(int count, double phase) => <double>[
    for (int i = 0; i < count; i++) level(i, phase),
  ];
}

/// 封面微放大裁边比例：内嵌封面常带扫描白边，放大 3% 裁掉
/// 每边约 1.5%，白边不露、正常内容损失可忽略。
const double coverEdgeCropScale = 1.03;

/// 播放页封面区：classic 走原占位，其余样式走律动波浪。
///
/// 非 classic 样式无外围圆形裁剪：背景透明，动效可溢出舞台边界
/// 向外扩散（跑出屏幕边缘也没关系），直接融入页面背景（无外围
/// 底色圈/底盘），线条颜色随亮/暗主题取前景色保证对比；
/// 仅中心封面保留圆形。classic 是封面占位本身
/// （与列表行共用同一占位），保持原有圆角矩形。
///
/// 有专辑封面（[coverImage] 非空）时：非 classic 样式在动效中心圆内
/// 显示封面（圆形裁剪、BoxFit.cover 不变形），classic 整面显示封面；
/// 无封面或图片解码失败时回退原占位（种子渐变 + 音符）。
/// 封面随当前条目由调用方换 [coverImage]，切歌即更新。
class WaveArtwork extends StatefulWidget {
  const WaveArtwork({
    super.key,
    required this.style,
    required this.seed,
    required this.playing,
    this.position = Duration.zero,
    this.rate = 1.0,
    this.reduceMotion = false,
    this.borderRadius,
    this.coverImage,
    this.spectrum,
  });

  final WaveStyle style;
  final String seed;
  final bool playing;
  final Duration position;
  final double rate;
  final bool reduceMotion;

  /// 仅 classic 占位使用；非 classic 样式为圆形呈现，忽略此值。
  final double? borderRadius;

  /// 当前条目的专辑封面；为空走占位。设置页预览不传，保持占位。
  final ImageProvider? coverImage;

  /// 真频谱 16 段电平（0..1）；为空或长时间不更新时回退模拟律动。
  /// 设置页预览不传，保持模拟静态帧。
  final ValueListenable<List<double>?>? spectrum;

  @override
  State<WaveArtwork> createState() => _WaveArtworkState();
}

class _WaveArtworkState extends State<WaveArtwork>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  double _phase = 0;
  double _amp = 0;
  Duration? _lastTick;
  bool _foreground = true;

  /// 真频谱平滑后的电平与混合权重：收到新鲜电平时权重涨到 1
  /// （全真实），电平过期（>700ms 没更新，如暂停/摘图）权重回落 0
  /// （全模拟），过渡不硬切。
  List<double> _realLevels = const <double>[];
  List<double>? _pendingLevels;
  final SpectrumDynamics _dynamics = SpectrumDynamics();
  DateTime? _lastDynamicsAt;
  double _realMix = 0;
  DateTime? _lastSpectrumAt;

  bool get _animated =>
      widget.style != WaveStyle.classic && !widget.reduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_onTick);
    widget.spectrum?.addListener(_onSpectrum);
    _syncTicker();
  }

  void _onSpectrum() {
    final List<double>? levels = widget.spectrum?.value;
    if (levels == null || levels.isEmpty) return;
    final DateTime now = DateTime.now();
    _lastSpectrumAt = now;
    // 自适应增益先行：安静的歌放大、响亮的歌归一化，
    // 否则原始电平窄带波动肉眼看不出跟歌曲匹配。
    final double dt = _lastDynamicsAt == null
        ? 0.064
        : now.difference(_lastDynamicsAt!).inMicroseconds / 1e6;
    _lastDynamicsAt = now;
    final List<double> display = _dynamics.process(levels, dt);
    // 首帧直接落位，后续在 ticker 里攻防平滑（快攻慢放）。
    if (_realLevels.length != display.length) {
      _realLevels = List<double>.of(display);
    } else {
      _pendingLevels = display;
    }
  }

  @override
  void didUpdateWidget(WaveArtwork old) {
    super.didUpdateWidget(old);
    if (old.spectrum != widget.spectrum) {
      old.spectrum?.removeListener(_onSpectrum);
      widget.spectrum?.addListener(_onSpectrum);
    }
    if (old.seed != widget.seed) {
      // 切歌换种子：相位保留连续，律动形态随种子变化，不跳变。
      _repaint.value++;
    }
    _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncTicker();
  }

  void _syncTicker() {
    final bool want =
        _animated &&
        _foreground &&
        (widget.playing || _amp > 0.02 || _realMix > 0.02);
    if (want && !_ticker.isActive) {
      _lastTick = null;
      _ticker.start();
    } else if (!want && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final Duration? last = _lastTick;
    _lastTick = elapsed;
    if (last == null) return;
    final double dt =
        (elapsed - last).inMicroseconds / Duration.microsecondsPerSecond;
    if (dt <= 0 || dt > 0.25) return;
    if (widget.playing) {
      _phase += dt * widget.rate.clamp(0.25, 3.0);
    }
    // 振幅向目标平滑靠拢：播放涨、暂停回落静止。
    // 位置只缓慢调制包络（±12%），seek 时经平滑不跳变。
    final double posMod = widget.playing
        ? 0.88 + 0.12 * math.sin(widget.position.inMilliseconds / 9000.0)
        : 1.0;
    final double target = widget.playing ? posMod : 0.10;
    _amp += (target - _amp) * (1 - math.exp(-dt * 3.2));
    _updateSpectrum(dt);
    _repaint.value++;
    if (!widget.playing && _amp <= 0.11) {
      _amp = 0.10;
      _ticker.stop();
    }
  }

  /// 真频谱平滑：快攻（电平涨时跟得紧）慢放（落时拖一点），
  /// 15.6 Hz 的电平帧经 ticker 插值后不跳。过期则混合权重回落模拟。
  void _updateSpectrum(double dt) {
    final DateTime? at = _lastSpectrumAt;
    final bool fresh =
        at != null && DateTime.now().difference(at).inMilliseconds < 700;
    final double mixTarget = fresh && widget.playing ? 1.0 : 0.0;
    _realMix += (mixTarget - _realMix) * (1 - math.exp(-dt * 4.0));
    if (_realMix < 0.01 && mixTarget == 0) _realMix = 0;
    final List<double>? pending = _pendingLevels;
    if (pending != null && pending.length == _realLevels.length) {
      for (int i = 0; i < pending.length; i++) {
        final double rate = pending[i] > _realLevels[i] ? 26.0 : 7.5;
        _realLevels[i] +=
            (pending[i] - _realLevels[i]) * (1 - math.exp(-dt * rate));
      }
    }
  }

  /// 动态电平：[t] 是归一化频段位置（0 低频～1 高频），
  /// [seedIndex]/[phase] 给模拟回退用。真实电平新鲜时按 [_realMix]
  /// 混合，过期自动全模拟。
  double _dynLevel(WaveRhythm rhythm, double t, int seedIndex, double phase) {
    final double sim = rhythm.level(seedIndex, phase);
    if (_realMix <= 0 || _realLevels.isEmpty) return sim;
    final double real = spectrumLevelAt(_realLevels, t);
    // 不再抬地板：旧的 0.12 地板把安静段也垫高、压没对比；
    // 增益已由 SpectrumDynamics 负责，这里直接用真实电平。
    return sim * (1 - _realMix) + real * _realMix;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.spectrum?.removeListener(_onSpectrum);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  /// 中心封面圆直径占整体边长的比例，与各样式画的中心圆盘对齐：
  /// 封面本身成为大圆（舞台 96% 宽 × 0.88–0.92 ≈ 屏幕宽 82–86%，
  /// 与用户红圈一致），动效收在封面外围薄层/边缘叠加，不被挤没。
  static double _coverDiameterFraction(WaveStyle style) => switch (style) {
    WaveStyle.flowing || WaveStyle.bars => 0.88,
    WaveStyle.ring => 0.88,
    WaveStyle.planet => 0.92,
    WaveStyle.blob => 0.90,
    WaveStyle.glazed => 0.90,
    WaveStyle.classic => 1.0,
  };

  /// 中心封面随动效呼吸的缩放，与 painter 里圆盘的呼吸公式同源，
  /// 封面和圆盘一起涨缩、不错位。无呼吸的样式恒为 1。
  double _coverScale(
    WaveStyle style,
    WaveRhythm rhythm,
    double phase,
    double amp,
  ) => switch (style) {
    WaveStyle.planet =>
      1 + (_dynLevel(rhythm, 0.08, 3, phase) - 0.5) * 0.06 * amp,
    WaveStyle.glazed =>
      1 + (_dynLevel(rhythm, 0.15, 2, phase) - 0.5) * 0.06 * amp,
    WaveStyle.blob =>
      1 + (_dynLevel(rhythm, 0.25, 5, phase) - 0.5) * 0.04 * amp,
    _ => 1.0,
  };

  @override
  Widget build(BuildContext context) {
    final ImageProvider? cover = widget.coverImage;
    if (widget.style == WaveStyle.classic) {
      if (cover == null) {
        return ArtworkPlaceholder(
          seed: widget.seed,
          borderRadius: widget.borderRadius,
        );
      }
      // classic 本身就是封面位：有图整面铺满（圆角矩形、cover 不变形），
      // 解码失败回退占位。
      return ClipRRect(
        borderRadius: BorderRadius.circular(
          widget.borderRadius ?? HazeRadius.md,
        ),
        // 内嵌封面常带一圈扫描白边，微放大裁掉边缘（每边约 1.5%），
        // 正常封面内容损失可忽略，白边不再露在深色背景上。
        child: Transform.scale(
          scale: coverEdgeCropScale,
          child: Image(
            // 封面位最大 360 逻辑像素，720 解码宽足够 2x 屏，
            // 避免几 MB 原图整张解进内存。
            image: ResizeImage(cover, width: 640),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (BuildContext context, Object error, StackTrace? _) =>
                ArtworkPlaceholder(
                  seed: widget.seed,
                  borderRadius: widget.borderRadius,
                ),
            frameBuilder: (
              BuildContext context,
              Widget child,
              int? frame,
              bool wasSynchronouslyLoaded,
            ) => _coverFade(child, frame, wasSynchronouslyLoaded),
          ),
        ),
      );
    }
    final HazeColors haze = HazeColors.of(context);
    final List<Color> colors = ArtworkPlaceholder.paletteFor(widget.seed);
    final Color top = Color.alphaBlend(
      haze.accent.withValues(alpha: 0.22),
      colors[0],
    );
    final WaveRhythm rhythm = WaveRhythm(widget.seed);
    return RepaintBoundary(
      // 无圆形裁剪：动效溢出舞台向外扩散；IgnorePointer 保证溢出
      // 区域不遮挡下方标题/控件的点击。
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double side = constraints.biggest.shortestSide.isFinite
                ? constraints.biggest.shortestSide
                : 280;
            return Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: <Widget>[
                CustomPaint(
                  painter: _WavePainter(
                    style: widget.style,
                    rhythm: rhythm,
                    dynLevel: (double t, int seedIndex, double phase) =>
                        _dynLevel(rhythm, t, seedIndex, phase),
                    phase: () => _phase,
                    amp: () => widget.reduceMotion ? 0.55 : _amp,
                    top: top,
                    bottom: colors[1],
                    accent: haze.accent,
                    foreground: haze.label,
                    repaint: _repaint,
                  ),
                  // 无封面时中心留音符（原占位）；有封面时音符让位给封面圆。
                  child: cover == null
                      ? Center(
                          child: HazeIcon(
                            HazeIcons.artworkNote,
                            size: 54,
                            // planet/blob/glazed 中心是渐变圆盘，音符用白；
                            // 其余样式背景透明，音符随主题前景色。
                            color: switch (widget.style) {
                              WaveStyle.planet ||
                              WaveStyle.blob ||
                              WaveStyle.glazed => Colors.white.withValues(
                                alpha: 0.92,
                              ),
                              _ => haze.label.withValues(alpha: 0.85),
                            },
                          ),
                        )
                      : null,
                ),
                if (cover != null)
                  Center(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _repaint,
                      builder: (BuildContext context, int _, Widget? child) {
                        final double amp = widget.reduceMotion ? 0.55 : _amp;
                        return Transform.scale(
                          scale: _coverScale(
                            widget.style,
                            rhythm,
                            _phase,
                            amp.clamp(0.0, 1.0),
                          ),
                          child: child,
                        );
                      },
                      child: _CenterCover(
                        image: cover,
                        diameter: side * _coverDiameterFraction(widget.style),
                        seed: widget.seed,
                        fadeIn: !widget.reduceMotion,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 封面解码完成时淡入，避免占位到封面硬跳；reduceMotion 时直接显示。
  Widget _coverFade(Widget child, int? frame, bool wasSynchronouslyLoaded) {
    if (widget.reduceMotion || wasSynchronouslyLoaded) return child;
    return AnimatedOpacity(
      opacity: frame == null ? 0 : 1,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOut,
      child: child,
    );
  }
}

/// 动效中心圆里的专辑封面：圆形裁剪 + BoxFit.cover 不变形，
/// 一圈极淡描边与柔和投影让它从动效底上浮出来，左上一点高光
/// 与原圆盘的柔光一致。解码失败回退种子渐变 + 音符（原占位）。
class _CenterCover extends StatelessWidget {
  const _CenterCover({
    required this.image,
    required this.diameter,
    required this.seed,
    required this.fadeIn,
  });

  final ImageProvider image;
  final double diameter;
  final String seed;
  final bool fadeIn;

  @override
  Widget build(BuildContext context) {
    final List<Color> colors = ArtworkPlaceholder.paletteFor(seed);
    final Widget fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: Center(
        child: HazeIcon(
          HazeIcons.artworkNote,
          size: diameter * 0.34,
          color: Colors.white.withValues(alpha: 0.92),
        ),
      ),
    );
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        // 无描边：白色圈在深色背景上就是一圈白边。
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipOval(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 同 classic 微放大裁掉封面自带白边。
            Transform.scale(
              scale: coverEdgeCropScale,
              child: Image(
                // 同 classic：限制解码宽，不整张解原图。
                image: ResizeImage(image, width: 640),
                fit: BoxFit.cover,
                errorBuilder: (
                  BuildContext context,
                  Object error,
                  StackTrace? _,
                ) => fallback,
                frameBuilder:
                    (
                      BuildContext context,
                      Widget child,
                      int? frame,
                      bool wasSynchronouslyLoaded,
                    ) {
                      if (!fadeIn || wasSynchronouslyLoaded) return child;
                      // 解码中先露占位，解好淡入封面。
                      return Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          fallback,
                          AnimatedOpacity(
                            opacity: frame == null ? 0 : 1,
                            duration: const Duration(milliseconds: 240),
                            curve: Curves.easeOut,
                            child: child,
                          ),
                        ],
                      );
                    },
              ),
            ),
            // 左上高光：与 planet/glazed 圆盘原有的柔光同位，
            // 封面盖住圆盘后仍保留一点球面/琉璃感。
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.35, -0.4),
                  radius: 1.1,
                  colors: <Color>[
                    Colors.white.withValues(alpha: 0.16),
                    Colors.white.withValues(alpha: 0),
                  ],
                  stops: const <double>[0, 0.55],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置页样式预览：静态一帧（固定相位），不启动画。
/// 预览没有当前条目，不显示专辑封面，保持种子渐变 + 音符占位。
class WaveStylePreview extends StatelessWidget {
  const WaveStylePreview({super.key, required this.style, this.size = 72});

  final WaveStyle style;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (style == WaveStyle.classic) {
      return ArtworkPlaceholder(seed: 'preview', size: size, borderRadius: 12);
    }
    final HazeColors haze = HazeColors.of(context);
    final List<Color> colors = ArtworkPlaceholder.paletteFor('preview');
    return SizedBox(
      width: size,
      height: size,
      // 与播放页一致无圆形裁剪；预览整体缩 0.78 让溢出的动效
      // 仍落在缩略图框内，不压到相邻文字。
      child: Transform.scale(
        scale: 0.78,
        child: CustomPaint(
          painter: _WavePainter(
            style: style,
            rhythm: WaveRhythm('preview'),
            phase: () => 1.7,
            amp: () => 0.9,
            top: Color.alphaBlend(
              haze.accent.withValues(alpha: 0.22),
              colors[0],
            ),
            bottom: colors[1],
            accent: haze.accent,
            foreground: haze.label,
          ),
          child: Center(
            child: HazeIcon(
              HazeIcons.artworkNote,
              size: size * 0.3,
              color: switch (style) {
                WaveStyle.planet ||
                WaveStyle.blob ||
                WaveStyle.glazed => Colors.white.withValues(alpha: 0.92),
                _ => haze.label.withValues(alpha: 0.85),
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.style,
    required this.rhythm,
    this.dynLevel,
    required this.phase,
    required this.amp,
    required this.top,
    required this.bottom,
    required this.accent,
    required this.foreground,
    super.repaint,
  });

  final WaveStyle style;
  final WaveRhythm rhythm;

  /// 动态电平（真实频谱优先、模拟回退）；为空时全模拟（预览/golden）。
  /// 参数：归一化频段位置 t、模拟种子下标、相位。
  final double Function(double t, int seedIndex, double phase)? dynLevel;
  final double Function() phase;
  final double Function() amp;
  final Color top;
  final Color bottom;
  final Color accent;

  /// 主题前景色（label）：背景透明后，轨道环/柱条等线条靠它
  /// 在亮/暗页面背景上都保持对比。
  final Color foreground;

  double _level(double t, int seedIndex, double phase) =>
      dynLevel?.call(t, seedIndex, phase) ?? rhythm.level(seedIndex, phase);

  @override
  void paint(Canvas canvas, Size size) {
    // 背景透明且无圆形裁剪：不画外围底色圈/底盘，动效可溢出
    // 舞台边界向外扩散（跑出屏幕边缘也没关系），直接融入页面背景。

    final double p = phase();
    final double a = amp().clamp(0.0, 1.0);
    switch (style) {
      case WaveStyle.flowing:
        _paintFlowing(canvas, size, p, a);
      case WaveStyle.bars:
        _paintBars(canvas, size, p, a);
      case WaveStyle.ring:
        _paintRing(canvas, size, p, a);
      case WaveStyle.planet:
        _paintPlanet(canvas, size, p, a);
      case WaveStyle.blob:
        _paintBlob(canvas, size, p, a);
      case WaveStyle.glazed:
        _paintGlazed(canvas, size, p, a);
      case WaveStyle.classic:
        break;
    }
  }

  void _paintFlowing(Canvas canvas, Size size, double p, double a) {
    const int layers = 3;
    for (int layer = 0; layer < layers; layer++) {
      final double baseY = size.height * (0.58 + layer * 0.13);
      final double maxAmp = size.height * 0.17 * (1 - layer * 0.22) * a;
      // 波浪向左右溢出舞台，边缘不被切断。
      final Path path = Path()..moveTo(-size.width * 0.3, size.height * 1.3);
      const int steps = 64;
      for (int i = 0; i <= steps; i++) {
        final double x = size.width * (-0.3 + 1.6 * i / steps);
        final double level = _level(
          i / steps,
          i ~/ 2 + layer * 17,
          p + layer * 0.7,
        );
        final double y =
            baseY -
            math.sin(i / steps * math.pi) * maxAmp * level -
            math.sin(i * 0.35 + p * 2.2 + layer) * maxAmp * 0.35;
        path.lineTo(x, y);
      }
      path
        ..lineTo(size.width * 1.3, size.height * 1.3)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..color = Color.alphaBlend(
            accent.withValues(alpha: 0.26 - layer * 0.06),
            foreground.withValues(alpha: 0.10 - layer * 0.02),
          ),
      );
    }
  }

  void _paintBars(Canvas canvas, Size size, double p, double a) {
    // 封面已是大圆，均衡器柱收成沿圆周的薄层柱条（径向），
    // 不被封面遮没；与 ring 的细线波纹区分：柱更粗、带圆角端。
    const int count = 36;
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double innerR = size.shortestSide * 0.448;
    final Paint paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(3.0, size.shortestSide * 0.016);
    for (int i = 0; i < count; i++) {
      final double angle = i / count * math.pi * 2 - math.pi / 2;
      final double level = _level(1 - (1 - 2 * i / count).abs(), i, p);
      final double len = size.shortestSide * 0.10 * level * (0.15 + 0.85 * a);
      final Offset dir = Offset(math.cos(angle), math.sin(angle));
      paint.color = i % 4 == 0
          ? Color.alphaBlend(
              accent.withValues(alpha: 0.85),
              foreground.withValues(alpha: 0.7),
            )
          : foreground.withValues(alpha: 0.78);
      canvas.drawLine(
        center + dir * innerR,
        center + dir * (innerR + len),
        paint,
      );
    }
  }

  void _paintRing(Canvas canvas, Size size, double p, double a) {
    final Offset center = Offset(size.width / 2, size.height * 0.5);
    final double radius = size.shortestSide * 0.44;
    // 扩散波纹：三圈按相位外扩淡出。
    for (int k = 0; k < 3; k++) {
      final double t = ((p * 0.35 + k / 3) % 1.0);
      canvas.drawCircle(
        center,
        radius * (1.02 + t * 0.30),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = foreground.withValues(alpha: (1 - t) * 0.35 * a),
      );
    }
    // 环形柱条。
    const int count = 44;
    final Paint paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(2.0, size.shortestSide * 0.012);
    for (int i = 0; i < count; i++) {
      final double angle = i / count * math.pi * 2 - math.pi / 2;
      // 环上左右镜像：顶部低频、底部高频，两侧对称。
      final double level = _level(1 - (1 - 2 * i / count).abs(), i, p);
      final double len = size.shortestSide * 0.10 * level * (0.12 + 0.88 * a);
      final Offset inner =
          center + Offset(math.cos(angle), math.sin(angle)) * radius;
      final Offset outer =
          center + Offset(math.cos(angle), math.sin(angle)) * (radius + len);
      paint.color = i % 5 == 0
          ? Color.alphaBlend(
              accent.withValues(alpha: 0.8),
              foreground.withValues(alpha: 0.7),
            )
          : foreground.withValues(alpha: 0.72);
      canvas.drawLine(inner, outer, paint);
    }
    canvas.drawCircle(
      center,
      radius * 0.92,
      Paint()..color = foreground.withValues(alpha: 0.08),
    );
  }

  /// 封面圆盘：渐变 + 高光，planet/blob/glazed 共用。
  void _paintDisc(Canvas canvas, Offset center, double radius) {
    final Rect rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          radius: 1.15,
          colors: <Color>[
            Color.alphaBlend(Colors.white.withValues(alpha: 0.38), top),
            top,
            bottom,
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center + Offset(-radius * 0.34, -radius * 0.4),
      radius * 0.22,
      Paint()..color = Colors.white.withValues(alpha: 0.06),
    );
  }

  void _paintPlanet(Canvas canvas, Size size, double p, double a) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double base = size.shortestSide * 0.46;
    // 星尘：种子定位的微光点，缓慢明灭。
    for (int i = 0; i < 26; i++) {
      final double ang = rhythm.level(i + 40, 0) * math.pi * 2;
      // 星尘散布到舞台外围，不被任何圆形边界切掉。
      final double dist =
          size.shortestSide * (0.50 + rhythm.level(i + 80, 0) * 0.20);
      final double tw = 0.25 + 0.75 * _level(i / 25, i + 120, p * 0.5);
      canvas.drawCircle(
        center + Offset(math.cos(ang), math.sin(ang)) * dist,
        1.1 + rhythm.level(i + 160, 0) * 1.4,
        Paint()..color = foreground.withValues(alpha: 0.55 * tw * a),
      );
    }
    // 多层轨道环（无轨道小点/光晕，避免突兀圆点）。
    const List<double> orbitScale = <double>[1.07, 1.16, 1.26];
    for (int k = 0; k < orbitScale.length; k++) {
      final double r = base * orbitScale[k];
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..color = foreground.withValues(
            alpha: (0.55 - k * 0.10) * (0.45 + 0.55 * a),
          ),
      );
    }
    // 封面呼吸：律动电平驱动缓慢缩放。
    final double breath = 1 + (_level(0.08, 3, p) - 0.5) * 0.06 * a;
    _paintDisc(canvas, center, base * breath);
  }

  Path _blobPath(
    Offset center,
    double radius,
    double p,
    double a,
    int seedOff,
  ) {
    const int points = 14;
    final List<Offset> pts = <Offset>[];
    for (int i = 0; i < points; i++) {
      final double ang = i / points * math.pi * 2;
      // 形变收敛：旧系数 0.60 让半径 ±30% 乱涨，无封面时
      // 整块被拉成不规则巨块（真机截图）。现在电平只贡献
      // ±7%、正弦 ±2.5%，保持近圆有机流动，律动仍可见。
      final double wobble =
          (_level(1 - (1 - 2 * i / points).abs(), i + seedOff, p) - 0.5) *
              0.14 *
              a +
          math.sin(ang * 3 + p * 1.4 + seedOff) * 0.025 * a;
      final double r = radius * (1 + wobble);
      pts.add(center + Offset(math.cos(ang), math.sin(ang)) * r);
    }
    // Catmull-Rom 闭合平滑。
    final Path path = Path()..moveTo(pts[0].dx, pts[0].dy);
    for (int i = 0; i < points; i++) {
      final Offset p0 = pts[(i - 1 + points) % points];
      final Offset p1 = pts[i];
      final Offset p2 = pts[(i + 1) % points];
      final Offset p3 = pts[(i + 2) % points];
      final Offset c1 = p1 + (p2 - p0) / 6;
      final Offset c2 = p2 - (p3 - p1) / 6;
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }
    return path..close();
  }

  void _paintBlob(Canvas canvas, Size size, double p, double a) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    // blob 形变 + 柔光晕染可溢出舞台，无圆形边缘硬切。
    final double radius = size.shortestSide * 0.42;
    // 柔光晕染：外层 blob 模糊（单路径，范围受 RepaintBoundary 隔离）。
    // 柔光晕染用径向渐变代替 MaskFilter.blur：大半径模糊每帧
    // 重绘是进页/动画卡顿的大头，渐变视觉接近且便宜得多。
    final Rect glowRect = Rect.fromCircle(
      center: center,
      radius: radius * 1.65,
    );
    canvas.drawPath(
      _blobPath(center, radius * 1.04, p * 0.9, a, 31),
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            Color.alphaBlend(
              accent.withValues(alpha: 0.42),
              foreground.withValues(alpha: 0.16),
            ),
            accent.withValues(alpha: 0),
          ],
          stops: const <double>[0.55, 1.0],
        ).createShader(glowRect),
    );
    // 两层错相 blob 叠加出水滴流动感。
    canvas.drawPath(
      _blobPath(center, radius * 1.02, p, a, 17),
      Paint()..color = foreground.withValues(alpha: 0.10),
    );
    final Path body = _blobPath(center, radius, p * 1.08, a, 5);
    final Rect rect = Rect.fromCircle(center: center, radius: radius * 1.2);
    canvas.drawPath(
      body,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.35),
          radius: 1.2,
          colors: <Color>[
            Color.alphaBlend(Colors.white.withValues(alpha: 0.42), top),
            top,
            bottom,
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center + Offset(-radius * 0.32, -radius * 0.38),
      radius * 0.22,
      Paint()..color = Colors.white.withValues(alpha: 0.06),
    );
  }

  void _paintGlazed(Canvas canvas, Size size, double p, double a) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double discR = size.shortestSide * 0.45;
    final double outerR = size.shortestSide * 0.55;
    // 虹彩色：由封面色/动态取色派生色相偏移。
    final HSLColor hsl = HSLColor.fromColor(
      Color.alphaBlend(accent.withValues(alpha: 0.5), top),
    );
    Color hueShift(double deg, double alpha) => hsl
        .withHue((hsl.hue + deg) % 360)
        .withSaturation((hsl.saturation + 0.35).clamp(0.0, 1.0))
        .withLightness((hsl.lightness + 0.18).clamp(0.0, 1.0))
        .toColor()
        .withValues(alpha: alpha);
    // 同心光环：唱片纹理，扫光相位随律动旋转。
    const int rings = 20;
    final double sweep = p * (0.25 + 0.55 * a);
    for (int k = 0; k < rings; k++) {
      final double t = k / (rings - 1);
      final double r = discR + (outerR - discR) * t;
      final double pulse = _level(k / (rings - 1), k, p);
      final Rect rect = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.0, size.shortestSide * 0.006)
          ..shader = SweepGradient(
            startAngle: sweep + t * 0.9,
            endAngle: sweep + t * 0.9 + math.pi * 2,
            colors: <Color>[
              hueShift(-50, 0.10 + 0.25 * pulse * a),
              hueShift(0, 0.55 + 0.4 * pulse * a),
              hueShift(60, 0.85),
              hueShift(130, 0.35),
              hueShift(-50, 0.10 + 0.25 * pulse * a),
            ],
            stops: const <double>[0.0, 0.32, 0.5, 0.72, 1.0],
          ).createShader(rect),
      );
    }
    _paintDisc(
      canvas,
      center,
      discR * (1 + (_level(0.15, 2, p) - 0.5) * 0.06 * a),
    );
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.style != style ||
      old.top != top ||
      old.bottom != bottom ||
      old.accent != accent ||
      old.foreground != foreground;
}
