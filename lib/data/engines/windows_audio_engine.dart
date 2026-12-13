import 'dart:async';
import 'dart:math';

import 'package:media_kit/media_kit.dart' show Media, MediaKit, Player;
import 'package:smtc_windows/smtc_windows.dart';

import '../models/track.dart';
import 'audio_engine.dart';

/// Windows向け再生エンジン実装（`media_kit` + `smtc_windows`）。
///
/// `media_kit` による音声再生と、Windows標準メディアコントロール（SMTC）への
/// 楽曲メタデータ・再生状態・タイムライン同期およびメディアキー操作を提供する。
/// `smtc_windows` の初期化が失敗する環境でも再生自体は停止しないよう安全にガードする。
class WindowsAudioEngine implements AudioEngine {
  /// 前曲ボタン押下時に先頭戻しを行うしきい値（3秒超過なら曲頭へ戻す）
  static const Duration _previousTrackThreshold = Duration(seconds: 3);

  /// SMTC タイムライン同期の最小間隔（高頻度FFI呼び出しを抑制）
  static const Duration _smtcTimelineSyncInterval = Duration(seconds: 1);

  /// `SMTCWindows.initialize()` の二重呼び出し防止用Future
  static Future<bool>? _smtcInitFuture;

  final Player _player;
  final bool _ownsPlayer;

  /// Windows SMTC 連携を有効にするかどうか
  final bool enableSmtc;
  final Random _random;

  final StreamController<bool> _isPlayingController =
      StreamController<bool>.broadcast();
  final StreamController<Track?> _currentTrackController =
      StreamController<Track?>.broadcast();
  final StreamController<PlayMode> _playModeController =
      StreamController<PlayMode>.broadcast();
  final StreamController<List<Track>> _queueController =
      StreamController<List<Track>>.broadcast();
  final StreamController<double> _volumeController =
      StreamController<double>.broadcast();
  late final StreamController<Duration> _positionController;

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  StreamSubscription<Duration>? _positionSubscription;

  SMTCWindows? _smtc;
  bool _smtcInitializing = false;
  DateTime _lastSmtcTimelineSync = DateTime.fromMillisecondsSinceEpoch(0);

  List<Track> _queue = const [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  PlayMode _playMode = PlayMode.normal;
  double _volume = 1.0;
  bool _disposed = false;
  bool _isOpeningTrack = false;
  bool _handlingCompletion = false;
  int _openGeneration = 0;
  Duration? _pendingInitialPosition;
  int _pendingInitialPositionGeneration = -1;

  /// [WindowsAudioEngine] を生成する。
  ///
  /// 外部からテスト用 [Player] を注入可能。未指定時は内部で [MediaKit.ensureInitialized] を実行する。
  ///
  /// @param player 任意の `media_kit` プレイヤーインスタンス
  /// @param enableSmtc Windows SMTC 連携を有効にするか（既定値: true）
  /// @param random シャッフル時の乱数生成器
  WindowsAudioEngine({
    Player? player,
    this.enableSmtc = true,
    Random? random,
  })  : _player = _createOrUsePlayer(player),
        _ownsPlayer = player == null,
        _random = random ?? Random() {
    // 省電力および不要なUI負荷回避のため、購読者がいる間だけ位置ストリームを転送する
    _positionController = StreamController<Duration>.broadcast(
      onListen: _attachPositionStream,
      onCancel: _detachPositionStream,
    );
    _bindPlayerStreams();
    if (enableSmtc) {
      unawaited(_initSmtcSafely());
    }
  }

  static Player _createOrUsePlayer(Player? player) {
    if (player != null) {
      return player;
    }
    MediaKit.ensureInitialized();
    return Player();
  }

  /// Windows向けの `MediaKit` を事前初期化する。
  ///
  /// `main.dart` から事前呼び出しする場合に利用する（冪等）。
  static void ensureMediaKitInitialized() {
    MediaKit.ensureInitialized();
  }

  Future<void> _initSmtcSafely() async {
    if (_disposed || _smtc != null || _smtcInitializing || !enableSmtc) {
      return;
    }
    _smtcInitializing = true;
    try {
      final initialized = await (_smtcInitFuture ??= _initializeSmtcLib());
      if (!initialized || _disposed) {
        return;
      }

      final smtc = SMTCWindows(
        config: const SMTCConfig(
          playEnabled: true,
          pauseEnabled: true,
          nextEnabled: true,
          prevEnabled: true,
          stopEnabled: true,
          fastForwardEnabled: false,
          rewindEnabled: false,
        ),
        enabled: true,
      );
      if (_disposed) {
        try {
          await smtc.dispose();
          _smtcInitFuture = null;
        } catch (_) {}
        return;
      }
      _smtc = smtc;

      _subscriptions.add(
        smtc.buttonPressStream.listen(
          (button) => unawaited(_handleSmtcButton(button)),
          onError: (_) {},
        ),
      );
      _subscriptions.add(
        smtc.shuffleChangeStream.listen(
          (enabled) {
            unawaited(
              setPlayMode(enabled ? PlayMode.shuffle : PlayMode.normal),
            );
          },
          onError: (_) {},
        ),
      );
      _subscriptions.add(
        smtc.repeatModeChangeStream.listen(
          (repeatMode) {
            final mode = switch (repeatMode) {
              RepeatMode.none => PlayMode.normal,
              RepeatMode.track => PlayMode.repeatOne,
              RepeatMode.list => PlayMode.repeatAll,
            };
            unawaited(setPlayMode(mode));
          },
          onError: (_) {},
        ),
      );

      _syncSmtcAll();
    } catch (_) {
      // SMTC非対応環境や権限・WinRT不備時は例外を握り潰し、再生機能のみ継続する
      _smtc = null;
    } finally {
      _smtcInitializing = false;
    }
  }

  static Future<bool> _initializeSmtcLib() async {
    try {
      await SMTCWindows.initialize();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleSmtcButton(PressedButton button) async {
    if (_disposed) return;
    switch (button) {
      case PressedButton.play:
        await play();
        break;
      case PressedButton.pause:
        await pause();
        break;
      case PressedButton.stop:
        await pause();
        await seek(Duration.zero);
        break;
      case PressedButton.next:
        await skipToNext();
        break;
      case PressedButton.previous:
        await skipToPrevious();
        break;
      case PressedButton.fastForward:
        await seek(currentPosition + const Duration(seconds: 10));
        break;
      case PressedButton.rewind:
        await seek(currentPosition - const Duration(seconds: 10));
        break;
      case PressedButton.record:
      case PressedButton.channelUp:
      case PressedButton.channelDown:
        break;
    }
  }

  void _bindPlayerStreams() {
    _subscriptions.add(
      _player.stream.playing.listen((playing) {
        if (_disposed) return;
        if (_isPlaying != playing) {
          _isPlaying = playing;
          _emitPlaying();
        }
        _syncSmtcPlaybackStatus();
      }),
    );

    _subscriptions.add(
      _player.stream.duration.listen((duration) {
        if (_disposed) return;
        if (duration > Duration.zero) {
          final pendingPos = _pendingInitialPosition;
          if (pendingPos != null &&
              _pendingInitialPositionGeneration == _openGeneration) {
            _pendingInitialPosition = null;
            final target = pendingPos > duration ? duration : pendingPos;
            // media_kit がヘッダ解析完了時に位置を 0 へ戻すケースに備え、最初の有効 duration 確定時に 1 回だけ補正する
            if (target > Duration.zero &&
                (_player.state.position - target).abs() >
                    const Duration(milliseconds: 500)) {
              unawaited(_seekPendingInitialPosition(target, _openGeneration));
            }
          }
          _syncSmtcTimeline(force: true);
        }
      }),
    );

    _subscriptions.add(
      _player.stream.completed.listen((completed) {
        if (_disposed || !completed || _isOpeningTrack) return;
        unawaited(_handleTrackCompleted());
      }),
    );
  }

  void _attachPositionStream() {
    if (_disposed || _positionSubscription != null) return;
    _positionSubscription = _player.stream.position.listen(
      (position) {
        if (_disposed || _positionController.isClosed) return;
        if (_pendingInitialPosition != null &&
            _pendingInitialPositionGeneration == _openGeneration &&
            position == Duration.zero) {
          // 初期位置シーク完了前に 0ms が一時通知されてUIがちらつくのを防ぐ
          return;
        }
        _positionController.add(position);
        _syncSmtcTimeline(positionOverride: position);
      },
      onError: (_) {},
    );
  }

  void _detachPositionStream() {
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
  }

  Future<void> _handleTrackCompleted() async {
    if (_disposed || _handlingCompletion || _queue.isEmpty) return;
    _handlingCompletion = true;
    try {
      if (_playMode == PlayMode.repeatOne) {
        await _player.seek(Duration.zero);
        await _player.play();
        _emitPosition(Duration.zero);
        _syncSmtcTimeline(positionOverride: Duration.zero, force: true);
        return;
      }

      if (_playMode == PlayMode.shuffle) {
        final nextIdx = _queue.length > 1
            ? _pickRandomIndexExcluding(_currentIndex)
            : 0;
        await _openTrackAt(nextIdx, autoPlay: true);
        return;
      }

      if (_currentIndex + 1 < _queue.length) {
        await _openTrackAt(_currentIndex + 1, autoPlay: true);
        return;
      }

      if (_playMode == PlayMode.repeatAll) {
        await _openTrackAt(0, autoPlay: true);
        return;
      }

      // normalモードで最終曲が終わった場合は停止状態にする
      await _player.pause();
      _isPlaying = false;
      _emitPlaying();
      _syncSmtcPlaybackStatus();
    } finally {
      _handlingCompletion = false;
    }
  }

  @override
  Stream<bool> get isPlayingStream => _isPlayingController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Track?> get currentTrackStream => _currentTrackController.stream;

  @override
  Stream<PlayMode> get playModeStream => _playModeController.stream;

  @override
  Stream<List<Track>> get queueStream => _queueController.stream;

  @override
  Stream<double> get volumeStream => _volumeController.stream;

  @override
  bool get isPlaying => _isPlaying;

  @override
  Duration get currentPosition => _player.state.position;

  @override
  Track? get currentTrack =>
      (_currentIndex >= 0 && _currentIndex < _queue.length)
          ? _queue[_currentIndex]
          : null;

  @override
  PlayMode get currentPlayMode => _playMode;

  @override
  List<Track> get queue => _queue;

  @override
  int get currentIndex => _currentIndex;

  @override
  double get currentVolume => _volume;

  @override
  Future<void> setQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
  }) async {
    if (_disposed) return;

    _queue = List<Track>.unmodifiable(tracks);
    _emitQueue();

    if (_queue.isEmpty) {
      _openGeneration++;
      _pendingInitialPosition = null;
      _pendingInitialPositionGeneration = -1;
      _currentIndex = -1;
      _isPlaying = false;
      try {
        await _player.stop();
      } catch (_) {}
      _emitTrack();
      _emitPlaying();
      _emitPosition(Duration.zero);
      _syncSmtcAll();
      return;
    }

    final clampedIndex = initialIndex.clamp(0, _queue.length - 1);
    await _openTrackAt(
      clampedIndex,
      autoPlay: false,
      initialPosition: initialPosition,
    );
  }

  Future<void> _openTrackAt(
    int index, {
    required bool autoPlay,
    Duration initialPosition = Duration.zero,
  }) async {
    if (_disposed || _queue.isEmpty) return;
    final clamped = index.clamp(0, _queue.length - 1);
    final generation = ++_openGeneration;
    final track = _queue[clamped];
    final clampedPos = _clampPositionForTrack(initialPosition, track);

    if (clampedPos > Duration.zero) {
      _pendingInitialPosition = clampedPos;
      _pendingInitialPositionGeneration = generation;
    } else {
      _pendingInitialPosition = null;
      _pendingInitialPositionGeneration = -1;
    }

    _isOpeningTrack = true;
    _currentIndex = clamped;
    _emitTrack();
    _emitPosition(clampedPos);
    _syncSmtcMetadata();
    _syncSmtcTimeline(positionOverride: clampedPos, force: true);

    try {
      await _player.open(Media(track.filePath), play: autoPlay);
      if (_disposed || generation != _openGeneration) return;
      if (clampedPos > Duration.zero) {
        final playerDuration = _player.state.duration;
        var seekTarget = clampedPos;
        if (playerDuration > Duration.zero && seekTarget > playerDuration) {
          seekTarget = playerDuration;
        }
        try {
          await _player.seek(seekTarget);
        } catch (_) {}
        if (_disposed || generation != _openGeneration) return;
        if (playerDuration > Duration.zero &&
            _pendingInitialPositionGeneration == generation) {
          _pendingInitialPosition = null;
        }
        _emitPosition(seekTarget);
        _syncSmtcTimeline(positionOverride: seekTarget, force: true);
      }
      _isPlaying = autoPlay;
      _emitPlaying();
      _syncSmtcPlaybackStatus();
    } catch (_) {
      if (_disposed || generation != _openGeneration) return;
      _isPlaying = false;
      _emitPlaying();
      _syncSmtcPlaybackStatus();
    } finally {
      if (generation == _openGeneration) {
        _isOpeningTrack = false;
      }
    }
  }

  Future<void> _seekPendingInitialPosition(
    Duration target,
    int generation,
  ) async {
    if (_disposed || generation != _openGeneration) return;
    try {
      await _player.seek(target);
    } catch (_) {}
    if (_disposed || generation != _openGeneration) return;
    _emitPosition(target);
    _syncSmtcTimeline(positionOverride: target, force: true);
  }

  Duration _clampPositionForTrack(Duration position, Track? track) {
    final maxDuration =
        track != null && track.durationMs > 0 ? track.duration : null;
    var clamped = position.isNegative ? Duration.zero : position;
    if (maxDuration != null && clamped > maxDuration) {
      clamped = maxDuration;
    }
    return clamped;
  }

  @override
  Future<void> play() async {
    if (_disposed || _queue.isEmpty) return;
    if (_currentIndex < 0) {
      await _openTrackAt(0, autoPlay: true);
      return;
    }
    try {
      if (_player.state.completed) {
        await _player.seek(Duration.zero);
      }
      await _player.play();
      _isPlaying = true;
      _emitPlaying();
      _syncSmtcPlaybackStatus();
    } catch (_) {
      _isPlaying = false;
      _emitPlaying();
      _syncSmtcPlaybackStatus();
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    try {
      await _player.pause();
    } catch (_) {}
    if (_isPlaying) {
      _isPlaying = false;
      _emitPlaying();
    }
    _syncSmtcPlaybackStatus();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || _queue.isEmpty) return;
    _pendingInitialPosition = null;
    _pendingInitialPositionGeneration = -1;
    final track = currentTrack;
    final playerDuration = _player.state.duration;
    final maxDuration = playerDuration > Duration.zero
        ? playerDuration
        : (track != null && track.durationMs > 0 ? track.duration : null);

    var clamped = position.isNegative ? Duration.zero : position;
    if (maxDuration != null && clamped > maxDuration) {
      clamped = maxDuration;
    }

    try {
      await _player.seek(clamped);
    } catch (_) {}
    _emitPosition(clamped);
    _syncSmtcTimeline(positionOverride: clamped, force: true);
  }

  @override
  Future<void> skipToNext() async {
    if (_disposed || _queue.isEmpty) return;
    final shouldPlay = _isPlaying;

    if (_playMode == PlayMode.shuffle && _queue.length > 1) {
      final nextIdx = _pickRandomIndexExcluding(_currentIndex);
      await _openTrackAt(nextIdx, autoPlay: shouldPlay);
      return;
    }

    if (_currentIndex + 1 < _queue.length) {
      await _openTrackAt(_currentIndex + 1, autoPlay: shouldPlay);
      return;
    }

    if (_playMode == PlayMode.repeatAll) {
      await _openTrackAt(0, autoPlay: shouldPlay);
      return;
    }

    await seek(Duration.zero);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_disposed || _queue.isEmpty) return;

    if (currentPosition > _previousTrackThreshold) {
      await seek(Duration.zero);
      return;
    }

    final shouldPlay = _isPlaying;

    if (_playMode == PlayMode.shuffle && _queue.length > 1) {
      final prevIdx = _pickRandomIndexExcluding(_currentIndex);
      await _openTrackAt(prevIdx, autoPlay: shouldPlay);
      return;
    }

    if (_currentIndex > 0) {
      await _openTrackAt(_currentIndex - 1, autoPlay: shouldPlay);
      return;
    }

    if (_playMode == PlayMode.repeatAll) {
      await _openTrackAt(_queue.length - 1, autoPlay: shouldPlay);
      return;
    }

    await seek(Duration.zero);
  }

  @override
  Future<void> setPlayMode(PlayMode mode) async {
    if (_disposed) return;
    if (_playMode != mode) {
      _playMode = mode;
      _emitPlayMode();
    }
    _syncSmtcPlayMode();
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if (_volume != clamped) {
      _volume = clamped;
      _emitVolume();
    }
    try {
      // media_kit は 0.0〜100.0 スケールの音量を要求するため変換して適用する
      await _player.setVolume(clamped * 100.0);
    } catch (_) {
      // 再生デバイス未準備等でもアプリ全体が落ちないよう安全に無視する
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _detachPositionStream();

    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();

    final smtc = _smtc;
    _smtc = null;
    if (smtc != null) {
      try {
        await smtc.dispose();
        _smtcInitFuture = null;
      } catch (_) {}
    }

    if (_ownsPlayer) {
      await _player.dispose();
    }

    await Future.wait([
      _isPlayingController.close(),
      _positionController.close(),
      _currentTrackController.close(),
      _playModeController.close(),
      _queueController.close(),
      _volumeController.close(),
    ]);
  }

  int _pickRandomIndexExcluding(int excludedIndex) {
    if (_queue.length <= 1) return 0;
    var nextIndex = _random.nextInt(_queue.length);
    if (nextIndex == excludedIndex) {
      nextIndex =
          (nextIndex + 1 + _random.nextInt(_queue.length - 1)) % _queue.length;
    }
    return nextIndex;
  }

  void _syncSmtcAll() {
    _syncSmtcMetadata();
    _syncSmtcPlaybackStatus();
    _syncSmtcPlayMode();
    _syncSmtcTimeline(force: true);
  }

  void _syncSmtcMetadata() {
    final smtc = _smtc;
    if (smtc == null || _disposed) return;
    final track = currentTrack;
    if (track == null) {
      _runSmtcSafely(() => smtc.clearMetadata());
      return;
    }
    _runSmtcSafely(
      () => smtc.updateMetadata(
        MusicMetadata(
          title: track.title,
          artist: track.displayArtist,
          album: track.displayAlbum,
        ),
      ),
    );
  }

  void _syncSmtcPlaybackStatus() {
    final smtc = _smtc;
    if (smtc == null || _disposed) return;
    final status = _queue.isEmpty
        ? PlaybackStatus.stopped
        : (_isPlaying ? PlaybackStatus.playing : PlaybackStatus.paused);
    _runSmtcSafely(() => smtc.setPlaybackStatus(status));
  }

  void _syncSmtcPlayMode() {
    final smtc = _smtc;
    if (smtc == null || _disposed) return;
    _runSmtcSafely(
      () => smtc.setShuffleEnabled(_playMode == PlayMode.shuffle),
    );
    final repeatMode = switch (_playMode) {
      PlayMode.normal => RepeatMode.none,
      PlayMode.repeatOne => RepeatMode.track,
      PlayMode.repeatAll => RepeatMode.list,
      PlayMode.shuffle => RepeatMode.list,
    };
    _runSmtcSafely(() => smtc.setRepeatMode(repeatMode));
  }

  void _syncSmtcTimeline({
    Duration? positionOverride,
    bool force = false,
  }) {
    final smtc = _smtc;
    if (smtc == null || _disposed) return;

    final now = DateTime.now();
    if (!force &&
        now.difference(_lastSmtcTimelineSync) < _smtcTimelineSyncInterval) {
      return;
    }
    _lastSmtcTimelineSync = now;

    final track = currentTrack;
    final playerDuration = _player.state.duration;
    final endMs = playerDuration > Duration.zero
        ? playerDuration.inMilliseconds
        : (track?.durationMs ?? 0);
    final rawPosMs = (positionOverride ?? currentPosition).inMilliseconds;
    final clampedPosMs =
        endMs > 0 ? rawPosMs.clamp(0, endMs) : (rawPosMs < 0 ? 0 : rawPosMs);

    _runSmtcSafely(
      () => smtc.updateTimeline(
        PlaybackTimeline(
          startTimeMs: 0,
          endTimeMs: endMs,
          positionMs: clampedPosMs,
        ),
      ),
    );
  }

  void _runSmtcSafely(Future<void> Function() action) {
    unawaited(
      Future<void>.sync(action).catchError((_) {}),
    );
  }

  void _emitPlaying() {
    if (!_disposed && !_isPlayingController.isClosed) {
      _isPlayingController.add(_isPlaying);
    }
  }

  void _emitPosition(Duration position) {
    if (!_disposed && !_positionController.isClosed) {
      _positionController.add(position);
    }
  }

  void _emitTrack() {
    if (!_disposed && !_currentTrackController.isClosed) {
      _currentTrackController.add(currentTrack);
    }
  }

  void _emitPlayMode() {
    if (!_disposed && !_playModeController.isClosed) {
      _playModeController.add(_playMode);
    }
  }

  void _emitQueue() {
    if (!_disposed && !_queueController.isClosed) {
      _queueController.add(_queue);
    }
  }

  void _emitVolume() {
    if (!_disposed && !_volumeController.isClosed) {
      _volumeController.add(_volume);
    }
  }
}
