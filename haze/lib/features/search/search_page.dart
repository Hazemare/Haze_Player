import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/list_rows.dart';
import '../../domain/enums.dart';
import '../../domain/media_query.dart';
import '../browse/import_controller.dart';
import '../entry/entry_actions.dart';
import '../player/player_page.dart';

/// 搜索页（2026-12-24 重构后由顶部胶囊推入，不再占 Tab）：
/// 进入即聚焦弹键盘；空查询展示最近播放；取消=返回上一页。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

enum _KindFilter { all, audio, video }

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  _KindFilter _kind = _KindFilter.all;
  String _query = '';

  @override
  void initState() {
    super.initState();
    // 进入搜索 Tab 就是要搜索，直接把焦点和键盘带出来，少一次点击。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);

    final List<MediaEntry> audio =
        ref.watch(musicLibraryProvider).asData?.value ?? const <MediaEntry>[];
    final List<MediaEntry> video =
        ref.watch(videoLibraryProvider).asData?.value ?? const <MediaEntry>[];

    final List<MediaEntry> pool = switch (_kind) {
      _KindFilter.audio => audio,
      _KindFilter.video => video,
      _KindFilter.all => <MediaEntry>[...audio, ...video],
    };
    final List<MediaEntry> recent =
        ref.watch(continueWatchingProvider).asData?.value ?? const <MediaEntry>[];
    final String q = _query.trim().toLowerCase();
    // 标题/艺人/专辑/扩展名/库名都可搜，多关键词需全部命中。
    final List<MediaEntry> results = q.isEmpty ? const <MediaEntry>[] : searchMediaEntries(pool, q);

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  HazeSpacing.md,
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Container(
                        height: 56,
                        padding: const EdgeInsets.only(left: HazeSpacing.lg, right: HazeSpacing.xs),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(HazeRadius.pill),
                        ),
                        child: Row(
                          children: <Widget>[
                            HazeIcon(HazeIcons.search, size: 22, color: haze.labelSecondary),
                            const SizedBox(width: HazeSpacing.sm),
                            Expanded(
                              child: TextField(
                                controller: _controller,
                                focusNode: _focus,
                                cursorColor: haze.accent,
                                style: type.callout,
                                textInputAction: TextInputAction.search,
                                onChanged: (String v) => setState(() => _query = v),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  hintText: '搜索音视频',
                                  hintStyle: type.callout.copyWith(color: haze.labelTertiary),
                                ),
                              ),
                            ),
                            if (_query.isNotEmpty)
                              IconButton(
                                tooltip: '清除',
                                onPressed: () {
                                  _controller.clear();
                                  setState(() => _query = '');
                                },
                                icon: HazeIcon(
                                  HazeIcons.close,
                                  size: 20,
                                  color: haze.labelSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: HazeSpacing.xs),
                    TextButton(
                      onPressed: () {
                        _focus.unfocus();
                        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
                        Navigator.of(context).maybePop();
                      },
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ),

              // 筛选胶囊
              SizedBox(
                height: 56,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: HazeSpacing.lg, right: HazeSpacing.xs),
                  children: <Widget>[
                    _FilterChip(
                      label: '全部',
                      selected: _kind == _KindFilter.all,
                      onTap: () => setState(() => _kind = _KindFilter.all),
                    ),
                    const SizedBox(width: HazeSpacing.sm),
                    _FilterChip(
                      label: '音频',
                      selected: _kind == _KindFilter.audio,
                      onTap: () => setState(() => _kind = _KindFilter.audio),
                    ),
                    const SizedBox(width: HazeSpacing.sm),
                    _FilterChip(
                      label: '视频',
                      selected: _kind == _KindFilter.video,
                      onTap: () => setState(() => _kind = _KindFilter.video),
                    ),
                  ],
                ),
              ),

              if (q.isNotEmpty && results.isNotEmpty)
                HazeSectionHeader(
                  text: '结果',
                  trailing: Text(
                    '${results.length} 项',
                    style: type.subheadline.copyWith(color: haze.labelSecondary),
                  ),
                  padding: const EdgeInsets.fromLTRB(
                    HazeSpacing.lg,
                    HazeSpacing.sm,
                    HazeSpacing.lg,
                    HazeSpacing.sm,
                  ),
                ),
              Expanded(
                child: q.isEmpty
                    ? (recent.isEmpty
                          ? const HazeEmptyState(
                              icon: HazeIcons.search,
                              title: '输入关键词开始搜索',
                              description: '可搜标题、艺人、专辑；空格分隔多个关键词需全部命中。',
                            )
                          : ListView(
                              padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
                              children: <Widget>[
                                const HazeSectionHeader(text: '最近播放'),
                                for (final MediaEntry e in recent.take(10))
                                  _ResultRow(entry: e, onTap: () => openPlayer(context, e, recent)),
                              ],
                            ))
                    : results.isEmpty
                    ? const HazeEmptyState(icon: HazeIcons.searchOff, title: '没有找到匹配项')
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
                        itemCount: results.length,
                        separatorBuilder: (BuildContext c, int i) => const HazeDivider(indent: 80),
                        itemBuilder: (BuildContext context, int index) {
                          final MediaEntry e = results[index];
                          return _ResultRow(entry: e, onTap: () => openPlayer(context, e, results));
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FilterChip(
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        onSelected: (_) => onTap(),
      ),
    );
  }
}

class _ResultRow extends ConsumerWidget {
  const _ResultRow({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final bool isAudio = entry.kind == MediaKind.audio;
    return HazeMediaRow(
      onTap: onTap,
      onLongPress: () => showEntryActions(context, ref, entry),
      leading: HazeRowCover(
        child: HazeIcon(
          isAudio ? HazeIcons.musicNote : HazeIcons.film,
          size: 24,
          color: haze.labelSecondary,
        ),
      ),
      title: entry.title,
      meta: <String>[
        if (entry.artistName.isNotEmpty) entry.artistName,
        if (entry.album.isNotEmpty) entry.album,
        isAudio ? '音频' : '视频',
        entry.ext.toUpperCase(),
        formatBytes(entry.sizeBytes),
      ].join(' · '),
      trailing: Text(formatDuration(entry.duration), style: type.numeric),
    );
  }
}
