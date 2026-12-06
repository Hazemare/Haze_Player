import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/discover_repo.dart';
import '../../data/repo/playlist_repo.dart';
import '../../design/components.dart';
import '../../design/glass.dart';
import '../../design/haze_colors.dart';
import '../../design/haze_theme.dart';
import '../../design/icons.dart';
import '../../domain/enums.dart';
import '../player/player_page.dart';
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
            .where((DeviceFolder f) => _filter == MediaKind.audio
                ? f.audioCount > 0
                : f.videoCount > 0)
            .toList(growable: false);

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                HazeSpacing.lg,
                HazeSpacing.sm,
                HazeSpacing.lg,
                HazeSpacing.md,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(child: Text('发现', style: type.largeTitle.copyWith(fontSize: 28))),
                  if (state.hasAnyPermission)
                    HazeCircleButton(
                      icon: HazeIcons.rotateArrow,
                      size: 36,
                      onTap: state.busy ? null : () => ref.read(discoverControllerProvider.notifier).scan(),
                    ),
                ],
              ),
            ),
          ),

          if (!state.hasAnyPermission)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
                child: _PermissionCard(state: state),
              ),
            ),

          if (state.hasAnyPermission) ...<Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  0,
                  HazeSpacing.lg,
                  HazeSpacing.md,
                ),
                child: Row(
                  children: <Widget>[
                    for (final MediaKind kind in MediaKind.values)
                      Padding(
                        padding: const EdgeInsets.only(right: HazeSpacing.sm),
                        child: _FilterChip(
                          label: kind == MediaKind.audio ? '音乐' : '视频',
                          selected: _filter == kind,
                          onTap: () => setState(
                            () => _filter = _filter == kind ? null : kind,
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (state.phase == DiscoverPhase.scanning)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Text(
                        '${state.itemCount} 个文件',
                        style: type.caption.copyWith(color: haze.labelTertiary),
                      ),
                  ],
                ),
              ),
            ),

            if (state.error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.lg),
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
                      child: Text(
                        state.audioGranted ? '还没授权视频，点这里补上' : '还没授权音乐，点这里补上',
                      ),
                    ),
                  ),
                ),
              ),

            if (shown.isEmpty && !state.busy)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _EmptyState(
                  scanning: state.phase == DiscoverPhase.scanning,
                  onRescan: () => ref.read(discoverControllerProvider.notifier).scan(),
                ),
              )
            else
              SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (BuildContext context, int index) {
                  final DeviceFolder folder = shown[index];
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(
                      HazeSpacing.lg,
                      0,
                      HazeSpacing.lg,
                      HazeSpacing.sm,
                    ),
                    child: _FolderRow(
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
                    ),
                  );
                },
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
          ],
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: HazeDuration.fast,
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.md,
          vertical: HazeSpacing.sm - 2,
        ),
        decoration: BoxDecoration(
          color: selected ? haze.accent : haze.surface,
          borderRadius: BorderRadius.circular(HazeRadius.pill),
        ),
        child: Text(
          label,
          style: type.caption.copyWith(
            color: selected ? Colors.white : haze.labelSecondary,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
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
        // 这里不用 GlassSurface：模糊叠在浅色底上等于没画，卡片会消失。
        // 和首页那些提示卡保持一致，用实色 + 细边。
        color: haze.surface,
        borderRadius: BorderRadius.circular(HazeRadius.lg),
        border: Border.all(color: haze.separator, width: 0.5),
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
  const _Notice({
    required this.icon,
    required this.text,
    this.actionLabel,
    this.onAction,
  });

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
        borderRadius: BorderRadius.circular(HazeRadius.md),
      ),
      child: Row(
        children: <Widget>[
          HazeIcon(icon, size: 18, color: haze.labelTertiary),
          const SizedBox(width: HazeSpacing.sm),
          Expanded(child: Text(text, style: type.caption)),
          if (actionLabel != null)
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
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
    final haze = HazeColors.of(context);
    final type = HazeType.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(HazeSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            HazeIcon(HazeIcons.searchOff, size: 40, color: haze.labelTertiary),
            const SizedBox(height: HazeSpacing.lg),
            Text(scanning ? '正在扫描媒体库…' : '还没找到媒体文件', style: type.headline),
            const SizedBox(height: HazeSpacing.sm),
            Text(
              scanning ? '文件多的时候要等几秒' : '可能手机里确实没有，或者系统索引还没建好',
              textAlign: TextAlign.center,
              style: type.footnote.copyWith(color: haze.labelTertiary),
            ),
            if (!scanning) ...<Widget>[
              const SizedBox(height: HazeSpacing.lg),
              HazeSecondaryButton(
                label: '重新扫描',
                icon: HazeIcons.rotateArrow,
                onTap: onRescan,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 一个文件夹。点进列表、点右侧按钮把整个文件夹塞进播放列表。
class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.folder,
    required this.onTap,
    required this.onAddToPlaylist,
  });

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

    return PressableScale(
      onTap: onTap,
      child: GlassSurface(
        radius: HazeRadius.md,
        blur: 18,
        padding: const EdgeInsets.fromLTRB(
          HazeSpacing.md,
          HazeSpacing.md,
          HazeSpacing.sm,
          HazeSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: haze.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(HazeRadius.sm),
              ),
              child: Center(child: HazeIcon(HazeIcons.folder, size: 20, color: haze.accent)),
            ),
            const SizedBox(width: HazeSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    folder.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.body.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$meta · ${_formatBytes(folder.totalBytes)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.caption.copyWith(color: haze.labelTertiary),
                  ),
                ],
              ),
            ),
            _RowAction(icon: HazeIcons.playlistAdd, onTap: onAddToPlaylist),
            _RowAction(icon: HazeIcons.chevronRight, onTap: onTap),
          ],
        ),
      ),
    );
  }
}

class _RowAction extends StatelessWidget {
  const _RowAction({required this.icon, required this.onTap});

  final HazeIconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 40,
        height: 40,
        child: Center(child: HazeIcon(icon, size: 18, color: haze.labelTertiary)),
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
    final type = HazeType.of(context);
    final List<MediaEntry> entries = folder.entries;

    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HazeSpacing.sm,
                HazeSpacing.sm,
                HazeSpacing.lg,
                HazeSpacing.sm,
              ),
              child: Row(
                children: <Widget>[
                  HazeCircleButton(
                    icon: HazeIcons.chevronLeft,
                    size: 40,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: HazeSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.title3,
                        ),
                        Text(
                          '${entries.length} 个文件 · 点任意一条开始播放',
                          style: type.caption.copyWith(color: haze.labelTertiary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                  HazeSpacing.lg,
                  120,
                ),
                itemCount: entries.length,
                separatorBuilder: (BuildContext c, int i) =>
                    const HazeDivider(indent: HazeSpacing.sm),
                itemBuilder: (BuildContext context, int index) {
                  final MediaEntry entry = entries[index];
                  return _FileRow(
                    entry: entry,
                    onTap: () => openPlayer(context, entry, entries),
                  );
                },
              ),
            ),
          ],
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
    final type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: HazeSpacing.sm),
        child: Row(
          children: <Widget>[
            HazeIcon(
              entry.kind == MediaKind.audio ? HazeIcons.musicNote : HazeIcons.film,
              size: 20,
              color: haze.labelTertiary,
            ),
            const SizedBox(width: HazeSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.body.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    <String>[
                      if (entry.duration > Duration.zero) formatDuration(entry.duration),
                      _formatBytes(entry.sizeBytes),
                      if (entry.artistName.isNotEmpty) entry.artistName,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.caption.copyWith(color: haze.labelTertiary),
                  ),
                ],
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => addEntriesToPlaylist(
                context,
                ref,
                <MediaEntry>[entry],
                suggestedName: folderPlaylistName(entry),
              ),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: HazeIcon(HazeIcons.playlistAdd, size: 18, color: haze.labelTertiary),
                ),
              ),
            ),
          ],
        ),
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
  List<MediaEntry> entries,
  {required String suggestedName}
) async {
  if (entries.isEmpty) return;
  final List<Playlist> lists =
      ref.read(playlistsProvider).asData?.value ?? const <Playlist>[];
  final PlaylistRepository repo = ref.read(playlistRepositoryProvider);

  final Object? picked = await showModalBottomSheet<Object>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black38,
    isScrollControlled: true,
    builder: (BuildContext context) {
      final HazeType type = HazeType.of(context);
      final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
      return Padding(
        padding: EdgeInsets.only(bottom: padding.bottom),
        child: GlassSurface(
          radius: HazeRadius.xl,
          blur: 30,
          margin: const EdgeInsets.all(HazeSpacing.sm),
          padding: const EdgeInsets.symmetric(vertical: HazeSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                  HazeSpacing.lg,
                  HazeSpacing.sm,
                ),
                child: Text('加入播放列表（${entries.length} 个）', style: type.headline),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _SheetRow(
                        label: '新建「$suggestedName」并加入',
                        onTap: () => Navigator.of(context).pop('__create__'),
                      ),
                      for (final Playlist list in lists)
                        _SheetRow(
                          label: list.name,
                          onTap: () => Navigator.of(context).pop(list),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  if (picked == null) return;
  final String playlistId = picked is Playlist
      ? picked.id
      : await repo.create(_uniqueName(suggestedName, lists));
  await repo.addItems(playlistId, <String>[for (final MediaEntry e in entries) e.id]);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('已加入 ${entries.length} 个文件')),
  );
}

String _uniqueName(String base, List<Playlist> existing) {
  final String name = base.trim().isEmpty ? '发现' : base.trim();
  bool taken(String candidate) =>
      existing.any((Playlist p) => p.name == candidate);
  if (!taken(name)) return name;
  for (int i = 2; i < 100; i++) {
    final String candidate = '$name $i';
    if (!taken(candidate)) return candidate;
  }
  return '$name ${DateTime.now().millisecondsSinceEpoch}';
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final type = HazeType.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.xl,
          vertical: HazeSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.body.copyWith(fontSize: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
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
