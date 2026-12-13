import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import '../models/track.dart';
import 'audio_engine.dart';

/// Android向け再生エンジン実装（`audio_service` + `just_audio` + `audio_session`）。
///
/// 画面オフやバックグラウンド遷移時はネイティブの `MediaSessionService`
/// （Foreground Service）へ再生と通知・ロック画面・Bluetoothイヤホン操作を委譲し、
/// 省電力性とバックグラウンド安定性を確保する。
class AndroidAudioEngine implements AudioEngine {
  /// 前曲ボタン押下時に先頭戻しを行うしきい値（3秒超過なら曲頭へ戻す）
  static const Duration _previousTrackThreshold = Duration(seconds: 3);

  /// 通知チャンネルID（Android 8.0以降必須）
  static const String _notificationChannelId =
      'com.simpleaudio.simple_audio_player.channel.audio';

  /// シングルトン管理用の `AudioService` 初期化Future（二重初期化防止のため保持）
  static Future<_AndroidAudioHandler>? _handlerInitFuture;

  /// 初期化済みの共有 `AudioHandler` インスタンス
  static _AndroidAudioHandler? _sharedHandler;

  final AudioPlayer _player;
  final Random _random;
  final bool _ownsPlayer;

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

  List<Track> _queue = const [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  PlayMode _playMode = PlayMode.normal;
  double _volume = 1.0;
  bool _disposed = false;
  bool _handlingCompletion = false;
  bool _playInterrupted = false;
  double? _preDuckVolume;

  /// [AndroidAudioEngine] を生成する。
  ///
  /// 外部からテスト用 [AudioPlayer] を注入することも可能。
  /// `AudioService` が未初期化の場合は最初の非同期操作時に遅延初期化する。
  ///
  /// @param player 任意の `just_audio` プレイヤーインスタンス
  /// @param random シャッフル時の乱数生成器
  AndroidAudioEngine({
    AudioPlayer? player,
    Random? random,
  })  : _player = player ??
            AudioPlayer(
              handleInterruptions: true,
              androidApplyAudioAttributes: true,
              handleAudioSessionActivation: true,
            ),
        _ownsPlayer = player == null,
        _random = random ?? Random() {
    // 省電力のため、UI側が positionStream を購読している間だけ内部位置ストリームを購読する
    _positionController = StreamController<Duration>.broadcast(
      onListen: _attachPositionStream,
      onCancel: _detachPositionStream,
    );
    _bindPlayerStreams();
    unawaited(_bindAudioSessionEvents());
    _sharedHandler?.attachEngine(this);
  }

  /// Android向けの `AudioService` と `AudioSession` を初期化する。
  ///
  /// `main.dart` のアプリ起動時に1回呼び出すことを推奨する。
  /// 既に初期化済みまたは初期化中の場合は既存のFutureを返し、二重初期化を防止する。
  ///
  /// @return 初期化完了Future
  /// @throws Exception `AudioService.init` がAndroid設定不備等で失敗した場合
  static Future<void> ensureInitialized() async {
    await _ensureHandlerInitialized();
  }

  static Future<_AndroidAudioHandler> _ensureHandlerInitialized() {
    final existing = _sharedHandler;
    if (existing != null) {
      return Future<_AndroidAudioHandler>.value(existing);
    }
    return _handlerInitFuture ??= _initAudioService();
  }

  static Future<_AndroidAudioHandler> _initAudioService() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (_) {
      // オーディオセッション設定に失敗しても再生初期化自体は継続する
    }

    try {
      final handler = await AudioService.init<_AndroidAudioHandler>(
        builder: () => _AndroidAudioHandler(),
        config: const AudioServiceConfig(
          androidNotificationChannelId: _notificationChannelId,
          androidNotificationChannelName: '音楽再生',
          androidNotificationChannelDescription:
              'StepTune のバックグラウンド再生コントロール',
          androidNotificationIcon: 'drawable/ic_stat_music_note',
          androidNotificationClickStartsActivity: true,
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      );
      _sharedHandler = handler;
      return handler;
    } catch (e) {
      _handlerInitFuture = null;
      rethrow;
    }
  }

  Future<_AndroidAudioHandler?> _getOrInitHandlerSafely() async {
    if (_sharedHandler != null) {
      _sharedHandler!.attachEngine(this);
      return _sharedHandler;
    }
    try {
      final handler = await _ensureHandlerInitialized();
      if (!_disposed) {
        handler.attachEngine(this);
      }
      return handler;
    } catch (_) {
      // テスト環境やAndroidプラグイン未登録環境ではハンドラ無しで継続する
      return null;
    }
  }

  /// 再生状態とキュー有無を考慮して `audio_service` 向けの処理状態へ変換する。
  ///
  /// 再生中かつキューが存在する状態で瞬間的に `ProcessingState.idle` が通知された場合、
  /// `AudioService.stopService()` の誤発火を防ぐため `AudioProcessingState.loading` を返す。
  ///
  /// @param playerState `just_audio` の処理状態
  /// @param isPlaying 現在再生中かどうか
  /// @param hasQueue 再生キューにトラックが存在するかどうか
  /// @return 変換後の [AudioProcessingState]
  static AudioProcessingState resolveAudioProcessingState(
    ProcessingState playerState, {
    required bool isPlaying,
    required bool hasQueue,
  }) {
    if (hasQueue && isPlaying && playerState == ProcessingState.idle) {
      return AudioProcessingState.loading;
    }
    return switch (playerState) {
      ProcessingState.idle => AudioProcessingState.idle,
      ProcessingState.loading => AudioProcessingState.loading,
      ProcessingState.buffering => AudioProcessingState.buffering,
      ProcessingState.ready => AudioProcessingState.ready,
      ProcessingState.completed => AudioProcessingState.completed,
    };
  }

  Future<void> _bindAudioSessionEvents() async {
    try {
      final session = await AudioSession.instance;
      if (_disposed) return;

      _subscriptions.add(
        session.becomingNoisyEventStream.listen(
          (_) {
            if (_disposed) return;
            _playInterrupted = false;
            if (_isPlaying) {
              unawaited(pause());
            }
          },
          onError: (_) {},
        ),
      );

      _subscriptions.add(
        session.interruptionEventStream.listen(
          (event) {
            if (_disposed) return;
            unawaited(_handleAudioInterruption(event));
          },
          onError: (_) {},
        ),
      );
    } catch (_) {
      // テスト環境等で AudioSession が利用できない場合は安全にスキップする
    }
  }

  Future<void> _handleAudioInterruption(AudioInterruptionEvent event) async {
    if (_disposed) return;
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          _preDuckVolume ??= _volume;
          try {
            await _player.setVolume((_volume * 0.3).clamp(0.0, 1.0));
          } catch (_) {}
          break;
        case AudioInterruptionType.pause:
          _playInterrupted = _isPlaying;
          if (_isPlaying) {
            await pause();
          }
          break;
        case AudioInterruptionType.unknown:
          _playInterrupted = false;
          if (_isPlaying) {
            await pause();
          }
          break;
      }
    } else {
      if (_preDuckVolume != null || event.type == AudioInterruptionType.duck) {
        final restoreVolume = _volume;
        _preDuckVolume = null;
        try {
          await _player.setVolume(restoreVolume);
        } catch (_) {}
      }
      if (event.type == AudioInterruptionType.pause && _playInterrupted) {
        _playInterrupted = false;
        await play();
      } else if (event.type == AudioInterruptionType.unknown) {
        _playInterrupted = false;
      }
    }
  }

  void _bindPlayerStreams() {
    _subscriptions.add(
      _player.playingStream.listen((playing) {
        if (_disposed) return;
        if (_isPlaying != playing) {
          _isPlaying = playing;
          _emitPlaying();
        }
        _syncPlaybackState();
      }),
    );

    _subscriptions.add(
      _player.currentIndexStream.listen((index) {
        if (_disposed) return;
        final resolvedIndex =
            (index != null && index >= 0 && index < _queue.length) ? index : -1;
        if (_currentIndex != resolvedIndex) {
          _currentIndex = resolvedIndex;
          _emitTrack();
          _syncMediaItem();
        }
        _syncPlaybackState();
      }),
    );

    _subscriptions.add(
      _player.playbackEventStream.listen((_) {
        if (_disposed) return;
        _syncPlaybackState();
      }),
    );

    _subscriptions.add(
      _player.processingStateStream.listen((state) {
        if (_disposed) return;
        if (state == ProcessingState.completed) {
          unawaited(_handlePlaybackCompleted());
        } else {
          _syncPlaybackState();
        }
      }),
    );
  }

  void _attachPositionStream() {
    if (_disposed || _positionSubscription != null) return;
    // 省電力要件に基づき更新周期を200ms〜500msに抑制してUI購読中のみ配信する
    _positionSubscription = _player
        .createPositionStream(
          steps: 600,
          minPeriod: const Duration(milliseconds: 200),
          maxPeriod: const Duration(milliseconds: 500),
        )
        .listen(
      (position) {
        if (!_disposed && !_positionController.isClosed) {
          _positionController.add(position);
        }
      },
      onError: (_) {},
    );
  }

  void _detachPositionStream() {
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_disposed || _handlingCompletion || _queue.isEmpty) return;
    _handlingCompletion = true;
    try {
      // normalモード時は末尾到達後に再生状態をfalseへ落とし、位置を維持または先頭停止する
      if (_playMode == PlayMode.normal) {
        await _player.pause();
        _isPlaying = false;
        _emitPlaying();
        _syncPlaybackState();
      }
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
  Duration get currentPosition => _player.position;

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
    _playInterrupted = false;
    final handler = await _getOrInitHandlerSafely();

    _queue = List<Track>.unmodifiable(tracks);
    _emitQueue();

    if (_queue.isEmpty) {
      _currentIndex = -1;
      await _player.stop();
      _isPlaying = false;
      _emitTrack();
      _emitPlaying();
      _emitPosition(Duration.zero);
      if (handler != null) {
        handler.queue.add(const []);
        handler.mediaItem.add(null);
      }
      _syncPlaybackState();
      return;
    }

    final clampedIndex = initialIndex.clamp(0, _queue.length - 1);
    _currentIndex = clampedIndex;

    final targetTrack = _queue[clampedIndex];
    final maxDuration =
        targetTrack.durationMs > 0 ? targetTrack.duration : null;
    var clampedPos =
        initialPosition.isNegative ? Duration.zero : initialPosition;
    if (maxDuration != null && clampedPos > maxDuration) {
      clampedPos = maxDuration;
    }

    final mediaItems = _queue.map(_toMediaItem).toList(growable: false);
    if (handler != null) {
      handler.queue.add(mediaItems);
      handler.mediaItem.add(mediaItems[clampedIndex]);
    }

    final sources = [
      for (var i = 0; i < _queue.length; i++)
        AudioSource.file(_queue[i].filePath, tag: mediaItems[i]),
    ];

    try {
      await _player.setAudioSources(
        sources,
        initialIndex: clampedIndex,
        initialPosition: clampedPos,
        preload: true,
      );
      await _applyPlayModeToPlayer(_playMode);
    } catch (_) {
      // 個別ファイルの読み込み失敗時でもアプリ全体が停止しないよう状態を通知する
    }

    _emitTrack();
    _emitPosition(clampedPos);
    _syncMediaItem();
    _syncPlaybackState();
  }

  @override
  Future<void> play() async {
    if (_disposed || _queue.isEmpty) return;
    _playInterrupted = false;
    await _getOrInitHandlerSafely();
    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {
      // テスト環境等で AudioSession が利用できない場合も再生処理を継続する
    }
    if (_currentIndex < 0) {
      await skipToQueueItem(0);
    }
    try {
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero, index: 0);
      }
      if (!_disposed && !_isPlaying) {
        _isPlaying = true;
        _emitPlaying();
      }
      _syncPlaybackState();
      // just_audio の AudioPlayer.play() は一時停止または曲完了まで Future が終わらないため、
      // await すると呼び出し元（ウィジェット操作キュー等）がブロックされる。非同期発火で即座に制御を返す。
      unawaited(
        _player.play().catchError((Object _) {
          if (_disposed) return;
          if (_isPlaying) {
            _isPlaying = false;
            _emitPlaying();
          }
          _syncPlaybackState();
        }),
      );
    } catch (_) {
      // 再生エラー時は停止状態へ戻す
      _isPlaying = false;
      _emitPlaying();
      _syncPlaybackState();
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    await _player.pause();
    if (!_disposed && _isPlaying) {
      _isPlaying = false;
      _emitPlaying();
    }
    _syncPlaybackState();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || _queue.isEmpty) return;
    final track = currentTrack;
    final maxDuration = _player.duration ??
        (track != null && track.durationMs > 0 ? track.duration : null);

    var clamped = position.isNegative ? Duration.zero : position;
    if (maxDuration != null && clamped > maxDuration) {
      clamped = maxDuration;
    }
    await _player.seek(clamped);
    _emitPosition(clamped);
    _syncPlaybackState();
  }

  @override
  Future<void> skipToNext() async {
    if (_disposed || _queue.isEmpty) return;

    if (_playMode == PlayMode.shuffle && _queue.length > 1) {
      final nextIdx = _pickRandomIndexExcluding(_currentIndex);
      await skipToQueueItem(nextIdx);
      return;
    }

    if (_player.hasNext) {
      await _player.seekToNext();
    } else if (_playMode == PlayMode.repeatAll) {
      await skipToQueueItem(0);
    } else {
      await seek(Duration.zero);
    }
    _syncPlaybackState();
  }

  @override
  Future<void> skipToPrevious() async {
    if (_disposed || _queue.isEmpty) return;

    if (currentPosition > _previousTrackThreshold) {
      await seek(Duration.zero);
      return;
    }

    if (_playMode == PlayMode.shuffle && _queue.length > 1) {
      final prevIdx = _pickRandomIndexExcluding(_currentIndex);
      await skipToQueueItem(prevIdx);
      return;
    }

    if (_player.hasPrevious) {
      await _player.seekToPrevious();
    } else if (_playMode == PlayMode.repeatAll) {
      await skipToQueueItem(_queue.length - 1);
    } else {
      await seek(Duration.zero);
    }
    _syncPlaybackState();
  }

  /// キュー内の指定インデックスへジャンプする（通知・メディアコントロール連携用）。
  ///
  /// @param index 移動先のキューインデックス
  /// @return 処理完了Future
  Future<void> skipToQueueItem(int index) async {
    if (_disposed || _queue.isEmpty) return;
    final clamped = index.clamp(0, _queue.length - 1);
    await _player.seek(Duration.zero, index: clamped);
    _currentIndex = clamped;
    _emitTrack();
    _emitPosition(Duration.zero);
    _syncMediaItem();
    _syncPlaybackState();
  }

  @override
  Future<void> setPlayMode(PlayMode mode) async {
    if (_disposed) return;
    if (_playMode != mode) {
      _playMode = mode;
      _emitPlayMode();
    }
    await _applyPlayModeToPlayer(mode);
    _syncPlaybackState();
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if (_volume != clamped) {
      _volume = clamped;
      _emitVolume();
    }
    if (_preDuckVolume != null) {
      _preDuckVolume = clamped;
    }
    final appliedVolume =
        _preDuckVolume != null ? (clamped * 0.3).clamp(0.0, 1.0) : clamped;
    try {
      await _player.setVolume(appliedVolume);
    } catch (_) {
      // プラットフォーム未初期化環境等でも例外で落とさない
    }
  }

  Future<void> _applyPlayModeToPlayer(PlayMode mode) async {
    switch (mode) {
      case PlayMode.normal:
        await _player.setShuffleModeEnabled(false);
        await _player.setLoopMode(LoopMode.off);
        break;
      case PlayMode.repeatAll:
        await _player.setShuffleModeEnabled(false);
        await _player.setLoopMode(LoopMode.all);
        break;
      case PlayMode.repeatOne:
        await _player.setShuffleModeEnabled(false);
        await _player.setLoopMode(LoopMode.one);
        break;
      case PlayMode.shuffle:
        await _player.setShuffleModeEnabled(true);
        await _player.setLoopMode(LoopMode.all);
        if (_queue.length > 1) {
          await _player.shuffle();
        }
        break;
    }
  }

  /// 通知の削除やシステムからの停止要求時に再生を停止する。
  ///
  /// @return 処理完了Future
  Future<void> stopFromSystem() async {
    if (_disposed) return;
    _playInterrupted = false;
    await _player.stop();
    _isPlaying = false;
    _emitPlaying();
    _syncPlaybackState();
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

    if (_sharedHandler?.isAttachedTo(this) ?? false) {
      _sharedHandler?.detachEngine(this);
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

  MediaItem _toMediaItem(Track track) {
    return MediaItem(
      id: track.filePath,
      title: track.title,
      artist: track.displayArtist,
      album: track.displayAlbum,
      duration: track.durationMs > 0 ? track.duration : null,
    );
  }

  void _syncMediaItem() {
    final handler = _sharedHandler;
    if (handler == null || !handler.isAttachedTo(this)) return;
    final track = currentTrack;
    if (track == null) {
      handler.mediaItem.add(null);
      return;
    }
    final duration = _player.duration ??
        (track.durationMs > 0 ? track.duration : null);
    handler.mediaItem.add(
      _toMediaItem(track).copyWith(duration: duration),
    );
  }

  void _syncPlaybackState() {
    final handler = _sharedHandler;
    if (handler == null || !handler.isAttachedTo(this)) return;

    final processingState = resolveAudioProcessingState(
      _player.processingState,
      isPlaying: _isPlaying,
      hasQueue: _queue.isNotEmpty,
    );

    handler.playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (_isPlaying) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setRepeatMode,
          MediaAction.setShuffleMode,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: _isPlaying,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
        queueIndex: (_currentIndex >= 0 && _currentIndex < _queue.length)
            ? _currentIndex
            : null,
        repeatMode: switch (_playMode) {
          PlayMode.normal => AudioServiceRepeatMode.none,
          PlayMode.repeatAll => AudioServiceRepeatMode.all,
          PlayMode.repeatOne => AudioServiceRepeatMode.one,
          PlayMode.shuffle => AudioServiceRepeatMode.all,
        },
        shuffleMode: _playMode == PlayMode.shuffle
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
      ),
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

/// `audio_service` 用のシステム連携ハンドラ。
///
/// 通知バー、ロック画面、Bluetoothイヤホンのメディアボタン操作を
/// 現在アクティブな [AndroidAudioEngine] へ橋渡しする。
class _AndroidAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  AndroidAudioEngine? _engine;

  /// ハンドラを操作対象の [AndroidAudioEngine] へ関連付ける。
  void attachEngine(AndroidAudioEngine engine) {
    _engine = engine;
  }

  /// 指定されたエンジンが現在関連付けられているかを返す。
  bool isAttachedTo(AndroidAudioEngine engine) => identical(_engine, engine);

  /// エンジン破棄時に関連付けを解除し、アイドル状態へ戻す。
  void detachEngine(AndroidAudioEngine engine) {
    if (identical(_engine, engine)) {
      _engine = null;
      playbackState.add(
        playbackState.value.copyWith(
          playing: false,
          processingState: AudioProcessingState.idle,
        ),
      );
    }
  }

  @override
  Future<void> play() async {
    await _engine?.play();
  }

  @override
  Future<void> pause() async {
    await _engine?.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    await _engine?.seek(position);
  }

  @override
  Future<void> skipToNext() async {
    // QueueHandler 既定の単純加算ではなく PlayMode を考慮した次曲制御へ委譲する
    await _engine?.skipToNext();
  }

  @override
  Future<void> skipToPrevious() async {
    await _engine?.skipToPrevious();
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    await _engine?.skipToQueueItem(index);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final engine = _engine;
    if (engine == null) return;
    switch (repeatMode) {
      case AudioServiceRepeatMode.none:
        await engine.setPlayMode(PlayMode.normal);
        break;
      case AudioServiceRepeatMode.one:
        await engine.setPlayMode(PlayMode.repeatOne);
        break;
      case AudioServiceRepeatMode.all:
      case AudioServiceRepeatMode.group:
        await engine.setPlayMode(PlayMode.repeatAll);
        break;
    }
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final engine = _engine;
    if (engine == null) return;
    if (shuffleMode == AudioServiceShuffleMode.none) {
      if (engine.currentPlayMode == PlayMode.shuffle) {
        await engine.setPlayMode(PlayMode.normal);
      }
    } else {
      await engine.setPlayMode(PlayMode.shuffle);
    }
  }

  @override
  Future<void> stop() async {
    await _engine?.stopFromSystem();
    await super.stop();
  }
}
