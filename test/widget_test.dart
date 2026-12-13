import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_audio_player/core/app_constants.dart';
import 'package:simple_audio_player/data/db/app_database.dart';
import 'package:simple_audio_player/data/db/settings_repository.dart';
import 'package:simple_audio_player/data/db/track_repository.dart';
import 'package:simple_audio_player/data/models/character_config.dart';
import 'package:simple_audio_player/data/models/playback_snapshot.dart';
import 'package:simple_audio_player/data/models/track.dart';
import 'package:simple_audio_player/data/services/home_widget_bridge_service.dart';
import 'package:simple_audio_player/data/services/playback_persistence_service.dart';
import 'package:simple_audio_player/main.dart';
import 'package:simple_audio_player/providers/audio_providers.dart';
import 'package:simple_audio_player/providers/runner_animation_controller.dart';
import 'package:simple_audio_player/providers/settings_providers.dart';
import 'package:simple_audio_player/ui/screens/library_view.dart';
import 'package:simple_audio_player/ui/screens/player_view.dart';
import 'package:simple_audio_player/ui/screens/settings_screen.dart';
import 'package:simple_audio_player/ui/widgets/character_background_layer.dart';
import 'package:simple_audio_player/ui/widgets/mini_player.dart';
import 'package:simple_audio_player/ui/widgets/rainbow_waveform_visualizer.dart';
import 'package:simple_audio_player/ui/widgets/runner_seek_bar.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

CharacterConfig _buildTestHornGirlConfig() {
  return const CharacterConfig(
    id: 'horn_girl',
    name: 'ツノっ子ランナー',
    defaultFps: 10,
    basePath: 'assets/characters/horn_girl',
    states: {
      'run': CharacterStateConfig(
        frames: ['run_01.png', 'run_02.png'],
        loop: true,
      ),
      'idle': CharacterStateConfig(
        frames: ['idle_01.png', 'idle_02.png'],
        loop: true,
      ),
    },
    events: {
      'on_track_change': CharacterEventConfig(
        frames: ['jump_01.png', 'jump_02.png'],
        fps: 10,
        returnTo: 'run',
      ),
    },
    background: CharacterBackgroundConfig(
      image: 'bg.png',
      gradientColors: ['#1A1530', '#2A1F4A'],
      accentColor: '#C5B0FF',
      darkOverlayOpacity: 0.50,
      lightOverlayOpacity: 0.62,
    ),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('Phase B レスポンシブUI・新規ウィジェット・設定連動 ウィジェットテスト', () {
    testWidgets('2ペイン(1200x800)・1ペイン2タブ(480x800)・小型スマホ(360x640)でオーバーフローせず遷移できること', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      await trackRepo.upsertTrack(
        const Track(
          filePath: 'C:/Music/test_song.mp3',
          title: 'テストソング',
          artist: 'テスト歌手',
          album: 'テストアルバム',
          durationMs: 180000,
          folderPath: 'C:/Music',
          bitrateKbps: 320,
        ),
      );

      final testChar = _buildTestHornGirlConfig();

      // 1. ワイド画面 (1200x800) -> 2ペイン構成
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith((ref) async => [testChar]),
          ],
          child: const SimpleAudioPlayerApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(LibraryView), findsOneWidget);
      expect(find.byType(PlayerView), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('テストソング'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. ナロー画面 (480x800) -> 1ペイン2タブ（「プレイヤー」初期表示 / 「ライブラリ」）
      tester.view.physicalSize = const Size(480, 800);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('プレイヤー'), findsNWidgets(2)); // AppBarタイトル + NavigationDestination
      expect(find.byType(MiniPlayer), findsNothing);

      // 「ライブラリ」タブへ切り替えて曲を選択
      await tester.tap(find.text('ライブラリ').last);
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('テストソング'));
      await tester.pump(const Duration(milliseconds: 100));

      // ライブラリタブ時は下部 MiniPlayer が表示されること
      expect(find.byType(MiniPlayer), findsOneWidget);

      // MiniPlayer タップでプレイヤータブへ遷移し MiniPlayer が消え、フォーマットバッジが表示されること
      await tester.tap(find.byType(MiniPlayer));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(MiniPlayer), findsNothing);
      expect(find.byType(RunnerSeekBar), findsOneWidget);
      expect(find.text('MP3 320kbps'), findsOneWidget);

      // 3. 小型スマホ縦画面 (360x640) でもオーバーフロー例外が出ないこと
      tester.view.physicalSize = const Size(360, 640);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      // 4. AppBar 右上の歯車アイコンから SettingsScreen へ遷移できること
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RunnerSeekBar の既定72pxサイズ・RainbowWaveformVisualizer・音量UI・設定連動省電力切替が動作すること', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final testChar = _buildTestHornGirlConfig();

      tester.view.physicalSize = const Size(480, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith((ref) async => [testChar]),
          ],
          child: const SimpleAudioPlayerApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final element = tester.element(find.byType(SimpleAudioPlayerApp));
      final container = ProviderScope.containerOf(element);

      // 初期状態: 波形ビジュアライザー・キャラ背景・音量アイコンが表示されること
      // （上段ステータスバッジは廃止されたため表示されないこと）
      expect(find.byType(RainbowWaveformVisualizer), findsOneWidget);
      expect(find.byType(CharacterBackgroundLayer), findsOneWidget);
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      expect(find.textContaining('再生中:'), findsNothing);
      expect(find.textContaining('アニメ:'), findsNothing);

      // RunnerSeekBar 上のキャラ画像が既定サイズ (72.0px) で描画されていること
      final seekBarFinder = find.byType(RunnerSeekBar);
      expect(seekBarFinder, findsOneWidget);
      final seekBarImageFinder = find.descendant(
        of: seekBarFinder,
        matching: find.byType(Image),
      );
      expect(seekBarImageFinder, findsOneWidget);
      final charImageWidget = tester.widget<Image>(seekBarImageFinder);
      expect(charImageWidget.width, AppConstants.defaultCharacterSize);
      expect(charImageWidget.height, AppConstants.defaultCharacterSize);

      // ミュートボタンで音量が 0 になりアイコンが volume_off に変わること
      await tester.tap(find.byIcon(Icons.volume_up_rounded));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
      expect(container.read(playbackControllerProvider).currentVolume, 0.0);

      // 右上歯車ボタンで設定画面へ遷移
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SettingsScreen), findsOneWidget);

      final settingsScrollable = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      // デバッグ：キャラ演出テストを開くと大型ライブプレビューと結果ログが表示されること
      final debugTile = find.text('デバッグ：キャラ演出テスト');
      await tester.scrollUntilVisible(
        debugTile,
        200,
        scrollable: settingsScrollable,
      );
      await tester.tap(debugTile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final mainActiveBeforeDebug =
          container.read(runnerAnimationProvider).activeKey;
      final mainLastEventBeforeDebug =
          container.read(runnerAnimationProvider).lastTriggeredEvent;

      // 独立した _debugController のコマが時間経過で進行すること（10fps = 100ms/frame）
      expect(find.textContaining('コマ: 1/2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.textContaining('コマ: 2/2'), findsOneWidget);

      final jumpBtn = find.text('曲変更ジャンプ');
      await tester.scrollUntilVisible(
        jumpBtn,
        200,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(jumpBtn);
      await tester.pump();
      await tester.tap(jumpBtn);
      await tester.pump();
      expect(find.textContaining('演出「曲変更ジャンプ」を発火'), findsOneWidget);
      // デバッグパネル操作が本画面の runnerAnimationProvider に影響しないこと（独立動作）
      expect(
        container.read(runnerAnimationProvider).activeKey,
        mainActiveBeforeDebug,
      );
      expect(
        container.read(runnerAnimationProvider).lastTriggeredEvent,
        mainLastEventBeforeDebug,
      );

      // 上へスクロールして完全省電力モードスイッチを ON にする
      final powerSwitch = find.widgetWithText(
        SwitchListTile,
        '完全省電力モード（アニメーションOFF）',
      );
      await tester.scrollUntilVisible(
        powerSwitch,
        -250,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(powerSwitch);
      await tester.pump();
      await tester.tap(powerSwitch);
      await tester.pump(const Duration(milliseconds: 100));

      final animAfterOn = container.read(runnerAnimationProvider);
      expect(animAfterOn.powerSavingMode, isTrue);
      expect(animAfterOn.shouldRenderCharacter, isFalse);
      expect(animAfterOn.isTicking, isFalse);

      // 設定画面から戻ると、PlayerView 側で波形が非表示・RunnerSeekBar のキャラ画像が消えること
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(RainbowWaveformVisualizer), findsNothing);
      expect(
        find.descendant(
          of: find.byType(RunnerSeekBar),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(RunnerSeekBar),
          matching: find.byType(Slider),
        ),
        findsOneWidget,
      );
    });

    testWidgets('LibraryView でアルバム詳細へ遷移後に「一覧へ戻る」でスクロール位置が保持されること', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      for (var i = 0; i < 30; i++) {
        final code = i.toString().padLeft(2, '0');
        await trackRepo.upsertTrack(
          Track(
            filePath: 'C:/Music/Album_$code/track_$code.mp3',
            title: 'トラック $code',
            artist: '歌手 $code',
            album: 'アルバム $code',
            durationMs: 180000,
            folderPath: 'C:/Music/Album_$code',
          ),
        );
      }

      tester.view.physicalSize = const Size(480, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith(
              (ref) async => [_buildTestHornGirlConfig()],
            ),
          ],
          child: const SimpleAudioPlayerApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 「ライブラリ」タブ -> 「アルバム」タブへ切替
      await tester.tap(find.text('ライブラリ').last);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('アルバム'));
      await tester.pump(const Duration(milliseconds: 100));

      final albumListScrollable = find
          .descendant(
            of: find.byType(LibraryView),
            matching: find.byType(Scrollable),
          )
          .last;

      // アルバム 18 までスクロールしてタップ
      final targetAlbum = find.text('アルバム 18');
      await tester.scrollUntilVisible(
        targetAlbum,
        200,
        scrollable: albumListScrollable,
      );
      await tester.ensureVisible(targetAlbum);
      await tester.pump();

      final scrollBeforeTap =
          tester.state<ScrollableState>(albumListScrollable).position.pixels;
      expect(scrollBeforeTap, greaterThan(0));

      await tester.tap(targetAlbum);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('トラック 18'), findsOneWidget);

      // 「一覧へ戻る」タップで同じスクロール位置のまま戻ること
      await tester.tap(find.byTooltip('一覧へ戻る'));
      await tester.pump(const Duration(milliseconds: 100));

      final scrollAfterReturn =
          tester.state<ScrollableState>(albumListScrollable).position.pixels;
      expect(scrollAfterReturn, closeTo(scrollBeforeTap, 1.0));
      expect(find.text('アルバム 18'), findsOneWidget);
    });

    testWidgets('RainbowWaveformVisualizer が再生中に色シフト・波形更新をエラーなく行うこと', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: RainbowWaveformVisualizer(
                isPlaying: true,
                volume: 0.85,
                trackSeed: 12345,
                height: 42,
              ),
            ),
          ),
        ),
      );

      final customPaintFinder = find.descendant(
        of: find.byType(RainbowWaveformVisualizer),
        matching: find.byType(CustomPaint),
      );
      expect(customPaintFinder, findsOneWidget);
      final initialPainter = tester.widget<CustomPaint>(customPaintFinder).painter;

      // 再生中に複数フレーム進めても例外が出ず、painter が更新されること
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 200));
      final updatedPainter = tester.widget<CustomPaint>(customPaintFinder).painter;

      expect(tester.takeException(), isNull);
      expect(updatedPainter, isNotNull);
      expect(updatedPainter!.shouldRepaint(initialPainter!), isTrue);
    });

    testWidgets('SettingsScreen の Android向け「バックグラウンド再生の安定化」セクションが安全に描画されること', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith(
              (ref) async => [_buildTestHornGirlConfig()],
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SettingsScreen(
                showAndroidBackgroundSettingsOverride: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('バックグラウンド再生の安定化'),
        250,
        scrollable: scrollable,
      );
      await tester.scrollUntilVisible(
        find.text('制限を解除'),
        250,
        scrollable: scrollable,
      );

      expect(find.text('バックグラウンド再生の安定化'), findsOneWidget);
      expect(find.text('通知権限'), findsOneWidget);
      expect(find.text('バッテリー最適化の除外'), findsOneWidget);
      expect(find.text('許可する'), findsOneWidget);
      expect(find.text('制限を解除'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsScreen のウィジェット設定・2状態プレビュー・記憶状態表示とクリアが動作すること', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      final settingsRepo = SettingsRepository(db);
      await trackRepo.upsertTrack(
        const Track(
          filePath: 'C:/Music/memory_song.mp3',
          title: '記憶テスト曲',
          artist: '歌手M',
          durationMs: 240000,
        ),
      );
      final persistence = PlaybackPersistenceService(settingsRepo, trackRepo);
      await persistence.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/memory_song.mp3',
          queueFilePaths: ['C:/Music/memory_song.mp3'],
          positionMs: 65000,
        ),
      );

      final testChar1 = _buildTestHornGirlConfig();
      const testChar2 = CharacterConfig(
        id: 'pixel_runner',
        name: 'ドットランナー（軽量）',
        defaultFps: 8,
        basePath: 'assets/characters/pixel_runner',
        states: {
          'run': CharacterStateConfig(frames: ['run_01.png', 'run_02.png'], fps: 8),
          'idle': CharacterStateConfig(frames: ['idle_01.png'], fps: 4),
        },
      );

      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith(
              (ref) async => [testChar1, testChar2],
            ),
            homeWidgetBridgeServiceProvider.overrideWithValue(
              HomeWidgetBridgeService(isSupportedOverride: false),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SettingsScreen(
                showAndroidWidgetSettingsOverride: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('ホーム画面ウィジェット（Android）'),
        250,
        scrollable: scrollable,
      );
      await tester.scrollUntilVisible(
        find.text('ウィジェットへ即時同期'),
        250,
        scrollable: scrollable,
      );

      expect(find.text('ホーム画面ウィジェット（Android）'), findsOneWidget);
      expect(find.text('ウィジェットアニメーション'), findsOneWidget);
      expect(find.text('ウィジェット用キャラクター'), findsOneWidget);
      expect(find.text('再生中モーション'), findsOneWidget);
      expect(find.text('休憩・非起動時モーション'), findsOneWidget);
      expect(find.text('再生中'), findsOneWidget);
      expect(find.text('休憩・非起動時'), findsOneWidget);
      expect(find.text('ウィジェットへ即時同期'), findsOneWidget);

      // 既定解決時のプレビュー表示（run と idle）
      expect(find.textContaining('run · 10fps'), findsOneWidget);
      expect(find.textContaining('idle · 10fps'), findsOneWidget);

      // 再生中モーションを「ジャンプ（曲変更）」(on_track_change) へ変更
      final playingDropdown = find.byType(DropdownButton<String?>).at(1);
      await tester.ensureVisible(playingDropdown);
      await tester.pump();
      await tester.tap(playingDropdown);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.textContaining('ジャンプ（曲変更）').last);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('on_track_change · 10fps'), findsOneWidget);

      // ウィジェットへ即時同期ボタンで SnackBar が表示されること
      final syncBtn = find.text('ウィジェットへ即時同期');
      await tester.ensureVisible(syncBtn);
      await tester.pump();
      await tester.tap(syncBtn);
      await tester.pump();
      expect(find.text('ウィジェットへ最新状態を同期しました'), findsOneWidget);

      // 完全省電力モードを ON にすると注記と「静止画」表示に切り替わること
      final powerSwitch = find.widgetWithText(
        SwitchListTile,
        '完全省電力モード（アニメーションOFF）',
      );
      await tester.scrollUntilVisible(
        powerSwitch,
        -250,
        scrollable: scrollable,
      );
      await tester.ensureVisible(powerSwitch);
      await tester.pump();
      await tester.tap(powerSwitch);
      await tester.pump(const Duration(milliseconds: 100));

      await tester.scrollUntilVisible(
        find.text('ウィジェットへ即時同期'),
        250,
        scrollable: scrollable,
      );
      expect(
        find.text('完全省電力モードがONの間は、ウィジェット側も静止画表示になります。'),
        findsOneWidget,
      );
      expect(find.textContaining('on_track_change · 静止画'), findsOneWidget);

      // デバッグパネルを展開して記憶中の前回再生状態確認とクリアボタンを検証
      final debugTile = find.text('デバッグ：キャラ演出テスト');
      await tester.scrollUntilVisible(
        debugTile,
        250,
        scrollable: scrollable,
      );
      await tester.ensureVisible(debugTile);
      await tester.pump();
      await tester.tap(debugTile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.scrollUntilVisible(
        find.text('記憶をクリア'),
        200,
        scrollable: scrollable,
      );
      await tester.ensureVisible(find.text('記憶をクリア'));
      await tester.pump();
      expect(find.text('記憶中の前回再生状態'), findsOneWidget);
      expect(find.textContaining('曲名: 記憶テスト曲'), findsOneWidget);
      expect(find.textContaining('01:05'), findsOneWidget);

      await tester.tap(find.text('記憶をクリア'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('記憶中の前回再生状態はありません'), findsOneWidget);
      expect(await persistence.loadSnapshot(), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('起動時に前回曲・キュー・再生位置が復元され、初回復元時に onTrackChange が誤発火しないこと', (
      WidgetTester tester,
    ) async {
      final db = AppDatabase(
        databaseFactory: databaseFactoryFfiNoIsolate,
        dbPath: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final trackRepo = TrackRepository(db);
      final settingsRepo = SettingsRepository(db);
      const track1 = Track(
        filePath: 'C:/Music/first.mp3',
        title: '最初の曲',
        artist: '歌手1',
        durationMs: 180000,
        folderPath: 'C:/Music',
      );
      const track2 = Track(
        filePath: 'C:/Music/second.mp3',
        title: '前回の続きの曲',
        artist: '歌手2',
        durationMs: 200000,
        folderPath: 'C:/Music',
      );
      await trackRepo.upsertTrack(track1);
      await trackRepo.upsertTrack(track2);

      final persistence = PlaybackPersistenceService(settingsRepo, trackRepo);
      await persistence.saveSnapshot(
        const PlaybackSnapshot(
          trackFilePath: 'C:/Music/second.mp3',
          queueFilePaths: ['C:/Music/first.mp3', 'C:/Music/second.mp3'],
          positionMs: 45000,
        ),
      );

      tester.view.physicalSize = const Size(480, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            useMockAudioEngineProvider.overrideWithValue(true),
            availableCharactersProvider.overrideWith(
              (ref) async => [_buildTestHornGirlConfig()],
            ),
            homeWidgetBridgeServiceProvider.overrideWithValue(
              HomeWidgetBridgeService(isSupportedOverride: false),
            ),
          ],
          child: const SimpleAudioPlayerApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      final element = tester.element(find.byType(SimpleAudioPlayerApp));
      final container = ProviderScope.containerOf(element);
      final engine = container.read(audioEngineProvider);

      // 前回曲・キュー・再生位置が一時停止状態で復元されていること
      expect(engine.currentTrack?.filePath, 'C:/Music/second.mp3');
      expect(engine.queue.length, 2);
      expect(engine.currentPosition, const Duration(milliseconds: 45000));
      expect(engine.isPlaying, isFalse);
      expect(find.text('前回の続きの曲'), findsOneWidget);
      expect(find.text('00:45'), findsOneWidget);

      // 初回復元直後に on_track_change ジャンプ演出が誤発火していないこと
      final animAfterRestore = container.read(runnerAnimationProvider);
      expect(animAfterRestore.activeKey, 'idle');
      expect(animAfterRestore.lastTriggeredEvent, isNull);

      // 復元後の手動曲変更では on_track_change が正常に発火すること
      await container.read(playbackControllerProvider).skipToPrevious();
      await tester.pump(const Duration(milliseconds: 50));
      final animAfterSkip = container.read(runnerAnimationProvider);
      expect(animAfterSkip.activeKey, 'on_track_change');
      expect(tester.takeException(), isNull);
    });
  });
}
