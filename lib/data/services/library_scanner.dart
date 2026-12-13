import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../core/app_constants.dart';
import '../../core/path_normalizer.dart';
import '../db/track_repository.dart';
import '../models/track.dart';

/// スキャン進捗を通知するコールバック型。
///
/// @param processed 処理済みファイル数
/// @param total 検出された総音声ファイル数
typedef ScanProgressCallback = void Function(int processed, int total);

/// ローカルフォルダを再帰走査して音声ファイルのメタデータを抽出するサービス。
///
/// `.mp3`, `.flac`, `.m4a`, `.wav`, `.ogg` を対象とし、`audio_metadata_reader`
/// を用いてタイトル・アーティスト・アルバム・再生時間・ビットレートを取得する。
class LibraryScanner {
  /// [LibraryScanner] インスタンスを生成する。
  const LibraryScanner();

  /// 単一ディレクトリ配下を再帰スキャンし、[Track] の一覧を返す。
  ///
  /// キャッシュ済みトラックマップ（[cachedByPath]）が渡され、かつ [forceRescan] が false の場合、
  /// ファイルサイズと最終更新日時が一致するファイルはタグ再解析をスキップして高速化する。
  ///
  /// @param rootDirectoryPath スキャン対象の音楽ルートフォルダパス
  /// @param cachedByPath 既存キャッシュ（キー: ファイルパス）
  /// @param forceRescan キャッシュを無視して全ファイルを再解析する場合は true
  /// @param onProgress 進捗通知コールバック（任意）
  /// @return スキャンで検出された [Track] 一覧
  Future<List<Track>> scanDirectory(
    String rootDirectoryPath, {
    Map<String, Track> cachedByPath = const {},
    bool forceRescan = false,
    ScanProgressCallback? onProgress,
  }) {
    return scanDirectories(
      [rootDirectoryPath],
      cachedByPath: cachedByPath,
      forceRescan: forceRescan,
      onProgress: onProgress,
    );
  }

  /// 複数のディレクトリ配下を再帰スキャンし、重複を排除した [Track] 一覧を返す。
  ///
  /// 親子関係にあるフォルダが同時指定された場合でも、正規化パス（Windowsでは大文字小文字無視）
  /// により重複登録を防止する。
  ///
  /// @param rootDirectoryPaths スキャン対象の音楽フォルダパス一覧
  /// @param cachedByPath 既存キャッシュ（キー: ファイルパス）
  /// @param forceRescan キャッシュを無視して全ファイルを再解析する場合は true
  /// @param onProgress 進捗通知コールバック（任意）
  /// @return 重複排除された [Track] 一覧
  Future<List<Track>> scanDirectories(
    List<String> rootDirectoryPaths, {
    Map<String, Track> cachedByPath = const {},
    bool forceRescan = false,
    ScanProgressCallback? onProgress,
  }) async {
    final uniqueDirs = <Directory>[];
    final seenDirKeys = <String>{};

    for (final rawPath in rootDirectoryPaths) {
      final trimmed = rawPath.trim();
      if (trimmed.isEmpty) continue;
      final dir = Directory(trimmed);
      if (!await dir.exists()) continue;

      final dirKey = _dedupKey(dir.path);
      if (seenDirKeys.add(dirKey)) {
        uniqueDirs.add(dir);
      }
    }

    if (uniqueDirs.isEmpty) {
      return const [];
    }

    final normalizedCache = <String, Track>{};
    for (final entry in cachedByPath.entries) {
      normalizedCache[_dedupKey(entry.key)] = entry.value;
    }

    final audioFiles = <File>[];
    final seenFileKeys = <String>{};
    for (final rootDir in uniqueDirs) {
      final found = await _collectAudioFiles(rootDir);
      for (final file in found) {
        final fileKey = _dedupKey(file.path);
        if (seenFileKeys.add(fileKey)) {
          audioFiles.add(file);
        }
      }
    }

    audioFiles.sort(
      (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
    );

    final total = audioFiles.length;
    final tracks = <Track>[];

    for (var i = 0; i < total; i++) {
      final file = audioFiles[i];
      final track = await _extractTrack(
        file,
        cachedByPath: cachedByPath,
        normalizedCache: normalizedCache,
        forceRescan: forceRescan,
      );
      if (track != null) {
        tracks.add(track);
      }
      onProgress?.call(i + 1, total);

      // 大量ファイルスキャン時にUIイベントループを詰まらせないよう適度に譲る
      if ((i + 1) % 20 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    return tracks;
  }

  /// 単一ディレクトリをスキャンし、結果を [TrackRepository] へ同期保存する。
  ///
  /// @param rootDirectoryPath スキャン対象の音楽ルートフォルダパス
  /// @param trackRepository 楽曲キャッシュリポジトリ
  /// @param forceRescan タグ情報を強制再取得する場合は true
  /// @param onProgress 進捗通知コールバック（任意）
  /// @return DB同期後の最新 [Track] 一覧
  Future<List<Track>> scanAndSync(
    String rootDirectoryPath,
    TrackRepository trackRepository, {
    bool forceRescan = false,
    ScanProgressCallback? onProgress,
  }) {
    return scanAndSyncMultiple(
      [rootDirectoryPath],
      trackRepository,
      forceRescan: forceRescan,
      onProgress: onProgress,
    );
  }

  /// 複数ディレクトリをスキャンし、結果を [TrackRepository] へ同期保存する。
  ///
  /// @param rootDirectoryPaths スキャン対象の音楽フォルダパス一覧
  /// @param trackRepository 楽曲キャッシュリポジトリ
  /// @param forceRescan タグ情報を強制再取得する場合は true
  /// @param onProgress 進捗通知コールバック（任意）
  /// @return DB同期後の最新 [Track] 一覧
  Future<List<Track>> scanAndSyncMultiple(
    List<String> rootDirectoryPaths,
    TrackRepository trackRepository, {
    bool forceRescan = false,
    ScanProgressCallback? onProgress,
  }) async {
    final existing = await trackRepository.getAllTracks();
    final cachedByPath = <String, Track>{
      for (final t in existing) t.filePath: t,
    };

    final scanned = await scanDirectories(
      rootDirectoryPaths,
      cachedByPath: cachedByPath,
      forceRescan: forceRescan,
      onProgress: onProgress,
    );

    return trackRepository.syncScannedTracks(scanned);
  }

  Future<List<File>> _collectAudioFiles(Directory rootDir) async {
    final files = <File>[];
    final queue = <Directory>[rootDir];

    while (queue.isNotEmpty) {
      final current = queue.removeLast();
      try {
        await for (final entity in current.list(followLinks: false)) {
          if (entity is Directory) {
            queue.add(entity);
          } else if (entity is File) {
            final ext = p.extension(entity.path).toLowerCase();
            if (AppConstants.supportedAudioExtensions.contains(ext)) {
              files.add(entity);
            }
          }
        }
      } on FileSystemException {
        // アクセス権限のないシステムフォルダ等はスキップしてスキャンを継続する
        continue;
      }
    }

    return files;
  }

  Future<Track?> _extractTrack(
    File file, {
    required Map<String, Track> cachedByPath,
    required Map<String, Track> normalizedCache,
    required bool forceRescan,
  }) async {
    try {
      final stat = await file.stat();
      final normalizedPath = PathNormalizer.toNative(file.path);
      final fileSize = stat.size;
      final lastModifiedMs = stat.modified.millisecondsSinceEpoch;

      if (!forceRescan) {
        final cached =
            cachedByPath[normalizedPath] ?? normalizedCache[_dedupKey(file.path)];
        if (cached != null &&
            cached.fileSize == fileSize &&
            cached.lastModifiedMs == lastModifiedMs) {
          return cached;
        }
      }

      String title = p.basenameWithoutExtension(file.path);
      String artist = '';
      String album = '';
      int durationMs = 0;
      int? trackNumber;
      int? bitrateKbps;

      try {
        final metadata = readMetadata(file, getImage: false);
        final rawTitle = metadata.title?.trim();
        if (rawTitle != null && rawTitle.isNotEmpty) {
          title = rawTitle;
        }
        artist = metadata.artist?.trim() ?? '';
        album = metadata.album?.trim() ?? '';
        durationMs = metadata.duration?.inMilliseconds ?? 0;
        trackNumber = metadata.trackNumber;
        final rawBitrate = metadata.bitrate;
        if (rawBitrate != null && rawBitrate > 0) {
          // audio_metadata_reader は bps または kbps を返す形式差があるため2000超はbpsとしてkbps化
          bitrateKbps =
              rawBitrate > 2000 ? (rawBitrate / 1000).round() : rawBitrate;
        }
      } catch (_) {
        // タグ破損・未対応タグ形式でもファイル名フォールバックで登録する
      }

      return Track(
        filePath: normalizedPath,
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        folderPath: PathNormalizer.toNative(file.parent.path),
        trackNumber: trackNumber,
        fileSize: fileSize,
        lastModifiedMs: lastModifiedMs,
        bitrateKbps: bitrateKbps,
      );
    } on FileSystemException {
      return null;
    }
  }

  String _dedupKey(String rawPath) {
    final normalized = PathNormalizer.normalizeForComparison(rawPath);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}
