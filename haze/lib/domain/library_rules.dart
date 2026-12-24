/// 收藏/播放列表纯规则的 Dart 实现。
///
/// 与 Rust `haze-core::library_rules` 同语义：运行路径优先走 Rust
/// （见 RustCore），开关关闭/初始化失败时用这里的回退实现。
/// 两边单测锁定同一组向量。
library;

import 'enums.dart';

/// 收藏切换后的新状态。
bool toggleFavoriteDart(bool currentlyFavorite) => !currentlyFavorite;

/// 播放列表重排校验：新顺序必须是原条目 id 的一个排列，
/// 否则拒绝（防传错导致条目丢失/重复）。
bool isValidReorderDart(List<String> existingIds, List<String> newOrder) {
  if (existingIds.length != newOrder.length) return false;
  final List<String> a = List<String>.of(existingIds)..sort();
  final List<String> b = List<String>.of(newOrder)..sort();
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 播放队列规范化（低危 bug 19）：传入队列不含当前条目时，
/// 把条目插到队首、index=0——此前 index 硬设 0 但 current 是
/// 队列外条目，next() 会跳过 queue[0]。
/// 队列含条目时原样返回并定位其下标；未传队列则单条成队。
({List<T> queue, int index}) normalizePlayQueue<T>(
  T entry,
  List<T>? queue,
  String Function(T item) idOf,
) {
  if (queue == null || queue.isEmpty) {
    return (queue: <T>[entry], index: 0);
  }
  final int index = queue.indexWhere((T e) => idOf(e) == idOf(entry));
  if (index >= 0) return (queue: queue, index: index);
  return (queue: <T>[entry, ...queue], index: 0);
}

/// 手动切歌目标下标（上一首/下一首按钮、通知栏、耳机线控）。
///
/// 与自动播完的推进不同：手动切歌在队首/队尾绕回另一端
/// （第一首按上一首 → 最后一首，最后一首按下一首 → 第一首），
/// 顺序/单曲/列表循环都如此——用户明确按了键，就该有歌切。
/// 自动播完仍按循环模式走（顺序到队尾停、单曲重放），
/// 不走这里。随机模式抽一个不同于当前的（[shufflePick]
/// 为调用方注入的 [0, length-1) 随机数）。队列 ≤1 条返回 null。
int? manualNextIndex({
  required int length,
  required int current,
  required LoopMode mode,
  int shufflePick = 0,
}) {
  if (length <= 1) return null;
  final int cur = current.clamp(0, length - 1);
  if (mode == LoopMode.shuffle) {
    final int pick = shufflePick % (length - 1);
    return pick >= cur ? pick + 1 : pick;
  }
  return (cur + 1) % length;
}

/// 手动「上一首」目标下标，语义同 [manualNextIndex]（绕回队尾）。
int? manualPreviousIndex({
  required int length,
  required int current,
  required LoopMode mode,
  int shufflePick = 0,
}) {
  if (length <= 1) return null;
  final int cur = current.clamp(0, length - 1);
  if (mode == LoopMode.shuffle) {
    final int pick = shufflePick % (length - 1);
    return pick >= cur ? pick + 1 : pick;
  }
  return (cur - 1 + length) % length;
}
