import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/rust_core.dart';
import '../db/rust_db.dart';
import '../../domain/enums.dart';

/// 自定义均衡器增益的出厂值：10 段全 0（= 一条平的曲线，什么都不抬）。
const List<int> _defaultEqualizerCustomGains = <int>[
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];

/// 自定义均衡器的段数。**与 `player/equalizer.dart` 的 `equalizerBands` 对齐。**
///
/// 这里不 import equalizer.dart：player 层已经 import 了 data 层，反过来再依赖一次
/// 就成环了。10 同时是"存储格式里的格数"，旧值永远按 10 个读，
/// 真正的对位（补 0、截断、夹到 ±12）发生在 `player/equalizer.dart` 的
/// `customEqualizerPreset` 里。
const int _equalizerBandCount = 10;

/// 在 `main()` 里加载完 SharedPreferences 后通过 override 注入，
/// 这样所有设置都能同步读到，不必给每个页面套一层 FutureBuilder。
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw StateError(
    'sharedPreferencesProvider 必须在 ProviderScope 中被 override',
  ),
);

enum HazeThemeMode { system, light, dark }

/// 歌词源默认地址：LRCLIB 官方源。
const String defaultLyricsSourceUrl = 'https://lrclib.net';

/// 影响播放行为的设置。刻意保持扁平——嵌套配置会让 copyWith 与持久化都变复杂。
@immutable
class AppSettings {
  const AppSettings({
    this.themeMode = HazeThemeMode.dark,
    this.glassEnabled = true,
    this.reduceMotion = false,
    this.defaultRate = 1.0,
    this.loopMode = LoopMode.off,
    this.autoResume = true,
    this.resumeThreshold = 0.95,
    this.screenAwakeWhilePlaying = true,
    this.backgroundPlayback = true,
    this.gestureBrightness = true,
    this.gestureVolume = true,
    this.gestureSeek = true,
    this.doubleTapSeekSeconds = 10,
    this.preferredAudioLanguage = 'zh',
    this.subtitleFontScale = 1.0,
    this.equalizerPreset = 'off',
    this.equalizerCustomGains = _defaultEqualizerCustomGains,
    this.waveStyle = WaveStyle.classic,
    this.rustCoreRulesEnabled = true,
    this.rustGatewayEnabled = false,
    this.rustScannerEnabled = false,
    this.rustDbEnabled = false,
    this.autoLyricsEnabled = true,
    this.lyricsSourceUrl = defaultLyricsSourceUrl,
    this.surroundEnabled = false,
    this.surroundIntensity = 0.6,
    this.surroundRotationHz = 0.1,
    this.trackSoundParamsJson = '',
  });

  final HazeThemeMode themeMode;

  /// 毛玻璃总开关。关闭后所有玻璃组件退化为纯色，零模糊开销。
  final bool glassEnabled;

  /// 减少动效：关掉播放页上推、封面飞入这类非必要动画。
  final bool reduceMotion;

  /// **只作为"应用启动后的初始倍速"。** 引擎建好时应用一次就不再碰它：
  /// 用户在播放页里调过的倍速在这次会话内跨歌曲保持，只有在新弹层里确认
  /// 选择时才回写这里。每次打开文件都写一遍会把刚调好的倍速冲掉。
  final double defaultRate;

  /// 播放循环方式。用户偏好，与"正在播哪一条"无关，所以不进 PlaybackState。
  final LoopMode loopMode;

  final bool autoResume;

  /// 看到多少比例算"已看完"，下次从头播。0.95 表示看到 95%。
  final double resumeThreshold;

  final bool screenAwakeWhilePlaying;
  final bool backgroundPlayback;

  final bool gestureBrightness;
  final bool gestureVolume;
  final bool gestureSeek;
  final int doubleTapSeekSeconds;

  final String preferredAudioLanguage;
  final double subtitleFontScale;

  /// 均衡器预设 id（对应 `player/equalizer.dart` 里 EqualizerPreset.id）。
  ///
  /// 存 id 而不是序号：以后往列表中间插一个预设，序号就集体错位了。
  /// 默认 'off'（关），未知 id 会被 `equalizerPresetById` 回落到「关」，
  /// 所以这里不必为取值多设一层校验。
  final String equalizerPreset;

  /// 自定义均衡器的 10 段增益（dB，-12～+12 的整数档）。
  ///
  /// 与 [equalizerPreset] 分成两个键：前者记"选了哪一档"，这里记"自己调的那条曲线"。
  /// 切去别的预设时曲线不能丢，点回「自定义」要能原样回来，所以两者挤不进同一个值。
  ///
  /// 落盘格式是逗号分隔的 10 个整数（`settings.equalizerCustomGains`），
  /// 与 `settings.xxx` 的其他键同一套写法。
  final List<int> equalizerCustomGains;

  /// 播放页波浪动效样式。默认 [WaveStyle.classic]（原有封面占位）。
  final WaveStyle waveStyle;

  /// Rust 纯决策（队列/续播/完成判定/落盘计划/搜索评分等）。
  /// 默认开：纯函数、同语义 Dart 回退兜底，初始化失败自动回退。
  final bool rustCoreRulesEnabled;

  /// Rust 本地网关（Range HTTP）。默认关：字节经平台回调供数，
  /// 大码率 seek 吞吐未经真机验收；开启后登记失败自动回退 Dart 网关。
  final bool rustGatewayEnabled;

  /// Rust 文件夹扫描（SAF 列举回调 + lofty 标签）。默认关：
  /// 扫描结果未经真机与 Dart 版逐条比对；失败自动回退 Dart 扫描。
  final bool rustScannerEnabled;

  /// Rust 数据库 repo 写入（同一 haze.sqlite 文件，单一写入方）。
  /// 默认关：未经真机存量库验收；开启后写走 Rust、drift 只读，
  /// 任一操作失败自动回退 Dart 路径。
  final bool rustDbEnabled;

  /// 在线自动匹配歌词（LRCLIB）。默认开，只在打开歌词时按需请求，
  /// 只发送歌名/艺人/专辑/时长；关闭后仍可手动搜索。
  final bool autoLyricsEnabled;

  /// 歌词源地址（LRCLIB API 协议）。默认官方源；可改镜像/自建服务，
  /// 因为官方服务器在境外，国内直连可能慢或不通。
  final String lyricsSourceUrl;

  /// 3D 环绕音效开关、强度（0..1）与旋转速度（Hz，
  /// 上限 0.4，见 player/sound_effects.dart）。默认关。
  /// 与均衡器预设互斥：只能同时开一种。
  final bool surroundEnabled;
  final double surroundIntensity;
  final double surroundRotationHz;

  /// 每条音轨独立参数的 JSON（键=条目|音轨，见
  /// player/sound_effects.dart）。扁平存字符串，解析在 player 层，
  /// 避免 data 层反向依赖。
  final String trackSoundParamsJson;

  ThemeMode get materialThemeMode => switch (themeMode) {
    HazeThemeMode.system => ThemeMode.system,
    HazeThemeMode.light => ThemeMode.light,
    HazeThemeMode.dark => ThemeMode.dark,
  };

  AppSettings copyWith({
    HazeThemeMode? themeMode,
    bool? glassEnabled,
    bool? reduceMotion,
    double? defaultRate,
    LoopMode? loopMode,
    bool? autoResume,
    double? resumeThreshold,
    bool? screenAwakeWhilePlaying,
    bool? backgroundPlayback,
    bool? gestureBrightness,
    bool? gestureVolume,
    bool? gestureSeek,
    int? doubleTapSeekSeconds,
    String? preferredAudioLanguage,
    double? subtitleFontScale,
    String? equalizerPreset,
    List<int>? equalizerCustomGains,
    WaveStyle? waveStyle,
    bool? rustCoreRulesEnabled,
    bool? rustGatewayEnabled,
    bool? rustScannerEnabled,
    bool? rustDbEnabled,
    bool? autoLyricsEnabled,
    String? lyricsSourceUrl,
    bool? surroundEnabled,
    double? surroundIntensity,
    double? surroundRotationHz,
    String? trackSoundParamsJson,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      glassEnabled: glassEnabled ?? this.glassEnabled,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      defaultRate: defaultRate ?? this.defaultRate,
      loopMode: loopMode ?? this.loopMode,
      autoResume: autoResume ?? this.autoResume,
      resumeThreshold: resumeThreshold ?? this.resumeThreshold,
      screenAwakeWhilePlaying:
          screenAwakeWhilePlaying ?? this.screenAwakeWhilePlaying,
      backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
      gestureBrightness: gestureBrightness ?? this.gestureBrightness,
      gestureVolume: gestureVolume ?? this.gestureVolume,
      gestureSeek: gestureSeek ?? this.gestureSeek,
      doubleTapSeekSeconds: doubleTapSeekSeconds ?? this.doubleTapSeekSeconds,
      preferredAudioLanguage:
          preferredAudioLanguage ?? this.preferredAudioLanguage,
      subtitleFontScale: subtitleFontScale ?? this.subtitleFontScale,
      equalizerPreset: equalizerPreset ?? this.equalizerPreset,
      equalizerCustomGains: equalizerCustomGains ?? this.equalizerCustomGains,
      waveStyle: waveStyle ?? this.waveStyle,
      rustCoreRulesEnabled: rustCoreRulesEnabled ?? this.rustCoreRulesEnabled,
      rustGatewayEnabled: rustGatewayEnabled ?? this.rustGatewayEnabled,
      rustScannerEnabled: rustScannerEnabled ?? this.rustScannerEnabled,
      rustDbEnabled: rustDbEnabled ?? this.rustDbEnabled,
      autoLyricsEnabled: autoLyricsEnabled ?? this.autoLyricsEnabled,
      lyricsSourceUrl: lyricsSourceUrl ?? this.lyricsSourceUrl,
      surroundEnabled: surroundEnabled ?? this.surroundEnabled,
      surroundIntensity: surroundIntensity ?? this.surroundIntensity,
      surroundRotationHz: surroundRotationHz ?? this.surroundRotationHz,
      trackSoundParamsJson: trackSoundParamsJson ?? this.trackSoundParamsJson,
    );
  }
}

class SettingsController extends Notifier<AppSettings> {
  static const _kThemeMode = 'settings.themeMode';
  static const _kGlass = 'settings.glassEnabled';
  static const _kReduceMotion = 'settings.reduceMotion';
  static const _kDefaultRate = 'settings.defaultRate';
  static const _kLoopMode = 'settings.loopMode';
  static const _kAutoResume = 'settings.autoResume';
  static const _kScreenAwake = 'settings.screenAwake';
  static const _kBackground = 'settings.backgroundPlayback';
  static const _kGestureBrightness = 'settings.gestureBrightness';
  static const _kGestureVolume = 'settings.gestureVolume';
  static const _kGestureSeek = 'settings.gestureSeek';
  static const _kDoubleTapSeek = 'settings.doubleTapSeekSeconds';
  static const _kEqualizer = 'settings.equalizerPreset';
  static const _kEqualizerCustomGains = 'settings.equalizerCustomGains';
  static const _kWaveStyle = 'settings.waveStyle';
  static const _kRustCoreRules = 'settings.rustCoreRulesEnabled';
  static const _kRustGateway = 'settings.rustGatewayEnabled';
  static const _kRustScanner = 'settings.rustScannerEnabled';
  static const _kRustDb = 'settings.rustDbEnabled';
  static const _kAutoLyrics = 'settings.autoLyricsEnabled';
  static const _kLyricsSource = 'settings.lyricsSourceUrl';
  static const _kSurroundEnabled = 'settings.surroundEnabled';
  static const _kSurroundIntensity = 'settings.surroundIntensity';
  static const _kSurroundRotation = 'settings.surroundRotationHz';
  static const _kTrackSoundParams = 'settings.trackSoundParams';

  SharedPreferences get _prefs => ref.read(sharedPreferencesProvider);

  @override
  AppSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    // 纯决策开关同步给 Rust 门面（同步决策调用点读不到 Riverpod）。
    RustCore.rulesEnabled = prefs.getBool(_kRustCoreRules) ?? true;
    RustDb.enabled = prefs.getBool(_kRustDb) ?? false;
    // 音效互斥迁移：旧版可同时开环绕+均衡器预设，现只能开一种。
    // 两者同开时环绕胜出（后加的功能，用户当下在听的更可能是它），
    // 预设落回「关」并写回，下次启动不再迁移。
    final bool surroundOn = prefs.getBool(_kSurroundEnabled) ?? false;
    String preset = prefs.getString(_kEqualizer) ?? 'off';
    if (surroundOn && preset != 'off') {
      preset = 'off';
      prefs.setString(_kEqualizer, preset);
    }
    return AppSettings(
      themeMode: HazeThemeMode.values.firstWhere(
        (m) => m.name == prefs.getString(_kThemeMode),
        orElse: () => HazeThemeMode.dark,
      ),
      glassEnabled: prefs.getBool(_kGlass) ?? true,
      reduceMotion: prefs.getBool(_kReduceMotion) ?? false,
      defaultRate: prefs.getDouble(_kDefaultRate) ?? 1.0,
      loopMode: LoopMode.values.firstWhere(
        (LoopMode m) => m.name == prefs.getString(_kLoopMode),
        orElse: () => LoopMode.off,
      ),
      autoResume: prefs.getBool(_kAutoResume) ?? true,
      screenAwakeWhilePlaying: prefs.getBool(_kScreenAwake) ?? true,
      backgroundPlayback: prefs.getBool(_kBackground) ?? true,
      gestureBrightness: prefs.getBool(_kGestureBrightness) ?? true,
      gestureVolume: prefs.getBool(_kGestureVolume) ?? true,
      gestureSeek: prefs.getBool(_kGestureSeek) ?? true,
      doubleTapSeekSeconds: prefs.getInt(_kDoubleTapSeek) ?? 10,
      equalizerPreset: preset,
      equalizerCustomGains: _parseEqualizerCustomGains(
        prefs.getString(_kEqualizerCustomGains),
      ),
      waveStyle: WaveStyle.values.firstWhere(
        (WaveStyle w) => w.name == prefs.getString(_kWaveStyle),
        orElse: () => WaveStyle.classic,
      ),
      rustCoreRulesEnabled: prefs.getBool(_kRustCoreRules) ?? true,
      rustGatewayEnabled: prefs.getBool(_kRustGateway) ?? false,
      rustScannerEnabled: prefs.getBool(_kRustScanner) ?? false,
      rustDbEnabled: prefs.getBool(_kRustDb) ?? false,
      autoLyricsEnabled: prefs.getBool(_kAutoLyrics) ?? true,
      lyricsSourceUrl:
          prefs.getString(_kLyricsSource) ?? defaultLyricsSourceUrl,
      surroundEnabled: surroundOn,
      surroundIntensity: (prefs.getDouble(_kSurroundIntensity) ?? 0.6).clamp(
        0.0,
        1.0,
      ),
      surroundRotationHz: (prefs.getDouble(_kSurroundRotation) ?? 0.1).clamp(
        0.0,
        0.4,
      ),
      trackSoundParamsJson: prefs.getString(_kTrackSoundParams) ?? '',
    );
  }

  /// 解析 `settings.equalizerCustomGains`：逗号分隔的 10 个整数。
  ///
  /// **缺项补 0、多项截断、坏值当 0。** 与 `equalizerPresetById` 对未知 id
  /// 回落到「关」是同一套态度：设置里的一条脏数据不该让播放页打不开，
  /// 也不能把别的段一起带坏。
  static List<int> _parseEqualizerCustomGains(String? raw) {
    final List<String> parts = raw == null || raw.isEmpty
        ? const <String>[]
        : raw.split(',');
    return <int>[
      for (int i = 0; i < _equalizerBandCount; i++)
        i < parts.length ? (int.tryParse(parts[i].trim()) ?? 0) : 0,
    ];
  }

  void setThemeMode(HazeThemeMode value) {
    state = state.copyWith(themeMode: value);
    _prefs.setString(_kThemeMode, value.name);
  }

  void setGlassEnabled(bool value) {
    state = state.copyWith(glassEnabled: value);
    _prefs.setBool(_kGlass, value);
  }

  void setReduceMotion(bool value) {
    state = state.copyWith(reduceMotion: value);
    _prefs.setBool(_kReduceMotion, value);
  }

  void setDefaultRate(double value) {
    state = state.copyWith(defaultRate: value);
    _prefs.setDouble(_kDefaultRate, value);
  }

  void setLoopMode(LoopMode value) {
    state = state.copyWith(loopMode: value);
    _prefs.setString(_kLoopMode, value.name);
  }

  void setAutoResume(bool value) {
    state = state.copyWith(autoResume: value);
    _prefs.setBool(_kAutoResume, value);
  }

  void setScreenAwake(bool value) {
    state = state.copyWith(screenAwakeWhilePlaying: value);
    _prefs.setBool(_kScreenAwake, value);
  }

  void setBackgroundPlayback(bool value) {
    state = state.copyWith(backgroundPlayback: value);
    _prefs.setBool(_kBackground, value);
  }

  void setGestureBrightness(bool value) {
    state = state.copyWith(gestureBrightness: value);
    _prefs.setBool(_kGestureBrightness, value);
  }

  void setGestureVolume(bool value) {
    state = state.copyWith(gestureVolume: value);
    _prefs.setBool(_kGestureVolume, value);
  }

  void setGestureSeek(bool value) {
    state = state.copyWith(gestureSeek: value);
    _prefs.setBool(_kGestureSeek, value);
  }

  void setDoubleTapSeekSeconds(int value) {
    state = state.copyWith(doubleTapSeekSeconds: value);
    _prefs.setInt(_kDoubleTapSeek, value);
  }

  /// 选均衡器预设（非「关」）自动关 3D 环绕：音效只能同时开一种。
  void setEqualizerPreset(String value) {
    if (value != 'off' && state.surroundEnabled) {
      state = state.copyWith(surroundEnabled: false);
      _prefs.setBool(_kSurroundEnabled, false);
    }
    state = state.copyWith(equalizerPreset: value);
    _prefs.setString(_kEqualizer, value);
  }

  /// 存自定义增益。
  ///
  /// **先落盘再挂链**：这次内核若是写不进 `af`，用户调好的曲线也不该跟着丢——
  /// 换一台设备、换一个内核，它还能原样回来。
  void setWaveStyle(WaveStyle value) {
    state = state.copyWith(waveStyle: value);
    _prefs.setString(_kWaveStyle, value.name);
  }

  void setEqualizerCustomGains(List<int> value) {
    state = state.copyWith(equalizerCustomGains: List<int>.unmodifiable(value));
    _prefs.setString(_kEqualizerCustomGains, value.join(','));
  }

  void setRustCoreRulesEnabled(bool value) {
    state = state.copyWith(rustCoreRulesEnabled: value);
    RustCore.rulesEnabled = value;
    _prefs.setBool(_kRustCoreRules, value);
  }

  void setRustGatewayEnabled(bool value) {
    state = state.copyWith(rustGatewayEnabled: value);
    _prefs.setBool(_kRustGateway, value);
  }

  void setRustScannerEnabled(bool value) {
    state = state.copyWith(rustScannerEnabled: value);
    _prefs.setBool(_kRustScanner, value);
  }

  void setAutoLyricsEnabled(bool value) {
    state = state.copyWith(autoLyricsEnabled: value);
    _prefs.setBool(_kAutoLyrics, value);
  }

  void setLyricsSourceUrl(String value) {
    state = state.copyWith(lyricsSourceUrl: value);
    _prefs.setString(_kLyricsSource, value);
  }

  /// 开 3D 环绕自动把均衡器预设落回「关」：音效只能同时开一种。
  void setSurroundEnabled(bool value) {
    if (value && state.equalizerPreset != 'off') {
      state = state.copyWith(equalizerPreset: 'off');
      _prefs.setString(_kEqualizer, 'off');
    }
    state = state.copyWith(surroundEnabled: value);
    _prefs.setBool(_kSurroundEnabled, value);
  }

  void setSurroundIntensity(double value) {
    final double v = value.clamp(0.0, 1.0);
    state = state.copyWith(surroundIntensity: v);
    _prefs.setDouble(_kSurroundIntensity, v);
  }

  void setSurroundRotationHz(double value) {
    final double v = value.clamp(0.0, 0.4);
    state = state.copyWith(surroundRotationHz: v);
    _prefs.setDouble(_kSurroundRotation, v);
  }

  void setTrackSoundParamsJson(String value) {
    state = state.copyWith(trackSoundParamsJson: value);
    _prefs.setString(_kTrackSoundParams, value);
  }

  void setRustDbEnabled(bool value) {
    state = state.copyWith(rustDbEnabled: value);
    RustDb.enabled = value;
    _prefs.setBool(_kRustDb, value);
  }
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);
