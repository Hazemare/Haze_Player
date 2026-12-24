import 'dart:convert';

/// 3D 环绕 + 每条音轨独立参数（纯函数/纯模型，主机单测覆盖）。
///
/// 实现走 mpv `af` 的 lavfi 图，与均衡器、频谱分析共用一条链
/// （统一管理在 equalizer.dart）：
///
/// - 声场拓宽：`extrastereo` 放大左右差信号；
/// - Haas 效应：`haas` 给左右耳不同微延迟 + 侧信号增益，
///   制造「声音在头外」的空间感；
/// - 旋转：`apulsator` 以旋转速度（全局或每音轨独立，
///   上限 [maxSurroundRotationHz] Hz）在左右耳之间摆动
///   声像（0 = 不转）。速度/左右/距离已按用户反馈去掉。
///
/// 这些滤镜不在上游预编译 libmpv 里，自编库已追加白名单
/// （见 docs/LIBMPV-BUILD.md）。旧库挂不上时 af 管理层会
/// 自动回退到不带环绕的链，不连累播放与均衡器。
///
/// 多音轨：mpv 同时只能解码一条音轨（`lavfi-complex` 多轨
/// 混音要接管整条音视频图，与现有网关/续播/字幕链冲突，
/// 成本与回归面过大，本期不做）。这里实现的是每条音轨
/// 独立保存旋转速度，切换音轨时自动应用。
///
/// 音效互斥：3D 环绕与均衡器预设（流行/人声/自定义等）
/// 只能同时开一种，选新的自动关旧的（设置层强制，
/// 见 settings.dart 的 setter）。

/// 旋转速度上限（Hz）：用户真机反馈 0.4 就够了，
/// 更快只会晕。全局与每音轨共用这一上限。
const double maxSurroundRotationHz = 0.4;

/// 全局旋转速度默认值（Hz）：10 秒一圈，缓转不晕。
const double defaultSurroundRotationHz = 0.1;

/// 一条音轨的独立音效参数。精简后只剩旋转速度：
/// 速度/左右/距离已按用户反馈去掉（旧存档里的 s/p/d
/// 键读时忽略，r 夹到 [maxSurroundRotationHz]）。
class TrackSoundParams {
  const TrackSoundParams({this.rotationHz});

  /// 该轨旋转速度 Hz；null = 跟随全局旋转速度，
  /// 0 = 该轨不转。范围 0～[maxSurroundRotationHz]。
  final double? rotationHz;

  bool get isDefault => rotationHz == null;

  TrackSoundParams copyWith({double? rotationHz, bool clearRotation = false}) {
    return TrackSoundParams(
      rotationHz: clearRotation
          ? null
          : (rotationHz ?? this.rotationHz)?.clamp(0.0, maxSurroundRotationHz),
    );
  }

  Map<String, double> toJson() => <String, double>{'r': ?rotationHz};

  static TrackSoundParams fromJson(Object? raw) {
    if (raw is! Map) return const TrackSoundParams();
    final Object? v = raw['r'];
    if (v is! num) return const TrackSoundParams();
    return TrackSoundParams(
      rotationHz: v.toDouble().clamp(0.0, maxSurroundRotationHz),
    );
  }
}

/// 每音轨参数的存储键：条目 id + 音轨 id。
/// 音轨 id 只在单个文件内稳定，必须带条目 id 防串。
String trackSoundKey(String entryId, String trackId) => '$entryId|$trackId';

/// 解析设置里存的 JSON map（键 → 参数）；坏数据回落空表。
Map<String, TrackSoundParams> parseTrackSoundParams(String? raw) {
  if (raw == null || raw.isEmpty) return <String, TrackSoundParams>{};
  try {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, TrackSoundParams>{};
    return <String, TrackSoundParams>{
      for (final MapEntry<dynamic, dynamic> e in decoded.entries)
        e.key.toString(): TrackSoundParams.fromJson(e.value),
    };
  } catch (_) {
    return <String, TrackSoundParams>{};
  }
}

/// 编码回 JSON；默认参数不落盘，表保持干净。
String encodeTrackSoundParams(Map<String, TrackSoundParams> map) {
  return jsonEncode(<String, Map<String, double>>{
    for (final MapEntry<String, TrackSoundParams> e in map.entries)
      if (!e.value.isDefault) e.key: e.value.toJson(),
  });
}

/// 3D 环绕的滤镜片段（拼进主路，频谱分流之前）。
///
/// 音效互斥：环绕与均衡器预设只能同时开一种，[enabled]
/// 为假时整段为空（每音轨旋转也随环绕一起关，不单独生效）。
/// 强度 [intensity] 0..1 控制声场拓宽；旋转速度取音轨
/// 独立值，未设时跟随全局 [rotationHz]，上限
/// [maxSurroundRotationHz]。
List<String> surroundGraphParts({
  required bool enabled,
  required double intensity,
  double rotationHz = defaultSurroundRotationHz,
  TrackSoundParams track = const TrackSoundParams(),
}) {
  if (!enabled) return const <String>[];
  final double k = intensity.clamp(0.0, 1.0);
  final double rotation = (track.rotationHz ?? rotationHz).clamp(
    0.0,
    maxSurroundRotationHz,
  );
  final List<String> parts = <String>[
    // 统一立体声：单声道升双声道、多声道降混，后面的
    // extrastereo/haas/apulsator 才有确定的左右耳语义。
    'aresample=out_chlayout=stereo',
  ];
  if (k > 0) {
    // extrastereo m：1 = 原样，越大声场越宽；强度满档 2.6。
    parts.add('extrastereo=m=${_n(1 + 1.6 * k)}:c=1');
    // haas：侧增益随强度，左右延迟差制造头外感。
    parts.add(
      'haas=side_gain=${_n(1 + 0.9 * k)}'
      ':left_delay=${_n(1.6 + 1.2 * k)}'
      ':right_delay=${_n(2.3 + 1.2 * k)}',
    );
  }
  if (rotation > 0) {
    // apulsator 左右反相摆动声像 = 声源绕头旋转。
    parts.add('apulsator=hz=${_n(rotation)}:amount=0.85:mode=sine');
  }
  return parts;
}

/// 数字格式化：去尾零，滤镜串干净可读、单测可断言。
String _n(double v) {
  final String s = v.toStringAsFixed(3);
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
