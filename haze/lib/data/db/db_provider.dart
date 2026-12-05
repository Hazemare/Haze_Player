import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database.dart';

/// 全局唯一的数据库实例。
///
/// [HazeDatabase] 自己管理连接池，重复创建会打开多次文件并锁冲突，
/// 所以这里只允许存在一个，随 ProviderScope 销毁时关闭。
final databaseProvider = Provider<HazeDatabase>((Ref ref) {
  final HazeDatabase db = HazeDatabase(openHazeDatabase());
  ref.onDispose(db.close);
  return db;
});
