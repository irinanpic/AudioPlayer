import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_audio_player/data/db/app_database.dart';
import 'package:simple_audio_player/data/db/settings_repository.dart';
import 'package:simple_audio_player/data/db/track_repository.dart';
import 'package:simple_audio_player/data/models/character_config.dart';
import 'package:simple_audio_player/data/models/playback_snapshot.dart';
import 'package:simple_audio_player/data/models/track.dart';
import 'package:simple_audio_player/data/services/playback_persistence_service.dart';
import 'package:simple_audio_player/providers/audio_providers.dart';
import 'package:simple_audio_player/providers/settings_providers.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _CountingSettingsRepository extends SettingsRepository {
  int setValueCallCount = 0;

  _CountingSettingsRepository(super.appDatabase);

  @override
  Future<void> setValue(String key, String value) async {
    setValueCallCount++;
    await super.setValue(key, value);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('PlaybackPersistenceService テスト', () {
    late AppDatabase appDatabase;
    late _CountingSettingsRepository settingsRepo;
    late TrackRepository trackRepo;
    late PlaybackPersistenceService service;

    const track1 = Track(
      filePath: 'C:/Music/Album/01_first.mp3',
      title: '1曲目',
      artist: '歌手A',
      album: 'Album',
      durationMs: 120000,
      trackNumber: 1,
    );
    const track2 = Track(
      filePath: 'C:/Music/Album/02_second.mp3',
      title: '2曲目',
      artist: '歌手A',
      album: 'Album',
      durationMs: 10000,
      trackNumber: 2,
    );
    const track3 = Track(
      filePath: 'C:/Music/Album/03_third.mp3',
      title: '3曲目',
      artist: '歌手A',
      album: 'Album',
      durationMs: 90000,
      trackNumber: 3,
    );

    setUp(() async {
      appDatabase = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: inMemoryDatabasePath,
      );
      settingsRepo = _CountingSettingsRepository(appDatabase);
      trackRepo = TrackRepository(appDatabase);
      service = PlaybackPersistenceService(settingsRepo, trackRepo);

      await trackRepo.upsertTrack(track1);
      await trackRepo.upsertTrack(track2);
      await trackRepo.upsertTrack(track3);
    });

    tearDown(() async {
      await appDatabase.close();
    });

    test('保存・読み込み・復元ができ、同一内容の連続保存ではDB書き込みをスキップすること', () async {
      const snapshot = PlaybackSnapshot(
        trackFilePath: 'C:/Music/Album/02_second.mp3',
        queueFilePaths: [
          'C:/Music/Album/01_first.mp3',
          'C:/Music/Album/02_second.mp3',
          'C:/Music/Album/03_third.mp3',
        ],
        positionMs: 4500,
      );

      await service.saveSnapshot(snapshot);
      expect(settingsRepo.setValueCallCount, 3);

      // 同一内容の再保存はスキップされること
      await service.saveSnapshot(snapshot);
      expect(settingsRepo.setValueCallCount, 3);

      // 位置変化時は保存されること
      await service.saveSnapshot(snapshot.copyWith(positionMs: 5000));
      expect(settingsRepo.setValueCallCount, 6);

      final loaded = await service.loadSnapshot();
      expect(loaded, snapshot.copyWith(positionMs: 5000));

      final restored = await service.restoreSnapshot();
      expect(restored, isNotNull);
      expect(restored!.queue.map((t) => t.title).toList(), ['1曲目', '2曲目', '3曲目']);
      expect(restored.initialIndex, 1);
      expect(restored.initialPosition, const Duration(milliseconds: 5000));
    });

    test('パス区切り違い・消滅曲除外・対象曲あり時の全曲フォールバックが動作すること', () async {
      // バックスラッシュやドライブ文字混在でも同一曲として照合でき、存在しない曲は除外されること
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'c:\\Music\\Album\\03_third.mp3',
          queueFilePaths: [
            'C:/Music/Album/deleted_song.mp3',
            'C:\\Music\\Album\\03_third.mp3',
          ],
          positionMs: 15000,
        ),
      );

      final restoredFiltered = await service.restoreSnapshot();
      expect(restoredFiltered, isNotNull);
      expect(restoredFiltered!.queue.map((t) => t.title).toList(), ['3曲目']);
      expect(restoredFiltered.initialIndex, 0);
      expect(restoredFiltered.initialPosition, const Duration(milliseconds: 15000));

      // キュー内が全滅していても対象曲が DB に残っていれば全曲キュー＋該当インデックスへフォールバックすること
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/Album/02_second.mp3',
          queueFilePaths: [
            'C:/Music/Album/missing_1.mp3',
            'C:/Music/Album/missing_2.mp3',
          ],
          positionMs: 3200,
        ),
      );

      final restoredFallback = await service.restoreSnapshot();
      expect(restoredFallback, isNotNull);
      expect(restoredFallback!.queue.length, 3);
      expect(restoredFallback.initialIndex, 1);
      expect(restoredFallback.initialPosition, const Duration(milliseconds: 3200));

      // 対象曲もキューもすべてDBに存在しない場合は null を返すこと
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/Album/completely_gone.mp3',
          queueFilePaths: ['C:/Music/Album/completely_gone.mp3'],
          positionMs: 3000,
        ),
      );
      expect(await service.restoreSnapshot(), isNull);
    });

    test('再生位置が曲長末尾2秒以内または曲長超過なら Duration.zero に丸められること', () async {
      // track2 は durationMs = 10000
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/Album/02_second.mp3',
          queueFilePaths: ['C:/Music/Album/02_second.mp3'],
          positionMs: 7999,
        ),
      );
      expect(
        (await service.restoreSnapshot())!.initialPosition,
        const Duration(milliseconds: 7999),
      );

      // 末尾ちょうど2秒前 (8000ms) -> 0ms に丸められること
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/Album/02_second.mp3',
          queueFilePaths: ['C:/Music/Album/02_second.mp3'],
          positionMs: 8000,
        ),
      );
      expect((await service.restoreSnapshot())!.initialPosition, Duration.zero);

      // 曲長超過 (15000ms) -> 0ms に丸められること
      await service.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/Album/02_second.mp3',
          queueFilePaths: ['C:/Music/Album/02_second.mp3'],
          positionMs: 15000,
        ),
      );
      expect((await service.restoreSnapshot())!.initialPosition, Duration.zero);

      // クリア後は null になること
      await service.clearSnapshot();
      expect(await service.loadSnapshot(), isNull);
      expect(await service.restoreSnapshot(), isNull);
    });
  });

  group('PlaybackController と SettingsNotifier のウィジェット拡張テスト', () {
    late AppDatabase appDatabase;

    setUp(() {
      appDatabase = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: inMemoryDatabasePath,
      );
    });

    tearDown(() async {
      await appDatabase.close();
    });

    test('PlaybackController.restoreQueue とシークコミット通知・ウィジェット設定プロバイダが動作すること', () async {
      const charA = CharacterConfig(
        id: 'char_a',
        name: 'キャラA',
        states: {'run': CharacterStateConfig(frames: ['r1.png'])},
      );
      const charB = CharacterConfig(
        id: 'char_b',
        name: 'キャラB',
        states: {'run': CharacterStateConfig(frames: ['b1.png'])},
      );

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(appDatabase),
          useMockAudioEngineProvider.overrideWithValue(true),
          availableCharactersProvider.overrideWith((ref) async => [charA, charB]),
        ],
      );
      addTearDown(container.dispose);

      // 初期化完了待ち
      await container.read(settingsProvider.future);
      await container.read(availableCharactersProvider.future);

      // 初期状態: widgetCharacterId が null のため selectedCharacterProvider (charA) へフォールバック
      expect(container.read(selectedCharacterProvider)?.id, 'char_a');
      expect(container.read(widgetCharacterProvider)?.id, 'char_a');

      // SettingsNotifier でウィジェット設定を変更
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setWidgetCharacterId('char_b');
      await notifier.setWidgetPlayingMotionKey('on_seek_fast');
      await notifier.setWidgetIdleMotionKey('sleep');
      await notifier.setWidgetAnimationEnabled(false);

      final updatedSettings = container.read(settingsProvider).value!;
      expect(updatedSettings.widgetCharacterId, 'char_b');
      expect(updatedSettings.widgetPlayingMotionKey, 'on_seek_fast');
      expect(updatedSettings.widgetIdleMotionKey, 'sleep');
      expect(updatedSettings.widgetAnimationEnabled, isFalse);
      expect(container.read(widgetCharacterProvider)?.id, 'char_b');

      // 未検出IDの場合は selectedCharacterProvider にフォールバックすること
      await notifier.setWidgetCharacterId('non_existent');
      expect(container.read(widgetCharacterProvider)?.id, 'char_a');

      // null クリアで再び連動に戻ること
      await notifier.setWidgetCharacterId(null);
      expect(container.read(settingsProvider).value!.widgetCharacterId, isNull);

      // PlaybackController の restoreQueue とリスナー通知
      final controller = container.read(playbackControllerProvider);
      final committedPositions = <Duration>[];
      controller.addPositionCommittedListener(committedPositions.add);

      const tracks = [
        Track(
          filePath: 'C:/Music/t1.mp3',
          title: 'T1',
          durationMs: 30000,
        ),
        Track(
          filePath: 'C:/Music/t2.mp3',
          title: 'T2',
          durationMs: 40000,
        ),
      ];
      await controller.restoreQueue(
        tracks,
        initialIndex: 1,
        initialPosition: const Duration(seconds: 12),
      );
      expect(controller.isPlaying, isFalse);
      expect(controller.currentIndex, 1);
      expect(controller.currentPosition, const Duration(seconds: 12));

      await controller.seek(const Duration(seconds: 25));
      expect(committedPositions, [const Duration(seconds: 25)]);

      // persistence provider が取得できること
      expect(
        container.read(playbackPersistenceServiceProvider),
        isA<PlaybackPersistenceService>(),
      );
    });
  });
}
