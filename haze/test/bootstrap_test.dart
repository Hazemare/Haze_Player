import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/app/bootstrap.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/prefs/settings.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/features/player/player_page.dart';
import 'package:haze/player/playback_controller.dart';
import 'package:haze/player/player_engine.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlatformPlayer extends PlatformPlayer {
  _FakePlatformPlayer() : super(configuration: const PlayerConfiguration());

  @override
  // ignore: must_call_super
  Future<void> dispose() async {}
}

Player _fakePlayer() => Player(platformPlayer: _FakePlatformPlayer());

class _FakeVideoController extends VideoController {
  _FakeVideoController(super.player) {
    // 主机平台没有 VideoController 实现，构造器会异步 completeError；
    // 测试只关心引擎是否把控制器交出来，吞掉这条平台错误。
    platform.future.ignore();
  }
}

MediaEntry _audioEntry() {
  return MediaEntry(
    item: MediaItem(
      id: 'song',
      libraryId: 'lib',
      path: '/song.mp3',
      title: 'song',
      kind: MediaKind.audio,
      ext: 'mp3',
      size: 1,
      mtimeMs: 0,
      durationMs: 1000,
      width: 0,
      height: 0,
      fingerprint: 'song',
      addedAt: DateTime(2026),
    ),
    progress: null,
    libraryName: '音乐库',
    sourceId: 'src',
    sourceKind: SourceKind.localFolder,
    treeUri: '',
  );
}

void main() {
  testWidgets('初始化挂起时首帧是可见启动页，不是黑屏', (tester) async {
    final Completer<Widget> never = Completer<Widget>();
    await tester.pumpWidget(HazeBootstrap(initializer: () => never.future));
    await tester.pump();
    expect(find.text('Haze'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('初始化失败显示错误页+重试', (tester) async {
    await tester.pumpWidget(HazeBootstrap(
      initializer: () async => throw StateError('prefs 挂了'),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('启动失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('初始化成功进入主界面', (tester) async {
    await tester.pumpWidget(HazeBootstrap(
      initializer: () async =>
          const MaterialApp(home: Scaffold(body: Text('主界面'))),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('主界面'), findsOneWidget);
  });

  test('runBootStep 超时/抛错降级返回 false，不挂起', () async {
    final bool timedOut = await runBootStep(
      'hang',
      () => Completer<void>().future,
      timeout: const Duration(milliseconds: 50),
    );
    expect(timedOut, isFalse);
    final bool threw = await runBootStep('boom', () => throw StateError('x'));
    expect(threw, isFalse);
    final bool ok = await runBootStep('ok', () {});
    expect(ok, isTrue);
  });

  test('PlayerEngine 构造不建 mpv，首帧安全', () async {
    final PlayerEngine engine = PlayerEngine();
    expect(engine.isCreated, isFalse);
    expect(engine.playing, isFalse);
    expect(engine.position, Duration.zero);
    await engine.pause();
    await engine.toggle();
    await engine.setRate(1.5);
    expect(engine.rate, 1.5);
    expect(engine.isCreated, isFalse);
    await engine.dispose();
  });

  test('MediaKit 未初始化/初始化失败时访问 video 不抛，返回 null', () async {
    int playerFactoryCalls = 0;
    final PlayerEngine engine = PlayerEngine(
      mediaKitInitializer: () => throw StateError(
        'MediaKit.ensureInitialized must be called before using any API',
      ),
      playerFactory: () {
        playerFactoryCalls++;
        return _fakePlayer();
      },
      videoControllerFactory: _FakeVideoController.new,
    );

    expect(engine.videoOrNull, isNull);
    expect(engine.playerOrNull, isNull);
    expect(engine.player, isNull);
    expect(engine.isCreated, isFalse);
    expect(engine.initializationError, isA<StateError>());
    expect(playerFactoryCalls, 0);

    final ProviderContainer container = ProviderContainer(
      overrides: [engineProvider.overrideWithValue(engine)],
    );
    addTearDown(container.dispose);
    expect(container.read(videoControllerProvider), isNull);
    await engine.dispose();
  });

  testWidgets('MediaKit 初始化成功后才构造 Player/VideoController', (tester) async {
    int initializerCalls = 0;
    int playerFactoryCalls = 0;
    final PlayerEngine engine = PlayerEngine(
      mediaKitInitializer: () => initializerCalls++,
      playerFactory: () {
        playerFactoryCalls++;
        return _fakePlayer();
      },
      videoControllerFactory: _FakeVideoController.new,
    );

    expect(engine.isCreated, isFalse);
    expect(initializerCalls, 0);
    final VideoController? controller = engine.videoOrNull;
    expect(controller, isNotNull);
    expect(engine.isCreated, isTrue);
    expect(initializerCalls, 1);
    expect(playerFactoryCalls, 1);
    // 再次访问复用已构造实例，不重复初始化/构造。
    expect(identical(engine.videoOrNull, controller), isTrue);
    expect(initializerCalls, 1);
    expect(playerFactoryCalls, 1);
    await tester.pump();
    // fake 平台流的订阅取消在 fake-async 区可能不完成；本用例只验构造，
    // 不把替身 teardown 当成功能断言。
    unawaited(engine.dispose());
  });

  testWidgets('音频播放页首帧 build 不触发 Player 构造', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    int playerFactoryCalls = 0;
    final PlayerEngine engine = PlayerEngine(
      mediaKitInitializer: () => throw StateError('not initialized'),
      playerFactory: () {
        playerFactoryCalls++;
        return _fakePlayer();
      },
      videoControllerFactory: _FakeVideoController.new,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          engineProvider.overrideWithValue(engine),
        ],
        child: MaterialApp(home: PlayerPage(entry: _audioEntry())),
      ),
    );

    // 只断言首帧 build：postFrame 的 playEntry 属于真正播放动作，
    // 可以构造引擎；build 本身绝不能因为 watch 视频控制器提前构造。
    expect(playerFactoryCalls, 0);
    expect(engine.isCreated, isFalse);
    expect(find.text('song'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await engine.dispose();
  });
}
