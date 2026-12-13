import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/enums.dart';

/// 在 `main()` 里加载完 SharedPreferences 后通过 override 注入，
/// 这样所有设置都能同步读到，不必给每个页面套一层 FutureBuilder。
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw StateError('sharedPreferencesProvider 必须在 ProviderScope 中被 override'),
);

enum HazeThemeMode { system, light, dark }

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
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      glassEnabled: glassEnabled ?? this.glassEnabled,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      defaultRate: defaultRate ?? this.defaultRate,
      loopMode: loopMode ?? this.loopMode,
      autoResume: autoResume ?? this.autoResume,
      resumeThreshold: resumeThreshold ?? this.resumeThreshold,
      screenAwakeWhilePlaying: screenAwakeWhilePlaying ?? this.screenAwakeWhilePlaying,
      backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
      gestureBrightness: gestureBrightness ?? this.gestureBrightness,
      gestureVolume: gestureVolume ?? this.gestureVolume,
      gestureSeek: gestureSeek ?? this.gestureSeek,
      doubleTapSeekSeconds: doubleTapSeekSeconds ?? this.doubleTapSeekSeconds,
      preferredAudioLanguage: preferredAudioLanguage ?? this.preferredAudioLanguage,
      subtitleFontScale: subtitleFontScale ?? this.subtitleFontScale,
      equalizerPreset: equalizerPreset ?? this.equalizerPreset,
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

  SharedPreferences get _prefs => ref.read(sharedPreferencesProvider);

  @override
  AppSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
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
      equalizerPreset: prefs.getString(_kEqualizer) ?? 'off',
    );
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

  void setEqualizerPreset(String value) {
    state = state.copyWith(equalizerPreset: value);
    _prefs.setString(_kEqualizer, value);
  }
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(SettingsController.new);
