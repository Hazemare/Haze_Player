import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../design/components.dart';
import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(HazeSpacing.sm, 0, HazeSpacing.sm, HazeSpacing.xs),
      child: PressableScale(
        onTap: () => openPlayer(context, state.current!, state.queue),
        child: GlassSurface(
          radius: HazeRadius.md,
          blur: 26,
          opacity: 0.12,
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm, vertical: 6),
          child: Row(
            children: <Widget>[
              _Cover(accent: haze.accent, isVideo: state.current!.kind.name == 'video'),
              const SizedBox(width: HazeSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.subheadline.copyWith(
                        color: haze.label,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      state.duration.inMilliseconds > 0
                          ? '${formatDuration(state.position)} · ${formatDuration(state.duration)}'
                          : entry.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.caption2.copyWith(fontSize: 11),
                    ),
                  ],
                ),
              ),
              IconButton(
                iconSize: 26,
                color: haze.label,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                onPressed: () =>
                    ref.read(playbackControllerProvider.notifier).togglePlay(),
                icon: HazeIcon(
                  state.playing ? HazeIcons.pause : HazeIcons.play,
                  size: 26,
                  color: haze.label,
                ),
              ),
              IconButton(
                iconSize: 24,
                color: state.canNext ? haze.label : haze.labelTertiary,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                onPressed: state.canNext
                    ? () => ref.read(playbackControllerProvider.notifier).next()
                    : null,
                icon: HazeIcon(
                  HazeIcons.skipNext,
                  size: 24,
                  color: state.canNext ? haze.label : haze.labelTertiary,
                ),
              ),
            ],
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

class _Cover extends StatelessWidget {
  const _Cover({required this.accent, required this.isVideo});

  final Color accent;
  final bool isVideo;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(HazeRadius.xs),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            accent.withValues(alpha: 0.85),
            accent.withValues(alpha: 0.35),
          ],
        ),
      ),
      child: HazeIcon(
        isVideo ? HazeIcons.play : HazeIcons.musicNote,
        size: 18,
        color: Colors.white,
      ),
    );
  }
}
