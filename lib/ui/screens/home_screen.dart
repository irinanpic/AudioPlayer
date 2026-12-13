import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/app_constants.dart';
import '../../data/models/app_settings.dart';
import '../../data/models/character_config.dart';
import '../../data/models/track.dart';
import '../../providers/app_bootstrap_provider.dart';
import '../../providers/audio_providers.dart';
import '../../providers/runner_animation_controller.dart';
import '../../providers/settings_providers.dart';
import '../widgets/mini_player.dart';
import 'library_view.dart';
import 'player_view.dart';
import 'settings_screen.dart';

/// レスポンシブ構成（1ペイン／2ペイン）とライフサイクル制御を統括するホーム画面。
///
/// 横幅 840px 以上では左に [LibraryView]、右に [PlayerView] を並べる2ペイン構成となり、
/// 840px 未満では下部 [NavigationBar] の2タブ（プレイヤー / ライブラリ）＋
/// ライブラリ時の下部 [MiniPlayer] による1ペイン構成へ切り替わる。
/// 設定画面は右上の歯車ボタンから遷移する。
class HomeScreen extends ConsumerStatefulWidget {
  /// [HomeScreen] を生成する。
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  int _mobileTabIndex = 0;
  late final RunnerAnimationController _runnerController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _runnerController = ref.read(runnerControllerInstanceProvider);
    // main() 経由でなくても ProviderScope から直接起動した場合に備えて冪等に初期化する
    unawaited(ref.read(appBootstrapProvider).initialize());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _runnerController.attachTickerProvider(this);
      _syncInitialControllerState();
      unawaited(_requestAndroidNotificationPermissionIfNeeded());
    });
  }

  Future<void> _requestAndroidNotificationPermissionIfNeeded() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final status = await Permission.notification.status;
      if (!status.isGranted) {
        await Permission.notification.request();
      }
    } catch (_) {
      // テスト環境等では MissingPluginException 等を無視して安全に継続する
    }
  }

  void _syncInitialControllerState() {
    final settings = ref.read(settingsProvider).value;
    final character = ref.read(selectedCharacterProvider);
    final isPlaying = ref.read(isPlayingProvider).value ?? false;

    if (settings != null) {
      _applySettingsToControllers(settings);
    }
    if (character != null) {
      _runnerController.setConfig(character);
    }
    _runnerController.setPlaying(isPlaying);
  }

  void _applySettingsToControllers(AppSettings settings) {
    _runnerController.setPowerSavingMode(settings.powerSavingMode);
    _runnerController.setKeepAnimatingWhenUnfocused(
      settings.keepAnimatingWhenUnfocused,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final keepUnfocused = ref.read(settingsProvider).value?.keepAnimatingWhenUnfocused ??
        AppSettings.defaultKeepAnimatingWhenUnfocused;

    if (state == AppLifecycleState.inactive && keepUnfocused) {
      // デスクトップ等で非フォーカス時も継続する設定ならフォアグラウンド扱いを維持する
      _runnerController.handleLifecycleStateChange(state);
      return;
    }

    final isForeground = state == AppLifecycleState.resumed;
    ref.read(isAppForegroundProvider.notifier).setForeground(isForeground);
    _runnerController.handleLifecycleStateChange(state);

    if (!isForeground) {
      // paused / hidden / detached および非継続時の inactive で現在再生位置を確実に保存する
      unawaited(ref.read(appBootstrapProvider).saveCurrentPlaybackNow());
    } else {
      // 復帰時にエンジンから現在位置を1回同期し、ウィジェット表示も最新状態へ合わせる
      ref.invalidate(positionProvider);
      unawaited(ref.read(appBootstrapProvider).syncWidgetStateNow());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _runnerController.detachTickerProvider(this);
    super.dispose();
  }

  void _openSettingsPage(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('設定')),
          body: const SettingsScreen(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // キャラクター設定・省電力/非フォーカス設定・再生状態・曲変更をステートマシンへ同期する
    ref.listen<CharacterConfig?>(selectedCharacterProvider, (_, next) {
      _runnerController.setConfig(next);
    });

    ref.listen<AsyncValue<AppSettings>>(settingsProvider, (_, next) {
      final settings = next.value;
      if (settings == null) return;
      _applySettingsToControllers(settings);
    });

    ref.listen<AsyncValue<bool>>(isPlayingProvider, (_, next) {
      final isPlaying = next.value;
      if (isPlaying != null) {
        _runnerController.setPlaying(isPlaying);
      }
    });

    ref.listen<AsyncValue<Track?>>(currentTrackProvider, (previous, next) {
      final prevTrack = previous?.value;
      final nextTrack = next.value;
      if (nextTrack != null && nextTrack.filePath != prevTrack?.filePath) {
        if (ref
            .read(appBootstrapProvider)
            .consumeInitialRestoredTrack(nextTrack.filePath)) {
          return;
        }
        _runnerController.onTrackChange();
      }
    });

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTwoPane =
            constraints.maxWidth >= AppConstants.twoPaneBreakpointWidth;

        if (isTwoPane) {
          return _buildTwoPaneScaffold(context);
        }
        return _buildSinglePaneScaffold(context);
      },
    );
  }

  Widget _buildTwoPaneScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(AppConstants.appTitle),
        actions: [
          IconButton(
            tooltip: '設定',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _openSettingsPage(context),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Row(
        children: [
          Expanded(
            flex: 5,
            child: LibraryView(
              onOpenSettings: () => _openSettingsPage(context),
            ),
          ),
          const VerticalDivider(width: 1),
          const Expanded(
            flex: 4,
            child: PlayerView(),
          ),
        ],
      ),
    );
  }

  Widget _buildSinglePaneScaffold(BuildContext context) {
    final currentTrack = ref.watch(currentTrackProvider).value;
    final isPlaying = ref.watch(isPlayingProvider).value ?? false;
    final playbackController = ref.read(playbackControllerProvider);

    final tabTitle = _mobileTabIndex == 0 ? 'プレイヤー' : 'ライブラリ';

    return Scaffold(
      appBar: AppBar(
        title: Text(tabTitle),
        actions: [
          IconButton(
            tooltip: '設定',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _openSettingsPage(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: IndexedStack(
        index: _mobileTabIndex,
        children: [
          const PlayerView(),
          LibraryView(
            onOpenSettings: () => _openSettingsPage(context),
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_mobileTabIndex == 1)
            MiniPlayer(
              track: currentTrack,
              isPlaying: isPlaying,
              onTogglePlay: playbackController.togglePlayPause,
              onTap: () {
                setState(() {
                  _mobileTabIndex = 0;
                });
              },
            ),
          NavigationBar(
            selectedIndex: _mobileTabIndex,
            onDestinationSelected: (index) {
              setState(() {
                _mobileTabIndex = index;
              });
            },
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.play_circle_outline_rounded),
                selectedIcon: Icon(Icons.play_circle_rounded),
                label: 'プレイヤー',
              ),
              NavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music_rounded),
                label: 'ライブラリ',
              ),
            ],
          ),
        ],
      ),
    );
  }
}
