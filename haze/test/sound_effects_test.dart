import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/prefs/settings.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/domain/library_rules.dart';
import 'package:haze/player/equalizer.dart';
import 'package:haze/player/sound_effects.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('surroundGraphParts', () {
    test('关 → 空（互斥：音轨旋转也不单独生效）', () {
      expect(surroundGraphParts(enabled: false, intensity: 0.6), isEmpty);
      expect(
        surroundGraphParts(
          enabled: false,
          intensity: 0.6,
          track: const TrackSoundParams(rotationHz: 0.3),
        ),
        isEmpty,
      );
    });

    test('开环绕 → extrastereo + haas，强度映射', () {
      final List<String> parts = surroundGraphParts(
        enabled: true,
        intensity: 1,
        rotationHz: 0,
      );
      expect(parts.first, 'aresample=out_chlayout=stereo');
      expect(
        parts.any((String p) => p.startsWith('extrastereo=m=2.6')),
        isTrue,
      );
      expect(
        parts.any((String p) => p.startsWith('haas=side_gain=1.9')),
        isTrue,
      );
      expect(parts.any((String p) => p.startsWith('apulsator')), isFalse);
    });

    test('旋转速度：全局、音轨覆盖、上限 0.4', () {
      expect(
        surroundGraphParts(enabled: true, intensity: 0.5, rotationHz: 0.2),
        contains('apulsator=hz=0.2:amount=0.85:mode=sine'),
      );
      expect(
        surroundGraphParts(
          enabled: true,
          intensity: 0.5,
          rotationHz: 0.2,
          track: const TrackSoundParams(rotationHz: 0),
        ).any((String p) => p.startsWith('apulsator')),
        isFalse,
      );
      expect(
        surroundGraphParts(enabled: true, intensity: 0.5, rotationHz: 2),
        contains('apulsator=hz=0.4:amount=0.85:mode=sine'),
      );
    });

    test('已去掉左右/距离滤镜', () {
      final List<String> parts = surroundGraphParts(
        enabled: true,
        intensity: 0.6,
        track: const TrackSoundParams(rotationHz: 0.1),
      );
      for (final String gone in <String>['pan=', 'adelay', 'aecho']) {
        expect(parts.any((String p) => p.startsWith(gone)), isFalse);
      }
    });
  });

  group('TrackSoundParams 持久化与旧存档迁移', () {
    test('编码/解析往返，默认不落盘，坏数据回落', () {
      final Map<String, TrackSoundParams> map = <String, TrackSoundParams>{
        trackSoundKey('e1', '1'): const TrackSoundParams(rotationHz: 0.3),
        trackSoundKey('e1', '2'): const TrackSoundParams(),
      };
      final Map<String, TrackSoundParams> parsed = parseTrackSoundParams(
        encodeTrackSoundParams(map),
      );
      expect(parsed.length, 1);
      expect(parsed[trackSoundKey('e1', '1')]!.rotationHz, 0.3);
      expect(parseTrackSoundParams('not json'), isEmpty);
      expect(parseTrackSoundParams(null), isEmpty);
    });

    test('旧存档 s/p/d 忽略，r 夹到 0.4', () {
      final Map<String, TrackSoundParams> parsed = parseTrackSoundParams(
        '{"e|1":{"s":1.5,"p":-0.5,"d":0.3,"r":2.0},'
        '"e|2":{"s":1.5,"p":0.5,"d":0.2}}',
      );
      expect(parsed['e|1']!.rotationHz, maxSurroundRotationHz);
      expect(parsed['e|2']!.rotationHz, isNull);
      expect(parsed['e|2']!.isDefault, isTrue);
    });

    test('copyWith 夹取与清除', () {
      expect(
        const TrackSoundParams().copyWith(rotationHz: 9).rotationHz,
        maxSurroundRotationHz,
      );
      expect(
        const TrackSoundParams(rotationHz: 0.2)
            .copyWith(clearRotation: true)
            .rotationHz,
        isNull,
      );
    });
  });

  group('combinedAfValue 带环绕', () {
    test('环绕+频谱共用一条链', () {
      final String af = combinedAfValue(
        List<double>.filled(10, 0),
        spectrum: true,
        surroundParts: surroundGraphParts(enabled: true, intensity: 0.6),
      );
      expect(af, contains('extrastereo'));
      expect(af, contains('astats'));
      expect(af.startsWith('lavfi=['), isTrue);
    });
  });

  group('音效互斥（设置层）', () {
    Future<ProviderContainer> containerWith(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final ProviderContainer c = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('开环绕自动关预设，选预设自动关环绕', () async {
      final ProviderContainer c = await containerWith(<String, Object>{});
      final SettingsController n = c.read(settingsProvider.notifier);
      n.setEqualizerPreset('vocal');
      expect(c.read(settingsProvider).equalizerPreset, 'vocal');
      n.setSurroundEnabled(true);
      expect(c.read(settingsProvider).surroundEnabled, isTrue);
      expect(c.read(settingsProvider).equalizerPreset, 'off');
      n.setEqualizerPreset('pop');
      expect(c.read(settingsProvider).surroundEnabled, isFalse);
      expect(c.read(settingsProvider).equalizerPreset, 'pop');
      n.setEqualizerPreset('off');
      expect(c.read(settingsProvider).surroundEnabled, isFalse);
    });

    test('旧存档同开迁移：环绕胜出；旋转夹 0.4', () async {
      final ProviderContainer c = await containerWith(<String, Object>{
        'settings.surroundEnabled': true,
        'settings.equalizerPreset': 'vocal',
        'settings.surroundRotationHz': 2.0,
      });
      final AppSettings s = c.read(settingsProvider);
      expect(s.surroundEnabled, isTrue);
      expect(s.equalizerPreset, 'off');
      expect(s.surroundRotationHz, maxSurroundRotationHz);
    });

    test('旋转速度 setter 夹取', () async {
      final ProviderContainer c = await containerWith(<String, Object>{});
      c.read(settingsProvider.notifier).setSurroundRotationHz(9);
      expect(
        c.read(settingsProvider).surroundRotationHz,
        maxSurroundRotationHz,
      );
    });
  });

  group('手动切歌绕回', () {
    test('第一首上一首 → 最后一首，最后一首下一首 → 第一首', () {
      for (final LoopMode mode in <LoopMode>[
        LoopMode.off,
        LoopMode.one,
        LoopMode.all,
      ]) {
        expect(manualPreviousIndex(length: 5, current: 0, mode: mode), 4);
        expect(manualNextIndex(length: 5, current: 4, mode: mode), 0);
        expect(manualNextIndex(length: 5, current: 2, mode: mode), 3);
        expect(manualPreviousIndex(length: 5, current: 2, mode: mode), 1);
      }
    });

    test('随机抽不同于当前；队列 ≤1 无目标', () {
      for (int pick = 0; pick < 4; pick++) {
        final int? n = manualNextIndex(
          length: 5,
          current: 2,
          mode: LoopMode.shuffle,
          shufflePick: pick,
        );
        expect(n, isNot(2));
        expect(n, inInclusiveRange(0, 4));
      }
      expect(
        manualNextIndex(length: 1, current: 0, mode: LoopMode.off),
        isNull,
      );
      expect(
        manualPreviousIndex(length: 0, current: 0, mode: LoopMode.off),
        isNull,
      );
    });
  });
}
