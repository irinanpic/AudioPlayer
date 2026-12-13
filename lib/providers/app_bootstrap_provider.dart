import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/path_normalizer.dart';
import '../data/engines/audio_engine.dart';
import '../data/models/app_settings.dart';
import '../data/models/character_config.dart';
import '../data/models/playback_snapshot.dart';
import '../data/services/home_widget_bridge_service.dart';
import 'audio_providers.dart';
import 'settings_providers.dart';

/// アプリ起動時の設定適用・前回再生状態復元・ウィジェット同期・ヘッドレス操作を統括するコーディネーター。
///
/// フレーム描画（`addPostFrameCallback`）に依存せず、`main()` 直後から安全に動作する。
/// 複数回 [initialize] が呼ばれても冪等に単一の初期化処理へ合流する。
class AppBootstrapCoordinator {
  final Ref _ref;

  Future<void>? _initializeFuture;
  Future<void> _widgetActionQueue = Future<void>.value();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  void Function(Duration position)? _positionCommittedListener;
  PlaybackController? _listeningController;

  String? _restoredInitialTrackPath;
  bool _isRestoringQueue = false;
  bool _canSyncFromListeners = false;
  bool _disposed = false;

  /// [AppBootstrapCoordinator] を生成する。
  ///
  /// @param ref Riverpod プロバイダー参照
  AppBootstrapCoordinator(this._ref);

  /// 初期化およびリスナーからのウィジェット同期が有効化済みかどうかを返す。
  bool get isReadyForListenerSync => _canSyncFromListeners && !_disposed;

  /// 初回ブートストラップ処理（設定反映・前回曲復元・ストリーム購読・保留ウィジェット操作回収）を実行する。
  ///
  /// 既に初期化中または初期化済みの場合は同じ [Future] を返し、二重実行を防ぐ。
  ///
  /// @return 初期化完了Future
  Future<void> initialize() {
    if (_disposed) return Future<void>.value();
    return _initializeFuture ??= _runInitialize();
  }

  Future<void> _runInitialize() async {
    try {
      final settings = await _ref.read(settingsProvider.future);
      if (_disposed) return;

      final playback = _ref.read(playbackControllerProvider);
      final engine = _ref.read(audioEngineProvider);

      // 1. 保存された再生モード・音量をエンジンへ初期適用
      await playback.setPlayMode(settings.playMode);
      await playback.setVolume(settings.volume);
      if (_disposed) return;

      // 2. エンジンが空の場合のみ前回再生スナップショットを一時停止状態のまま復元
      if (engine.currentTrack == null && engine.queue.isEmpty) {
        await _restoreSavedQueueIfNeeded();
      }
      if (_disposed) return;

      // 3. エンジン・コントローラの各変化を購読し、永続化とウィジェット同期を行う
      _attachEngineSubscriptions(engine, playback);

      // 4. ウィジェットからの操作ハンドラを登録
      final bridge = _ref.read(homeWidgetBridgeServiceProvider);
      bridge.setActionHandler(_enqueueWidgetAction);

      _canSyncFromListeners = true;

      // 5. ヘッドレス起動時の保留ウィジェット操作があれば回収して実行し、完了通知を送る
      final pendingAction = await bridge.getPendingWidgetAction();
      if (_disposed) return;

      if (pendingAction != null) {
        await _enqueueWidgetAction(pendingAction);
        if (_disposed) return;
        await syncWidgetStateNow();
        await bridge.ackWidgetAction();
      } else {
        await syncWidgetStateNow();
      }
    } catch (error) {
      // 初期化途中で失敗してもアプリ本体の起動は継続させる
      debugPrint('ブートストラップ初期化中にエラーが発生しました: $error');
    }
  }

  Future<bool> _restoreSavedQueueIfNeeded() async {
    if (_disposed) return false;
    final engine = _ref.read(audioEngineProvider);
    if (engine.currentTrack != null || engine.queue.isNotEmpty) {
      return false;
    }

    final persistence = _ref.read(playbackPersistenceServiceProvider);
    final restored = await persistence.restoreSnapshot();
    if (_disposed || restored == null || restored.queue.isEmpty) {
      return false;
    }

    // 非同期読込の間にユーザー操作等でキューが設定された場合は上書きしない
    if (engine.currentTrack != null || engine.queue.isNotEmpty) {
      return false;
    }

    final playback = _ref.read(playbackControllerProvider);
    final targetIndex = restored.initialIndex.clamp(0, restored.queue.length - 1);
    _restoredInitialTrackPath = restored.queue[targetIndex].filePath;

    _isRestoringQueue = true;
    try {
      await playback.restoreQueue(
        restored.queue,
        initialIndex: targetIndex,
        initialPosition: restored.initialPosition,
      );
    } finally {
      _isRestoringQueue = false;
    }
    return true;
  }

  void _attachEngineSubscriptions(
    AudioEngine engine,
    PlaybackController playback,
  ) {
    if (_subscriptions.isNotEmpty || _disposed) return;

    _subscriptions.add(
      engine.currentTrackStream.listen((_) {
        if (_disposed || _isRestoringQueue) return;
        unawaited(_saveAndSyncWidget());
      }),
    );

    _subscriptions.add(
      engine.queueStream.listen((_) {
        if (_disposed || _isRestoringQueue) return;
        unawaited(_saveAndSyncWidget());
      }),
    );

    _subscriptions.add(
      engine.isPlayingStream.listen((isPlaying) {
        if (_disposed || _isRestoringQueue) return;
        if (!isPlaying) {
          unawaited(saveCurrentPlaybackNow());
        }
        unawaited(syncWidgetStateNow());
      }),
    );

    _listeningController = playback;
    _positionCommittedListener = (Duration position) {
      if (_disposed || _isRestoringQueue) return;
      unawaited(
        _saveAndSyncWidget(positionOverride: position),
      );
    };
    playback.addPositionCommittedListener(_positionCommittedListener!);
  }

  Future<void> _saveAndSyncWidget({Duration? positionOverride}) async {
    await saveCurrentPlaybackNow(positionOverride: positionOverride);
    await syncWidgetStateNow();
  }

  /// 初回復元直後のトラックパスと一致する場合に限り、1回だけ消費して `true` を返す。
  ///
  /// [HomeScreen] が `currentTrackProvider` の初回通知を受け取った際、
  /// 前回曲復元を「曲変更操作」と誤判定して `onTrackChange` ジャンプ演出を発火させないために使用する。
  ///
  /// @param filePath 通知された楽曲ファイルパス
  /// @return 初回復元トラックとして消費された場合 true
  bool consumeInitialRestoredTrack(String? filePath) {
    final target = _restoredInitialTrackPath;
    if (target == null || filePath == null || filePath.isEmpty) {
      return false;
    }
    if (_compareKey(target) == _compareKey(filePath)) {
      _restoredInitialTrackPath = null;
      return true;
    }
    return false;
  }

  /// 現在の再生状態（曲・キュー・再生位置）を即時永続化する。
  ///
  /// アプリのライフサイクル休止時（`paused` / `hidden` / `detached` 等）や
  /// 曲変更・一時停止・シーク確定時に呼び出す。
  ///
  /// @param positionOverride 明示的に保存したい再生位置（省略時はエンジンの現在位置）
  /// @return 保存完了Future
  Future<void> saveCurrentPlaybackNow({Duration? positionOverride}) async {
    if (_disposed) return;
    final engine = _ref.read(audioEngineProvider);
    final currentTrack = engine.currentTrack;
    if (currentTrack == null) return;

    final pos = positionOverride ?? engine.currentPosition;
    final persistence = _ref.read(playbackPersistenceServiceProvider);
    await persistence.saveSnapshot(
      PlaybackSnapshot(
        trackFilePath: currentTrack.filePath,
        queueFilePaths: engine.queue.map((t) => t.filePath).toList(),
        positionMs: pos.inMilliseconds < 0 ? 0 : pos.inMilliseconds,
      ),
    );
  }

  /// 現在の再生状態・設定・ウィジェット用キャラクター情報を Android ウィジェットへ即時同期する。
  ///
  /// @return 同期完了Future
  Future<void> syncWidgetStateNow() async {
    if (_disposed) return;
    final engine = _ref.read(audioEngineProvider);
    final settings = _ref.read(settingsProvider).value ?? const AppSettings();
    final character = _ref.read(widgetCharacterProvider);
    final bridge = _ref.read(homeWidgetBridgeServiceProvider);

    await bridge.syncWidgetState(
      isPlaying: engine.isPlaying,
      currentTrack: engine.currentTrack,
      settings: settings,
      character: character,
    );
  }

  Future<void> _enqueueWidgetAction(String action) {
    if (_disposed) return Future<void>.value();
    final task = _widgetActionQueue.then((_) => _executeWidgetAction(action));
    _widgetActionQueue = task.catchError((_) {});
    return task;
  }

  Future<void> _executeWidgetAction(String action) async {
    if (_disposed) return;
    final playback = _ref.read(playbackControllerProvider);

    switch (action) {
      case 'play_pause':
        if (playback.isPlaying) {
          await playback.pause();
        } else {
          if (playback.currentTrack == null && playback.queue.isEmpty) {
            await _restoreSavedQueueIfNeeded();
          }
          if (!_disposed &&
              (playback.queue.isNotEmpty || playback.currentTrack != null)) {
            await playback.play();
          }
        }
        break;

      case 'next':
        if (playback.currentTrack == null && playback.queue.isEmpty) {
          await _restoreSavedQueueIfNeeded();
        }
        if (!_disposed && playback.queue.isNotEmpty) {
          await playback.skipToNext();
          if (!_disposed && !playback.isPlaying) {
            await playback.play();
          }
          if (_restoredInitialTrackPath != null) {
            // 画面未起動の状態で曲送りされた場合は、後続UI初回表示時に誤ジャンプさせない
            _restoredInitialTrackPath = playback.currentTrack?.filePath;
          }
        }
        break;

      case 'previous':
        if (playback.currentTrack == null && playback.queue.isEmpty) {
          await _restoreSavedQueueIfNeeded();
        }
        if (!_disposed && playback.queue.isNotEmpty) {
          await playback.skipToPrevious();
          if (!_disposed && !playback.isPlaying) {
            await playback.play();
          }
          if (_restoredInitialTrackPath != null) {
            _restoredInitialTrackPath = playback.currentTrack?.filePath;
          }
        }
        break;
    }

    if (_disposed) return;
    await saveCurrentPlaybackNow();
    await syncWidgetStateNow();
  }

  String _compareKey(String rawPath) {
    final normalized = PathNormalizer.normalizeForComparison(rawPath);
    return (!kIsWeb && Platform.isWindows)
        ? normalized.toLowerCase()
        : normalized;
  }

  /// 保持しているストリーム購読やリスナーをすべて解放する。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _canSyncFromListeners = false;

    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();

    if (_listeningController != null && _positionCommittedListener != null) {
      _listeningController!.removePositionCommittedListener(
        _positionCommittedListener!,
      );
    }
    _listeningController = null;
    _positionCommittedListener = null;

    try {
      _ref.read(homeWidgetBridgeServiceProvider).setActionHandler(null);
    } catch (_) {}
  }
}

/// アプリ全体のブートストラップ（復元・同期・ウィジェット操作連携）を管理するプロバイダー。
final appBootstrapProvider = Provider<AppBootstrapCoordinator>((ref) {
  final coordinator = AppBootstrapCoordinator(ref);

  ref.listen<AsyncValue<AppSettings>>(settingsProvider, (_, next) {
    if (next.value != null && coordinator.isReadyForListenerSync) {
      unawaited(coordinator.syncWidgetStateNow());
    }
  });

  ref.listen<CharacterConfig?>(widgetCharacterProvider, (_, _) {
    if (coordinator.isReadyForListenerSync) {
      unawaited(coordinator.syncWidgetStateNow());
    }
  });

  ref.onDispose(coordinator.dispose);
  return coordinator;
});
