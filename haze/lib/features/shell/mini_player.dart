import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../design/artwork.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../player/playback_controller.dart';
import '../player/player_page.dart';

/// 常驻底部的迷你播放条。没有正在播放的内容时整条不占位。
class MiniPlayerBar extends ConsumerWidget {
  const MiniPlayerBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);

    if (!state.hasMedia) return const SizedBox.shrink();

    final MediaEntryRef entry = MediaEntryRef.of(state);

    final scheme = Theme.of(context).colorScheme;
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    final double progress = state.duration.inMilliseconds > 0
        ? (state.position.inMilliseconds / state.duration.inMilliseconds).clamp(0.0, 1.0)
        : 0;
    // 与页面内容同边距、同最大宽列；整条 72 高，封面 48，按钮 48 触控目标，
    // 底部一条进度线与导航栏分开层级。
    return HazeContentWidth(
      child: Padding(
        padding: EdgeInsets.fromLTRB(margin, 0, margin, HazeSpacing.sm),
        child: PressableScale(
          onTap: () => openPlayer(context, state.current!, state.queue),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(HazeRadius.card),
              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5), width: 0.5),
              // 全应用唯一带阴影的表面：把它从页面内容里托出来，
              // 其余层次靠色阶（DESIGN.md Elevation）。
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: haze.isDark ? 0.35 : 0.10),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(HazeRadius.card),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      HazeSpacing.md,
                      HazeSpacing.md,
                      HazeSpacing.xs,
                      HazeSpacing.md,
                    ),
                    child: Row(
                      children: <Widget>[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(HazeRadius.cover),
                          child: SizedBox(
                            width: HazeLayout.coverSize,
                            height: HazeLayout.coverSize,
                            child: ArtworkPlaceholder(
                              seed: entry.title,
                              isVideo: state.current!.kind.name == 'video',
                            ),
                          ),
                        ),
                        const SizedBox(width: HazeSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                entry.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.callout.copyWith(
                                  color: scheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: HazeSpacing.xxs),
                              Text(
                                state.duration.inMilliseconds > 0
                                    ? '${formatDuration(state.position)} · ${formatDuration(state.duration)}'
                                    : entry.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.footnote.copyWith(
                                  color: scheme.onPrimaryContainer.withValues(alpha: 0.75),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton.filledTonal(
                          tooltip: state.playing ? '暂停' : '播放',
                          onPressed: () =>
                              ref.read(playbackControllerProvider.notifier).togglePlay(),
                          style: IconButton.styleFrom(
                            backgroundColor: scheme.primary,
                            foregroundColor: scheme.onPrimary,
                          ),
                          icon: HazeIcon(
                            state.playing ? HazeIcons.pause : HazeIcons.play,
                            size: 26,
                            color: scheme.onPrimary,
                          ),
                        ),
                        IconButton(
                          tooltip: '停止播放',
                          onPressed: () =>
                              ref.read(playbackControllerProvider.notifier).stopAndClear(),
                          icon: HazeIcon(
                            HazeIcons.close,
                            size: 20,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                        IconButton(
                          tooltip: '下一首',
                          onPressed: state.canWrapNavigate
                              ? () => ref.read(playbackControllerProvider.notifier).next()
                              : null,
                          icon: HazeIcon(
                            HazeIcons.skipNext,
                            size: 24,
                            color: state.canWrapNavigate
                                ? scheme.onPrimaryContainer
                                : scheme.onPrimaryContainer.withValues(alpha: 0.35),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      HazeSpacing.md,
                      0,
                      HazeSpacing.md,
                      HazeSpacing.sm,
                    ),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(HazeRadius.pill),
                      backgroundColor: scheme.onPrimaryContainer.withValues(alpha: 0.18),
                      valueColor: AlwaysStoppedAnimation<Color>(scheme.primary),
                    ),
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

/// 迷你条只需要当前条目的两个字段，单独抽出来避免把整个 MediaEntry 传下去。
class MediaEntryRef {
  const MediaEntryRef({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  static MediaEntryRef of(PlaybackState state) {
    final current = state.current;
    if (current == null) return const MediaEntryRef(title: '', subtitle: '');
    final List<String> parts = <String>[];
    if (current.album.isNotEmpty) parts.add(current.album);
    if (current.artistName.isNotEmpty) parts.add(current.artistName);
    if (parts.isEmpty) parts.add(current.ext.toUpperCase());
    return MediaEntryRef(title: current.title, subtitle: parts.join(' · '));
  }
}
