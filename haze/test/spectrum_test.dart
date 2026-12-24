import 'package:flutter_test/flutter_test.dart';
import 'package:haze/player/equalizer.dart';
import 'package:haze/player/spectrum.dart';

/// 样本日志行取自主机 ffmpeg 实测输出（ametadata print 格式），
/// mpv 转发时 prefix 为 ffmpeg、text 带实例名前缀。
String _line(int band, String rms) =>
    '[ametadata@hz$band @ 0x72ee7c019940] lavfi.astats.1.RMS_level=$rms';

SpectrumSample _sample(int band, double level) =>
    SpectrumSample(band: band, db: -20, level: level);

void main() {
  group('parseSpectrumLogLine', () {
    test('命名实例行解析出段号与电平', () {
      final SpectrumSample? s =
          parseSpectrumLogLine('ffmpeg', _line(3, '-21.188595'));
      expect(s, isNotNull);
      expect(s!.band, 3);
      expect(s.db, closeTo(-21.188595, 1e-9));
      expect(s.level, spectrumDbToLevel(-21.188595));
      expect(s.level, inInclusiveRange(0.6, 0.8));
    });

    test('-inf 静音电平为 0', () {
      final SpectrumSample? s =
          parseSpectrumLogLine('ffmpeg', _line(0, '-inf'));
      expect(s!.db, double.negativeInfinity);
      expect(s.level, 0);
    });

    test('frame 头行与无关日志不认', () {
      expect(
        parseSpectrumLogLine(
          'ffmpeg',
          '[ametadata@hz3 @ 0x72ee] frame:0    pts:0       pts_time:0',
        ),
        isNull,
      );
      expect(parseSpectrumLogLine('ffmpeg', 'Opening decoder'), isNull);
      expect(parseSpectrumLogLine('cplayer', 'Playing: x.mp3'), isNull);
    });

    test('段号越界不认', () {
      expect(parseSpectrumLogLine('ffmpeg', _line(16, '-20')), isNull);
      expect(parseSpectrumLogLine('ffmpeg', _line(99, '-20')), isNull);
    });

    test('Parsed_ametadata 兜底需基准序号且步进 4', () {
      const String text =
          '[Parsed_ametadata_11 @ 0x72ee] lavfi.astats.1.RMS_level=-30.5';
      // 不给基准：不认（序号会随图形漂移，宁可不认不能认错段）。
      expect(parseSpectrumLogLine('ffmpeg', text), isNull);
      // 基准 7：第 0 段序号 7、步进 4 → 11 是第 1 段。
      expect(parseSpectrumLogLine('ffmpeg', text, parsedBaseIndex: 7)!.band, 1);
      // 非步进位置不认。
      expect(parseSpectrumLogLine('ffmpeg', text, parsedBaseIndex: 8), isNull);
    });

    test('Overall 键也认', () {
      final SpectrumSample? s = parseSpectrumLogLine(
        'ffmpeg',
        '[ametadata@hz5 @ 0x1] lavfi.astats.Overall.RMS_level=-12.0',
      );
      expect(s!.band, 5);
    });
  });

  group('spectrumDbToLevel', () {
    test('区间端点与单调性', () {
      expect(spectrumDbToLevel(-50), 0);
      expect(spectrumDbToLevel(-80), 0);
      expect(spectrumDbToLevel(-10), 1);
      expect(spectrumDbToLevel(0), 1);
      expect(spectrumDbToLevel(double.nan), 0);
      expect(spectrumDbToLevel(-40), lessThan(spectrumDbToLevel(-20)));
    });

    test('对比拉开：安静段低、突出段高，不再窄带', () {
      // 旧映射 -40→0.47 / -20→0.79 只差三成，肉眼看不出律动。
      expect(spectrumDbToLevel(-40), lessThan(0.25));
      expect(spectrumDbToLevel(-30), inInclusiveRange(0.45, 0.55));
      expect(spectrumDbToLevel(-20), greaterThan(0.7));
      expect(
        spectrumDbToLevel(-15) - spectrumDbToLevel(-40),
        greaterThan(0.6),
      );
    });
  });

  group('SpectrumDynamics 自适应增益', () {
    test('安静样本被放大到可见幅度', () {
      final SpectrumDynamics d = SpectrumDynamics();
      // 安静歌：峰值电平只有 0.3。
      List<double> out = d.process(<double>[0.3, 0.15, 0.05], 0.064);
      for (int i = 0; i < 30; i++) {
        out = d.process(<double>[0.3, 0.15, 0.05], 0.064);
      }
      expect(out[0], greaterThan(0.55));
      expect(out[2], lessThan(0.2));
    });

    test('响亮样本不糊满格且保留段间对比', () {
      final SpectrumDynamics d = SpectrumDynamics();
      final List<double> out = d.process(<double>[0.9, 0.5, 0.2], 0.064);
      expect(out[0], inInclusiveRange(0.85, 1.0));
      expect(out[1], inInclusiveRange(0.4, 0.65));
      expect(out[2], lessThan(0.25));
    });

    test('峰值包络慢放：响段过后增益渐恢复', () {
      final SpectrumDynamics d = SpectrumDynamics();
      d.process(<double>[0.95], 0.064);
      expect(d.peak, closeTo(0.95, 1e-9));
      // 3.5 秒安静后包络明显衰减但不低于地板。
      for (int i = 0; i < 55; i++) {
        d.process(<double>[0.1], 0.064);
      }
      expect(d.peak, lessThan(0.6));
      expect(d.peak, greaterThanOrEqualTo(0.38));
    });

    test('静音不放大噪声', () {
      final SpectrumDynamics d = SpectrumDynamics();
      List<double> out = const <double>[];
      for (int i = 0; i < 100; i++) {
        out = d.process(<double>[0.02, 0.0], 0.064);
      }
      expect(out[0], lessThan(0.05));
      expect(out[1], 0);
    });
  });

  group('SpectrumAssembler', () {
    test('收齐 16 段发射整帧', () {
      final SpectrumAssembler a = SpectrumAssembler();
      List<double>? frame;
      for (int i = 0; i < 16; i++) {
        frame = a.add(_sample(i, i / 15), 1000);
        if (i < 15) expect(frame, isNull);
      }
      expect(frame, hasLength(16));
      expect(frame![0], 0);
      expect(frame[15], 1);
    });

    test('缺段时新帧回绕先补齐发射，缺段衰减补', () {
      final SpectrumAssembler a = SpectrumAssembler();
      // 第一帧整帧 0.8。
      for (int i = 0; i < 16; i++) {
        a.add(_sample(i, 0.8), 0);
      }
      // 第二帧只到 10 段就回绕（切歌丢帧）：段 0 再次到达触发补发。
      for (int i = 0; i < 10; i++) {
        expect(a.add(_sample(i, 0.4), 100), isNull);
      }
      final List<double>? frame = a.add(_sample(0, 0.4), 100);
      expect(frame, isNotNull);
      expect(frame![0], 0.4);
      expect(frame[9], 0.4);
      // 缺的 10..15 段用上一帧 0.8 × 0.85 补。
      expect(frame[15], closeTo(0.68, 1e-9));
    });

    test('节流：50ms 内第二帧待发，间隔满后补发最新', () {
      final SpectrumAssembler a = SpectrumAssembler();
      List<double>? first;
      for (int i = 0; i < 16; i++) {
        first = a.add(_sample(i, 0.5), 1000);
      }
      expect(first, isNotNull);
      // 20ms 后第二帧收齐：被节流，不发射也不丢弃。
      List<double>? second;
      for (int i = 0; i < 16; i++) {
        second = a.add(_sample(i, 0.9), 1020);
      }
      expect(second, isNull);
      // 60ms 时下一段样本到达：补发待发的 0.9 帧。
      final List<double>? emitted = a.add(_sample(0, 0.1), 1060);
      expect(emitted, isNotNull);
      expect(emitted![0], 0.9);
    });

    test('reset 后旧电平不串', () {
      final SpectrumAssembler a = SpectrumAssembler();
      for (int i = 0; i < 16; i++) {
        a.add(_sample(i, 0.8), 0);
      }
      a.reset();
      for (int i = 0; i < 10; i++) {
        a.add(_sample(i, 0.4), 100);
      }
      final List<double>? frame = a.add(_sample(0, 0.4), 100);
      // reset 后缺段补 0，不再是旧帧衰减。
      expect(frame![15], 0);
    });
  });

  group('spectrumGraph / combinedAfValue', () {
    test('图含主路直通、16 路带通与命名 ametadata', () {
      final String g = spectrumGraph(const <String>[]);
      expect(g, contains('asplit=2[main][side]'));
      expect(g, contains('[main]anull'));
      expect(g, contains('aresample=48000:out_chlayout=mono'));
      expect(g, contains('asetnsamples=n=3072'));
      expect(g, contains('asplit=16'));
      for (int i = 0; i < 16; i++) {
        expect(g, contains('bandpass=f=${spectrumBands[i]}:'));
        expect(g, contains('ametadata@hz$i=mode=print'));
      }
      expect('anullsink'.allMatches(g), hasLength(16));
      expect('astats=metadata=1:reset=1'.allMatches(g), hasLength(16));
    });

    test('均衡器段在分流之前，频谱看到均衡后的声音', () {
      final String af = combinedAfValue(
        <double>[3, 0, 0, 0, 0, 0, 0, 0, 0, -2],
        spectrum: true,
      );
      expect(af, startsWith('lavfi=[equalizer=f=31:'));
      expect(af.indexOf('equalizer=f=16000'), lessThan(af.indexOf('asplit=2')));
      expect(af, endsWith('anullsink]'));
    });

    test('不挂频谱时退化为纯均衡器，全 0 为空串', () {
      expect(
        combinedAfValue(List<double>.filled(10, 0), spectrum: false),
        '',
      );
      final String af = combinedAfValue(
        <double>[0, 0, 0, 0, 4, 0, 0, 0, 0, 0],
        spectrum: false,
      );
      expect(af, 'lavfi=[equalizer=f=500:width_type=o:width=1:g=4]');
      // 挂频谱但均衡器关：图以分流开头。
      expect(
        combinedAfValue(List<double>.filled(10, 0), spectrum: true),
        startsWith('lavfi=[asplit=2'),
      );
    });

    test('帧率约 15.6Hz', () {
      expect(spectrumFps, closeTo(15.625, 0.01));
    });
  });

  group('spectrumLevelAt', () {
    test('插值与边界', () {
      final List<double> levels = <double>[0, 1];
      expect(spectrumLevelAt(levels, 0), 0);
      expect(spectrumLevelAt(levels, 0.5), 0.5);
      expect(spectrumLevelAt(levels, 1), 1);
      expect(spectrumLevelAt(levels, -1), 0);
      expect(spectrumLevelAt(levels, 2), 1);
      expect(spectrumLevelAt(const <double>[], 0.5), 0);
    });
  });
}
