import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../domain/enums.dart';
import '../browse/import_controller.dart';
import '../player/player_page.dart';

/// 搜索页：进入即聚焦并弹出键盘，搜索框下方是一排圆角筛选胶囊。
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
    final String q = _query.trim().toLowerCase();
    final List<MediaEntry> results = q.isEmpty
        ? const <MediaEntry>[]
        : pool.where((MediaEntry e) => e.title.toLowerCase().contains(q)).toList();

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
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
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.md),
                      decoration: BoxDecoration(
                        color: haze.surface,
                        borderRadius: BorderRadius.circular(HazeRadius.sm),
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(Icons.search_rounded, size: 18, color: haze.labelTertiary),
                          const SizedBox(width: HazeSpacing.sm),
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              focusNode: _focus,
                              cursorColor: haze.accent,
                              style: type.body.copyWith(fontSize: 16),
                              textInputAction: TextInputAction.search,
                              onChanged: (String v) => setState(() => _query = v),
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                hintText: '搜索音视频',
                                hintStyle: type.body
                                    .copyWith(fontSize: 16, color: haze.labelTertiary),
                              ),
                            ),
                          ),
                          if (_query.isNotEmpty)
                            GestureDetector(
                              onTap: () {
                                _controller.clear();
                                setState(() => _query = '');
                              },
                              child: Icon(Icons.cancel_rounded,
                                  size: 16, color: haze.labelTertiary),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  GestureDetector(
                    onTap: () {
                      _focus.unfocus();
                      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
                    },
                    child: Text('取消', style: type.subheadline.copyWith(color: haze.accent)),
                  ),
                ],
              ),
            ),

            // 筛选胶囊
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                children: <Widget>[
                  _Chip(
                    label: '全部',
                    selected: _kind == _KindFilter.all,
                    onTap: () => setState(() => _kind = _KindFilter.all),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  _Chip(
                    label: '音频',
                    selected: _kind == _KindFilter.audio,
                    onTap: () => setState(() => _kind = _KindFilter.audio),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  _Chip(
                    label: '视频',
                    selected: _kind == _KindFilter.video,
                    onTap: () => setState(() => _kind = _KindFilter.video),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  _Chip(
                    label: '已导入',
                    selected: true,
                    onTap: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('「未导入」需要媒体库全盘读取权限，尚未接入'),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),

            Expanded(
              child: q.isEmpty
                  ? const HazeEmptyState(
                      icon: Icons.search_rounded,
                      title: '输入关键词开始搜索',
                      description: '可以按文件类型筛选，结果只显示匹配的条目。',
                    )
                  : results.isEmpty
                      ? const HazeEmptyState(
                          icon: Icons.search_off_rounded,
                          title: '没有找到匹配项',
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: 120),
                          itemCount: results.length,
                          separatorBuilder: (BuildContext c, int i) =>
                              const HazeDivider(indent: HazeSpacing.lg),
                          itemBuilder: (BuildContext context, int index) {
                            final MediaEntry e = results[index];
                            return _ResultRow(
                              entry: e,
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  fullscreenDialog: true,
                                  builder: (_) => PlayerPage(entry: e, queue: results),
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
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Center(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: HazeDuration.fast,
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? haze.accent : haze.surface,
            borderRadius: BorderRadius.circular(HazeRadius.pill),
          ),
          child: Text(
            label,
            style: type.caption.copyWith(
              fontSize: 13,
              color: selected ? Colors.white : haze.labelSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final bool isAudio = entry.kind == MediaKind.audio;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.lg,
          vertical: HazeSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(HazeRadius.xs),
                color: haze.surfaceTertiary,
              ),
              child: Icon(
                isAudio ? Icons.music_note_rounded : Icons.movie_outlined,
                size: 20,
                color: haze.labelTertiary,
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
                    <String>[
                      isAudio ? '音频' : '视频',
                      entry.ext.toUpperCase(),
                      formatBytes(entry.sizeBytes),
                    ].join(' · '),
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
