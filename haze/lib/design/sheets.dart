import 'package:material_ui/material_ui.dart';

import 'glass.dart';
import 'haze_colors.dart';
import 'haze_theme.dart';
import 'icons.dart';

/// 统一的玻璃底部弹层。
///
/// 播放页的倍速/字幕/音轨/定时四处，和「发现」页的"加入播放列表"一处，
/// 原本各写了一遍同一段 `showModalBottomSheet` + [GlassSurface] 组合。
/// 尺寸、模糊、外边距、底部安全区处理都是逐字节相同的，所以合并到这里：
/// 以后要调弹层的圆角或模糊，只改这一份。
///
/// 透明底 + `isScrollControlled` 是刻意的：让下面的画面透出来形成真正的模糊，
/// 而不是糊一块灰。
Future<T?> showHazeGlassSheet<T>(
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

/// 弹层里的一行：左标签 + 可选的勾选。
///
/// 播放页那份带 `selected`（当前倍速/字幕轨打勾），「发现」页那份没有；
/// 合并后 `selected` 默认 false，两边的渲染不变。
///
/// [maxLines] / [overflow] 同理是显式参数而不是写死：播放页的轨道名允许换行，
/// 「发现」页的播放列表名单行截断，两者原本就是这样，不合并这个差异。
class HazeSheetRow extends StatelessWidget {
  const HazeSheetRow({
    super.key,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.maxLines,
    this.overflow,
  });

  final String label;
  final VoidCallback onTap;
  final bool selected;
  final int? maxLines;
  final TextOverflow? overflow;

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
            Expanded(
              child: Text(
                label,
                maxLines: maxLines,
                overflow: overflow,
                style: type.callout,
              ),
            ),
            if (selected) HazeIcon(HazeIcons.check, size: 18, color: haze.accent),
          ],
        ),
      ),
    );
  }
}
