import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../browse/browse_page.dart';
import '../browse/import_controller.dart';
import '../library_music/music_library_page.dart';
import '../library_video/video_library_page.dart';
import '../playlists/playlists_page.dart';
import '../search/search_page.dart';

/// 资料库当前分段（0 音乐 / 1 视频 / 2 文件夹 / 3 播放列表）。
/// 放 provider 而不是页面 State：首页快捷入口要能指定分段再切 Tab。
final librarySegmentProvider =
    NotifierProvider<LibrarySegmentController, int>(LibrarySegmentController.new);

class LibrarySegmentController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int segment) => state = segment;
}

/// 资料库（2026-12-24 重构）：音乐/视频/文件夹/播放列表合成为
/// 一个一级页面，顶部分段切换。IndexedStack 让四段各自保留
/// 滚动位置、排序与专辑/歌曲切换状态；详情页仍推入分支栈。
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  static const List<String> _segments = <String>['音乐', '视频', '文件夹', '播放列表'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final int segment = ref.watch(librarySegmentProvider);
    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const HazePageHeader(
                eyebrow: 'HAZE LIBRARY',
                title: '资料库',
                subtitle: '音乐、视频、来源与播放列表都在这里',
              ),
              HazeSearchPill(
                onTap: () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, HazeSpacing.md),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: SegmentedButton<int>(
                        style: SegmentedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: <ButtonSegment<int>>[
                          for (int i = 0; i < _segments.length; i++)
                            ButtonSegment<int>(value: i, label: Text(_segments[i])),
                        ],
                        selected: <int>{segment},
                        showSelectedIcon: false,
                        onSelectionChanged: (Set<int> v) =>
                            ref.read(librarySegmentProvider.notifier).select(v.first),
                      ),
                    ),
                    const SizedBox(width: HazeSpacing.sm),
                    // 分段头操作随段变化：视频/文件夹=添加来源，
                    // 播放列表=新建，音乐段无操作（排序在段内）。
                    if (segment == 1 || segment == 2)
                      HazeCircleButton(
                        icon: HazeIcons.plus,
                        size: 40,
                        semanticLabel: '添加来源',
                        onTap: () => pickFolderAndImport(context, ref),
                      )
                    else if (segment == 3)
                      HazeCircleButton(
                        icon: HazeIcons.plus,
                        size: 40,
                        semanticLabel: '新建播放列表',
                        onTap: () => PlaylistsPage.createPlaylist(context, ref),
                      )
                    else
                      const SizedBox(width: HazeLayout.minTouchTarget),
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: segment,
                  children: const <Widget>[
                    MusicLibraryPage(embedded: true),
                    VideoLibraryPage(embedded: true),
                    BrowsePage(embedded: true),
                    PlaylistsPage(embedded: true),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
