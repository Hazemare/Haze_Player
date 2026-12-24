import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/db/db_provider.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/favorites_repo.dart';
import '../../data/repo/playlist_repo.dart';
import '../../design/artwork.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../source/local/metadata_backfill.dart';
import '../browse/import_controller.dart';
import '../library/library_page.dart';
import '../player/player_page.dart';
import '../playlists/playlists_page.dart';
import '../search/search_page.dart';

/// 首页（2026-12-24 全面重构，旧抽屉布局作废）：
/// 页头 + 搜索胶囊 → 继续播放主卡 → 快捷入口四宫格 →
/// 我的收藏（纵向行）→ 播放列表（横滑卡）。
/// 首页只做「接着放 + 快速到达」，内容管理全在资料库。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  @override
  void initState() {
    super.initState();
    // 启动后补读历史条目的音频标签：老数据入库时还没有标签读取，
    // 用户不必为此重扫整个文件夹。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final container = ProviderScope.containerOf(context, listen: false);
      unawaited(
        MetadataBackfill(container.read(databaseProvider)).run().catchError((Object e) {
          debugPrint('[backfill] 异常：$e');
          return 0;
        }),
      );
    });
  }

  void _play(MediaEntry entry, List<MediaEntry> queue) {
    // 队列给**整个资料库**，而不是「继续播放」里的那几条。
    // 卡片本身只是入口：从这里进来之后要能一直往下放，否则循环模式形同虚设，
    // 队列只剩一两条时"下一首"永远是灰的。
    final List<MediaEntry> full = entry.kind.name == 'audio'
        ? (ref.read(musicLibraryProvider).asData?.value ?? const <MediaEntry>[])
        : (ref.read(videoLibraryProvider).asData?.value ?? const <MediaEntry>[]);
    openPlayer(context, entry, full.isEmpty ? queue : full);
  }

  static String _greeting() {
    final int hour = DateTime.now().hour;
    if (hour < 6) return '夜深了';
    if (hour < 12) return '早上好';
    if (hour < 14) return '中午好';
    if (hour < 18) return '下午好';
    return '晚上好';
  }

  /// 快捷入口：切到资料库 Tab 并指定分段。
  void _goLibrary(int segment) {
    ref.read(librarySegmentProvider.notifier).select(segment);
    StatefulNavigationShell.of(context).goBranch(1);
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    final List<MediaEntry> continueList =
        ref.watch(continueWatchingProvider).asData?.value ?? const <MediaEntry>[];
    final List<Playlist> lists = ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];
    final List<MediaEntry> favorites =
        ref.watch(favoritesProvider).asData?.value ?? const <MediaEntry>[];
    final int songCount = ref.watch(musicLibraryProvider).asData?.value.length ?? 0;
    final int videoCount = ref.watch(videoLibraryProvider).asData?.value.length ?? 0;

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: HazePageHeader(
                  eyebrow: 'HAZE PLAYER',
                  title: _greeting(),
                  subtitle: '接着上次的进度，或从资料库开始',
                ),
              ),
              SliverToBoxAdapter(
                child: HazeSearchPill(
                  onTap: () =>
                      Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
                ),
              ),

              // 继续播放：第一条升为主卡，其余横滑。
              if (continueList.isNotEmpty) ...<Widget>[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(margin, HazeSpacing.sm, margin, 0),
                    child: _ContinueHero(
                      entry: continueList.first,
                      onTap: () => _play(continueList.first, continueList),
                    ),
                  ),
                ),
                if (continueList.length > 1)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 168,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.fromLTRB(margin, HazeSpacing.lg, margin, 0),
                        itemCount: continueList.length - 1,
                        separatorBuilder: (BuildContext c, int i) =>
                            const SizedBox(width: HazeSpacing.lg),
                        itemBuilder: (BuildContext context, int index) {
                          final MediaEntry e = continueList[index + 1];
                          return _ContinueCard(entry: e, onTap: () => _play(e, continueList));
                        },
                      ),
                    ),
                  ),
              ],

              // 快捷入口四宫格 → 资料库对应分段。
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(margin, HazeSpacing.xl, margin, 0),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: _QuickTile(
                          icon: HazeIcons.musicLibrary,
                          label: '音乐',
                          detail: songCount == 0 ? '暂无歌曲' : '$songCount 首',
                          onTap: () => _goLibrary(0),
                        ),
                      ),
                      const SizedBox(width: HazeSpacing.md),
                      Expanded(
                        child: _QuickTile(
                          icon: HazeIcons.videoLibrary,
                          label: '视频',
                          detail: videoCount == 0 ? '暂无视频' : '$videoCount 个',
                          onTap: () => _goLibrary(1),
                        ),
                      ),
                      const SizedBox(width: HazeSpacing.md),
                      Expanded(
                        child: _QuickTile(
                          icon: HazeIcons.folderOpen,
                          label: '文件夹',
                          detail: '来源管理',
                          onTap: () => _goLibrary(2),
                        ),
                      ),
                      const SizedBox(width: HazeSpacing.md),
                      Expanded(
                        child: _QuickTile(
                          icon: HazeIcons.playlist,
                          label: '播放列表',
                          detail: lists.isEmpty ? '新建一个' : '${lists.length} 个',
                          onTap: () => _goLibrary(3),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 我的收藏：纵向行，最多 5 条，更多去资料库/搜索。
              SliverToBoxAdapter(
                child: HazeSectionHeader(
                  text: '我的收藏',
                  trailing: favorites.isEmpty
                      ? null
                      : Text('${favorites.length}', style: HazeType.of(context).caption),
                ),
              ),
              if (favorites.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    child: const _Hint(text: '播放时在「更多」里点「收藏」，会出现在这里'),
                  ),
                )
              else
                SliverList.builder(
                  itemCount: favorites.take(5).length,
                  itemBuilder: (BuildContext context, int index) {
                    final MediaEntry e = favorites[index];
                    return _FavoriteRow(entry: e, onTap: () => _play(e, favorites));
                  },
                ),

              // 播放列表：横滑卡 + 管理入口。
              SliverToBoxAdapter(
                child: HazeSectionHeader(
                  text: '播放列表',
                  trailing: TextButton(onPressed: () => _goLibrary(3), child: const Text('全部')),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 120,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    itemCount: lists.length + 1,
                    separatorBuilder: (BuildContext c, int i) =>
                        const SizedBox(width: HazeSpacing.md),
                    itemBuilder: (BuildContext context, int index) {
                      if (index == lists.length) {
                        return _PlaylistCard(
                          name: '新建播放列表',
                          detail: '点按创建',
                          icon: HazeIcons.plus,
                          accent: true,
                          onTap: () => PlaylistsPage.createPlaylist(context, ref),
                        );
                      }
                      final Playlist playlist = lists[index];
                      return _PlaylistCard(
                        name: playlist.name,
                        detail: formatRelative(playlist.updatedAt),
                        icon: HazeIcons.playlist,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PlaylistDetailPage(playlist: playlist),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: HazeSpacing.xxxl)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 继续播放主卡：大封面位 + 标题 + 进度 + 继续按钮。
class _ContinueHero extends StatelessWidget {
  const _ContinueHero({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    final scheme = Theme.of(context).colorScheme;
    return PressableScale(
      onTap: onTap,
      scale: 0.98,
      child: Container(
        padding: const EdgeInsets.all(HazeSpacing.lg),
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(HazeRadius.card),
        ),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(HazeRadius.cover),
              child: SizedBox(width: 88, height: 88, child: ArtworkPlaceholder(seed: entry.title)),
            ),
            const SizedBox(width: HazeSpacing.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '继续播放',
                    style: type.caption2.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.xs),
                  Text(
                    entry.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: type.headline.copyWith(color: scheme.onPrimaryContainer),
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  LinearProgressIndicator(
                    value: entry.progressRatio,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(HazeRadius.pill),
                    backgroundColor: scheme.onPrimaryContainer.withValues(alpha: 0.18),
                    valueColor: AlwaysStoppedAnimation<Color>(scheme.primary),
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  Text(
                    entry.duration > Duration.zero
                        ? '剩余 ${formatDuration(entry.remaining)}'
                        : '已播放 ${formatDuration(entry.position)}',
                    style: type.caption.copyWith(color: scheme.onPrimaryContainer),
                  ),
                ],
              ),
            ),
            const SizedBox(width: HazeSpacing.md),
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
              child: HazeIcon(HazeIcons.play, size: 28, color: scheme.onPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return PressableScale(
      onTap: onTap,
      child: SizedBox(
        width: 200,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(HazeRadius.lg),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ArtworkPlaceholder(seed: entry.title),
                    Positioned(
                      left: HazeSpacing.md,
                      right: HazeSpacing.md,
                      bottom: HazeSpacing.md,
                      child: LinearProgressIndicator(
                        value: entry.progressRatio,
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(HazeRadius.pill),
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.callout.copyWith(color: haze.label, fontWeight: FontWeight.w600),
            ),
            Text(
              entry.duration > Duration.zero
                  ? '剩余 ${formatDuration(entry.remaining)}'
                  : '已播放 ${formatDuration(entry.position)}',
              style: type.caption,
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    required this.icon,
    required this.label,
    required this.detail,
    required this.onTap,
  });

  final HazeIconData icon;
  final String label;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final scheme = Theme.of(context).colorScheme;
    return PressableScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.md, vertical: HazeSpacing.lg),
        decoration: BoxDecoration(
          color: haze.surface,
          borderRadius: BorderRadius.circular(HazeRadius.card),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(HazeRadius.cover),
              ),
              child: HazeIcon(icon, size: 22, color: scheme.onSecondaryContainer),
            ),
            const SizedBox(height: HazeSpacing.md),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.subheadline.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: type.caption),
          ],
        ),
      ),
    );
  }
}

class _FavoriteRow extends StatelessWidget {
  const _FavoriteRow({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: margin),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(HazeRadius.lg),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HazeSpacing.sm,
                vertical: HazeSpacing.sm,
              ),
              child: Row(
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(HazeRadius.cover),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: ArtworkPlaceholder(seed: entry.title),
                    ),
                  ),
                  const SizedBox(width: HazeSpacing.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.body.copyWith(fontWeight: FontWeight.w500),
                        ),
                        Text(
                          entry.artistName.isEmpty
                              ? (entry.kind.name == 'audio' ? '音频' : '视频')
                              : entry.artistName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.subheadline.copyWith(color: haze.labelSecondary),
                        ),
                      ],
                    ),
                  ),
                  HazeIcon(HazeIcons.favorite, size: 20, color: haze.accent),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistCard extends StatelessWidget {
  const _PlaylistCard({
    required this.name,
    required this.detail,
    required this.icon,
    required this.onTap,
    this.accent = false,
  });

  final String name;
  final String detail;
  final HazeIconData icon;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final scheme = Theme.of(context).colorScheme;
    return PressableScale(
      onTap: onTap,
      child: Container(
        width: 160,
        padding: const EdgeInsets.all(HazeSpacing.lg),
        decoration: BoxDecoration(
          color: accent ? scheme.secondaryContainer : haze.surface,
          borderRadius: BorderRadius.circular(HazeRadius.card),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            HazeIcon(icon, size: 26, color: accent ? scheme.onSecondaryContainer : haze.accent),
            const Spacer(),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.subheadline.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: type.caption),
          ],
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: HazeSpacing.lg),
      decoration: BoxDecoration(
        color: haze.isDark ? haze.surface.withValues(alpha: 0.55) : haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.card),
      ),
      child: Text(text, style: type.subheadline.copyWith(color: haze.labelSecondary)),
    );
  }
}
