import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/enums.dart';
import '../../platform/media_store_channel.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../models/media_entry.dart';

/// 按手机文件夹归好类的一组媒体。
@immutable
class DeviceFolder {
  const DeviceFolder({
    required this.path,
    required this.name,
    required this.entries,
  });

  /// 文件夹绝对路径；拿不到真实路径时为空串，归到「其他」。
  final String path;
  final String name;
  final List<MediaEntry> entries;

  int get audioCount =>
      entries.where((MediaEntry e) => e.kind == MediaKind.audio).length;
  int get videoCount =>
      entries.where((MediaEntry e) => e.kind == MediaKind.video).length;

  int get totalBytes =>
      entries.fold<int>(0, (int sum, MediaEntry e) => sum + e.sizeBytes);

  Duration get totalDuration => entries.fold<Duration>(
        Duration.zero,
        (Duration sum, MediaEntry e) => sum + e.duration,
      );

  /// 最近修改时间，用于排序。
  DateTime get latest => entries.isEmpty
      ? DateTime.fromMillisecondsSinceEpoch(0)
      : entries
          .map((MediaEntry e) => DateTime.fromMillisecondsSinceEpoch(e.item.mtimeMs * 1000))
          .reduce((DateTime a, DateTime b) => a.isAfter(b) ? a : b);
}

/// 「发现」的数据层：把 MediaStore 的内容同步进 `media_items`。
///
/// 为什么不给发现单独建一张表：
/// 一旦条目进了 `media_items`，播放列表、播放进度、续播、收藏、搜索就全都自动可用，
/// 一行 UI 代码都不用改。单独建表等于把这几条链路各抄一遍。
class DiscoverRepository {
  DiscoverRepository(this._db);

  final HazeDatabase _db;

  /// 本机媒体来源的固定 id，避免每次扫描重复造来源。
  static const String _sourceId = 'src-device';
  static const String _libraryId = 'lib-device';

  Future<String> ensureLibrary() async {
    final Source? existing = await (_db.select(_db.sources)
          ..where((Sources t) => t.id.equals(_sourceId)))
        .getSingleOrNull();
    if (existing == null) {
      await _db.into(_db.sources).insertOnConflictUpdate(
            SourcesCompanion.insert(
              id: _sourceId,
              kind: SourceKind.device,
              name: '本机媒体',
              createdAt: DateTime.now(),
            ),
          );
    }
    final Library? lib = await (_db.select(_db.libraries)
          ..where((Libraries t) => t.id.equals(_libraryId)))
        .getSingleOrNull();
    if (lib == null) {
      await _db.into(_db.libraries).insertOnConflictUpdate(
            LibrariesCompanion.insert(
              id: _libraryId,
              sourceId: _sourceId,
              rootPath: '/',
              displayName: '本机媒体',
            ),
          );
    }
    return _libraryId;
  }

  /// 扫描 MediaStore 并写入数据库，返回写入条数。
  Future<SyncResult> sync() async {
    final String libraryId = await ensureLibrary();
    final Set<String> seen = <String>{};
    int audio = 0;
    int video = 0;

    for (final MediaKind kind in MediaKind.values) {
      final List<DeviceMediaFile> files = await MediaStoreChannel.query(kind);
      for (final DeviceMediaFile file in files) {
        final String id = 'dev-${file.id}';
        seen.add(id);
        // MediaStore 的 _size 偶尔是 0，补一次 stat，否则网关拿不到 Content-Length。
        int size = file.size;
        if (size <= 0) {
          size = await MediaStoreChannel.statUri(file.uri);
        }
        await _db.into(_db.mediaItems).insertOnConflictUpdate(
              MediaItemsCompanion.insert(
                id: id,
                libraryId: libraryId,
                path: file.path.isEmpty ? file.uri : file.path,
                docId: Value<String>(file.uri),
                title: file.title,
                kind: kind,
                ext: file.ext,
                size: size,
                mtimeMs: file.modifiedMs,
                durationMs: Value<int>(file.durationMs),
                album: Value<String?>(file.album),
                artist: Value<String?>(file.artist),
                fingerprint: 'media-store:${file.id}',
                addedAt: DateTime.now(),
              ),
            );
        if (kind == MediaKind.audio) {
          audio++;
        } else {
          video++;
        }
      }
    }

    // 已经被用户在系统里删掉的条目，标成缺失而不是删除：
    // 删了会把播放进度、播放列表引用一起级联干掉。
    final List<MediaItem> known = await (_db.select(_db.mediaItems)
          ..where((MediaItems t) => t.libraryId.equals(libraryId)))
        .get();
    final List<String> vanished = <String>[
      for (final MediaItem item in known)
        if (!seen.contains(item.id) && item.missingAt == null) item.id,
    ];
    if (vanished.isNotEmpty) {
      await (_db.update(_db.mediaItems)
            ..where((MediaItems t) => t.id.isIn(vanished)))
          .write(MediaItemsCompanion(missingAt: Value<DateTime>(DateTime.now())));
    }

    await (_db.update(_db.libraries)..where((Libraries t) => t.id.equals(libraryId)))
        .write(LibrariesCompanion(
      lastScanAt: Value<DateTime>(DateTime.now()),
      itemCount: Value<int>(seen.length),
    ));

    return SyncResult(total: seen.length, audio: audio, video: video);
  }

  /// 监听本机媒体，按文件夹分组。
  Stream<List<DeviceFolder>> watchFolders() {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.mediaItems).join(<Join<HasResultSet, dynamic>>[
      innerJoin(_db.libraries, _db.libraries.id.equalsExp(_db.mediaItems.libraryId)),
      innerJoin(_db.sources, _db.sources.id.equalsExp(_db.libraries.sourceId)),
      leftOuterJoin(
        _db.progressEntries,
        _db.progressEntries.mediaId.equalsExp(_db.mediaItems.id),
      ),
    ])
          ..where(_db.sources.kind.equalsValue(SourceKind.device))
          ..where(_db.mediaItems.missingAt.isNull())
          // 文件夹内先按名字排，分组后 UI 直接按顺序渲染。
          ..orderBy(<OrderingTerm>[
            OrderingTerm.asc(_db.mediaItems.title),
          ]);

    return query.watch().map((List<TypedResult> rows) {
      final Map<String, List<MediaEntry>> grouped = <String, List<MediaEntry>>{};
      for (final TypedResult row in rows) {
        final MediaEntry entry = _map(row);
        final String folder = _folderOf(entry.item.path);
        grouped.putIfAbsent(folder, () => <MediaEntry>[]).add(entry);
      }

      final List<DeviceFolder> folders = <DeviceFolder>[
        for (final MapEntry<String, List<MediaEntry>> e in grouped.entries)
          DeviceFolder(
            path: e.key,
            name: _folderNameOf(e.key),
            entries: e.value,
          ),
      ]..sort((DeviceFolder a, DeviceFolder b) => b.latest.compareTo(a.latest));
      return folders;
    });
  }

  MediaEntry _map(TypedResult row) {
    final MediaItem item = row.readTable(_db.mediaItems);
    final Library library = row.readTable(_db.libraries);
    final Source source = row.readTable(_db.sources);
    final ProgressEntry? progress = row.readTableOrNull(_db.progressEntries);
    return MediaEntry(
      item: item,
      progress: progress,
      libraryName: library.displayName,
      sourceId: source.id,
      sourceKind: source.kind,
      treeUri: source.endpoint ?? '',
      album: item.album ?? '未知专辑',
    );
  }

  static String _folderOf(String path) {
    final int slash = path.lastIndexOf('/');
    if (slash <= 0) return '';
    return path.substring(0, slash);
  }

  static String _folderNameOf(String folderPath) {
    if (folderPath.isEmpty) return '其他';
    final int slash = folderPath.lastIndexOf('/');
    return slash < 0 ? folderPath : folderPath.substring(slash + 1);
  }
}

@immutable
class SyncResult {
  const SyncResult({required this.total, required this.audio, required this.video});
  final int total;
  final int audio;
  final int video;
}

final discoverRepositoryProvider = Provider<DiscoverRepository>((Ref ref) {
  return DiscoverRepository(ref.watch(databaseProvider));
});
