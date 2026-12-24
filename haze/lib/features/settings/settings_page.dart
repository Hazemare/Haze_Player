import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/prefs/settings.dart';
import '../../data/repo/favorites_repo.dart';
import '../../data/repo/media_repo.dart';
import '../../data/repo/playlist_repo.dart';
import '../browse/import_controller.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/wave_visualizer.dart';
import '../../domain/enums.dart';
import '../../player/online_lyrics.dart';

/// 「我的」页（2026-12-24 重构）：顶部资料库概览卡 + 全部设置分组。
/// embedded 时是一级 Tab（无返回、标题「我的」）；独立推入时是设置页。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final settings = ref.watch(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          maxWidth: HazeLayout.readingMaxWidth,
          child: ListView(
            padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
            children: <Widget>[
              if (embedded) ...<Widget>[
                const HazePageHeader(eyebrow: 'HAZE', title: '我的', subtitle: '资料库概览与全部设置'),
                const _OverviewCard(),
              ] else
                HazeLargeTitle(
                  title: '设置',
                  leading: HazeCircleButton(
                    icon: HazeIcons.chevronLeft,
                    size: 40,
                    semanticLabel: '返回',
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                ),

              const HazeSectionHeader(text: '外观'),
              _Group(
                children: <Widget>[
                  _ChoiceRow<HazeThemeMode>(
                    label: '主题',
                    value: settings.themeMode,
                    options: const <HazeThemeMode, String>{
                      HazeThemeMode.system: '跟随系统',
                      HazeThemeMode.light: '浅色',
                      HazeThemeMode.dark: '深色',
                    },
                    onChanged: controller.setThemeMode,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  const _InfoRow(label: '动态取色', value: '跟随系统壁纸'),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _WaveStyleRow(value: settings.waveStyle, onChanged: controller.setWaveStyle),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '减少动效',
                    value: settings.reduceMotion,
                    onChanged: controller.setReduceMotion,
                  ),
                ],
              ),

              const HazeSectionHeader(text: '播放'),
              _Group(
                children: <Widget>[
                  _ChoiceRow<double>(
                    label: '默认倍速',
                    value: settings.defaultRate,
                    options: <double, String>{0.75: '0.75×', 1.0: '1×', 1.25: '1.25×', 1.5: '1.5×'},
                    onChanged: controller.setDefaultRate,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _ChoiceRow<int>(
                    label: '双击跳转',
                    value: settings.doubleTapSeekSeconds,
                    options: const <int, String>{5: '5 秒', 10: '10 秒', 15: '15 秒', 30: '30 秒'},
                    onChanged: controller.setDoubleTapSeekSeconds,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '自动续播',
                    description: '记住上次看到的位置',
                    value: settings.autoResume,
                    onChanged: controller.setAutoResume,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '后台播放',
                    description: '退出后继续播放并在通知栏显示控制',
                    value: settings.backgroundPlayback,
                    onChanged: controller.setBackgroundPlayback,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '播放时保持屏幕常亮',
                    value: settings.screenAwakeWhilePlaying,
                    onChanged: controller.setScreenAwake,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '在线自动匹配歌词',
                    description: '本地无歌词时向 LRCLIB 查询，只发送歌名/艺人/专辑/时长，不上传文件；结果缓存到本地',
                    value: settings.autoLyricsEnabled,
                    onChanged: controller.setAutoLyricsEnabled,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _LyricsSourceRow(
                    value: settings.lyricsSourceUrl,
                    onChanged: controller.setLyricsSourceUrl,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  const _InfoRow(label: '画中画', value: '视频播放页可用'),
                ],
              ),

              const HazeSectionHeader(text: '手势'),
              _Group(
                children: <Widget>[
                  _SwitchRow(
                    label: '左半屏上下滑动调亮度',
                    value: settings.gestureBrightness,
                    onChanged: controller.setGestureBrightness,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '右半屏上下滑动调音量',
                    value: settings.gestureVolume,
                    onChanged: controller.setGestureVolume,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: '横向滑动调整进度',
                    value: settings.gestureSeek,
                    onChanged: controller.setGestureSeek,
                  ),
                ],
              ),

              const HazeSectionHeader(text: 'Rust 核心'),
              _Group(
                children: <Widget>[
                  _SwitchRow(
                    label: 'Rust 纯决策',
                    description: '队列/续播/完成判定/搜索排序等由 Rust 核心决策，失败自动回退',
                    value: settings.rustCoreRulesEnabled,
                    onChanged: controller.setRustCoreRulesEnabled,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: 'Rust 本地网关（实验）',
                    description: '播放取流走 Rust 网关；未经真机验收，登记失败自动回退',
                    value: settings.rustGatewayEnabled,
                    onChanged: controller.setRustGatewayEnabled,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: 'Rust 文件夹扫描（实验）',
                    description: '扫描与标签解析走 Rust；未经真机比对，失败自动回退',
                    value: settings.rustScannerEnabled,
                    onChanged: controller.setRustScannerEnabled,
                  ),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _SwitchRow(
                    label: 'Rust 数据库（实验）',
                    description: '写库走 Rust（同一数据库文件）；未经真机验收，失败自动回退',
                    value: settings.rustDbEnabled,
                    onChanged: controller.setRustDbEnabled,
                  ),
                ],
              ),

              const HazeSectionHeader(text: '关于'),
              _Group(
                children: <Widget>[
                  _InfoRow(label: '版本', value: '0.1.0'),
                  const HazeDivider(indent: HazeSpacing.lg),
                  _InfoRow(label: '播放内核', value: 'libmpv / FFmpeg'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Material 3 成组卡片（surfaceContainerLow + 16 圆角）。
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
      ),
      decoration: BoxDecoration(
        color: haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.card),
      ),
      child: Column(children: children),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.value,
    required this.onChanged,
    this.description,
  });

  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    // 整行可点（不只是开关本身），行高至少 64。
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onChanged(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              HazeSpacing.lg,
              HazeSpacing.sm,
              HazeSpacing.md,
              HazeSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(label, style: type.body),
                      if (description != null) ...<Widget>[
                        const SizedBox(height: HazeSpacing.xxs),
                        Text(
                          description!,
                          style: type.subheadline.copyWith(color: haze.labelSecondary),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: HazeSpacing.lg),
                Switch(value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.lg,
        HazeSpacing.lg,
        HazeSpacing.lg,
        HazeSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: type.body),
          const SizedBox(height: HazeSpacing.sm),
          Wrap(
            spacing: HazeSpacing.sm,
            runSpacing: HazeSpacing.sm,
            children: <Widget>[
              for (final MapEntry<T, String> entry in options.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: entry.key == value,
                  showCheckmark: false,
                  onSelected: (_) => onChanged(entry.key),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg, vertical: HazeSpacing.sm),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(label, style: type.body)),
            const SizedBox(width: HazeSpacing.lg),
            Text(
              value,
              style: type.subheadline.copyWith(color: haze.labelSecondary),
              textAlign: TextAlign.end,
            ),
          ],
        ),
      ),
    );
  }
}

/// 播放页波浪样式选择：四种样式带静态预览，点选即时生效并持久化。
///
/// 律动由真频谱驱动（自编 libmpv 分析图，见 docs/LIBMPV-BUILD.md），
/// 拿不到电平时回退种子模拟。
class _WaveStyleRow extends StatelessWidget {
  const _WaveStyleRow({required this.value, required this.onChanged});

  final WaveStyle value;
  final ValueChanged<WaveStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HazeSpacing.lg,
        HazeSpacing.lg,
        HazeSpacing.lg,
        HazeSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('播放页波浪样式', style: type.body),
          const SizedBox(height: HazeSpacing.xxs),
          Text(
            '音频播放时显示；律动由真实频谱驱动，经典样式不挂分析图',
            style: type.subheadline.copyWith(color: haze.labelSecondary),
          ),
          const SizedBox(height: HazeSpacing.md),
          Wrap(
            spacing: HazeSpacing.md,
            runSpacing: HazeSpacing.md,
            children: <Widget>[
              for (final WaveStyle style in WaveStyle.values)
                Semantics(
                  button: true,
                  selected: style == value,
                  label: '波浪样式 ${style.label}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(HazeRadius.cover),
                    onTap: () => onChanged(style),
                    child: Container(
                      padding: const EdgeInsets.all(HazeSpacing.xs),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(HazeRadius.cover),
                        border: Border.all(
                          color: style == value
                              ? haze.accent
                              : haze.labelSecondary.withValues(alpha: 0.35),
                          width: style == value ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          WaveStylePreview(style: style, size: 64),
                          const SizedBox(height: HazeSpacing.xs),
                          Text(
                            style.label,
                            style: type.subheadline.copyWith(
                              color: style == value ? haze.accent : haze.labelSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 歌词源配置：默认 LRCLIB 官方地址，可改同协议镜像/自建服务。
/// 官方服务器在境外，国内直连可能慢或不通，改源就是为此留的口子；
/// 无网/不通时回退本地歌词。
class _LyricsSourceRow extends StatelessWidget {
  const _LyricsSourceRow({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _showDialog(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              HazeSpacing.lg,
              HazeSpacing.sm,
              HazeSpacing.lg,
              HazeSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text('歌词源地址', style: type.body),
                      const SizedBox(height: HazeSpacing.xxs),
                      Text(
                        value == defaultLyricsSourceUrl ? 'LRCLIB 官方源（境外服务器，国内可能慢或不通）' : value,
                        style: type.subheadline.copyWith(color: haze.labelSecondary),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: haze.labelSecondary.withValues(alpha: 0.6)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showDialog(BuildContext context) async {
    final TextEditingController controller = TextEditingController(text: value);
    String? error;
    String? status;
    bool testing = false;
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return AlertDialog(
              title: const Text('歌词源地址'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    '默认 LRCLIB 官方源。服务器在境外，国内直连可能慢或不通；'
                    '可改成同 LRCLIB API 协议的镜像/自建服务地址。'
                    '无网或不通时回退本地歌词。',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: '源地址',
                      hintText: defaultLyricsSourceUrl,
                      errorText: error,
                    ),
                  ),
                  if (status != null) ...<Widget>[const SizedBox(height: 12), Text(status!)],
                ],
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () {
                    controller.text = defaultLyricsSourceUrl;
                    setState(() {
                      error = null;
                      status = null;
                    });
                  },
                  child: const Text('恢复默认'),
                ),
                TextButton(
                  onPressed: testing
                      ? null
                      : () async {
                          final String? normalized = normalizeLyricsSourceUrl(controller.text);
                          if (normalized == null) {
                            setState(() => error = '地址无效，需 http/https 开头');
                            return;
                          }
                          setState(() {
                            testing = true;
                            error = null;
                            status = '正在测试连通性…';
                          });
                          final bool ok = await LrclibClient(baseUri: Uri.parse(normalized)).ping();
                          if (!dialogContext.mounted) return;
                          setState(() {
                            testing = false;
                            status = ok ? '连通正常，可以使用。' : '连不通：网络或源地址异常，将回退本地歌词。';
                          });
                        },
                  child: const Text('测试连通性'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final String? normalized = normalizeLyricsSourceUrl(controller.text);
                    if (normalized == null) {
                      setState(() => error = '地址无效，需 http/https 开头');
                      return;
                    }
                    onChanged(normalized);
                    Navigator.of(dialogContext).pop();
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );
    controller.dispose();
  }
}

/// 资料库概览卡：歌曲/视频/收藏/播放列表/来源计数，
/// 数据全部来自现成 provider，不编用户数据（无账号概念）。
class _OverviewCard extends ConsumerWidget {
  const _OverviewCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final type = HazeType.of(context);
    final int songs = ref.watch(musicLibraryProvider).asData?.value.length ?? 0;
    final int videos = ref.watch(videoLibraryProvider).asData?.value.length ?? 0;
    final int favorites = ref.watch(favoritesProvider).asData?.value.length ?? 0;
    final int lists = ref.watch(playlistsProvider).asData?.value.length ?? 0;
    final int sources = ref.watch(librariesProvider).asData?.value.length ?? 0;
    final List<(String, int)> stats = <(String, int)>[
      ('歌曲', songs),
      ('视频', videos),
      ('收藏', favorites),
      ('播放列表', lists),
      ('来源', sources),
    ];
    return Container(
      margin: EdgeInsets.fromLTRB(
        HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
        HazeSpacing.md,
        HazeLayout.pageMargin(MediaQuery.sizeOf(context).width),
        HazeSpacing.sm,
      ),
      padding: const EdgeInsets.all(HazeSpacing.lg),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(HazeRadius.card),
      ),
      child: Row(
        children: <Widget>[
          for (final (String label, int value) in stats)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '$value',
                    style: type.title3.copyWith(
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.xxs),
                  Text(
                    label,
                    style: type.caption.copyWith(
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
