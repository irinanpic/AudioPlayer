import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../data/models/playlist.dart';
import '../../data/models/track.dart';
import '../../providers/audio_providers.dart';
import '../../providers/library_providers.dart';
import '../../providers/settings_providers.dart';
import '../widgets/track_artwork.dart';
import 'player_view.dart';
import 'playlist_dialogs.dart';

/// 楽曲ライブラリ・フォルダ・アーティスト・アルバム・プレイリストの一覧画面。
///
/// キーワード検索、タブ切替、および `ListView.builder` による遅延描画を行い、
/// 大量楽曲でも軽量に動作する。各タブ専用の [ScrollController] と
/// グループ詳細遷移時の [IndexedStack] により、一覧へ戻った際もスクロール位置を保持する。
class LibraryView extends ConsumerStatefulWidget {
  /// 設定画面を開くためのコールバック（フォルダ未選択時の誘導用）
  final VoidCallback? onOpenSettings;

  /// [LibraryView] を生成する。
  ///
  /// @param onOpenSettings 設定画面を開くコールバック
  const LibraryView({
    super.key,
    this.onOpenSettings,
  });

  @override
  ConsumerState<LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends ConsumerState<LibraryView> {
  final TextEditingController _searchController = TextEditingController();
  late final Map<LibraryTab, ScrollController> _tabScrollControllers;
  String? _selectedGroupKey;
  String? _selectedGroupTitle;

  @override
  void initState() {
    super.initState();
    _tabScrollControllers = {
      for (final tab in LibraryTab.values) tab: ScrollController(),
    };
  }

  @override
  void dispose() {
    _searchController.dispose();
    for (final controller in _tabScrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _selectTab(LibraryTab tab) {
    setState(() {
      _selectedGroupKey = null;
      _selectedGroupTitle = null;
    });
    ref.read(libraryTabProvider.notifier).select(tab);
  }

  void _clearSelectedGroup() {
    if (_selectedGroupKey == null) return;
    setState(() {
      _selectedGroupKey = null;
      _selectedGroupTitle = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = ref.watch(libraryTabProvider);
    final scanProgress = ref.watch(scanProgressProvider);
    final settingsAsync = ref.watch(settingsProvider);
    final musicFolderPaths =
        settingsAsync.value?.musicFolderPaths ?? const <String>[];

    return PopScope(
      canPop: _selectedGroupKey == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectedGroupKey != null) {
          _clearSelectedGroup();
        }
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: '曲名・アーティスト・アルバムで検索',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        tooltip: '検索をクリア',
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchController.clear();
                          ref.read(searchQueryProvider.notifier).clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
              onChanged: (value) {
                ref.read(searchQueryProvider.notifier).setQuery(value);
                setState(() {});
              },
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                _buildTabChip(LibraryTab.allTracks, '全曲', activeTab),
                const SizedBox(width: 8),
                _buildTabChip(LibraryTab.folders, 'フォルダ', activeTab),
                const SizedBox(width: 8),
                _buildTabChip(LibraryTab.artists, 'アーティスト', activeTab),
                const SizedBox(width: 8),
                _buildTabChip(LibraryTab.albums, 'アルバム', activeTab),
                const SizedBox(width: 8),
                _buildTabChip(LibraryTab.playlists, 'プレイリスト', activeTab),
              ],
            ),
          ),
          if (scanProgress.isScanning)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: scanProgress.progressRatio),
                  const SizedBox(height: 4),
                  Text(
                    scanProgress.total > 0
                        ? 'スキャン中: ${scanProgress.processed} / ${scanProgress.total} 曲'
                        : '音楽ファイルを検索中...',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          const Divider(),
          Expanded(
            child: activeTab == LibraryTab.playlists
                ? _buildPlaylistsTab()
                : _buildTracksOrGroups(activeTab, musicFolderPaths),
          ),
        ],
      ),
    );
  }

  Widget _buildTabChip(LibraryTab tab, String label, LibraryTab activeTab) {
    final selected = tab == activeTab;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => _selectTab(tab),
    );
  }

  Widget _buildTracksOrGroups(
    LibraryTab activeTab,
    List<String> musicFolderPaths,
  ) {
    final tracksAsync = ref.watch(filteredTracksProvider);
    final currentTrack = ref.watch(currentTrackProvider).value;

    return tracksAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('読み込みエラー: $err'),
        ),
      ),
      data: (tracks) {
        if (tracks.isEmpty) {
          return _buildEmptyLibraryGuide(musicFolderPaths);
        }

        if (activeTab == LibraryTab.allTracks) {
          return _buildTrackListView(
            tracks,
            currentTrack,
            controller: _tabScrollControllers[LibraryTab.allTracks],
            storageKey: const PageStorageKey<String>('library_tab_allTracks'),
          );
        }

        // フォルダ / アーティスト / アルバム別にグループ化して遅延リスト表示
        final grouped = <String, List<Track>>{};
        for (final track in tracks) {
          final key = _groupKeyForTrack(track, activeTab);
          grouped.putIfAbsent(key, () => <Track>[]).add(track);
        }
        final keys = grouped.keys.toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

        final groupListView = ListView.builder(
          key: PageStorageKey<String>('group_list_${activeTab.name}'),
          controller: _tabScrollControllers[activeTab],
          itemCount: keys.length,
          itemBuilder: (context, index) {
            final key = keys[index];
            final groupTracks = grouped[key]!;
            final displayTitle = activeTab == LibraryTab.folders
                ? (p.basename(key).isNotEmpty ? p.basename(key) : key)
                : key;

            final leading = activeTab == LibraryTab.albums
                ? TrackArtwork(
                    track: groupTracks.first,
                    size: 40,
                    borderRadius: 8,
                  )
                : Icon(
                    activeTab == LibraryTab.folders
                        ? Icons.folder_outlined
                        : Icons.person_outline_rounded,
                  );

            return ListTile(
              leading: leading,
              title: Text(
                displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                activeTab == LibraryTab.folders
                    ? '$key (${groupTracks.length}曲)'
                    : '${groupTracks.length}曲',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () {
                setState(() {
                  _selectedGroupKey = key;
                  _selectedGroupTitle = displayTitle;
                });
              },
            );
          },
        );

        final Widget detailTracksView;
        if (_selectedGroupKey == null) {
          detailTracksView = const SizedBox.shrink();
        } else {
          final groupTracks = grouped[_selectedGroupKey] ?? const <Track>[];
          detailTracksView = Column(
            children: [
              ListTile(
                leading: IconButton(
                  tooltip: '一覧へ戻る',
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: _clearSelectedGroup,
                ),
                title: Text(
                  _selectedGroupTitle ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text('${groupTracks.length}曲'),
                trailing: groupTracks.isNotEmpty
                    ? TextButton.icon(
                        onPressed: () => ref
                            .read(playbackControllerProvider)
                            .playTracks(groupTracks),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('すべて再生'),
                      )
                    : null,
              ),
              const Divider(),
              Expanded(
                child: _buildTrackListView(
                  groupTracks,
                  currentTrack,
                  storageKey: ValueKey<String>(
                    'group_detail_${activeTab.name}_$_selectedGroupKey',
                  ),
                ),
              ),
            ],
          );
        }

        // グループ一覧をツリーから破棄せずに切り替えることで戻り時のスクロール位置を厳密に維持する
        return IndexedStack(
          index: _selectedGroupKey == null ? 0 : 1,
          children: [
            groupListView,
            detailTracksView,
          ],
        );
      },
    );
  }

  String _groupKeyForTrack(Track track, LibraryTab tab) {
    return switch (tab) {
      LibraryTab.folders =>
        track.folderPath.isNotEmpty ? track.folderPath : '不明なフォルダ',
      LibraryTab.artists => track.displayArtist,
      LibraryTab.albums => track.displayAlbum,
      _ => '',
    };
  }

  Widget _buildTrackListView(
    List<Track> tracks,
    Track? currentTrack, {
    ScrollController? controller,
    Key? storageKey,
  }) {
    return ListView.builder(
      key: storageKey,
      controller: controller,
      itemCount: tracks.length,
      itemBuilder: (context, index) {
        final track = tracks[index];
        final isSelected = currentTrack?.filePath == track.filePath;
        final colorScheme = Theme.of(context).colorScheme;
        final badge = track.audioFormatBadge;
        final subtitleText = badge.isNotEmpty
            ? '${track.displayArtist} · ${track.displayAlbum} ($badge)'
            : '${track.displayArtist} · ${track.displayAlbum}';

        return ListTile(
          leading: Stack(
            clipBehavior: Clip.none,
            children: [
              TrackArtwork(
                track: track,
                size: 40,
                borderRadius: 8,
              ),
              if (isSelected)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: colorScheme.primary,
                        width: 1.5,
                      ),
                    ),
                    child: Icon(
                      Icons.graphic_eq_rounded,
                      color: colorScheme.primary,
                      size: 20,
                    ),
                  ),
                ),
            ],
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.normal,
              color: isSelected ? colorScheme.primary : null,
            ),
          ),
          subtitle: Text(
            subtitleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (track.durationMs > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    PlayerView.formatDuration(track.duration),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              IconButton(
                tooltip: 'プレイリストに追加',
                icon: const Icon(Icons.playlist_add_rounded, size: 20),
                onPressed: () =>
                    showAddTrackToPlaylistDialog(context, ref, track),
              ),
            ],
          ),
          onTap: () {
            ref
                .read(playbackControllerProvider)
                .playTracks(tracks, initialIndex: index);
          },
        );
      },
    );
  }

  Widget _buildPlaylistsTab() {
    final playlistsAsync = ref.watch(playlistsProvider);
    final query = ref.watch(searchQueryProvider).trim().toLowerCase();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => showCreatePlaylistDialog(context, ref),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('新規プレイリスト'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => importPlaylistViaPicker(context, ref),
                  icon: const Icon(Icons.file_download_outlined),
                  label: const Text('M3U8読込'),
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: playlistsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => Center(child: Text('読み込みエラー: $err')),
            data: (playlists) {
              final filtered = query.isEmpty
                  ? playlists
                  : playlists
                      .where((p) => p.name.toLowerCase().contains(query))
                      .toList();

              if (filtered.isEmpty) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('プレイリストがありません。「新規プレイリスト」から作成できます。'),
                  ),
                );
              }

              return ListView.builder(
                key: const PageStorageKey<String>('library_tab_playlists'),
                controller: _tabScrollControllers[LibraryTab.playlists],
                itemCount: filtered.length,
                itemBuilder: (context, index) {
                  final playlist = filtered[index];
                  return _buildPlaylistTile(playlist);
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPlaylistTile(Playlist playlist) {
    final pid = playlist.id;
    return ListTile(
      leading: const Icon(Icons.queue_music_rounded),
      title: Text(
        playlist.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${playlist.trackCount}曲 · ${PlayerView.formatDuration(playlist.totalDuration)}',
      ),
      onTap: () {
        if (pid != null) {
          showPlaylistEditorDialog(context, pid);
        }
      },
      trailing: PopupMenuButton<String>(
        tooltip: 'プレイリスト操作',
        onSelected: (action) async {
          switch (action) {
            case 'play':
              if (playlist.tracks.isNotEmpty) {
                await ref
                    .read(playbackControllerProvider)
                    .playTracks(playlist.tracks);
              }
              break;
            case 'edit':
              if (pid != null && mounted) {
                await showPlaylistEditorDialog(context, pid);
              }
              break;
            case 'rename':
              if (mounted) {
                await showRenamePlaylistDialog(context, ref, playlist);
              }
              break;
            case 'export':
              if (mounted) {
                await exportPlaylistViaPicker(context, ref, playlist);
              }
              break;
            case 'delete':
              if (mounted) {
                await showDeletePlaylistDialog(context, ref, playlist);
              }
              break;
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'play', child: Text('すべて再生')),
          PopupMenuItem(value: 'edit', child: Text('曲を編集・並び替え')),
          PopupMenuItem(value: 'rename', child: Text('名前を変更')),
          PopupMenuItem(value: 'export', child: Text('M3U8エクスポート')),
          PopupMenuItem(value: 'delete', child: Text('削除')),
        ],
      ),
    );
  }

  Widget _buildEmptyLibraryGuide(List<String> musicFolderPaths) {
    final query = ref.watch(searchQueryProvider).trim();
    if (query.isNotEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('検索条件に一致する曲が見つかりませんでした。'),
        ),
      );
    }

    final hasFolders = musicFolderPaths.isNotEmpty;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_open_rounded,
              size: 52,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              hasFolders ? '楽曲がまだ登録されていません' : '音楽フォルダが未設定です',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              hasFolders
                  ? '登録済みフォルダ（${musicFolderPaths.length}件）を再スキャンして楽曲を読み込んでください。'
                  : '設定画面から音楽フォルダを追加してスキャンを実行してください。',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            if (hasFolders)
              FilledButton.icon(
                onPressed: () {
                  ref.read(tracksProvider.notifier).scanLibrary();
                },
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('今すぐスキャン'),
              )
            else if (widget.onOpenSettings != null)
              FilledButton.icon(
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.settings_rounded),
                label: const Text('設定を開く'),
              ),
          ],
        ),
      ),
    );
  }
}
