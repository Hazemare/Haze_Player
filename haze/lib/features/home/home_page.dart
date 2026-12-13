import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/db/db_provider.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/playlist_repo.dart';
import '../../design/components.dart';
import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../source/local/metadata_backfill.dart';
import '../browse/browse_page.dart';
import '../browse/import_controller.dart';
import '../library_music/music_library_page.dart';
import '../player/player_page.dart';
import '../playlists/playlists_page.dart';
import '../settings/settings_page.dart';

/// 首页：继续播放 / 我的收藏 / 播放列表 三张卡片，外加资料库入口。
///
/// 左上角是汉堡按钮，点下去图标过渡成左箭头、抽屉从左侧滑出。
/// 抽屉挂在首页自己的 Scaffold 上（而不是外壳那个），这样切到搜索 Tab 时
/// 它天然不存在，不用额外维护开关状态。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> with SingleTickerProviderStateMixin {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  late final AnimationController _menuController = AnimationController(
    vsync: this,
    duration: HazeDuration.base,
  );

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

  @override
  void dispose() {
    _menuController.dispose();
    super.dispose();
  }

  void _toggleDrawer() {
    final ScaffoldState? scaffold = _scaffoldKey.currentState;
    if (scaffold == null) return;
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else {
      scaffold.openDrawer();
    }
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

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final List<MediaEntry> continueList =
        ref.watch(continueWatchingProvider).asData?.value ?? const <MediaEntry>[];
    final List<Playlist> lists =
        ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];

    return Stack(
      children: <Widget>[
        Scaffold(
          key: _scaffoldKey,
          backgroundColor: haze.background,
          drawer: const _HazeDrawer(),
      onDrawerChanged: (bool open) {
        if (open) {
          _menuController.forward();
        } else {
          _menuController.reverse();
        }
      },
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, HazeSpacing.sm, HazeSpacing.lg, 0),
                // 固定 40 高，和下面那个浮层汉堡按钮的 40×40 共用同一条水平中轴，
                // 否则标题会跟着字号高度飘，图标看着就"偏了半个字"。
                child: SizedBox(
                  height: 40,
                  child: Row(
                    children: <Widget>[
                      // 汉堡按钮被提到 Stack 顶层（见 build 末尾），
                      // 这里只留等宽占位，保证标题位置不跳。
                      const SizedBox(width: 40),
                      const SizedBox(width: HazeSpacing.sm),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Haze', style: type.title2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 继续播放
            _Section(
              title: '继续播放',
              trailing: continueList.isEmpty
                  ? null
                  : Text('${continueList.length}', style: type.caption),
              child: continueList.isEmpty
                  ? const _Hint(text: '还没有看过一半的内容')
                  : SizedBox(
                      height: 132,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                        itemCount: continueList.length,
                        separatorBuilder: (BuildContext c, int i) =>
                            const SizedBox(width: HazeSpacing.md),
                        itemBuilder: (BuildContext context, int index) {
                          final MediaEntry e = continueList[index];
                          return _ContinueCard(
                            entry: e,
                            onTap: () => _play(e, continueList),
                          );
                        },
                      ),
                    ),
            ),

            // 我的收藏
            _Section(
              title: '我的收藏',
              child: const _Hint(text: '长按任意条目可加入收藏（待接入）'),
            ),

            // 播放列表
            _Section(
              title: '播放列表',
              padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
              child: Column(
                children: <Widget>[
                  for (final Playlist p in lists.take(4))
                    Padding(
                      padding: const EdgeInsets.only(bottom: HazeSpacing.sm),
                      child: PressableScale(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PlaylistDetailPage(playlist: p),
                          ),
                        ),
                        child: GlassSurface(
                          radius: HazeRadius.md,
                          blur: 18,
                          padding: const EdgeInsets.symmetric(
                            horizontal: HazeSpacing.md,
                            vertical: HazeSpacing.md,
                          ),
                          child: Row(
                            children: <Widget>[
                              HazeIcon(HazeIcons.playlist, size: 20, color: haze.accent),
                              const SizedBox(width: HazeSpacing.md),
                              Expanded(
                                child: Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: type.body.copyWith(fontSize: 15),
                                ),
                              ),
                              HazeIcon(HazeIcons.chevronRight,
                                  size: 18, color: haze.labelTertiary),
                            ],
                          ),
                        ),
                      ),
                    ),
                  PressableScale(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const PlaylistsPage()),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: HazeSpacing.sm),
                      child: Row(
                        children: <Widget>[
                          HazeIcon(HazeIcons.plus, size: 18, color: haze.accent),
                          const SizedBox(width: HazeSpacing.sm),
                          Text(
                            '管理全部播放列表',
                            style: type.subheadline.copyWith(color: haze.accent),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // 资料库入口：专辑/歌曲与播放列表的完整视图
            _Section(
              title: '资料库',
              padding: const EdgeInsets.fromLTRB(HazeSpacing.lg, 0, HazeSpacing.lg, 0),
              child: Column(
                children: <Widget>[
                  HazeSecondaryButton(
                    label: '音乐库',
                    icon: HazeIcons.musicLibrary,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const MusicLibraryPage()),
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.md),
                  HazeSecondaryButton(
                    label: '浏览文件夹',
                    icon: HazeIcons.folderOpen,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const BrowsePage()),
                    ),
                  ),
                ],
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
          ],
        ),
      ),
        ),
        // 汉堡按钮画在 Stack 最上层：抽屉弹出时它仍在面板之上，不会被盖住。
        //
        // 位置要让**图标的左边缘**落在 16 的内容边距上，而不是让 40 的点击区
        // 落在那里——否则图标会整体右移 8，跟下面的小标题错开一截，看着别扭。
        // 40×40 的点击区配 24 的图标，最小的边距是 8。
        Positioned(
          left: HazeSpacing.lg - (40 - 24) / 2,
          top: MediaQuery.viewPaddingOf(context).top + HazeSpacing.sm,
          child: PressableScale(
            onTap: _toggleDrawer,
            scale: 0.9,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: HazeMenuMorph(
                  progress: _menuController,
                  size: 24,
                  color: haze.label,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.child,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
  });

  final String title;
  final Widget child;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HazeSpacing.lg,
              HazeSpacing.xl,
              HazeSpacing.lg,
              HazeSpacing.md,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    style: type.title3.copyWith(fontSize: 19, color: haze.label),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          Padding(padding: padding, child: child),
        ],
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
      padding: const EdgeInsets.symmetric(
        horizontal: HazeSpacing.lg,
        vertical: HazeSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: haze.isDark ? haze.surface.withValues(alpha: 0.55) : haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.md),
      ),
      child: Text(text, style: type.footnote.copyWith(color: haze.labelTertiary)),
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
        width: 208,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(HazeRadius.sm),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[haze.surfaceTertiary, haze.surface],
                        ),
                      ),
                      child: HazeIcon(
                        entry.kind.name == 'audio'
                            ? HazeIcons.musicNote
                            : HazeIcons.film,
                        size: 22,
                        color: haze.labelTertiary,
                      ),
                    ),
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.subheadline.copyWith(color: haze.label, fontWeight: FontWeight.w600),
            ),
            Text(
              // 用 remaining + formatDuration，不要用 formatRemaining——
              // 后者自带负号（播放器里表示"-12:34"倒计时），配上"剩余"会变成"剩余 -0:00"。
              //
              // 总时长未知时（没读到标签的裸 MP3）不能显示"剩余 0:00"，
              // 那看起来像"已经播完了"，可它明明还在列表里等人点开。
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

/// 左侧滑出的抽屉。
class _HazeDrawer extends StatelessWidget {
  const _HazeDrawer();

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context);

    // 抽屉的开合进度由 Scaffold.onDrawerChanged 驱动汉堡图标的形变。
    return Drawer(
      backgroundColor: haze.isDark ? const Color(0xFF141416) : haze.surface,
      width: MediaQuery.sizeOf(context).width * 0.84,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HazeSpacing.xl,
                64,
                HazeSpacing.xl,
                HazeSpacing.xl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('Haze', style: type.largeTitle.copyWith(fontSize: 28)),
                  Text('全格式音视频播放器', style: type.caption),
                ],
              ),
            ),
            _DrawerItem(
              icon: HazeIcons.settings,
              label: '设置',
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                );
              },
            ),
            _DrawerItem(
              icon: HazeIcons.info,
              label: '关于',
              onTap: () {
                Navigator.of(context).pop();
                showAboutDialog(
                  context: context,
                  applicationName: 'Haze',
                  applicationVersion: '0.1.0',
                  applicationLegalese: '播放内核 libmpv / FFmpeg',
                );
              },
            ),
            const Spacer(),
            Padding(
              padding: EdgeInsets.fromLTRB(
                HazeSpacing.xl,
                0,
                HazeSpacing.xl,
                HazeSpacing.xl + padding.bottom,
              ),
              child: Text('build 2026-12-05', style: type.caption2),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({required this.icon, required this.label, required this.onTap});

  final HazeIconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.xl,
          vertical: HazeSpacing.lg,
        ),
        child: Row(
          children: <Widget>[
            HazeIcon(icon, size: 20, color: haze.labelSecondary),
            const SizedBox(width: HazeSpacing.md),
            Text(label, style: type.callout),
          ],
        ),
      ),
    );
  }
}
