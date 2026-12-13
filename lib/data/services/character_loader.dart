import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/app_constants.dart';
import '../models/character_config.dart';

/// アセットおよび外部フォルダからキャラクター設定（`character.json`）を読み込むサービス。
class CharacterLoader {
  /// テスト用に差し替え可能な [AssetBundle]
  final AssetBundle? assetBundle;

  /// [CharacterLoader] インスタンスを生成する。
  ///
  /// @param assetBundle テスト用に差し替え可能な [AssetBundle]（省略時は `rootBundle`）
  const CharacterLoader({this.assetBundle});

  AssetBundle get _bundle => assetBundle ?? rootBundle;

  /// 同梱アセットおよび任意の外部ディレクトリから全キャラクターパックを読み込む。
  ///
  /// 同一IDのキャラクターが外部ディレクトリにも存在する場合は外部定義を優先する。
  ///
  /// @param customDirectory ユーザーが指定した外部キャラクターフォルダパス（任意）
  /// @return 読み込まれた [CharacterConfig] 一覧
  Future<List<CharacterConfig>> loadAllCharacters({
    String? customDirectory,
  }) async {
    final byId = <String, CharacterConfig>{};

    final bundled = await loadBundledCharacters();
    for (final config in bundled) {
      byId[config.id] = config;
    }

    if (customDirectory != null && customDirectory.trim().isNotEmpty) {
      final external = await loadFromDirectory(customDirectory.trim());
      for (final config in external) {
        byId[config.id] = config;
      }
    }

    return List<CharacterConfig>.unmodifiable(byId.values);
  }

  /// アプリ同梱のキャラクターアセット一覧を読み込む。
  ///
  /// [AssetManifest] から `assets/characters/*/character.json` を動的に検出し、
  /// 取得できない環境（単体テスト等）では既定パス一覧へフォールバックする。
  ///
  /// @return 同梱キャラクターの [CharacterConfig] 一覧
  Future<List<CharacterConfig>> loadBundledCharacters() async {
    final candidateDirs = <String>{...AppConstants.bundledCharacterPaths};

    try {
      final manifest = await AssetManifest.loadFromAssetBundle(_bundle);
      for (final assetKey in manifest.listAssets()) {
        if (assetKey.startsWith('assets/characters/') &&
            assetKey.endsWith('/character.json')) {
          final dir = p.posix.dirname(assetKey);
          candidateDirs.add(dir);
        }
      }
    } catch (_) {
      // AssetManifest が利用できないテスト環境等では既定パスのみ試行する
    }

    final results = <CharacterConfig>[];
    for (final dir in candidateDirs) {
      final config = await loadFromAssetDir(dir);
      if (config != null) {
        results.add(config);
      }
    }
    return results;
  }

  /// 指定されたアセットディレクトリ内の `character.json` を読み込む。
  ///
  /// @param assetDirectoryPath アセットディレクトリパス（例: `assets/characters/horn_girl`）
  /// @return 読み込まれた [CharacterConfig]（存在しない・不正な場合は null）
  Future<CharacterConfig?> loadFromAssetDir(String assetDirectoryPath) async {
    final cleanDir = assetDirectoryPath.endsWith('/')
        ? assetDirectoryPath.substring(0, assetDirectoryPath.length - 1)
        : assetDirectoryPath;
    final jsonPath = '$cleanDir/character.json';

    try {
      final content = await _bundle.loadString(jsonPath);
      final config = CharacterConfig.fromJsonString(
        content,
        basePath: cleanDir,
        assetSource: CharacterAssetSource.asset,
      );
      if (config.states.isEmpty) {
        return null;
      }
      return config;
    } catch (_) {
      return null;
    }
  }

  /// ローカルファイルシステム上のディレクトリからキャラクターパックを読み込む。
  ///
  /// 指定ディレクトリ直下の `character.json` に加え、
  /// 直下のサブフォルダ内に配置された `*/character.json` も併せて読み込む。
  ///
  /// @param directoryPath 外部キャラクターフォルダパス
  /// @return 読み込まれた [CharacterConfig] 一覧
  Future<List<CharacterConfig>> loadFromDirectory(String directoryPath) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      return const [];
    }

    final results = <CharacterConfig>[];

    final rootJson = File(p.join(dir.path, 'character.json'));
    if (await rootJson.exists()) {
      final config = await _readExternalConfigFile(rootJson, dir.path);
      if (config != null) {
        results.add(config);
      }
    }

    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) {
          final subJson = File(p.join(entity.path, 'character.json'));
          if (await subJson.exists()) {
            final config = await _readExternalConfigFile(subJson, entity.path);
            if (config != null) {
              results.add(config);
            }
          }
        }
      }
    } on FileSystemException {
      // アクセス不能なサブフォルダは無視する
    }

    return results;
  }

  Future<CharacterConfig?> _readExternalConfigFile(
    File jsonFile,
    String baseDirPath,
  ) async {
    try {
      final content = await jsonFile.readAsString();
      final config = CharacterConfig.fromJsonString(
        content,
        basePath: baseDirPath,
        assetSource: CharacterAssetSource.file,
      );
      if (config.states.isEmpty) {
        return null;
      }
      return config;
    } catch (_) {
      return null;
    }
  }
}
