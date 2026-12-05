import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../browse/import_controller.dart';
import '../player/player_page.dart';

class MusicLibraryPage extends ConsumerStatefulWidget {
  const MusicLibraryPage({super.key});

  @override
  ConsumerState<MusicLibraryPage> createState() => _MusicLibraryPageState();
}

class _MusicLibraryPageState extends ConsumerState<MusicLibraryPage> {
  bool _showAlbums = true;

  void _play(List<MediaEntry> queue, int index) {
    final MediaEntry entry = queue[index];
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => PlayerPage(entry: entry, queue: queue),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<AlbumSummary> albums =
        ref.watch(albumsProvider).asData?.value ?? const <AlbumSummary>[];
    final List<MediaEntry> songs =
        ref.watch(musicLibraryProvider).asData?.value ?? const <MediaEntry>[];

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: HazeLargeTitle(
                title: '音乐',
                subtitle: songs.isEmpty ? null : '${albums.length} 张专辑 · ${songs.length} 首',
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  0,
                  HazeSpacing.lg,
                  HazeSpacing.md,
                ),
                child: Row(
                  children: <Widget>[
                    _Segment(
                      label: '专辑',
                      selected: _showAlbums,
                      onTap: () => setState(() => _showAlbums = true),
                    ),
                    const SizedBox(width: HazeSpacing.sm),
                    _Segment(
                      label: '歌曲',
                      selected: !_showAlbums,
                      onTap: () => setState(() => _showAlbums = false),
                    ),
                  ],
                ),
              ),
            ),
            if (songs.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: HazeEmptyState(
                  icon: Icons.library_music_outlined,
                  title: '还没有音乐',
                  description: '扫描一个包含音频的文件夹，会按专辑与艺术家自动归类。',
                ),
              )
            else if (_showAlbums)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  0,
                  HazeSpacing.lg,
                  HazeSpacing.xxxl,
                ),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: HazeSpacing.lg,
                    crossAxisSpacing: HazeSpacing.md,
                    childAspectRatio: 0.72,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) {
                      final AlbumSummary album = albums[index];
                      return PressableScale(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => AlbumDetailPage(album: album),
                          ),
                        ),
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
                    },
                    childCount: albums.length,
                  ),
                ),
              )
            else
              SliverList.separated(
                itemCount: songs.length,
                separatorBuilder: (BuildContext context, int index) =>
                    const HazeDivider(indent: HazeSpacing.lg),
                itemBuilder: (BuildContext context, int index) {
                  final MediaEntry song = songs[index];
                  return SongRow(entry: song, onTap: () => _play(songs, index));
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: HazeDuration.fast,
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? haze.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(HazeRadius.pill),
        ),
        child: Text(
          label,
          style: type.subheadline.copyWith(
            color: selected ? haze.label : haze.labelTertiary,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

/// 封面占位：用专辑名散列出一组稳定的双色渐变。
///
/// 真正的封面提取（内嵌图片 / 同目录 cover.jpg）留到 P4；现在至少让每张专辑
/// 有自己稳定且不刺眼的配色，而不是清一色灰块。
class CoverArt extends StatelessWidget {
  const CoverArt({super.key, required this.seed, required this.size});

  final String seed;
  final double size;

  static const List<List<Color>> _palettes = <List<Color>>[
    <Color>[Color(0xFF3A3A5C), Color(0xFF1E1E32)],
    <Color>[Color(0xFF4A2E3D), Color(0xFF241520)],
    <Color>[Color(0xFF2E4A3F), Color(0xFF16241F)],
    <Color>[Color(0xFF4A4230), Color(0xFF241F16)],
    <Color>[Color(0xFF2F3E52), Color(0xFF161E28)],
    <Color>[Color(0xFF45304B), Color(0xFF211726)],
  ];

  @override
  Widget build(BuildContext context) {
    final List<Color> colors = _palettes[seed.hashCode.abs() % _palettes.length];
    return ClipRRect(
      borderRadius: BorderRadius.circular(HazeRadius.sm),
      child: Container(
        width: size == double.infinity ? null : size,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
          ),
        ),
        child: Center(
          child: Icon(
            Icons.music_note_rounded,
            size: 28,
            color: Colors.white.withValues(alpha: 0.28),
          ),
        ),
      ),
    );
  }
}

class SongRow extends StatelessWidget {
  const SongRow({super.key, required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.lg,
          vertical: HazeSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 26,
              child: Text(
                entry.trackNo > 0 ? '${entry.trackNo}' : '·',
                style: type.numeric,
                textAlign: TextAlign.center,
              ),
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
                    entry.artistName.isEmpty ? entry.album : entry.artistName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.caption,
                  ),
                ],
              ),
            ),
            Text(formatDuration(entry.duration), style: type.caption),
          ],
        ),
      ),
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
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                child: Row(
                  children: <Widget>[
                    HazeCircleButton(
                      icon: Icons.arrow_back_ios_new_rounded,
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
                      width: 116,
                      height: 116,
                      child: CoverArt(seed: album.name, size: 116),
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
                  const HazeDivider(indent: HazeSpacing.lg),
              itemBuilder: (BuildContext context, int index) {
                final MediaEntry track = tracks[index];
                return SongRow(
                  entry: track,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      fullscreenDialog: true,
                      builder: (_) => PlayerPage(entry: track, queue: tracks),
                    ),
                  ),
                );
              },
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 48)),
          ],
        ),
      ),
    );
  }
}

final _albumTracksProvider =
    StreamProvider.family<List<MediaEntry>, AlbumSummary>((Ref ref, AlbumSummary album) {
  return ref.watch(mediaRepositoryProvider).watchAlbumTracks(album.name, artist: album.artist);
});
