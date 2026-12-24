import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'icons.dart';

/// 全应用布局令牌（Material 3 规范）。
///
/// 栅格：间距只用 8dp 阶梯（8/16/24/32/48，4 仅作图标与文字的微调）；
/// 页面边距 compact 16 / medium 24 / expanded 32；内容列最大宽 840，
/// 宽屏（折叠屏展开、平板）居中而不是把列表拉满整屏。
/// 触控目标一律 ≥48；媒体列表行统一 72 高、封面位 48、圆角 12。
abstract final class HazeLayout {
  /// M3 窗口尺寸分级断点。
  static const double mediumBreakpoint = 600;
  static const double expandedBreakpoint = 840;

  /// 内容列最大宽度：超过后居中，两侧留白。
  static const double contentMaxWidth = 840;

  /// 设置、弹层这类阅读型表面的最大宽度。
  static const double readingMaxWidth = 720;
  static const double sheetMaxWidth = 640;

  /// 播放器底部控制区的最大宽度（单手可达，不随屏宽拉开）。
  static const double playerControlsMaxWidth = 640;

  static const double minTouchTarget = 48;
  static const double listRowHeight = 72;
  static const double coverSize = 48;

  /// 播放页封面/动效圆边长：参考主流播放器的大圆占比，竖屏占
  /// 屏宽 82%（上限 420），横屏按屏高 58%；再被舞台实际可用
  /// 宽高收口，矮屏/小屏自动缩小，永不溢出、不挤压底部控件。
  static double playerArtworkSide({required Size screen, required Size available}) {
    final bool landscape = screen.width > screen.height;
    final double target = landscape
        ? (screen.height * 0.62).clamp(160.0, 460.0)
        : (screen.width * 0.96).clamp(200.0, 460.0);
    final double cap = available.shortestSide;
    return target < cap ? target : cap;
  }

  static bool isMedium(double width) => width >= mediumBreakpoint;
  static bool isExpanded(double width) => width >= expandedBreakpoint;

  /// 页面左右边距随窗口宽度分级。
  static double pageMargin(double width) {
    if (width >= expandedBreakpoint) return HazeSpacing.xxl;
    if (width >= mediumBreakpoint) return HazeSpacing.xl;
    return HazeSpacing.lg;
  }

  /// 网格列数：手机 2 列，中屏 3 列，宽屏 4 列。
  static int gridColumns(double width) {
    if (width >= expandedBreakpoint) return 4;
    if (width >= mediumBreakpoint) return 3;
    return 2;
  }
}

/// 把页面内容收进居中的最大宽列。滚动视图整体包进来即可：
/// 窄屏无效果，宽屏列表/卡片不再被拉满整屏。
class HazeContentWidth extends StatelessWidget {
  const HazeContentWidth({
    super.key,
    required this.child,
    this.maxWidth = HazeLayout.contentMaxWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// 子页面顶栏：48 触控目标的返回 + 标题/副标题 + 右侧操作。
/// 各详情页共用同一条基线，不再各写一套边距与字号。
class HazeSubPageHeader extends StatelessWidget {
  const HazeSubPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onBack,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final double margin = HazeLayout.pageMargin(
      MediaQuery.sizeOf(context).width,
    );
    return Padding(
      // 左边距减去按钮内衬，让返回图标的视觉左缘落在页面边距上；
      // 触控目标本身仍是完整的 48。
      padding: EdgeInsets.fromLTRB(
        margin - HazeSpacing.sm,
        HazeSpacing.sm,
        margin - HazeSpacing.sm,
        HazeSpacing.sm,
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: '返回',
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
            icon: const HazeIcon(HazeIcons.chevronLeft, size: 24),
          ),
          const SizedBox(width: HazeSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}
