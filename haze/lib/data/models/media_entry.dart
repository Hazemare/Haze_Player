import 'package:material_ui/material_ui.dart';

import '../../domain/enums.dart';
import '../db/database.dart';

/// 列表与播放器共用的媒体条目：一条 [MediaItem] 加上它当前的播放进度。
///
/// 单独造这个模型而不是在 UI 里 `join`，是因为几乎所有页面都要"带进度地显示媒体"，
/// 而进度分散在另一张表里，直接在 UI 拼会重复写十来处相同的 join。
@immutable
class MediaEntry {
  const MediaEntry({
    required this.item,
    required this.progress,
    required this.libraryName,
    required this.sourceId,
    required this.sourceKind,
    required this.treeUri,
    this.album = '',
  });

  final MediaItem item;
  final ProgressEntry? progress;
  final String libraryName;
  final String sourceId;
  final SourceKind sourceKind;

  /// 本地 SAF 源需要它才能打开文档；远程源为空。
  final String treeUri;

  /// 音乐条目所属专辑名（已归一）。
  final String album;

  String get id => item.id;
  String get title => item.title;
  MediaKind get kind => item.kind;
  String get ext => item.ext;
  int get sizeBytes => item.size;
  Duration get duration => Duration(milliseconds: item.durationMs);
  int get width => item.width;
  int get height => item.height;
  DateTime get addedAt => item.addedAt;
  bool get isMissing => item.missingAt != null;
  String? get posterPath => item.posterPath;

  Duration get position =>
      Duration(milliseconds: progress?.positionMs ?? 0);

  bool get isCompleted => progress?.completed ?? false;

  double get progressRatio {
    final int total = duration.inMilliseconds;
    if (total <= 0) return 0;
    return (position.inMilliseconds / total).clamp(0.0, 1.0);
  }

  /// 看了一半以上但没看完——首页"继续观看"要这一类。
  bool get isInProgress => progressRatio > 0.02 && !isCompleted;

  Duration get remaining {
    final Duration left = duration - position;
    return left.isNegative ? Duration.zero : left;
  }

  String get artistName => item.artist ?? '';
  int get trackNo => item.trackNo ?? 0;
  int get discNo => item.discNo ?? 1;

  MediaEntry copyWith({ProgressEntry? progress}) {
    return MediaEntry(
      item: item,
      progress: progress ?? this.progress,
      libraryName: libraryName,
      sourceId: sourceId,
      sourceKind: sourceKind,
      treeUri: treeUri,
      album: album,
    );
  }
}

/// 专辑聚合视图（音乐库首屏用）。
@immutable
class AlbumSummary {
  const AlbumSummary({
    required this.name,
    required this.artist,
    required this.year,
    required this.trackCount,
    required this.totalDuration,
    required this.coverItemId,
  });

  final String name;
  final String artist;
  final int year;
  final int trackCount;
  final Duration totalDuration;

  /// 用来取封面的那一条（通常取该专辑第一首）。
  final String? coverItemId;
}

/// 图书馆（一个挂载到来源上的目录）。
@immutable
class LibraryView {
  const LibraryView({
    required this.id,
    required this.name,
    required this.rootPath,
    required this.sourceId,
    required this.sourceName,
    required this.sourceKind,
    required this.endpoint,
    required this.itemCount,
    required this.lastScanAt,
  });

  final String id;
  final String name;
  final String rootPath;
  final String sourceId;
  final String sourceName;
  final SourceKind sourceKind;
  final String? endpoint;
  final int itemCount;
  final DateTime? lastScanAt;
}
