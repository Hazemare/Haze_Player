import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/list_rows.dart';
import 'import_controller.dart';

/// 浏览页：管理已添加的媒体来源（库），并从这里重新扫描。
///
/// 视频与音频都不再有独立入口，内容全部经由"库"进入 App；
/// 重扫不弹选择器，靠建库时持久化的 SAF 授权直接走。
class BrowsePage extends ConsumerWidget {
  const BrowsePage({super.key, this.embedded = false});

  /// 嵌在资料库「文件夹」分段里时不带 Scaffold 与大标题。
  final bool embedded;

  Future<void> _rescan(BuildContext context, WidgetRef ref, LibraryView lib) async {
    final int? written = await ref.read(importControllerProvider.notifier).rescan(lib);
    if (!context.mounted) return;
    final ImportState st = ref.read(importControllerProvider);
    if (st.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(st.error!)));
    } else if (written != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重扫完成，共 $written 个媒体')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<LibraryView> libs =
        ref.watch(librariesProvider).asData?.value ?? const <LibraryView>[];
    final ImportState st = ref.watch(importControllerProvider);

    final Widget scroll = CustomScrollView(
      slivers: <Widget>[
        if (!embedded)
          SliverToBoxAdapter(
            child: HazeLargeTitle(
              title: '浏览',
              subtitle: libs.isEmpty ? null : '${libs.length} 个来源',
              leading: HazeCircleButton(
                icon: HazeIcons.chevronLeft,
                size: 40,
                semanticLabel: '返回',
                onTap: () => Navigator.of(context).maybePop(),
              ),
              actions: <Widget>[
                HazeCircleButton(
                  icon: HazeIcons.plus,
                  size: 40,
                  semanticLabel: '添加来源',
                  onTap: () => pickFolderAndImport(context, ref),
                ),
              ],
            ),
          ),

        if (st.running)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, 0, HazeSpacing.lg, HazeSpacing.md),
              child: Container(
                padding: const EdgeInsets.all(HazeSpacing.md),
                decoration: BoxDecoration(
                  color: haze.surface,
                  borderRadius: BorderRadius.circular(HazeRadius.card),
                ),
                child: Row(
                  children: <Widget>[
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: HazeSpacing.md),
                    Expanded(
                      child: Text(
                        '正在扫描 ${st.libraryName ?? ''} · '
                        '已找到 ${st.mediaFound} 个 · 检查 ${st.filesSeen} 个文件',
                        style: type.subheadline.copyWith(color: haze.labelSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        if (libs.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: HazeEmptyState(
              icon: HazeIcons.folderOpen,
              title: '还没有添加来源',
              description: '选一个文件夹，Haze 会自动识别里面能播的音视频并收进库。',
              action: HazePrimaryButton(
                label: '选择文件夹',
                icon: HazeIcons.plus,
                onTap: () => pickFolderAndImport(context, ref),
              ),
            ),
          )
        else
          SliverList.separated(
            itemCount: libs.length,
            separatorBuilder: (BuildContext c, int i) => const HazeDivider(indent: 80),
            itemBuilder: (BuildContext context, int index) {
              final LibraryView lib = libs[index];
              return HazeMediaRow(
                onTap: st.running ? () {} : () => _rescan(context, ref, lib),
                leading: HazeRowCover(
                  child: HazeIcon(HazeIcons.folder, size: 24, color: haze.labelSecondary),
                ),
                title: lib.name,
                meta:
                    '${lib.itemCount} 个媒体'
                    '${lib.lastScanAt == null ? '' : ' · ${formatRelative(lib.lastScanAt!)}扫描'}',
                trailing: TextButton(
                  onPressed: st.running ? null : () => _rescan(context, ref, lib),
                  child: const Text('重新扫描'),
                ),
              );
            },
          ),
        const SliverToBoxAdapter(child: SizedBox(height: HazeSpacing.xxxl)),
      ],
    );
    if (embedded) return scroll;
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(bottom: false, child: HazeContentWidth(child: scroll)),
    );
  }
}
