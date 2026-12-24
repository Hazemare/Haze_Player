/// AB 循环（纯逻辑）：依次设 A 点、设 B 点，到 B 自动跳回 A，
/// 再点一次清除。B 必须在 A 之后至少 1 秒，否则视为误触重新设 A。
class AbLoop {
  const AbLoop({this.a, this.b});

  final Duration? a;
  final Duration? b;

  bool get isActive => a != null && b != null;
  bool get awaitingB => a != null && b == null;

  String get label {
    if (isActive) return 'AB 循环 · 已开启';
    if (awaitingB) return 'AB 循环 · 再点设 B 点';
    return 'AB 循环';
  }

  /// 在 [position] 处推进状态机。
  AbLoop advance(Duration position) {
    if (isActive) return const AbLoop();
    if (a == null) return AbLoop(a: position);
    if (position <= a! + const Duration(seconds: 1)) return AbLoop(a: position);
    return AbLoop(a: a, b: position);
  }

  /// 当前位置是否应跳回 A（到达或越过 B）。
  bool shouldJumpBack(Duration position) => isActive && position >= b!;
}
