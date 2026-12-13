import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_constants.dart';
import '../core/path_normalizer.dart';
import '../data/db/app_database.dart';
import '../data/db/settings_repository.dart';
import '../data/engines/audio_engine.dart';
import '../data/models/app_settings.dart';
import '../data/models/character_config.dart';
import '../data/services/character_loader.dart';

export 'audio_providers.dart' show playbackPersistenceServiceProvider;

/// アプリケーション全体で共有する [AppDatabase] プロバイダ。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    db.close();
  });
  return db;
});

/// アプリ設定永続化リポジトリプロバイダ。
final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return SettingsRepository(db);
});

/// キャラクター設定読み込みサービスプロバイダ。
final characterLoaderProvider = Provider<CharacterLoader>((ref) {
  return const CharacterLoader();
});

/// アプリ全体の設定状態を管理・永続化する Riverpod AsyncNotifier。
class SettingsNotifier extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async {
    final repo = ref.watch(settingsRepositoryProvider);
    return repo.loadSettings();
  }

  /// 後方互換用: 単一の音楽ルートフォルダを設定する。
  ///
  /// @param path 新しいフォルダパス（解除時は null）
  /// @return 更新完了Future
  Future<void> setMusicRootPath(String? path) async {
    final current = state.value ?? const AppSettings();
    final updated = (path == null || path.trim().isEmpty)
        ? current.copyWith(clearMusicRootPath: true)
        : current.copyWith(musicRootPath: path.trim());
    await _saveAndUpdate(updated);
  }

  /// スキャン対象の音楽フォルダを重複なく追加する。
  ///
  /// @param path 追加するフォルダパス
  /// @return 追加された場合は true、空または既登録の場合は false
  Future<bool> addMusicFolder(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;

    final current = state.value ?? const AppSettings();
    final newKey = _folderKey(trimmed);
    for (final existing in current.musicFolderPaths) {
      if (_folderKey(existing) == newKey) {
        return false;
      }
    }

    final updatedList = [...current.musicFolderPaths, trimmed];
    await _saveAndUpdate(current.copyWith(musicFolderPaths: updatedList));
    return true;
  }

  /// 登録済みの音楽フォルダを削除する。
  ///
  /// @param path 削除するフォルダパス
  /// @return 更新完了Future
  Future<void> removeMusicFolder(String path) async {
    final targetKey = _folderKey(path);
    final current = state.value ?? const AppSettings();
    final updatedList = current.musicFolderPaths
        .where((item) => _folderKey(item) != targetKey)
        .toList();
    if (updatedList.isEmpty) {
      await _saveAndUpdate(current.copyWith(clearMusicRootPath: true));
    } else {
      await _saveAndUpdate(current.copyWith(musicFolderPaths: updatedList));
    }
  }

  /// 使用するキャラクターIDを変更する。
  ///
  /// @param characterId 選択されたキャラクターID
  /// @return 更新完了Future
  Future<void> setSelectedCharacterId(String characterId) async {
    final current = state.value ?? const AppSettings();
    if (current.selectedCharacterId == characterId) return;
    await _saveAndUpdate(current.copyWith(selectedCharacterId: characterId));
  }

  /// 完全省電力モード（アニメーションON/OFF）を切り替える。
  ///
  /// @param enabled 完全省電力モードを有効にする場合 true
  /// @return 更新完了Future
  Future<void> setPowerSavingMode(bool enabled) async {
    final current = state.value ?? const AppSettings();
    if (current.powerSavingMode == enabled) return;
    await _saveAndUpdate(current.copyWith(powerSavingMode: enabled));
  }

  /// ダークモード／ライトモードを切り替える。
  ///
  /// @param isDarkMode ダークモードを使用する場合 true
  /// @return 更新完了Future
  Future<void> setDarkMode(bool isDarkMode) async {
    final current = state.value ?? const AppSettings();
    if (current.isDarkMode == isDarkMode) return;
    await _saveAndUpdate(current.copyWith(isDarkMode: isDarkMode));
  }

  /// 再生モードを永続化する。
  ///
  /// @param mode 新しい [PlayMode]
  /// @return 更新完了Future
  Future<void> setPlayMode(PlayMode mode) async {
    final current = state.value ?? const AppSettings();
    if (current.playMode == mode) return;
    await _saveAndUpdate(current.copyWith(playMode: mode));
  }

  /// 外部キャラクターパックディレクトリを設定する。
  ///
  /// @param directoryPath 外部フォルダパス（解除時は null）
  /// @return 更新完了Future
  Future<void> setCustomCharacterDirectory(String? directoryPath) async {
    final current = state.value ?? const AppSettings();
    final updated =
        (directoryPath == null || directoryPath.trim().isEmpty)
            ? current.copyWith(clearCustomCharacterDirectory: true)
            : current.copyWith(
                customCharacterDirectory: directoryPath.trim(),
              );
    await _saveAndUpdate(updated);
  }

  /// 音量（0.0〜1.0）を設定・永続化する。
  ///
  /// @param volume 設定する音量値
  /// @return 更新完了Future
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    final current = state.value ?? const AppSettings();
    if ((current.volume - clamped).abs() < 0.0001) return;
    await _saveAndUpdate(current.copyWith(volume: clamped));
  }

  /// プレイヤー画面のカラフル波形ビジュアライザー表示を切り替える。
  ///
  /// @param enabled 表示する場合は true
  /// @return 更新完了Future
  Future<void> setShowWaveformVisualizer(bool enabled) async {
    final current = state.value ?? const AppSettings();
    if (current.showWaveformVisualizer == enabled) return;
    await _saveAndUpdate(current.copyWith(showWaveformVisualizer: enabled));
  }

  /// キャラクター連動背景表示を切り替える。
  ///
  /// @param enabled 表示する場合は true
  /// @return 更新完了Future
  Future<void> setEnableCharacterBackground(bool enabled) async {
    final current = state.value ?? const AppSettings();
    if (current.enableCharacterBackground == enabled) return;
    await _saveAndUpdate(current.copyWith(enableCharacterBackground: enabled));
  }

  /// 非フォーカス時（`inactive`）のアニメーション継続を切り替える。
  ///
  /// @param enabled 非フォーカス時もアニメーションを継続する場合は true
  /// @return 更新完了Future
  Future<void> setKeepAnimatingWhenUnfocused(bool enabled) async {
    final current = state.value ?? const AppSettings();
    if (current.keepAnimatingWhenUnfocused == enabled) return;
    await _saveAndUpdate(
      current.copyWith(keepAnimatingWhenUnfocused: enabled),
    );
  }

  /// シークバー上のキャラクター表示サイズ（48.0〜108.0px）を設定する。
  ///
  /// @param size キャラクター描画サイズ（論理ピクセル）
  /// @return 更新完了Future
  Future<void> setCharacterSize(double size) async {
    final clamped = size
        .clamp(AppConstants.minCharacterSize, AppConstants.maxCharacterSize)
        .toDouble();
    final current = state.value ?? const AppSettings();
    if ((current.characterSize - clamped).abs() < 0.01) return;
    await _saveAndUpdate(current.copyWith(characterSize: clamped));
  }

  /// ホームウィジェット専用のキャラクターIDを設定する（`null` でアプリ本体と連動）。
  ///
  /// @param characterId ウィジェット用キャラクターID（アプリと同じにする場合は `null`）
  /// @return 更新完了Future
  Future<void> setWidgetCharacterId(String? characterId) async {
    final current = state.value ?? const AppSettings();
    final trimmed = characterId?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (current.widgetCharacterId == normalized) return;
    final updated = normalized == null
        ? current.copyWith(clearWidgetCharacterId: true)
        : current.copyWith(widgetCharacterId: normalized);
    await _saveAndUpdate(updated);
  }

  /// ホームウィジェットの再生中モーションキーを設定する（`null` でキャラクター既定値）。
  ///
  /// @param motionKey モーション識別キー（既定動作に戻す場合は `null`）
  /// @return 更新完了Future
  Future<void> setWidgetPlayingMotionKey(String? motionKey) async {
    final current = state.value ?? const AppSettings();
    final trimmed = motionKey?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (current.widgetPlayingMotionKey == normalized) return;
    final updated = normalized == null
        ? current.copyWith(clearWidgetPlayingMotionKey: true)
        : current.copyWith(widgetPlayingMotionKey: normalized);
    await _saveAndUpdate(updated);
  }

  /// ホームウィジェットの休憩中モーションキーを設定する（`null` でキャラクター既定値）。
  ///
  /// @param motionKey モーション識別キー（既定動作に戻す場合は `null`）
  /// @return 更新完了Future
  Future<void> setWidgetIdleMotionKey(String? motionKey) async {
    final current = state.value ?? const AppSettings();
    final trimmed = motionKey?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (current.widgetIdleMotionKey == normalized) return;
    final updated = normalized == null
        ? current.copyWith(clearWidgetIdleMotionKey: true)
        : current.copyWith(widgetIdleMotionKey: normalized);
    await _saveAndUpdate(updated);
  }

  /// ホームウィジェットでのキャラクターアニメーション有効/無効を切り替える。
  ///
  /// @param enabled アニメーションを有効にする場合は true
  /// @return 更新完了Future
  Future<void> setWidgetAnimationEnabled(bool enabled) async {
    final current = state.value ?? const AppSettings();
    if (current.widgetAnimationEnabled == enabled) return;
    await _saveAndUpdate(current.copyWith(widgetAnimationEnabled: enabled));
  }

  String _folderKey(String rawPath) {
    final norm = PathNormalizer.normalizeForComparison(rawPath);
    return (!kIsWeb && Platform.isWindows) ? norm.toLowerCase() : norm;
  }

  Future<void> _saveAndUpdate(AppSettings updated) async {
    state = AsyncData(updated);
    final repo = ref.read(settingsRepositoryProvider);
    await repo.saveSettings(updated);
  }
}

/// アプリ設定プロバイダ。
final settingsProvider =
    AsyncNotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

/// 利用可能な全キャラクターパックを読み込むプロバイダ。
final availableCharactersProvider =
    FutureProvider<List<CharacterConfig>>((ref) async {
  final loader = ref.watch(characterLoaderProvider);
  final customDir = ref.watch(
    settingsProvider.select((async) => async.value?.customCharacterDirectory),
  );
  return loader.loadAllCharacters(customDirectory: customDir);
});

/// 現在選択中のキャラクター設定を解決して返すプロバイダ。
///
/// 指定IDが見つからない場合は先頭のキャラクターへフォールバックする。
final selectedCharacterProvider = Provider<CharacterConfig?>((ref) {
  final characters = ref.watch(availableCharactersProvider).value;
  if (characters == null || characters.isEmpty) {
    return null;
  }
  final selectedId = ref.watch(
    settingsProvider.select(
      (async) => async.value?.selectedCharacterId ?? AppConstants.defaultCharacterId,
    ),
  );
  for (final character in characters) {
    if (character.id == selectedId) {
      return character;
    }
  }
  return characters.first;
});

/// ホームウィジェットに表示するキャラクター設定を解決して返すプロバイダ。
///
/// `widgetCharacterId` が `null` または利用可能な一覧から見つからない場合は
/// [selectedCharacterProvider] へフォールバックする。
final widgetCharacterProvider = Provider<CharacterConfig?>((ref) {
  final selected = ref.watch(selectedCharacterProvider);
  final widgetCharacterId = ref.watch(
    settingsProvider.select((async) => async.value?.widgetCharacterId),
  );
  if (widgetCharacterId == null || widgetCharacterId.trim().isEmpty) {
    return selected;
  }
  final characters = ref.watch(availableCharactersProvider).value;
  if (characters == null || characters.isEmpty) {
    return selected;
  }
  for (final character in characters) {
    if (character.id == widgetCharacterId) {
      return character;
    }
  }
  return selected;
});
