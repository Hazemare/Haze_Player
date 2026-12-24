import 'dart:convert';
import 'dart:typed_data';

/// 歌词来源：本地 `.lrc`、内嵌标签、mpv metadata，
/// 以及在线自动匹配（LRCLIB）。界面如实标注来源。
enum LyricsSource {
  /// 同目录同名 `.lrc` 文件。
  localFile,

  /// 音频文件内嵌标签（ID3 USLT / FLAC LYRICS / MP4 ©lyr 等）。
  embeddedTag,

  /// mpv `metadata` 属性里的歌词字段（容器级 metadata）。
  mpvMetadata,

  /// 在线自动匹配（LRCLIB），本地无歌词时按需请求并缓存。
  online,
}

extension LyricsSourceLabel on LyricsSource {
  String get label => switch (this) {
    LyricsSource.localFile => '本地 .lrc 文件',
    LyricsSource.embeddedTag => '内嵌歌词',
    LyricsSource.mpvMetadata => '内嵌歌词（容器）',
    LyricsSource.online => '在线匹配（LRCLIB）',
  };
}

/// 一行歌词。[time] 为 null 表示纯文本歌词（无时间轴，不可点击跳转）。
class LyricLine {
  const LyricLine({required this.text, this.time});

  final String text;
  final Duration? time;
}

/// 一份解析好的歌词。
class LyricsDocument {
  const LyricsDocument({
    required this.lines,
    required this.source,
    this.onlineTitle,
    this.onlineArtist,
  });

  final List<LyricLine> lines;
  final LyricsSource source;

  /// 在线匹配到的歌名/艺人（核对是否匹配错用），本地来源为 null。
  final String? onlineTitle;
  final String? onlineArtist;

  /// 是否带时间轴（LRC 同步歌词）。纯文本歌词只能手动滚动看。
  bool get synced => lines.any((LyricLine l) => l.time != null);

  /// [position] 处正在唱的那一行下标；还没到第一行返回 -1，
  /// 纯文本歌词恒返回 -1（没有"当前行"概念）。
  int activeIndexAt(Duration position) {
    int lo = 0;
    int hi = lines.length - 1;
    int result = -1;
    while (lo <= hi) {
      final int mid = (lo + hi) ~/ 2;
      final Duration? t = lines[mid].time;
      if (t == null) return -1;
      if (t <= position) {
        result = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return result;
  }
}

/// LRC 时间标签：`[mm:ss]` / `[mm:ss.xx]` / `[mm:ss.xxx]`，也容忍
/// `[hh:mm:ss.xx]`。分钟可以超过 59（长音频常见 `[75:20.00]`）。
final RegExp _timeTag = RegExp(
  r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]|\[(\d{1,2}):(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\]',
);

/// LRC 元数据标签：`[ti:标题]` `[ar:艺人]` `[offset:+500]` 等。
final RegExp _metaTag = RegExp(r'\[([a-zA-Z#]+)\s*:\s*([^\]]*)\]');

/// 增强 LRC 的逐字时间标签 `<mm:ss.xx>`，显示时剥掉。
final RegExp _wordTag = RegExp(r'<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>');

Duration _tagTime(RegExpMatch m) {
  int fracMs(String? frac) {
    if (frac == null || frac.isEmpty) return 0;
    // .5 = 500ms，.05 = 50ms，.123 = 123ms：按位数补齐到毫秒。
    return int.parse(frac.padRight(3, '0').substring(0, 3));
  }

  if (m.group(4) != null) {
    return Duration(
      hours: int.parse(m.group(4)!),
      minutes: int.parse(m.group(5)!),
      seconds: int.parse(m.group(6)!),
      milliseconds: fracMs(m.group(7)),
    );
  }
  return Duration(
    minutes: int.parse(m.group(1)!),
    seconds: int.parse(m.group(2)!),
    milliseconds: fracMs(m.group(3)),
  );
}

/// 解析歌词文本（LRC 同步歌词或纯文本），解析不出任何行返回 null。
///
/// LRC 处理要点：
/// - 一行多个时间标签（副歌重复）展开成多行；
/// - `[offset:±毫秒]` 整体偏移：实际时间 = 标签时间 + offset
///   （正值歌词延后），与主流播放器约定一致；
/// - 元数据标签（ti/ar/al/by/length…）不进歌词行；
/// - 增强 LRC 逐字标签 `<mm:ss.xx>` 剥掉只留文字；
/// - 空文本行（间奏标记 `[01:20.00]` 后面没字）丢弃，
///   高亮会停在上一行直到下一行，观感上等价；
/// - 结果按时间排序（文件里乱序也能用）。
///
/// 没有任何时间标签时按纯文本处理：保留非空行，
/// 连续空行压成一行分隔（段落感），首尾空行去掉。
LyricsDocument? parseLyricsText(
  String raw, {
  required LyricsSource source,
  String? onlineTitle,
  String? onlineArtist,
}) {
  if (raw.trim().isEmpty) return null;

  int offsetMs = 0;
  for (final RegExpMatch m in _metaTag.allMatches(raw)) {
    if (m.group(1)!.toLowerCase() == 'offset') {
      offsetMs = int.tryParse(m.group(2)!.trim()) ?? 0;
    }
  }

  final List<LyricLine> synced = <LyricLine>[];
  for (final String rawLine in raw.split(RegExp(r'\r\n|\r|\n'))) {
    final List<RegExpMatch> tags = _timeTag.allMatches(rawLine).toList();
    if (tags.isEmpty) continue;
    String text = rawLine.replaceAll(_timeTag, '');
    text = text.replaceAll(_wordTag, '').trim();
    if (text.isEmpty) continue;
    for (final RegExpMatch tag in tags) {
      Duration t = _tagTime(tag) + Duration(milliseconds: offsetMs);
      if (t < Duration.zero) t = Duration.zero;
      synced.add(LyricLine(text: text, time: t));
    }
  }
  if (synced.isNotEmpty) {
    synced.sort((LyricLine a, LyricLine b) => a.time!.compareTo(b.time!));
    return LyricsDocument(
      lines: synced,
      source: source,
      onlineTitle: onlineTitle,
      onlineArtist: onlineArtist,
    );
  }

  // 纯文本：先剥掉可能混在里面的元数据标签行，再整理空行。
  final List<LyricLine> plain = <LyricLine>[];
  bool lastWasBlank = true; // 开头空行直接吞掉
  for (final String rawLine in raw.split(RegExp(r'\r\n|\r|\n'))) {
    final String text = rawLine.replaceAll(_metaTag, '').trim();
    if (text.isEmpty) {
      if (!lastWasBlank) {
        plain.add(const LyricLine(text: ''));
        lastWasBlank = true;
      }
      continue;
    }
    plain.add(LyricLine(text: text));
    lastWasBlank = false;
  }
  while (plain.isNotEmpty && plain.last.text.isEmpty) {
    plain.removeLast();
  }
  if (plain.isEmpty) return null;
  return LyricsDocument(
    lines: plain,
    source: source,
    onlineTitle: onlineTitle,
    onlineArtist: onlineArtist,
  );
}

/// 把 `.lrc` 文件字节解码成文本。
///
/// 支持 UTF-8（含 BOM）与 UTF-16 LE/BE（带 BOM，Windows 记事本另存
/// 常见）；UTF-8 解码失败时回退 Latin-1 逐字节映射（至少不崩，
/// 西文歌词可读）。GBK 编码的 .lrc 在中文歌词里也常见，但 Dart
/// 核心库没有 GBK 解码表，这里不假装支持——解出来会是乱码，
/// 界面来源标注仍是本地文件，用户可自行转码（报告里已披露）。
String decodeLyricsBytes(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: false);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  final List<int> units = <int>[];
  for (int i = 0; i + 1 < bytes.length; i += 2) {
    units.add(
      littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1],
    );
  }
  return String.fromCharCodes(units);
}

/// 媒体文件名对应的同名歌词文件名：`song.flac` → `song.lrc`。
String lyricFileNameFor(String mediaFileName) {
  final int dot = mediaFileName.lastIndexOf('.');
  final String base = dot > 0 ? mediaFileName.substring(0, dot) : mediaFileName;
  return '$base.lrc';
}

/// 在同目录文件名清单里挑与 [mediaFileName] 配套的 `.lrc`。
///
/// 优先级：同名（大小写不敏感）> `同名.任意后缀.lrc`
/// （如 `song.zh.lrc`）。找不到返回 null。
String? pickSiblingLyricName(String mediaFileName, Iterable<String> names) {
  final String want = lyricFileNameFor(mediaFileName).toLowerCase();
  final int dot = mediaFileName.lastIndexOf('.');
  final String base =
      (dot > 0 ? mediaFileName.substring(0, dot) : mediaFileName).toLowerCase();
  String? variant;
  for (final String name in names) {
    final String lower = name.toLowerCase();
    if (lower == want) return name;
    if (variant == null &&
        lower.startsWith('$base.') &&
        lower.endsWith('.lrc')) {
      variant = name;
    }
  }
  return variant;
}

/// 从 mpv `metadata` 属性（JSON 对象字符串）里取歌词字段。
///
/// mpv 把容器 metadata 规范化成小写键，但不同容器来源键名不一：
/// FLAC/Vorbis 是 `lyrics`，ID3 经 FFmpeg 是 `lyrics` 或
/// `unsyncedlyrics`，MP4 是 `lyrics`。这里大小写不敏感地
/// 按优先级扫一遍常见键名，取不到返回 null。
String? lyricsFromMpvMetadataJson(String? json) {
  if (json == null || json.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  const List<String> keys = <String>[
    'lyrics',
    'unsyncedlyrics',
    'unsynced lyrics',
    'uslt',
    '©lyr',
  ];
  final Map<String, String> lowered = <String, String>{};
  for (final MapEntry<dynamic, dynamic> e in decoded.entries) {
    if (e.key is String && e.value is String) {
      lowered[(e.key as String).toLowerCase()] = e.value as String;
    }
  }
  for (final String key in keys) {
    final String? value = lowered[key]?.trim();
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}
