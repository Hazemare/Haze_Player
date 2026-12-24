import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../cast/dlna_cast.dart';
import '../../cast/dlna_protocol.dart';
import '../../core/format.dart';
import '../../data/models/media_entry.dart';
import '../../design/sheets.dart';
import '../../player/playback_controller.dart';

/// DLNA 投屏弹层（播放页「更多 → 投屏」）。
///
/// 打开即 SSDP 发现局域网渲染器；选中后把当前条目推过去并暂停本机播放；
/// 会话中显示设备名、进度（2 秒轮询）、播放/暂停、拖动、停止投屏。
/// Chromecast 需 Google Cast SDK，本版未接入，弹层里如实标注。
Future<void> showCastSheet(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  await showHazeGlassSheet<void>(
    context,
    title: '投屏（DLNA）',
    subtitle: '手机与电视需在同一 Wi-Fi；投屏期间本机暂停，文件由手机供流',
    foreground: Colors.white,
    secondaryForeground: Colors.white70,
    maxHeightFactor: 0.75,
    children: <Widget>[_CastPanel(entry: entry)],
  );
}

class _CastPanel extends ConsumerStatefulWidget {
  const _CastPanel({required this.entry});

  final MediaEntry entry;

  @override
  ConsumerState<_CastPanel> createState() => _CastPanelState();
}

class _CastPanelState extends ConsumerState<_CastPanel> {
  List<DlnaRenderer>? _devices;
  bool _discovering = false;
  String? _discoverError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!ref.read(castControllerProvider).active) {
        unawaited(_discover());
      }
    });
  }

  Future<void> _discover() async {
    setState(() {
      _discovering = true;
      _discoverError = null;
    });
    try {
      final List<DlnaRenderer> devices = await DlnaDiscovery.discover();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _discovering = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _discovering = false;
        _discoverError = '发现失败：$e';
      });
    }
  }

  Future<void> _start(DlnaRenderer renderer) async {
    // 本机与电视互斥：先暂停本机，再推流。
    await ref.read(playbackControllerProvider.notifier).pause();
    await ref
        .read(castControllerProvider.notifier)
        .start(renderer, widget.entry);
  }

  @override
  Widget build(BuildContext context) {
    final CastState cast = ref.watch(castControllerProvider);
    if (cast.active) return _session(context, cast);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (cast.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                cast.error!,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          ),
        if (_discovering)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Column(
              children: <Widget>[
                CircularProgressIndicator(color: Colors.white),
                SizedBox(height: 12),
                Text('正在搜索局域网设备…', style: TextStyle(color: Colors.white70)),
              ],
            ),
          )
        else if (_discoverError != null)
          HazeSheetRow(label: _discoverError!, onTap: _discover)
        else if (_devices == null || _devices!.isEmpty) ...<Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '没找到 DLNA 设备。请确认电视/盒子已开机、与手机同一 Wi-Fi，'
                '且电视的 DLNA/投屏功能已开启。',
                style: TextStyle(color: Colors.white70),
              ),
            ),
          ),
          HazeSheetRow(label: '重新搜索', onTap: _discover),
        ] else ...<Widget>[
          for (final DlnaRenderer device in _devices!)
            HazeSheetRow(
              label: device.name,
              subtitle: device.subtitle.isEmpty ? null : device.subtitle,
              onTap: cast.busy ? () {} : () => unawaited(_start(device)),
            ),
          HazeSheetRow(label: '重新搜索', onTap: _discover),
        ],
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '说明：本版支持 DLNA（多数电视/盒子）；Chromecast 需要 '
              'Google Cast 服务，本版未接入。',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ),
        ),
      ],
    );
  }

  Widget _session(BuildContext context, CastState cast) {
    final Duration duration = cast.duration;
    final double ratio = duration.inMilliseconds <= 0
        ? 0
        : (cast.position.inMilliseconds / duration.inMilliseconds)
            .clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '正在投屏到「${cast.renderer!.name}」',
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
          const SizedBox(height: 4),
          Text(
            cast.entry!.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 8),
          Slider(
            value: ratio,
            onChanged: duration.inMilliseconds <= 0
                ? null
                : (double v) {
                    unawaited(
                      ref.read(castControllerProvider.notifier).seek(
                            Duration(
                              milliseconds:
                                  (duration.inMilliseconds * v).round(),
                            ),
                          ),
                    );
                  },
          ),
          Row(
            children: <Widget>[
              Text(
                '${formatDuration(cast.position)} / ${formatDuration(duration)}',
                style: const TextStyle(color: Colors.white70),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => unawaited(
                  ref.read(castControllerProvider.notifier).togglePlay(),
                ),
                child: Text(cast.playing ? '暂停' : '播放'),
              ),
              TextButton(
                onPressed: () async {
                  await ref.read(castControllerProvider.notifier).stop();
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: const Text('停止投屏'),
              ),
            ],
          ),
          if (cast.error != null)
            Text(
              cast.error!,
              style: const TextStyle(color: Colors.redAccent),
            ),
        ],
      ),
    );
  }
}
