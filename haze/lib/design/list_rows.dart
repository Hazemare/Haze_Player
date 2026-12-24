import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'haze_theme.dart';
import 'layout.dart';

/// 媒体列表行（全应用统一密度）：72 高、左侧 48 封面位、标题 16 /
/// 副标题 14 两行、右侧尾部右对齐。搜索、音乐库、发现文件夹、
/// 播放列表详情都走这一行，不再各写一套内边距与字号。
class HazeMediaRow extends StatelessWidget {
  const HazeMediaRow({
    super.key,
    required this.leading,
    required this.title,
    required this.meta,
    required this.onTap,
    this.trailing,
    this.onLongPress,
  });

  final Widget leading;
  final String title;
  final String meta;
  final Widget? trailing;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final HazeType type = HazeType.of(context);
    final double margin = HazeLayout.pageMargin(
      MediaQuery.sizeOf(context).width,
    );
    // 水波纹内嵌圆角：外层收 8、内层补回，封面左缘仍落在页面边距上，
    // 按压色块不贴边出血（DESIGN.md Shapes）。
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: margin - HazeSpacing.sm),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(HazeRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: HazeLayout.listRowHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HazeSpacing.sm,
                vertical: HazeSpacing.sm,
              ),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: HazeLayout.coverSize,
                  height: HazeLayout.coverSize,
                  child: Center(child: leading),
                ),
                const SizedBox(width: HazeSpacing.lg),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.body.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: HazeSpacing.xxs),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.subheadline.copyWith(
                          color: HazeColors.of(context).labelSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: HazeSpacing.md),
                  trailing!,
                ],
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表行左侧的标准封面位：48×48、圆角 14、色阶底 + 图标。
class HazeRowCover extends StatelessWidget {
  const HazeRowCover({super.key, required this.child, this.color});

  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: HazeLayout.coverSize,
      height: HazeLayout.coverSize,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(HazeRadius.cover),
        color: color ?? scheme.surfaceContainerHighest,
      ),
      child: Center(child: child),
    );
  }
}
