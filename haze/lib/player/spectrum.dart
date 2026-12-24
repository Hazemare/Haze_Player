import 'dart:math' as math;

/// 真频谱：mpv `af` 里一条 lavfi 分流分析图 + 日志行解析。
///
/// **原理。** 主路直通（听到的声音不变），侧路把同一份音频降混单声道、
/// 重采样到 48 kHz、定帧 3072 样本（≈64 ms，15.6 帧/秒），再分 16 路
/// 各过一个倍频程带通 + astats，ametadata 把每段 RMS 电平打进 mpv 日志，
/// Dart 解析 `stream.log` 组装成 16 段电平驱动波浪动效。
/// 侧路以 anullsink 终结，不回主路、不影响音质与延迟。
///
/// **为什么走日志。** 侧路帧的元数据不会出现在主路帧上，
/// `af-metadata` 轮询读不到分频段值；ametadata print + 日志解析是
/// 已验证的同类方案。代价是要开 `msg-level=ffmpeg=v`（见 equalizer.dart
/// 的统一 af 管理），且每帧 16 段 × 2 行（frame 头 + RMS 行）≈ 500 行/秒
/// 日志——所以只在播放页非经典样式可见时挂图，离开即摘。
///
/// **频段标识靠滤镜实例名，不靠序号。** 每段的 ametadata 命名为
/// `ametadata@hz<段号>`，日志行自带段号。未命名时日志是
/// `Parsed_ametadata_<序号>`，序号随均衡器段数、自动插入的重采样滤镜
/// 漂移，靠它推段号迟早错位；解析器仍兼容那种行（需调用方给基准序号），
/// 仅作兜底与单测样本。
///
/// 本文件是纯函数 + 纯状态机，不 import media_kit / Flutter，
/// 主机单测可直接覆盖。挂图/摘图与均衡器的合并在 equalizer.dart。

/// 16 个频段的中心频率（Hz），对数间隔约 2/3 倍频程，40 Hz～16 kHz。
const List<int> spectrumBands = <int>[
  40,
  63,
  100,
  160,
  250,
  400,
  630,
  1000,
  1600,
  2500,
  4000,
  6300,
  8000,
  10000,
  12500,
  16000,
];

/// 侧路统一重采样率。固定 48 kHz 有两个理由：16 kHz 带通在低采样率
/// 文件（32 kHz 以下）上会越过奈奎斯特让整图构建失败；帧率也与
/// 源采样率解耦，节流计算恒定。
const int spectrumSampleRate = 48000;

/// 侧路定帧样本数。3072 / 48000 ≈ 64 ms ≈ 15.6 帧/秒：
/// 动效有 ticker 平滑插值，这个帧率足够；再快只是多烧日志通道。
const int spectrumFrameSamples = 3072;

/// 频谱帧率（帧/秒），由上面两个常量派生。
const double spectrumFps = spectrumSampleRate / spectrumFrameSamples;

/// 组装器最短发射间隔。图本身 15.6 Hz，这里再兜一层 20 Hz 上限：
/// seek / 切歌瞬间侧路可能攒帧连发，不让 UI 跟着抖。
const Duration spectrumMinEmitInterval = Duration(milliseconds: 50);

/// 把均衡器段（可为空）与频谱分析段拼成一条完整的 lavfi 图（不含
/// `lavfi=[...]` 外壳）。[equalizerParts] 是 equalizer.dart 拼好的
/// `equalizer=...` 片段列表，空表示均衡器关。
///
/// 图形结构（`[in]`/`[out]` 是 mpv lavfi 的未命名输入/输出垫）：
/// ```
/// [in] 均衡器段…,asplit=2[main][side];[main]anull [out]
/// [side]aresample=48k单声道,asetnsamples=3072,asplit=16[b0]…[b15]
/// [bN]bandpass,astats,ametadata@hzN=print,anullsink   （×16）
/// ```
/// 均衡器在分流**之前**：频谱看到的是均衡后的声音，与听到的一致。
/// 主路只有一级 anull 直通，不加延迟、不改采样格式。
String spectrumGraph(List<String> equalizerParts) {
  final StringBuffer g = StringBuffer();
  if (equalizerParts.isNotEmpty) {
    g.write(equalizerParts.join(','));
    g.write(',');
  }
  g.write('asplit=2[main][side];[main]anull;');
  // aresample 一步完成单声道降混 + 48 kHz：比 pan 更稳（pan 写死 c1
  // 在单声道源上会构建失败），多声道源也由 swresample 正确降混。
  g.write(
    '[side]aresample=$spectrumSampleRate:out_chlayout=mono,'
    'asetnsamples=n=$spectrumFrameSamples,'
    'asplit=${spectrumBands.length}',
  );
  for (int i = 0; i < spectrumBands.length; i++) {
    g.write('[b$i]');
  }
  for (int i = 0; i < spectrumBands.length; i++) {
    // width_type=o:width=0.67 ≈ 2/3 倍频程，与段间隔对齐，相邻段
    // 刚好衔接不重叠太多。astats 只测 RMS_level 一项（measure_overall
    // 关掉省一半计算），reset=1 让每帧电平只算本帧、不累计。
    g.write(
      ';[b$i]bandpass=f=${spectrumBands[i]}:width_type=o:width=0.67,'
      'astats=metadata=1:reset=1:measure_perchannel=RMS_level:measure_overall=none,'
      'ametadata@hz$i=mode=print:key=lavfi.astats.1.RMS_level,'
      'anullsink',
    );
  }
  return g.toString();
}

/// RMS dB → 动效电平 0..1。
///
/// 映射区间 -50 dB～-10 dB、1.15 次幂。旧区间 -58～-8 + 0.8 次幂
/// 把常见电平压在 0.47～0.79 的窄带里（-40 dB→0.47、-20 dB→0.79），
/// 鼓点与安静段只差三成，肉眼看不出跟歌曲匹配（真机反馈）。
/// 新映射拉开对比：-40 dB→0.20、-30 dB→0.50、-20 dB→0.76、
/// -15 dB→0.88。整体偏安静的歌由 [SpectrumDynamics] 自适应增益补。
/// -inf（静音）与 NaN 一律 0。
double spectrumDbToLevel(double db) {
  if (db.isNaN || db == double.negativeInfinity) return 0;
  final double t = ((db + 50) / 40).clamp(0.0, 1.0);
  return math.pow(t, 1.15).toDouble();
}

/// 自适应增益：按最近几秒的峰值包络归一化，让安静的歌也有
/// 明显起伏、响亮的歌不糊成一片。
///
/// 峰值包络快攻（新峰值立即跟上）慢放（约 3.5 秒时间常数衰减），
/// 地板 0.38 防静音段把噪声放大成满格；增益上限 2.4。
/// 显示电平再扣 0.06 噪声门并做 1.1 次幂对比扩张。
/// 纯状态机，时间以帧间隔秒数传入，主机单测锁定。
class SpectrumDynamics {
  double _peak = 0.55;

  /// 当前峰值包络（诊断/单测用）。
  double get peak => _peak;

  List<double> process(List<double> frame, double dtSeconds) {
    if (frame.isEmpty) return frame;
    double frameMax = 0;
    for (final double v in frame) {
      if (v > frameMax) frameMax = v;
    }
    final double decayed = _peak * math.exp(-dtSeconds.clamp(0.0, 1.0) / 3.5);
    _peak = math.max(frameMax, math.max(decayed, 0.38));
    final double gain = (1.0 / _peak).clamp(1.0, 2.4);
    return <double>[
      for (final double v in frame)
        math
            .pow(((v * gain - 0.06) / 0.94).clamp(0.0, 1.0), 1.1)
            .toDouble(),
    ];
  }

  void reset() => _peak = 0.55;
}

/// 一行日志里解析出的一段电平。
class SpectrumSample {
  const SpectrumSample({
    required this.band,
    required this.db,
    required this.level,
  });

  /// 频段下标 0..15，与 [spectrumBands] 对齐。
  final int band;

  /// astats 报的 RMS 电平（dBFS），静音为 -inf。
  final double db;

  /// [spectrumDbToLevel] 映射后的 0..1 电平。
  final double level;
}

final RegExp _namedInstance = RegExp(r'ametadata@hz(\d+)');
final RegExp _parsedInstance = RegExp(r'Parsed_ametadata_(\d+)');
final RegExp _rmsValue = RegExp(
  r'lavfi\.astats\.(?:1|Overall)\.RMS_level=(-?inf|-?\d+(?:\.\d+)?)',
  caseSensitive: false,
);

/// 解析一行 mpv 日志，命中频谱电平行返回 [SpectrumSample]，否则 null。
///
/// [prefix] / [text] 是 media_kit `PlayerLog` 的两个字段：ffmpeg 日志
/// 在 mpv 里 prefix 为 `ffmpeg`，text 形如
/// `[ametadata@hz3 @ 0x…] lavfi.astats.1.RMS_level=-21.188595`。
/// 两个字段拼起来匹配，不假设段号在哪一边（不同 mpv 版本转发格式
/// 略有差异）。ametadata 每帧还打一行 `frame:N pts:…` 头，没有
/// RMS 值，这里自然返回 null。
///
/// [parsedBaseIndex]：兼容未命名实例的 `Parsed_ametadata_<序号>` 行时
/// 第 0 段 ametadata 的序号（每段 4 个滤镜：bandpass/astats/
/// ametadata/anullsink，序号步进 4）。不给则那种行不认——序号会随
/// 图形漂移，宁可不认也不能认错段。
SpectrumSample? parseSpectrumLogLine(
  String prefix,
  String text, {
  int? parsedBaseIndex,
}) {
  final RegExpMatch? rms = _rmsValue.firstMatch(text);
  if (rms == null) return null;
  final String both = '$prefix $text';
  int? band;
  final RegExpMatch? named = _namedInstance.firstMatch(both);
  if (named != null) {
    band = int.parse(named.group(1)!);
  } else if (parsedBaseIndex != null) {
    final RegExpMatch? parsed = _parsedInstance.firstMatch(both);
    if (parsed != null) {
      final int delta = int.parse(parsed.group(1)!) - parsedBaseIndex;
      if (delta >= 0 && delta % 4 == 0) band = delta ~/ 4;
    }
  }
  if (band == null || band < 0 || band >= spectrumBands.length) return null;
  final String raw = rms.group(1)!.toLowerCase();
  final double db = raw.contains('inf')
      ? (raw.startsWith('-') ? double.negativeInfinity : double.infinity)
      : double.parse(raw);
  return SpectrumSample(band: band, db: db, level: spectrumDbToLevel(db));
}

/// 把逐段到达的 [SpectrumSample] 组装成整帧 16 段电平。
///
/// 日志里每帧 16 段按段号顺序到达。组装规则：
/// - 收齐 16 段 → 发射一帧；
/// - 新帧的低段号先到（上一帧缺段，如切歌/seek 时侧路丢帧）→
///   先把上一帧按缺段规则补齐发射，再开新帧；
/// - 缺段用上一帧同段电平 ×0.85 衰减补（首帧缺段补 0），
///   不让某一柱突然跳零；
/// - 发射节流到 [spectrumMinEmitInterval]：间隔内收齐的帧不丢弃、
///   留作待发，下一段样本到达且间隔已满时补发最新帧。
///
/// 时间由调用方以毫秒传入（[add] 的 nowMs），纯状态机可单测。
class SpectrumAssembler {
  final List<double> _current = List<double>.filled(spectrumBands.length, 0);
  final Set<int> _seen = <int>{};
  List<double> _lastEmitted = List<double>.filled(spectrumBands.length, 0);
  List<double>? _pending;
  int? _lastEmitMs;

  /// 喂一段样本；有整帧可发时返回 16 段电平（新列表），否则 null。
  List<double>? add(SpectrumSample sample, int nowMs) {
    // 段号回绕且本帧已有内容 = 新帧开始，上一帧先补齐待发。
    if (_seen.isNotEmpty && _seen.contains(sample.band)) {
      _finishFrame();
    }
    _current[sample.band] = sample.level;
    _seen.add(sample.band);
    if (_seen.length == spectrumBands.length) {
      _finishFrame();
    }
    return _tryEmit(nowMs);
  }

  /// 把正在组装的帧补齐缺段、转入待发（覆盖更旧的待发帧）。
  void _finishFrame() {
    if (_seen.isEmpty) return;
    final List<double> frame = List<double>.generate(
      spectrumBands.length,
      (int i) => _seen.contains(i) ? _current[i] : _lastEmitted[i] * 0.85,
    );
    _pending = frame;
    _seen.clear();
  }

  List<double>? _tryEmit(int nowMs) {
    final List<double>? pending = _pending;
    if (pending == null) return null;
    final int? last = _lastEmitMs;
    if (last != null && nowMs - last < spectrumMinEmitInterval.inMilliseconds) {
      return null;
    }
    _pending = null;
    _lastEmitMs = nowMs;
    _lastEmitted = pending;
    return List<double>.of(pending);
  }

  /// 切歌 / 摘图时清状态，旧歌的电平不串到新歌。
  void reset() {
    _seen.clear();
    _pending = null;
    _lastEmitMs = null;
    _lastEmitted = List<double>.filled(spectrumBands.length, 0);
    for (int i = 0; i < _current.length; i++) {
      _current[i] = 0;
    }
  }
}

/// 把 16 段电平按归一化位置 [t]（0=最低频，1=最高频）插值取电平。
///
/// 动效各样式的采样点数与频段数不同（柱 28、环 44、光环 20…），
/// 统一经这里映射；[levels] 长度不足 16 时按现有长度插值，空返回 0。
double spectrumLevelAt(List<double> levels, double t) {
  if (levels.isEmpty) return 0;
  if (levels.length == 1) return levels.first.clamp(0.0, 1.0);
  final double pos = t.clamp(0.0, 1.0) * (levels.length - 1);
  final int lo = pos.floor();
  final int hi = math.min(lo + 1, levels.length - 1);
  final double frac = pos - lo;
  return (levels[lo] * (1 - frac) + levels[hi] * frac).clamp(0.0, 1.0);
}
