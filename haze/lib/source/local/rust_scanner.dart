import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../core/rust_core.dart';
import '../../data/db/database.dart';
import '../../data/repo/media_repo.dart';
import '../../domain/enums.dart';
import '../../platform/storage_channel.dart';
import '../../src/rust/api.dart' as rust_api;
import 'folder_scanner.dart' show ScanProgress;

/// Rust 文件夹扫描（haze-scanner）的 Dart 入口，接口与
/// [FolderScanner.scan] 一致，导入流程可按开关切换。
///
/// 目录列举与文件头字节经 FRB 事件流回调供数：这里转发已有
/// Kotlin 通道（`listChildren` / `readHead`），标签由 Rust
/// lofty 解析。扫描结果整表返回后分批入库；仅完整扫描
/// （complete）才判定 missing，与 Dart 版同语义（高危 bug 2/3/4）。
///
/// 本类任何抛错都发生在写库之前（结果整表返回），调用方据此
/// 安全回退 Dart [FolderScanner] 全量重扫。设置默认关：
/// 扫描结果未经真机与 Dart 版逐条比对。
class RustFolderScanner {
  RustFolderScanner(this._repo);

  final MediaRepository _repo;

  static const int _batchSize = 200;
  static int _tokenCounter = 0;

  /// 返回入库的媒体条数。取消时返回已写入的数量。
  Future<int> scan({
    required String libraryId,
    required String treeUri,
    required String rootDocumentId,
    void Function(ScanProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!await RustCore.ensureInitialized()) {
      throw StateError('Rust 核心初始化失败');
    }
    final String token =
        'scan-${DateTime.now().microsecondsSinceEpoch}-${_tokenCounter++}';
    final Completer<rust_api.ScanReport> done =
        Completer<rust_api.ScanReport>();

    // 取消轮询：导入流程的取消标志是同步回调，定时转发给 Rust。
    Timer? cancelTimer;
    if (isCancelled != null) {
      cancelTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
        if (isCancelled()) {
          rust_api.scanCancel(cancelToken: token);
        }
      });
    }

    final StreamSubscription<rust_api.ScanEvent> sub = rust_api
        .scanSafLibrary(
          cancelToken: token,
          libraryId: libraryId,
          treeUri: treeUri,
          rootDocumentId: rootDocumentId,
          // SAF 目录树授权覆盖音视频两类，与 Dart FolderScanner 一致。
          audioGranted: true,
          videoGranted: true,
          withTags: true,
        )
        .listen(
          (rust_api.ScanEvent event) => _onEvent(event, onProgress, done),
          onError: (Object e) {
            if (!done.isCompleted) done.completeError(e);
          },
          onDone: () {
            if (!done.isCompleted) {
              done.completeError(StateError('Rust 扫描事件流提前结束'));
            }
          },
        );

    final rust_api.ScanReport report;
    try {
      report = await done.future;
    } finally {
      cancelTimer?.cancel();
      await sub.cancel();
    }

    // 整表返回后分批入库，映射与 Dart FolderScanner 逐字段一致。
    int written = 0;
    final Set<String> aliveIds = <String>{};
    final DateTime now = DateTime.now();
    for (int start = 0; start < report.items.length; start += _batchSize) {
      final int end = start + _batchSize > report.items.length
          ? report.items.length
          : start + _batchSize;
      final List<MediaItemsCompanion> batch = <MediaItemsCompanion>[];
      for (int i = start; i < end; i++) {
        final rust_api.ScannedMedia item = report.items[i];
        aliveIds.add(item.id);
        batch.add(
          MediaItemsCompanion.insert(
            id: item.id,
            libraryId: libraryId,
            path: item.path,
            docId: Value<String?>(item.docId),
            title: item.title,
            kind: item.kind == 1 ? MediaKind.audio : MediaKind.video,
            ext: item.ext,
            size: item.size,
            mtimeMs: item.mtimeMs,
            durationMs: Value<int>(item.durationMs),
            album: Value<String?>(item.album),
            artist: Value<String?>(item.artist),
            genre: Value<String?>(item.genre),
            year: Value<int?>(item.year),
            trackNo: Value<int?>(item.trackNo),
            fingerprint: item.fingerprint,
            addedAt: now,
            // 扫到了就不是缺失：显式清 missingAt（高危 bug 4）。
            missingAt: const Value<DateTime?>(null),
          ),
        );
      }
      await _repo.upsertScanned(batch);
      written += batch.length;
    }

    // 仅完整扫描才判定缺失（高危 bug 2），与 Dart 版同一道闸；
    // 目录删空（written=0）也要标，与 Dart 版一致。
    if (report.complete) {
      await _repo.markMissing(libraryId: libraryId, aliveIds: aliveIds);
    }
    return written;
  }

  void _onEvent(
    rust_api.ScanEvent event,
    void Function(ScanProgress progress)? onProgress,
    Completer<rust_api.ScanReport> done,
  ) {
    switch (event.kind) {
      case 0: // 列举请求
        unawaited(_serveList(event));
      case 1: // 读头请求
        unawaited(_serveHead(event));
      case 2: // 进度
        onProgress?.call(
          ScanProgress(
            directoriesSeen: event.directoriesSeen,
            filesSeen: event.filesSeen,
            mediaFound: event.mediaFound,
            currentPath: event.currentPath,
          ),
        );
      case 3: // 完成
        final rust_api.ScanReport? report = event.report;
        if (!done.isCompleted) {
          if (report != null) {
            done.complete(report);
          } else {
            done.completeError(StateError('Rust 扫描完成事件缺少报告'));
          }
        }
      default:
        debugPrint('[scan] 未知 Rust 扫描事件 kind=${event.kind}');
    }
  }

  Future<void> _serveList(rust_api.ScanEvent event) async {
    try {
      final List<SafEntry> children = await StorageChannel.listChildren(
        treeUri: event.treeUri,
        documentId: event.documentId,
      );
      rust_api.scanProvideList(
        requestId: event.requestId,
        entries: <rust_api.SafListedEntry>[
          for (final SafEntry e in children)
            rust_api.SafListedEntry(
              documentId: e.documentId,
              name: e.name,
              isDir: e.isDir,
              size: e.size,
              mtimeMs: e.mtimeMs,
            ),
        ],
        error: '',
      );
    } catch (e) {
      // 单目录读失败：扫描不完整、不判定 missing（与 Dart 版一致）。
      rust_api.scanProvideList(
        requestId: event.requestId,
        entries: const <rust_api.SafListedEntry>[],
        error: '$e',
      );
    }
  }

  Future<void> _serveHead(rust_api.ScanEvent event) async {
    try {
      final Uint8List bytes = await StorageChannel.readHead(
        treeUri: event.treeUri,
        documentId: event.documentId,
        maxBytes: event.maxBytes,
      );
      rust_api.scanProvideHead(
        requestId: event.requestId,
        bytes: bytes,
        error: '',
      );
    } catch (e) {
      rust_api.scanProvideHead(
        requestId: event.requestId,
        bytes: const <int>[],
        error: '$e',
      );
    }
  }
}
