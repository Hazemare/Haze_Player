import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/core/format.dart';
import 'package:haze/core/rust_core.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/db/rust_db.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/prefs/settings.dart';
import 'package:haze/data/repo/playlist_repo.dart';
import 'package:haze/domain/enums.dart';
import 'package:haze/domain/library_rules.dart';
import 'package:haze/domain/media_query.dart';
import 'package:haze/player/resume_policy.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';

/// Rust 接入阶段3 的 Dart 侧接线测试。
///
/// 测试环境没有 Rust .so，RustCore 未初始化：所有决策必须走
/// Dart 回退且结果与 Rust 单测锁定的向量一致（haze-core tests）。
/// 真机上 Rust 可用时走同步桥接，语义由两边向量共同锁定。

MediaEntry _entry(
  String title, {
  String artist = '',
  String album = '',
  String ext = 'flac',
  String libraryName = '音乐',
}) {
  return MediaEntry(
    item: MediaItem(
      id: title,
      libraryId: 'lib',
      path: '/$title.$ext',
      title: title,
      kind: MediaKind.audio,
      ext: ext,
      size: 0,
      mtimeMs: 0,
      durationMs: 0,
      width: 0,
      height: 0,
      artist: artist,
      album: album,
      fingerprint: title,
      addedAt: DateTime(2026),
    ),
    progress: null,
    libraryName: libraryName,
    sourceId: 'src',
    sourceKind: SourceKind.localFolder,
    treeUri: '',
    album: album,
  );
}

void main() {
  group('RustCore 未初始化时全部回退', () {
    test('决策包装返回 null，调用方用 Dart 实现', () {
      expect(RustCore.available, isFalse);
      expect(
        RustCore.queueNextIndex(
          length: 3,
          current: 0,
          loopMode: 0,
          shufflePick: 0,
        ),
        isNull,
      );
      expect(
        RustCore.queuePreviousAction(
          length: 3,
          current: 1,
          loopMode: 0,
          positionMs: 5000,
          shufflePick: 0,
        ),
        isNull,
      );
      expect(RustCore.loopModeNext(0), isNull);
      expect(
        RustCore.isCompleted(positionMs: 1, durationMs: 2, threshold: 0.95),
        isNull,
      );
      expect(RustCore.shouldFlushForLifecycle(3), isNull);
      expect(
        RustCore.shouldApplySnapshot(snapshotUpdatedAtMs: 2, dbUpdatedAtMs: 1),
        isNull,
      );
      expect(RustCore.clampSeekMs(targetMs: 5, durationMs: 10), isNull);
      expect(RustCore.progressRatio(positionMs: 1, durationMs: 2), isNull);
      expect(RustCore.isValidReorder(<String>['a'], <String>['a']), isNull);
      expect(RustCore.toggleFavorite(true), isNull);
      final (bool viaRust, plan) = RustCore.planProgressSave(
        positionMs: 60000,
        durationMs: 180000,
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(viaRust, isFalse);
      expect(plan, isNull);
    });
  });

  group('Dart 回退向量与 Rust 单测一致', () {
    test('ResumePolicy 公开 API 走回退且语义不变', () {
      // planSave：与 Rust plan_progress_save 向量一致
      expect(
        ResumePolicy.planSave(
          position: Duration.zero,
          duration: Duration.zero,
          forceCompleted: false,
          threshold: 0.95,
        ),
        isNull,
      );
      final ProgressSavePlan? plan = ResumePolicy.planSave(
        position: const Duration(seconds: 60),
        duration: const Duration(seconds: 180),
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(plan?.position, const Duration(seconds: 60));
      expect(plan?.completed, isFalse);
      final ProgressSavePlan? done = ResumePolicy.planSave(
        position: const Duration(seconds: 170),
        duration: const Duration(seconds: 180),
        forceCompleted: false,
        threshold: 0.95,
      );
      expect(done?.position, Duration.zero);
      expect(done?.completed, isTrue);

      // planResume：与 Rust plan_resume_start_ms 向量一致
      Duration resume({
        bool auto = true,
        bool missing = false,
        int pos = 60,
        bool completed = false,
      }) {
        return ResumePolicy.planResume(
          autoResume: auto,
          entryMissing: missing,
          savedPosition: Duration(seconds: pos),
          savedDuration: const Duration(seconds: 180),
          entryDuration: const Duration(seconds: 180),
          savedCompleted: completed,
          threshold: 0.95,
        );
      }

      expect(resume(), const Duration(seconds: 60));
      expect(resume(auto: false), Duration.zero);
      expect(resume(missing: true), Duration.zero);
      expect(resume(completed: true), Duration.zero);
      expect(resume(pos: 3), Duration.zero);
      expect(resume(pos: 170), Duration.zero);

      expect(
        ResumePolicy.isCompleted(
          position: const Duration(seconds: 170),
          duration: const Duration(seconds: 180),
          threshold: 0.95,
        ),
        isTrue,
      );
      expect(
        ResumePolicy.shouldFlushForLifecycle(AppLifecycleState.resumed),
        isFalse,
      );
      expect(
        ResumePolicy.shouldFlushForLifecycle(AppLifecycleState.hidden),
        isTrue,
      );
      expect(
        ResumePolicy.shouldFlushForLifecycle(AppLifecycleState.detached),
        isTrue,
      );
      expect(
        ResumePolicy.shouldApplySnapshot(
          snapshotUpdatedAtMs: 2000,
          dbUpdatedAtMs: 1000,
        ),
        isTrue,
      );
      expect(
        ResumePolicy.shouldApplySnapshot(
          snapshotUpdatedAtMs: 0,
          dbUpdatedAtMs: null,
        ),
        isFalse,
      );
    });

    test('clampProgress 回退与 Rust progress_ratio 一致', () {
      expect(
        clampProgress(const Duration(seconds: 30), const Duration(seconds: 60)),
        0.5,
      );
      expect(
        clampProgress(const Duration(seconds: 90), const Duration(seconds: 60)),
        1.0,
      );
      expect(clampProgress(const Duration(seconds: 30), Duration.zero), 0);
    });

    test('搜索评分回退与 Rust search_match_score 向量一致', () {
      final MediaEntry sunny = _entry('晴天', artist: '周杰伦', album: '叶惠美');
      expect(searchMatchScoreDart(sunny, '周杰伦 叶惠美'), 110);
      expect(searchMatchScoreDart(sunny, '晴'), 100);
      expect(searchMatchScoreDart(sunny, 'flac'), 40);
      expect(searchMatchScoreDart(sunny, '不存在'), isNull);
      expect(searchMatchScoreDart(sunny, '  '), isNull);
      expect(searchMatchScoreDart(sunny, '周杰伦 不存在'), isNull);
    });

    test('searchMediaEntries 命中集不变且按分排序', () {
      final List<MediaEntry> pool = <MediaEntry>[
        _entry('我的晴天', artist: '别人', album: 'x'),
        _entry('晴天', artist: '周杰伦', album: '叶惠美'),
        _entry('夜曲', artist: '周杰伦', album: '十一月的萧邦'),
      ];
      // 标题前缀（100）排在标题包含（80）之前
      expect(
        searchMediaEntries(pool, '晴天').map((MediaEntry e) => e.title),
        <String>['晴天', '我的晴天'],
      );
      // 命中集与旧 mediaMatchesQuery 一致
      for (final String q in <String>[
        '周杰伦',
        '晴',
        'flac',
        '音乐',
        '不存在',
        '周杰伦 叶惠美',
      ]) {
        final Set<String> oldSet = pool
            .where((MediaEntry e) => mediaMatchesQuery(e, q))
            .map((MediaEntry e) => e.title)
            .toSet();
        final Set<String> newSet = searchMediaEntries(
          pool,
          q,
        ).map((MediaEntry e) => e.title).toSet();
        expect(newSet, oldSet, reason: q);
      }
      expect(searchMediaEntries(pool, ''), isEmpty);
    });

    test('重排校验与收藏切换回退向量', () {
      expect(
        isValidReorderDart(<String>['a', 'b'], <String>['b', 'a']),
        isTrue,
      );
      expect(
        isValidReorderDart(<String>['a', 'b'], <String>['a', 'a']),
        isFalse,
      );
      expect(isValidReorderDart(<String>['a'], <String>['a', 'b']), isFalse);
      expect(toggleFavoriteDart(false), isTrue);
      expect(toggleFavoriteDart(true), isFalse);
    });
  });

  group('播放列表重排校验接线', () {
    test('非法顺序拒绝且不写，合法顺序生效', () async {
      final HazeDatabase db = HazeDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.sources)
          .insert(
            SourcesCompanion.insert(
              id: 'src',
              kind: SourceKind.localFolder,
              name: '本地',
              createdAt: DateTime(2026),
            ),
          );
      await db
          .into(db.libraries)
          .insert(
            LibrariesCompanion.insert(
              id: 'lib',
              sourceId: 'src',
              rootPath: '/music',
              displayName: '音乐',
            ),
          );
      for (final String id in <String>['m1', 'm2']) {
        await db
            .into(db.mediaItems)
            .insert(
              MediaItemsCompanion.insert(
                id: id,
                libraryId: 'lib',
                path: '/$id.mp3',
                title: id,
                kind: MediaKind.audio,
                ext: 'mp3',
                size: 0,
                mtimeMs: 0,
                fingerprint: id,
                addedAt: DateTime(2026),
              ),
            );
      }
      final PlaylistRepository repo = PlaylistRepository(db);
      final String playlistId = await repo.create('列表');
      await repo.addItems(playlistId, <String>['m1', 'm2']);
      final List<PlaylistItem> items = await db.select(db.playlistItems).get();
      final List<String> ids = <String>[
        for (final PlaylistItem i in items) i.id,
      ];

      // 丢条目 / 混入外来 id：拒绝，position 不变
      expect(await repo.reorder(playlistId, <String>[ids.first]), isFalse);
      expect(
        await repo.reorder(playlistId, <String>[ids.first, '外来']),
        isFalse,
      );
      final List<PlaylistItem> afterBad =
          await (db.select(db.playlistItems)
                ..orderBy(<OrderingTerm Function($PlaylistItemsTable)>[
                  (PlaylistItems t) => OrderingTerm.asc(t.position),
                ]))
              .get();
      expect(afterBad.map((PlaylistItem i) => i.mediaId), <String>['m1', 'm2']);

      // 合法排列：生效
      expect(await repo.reorder(playlistId, ids.reversed.toList()), isTrue);
      final List<PlaylistItem> afterGood =
          await (db.select(db.playlistItems)
                ..orderBy(<OrderingTerm Function($PlaylistItemsTable)>[
                  (PlaylistItems t) => OrderingTerm.asc(t.position),
                ]))
              .get();
      expect(afterGood.map((PlaylistItem i) => i.mediaId), <String>[
        'm2',
        'm1',
      ]);
    });
  });

  group('Rust 开关设置', () {
    test('默认决策开、网关/扫描/数据库关；改选落盘且同步门面', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final ProviderContainer container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      addTearDown(() => RustCore.rulesEnabled = true);
      addTearDown(() => RustDb.enabled = false);

      final AppSettings settings = container.read(settingsProvider);
      expect(settings.rustCoreRulesEnabled, isTrue);
      expect(settings.rustGatewayEnabled, isFalse);
      expect(settings.rustScannerEnabled, isFalse);
      expect(settings.rustDbEnabled, isFalse);
      expect(RustDb.enabled, isFalse);
      expect(RustCore.rulesEnabled, isTrue);

      final SettingsController controller = container.read(
        settingsProvider.notifier,
      );
      controller.setRustCoreRulesEnabled(false);
      controller.setRustGatewayEnabled(true);
      controller.setRustScannerEnabled(true);
      controller.setRustDbEnabled(true);
      expect(RustCore.rulesEnabled, isFalse);
      expect(prefs.getBool('settings.rustCoreRulesEnabled'), isFalse);
      expect(prefs.getBool('settings.rustGatewayEnabled'), isTrue);
      expect(prefs.getBool('settings.rustScannerEnabled'), isTrue);
      expect(prefs.getBool('settings.rustDbEnabled'), isTrue);
      expect(RustDb.enabled, isTrue);

      // 新容器模拟重启：从同一 prefs 读回，门面同步关闭状态。
      final ProviderContainer container2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container2.dispose);
      expect(container2.read(settingsProvider).rustCoreRulesEnabled, isFalse);
      expect(container2.read(settingsProvider).rustGatewayEnabled, isTrue);
      expect(RustCore.rulesEnabled, isFalse);
    });
  });
}
