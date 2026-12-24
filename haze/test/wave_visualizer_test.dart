import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/prefs/settings.dart';
import 'package:haze/design/haze_theme.dart';
import 'package:haze/design/icons.dart';
import 'package:haze/design/layout.dart';
import 'package:haze/design/wave_visualizer.dart';
import 'package:haze/domain/enums.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('WaveRhythm 律动模拟', () {
    test('同种子同相位确定性一致', () {
      final WaveRhythm a = WaveRhythm('告五人 · 运气来得若有似无');
      final WaveRhythm b = WaveRhythm('告五人 · 运气来得若有似无');
      expect(a.levels(28, 3.7), b.levels(28, 3.7));
      expect(a.bpm, b.bpm);
    });

    test('不同种子律动形态不同', () {
      final WaveRhythm a = WaveRhythm('song-a');
      final WaveRhythm b = WaveRhythm('song-b');
      expect(a.levels(28, 3.7), isNot(b.levels(28, 3.7)));
    });

    test('电平恒在 0..1 且随相位变化', () {
      final WaveRhythm r = WaveRhythm('x');
      for (double phase = 0; phase < 20; phase += 0.37) {
        for (final double v in r.levels(44, phase)) {
          expect(v, inInclusiveRange(0.0, 1.0));
        }
      }
      expect(r.levels(28, 1.0), isNot(r.levels(28, 2.3)));
    });

    test('BPM 在合理区间', () {
      for (final String s in <String>['a', 'bb', 'ccc', '歌曲', '']) {
        expect(WaveRhythm(s).bpm, inInclusiveRange(72, 124));
      }
    });
  });

  group('波浪样式设置持久化', () {
    test('默认 classic，改选后落盘且重读一致', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final ProviderContainer container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      expect(container.read(settingsProvider).waveStyle, WaveStyle.classic);
      container.read(settingsProvider.notifier).setWaveStyle(WaveStyle.ring);
      expect(container.read(settingsProvider).waveStyle, WaveStyle.ring);
      expect(prefs.getString('settings.waveStyle'), 'ring');

      // 新容器模拟重启：从同一 prefs 读回。
      final ProviderContainer container2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container2.dispose);
      expect(container2.read(settingsProvider).waveStyle, WaveStyle.ring);
    });

    test('脏值回落 classic', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settings.waveStyle': 'no-such-style',
      });
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final ProviderContainer container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      expect(container.read(settingsProvider).waveStyle, WaveStyle.classic);
    });
  });

  group('动效圆尺寸', () {
    test('竖屏舞台占宽约 92%（可用宽收口），封面约屏幕宽 84%', () {
      final double side = HazeLayout.playerArtworkSide(
        screen: const Size(390, 844),
        available: const Size(358, 500),
      );
      expect(side, 358);
      // 封面占舞台 0.92（planet）≈ 屏幕宽 84%，与用户红圈一致。
      expect(side * 0.92 / 390, closeTo(0.84, 0.01));
    });

    test('矮屏按舞台可用高收口，不溢出', () {
      final double side = HazeLayout.playerArtworkSide(
        screen: const Size(320, 568),
        available: const Size(288, 240),
      );
      expect(side, 240);
    });

    test('大屏有上限，横屏按高', () {
      expect(
        HazeLayout.playerArtworkSide(
          screen: const Size(800, 1280),
          available: const Size(768, 900),
        ),
        460,
      );
      expect(
        HazeLayout.playerArtworkSide(
          screen: const Size(844, 390),
          available: const Size(800, 320),
        ),
        closeTo(390 * 0.62, 0.1),
      );
    });
  });

  group('圆形呈现', () {
    for (final WaveStyle style in WaveStyle.values) {
      final String shape = style == WaveStyle.classic ? '保持圆角矩形' : '无外围圆形裁剪';
      testWidgets('${style.name} $shape', (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: HazeTheme.dark(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 280,
                  height: 280,
                  child: WaveArtwork(
                    style: style,
                    seed: '示例歌曲',
                    playing: false,
                    reduceMotion: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        if (style == WaveStyle.classic) {
          // classic 是封面占位本身，保持原有圆角矩形。
          expect(find.byType(ClipOval), findsNothing);
          expect(find.byType(ClipRRect), findsOneWidget);
        } else {
          // 非 classic 无外围圆形裁剪，动效可溢出舞台；溢出不挡点击。
          expect(find.byType(ClipOval), findsNothing);
          expect(find.byType(ClipRRect), findsNothing);
          expect(find.byType(IgnorePointer), findsWidgets);
          final Stack stack = tester.widget<Stack>(find.byType(Stack).first);
          expect(stack.clipBehavior, Clip.none);
        }
      });
    }
  });

  group('波浪样式预览 golden', () {
    for (final WaveStyle style in WaveStyle.values) {
      testWidgets('wave_${style.name}', (WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: HazeTheme.dark(),
            home: Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 280,
                      height: 280,
                      child: WaveArtwork(
                        style: style,
                        seed: '示例歌曲',
                        playing: false,
                        reduceMotion: true,
                        borderRadius: 28,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await expectLater(
          find.byType(Scaffold),
          matchesGoldenFile('goldens/wave_${style.name}.png'),
        );
      });
    }
  });

  group('中心圆专辑封面', () {
    Future<void> pumpWave(
      WidgetTester tester,
      WaveStyle style, {
      ImageProvider? cover,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: HazeTheme.dark(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                height: 280,
                child: WaveArtwork(
                  style: style,
                  seed: '示例歌曲',
                  playing: false,
                  reduceMotion: true,
                  borderRadius: 28,
                  coverImage: cover,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (final WaveStyle style in WaveStyle.values) {
      testWidgets('${style.name} 有封面时中心显示封面图', (WidgetTester tester) async {
        await pumpWave(tester, style, cover: MemoryImage(_syntheticCover()));
        final Image image = tester.widget<Image>(find.byType(Image));
        // 圆形裁剪 + cover 不变形；音符占位让位。
        expect(image.fit, BoxFit.cover);
        expect(find.byType(HazeIcon), findsNothing);
        if (style == WaveStyle.classic) {
          expect(find.byType(ClipRRect), findsOneWidget);
          expect(find.byType(ClipOval), findsNothing);
        } else {
          // 仅中心封面圆一层 ClipOval，外围动效无圆形裁剪。
          expect(find.byType(ClipOval), findsOneWidget);
        }
      });
    }

    testWidgets('无封面时回退种子渐变 + 音符占位', (WidgetTester tester) async {
      await pumpWave(tester, WaveStyle.planet);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(HazeIcon), findsOneWidget);
    });

    testWidgets('封面字节损坏时回退占位', (WidgetTester tester) async {
      await pumpWave(
        tester,
        WaveStyle.glazed,
        cover: MemoryImage(Uint8List.fromList(<int>[1, 2, 3])),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(find.byType(HazeIcon), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切歌换封面图', (WidgetTester tester) async {
      final Uint8List coverA = _syntheticCover();
      final Uint8List coverB = _syntheticCover(hueShift: 120);
      await pumpWave(tester, WaveStyle.planet, cover: MemoryImage(coverA));
      MemoryImage shown() {
        final Image image = tester.widget<Image>(find.byType(Image));
        return (image.image as ResizeImage).imageProvider as MemoryImage;
      }

      expect(shown().bytes, same(coverA));
      await pumpWave(tester, WaveStyle.planet, cover: MemoryImage(coverB));
      expect(shown().bytes, same(coverB));
    });
  });

  group('封面白边裁切', () {
    testWidgets('classic 带白边封面微放大裁边', (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: HazeTheme.dark(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                height: 280,
                child: WaveArtwork(
                  style: WaveStyle.classic,
                  seed: '示例歌曲',
                  playing: false,
                  reduceMotion: true,
                  borderRadius: 28,
                  coverImage: MemoryImage(_syntheticCover(whiteBorder: true)),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump();
      final Transform transform = tester.widget<Transform>(
        find.ancestor(of: find.byType(Image), matching: find.byType(Transform)),
      );
      expect(transform.transform.getMaxScaleOnAxis(), coverEdgeCropScale);
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/wave_cover_white_border.png'),
      );
    });
  });

  group('中心封面 golden', () {
    for (final WaveStyle style in WaveStyle.values) {
      testWidgets('wave_cover_${style.name}', (WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: HazeTheme.dark(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 280,
                  height: 280,
                  child: WaveArtwork(
                    style: style,
                    seed: '示例歌曲',
                    playing: false,
                    reduceMotion: true,
                    borderRadius: 28,
                    coverImage: MemoryImage(_syntheticCover()),
                  ),
                ),
              ),
            ),
          ),
        );
        // MemoryImage 解码是真异步，等它解完再截 golden。
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump();
        await expectLater(
          find.byType(Scaffold),
          matchesGoldenFile('goldens/wave_cover_${style.name}.png'),
        );
      });
    }
  });
}

/// 合成专辑封面（渐变 + 落日 + 山脊），给中心封面测试/golden 用，
/// 不依赖任何真实图片文件。确定性生成，golden 可复现。
Uint8List _syntheticCover({int hueShift = 0, bool whiteBorder = false}) {
  const int size = 360;
  final img.Image image = img.Image(width: size, height: size);
  int lerp(int a, int b, double t) => (a + (b - a) * t).round();
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      final double t = (x + y) / (size * 2);
      int r = lerp(38, 214, t);
      int g = lerp(34, 92, t);
      int b = lerp(110, 84, t);
      final double sunDist = math.sqrt(
        math.pow(x - 180, 2) + math.pow(y - 148, 2),
      );
      if (sunDist < 68) {
        r = 250;
        g = 196;
        b = 92;
      }
      final double ridge = 262 + 26 * math.sin(x / 42);
      if (y > ridge) {
        r = 30;
        g = 24;
        b = 58;
      }
      if (hueShift != 0) {
        final int tmp = r;
        r = g;
        g = b;
        b = tmp;
      }
      // 模拟内嵌封面自带的扫描白边（约 1% 宽）。
      if (whiteBorder && (x < 4 || y < 4 || x >= size - 4 || y >= size - 4)) {
        r = 255;
        g = 255;
        b = 255;
      }
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return img.encodePng(image);
}
