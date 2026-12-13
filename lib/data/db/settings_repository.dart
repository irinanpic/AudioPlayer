import 'package:sqflite/sqflite.dart';

import '../models/app_settings.dart';
import 'app_database.dart';

/// アプリケーション設定の永続化（読み込み・保存）を担当するリポジトリクラス。
class SettingsRepository {
  final AppDatabase _appDatabase;

  /// [SettingsRepository] を生成する。
  ///
  /// @param appDatabase データベース接続管理インスタンス
  SettingsRepository(this._appDatabase);

  /// 永続化されているすべての設定を読み込み、[AppSettings] を復元する。
  ///
  /// 未保存キーについては [AppSettings] の既定値が適用される。
  ///
  /// @return 読み込まれた [AppSettings]
  Future<AppSettings> loadSettings() async {
    final db = await _appDatabase.database;
    final rows = await db.query(AppDatabase.settingsTable);
    final map = <String, String>{
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
    return AppSettings.fromSettingsMap(map);
  }

  /// [AppSettings] の全項目をトランザクション内で一括保存する。
  ///
  /// @param settings 保存対象の [AppSettings]
  /// @return 保存完了Future
  Future<void> saveSettings(AppSettings settings) async {
    final db = await _appDatabase.database;
    final map = settings.toSettingsMap();

    await db.transaction((txn) async {
      for (final entry in map.entries) {
        await txn.insert(
          AppDatabase.settingsTable,
          {'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  /// 任意の設定キー1件を保存する。
  ///
  /// @param key 設定キー
  /// @param value 設定値文字列
  /// @return 保存完了Future
  Future<void> setValue(String key, String value) async {
    final db = await _appDatabase.database;
    await db.insert(
      AppDatabase.settingsTable,
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 任意の設定キー1件を取得する。
  ///
  /// @param key 設定キー
  /// @return 設定値（未登録時は null）
  Future<String?> getValue(String key) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.settingsTable,
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String;
  }
}
