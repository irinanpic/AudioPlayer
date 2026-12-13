import 'package:sqflite/sqflite.dart';

import '../models/track.dart';
import 'app_database.dart';

/// 楽曲メタデータキャッシュの読み書き・検索を担当するリポジトリクラス。
///
/// 初回および手動スキャン時に抽出したタグ情報を SQLite にキャッシュし、
/// キーワード検索やフォルダ／アーティスト／アルバム別の高速取得を提供する。
class TrackRepository {
  final AppDatabase _appDatabase;

  /// [TrackRepository] を生成する。
  ///
  /// @param appDatabase データベース接続管理インスタンス
  TrackRepository(this._appDatabase);

  /// キャッシュ済みの全楽曲を取得する。
  ///
  /// @return アルバム・トラック番号・タイトル順に並んだ [Track] 一覧
  Future<List<Track>> getAllTracks() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.tracksTable,
      orderBy:
          'album COLLATE NOCASE ASC, COALESCE(track_number, 999999) ASC, title COLLATE NOCASE ASC',
    );
    return rows.map(Track.fromMap).toList();
  }

  /// タイトル・アーティスト・アルバム・パスを対象にキーワード検索を行う。
  ///
  /// 検索語が空または空白のみの場合は全曲を返す。
  ///
  /// @param keyword 検索キーワード
  /// @return 一致した [Track] 一覧
  Future<List<Track>> searchTracks(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      return getAllTracks();
    }

    final db = await _appDatabase.database;
    final escaped = _escapeLikePattern(trimmed);
    final pattern = '%$escaped%';

    final rows = await db.query(
      AppDatabase.tracksTable,
      where:
          "title LIKE ? ESCAPE '\\' OR artist LIKE ? ESCAPE '\\' "
          "OR album LIKE ? ESCAPE '\\' OR file_path LIKE ? ESCAPE '\\'",
      whereArgs: [pattern, pattern, pattern, pattern],
      orderBy: 'title COLLATE NOCASE ASC, artist COLLATE NOCASE ASC',
    );
    return rows.map(Track.fromMap).toList();
  }

  /// ファイルパスでキャッシュ済み楽曲を1件取得する。
  ///
  /// @param filePath 音声ファイルパス
  /// @return 該当する [Track]（存在しない場合は null）
  Future<Track?> getTrackByPath(String filePath) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.tracksTable,
      where: 'file_path = ?',
      whereArgs: [filePath],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Track.fromMap(rows.first);
  }

  /// 主キーIDでキャッシュ済み楽曲を1件取得する。
  ///
  /// @param id トラックID
  /// @return 該当する [Track]（存在しない場合は null）
  Future<Track?> getTrackById(int id) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.tracksTable,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Track.fromMap(rows.first);
  }

  /// 楽曲1件を新規登録または既存更新する（`file_path` 一致時は既存IDを維持）。
  ///
  /// @param track 保存する [Track]
  /// @return 割り当てられた（または既存の）トラックID
  Future<int> upsertTrack(Track track) async {
    final db = await _appDatabase.database;
    return _upsertTrackWithExecutor(db, track);
  }

  /// スキャン結果でキャッシュを同期更新する。
  ///
  /// `INSERT OR REPLACE` を使うと主キーIDが再発行されて `ON DELETE CASCADE` で
  /// プレイリスト紐づけが消えてしまうため、既存 `file_path` に対しては `UPDATE` を実行し、
  /// 消滅したファイルのみ `DELETE` することで既存プレイリストとの整合性を保つ。
  ///
  /// @param scannedTracks 最新スキャンで検出された楽曲一覧
  /// @return 同期後にDBへ保存されている最新 [Track] 一覧
  Future<List<Track>> syncScannedTracks(List<Track> scannedTracks) async {
    final db = await _appDatabase.database;

    await db.transaction((txn) async {
      final existingRows = await txn.query(
        AppDatabase.tracksTable,
        columns: ['id', 'file_path'],
      );
      final existingIdByPath = <String, int>{
        for (final row in existingRows)
          row['file_path'] as String: row['id'] as int,
      };

      final scannedPaths = <String>{};
      for (final track in scannedTracks) {
        scannedPaths.add(track.filePath);
        final existingId = existingIdByPath[track.filePath];
        final values = track.toMap()..remove('id');
        if (existingId != null) {
          await txn.update(
            AppDatabase.tracksTable,
            values,
            where: 'id = ?',
            whereArgs: [existingId],
          );
        } else {
          await txn.insert(AppDatabase.tracksTable, values);
        }
      }

      // スキャン結果から消えたファイルを削除する
      for (final entry in existingIdByPath.entries) {
        if (!scannedPaths.contains(entry.key)) {
          await txn.delete(
            AppDatabase.tracksTable,
            where: 'id = ?',
            whereArgs: [entry.value],
          );
        }
      }
    });

    return getAllTracks();
  }

  /// 全トラックのキャッシュを削除する。
  ///
  /// @return 削除された行数
  Future<int> deleteAllTracks() async {
    final db = await _appDatabase.database;
    return db.delete(AppDatabase.tracksTable);
  }

  /// キャッシュ内のユニークなフォルダパス一覧を取得する。
  ///
  /// @return ソート済みフォルダパス一覧
  Future<List<String>> getFolders() async {
    final db = await _appDatabase.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT folder_path FROM ${AppDatabase.tracksTable} '
      'WHERE folder_path != \'\' ORDER BY folder_path COLLATE NOCASE ASC',
    );
    return rows.map((r) => r['folder_path'] as String).toList();
  }

  /// キャッシュ内のユニークなアーティスト名一覧を取得する。
  ///
  /// @return ソート済みアーティスト名一覧
  Future<List<String>> getArtists() async {
    final db = await _appDatabase.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT artist FROM ${AppDatabase.tracksTable} '
      'ORDER BY artist COLLATE NOCASE ASC',
    );
    return rows.map((r) => (r['artist'] as String?) ?? '').toList();
  }

  /// キャッシュ内のユニークなアルバム名一覧を取得する。
  ///
  /// @return ソート済みアルバム名一覧
  Future<List<String>> getAlbums() async {
    final db = await _appDatabase.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT album FROM ${AppDatabase.tracksTable} '
      'ORDER BY album COLLATE NOCASE ASC',
    );
    return rows.map((r) => (r['album'] as String?) ?? '').toList();
  }

  /// 指定された [DatabaseExecutor] 上でトラックをUpsertする内部ヘルパー。
  Future<int> _upsertTrackWithExecutor(
    DatabaseExecutor executor,
    Track track,
  ) async {
    final existing = await executor.query(
      AppDatabase.tracksTable,
      columns: ['id'],
      where: 'file_path = ?',
      whereArgs: [track.filePath],
      limit: 1,
    );
    final values = track.toMap()..remove('id');
    if (existing.isNotEmpty) {
      final existingId = existing.first['id'] as int;
      await executor.update(
        AppDatabase.tracksTable,
        values,
        where: 'id = ?',
        whereArgs: [existingId],
      );
      return existingId;
    }
    return executor.insert(AppDatabase.tracksTable, values);
  }

  String _escapeLikePattern(String input) {
    return input
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');
  }
}
