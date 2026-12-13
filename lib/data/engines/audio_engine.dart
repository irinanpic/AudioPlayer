import '../models/track.dart';

/// 音楽再生時のリピート・シャッフル動作モード。
enum PlayMode {
  /// 通常再生（キュー末尾で停止）
  normal,

  /// 全曲リピート
  repeatAll,

  /// 1曲リピート
  repeatOne,

  /// シャッフル再生
  shuffle,
}

/// UI層とOS固有の再生実装（Android / Windows）を分離する抽象インターフェース。
///
/// UI層および状態管理層はこのインターフェースのみに依存し、
/// `just_audio` / `audio_service` / `media_kit` / `smtc_windows` 等の
/// プラットフォーム固有詳細を意識しない構造を実現する。
abstract class AudioEngine {
  /// 現在の再生状態ストリーム（再生中: true / 停止・一時停止: false）
  Stream<bool> get isPlayingStream;

  /// 現在の再生位置ストリーム（省電力のためUI表示中のみ購読を推奨）
  Stream<Duration> get positionStream;

  /// 現在再生中のトラック情報ストリーム
  Stream<Track?> get currentTrackStream;

  /// 現在の再生モードストリーム
  Stream<PlayMode> get playModeStream;

  /// 現在の再生キューストリーム
  Stream<List<Track>> get queueStream;

  /// 現在の音量ストリーム（0.0〜1.0）
  Stream<double> get volumeStream;

  /// 現在の再生状態（同期参照用）
  bool get isPlaying;

  /// 現在の再生位置（バックグラウンド復帰時の1回同期用）
  Duration get currentPosition;

  /// 現在選択中のトラック（同期参照用）
  Track? get currentTrack;

  /// 現在の再生モード（同期参照用）
  PlayMode get currentPlayMode;

  /// 現在の再生キュー（同期参照用）
  List<Track> get queue;

  /// 現在の再生キュー内インデックス（未選択時は -1）
  int get currentIndex;

  /// 現在の音量（0.0〜1.0、同期参照用）
  double get currentVolume;

  /// 再生キューを設定し、指定インデックスの曲を選択状態にする。
  ///
  /// @param tracks 再生対象のトラック一覧
  /// @param initialIndex 最初に再生対象とするインデックス（既定値: 0）
  /// @param initialPosition 初期再生位置（既定値: [Duration.zero]）
  /// @return 処理完了Future
  Future<void> setQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
  });

  /// 再生を開始または再開する。
  ///
  /// @return 処理完了Future
  Future<void> play();

  /// 再生を一時停止する。
  ///
  /// @return 処理完了Future
  Future<void> pause();

  /// 指定された再生位置へシークする。
  ///
  /// @param position 移動先の再生位置
  /// @return 処理完了Future
  Future<void> seek(Duration position);

  /// 次の曲へスキップする。
  ///
  /// @return 処理完了Future
  Future<void> skipToNext();

  /// 前の曲へスキップする（先頭付近でない場合は曲頭戻し等、実装方針に従う）。
  ///
  /// @return 処理完了Future
  Future<void> skipToPrevious();

  /// 再生モードを変更する。
  ///
  /// @param mode 新しい [PlayMode]
  /// @return 処理完了Future
  Future<void> setPlayMode(PlayMode mode);

  /// 音量を変更する（0.0〜1.0にクランプして適用）。
  ///
  /// @param volume 設定する音量値（0.0: 無音 〜 1.0: 最大）
  /// @return 処理完了Future
  Future<void> setVolume(double volume);

  /// 使用中のプレイヤー・ストリーム等のリソースをすべて解放する。
  ///
  /// @return 処理完了Future
  Future<void> dispose();
}
