import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/paths.dart';
import '../../domain/enums.dart';
import '../../platform/media_store_channel.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../models/media_entry.dart';
import 'media_entry_mapper.dart';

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
            .map(
              (MediaEntry e) =>
                  DateTime.fromMillisecondsSinceEpoch(e.item.mtimeMs * 1000),
            )
            .reduce((DateTime a, DateTime b) => a.isAfter(b) ? a : b);
}

/// 「发现」的数据层：把 MediaStore 的内容同步进 `media_items`。
///
/// 为什么不给发现单独建一张表：
/// 一旦条目进了 `media_items`，播放列表、播放进度、续播、收藏、搜索就全都自动可用，
/// 一行 UI 代码都不用改。单独建表等于把这几条链路各抄一遍。
/// MediaStore 查询/补长函数。默认走原生通道，单测可注入假实现。
typedef DeviceMediaQuery = Future<List<DeviceMediaFile>> Function(
  MediaKind kind,
);
typedef DeviceMediaStat = Future<int> Function(String uri);

class DiscoverRepository {
  DiscoverRepository(
    this._db, {
    DeviceMediaQuery? queryMedia,
    DeviceMediaStat? statMedia,
  }) : _queryMedia = queryMedia ?? MediaStoreChannel.query,
       _statMedia = statMedia ?? MediaStoreChannel.statUri;

  final HazeDatabase _db;
  final DeviceMediaQuery _queryMedia;
  final DeviceMediaStat _statMedia;

  /// 本机媒体来源的固定 id，避免每次扫描重复造来源。
  static const String _sourceId = 'src-device';
  static const String _libraryId = 'lib-device';

  Future<String> ensureLibrary() async {
    final Source? existing = await (_db.select(
      _db.sources,
    )..where((Sources t) => t.id.equals(_sourceId))).getSingleOrNull();
    if (existing == null) {
      await _db
          .into(_db.sources)
          .insertOnConflictUpdate(
            SourcesCompanion.insert(
              id: _sourceId,
              kind: SourceKind.device,
              name: '本机媒体',
              createdAt: DateTime.now(),
            ),
          );
    }
    final Library? lib = await (_db.select(
      _db.libraries,
    )..where((Libraries t) => t.id.equals(_libraryId))).getSingleOrNull();
    if (lib == null) {
      await _db
          .into(_db.libraries)
          .insertOnConflictUpdate(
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
  ///
  /// [grantedKinds] 是用户实际授权的媒体类型（默认两种都授权）。只同步、
  /// 只判定缺失已授权的类型：只给音频权限时视频查询返回空集，若照样参与
  /// 缺失判定，全部视频会被误标 missing 从列表消失。
  Future<SyncResult> sync({
    Set<MediaKind> grantedKinds = const <MediaKind>{
      MediaKind.audio,
      MediaKind.video,
    },
  }) async {
    final String libraryId = await ensureLibrary();
    final Set<String> seen = <String>{};
    int audio = 0;
    int video = 0;

    for (final MediaKind kind in MediaKind.values) {
      if (!grantedKinds.contains(kind)) continue;
      final List<DeviceMediaFile> files = await _queryMedia(kind);
      for (final DeviceMediaFile file in files) {
        // MediaStore 音频表与视频表的 _ID 是独立命名空间（音频 123 与
        // 视频 123 是两个文件），id 必须带 kind，否则同号条目互相覆盖。
        final String id = 'dev-${kind.name}-${file.id}';
        seen.add(id);
        // 存量旧 id（dev-<id>）迁移到新 id，保住进度/收藏/列表引用。
        await _migrateLegacyId(
          libraryId: libraryId,
          legacyId: 'dev-${file.id}',
          newId: id,
          kind: kind,
        );
        // MediaStore 的 _size 偶尔是 0，补一次 stat，否则网关拿不到 Content-Length。
        int size = file.size;
        if (size <= 0) {
          size = await _statMedia(file.uri);
        }
        await _db
            .into(_db.mediaItems)
            .insertOnConflictUpdate(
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
                fingerprint: 'media-store:${kind.name}:${file.id}',
                addedAt: DateTime.now(),
                // 文件这次扫到了就不是缺失：显式清 missingAt，否则曾被
                // 标 missing 的条目重扫成功也永远被过滤隐藏。
                missingAt: const Value<DateTime?>(null),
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
    final List<MediaItem> known = await (_db.select(
      _db.mediaItems,
    )..where((MediaItems t) => t.libraryId.equals(libraryId))).get();
    final List<String> vanished = <String>[
      for (final MediaItem item in known)
        // 未授权 kind 本次根本没扫，不参与缺失判定。
        if (grantedKinds.contains(item.kind) &&
            !seen.contains(item.id) &&
            item.missingAt == null)
          item.id,
    ];
    if (vanished.isNotEmpty) {
      await (_db.update(
        _db.mediaItems,
      )..where((MediaItems t) => t.id.isIn(vanished))).write(
        MediaItemsCompanion(missingAt: Value<DateTime>(DateTime.now())),
      );
    }

    // 库条目数按实际未缺失条目算：只授权一种类型时 seen 只是子集，
    // 直接写 seen.length 会把另一种类型的条目数抹掉。
    final int aliveCount =
        (await (_db.select(_db.mediaItems)..where(
                  (MediaItems t) =>
                      t.libraryId.equals(libraryId) & t.missingAt.isNull(),
                ))
                .get())
            .length;
    await (_db.update(
      _db.libraries,
    )..where((Libraries t) => t.id.equals(libraryId))).write(
      LibrariesCompanion(
        lastScanAt: Value<DateTime>(DateTime.now()),
        itemCount: Value<int>(aliveCount),
      ),
    );

    return SyncResult(total: seen.length, audio: audio, video: video);
  }

  /// 把旧格式 id（`dev-<MediaStore _ID>`，不带 kind）迁移到新 id。
  ///
  /// 旧 id 时代音视频同号会互相覆盖，库里那行实际是最后扫到的那个文件，
  /// 其 [MediaItem.kind] 标明它到底是谁：只有 kind 与本次文件一致时才迁移
  /// （进度/收藏/播放列表/历史引用一并改指新 id，不静默丢数据）；kind 不
  /// 一致说明这行是另一个文件，等它自己那类同步时再迁。
  /// 新 id 已存在（迁移过一半）时合并子表引用后删旧行：进度保留较新一条，
  /// 收藏保留新行已有的，列表/历史直接改指。
  Future<void> _migrateLegacyId({
    required String libraryId,
    required String legacyId,
    required String newId,
    required MediaKind kind,
  }) async {
    if (legacyId == newId) return;
    final MediaItem? legacy =
        await (_db.select(_db.mediaItems)..where(
              (MediaItems t) =>
                  t.id.equals(legacyId) & t.libraryId.equals(libraryId),
            ))
            .getSingleOrNull();
    if (legacy == null || legacy.kind != kind) return;
    final MediaItem? existing = await (_db.select(
      _db.mediaItems,
    )..where((MediaItems t) => t.id.equals(newId))).getSingleOrNull();

    await _db.transaction(() async {
      // 改主键与改子表引用互为外键依赖，延后到事务提交时统一校验。
      await _db.customStatement('PRAGMA defer_foreign_keys = ON');
      if (existing == null) {
        await _db.customUpdate(
          'UPDATE media_items SET id = ? WHERE id = ?',
          variables: <Variable<Object>>[
            Variable<String>(newId),
            Variable<String>(legacyId),
          ],
          updates: <TableInfo<Table, Object?>>{_db.mediaItems},
        );
      } else {
        // 进度：两边都有时保留更新时间较新的一条。
        final ProgressEntry? legacyProgress =
            await (_db.select(_db.progressEntries)
                  ..where((ProgressEntries t) => t.mediaId.equals(legacyId)))
                .getSingleOrNull();
        final ProgressEntry? newProgress =
            await (_db.select(_db.progressEntries)
                  ..where((ProgressEntries t) => t.mediaId.equals(newId)))
                .getSingleOrNull();
        if (legacyProgress != null &&
            newProgress != null &&
            !legacyProgress.updatedAt.isAfter(newProgress.updatedAt)) {
          await (_db.delete(
            _db.progressEntries,
          )..where((ProgressEntries t) => t.mediaId.equals(legacyId))).go();
        } else if (legacyProgress != null && newProgress != null) {
          await (_db.delete(
            _db.progressEntries,
          )..where((ProgressEntries t) => t.mediaId.equals(newId))).go();
        }
        // 收藏主键是 mediaId：新行已有收藏时删旧行那条，避免冲突。
        final Favorite? newFavorite = await (_db.select(
          _db.favorites,
        )..where((Favorites t) => t.mediaId.equals(newId))).getSingleOrNull();
        if (newFavorite != null) {
          await (_db.delete(
            _db.favorites,
          )..where((Favorites t) => t.mediaId.equals(legacyId))).go();
        }
      }
      for (final String table in <String>[
        'progress_entries',
        'playlist_items',
        'favorites',
        'history_entries',
      ]) {
        await _db.customUpdate(
          'UPDATE $table SET media_id = ? WHERE media_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(newId),
            Variable<String>(legacyId),
          ],
        );
      }
      if (existing != null) {
        await (_db.delete(
          _db.mediaItems,
        )..where((MediaItems t) => t.id.equals(legacyId))).go();
      }
    });
  }

  /// 监听本机媒体，按文件夹分组。
  Stream<List<DeviceFolder>> watchFolders() {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.mediaItems).join(mediaEntryJoins(_db))
          ..where(_db.sources.kind.equalsValue(SourceKind.device))
          ..where(_db.mediaItems.missingAt.isNull())
          // 文件夹内先按名字排，分组后 UI 直接按顺序渲染。
          ..orderBy(<OrderingTerm>[OrderingTerm.asc(_db.mediaItems.title)]);

    return query.watch().map((List<TypedResult> rows) {
      final Map<String, List<MediaEntry>> grouped =
          <String, List<MediaEntry>>{};
      for (final TypedResult row in rows) {
        final MediaEntry entry = mapMediaEntryRow(_db, row);
        final String folder = HazePath.folderOf(entry.item.path);
        grouped.putIfAbsent(folder, () => <MediaEntry>[]).add(entry);
      }

      final List<DeviceFolder> folders = <DeviceFolder>[
        for (final MapEntry<String, List<MediaEntry>> e in grouped.entries)
          DeviceFolder(
            path: e.key,
            name: HazePath.folderNameOf(e.key),
            entries: e.value,
          ),
      ]..sort((DeviceFolder a, DeviceFolder b) => b.latest.compareTo(a.latest));
      return folders;
    });
  }
}

@immutable
class SyncResult {
  const SyncResult({
    required this.total,
    required this.audio,
    required this.video,
  });
  final int total;
  final int audio;
  final int video;
}

final discoverRepositoryProvider = Provider<DiscoverRepository>((Ref ref) {
  return DiscoverRepository(ref.watch(databaseProvider));
});
