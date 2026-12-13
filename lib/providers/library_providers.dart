import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../core/m3u8_parser.dart';
import '../core/path_normalizer.dart';
import '../data/db/playlist_repository.dart';
import '../data/db/track_repository.dart';
import '../data/models/playlist.dart';
import '../data/models/track.dart';
import '../data/services/artwork_service.dart';
import '../data/services/library_scanner.dart';
import 'settings_providers.dart';

/// ライブラリ画面の表示タブ種別。
enum LibraryTab {
  /// 全曲一覧
  allTracks,

  /// フォルダ別
  folders,

  /// アーティスト別
  artists,

  /// アルバム別
  albums,

  /// プレイリスト一覧
  playlists,
}

/// 楽曲スキャン進捗の状態を表す不変データクラス。
@immutable
class ScanProgressState {
  /// スキャン実行中かどうか
  final bool isScanning;

  /// 処理済みファイル数
  final int processed;

  /// 検出された総ファイル数
  final int total;

  /// エラーメッセージ（正常時は null）
  final String? errorMessage;

  /// [ScanProgressState] を生成する。
  ///
  /// @param isScanning スキャン中フラグ
  /// @param processed 処理済み数
  /// @param total 総ファイル数
  /// @param errorMessage エラーメッセージ
  const ScanProgressState({
    this.isScanning = false,
    this.processed = 0,
    this.total = 0,
    this.errorMessage,
  });

  /// 進捗率（0.0〜1.0）を取得する。
  ///
  /// @return 進捗率（総数が0の場合は null）
  double? get progressRatio =>
      total > 0 ? (processed / total).clamp(0.0, 1.0) : null;
}

/// 楽曲キャッシュリポジトリプロバイダ。
final trackRepositoryProvider = Provider<TrackRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return TrackRepository(db);
});

/// プレイリストリポジトリプロバイダ。
final playlistRepositoryProvider = Provider<PlaylistRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return PlaylistRepository(db);
});

/// ライブラリスキャナサービスプロバイダ。
final libraryScannerProvider = Provider<LibraryScanner>((ref) {
  return const LibraryScanner();
});

/// アルバムアートワーク取得・LRUキャッシュサービスプロバイダ。
final artworkServiceProvider = Provider<ArtworkService>((ref) {
  final service = ArtworkService();
  ref.onDispose(service.clearCache);
  return service;
});

/// 指定された [Track] のカバーアートワーク画像バイト列を遅延取得するプロバイダ。
final trackArtworkProvider =
    FutureProvider.family<Uint8List?, Track>((ref, track) async {
  return ref.watch(artworkServiceProvider).loadArtwork(track);
});

/// ライブラリ表示タブの現在選択状態を管理する Notifier。
class LibraryTabNotifier extends Notifier<LibraryTab> {
  @override
  LibraryTab build() => LibraryTab.allTracks;

  /// 表示タブを切り替える。
  ///
  /// @param tab 新しい [LibraryTab]
  void select(LibraryTab tab) {
    state = tab;
  }
}

/// ライブラリ表示タブプロバイダ。
final libraryTabProvider =
    NotifierProvider<LibraryTabNotifier, LibraryTab>(LibraryTabNotifier.new);

/// 検索キーワードを管理する Notifier。
class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  /// 検索キーワードを更新する。
  ///
  /// @param query 入力された検索語
  void setQuery(String query) {
    state = query;
  }

  /// 検索キーワードをクリアする。
  void clear() {
    state = '';
  }
}

/// 検索キーワードプロバイダ。
final searchQueryProvider =
    NotifierProvider<SearchQueryNotifier, String>(SearchQueryNotifier.new);

/// スキャン進捗状態を管理する Notifier。
class ScanProgressNotifier extends Notifier<ScanProgressState> {
  @override
  ScanProgressState build() => const ScanProgressState();

  /// スキャン進捗を更新する。
  ///
  /// @param nextState 新しい進捗状態
  void update(ScanProgressState nextState) {
    state = nextState;
  }
}

/// スキャン進捗プロバイダ。
final scanProgressProvider =
    NotifierProvider<ScanProgressNotifier, ScanProgressState>(
  ScanProgressNotifier.new,
);

/// DBキャッシュ済みの全楽曲一覧を管理し、複数フォルダ再スキャンを行う Notifier。
class TracksNotifier extends AsyncNotifier<List<Track>> {
  @override
  Future<List<Track>> build() async {
    final repo = ref.watch(trackRepositoryProvider);
    return repo.getAllTracks();
  }

  /// 設定されたすべての音楽フォルダをスキャンし、DBキャッシュと状態を更新する。
  ///
  /// フォルダが1件も登録されていない場合はエラーにせずDBからキャッシュをクリアして空一覧とする。
  ///
  /// @param rootPath 単一フォルダを明示指定する後方互換パラメータ（任意）
  /// @param rootPaths 複数フォルダを明示指定するパラメータ（省略時は設定済みの全フォルダ）
  /// @param forceRescan タグ情報を強制的に再取得する場合は true
  /// @return スキャン結果の [Track] 一覧
  Future<List<Track>> scanLibrary({
    String? rootPath,
    List<String>? rootPaths,
    bool forceRescan = false,
  }) async {
    final targetPaths = rootPaths ??
        (rootPath != null && rootPath.trim().isNotEmpty
            ? [rootPath.trim()]
            : (ref.read(settingsProvider).value?.musicFolderPaths ?? const []));

    final scanner = ref.read(libraryScannerProvider);
    final trackRepo = ref.read(trackRepositoryProvider);
    final progressNotifier = ref.read(scanProgressProvider.notifier);

    if (targetPaths.isEmpty) {
      final cleared = await trackRepo.syncScannedTracks(const []);
      ref.read(artworkServiceProvider).clearCache();
      state = AsyncData(cleared);
      ref.invalidate(playlistsProvider);
      progressNotifier.update(const ScanProgressState());
      return cleared;
    }

    progressNotifier.update(
      const ScanProgressState(isScanning: true, processed: 0, total: 0),
    );

    try {
      final tracks = await scanner.scanAndSyncMultiple(
        targetPaths,
        trackRepo,
        forceRescan: forceRescan,
        onProgress: (processed, total) {
          progressNotifier.update(
            ScanProgressState(
              isScanning: true,
              processed: processed,
              total: total,
            ),
          );
        },
      );
      ref.read(artworkServiceProvider).clearCache();
      state = AsyncData(tracks);
      // スキャンに伴うトラックID整理後にプレイリスト一覧も再読込して整合させる
      ref.invalidate(playlistsProvider);
      progressNotifier.update(
        ScanProgressState(
          isScanning: false,
          processed: tracks.length,
          total: tracks.length,
        ),
      );
      return tracks;
    } catch (error) {
      progressNotifier.update(
        ScanProgressState(
          isScanning: false,
          errorMessage: error.toString(),
        ),
      );
      rethrow;
    }
  }

  /// DBキャッシュから楽曲一覧を再読込する。
  ///
  /// @return 取得完了Future
  Future<void> refreshFromDb() async {
    final repo = ref.read(trackRepositoryProvider);
    state = AsyncData(await repo.getAllTracks());
  }
}

/// 全楽曲キャッシュプロバイダ。
final tracksProvider =
    AsyncNotifierProvider<TracksNotifier, List<Track>>(TracksNotifier.new);

/// 検索キーワードに基づくフィルタリング済み楽曲一覧プロバイダ。
///
/// キーワード入力時はローカルDB（[TrackRepository.searchTracks]）を用いて
/// タイトル・アーティスト・アルバム・パスを高速検索する。
final filteredTracksProvider = FutureProvider<List<Track>>((ref) async {
  final allTracks = await ref.watch(tracksProvider.future);
  final query = ref.watch(searchQueryProvider).trim();
  if (query.isEmpty) {
    return allTracks;
  }
  final repo = ref.watch(trackRepositoryProvider);
  return repo.searchTracks(query);
});

/// プレイリスト一覧・CRUD・並び替え・M3U8入出力を管理する Notifier。
class PlaylistsNotifier extends AsyncNotifier<List<Playlist>> {
  @override
  Future<List<Playlist>> build() async {
    final repo = ref.watch(playlistRepositoryProvider);
    return repo.getAllPlaylists();
  }

  /// 新規プレイリストを作成する。
  ///
  /// @param name プレイリスト名
  /// @param initialTracks 初期収録曲一覧（任意）
  /// @return 作成された [Playlist]
  Future<Playlist> createPlaylist(
    String name, {
    List<Track> initialTracks = const [],
  }) async {
    final repo = ref.read(playlistRepositoryProvider);
    final created = await repo.createPlaylist(
      name,
      initialTracks: initialTracks,
    );
    await _reload();
    return created;
  }

  /// プレイリストの名称を変更する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param newName 新しい名称
  /// @return 更新完了Future
  Future<void> renamePlaylist(int playlistId, String newName) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.renamePlaylist(playlistId, newName);
    await _reload();
  }

  /// プレイリストを削除する。
  ///
  /// @param playlistId 削除対象のプレイリストID
  /// @return 削除完了Future
  Future<void> deletePlaylist(int playlistId) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.deletePlaylist(playlistId);
    await _reload();
  }

  /// プレイリストに1曲追加する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param track 追加する楽曲
  /// @return 追加完了Future
  Future<void> addTrack(int playlistId, Track track) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.addTrackToPlaylist(playlistId, track);
    await _reload();
  }

  /// プレイリストから指定位置の曲を削除する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param index 削除する曲インデックス
  /// @return 削除完了Future
  Future<void> removeTrackAt(int playlistId, int index) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.removeTrackAt(playlistId, index);
    await _reload();
  }

  /// プレイリスト内の曲順を並び替える。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param oldIndex 移動元インデックス
  /// @param newIndex 移動先インデックス
  /// @return 並び替え完了Future
  Future<void> reorderTrack(
    int playlistId,
    int oldIndex,
    int newIndex,
  ) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.reorderTrack(playlistId, oldIndex, newIndex);
    await _reload();
  }

  /// M3U8 ファイルを読み込み、新規プレイリストとしてインポートする。
  ///
  /// 登録済みの複数音楽フォルダの中からファイル解決に一致するルートを優先選択する。
  ///
  /// @param filePath 読み込む `.m3u8` ファイルパス
  /// @param customName 明示指定するプレイリスト名（省略時は `#PLAYLIST:` またはファイル名）
  /// @return インポート作成された [Playlist]
  Future<Playlist> importM3u8File(
    String filePath, {
    String? customName,
  }) async {
    final parsed = await M3U8Parser.parseFile(filePath);
    final rawContent = await File(filePath).readAsString();
    final configuredFolders =
        ref.read(settingsProvider).value?.musicFolderPaths ?? const [];
    final knownTracks = await ref.read(trackRepositoryProvider).getAllTracks();

    final musicRoot = _resolveImportRoot(
      parsedEntries: parsed.entries,
      configuredFolders: configuredFolders,
      knownTracks: knownTracks,
      fallbackDir: File(filePath).parent.path,
    );

    final resolvedTracks = M3U8Parser.resolveTracks(
      rawContent,
      musicRootPath: musicRoot,
      knownTracks: knownTracks,
    );

    final fallbackName = p.basenameWithoutExtension(filePath);
    final playlistName = (customName != null && customName.trim().isNotEmpty)
        ? customName.trim()
        : (parsed.playlistName ?? fallbackName);

    final created = await createPlaylist(
      playlistName,
      initialTracks: resolvedTracks,
    );
    // トラックテーブルへ新規登録された可能性があるため一覧も再読込
    await ref.read(tracksProvider.notifier).refreshFromDb();
    return created;
  }

  /// 指定プレイリストを UTF-8 M3U8 ファイルへエクスポートする。
  ///
  /// 登録済み複数音楽フォルダの中から収録曲に一致するルートを優先解決する。
  ///
  /// @param playlist エクスポート対象プレイリスト
  /// @param outputFilePath 出力先ファイルパス
  /// @return 書き出し完了Future
  Future<void> exportM3u8File(
    Playlist playlist,
    String outputFilePath,
  ) async {
    final configuredFolders =
        ref.read(settingsProvider).value?.musicFolderPaths ?? const [];
    final musicRoot = resolveExportRootForPlaylist(
      playlist: playlist,
      configuredFolders: configuredFolders,
      fallbackDir: File(outputFilePath).parent.path,
    );
    await M3U8Parser.exportToFile(
      playlist,
      outputFilePath,
      musicRootPath: musicRoot,
    );
  }

  String _resolveImportRoot({
    required List<M3u8Entry> parsedEntries,
    required List<String> configuredFolders,
    required List<Track> knownTracks,
    required String fallbackDir,
  }) {
    if (configuredFolders.isEmpty) {
      return fallbackDir;
    }
    if (configuredFolders.length == 1 || parsedEntries.isEmpty) {
      return configuredFolders.first;
    }

    final knownKeys = {
      for (final track in knownTracks)
        _compareKey(track.filePath),
    };

    for (final folder in configuredFolders) {
      for (final entry in parsedEntries.take(5)) {
        final candidate = PathNormalizer.resolveRelativePath(entry.path, folder);
        if (knownKeys.contains(_compareKey(candidate)) ||
            File(candidate).existsSync()) {
          return folder;
        }
      }
    }
    return configuredFolders.first;
  }

  /// プレイリストエクスポート時に使用する音楽ルートフォルダを解決する。
  ///
  /// @param playlist 対象プレイリスト
  /// @param configuredFolders 登録済み音楽フォルダ一覧
  /// @param fallbackDir フォルダ未登録時のフォールバック先
  /// @return 採用するルートフォルダパス
  static String resolveExportRootForPlaylist({
    required Playlist playlist,
    required List<String> configuredFolders,
    String fallbackDir = '',
  }) {
    if (configuredFolders.isEmpty) {
      return fallbackDir;
    }
    if (playlist.tracks.isEmpty || configuredFolders.length == 1) {
      return configuredFolders.first;
    }
    final firstTrackKey = _compareKey(playlist.tracks.first.filePath);
    for (final folder in configuredFolders) {
      final folderKey = _compareKey(folder);
      if (firstTrackKey == folderKey ||
          firstTrackKey.startsWith('$folderKey/')) {
        return folder;
      }
    }
    return configuredFolders.first;
  }

  static String _compareKey(String rawPath) {
    final norm = PathNormalizer.normalizeForComparison(rawPath);
    return (!kIsWeb && Platform.isWindows) ? norm.toLowerCase() : norm;
  }

  Future<void> _reload() async {
    final repo = ref.read(playlistRepositoryProvider);
    state = AsyncData(await repo.getAllPlaylists());
  }
}

/// プレイリスト一覧プロバイダ。
final playlistsProvider =
    AsyncNotifierProvider<PlaylistsNotifier, List<Playlist>>(
  PlaylistsNotifier.new,
);
