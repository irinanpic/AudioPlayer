import 'dart:async';
import 'dart:math';

import '../models/track.dart';
import 'audio_engine.dart';

/// テストおよびフォールバック用のメモリ内モック再生エンジン。
///
/// 音声デバイスやネイティブプラグインに依存せず、[AudioEngine] の契約
/// （キュー設定、再生/停止、シーク、前後スキップ、全 [PlayMode] 遷移）を忠実に再現する。
class MockAudioEngine implements AudioEngine {
  final StreamController<bool> _isPlayingController =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Track?> _currentTrackController =
      StreamController<Track?>.broadcast();
  final StreamController<PlayMode> _playModeController =
      StreamController<PlayMode>.broadcast();
  final StreamController<List<Track>> _queueController =
      StreamController<List<Track>>.broadcast();
  final StreamController<double> _volumeController =
      StreamController<double>.broadcast();

  /// 再生位置を進める内部タイマー間隔
  final Duration tickInterval;
  final Random _random;

  Timer? _positionTimer;
  List<Track> _queue = const [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  Duration _currentPosition = Duration.zero;
  PlayMode _playMode = PlayMode.normal;
  double _volume = 1.0;
  bool _disposed = false;

  /// [MockAudioEngine] を生成する。
  ///
  /// @param tickInterval 再生中に再生位置を進める内部タイマー間隔
  /// @param random シャッフル時の乱数生成器（テストでの再現性確保用）
  MockAudioEngine({
    this.tickInterval = const Duration(milliseconds: 200),
    Random? random,
  }) : _random = random ?? Random();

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
  Duration get currentPosition => _currentPosition;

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
    _stopTimer();
    _isPlaying = false;
    _queue = List<Track>.unmodifiable(tracks);
    if (_queue.isEmpty) {
      _currentIndex = -1;
      _currentPosition = Duration.zero;
    } else {
      _currentIndex = initialIndex.clamp(0, _queue.length - 1);
      _currentPosition = _clampPosition(initialPosition, _queue[_currentIndex]);
    }
    _emitAllState();
  }

  Duration _clampPosition(Duration position, Track? track) {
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
      _currentIndex = 0;
      _emitTrack();
    }
    if (_isPlaying) return;
    _isPlaying = true;
    _emitPlaying();
    _startTimer();
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _stopTimer();
    if (!_isPlaying) return;
    _isPlaying = false;
    _emitPlaying();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    final track = currentTrack;
    final maxDuration =
        track != null && track.durationMs > 0 ? track.duration : null;

    var clamped = position.isNegative ? Duration.zero : position;
    if (maxDuration != null && clamped > maxDuration) {
      clamped = maxDuration;
    }
    _currentPosition = clamped;
    _emitPosition();
  }

  @override
  Future<void> skipToNext() async {
    if (_disposed || _queue.isEmpty) return;
    await _advanceToNext(fromAutoComplete: false);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_disposed || _queue.isEmpty) return;

    if (_playMode == PlayMode.shuffle && _queue.length > 1) {
      _currentIndex = _pickRandomIndexExcluding(_currentIndex);
    } else if (_currentIndex > 0) {
      _currentIndex -= 1;
    } else if (_playMode == PlayMode.repeatAll) {
      _currentIndex = _queue.length - 1;
    }

    _currentPosition = Duration.zero;
    _emitTrack();
    _emitPosition();
  }

  @override
  Future<void> setPlayMode(PlayMode mode) async {
    if (_disposed) return;
    if (_playMode == mode) return;
    _playMode = mode;
    _playModeController.add(_playMode);
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if (_volume == clamped) return;
    _volume = clamped;
    if (!_volumeController.isClosed) {
      _volumeController.add(_volume);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopTimer();
    await Future.wait([
      _isPlayingController.close(),
      _positionController.close(),
      _currentTrackController.close(),
      _playModeController.close(),
      _queueController.close(),
      _volumeController.close(),
    ]);
  }

  /// テスト用ヘルパー: 現在の曲が末尾まで再生完了した状態をシミュレートする。
  ///
  /// @return 遷移完了Future
  Future<void> simulateTrackCompleted() async {
    if (_disposed || _queue.isEmpty) return;
    await _advanceToNext(fromAutoComplete: true);
  }

  Future<void> _advanceToNext({required bool fromAutoComplete}) async {
    if (_queue.isEmpty) return;

    if (fromAutoComplete && _playMode == PlayMode.repeatOne) {
      _currentPosition = Duration.zero;
      _emitPosition();
      return;
    }

    if (_playMode == PlayMode.shuffle) {
      _currentIndex = _queue.length > 1
          ? _pickRandomIndexExcluding(_currentIndex)
          : 0;
      _currentPosition = Duration.zero;
      _emitTrack();
      _emitPosition();
      return;
    }

    if (_currentIndex + 1 < _queue.length) {
      _currentIndex += 1;
      _currentPosition = Duration.zero;
      _emitTrack();
      _emitPosition();
      return;
    }

    if (_playMode == PlayMode.repeatAll) {
      _currentIndex = 0;
      _currentPosition = Duration.zero;
      _emitTrack();
      _emitPosition();
      return;
    }

    // normal モードで最終曲に到達した場合
    if (fromAutoComplete) {
      _stopTimer();
      _isPlaying = false;
      final track = currentTrack;
      _currentPosition =
          track != null && track.durationMs > 0 ? track.duration : Duration.zero;
      _emitPlaying();
      _emitPosition();
    } else {
      // 手動次へ押下時は先頭へ戻すか位置を0にする（キュー範囲内に維持）
      _currentPosition = Duration.zero;
      _emitPosition();
    }
  }

  int _pickRandomIndexExcluding(int excludedIndex) {
    if (_queue.length <= 1) return 0;
    var nextIndex = _random.nextInt(_queue.length);
    if (nextIndex == excludedIndex) {
      nextIndex = (nextIndex + 1 + _random.nextInt(_queue.length - 1)) %
          _queue.length;
    }
    return nextIndex;
  }

  void _startTimer() {
    _stopTimer();
    _positionTimer = Timer.periodic(tickInterval, (_) {
      if (_disposed || !_isPlaying) return;
      final track = currentTrack;
      if (track == null) return;

      final nextPos = _currentPosition + tickInterval;
      if (track.durationMs > 0 && nextPos >= track.duration) {
        unawaited(_advanceToNext(fromAutoComplete: true));
      } else {
        _currentPosition = nextPos;
        _emitPosition();
      }
    });
  }

  void _stopTimer() {
    _positionTimer?.cancel();
    _positionTimer = null;
  }

  void _emitAllState() {
    if (_disposed) return;
    _queueController.add(_queue);
    _emitTrack();
    _emitPosition();
    _emitPlaying();
  }

  void _emitPlaying() {
    if (!_disposed && !_isPlayingController.isClosed) {
      _isPlayingController.add(_isPlaying);
    }
  }

  void _emitPosition() {
    if (!_disposed && !_positionController.isClosed) {
      _positionController.add(_currentPosition);
    }
  }

  void _emitTrack() {
    if (!_disposed && !_currentTrackController.isClosed) {
      _currentTrackController.add(currentTrack);
    }
  }
}
