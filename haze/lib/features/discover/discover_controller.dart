import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../data/repo/discover_repo.dart';
import '../../domain/enums.dart';

/// 「发现」的整体阶段。UI 只按这个枚举分叉，不自己拼状态。
enum DiscoverPhase {
  /// 还没问过权限。
  idle,

  /// 正在弹系统授权框。
  requesting,

  /// 正在扫 MediaStore。
  scanning,

  /// 有数据（也可能扫出来是 0 条）。
  ready,

  /// 用户拒了，或者干脆永久拒绝。
  denied,

  /// 扫描过程出错。
  error,
}

@immutable
class DiscoverState {
  const DiscoverState({
    this.phase = DiscoverPhase.idle,
    this.audioGranted = false,
    this.videoGranted = false,
    this.permanentlyDenied = false,
    this.itemCount = 0,
    this.error,
  });

  final DiscoverPhase phase;
  final bool audioGranted;
  final bool videoGranted;

  /// 被「拒绝且不再询问」——这时再 request 也不会弹窗，只能引导去系统设置。
  final bool permanentlyDenied;

  final int itemCount;
  final String? error;

  /// 拿到任意一种权限就能用：只有音频权限时仍然可以归类音乐。
  bool get hasAnyPermission => audioGranted || videoGranted;
  bool get hasAllPermissions => audioGranted && videoGranted;
  bool get busy =>
      phase == DiscoverPhase.requesting || phase == DiscoverPhase.scanning;

  DiscoverState copyWith({
    DiscoverPhase? phase,
    bool? audioGranted,
    bool? videoGranted,
    bool? permanentlyDenied,
    int? itemCount,
    String? error,
    bool clearError = false,
  }) {
    return DiscoverState(
      phase: phase ?? this.phase,
      audioGranted: audioGranted ?? this.audioGranted,
      videoGranted: videoGranted ?? this.videoGranted,
      permanentlyDenied: permanentlyDenied ?? this.permanentlyDenied,
      itemCount: itemCount ?? this.itemCount,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// 权限 + 扫描的编排。
///
/// 权限按类型分开申请（Android 13+ 是 READ_MEDIA_AUDIO / READ_MEDIA_VIDEO 两条），
/// 只要有一条被允许就继续干活——只给音频权限的用户也应该能看音乐文件夹，
/// 没必要因为视频没授权就整页空白。
class DiscoverController extends Notifier<DiscoverState> {
  @override
  DiscoverState build() {
    // 进页面先看一次现状：已经授权过的用户不该再看到授权卡片。
    unawaited(refreshStatus());
    return const DiscoverState();
  }

  Future<void> refreshStatus() async {
    try {
      final PermissionStatus audio = await Permission.audio.status;
      final PermissionStatus video = await Permission.videos.status;
      final bool anyGranted = audio.isGranted || video.isGranted;
      state = state.copyWith(
        audioGranted: audio.isGranted,
        videoGranted: video.isGranted,
        permanentlyDenied:
            audio.isPermanentlyDenied || video.isPermanentlyDenied,
        phase: anyGranted ? DiscoverPhase.ready : DiscoverPhase.idle,
      );
      if (anyGranted) {
        await scan();
      }
    } catch (e) {
      state = state.copyWith(phase: DiscoverPhase.error, error: '$e');
    }
  }

  /// 弹系统授权框。用户点「允许」之后立刻扫一遍，不用再让他多点一次。
  Future<void> requestPermissions() async {
    state = state.copyWith(phase: DiscoverPhase.requesting, clearError: true);
    try {
      final Map<Permission, PermissionStatus> result = await <Permission>[
        Permission.audio,
        Permission.videos,
      ].request();
      final PermissionStatus audio =
          result[Permission.audio] ?? await Permission.audio.status;
      final PermissionStatus video =
          result[Permission.videos] ?? await Permission.videos.status;
      final bool anyGranted = audio.isGranted || video.isGranted;
      state = state.copyWith(
        audioGranted: audio.isGranted,
        videoGranted: video.isGranted,
        permanentlyDenied:
            audio.isPermanentlyDenied || video.isPermanentlyDenied,
        phase: anyGranted ? DiscoverPhase.ready : DiscoverPhase.denied,
      );
      if (anyGranted) {
        await scan();
      }
    } catch (e) {
      state = state.copyWith(phase: DiscoverPhase.error, error: '$e');
    }
  }

  /// 重新扫一遍。用户授权后、或往手机里加了新文件后调它。
  Future<void> scan() async {
    state = state.copyWith(phase: DiscoverPhase.scanning, clearError: true);
    try {
      // 只同步已授权的类型：未授权类型查询返回空集，参与缺失判定会把
      // 该类型全部条目误标 missing。
      final SyncResult result = await ref
          .read(discoverRepositoryProvider)
          .sync(
            grantedKinds: <MediaKind>{
              if (state.audioGranted) MediaKind.audio,
              if (state.videoGranted) MediaKind.video,
            },
          );
      state = state.copyWith(
        phase: DiscoverPhase.ready,
        itemCount: result.total,
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(phase: DiscoverPhase.error, error: '$e');
    }
  }

  /// 永久拒绝后只能去系统设置里改。回到前台时 UI 会重新查一次状态。
  Future<void> openSettings() => openAppSettings();
}

final discoverControllerProvider =
    NotifierProvider<DiscoverController, DiscoverState>(DiscoverController.new);

/// 按文件夹归类的本机媒体。数据库一变就自动重发。
final deviceFoldersProvider = StreamProvider<List<DeviceFolder>>((Ref ref) {
  return ref.watch(discoverRepositoryProvider).watchFolders();
});
