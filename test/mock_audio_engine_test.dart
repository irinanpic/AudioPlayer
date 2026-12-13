import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:simple_audio_player/data/engines/android_audio_engine.dart';
import 'package:simple_audio_player/data/engines/audio_engine.dart';
import 'package:simple_audio_player/data/engines/mock_audio_engine.dart';
import 'package:simple_audio_player/data/models/track.dart';

/// テスト用のダミー [Track] リストを生成する。
///
/// @param count 生成するトラック数
/// @param durationMs 各トラックの再生時間（ミリ秒）
/// @return 生成されたトラック一覧
List<Track> _buildTestTracks(int count, {int durationMs = 10000}) {
  return List<Track>.generate(
    count,
    (index) => Track(
      id: index + 1,
      filePath: 'C:/Music/track_${index + 1}.mp3',
      title: 'テスト楽曲 ${index + 1}',
      artist: 'テストアーティスト',
      album: 'テストアルバム',
      durationMs: durationMs,
      folderPath: 'C:/Music',
      trackNumber: index + 1,
    ),
  );
}

void main() {
  group('MockAudioEngine 単体テスト', () {
    late MockAudioEngine engine;

    setUp(() {
      engine = MockAudioEngine(
        tickInterval: const Duration(milliseconds: 50),
        random: Random(42),
      );
    });

    tearDown(() async {
      await engine.dispose();
    });

    test('初期状態および setQueue によるキュー設定が正しく反映されること', () async {
      expect(engine.isPlaying, isFalse);
      expect(engine.currentTrack, isNull);
      expect(engine.currentIndex, -1);
      expect(engine.queue, isEmpty);
      expect(engine.currentPlayMode, PlayMode.normal);

      final tracks = _buildTestTracks(3);
      await engine.setQueue(tracks, initialIndex: 1);

      expect(engine.queue.length, 3);
      expect(engine.currentIndex, 1);
      expect(engine.currentTrack?.title, 'テスト楽曲 2');
      expect(engine.currentPosition, Duration.zero);
      expect(engine.isPlaying, isFalse);

      // 範囲外インデックス指定時も安全にクランプされること
      await engine.setQueue(tracks, initialIndex: 99);
      expect(engine.currentIndex, 2);

      // 空キュー設定時に未選択状態へ戻ること
      await engine.setQueue(const []);
      expect(engine.currentIndex, -1);
      expect(engine.currentTrack, isNull);
      expect(engine.currentPosition, Duration.zero);
    });

    test('setQueue の initialPosition 指定時にクランプされて再生位置が復元されること', () async {
      final tracks = _buildTestTracks(2, durationMs: 8000);
      final emittedPositions = <Duration>[];
      final sub = engine.positionStream.listen(emittedPositions.add);

      await engine.setQueue(
        tracks,
        initialIndex: 1,
        initialPosition: const Duration(milliseconds: 3500),
      );
      expect(engine.currentIndex, 1);
      expect(engine.isPlaying, isFalse);
      expect(engine.currentPosition, const Duration(milliseconds: 3500));

      // 曲長超過や負の値は安全にクランプされること
      await engine.setQueue(
        tracks,
        initialIndex: 0,
        initialPosition: const Duration(milliseconds: 99999),
      );
      expect(engine.currentPosition, const Duration(milliseconds: 8000));

      await engine.setQueue(
        tracks,
        initialIndex: 0,
        initialPosition: const Duration(milliseconds: -200),
      );
      expect(engine.currentPosition, Duration.zero);

      await Future<void>.delayed(Duration.zero);
      expect(
        emittedPositions,
        [
          const Duration(milliseconds: 3500),
          const Duration(milliseconds: 8000),
          Duration.zero,
        ],
      );
      await sub.cancel();
    });

    test('再生・一時停止で状態ストリームと再生位置が更新されること', () async {
      final tracks = _buildTestTracks(2, durationMs: 5000);
      await engine.setQueue(tracks);

      final playingEvents = <bool>[];
      final sub = engine.isPlayingStream.listen(playingEvents.add);

      await engine.play();
      expect(engine.isPlaying, isTrue);

      // タイマー経過で再生位置が進むこと
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(engine.currentPosition.inMilliseconds, greaterThanOrEqualTo(50));

      await engine.pause();
      expect(engine.isPlaying, isFalse);
      final pausedPosition = engine.currentPosition;

      // 一時停止後は再生位置が進まないこと
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(engine.currentPosition, pausedPosition);
      expect(playingEvents, [true, false]);

      await sub.cancel();
    });

    test('シーク操作で範囲外値が適切にクランプされること', () async {
      final tracks = _buildTestTracks(1, durationMs: 5000);
      await engine.setQueue(tracks);

      await engine.seek(const Duration(milliseconds: 2500));
      expect(engine.currentPosition, const Duration(milliseconds: 2500));

      // 負のシークは 0 に丸められること
      await engine.seek(const Duration(milliseconds: -500));
      expect(engine.currentPosition, Duration.zero);

      // 曲長超過のシークは曲長に丸められること
      await engine.seek(const Duration(milliseconds: 99999));
      expect(engine.currentPosition, const Duration(milliseconds: 5000));
    });

    test('PlayMode.normal で前後スキップおよび最終曲完了時の停止が動作すること', () async {
      final tracks = _buildTestTracks(3);
      await engine.setQueue(tracks);
      await engine.setPlayMode(PlayMode.normal);
      await engine.play();

      await engine.skipToNext();
      expect(engine.currentIndex, 1);

      await engine.skipToNext();
      expect(engine.currentIndex, 2);

      // 最終曲で再生完了すると停止し、位置が曲末になること
      await engine.simulateTrackCompleted();
      expect(engine.isPlaying, isFalse);
      expect(engine.currentIndex, 2);
      expect(engine.currentPosition, tracks[2].duration);

      // 前へ戻れること
      await engine.skipToPrevious();
      expect(engine.currentIndex, 1);
      expect(engine.currentPosition, Duration.zero);

      // 先頭曲で前へを押しても normal では 0 のまま
      await engine.skipToPrevious();
      expect(engine.currentIndex, 0);
      await engine.skipToPrevious();
      expect(engine.currentIndex, 0);
    });

    test('PlayMode.repeatAll で末尾から先頭・先頭から末尾へ循環すること', () async {
      final tracks = _buildTestTracks(3);
      await engine.setQueue(tracks, initialIndex: 2);
      await engine.setPlayMode(PlayMode.repeatAll);
      await engine.play();

      // 末尾の曲完了で先頭へループ
      await engine.simulateTrackCompleted();
      expect(engine.currentIndex, 0);
      expect(engine.isPlaying, isTrue);

      // 先頭から前へスキップすると末尾へ循環
      await engine.skipToPrevious();
      expect(engine.currentIndex, 2);
    });

    test('PlayMode.repeatOne で曲完了時は同一曲を最初から再生し、手動スキップでは次曲へ進むこと', () async {
      final tracks = _buildTestTracks(3);
      await engine.setQueue(tracks, initialIndex: 0);
      await engine.setPlayMode(PlayMode.repeatOne);
      await engine.play();
      await engine.seek(const Duration(milliseconds: 4000));

      // 自動完了時は同じ曲の 0ms に戻る
      await engine.simulateTrackCompleted();
      expect(engine.currentIndex, 0);
      expect(engine.currentPosition, Duration.zero);
      expect(engine.isPlaying, isTrue);

      // 手動 skipToNext では次の曲へ進む
      await engine.skipToNext();
      expect(engine.currentIndex, 1);
    });

    test('PlayMode.shuffle で複数曲キュー時に現在と異なるインデックスへ遷移すること', () async {
      final tracks = _buildTestTracks(5);
      await engine.setQueue(tracks, initialIndex: 0);
      await engine.setPlayMode(PlayMode.shuffle);

      final visited = <int>{0};
      var previousIndex = engine.currentIndex;
      for (var i = 0; i < 10; i++) {
        await engine.skipToNext();
        expect(engine.currentIndex, isNot(previousIndex));
        visited.add(engine.currentIndex);
        previousIndex = engine.currentIndex;
      }
      expect(visited.length, greaterThan(1));

      await engine.skipToPrevious();
      expect(engine.currentIndex, isNot(previousIndex));
    });

    test('setVolume と volumeStream で音量更新および 0.0..1.0 クランプが行われること', () async {
      expect(engine.currentVolume, 1.0);

      final volumes = <double>[];
      final sub = engine.volumeStream.listen(volumes.add);

      await engine.setVolume(0.45);
      expect(engine.currentVolume, 0.45);

      await engine.setVolume(-0.3);
      expect(engine.currentVolume, 0.0);

      await engine.setVolume(1.8);
      expect(engine.currentVolume, 1.0);

      // 同一値の場合は重複通知しないこと
      await engine.setVolume(1.0);
      await Future<void>.delayed(Duration.zero);
      expect(volumes, [0.45, 0.0, 1.0]);

      await sub.cancel();
    });

    test('dispose 後のメソッド呼び出しで例外が発生しないこと', () async {
      final tracks = _buildTestTracks(2);
      await engine.setQueue(tracks);
      await engine.play();
      await engine.dispose();

      // 二重 dispose や dispose 後の操作が安全に無視されること
      await engine.dispose();
      await engine.play();
      await engine.pause();
      await engine.seek(const Duration(seconds: 1));
      await engine.skipToNext();
      await engine.skipToPrevious();
      await engine.setPlayMode(PlayMode.repeatAll);
    });
  });

  group('AndroidAudioEngine.resolveAudioProcessingState テスト', () {
    test('再生中かつキュー有り時の瞬間的な idle で stopSelf 誤発火を防ぐため loading を返すこと', () {
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.idle,
          isPlaying: true,
          hasQueue: true,
        ),
        AudioProcessingState.loading,
      );

      // 停止中またはキュー空のときは idle を返すこと
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.idle,
          isPlaying: false,
          hasQueue: true,
        ),
        AudioProcessingState.idle,
      );
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.idle,
          isPlaying: true,
          hasQueue: false,
        ),
        AudioProcessingState.idle,
      );

      // その他の状態はそのままマッピングされること
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.loading,
          isPlaying: false,
          hasQueue: false,
        ),
        AudioProcessingState.loading,
      );
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.buffering,
          isPlaying: true,
          hasQueue: true,
        ),
        AudioProcessingState.buffering,
      );
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.ready,
          isPlaying: true,
          hasQueue: true,
        ),
        AudioProcessingState.ready,
      );
      expect(
        AndroidAudioEngine.resolveAudioProcessingState(
          ProcessingState.completed,
          isPlaying: false,
          hasQueue: true,
        ),
        AudioProcessingState.completed,
      );
    });

    test('AudioPlayer.play() が停止まで完了しなくても AndroidAudioEngine.play() がブロックせず pause() が即効くこと', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir = Directory.systemTemp.createTempSync('android_engine_test_');
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathChannel, (call) async => tempDir.path);
      addTearDown(() {
        messenger.setMockMethodCallHandler(pathChannel, null);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final fakePlayer = _BlockingPlayFakeAudioPlayer();
      final engine = AndroidAudioEngine(player: fakePlayer);
      addTearDown(engine.dispose);

      final tracks = _buildTestTracks(2);
      await engine.setQueue(tracks);

      // just_audio 実機同様に play() Future が即座には完了しなくても、
      // AndroidAudioEngine.play() 自体はブロックせず完了すること
      await engine.play().timeout(const Duration(milliseconds: 300));
      expect(engine.isPlaying, isTrue);
      expect(fakePlayer.playCallCount, 1);

      // 後続の pause() も即座に効き、完了した play() Future によって再再生されないこと
      await engine.pause().timeout(const Duration(milliseconds: 300));
      expect(engine.isPlaying, isFalse);
      expect(fakePlayer.pauseCallCount, 1);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.isPlaying, isFalse);
      expect(fakePlayer.playCallCount, 1);
    });
  });
}

/// `just_audio` の `AudioPlayer.play()` が一時停止・完了まで Future を解決しない実仕様を
/// 再現するテスト用フェイク [AudioPlayer]。
class _BlockingPlayFakeAudioPlayer implements AudioPlayer {
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<int?> _indexController =
      StreamController<int?>.broadcast();
  final StreamController<PlaybackEvent> _eventController =
      StreamController<PlaybackEvent>.broadcast();
  final StreamController<ProcessingState> _processingStateController =
      StreamController<ProcessingState>.broadcast();

  Completer<void>? _activePlayCompleter;
  int playCallCount = 0;
  int pauseCallCount = 0;
  int _currentIndex = 0;
  Duration _position = Duration.zero;
  ProcessingState _processingState = ProcessingState.ready;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<int?> get currentIndexStream => _indexController.stream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _eventController.stream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _processingStateController.stream;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _position;

  @override
  double get speed => 1.0;

  @override
  Duration? get duration => const Duration(seconds: 10);

  @override
  ProcessingState get processingState => _processingState;

  @override
  bool get hasNext => _currentIndex == 0;

  @override
  bool get hasPrevious => _currentIndex > 0;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    _currentIndex = initialIndex ?? 0;
    _position = initialPosition ?? Duration.zero;
    _processingState = ProcessingState.ready;
    _indexController.add(_currentIndex);
    _processingStateController.add(_processingState);
    return duration;
  }

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> play() {
    playCallCount++;
    _playingController.add(true);
    final completer = Completer<void>();
    _activePlayCompleter = completer;
    return completer.future;
  }

  @override
  Future<void> pause() async {
    pauseCallCount++;
    _playingController.add(false);
    final completer = _activePlayCompleter;
    _activePlayCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) {
      _currentIndex = index;
      _indexController.add(_currentIndex);
    }
    if (position != null) {
      _position = position;
    }
  }

  @override
  Future<void> seekToNext() async {
    _currentIndex++;
    _position = Duration.zero;
    _indexController.add(_currentIndex);
  }

  @override
  Future<void> seekToPrevious() async {
    if (_currentIndex > 0) _currentIndex--;
    _position = Duration.zero;
    _indexController.add(_currentIndex);
  }

  @override
  Future<void> stop() async {
    await pause();
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {
    await pause();
    await _playingController.close();
    await _indexController.close();
    await _eventController.close();
    await _processingStateController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
