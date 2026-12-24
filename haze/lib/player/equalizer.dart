import 'package:flutter/foundation.dart' show debugPrint, immutable;
import 'package:media_kit/media_kit.dart';

import 'sound_effects.dart';
import 'spectrum.dart';

/// 均衡器的 10 个频段中心频率（Hz）。
///
/// 表头这一段选的是"标准 10 段图示均衡器"的分法：低频 31/62 管轰鸣，
/// 125～500 管人声胸腔，1k～4k 管齿音与存在感，8k/16k 管空气感。
const List<int> equalizerBands = <int>[
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// 「关」的 id。设置里存的默认值就是它。
const String equalizerOffId = 'off';

/// 「自定义」的 id。
///
/// 它**不在** [equalizerPresets] 里：那条曲线是用户自己调的，存在设置里
/// （`settings.equalizerCustomGains`），要用的时候按 id 现场拼一个 [EqualizerPreset]。
/// 所以这里只需要一个稳定的 id，不能写成常量预设。
const String equalizerCustomId = 'custom';

/// 「自定义」的文案。预设表里那一行、标题行那颗按钮、自定义预设的 label 共用它，
/// 免得同一件事在三处各写一遍中文、改文案时漏掉一处。
const String equalizerCustomLabel = '自定义';

/// 自定义增益的档数上下限（dB）。滑杆就在这个区间里每档 1 dB。
const int equalizerMinGainDb = -12;
const int equalizerMaxGainDb = 12;

/// 把一个增益档夹进 [equalizerMinGainDb]～[equalizerMaxGainDb]。
///
/// 存下来的值可能来自旧版本、也可能被人手改过配置文件，滑杆不能直接吃越界的数。
int clampEqualizerGain(int db) {
  if (db < equalizerMinGainDb) return equalizerMinGainDb;
  if (db > equalizerMaxGainDb) return equalizerMaxGainDb;
  return db;
}

/// 频段在界面上的写法：1 kHz 以上按 kHz 写（1k / 2k / … / 16k），其余写原值。
String equalizerBandLabel(int hz) =>
    hz >= 1000 ? '${hz ~/ 1000} kHz' : '$hz Hz';

/// 一个均衡器预设：10 段增益（dB）。
@immutable
class EqualizerPreset {
  const EqualizerPreset({
    required this.id,
    required this.label,
    required this.gains,
  });

  /// 持久化用的稳定标识（**不要**用中文 label 存：文案会改，id 不改）。
  final String id;

  /// 弹层里显示的文案。
  final String label;

  /// 各段增益，单位 dB，范围 -12～+12；下标与 [equalizerBands] 对齐。
  final List<double> gains;
}

/// 全部预设。第一个是「关」，其余按"常用的排前面"。
const List<EqualizerPreset> equalizerPresets = <EqualizerPreset>[
  EqualizerPreset(
    id: equalizerOffId,
    label: '关',
    gains: <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  ),
  EqualizerPreset(
    id: 'pop',
    label: '流行',
    gains: <double>[1, 2, 3, 3, 2, 0, 1, 2, 2, 1],
  ),
  EqualizerPreset(
    id: 'rock',
    label: '摇滚',
    gains: <double>[4, 3, 2, 0, -1, 0, 2, 3, 4, 4],
  ),
  EqualizerPreset(
    id: 'jazz',
    label: '爵士',
    gains: <double>[3, 2, 1, 2, 0, -1, 0, 1, 2, 3],
  ),
  EqualizerPreset(
    id: 'classical',
    label: '古典',
    gains: <double>[3, 2, 1, 0, -1, -1, 0, 2, 3, 4],
  ),
  EqualizerPreset(
    id: 'vocal',
    label: '人声',
    gains: <double>[-2, -1, 0, 2, 4, 4, 3, 1, 0, -1],
  ),
  EqualizerPreset(
    id: 'bass',
    label: '低音增强',
    gains: <double>[6, 5, 4, 2, 0, 0, 0, -1, -2, -3],
  ),
];

/// 按 id 取预设。未知 id（旧版本存下的、或手改过配置文件）一律回落到「关」，
/// 不抛异常：设置里的一条脏数据不该让播放页打不开。
EqualizerPreset equalizerPresetById(String id) {
  for (final EqualizerPreset preset in equalizerPresets) {
    if (preset.id == id) return preset;
  }
  return equalizerPresets.first;
}

/// 把设置里的自定义增益拼成一个预设。
///
/// 缺项补 0、多项按 [equalizerBands] 截断：一条脏数据只影响它自己那一段，
/// 不会让整条滤镜链空掉，也不会多挂一段没有中心频率的滤波。
EqualizerPreset customEqualizerPreset(List<int> gains) {
  return EqualizerPreset(
    id: equalizerCustomId,
    label: equalizerCustomLabel,
    gains: <double>[
      for (int i = 0; i < equalizerBands.length; i++)
        clampEqualizerGain(i < gains.length ? gains[i] : 0).toDouble(),
    ],
  );
}

/// 按设置里存的 id 取出真正要挂的那一档。
///
/// 与 [equalizerPresetById] 的唯一区别：`custom` 那里要用设置里的曲线现场拼，
/// 不能回落到「关」——选着「自定义」却静音均衡，比不生效更难查。
EqualizerPreset equalizerPresetFor(
  String id, {
  List<int> customGains = const <int>[],
}) {
  if (id == equalizerCustomId) return customEqualizerPreset(customGains);
  return equalizerPresetById(id);
}

/// 把 10 段增益拼成一条 mpv `af` 值。
///
/// 整条链**必须是一个** `af` 值：mpv 的 `af` 语义是"音频滤镜串"，
/// 第二次写是整体替换而不是追加，所以 10 段只能串进同一个 `lavfi=[...]` 图里。
/// 外面的方括号不能省——没有它，mpv 会按逗号把 `lavfi` 的参数切开，
/// 结果只有第一段被挂上。
///
/// 全 0 的增益返回空串：写空串就是清空整条链（「关」与"自定义但一段都没抬"都走这里）。
/// 10 段增益拼成的滤镜片段列表（`equalizer=...` × 非零段数）。
///
/// 抽成片段而不是整串，是为了与频谱分析段拼进同一张 lavfi 图
/// （见 [combinedAfValue]）：`af` 只能写一条，均衡器与频谱必须
/// 共用这一条，谁都不能单独写、把对方冲掉。
List<String> equalizerGraphParts(List<double> gains) {
  final List<String> parts = <String>[];
  for (int i = 0; i < equalizerBands.length && i < gains.length; i++) {
    final double gain = gains[i];
    // 0 dB 的段直接不写进图里：多一级双二阶滤波只带来相位代价，听不出增益。
    if (gain == 0) continue;
    // width_type=o + width=1：一个倍频程的带宽，是图示均衡器的常用斜率。
    parts.add(
      'equalizer=f=${equalizerBands[i]}:width_type=o:width=1:g=${_db(gain)}',
    );
  }
  return parts;
}

String equalizerAfValue(List<double> gains) {
  final List<String> parts = equalizerGraphParts(gains);
  return parts.isEmpty ? '' : 'lavfi=[${parts.join(',')}]';
}

/// 均衡器 + 频谱分析合并后的一条 `af` 值（统一管理的唯一出口）。
///
/// [spectrum] 为真时整图是「均衡器段 → 分流 → 主路直通 + 侧路分析」
/// （图结构见 spectrum.dart 的 [spectrumGraph]）；为假时退化为
/// 纯均衡器（全 0 增益则空串清空）。方括号不能省，理由同上。
String combinedAfValue(
  List<double> gains, {
  required bool spectrum,
  List<String> surroundParts = const <String>[],
}) {
  final List<String> mainParts = <String>[
    ...equalizerGraphParts(gains),
    ...surroundParts,
  ];
  if (!spectrum) {
    return mainParts.isEmpty ? '' : 'lavfi=[${mainParts.join(',')}]';
  }
  return 'lavfi=[${spectrumGraph(mainParts)}]';
}

/// 3.0 → "3"、1.5 → "1.5"。mpv 认 "3.0"，但日志里那串滤镜干净一点更好读。
String _db(double gain) =>
    gain == gain.roundToDouble() ? gain.toInt().toString() : gain.toString();

/// `af` 统一管理状态：当前均衡器增益 + 频谱分析开关。
///
/// mpv 的 `af` 是整体替换语义，均衡器与频谱分析只能共用一条链，
/// 所以两者的状态都记在这里，任何一方的变更都重拼整条
/// [combinedAfValue] 一次写入——均衡器弹层改预设不会摘掉频谱图，
/// 播放页挂/摘频谱图也不会清掉均衡器。切歌 loadfile 后 af 被内核
/// 清掉，[reapplyStoredEqualizer] 按这里记的状态（含频谱开关）
/// 整条重挂。
List<double> _currentGains = List<double>.filled(equalizerBands.length, 0);
bool _spectrumEnabled = false;
bool _surroundEnabled = false;
double _surroundIntensity = 0.6;
double _surroundRotationHz = defaultSurroundRotationHz;
TrackSoundParams _trackParams = const TrackSoundParams();

/// af 写入串行链：挂图、摘图、改均衡器、切歌重挂可能并发触发，
/// 排队执行保证最后写入的是最新状态，不被先发的旧写入覆盖。
Future<bool> _afChainTail = Future<bool>.value(true);

/// 频谱分析当前是否挂着（播放页决定挂摘，见 [setSpectrumEnabled]）。
bool get spectrumEnabled => _spectrumEnabled;

/// 把当前状态（均衡器 + 频谱）整条写进 mpv。成功 true，失败 false（**不抛**）。
///
/// media_kit 没有暴露音频滤镜链，只有 [NativePlayer.setProperty] 这个
/// "官方留的口子"能写 `af`（空串即清空整条链）。但它不一定可用：
/// `Player.platform` 只在原生后端才是 [NativePlayer]，`setProperty`
/// 自身也可能抛（已 dispose、属性被内核换掉）。所有失败都吞成一条
/// 中文日志 + false，由调用方决定要不要提示——滤镜坏掉不该拖垮播放。
///
/// **还要回读一次 `af`。** `setProperty` 走 `mpv_set_property_string`，
/// 错误码 media_kit 直接丢掉：滤镜缺失（旧 libmpv 没有 astats 等）
/// 或参数被拒时既不抛也不返回值，只能写完读回来确认。回读不逐字
/// 比对（mpv 会规范化滤镜串），只认关键标记：均衡器段认 `equalizer`，
/// 频谱段认 `astats`。
///
/// **频谱图挂不上时自动回退纯均衡器。** 装饰动效绝不能连累听感：
/// 带频谱的整图被拒（旧库/图构建失败）时，把频谱开关关掉、只写
/// 均衡器段，并返回均衡器那次的结果；波浪侧拿不到真实电平会
/// 自动回退模拟律动。
Future<bool> _applyAfChain(Player player, {required String label}) {
  final Future<bool> run = _afChainTail.then(
    (_) => _applyAfChainNow(player, label: label),
  );
  _afChainTail = run;
  return run;
}

Future<bool> _applyAfChainNow(Player player, {required String label}) async {
  try {
    final PlatformPlayer? platform = player.platform;
    if (platform is! NativePlayer) {
      debugPrint('[af] 这个内核不支持音频滤镜（platform=${platform.runtimeType}）');
      return false;
    }
    if (_spectrumEnabled) {
      // ametadata 的电平在 ffmpeg verbose 日志里：先开 msg-level
      // 再挂图，否则图挂上也收不到电平。all=warn 压住其它模块，
      // 只放 ffmpeg=v（player_engine 侧还会过滤 verbose 行不打印）。
      await platform.setProperty('msg-level', 'all=warn,ffmpeg=v');
    }
    final List<String> surroundParts = surroundGraphParts(
      enabled: _surroundEnabled,
      intensity: _surroundIntensity,
      rotationHz: _surroundRotationHz,
      track: _trackParams,
    );
    final String af = combinedAfValue(
      _currentGains,
      spectrum: _spectrumEnabled,
      surroundParts: surroundParts,
    );
    await platform.setProperty('af', af);
    final String applied = await platform.getProperty('af');
    final bool eqWanted = equalizerGraphParts(_currentGains).isNotEmpty;
    final bool eqOk = !eqWanted || applied.contains('equalizer');
    final bool spectrumOk = !_spectrumEnabled || applied.contains('astats');
    // 环绕段标记：extrastereo/haas/apulsator 任一在回读里即算挂上。
    // 整图被拒时 af 回读为空/旧值，标记全缺 = 环绕没挂上。
    final bool surroundWanted = surroundParts.isNotEmpty;
    final bool surroundOk =
        !surroundWanted ||
        applied.contains('extrastereo') ||
        applied.contains('haas') ||
        applied.contains('apulsator');
    debugPrint(
      '[af] 应用「$label」spectrum=$_spectrumEnabled '
      'af长度=${af.length} 回读含equalizer=${applied.contains('equalizer')} '
      '含astats=${applied.contains('astats')}',
    );
    if (eqOk && spectrumOk && surroundOk) {
      if (!_spectrumEnabled) {
        // 摘图后把 ffmpeg verbose 关回去，日志量恢复常态。
        await platform.setProperty('msg-level', 'all=warn');
      }
      return true;
    }
    if (_spectrumEnabled && !spectrumOk) {
      debugPrint('[af] 频谱分析图被内核拒绝，回退纯均衡器（动效走模拟律动）');
      _spectrumEnabled = false;
      return await _applyAfChainNow(player, label: '$label·回退');
    }
    if (surroundWanted && !surroundOk) {
      // 旧 libmpv 没有环绕滤镜：关掉环绕段重挂，均衡器与
      // 频谱不受连累。
      debugPrint('[af] 环绕滤镜被内核拒绝，回退无环绕链');
      _surroundEnabled = false;
      _trackParams = const TrackSoundParams();
      return await _applyAfChainNow(player, label: '$label·回退');
    }
    return false;
  } catch (e) {
    debugPrint('[af] 音频滤镜设置失败：$e');
    return false;
  }
}

/// 把一组 10 段增益挂到 mpv 上（与频谱段合并写入，见 [_applyAfChain]）。
/// 成功返回 true，失败返回 false（**不抛**）。
Future<bool> applyEqualizerGains(
  Player player,
  List<double> gains, {
  String label = '自定义',
}) async {
  _currentGains = List<double>.of(gains);
  return _applyAfChain(player, label: label);
}

/// 把一个预设挂到 mpv 上（与自定义增益共用 [applyEqualizerGains]）。
Future<bool> applyEqualizerPreset(Player player, EqualizerPreset preset) =>
    applyEqualizerGains(player, preset.gains, label: preset.label);

/// 挂 / 摘频谱分析图。仅播放页非经典样式可见时挂，离开即摘：
/// 分析图每秒约 500 行日志 + 16 路带通，挂着不用纯属耗电。
///
/// 状态先记下再写入：播放页可能在切歌打开完成前就要求挂图，
/// 那时写进旧文件的 af 会被 loadfile 清掉，但状态已记，
/// [reapplyStoredEqualizer] 在打开后整条重挂，不丢。
Future<bool> setSpectrumEnabled(Player player, bool enabled) async {
  if (_spectrumEnabled == enabled) return true;
  _spectrumEnabled = enabled;
  return _applyAfChain(player, label: enabled ? '挂频谱图' : '摘频谱图');
}

/// 打开新文件后，按设置里记住的那一档重新挂一遍（频谱开关一并重挂）。
///
/// mpv 的 `af` 是"跟着当前文件走"的状态：loadfile 之后旧的滤镜链就没了，
/// 所以每开一条都要重设一次，否则均衡器只在第一次播放时有效。
/// 「自定义」的 10 段也是同一回事：它存在设置里，不一起传进来就会在换歌之后丢。
Future<void> reapplyStoredEqualizer(
  Player player,
  String presetId, {
  List<int> customGains = const <int>[],
}) async {
  _currentGains = List<double>.of(
    equalizerPresetFor(presetId, customGains: customGains).gains,
  );
  await _applyAfChain(player, label: '切歌重挂');
}

/// 设置 3D 环绕开关/强度/旋转速度（与频谱合并写入同一条 af；
/// 与均衡器预设互斥，调用方选环绕时须先把预设落回「关」）。
Future<bool> setSurround(
  Player player, {
  required bool enabled,
  required double intensity,
  double rotationHz = defaultSurroundRotationHz,
}) async {
  _surroundEnabled = enabled;
  _surroundIntensity = intensity.clamp(0.0, 1.0);
  _surroundRotationHz = rotationHz.clamp(0.0, maxSurroundRotationHz);
  return _applyAfChain(player, label: enabled ? '3D环绕开' : '3D环绕关');
}

/// 应用当前音轨的独立旋转速度（切换音轨/调参时调用）。
Future<bool> setTrackSoundParams(Player player, TrackSoundParams params) async {
  _trackParams = params;
  return _applyAfChain(player, label: '音轨旋转速度');
}

/// 切歌重挂时同步音效状态（不写 mpv，reapply 统一写）。
void storeSoundEffectState({
  required bool surroundEnabled,
  required double surroundIntensity,
  double surroundRotationHz = defaultSurroundRotationHz,
  required TrackSoundParams trackParams,
}) {
  _surroundEnabled = surroundEnabled;
  _surroundIntensity = surroundIntensity.clamp(0.0, 1.0);
  _surroundRotationHz = surroundRotationHz.clamp(0.0, maxSurroundRotationHz);
  _trackParams = trackParams;
}
