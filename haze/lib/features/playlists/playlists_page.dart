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
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/list_rows.dart';
import '../../domain/enums.dart';
import '../browse/import_controller.dart';
import '../entry/entry_actions.dart';
import '../player/player_page.dart';

final playlistEntriesProvider = StreamProvider.family<List<PlaylistEntry>, String>((
  Ref ref,
  String id,
) {
  return ref.watch(mediaRepositoryProvider).watchPlaylistEntries(id);
});

class PlaylistsPage extends ConsumerWidget {
  const PlaylistsPage({super.key, this.embedded = false});

  /// 嵌在资料库「播放列表」分段里时不带 Scaffold 与大标题；
  /// 新建入口由资料库分段头提供（见 createPlaylist 静态方法）。
  final bool embedded;

  /// 新建播放列表（资料库分段头与本页标题共用同一入口逻辑）。
  static Future<void> createPlaylist(BuildContext context, WidgetRef ref) async {
    final String? name = await _askName(context);
    if (name == null || name.trim().isEmpty) return;
    await ref.read(playlistRepositoryProvider).create(name.trim());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final List<Playlist> lists = ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];

    final Widget scroll = CustomScrollView(
      slivers: <Widget>[
        if (!embedded)
          SliverToBoxAdapter(
            child: HazeLargeTitle(
              title: '播放列表',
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
                  semanticLabel: '新建播放列表',
                  onTap: () => createPlaylist(context, ref),
                ),
              ],
            ),
          ),
        if (lists.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: HazeEmptyState(
              icon: HazeIcons.playlist,
              title: '还没有播放列表',
              description: '播放列表互相独立，可以把视频和音乐混在一起，按自己的方式排队。',
            ),
          )
        else
          SliverList.separated(
            itemCount: lists.length,
            separatorBuilder: (BuildContext context, int index) => const HazeDivider(indent: 80),
            itemBuilder: (BuildContext context, int index) {
              final Playlist playlist = lists[index];
              return HazeMediaRow(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => PlaylistDetailPage(playlist: playlist)),
                ),
                leading: HazeRowCover(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: HazeIcon(
                    HazeIcons.playlist,
                    size: 24,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                ),
                title: playlist.name,
                meta: formatRelative(playlist.updatedAt),
                trailing: HazeIcon(HazeIcons.chevronRight, size: 20, color: haze.labelTertiary),
              );
            },
          ),
      ],
    );
    if (embedded) return scroll;
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(bottom: false, child: HazeContentWidth(child: scroll)),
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
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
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
    final List<PlaylistEntry> entries =
        ref.watch(playlistEntriesProvider(playlist.id)).asData?.value ?? const <PlaylistEntry>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: Column(
            children: <Widget>[
              HazeSubPageHeader(
                title: playlist.name,
                subtitle: '${entries.length} 项',
                actions: <Widget>[
                  HazeCircleButton(
                    icon: HazeIcons.plus,
                    size: 40,
                    semanticLabel: '添加条目',
                    onTap: () => _addItems(context, ref, playlist.id),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '更多',
                    onSelected: (String v) async {
                      if (v == 'rename') {
                        final String? name = await _askName(context, initial: playlist.name);
                        if (name != null && name.trim().isNotEmpty) {
                          await ref
                              .read(playlistRepositoryProvider)
                              .rename(playlist.id, name.trim());
                        }
                      } else if (v == 'delete') {
                        final bool? ok = await showDialog<bool>(
                          context: context,
                          builder: (BuildContext context) => AlertDialog(
                            title: const Text('删除播放列表？'),
                            content: Text('「${playlist.name}」将被删除，里面的媒体文件不受影响。'),
                            actions: <Widget>[
                              TextButton(
                                onPressed: () => Navigator.of(context).pop(false),
                                child: const Text('取消'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.of(context).pop(true),
                                child: const Text('删除'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) {
                          await ref.read(playlistRepositoryProvider).delete(playlist.id);
                          if (context.mounted) Navigator.of(context).maybePop();
                        }
                      }
                    },
                    itemBuilder: (BuildContext context) => const <PopupMenuEntry<String>>[
                      PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
                      PopupMenuItem<String>(value: 'delete', child: Text('删除播放列表')),
                    ],
                    child: const SizedBox(
                      width: HazeLayout.minTouchTarget,
                      height: HazeLayout.minTouchTarget,
                      child: Center(child: HazeIcon(HazeIcons.more, size: 24)),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: entries.isEmpty
                    ? const HazeEmptyState(
                        icon: HazeIcons.playlistAdd,
                        title: '列表是空的',
                        description: '点右上角把视频或音乐加进来。',
                      )
                    : ReorderableListView.builder(
                        padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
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
                              child: const HazeIcon(HazeIcons.trash, size: 24, color: Colors.white),
                            ),
                            onDismissed: (_) => ref
                                .read(playlistRepositoryProvider)
                                .removeItem(e.link.id, playlist.id),
                            child: _PlaylistRow(
                              entry: e.media,
                              index: index,
                              // 播放入口统一走 openPlayer，它会把播放页推到 root
                              // Navigator 上；否则底部迷你条与 Tab 栏会留在屏幕下方。
                              onTap: () => openPlayer(context, e.media, <MediaEntry>[
                                for (final PlaylistEntry x in entries) x.media,
                              ]),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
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
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('媒体库还是空的，先扫描一个文件夹')));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: HazeColors.of(context).surface,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: HazeLayout.sheetMaxWidth),
      builder: (BuildContext context) {
        final type = HazeType.of(context);
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (BuildContext context, ScrollController controller) {
            return Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    HazeSpacing.lg,
                    HazeSpacing.sm,
                    HazeSpacing.lg,
                    HazeSpacing.sm,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '添加到「${playlist.name}」',
                      style: type.title3.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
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
                          m.kind == MediaKind.audio ? (m.album.isEmpty ? '音乐' : m.album) : '视频',
                          maxLines: 1,
                        ),
                        leading: HazeRowCover(
                          child: HazeIcon(
                            m.kind == MediaKind.audio ? HazeIcons.musicNote : HazeIcons.film,
                            size: 24,
                          ),
                        ),
                        onTap: () async {
                          await ref.read(playlistRepositoryProvider).addItems(playlistId, <String>[
                            m.id,
                          ]);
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

class _PlaylistRow extends ConsumerWidget {
  const _PlaylistRow({required this.entry, required this.onTap, required this.index});

  final MediaEntry entry;
  final VoidCallback onTap;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return HazeMediaRow(
      onTap: onTap,
      onLongPress: () => showEntryActions(context, ref, entry),
      leading: HazeRowCover(
        child: HazeIcon(
          entry.kind == MediaKind.audio ? HazeIcons.musicNote : HazeIcons.film,
          size: 24,
          color: haze.labelSecondary,
        ),
      ),
      title: entry.title,
      meta: entry.kind == MediaKind.audio
          ? (entry.artistName.isEmpty ? entry.album : entry.artistName)
          : entry.ext.toUpperCase(),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(formatDuration(entry.duration), style: type.numeric),
          ReorderableDragStartListener(
            index: index,
            child: SizedBox(
              width: HazeLayout.minTouchTarget,
              height: HazeLayout.minTouchTarget,
              child: Center(
                child: HazeIcon(HazeIcons.dragHandle, size: 24, color: haze.labelTertiary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
