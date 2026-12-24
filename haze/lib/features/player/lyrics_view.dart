import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../data/models/media_entry.dart';
import '../../player/lyrics.dart';
import '../../player/online_lyrics.dart';
import 'lyrics_provider.dart';
import '../../player/playback_controller.dart';

/// 播放页歌词视图：同步滚动 + 当前行高亮 + 点行跳转。
///
/// 同步歌词（带时间轴）每行固定高度，当前行变化时平滑滚到
/// 视图中部；用户手动滚动后暂停自动跟随几秒，避免跟手指打架。
/// 纯文本歌词没有时间轴：不高亮、不可点，手动滚动看，
/// 顶部如实标注「纯文本歌词」。
///
/// 顶部来源行如实标注歌词哪来的（本地 .lrc / 内嵌 / 在线匹配），
/// 在线歌词可重新搜索、选候选或清除。
class LyricsView extends ConsumerStatefulWidget {
  const LyricsView({super.key, required this.entry, required this.document});

  final MediaEntry entry;
  final LyricsDocument document;

  @override
  ConsumerState<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends ConsumerState<LyricsView> {
  final ScrollController _scroll = ScrollController();

  /// 同步歌词行高固定，自动滚动才能按下标算偏移。
  // 56：当前行 20 号字两行需 54，48 会把长行上下裁掉。
  static const double _lineHeight = 56;

  int _lastActive = -2;

  /// 用户手动滚动后，自动跟随暂停到这个时刻。
  DateTime _followPausedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _maybeFollow(int active) {
    if (active == _lastActive || active < 0) return;
    // 手动滚动暂停期内不记 _lastActive：暂停到期后下一次 build
    // 仍能跟随到当前行，而不是等再下一行才恢复。
    if (DateTime.now().isBefore(_followPausedUntil)) return;
    if (!_scroll.hasClients) return;
    _lastActive = active;
    // 列表上下各留半屏 padding，当前行中心在内容坐标
    // padding + active*行高 + 行高/2；滚到 active*行高 时
    // 它正好落在视口正中。旧公式又减半屏，当前行被压到
    // 视口下部、与底部标题重叠（真机截图）。
    final double target = (active * _lineHeight).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    unawaited(
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final LyricsDocument doc = widget.document;
    final Duration position = ref.watch(
      playbackControllerProvider.select((PlaybackState s) => s.position),
    );
    final int active = doc.synced ? doc.activeIndexAt(position) : -1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HazeSpacing.lg,
            HazeSpacing.sm,
            HazeSpacing.lg,
            HazeSpacing.xs,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  doc.synced
                      ? '歌词 · ${doc.source.label} · 点一行可跳转'
                      : '歌词 · ${doc.source.label} · 纯文本（无时间轴）',
                  style: HazeType.of(context).caption
                      .copyWith(color: Colors.white54),
                  textAlign: TextAlign.center,
                ),
              ),
              _LyricsActionButton(
                label: '重搜',
                onTap: () => showLyricsCandidates(context, ref, widget.entry),
              ),
              if (doc.source == LyricsSource.online)
                _LyricsActionButton(
                  label: '清除',
                  onTap: () async {
                    await ref
                        .read(onlineLyricsServiceProvider)
                        .cache
                        .suppress(widget.entry.id);
                    ref.read(lyricsRefreshProvider.notifier).bump();
                  },
                ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (doc.synced) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _maybeFollow(active);
                });
              }
              return NotificationListener<ScrollNotification>(
                onNotification: (ScrollNotification n) {
                  // 用户手指拖动时暂停跟随 4 秒；程序 animateTo
                  // 不带 dragDetails，不会误触发。
                  if (n is ScrollStartNotification && n.dragDetails != null) {
                    _followPausedUntil = DateTime.now().add(
                      const Duration(seconds: 4),
                    );
                  }
                  return false;
                },
                // 上下边缘渐隐：歌词滚到区域边缘时淡出，
                // 不与上方来源行、下方标题硬碰。
                child: ShaderMask(
                  shaderCallback: (Rect bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      Colors.white,
                      Colors.white,
                      Colors.transparent,
                    ],
                    stops: <double>[0, 0.08, 0.92, 1],
                  ).createShader(bounds),
                  blendMode: BlendMode.dstIn,
                  child: ListView.builder(
                    controller: _scroll,
                    // 上下留半屏：第一行/最后一行也能滚到中部高亮位。
                    padding: EdgeInsets.symmetric(
                      vertical: constraints.maxHeight / 2 - _lineHeight / 2,
                      horizontal: HazeSpacing.xl,
                    ),
                    itemCount: doc.lines.length,
                    itemBuilder: (BuildContext context, int i) {
                      final LyricLine line = doc.lines[i];
                      final bool isActive = i == active;
                      return SizedBox(
                        height: doc.synced ? _lineHeight : null,
                        width: double.infinity,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: line.time == null
                              ? null
                              : () {
                                  _followPausedUntil =
                                      DateTime.fromMillisecondsSinceEpoch(0);
                                  _lastActive = -2;
                                  unawaited(
                                    ref
                                        .read(
                                          playbackControllerProvider.notifier,
                                        )
                                        .seek(line.time!),
                                  );
                                },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: HazeSpacing.xs,
                            ),
                            child: AnimatedDefaultTextStyle(
                              duration: const Duration(milliseconds: 250),
                              style: TextStyle(
                                fontSize: isActive ? 20 : 16,
                                height: 1.35,
                                fontWeight: isActive
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                color: isActive
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.45),
                              ),
                              child: Text(
                                line.text,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 没有歌词时的说明 + 手动在线搜索入口。
class LyricsEmptyView extends ConsumerWidget {
  const LyricsEmptyView({super.key, required this.entry, this.message});

  final MediaEntry entry;
  final String? message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final HazeType type = HazeType.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            HazeIcon(
              HazeIcons.lyrics,
              size: 44,
              color: Colors.white.withValues(alpha: 0.35),
            ),
            const SizedBox(height: HazeSpacing.lg),
            Text(
              '没有找到歌词',
              style: type.title3.copyWith(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: HazeSpacing.sm),
            Text(
              message ??
                  '已查找同目录 .lrc 与内嵌歌词。也可以在线匹配（LRCLIB），'
                      '只发送歌名/艺人/专辑/时长。',
              style: type.subheadline.copyWith(color: Colors.white60),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: HazeSpacing.lg),
            FilledButton.tonal(
              onPressed: () => showLyricsCandidates(context, ref, entry),
              child: const Text('在线搜索歌词'),
            ),
          ],
        ),
      ),
    );
  }
}

class _LyricsActionButton extends StatelessWidget {
  const _LyricsActionButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white70,
        minimumSize: const Size(48, 40),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      child: Text(label),
    );
  }
}

/// 手动搜索候选并选择。选中的存为手动选择，优先于自动匹配。
Future<void> showLyricsCandidates(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  final OnlineLyricsService service = ref.read(onlineLyricsServiceProvider);
  final LyricsQuery query = lyricsQueryFor(entry);
  List<OnlineLyricsCandidate> candidates = const <OnlineLyricsCandidate>[];
  String? error;
  try {
    candidates = await service.candidates(query);
  } catch (e) {
    error =
        '搜索失败：网络或歌词源异常。LRCLIB 服务器在境外，'
        '国内直连可能慢或不通，可在设置里更换歌词源地址。';
  }
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '选择歌词 · ${query.title}',
                style: Theme.of(sheetContext).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              if (error != null)
                Text(error)
              else if (candidates.isEmpty)
                const Text('没有搜到候选歌词。')
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    itemBuilder: (BuildContext context, int i) {
                      final OnlineLyricsCandidate c = candidates[i];
                      final int seconds = c.durationSeconds.round();
                      return ListTile(
                        title: Text(c.trackName),
                        subtitle: Text(
                          '${c.artistName} · ${c.albumName} · '
                          '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')} · '
                          '${c.hasSynced ? '同步歌词' : '纯文本'}',
                        ),
                        onTap: () async {
                          await service.cache.saveCandidate(
                            entry.id,
                            c,
                            manual: true,
                          );
                          ref.read(lyricsRefreshProvider.notifier).bump();
                          if (sheetContext.mounted) {
                            Navigator.of(sheetContext).pop();
                          }
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
