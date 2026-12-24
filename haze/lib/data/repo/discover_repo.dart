import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/paths.dart';
import '../../domain/enums.dart';
import '../../platform/media_store_channel.dart';
import '../db/database.dart';
import '../db/db_provider.dart';
import '../db/rust_db.dart';
import 'media_repo.dart';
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
                  DateTime.fromMillisecondsSinceEpoch(e.item.mtimeMs),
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
    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{
        TableUpdate.onTable(_db.sources),
        TableUpdate.onTable(_db.libraries),
      },
      (RustDbBackend backend, String path) =>
          backend.ensureDeviceLibrary(path, RustDb.unixSeconds(DateTime.now())),
      label: '确保本机媒体库',
    );
    if (viaRust) return _libraryId;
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
  ///
  /// 阶段4：开关开时整轮同步走 Rust 单事务（ensure 库/旧 id 迁移/
  /// 批量 upsert/缺失判定/统计），失败回退 Dart 路径。两条路径同语义：
  /// 保留 addedAt（bug 12）、清 missingAt（bug 4）、只判定已授权
  /// 类型（bug 3）、旧 id 同 kind 才迁移（bug 1）。
  /// Dart 路径批量写库（低危 bug 21：此前逐条 insert + 逐条查旧 id）。
  Future<SyncResult> sync({
    Set<MediaKind> grantedKinds = const <MediaKind>{
      MediaKind.audio,
      MediaKind.video,
    },
  }) async {
    // 先收集全部文件（stat 补大小有界并行），再一次性写库。
    final List<({DeviceMediaFile file, MediaKind kind, int size})> collected =
        <({DeviceMediaFile file, MediaKind kind, int size})>[];
    int audio = 0;
    int video = 0;
    for (final MediaKind kind in MediaKind.values) {
      if (!grantedKinds.contains(kind)) continue;
      final List<DeviceMediaFile> files = await _queryMedia(kind);
      final List<int> sizes = await _statSizes(files);
      for (int i = 0; i < files.length; i++) {
        collected.add((file: files[i], kind: kind, size: sizes[i]));
        if (kind == MediaKind.audio) {
          audio++;
        } else {
          video++;
        }
      }
    }

    final DateTime now = DateTime.now();
    final List<MediaItemsCompanion> rows = <MediaItemsCompanion>[];
    final List<String> legacyIds = <String>[];
    final Set<String> seen = <String>{};
    for (final ({DeviceMediaFile file, MediaKind kind, int size}) entry
        in collected) {
      // MediaStore 音频表与视频表的 _ID 是独立命名空间（音频 123 与
      // 视频 123 是两个文件），id 必须带 kind，否则同号条目互相覆盖。
      final String id = 'dev-${entry.kind.name}-${entry.file.id}';
      seen.add(id);
      legacyIds.add('dev-${entry.file.id}');
      rows.add(
        MediaItemsCompanion.insert(
          id: id,
          libraryId: _libraryId,
          path: entry.file.path.isEmpty ? entry.file.uri : entry.file.path,
          docId: Value<String>(entry.file.uri),
          title: entry.file.title,
          kind: entry.kind,
          ext: entry.file.ext,
          size: entry.size,
          mtimeMs: entry.file.modifiedMs,
          durationMs: Value<int>(entry.file.durationMs),
          album: Value<String?>(entry.file.album),
          artist: Value<String?>(entry.file.artist),
          fingerprint: 'media-store:${entry.kind.name}:${entry.file.id}',
          addedAt: now,
          // 文件这次扫到了就不是缺失：显式清 missingAt，否则曾被
          // 标 missing 的条目重扫成功也永远被过滤隐藏。
          missingAt: const Value<DateTime?>(null),
        ),
      );
    }

    final bool viaRust = await RustDb.tryWrite(
      _db,
      <TableUpdate>{
        TableUpdate.onTable(_db.sources),
        TableUpdate.onTable(_db.libraries),
        TableUpdate.onTable(_db.mediaItems),
        TableUpdate.onTable(_db.progressEntries),
        TableUpdate.onTable(_db.favorites),
        TableUpdate.onTable(_db.playlistItems),
        TableUpdate.onTable(_db.historyEntries),
      },
      (RustDbBackend backend, String path) async {
        await backend.discoverSync(
          path,
          rows.map(dbMediaItemOf).toList(growable: false),
          legacyIds,
          <int>[for (final MediaKind k in grantedKinds) k.index],
          RustDb.unixSeconds(now),
        );
      },
      label: '发现同步',
    );
    if (viaRust) {
      return SyncResult(total: seen.length, audio: audio, video: video);
    }

    // Dart 回退路径。
    await ensureLibrary();
    await _migrateLegacyIds(rows, legacyIds);
    await upsertMediaRowsDart(_db, rows);

    // 已经被用户在系统里删掉的条目，标成缺失而不是删除：
    // 删了会把播放进度、播放列表引用一起级联干掉。
    final List<MediaItem> known = await (_db.select(
      _db.mediaItems,
    )..where((MediaItems t) => t.libraryId.equals(_libraryId))).get();
    final List<String> vanished = <String>[
      for (final MediaItem item in known)
        // 未授权 kind 本次根本没扫，不参与缺失判定。
        if (grantedKinds.contains(item.kind) &&
            !seen.contains(item.id) &&
            item.missingAt == null)
          item.id,
    ];
    if (vanished.isNotEmpty) {
      await (_db.update(_db.mediaItems)
            ..where((MediaItems t) => t.id.isIn(vanished)))
          .write(MediaItemsCompanion(missingAt: Value<DateTime>(now)));
    }

    // 库条目数按实际未缺失条目算：只授权一种类型时 seen 只是子集，
    // 直接写 seen.length 会把另一种类型的条目数抹掉。
    final int aliveCount =
        await (_db.selectOnly(_db.mediaItems)
              ..addColumns(<Expression<Object>>[countAll()])
              ..where(
                _db.mediaItems.libraryId.equals(_libraryId) &
                    _db.mediaItems.missingAt.isNull(),
              ))
            .map((TypedResult row) => row.read(countAll()) ?? 0)
            .getSingle();
    await (_db.update(
      _db.libraries,
    )..where((Libraries t) => t.id.equals(_libraryId))).write(
      LibrariesCompanion(
        lastScanAt: Value<DateTime>(now),
        itemCount: Value<int>(aliveCount),
      ),
    );

    return SyncResult(total: seen.length, audio: audio, video: video);
  }

  /// MediaStore 的 _size 偶尔是 0，补一次 stat，否则网关拿不到
  /// Content-Length。需要补的条目有界并行（4 路），其余直接用原值。
  Future<List<int>> _statSizes(List<DeviceMediaFile> files) async {
    final List<int> sizes = <int>[
      for (final DeviceMediaFile f in files) f.size,
    ];
    final List<int> needStat = <int>[
      for (int i = 0; i < files.length; i++)
        if (sizes[i] <= 0) i,
    ];
    const int concurrency = 4;
    for (int start = 0; start < needStat.length; start += concurrency) {
      final List<int> chunk = needStat.sublist(
        start,
        start + concurrency > needStat.length
            ? needStat.length
            : start + concurrency,
      );
      final List<int> results = await Future.wait(<Future<int>>[
        for (final int i in chunk) _statMedia(files[i].uri),
      ]);
      for (int j = 0; j < chunk.length; j++) {
        sizes[chunk[j]] = results[j];
      }
    }
    return sizes;
  }

  /// 把旧格式 id（`dev-<MediaStore _ID>`，不带 kind）批量迁移到新 id。
  ///
  /// 先一查把库内现有 id/kind 读成映射，只对真正存在的旧行做迁移
  /// （此前逐条查旧 id，大库同步每条两次查询，低危 bug 21）。
  /// 旧 id 时代音视频同号会互相覆盖，库里那行实际是最后扫到的那个
  /// 文件，其 kind 标明它到底是谁：只有 kind 与本次文件一致时才
  /// 迁移（进度/收藏/播放列表/历史引用一并改指，不静默丢数据）。
  Future<void> _migrateLegacyIds(
    List<MediaItemsCompanion> rows,
    List<String> legacyIds,
  ) async {
    final List<MediaItem> known = await (_db.select(
      _db.mediaItems,
    )..where((MediaItems t) => t.libraryId.equals(_libraryId))).get();
    final Map<String, MediaKind> kindById = <String, MediaKind>{
      for (final MediaItem item in known) item.id: item.kind,
    };
    final List<({String legacyId, String newId})> migrations =
        <({String legacyId, String newId})>[];
    for (int i = 0; i < rows.length; i++) {
      final String legacyId = legacyIds[i];
      final String newId = rows[i].id.value;
      if (legacyId == newId) continue;
      if (kindById[legacyId] == rows[i].kind.value) {
        migrations.add((legacyId: legacyId, newId: newId));
      }
    }
    if (migrations.isEmpty) return;
    await _db.transaction(() async {
      for (final ({String legacyId, String newId}) m in migrations) {
        await migrateMediaIdDart(_db, m.legacyId, m.newId);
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
