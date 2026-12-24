import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../data/models/media_entry.dart';
import '../../data/repo/media_repo.dart';
import '../../design/sheets.dart';
import '../../domain/entry_edit.dart';
import '../../domain/enums.dart';
import '../../platform/media_store_channel.dart';
import '../../platform/storage_channel.dart';
import '../../player/playback_controller.dart';
import '../../source/local/tag_writer.dart';

/// 条目长按菜单：编辑信息 / 重命名源文件 / 删除源文件。
///
/// 外部打开的一次性条目不在库里，三样都做不了，直接说明。
Future<void> showEntryActions(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  if (entry.isExternal) {
    _snack(context, '外部打开的文件不在媒体库里，无法编辑或删除');
    return;
  }
  final String fileName = entryFileName(
    path: entry.item.path,
    title: entry.title,
    ext: entry.ext,
  );
  final bool fileOps = sourceFileOpsSupported(entry.sourceKind);
  final String? picked = await showHazeGlassSheet<String>(
    context,
    title: entry.title,
    subtitle: <String>[
      fileName,
      entry.ext.toUpperCase(),
      formatBytes(entry.sizeBytes),
      entry.libraryName,
    ].join(' · '),
    children: <Widget>[
      HazeSheetRow(
        label: '编辑信息',
        subtitle: '标题 / 艺人 / 专辑等',
        onTap: () => Navigator.of(context).pop('edit'),
      ),
      HazeSheetRow(
        label: '重命名源文件',
        subtitle: fileOps ? fileName : '${entry.sourceKind.label}来源暂不支持',
        color: fileOps ? null : Colors.grey,
        onTap: () => Navigator.of(context).pop('rename'),
      ),
      HazeSheetRow(
        label: '删除源文件',
        subtitle: fileOps ? '从手机存储里删掉这个文件' : '${entry.sourceKind.label}来源暂不支持',
        color: fileOps ? Colors.red : Colors.grey,
        onTap: () => Navigator.of(context).pop('delete'),
      ),
    ],
  );
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case 'edit':
      await editMetadataFlow(context, ref, entry);
    case 'rename':
      if (fileOps) await renameSourceFlow(context, ref, entry);
    case 'delete':
      if (fileOps) await deleteSourceFlow(context, ref, entry);
  }
}

void _snack(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message)),
  );
}

/// SAF 目录只有只读授权时，引导重新授权同一文件夹升级为可写。
/// 返回升级后的条目（treeUri 可能变化）；用户取消/选错返回 null。
Future<MediaEntry?> _reauthorizeTree(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  final bool? ok = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('需要可写授权'),
      content: Text(
        '「${entry.libraryName}」当初导入时只有只读授权，'
        '改名/删除/写标签都需要可写授权。\n\n'
        '请在系统选择器里重新选同一个文件夹（选别的文件夹会让'
        '这个库的条目对不上）。',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('重新授权'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  final PickedTree? tree = await StorageChannel.pickDirectory();
  if (tree == null || !context.mounted) return null;
  await ref.read(mediaRepositoryProvider).updateSourceTree(
        sourceId: entry.sourceId,
        treeUri: tree.uri,
        rootDocumentId: tree.documentId,
      );
  final MediaEntry? refreshed =
      await ref.read(mediaRepositoryProvider).byId(entry.id);
  if (refreshed == null) return null;
  if (!await StorageChannel.treeHasWriteAccess(refreshed.treeUri)) {
    if (context.mounted) {
      _snack(context, '重新授权后仍是只读（该位置可能不允许写入），未做修改');
    }
    return null;
  }
  return refreshed;
}

/// 确保 SAF 条目可写：已可写返回原条目，只读走重新授权，
/// 放弃返回 null。MediaStore 条目直接返回（授权在操作时弹）。
Future<MediaEntry?> _ensureWritable(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  if (entry.sourceKind != SourceKind.localFolder) return entry;
  if (await StorageChannel.treeHasWriteAccess(entry.treeUri)) return entry;
  if (!context.mounted) return null;
  return _reauthorizeTree(context, ref, entry);
}

// ------------------------------------------------------------------ 编辑信息

Future<void> editMetadataFlow(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  final bool canWriteTag = entry.kind == MediaKind.audio &&
      tagWriteSupported(entry.ext) &&
      entry.sizeBytes <= tagWriteMaxBytes &&
      sourceFileOpsSupported(entry.sourceKind);
  final _EditResult? result = await showDialog<_EditResult>(
    context: context,
    builder: (BuildContext context) => _EditMetadataDialog(
      entry: entry,
      canWriteTag: canWriteTag,
    ),
  );
  if (result == null || !context.mounted) return;

  final MediaRepository repo = ref.read(mediaRepositoryProvider);
  await repo.updateMetadata(entry.id, result.draft);
  // 播放页/队列里的快照同步，列表靠 drift stream 自动刷新。
  final MediaEntry? updated = await repo.byId(entry.id);
  if (updated != null) {
    ref.read(playbackControllerProvider.notifier).applyEntryUpdate(updated);
  }

  if (!result.writeTag) {
    if (context.mounted) {
      _snack(context, '已保存（只改库内，重新扫描可能被文件标签覆盖）');
    }
    return;
  }
  if (!context.mounted) return;
  // 正在播这条时先暂停：整文件覆写期间网关 Range 读会错位。
  if (ref.read(playbackControllerProvider).current?.id == entry.id) {
    await ref.read(playbackControllerProvider.notifier).pause();
  }
  if (!context.mounted) return;
  _snack(context, '已保存，正在写回文件标签…');
  final TagWriteResult write = await TagWriter.writeBack(entry, result.draft);
  if (!context.mounted) return;
  _snack(
    context,
    write.written
        ? '已保存并写回文件标签'
        : '已保存到库内；${write.reason ?? '未写回文件标签'}',
  );
}

class _EditResult {
  const _EditResult(this.draft, this.writeTag);
  final MetadataDraft draft;
  final bool writeTag;
}

class _EditMetadataDialog extends StatefulWidget {
  const _EditMetadataDialog({required this.entry, required this.canWriteTag});

  final MediaEntry entry;
  final bool canWriteTag;

  @override
  State<_EditMetadataDialog> createState() => _EditMetadataDialogState();
}

class _EditMetadataDialogState extends State<_EditMetadataDialog> {
  late final TextEditingController _title =
      TextEditingController(text: widget.entry.title);
  late final TextEditingController _artist =
      TextEditingController(text: widget.entry.item.artist ?? '');
  late final TextEditingController _album =
      TextEditingController(text: widget.entry.item.album ?? '');
  late final TextEditingController _genre =
      TextEditingController(text: widget.entry.item.genre ?? '');
  late final TextEditingController _year = TextEditingController(
    text: widget.entry.item.year?.toString() ?? '',
  );
  late final TextEditingController _track = TextEditingController(
    text: widget.entry.item.trackNo?.toString() ?? '',
  );
  late final TextEditingController _disc = TextEditingController(
    text: widget.entry.item.discNo?.toString() ?? '',
  );
  bool _writeTag = true;
  String? _error;

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _title, _artist, _album, _genre, _year, _track, _disc,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _submit() {
    final MetadataDraft draft = MetadataDraft(
      title: _title.text,
      artist: _artist.text,
      album: _album.text,
      genre: _genre.text,
      year: MetadataDraft.parseOptionalInt(_year.text),
      trackNo: MetadataDraft.parseOptionalInt(_track.text),
      discNo: MetadataDraft.parseOptionalInt(_disc.text),
    );
    final String? error = draft.validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(
      _EditResult(draft.normalized(), widget.canWriteTag && _writeTag),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isAudio = widget.entry.kind == MediaKind.audio;
    return AlertDialog(
      title: const Text('编辑信息'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _title,
              decoration: const InputDecoration(labelText: '标题 *'),
            ),
            TextField(
              controller: _artist,
              decoration: const InputDecoration(labelText: '艺人'),
            ),
            TextField(
              controller: _album,
              decoration: const InputDecoration(labelText: '专辑'),
            ),
            if (isAudio) ...<Widget>[
              TextField(
                controller: _genre,
                decoration: const InputDecoration(labelText: '流派'),
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _year,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '年份'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _track,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '音轨号'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _disc,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '碟号'),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (widget.canWriteTag)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _writeTag,
                onChanged: (bool? v) => setState(() => _writeTag = v ?? false),
                title: const Text('同时写入文件标签'),
                subtitle: const Text(
                  '写回后重新扫描也不会被覆盖；需要文件可写授权，'
                  '写不了会如实提示只改库内',
                ),
              )
            else
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '保存只改库内信息，不改文件本身；'
                  '重新扫描时可能被文件标签/文件名覆盖。',
                ),
              ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}

// ------------------------------------------------------------------ 重命名

Future<void> renameSourceFlow(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  final String oldName = entryFileName(
    path: entry.item.path,
    title: entry.title,
    ext: entry.ext,
  );
  final String? newName = await showDialog<String>(
    context: context,
    builder: (BuildContext context) => _RenameDialog(oldName: oldName),
  );
  if (newName == null || !context.mounted) return;

  final MediaEntry? writable = await _ensureWritable(context, ref, entry);
  if (writable == null || !context.mounted) return;
  final bool playingThis =
      ref.read(playbackControllerProvider).current?.id == entry.id;
  if (playingThis) {
    // 先停播清状态（进度已落盘）：重命名后旧 docId/网关源失效，
    // 继续播只会读错；改完名点条目即可从原位置续播。
    await ref.read(playbackControllerProvider.notifier).stopAndClear();
  }
  if (!context.mounted) return;
  final MediaRepository repo = ref.read(mediaRepositoryProvider);
  final String newTitle = titleAfterRename(
    currentTitle: writable.title,
    oldName: oldName,
    newName: newName,
  );

  try {
    if (writable.sourceKind == SourceKind.localFolder) {
      final String newPath = renamedRelativePath(writable.item.path, newName);
      final String newId =
          MediaRepository.stableIdFor(writable.item.libraryId, newPath);
      if (newId != writable.id && await repo.entryExists(newId)) {
        if (context.mounted) _snack(context, '同目录已有同名条目，未重命名');
        return;
      }
      final String docId = writable.item.docId ?? '';
      if (docId.isEmpty) {
        if (context.mounted) _snack(context, '条目缺少文件句柄，请重新扫描该文件夹');
        return;
      }
      final String newDocId = await StorageChannel.renameDocument(
        treeUri: writable.treeUri,
        documentId: docId,
        newName: newName,
      );
      final String appliedId = await repo.applySafRename(
        entry: writable,
        newPath: newPath,
        newDocId: newDocId,
        newTitle: newTitle,
      );
      final MediaEntry? updated = await repo.byId(appliedId);
      if (updated != null) {
        ref
            .read(playbackControllerProvider.notifier)
            .applyEntryUpdate(updated, oldId: writable.id);
      }
    } else {
      final String uri = writable.item.docId ?? '';
      if (uri.isEmpty) {
        if (context.mounted) _snack(context, '条目缺少媒体句柄，请重新扫描媒体库');
        return;
      }
      final bool ok =
          await MediaStoreChannel.renameUri(uri: uri, newName: newName);
      if (!ok) {
        if (context.mounted) _snack(context, '未获得系统授权，未重命名');
        return;
      }
      final String newPath = writable.item.path.isEmpty
          ? writable.item.path
          : renamedRelativePath(writable.item.path, newName);
      await repo.applyDeviceRename(
        id: writable.id,
        newPath: newPath,
        newTitle: newTitle,
      );
      final MediaEntry? updated = await repo.byId(writable.id);
      if (updated != null) {
        ref.read(playbackControllerProvider.notifier).applyEntryUpdate(updated);
      }
    }
    if (context.mounted) {
      _snack(
        context,
        playingThis
            ? '已重命名为「$newName」（播放已停止，点条目从原位置继续）'
            : '已重命名为「$newName」',
      );
    }
  } on PlatformException catch (e) {
    if (context.mounted) {
      _snack(context, '重命名失败：${e.message ?? e.code}（文件未改动）');
    }
  } catch (e) {
    if (context.mounted) _snack(context, '重命名失败：$e');
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.oldName});

  final String oldName;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.oldName);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _controller.text.trim();
    final String? error =
        validateRename(oldName: widget.oldName, newName: name);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名源文件'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('当前文件名：${widget.oldName}'),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: '新文件名',
              errorText: _error,
            ),
          ),
          const SizedBox(height: 8),
          const Text('扩展名需保持不变。播放进度、收藏与播放列表引用会跟随新文件名。'),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(onPressed: _submit, child: const Text('重命名')),
      ],
    );
  }
}

// ------------------------------------------------------------------ 删除

Future<void> deleteSourceFlow(
  BuildContext context,
  WidgetRef ref,
  MediaEntry entry,
) async {
  final String fileName = entryFileName(
    path: entry.item.path,
    title: entry.title,
    ext: entry.ext,
  );
  final bool playingThis =
      ref.read(playbackControllerProvider).current?.id == entry.id;
  final bool? ok = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('删除源文件？'),
      content: Text(
        '将从手机存储里永久删除：\n\n$fileName\n'
        '（${formatBytes(entry.sizeBytes)} · ${entry.libraryName}）\n\n'
        '库内条目、播放进度、收藏与播放列表引用会一并清理，无法撤销。'
        '${playingThis ? '\n\n该文件正在播放，删除前会先停止播放。' : ''}',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: TextButton.styleFrom(foregroundColor: Colors.red),
          child: const Text('永久删除'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;

  final MediaEntry? writable = await _ensureWritable(context, ref, entry);
  if (writable == null || !context.mounted) return;
  if (playingThis) {
    await ref.read(playbackControllerProvider.notifier).pause();
  }
  if (!context.mounted) return;

  try {
    bool deleted = false;
    if (writable.sourceKind == SourceKind.localFolder) {
      final String docId = writable.item.docId ?? '';
      if (docId.isEmpty) {
        if (context.mounted) _snack(context, '条目缺少文件句柄，请重新扫描该文件夹');
        return;
      }
      deleted = await StorageChannel.deleteDocument(
        treeUri: writable.treeUri,
        documentId: docId,
      );
    } else {
      final String uri = writable.item.docId ?? '';
      if (uri.isEmpty) {
        if (context.mounted) _snack(context, '条目缺少媒体句柄，请重新扫描媒体库');
        return;
      }
      deleted = await MediaStoreChannel.deleteUri(uri);
      if (!deleted) {
        if (context.mounted) _snack(context, '未获得系统授权，未删除任何文件');
        return;
      }
    }
    if (!deleted) {
      if (context.mounted) {
        _snack(context, '删除失败：文件仍在（可能没有写权限），库内条目未动');
      }
      return;
    }
    // 文件确实删掉后才清库；播放中先停播，队列里移出。
    await ref
        .read(playbackControllerProvider.notifier)
        .handleEntryDeleted(writable.id);
    await ref.read(mediaRepositoryProvider).deleteEntryRow(writable.id);
    if (context.mounted) _snack(context, '已删除「$fileName」');
  } on PlatformException catch (e) {
    if (context.mounted) {
      _snack(context, '删除失败：${e.message ?? e.code}（库内条目未动）');
    }
  } catch (e) {
    if (context.mounted) _snack(context, '删除失败：$e');
  }
}

/// 供播放页「更多」直接调用的详情行文案（文件信息）。
String entryDetailLine(MediaEntry entry) {
  final MediaItem item = entry.item;
  return <String>[
    entryFileName(path: item.path, title: entry.title, ext: entry.ext),
    formatBytes(entry.sizeBytes),
    entry.libraryName,
  ].join(' · ');
}
