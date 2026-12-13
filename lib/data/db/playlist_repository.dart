import 'package:sqflite/sqflite.dart';

import '../models/playlist.dart';
import '../models/track.dart';
import 'app_database.dart';

/// プレイリストの作成・名称変更・削除および収録曲の追加・削除・並び替えを担うリポジトリ。
class PlaylistRepository {
  final AppDatabase _appDatabase;

  /// [PlaylistRepository] を生成する。
  ///
  /// @param appDatabase データベース接続管理インスタンス
  PlaylistRepository(this._appDatabase);

  /// 全プレイリストを収録曲一覧付きで取得する。
  ///
  /// @return すべての [Playlist] 一覧
  Future<List<Playlist>> getAllPlaylists() async {
    final db = await _appDatabase.database;
    final playlistRows = await db.query(
      AppDatabase.playlistsTable,
      orderBy: 'id ASC',
    );

    final result = <Playlist>[];
    for (final row in playlistRows) {
      final playlistId = row['id'] as int;
      final tracks = await _fetchPlaylistTracks(db, playlistId);
      result.add(Playlist.fromMap(row, tracks: tracks));
    }
    return result;
  }

  /// 指定IDのプレイリストを収録曲付きで取得する。
  ///
  /// @param playlistId プレイリストID
  /// @return 該当する [Playlist]（存在しない場合は null）
  Future<Playlist?> getPlaylistById(int playlistId) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.playlistsTable,
      where: 'id = ?',
      whereArgs: [playlistId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final tracks = await _fetchPlaylistTracks(db, playlistId);
    return Playlist.fromMap(rows.first, tracks: tracks);
  }

  /// 新しいプレイリストを作成する。
  ///
  /// @param name プレイリスト名
  /// @param initialTracks 初期収録トラック一覧（任意）
  /// @return 作成された [Playlist]（DB割り当て済みIDとトラックを保持）
  Future<Playlist> createPlaylist(
    String name, {
    List<Track> initialTracks = const [],
  }) async {
    final db = await _appDatabase.database;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    final createdId = await db.transaction((txn) async {
      final playlistId = await txn.insert(
        AppDatabase.playlistsTable,
        {
          'name': name.trim(),
          'created_at_ms': nowMs,
          'updated_at_ms': nowMs,
        },
      );

      for (var i = 0; i < initialTracks.length; i++) {
        final trackId = await _ensureTrackId(txn, initialTracks[i]);
        await txn.insert(AppDatabase.playlistTracksTable, {
          'playlist_id': playlistId,
          'track_id': trackId,
          'position': i,
        });
      }
      return playlistId;
    });

    return (await getPlaylistById(createdId))!;
  }

  /// プレイリストの名称を変更する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param newName 新しいプレイリスト名
  /// @return 更新完了Future
  Future<void> renamePlaylist(int playlistId, String newName) async {
    final db = await _appDatabase.database;
    await db.update(
      AppDatabase.playlistsTable,
      {
        'name': newName.trim(),
        'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [playlistId],
    );
  }

  /// プレイリストを削除する（関連する中間テーブルレコードもカスケード削除される）。
  ///
  /// @param playlistId 削除対象プレイリストID
  /// @return 削除完了Future
  Future<void> deletePlaylist(int playlistId) async {
    final db = await _appDatabase.database;
    await db.delete(
      AppDatabase.playlistsTable,
      where: 'id = ?',
      whereArgs: [playlistId],
    );
  }

  /// プレイリスト末尾に1曲追加する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param track 追加する楽曲
  /// @return 追加完了Future
  Future<void> addTrackToPlaylist(int playlistId, Track track) async {
    await addTracksToPlaylist(playlistId, [track]);
  }

  /// プレイリスト末尾に複数曲をまとめて追加する。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param tracks 追加する楽曲リスト
  /// @return 追加完了Future
  Future<void> addTracksToPlaylist(int playlistId, List<Track> tracks) async {
    if (tracks.isEmpty) return;
    final db = await _appDatabase.database;

    await db.transaction((txn) async {
      final maxPosRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(position), -1) AS max_pos '
        'FROM ${AppDatabase.playlistTracksTable} WHERE playlist_id = ?',
        [playlistId],
      );
      var nextPos = (maxPosRows.first['max_pos'] as num).toInt() + 1;

      for (final track in tracks) {
        final trackId = await _ensureTrackId(txn, track);
        await txn.insert(AppDatabase.playlistTracksTable, {
          'playlist_id': playlistId,
          'track_id': trackId,
          'position': nextPos++,
        });
      }

      await txn.update(
        AppDatabase.playlistsTable,
        {'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [playlistId],
      );
    });
  }

  /// プレイリストから指定インデックスの曲を1件削除し、順序番号を詰める。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param index 削除する曲の位置（0始まり）
  /// @return 削除完了Future
  Future<void> removeTrackAt(int playlistId, int index) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        AppDatabase.playlistTracksTable,
        columns: ['id'],
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
        orderBy: 'position ASC, id ASC',
      );
      if (index < 0 || index >= rows.length) return;

      final targetRowId = rows[index]['id'] as int;
      await txn.delete(
        AppDatabase.playlistTracksTable,
        where: 'id = ?',
        whereArgs: [targetRowId],
      );

      var pos = 0;
      for (var i = 0; i < rows.length; i++) {
        if (i == index) continue;
        await txn.update(
          AppDatabase.playlistTracksTable,
          {'position': pos++},
          where: 'id = ?',
          whereArgs: [rows[i]['id']],
        );
      }

      await txn.update(
        AppDatabase.playlistsTable,
        {'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [playlistId],
      );
    });
  }

  /// プレイリスト内の曲順をインデックス指定で並び替える。
  ///
  /// [newIndex] はリストから [oldIndex] を抜き取った後の挿入位置
  /// （または `0..length-1` の範囲）として安全に正規化して扱う。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param oldIndex 移動元の位置（0始まり）
  /// @param newIndex 移動先の位置（0始まり）
  /// @return 並び替え完了Future
  Future<void> reorderTrack(
    int playlistId,
    int oldIndex,
    int newIndex,
  ) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        AppDatabase.playlistTracksTable,
        columns: ['id'],
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
        orderBy: 'position ASC, id ASC',
      );
      if (oldIndex < 0 || oldIndex >= rows.length) return;

      final mutableIds = rows.map((r) => r['id'] as int).toList();
      final movedId = mutableIds.removeAt(oldIndex);
      final targetIndex = newIndex.clamp(0, mutableIds.length);
      mutableIds.insert(targetIndex, movedId);

      for (var i = 0; i < mutableIds.length; i++) {
        await txn.update(
          AppDatabase.playlistTracksTable,
          {'position': i},
          where: 'id = ?',
          whereArgs: [mutableIds[i]],
        );
      }

      await txn.update(
        AppDatabase.playlistsTable,
        {'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [playlistId],
      );
    });
  }

  /// プレイリストの収録曲を指定リストで完全に置き換える。
  ///
  /// @param playlistId 対象プレイリストID
  /// @param tracks 新しい収録曲一覧（先頭から順にpositionを採番）
  /// @return 更新完了Future
  Future<void> replacePlaylistTracks(
    int playlistId,
    List<Track> tracks,
  ) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.delete(
        AppDatabase.playlistTracksTable,
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );

      for (var i = 0; i < tracks.length; i++) {
        final trackId = await _ensureTrackId(txn, tracks[i]);
        await txn.insert(AppDatabase.playlistTracksTable, {
          'playlist_id': playlistId,
          'track_id': trackId,
          'position': i,
        });
      }

      await txn.update(
        AppDatabase.playlistsTable,
        {'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [playlistId],
      );
    });
  }

  Future<List<Track>> _fetchPlaylistTracks(
    DatabaseExecutor executor,
    int playlistId,
  ) async {
    final rows = await executor.rawQuery(
      '''
      SELECT t.*
      FROM ${AppDatabase.playlistTracksTable} pt
      INNER JOIN ${AppDatabase.tracksTable} t ON t.id = pt.track_id
      WHERE pt.playlist_id = ?
      ORDER BY pt.position ASC, pt.id ASC
      ''',
      [playlistId],
    );
    return rows.map(Track.fromMap).toList();
  }

  Future<int> _ensureTrackId(DatabaseExecutor executor, Track track) async {
    if (track.id != null) {
      final exists = await executor.query(
        AppDatabase.tracksTable,
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [track.id],
        limit: 1,
      );
      if (exists.isNotEmpty) {
        return track.id!;
      }
    }

    final byPath = await executor.query(
      AppDatabase.tracksTable,
      columns: ['id'],
      where: 'file_path = ?',
      whereArgs: [track.filePath],
      limit: 1,
    );
    if (byPath.isNotEmpty) {
      return byPath.first['id'] as int;
    }

    final values = track.toMap()..remove('id');
    return executor.insert(AppDatabase.tracksTable, values);
  }
}
