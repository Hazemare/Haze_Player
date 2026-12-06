import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../platform/storage_channel.dart';

/// 一次播放请求解析出来的可播放目标。
class PlayableTarget {
  const PlayableTarget({required this.uri, this.releaseFd});

  /// 交给 mpv 的地址。本地 SAF 文件是 `/proc/self/fd/N`，远程源是 HTTP(S) 或 content 地址。
  final String uri;

  /// 本地 SAF 打开出来的 fd，播放结束必须释放，否则文件句柄会泄漏。
  final int? releaseFd;
}

/// 音轨 / 字幕轨的可读描述，UI 用它渲染选择菜单。
class TrackChoice {
  const TrackChoice({
    required this.id,
    required this.label,
    this.language,
    this.isDefault = false,
  });

  final String id;
  final String label;
  final String? language;
  final bool isDefault;
}

/// 对 `media_kit` 的 `Player` 做一层薄封装。
///
/// 只做三件 mpv 之外必须有人做的事：持有 [VideoController]、管理 fd 生命周期、
/// 把 mpv 的原始轨道信息翻译成 UI 能直接用的 [TrackChoice]。
/// 播放队列、进度落库、睡眠定时这些业务逻辑都在 [PlaybackController] 里，
/// 这样换内核时不必重写业务。
class PlayerEngine {
  PlayerEngine() {
    _player = Player();
    video = VideoController(_player);
    _errorSub = _player.stream.error.listen((String message) {
      debugPrint('[mpv] ERROR: $message');
      _errors.add(message);
    });
    // mpv 的原生日志默认不进 logcat。播放失败时如果只剩"没有进度"这种现象，
    // 排查等于盲猜；订阅 log 流后，打开失败 / 解码器缺失 / fd 不可读都能直接看到原因。
    _logSub = _player.stream.log.listen((PlayerLog log) {
      debugPrint('[mpv] ${log.prefix}: ${log.text}');
    });
  }

  late final Player _player;
  late final VideoController video;
  final StreamController<String> _errors = StreamController<String>.broadcast();
  StreamSubscription<String>? _errorSub;
  StreamSubscription<PlayerLog>? _logSub;

  int? _openFd;

  Player get player => _player;

  Stream<bool> get playingStream => _player.stream.playing;
  Stream<Duration> get positionStream => _player.stream.position;
  Stream<Duration> get durationStream => _player.stream.duration;
  Stream<bool> get bufferingStream => _player.stream.buffering;
  Stream<bool> get completedStream => _player.stream.completed;
  Stream<double> get rateStream => _player.stream.rate;
  Stream<Tracks> get tracksStream => _player.stream.tracks;
  Stream<String> get errors => _errors.stream;

  bool get playing => _player.state.playing;
  Duration get position => _player.state.position;
  Duration get duration => _player.state.duration;
  double get rate => _player.state.rate;
  bool get buffering => _player.state.buffering;

  Future<void> open(PlayableTarget target, {Duration startAt = Duration.zero, bool autoPlay = true}) async {
    _releaseFd();
    _openFd = target.releaseFd;
    debugPrint('[engine] open uri=${target.uri} fd=${target.releaseFd} startAt=$startAt');
    await _player.open(Media(target.uri), play: autoPlay);
    debugPrint(
      '[engine] open 返回 · duration=${_player.state.duration} playing=${_player.state.playing}',
    );
    if (startAt > Duration.zero) {
      // 有些容器在首帧之前 seek 会被忽略，等到有 duration 再定位更稳。
      await _seekWhenReady(startAt);
    }
  }

  Future<void> _seekWhenReady(Duration target) async {
    final Completer<void> done = Completer<void>();
    late final StreamSubscription<Duration> sub;
    sub = durationStream.listen((Duration d) async {
      if (d > Duration.zero && !done.isCompleted) {
        done.complete();
        await sub.cancel();
        await _player.seek(target);
      }
    });
    // 3 秒内拿不到 duration 就放弃续播位置，不要卡住整个打开流程。
    unawaited(Future<void>.delayed(const Duration(seconds: 3), () async {
      if (!done.isCompleted) {
        done.complete();
        await sub.cancel();
        await _player.seek(target);
      }
    }));
    await done.future;
  }

  Future<void> play() => _player.play();
  Future<void> pause() => _player.pause();

  Future<void> toggle() async {
    if (_player.state.playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  Future<void> seek(Duration to) => _player.seek(to);
  Future<void> setRate(double rate) => _player.setRate(rate);
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  /// 外挂字幕。传入可被 mpv 打开的文件路径或 URL。
  Future<void> addSubtitle(String uri) => _player.setSubtitleTrack(SubtitleTrack.uri(uri));

  Future<void> selectAudioTrack(String id) async {
    final AudioTrack? track = _findAudioTrack(id);
    if (track != null) await _player.setAudioTrack(track);
  }

  Future<void> selectSubtitleTrack(String id) async {
    final SubtitleTrack? track = _findSubtitleTrack(id);
    if (track != null) await _player.setSubtitleTrack(track);
  }

  Future<void> disableSubtitle() => _player.setSubtitleTrack(SubtitleTrack.no());

  AudioTrack? _findAudioTrack(String id) {
    for (final AudioTrack t in _player.state.tracks.audio) {
      if (t.id == id) return t;
    }
    return null;
  }

  SubtitleTrack? _findSubtitleTrack(String id) {
    for (final SubtitleTrack t in _player.state.tracks.subtitle) {
      if (t.id == id) return t;
    }
    return null;
  }

  List<TrackChoice> get audioChoices {
    final List<AudioTrack> tracks = _player.state.tracks.audio;
    return <TrackChoice>[
      for (int i = 0; i < tracks.length; i++)
        TrackChoice(
          id: tracks[i].id,
          label: _labelFor(i, tracks[i].title, tracks[i].language),
          language: tracks[i].language,
          isDefault: tracks[i].id == _player.state.track.audio.id,
        ),
    ];
  }

  List<TrackChoice> get subtitleChoices {
    final List<SubtitleTrack> tracks = _player.state.tracks.subtitle;
    return <TrackChoice>[
      for (int i = 0; i < tracks.length; i++)
        TrackChoice(
          id: tracks[i].id,
          label: _labelFor(i, tracks[i].title, tracks[i].language),
          language: tracks[i].language,
          isDefault: tracks[i].id == _player.state.track.subtitle.id,
        ),
    ];
  }

  static String _labelFor(int index, String? title, String? language) {
    final String name = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (language != null && language.trim().isNotEmpty ? language.trim() : '轨道 ${index + 1}');
    final String? lang = (language != null && language.trim().isNotEmpty && name != language)
        ? language.trim()
        : null;
    return lang == null ? name : '$name · $lang';
  }

  void _releaseFd() {
    final int? fd = _openFd;
    _openFd = null;
    if (fd != null) {
      // 释放失败不影响播放，只是句柄会晚一点被系统回收。
      unawaited(StorageChannel.releaseFd(fd).catchError((Object _) {}));
    }
  }

  Future<void> dispose() async {
    _releaseFd();
    await _errorSub?.cancel();
    await _logSub?.cancel();
    await _errors.close();
    await _player.dispose();
  }
}
