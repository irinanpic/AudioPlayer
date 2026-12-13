import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:simple_audio_player/data/models/character_config.dart';
import 'package:simple_audio_player/data/services/character_loader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CharacterConfig および CharacterLoader テスト', () {
    test('同梱パック horn_girl の character.json 読み込みと全フレーム実在検証', () async {
      const loader = CharacterLoader();
      final config = await loader.loadFromAssetDir('assets/characters/horn_girl');

      expect(config, isNotNull);
      expect(config!.id, 'horn_girl');
      expect(config.name, 'ツノっ子ランナー');
      expect(config.defaultFps, 10);
      expect(config.assetSource, CharacterAssetSource.asset);

      // 基本状態
      final run = config.runState;
      expect(run, isNotNull);
      expect(run!.frames.length, 6);
      expect(run.loop, isTrue);
      expect(run.variants.map((v) => v.id), containsAll(['stumble', 'look_back']));

      final idle = config.idleState;
      expect(idle, isNotNull);
      expect(config.hasIdleState, isTrue);
      expect(idle!.frames.length, 2);
      expect(idle.fps, 3);
      expect(idle.variants.map((v) => v.id), containsAll(['sleep', 'tea_break']));

      // イベント定義
      expect(config.event('on_seek_fast')?.fps, 16);
      expect(config.event('on_track_change')?.fps, 10);
      expect(config.event('on_track_change')?.returnTo, 'run');
      expect(config.event('on_resume_playing')?.minBackgroundSec, 180);
      expect(config.event('on_resume_idle')?.minBackgroundSec, 300);

      // 連動背景設定
      expect(config.background, isNotNull);
      expect(config.background?.image, 'bg.png');
      expect(config.background?.gradientColors, isNotEmpty);
      expect(config.background?.accentColor, '#C5B0FF');
      expect(config.background?.darkOverlayOpacity, 0.50);
      expect(config.background?.lightOverlayOpacity, 0.62);
      final bgPath = config.resolveBackgroundImagePath();
      expect(bgPath, 'assets/characters/horn_girl/bg.png');
      expect(await File(bgPath!).exists(), isTrue);

      // 参照されている全画像ファイルが実際にアセットディレクトリに存在すること
      final allFrames = <String>{
        for (final state in config.states.values) ...[
          ...state.frames,
          for (final variant in state.variants) ...variant.frames,
        ],
        for (final ev in config.events.values) ...ev.frames,
      };
      for (final frame in allFrames) {
        final fullAssetPath = config.resolveFramePath(frame);
        expect(
          await File(fullAssetPath).exists(),
          isTrue,
          reason: 'アセットファイルが存在しません: $fullAssetPath',
        );
      }
    });

    test('同梱パック pixel_runner（最小構成）の読み込みと未定義イベントのフォールバック', () async {
      const loader = CharacterLoader();
      final config = await loader.loadFromAssetDir('assets/characters/pixel_runner');

      expect(config, isNotNull);
      expect(config!.id, 'pixel_runner');
      expect(config.defaultFps, 8);
      expect(config.runState?.frames.length, 4);
      expect(config.idleState?.frames.length, 2);
      expect(config.runState?.variants, isEmpty);
      expect(config.events, isEmpty);

      // 未定義イベント・未定義状態は安全に null / run へフォールバックすること
      expect(config.event('on_seek_fast'), isNull);
      expect(config.stateOrFallback('unknown_state'), config.runState);

      // pixel_runner 連動背景確認
      expect(config.background, isNotNull);
      expect(config.background?.image, 'bg.png');
      expect(config.background?.accentColor, '#10D683');
      final bgPath = config.resolveBackgroundImagePath();
      expect(bgPath, 'assets/characters/pixel_runner/bg.png');
      expect(await File(bgPath!).exists(), isTrue);

      for (final state in config.states.values) {
        for (final frame in state.frames) {
          expect(await File(config.resolveFramePath(frame)).exists(), isTrue);
        }
      }
    });

    test('run のみの最小構成 JSON で idleState や FPS フォールバックが機能すること', () {
      const minimalJson = '''
      {
        "id": "ultra_minimal",
        "states": {
          "run": {
            "frames": ["r1.png", "r2.png"]
          }
        }
      }
      ''';

      final config = CharacterConfig.fromJsonString(
        minimalJson,
        basePath: 'assets/characters/ultra_minimal',
      );

      expect(config.id, 'ultra_minimal');
      // name 未指定時は id にフォールバック
      expect(config.name, 'ultra_minimal');
      expect(config.defaultFps, 10);
      expect(config.hasIdleState, isFalse);
      expect(config.idleState, config.runState);
      expect(config.stateOrFallback('idle'), config.runState);
      expect(config.resolveFps(null), 10);
      expect(config.resolveFps(0), 10);
      expect(config.resolveFps(16), 16);
      expect(config.resolveFramePath('r1.png'), 'assets/characters/ultra_minimal/r1.png');
      expect(config.background, isNull);
      expect(config.resolveBackgroundImagePath(), isNull);
    });

    test('CharacterBackgroundConfig の legacy overlay_opacity フォールバックが動作すること', () {
      const legacyJson = '''
      {
        "id": "legacy_bg",
        "states": { "run": { "frames": ["r1.png"] } },
        "background": {
          "gradient_colors": ["#111111", "#222222"],
          "overlay_opacity": 0.42
        }
      }
      ''';

      final config = CharacterConfig.fromJsonString(legacyJson);
      expect(config.background, isNotNull);
      expect(config.background?.darkOverlayOpacity, 0.42);
      expect(config.background?.lightOverlayOpacity, 0.42);
      expect(config.resolveBackgroundImagePath(), isNull);
    });

    test('外部ディレクトリから CharacterLoader.loadFromDirectory で読み込めること', () async {
      final tempDir = await Directory.systemTemp.createTemp('char_loader_test_');
      try {
        final packDir = Directory(p.join(tempDir.path, 'custom_bot'));
        await packDir.create(recursive: true);
        await File(p.join(packDir.path, 'character.json')).writeAsString('''
        {
          "id": "custom_bot",
          "name": "カスタムロボ",
          "default_fps": 12,
          "states": {
            "run": { "frames": ["run_01.png"] }
          }
        }
        ''');

        const loader = CharacterLoader();
        final loaded = await loader.loadFromDirectory(tempDir.path);
        expect(loaded.length, 1);
        expect(loaded.first.id, 'custom_bot');
        expect(loaded.first.assetSource, CharacterAssetSource.file);
        expect(
          loaded.first.resolveFramePath('run_01.png'),
          p.join(packDir.path, 'run_01.png'),
        );
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
