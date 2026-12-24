import '../core/rust_core.dart';
import '../data/models/media_entry.dart';

/// 列表排序（纯逻辑，UI 只负责选档）。
enum MediaListSort { recent, title, artist, duration, size }

extension MediaListSortLabel on MediaListSort {
  String get label => switch (this) {
        MediaListSort.recent => '最近添加',
        MediaListSort.title => '标题',
        MediaListSort.artist => '艺人',
        MediaListSort.duration => '时长',
        MediaListSort.size => '大小',
      };
}

List<MediaEntry> sortMediaEntries(List<MediaEntry> entries, MediaListSort sort) {
  final List<MediaEntry> out = List<MediaEntry>.of(entries);
  int byTitle(MediaEntry a, MediaEntry b) =>
      a.title.toLowerCase().compareTo(b.title.toLowerCase());
  switch (sort) {
    case MediaListSort.recent:
      out.sort((MediaEntry a, MediaEntry b) => b.addedAt.compareTo(a.addedAt));
    case MediaListSort.title:
      out.sort(byTitle);
    case MediaListSort.artist:
      out.sort((MediaEntry a, MediaEntry b) {
        final int c = a.artistName.toLowerCase().compareTo(b.artistName.toLowerCase());
        return c != 0 ? c : byTitle(a, b);
      });
    case MediaListSort.duration:
      out.sort((MediaEntry a, MediaEntry b) => b.duration.compareTo(a.duration));
    case MediaListSort.size:
      out.sort((MediaEntry a, MediaEntry b) => b.sizeBytes.compareTo(a.sizeBytes));
  }
  return out;
}

/// 搜索匹配：标题 / 艺人 / 专辑 / 扩展名，大小写不敏感，
/// 多关键词（空格分隔）需全部命中不同字段也可。
bool mediaMatchesQuery(MediaEntry entry, String query) {
  final String q = query.trim().toLowerCase();
  if (q.isEmpty) return false;
  final String haystack = <String>[
    entry.title,
    entry.artistName,
    entry.album,
    entry.ext,
    entry.libraryName,
  ].join(' ').toLowerCase();
  return q.split(RegExp(r'\s+')).every(haystack.contains);
}

/// 搜索评分（Dart 回退实现，与 Rust search_match_score 同语义）：
/// 多关键词须全部命中任一字段，命中集与 [mediaMatchesQuery] 一致；
/// 分数只决定排序（标题前缀 100 > 标题包含 80 > 艺人 60 >
/// 专辑 50 > 扩展名 40 > 库名 30，每词取最佳字段求和）。
/// 不匹配返回 null。
int? searchMatchScoreDart(MediaEntry entry, String query) {
  final String q = query.trim().toLowerCase();
  if (q.isEmpty) return null;
  final String title = entry.title.toLowerCase();
  final String artist = entry.artistName.toLowerCase();
  final String album = entry.album.toLowerCase();
  final String ext = entry.ext.toLowerCase();
  final String library = entry.libraryName.toLowerCase();
  int total = 0;
  for (final String token in q.split(RegExp(r'\s+'))) {
    if (token.isEmpty) continue;
    if (title.startsWith(token)) {
      total += 100;
    } else if (title.contains(token)) {
      total += 80;
    } else if (artist.contains(token)) {
      total += 60;
    } else if (album.contains(token)) {
      total += 50;
    } else if (ext.contains(token)) {
      total += 40;
    } else if (library.contains(token)) {
      total += 30;
    } else {
      return null;
    }
  }
  return total;
}

/// 搜索：Rust 批量评分优先（一次桥接调用），Dart 同语义回退；
/// 命中集不变，结果按分数降序、同分保持原顺序。
List<MediaEntry> searchMediaEntries(List<MediaEntry> pool, String query) {
  if (query.trim().isEmpty) return const <MediaEntry>[];
  final rustScores = RustCore.searchScores(
    query: query,
    titles: <String>[for (final MediaEntry e in pool) e.title],
    artists: <String>[for (final MediaEntry e in pool) e.artistName],
    albums: <String>[for (final MediaEntry e in pool) e.album],
    exts: <String>[for (final MediaEntry e in pool) e.ext],
    libraries: <String>[for (final MediaEntry e in pool) e.libraryName],
  );
  final List<(int, int, MediaEntry)> scored = <(int, int, MediaEntry)>[];
  for (int i = 0; i < pool.length; i++) {
    final int? score =
        rustScores != null ? (rustScores[i] < 0 ? null : rustScores[i]) : searchMatchScoreDart(pool[i], query);
    if (score != null) scored.add((score, i, pool[i]));
  }
  scored.sort(((int, int, MediaEntry) a, (int, int, MediaEntry) b) {
    final int byScore = b.$1.compareTo(a.$1);
    return byScore != 0 ? byScore : a.$2.compareTo(b.$2);
  });
  return <MediaEntry>[for (final (_, _, MediaEntry e) in scored) e];
}
