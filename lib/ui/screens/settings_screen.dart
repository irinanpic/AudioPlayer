import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../../core/app_constants.dart';
import '../../core/path_normalizer.dart';
import '../../data/models/app_settings.dart';
import '../../data/models/character_config.dart';
import '../../data/models/playback_snapshot.dart';
import '../../providers/app_bootstrap_provider.dart';
import '../../providers/library_providers.dart';
import '../../providers/runner_animation_controller.dart';
import '../../providers/settings_providers.dart';
import '../widgets/character_background_layer.dart';
import '../widgets/runner_seek_bar.dart';
import 'player_view.dart';
import 'playlist_dialogs.dart';

/// 複数音楽フォルダ管理・キャラクター選択・サイズ調整・省電力/演出設定・
/// Android ウィジェット設定・M3U8入出力・大型デバッグパネルを備えた設定画面。
class SettingsScreen extends ConsumerStatefulWidget {
  /// テスト用にAndroid向けバックグラウンド再生安定化セクションの表示を切り替える上書きフラグ
  final bool? showAndroidBackgroundSettingsOverride;

  /// テスト用にAndroid向けホーム画面ウィジェット設定セクションの表示を切り替える上書きフラグ
  final bool? showAndroidWidgetSettingsOverride;

  /// [SettingsScreen] を生成する。
  ///
  /// @param showAndroidBackgroundSettingsOverride テスト用の背景再生安定化表示フラグ（省略時はAndroidのみ表示）
  /// @param showAndroidWidgetSettingsOverride テスト用のウィジェット設定表示フラグ（省略時はAndroidのみ表示）
  const SettingsScreen({
    super.key,
    this.showAndroidBackgroundSettingsOverride,
    this.showAndroidWidgetSettingsOverride,
  });

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen>
    with WidgetsBindingObserver {
  PermissionStatus? _notificationStatus;
  PermissionStatus? _batteryOptStatus;
  bool _permissionCheckUnavailable = false;

  bool get _showAndroidBackgroundSection =>
      widget.showAndroidBackgroundSettingsOverride ??
      (!kIsWeb && Platform.isAndroid);

  bool get _showAndroidWidgetSection =>
      widget.showAndroidWidgetSettingsOverride ??
      (!kIsWeb && Platform.isAndroid);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_showAndroidBackgroundSection) {
      unawaited(_refreshAndroidBackgroundStatuses());
    }
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showAndroidBackgroundSettingsOverride !=
            widget.showAndroidBackgroundSettingsOverride &&
        _showAndroidBackgroundSection) {
      unawaited(_refreshAndroidBackgroundStatuses());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _showAndroidBackgroundSection) {
      unawaited(_refreshAndroidBackgroundStatuses());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refreshAndroidBackgroundStatuses() async {
    if (!_showAndroidBackgroundSection) return;
    try {
      final notif = await Permission.notification.status;
      final battery = await Permission.ignoreBatteryOptimizations.status;
      if (!mounted) return;
      setState(() {
        _notificationStatus = notif;
        _batteryOptStatus = battery;
        _permissionCheckUnavailable = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _notificationStatus = null;
        _batteryOptStatus = null;
        _permissionCheckUnavailable = true;
      });
    }
  }

  Future<void> _requestNotificationPermission() async {
    try {
      final result = await Permission.notification.request();
      if (result.isPermanentlyDenied) {
        await openAppSettings();
      }
    } catch (_) {
      // テスト環境等ではプラットフォーム例外を安全に無視する
    }
    await _refreshAndroidBackgroundStatuses();
  }

  Future<void> _requestBatteryOptimizationExemption() async {
    try {
      final result = await Permission.ignoreBatteryOptimizations.request();
      if (!result.isGranted) {
        await openAppSettings();
      }
    } catch (_) {
      // テスト環境等ではプラットフォーム例外を安全に無視する
    }
    await _refreshAndroidBackgroundStatuses();
  }

  String _notificationStatusLabel() {
    if (_permissionCheckUnavailable || _notificationStatus == null) {
      return '確認不可';
    }
    return _notificationStatus!.isGranted ? '許可済み' : '未許可';
  }

  String _batteryStatusLabel() {
    if (_permissionCheckUnavailable || _batteryOptStatus == null) {
      return '確認不可';
    }
    return _batteryOptStatus!.isGranted ? '制限なし' : '最適化中';
  }

  Widget _buildAndroidBackgroundSection(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final notifGranted = _notificationStatus?.isGranted == true;
    final batteryGranted = _batteryOptStatus?.isGranted == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeader(title: 'バックグラウンド再生の安定化'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: Icon(
                  notifGranted
                      ? Icons.notifications_active_outlined
                      : Icons.notifications_off_outlined,
                ),
                title: const Text('通知権限'),
                subtitle: Text('状態: ${_notificationStatusLabel()}'),
                trailing: notifGranted
                    ? Icon(
                        Icons.check_circle_rounded,
                        color: colorScheme.primary,
                      )
                    : FilledButton.tonal(
                        onPressed: _requestNotificationPermission,
                        child: const Text('許可する'),
                      ),
              ),
              const Divider(),
              ListTile(
                leading: Icon(
                  batteryGranted
                      ? Icons.battery_charging_full_rounded
                      : Icons.battery_alert_outlined,
                ),
                title: const Text('バッテリー最適化の除外'),
                subtitle: Text('状態: ${_batteryStatusLabel()}'),
                trailing: batteryGranted
                    ? Icon(
                        Icons.check_circle_rounded,
                        color: colorScheme.primary,
                      )
                    : FilledButton.tonal(
                        onPressed: _requestBatteryOptimizationExemption,
                        child: const Text('制限を解除'),
                      ),
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Text(
                  '端末の省電力制御によって画面オフ中の再生が停止する場合は、'
                  '通知権限を許可し、バッテリー設定を「制限なし」にすることを推奨します。',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
  Future<void> _addMusicFolder() async {
    await _ensureAndroidStoragePermission();
    final pickedUri = await FilePicker.pickDirectory(
      dialogTitle: '音楽フォルダを追加',
    );
    final resolvedPath = _resolveDirectoryUri(pickedUri);
    if (resolvedPath == null || resolvedPath.isEmpty) return;

    final added =
        await ref.read(settingsProvider.notifier).addMusicFolder(resolvedPath);
    if (!mounted) return;
    if (!added) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('このフォルダは既に追加されています')),
      );
      return;
    }
    await _runScan(forceRescan: false);
  }

  Future<void> _removeMusicFolder(String path) async {
    await ref.read(settingsProvider.notifier).removeMusicFolder(path);
    if (!mounted) return;
    await _runScan(forceRescan: false);
  }

  Future<void> _pickCustomCharacterFolder() async {
    await _ensureAndroidStoragePermission();
    final pickedUri = await FilePicker.pickDirectory(
      dialogTitle: '外部キャラクターパックフォルダを選択',
    );
    final resolvedPath = _resolveDirectoryUri(pickedUri);
    if (resolvedPath == null || resolvedPath.isEmpty) return;

    await ref
        .read(settingsProvider.notifier)
        .setCustomCharacterDirectory(resolvedPath);
    ref.invalidate(availableCharactersProvider);
  }

  String? _resolveDirectoryUri(Uri? uri) {
    if (uri == null) return null;
    if (uri.scheme == 'file') {
      return uri.toFilePath();
    }
    // Android SAF の tree URI (primary:Music 等) をローカルストレージパスへ変換
    final raw = Uri.decodeFull(uri.toString());
    final match = RegExp(r'primary:(.+)$').firstMatch(raw);
    if (match != null) {
      return '/storage/emulated/0/${match.group(1)}';
    }
    return uri.path.isNotEmpty ? uri.path : null;
  }

  Future<void> _ensureAndroidStoragePermission() async {
    if (kIsWeb || !Platform.isAndroid) return;
    final audioStatus = await Permission.audio.status;
    if (!audioStatus.isGranted) {
      await Permission.audio.request();
    }
    final storageStatus = await Permission.storage.status;
    if (!storageStatus.isGranted) {
      await Permission.storage.request();
    }
  }

  Future<void> _runScan({required bool forceRescan}) async {
    try {
      final tracks = await ref
          .read(tracksProvider.notifier)
          .scanLibrary(forceRescan: forceRescan);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('スキャン完了: ${tracks.length} 曲を登録しました')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('スキャンに失敗しました: $e')),
        );
      }
    }
  }

  String _formatScaleLabel(double size) {
    final scale = size / 48.0;
    final scaleStr = scale
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
    return '${size.round()}px ($scaleStr倍)';
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final charactersAsync = ref.watch(availableCharactersProvider);
    final selectedCharacter = ref.watch(selectedCharacterProvider);
    final widgetCharacter = ref.watch(widgetCharacterProvider);
    final scanProgress = ref.watch(scanProgressProvider);
    final playlists = ref.watch(playlistsProvider).value ?? const [];
    final folders = settings.musicFolderPaths;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const _SectionHeader(title: '楽曲ライブラリ（複数フォルダ対応）'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.create_new_folder_outlined),
                title: const Text('登録済み音楽フォルダ'),
                subtitle: Text(
                  folders.isEmpty
                      ? '未登録（「フォルダを追加」から選択してください）'
                      : '${folders.length}件のフォルダをスキャン対象にしています',
                ),
                trailing: FilledButton.tonalIcon(
                  onPressed: scanProgress.isScanning ? null : _addMusicFolder,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('フォルダを追加'),
                ),
              ),
              if (folders.isNotEmpty) ...[
                const Divider(),
                for (var i = 0; i < folders.length; i++) ...[
                  if (i > 0) const Divider(),
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(
                      p.basename(folders[i]).isNotEmpty
                          ? p.basename(folders[i])
                          : folders[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      folders[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: 'このフォルダを削除',
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: scanProgress.isScanning
                          ? null
                          : () => _removeMusicFolder(folders[i]),
                    ),
                  ),
                ],
              ],
              const Divider(),
              ListTile(
                leading: const Icon(Icons.sync_rounded),
                title: const Text('ライブラリ再スキャン'),
                subtitle: Text(
                  scanProgress.isScanning
                      ? 'スキャン中: ${scanProgress.processed} / ${scanProgress.total}'
                      : '差分キャッシュを利用して全登録フォルダを高速更新します',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      onPressed: (scanProgress.isScanning || folders.isEmpty)
                          ? null
                          : () => _runScan(forceRescan: false),
                      child: const Text('すべて更新'),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: (scanProgress.isScanning || folders.isEmpty)
                          ? null
                          : () => _runScan(forceRescan: true),
                      child: const Text('完全再解析'),
                    ),
                  ],
                ),
              ),
              if (scanProgress.isScanning)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: LinearProgressIndicator(
                    value: scanProgress.progressRatio,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SectionHeader(title: '外観・省電力・演出設定'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.battery_saver_rounded),
                title: const Text('完全省電力モード（アニメーションOFF）'),
                subtitle: const Text(
                  'ONにするとシークバーキャラ・波形・背景演出およびタイマーを完全停止します',
                ),
                value: settings.powerSavingMode,
                onChanged: (value) {
                  ref
                      .read(settingsProvider.notifier)
                      .setPowerSavingMode(value);
                },
              ),
              const Divider(),
              SwitchListTile(
                secondary: const Icon(Icons.desktop_windows_outlined),
                title: const Text('非フォーカス時もアニメーション継続'),
                subtitle: const Text(
                  '他のウィンドウを操作中でもキャラや波形を止めずに動かします（最小化時は停止）',
                ),
                value: settings.keepAnimatingWhenUnfocused,
                onChanged: (value) {
                  ref
                      .read(settingsProvider.notifier)
                      .setKeepAnimatingWhenUnfocused(value);
                },
              ),
              const Divider(),
              SwitchListTile(
                secondary: const Icon(Icons.graphic_eq_rounded),
                title: const Text('カラフル波形ビジュアライザー'),
                subtitle: const Text('プレイヤー画面に虹色グラデーション波形を表示します'),
                value: settings.showWaveformVisualizer,
                onChanged: (value) {
                  ref
                      .read(settingsProvider.notifier)
                      .setShowWaveformVisualizer(value);
                },
              ),
              const Divider(),
              SwitchListTile(
                secondary: const Icon(Icons.wallpaper_rounded),
                title: const Text('キャラクター連動背景'),
                subtitle: const Text('選択中のキャラクターに合わせた背景画像をプレイヤーへ表示します'),
                value: settings.enableCharacterBackground,
                onChanged: (value) {
                  ref
                      .read(settingsProvider.notifier)
                      .setEnableCharacterBackground(value);
                },
              ),
              const Divider(),
              SwitchListTile(
                secondary: const Icon(Icons.dark_mode_outlined),
                title: const Text('ダークモード'),
                subtitle: const Text('標準は深紺×エメラルドのダークモードです（OFFでライトモード）'),
                value: settings.isDarkMode,
                onChanged: (value) {
                  ref.read(settingsProvider.notifier).setDarkMode(value);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_showAndroidBackgroundSection)
          _buildAndroidBackgroundSection(context),
        const _SectionHeader(title: 'シークバーキャラクター'),
        Card(
          child: Column(
            children: [
              charactersAsync.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(16),
                  child: LinearProgressIndicator(),
                ),
                error: (err, _) => ListTile(
                  title: Text('キャラクター読込エラー: $err'),
                ),
                data: (characters) {
                  if (characters.isEmpty) {
                    return const ListTile(
                      title: Text('利用可能なキャラクターがありません'),
                    );
                  }
                  return Column(
                    children: [
                      for (var i = 0; i < characters.length; i++) ...[
                        if (i > 0) const Divider(),
                        Builder(
                          builder: (context) {
                            final char = characters[i];
                            final currentId = selectedCharacter?.id ??
                                settings.selectedCharacterId;
                            final isSelected = char.id == currentId;
                            final colorScheme = Theme.of(context).colorScheme;
                            return ListTile(
                              leading: Icon(
                                isSelected
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: isSelected
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                              title: Text(char.name),
                              subtitle: Text(
                                'ID: ${char.id} · '
                                '基本FPS: ${char.defaultFps} · '
                                '${char.assetSource == CharacterAssetSource.asset ? '同梱' : '外部'}',
                              ),
                              selected: isSelected,
                              onTap: () {
                                ref
                                    .read(settingsProvider.notifier)
                                    .setSelectedCharacterId(char.id);
                              },
                            );
                          },
                        ),
                      ],
                    ],
                  );
                },
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            'キャラクター表示サイズ',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _formatScaleLabel(settings.characterSize),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ],
                    ),
                    Slider(
                      min: AppConstants.minCharacterSize,
                      max: AppConstants.maxCharacterSize,
                      divisions: 12,
                      value: settings.characterSize.clamp(
                        AppConstants.minCharacterSize,
                        AppConstants.maxCharacterSize,
                      ),
                      onChanged: (value) {
                        ref
                            .read(settingsProvider.notifier)
                            .setCharacterSize(value);
                      },
                    ),
                  ],
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.drive_folder_upload_outlined),
                title: const Text('外部キャラクターフォルダ（任意）'),
                subtitle: Text(
                  settings.customCharacterDirectory ?? '未指定（同梱キャラクターのみ使用）',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (settings.customCharacterDirectory != null)
                      IconButton(
                        tooltip: '外部フォルダ設定を解除',
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          ref
                              .read(settingsProvider.notifier)
                              .setCustomCharacterDirectory(null);
                          ref.invalidate(availableCharactersProvider);
                        },
                      ),
                    OutlinedButton(
                      onPressed: _pickCustomCharacterFolder,
                      child: const Text('追加'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_showAndroidWidgetSection) ...[
          _buildAndroidWidgetSection(
            context,
            settings: settings,
            characters: charactersAsync.value ?? const [],
            widgetCharacter: widgetCharacter ?? selectedCharacter,
          ),
          const SizedBox(height: 16),
        ],
        const _SectionHeader(title: 'プレイリスト M3U8 入出力'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.file_download_outlined),
                title: const Text('M3U8 プレイリストをインポート'),
                subtitle: const Text('音楽ルート基準の相対パスM3U8（UTF-8）を読み込みます'),
                trailing: FilledButton.tonal(
                  onPressed: () => importPlaylistViaPicker(context, ref),
                  child: const Text('読込'),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.file_upload_outlined),
                title: const Text('プレイリストを M3U8 エクスポート'),
                subtitle: Text(
                  playlists.isEmpty
                      ? 'エクスポートできるプレイリストがありません'
                      : '対象を選んで相対パスM3U8形式で保存します',
                ),
                trailing: FilledButton.tonal(
                  onPressed: playlists.isEmpty
                      ? null
                      : () async {
                          final selected = await showDialog<int>(
                            context: context,
                            builder: (dialogContext) {
                              return SimpleDialog(
                                title: const Text('エクスポートするプレイリストを選択'),
                                children: [
                                  for (var i = 0; i < playlists.length; i++)
                                    SimpleDialogOption(
                                      onPressed: () =>
                                          Navigator.of(dialogContext).pop(i),
                                      child: Text(
                                        '${playlists[i].name} (${playlists[i].trackCount}曲)',
                                      ),
                                    ),
                                ],
                              );
                            },
                          );
                          if (selected != null && context.mounted) {
                            await exportPlaylistViaPicker(
                              context,
                              ref,
                              playlists[selected],
                            );
                          }
                        },
                  child: const Text('保存'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _DebugCharacterTestPanel(
          character: selectedCharacter,
          enableCharacterBackground: settings.enableCharacterBackground,
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildAndroidWidgetSection(
    BuildContext context, {
    required AppSettings settings,
    required List<CharacterConfig> characters,
    required CharacterConfig? widgetCharacter,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final effectiveAnimationEnabled =
        !settings.powerSavingMode && settings.widgetAnimationEnabled;

    final validCharacterIds = {for (final char in characters) char.id};
    final selectedWidgetCharId = (settings.widgetCharacterId != null &&
            validCharacterIds.contains(settings.widgetCharacterId))
        ? settings.widgetCharacterId
        : null;

    final selectableMotions =
        widgetCharacter?.listSelectableMotions() ?? const <CharacterMotionOption>[];
    final validMotionKeys = {for (final m in selectableMotions) m.key};
    final selectedPlayingKey = (settings.widgetPlayingMotionKey != null &&
            validMotionKeys.contains(settings.widgetPlayingMotionKey))
        ? settings.widgetPlayingMotionKey
        : null;
    final selectedIdleKey = (settings.widgetIdleMotionKey != null &&
            validMotionKeys.contains(settings.widgetIdleMotionKey))
        ? settings.widgetIdleMotionKey
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeader(title: 'ホーム画面ウィジェット（Android）'),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.widgets_outlined),
                title: const Text('ウィジェットアニメーション'),
                subtitle: Text(
                  settings.powerSavingMode
                      ? '完全省電力モードON中のため静止画として動作します'
                      : 'ホーム画面ウィジェットでキャラクターをコマ送り表示します（最大8コマ）',
                ),
                value: settings.widgetAnimationEnabled,
                onChanged: (value) {
                  ref
                      .read(settingsProvider.notifier)
                      .setWidgetAnimationEnabled(value);
                },
              ),
              if (settings.powerSavingMode)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '完全省電力モードがONの間は、ウィジェット側も静止画表示になります。',
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildLabeledDropdown<String?>(
                      context,
                      label: 'ウィジェット用キャラクター',
                      value: selectedWidgetCharId,
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('アプリと同じ（既定）'),
                        ),
                        for (final char in characters)
                          DropdownMenuItem<String?>(
                            value: char.id,
                            child: Text(
                              '${char.name} (${char.id})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) async {
                        final notifier = ref.read(settingsProvider.notifier);
                        await notifier.setWidgetCharacterId(value);
                        // キャラ変更時は別キャラ専用の不正モーションキーが残らないようリセット
                        await notifier.setWidgetPlayingMotionKey(null);
                        await notifier.setWidgetIdleMotionKey(null);
                      },
                    ),
                    const SizedBox(height: 12),
                    _buildLabeledDropdown<String?>(
                      context,
                      label: '再生中モーション',
                      value: selectedPlayingKey,
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('アプリと同じ（既定）'),
                        ),
                        for (final option in selectableMotions)
                          DropdownMenuItem<String?>(
                            value: option.key,
                            child: Text(
                              '${option.label} · ${option.fps}fps (${option.frames.length}コマ)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: widgetCharacter == null
                          ? null
                          : (value) {
                              ref
                                  .read(settingsProvider.notifier)
                                  .setWidgetPlayingMotionKey(value);
                            },
                    ),
                    const SizedBox(height: 12),
                    _buildLabeledDropdown<String?>(
                      context,
                      label: '休憩・非起動時モーション',
                      value: selectedIdleKey,
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('アプリと同じ（既定）'),
                        ),
                        for (final option in selectableMotions)
                          DropdownMenuItem<String?>(
                            value: option.key,
                            child: Text(
                              '${option.label} · ${option.fps}fps (${option.frames.length}コマ)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: widgetCharacter == null
                          ? null
                          : (value) {
                              ref
                                  .read(settingsProvider.notifier)
                                  .setWidgetIdleMotionKey(value);
                            },
                    ),
                  ],
                ),
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'ウィジェットモーション ミニライブプレビュー',
                      style: textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _WidgetMotionDualPreview(
                      character: widgetCharacter,
                      playingMotionKey: selectedPlayingKey,
                      idleMotionKey: selectedIdleKey,
                      animationEnabled: effectiveAnimationEnabled,
                      isDarkMode: settings.isDarkMode,
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.tonalIcon(
                        onPressed: () async {
                          await ref
                              .read(appBootstrapProvider)
                              .syncWidgetStateNow();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('ウィジェットへ最新状態を同期しました'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: const Text('ウィジェットへ即時同期'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLabeledDropdown<T>(
    BuildContext context, {
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?>? onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
        ),
        const SizedBox(height: 6),
        InputDecorator(
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              isExpanded: true,
              items: items,
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}

/// Android ウィジェットの「再生中」および「休憩・非起動時」モーションを
/// 2列並べてその場でライブ確認できるミニプレビューウィジェット。
class _WidgetMotionDualPreview extends StatefulWidget {
  final CharacterConfig? character;
  final String? playingMotionKey;
  final String? idleMotionKey;
  final bool animationEnabled;
  final bool isDarkMode;

  const _WidgetMotionDualPreview({
    required this.character,
    required this.playingMotionKey,
    required this.idleMotionKey,
    required this.animationEnabled,
    required this.isDarkMode,
  });

  @override
  State<_WidgetMotionDualPreview> createState() =>
      _WidgetMotionDualPreviewState();
}

class _WidgetMotionDualPreviewState extends State<_WidgetMotionDualPreview>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;
  Duration _playingAcc = Duration.zero;
  Duration _idleAcc = Duration.zero;
  int _playingIndex = 0;
  int _idleIndex = 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _WidgetMotionDualPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.character != widget.character ||
        oldWidget.playingMotionKey != widget.playingMotionKey ||
        oldWidget.idleMotionKey != widget.idleMotionKey) {
      _playingAcc = Duration.zero;
      _idleAcc = Duration.zero;
      _playingIndex = 0;
      _idleIndex = 0;
    }
    if (oldWidget.animationEnabled != widget.animationEnabled ||
        oldWidget.character != widget.character ||
        oldWidget.playingMotionKey != widget.playingMotionKey ||
        oldWidget.idleMotionKey != widget.idleMotionKey) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    final ticker = _ticker;
    if (ticker == null) return;

    final char = widget.character;
    if (!widget.animationEnabled || char == null) {
      if (ticker.isActive) {
        ticker.stop();
      }
      _playingIndex = 0;
      _idleIndex = 0;
      return;
    }

    final playingCount = math.min(
      char
          .resolveWidgetMotion(
            isPlaying: true,
            motionKey: widget.playingMotionKey,
          )
          .frames
          .length,
      AppConstants.widgetMaxFrameCount,
    );
    final idleCount = math.min(
      char
          .resolveWidgetMotion(
            isPlaying: false,
            motionKey: widget.idleMotionKey,
          )
          .frames
          .length,
      AppConstants.widgetMaxFrameCount,
    );

    if (playingCount >= 2 || idleCount >= 2) {
      if (!ticker.isActive) {
        _lastElapsed = Duration.zero;
        ticker.start();
      }
    } else if (ticker.isActive) {
      ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final char = widget.character;
    if (!mounted || !widget.animationEnabled || char == null) return;

    final delta = elapsed - _lastElapsed;
    _lastElapsed = elapsed;
    if (delta <= Duration.zero) return;

    final playingMotion = char.resolveWidgetMotion(
      isPlaying: true,
      motionKey: widget.playingMotionKey,
    );
    final idleMotion = char.resolveWidgetMotion(
      isPlaying: false,
      motionKey: widget.idleMotionKey,
    );

    var changed = false;

    final nextPlaying = _advanceMotionIndex(
      delta: delta,
      accumulator: _playingAcc,
      currentIndex: _playingIndex,
      frameCount: math.min(
        playingMotion.frames.length,
        AppConstants.widgetMaxFrameCount,
      ),
      fps: playingMotion.fps,
    );
    _playingAcc = nextPlaying.$1;
    if (nextPlaying.$2 != _playingIndex) {
      _playingIndex = nextPlaying.$2;
      changed = true;
    }

    final nextIdle = _advanceMotionIndex(
      delta: delta,
      accumulator: _idleAcc,
      currentIndex: _idleIndex,
      frameCount: math.min(
        idleMotion.frames.length,
        AppConstants.widgetMaxFrameCount,
      ),
      fps: idleMotion.fps,
    );
    _idleAcc = nextIdle.$1;
    if (nextIdle.$2 != _idleIndex) {
      _idleIndex = nextIdle.$2;
      changed = true;
    }

    if (changed) {
      setState(() {});
    }
  }

  (Duration, int) _advanceMotionIndex({
    required Duration delta,
    required Duration accumulator,
    required int currentIndex,
    required int frameCount,
    required int fps,
  }) {
    if (frameCount < 2) {
      return (Duration.zero, 0);
    }
    final safeFps = fps < 1 ? 1 : fps;
    final intervalMs = (1000 / safeFps)
        .round()
        .clamp(
          AppConstants.widgetMinFlipIntervalMs,
          AppConstants.widgetMaxFlipIntervalMs,
        );
    final interval = Duration(milliseconds: intervalMs);
    var acc = accumulator + delta;
    var index = currentIndex % frameCount;
    while (acc >= interval) {
      acc -= interval;
      index = (index + 1) % frameCount;
    }
    return (acc, index);
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final char = widget.character;
    if (char == null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Text('キャラクター未読込のためプレビューを表示できません'),
      );
    }

    final playingMotion = char.resolveWidgetMotion(
      isPlaying: true,
      motionKey: widget.playingMotionKey,
    );
    final idleMotion = char.resolveWidgetMotion(
      isPlaying: false,
      motionKey: widget.idleMotionKey,
    );

    return Row(
      children: [
        Expanded(
          child: _buildPreviewCard(
            context,
            title: '再生中',
            icon: Icons.play_arrow_rounded,
            character: char,
            motion: playingMotion,
            frameIndex: _playingIndex,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _buildPreviewCard(
            context,
            title: '休憩・非起動時',
            icon: Icons.pause_rounded,
            character: char,
            motion: idleMotion,
            frameIndex: _idleIndex,
          ),
        ),
      ],
    );
  }

  Widget _buildPreviewCard(
    BuildContext context, {
    required String title,
    required IconData icon,
    required CharacterConfig character,
    required ResolvedWidgetMotion motion,
    required int frameIndex,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final limitedFrames = motion.frames
        .take(AppConstants.widgetMaxFrameCount)
        .toList(growable: false);
    final safeIndex = limitedFrames.isEmpty
        ? 0
        : (widget.animationEnabled ? frameIndex % limitedFrames.length : 0);
    final framePath = limitedFrames.isEmpty
        ? null
        : character.resolveFramePath(limitedFrames[safeIndex]);

    final bgColor = widget.isDarkMode
        ? const Color(0xFF141B2D)
        : const Color(0xFFEAF1F6);
    final fgColor = widget.isDarkMode
        ? const Color(0xFFF5F3FF)
        : const Color(0xFF1C1B22);

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outlineVariant,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: colorScheme.primary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    color: fgColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: 56,
            height: 56,
            child: framePath == null
                ? Icon(
                    Icons.directions_run_rounded,
                    size: 36,
                    color: colorScheme.primary,
                  )
                : (character.assetSource == CharacterAssetSource.asset
                    ? Image.asset(
                        framePath,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Icon(
                          Icons.directions_run_rounded,
                          size: 36,
                          color: colorScheme.primary,
                        ),
                      )
                    : Image.file(
                        File(framePath),
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Icon(
                          Icons.directions_run_rounded,
                          size: 36,
                          color: colorScheme.primary,
                        ),
                      )),
          ),
          const SizedBox(height: 6),
          Text(
            widget.animationEnabled
                ? '${motion.key} · ${motion.fps}fps (${limitedFrames.length}枚)'
                : '${motion.key} · 静止画',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: textTheme.bodySmall?.copyWith(
              color: fgColor.withValues(alpha: 0.78),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

/// 設定画面末尾の折りたたみ式「デバッグ：キャラ演出テスト」パネル。
///
/// 本画面の再生・アニメ状態とは完全に独立した [RunnerAnimationController] を保持し、
/// キャラクター連動背景付きの大型プレビューステージ（96×96拡大表示＋シークバー）、
/// 再生/停止トグル・待機キュー確認・記憶中の前回再生状態確認＆クリア機能を提供する。
class _DebugCharacterTestPanel extends ConsumerStatefulWidget {
  final CharacterConfig? character;
  final bool enableCharacterBackground;

  const _DebugCharacterTestPanel({
    required this.character,
    required this.enableCharacterBackground,
  });

  @override
  ConsumerState<_DebugCharacterTestPanel> createState() =>
      _DebugCharacterTestPanelState();
}

class _DebugCharacterTestPanelState
    extends ConsumerState<_DebugCharacterTestPanel>
    with SingleTickerProviderStateMixin {
  late final RunnerAnimationController _debugController;
  String _inlineLog = '各ボタンを押すとここに結果ログが表示されます。';
  PlaybackSnapshot? _savedSnapshot;
  String? _savedTrackTitle;
  bool _isLoadingSnapshot = false;

  @override
  void initState() {
    super.initState();
    _debugController = RunnerAnimationController(
      initialConfig: widget.character,
    )..setPlaying(true);
    _debugController.addListener(_onDebugControllerChanged);
    _debugController.attachTickerProvider(this);
    unawaited(_loadSavedPlaybackState());
  }

  @override
  void didUpdateWidget(covariant _DebugCharacterTestPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.character != widget.character) {
      _debugController.setConfig(widget.character);
    }
  }

  void _onDebugControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadSavedPlaybackState() async {
    if (_isLoadingSnapshot) return;
    _isLoadingSnapshot = true;
    try {
      final persistence = ref.read(playbackPersistenceServiceProvider);
      final snapshot = await persistence.loadSnapshot();
      String? resolvedTitle;
      if (snapshot != null) {
        final trackRepo = ref.read(trackRepositoryProvider);
        final tracks = await trackRepo.getAllTracks();
        final targetKey = _comparePathKey(snapshot.trackFilePath);
        for (final track in tracks) {
          if (_comparePathKey(track.filePath) == targetKey) {
            resolvedTitle =
                track.title.trim().isNotEmpty ? track.title : null;
            break;
          }
        }
        resolvedTitle ??= p.basename(snapshot.trackFilePath);
      }

      if (!mounted) return;
      setState(() {
        _savedSnapshot = snapshot;
        _savedTrackTitle = resolvedTitle;
      });
    } catch (_) {
      // テスト環境でDB破棄タイミングと重なった場合等は安全に無視する
    } finally {
      _isLoadingSnapshot = false;
    }
  }

  Future<void> _clearSavedPlaybackState() async {
    try {
      await ref.read(playbackPersistenceServiceProvider).clearSnapshot();
      if (!mounted) return;
      setState(() {
        _savedSnapshot = null;
        _savedTrackTitle = null;
        _inlineLog = '記憶中の前回再生状態をクリアしました。';
      });
    } catch (_) {}
  }

  String _comparePathKey(String rawPath) {
    final normalized = PathNormalizer.normalizeForComparison(rawPath);
    return (!kIsWeb && Platform.isWindows)
        ? normalized.toLowerCase()
        : normalized;
  }

  @override
  void dispose() {
    _debugController.removeListener(_onDebugControllerChanged);
    _debugController.detachTickerProvider(this);
    _debugController.dispose();
    super.dispose();
  }

  void _logResult(String label, bool triggered) {
    setState(() {
      _inlineLog = triggered
          ? '演出「$label」を発火（または待機キューに追加）しました。'
          : '「$label」はこのキャラクターで未定義のため基本状態へフォールバックしました。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final animState = _debugController.state;
    final controller = _debugController;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final framePath = animState.currentFramePath;
    final assetSource = animState.assetSource;

    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.bug_report_outlined),
        title: const Text('デバッグ：キャラ演出テスト'),
        subtitle: Text(
          '現在: ${animState.activeKey} (${animState.activeKind.name}) · '
          '${animState.currentFps}fps',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          // キャラクター連動背景付き大型ライブプレビューステージ
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Container(
              constraints: const BoxConstraints(minHeight: 244),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: CharacterBackgroundLayer(
                character: widget.character,
                enabled: widget.enableCharacterBackground,
                powerSavingMode: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (framePath == null || assetSource == null)
                        const SizedBox(
                          height: 220,
                          child: Center(
                            child: Text('キャラクター未読込のためプレビューを表示できません'),
                          ),
                        )
                      else ...[
                        SizedBox(
                          width: 96,
                          height: 96,
                          child: assetSource == CharacterAssetSource.asset
                              ? Image.asset(
                                  framePath,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                )
                              : Image.file(
                                  File(framePath),
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                ),
                        ),
                        RunnerSeekBar(
                          position: const Duration(seconds: 45),
                          duration: const Duration(minutes: 3),
                          characterSize: 64.0,
                          animationState: animState,
                          powerSavingMode: false,
                          onSeekFast: controller.onSeekFast,
                          onSeek: (_) {},
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '基本状態: ${animState.baseState} / 演出: ${animState.activeKey} '
                      '(${animState.activeKind.name}) / ${animState.currentFps}fps',
                      style: textTheme.bodySmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'コマ: ${animState.frames.isEmpty ? 0 : animState.frameIndex + 1}'
                      '/${animState.frames.length} / '
                      'Ticker稼働: ${animState.isTicking} / '
                      '待機キュー: ${animState.pendingQueueKeys.isEmpty ? 'なし' : animState.pendingQueueKeys.join(' → ')}',
                      style: textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: () {
                  final next = !animState.isPlaying;
                  controller.setPlaying(next);
                  setState(() {
                    _inlineLog = next
                        ? '再生状態（run）へ切り替えました。'
                        : '一時停止状態（idle）へ切り替えました。';
                  });
                },
                icon: Icon(
                  animState.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                ),
                label: Text(animState.isPlaying ? '再生中' : '停止中'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _debugButton(controller, 'run', '走行 (run)'),
              _debugButton(controller, 'idle', '休憩 (idle)'),
              _debugButton(controller, 'stumble', 'つまづき'),
              _debugButton(controller, 'look_back', '振り返り'),
              _debugButton(controller, 'sleep', '居眠り'),
              _debugButton(controller, 'tea_break', 'お茶休憩'),
              _debugButton(controller, 'on_seek_fast', '高速ダッシュ'),
              _debugButton(controller, 'on_track_change', '曲変更ジャンプ'),
              OutlinedButton(
                onPressed: () {
                  controller.setPlaying(true);
                  final fired = controller.simulateBackgroundResume(
                    const Duration(minutes: 5),
                    forceTrigger: true,
                  );
                  _logResult('再生中復帰テスト', fired);
                },
                child: const Text('復帰(再生中 5分)'),
              ),
              OutlinedButton(
                onPressed: () {
                  controller.setPlaying(false);
                  final fired = controller.simulateBackgroundResume(
                    const Duration(minutes: 6),
                    forceTrigger: true,
                  );
                  _logResult('停止中復帰テスト', fired);
                },
                child: const Text('復帰(停止中 6分)'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '記憶中の前回再生状態',
                        style: textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '記憶状態を再読込',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      onPressed: _loadSavedPlaybackState,
                    ),
                    OutlinedButton(
                      onPressed: _savedSnapshot == null
                          ? null
                          : _clearSavedPlaybackState,
                      child: const Text('記憶をクリア'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _savedSnapshot == null
                      ? '記憶中の前回再生状態はありません'
                      : '曲名: ${_savedTrackTitle ?? p.basename(_savedSnapshot!.trackFilePath)} / '
                          '位置: ${PlayerView.formatDuration(Duration(milliseconds: _savedSnapshot!.positionMs))} '
                          '(${_savedSnapshot!.queueFilePaths.length}曲キュー)',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _inlineLog,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _debugButton(
    RunnerAnimationController controller,
    String key,
    String label,
  ) {
    return OutlinedButton(
      onPressed: () {
        final ok = controller.triggerDebugAnimation(key);
        _logResult(label, ok);
      },
      child: Text(label),
    );
  }
}
