import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/m3u8_parser.dart';
import '../../data/models/playlist.dart';
import '../../data/models/track.dart';
import '../../providers/audio_providers.dart';
import '../../providers/library_providers.dart';
import '../../providers/settings_providers.dart';

/// 新規プレイリスト名を入力して作成するダイアログを表示する。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @param initialTracks 作成と同時に追加する初期トラック一覧（任意）
/// @return 作成された [Playlist]（キャンセル時は null）
Future<Playlist?> showCreatePlaylistDialog(
  BuildContext context,
  WidgetRef ref, {
  List<Track> initialTracks = const [],
}) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('プレイリストを作成'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'プレイリスト名',
            hintText: '例: お気に入り',
          ),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) {
              Navigator.of(dialogContext).pop(value.trim());
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () {
              final text = controller.text.trim();
              if (text.isNotEmpty) {
                Navigator.of(dialogContext).pop(text);
              }
            },
            child: const Text('作成'),
          ),
        ],
      );
    },
  );
  controller.dispose();

  if (name == null || name.isEmpty) return null;
  return ref
      .read(playlistsProvider.notifier)
      .createPlaylist(name, initialTracks: initialTracks);
}

/// 既存プレイリストの名称を変更するダイアログを表示する。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @param playlist 変更対象のプレイリスト
/// @return 変更を実行した場合は true
Future<bool> showRenamePlaylistDialog(
  BuildContext context,
  WidgetRef ref,
  Playlist playlist,
) async {
  final playlistId = playlist.id;
  if (playlistId == null) return false;

  final controller = TextEditingController(text: playlist.name);
  final newName = await showDialog<String>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('プレイリスト名を変更'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '新しいプレイリスト名'),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) {
              Navigator.of(dialogContext).pop(value.trim());
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () {
              final text = controller.text.trim();
              if (text.isNotEmpty) {
                Navigator.of(dialogContext).pop(text);
              }
            },
            child: const Text('保存'),
          ),
        ],
      );
    },
  );
  controller.dispose();

  if (newName == null || newName.isEmpty) return false;
  await ref
      .read(playlistsProvider.notifier)
      .renamePlaylist(playlistId, newName);
  return true;
}

/// プレイリスト削除の確認ダイアログを表示する。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @param playlist 削除対象のプレイリスト
/// @return 削除を実行した場合は true
Future<bool> showDeletePlaylistDialog(
  BuildContext context,
  WidgetRef ref,
  Playlist playlist,
) async {
  final playlistId = playlist.id;
  if (playlistId == null) return false;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('プレイリストを削除'),
        content: Text('「${playlist.name}」を削除しますか？\n（音楽ファイル自体は削除されません）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('削除'),
          ),
        ],
      );
    },
  );

  if (confirmed != true) return false;
  await ref.read(playlistsProvider.notifier).deletePlaylist(playlistId);
  return true;
}

/// 楽曲を既存のプレイリストまたは新規プレイリストへ追加するダイアログを表示する。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @param track 追加する楽曲
/// @return 処理完了Future
Future<void> showAddTrackToPlaylistDialog(
  BuildContext context,
  WidgetRef ref,
  Track track,
) async {
  final playlists = await ref.read(playlistsProvider.future);
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('プレイリストに追加'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.add_rounded),
                title: const Text('新しいプレイリストを作成して追加'),
                onTap: () async {
                  Navigator.of(dialogContext).pop();
                  final created = await showCreatePlaylistDialog(
                    context,
                    ref,
                    initialTracks: [track],
                  );
                  if (created != null && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('「${created.name}」に追加しました'),
                      ),
                    );
                  }
                },
              ),
              if (playlists.isNotEmpty) const Divider(),
              if (playlists.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: playlists.length,
                    itemBuilder: (_, index) {
                      final playlist = playlists[index];
                      return ListTile(
                        leading: const Icon(Icons.queue_music_rounded),
                        title: Text(playlist.name),
                        subtitle: Text('${playlist.trackCount}曲'),
                        onTap: () async {
                          final pid = playlist.id;
                          Navigator.of(dialogContext).pop();
                          if (pid == null) return;
                          await ref
                              .read(playlistsProvider.notifier)
                              .addTrack(pid, track);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('「${playlist.name}」に追加しました'),
                              ),
                            );
                          }
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('閉じる'),
          ),
        ],
      );
    },
  );
}

/// プレイリストを UTF-8 M3U8 ファイルとして保存ダイアログ経由でエクスポートする。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @param playlist エクスポート対象のプレイリスト
/// @return 保存を実行した場合は true
Future<bool> exportPlaylistViaPicker(
  BuildContext context,
  WidgetRef ref,
  Playlist playlist,
) async {
  final settings = ref.read(settingsProvider).value;
  final rootPath = PlaylistsNotifier.resolveExportRootForPlaylist(
    playlist: playlist,
    configuredFolders: settings?.musicFolderPaths ?? const [],
  );
  final content = M3U8Parser.encode(playlist, musicRootPath: rootPath);
  final bytes = Uint8List.fromList(utf8.encode(content));
  final safeName = playlist.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final fileName = '$safeName.m3u8';

  try {
    final savedUri = await FilePicker.saveFile(
      dialogTitle: 'M3U8プレイリストをエクスポート',
      fileName: fileName,
      bytes: bytes,
      mimeType: 'application/vnd.apple.mpegurl',
      windowsOptions: const WindowsOptions(
        saveExtensions: ['m3u8'],
        enforceSaveExtension: false,
      ),
    );
    if (savedUri == null) return false;
    // Windows等でsaveFileがbytes書き込みまで完了しない環境向けの安全フォロー
    if (savedUri.scheme == 'file') {
      final outFile = File(savedUri.toFilePath());
      if (!await outFile.exists()) {
        await outFile.writeAsBytes(bytes, flush: true);
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('「${playlist.name}」をエクスポートしました')),
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('エクスポートに失敗しました: $e')),
      );
    }
    return false;
  }
}

/// M3U8 ファイルをピッカーで選択してプレイリストへインポートする。
///
/// @param context ビルドコンテキスト
/// @param ref Riverpod参照
/// @return インポート作成された [Playlist]（キャンセル・失敗時は null）
Future<Playlist?> importPlaylistViaPicker(
  BuildContext context,
  WidgetRef ref,
) async {
  try {
    final picked = await FilePicker.pickFile(
      dialogTitle: 'M3U8プレイリストを選択',
      type: FileType.custom,
      allowedExtensions: const ['m3u8', 'm3u'],
    );
    final filePath = picked?.path;
    if (filePath == null || filePath.isEmpty) return null;

    final created =
        await ref.read(playlistsProvider.notifier).importM3u8File(filePath);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '「${created.name}」（${created.trackCount}曲）をインポートしました',
          ),
        ),
      );
    }
    return created;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('インポートに失敗しました: $e')),
      );
    }
    return null;
  }
}

/// プレイリストの中身（再生・曲順並び替え・削除・エクスポート）を編集するダイアログを表示する。
///
/// @param context ビルドコンテキスト
/// @param playlistId 編集対象のプレイリストID
/// @return 処理完了Future
Future<void> showPlaylistEditorDialog(
  BuildContext context,
  int playlistId,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _PlaylistEditorDialog(playlistId: playlistId),
  );
}

class _PlaylistEditorDialog extends ConsumerWidget {
  final int playlistId;

  const _PlaylistEditorDialog({required this.playlistId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlistsAsync = ref.watch(playlistsProvider);
    final playlist = playlistsAsync.value?.cast<Playlist?>().firstWhere(
          (p) => p?.id == playlistId,
          orElse: () => null,
        );

    if (playlist == null) {
      return AlertDialog(
        title: const Text('プレイリスト'),
        content: const Text('プレイリストが見つかりませんでした。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('閉じる'),
          ),
        ],
      );
    }

    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              playlist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: '名前を変更',
            icon: const Icon(Icons.edit_rounded, size: 20),
            onPressed: () => showRenamePlaylistDialog(context, ref, playlist),
          ),
          IconButton(
            tooltip: 'M3U8エクスポート',
            icon: const Icon(Icons.file_upload_outlined, size: 20),
            onPressed: () => exportPlaylistViaPicker(context, ref, playlist),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        height: 380,
        child: playlist.tracks.isEmpty
            ? const Center(child: Text('曲がまだ追加されていません'))
            : ReorderableListView.builder(
                buildDefaultDragHandles: true,
                itemCount: playlist.tracks.length,
                onReorderItem: (oldIndex, newIndex) async {
                  await ref
                      .read(playlistsProvider.notifier)
                      .reorderTrack(playlistId, oldIndex, newIndex);
                },
                itemBuilder: (_, index) {
                  final track = playlist.tracks[index];
                  return ListTile(
                    key: ValueKey('${playlistId}_${track.filePath}_$index'),
                    leading: Text(
                      '${index + 1}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    title: Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      track.displayArtist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () {
                      ref.read(playbackControllerProvider).playTracks(
                            playlist.tracks,
                            initialIndex: index,
                          );
                    },
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'プレイリストから外す',
                          icon: const Icon(Icons.remove_circle_outline_rounded),
                          onPressed: () {
                            ref
                                .read(playlistsProvider.notifier)
                                .removeTrackAt(playlistId, index);
                          },
                        ),
                        const SizedBox(width: 24),
                      ],
                    ),
                  );
                },
              ),
      ),
      actions: [
        if (playlist.tracks.isNotEmpty)
          FilledButton.icon(
            onPressed: () {
              ref.read(playbackControllerProvider).playTracks(playlist.tracks);
              Navigator.of(context).pop();
            },
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('すべて再生'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('閉じる'),
        ),
      ],
    );
  }
}
