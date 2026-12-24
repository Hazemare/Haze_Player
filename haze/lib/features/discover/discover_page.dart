import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/discover_repo.dart';
import '../../data/repo/playlist_repo.dart';
import '../../design/components.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../design/layout.dart';
import '../../design/list_rows.dart';
import '../../design/sheets.dart';
import '../../domain/enums.dart';
import '../entry/entry_actions.dart';
import '../player/player_page.dart';
import '../search/search_page.dart';
import 'discover_controller.dart';

/// 「发现」：把手机里的媒体按文件夹自动归类。
///
/// 数据来自 MediaStore（需要运行时权限），同步后写进 `media_items`，
/// 所以在这里点开的条目，播放进度、续播、加入播放列表与「浏览文件夹」导入的完全一致。
class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key});

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  MediaKind? _filter;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final DiscoverState state = ref.watch(discoverControllerProvider);
    final List<DeviceFolder> folders =
        ref.watch(deviceFoldersProvider).asData?.value ?? const <DeviceFolder>[];

    final List<DeviceFolder> shown = _filter == null
        ? folders
        : folders
              .where(
                (DeviceFolder f) =>
                    _filter == MediaKind.audio ? f.audioCount > 0 : f.videoCount > 0,
              )
              .toList(growable: false);

    final double margin = HazeLayout.pageMargin(MediaQuery.sizeOf(context).width);
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: HazePageHeader(
                  eyebrow: 'ON THIS DEVICE',
                  title: '发现',
                  subtitle: state.hasAnyPermission ? '按文件夹浏览手机里的媒体' : '授权后自动归类手机里的音视频',
                  actions: <Widget>[
                    if (state.hasAnyPermission)
                      HazeCircleButton(
                        icon: HazeIcons.rotateArrow,
                        size: 40,
                        semanticLabel: '重新扫描',
                        onTap: state.busy
                            ? null
                            : () => ref.read(discoverControllerProvider.notifier).scan(),
                      ),
                  ],
                ),
              ),
              SliverToBoxAdapter(
                child: HazeSearchPill(
                  onTap: () =>
                      Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
                ),
              ),

              if (!state.hasAnyPermission)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    child: _PermissionCard(state: state),
                  ),
                ),

              if (state.hasAnyPermission) ...<Widget>[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(margin, 0, margin, HazeSpacing.md),
                    child: Row(
                      children: <Widget>[
                        for (final MediaKind kind in MediaKind.values)
                          Padding(
                            padding: const EdgeInsets.only(right: HazeSpacing.sm),
                            child: _FilterChip(
                              label: kind == MediaKind.audio ? '音乐' : '视频',
                              selected: _filter == kind,
                              onTap: () => setState(() => _filter = _filter == kind ? null : kind),
                            ),
                          ),
                        const Spacer(),
                        if (state.phase == DiscoverPhase.scanning)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Text(
                            '${state.itemCount} 个文件',
                            style: type.subheadline.copyWith(color: haze.labelSecondary),
                          ),
                      ],
                    ),
                  ),
                ),

                if (state.error != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: margin),
                      child: _Notice(
                        icon: HazeIcons.info,
                        text: '扫描出错：${state.error}',
                        actionLabel: '重试',
                        onAction: () => ref.read(discoverControllerProvider.notifier).scan(),
                      ),
                    ),
                  ),

                if (!state.hasAllPermissions)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: HazeSpacing.md),
                      child: Center(
                        child: TextButton(
                          onPressed: () =>
                              ref.read(discoverControllerProvider.notifier).requestPermissions(),
                          child: Text(state.audioGranted ? '还没授权视频，点这里补上' : '还没授权音乐，点这里补上'),
                        ),
                      ),
                    ),
                  ),

                if (shown.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _EmptyState(
                      scanning: state.phase == DiscoverPhase.scanning || state.busy,
                      onRescan: () => ref.read(discoverControllerProvider.notifier).scan(),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(margin, 0, margin, HazeSpacing.xxxl),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: HazeLayout.gridColumns(MediaQuery.sizeOf(context).width),
                        mainAxisSpacing: HazeSpacing.md,
                        crossAxisSpacing: HazeSpacing.md,
                        childAspectRatio: 1.05,
                      ),
                      delegate: SliverChildBuilderDelegate((BuildContext context, int index) {
                        final DeviceFolder folder = shown[index];
                        return _FolderCard(
                          folder: folder,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => DiscoverFolderPage(folder: folder),
                            ),
                          ),
                          onAddToPlaylist: () => addEntriesToPlaylist(
                            context,
                            ref,
                            folder.entries,
                            suggestedName: folder.name,
                          ),
                        );
                      }, childCount: shown.length),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: HazeSpacing.xxxl)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onTap(),
    );
  }
}

/// 未授权时的说明卡。文案要把"为什么需要"讲明白，否则用户只会觉得这是又一枚流氓权限。
class _PermissionCard extends ConsumerWidget {
  const _PermissionCard({required this.state});

  final DiscoverState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final DiscoverController controller = ref.read(discoverControllerProvider.notifier);
    final bool denied = state.phase == DiscoverPhase.denied;
    final bool permanent = state.permanentlyDenied;

    return Container(
      padding: const EdgeInsets.all(HazeSpacing.xl),
      decoration: BoxDecoration(
        color: haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          HazeIcon(HazeIcons.folderOpen, size: 28, color: haze.accent),
          const SizedBox(height: HazeSpacing.md),
          Text('按手机文件夹看你的媒体', style: type.title3),
          const SizedBox(height: HazeSpacing.sm),
          Text(
            permanent
                ? '系统里已经把权限关掉了，需要你到设置里手动打开「音乐和音频」「照片和视频」两项。'
                : '发现需要读取手机媒体库，才能把散在各个文件夹里的音频和视频归类出来。'
                      '只申请读媒体这一项，不碰其他文件。',
            style: type.footnote.copyWith(color: haze.labelSecondary, height: 1.5),
          ),
          const SizedBox(height: HazeSpacing.lg),
          Row(
            children: <Widget>[
              HazePrimaryButton(
                label: permanent ? '去系统设置' : (denied ? '再试一次' : '授权读取'),
                icon: permanent ? HazeIcons.settings : HazeIcons.folderOpen,
                onTap: permanent ? controller.openSettings : controller.requestPermissions,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, this.actionLabel, this.onAction});

  final HazeIconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: HazeSpacing.md),
      padding: const EdgeInsets.all(HazeSpacing.md),
      decoration: BoxDecoration(
        color: haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.lg),
      ),
      child: Row(
        children: <Widget>[
          HazeIcon(icon, size: 18, color: haze.labelTertiary),
          const SizedBox(width: HazeSpacing.sm),
          Expanded(child: Text(text, style: type.caption)),
          if (actionLabel != null) TextButton(onPressed: onAction, child: Text(actionLabel!)),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.scanning, required this.onRescan});

  final bool scanning;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    return HazeEmptyState(
      icon: HazeIcons.searchOff,
      title: scanning ? '正在扫描媒体库…' : '还没找到媒体文件',
      description: scanning ? '文件多的时候要等几秒' : '可能手机里确实没有，或者系统索引还没建好',
      action: scanning
          ? null
          : HazeSecondaryButton(label: '重新扫描', icon: HazeIcons.rotateArrow, onTap: onRescan),
    );
  }
}

/// 一个文件夹。点进列表、点右侧按钮把整个文件夹塞进播放列表。
class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.folder, required this.onTap, required this.onAddToPlaylist});

  final DeviceFolder folder;
  final VoidCallback onTap;
  final VoidCallback onAddToPlaylist;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    final String meta = <String>[
      if (folder.audioCount > 0) '${folder.audioCount} 首音乐',
      if (folder.videoCount > 0) '${folder.videoCount} 个视频',
    ].join(' · ');

    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: haze.surface,
      borderRadius: BorderRadius.circular(HazeRadius.card),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(HazeRadius.card),
        child: Padding(
          padding: const EdgeInsets.all(HazeSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: HazeLayout.coverSize,
                    height: HazeLayout.coverSize,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(HazeRadius.cover),
                    ),
                    child: Center(
                      child: HazeIcon(HazeIcons.folder, size: 24, color: scheme.onPrimaryContainer),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '加入播放列表',
                    onPressed: onAddToPlaylist,
                    icon: HazeIcon(HazeIcons.playlistAdd, size: 22, color: haze.labelSecondary),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                folder.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: type.body.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: HazeSpacing.xxs),
              Text(
                '$meta · ${_formatBytes(folder.totalBytes)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.subheadline.copyWith(color: haze.labelSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个文件夹里的媒体列表。
class DiscoverFolderPage extends StatelessWidget {
  const DiscoverFolderPage({super.key, required this.folder});

  final DeviceFolder folder;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final List<MediaEntry> entries = folder.entries;

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: HazeContentWidth(
          child: Column(
            children: <Widget>[
              HazeSubPageHeader(title: folder.name, subtitle: '${entries.length} 个文件 · 点任意一条开始播放'),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.only(bottom: HazeSpacing.xxxl),
                  itemCount: entries.length,
                  separatorBuilder: (BuildContext c, int i) => const HazeDivider(indent: 80),
                  itemBuilder: (BuildContext context, int index) {
                    final MediaEntry entry = entries[index];
                    return _FileRow(entry: entry, onTap: () => openPlayer(context, entry, entries));
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FileRow extends ConsumerWidget {
  const _FileRow({required this.entry, required this.onTap});

  final MediaEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final haze = HazeColors.of(context);
    return HazeMediaRow(
      onTap: onTap,
      onLongPress: () => showEntryActions(context, ref, entry),
      leading: HazeRowCover(
        child: HazeIcon(
          entry.kind == MediaKind.audio ? HazeIcons.musicNote : HazeIcons.film,
          size: 24,
          color: haze.labelSecondary,
        ),
      ),
      title: entry.title,
      meta: <String>[
        if (entry.duration > Duration.zero) formatDuration(entry.duration),
        _formatBytes(entry.sizeBytes),
        if (entry.artistName.isNotEmpty) entry.artistName,
      ].join(' · '),
      trailing: IconButton(
        tooltip: '加入播放列表',
        onPressed: () => addEntriesToPlaylist(context, ref, <MediaEntry>[
          entry,
        ], suggestedName: folderPlaylistName(entry)),
        icon: HazeIcon(HazeIcons.playlistAdd, size: 22, color: haze.labelSecondary),
      ),
    );
  }
}

String folderPlaylistName(MediaEntry entry) {
  final String path = entry.item.path;
  final int slash = path.lastIndexOf('/');
  if (slash <= 0) return '发现';
  final String folder = path.substring(0, slash);
  final int inner = folder.lastIndexOf('/');
  return inner < 0 ? folder : folder.substring(inner + 1);
}

/// 把一批条目塞进播放列表。
///
/// 做成"选已有 / 新建并直接加入"两层，是因为这条路径的诉求就是**一键**：
/// 放进一个输入框里让用户起名，反而把一步操作变成三步。
Future<void> addEntriesToPlaylist(
  BuildContext context,
  WidgetRef ref,
  List<MediaEntry> entries, {
  required String suggestedName,
}) async {
  if (entries.isEmpty) return;
  final List<Playlist> lists = ref.read(playlistsProvider).asData?.value ?? const <Playlist>[];
  final PlaylistRepository repo = ref.read(playlistRepositoryProvider);

  final Object? picked = await showHazeGlassSheet<Object>(
    context,
    title: '加入播放列表（${entries.length} 个）',
    children: <Widget>[
      HazeSheetRow(
        label: '新建「$suggestedName」并加入',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        onTap: () => Navigator.of(context).pop('__create__'),
      ),
      for (final Playlist list in lists)
        HazeSheetRow(
          label: list.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          onTap: () => Navigator.of(context).pop(list),
        ),
    ],
  );

  if (picked == null) return;
  final String playlistId = picked is Playlist
      ? picked.id
      : await repo.create(_uniqueName(suggestedName, lists));
  await repo.addItems(playlistId, <String>[for (final MediaEntry e in entries) e.id]);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已加入 ${entries.length} 个文件')));
}

String _uniqueName(String base, List<Playlist> existing) {
  final String name = base.trim().isEmpty ? '发现' : base.trim();
  bool taken(String candidate) => existing.any((Playlist p) => p.name == candidate);
  if (!taken(name)) return name;
  for (int i = 2; i < 100; i++) {
    final String candidate = '$name $i';
    if (!taken(candidate)) return candidate;
  }
  return '$name ${DateTime.now().millisecondsSinceEpoch}';
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '未知大小';
  const List<String> units = <String>['B', 'KB', 'MB', 'GB'];
  double value = bytes.toDouble();
  int unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 10 || unit == 0 ? 0 : 1)} ${units[unit]}';
}
