import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'haze_theme.dart';
import 'icons.dart';
import 'layout.dart';

/// 弹层里的前景色。
///
/// 播放页的弹层浮在黑色画面上，而浅色主题下 [HazeType] 的主文字是近黑色，
/// 直接画上去等于没写字。所以弹层自己带一档前景色：默认取当前主题的主文字色，
/// 「发现」页这类普通页面不传参数，渲染结果与从前一致。
///
/// 用 [InheritedWidget] 往下传而不是逐行传参：一张弹层里通常有十几行文字，
/// 让 [HazeSheetRow] 自己往上取，调用方只需在弹层这一层写一次。
class _SheetInk extends InheritedWidget {
  const _SheetInk({required this.foreground, required super.child});

  final Color foreground;

  static _SheetInk? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SheetInk>();

  @override
  bool updateShouldNotify(_SheetInk oldWidget) =>
      oldWidget.foreground != foreground;
}

/// 统一的 Material 3 底部弹层（surfaceContainerLow + 顶部 28 圆角 + 拖拽柄）。
///
/// 播放页的倍速/字幕/音轨/定时四处，和「发现」页的"加入播放列表"一处，
/// 原本各写了一遍同一段 `showModalBottomSheet` + [GlassSurface] 组合。
/// 尺寸、模糊、外边距、底部安全区处理都是逐字节相同的，所以合并到这里：
/// 以后要调弹层的圆角或模糊，只改这一份。
///
/// `isScrollControlled` 让长列表弹层按内容定高；底色与圆角走主题
/// bottomSheetTheme，不再做透明玻璃。
///
/// [foreground] / [secondaryForeground] 是给"弹层背后是黑画面"的调用方准备的
/// （播放页传白 / 白 70）。默认值是当前主题的主文字色与次级文字色，
/// 所以不传也不会改变原先的观感。
///
/// [action] 是标题行右侧的动作（「均衡器」右上角的「自定义」就挂在这里）；
/// 不传时标题仍是原本那一行居中的文字。
///
/// [maxHeightFactor] 给弹层加一条"最多占屏幕多高"的上限；不传 = 不加限制，
/// 与改动之前完全一致（「发现」页那张"加入播放列表"就不传）。「播放列表」传 0.5：
/// 队列可能有几十条，不封顶的话这张表会一路顶到屏幕上方，把正在播的画面盖住。
Future<T?> showHazeGlassSheet<T>(
  BuildContext context, {
  required String title,
  required List<Widget> children,
  Color? foreground,
  Color? secondaryForeground,
  String? subtitle,
  Widget? action,
  double? maxHeightFactor,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // 宽屏上弹层收进居中的 640 列，不再拉满整屏。
    constraints: const BoxConstraints(maxWidth: HazeLayout.sheetMaxWidth),
    builder: (BuildContext context) {
      final HazeColors haze = HazeColors.of(context);
      final HazeType type = HazeType.of(context);
      final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
      final Color titleColor = foreground ?? haze.label;
      final Color secondaryColor = secondaryForeground ?? haze.labelSecondary;
      // null = 不加高度上限（改动之前就是这个行为，所以「发现」页那张弹层不传）。
      final double? maxHeight = maxHeightFactor == null
          ? null
          : MediaQuery.sizeOf(context).height * maxHeightFactor;
      Widget sheet = Padding(
        padding: const EdgeInsets.only(bottom: HazeSpacing.md),
        child: _SheetInk(
          foreground: titleColor,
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
                // M3 弹层标题左对齐，与下面各行的左缘同一条线。
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(title, style: type.title3.copyWith(color: titleColor, fontWeight: FontWeight.w500)),
                    ),
                    ?action,
                  ],
                ),
              ),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    HazeSpacing.lg,
                    0,
                    HazeSpacing.lg,
                    HazeSpacing.sm,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      subtitle,
                      style: type.footnote.copyWith(color: secondaryColor),
                    ),
                  ),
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
      // 封顶包在弹层内容外面：它只限制弹层本身的高度，里面的 `Flexible`
      // 与 `SingleChildScrollView` 由此有了真正的上界——内容超出就在弹层里滚，
      // 而不是把弹层一路顶到屏幕上方。
      if (maxHeight != null) {
        sheet = ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: sheet,
        );
      }
      return Padding(
        padding: EdgeInsets.only(bottom: padding.bottom),
        child: sheet,
      );
    },
  );
}

/// 弹层里的一行：左标签 + 可选的勾选。
///
/// 播放页那份带 `selected`（当前字幕轨 / 音轨打勾），「发现」页那份没有；
/// 合并后 `selected` 默认 false，两边的渲染不变。
///
/// [maxLines] / [overflow] 同理是显式参数而不是写死：播放页的轨道名允许换行，
/// 「发现」页的播放列表名单行截断，两者原本就是这样，不合并这个差异。
///
/// [color] 为空时依次取 [showHazeGlassSheet] 给的前景色、主题主文字色——
/// 于是播放页那几张弹层能整片转白，而「发现」页仍是原来的颜色。
class HazeSheetRow extends StatelessWidget {
  const HazeSheetRow({
    super.key,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.maxLines,
    this.overflow,
    this.color,
    this.subtitle,
    this.trailingText,
  });

  final String label;
  final VoidCallback onTap;
  final bool selected;
  final int? maxLines;
  final TextOverflow? overflow;

  /// 副标题（队列行显示序号/艺人等次级信息）。
  final String? subtitle;

  /// 右侧次级文字（队列行显示时长），与勾选位并排右对齐。
  final String? trailingText;

  /// 覆盖本行文字色。用于"关闭字幕""关闭定时"这类次要行。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final HazeColors haze = HazeColors.of(context);
    final HazeType type = HazeType.of(context);
    final Color labelColor =
        color ?? _SheetInk.maybeOf(context)?.foreground ?? haze.label;
    final scheme = Theme.of(context).colorScheme;
    // 选中行整行色块（内嵌圆角），不只靠勾选区分；
    // 外层左右各收 8、内层补回，文字左缘与标题仍同一条线。
    // 播放页弹层前景被覆盖成白色时，色块改用前景色低透明叠加，
    // 否则浅蓝底 + 白字读不出来。
    final Color? ink = _SheetInk.maybeOf(context)?.foreground;
    final Color selectedBg = (ink != null && ink != haze.label)
        ? ink.withValues(alpha: 0.18)
        : scheme.secondaryContainer;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm),
      child: Material(
        color: selected ? selectedBg : Colors.transparent,
        borderRadius: BorderRadius.circular(HazeRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm, vertical: HazeSpacing.sm),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        label,
                        maxLines: maxLines,
                        overflow: overflow,
                        style: type.callout.copyWith(color: labelColor, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
                      ),
                      if (subtitle != null)
                        Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: type.footnote.copyWith(color: labelColor.withValues(alpha: 0.64))),
                    ],
                  ),
                ),
                if (trailingText != null) ...<Widget>[
                  const SizedBox(width: HazeSpacing.md),
                  Text(trailingText!, style: type.numeric.copyWith(color: labelColor.withValues(alpha: 0.64))),
                ],
                // 勾选位常驻保留，选中与否不改变文字右缘。
                SizedBox(
                  width: 40,
                  child: selected ? Align(alignment: Alignment.centerRight, child: HazeIcon(HazeIcons.check, size: 20, color: haze.accent)) : null,
                ),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }
}
