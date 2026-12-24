import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/enums.dart';

part 'database.g.dart';

/// 媒体来源（一个 NAS、一个本地目录树、一台 DLNA 服务器）。
///
/// 凭据本身不进数据库：`secretRef` 只是 [FlutterSecureStorage] 里的键，
/// 这样备份数据库或误传日志时不会把 NAS 密码带出去。
class Sources extends Table {
  TextColumn get id => text()();
  IntColumn get kind => intEnum<SourceKind>()();
  TextColumn get name => text()();
  TextColumn get endpoint => text().nullable()();
  TextColumn get username => text().nullable()();
  TextColumn get secretRef => text().nullable()();
  TextColumn get optionsJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

/// 挂到来源上的一个具体目录。同一个 NAS 可以挂多个目录成多个库。
class Libraries extends Table {
  TextColumn get id => text()();
  TextColumn get sourceId => text().references(Sources, #id, onDelete: KeyAction.cascade)();
  TextColumn get rootPath => text()();
  TextColumn get displayName => text()();
  BoolColumn get visible => boolean().withDefault(const Constant(true))();
  DateTimeColumn get lastScanAt => dateTime().nullable()();
  IntColumn get itemCount => integer().withDefault(const Constant(0))();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => <Set<Column<Object>>>[
        <Column<Object>>{sourceId, rootPath},
      ];
}

/// 一个媒体文件。视频与音频共用，用 [kind] 区分。
///
/// [fingerprint] 是 `size + mtime + path` 的摘要，用于扫描时判断"同一个文件"，
/// 避免重命名之外的重复入库；[missingAt] 标记扫描后消失的文件——不删除记录，
/// 否则播放进度和播放列表引用会一起断掉。
class MediaItems extends Table {
  TextColumn get id => text()();
  TextColumn get libraryId => text().references(Libraries, #id, onDelete: KeyAction.cascade)();
  TextColumn get path => text()();

  /// 本地 SAF 源的文档句柄。远程源为空。
  /// 与 [path] 分开存：path 是给人看的相对路径，docId 才是能真正打开的句柄。
  TextColumn get docId => text().nullable()();

  TextColumn get title => text()();
  IntColumn get kind => intEnum<MediaKind>()();
  TextColumn get ext => text()();
  IntColumn get size => integer()();
  IntColumn get mtimeMs => integer()();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  IntColumn get width => integer().withDefault(const Constant(0))();
  IntColumn get height => integer().withDefault(const Constant(0))();
  TextColumn get videoCodec => text().nullable()();
  TextColumn get audioCodec => text().nullable()();

  // 音乐标签
  TextColumn get album => text().nullable()();
  TextColumn get artist => text().nullable()();
  IntColumn get trackNo => integer().nullable()();
  IntColumn get discNo => integer().nullable()();
  IntColumn get year => integer().nullable()();
  TextColumn get genre => text().nullable()();

  TextColumn get posterPath => text().nullable()();
  TextColumn get fingerprint => text()();
  DateTimeColumn get addedAt => dateTime()();
  DateTimeColumn get missingAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => <Set<Column<Object>>>[
        <Column<Object>>{libraryId, path},
      ];
}

/// 单条媒体的播放进度。与 [MediaItems] 分表是因为写入频率差两个数量级。
class ProgressEntries extends Table {
  TextColumn get mediaId => text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get positionMs => integer()();
  IntColumn get durationMs => integer()();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{mediaId};
}

/// 用户自建的播放列表。多个列表互相独立，可混合视频与音频。
class Playlists extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get note => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

/// 播放列表条目。
///
/// 主键用独立的 [id] 而不是 `(playlistId, mediaId)`：同一首歌可以在一张列表里
/// 出现两次，这在"排队播放"场景是合理需求。排序靠 [position]，重排时整体重写。
class PlaylistItems extends Table {
  TextColumn get id => text()();
  TextColumn get playlistId => text().references(Playlists, #id, onDelete: KeyAction.cascade)();
  TextColumn get mediaId => text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  DateTimeColumn get addedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

/// 收藏 / 星标。
class Favorites extends Table {
  TextColumn get mediaId => text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get addedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{mediaId};
}

/// 播放历史，用于"最近播放"。
class HistoryEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get mediaId => text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get playedAt => dateTime()();
}

@DriftDatabase(
  tables: <Type>[
    Sources,
    Libraries,
    MediaItems,
    ProgressEntries,
    Playlists,
    PlaylistItems,
    Favorites,
    HistoryEntries,
  ],
)
class HazeDatabase extends _$HazeDatabase {
  HazeDatabase(super.e);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_media_library_kind ON media_items(library_id, kind)',
        );
        await customStatement('CREATE INDEX IF NOT EXISTS idx_media_title ON media_items(title)');
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_media_missing ON media_items(missing_at)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_progress_updated ON progress_entries(updated_at DESC)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_history_played ON history_entries(played_at DESC)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_playlist_items_pos ON playlist_items(playlist_id, position)',
        );
      },
      beforeOpen: (OpeningDetails details) async {
        // SQLite 默认不启用外键，删除库/列表时要靠它级联清理子表。
        await customStatement('PRAGMA foreign_keys = ON');
        // 与 Rust haze-db 共存同一文件时（阶段4 实验开关），写锁
        // 竞争等 5 秒而不是立刻 SQLITE_BUSY。
        await customStatement('PRAGMA busy_timeout = 5000');
      },
    );
  }
}

/// 数据库文件放在应用私有目录，卸载即清；不进用户可见的沙盒目录，
/// 避免与用户自己的媒体文件混在一起。
/// drift 与 Rust haze-db 共用的数据库文件名（同一文件）。
const String hazeDatabaseFileName = 'haze.sqlite';

/// 数据库文件本体。Rust repo 切换（阶段4）打开的也是这个文件，
/// 路径只在这里定义一份，避免两边写到不同文件。
Future<File> hazeDatabaseFile() async {
  final Directory dir = await getApplicationDocumentsDirectory();
  return File(p.join(dir.path, hazeDatabaseFileName));
}

QueryExecutor openHazeDatabase() {
  return LazyDatabase(() async {
    return NativeDatabase.createInBackground(await hazeDatabaseFile());
  });
}
