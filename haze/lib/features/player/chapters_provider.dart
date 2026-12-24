import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../player/chapters.dart';
import '../../player/playback_controller.dart';
import '../../player/player_engine.dart';

/// 当前条目的章节列表（mpv `chapter-list`）；无章节为空列表。
///
/// 章节要等解复用器读完容器头才有，刚 open 时读是空的，
/// 所以短暂重试几次；切歌（引擎打开的条目变了）立即放弃，
/// 不能把新文件的章节记到旧条目上。播放页会提前 watch 它，
/// 用户打开「更多」时通常已经有结果，入口显隐才准。
final chaptersProvider =
    FutureProvider.autoDispose.family<List<MediaChapter>, String>((
  Ref ref,
  String entryId,
) async {
  final PlayerEngine engine = ref.watch(engineProvider);
  for (int attempt = 0; attempt < 8; attempt++) {
    if (engine.openedEntryId != entryId) return const <MediaChapter>[];
    final List<MediaChapter> chapters = await engine.fetchChapters();
    if (chapters.isNotEmpty) return chapters;
    // 时长已经报上来了还是没章节：基本确定这个文件没章节，
    // 再多确认一次就收手，不必等满重试。
    if (engine.duration > Duration.zero && attempt >= 2) {
      return const <MediaChapter>[];
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }
  return const <MediaChapter>[];
});
