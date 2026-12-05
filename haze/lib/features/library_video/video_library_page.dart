import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../browse/import_controller.dart';
import '../player/player_page.dart';

class VideoLibraryPage extends ConsumerWidget {
  const VideoLibraryPage({super.key});

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final LibraryView? lib = await ref.read(importControllerProvider.notifier).pickAndImport();
    if (!context.mounted) return;
    if (lib == null) {
      final String? err = ref.read(importControllerProvider).error;
      if (err != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final AsyncValue<List<MediaEntry>> videos = ref.watch(videoLibraryProvider);
    final ImportState importState = ref.watch(importControllerProvider);
    final List<MediaEntry> items = videos.asData?.value ?? const <MediaEntry>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: HazeLargeTitle(
                title: '视频',
                subtitle: items.isEmpty ? null : '${items.length} 个视频',
                actions: <Widget>[
                  HazeCircleButton(
                    icon: Icons.add_rounded,
                    onTap: () => _import(context, ref),
                  ),
                ],
              ),
            ),
            if (importState.running)
              SliverToBoxAdapter(child: _ImportBanner(state: importState)),
            if (videos.isLoading && items.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: HazeEmptyState(
                  icon: Icons.video_library_outlined,
                  title: '还没有视频',
                  description: '选择一个文件夹，Haze 会自动识别里面的视频与音频并收进库里。',
                  action: HazePrimaryButton(
                    label: '扫描文件夹',
                    icon: Icons.add_rounded,
                    onTap: () => _import(context, ref),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  HazeSpacing.xs,
                  HazeSpacing.lg,
                  HazeSpacing.xxxl,
                ),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: HazeSpacing.lg,
                    crossAxisSpacing: HazeSpacing.md,
                    childAspectRatio: 0.78,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) {
                      final MediaEntry entry = items[index];
                      return _VideoCard(
                        entry: entry,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            fullscreenDialog: true,
                            builder: (_) => PlayerPage(entry: entry, queue: items),
                          ),
                        ),
                      );
                    },
                    childCount: items.length,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ImportBanner extends StatelessWidget {
  const _ImportBanner({required this.state});

  final ImportState state;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final haze = HazeColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, 0, HazeSpacing.lg, HazeSpacing.md),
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '正在扫描 ${state.libraryName ?? ''}',
                    style: type.subheadline.copyWith(color: haze.label),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '已找到 ${state.mediaFound} 个媒体 · 检查了 ${state.filesSeen} 个文件',
                    style: type.caption,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoCard extends StatelessWidget {
  const _VideoCard({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);

    return PressableScale(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(HazeRadius.sm),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 缩略图尚未生成时，用一条与封面无关的深色渐变占位，
                  // 而不是随机色块——随机会让整屏看起来杂乱。
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          haze.surfaceElevated,
                          haze.surface,
                        ],
                      ),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.movie_creation_outlined,
                        size: 22,
                        color: haze.labelTertiary,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.66),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        formatDuration(entry.duration),
                        style: type.caption2.copyWith(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
                  if (entry.progressRatio > 0.01)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: entry.progressRatio,
                        minHeight: 3,
                        backgroundColor: Colors.black26,
                        valueColor: AlwaysStoppedAnimation<Color>(haze.accent),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: HazeSpacing.sm),
          Text(
            entry.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: type.subheadline.copyWith(color: haze.label, height: 1.25),
          ),
          const SizedBox(height: 2),
          Text(
            entry.isInProgress
                ? '剩余 ${formatRemaining(entry.position, entry.duration)}'
                : _subtitleFor(entry),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.caption,
          ),
        ],
      ),
    );
  }

  static String _subtitleFor(MediaEntry e) {
    final List<String> parts = <String>[];
    if (e.width > 0 && e.height > 0) parts.add('${e.height}p');
    parts.add(e.ext.toUpperCase());
    parts.add(formatBytes(e.sizeBytes));
    return parts.join(' · ');
  }
}
