import 'dart:convert';

/// 一个章节（mpv `chapter-list` 里的一项）。
class MediaChapter {
  const MediaChapter({
    required this.index,
    required this.title,
    required this.start,
  });

  /// 在章节列表中的序号（0 起），与 mpv 的 `chapter` 属性一致。
  final int index;

  /// 章节标题；容器里没写标题时是「章节 N」。
  final String title;

  /// 章节起始时间。
  final Duration start;
}

/// 解析 mpv `chapter-list` 属性。
///
/// mpv 对 node 型属性用 `mpv_get_property_string` 返回 JSON：
/// `[{"title":"Opening","time":0.0},{"title":"Part 1","time":90.5}]`，
/// `time` 单位秒（浮点）。没章节时是 `[]` 或空串。
///
/// 容错：JSON 坏了、不是数组、单项缺 time 一律跳过/返回空列表——
/// 章节是辅助导航，解析失败就当没有章节，入口隐藏，不打扰播放。
/// 标题为空时补「章节 N」（N 从 1 起，与用户数章节的习惯一致）。
/// 结果按起始时间排序，index 按排序后顺序重排。
List<MediaChapter> parseChapterListJson(String? json) {
  if (json == null || json.trim().isEmpty) return const <MediaChapter>[];
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return const <MediaChapter>[];
  }
  if (decoded is! List) return const <MediaChapter>[];

  final List<(String, Duration)> raw = <(String, Duration)>[];
  for (final Object? item in decoded) {
    if (item is! Map) continue;
    final Object? time = item['time'];
    if (time is! num) continue;
    final Object? title = item['title'];
    raw.add((
      title is String ? title.trim() : '',
      Duration(milliseconds: (time * 1000).round()),
    ));
  }
  raw.sort(((String, Duration) a, (String, Duration) b) => a.$2.compareTo(b.$2));
  return <MediaChapter>[
    for (int i = 0; i < raw.length; i++)
      MediaChapter(
        index: i,
        title: raw[i].$1.isEmpty ? '章节 ${i + 1}' : raw[i].$1,
        start: raw[i].$2 < Duration.zero ? Duration.zero : raw[i].$2,
      ),
  ];
}

/// [position] 落在哪个章节（最后一个 start <= position 的），
/// 还没到第一章返回 -1。
int currentChapterIndex(List<MediaChapter> chapters, Duration position) {
  int result = -1;
  for (int i = 0; i < chapters.length; i++) {
    if (chapters[i].start <= position) {
      result = i;
    } else {
      break;
    }
  }
  return result;
}
