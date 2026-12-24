import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'icons.dart';

/// 封面占位（无封面图时）：Material You 色阶渐变 + 柔光圆 + 精致音符。
///
/// 旧版是灰蓝方块里一个细线音符，真机反馈太丑。新版：
/// - 底色按种子稳定散列到一组柔和双色渐变（同专辑同色）；
/// - 两团半透明柔光圆错开，制造层次而不是死板纯色；
/// - 中央音符用填充型 artworkNote SVG，坐在半透明圆底上，
///   底部一条均衡器式波形条呼应播放器身份；
/// - 小尺寸（列表行）自动省略波形条，只留音符，避免糊成一团。
class ArtworkPlaceholder extends StatelessWidget {
  const ArtworkPlaceholder({
    super.key,
    required this.seed,
    this.size,
    this.borderRadius,
    this.isVideo = false,
  });

  /// 散列种子（专辑名/标题），同种子同配色。
  final String seed;

  /// 边长；为空时撑满父级（播放页大封面）。
  final double? size;

  final double? borderRadius;
  final bool isVideo;

  static const List<List<Color>> _palettes = <List<Color>>[
    <Color>[Color(0xFF5B6ABF), Color(0xFF2A2F5C)],
    <Color>[Color(0xFF9A5B7A), Color(0xFF40263A)],
    <Color>[Color(0xFF3E8A72), Color(0xFF1C3A30)],
    <Color>[Color(0xFFB07A3E), Color(0xFF4A3018)],
    <Color>[Color(0xFF4A7AB5), Color(0xFF20344E)],
    <Color>[Color(0xFF7A5BA6), Color(0xFF35244E)],
    <Color>[Color(0xFFB55A5A), Color(0xFF4E2424)],
    <Color>[Color(0xFF3E9A9A), Color(0xFF1C3D3D)],
  ];

  /// 种子对应的双色渐变（波浪动效样式共用，保证同曲同色）。
  static List<Color> paletteFor(String seed) =>
      _palettes[seed.hashCode.abs() % _palettes.length];

  @override
  Widget build(BuildContext context) {
    final HazeColors haze = HazeColors.of(context);
    final List<Color> colors = paletteFor(seed);
    // 动态取色种子掺一点进去，让占位跟系统壁纸色有呼应又不千篇一律。
    final Color top = Color.alphaBlend(
      haze.accent.withValues(alpha: 0.22),
      colors[0],
    );
    final Color bottom = colors[1];

    final Widget art = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double side = size ??
            (constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 200);
        final bool large = side >= 120;
        final double noteSize = (side * (large ? 0.34 : 0.42)).clamp(18.0, 120.0);
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[top, bottom],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 柔光圆：右上与左下错开，低透明度制造纵深。
              Positioned(
                top: -side * 0.28,
                right: -side * 0.22,
                child: _glow(side * 0.72, Colors.white.withValues(alpha: 0.16)),
              ),
              Positioned(
                bottom: -side * 0.34,
                left: -side * 0.18,
                child: _glow(side * 0.64, Colors.black.withValues(alpha: 0.18)),
              ),
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: noteSize * 1.72,
                      height: noteSize * 1.72,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 1,
                        ),
                      ),
                      child: HazeIcon(
                        isVideo ? HazeIcons.film : HazeIcons.artworkNote,
                        size: noteSize,
                        color: Colors.white.withValues(alpha: 0.92),
                      ),
                    ),
                    if (large) ...<Widget>[
                      SizedBox(height: side * 0.07),
                      _WaveformBars(width: side * 0.42),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );

    final Widget clipped = ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius ?? HazeRadius.md),
      child: art,
    );
    if (size == null) return clipped;
    return SizedBox(width: size, height: size, child: clipped);
  }

  Widget _glow(double diameter, Color color) {
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }
}

/// 底部均衡器波形条：固定一组高低错落的圆角竖条。
class _WaveformBars extends StatelessWidget {
  const _WaveformBars({required this.width});

  final double width;

  static const List<double> _heights = <double>[
    0.35, 0.62, 0.92, 0.55, 1.0, 0.48, 0.78, 0.4, 0.66, 0.3,
  ];

  @override
  Widget build(BuildContext context) {
    final double barWidth = width / (_heights.length * 2 - 1);
    final double maxHeight = width * 0.16;
    return SizedBox(
      width: width,
      height: maxHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          for (int i = 0; i < _heights.length; i++) ...<Widget>[
            if (i > 0) SizedBox(width: barWidth),
            Container(
              width: barWidth,
              height: maxHeight * _heights[i],
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(barWidth),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
