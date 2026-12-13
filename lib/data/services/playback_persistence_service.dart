import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/app_constants.dart';
import '../../core/path_normalizer.dart';
import '../db/settings_repository.dart';
import '../db/track_repository.dart';
import '../models/playback_snapshot.dart';
import '../models/track.dart';

/// 前回再生状態（曲・キュー・再生位置）の保存と復元を担当するサービス。
///
/// `settings` テーブルに直近の再生スナップショットを保存し、
/// 次回起動時やヘッドレスウィジェット起動時に DB 内の楽曲キャッシュと照合して
/// 削除済みファイルを安全に除外しつつ再生キューと再生位置を復元する。
class PlaybackPersistenceService {
  /// 曲末からこのミリ秒以内または曲長超過の再生位置は先頭（0ms）へ丸める
  static const int _endOfTrackResetThresholdMs = 2000;

  final SettingsRepository _settingsRepository;
  final TrackRepository _trackRepository;

  PlaybackSnapshot? _lastSavedSnapshot;

  /// [PlaybackPersistenceService] を生成する。
  ///
  /// @param settingsRepository 設定テーブル操作用リポジトリ
  /// @param trackRepository 楽曲キャッシュ参照用リポジトリ
  PlaybackPersistenceService(
    this._settingsRepository,
    this._trackRepository,
  );

  /// 再生状態のスナップショットを永続化する。
  ///
  /// 直前に保存した内容と完全に一致する場合は不要な DB 書き込みをスキップする。
  /// 対象曲パスが空の場合はスナップショットをクリアする。
  ///
  /// @param snapshot 保存する再生状態スナップショット
  /// @return 保存完了Future
  Future<void> saveSnapshot(PlaybackSnapshot snapshot) async {
    final trimmedTrackPath = snapshot.trackFilePath.trim();
    if (trimmedTrackPath.isEmpty) {
      await clearSnapshot();
      return;
    }

    final normalizedQueue = List<String>.unmodifiable(
      snapshot.queueFilePaths
          .map((path) => path.trim())
          .where((path) => path.isNotEmpty),
    );
    final safePositionMs = snapshot.positionMs < 0 ? 0 : snapshot.positionMs;

    final canonical = PlaybackSnapshot(
      trackFilePath: trimmedTrackPath,
      queueFilePaths: normalizedQueue,
      positionMs: safePositionMs,
    );

    if (_lastSavedSnapshot == canonical) {
      return;
    }

    await _settingsRepository.setValue(
      AppConstants.lastPlaybackTrackPathKey,
      canonical.trackFilePath,
    );
    await _settingsRepository.setValue(
      AppConstants.lastPlaybackQueuePathsKey,
      jsonEncode(canonical.queueFilePaths),
    );
    await _settingsRepository.setValue(
      AppConstants.lastPlaybackPositionMsKey,
      canonical.positionMs.toString(),
    );
    _lastSavedSnapshot = canonical;
  }

  /// 保存されている生のスナップショットを読み込む。
  ///
  /// 保存データが存在しない、または対象曲パスが空の場合は `null` を返す。
  ///
  /// @return 読み込まれた [PlaybackSnapshot]（未保存時は `null`）
  Future<PlaybackSnapshot?> loadSnapshot() async {
    final trackPath = await _settingsRepository.getValue(
      AppConstants.lastPlaybackTrackPathKey,
    );
    final trimmedTrackPath = trackPath?.trim() ?? '';
    if (trimmedTrackPath.isEmpty) {
      return null;
    }

    final rawQueue = await _settingsRepository.getValue(
      AppConstants.lastPlaybackQueuePathsKey,
    );
    final queuePaths = _decodeQueuePaths(rawQueue);

    final rawPosition = await _settingsRepository.getValue(
      AppConstants.lastPlaybackPositionMsKey,
    );
    final parsedPosition = int.tryParse(rawPosition ?? '') ?? 0;
    final safePositionMs = parsedPosition < 0 ? 0 : parsedPosition;

    final loaded = PlaybackSnapshot(
      trackFilePath: trimmedTrackPath,
      queueFilePaths: queuePaths,
      positionMs: safePositionMs,
    );
    _lastSavedSnapshot = loaded;
    return loaded;
  }

  /// 保存済みスナップショットを DB 内の楽曲キャッシュと照合し、復元可能な状態を構築する。
  ///
  /// パス比較は [PathNormalizer.normalizeForComparison]（Windows では小文字化）で行い、
  /// DB から消滅したファイルは除外する。キュー内の全曲が消滅していても対象曲が
  /// DB に存在する場合は全曲キュー＋該当インデックスへフォールバックする。
  /// また、保存位置が曲長末尾 2 秒以内または曲長超過の場合は `Duration.zero` に丸める。
  ///
  /// @return 復元された再生状態（復元可能な楽曲が存在しない場合は `null`）
  Future<RestoredPlaybackState?> restoreSnapshot() async {
    final snapshot = await loadSnapshot();
    if (snapshot == null) {
      return null;
    }

    final allTracks = await _trackRepository.getAllTracks();
    if (allTracks.isEmpty) {
      return null;
    }

    final trackByKey = <String, Track>{};
    for (final track in allTracks) {
      trackByKey.putIfAbsent(_compareKey(track.filePath), () => track);
    }

    final restoredQueue = <Track>[];
    for (final rawPath in snapshot.queueFilePaths) {
      final matched = trackByKey[_compareKey(rawPath)];
      if (matched != null) {
        restoredQueue.add(matched);
      }
    }

    final targetKey = _compareKey(snapshot.trackFilePath);
    if (restoredQueue.isEmpty) {
      // キューが全滅していても対象曲がライブラリに残っていれば全曲キューで復帰させる
      final fallbackIndex = allTracks.indexWhere(
        (track) => _compareKey(track.filePath) == targetKey,
      );
      if (fallbackIndex < 0) {
        return null;
      }
      final fallbackQueue = List<Track>.unmodifiable(allTracks);
      final targetTrack = fallbackQueue[fallbackIndex];
      return RestoredPlaybackState(
        queue: fallbackQueue,
        initialIndex: fallbackIndex,
        initialPosition: _resolveInitialPosition(
          snapshot.positionMs,
          targetTrack,
        ),
      );
    }

    final finalQueue = List<Track>.unmodifiable(restoredQueue);
    final foundIndex = finalQueue.indexWhere(
      (track) => _compareKey(track.filePath) == targetKey,
    );
    if (foundIndex < 0) {
      // 対象曲のみ削除され他曲が残っている場合は先頭曲の0秒から開始する
      return RestoredPlaybackState(
        queue: finalQueue,
        initialIndex: 0,
        initialPosition: Duration.zero,
      );
    }

    return RestoredPlaybackState(
      queue: finalQueue,
      initialIndex: foundIndex,
      initialPosition: _resolveInitialPosition(
        snapshot.positionMs,
        finalQueue[foundIndex],
      ),
    );
  }

  /// 保存されている前回再生スナップショットをクリアする。
  ///
  /// @return クリア完了Future
  Future<void> clearSnapshot() async {
    _lastSavedSnapshot = null;
    await _settingsRepository.setValue(
      AppConstants.lastPlaybackTrackPathKey,
      '',
    );
    await _settingsRepository.setValue(
      AppConstants.lastPlaybackQueuePathsKey,
      '[]',
    );
    await _settingsRepository.setValue(
      AppConstants.lastPlaybackPositionMsKey,
      '0',
    );
  }

  List<String> _decodeQueuePaths(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) {
        return List<String>.unmodifiable(
          decoded
              .whereType<String>()
              .map((path) => path.trim())
              .where((path) => path.isNotEmpty),
        );
      }
    } catch (_) {
      // 不正なJSONが記録されていた場合は空キューとしてフォールバック判定へ進める
    }
    return const [];
  }

  Duration _resolveInitialPosition(int positionMs, Track track) {
    if (positionMs <= 0) {
      return Duration.zero;
    }
    if (track.durationMs > 0) {
      if (positionMs >= track.durationMs ||
          (track.durationMs - positionMs) <= _endOfTrackResetThresholdMs) {
        return Duration.zero;
      }
    }
    return Duration(milliseconds: positionMs);
  }

  String _compareKey(String rawPath) {
    final normalized = PathNormalizer.normalizeForComparison(rawPath);
    return (!kIsWeb && Platform.isWindows)
        ? normalized.toLowerCase()
        : normalized;
  }
}
