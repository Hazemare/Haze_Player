import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/db/db_provider.dart';
import '../../data/prefs/settings.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../platform/storage_channel.dart';
import '../../source/local/folder_scanner.dart';
import '../../source/local/rust_scanner.dart';
import '../../domain/enums.dart';
/// 导入流程的状态机。
@immutable
class ImportState {
  const ImportState({
    this.running = false,
    this.picking = false,
    this.libraryName,
    this.scannedDirectories = 0,
    this.filesSeen = 0,
    this.mediaFound = 0,
    this.written = 0,
    this.finished = false,
    this.cancelled = false,
    this.error,
  });

  final bool running;
  final bool picking;
  final String? libraryName;
  final int scannedDirectories;
  final int filesSeen;
  final int mediaFound;
  final int written;
  final bool finished;
  final bool cancelled;
  final String? error;

  ImportState copyWith({
    bool? running,
    bool? picking,
    String? libraryName,
    int? scannedDirectories,
    int? filesSeen,
    int? mediaFound,
    int? written,
    bool? finished,
    bool? cancelled,
    String? error,
    bool clearError = false,
  }) {
    return ImportState(
      running: running ?? this.running,
      picking: picking ?? this.picking,
      libraryName: libraryName ?? this.libraryName,
      scannedDirectories: scannedDirectories ?? this.scannedDirectories,
      filesSeen: filesSeen ?? this.filesSeen,
      mediaFound: mediaFound ?? this.mediaFound,
      written: written ?? this.written,
      finished: finished ?? this.finished,
      cancelled: cancelled ?? this.cancelled,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// 驱动"选文件夹 → 建库 → 递归扫描 → 入库"这条链路。
class ImportController extends Notifier<ImportState> {
  bool _cancelRequested = false;

  @override
  ImportState build() => const ImportState();

  void cancel() {
    if (state.running) {
      _cancelRequested = true;
      state = state.copyWith(cancelled: true);
    }
  }

  /// 选择文件夹并扫描。返回新库；用户取消则返回 null。
  Future<LibraryView?> pickAndImport() async {
    if (state.running) return null;

    state = const ImportState(picking: true);

    final PickedTree? tree = await StorageChannel.pickDirectory();
    if (tree == null) {
      state = const ImportState();
      return null;
    }

    _cancelRequested = false;
    state = ImportState(running: true, picking: false, libraryName: tree.name);

    try {
      final LibraryView library = await addLocalFolder(
        ref.read(databaseProvider),
        tree,
        rootDocumentId: tree.documentId,
      );

      final int written = await _scanLibrary(
        libraryId: library.id,
        treeUri: tree.uri,
        rootDocumentId: tree.documentId,
        isCancelled: () => _cancelRequested,
        onProgress: (ScanProgress p) {
          if (!ref.mounted) return;
          state = state.copyWith(
            scannedDirectories: p.directoriesSeen,
            filesSeen: p.filesSeen,
            mediaFound: p.mediaFound,
          );
        },
      );

      await updateLibraryStats(ref.read(databaseProvider), libraryId: library.id);

      state = state.copyWith(
        running: false,
        finished: true,
        written: written,
      );
      return library;
    } catch (e) {
      state = state.copyWith(running: false, error: '扫描失败：$e');
      return null;
    }
  }

  /// 按开关选扫描器：Rust 扫描（SAF 列举回调 + lofty）失败时
  /// 回退 Dart FolderScanner 全量重扫——Rust 版写库前整表返回，
  /// 抛错时尚未写入，回退不会重复入库。
  Future<int> _scanLibrary({
    required String libraryId,
    required String treeUri,
    required String rootDocumentId,
    required bool Function() isCancelled,
    required void Function(ScanProgress progress) onProgress,
  }) async {
    final MediaRepository repo = ref.read(mediaRepositoryProvider);
    if (ref.read(settingsProvider).rustScannerEnabled) {
      try {
        return await RustFolderScanner(repo).scan(
          libraryId: libraryId,
          treeUri: treeUri,
          rootDocumentId: rootDocumentId,
          isCancelled: isCancelled,
          onProgress: onProgress,
        );
      } catch (e) {
        debugPrint('[scan] Rust 扫描失败，回退 Dart 扫描：$e');
      }
    }
    return FolderScanner(repo).scan(
      libraryId: libraryId,
      treeUri: treeUri,
      rootDocumentId: rootDocumentId,
      isCancelled: isCancelled,
      onProgress: onProgress,
    );
  }

  /// 重扫一个已存在的库。
  ///
  /// 不需要重新选目录：建库时已经 `takePersistableUriPermission`，
  /// 树根 documentId 也存在来源的 options 里。这条路径同时也是补读标签的入口。
  Future<int?> rescan(LibraryView library) async {
    if (state.running) return null;
    _cancelRequested = false;
    state = ImportState(running: true, libraryName: library.name);

    try {
      final String raw = await sourceOptionsOf(ref.read(databaseProvider), library.sourceId);
      final String rootId = rootDocumentIdOf(raw);
      if (rootId.isEmpty) {
        state = state.copyWith(running: false, error: '这个库缺少目录句柄，请重新添加文件夹');
        return null;
      }

      final int written = await _scanLibrary(
        libraryId: library.id,
        treeUri: library.rootPath,
        rootDocumentId: rootId,
        isCancelled: () => _cancelRequested,
        onProgress: (ScanProgress p) {
          if (!ref.mounted) return;
          state = state.copyWith(
            scannedDirectories: p.directoriesSeen,
            filesSeen: p.filesSeen,
            mediaFound: p.mediaFound,
          );
        },
      );

      await updateLibraryStats(
        ref.read(databaseProvider),
        libraryId: library.id,
      );

      state = state.copyWith(running: false, finished: true, written: written);
      return written;
    } catch (e) {
      state = state.copyWith(running: false, error: '重扫失败：$e');
      return null;
    }
  }
}

final importControllerProvider =
    NotifierProvider<ImportController, ImportState>(ImportController.new);

/// "选文件夹 → 导入"的 UI 入口：失败时自己弹提示。
///
/// 浏览页与视频库页各写过一份逐字节相同的这段（选目录、判空、报错），
/// 合并成一个函数——以后改提示文案只改这里，不会只改到一半页面。
Future<void> pickFolderAndImport(BuildContext context, WidgetRef ref) async {
  final LibraryView? lib = await ref.read(importControllerProvider.notifier).pickAndImport();
  if (!context.mounted) return;
  if (lib == null) {
    final String? err = ref.read(importControllerProvider).error;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }
}

/// 视频库内容。视频与音频共用一张表，这里只取视频，按加入时间倒序。
final videoLibraryProvider = StreamProvider<List<MediaEntry>>((ref) {
  return ref.watch(mediaRepositoryProvider).watchMedia(kind: MediaKind.video);
});

final musicLibraryProvider = StreamProvider<List<MediaEntry>>((ref) {
  return ref.watch(mediaRepositoryProvider).watchMedia(kind: MediaKind.audio);
});

final albumsProvider = StreamProvider<List<AlbumSummary>>((ref) {
  return ref.watch(mediaRepositoryProvider).watchAlbums();
});

final continueWatchingProvider = StreamProvider<List<MediaEntry>>((ref) {
  return ref.watch(mediaRepositoryProvider).watchContinueWatching();
});
