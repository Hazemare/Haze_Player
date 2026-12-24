/// 画中画（PiP）的纯决策：宽高比钳制。
///
/// Android PiP 对宽高比有硬限制：必须在 0.41841（约 1:2.39）到
/// 2.390（约 2.39:1）之间，超出 `setAspectRatio` 直接抛
/// IllegalArgumentException。超宽/超高视频（21:9 影院、9:16 竖屏
/// 录屏）进 PiP 前必须先钳到区间内，窗口比例与画面不完全一致
/// 时系统会留黑边，这是平台行为不是 bug。
library;

/// PiP 允许的最小宽高比（宽/高），略收一点留安全余量。
const double pipMinAspect = 0.42;

/// PiP 允许的最大宽高比（宽/高），略收一点留安全余量。
const double pipMaxAspect = 2.39;

/// 把视频尺寸换算成 PiP 宽高比（分子, 分母）整数对。
///
/// 尺寸未知（0 或负数，标签没读到宽高）回退 16:9——视频最常见比例，
/// 进 PiP 后画面 contain 显示不会变形，只是窗口比例可能不贴。
/// 分母固定 1000 缩放：Rational 精度足够，又不会溢出。
(int, int) pipAspectRatio(int width, int height) {
  if (width <= 0 || height <= 0) return (16, 9);
  final double aspect = (width / height).clamp(pipMinAspect, pipMaxAspect);
  return ((aspect * 1000).round(), 1000);
}

/// 是否应该为当前条目提供 PiP：只有视频、且正在播放页。
/// 音频进 PiP 没有画面，系统也会把窗口当成黑块，不提供入口。
bool pipEligible({required bool isVideo, required bool inPlayerPage}) =>
    isVideo && inPlayerPage;
