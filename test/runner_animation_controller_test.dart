import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_audio_player/data/models/character_config.dart';
import 'package:simple_audio_player/providers/runner_animation_controller.dart';

/// 決定的テスト用の固定乱数生成スタブ。
class _SequenceRandom implements Random {
  final List<double> _doubles;
  int _index = 0;

  _SequenceRandom(this._doubles);

  @override
  double nextDouble() {
    if (_doubles.isEmpty) return 0.0;
    final val = _doubles[_index % _doubles.length];
    _index++;
    return val;
  }

  @override
  bool nextBool() => nextDouble() < 0.5;

  @override
  int nextInt(int max) => (nextDouble() * max).floor().clamp(0, max - 1);
}

CharacterConfig _buildFullTestConfig() {
  return const CharacterConfig(
    id: 'test_runner',
    name: 'テストランナー',
    defaultFps: 10,
    basePath: 'assets/characters/horn_girl',
    states: {
      'run': CharacterStateConfig(
        frames: ['run_01.png', 'run_02.png', 'run_03.png'],
        loop: true,
        variants: [
          CharacterVariantConfig(
            id: 'stumble',
            frames: ['stumble_01.png', 'stumble_02.png'],
            fps: 20, // 50ms/frame で検証しやすい値
            chancePerMinute: 60.0, // 1.0/sec (nextDouble < 1.0 で発生)
            cooldownSec: 10,
            loop: false,
            returnTo: 'run',
          ),
        ],
      ),
      'idle': CharacterStateConfig(
        frames: ['idle_01.png', 'idle_02.png'],
        fps: 4,
        loop: true,
        variants: [
          CharacterVariantConfig(
            id: 'sleep',
            frames: ['sleep_01.png', 'sleep_02.png'],
            fps: 2,
            afterIdleSec: 30,
            loop: true,
          ),
        ],
      ),
    },
    events: {
      'on_seek_fast': CharacterEventConfig(
        frames: ['dash_01.png', 'dash_02.png'],
        fps: 16,
      ),
      'on_track_change': CharacterEventConfig(
        frames: ['jump_01.png', 'jump_02.png'],
        fps: 20,
        returnTo: 'run',
      ),
      'on_resume_playing': CharacterEventConfig(
        frames: ['wake_panic_01.png', 'wake_panic_02.png'],
        fps: 12,
        minBackgroundSec: 180,
        chance: 0.5,
        returnTo: 'run',
      ),
      'on_resume_idle': CharacterEventConfig(
        frames: ['yawn_01.png', 'yawn_02.png'],
        fps: 8,
        minBackgroundSec: 300,
        chance: 0.5,
        returnTo: 'idle',
      ),
    },
  );
}

CharacterConfig _buildMinimalRunOnlyConfig() {
  return const CharacterConfig(
    id: 'minimal_run_only',
    name: '最小構成',
    defaultFps: 10,
    basePath: 'assets/characters/pixel_runner',
    states: {
      'run': CharacterStateConfig(
        frames: ['run_01.png', 'run_02.png'],
        loop: true,
      ),
    },
  );
}

void main() {
  group('RunnerAnimationController ステートマシン検証', () {
    test('再生・一時停止で基本状態が遷移し、最小構成では idle 時も run へフォールバックすること', () {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
      );
      addTearDown(controller.dispose);

      // 初期は停止状態 (idle)
      expect(controller.state.baseState, 'idle');
      expect(controller.state.activeKey, 'idle');
      expect(controller.state.currentFps, 4);

      // 再生で run へ遷移
      controller.setPlaying(true);
      expect(controller.state.baseState, 'run');
      expect(controller.state.activeKey, 'run');
      expect(controller.state.currentFps, 10);

      // 最小構成 (run のみ) に差し替えると停止中でも run へフォールバックする
      controller.setPlaying(false);
      controller.setConfig(_buildMinimalRunOnlyConfig());
      expect(controller.state.baseState, 'run');
      expect(controller.state.activeKey, 'run');

      // 未定義イベント発火でも例外なく安全にフォールバックすること
      controller.onSeekFast();
      controller.onTrackChange();
      expect(controller.triggerDebugAnimation('unknown_event'), isFalse);
      expect(controller.state.activeKey, 'run');
    });

    test('イベント発火時の FPS 上書きと終了後の return_to 復帰が動作すること', () {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.99]), // ランダム割り込み抑止
      );
      addTearDown(controller.dispose);

      controller.setPlaying(true);
      expect(controller.state.currentFps, 10);

      // on_track_change (fps: 20 => 50ms/frame, 2フレーム) を発火
      controller.onTrackChange();
      expect(controller.state.activeKind, RunnerLayerKind.event);
      expect(controller.state.activeKey, 'on_track_change');
      expect(controller.state.currentFps, 20);
      expect(controller.state.frameIndex, 0);

      // 50ms で 2コマ目へ
      controller.advanceTime(const Duration(milliseconds: 50));
      expect(controller.state.activeKey, 'on_track_change');
      expect(controller.state.frameIndex, 1);

      // さらに 50ms で演出完了し run (10fps) へ戻る
      controller.advanceTime(const Duration(milliseconds: 50));
      expect(controller.state.activeKind, RunnerLayerKind.baseState);
      expect(controller.state.activeKey, 'run');
      expect(controller.state.currentFps, 10);
      expect(controller.state.frameIndex, 0);
    });

    test('ランダム割り込み発生後の cooldown_sec が守られること', () {
      // 常に 0.0 を返す乱数で、クールダウンでのみ再発火が抑止されることを検証
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.0]),
      );
      addTearDown(controller.dispose);

      controller.setPlaying(true);

      // 1秒経過で確率抽選が走り stumble (20fps, 2フレーム) が発火する
      controller.advanceTime(const Duration(seconds: 1));
      expect(controller.state.activeKind, RunnerLayerKind.variant);
      expect(controller.state.activeKey, 'stumble');
      expect(controller.state.currentFps, 20);

      // 100ms 経過で stumble が完了し run へ戻る
      controller.advanceTime(const Duration(milliseconds: 100));
      expect(controller.state.activeKey, 'run');

      // クールダウン (10秒) 未満の間は random が 0.0 でも再発火しないこと
      for (var i = 0; i < 8; i++) {
        controller.advanceTime(const Duration(seconds: 1));
        expect(controller.state.activeKey, 'run');
      }

      // 累計10秒以上経過後に再び発火すること
      controller.advanceTime(const Duration(seconds: 3));
      expect(controller.state.activeKey, 'stumble');
    });

    test('idle 状態の放置 (after_idle_sec) で sleep へ自動遷移すること', () {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.99]),
      );
      addTearDown(controller.dispose);

      expect(controller.state.baseState, 'idle');

      // 29秒時点ではまだ idle
      controller.advanceTime(const Duration(seconds: 29));
      expect(controller.state.activeKey, 'idle');

      // 30秒到達で sleep (fps: 2, loop: true) へ遷移
      controller.advanceTime(const Duration(seconds: 1));
      expect(controller.state.activeKind, RunnerLayerKind.variant);
      expect(controller.state.activeKey, 'sleep');
      expect(controller.state.currentFps, 2);
      expect(controller.state.loop, isTrue);
    });

    testWidgets('バックグラウンド遷移で Ticker・更新を完全停止し、復帰経過時間で演出判定すること', (
      WidgetTester tester,
    ) async {
      var currentTime = DateTime(2026, 12, 12, 12, 0, 0);
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.2]), // chance 0.5 未満なので条件到達時は発動
        nowProvider: () => currentTime,
      );
      addTearDown(controller.dispose);

      controller.attachTickerProvider(tester);
      controller.setPlaying(true);
      expect(controller.state.isTicking, isTrue);

      // バックグラウンド (paused) へ遷移
      controller.handleLifecycleStateChange(AppLifecycleState.paused);
      expect(controller.state.isBackgroundPaused, isTrue);
      expect(controller.state.isTicking, isFalse);
      expect(controller.state.backgroundEnteredAt, currentTime);

      // バックグラウンド中の advanceTime や操作イベントは無視されること
      final frameBefore = controller.state.frameIndex;
      controller.advanceTime(const Duration(seconds: 5));
      controller.onTrackChange();
      expect(controller.state.frameIndex, frameBefore);
      expect(controller.state.activeKey, 'run');

      // 60秒（min_background_sec=180 未満）で復帰 -> イベント発動せず通常復帰
      currentTime = currentTime.add(const Duration(seconds: 60));
      controller.handleLifecycleStateChange(AppLifecycleState.resumed);
      expect(controller.state.isBackgroundPaused, isFalse);
      expect(controller.state.isTicking, isTrue);
      expect(controller.state.lastResumeElapsed, const Duration(seconds: 60));
      expect(controller.state.activeKey, 'run');

      // 再度バックグラウンドへ入り、200秒（>= 180秒）後に復帰 -> on_resume_playing 発動
      controller.handleLifecycleStateChange(AppLifecycleState.hidden);
      expect(controller.state.isTicking, isFalse);
      currentTime = currentTime.add(const Duration(seconds: 200));
      controller.handleLifecycleStateChange(AppLifecycleState.resumed);
      expect(controller.state.lastResumeElapsed, const Duration(seconds: 200));
      expect(controller.state.activeKey, 'on_resume_playing');
      expect(controller.state.currentFps, 12);

      // 停止中状態で 350秒経過復帰をシミュレート -> on_resume_idle 発動
      controller.setPlaying(false);
      final triggeredIdleResume = controller.simulateBackgroundResume(
        const Duration(seconds: 350),
      );
      expect(triggeredIdleResume, isTrue);
      expect(controller.state.activeKey, 'on_resume_idle');
      expect(controller.state.currentFps, 8);

      controller.detachTickerProvider(tester);
    });

    testWidgets('完全省電力モードで描画・Ticker・イベントが完全停止し、解除で復帰すること', (
      WidgetTester tester,
    ) async {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
      );
      addTearDown(controller.dispose);

      controller.attachTickerProvider(tester);
      controller.setPlaying(true);
      expect(controller.state.shouldRenderCharacter, isTrue);
      expect(controller.state.isTicking, isTrue);

      // 完全省電力モード ON
      controller.setPowerSavingMode(true);
      expect(controller.state.powerSavingMode, isTrue);
      expect(controller.state.shouldRenderCharacter, isFalse);
      expect(controller.state.currentFramePath, isNull);
      expect(controller.state.isTicking, isFalse);

      // 省電力中のイベント・時間経過は無効
      controller.onSeekFast();
      controller.advanceTime(const Duration(seconds: 1));
      expect(controller.state.activeKey, 'run');
      expect(controller.state.frameIndex, 0);

      // 完全省電力モード OFF で再開
      controller.setPowerSavingMode(false);
      expect(controller.state.powerSavingMode, isFalse);
      expect(controller.state.shouldRenderCharacter, isTrue);
      expect(controller.state.currentFramePath, isNotNull);
      expect(controller.state.isTicking, isTrue);

      controller.detachTickerProvider(tester);
    });

    test('onTrackChange 再生中に setPlaying(true) が呼ばれても中断されず、完了後に run へ遷移すること', () {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.99]),
      );
      addTearDown(controller.dispose);

      // 一時停止状態から曲変更イベントが先に発火し、直後に再生開始 (setPlaying(true)) が来るケース
      expect(controller.state.isPlaying, isFalse);
      controller.onTrackChange();
      expect(controller.state.activeKey, 'on_track_change');
      expect(controller.state.frameIndex, 0);

      controller.setPlaying(true);
      // ジャンプ演出が打ち切られず継続していること
      expect(controller.state.isPlaying, isTrue);
      expect(controller.state.activeKey, 'on_track_change');

      // 50ms 経過で2コマ目、さらに 50ms 経過で完了し最新の基本状態 run へ遷移すること
      controller.advanceTime(const Duration(milliseconds: 50));
      expect(controller.state.activeKey, 'on_track_change');
      expect(controller.state.frameIndex, 1);

      controller.advanceTime(const Duration(milliseconds: 50));
      expect(controller.state.activeKind, RunnerLayerKind.baseState);
      expect(controller.state.activeKey, 'run');
    });

    test('複数イベント連続発火時に待機キューへ積まれ（重複抑止・最大3件）、順次再生されること', () {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
        random: _SequenceRandom([0.99]),
      );
      addTearDown(controller.dispose);

      controller.setPlaying(true);

      // 1件目: on_track_change (20fps = 50ms/frame, 2フレーム) を即時再生
      expect(controller.triggerDebugAnimation('on_track_change'), isTrue);
      expect(controller.state.activeKey, 'on_track_change');
      expect(controller.state.pendingQueueKeys, isEmpty);

      // 連続で同一イベントは重複抑止されること
      expect(controller.triggerDebugAnimation('on_track_change'), isTrue);
      expect(controller.state.pendingQueueKeys, isEmpty);

      // 別イベント/バリエーションを連続追加（最大3件まで積める）
      expect(controller.triggerDebugAnimation('stumble'), isTrue);
      expect(controller.triggerDebugAnimation('on_seek_fast'), isTrue);
      expect(controller.triggerDebugAnimation('on_track_change'), isTrue);
      // 4件目は上限(3件)により追加されないこと
      expect(controller.triggerDebugAnimation('stumble'), isTrue);
      expect(
        controller.state.pendingQueueKeys,
        ['stumble', 'on_seek_fast', 'on_track_change'],
      );

      // 100ms 経過で on_track_change 完了 -> 先頭の stumble へ自動遷移
      controller.advanceTime(const Duration(milliseconds: 100));
      expect(controller.state.activeKey, 'stumble');
      expect(controller.state.pendingQueueKeys, ['on_seek_fast', 'on_track_change']);

      // stumble (20fps, 2フレーム = 100ms) 完了 -> on_seek_fast へ遷移
      controller.advanceTime(const Duration(milliseconds: 100));
      expect(controller.state.activeKey, 'on_seek_fast');
      expect(controller.state.pendingQueueKeys, ['on_track_change']);
    });

    testWidgets('setKeepAnimatingWhenUnfocused(true) 時は inactive で停止せず paused/hidden で休止すること', (
      WidgetTester tester,
    ) async {
      final controller = RunnerAnimationController(
        initialConfig: _buildFullTestConfig(),
      );
      addTearDown(controller.dispose);

      controller.attachTickerProvider(tester);
      controller.setPlaying(true);
      controller.setKeepAnimatingWhenUnfocused(true);
      expect(controller.state.isTicking, isTrue);

      // inactive（デスクトップで他ウィンドウ操作中）でも Ticker と更新は継続する
      controller.handleLifecycleStateChange(AppLifecycleState.inactive);
      expect(controller.state.isBackgroundPaused, isFalse);
      expect(controller.state.isTicking, isTrue);

      // paused（最小化・画面オフ）では完全停止する
      controller.handleLifecycleStateChange(AppLifecycleState.paused);
      expect(controller.state.isBackgroundPaused, isTrue);
      expect(controller.state.isTicking, isFalse);

      // resumed で再開し、keepAnimatingWhenUnfocused=false に切り替えると inactive でも停止する
      controller.handleLifecycleStateChange(AppLifecycleState.resumed);
      expect(controller.state.isBackgroundPaused, isFalse);
      expect(controller.state.isTicking, isTrue);

      controller.setKeepAnimatingWhenUnfocused(false);
      controller.handleLifecycleStateChange(AppLifecycleState.inactive);
      expect(controller.state.isBackgroundPaused, isTrue);
      expect(controller.state.isTicking, isFalse);

      controller.detachTickerProvider(tester);
    });
  });
}
