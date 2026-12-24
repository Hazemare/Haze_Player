import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';

/// 一个矢量图标的句柄。
///
/// 刻意不用 `IconData`：那套走的是图标字体，字形来自 Material Icons，
/// 和这套界面想要的"细描边、圆端点"完全不是一路。这里改成直接指向一份 SVG，
/// 想改形状改文件即可，不必重新打包字体。
@immutable
class HazeIconData {
  const HazeIconData(this.name);

  /// `assets/icons/` 下的文件名（不含扩展名）。
  final String name;

  String get asset => 'assets/icons/$name.svg';

  @override
  bool operator ==(Object other) => other is HazeIconData && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

/// 全量图标表。
///
/// 统一规格：24×24 视框、几何留白 3～21。
/// 自绘的那批按 Material Symbols 风格重绘：2 描边、圆端点圆连接、
/// 光学边界 3～21，选中态填充/未选中描边；填充型的几个（play / pause / 前后切歌，
/// 以及下面从用户自备图里归一过来的一组）只把描边改成填充，端点仍是圆的，
/// 这样细线与实块混排时重量感是连续的。
///
/// seekBack10 / seekForward10 / speed / equalizer 与重写的 playlist / more
/// 来自用户下载的一组图标：源图多为 1024 或 1073 视框、内容自带留白且各不一样。
/// 归一方式是「按内容框等比缩放进 3..21」，即在 `<g transform>` 里平移+缩放，
/// **不改动任何路径数据**——图形一个点都没变形，只是换了坐标系。
///
/// cast / download / subtitle / timer / favorite / settingsGroup 是用户后来补的一批
/// （同样是 1024 视框、内容框各不相同），走的是完全相同的归一流程，
/// 所以它们和上面那组摆在一起时重量感、留白都一致。
abstract final class HazeIcons {
  static const HazeIconData home = HazeIconData('home');
  static const HazeIconData homeFilled = HazeIconData('homeFilled');
  static const HazeIconData search = HazeIconData('search');
  static const HazeIconData searchOff = HazeIconData('searchOff');
  static const HazeIconData settings = HazeIconData('settings');
  static const HazeIconData info = HazeIconData('info');
  static const HazeIconData chevronLeft = HazeIconData('chevronLeft');
  static const HazeIconData chevronRight = HazeIconData('chevronRight');
  static const HazeIconData more = HazeIconData('more');
  static const HazeIconData rotate = HazeIconData('rotate');
  static const HazeIconData play = HazeIconData('play');
  static const HazeIconData pause = HazeIconData('pause');
  static const HazeIconData skipPrevious = HazeIconData('skipPrevious');
  static const HazeIconData skipNext = HazeIconData('skipNext');
  static const HazeIconData rotateArrow = HazeIconData('rotateArrow');
  static const HazeIconData musicNote = HazeIconData('musicNote');
  static const HazeIconData artworkNote = HazeIconData('artworkNote');
  static const HazeIconData film = HazeIconData('film');
  static const HazeIconData folder = HazeIconData('folder');
  static const HazeIconData folderOpen = HazeIconData('folderOpen');
  static const HazeIconData plus = HazeIconData('plus');
  static const HazeIconData check = HazeIconData('check');
  static const HazeIconData close = HazeIconData('close');
  static const HazeIconData trash = HazeIconData('trash');
  static const HazeIconData dragHandle = HazeIconData('dragHandle');
  static const HazeIconData playlist = HazeIconData('playlist');
  static const HazeIconData playlistAdd = HazeIconData('playlistAdd');
  static const HazeIconData repeat = HazeIconData('repeat');
  static const HazeIconData repeatOne = HazeIconData('repeatOne');
  static const HazeIconData shuffle = HazeIconData('shuffle');
  static const HazeIconData musicLibrary = HazeIconData('musicLibrary');
  static const HazeIconData videoLibrary = HazeIconData('videoLibrary');
  static const HazeIconData compass = HazeIconData('compass');
  static const HazeIconData compassFilled = HazeIconData('compassFilled');
  static const HazeIconData seekBack10 = HazeIconData('seekBack10');
  static const HazeIconData seekForward10 = HazeIconData('seekForward10');
  static const HazeIconData speed = HazeIconData('speed');
  static const HazeIconData equalizer = HazeIconData('equalizer');
  static const HazeIconData cast = HazeIconData('cast');
  static const HazeIconData download = HazeIconData('download');
  static const HazeIconData subtitle = HazeIconData('subtitle');
  static const HazeIconData timer = HazeIconData('timer');
  static const HazeIconData favorite = HazeIconData('favorite');
  static const HazeIconData settingsGroup = HazeIconData('settingsGroup');
  // 播放页新入口自绘图标（歌词 / 画中画 / 章节），同 24 栅格规格。
  static const HazeIconData lyrics = HazeIconData('lyrics');
  static const HazeIconData pip = HazeIconData('pip');
  static const HazeIconData chapter = HazeIconData('chapter');
}

/// 按语义渲染一个 SVG 图标。
///
/// 颜色用 `srcIn` 混合整体染色，所以 SVG 里只需要写成 `#000000` 占位，
/// 深浅主题、选中态、禁用态都由调用方给色，不必为每种颜色准备一份资源。
class HazeIcon extends StatelessWidget {
  const HazeIcon(
    this.icon, {
    super.key,
    this.size = 22,
    this.color,
    this.semanticLabel,
  });

  final HazeIconData icon;
  final double size;

  /// 为空时取当前主题的主文字色。
  final Color? color;

  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final Color tint = color ?? HazeColors.of(context).label;
    // **Center + SizedBox 是必需的，不是冗余。**
    // SVG 会按盒子缩放，而 Material 的 Icon 字号是独立的：同一个 `size: 22`
    // 放在 `StackFit.expand` / 固定尺寸的父级里，Icon 仍是 22，SVG 会被撑满整块
    // （继续播放卡的封面位就这么被放大成了整卡）。套一层 Center 让子级拿到松约束，
    // SizedBox 才能锁住尺寸；父级是松约束时 Center 自动收缩，不会去抢空间。
    return Center(
      child: SizedBox(
        width: size,
        height: size,
        child: SvgPicture.asset(
          icon.asset,
          fit: BoxFit.contain,
          colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
          semanticsLabel: semanticLabel,
          excludeFromSemantics: semanticLabel == null,
        ),
      ),
    );
  }
}

/// 汉堡 ⇄ 左箭头的形变图标。
///
/// 这一个不走 SVG。SVG 是静态矢量，没法在两条路径之间插值形变，而这里要的
/// 恰恰是"三根横线收拢成一支箭头"的过程（抽屉的开合进度就是它的时间轴）。
/// 所以用同样规格的手绘矢量来表示：三条线、按 [progress] 逐点插值到箭头。
class HazeMenuMorph extends StatelessWidget {
  const HazeMenuMorph({
    super.key,
    required this.progress,
    this.size = 24,
    this.color,
  });

  final Animation<double> progress;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final Color tint = color ?? HazeColors.of(context).label;
    return AnimatedBuilder(
      animation: progress,
      builder: (BuildContext context, Widget? child) {
        return CustomPaint(
          size: Size.square(size),
          painter: _MenuMorphPainter(progress.value.clamp(0.0, 1.0), tint),
        );
      },
    );
  }
}

class _MenuMorphPainter extends CustomPainter {
  const _MenuMorphPainter(this.t, this.color);

  final double t;
  final Color color;

  // 归一化坐标（0..1 走满 24 的视框）。
  static const Offset _topLeft = Offset(0.18, 0.28);
  static const Offset _topRight = Offset(0.82, 0.28);
  static const Offset _midLeft = Offset(0.18, 0.5);
  static const Offset _midRight = Offset(0.82, 0.5);
  static const Offset _botLeft = Offset(0.18, 0.72);
  static const Offset _botRight = Offset(0.82, 0.72);

  // 箭头终点：上臂、肘部、下臂。
  static const Offset _arrowTop = Offset(0.64, 0.18);
  static const Offset _arrowElbow = Offset(0.34, 0.5);
  static const Offset _arrowBottom = Offset(0.64, 0.82);

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    Offset at(Offset from, Offset to) => Offset(
          (from.dx + (to.dx - from.dx) * t) * size.width,
          (from.dy + (to.dy - from.dy) * t) * size.height,
        );

    final double width = size.width * 0.075;
    final double fade = 1 - t;

    void line(Offset a, Offset b, double weight) {
      if (weight <= 0.01) return;
      paint.strokeWidth = width * weight;
      canvas.drawLine(a, b, paint);
    }

    // 上臂 / 下臂：两头都往箭头收。肘部那条横线在中途折进来，最后消失。
    //
    // 左端对到肘部、右端对到箭尖——顺序必须这样。反过来配对（左端去箭尖、
    // 右端去肘部）两条端点在 x 上会互相穿过，中途看着像一支朝右的箭头，
    // 再变成朝左，观感是"抖了一下"。
    line(at(_topLeft, _arrowElbow), at(_topRight, _arrowTop), 1);
    line(at(_botLeft, _arrowElbow), at(_botRight, _arrowBottom), 1);
    line(at(_midLeft, _arrowElbow), at(_midRight, _arrowElbow), fade);
  }

  @override
  bool shouldRepaint(_MenuMorphPainter old) =>
      old.t != t || old.color != color;
}
