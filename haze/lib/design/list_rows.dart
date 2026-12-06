import 'package:material_ui/material_ui.dart';

import 'haze_colors.dart';
import 'haze_theme.dart';

/// 媒体列表行：左侧一个图标位 + 标题/副标题两行 + 右侧尾部（通常是时长）。
///
/// 搜索页的结果行与音乐库的歌曲行原本是两段逐字节相同的骨架——同样的
/// `horizontal: 16 / vertical: 12` 内边距、同样的 `body16` + `caption` 两行、
/// 同样的尾部时长。差别只在最左边那一格（封面方块 vs 曲目序号），所以
/// 那一格留给调用方传，其余归到这里。
///
/// 播放列表行与发现页的文件行**没有**并进来：前者副标题是 clip 而不是
/// ellipsis，后者内边距与字号都不同，合并会改变渲染。
class HazeMediaRow extends StatelessWidget {
  const HazeMediaRow({
    super.key,
    required this.leading,
    required this.title,
    required this.meta,
    required this.onTap,
    this.trailing,
  });

  final Widget leading;
  final String title;
  final String meta;
  final Widget? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final HazeType type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.lg,
          vertical: HazeSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            leading,
            const SizedBox(width: HazeSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.callout,
                  ),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.caption,
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
