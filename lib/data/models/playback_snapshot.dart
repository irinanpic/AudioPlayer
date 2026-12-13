import 'package:flutter/foundation.dart';

import 'track.dart';

/// 永続化される前回再生状態のスナップショットモデル。
///
/// 最後に選択・再生していた楽曲パス、再生キュー内の楽曲パス一覧、
/// および再生位置（ミリ秒）を保持する。
@immutable
class PlaybackSnapshot {
  /// 最終再生楽曲のファイルパス
  final String trackFilePath;

  /// 最終再生キューに含まれる楽曲ファイルパス一覧
  final List<String> queueFilePaths;

  /// 最終再生位置（ミリ秒）
  final int positionMs;

  /// [PlaybackSnapshot] インスタンスを生成する。
  ///
  /// @param trackFilePath 最終再生楽曲のファイルパス
  /// @param queueFilePaths 最終再生キューに含まれる楽曲ファイルパス一覧
  /// @param positionMs 最終再生位置（ミリ秒、既定値: 0）
  const PlaybackSnapshot({
    required this.trackFilePath,
    required this.queueFilePaths,
    this.positionMs = 0,
  });

  /// 一部フィールドを差し替えた新しい [PlaybackSnapshot] を生成する。
  ///
  /// @param trackFilePath 差し替える楽曲ファイルパス
  /// @param queueFilePaths 差し替えるキュー内ファイルパス一覧
  /// @param positionMs 差し替える再生位置（ミリ秒）
  /// @return 更新後の [PlaybackSnapshot] インスタンス
  PlaybackSnapshot copyWith({
    String? trackFilePath,
    List<String>? queueFilePaths,
    int? positionMs,
  }) {
    return PlaybackSnapshot(
      trackFilePath: trackFilePath ?? this.trackFilePath,
      queueFilePaths: queueFilePaths ?? this.queueFilePaths,
      positionMs: positionMs ?? this.positionMs,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaybackSnapshot &&
        other.trackFilePath == trackFilePath &&
        listEquals(other.queueFilePaths, queueFilePaths) &&
        other.positionMs == positionMs;
  }

  @override
  int get hashCode => Object.hash(
        trackFilePath,
        Object.hashAll(queueFilePaths),
        positionMs,
      );

  @override
  String toString() =>
      'PlaybackSnapshot(trackFilePath: $trackFilePath, queueLength: ${queueFilePaths.length}, positionMs: $positionMs)';
}

/// DBと照合して復元された再生キュー・初期曲・初期位置を表すモデル。
///
/// オーディオエンジンへそのまま渡せる形式の [Track] リストと
/// 開始インデックス・再生位置を保持する。
@immutable
class RestoredPlaybackState {
  /// 復元された再生キュー
  final List<Track> queue;

  /// 初期選択するキュー内インデックス
  final int initialIndex;

  /// 復元された初期再生位置
  final Duration initialPosition;

  /// [RestoredPlaybackState] インスタンスを生成する。
  ///
  /// @param queue 復元された再生キュー
  /// @param initialIndex 初期選択するキュー内インデックス
  /// @param initialPosition 復元された初期再生位置
  const RestoredPlaybackState({
    required this.queue,
    required this.initialIndex,
    required this.initialPosition,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RestoredPlaybackState &&
        listEquals(other.queue, queue) &&
        other.initialIndex == initialIndex &&
        other.initialPosition == initialPosition;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(queue),
        initialIndex,
        initialPosition,
      );

  @override
  String toString() =>
      'RestoredPlaybackState(queueLength: ${queue.length}, initialIndex: $initialIndex, initialPosition: $initialPosition)';
}
