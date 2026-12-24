import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart';

import '../../core/rust_core.dart';
import '../../src/rust/api.dart' as rust_api;
import 'database.dart';

/// Rust 数据库（haze-db/rusqlite）的 Dart 入口（阶段4 repo 切换）。
///
/// **同一文件、单一写入方。** 与 drift 共用 `haze.sqlite`：
/// - 开关默认关（设置「Rust 数据库（实验）」），关时所有读写走
///   drift，行为与切换前一致；
/// - 开时所有 repo 写操作走 Rust（桥接层全局写锁串行化，haze-db
///   内单事务/单语句原子），drift 只做读（watch 流 + 查询）；
/// - Rust 写成功后 [tryWrite] 通知 drift 对应表已更新，watch 流
///   重新查询——外部连接的写入 drift 自己感知不到，不通知 UI
///   会停留在旧数据；
/// - 任一 Rust 操作失败（初始化失败/schema 版本不符/桥接抛错）
///   返回失败信号，repo 回退 drift 路径重做该操作。因 Rust 侧
///   原子，回退不会与已写一半的数据叠加。
///
/// 存量库兼容：haze-db 与 drift 同表名/列名/整数时间，打开存量
/// 文件不改结构；schema 版本不符时 Rust 拒绝写入并回退。
abstract final class RustDb {
  /// 实验开关，由设置同步（settings.rustDbEnabled，默认关）。
  static bool enabled = false;

  /// 单测注入的假 backend；非空时跳过 Rust 初始化与真实文件路径。
  @visibleForTesting
  static RustDbBackend? backendOverride;

  /// 单测注入的数据库路径；非空时不走 path_provider。
  @visibleForTesting
  static String? pathOverride;

  static String? _cachedPath;

  static RustDbBackend get _backend =>
      backendOverride ?? const _FrbRustDbBackend();

  /// drift 与 Rust 共用的数据库文件路径（同一文件）。
  static Future<String> databasePath() async {
    final String? override = pathOverride;
    if (override != null) return override;
    return _cachedPath ??= (await hazeDatabaseFile()).path;
  }

  /// 尝试用 Rust 执行一次写操作。
  ///
  /// 返回 true 表示已由 Rust 写入并已通知 drift 流刷新；
  /// 返回 false（开关关/初始化失败/操作抛错）表示调用方应走
  /// Dart/drift 回退路径。
  static Future<bool> tryWrite(
    HazeDatabase db,
    Set<TableUpdate> updates,
    Future<void> Function(RustDbBackend backend, String path) op, {
    required String label,
  }) async {
    if (!enabled) return false;
    try {
      if (backendOverride == null && !await RustCore.ensureInitialized()) {
        debugPrint('[rust-db] 初始化失败，$label 回退 Dart 路径');
        return false;
      }
      final String path = await databasePath();
      await op(_backend, path);
      // 外部连接写入后 drift 流不会自动刷新，手动通知受影响的表。
      db.notifyUpdates(updates);
      return true;
    } catch (e) {
      debugPrint('[rust-db] $label 失败，回退 Dart 路径：$e');
      return false;
    }
  }

  /// 尝试用 Rust 执行一次读操作；失败返回 null，调用方回退 drift 读。
  static Future<T?> tryRead<T>(
    Future<T> Function(RustDbBackend backend, String path) op, {
    required String label,
  }) async {
    if (!enabled) return null;
    try {
      if (backendOverride == null && !await RustCore.ensureInitialized()) {
        return null;
      }
      return await op(_backend, await databasePath());
    } catch (e) {
      debugPrint('[rust-db] $label 读取失败，回退 Dart 路径：$e');
      return null;
    }
  }

  /// 只读探针：打开 [path] 处的数据库文件，返回 schema 版本、
  /// 表名与核心计数。
  static Future<rust_api.DbProbe> probe(String path) async {
    if (!await RustCore.ensureInitialized()) {
      throw StateError('Rust 核心初始化失败');
    }
    return rust_api.dbProbe(path: path);
  }

  /// DateTime → drift 存储格式（Unix 秒）。
  static int unixSeconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
}

/// repo 写操作的 Rust backend 面。真实实现走 FRB 桥接，
/// 单测注入假实现锁定「开关开走 Rust、失败回退 Dart」的路由。
abstract interface class RustDbBackend {
  Future<void> progressSave(
    String path,
    String mediaId,
    int positionMs,
    int durationMs,
    bool completed,
    int updatedAtUnix,
  );
  Future<rust_api.DbProgress?> progressGet(String path, String mediaId);
  Future<void> progressClear(String path, String mediaId);
  Future<void> historyAdd(
    String path,
    String mediaId,
    int playedAtUnix,
    int limit,
  );
  Future<bool> favoriteToggle(String path, String mediaId, int nowUnix);
  Future<bool> favoriteIs(String path, String mediaId);
  Future<void> playlistCreate(String path, String id, String name, int nowUnix);
  Future<void> playlistRename(String path, String id, String name, int nowUnix);
  Future<void> playlistDelete(String path, String id);
  Future<void> playlistAddItems(
    String path,
    String playlistId,
    List<String> itemIds,
    List<String> mediaIds,
    int nowUnix,
  );
  Future<void> playlistRemoveItem(
    String path,
    String itemId,
    String playlistId,
    int nowUnix,
  );
  Future<bool> playlistReorder(
    String path,
    String playlistId,
    List<String> itemIds,
    int nowUnix,
  );
  Future<void> mediaUpsert(String path, List<rust_api.DbMediaItem> items);
  Future<int> mediaMarkMissing(
    String path,
    String libraryId,
    List<String> aliveIds,
    List<int> grantedKinds,
    int nowUnix,
  );
  Future<void> mediaUpdateMetadata(
    String path,
    String id,
    String title,
    String? artist,
    String? album,
    String? genre,
    int? year,
    int? trackNo,
    int? discNo,
  );
  Future<void> mediaUpdateTags(
    String path,
    String id,
    String? title,
    String? album,
    String? artist,
    String? genre,
    int? year,
    int? trackNo,
    int durationMs,
  );
  Future<void> mediaDelete(String path, String id);
  Future<bool> mediaRenameSaf(
    String path,
    String oldId,
    String newId,
    String newPath,
    String? newDocId,
    String newTitle,
  );
  Future<void> mediaRenameDevice(
    String path,
    String id,
    String newPath,
    String newTitle,
  );
  Future<void> sourceUpdateTree(
    String path,
    String sourceId,
    String treeUri,
    String optionsJson,
  );
  Future<rust_api.DbLibraryRef> addLocalFolder(
    String path,
    String sourceId,
    String libraryId,
    String name,
    String treeUri,
    String optionsJson,
    int nowUnix,
  );
  Future<int> libraryUpdateStats(String path, String libraryId, int nowUnix);
  Future<void> ensureDeviceLibrary(String path, int nowUnix);
  Future<int> discoverSync(
    String path,
    List<rust_api.DbMediaItem> items,
    List<String> legacyIds,
    List<int> grantedKinds,
    int nowUnix,
  );
}

class _FrbRustDbBackend implements RustDbBackend {
  const _FrbRustDbBackend();

  /// MediaKind 编码列表 → 位掩码（bit0=video bit1=audio）。
  static int _kindsMask(List<int> kinds) {
    int mask = 0;
    for (final int kind in kinds) {
      mask |= 1 << kind;
    }
    return mask;
  }

  @override
  Future<void> progressSave(
    String path,
    String mediaId,
    int positionMs,
    int durationMs,
    bool completed,
    int updatedAtUnix,
  ) => rust_api.dbProgressSave(
    path: path,
    mediaId: mediaId,
    positionMs: positionMs,
    durationMs: durationMs,
    completed: completed,
    updatedAtUnix: updatedAtUnix,
  );

  @override
  Future<rust_api.DbProgress?> progressGet(String path, String mediaId) =>
      rust_api.dbProgressGet(path: path, mediaId: mediaId);

  @override
  Future<void> progressClear(String path, String mediaId) =>
      rust_api.dbProgressClear(path: path, mediaId: mediaId);

  @override
  Future<void> historyAdd(
    String path,
    String mediaId,
    int playedAtUnix,
    int limit,
  ) => rust_api.dbHistoryAdd(
    path: path,
    mediaId: mediaId,
    playedAtUnix: playedAtUnix,
    limit: limit,
  );

  @override
  Future<bool> favoriteToggle(String path, String mediaId, int nowUnix) =>
      rust_api.dbFavoriteToggle(path: path, mediaId: mediaId, nowUnix: nowUnix);

  @override
  Future<bool> favoriteIs(String path, String mediaId) =>
      rust_api.dbFavoriteIs(path: path, mediaId: mediaId);

  @override
  Future<void> playlistCreate(
    String path,
    String id,
    String name,
    int nowUnix,
  ) => rust_api.dbPlaylistCreate(
    path: path,
    id: id,
    name: name,
    nowUnix: nowUnix,
  );

  @override
  Future<void> playlistRename(
    String path,
    String id,
    String name,
    int nowUnix,
  ) => rust_api.dbPlaylistRename(
    path: path,
    id: id,
    name: name,
    nowUnix: nowUnix,
  );

  @override
  Future<void> playlistDelete(String path, String id) =>
      rust_api.dbPlaylistDelete(path: path, id: id);

  @override
  Future<void> playlistAddItems(
    String path,
    String playlistId,
    List<String> itemIds,
    List<String> mediaIds,
    int nowUnix,
  ) => rust_api.dbPlaylistAddItems(
    path: path,
    playlistId: playlistId,
    itemIds: itemIds,
    mediaIds: mediaIds,
    nowUnix: nowUnix,
  );

  @override
  Future<void> playlistRemoveItem(
    String path,
    String itemId,
    String playlistId,
    int nowUnix,
  ) => rust_api.dbPlaylistRemoveItem(
    path: path,
    itemId: itemId,
    playlistId: playlistId,
    nowUnix: nowUnix,
  );

  @override
  Future<bool> playlistReorder(
    String path,
    String playlistId,
    List<String> itemIds,
    int nowUnix,
  ) => rust_api.dbPlaylistReorder(
    path: path,
    playlistId: playlistId,
    itemIds: itemIds,
    nowUnix: nowUnix,
  );

  @override
  Future<void> mediaUpsert(String path, List<rust_api.DbMediaItem> items) =>
      rust_api.dbMediaUpsert(path: path, items: items);

  @override
  Future<int> mediaMarkMissing(
    String path,
    String libraryId,
    List<String> aliveIds,
    List<int> grantedKinds,
    int nowUnix,
  ) async {
    final int count = await rust_api.dbMediaMarkMissing(
      path: path,
      libraryId: libraryId,
      aliveIds: aliveIds,
      grantedKindsMask: _kindsMask(grantedKinds),
      nowUnix: nowUnix,
    );
    return count.toInt();
  }

  @override
  Future<void> mediaUpdateMetadata(
    String path,
    String id,
    String title,
    String? artist,
    String? album,
    String? genre,
    int? year,
    int? trackNo,
    int? discNo,
  ) => rust_api.dbMediaUpdateMetadata(
    path: path,
    id: id,
    title: title,
    artist: artist,
    album: album,
    genre: genre,
    year: year,
    trackNo: trackNo,
    discNo: discNo,
  );

  @override
  Future<void> mediaUpdateTags(
    String path,
    String id,
    String? title,
    String? album,
    String? artist,
    String? genre,
    int? year,
    int? trackNo,
    int durationMs,
  ) => rust_api.dbMediaUpdateTags(
    path: path,
    id: id,
    title: title,
    album: album,
    artist: artist,
    genre: genre,
    year: year,
    trackNo: trackNo,
    durationMs: durationMs,
  );

  @override
  Future<void> mediaDelete(String path, String id) =>
      rust_api.dbMediaDelete(path: path, id: id);

  @override
  Future<bool> mediaRenameSaf(
    String path,
    String oldId,
    String newId,
    String newPath,
    String? newDocId,
    String newTitle,
  ) => rust_api.dbMediaRenameSaf(
    path: path,
    oldId: oldId,
    newId: newId,
    newPath: newPath,
    newDocId: newDocId,
    newTitle: newTitle,
  );

  @override
  Future<void> mediaRenameDevice(
    String path,
    String id,
    String newPath,
    String newTitle,
  ) => rust_api.dbMediaRenameDevice(
    path: path,
    id: id,
    newPath: newPath,
    newTitle: newTitle,
  );

  @override
  Future<void> sourceUpdateTree(
    String path,
    String sourceId,
    String treeUri,
    String optionsJson,
  ) => rust_api.dbSourceUpdateTree(
    path: path,
    sourceId: sourceId,
    treeUri: treeUri,
    optionsJson: optionsJson,
  );

  @override
  Future<rust_api.DbLibraryRef> addLocalFolder(
    String path,
    String sourceId,
    String libraryId,
    String name,
    String treeUri,
    String optionsJson,
    int nowUnix,
  ) => rust_api.dbAddLocalFolder(
    path: path,
    sourceId: sourceId,
    libraryId: libraryId,
    name: name,
    treeUri: treeUri,
    optionsJson: optionsJson,
    nowUnix: nowUnix,
  );

  @override
  Future<int> libraryUpdateStats(
    String path,
    String libraryId,
    int nowUnix,
  ) async {
    final int count = await rust_api.dbLibraryUpdateStats(
      path: path,
      libraryId: libraryId,
      nowUnix: nowUnix,
    );
    return count.toInt();
  }

  @override
  Future<void> ensureDeviceLibrary(String path, int nowUnix) =>
      rust_api.dbEnsureDeviceLibrary(path: path, nowUnix: nowUnix);

  @override
  Future<int> discoverSync(
    String path,
    List<rust_api.DbMediaItem> items,
    List<String> legacyIds,
    List<int> grantedKinds,
    int nowUnix,
  ) async {
    final int count = await rust_api.dbDiscoverSync(
      path: path,
      items: items,
      legacyIds: legacyIds,
      grantedKindsMask: _kindsMask(grantedKinds),
      nowUnix: nowUnix,
    );
    return count.toInt();
  }
}
