import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:simple_audio_player/core/app_constants.dart';
import 'package:simple_audio_player/data/db/app_database.dart';
import 'package:simple_audio_player/data/db/settings_repository.dart';
import 'package:simple_audio_player/data/db/track_repository.dart';
import 'package:simple_audio_player/data/engines/android_audio_engine.dart';
import 'package:simple_audio_player/data/models/app_settings.dart';
import 'package:simple_audio_player/data/models/character_config.dart';
import 'package:simple_audio_player/data/models/playback_snapshot.dart';
import 'package:simple_audio_player/data/models/track.dart';
import 'package:simple_audio_player/data/services/home_widget_bridge_service.dart';
import 'package:simple_audio_player/data/services/playback_persistence_service.dart';
import 'package:simple_audio_player/providers/app_bootstrap_provider.dart';
import 'package:simple_audio_player/providers/audio_providers.dart';
import 'package:simple_audio_player/providers/settings_providers.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAssetBundle extends AssetBundle {
  final Map<String, Uint8List> assets;
  int loadCallCount = 0;

  _FakeAssetBundle(this.assets);

  @override
  Future<ByteData> load(String key) async {
    loadCallCount++;
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Asset not found: $key');
    }
    return ByteData.sublistView(bytes);
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final data = await load(key);
    return String.fromCharCodes(data.buffer.asUint8List());
  }
}

Uint8List _fakePngBytes(int seed) {
  return Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, seed]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
  });

  group('HomeWidgetBridgeService テスト', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('widget_bridge_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('buildWidgetStatePayload が契約どおりの項目・省電力上書き・フレーム上限を構築すること', () {
      final service = HomeWidgetBridgeService(isSupportedOverride: true);
      const character = CharacterConfig(
        id: 'horn_girl',
        name: 'ツノっ子ランナー',
        states: {'run': CharacterStateConfig(frames: ['r1.png'])},
      );
      const track = Track(
        filePath: 'C:/Music/sample.mp3',
        title: 'テスト曲',
        artist: 'テストアーティスト',
        durationMs: 120000,
      );

      final tenFrames = List<String>.generate(10, (i) => '/tmp/f_$i.png');
      final payload = service.buildWidgetStatePayload(
        isPlaying: true,
        currentTrack: track,
        settings: const AppSettings(
          isDarkMode: false,
          powerSavingMode: false,
          widgetAnimationEnabled: true,
        ),
        character: character,
        playingFrames: tenFrames,
        playingFps: 12,
        idleFrames: ['/tmp/idle_0.png'],
        idleFps: 0,
      );

      expect(payload['isPlaying'], isTrue);
      expect(payload['hasTrack'], isTrue);
      expect(payload['title'], 'テスト曲');
      expect(payload['artist'], 'テストアーティスト');
      expect(payload['isDarkMode'], isFalse);
      expect(payload['animationEnabled'], isTrue);
      expect((payload['playingFrames'] as List).length, AppConstants.widgetMaxFrameCount);
      expect(payload['playingFps'], 12);
      expect(payload['idleFrames'], ['/tmp/idle_0.png']);
      expect(payload['idleFps'], 1);
      expect(payload['characterName'], 'ツノっ子ランナー');

      // 完全省電力モード ON 時は widgetAnimationEnabled=true でも animationEnabled=false になること
      final powerSavingPayload = service.buildWidgetStatePayload(
        isPlaying: false,
        currentTrack: null,
        settings: const AppSettings(
          powerSavingMode: true,
          widgetAnimationEnabled: true,
        ),
        character: null,
        playingFrames: const [],
        playingFps: 8,
        idleFrames: const [],
        idleFps: 4,
      );
      expect(powerSavingPayload['hasTrack'], isFalse);
      expect(powerSavingPayload['title'], '');
      expect(powerSavingPayload['animationEnabled'], isFalse);
      expect(powerSavingPayload['characterName'], '');
    });

    test('resolveAndCacheFrames が最大8枚書き出し・同一署名スキップ・余剰ファイル整理を行うこと', () async {
      final assetMap = <String, Uint8List>{
        for (var i = 1; i <= 10; i++)
          'assets/characters/test/run_$i.png': _fakePngBytes(i),
        'assets/characters/test/idle_1.png': _fakePngBytes(91),
        'assets/characters/test/idle_2.png': _fakePngBytes(92),
      };
      final fakeBundle = _FakeAssetBundle(assetMap);
      final service = HomeWidgetBridgeService(
        isSupportedOverride: true,
        assetBundle: fakeBundle,
        supportDirectoryProvider: () async => tempDir,
      );

      const character = CharacterConfig(
        id: 'test_char',
        name: 'テストキャラ',
        basePath: 'assets/characters/test',
        assetSource: CharacterAssetSource.asset,
        states: {
          'run': CharacterStateConfig(frames: ['run_1.png']),
        },
      );

      // 10枚のモーション -> 最大8枚まで書き出されること
      final tenFrameMotion = ResolvedWidgetMotion(
        key: 'run',
        frames: [for (var i = 1; i <= 10; i++) 'run_$i.png'],
        fps: 10,
      );

      final firstPaths = await service.resolveAndCacheFrames(
        character: character,
        motion: tenFrameMotion,
        slot: 'playing',
      );
      expect(firstPaths.length, AppConstants.widgetMaxFrameCount);
      expect(fakeBundle.loadCallCount, AppConstants.widgetMaxFrameCount);
      for (final filePath in firstPaths) {
        expect(File(filePath).existsSync(), isTrue);
        expect(p.dirname(filePath), p.join(tempDir.path, 'widget_frames', 'playing'));
      }

      // 同一署名での再呼び出し -> AssetBundle 読込・書込をスキップすること
      final secondPaths = await service.resolveAndCacheFrames(
        character: character,
        motion: tenFrameMotion,
        slot: 'playing',
      );
      expect(secondPaths, firstPaths);
      expect(fakeBundle.loadCallCount, AppConstants.widgetMaxFrameCount);

      // フレーム数が2枚に減ったモーションへ変更 -> 余剰の frame_02..07 が削除されること
      const twoFrameMotion = ResolvedWidgetMotion(
        key: 'idle',
        frames: ['idle_1.png', 'idle_2.png'],
        fps: 4,
      );
      final reducedPaths = await service.resolveAndCacheFrames(
        character: character,
        motion: twoFrameMotion,
        slot: 'playing',
      );
      expect(reducedPaths.length, 2);
      expect(fakeBundle.loadCallCount, AppConstants.widgetMaxFrameCount + 2);
      final slotDir = Directory(p.join(tempDir.path, 'widget_frames', 'playing'));
      final remainingPngs = slotDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      expect(remainingPngs.length, 2);
    });

    test('resolveAndCacheFrames が外部ファイル(CharacterAssetSource.file)にも対応すること', () async {
      final externalCharDir = Directory(p.join(tempDir.path, 'ext_char'))..createSync();
      final f1 = File(p.join(externalCharDir.path, 'ext_1.png'))
        ..writeAsBytesSync(_fakePngBytes(11));
      final f2 = File(p.join(externalCharDir.path, 'ext_2.png'))
        ..writeAsBytesSync(_fakePngBytes(12));

      final service = HomeWidgetBridgeService(
        isSupportedOverride: true,
        supportDirectoryProvider: () async => tempDir,
      );
      final extChar = CharacterConfig(
        id: 'ext_char',
        name: '外部キャラ',
        basePath: externalCharDir.path,
        assetSource: CharacterAssetSource.file,
        states: const {
          'run': CharacterStateConfig(frames: ['ext_1.png', 'ext_2.png']),
        },
      );
      const motion = ResolvedWidgetMotion(
        key: 'run',
        frames: ['ext_1.png', 'ext_2.png'],
        fps: 8,
      );

      final cached = await service.resolveAndCacheFrames(
        character: extChar,
        motion: motion,
        slot: 'idle',
      );
      expect(cached.length, 2);
      expect(File(cached[0]).readAsBytesSync(), f1.readAsBytesSync());
      expect(File(cached[1]).readAsBytesSync(), f2.readAsBytesSync());

      // 外部ファイル内容が変更されたらキャッシュも更新されること
      f1.writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 99, 100]);
      final refreshed = await service.resolveAndCacheFrames(
        character: extChar,
        motion: motion,
        slot: 'idle',
      );
      expect(File(refreshed[0]).readAsBytesSync(), f1.readAsBytesSync());
    });

    test('モック MethodChannel で syncWidgetState / onWidgetAction / getPendingWidgetAction / ackWidgetAction が動作すること', () async {
      const channelName = 'test.simpleaudio/widget';
      const channel = MethodChannel(channelName);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      final methodCalls = <MethodCall>[];
      String? pendingAction = 'play_pause';

      messenger.setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'getPendingWidgetAction':
            final out = pendingAction;
            pendingAction = null;
            return out;
          case 'ackWidgetAction':
            return true;
          case 'syncWidgetState':
            return null;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final fakeBundle = _FakeAssetBundle({
        'assets/characters/h/run_1.png': _fakePngBytes(1),
        'assets/characters/h/idle_1.png': _fakePngBytes(2),
      });
      final service = HomeWidgetBridgeService(
        channel: channel,
        isSupportedOverride: true,
        assetBundle: fakeBundle,
        supportDirectoryProvider: () async => tempDir,
      );

      const char = CharacterConfig(
        id: 'h',
        name: 'テストH',
        basePath: 'assets/characters/h',
        states: {
          'run': CharacterStateConfig(frames: ['run_1.png'], fps: 12),
          'idle': CharacterStateConfig(frames: ['idle_1.png'], fps: 4),
        },
      );
      const track = Track(
        filePath: 'C:/Music/song.mp3',
        title: 'ウィジェット連携曲',
        artist: '作曲者A',
      );

      await service.syncWidgetState(
        isPlaying: true,
        currentTrack: track,
        settings: const AppSettings(isDarkMode: true, widgetAnimationEnabled: true),
        character: char,
      );

      expect(methodCalls.length, 1);
      expect(methodCalls.first.method, 'syncWidgetState');
      final args = Map<String, dynamic>.from(methodCalls.first.arguments as Map);
      expect(args['isPlaying'], isTrue);
      expect(args['hasTrack'], isTrue);
      expect(args['title'], 'ウィジェット連携曲');
      expect(args['artist'], '作曲者A');
      expect(args['playingFps'], 12);
      expect(args['idleFps'], 4);
      expect((args['playingFrames'] as List).length, 1);
      expect((args['idleFrames'] as List).length, 1);

      // getPendingWidgetAction & ackWidgetAction
      expect(await service.getPendingWidgetAction(), 'play_pause');
      expect(await service.getPendingWidgetAction(), isNull);
      expect(await service.ackWidgetAction(), isTrue);

      // ネイティブからの onWidgetAction 受信
      final receivedActions = <String>[];
      service.setActionHandler((action) async {
        receivedActions.add(action);
      });
      addTearDown(() => service.setActionHandler(null));

      final encoded = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onWidgetAction', 'next'),
      );
      await messenger.handlePlatformMessage(channelName, encoded, (_) {});
      expect(receivedActions, ['next']);
    });

    test('非サポート環境または MissingPluginException 時も例外を出さず安全に No-Op になること', () async {
      final disabledService = HomeWidgetBridgeService(
        isSupportedOverride: false,
        supportDirectoryProvider: () async => tempDir,
      );
      await disabledService.syncWidgetState(
        isPlaying: false,
        currentTrack: null,
        settings: const AppSettings(),
        character: null,
      );
      expect(await disabledService.getPendingWidgetAction(), isNull);
      expect(await disabledService.ackWidgetAction(), isFalse);

      // isSupported=true でも MethodChannel 未接続時は例外を出さないこと
      const unmockedChannel = MethodChannel('test.simpleaudio/unmocked');
      final unmockedService = HomeWidgetBridgeService(
        channel: unmockedChannel,
        isSupportedOverride: true,
        supportDirectoryProvider: () async => tempDir,
      );
      await unmockedService.syncWidgetState(
        isPlaying: false,
        currentTrack: null,
        settings: const AppSettings(),
        character: null,
      );
      expect(await unmockedService.getPendingWidgetAction(), isNull);
      expect(await unmockedService.ackWidgetAction(), isFalse);
    });
  });

  group('AppBootstrapCoordinator ヘッドレス復元・ウィジェット操作テスト', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('bootstrap_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('ヘッドレス起動時に前回曲復元・保留アクション(play_pause)実行・ackWidgetAction・次曲スキップが動作すること', () async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      final settingsRepo = SettingsRepository(db);
      const track1 = Track(
        filePath: 'C:/Music/01.mp3',
        title: '1曲目',
        artist: 'アーティスト1',
        durationMs: 180000,
      );
      const track2 = Track(
        filePath: 'C:/Music/02.mp3',
        title: '2曲目',
        artist: 'アーティスト2',
        durationMs: 200000,
      );
      await trackRepo.upsertTrack(track1);
      await trackRepo.upsertTrack(track2);

      final persistence = PlaybackPersistenceService(settingsRepo, trackRepo);
      await persistence.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/01.mp3',
          queueFilePaths: ['C:/Music/01.mp3', 'C:/Music/02.mp3'],
          positionMs: 32000,
        ),
      );

      const channelName = 'test.simpleaudio/headless_bootstrap';
      const channel = MethodChannel(channelName);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      final syncedPayloads = <Map<String, dynamic>>[];
      var ackCount = 0;
      String? pendingAction = 'play_pause';

      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getPendingWidgetAction':
            final out = pendingAction;
            pendingAction = null;
            return out;
          case 'ackWidgetAction':
            ackCount++;
            return true;
          case 'syncWidgetState':
            syncedPayloads.add(Map<String, dynamic>.from(call.arguments as Map));
            return null;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final fakeBundle = _FakeAssetBundle({
        'assets/characters/h/run_1.png': _fakePngBytes(1),
        'assets/characters/h/idle_1.png': _fakePngBytes(2),
      });
      const testChar = CharacterConfig(
        id: 'h',
        name: 'テストH',
        basePath: 'assets/characters/h',
        states: {
          'run': CharacterStateConfig(frames: ['run_1.png']),
          'idle': CharacterStateConfig(frames: ['idle_1.png']),
        },
      );

      final bridge = HomeWidgetBridgeService(
        channel: channel,
        isSupportedOverride: true,
        assetBundle: fakeBundle,
        supportDirectoryProvider: () async => tempDir,
      );

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          useMockAudioEngineProvider.overrideWithValue(true),
          availableCharactersProvider.overrideWith((ref) async => [testChar]),
          homeWidgetBridgeServiceProvider.overrideWithValue(bridge),
        ],
      );
      addTearDown(container.dispose);

      // UI を一切描画せずに initialize() のみ実行
      await container.read(appBootstrapProvider).initialize();

      final engine = container.read(audioEngineProvider);
      expect(engine.currentTrack?.title, '1曲目');
      expect(engine.currentPosition, const Duration(milliseconds: 32000));
      expect(engine.isPlaying, isTrue);
      expect(ackCount, 1);
      expect(syncedPayloads, isNotEmpty);
      expect(syncedPayloads.last['isPlaying'], isTrue);
      expect(syncedPayloads.last['title'], '1曲目');

      // onWidgetAction('next') 受信で2曲目へ移動し、同期とスナップショット更新が行われること
      final encodedNext = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onWidgetAction', 'next'),
      );
      await messenger.handlePlatformMessage(channelName, encodedNext, (_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(engine.currentTrack?.title, '2曲目');
      expect(engine.isPlaying, isTrue);
      expect(syncedPayloads.last['title'], '2曲目');

      final savedAfterNext = await persistence.loadSnapshot();
      expect(savedAfterNext?.trackFilePath, 'C:/Music/02.mp3');
    });

    test('AndroidAudioEngine の play() 非ブロック化により連続ウィジェット操作（再生→停止→次へ→停止）が渋滞せず完了すること', () async {
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathChannel, (call) async => tempDir.path);
      addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));

      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      final settingsRepo = SettingsRepository(db);
      const track1 = Track(
        filePath: 'C:/Music/a1.mp3',
        title: '曲A1',
        artist: 'アーティストA',
        durationMs: 180000,
      );
      const track2 = Track(
        filePath: 'C:/Music/a2.mp3',
        title: '曲A2',
        artist: 'アーティストA',
        durationMs: 180000,
      );
      await trackRepo.upsertTrack(track1);
      await trackRepo.upsertTrack(track2);

      await PlaybackPersistenceService(settingsRepo, trackRepo).saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/a1.mp3',
          queueFilePaths: ['C:/Music/a1.mp3', 'C:/Music/a2.mp3'],
          positionMs: 5000,
        ),
      );

      const channelName = 'test.simpleaudio/widget_sequence';
      const channel = MethodChannel(channelName);
      final syncedStates = <Map<String, dynamic>>[];

      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getPendingWidgetAction':
            return null;
          case 'ackWidgetAction':
            return true;
          case 'syncWidgetState':
            syncedStates.add(Map<String, dynamic>.from(call.arguments as Map));
            return null;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final fakePlayer = _WidgetTestBlockingAudioPlayer();
      final androidEngine = AndroidAudioEngine(player: fakePlayer);
      final bridge = HomeWidgetBridgeService(
        channel: channel,
        isSupportedOverride: true,
        supportDirectoryProvider: () async => tempDir,
      );

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(androidEngine),
          availableCharactersProvider.overrideWith((ref) async => const []),
          homeWidgetBridgeServiceProvider.overrideWithValue(bridge),
        ],
      );
      addTearDown(container.dispose);

      await container.read(appBootstrapProvider).initialize();
      expect(androidEngine.isPlaying, isFalse);

      Future<void> sendWidgetAction(String action) async {
        final encoded = const StandardMethodCodec().encodeMethodCall(
          MethodCall('onWidgetAction', action),
        );
        await messenger.handlePlatformMessage(channelName, encoded, (_) {})
            .timeout(const Duration(milliseconds: 500));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      // 1. 再生
      await sendWidgetAction('play_pause');
      expect(androidEngine.isPlaying, isTrue);
      expect(syncedStates.last['isPlaying'], isTrue);

      // 2. 停止（play() が完了待ちにならず即座に停止できること）
      await sendWidgetAction('play_pause');
      expect(androidEngine.isPlaying, isFalse);
      expect(syncedStates.last['isPlaying'], isFalse);

      // 3. 次へ（再生開始）
      await sendWidgetAction('next');
      expect(androidEngine.currentTrack?.title, '曲A2');
      expect(androidEngine.isPlaying, isTrue);
      expect(syncedStates.last['title'], '曲A2');
      expect(syncedStates.last['isPlaying'], isTrue);

      // 4. 再停止
      await sendWidgetAction('play_pause');
      expect(androidEngine.isPlaying, isFalse);
      expect(syncedStates.last['isPlaying'], isFalse);
    });
  });
}

class _WidgetTestBlockingAudioPlayer implements AudioPlayer {
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<int?> _indexController =
      StreamController<int?>.broadcast();
  final StreamController<PlaybackEvent> _eventController =
      StreamController<PlaybackEvent>.broadcast();
  final StreamController<ProcessingState> _processingStateController =
      StreamController<ProcessingState>.broadcast();

  Completer<void>? _activePlayCompleter;
  int _currentIndex = 0;
  Duration _position = Duration.zero;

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
  Duration? get duration => const Duration(minutes: 3);

  @override
  ProcessingState get processingState => ProcessingState.ready;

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
    _indexController.add(_currentIndex);
    _processingStateController.add(ProcessingState.ready);
    return duration;
  }

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> play() {
    _playingController.add(true);
    final completer = Completer<void>();
    _activePlayCompleter = completer;
    return completer.future;
  }

  @override
  Future<void> pause() async {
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
  Future<void> stop() async => pause();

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
