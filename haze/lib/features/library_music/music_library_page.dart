import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../design/artwork.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/list_rows.dart';
import '../../domain/media_query.dart';
import '../browse/import_controller.dart';
import '../entry/entry_actions.dart';
import '../player/player_page.dart';

class MusicLibraryPage extends ConsumerStatefulWidget {
  const MusicLibraryPage({super.key, this.embedded = false});

  /// 嵌在资料库分段里时为 true：不带 Scaffold 与大标题，
  /// 只出内容 sliver（页头由资料库统一给）。
  final bool embedded;

  @override
  ConsumerState<MusicLibraryPage> createState() => _MusicLibraryPageState();
}

class _MusicLibraryPageState extends ConsumerState<MusicLibraryPage> {
  bool _showAlbums = true;
  MediaListSort _sort = MediaListSort.title;

  void _play(List<MediaEntry> queue, int index) {
    final MediaEntry entry = queue[index];
    openPlayer(context, entry, queue);
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<AlbumSummary> albums =
        ref.watch(albumsProvider).asData?.value ?? const <AlbumSummary>[];
    final List<MediaEntry> songs = sortMediaEntries(
      ref.watch(musicLibraryProvider).asData?.value ?? const <MediaEntry>[],
      _sort,
    );

    final Widget scroll = CustomScrollView(
      slivers: <Widget>[
        if (!widget.embedded)
          SliverToBoxAdapter(
            child: HazeLargeTitle(
              title: '音乐',
              subtitle: songs.isEmpty ? null : '${albums.length} 张专辑 · ${songs.length} 首',
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
              0,
              HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
              HazeSpacing.lg,
            ),
            child: Row(
              children: <Widget>[
                ChoiceChip(
                  label: const Text('专辑'),
                  selected: _showAlbums,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _showAlbums = true),
                ),
                const SizedBox(width: HazeSpacing.sm),
                ChoiceChip(
                  label: const Text('歌曲'),
                  selected: !_showAlbums,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _showAlbums = false),
                ),
                const Spacer(),
                PopupMenuButton<MediaListSort>(
                  tooltip: '排序',
                  initialValue: _sort,
                  onSelected: (MediaListSort v) => setState(() => _sort = v),
                  itemBuilder: (BuildContext context) => <PopupMenuEntry<MediaListSort>>[
                    for (final MediaListSort v in MediaListSort.values)
                      PopupMenuItem<MediaListSort>(value: v, child: Text(v.label)),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HazeSpacing.sm,
                      vertical: HazeSpacing.md,
                    ),
                    child: Text(
                      '排序 · ${_sort.label}',
                      style: type.subheadline.copyWith(color: haze.accent),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (songs.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: HazeEmptyState(
              icon: HazeIcons.musicLibrary,
              title: '还没有音乐',
              description: '扫描一个包含音频的文件夹，会按专辑与艺术家自动归类。',
            ),
          )
        else if (_showAlbums)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
              0,
              HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
              HazeSpacing.xxxl,
            ),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: HazeLayout.gridColumns(MediaQuery.sizeOf(context).width),
                mainAxisSpacing: HazeSpacing.xl,
                crossAxisSpacing: HazeSpacing.lg,
                childAspectRatio: 0.74,
              ),
              delegate: SliverChildBuilderDelegate((BuildContext context, int index) {
                final AlbumSummary album = albums[index];
                return PressableScale(
                  onTap: () => Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => AlbumDetailPage(album: album))),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      AspectRatio(
                        aspectRatio: 1,
                        child: CoverArt(seed: album.name, size: double.infinity),
                      ),
                      const SizedBox(height: HazeSpacing.sm),
                      Text(
                        album.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.subheadline.copyWith(
                          color: haze.label,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        album.artist.isEmpty ? '未知艺术家' : album.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.caption,
                      ),
                    ],
                  ),
                );
              }, childCount: albums.length),
            ),
          )
        else
          SliverList.separated(
            itemCount: songs.length,
            separatorBuilder: (BuildContext context, int index) => const HazeDivider(indent: 80),
            itemBuilder: (BuildContext context, int index) {
              final MediaEntry song = songs[index];
              return SongRow(entry: song, onTap: () => _play(songs, index));
            },
          ),
      ],
    );
    if (widget.embedded) return scroll;
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(bottom: false, child: HazeContentWidth(child: scroll)),
    );
  }
}

/// 封面占位：统一走 ArtworkPlaceholder（渐变+柔光+音符），
/// 与播放页大封面同一套视觉，种子决定稳定配色。
class CoverArt extends StatelessWidget {
  const CoverArt({super.key, required this.seed, required this.size});

  final String seed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ArtworkPlaceholder(seed: seed, size: size == double.infinity ? null : size);
  }
}

class SongRow extends ConsumerWidget {
  const SongRow({super.key, required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final type = HazeType.of(context);
    return HazeMediaRow(
      onTap: onTap,
      onLongPress: () => showEntryActions(context, ref, entry),
      leading: SizedBox(
        width: 26,
        child: Text(
          entry.trackNo > 0 ? '${entry.trackNo}' : '·',
          style: type.numeric,
          textAlign: TextAlign.center,
        ),
      ),
      title: entry.title,
      meta: entry.artistName.isEmpty ? entry.album : entry.artistName,
      trailing: Text(formatDuration(entry.duration), style: type.numeric),
    );
  }
}

class AlbumDetailPage extends ConsumerWidget {
  const AlbumDetailPage({super.key, required this.album});

  final AlbumSummary album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<MediaEntry> tracks =
        ref.watch(_albumTracksProvider(album)).asData?.value ?? const <MediaEntry>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                  child: Row(
                    children: <Widget>[
                      HazeCircleButton(
                        icon: HazeIcons.chevronLeft,
                        onTap: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(HazeSpacing.lg),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      SizedBox(
                        width: 128,
                        height: 128,
                        child: CoverArt(seed: album.name, size: 128),
                      ),
                      const SizedBox(width: HazeSpacing.lg),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(album.name, style: type.title3, maxLines: 2),
                            const SizedBox(height: 2),
                            Text(
                              album.artist.isEmpty ? '未知艺术家' : album.artist,
                              style: type.subheadline.copyWith(
                                color: haze.accent,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${album.trackCount} 首 · '
                              '${formatDuration(album.totalDuration, forceHours: album.totalDuration.inHours > 0)}',
                              style: type.caption,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverList.separated(
                itemCount: tracks.length,
                separatorBuilder: (BuildContext context, int index) =>
                    const HazeDivider(indent: 80),
                itemBuilder: (BuildContext context, int index) {
                  final MediaEntry track = tracks[index];
                  return SongRow(
                    entry: track,
                    // 必须走 openPlayer（内部用 rootNavigator）。直接在当前 Navigator
                    // 上推，播放页就只占外壳 body，底部迷你条与 Tab 栏会露出来。
                    onTap: () => openPlayer(context, track, tracks),
                  );
                },
              ),
              const SliverToBoxAdapter(child: SizedBox(height: HazeSpacing.xxxl)),
            ],
          ),
        ),
      ),
    );
  }
}

final _albumTracksProvider = StreamProvider.family<List<MediaEntry>, AlbumSummary>((
  Ref ref,
  AlbumSummary album,
) {
  return ref.watch(mediaRepositoryProvider).watchAlbumTracks(album.name, artist: album.artist);
});
