import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/engines/audio_engine.dart';
import '../data/engines/audio_engine_factory.dart';
import '../data/models/track.dart';
import '../data/services/playback_persistence_service.dart';
import 'library_providers.dart';
import 'settings_providers.dart';

/// テストやデバッグ時にモック再生エンジンを強制使用するかどうかのフラグプロバイダー。
///
/// テスト時は `ProviderScope(overrides: [useMockAudioEngineProvider.overrideWithValue(true)])`
/// のように上書きして使用する。
final useMockAudioEngineProvider = Provider<bool>((ref) => false);

/// アプリが現在フォアグラウンド（画面表示中）かどうかを管理するNotifier。
///
/// 省電力要件に基づき、`paused` / `inactive` / `hidden` 時に false へ更新することで
/// [positionProvider] の高頻度ストリーム購読を自動停止する。
class AppForegroundNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  /// アプリのフォアグラウンド状態を更新する。
  ///
  /// @param isForeground フォアグラウンド表示中の場合 true
  void setForeground(bool isForeground) {
    if (state != isForeground) {
      state = isForeground;
    }
  }
}

/// アプリのフォアグラウンド状態プロバイダー。
final isAppForegroundProvider =
    NotifierProvider<AppForegroundNotifier, bool>(AppForegroundNotifier.new);

/// プラットフォームに応じた [AudioEngine] 実装を提供するプロバイダー。
///
/// UI層はこのプロバイダー経由で抽象インターフェース [AudioEngine] のみを参照する。
final audioEngineProvider = Provider<AudioEngine>((ref) {
  final useMock = ref.watch(useMockAudioEngineProvider);
  final engine = AudioEngineFactory.create(useMock: useMock);
  ref.onDispose(() {
    unawaited(engine.dispose());
  });
  return engine;
});

/// 現在の再生状態（再生中: true / 停止・一時停止: false）を提供するストリームプロバイダー。
final isPlayingProvider = StreamProvider<bool>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.isPlaying;
  yield* engine.isPlayingStream;
});

/// 現在の再生位置を提供する自動破棄付きストリームプロバイダー。
///
/// 省電力のため、購読者が存在し、かつ [isAppForegroundProvider] が true の間のみ
/// エンジンの `positionStream` を購読する。
final positionProvider = StreamProvider.autoDispose<Duration>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  final isForeground = ref.watch(isAppForegroundProvider);
  yield engine.currentPosition;
  if (!isForeground) {
    return;
  }
  yield* engine.positionStream;
});

/// 現在選択・再生中のトラックを提供するストリームプロバイダー。
final currentTrackProvider = StreamProvider<Track?>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.currentTrack;
  yield* engine.currentTrackStream;
});

/// 現在の再生キュー一覧を提供するストリームプロバイダー。
final queueProvider = StreamProvider<List<Track>>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.queue;
  yield* engine.queueStream;
});

/// 現在の再生モード（[PlayMode]）を提供するストリームプロバイダー。
final playModeProvider = StreamProvider<PlayMode>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.currentPlayMode;
  yield* engine.playModeStream;
});

/// 現在の音量（0.0〜1.0）を提供するストリームプロバイダー。
final volumeProvider = StreamProvider<double>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.currentVolume;
  yield* engine.volumeStream;
});

/// UI層から再生操作を行うためのコントローラークラス。
///
/// 内部では [AudioEngine] 抽象インターフェースのみに依存し、
/// OS固有の実装詳細を隠蔽した統一操作を提供する。
class PlaybackController {
  final AudioEngine _engine;
  final void Function(Duration position)? onPositionCommitted;
  final Set<void Function(Duration position)> _positionCommittedListeners = {};
  double _lastNonZeroVolume = 1.0;

  /// [PlaybackController] を生成する。
  ///
  /// @param engine 操作対象の再生エンジン
  /// @param onPositionCommitted シーク等により再生位置が確定した際の任意コールバック
  PlaybackController(
    this._engine, {
    this.onPositionCommitted,
  }) {
    if (_engine.currentVolume > 0.0) {
      _lastNonZeroVolume = _engine.currentVolume;
    }
  }

  /// シーク等による再生位置確定通知リスナーを登録する。
  ///
  /// @param listener 確定位置を受け取るコールバック
  void addPositionCommittedListener(
    void Function(Duration position) listener,
  ) {
    _positionCommittedListeners.add(listener);
  }

  /// 登録済みの再生位置確定通知リスナーを解除する。
  ///
  /// @param listener 解除するコールバック
  void removePositionCommittedListener(
    void Function(Duration position) listener,
  ) {
    _positionCommittedListeners.remove(listener);
  }

  /// 現在の再生状態を同期取得する。
  ///
  /// @return 再生中の場合 true
  bool get isPlaying => _engine.isPlaying;

  /// 現在の再生位置を同期取得する（バックグラウンド復帰時の1回同期用）。
  ///
  /// @return 現在の再生位置
  Duration get currentPosition => _engine.currentPosition;

  /// 現在選択中のトラックを同期取得する。
  ///
  /// @return 現在のトラック（未選択時は null）
  Track? get currentTrack => _engine.currentTrack;

  /// 現在の再生モードを同期取得する。
  ///
  /// @return 現在の [PlayMode]
  PlayMode get currentPlayMode => _engine.currentPlayMode;

  /// 現在の再生キューを同期取得する。
  ///
  /// @return トラック一覧
  List<Track> get queue => _engine.queue;

  /// 現在のキュー内インデックスを同期取得する。
  ///
  /// @return インデックス（未選択時は -1）
  int get currentIndex => _engine.currentIndex;

  /// 現在の音量（0.0〜1.0）を同期取得する。
  ///
  /// @return 現在の音量
  double get currentVolume => _engine.currentVolume;

  /// 再生キューを設定する。
  ///
  /// @param tracks 再生対象のトラック一覧
  /// @param initialIndex 初期選択インデックス（既定値: 0）
  /// @param initialPosition 初期再生位置（既定値: [Duration.zero]）
  /// @return 処理完了Future
  Future<void> setQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
  }) {
    return _engine.setQueue(
      tracks,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
  }

  /// 保存済みキューと再生位置を指定して再生キューを復元する。
  ///
  /// 再生は自動開始せず、一時停止状態のまま指定トラック・位置を読み込む。
  ///
  /// @param tracks 復元対象のトラック一覧
  /// @param initialIndex 初期選択インデックス（既定値: 0）
  /// @param initialPosition 復元する初期再生位置（既定値: [Duration.zero]）
  /// @return 処理完了Future
  Future<void> restoreQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
  }) {
    return _engine.setQueue(
      tracks,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
  }

  /// 再生キューを設定し、必要に応じて即座に再生を開始する。
  ///
  /// @param tracks 再生対象のトラック一覧
  /// @param initialIndex 最初に再生するインデックス（既定値: 0）
  /// @param autoPlay true の場合、キュー設定後に再生を開始する
  /// @return 処理完了Future
  Future<void> playTracks(
    List<Track> tracks, {
    int initialIndex = 0,
    bool autoPlay = true,
  }) async {
    await _engine.setQueue(tracks, initialIndex: initialIndex);
    if (autoPlay && tracks.isNotEmpty) {
      await _engine.play();
    }
  }

  /// 再生を開始または再開する。
  ///
  /// @return 処理完了Future
  Future<void> play() => _engine.play();

  /// 再生を一時停止する。
  ///
  /// @return 処理完了Future
  Future<void> pause() => _engine.pause();

  /// 再生と一時停止を切り替える。
  ///
  /// @return 処理完了Future
  Future<void> togglePlayPause() {
    if (_engine.isPlaying) {
      return _engine.pause();
    }
    return _engine.play();
  }

  /// 指定位置へシークし、確定した再生位置を通知する。
  ///
  /// @param position 移動先の再生位置
  /// @return 処理完了Future
  Future<void> seek(Duration position) async {
    await _engine.seek(position);
    final committed = _clampPositionForCurrentTrack(position);
    onPositionCommitted?.call(committed);
    for (final listener in List.of(_positionCommittedListeners)) {
      listener(committed);
    }
  }

  Duration _clampPositionForCurrentTrack(Duration position) {
    final track = _engine.currentTrack;
    final maxDuration =
        track != null && track.durationMs > 0 ? track.duration : null;
    var clamped = position.isNegative ? Duration.zero : position;
    if (maxDuration != null && clamped > maxDuration) {
      clamped = maxDuration;
    }
    return clamped;
  }

  /// 次の曲へスキップする。
  ///
  /// @return 処理完了Future
  Future<void> skipToNext() => _engine.skipToNext();

  /// 前の曲へスキップする。
  ///
  /// @return 処理完了Future
  Future<void> skipToPrevious() => _engine.skipToPrevious();

  /// 再生モードを変更する。
  ///
  /// @param mode 設定する [PlayMode]
  /// @return 処理完了Future
  Future<void> setPlayMode(PlayMode mode) => _engine.setPlayMode(mode);

  /// 音量を変更する（0.0〜1.0）。
  ///
  /// 0.0より大きい値が指定された場合は、ミュート解除時の復帰音量として記憶する。
  ///
  /// @param volume 設定する音量値
  /// @return 処理完了Future
  Future<void> setVolume(double volume) {
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if (clamped > 0.0) {
      _lastNonZeroVolume = clamped;
    }
    return _engine.setVolume(clamped);
  }

  /// ミュート状態を切り替える。
  ///
  /// 現在の音量が 0.0 より大きければ直前音量を記憶して 0.0 にし、
  /// 0.0 の場合は記憶していた音量（未記憶時は 1.0）へ復帰する。
  ///
  /// @return 処理完了Future
  Future<void> toggleMute() {
    if (_engine.currentVolume > 0.0) {
      _lastNonZeroVolume = _engine.currentVolume;
      return _engine.setVolume(0.0);
    }
    final restore = _lastNonZeroVolume > 0.0 ? _lastNonZeroVolume : 1.0;
    return _engine.setVolume(restore);
  }

  /// 再生モードを順番に切り替える（normal -> repeatAll -> repeatOne -> shuffle）。
  ///
  /// @return 処理完了Future
  Future<void> cyclePlayMode() {
    final nextMode = switch (_engine.currentPlayMode) {
      PlayMode.normal => PlayMode.repeatAll,
      PlayMode.repeatAll => PlayMode.repeatOne,
      PlayMode.repeatOne => PlayMode.shuffle,
      PlayMode.shuffle => PlayMode.normal,
    };
    return _engine.setPlayMode(nextMode);
  }

  /// リピートモードのみを循環切替する（normal -> repeatAll -> repeatOne -> normal）。
  ///
  /// @return 処理完了Future
  Future<void> cycleRepeatMode() {
    final nextMode = switch (_engine.currentPlayMode) {
      PlayMode.normal => PlayMode.repeatAll,
      PlayMode.repeatAll => PlayMode.repeatOne,
      PlayMode.repeatOne => PlayMode.normal,
      PlayMode.shuffle => PlayMode.repeatAll,
    };
    return _engine.setPlayMode(nextMode);
  }

  /// シャッフル再生のON/OFFを切り替える。
  ///
  /// @return 処理完了Future
  Future<void> toggleShuffle() {
    final nextMode = _engine.currentPlayMode == PlayMode.shuffle
        ? PlayMode.normal
        : PlayMode.shuffle;
    return _engine.setPlayMode(nextMode);
  }
}

/// 再生操作コントローラーを提供するプロバイダー。
final playbackControllerProvider = Provider<PlaybackController>((ref) {
  final engine = ref.watch(audioEngineProvider);
  return PlaybackController(engine);
});

/// 前回再生状態の保存・復元サービスを提供するプロバイダー。
final playbackPersistenceServiceProvider =
    Provider<PlaybackPersistenceService>((ref) {
  final settingsRepo = ref.watch(settingsRepositoryProvider);
  final trackRepo = ref.watch(trackRepositoryProvider);
  return PlaybackPersistenceService(settingsRepo, trackRepo);
});
