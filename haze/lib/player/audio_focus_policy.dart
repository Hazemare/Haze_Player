/// 音频焦点/耳机拔出策略（纯逻辑）。
///
/// - 耳机拔出（becoming noisy）：立即暂停，不自动恢复。
/// - 焦点被抢（来电/其他应用）：暂停；焦点回来且之前在播 → 恢复。
/// - duck（导航提示等）：不暂停（mpv 音量由系统 duck 处理的 ROM
///   行为不一，宁可保持播放也不误停）。
enum AudioFocusAction { none, pause, resume }

AudioFocusAction audioFocusAction({
  required bool interruptionBegin,
  required bool isDuck,
  required bool wasPlayingBeforeInterruption,
}) {
  if (isDuck) return AudioFocusAction.none;
  if (interruptionBegin) return AudioFocusAction.pause;
  return wasPlayingBeforeInterruption
      ? AudioFocusAction.resume
      : AudioFocusAction.none;
}
