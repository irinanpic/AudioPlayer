import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models/character_config.dart';

/// アニメーションステートマシンが現在再生しているレイヤー種別。
enum RunnerLayerKind {
  /// 基本状態（`run` / `idle`）
  baseState,

  /// 状態内のランダム割り込み・放置演出（`stumble`, `look_back`, `sleep`, `tea_break` 等）
  variant,

  /// 操作連動・バックグラウンド復帰イベント（`on_seek_fast`, `on_track_change`, `on_resume_*` 等）
  event,
}

/// 完了待ちキューに積まれるアニメーション要求の内部表現。
class _QueuedAnimation {
  final RunnerLayerKind kind;
  final String key;
  final String baseStateKey;
  final CharacterVariantConfig? variant;
  final CharacterEventConfig? eventConfig;

  const _QueuedAnimation.variant({
    required this.key,
    required this.baseStateKey,
    required CharacterVariantConfig this.variant,
  })  : kind = RunnerLayerKind.variant,
        eventConfig = null;

  const _QueuedAnimation.event({
    required this.key,
    required CharacterEventConfig this.eventConfig,
  })  : kind = RunnerLayerKind.event,
        baseStateKey = 'run',
        variant = null;
}

/// キャラクターアニメーションの現在状態を表す不変データクラス。
@immutable
class RunnerAnimationState {
  /// 読み込み済みのキャラクター設定
  final CharacterConfig? config;

  /// 現在の基本状態キー（`run` または `idle`）
  final String baseState;

  /// 現在実際に再生中の状態・バリエーション・イベントのキー
  final String activeKey;

  /// 現在再生中のレイヤー種別
  final RunnerLayerKind activeKind;

  /// 現在のフレームインデックス
  final int frameIndex;

  /// 現在再生中のフレームファイル名リスト
  final List<String> frames;

  /// 現在有効なFPS
  final int currentFps;

  /// 現在の演出をループ再生するかどうか
  final bool loop;

  /// 現在の演出終了後に戻るべき状態キー（任意）
  final String? returnTo;

  /// 音楽が再生中かどうか
  final bool isPlaying;

  /// 完全省電力モード（アニメーション・画像描画を完全停止）かどうか
  final bool powerSavingMode;

  /// ウィンドウ非フォーカス時（`AppLifecycleState.inactive`）もアニメーションを継続するか
  final bool keepAnimatingWhenUnfocused;

  /// アプリがバックグラウンド・非アクティブ状態で休止中かどうか
  final bool isBackgroundPaused;

  /// Ticker が現在稼働中かどうか
  final bool isTicking;

  /// バックグラウンドへ遷移した時刻（復帰後の経過時間算出用）
  final DateTime? backgroundEnteredAt;

  /// 直近のバックグラウンド復帰時に算出された経過時間
  final Duration? lastResumeElapsed;

  /// 直近で発火したイベントまたはバリエーションのキー（デバッグ表示用）
  final String? lastTriggeredEvent;

  /// 完了待ちアニメーションキューに積まれているキー一覧（最大3件）
  final List<String> pendingQueueKeys;

  /// [RunnerAnimationState] を生成する。
  ///
  /// @param config キャラクター設定
  /// @param baseState 現在の基本状態キー
  /// @param activeKey 現在再生中のキー
  /// @param activeKind 現在再生中のレイヤー種別
  /// @param frameIndex 現在のフレームインデックス
  /// @param frames 現在のフレーム配列
  /// @param currentFps 現在のFPS
  /// @param loop ループ有無
  /// @param returnTo 戻り先状態名
  /// @param isPlaying 音楽再生状態
  /// @param powerSavingMode 完全省電力モード状態
  /// @param keepAnimatingWhenUnfocused 非フォーカス時アニメーション継続フラグ
  /// @param isBackgroundPaused バックグラウンド停止状態
  /// @param isTicking Ticker稼働状態
  /// @param backgroundEnteredAt バックグラウンド遷移時刻
  /// @param lastResumeElapsed 直近復帰時の経過時間
  /// @param lastTriggeredEvent 直近発火イベント名
  /// @param pendingQueueKeys 完了待ちアニメーションキューのキー一覧
  const RunnerAnimationState({
    this.config,
    this.baseState = 'idle',
    this.activeKey = 'idle',
    this.activeKind = RunnerLayerKind.baseState,
    this.frameIndex = 0,
    this.frames = const [],
    this.currentFps = 10,
    this.loop = true,
    this.returnTo,
    this.isPlaying = false,
    this.powerSavingMode = false,
    this.keepAnimatingWhenUnfocused = false,
    this.isBackgroundPaused = false,
    this.isTicking = false,
    this.backgroundEnteredAt,
    this.lastResumeElapsed,
    this.lastTriggeredEvent,
    this.pendingQueueKeys = const [],
  });

  /// 現在のフレーム画像パスを解決して返す。
  ///
  /// 完全省電力モード時または設定・フレームが空の場合は `null` を返す。
  ///
  /// @return 解決済み画像パス、または描画不要時は null
  String? get currentFramePath {
    if (powerSavingMode || config == null || frames.isEmpty) {
      return null;
    }
    final safeIndex = frameIndex.clamp(0, frames.length - 1);
    return config!.resolveFramePath(frames[safeIndex]);
  }

  /// 画像のアセット読み込み元種別を取得する。
  ///
  /// @return アセット読み込み元種別（未設定時は null）
  CharacterAssetSource? get assetSource => config?.assetSource;

  /// キャラクターを描画すべきかどうかを返す。
  ///
  /// @return 描画対象がある場合は true
  bool get shouldRenderCharacter => !powerSavingMode && currentFramePath != null;

  /// 一部フィールドを差し替えた新しい [RunnerAnimationState] を生成する。
  ///
  /// @return 更新後の [RunnerAnimationState]
  RunnerAnimationState copyWith({
    CharacterConfig? config,
    bool clearConfig = false,
    String? baseState,
    String? activeKey,
    RunnerLayerKind? activeKind,
    int? frameIndex,
    List<String>? frames,
    int? currentFps,
    bool? loop,
    String? returnTo,
    bool clearReturnTo = false,
    bool? isPlaying,
    bool? powerSavingMode,
    bool? keepAnimatingWhenUnfocused,
    bool? isBackgroundPaused,
    bool? isTicking,
    DateTime? backgroundEnteredAt,
    bool clearBackgroundEnteredAt = false,
    Duration? lastResumeElapsed,
    String? lastTriggeredEvent,
    bool clearLastTriggeredEvent = false,
    List<String>? pendingQueueKeys,
  }) {
    return RunnerAnimationState(
      config: clearConfig ? null : (config ?? this.config),
      baseState: baseState ?? this.baseState,
      activeKey: activeKey ?? this.activeKey,
      activeKind: activeKind ?? this.activeKind,
      frameIndex: frameIndex ?? this.frameIndex,
      frames: frames ?? this.frames,
      currentFps: currentFps ?? this.currentFps,
      loop: loop ?? this.loop,
      returnTo: clearReturnTo ? null : (returnTo ?? this.returnTo),
      isPlaying: isPlaying ?? this.isPlaying,
      powerSavingMode: powerSavingMode ?? this.powerSavingMode,
      keepAnimatingWhenUnfocused:
          keepAnimatingWhenUnfocused ?? this.keepAnimatingWhenUnfocused,
      isBackgroundPaused: isBackgroundPaused ?? this.isBackgroundPaused,
      isTicking: isTicking ?? this.isTicking,
      backgroundEnteredAt: clearBackgroundEnteredAt
          ? null
          : (backgroundEnteredAt ?? this.backgroundEnteredAt),
      lastResumeElapsed: lastResumeElapsed ?? this.lastResumeElapsed,
      lastTriggeredEvent: clearLastTriggeredEvent
          ? null
          : (lastTriggeredEvent ?? this.lastTriggeredEvent),
      pendingQueueKeys: pendingQueueKeys ?? this.pendingQueueKeys,
    );
  }
}

/// `CharacterConfig` に基づくデータ駆動2層アニメーションステートマシン。
///
/// 基本状態（`run`/`idle`）、ランダム割り込み・放置居眠り（`variants`）、
/// 操作連動およびバックグラウンド復帰イベント（`events`）を統合制御する。
/// 非ループ演出再生中は完了待ちキュー（最大3件・連続重複抑止）で演出途切れを防止し、
/// 省電力要件としてバックグラウンド遷移時・完全省電力モード時は `Ticker` 等を停止する。
class RunnerAnimationController extends ChangeNotifier {
  /// 完了待ちキューに積める最大件数
  static const int maxPendingQueueLength = 3;

  final Random _random;
  final DateTime Function() _now;

  RunnerAnimationState _state;
  final List<TickerProvider> _tickerProviders = [];
  TickerProvider? _tickerProvider;
  Ticker? _ticker;
  Duration _lastTickerElapsed = Duration.zero;
  Duration _frameAccumulator = Duration.zero;
  Duration _randomRollAccumulator = Duration.zero;
  Duration _idleElapsed = Duration.zero;
  Duration _activeClock = Duration.zero;
  Duration? _seekFastLastCalledAt;
  final Map<String, Duration> _variantLastTriggeredAt = {};
  final List<_QueuedAnimation> _pendingQueue = [];
  bool _disposed = false;

  /// [RunnerAnimationController] を生成する。
  ///
  /// @param initialConfig 初期キャラクター設定（任意）
  /// @param random 乱数生成器（テスト時の再現性確保用）
  /// @param nowProvider 現在時刻取得関数（テスト時の時刻差し替え用）
  RunnerAnimationController({
    CharacterConfig? initialConfig,
    Random? random,
    DateTime Function()? nowProvider,
  })  : _random = random ?? Random(),
        _now = nowProvider ?? DateTime.now,
        _state = RunnerAnimationState(config: initialConfig) {
    if (initialConfig != null) {
      _enterBaseState('idle', notify: false);
    }
  }

  /// 現在のアニメーション状態を取得する。
  ///
  /// @return 現在の [RunnerAnimationState]
  RunnerAnimationState get state => _state;

  bool get _isPlayingNonLoopOverride =>
      !_state.loop && _state.activeKind != RunnerLayerKind.baseState;

  /// キャラクター設定を更新し、現在の再生状態に合わせて基本状態へ初期化する。
  ///
  /// @param config 新しいキャラクター設定（null の場合は描画なし状態）
  void setConfig(CharacterConfig? config) {
    if (_disposed) return;
    if (_state.config == config) return;

    _variantLastTriggeredAt.clear();
    _pendingQueue.clear();
    _idleElapsed = Duration.zero;
    _frameAccumulator = Duration.zero;
    _randomRollAccumulator = Duration.zero;
    _seekFastLastCalledAt = null;

    _state = _state.copyWith(
      config: config,
      clearConfig: config == null,
      clearLastTriggeredEvent: true,
      pendingQueueKeys: const [],
    );

    if (config == null) {
      _state = _state.copyWith(
        frames: const [],
        frameIndex: 0,
        clearReturnTo: true,
      );
      _syncTickerState();
      notifyListeners();
      return;
    }

    _enterBaseState(_state.isPlaying ? 'run' : 'idle', notify: false);
    _syncTickerState();
    notifyListeners();
  }

  /// 再生状態を更新し、`run` / `idle` の基本状態を遷移させる。
  ///
  /// 非ループ演出（`on_track_change` や `stumble` 等）の再生中は現在演出を中断せず
  /// `isPlaying` のみ更新し、最終フレーム完了後に最新の基本状態へ遷移させる。
  ///
  /// @param isPlaying 再生中の場合は true、一時停止・停止時は false
  void setPlaying(bool isPlaying) {
    if (_disposed) return;
    if (_state.isPlaying == isPlaying) return;

    _idleElapsed = Duration.zero;
    _state = _state.copyWith(isPlaying: isPlaying);

    if (_isPlayingNonLoopOverride) {
      // 再生直後と選曲イベントの競合でジャンプ演出が打ち切られないよう完了まで待つ
      _syncTickerState();
      notifyListeners();
      return;
    }

    _enterBaseState(isPlaying ? 'run' : 'idle', notify: false);
    _syncTickerState();
    notifyListeners();
  }

  /// 完全省電力モード（アニメーションON/OFF）を切り替える。
  ///
  /// 有効時は `Ticker` およびタイマー処理を即座に完全停止し、待機キューも破棄する。
  ///
  /// @param enabled 完全省電力モードを有効にする場合は true
  void setPowerSavingMode(bool enabled) {
    if (_disposed) return;
    if (_state.powerSavingMode == enabled) return;

    _frameAccumulator = Duration.zero;
    _randomRollAccumulator = Duration.zero;
    _idleElapsed = Duration.zero;
    _pendingQueue.clear();

    _state = _state.copyWith(
      powerSavingMode: enabled,
      pendingQueueKeys: const [],
    );
    if (enabled) {
      _stopTicker();
    } else {
      _enterBaseState(_state.isPlaying ? 'run' : 'idle', notify: false);
      _syncTickerState();
    }
    notifyListeners();
  }

  /// デスクトップ等でのウィンドウ非フォーカス時（`inactive`）にアニメーションを継続するか設定する。
  ///
  /// @param enabled `inactive` 中も停止せず継続する場合は true
  void setKeepAnimatingWhenUnfocused(bool enabled) {
    if (_disposed) return;
    if (_state.keepAnimatingWhenUnfocused == enabled) return;

    _state = _state.copyWith(keepAnimatingWhenUnfocused: enabled);
    notifyListeners();
  }

  /// `TickerProvider` を接続し、フォアグラウンド稼働中であれば `Ticker` を開始する。
  ///
  /// 複数のウィジェットが登録された場合も内部で保持し、先に使われていた
  /// プロバイダが破棄された際は残りのプロバイダへ自動的に引き継ぐ。
  ///
  /// @param vsync ウィジェット側の [TickerProvider]
  void attachTickerProvider(TickerProvider vsync) {
    if (_disposed) return;
    if (!_tickerProviders.contains(vsync)) {
      _tickerProviders.add(vsync);
    }
    if (_tickerProvider != null && _ticker != null) {
      _syncTickerState();
      return;
    }

    _disposeTicker();
    _tickerProvider = vsync;
    _ticker = vsync.createTicker(_handleTickerTick);
    _lastTickerElapsed = Duration.zero;
    _syncTickerState();
  }

  /// 接続済みの `TickerProvider` を安全に切り離す。
  ///
  /// @param vsync 切り離す [TickerProvider]
  void detachTickerProvider(TickerProvider vsync) {
    _tickerProviders.remove(vsync);
    if (!identical(_tickerProvider, vsync)) return;

    _disposeTicker();
    _tickerProvider = null;

    if (!_disposed && _tickerProviders.isNotEmpty) {
      final fallback = _tickerProviders.last;
      _tickerProvider = fallback;
      _ticker = fallback.createTicker(_handleTickerTick);
      _lastTickerElapsed = Duration.zero;
      _syncTickerState();
      return;
    }

    if (_state.isTicking) {
      _state = _state.copyWith(isTicking: false);
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  /// アプリライフサイクル状態の変化に応じて省電力停止および復帰判定を行う。
  ///
  /// `keepAnimatingWhenUnfocused` が true の場合は `inactive` で停止しない。
  /// `paused` / `hidden` / `detached`（または非継続時の `inactive`）へ遷移した場合は
  /// `Ticker`・乱数抽選・フレーム進行を完全停止し、遷移時刻のみを記録する。
  /// `resumed` 復帰時は経過時間を算出し、`on_resume_playing` / `on_resume_idle` を判定する。
  ///
  /// @param lifecycleState 新しい [AppLifecycleState]
  void handleLifecycleStateChange(AppLifecycleState lifecycleState) {
    if (_disposed) return;

    switch (lifecycleState) {
      case AppLifecycleState.inactive:
        if (_state.keepAnimatingWhenUnfocused) {
          return;
        }
        _enterBackgroundPaused();
        break;

      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _enterBackgroundPaused();
        break;

      case AppLifecycleState.resumed:
        if (!_state.isBackgroundPaused) return;
        final enteredAt = _state.backgroundEnteredAt;
        final elapsed =
            enteredAt != null ? _now().difference(enteredAt) : Duration.zero;
        final safeElapsed = elapsed.isNegative ? Duration.zero : elapsed;

        _lastTickerElapsed = Duration.zero;
        _frameAccumulator = Duration.zero;
        _randomRollAccumulator = Duration.zero;
        _idleElapsed = Duration.zero;

        _state = _state.copyWith(
          isBackgroundPaused: false,
          clearBackgroundEnteredAt: true,
          lastResumeElapsed: safeElapsed,
        );

        simulateBackgroundResume(safeElapsed);
        _syncTickerState();
        notifyListeners();
        break;
    }
  }

  void _enterBackgroundPaused() {
    if (_state.isBackgroundPaused) return;
    final now = _now();
    _stopTicker();
    _state = _state.copyWith(
      isBackgroundPaused: true,
      backgroundEnteredAt: now,
      isTicking: false,
    );
    notifyListeners();
  }

  /// シークバーの高速ドラッグイベント（`on_seek_fast`）を発火する。
  ///
  /// 未定義または省電力・バックグラウンド停止中の場合は何もしない。
  void onSeekFast() {
    if (_disposed || _state.powerSavingMode || _state.isBackgroundPaused) {
      return;
    }
    final config = _state.config;
    if (config == null) return;

    final eventConfig = config.event('on_seek_fast');
    if (eventConfig == null) return;

    _seekFastLastCalledAt = _activeClock;
    if (_state.activeKind == RunnerLayerKind.event &&
        _state.activeKey == 'on_seek_fast') {
      // 連続高速ドラッグ中は0フレーム目へ戻さず、ダッシュコマを滑らかに継続させる
      return;
    }

    _enqueueOrPlayEvent('on_seek_fast', eventConfig);
  }

  /// 曲送り／曲変更イベント（`on_track_change`）を発火する。
  ///
  /// 未定義または省電力・バックグラウンド停止中の場合は何もしない。
  void onTrackChange() {
    if (_disposed || _state.powerSavingMode || _state.isBackgroundPaused) {
      return;
    }
    final config = _state.config;
    if (config == null) return;

    final eventConfig = config.event('on_track_change');
    if (eventConfig == null) return;

    _enqueueOrPlayEvent('on_track_change', eventConfig);
  }

  /// バックグラウンド復帰時の経過時間を渡して復帰イベント判定を実行する。
  ///
  /// 再生中は `on_resume_playing`、停止・一時停止中は `on_resume_idle` を参照し、
  /// `min_background_sec` と `chance` の条件を満たした場合に演出へ遷移する。
  ///
  /// @param backgroundDuration バックグラウンドに滞在していた経過時間
  /// @param forceTrigger 条件を無視して強制再生する場合 true（デバッグ・テスト用）
  /// @return 復帰イベントが発火（またはキュー追加）された場合は true
  bool simulateBackgroundResume(
    Duration backgroundDuration, {
    bool forceTrigger = false,
  }) {
    if (_disposed || _state.powerSavingMode || _state.isBackgroundPaused) {
      return false;
    }
    final config = _state.config;
    if (config == null) return false;

    final eventKey =
        _state.isPlaying ? 'on_resume_playing' : 'on_resume_idle';
    final eventConfig = config.event(eventKey);
    if (eventConfig == null) return false;

    if (!forceTrigger) {
      final minSec = eventConfig.minBackgroundSec;
      if (minSec != null && backgroundDuration.inSeconds < minSec) {
        return false;
      }
      final chance = eventConfig.chance;
      if (chance != null) {
        if (chance <= 0.0) return false;
        if (chance < 1.0 && _random.nextDouble() >= chance) {
          return false;
        }
      }
    }

    _pendingQueue.clear();
    _enterEvent(eventKey, eventConfig, notify: true);
    return true;
  }

  /// デバッグおよび検証用に任意のイベント／バリエーション／状態を即時発火させる。
  ///
  /// 非ループ演出再生中に別のイベント・バリエーションが指定された場合は待機キューへ追加する。
  /// 指定キーが現在のキャラクター設定に存在しない場合は例外を出さず安全に
  /// 基本状態へフォールバックし、`false` を返す。
  ///
  /// @param animationKey 再生したいキー（例: `stumble`, `sleep`, `on_seek_fast`）
  /// @return 指定キーが見つかり再生またはキュー追加された場合は true
  bool triggerDebugAnimation(String animationKey) {
    if (_disposed || _state.powerSavingMode) return false;
    final config = _state.config;
    if (config == null) return false;

    final eventConfig = config.event(animationKey);
    if (eventConfig != null) {
      _enqueueOrPlayEvent(animationKey, eventConfig);
      return true;
    }

    for (final stateEntry in config.states.entries) {
      for (final variant in stateEntry.value.variants) {
        if (variant.id == animationKey && variant.frames.isNotEmpty) {
          _enqueueOrPlayVariant(variant, baseStateKey: stateEntry.key);
          return true;
        }
      }
    }

    final targetState = config.states[animationKey];
    if (targetState != null && targetState.frames.isNotEmpty) {
      _pendingQueue.clear();
      _enterBaseState(animationKey, notify: true);
      return true;
    }

    // 最小構成パックなどで未定義キーが指定された場合は基本状態へフォールバック
    _pendingQueue.clear();
    _enterBaseState(_state.isPlaying ? 'run' : 'idle', notify: true);
    return false;
  }

  /// 指定された経過時間分だけステートマシンを進める（Tickerおよびテスト用）。
  ///
  /// 完全省電力モード中・バックグラウンド停止中・設定未読込時は一切処理を行わない。
  ///
  /// @param delta 前回更新からの経過時間
  void advanceTime(Duration delta) {
    if (_disposed ||
        delta <= Duration.zero ||
        _state.powerSavingMode ||
        _state.isBackgroundPaused ||
        _state.config == null ||
        _state.frames.isEmpty) {
      return;
    }

    _activeClock += delta;
    var changed = false;

    // 1. 現在再生中フレームの進行と非ループ演出の終了判定
    final fps = _state.currentFps > 0 ? _state.currentFps : 10;
    final frameDuration = Duration(
      microseconds: (1000000 / fps).round().clamp(1, 10000000),
    );
    _frameAccumulator += delta;

    var currentFrameIndex = _state.frameIndex;
    var completedNonLoop = false;

    while (_frameAccumulator >= frameDuration) {
      _frameAccumulator -= frameDuration;
      if (currentFrameIndex + 1 < _state.frames.length) {
        currentFrameIndex += 1;
        changed = true;
      } else {
        final keepDashing = _state.activeKind == RunnerLayerKind.event &&
            _state.activeKey == 'on_seek_fast' &&
            _pendingQueue.isEmpty &&
            _seekFastLastCalledAt != null &&
            (_activeClock - _seekFastLastCalledAt!) <
                const Duration(milliseconds: 200);

        if (keepDashing || _state.loop) {
          if (currentFrameIndex != 0) {
            currentFrameIndex = 0;
            changed = true;
          }
        } else {
          completedNonLoop = true;
          break;
        }
      }
    }

    if (completedNonLoop) {
      _completeNonLoopAnimation();
      changed = true;
    } else if (currentFrameIndex != _state.frameIndex) {
      _state = _state.copyWith(frameIndex: currentFrameIndex);
    }

    // 2. 基本状態滞在中の放置遷移（after_idle_sec）とランダム割り込み（chance_per_minute）
    if (_state.activeKind == RunnerLayerKind.baseState) {
      final config = _state.config!;
      final currentStateConfig = config.states[_state.baseState];
      var triggeredVariant = false;

      if (_state.baseState == 'idle' && currentStateConfig != null) {
        _idleElapsed += delta;
        CharacterVariantConfig? matchedIdleVariant;
        for (final variant in currentStateConfig.variants) {
          if (variant.afterIdleSec != null &&
              variant.frames.isNotEmpty &&
              _idleElapsed.inSeconds >= variant.afterIdleSec!) {
            if (matchedIdleVariant == null ||
                variant.afterIdleSec! > matchedIdleVariant.afterIdleSec!) {
              matchedIdleVariant = variant;
            }
          }
        }
        if (matchedIdleVariant != null) {
          _enterVariant(
            matchedIdleVariant,
            baseStateKey: _state.baseState,
            notify: false,
          );
          triggeredVariant = true;
          changed = true;
        }
      }

      if (!triggeredVariant && currentStateConfig != null) {
        _randomRollAccumulator += delta;
        while (_randomRollAccumulator >= const Duration(seconds: 1)) {
          _randomRollAccumulator -= const Duration(seconds: 1);
          final picked = _pickRandomVariant(currentStateConfig.variants);
          if (picked != null) {
            _randomRollAccumulator = Duration.zero;
            _enterVariant(
              picked,
              baseStateKey: _state.baseState,
              notify: false,
            );
            changed = true;
            break;
          }
        }
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  void _enqueueOrPlayEvent(String key, CharacterEventConfig eventConfig) {
    if (_isPlayingNonLoopOverride) {
      _tryEnqueue(
        _QueuedAnimation.event(key: key, eventConfig: eventConfig),
      );
      return;
    }
    _enterEvent(key, eventConfig, notify: true);
  }

  void _enqueueOrPlayVariant(
    CharacterVariantConfig variant, {
    required String baseStateKey,
  }) {
    if (_isPlayingNonLoopOverride) {
      _tryEnqueue(
        _QueuedAnimation.variant(
          key: variant.id,
          baseStateKey: baseStateKey,
          variant: variant,
        ),
      );
      return;
    }
    _enterVariant(variant, baseStateKey: baseStateKey, notify: true);
  }

  void _tryEnqueue(_QueuedAnimation item) {
    if (_pendingQueue.length >= maxPendingQueueLength) {
      return;
    }
    final lastKey =
        _pendingQueue.isNotEmpty ? _pendingQueue.last.key : _state.activeKey;
    if (lastKey == item.key) {
      return;
    }
    _pendingQueue.add(item);
    _state = _state.copyWith(pendingQueueKeys: _snapshotQueueKeys());
    notifyListeners();
  }

  List<String> _snapshotQueueKeys() =>
      List<String>.unmodifiable(_pendingQueue.map((e) => e.key));

  CharacterVariantConfig? _pickRandomVariant(
    List<CharacterVariantConfig> variants,
  ) {
    for (final variant in variants) {
      final chancePerMin = variant.chancePerMinute;
      if (chancePerMin == null ||
          chancePerMin <= 0 ||
          variant.frames.isEmpty) {
        continue;
      }
      final cooldown = variant.cooldownSec;
      if (cooldown != null && cooldown > 0) {
        final lastTriggered = _variantLastTriggeredAt[variant.id];
        if (lastTriggered != null &&
            (_activeClock - lastTriggered).inSeconds < cooldown) {
          continue;
        }
      }
      final probPerSec = (chancePerMin / 60.0).clamp(0.0, 1.0);
      if (_random.nextDouble() < probPerSec) {
        return variant;
      }
    }
    return null;
  }

  void _completeNonLoopAnimation() {
    if (_pendingQueue.isNotEmpty) {
      final next = _pendingQueue.removeAt(0);
      _state = _state.copyWith(pendingQueueKeys: _snapshotQueueKeys());
      if (next.kind == RunnerLayerKind.event && next.eventConfig != null) {
        _enterEvent(next.key, next.eventConfig!, notify: false);
        return;
      }
      if (next.kind == RunnerLayerKind.variant && next.variant != null) {
        _enterVariant(
          next.variant!,
          baseStateKey: next.baseStateKey,
          notify: false,
        );
        return;
      }
    }

    // 待機キューが空なら現在の再生状態に合わせた基本状態へ遷移する
    final targetKey = _state.isPlaying ? 'run' : 'idle';
    _enterBaseState(targetKey, notify: false);
  }

  void _enterBaseState(String desiredKey, {required bool notify}) {
    final config = _state.config;
    if (config == null) return;

    final resolvedKey = _resolveAvailableBaseStateKey(config, desiredKey);
    final stateConfig = config.stateOrFallback(resolvedKey);
    if (stateConfig == null || stateConfig.frames.isEmpty) {
      _state = _state.copyWith(
        baseState: resolvedKey,
        activeKey: resolvedKey,
        activeKind: RunnerLayerKind.baseState,
        frames: const [],
        frameIndex: 0,
        clearReturnTo: true,
        pendingQueueKeys: _snapshotQueueKeys(),
      );
      if (notify) notifyListeners();
      return;
    }

    _frameAccumulator = Duration.zero;
    _randomRollAccumulator = Duration.zero;

    _state = _state.copyWith(
      baseState: resolvedKey,
      activeKey: resolvedKey,
      activeKind: RunnerLayerKind.baseState,
      frames: stateConfig.frames,
      frameIndex: 0,
      currentFps: config.resolveFps(stateConfig.fps),
      loop: stateConfig.loop,
      clearReturnTo: true,
      pendingQueueKeys: _snapshotQueueKeys(),
    );

    if (notify) {
      notifyListeners();
    }
  }

  void _enterVariant(
    CharacterVariantConfig variant, {
    required String baseStateKey,
    required bool notify,
  }) {
    final config = _state.config;
    if (config == null || variant.frames.isEmpty) return;

    _frameAccumulator = Duration.zero;
    _variantLastTriggeredAt[variant.id] = _activeClock;

    _state = _state.copyWith(
      baseState: _resolveAvailableBaseStateKey(config, baseStateKey),
      activeKey: variant.id,
      activeKind: RunnerLayerKind.variant,
      frames: variant.frames,
      frameIndex: 0,
      currentFps: config.resolveFps(variant.fps),
      loop: variant.loop,
      returnTo: variant.returnTo ?? baseStateKey,
      lastTriggeredEvent: variant.id,
      pendingQueueKeys: _snapshotQueueKeys(),
    );

    if (notify) {
      notifyListeners();
    }
  }

  void _enterEvent(
    String eventKey,
    CharacterEventConfig eventConfig, {
    required bool notify,
  }) {
    final config = _state.config;
    if (config == null || eventConfig.frames.isEmpty) return;

    _frameAccumulator = Duration.zero;
    final defaultReturn = _state.isPlaying ? 'run' : 'idle';

    _state = _state.copyWith(
      activeKey: eventKey,
      activeKind: RunnerLayerKind.event,
      frames: eventConfig.frames,
      frameIndex: 0,
      currentFps: config.resolveFps(eventConfig.fps),
      loop: eventConfig.loop,
      returnTo: eventConfig.returnTo ?? defaultReturn,
      lastTriggeredEvent: eventKey,
      pendingQueueKeys: _snapshotQueueKeys(),
    );

    if (notify) {
      notifyListeners();
    }
  }

  String _resolveAvailableBaseStateKey(CharacterConfig config, String key) {
    final direct = config.states[key];
    if (direct != null && direct.frames.isNotEmpty) {
      return key;
    }
    if (key == 'idle' && config.hasIdleState && config.idleState != null) {
      return 'idle';
    }
    // 最小構成（run のみ）の場合は必ず run へフォールバックする
    return 'run';
  }

  void _handleTickerTick(Duration elapsed) {
    if (_disposed ||
        _state.powerSavingMode ||
        _state.isBackgroundPaused ||
        _state.config == null) {
      return;
    }
    final delta = elapsed - _lastTickerElapsed;
    _lastTickerElapsed = elapsed;
    if (delta > Duration.zero) {
      advanceTime(delta);
    }
  }

  void _syncTickerState() {
    final ticker = _ticker;
    if (ticker == null) return;

    final shouldRun = !_disposed &&
        !_state.powerSavingMode &&
        !_state.isBackgroundPaused &&
        _state.config != null &&
        _state.frames.isNotEmpty;

    if (shouldRun && !ticker.isActive) {
      _lastTickerElapsed = Duration.zero;
      ticker.start();
      _state = _state.copyWith(isTicking: true);
    } else if (!shouldRun && ticker.isActive) {
      ticker.stop();
      _lastTickerElapsed = Duration.zero;
      _state = _state.copyWith(isTicking: false);
    } else if (_state.isTicking != ticker.isActive) {
      _state = _state.copyWith(isTicking: ticker.isActive);
    }
  }

  void _stopTicker() {
    final ticker = _ticker;
    if (ticker != null && ticker.isActive) {
      ticker.stop();
    }
    _lastTickerElapsed = Duration.zero;
    if (_state.isTicking) {
      _state = _state.copyWith(isTicking: false);
    }
  }

  void _disposeTicker() {
    final ticker = _ticker;
    _ticker = null;
    if (ticker != null) {
      ticker.stop();
      ticker.dispose();
    }
    _lastTickerElapsed = Duration.zero;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _disposeTicker();
    _tickerProviders.clear();
    _pendingQueue.clear();
    _tickerProvider = null;
    super.dispose();
  }
}

/// Riverpod 経由で [RunnerAnimationController] インスタンスを提供するプロバイダ。
final runnerControllerInstanceProvider =
    Provider<RunnerAnimationController>((ref) {
  final controller = RunnerAnimationController();
  ref.onDispose(controller.dispose);
  return controller;
});

/// [RunnerAnimationState] を購読・操作するための Riverpod Notifier。
class RunnerAnimationNotifier extends Notifier<RunnerAnimationState> {
  RunnerAnimationController? _listeningController;
  VoidCallback? _listener;

  @override
  RunnerAnimationState build() {
    final controller = ref.watch(runnerControllerInstanceProvider);
    if (!identical(_listeningController, controller)) {
      _detachListener();
      _listeningController = controller;
      _listener = () {
        state = controller.state;
      };
      controller.addListener(_listener!);
      ref.onDispose(_detachListener);
    }
    return controller.state;
  }

  void _detachListener() {
    if (_listeningController != null && _listener != null) {
      _listeningController!.removeListener(_listener!);
    }
    _listeningController = null;
    _listener = null;
  }

  /// 内部の [RunnerAnimationController] を取得する。
  ///
  /// @return [RunnerAnimationController]
  RunnerAnimationController get controller =>
      ref.read(runnerControllerInstanceProvider);
}

/// キャラクターアニメーションの現在状態を配信するプロバイダ。
final runnerAnimationProvider =
    NotifierProvider<RunnerAnimationNotifier, RunnerAnimationState>(
  RunnerAnimationNotifier.new,
);
