import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import 'import_controller.dart';

/// 浏览页：管理已添加的媒体来源（库），并从这里重新扫描。
///
/// 视频与音频都不再有独立入口，内容全部经由"库"进入 App；
/// 重扫不弹选择器，靠建库时持久化的 SAF 授权直接走。
class BrowsePage extends ConsumerWidget {
  const BrowsePage({super.key});

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final LibraryView? lib = await ref.read(importControllerProvider.notifier).pickAndImport();
    if (!context.mounted) return;
    if (lib == null) {
      final String? err = ref.read(importControllerProvider).error;
      if (err != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
  }

  Future<void> _rescan(BuildContext context, WidgetRef ref, LibraryView lib) async {
    final int? written = await ref.read(importControllerProvider.notifier).rescan(lib);
    if (!context.mounted) return;
    final ImportState st = ref.read(importControllerProvider);
    if (st.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(st.error!)));
    } else if (written != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('重扫完成，共 $written 个媒体')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<LibraryView> libs =
        ref.watch(librariesProvider).asData?.value ?? const <LibraryView>[];
    final ImportState st = ref.watch(importControllerProvider);

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Row(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(left: HazeSpacing.sm),
                    child: HazeCircleButton(
                      icon: HazeIcons.chevronLeft,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                  Expanded(child: HazeLargeTitle(title: '浏览')),
                  Padding(
                    padding: const EdgeInsets.only(right: HazeSpacing.lg),
                    child: HazeCircleButton(
                      icon: HazeIcons.plus,
                      onTap: () => _add(context, ref),
                    ),
                  ),
                ],
              ),
            ),

            if (st.running)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    HazeSpacing.lg,
                    0,
                    HazeSpacing.lg,
                    HazeSpacing.md,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(HazeSpacing.md),
                    decoration: BoxDecoration(
                      color: haze.surface,
                      borderRadius: BorderRadius.circular(HazeRadius.md),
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
                            style: type.caption.copyWith(color: haze.labelSecondary),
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
                    onTap: () => _add(context, ref),
                  ),
                ),
              )
            else
              SliverList.separated(
                itemCount: libs.length,
                separatorBuilder: (BuildContext c, int i) =>
                    const HazeDivider(indent: HazeSpacing.lg),
                itemBuilder: (BuildContext context, int index) {
                  final LibraryView lib = libs[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HazeSpacing.lg,
                      vertical: HazeSpacing.md,
                    ),
                    child: Row(
                      children: <Widget>[
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(HazeRadius.xs),
                            color: haze.surfaceTertiary,
                          ),
                          child: HazeIcon(
                            HazeIcons.folder,
                            size: 20,
                            color: haze.labelSecondary,
                          ),
                        ),
                        const SizedBox(width: HazeSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                lib.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.body.copyWith(fontSize: 16),
                              ),
                              Text(
                                '${lib.itemCount} 个媒体'
                                '${lib.lastScanAt == null ? '' : ' · ${formatRelative(lib.lastScanAt!)}扫描'}',
                                style: type.caption,
                              ),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: st.running ? null : () => _rescan(context, ref, lib),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: HazeSpacing.md,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: haze.surface,
                              borderRadius: BorderRadius.circular(HazeRadius.pill),
                            ),
                            child: Text(
                              '重新扫描',
                              style: type.caption.copyWith(
                                color: st.running ? haze.labelTertiary : haze.accent,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 80)),
          ],
        ),
      ),
    );
  }
}
