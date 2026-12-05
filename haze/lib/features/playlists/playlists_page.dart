import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../data/repo/playlist_repo.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../domain/enums.dart';
import '../browse/import_controller.dart';
import '../player/player_page.dart';

final playlistEntriesProvider =
    StreamProvider.family<List<PlaylistEntry>, String>((Ref ref, String id) {
  return ref.watch(mediaRepositoryProvider).watchPlaylistEntries(id);
});

class PlaylistsPage extends ConsumerWidget {
  const PlaylistsPage({super.key});

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final String? name = await _askName(context);
    if (name == null || name.trim().isEmpty) return;
    await ref.read(playlistRepositoryProvider).create(name.trim());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<Playlist> lists =
        ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: HazeLargeTitle(
                title: '播放列表',
                actions: <Widget>[
                  HazeCircleButton(
                    icon: Icons.add_rounded,
                    onTap: () => _create(context, ref),
                  ),
                ],
              ),
            ),
            if (lists.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: HazeEmptyState(
                  icon: Icons.queue_music_outlined,
                  title: '还没有播放列表',
                  description: '播放列表互相独立，可以把视频和音乐混在一起，按自己的方式排队。',
                ),
              )
            else
              SliverList.separated(
                itemCount: lists.length,
                separatorBuilder: (BuildContext context, int index) =>
                    const HazeDivider(indent: 84),
                itemBuilder: (BuildContext context, int index) {
                  final Playlist playlist = lists[index];
                  return PressableScale(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlaylistDetailPage(playlist: playlist),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HazeSpacing.lg,
                        vertical: HazeSpacing.md,
                      ),
                      child: Row(
                        children: <Widget>[
                          Container(
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(HazeRadius.xs),
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: <Color>[
                                  haze.accent.withValues(alpha: 0.55),
                                  haze.accent.withValues(alpha: 0.18),
                                ],
                              ),
                            ),
                            child: const Icon(Icons.queue_music_rounded, size: 22),
                          ),
                          const SizedBox(width: HazeSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(playlist.name, style: type.body.copyWith(fontSize: 16)),
                                Text(formatRelative(playlist.updatedAt), style: type.caption),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 20,
                            color: haze.labelTertiary,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

Future<String?> _askName(BuildContext context, {String? initial}) {
  final TextEditingController controller = TextEditingController(text: initial ?? '');
  return showDialog<String>(
    context: context,
    builder: (BuildContext context) {
      final haze = HazeColors.of(context);
      return AlertDialog(
        backgroundColor: haze.surfaceElevated,
        title: const Text('新建播放列表'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '名称'),
          onSubmitted: (String v) => Navigator.of(context).pop(v),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('创建'),
          ),
        ],
      );
    },
  );
}

class PlaylistDetailPage extends ConsumerWidget {
  const PlaylistDetailPage({super.key, required this.playlist});

  final Playlist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<PlaylistEntry> entries =
        ref.watch(playlistEntriesProvider(playlist.id)).asData?.value ??
            const <PlaylistEntry>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm),
              child: Row(
                children: <Widget>[
                  HazeCircleButton(
                    icon: Icons.arrow_back_ios_new_rounded,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(playlist.name, style: type.title3, maxLines: 1),
                        Text('${entries.length} 项', style: type.caption),
                      ],
                    ),
                  ),
                  HazeCircleButton(
                    icon: Icons.add_rounded,
                    onTap: () => _addItems(context, ref, playlist.id),
                  ),
                ],
              ),
            ),
            const SizedBox(height: HazeSpacing.sm),
            Expanded(
              child: entries.isEmpty
                  ? const HazeEmptyState(
                      icon: Icons.playlist_add_rounded,
                      title: '列表是空的',
                      description: '点右上角把视频或音乐加进来。',
                    )
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.only(bottom: 120),
                      itemCount: entries.length,
                      onReorderItem: (int oldIndex, int newIndex) {
                        final List<String> ids = <String>[
                          for (final PlaylistEntry e in entries) e.link.id,
                        ];
                        final String moved = ids.removeAt(oldIndex);
                        ids.insert(newIndex, moved);
                        ref.read(playlistRepositoryProvider).reorder(playlist.id, ids);
                      },
                      itemBuilder: (BuildContext context, int index) {
                        final PlaylistEntry e = entries[index];
                        return Dismissible(
                          key: ValueKey<String>(e.link.id),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: HazeSpacing.xl),
                            color: haze.destructive.withValues(alpha: 0.85),
                            child: const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                            ),
                          ),
                          onDismissed: (_) => ref
                              .read(playlistRepositoryProvider)
                              .removeItem(e.link.id, playlist.id),
                          child: _PlaylistRow(
                            entry: e.media,
                            index: index,
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                fullscreenDialog: true,
                                builder: (_) => PlayerPage(
                                  entry: e.media,
                                  queue: <MediaEntry>[
                                    for (final PlaylistEntry x in entries) x.media,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addItems(BuildContext context, WidgetRef ref, String playlistId) async {
    final List<MediaEntry> all = <MediaEntry>[
      ...?ref.read(musicLibraryProvider).asData?.value,
      ...?ref.read(videoLibraryProvider).asData?.value,
    ];
    if (all.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('媒体库还是空的，先扫描一个文件夹')),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: HazeColors.of(context).surface,
      isScrollControlled: true,
      builder: (BuildContext context) {
        final type = HazeType.of(context);
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (BuildContext context, ScrollController controller) {
            return Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.all(HazeSpacing.lg),
                  child: Text('添加到「${playlist.name}」', style: type.headline),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: controller,
                    itemCount: all.length,
                    itemBuilder: (BuildContext context, int index) {
                      final MediaEntry m = all[index];
                      return ListTile(
                        title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          m.kind == MediaKind.audio
                              ? (m.album.isEmpty ? '音乐' : m.album)
                              : '视频',
                          maxLines: 1,
                        ),
                        leading: Icon(
                          m.kind == MediaKind.audio
                              ? Icons.music_note_rounded
                              : Icons.movie_outlined,
                          size: 20,
                        ),
                        onTap: () async {
                          await ref
                              .read(playlistRepositoryProvider)
                              .addItems(playlistId, <String>[m.id]);
                          if (context.mounted) Navigator.of(context).pop();
                        },
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({required this.entry, required this.onTap, required this.index});

  final MediaEntry entry;
  final VoidCallback onTap;
  final int index;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Material(
      color: haze.background,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HazeSpacing.lg,
            vertical: HazeSpacing.md,
          ),
          child: Row(
            children: <Widget>[
              Icon(
                entry.kind == MediaKind.audio
                    ? Icons.music_note_rounded
                    : Icons.movie_outlined,
                size: 18,
                color: haze.labelTertiary,
              ),
              const SizedBox(width: HazeSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.body.copyWith(fontSize: 16, color: haze.label),
                    ),
                    Text(
                      entry.kind == MediaKind.audio
                          ? (entry.artistName.isEmpty ? entry.album : entry.artistName)
                          : entry.ext.toUpperCase(),
                      style: type.caption,
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
              Text(formatDuration(entry.duration), style: type.caption),
              const SizedBox(width: HazeSpacing.sm),
              ReorderableDragStartListener(
                index: index,
                child: Icon(
                  Icons.drag_handle_rounded,
                  size: 20,
                  color: haze.labelTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
