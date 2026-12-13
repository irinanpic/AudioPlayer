import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/app_constants.dart';

/// SQLite データベースの接続管理とスキーマ初期化を担当するクラス。
///
/// Android（`sqflite`）および Windows / ユニットテスト（`sqflite_common_ffi`）の
/// 双方で同一のテーブル定義・トランザクション制御を提供する。
class AppDatabase {
  /// トラックテーブル名
  static const String tracksTable = 'tracks';

  /// プレイリストテーブル名
  static const String playlistsTable = 'playlists';

  /// プレイリスト・トラック中間テーブル名
  static const String playlistTracksTable = 'playlist_tracks';

  /// アプリ設定テーブル名
  static const String settingsTable = 'settings';

  final DatabaseFactory? _customFactory;
  final String? _customPath;
  Database? _database;
  Future<Database>? _openingFuture;

  /// [AppDatabase] インスタンスを生成する。
  ///
  /// テスト時は `databaseFactory: databaseFactoryFfi` および
  /// `dbPath: inMemoryDatabasePath` を渡すことで分離されたメモリDBを利用できる。
  ///
  /// @param databaseFactory 明示的に使用する [DatabaseFactory]（省略時はグローバル既定値）
  /// @param dbPath 明示的なDBファイルパス（省略時はプラットフォーム既定のDBディレクトリ配下）
  AppDatabase({
    DatabaseFactory? databaseFactory,
    String? dbPath,
  })  : _customFactory = databaseFactory,
        _customPath = dbPath;

  /// 開かれた [Database] インスタンスを取得する（未接続時は自動的に開く）。
  ///
  /// @return 利用可能な [Database] インスタンス
  Future<Database> get database async {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      return existing;
    }
    final inFlight = _openingFuture;
    if (inFlight != null) {
      return inFlight;
    }

    final future = _openDatabase();
    _openingFuture = future;
    try {
      final db = await future;
      _database = db;
      return db;
    } finally {
      _openingFuture = null;
    }
  }

  Future<Database> _openDatabase() async {
    final factory = _customFactory ?? databaseFactory;
    final resolvedPath = await _resolveDatabasePath(factory);

    final isInMemory = resolvedPath == inMemoryDatabasePath;
    if (!isInMemory) {
      if (_customPath == null && !kIsWeb && Platform.isWindows) {
        await _migrateWindowsLegacyDatabase(resolvedPath);
      }
      // インストール先やZIP展開先の権限・未作成フォルダによる SqliteException(14) を防ぐため親ディレクトリを確実に作成する
      final parentDir = Directory(p.dirname(resolvedPath));
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
    }

    return factory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: AppConstants.databaseVersion,
        // インメモリDBテスト同士で状態が混ざるのを防ぐため singleInstance を false にする
        singleInstance: !isInMemory,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      ),
    );
  }

  /// 旧アプリ名（`シンプル省電力音楽プレーヤー`）のデータベースを新パスへ自動コピー移行する。
  ///
  /// 移行先のDBファイルがまだ存在せず、かつ移行元の旧DBファイルが存在する場合にのみ、
  /// 移行先の親ディレクトリを作成した上で本体および `-wal` / `-shm` ファイルをコピーする。
  ///
  /// @param targetDbPath 新規データベースファイルのフルパス
  /// @param legacyDbPath 旧データベースファイルのフルパス
  /// @return 移行コピーを実行した場合は true、不要（新DBが既存または旧DBが存在しない）場合は false
  static Future<bool> migrateLegacyDatabaseIfNeeded({
    required String targetDbPath,
    required String legacyDbPath,
  }) async {
    if (targetDbPath == legacyDbPath) {
      return false;
    }

    final targetFile = File(targetDbPath);
    if (await targetFile.exists()) {
      return false;
    }

    final legacyFile = File(legacyDbPath);
    if (!await legacyFile.exists()) {
      return false;
    }

    final parentDir = targetFile.parent;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }

    await legacyFile.copy(targetDbPath);

    for (final suffix in const ['-wal', '-shm']) {
      final legacySidecar = File('$legacyDbPath$suffix');
      if (await legacySidecar.exists()) {
        await legacySidecar.copy('$targetDbPath$suffix');
      }
    }

    return true;
  }

  Future<void> _migrateWindowsLegacyDatabase(String targetDbPath) async {
    try {
      final candidates = <String>[];
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        candidates.add(
          p.join(
            appData,
            'com.simpleaudio',
            'シンプル省電力音楽プレーヤー',
            'databases',
            AppConstants.databaseFileName,
          ),
        );
      }

      // getApplicationSupportDirectory() 基準の兄弟フォルダも候補に含める
      final appSupportParent = p.dirname(p.dirname(p.dirname(targetDbPath)));
      final siblingLegacy = p.join(
        appSupportParent,
        'シンプル省電力音楽プレーヤー',
        'databases',
        AppConstants.databaseFileName,
      );
      if (!candidates.contains(siblingLegacy)) {
        candidates.add(siblingLegacy);
      }

      for (final legacyPath in candidates) {
        final migrated = await migrateLegacyDatabaseIfNeeded(
          targetDbPath: targetDbPath,
          legacyDbPath: legacyPath,
        );
        if (migrated) {
          break;
        }
      }
    } catch (_) {
      // 旧DBコピーに失敗しても新規DB起動自体は継続できるよう安全に無視する
    }
  }

  /// 実行プラットフォームに応じた安全なデータベースファイルパスを解決する。
  ///
  /// デスクトップ環境では書き込み権限のあるアプリケーションサポートディレクトリ配下を使用し、
  /// Platform Channel 未接続時（テスト等）は `APPDATA` または `factory.getDatabasesPath()` へフォールバックする。
  ///
  /// @param factory 使用する [DatabaseFactory]
  /// @return 解決されたデータベースファイルのフルパス（または `:memory:`）
  Future<String> _resolveDatabasePath(DatabaseFactory factory) async {
    if (_customPath != null) {
      return _customPath;
    }

    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      try {
        final supportDir = await getApplicationSupportDirectory();
        return p.join(
          supportDir.path,
          'databases',
          AppConstants.databaseFileName,
        );
      } catch (_) {
        if (Platform.isWindows) {
          final appData = Platform.environment['APPDATA'];
          if (appData != null && appData.isNotEmpty) {
            return p.join(
              appData,
              'SimpleAudioPlayer',
              'databases',
              AppConstants.databaseFileName,
            );
          }
        }
        return p.join(
          await factory.getDatabasesPath(),
          AppConstants.databaseFileName,
        );
      }
    }

    return p.join(
      await factory.getDatabasesPath(),
      AppConstants.databaseFileName,
    );
  }

  Future<void> _onConfigure(Database db) async {
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE $tracksTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        file_path TEXT NOT NULL UNIQUE,
        title TEXT NOT NULL,
        artist TEXT NOT NULL DEFAULT '',
        album TEXT NOT NULL DEFAULT '',
        duration_ms INTEGER NOT NULL DEFAULT 0,
        folder_path TEXT NOT NULL DEFAULT '',
        track_number INTEGER,
        file_size INTEGER,
        last_modified_ms INTEGER,
        bitrate_kbps INTEGER
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_tracks_title ON $tracksTable (title)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_artist ON $tracksTable (artist)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_album ON $tracksTable (album)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_folder ON $tracksTable (folder_path)',
    );

    await db.execute('''
      CREATE TABLE $playlistsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        created_at_ms INTEGER,
        updated_at_ms INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE $playlistTracksTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id INTEGER NOT NULL,
        track_id INTEGER NOT NULL,
        position INTEGER NOT NULL,
        FOREIGN KEY (playlist_id) REFERENCES $playlistsTable (id) ON DELETE CASCADE,
        FOREIGN KEY (track_id) REFERENCES $tracksTable (id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_playlist_tracks_order '
      'ON $playlistTracksTable (playlist_id, position)',
    );

    await db.execute('''
      CREATE TABLE $settingsTable (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  /// 既存データベースのスキーマバージョンアップグレードを安全に実行する。
  ///
  /// @param db 対象データベース接続
  /// @param oldVersion アップグレード前のスキーマバージョン
  /// @param newVersion アップグレード後のスキーマバージョン
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      final columns = await db.rawQuery('PRAGMA table_info($tracksTable)');
      final hasBitrateColumn =
          columns.any((row) => row['name'] == 'bitrate_kbps');
      if (!hasBitrateColumn) {
        await db.execute(
          'ALTER TABLE $tracksTable ADD COLUMN bitrate_kbps INTEGER',
        );
      }
    }
  }

  /// データベース接続を安全にクローズする。
  ///
  /// @return クローズ完了Future
  Future<void> close() async {
    final db = _database;
    _database = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}
