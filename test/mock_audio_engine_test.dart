import 'dart:math';

import 'package:audio_service/audio_service.dart';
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
  });
}
