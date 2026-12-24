import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models/media_entry.dart';

/// 播放器暴露给系统媒体会话的那几个动作。
///
/// 用一个接口而不是直接持有 `PlaybackController`，是为了避免双向依赖：
/// 控制器要知道"把状态推给谁"，会话层要知道"命令交给谁"，
/// 两边都指向这个接口就都只依赖一层。
abstract interface class HazePlaybackBridge {
  Future<void> bridgePlay();
  Future<void> bridgePause();
  Future<void> bridgeSeek(Duration to);
  Future<void> bridgeNext();
  Future<void> bridgePrevious();
  Future<void> bridgeStop();

  /// 用户从最近任务划掉 App：立即保存进度（尽力而为，见控制器实现）。
  Future<void> bridgeTaskRemoved();
}

/// 媒体会话 + 常驻通知。
///
/// Android 上没有 iOS 那种灵动岛，能做的是 MediaSession：
/// 锁屏、通知栏、耳机线控、蓝牙按键、车机都读它；HyperOS 会把它渲染成
/// 顶部那条胶囊。这套东西同时也是"后台播放"的前置——没有前台 Service
/// 和媒体会话，切到后台系统就会掐掉音频。
class HazeAudioHandler extends BaseAudioHandler {
  HazeAudioHandler();

  HazePlaybackBridge? _bridge;

  /// 上一次推给系统的条目 id。位置每几百毫秒变一次，但条目只在切歌时变，
  /// 拿它挡一下，避免把同一个 MediaItem 反复塞进通知。
  String? _publishedId;

  void attach(HazePlaybackBridge bridge) => _bridge = bridge;

  // ---------------------------------------------------------------- 系统 → 应用

  @override
  Future<void> play() async => _bridge?.bridgePlay();

  @override
  Future<void> pause() async => _bridge?.bridgePause();

  @override
  Future<void> seek(Duration position) async => _bridge?.bridgeSeek(position);

  @override
  Future<void> skipToNext() async => _bridge?.bridgeNext();

  @override
  Future<void> skipToPrevious() async => _bridge?.bridgePrevious();

  @override
  Future<void> stop() async {
    await _bridge?.bridgeStop();
    playbackState.add(playbackState.value.copyWith(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
    await super.stop();
  }

  /// 划掉最近任务：audio_service 前台服务收到 onTaskRemoved 后转发到这里。
  /// 先让控制器把进度落库+快照同步落盘，再停服务。进程随后可能被系统
  /// 回收，所以保存必须排在 stop 之前且有超时上限（控制器内处理）。
  @override
  Future<void> onTaskRemoved() async {
    await _bridge?.bridgeTaskRemoved();
    await super.onTaskRemoved();
  }

  // ---------------------------------------------------------------- 应用 → 系统

  /// 换条目时调。只在这里更新通知的标题/艺人/时长。
  void publishItem(MediaEntry entry) {
    if (_publishedId == entry.id) return;
    _publishedId = entry.id;
    mediaItem.add(
      MediaItem(
        id: entry.id,
        title: entry.title,
        artist: entry.artistName.isEmpty ? null : entry.artistName,
        album: entry.album.isEmpty ? null : entry.album,
        duration: entry.duration > Duration.zero ? entry.duration : null,
        // 没有封面就不填 artUri：填一个打不开的地址，通知栏会留一块灰。
        // 等做封面提取（内嵌图或视频首帧）之后再补。
      ),
    );
  }

  /// 播放状态变化时调：开播、暂停、切歌、拖动、倍速。
  ///
  /// **不要每个位置回调都调**。`updatePosition` 只是"从这一刻起的位置基准"，
  /// 系统会按 `speed` 自己往前推，所以每 200 毫秒推一次纯属浪费电量。
  void publishState({
    required bool playing,
    required Duration position,
    required double speed,
    bool buffering = false,
    bool completed = false,
  }) {
    playbackState.add(
      PlaybackState(
        controls: <MediaControl>[
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const <MediaAction>{
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        // 折叠态只放这三个键，跟系统默认媒体通知一致。
        androidCompactActionIndices: const <int>[0, 1, 2],
        processingState: completed
            ? AudioProcessingState.completed
            : (buffering ? AudioProcessingState.buffering : AudioProcessingState.ready),
        playing: playing,
        updatePosition: position,
        speed: speed,
      ),
    );
  }

  /// 停掉会话（没有正在播放的东西时）。通知随之消失。
  void publishIdle() {
    _publishedId = null;
    mediaItem.add(null);
    playbackState.add(PlaybackState(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
  }
}

/// 由 `main()` 在 `AudioService.init` 之后覆盖。
///
/// 为空是正常情况：媒体会话初始化失败（例如系统不给前台服务）时，
/// 播放本身必须照常可用，不能因为通知起不来就整个播不了。
final audioHandlerProvider = Provider<HazeAudioHandler?>((Ref ref) => null);
