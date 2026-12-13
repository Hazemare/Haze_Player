import 'package:flutter/foundation.dart' show debugPrint, immutable;
import 'package:media_kit/media_kit.dart';

/// 均衡器的 10 个频段中心频率（Hz）。
///
/// 表头这一段选的是"标准 10 段图示均衡器"的分法：低频 31/62 管轰鸣，
/// 125～500 管人声胸腔，1k～4k 管齿音与存在感，8k/16k 管空气感。
const List<int> equalizerBands = <int>[31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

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
String equalizerBandLabel(int hz) => hz >= 1000 ? '${hz ~/ 1000} kHz' : '$hz Hz';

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
EqualizerPreset equalizerPresetFor(String id, {List<int> customGains = const <int>[]}) {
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
String equalizerAfValue(List<double> gains) {
  final List<String> parts = <String>[];
  for (int i = 0; i < equalizerBands.length && i < gains.length; i++) {
    final double gain = gains[i];
    // 0 dB 的段直接不写进图里：多一级双二阶滤波只带来相位代价，听不出增益。
    if (gain == 0) continue;
    // width_type=o + width=1：一个倍频程的带宽，是图示均衡器的常用斜率。
    parts.add('equalizer=f=${equalizerBands[i]}:width_type=o:width=1:g=${_db(gain)}');
  }
  return parts.isEmpty ? '' : 'lavfi=[${parts.join(',')}]';
}

/// 3.0 → "3"、1.5 → "1.5"。mpv 认 "3.0"，但日志里那串滤镜干净一点更好读。
String _db(double gain) =>
    gain == gain.roundToDouble() ? gain.toInt().toString() : gain.toString();

/// 把一组 10 段增益挂到 mpv 上。成功返回 true，失败返回 false（**不抛**）。
///
/// 预设、自定义、换文件之后的重挂，**全都走这一条**：写 `af`、回读校验、
/// 把失败吞成日志，这三件事各写一遍早晚会漏一份，而漏掉的那份表现成
/// "看着开了却听不出变化"，最难查。
///
/// media_kit 没有暴露音频滤镜链，只有 [NativePlayer.setProperty] 这个"官方留的口子"
/// 能写 `af`（mpv 的音频滤镜属性，空串即清空整条链）。
///
/// 但它不一定可用：`Player.platform` 只在原生后端才是 [NativePlayer]
/// （Web 后端是另一个类），`setProperty` 自身也可能抛（已 dispose、属性被内核换掉）。
/// 所以这里把所有失败都吞成一条中文日志 + false，由调用方决定要不要提示用户——
/// 均衡器坏掉是耳朵的事，不该把播放一起拖垮。
///
/// **还要回读一次 `af`。** `setProperty` 走的是 `mpv_set_property_string`，
/// 它的错误码 media_kit 直接丢掉：内核里没有 libavfilter、或者滤镜参数被拒时，
/// 这里既不会抛也不会返回值，只能靠"写完读回来"才知道到底挂上没有。
/// 回读不逐字比对（mpv 会把滤镜串规范化），只认"里面有没有 equalizer"。
Future<bool> applyEqualizerGains(
  Player player,
  List<double> gains, {
  String label = '自定义',
}) async {
  final String af = equalizerAfValue(gains);
  try {
    final PlatformPlayer? platform = player.platform;
    if (platform is! NativePlayer) {
      debugPrint('[eq] 这个内核不支持均衡器（platform=${platform.runtimeType}）');
      return false;
    }
    await platform.setProperty('af', af);
    final String applied = await platform.getProperty('af');
    debugPrint('[eq] 应用「$label」af="$af" 回读="$applied"');
    // 关掉时 af 理应为空，不必校验（有些内核会回显原本的默认串）。
    if (af.isNotEmpty && !applied.contains('equalizer')) return false;
    return true;
  } catch (e) {
    debugPrint('[eq] 均衡器设置失败：$e');
    return false;
  }
}

/// 把一个预设挂到 mpv 上（与自定义增益共用 [applyEqualizerGains]）。
Future<bool> applyEqualizerPreset(Player player, EqualizerPreset preset) =>
    applyEqualizerGains(player, preset.gains, label: preset.label);

/// 打开新文件后，按设置里记住的那一档重新挂一遍。
///
/// mpv 的 `af` 是"跟着当前文件走"的状态：loadfile 之后旧的滤镜链就没了，
/// 所以每开一条都要重设一次，否则均衡器只在第一次播放时有效。
/// 「自定义」的 10 段也是同一回事：它存在设置里，不一起传进来就会在换歌之后丢。
Future<void> reapplyStoredEqualizer(
  Player player,
  String presetId, {
  List<int> customGains = const <int>[],
}) async {
  await applyEqualizerPreset(player, equalizerPresetFor(presetId, customGains: customGains));
}
