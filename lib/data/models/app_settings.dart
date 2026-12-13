import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/app_constants.dart';
import '../engines/audio_engine.dart';

/// アプリケーション全体の設定状態を保持する不変モデルクラス。
///
/// 複数の音楽フォルダパス、キャラクター選択・表示サイズ、音量、波形ビジュアライザ、
/// キャラ連動背景、非アクティブ時のアニメーション継続制御、完全省電力モード、
/// テーマ、再生モード等を表現する。
class AppSettings {
  final List<String> _musicFolderPaths;
  final String? _legacyMusicRootPath;
  final bool? _keepAnimatingWhenUnfocused;

  /// 選択中のキャラクターID
  final String selectedCharacterId;

  /// 完全省電力モード（true の場合、キャラクター描画・アニメーションを完全停止）
  final bool powerSavingMode;

  /// ダークモードを使用するかどうか（基本設計書4章により標準は true）
  final bool isDarkMode;

  /// 再生モード
  final PlayMode playMode;

  /// 外部キャラクターパックを読み込むカスタムフォルダパス（任意）
  final String? customCharacterDirectory;

  /// 音量（0.0〜1.0）
  final double volume;

  /// プレイヤー画面で波形ビジュアライザを表示するかどうか
  final bool showWaveformVisualizer;

  /// キャラクター連動背景を有効にするかどうか
  final bool enableCharacterBackground;

  /// キャラクター表示サイズ（論理ピクセル、48.0〜108.0）
  final double characterSize;

  /// ウィジェットに表示するキャラクターID（`null` の場合はアプリと同じ）
  final String? widgetCharacterId;

  /// ウィジェットの再生中モーションキー（`null` の場合はアプリ／既定と同じ）
  final String? widgetPlayingMotionKey;

  /// ウィジェットの休憩中モーションキー（`null` の場合はアプリ／既定と同じ）
  final String? widgetIdleMotionKey;

  /// ホームウィジェットでキャラクターアニメーションを有効にするかどうか
  final bool widgetAnimationEnabled;

  /// プラットフォームに応じた非フォーカス時のアニメーション継続既定値。
  ///
  /// デスクトップ環境では他ウィンドウ操作中もキャラが見えるため true、
  /// モバイル環境では省電力を優先して false を既定とする。
  static bool get defaultKeepAnimatingWhenUnfocused =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// [AppSettings] インスタンスを生成する。
  ///
  /// 後方互換のため旧単一パス [musicRootPath] も受け付け、[musicFolderPaths] 未指定時は
  /// `[musicRootPath]` として扱う。
  ///
  /// @param musicFolderPaths スキャン対象の音楽フォルダパス一覧
  /// @param musicRootPath 旧単一音楽ルートフォルダパス（後方互換用）
  /// @param selectedCharacterId 選択中のキャラクターID
  /// @param powerSavingMode 完全省電力モード有効フラグ
  /// @param isDarkMode ダークモード有効フラグ
  /// @param playMode 再生モード
  /// @param customCharacterDirectory 外部キャラクターフォルダパス
  /// @param volume 音量（0.0〜1.0）
  /// @param showWaveformVisualizer 波形ビジュアライザ表示フラグ
  /// @param enableCharacterBackground キャラクター連動背景有効フラグ
  /// @param keepAnimatingWhenUnfocused 非フォーカス時アニメーション継続フラグ
  /// @param characterSize キャラクター表示サイズ（論理ピクセル）
  /// @param widgetCharacterId ウィジェット専用キャラクターID（null でアプリ連動）
  /// @param widgetPlayingMotionKey ウィジェット再生中モーションキー（null で既定）
  /// @param widgetIdleMotionKey ウィジェット休憩中モーションキー（null で既定）
  /// @param widgetAnimationEnabled ウィジェットアニメーション有効フラグ
  const AppSettings({
    List<String> musicFolderPaths = const [],
    String? musicRootPath,
    this.selectedCharacterId = AppConstants.defaultCharacterId,
    this.powerSavingMode = false,
    this.isDarkMode = true,
    this.playMode = PlayMode.normal,
    this.customCharacterDirectory,
    this.volume = 1.0,
    this.showWaveformVisualizer = true,
    this.enableCharacterBackground = true,
    bool? keepAnimatingWhenUnfocused,
    this.characterSize = AppConstants.defaultCharacterSize,
    this.widgetCharacterId,
    this.widgetPlayingMotionKey,
    this.widgetIdleMotionKey,
    this.widgetAnimationEnabled = true,
  })  : // constコンストラクタ互換を保ちつつ旧単一パス・OS別既定値をフォールバック解決するため
        // ignore: prefer_initializing_formals
        _musicFolderPaths = musicFolderPaths,
        _legacyMusicRootPath = musicRootPath,
        // ignore: prefer_initializing_formals
        _keepAnimatingWhenUnfocused = keepAnimatingWhenUnfocused;

  /// スキャン対象の音楽フォルダパス一覧を取得する。
  ///
  /// @return 正規化済み音楽フォルダパス一覧
  List<String> get musicFolderPaths {
    if (_musicFolderPaths.isNotEmpty) {
      return _musicFolderPaths;
    }
    final legacy = _legacyMusicRootPath?.trim();
    if (legacy != null && legacy.isNotEmpty) {
      return [legacy];
    }
    return const [];
  }

  /// 後方互換用ゲッター: 先頭の音楽ルートフォルダパスを取得する（未選択時は null）。
  ///
  /// @return 先頭の音楽フォルダパス（未設定時は null）
  String? get musicRootPath =>
      musicFolderPaths.isNotEmpty ? musicFolderPaths.first : null;

  /// ウィンドウ非フォーカス時にアニメーションを継続するかどうかを取得する。
  ///
  /// @return 非フォーカス時アニメーション継続フラグ
  bool get keepAnimatingWhenUnfocused =>
      _keepAnimatingWhenUnfocused ?? defaultKeepAnimatingWhenUnfocused;

  /// 指定フィールドのみ差し替えた新しい [AppSettings] を生成する。
  ///
  /// @return 更新後の [AppSettings] インスタンス
  AppSettings copyWith({
    List<String>? musicFolderPaths,
    String? musicRootPath,
    bool clearMusicRootPath = false,
    String? selectedCharacterId,
    bool? powerSavingMode,
    bool? isDarkMode,
    PlayMode? playMode,
    String? customCharacterDirectory,
    bool clearCustomCharacterDirectory = false,
    double? volume,
    bool? showWaveformVisualizer,
    bool? enableCharacterBackground,
    bool? keepAnimatingWhenUnfocused,
    double? characterSize,
    String? widgetCharacterId,
    bool clearWidgetCharacterId = false,
    String? widgetPlayingMotionKey,
    bool clearWidgetPlayingMotionKey = false,
    String? widgetIdleMotionKey,
    bool clearWidgetIdleMotionKey = false,
    bool? widgetAnimationEnabled,
  }) {
    late final List<String> resolvedFolders;
    if (clearMusicRootPath) {
      resolvedFolders = const [];
    } else if (musicFolderPaths != null) {
      resolvedFolders = List<String>.unmodifiable(
        musicFolderPaths
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
      );
    } else if (musicRootPath != null) {
      final trimmed = musicRootPath.trim();
      resolvedFolders = trimmed.isEmpty ? const [] : [trimmed];
    } else {
      resolvedFolders = this.musicFolderPaths;
    }

    return AppSettings(
      musicFolderPaths: resolvedFolders,
      selectedCharacterId: selectedCharacterId ?? this.selectedCharacterId,
      powerSavingMode: powerSavingMode ?? this.powerSavingMode,
      isDarkMode: isDarkMode ?? this.isDarkMode,
      playMode: playMode ?? this.playMode,
      customCharacterDirectory: clearCustomCharacterDirectory
          ? null
          : (customCharacterDirectory ?? this.customCharacterDirectory),
      volume: (volume ?? this.volume).clamp(0.0, 1.0).toDouble(),
      showWaveformVisualizer:
          showWaveformVisualizer ?? this.showWaveformVisualizer,
      enableCharacterBackground:
          enableCharacterBackground ?? this.enableCharacterBackground,
      keepAnimatingWhenUnfocused:
          keepAnimatingWhenUnfocused ?? _keepAnimatingWhenUnfocused,
      characterSize: (characterSize ?? this.characterSize)
          .clamp(AppConstants.minCharacterSize, AppConstants.maxCharacterSize)
          .toDouble(),
      widgetCharacterId: clearWidgetCharacterId
          ? null
          : (widgetCharacterId ?? this.widgetCharacterId),
      widgetPlayingMotionKey: clearWidgetPlayingMotionKey
          ? null
          : (widgetPlayingMotionKey ?? this.widgetPlayingMotionKey),
      widgetIdleMotionKey: clearWidgetIdleMotionKey
          ? null
          : (widgetIdleMotionKey ?? this.widgetIdleMotionKey),
      widgetAnimationEnabled:
          widgetAnimationEnabled ?? this.widgetAnimationEnabled,
    );
  }

  /// Key-Value 形式のマップへ変換する。
  ///
  /// @return 設定キーと文字列表現値のマップ
  Map<String, String> toSettingsMap() {
    final folders = musicFolderPaths;
    return {
      'music_folder_paths': jsonEncode(folders),
      'music_root_path': folders.isNotEmpty ? folders.first : '',
      'selected_character_id': selectedCharacterId,
      'power_saving_mode': powerSavingMode ? '1' : '0',
      'is_dark_mode': isDarkMode ? '1' : '0',
      'play_mode': playMode.name,
      'custom_character_directory': customCharacterDirectory ?? '',
      'volume': volume.toString(),
      'show_waveform_visualizer': showWaveformVisualizer ? '1' : '0',
      'enable_character_background': enableCharacterBackground ? '1' : '0',
      'keep_animating_when_unfocused': keepAnimatingWhenUnfocused ? '1' : '0',
      'character_size': characterSize.toString(),
      'widget_character_id': widgetCharacterId ?? '',
      'widget_playing_motion_key': widgetPlayingMotionKey ?? '',
      'widget_idle_motion_key': widgetIdleMotionKey ?? '',
      'widget_animation_enabled': widgetAnimationEnabled ? '1' : '0',
    };
  }

  /// Key-Value 形式のマップから [AppSettings] を復元する。
  ///
  /// 旧バージョンで `music_root_path` のみ保存されている場合は自動的に
  /// `[musicRootPath]` へ移行して `musicFolderPaths` に展開する。
  ///
  /// @param map 設定キーと値文字列のマップ
  /// @return 復元された [AppSettings] インスタンス
  factory AppSettings.fromSettingsMap(Map<String, String> map) {
    final folders = _parseFolderPaths(
      rawFoldersJson: map['music_folder_paths'],
      rawLegacyRoot: map['music_root_path'],
    );
    final rawCharId = map['selected_character_id'];
    final rawPowerSaving = map['power_saving_mode'];
    final rawDarkMode = map['is_dark_mode'];
    final rawPlayMode = map['play_mode'];
    final rawCustomCharDir = map['custom_character_directory'];
    final rawVolume = map['volume'];
    final rawShowWaveform = map['show_waveform_visualizer'];
    final rawEnableBg = map['enable_character_background'];
    final rawKeepUnfocused = map['keep_animating_when_unfocused'];
    final rawCharSize = map['character_size'];
    final rawWidgetCharId = map['widget_character_id']?.trim();
    final rawWidgetPlayingMotion = map['widget_playing_motion_key']?.trim();
    final rawWidgetIdleMotion = map['widget_idle_motion_key']?.trim();
    final rawWidgetAnimEnabled = map['widget_animation_enabled'];

    final playMode = PlayMode.values.firstWhere(
      (mode) => mode.name == rawPlayMode,
      orElse: () => PlayMode.normal,
    );

    final parsedVolume = double.tryParse(rawVolume ?? '');
    final parsedCharSize = double.tryParse(rawCharSize ?? '');

    return AppSettings(
      musicFolderPaths: folders,
      selectedCharacterId: (rawCharId != null && rawCharId.isNotEmpty)
          ? rawCharId
          : AppConstants.defaultCharacterId,
      powerSavingMode: _parseBool(rawPowerSaving, fallback: false),
      isDarkMode: _parseBool(rawDarkMode, fallback: true),
      playMode: playMode,
      customCharacterDirectory:
          (rawCustomCharDir != null && rawCustomCharDir.isNotEmpty)
              ? rawCustomCharDir
              : null,
      volume: (parsedVolume ?? 1.0).clamp(0.0, 1.0).toDouble(),
      showWaveformVisualizer: _parseBool(rawShowWaveform, fallback: true),
      enableCharacterBackground: _parseBool(rawEnableBg, fallback: true),
      keepAnimatingWhenUnfocused: rawKeepUnfocused != null
          ? _parseBool(
              rawKeepUnfocused,
              fallback: defaultKeepAnimatingWhenUnfocused,
            )
          : null,
      characterSize: (parsedCharSize ?? AppConstants.defaultCharacterSize)
          .clamp(AppConstants.minCharacterSize, AppConstants.maxCharacterSize)
          .toDouble(),
      widgetCharacterId:
          (rawWidgetCharId != null && rawWidgetCharId.isNotEmpty)
              ? rawWidgetCharId
              : null,
      widgetPlayingMotionKey:
          (rawWidgetPlayingMotion != null && rawWidgetPlayingMotion.isNotEmpty)
              ? rawWidgetPlayingMotion
              : null,
      widgetIdleMotionKey:
          (rawWidgetIdleMotion != null && rawWidgetIdleMotion.isNotEmpty)
              ? rawWidgetIdleMotion
              : null,
      widgetAnimationEnabled: _parseBool(rawWidgetAnimEnabled, fallback: true),
    );
  }

  static List<String> _parseFolderPaths({
    required String? rawFoldersJson,
    required String? rawLegacyRoot,
  }) {
    if (rawFoldersJson != null && rawFoldersJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawFoldersJson);
        if (decoded is List) {
          final parsed = decoded
              .whereType<String>()
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          if (parsed.isNotEmpty) {
            return List<String>.unmodifiable(parsed);
          }
        }
      } catch (_) {
        // 不正JSON時は旧キーへのフォールバックを試みる
      }
    }

    final legacy = rawLegacyRoot?.trim();
    if (legacy != null && legacy.isNotEmpty) {
      return List<String>.unmodifiable([legacy]);
    }
    return const [];
  }

  static bool _parseBool(String? raw, {required bool fallback}) {
    if (raw == null || raw.isEmpty) return fallback;
    return raw == '1' || raw.toLowerCase() == 'true';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppSettings &&
        listEquals(other.musicFolderPaths, musicFolderPaths) &&
        other.selectedCharacterId == selectedCharacterId &&
        other.powerSavingMode == powerSavingMode &&
        other.isDarkMode == isDarkMode &&
        other.playMode == playMode &&
        other.customCharacterDirectory == customCharacterDirectory &&
        other.volume == volume &&
        other.showWaveformVisualizer == showWaveformVisualizer &&
        other.enableCharacterBackground == enableCharacterBackground &&
        other.keepAnimatingWhenUnfocused == keepAnimatingWhenUnfocused &&
        other.characterSize == characterSize &&
        other.widgetCharacterId == widgetCharacterId &&
        other.widgetPlayingMotionKey == widgetPlayingMotionKey &&
        other.widgetIdleMotionKey == widgetIdleMotionKey &&
        other.widgetAnimationEnabled == widgetAnimationEnabled;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(musicFolderPaths),
        selectedCharacterId,
        powerSavingMode,
        isDarkMode,
        playMode,
        customCharacterDirectory,
        volume,
        showWaveformVisualizer,
        enableCharacterBackground,
        keepAnimatingWhenUnfocused,
        characterSize,
        widgetCharacterId,
        widgetPlayingMotionKey,
        widgetIdleMotionKey,
        widgetAnimationEnabled,
      );
}
