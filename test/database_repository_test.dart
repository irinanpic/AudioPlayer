import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:simple_audio_player/data/db/app_database.dart';
import 'package:simple_audio_player/data/db/playlist_repository.dart';
import 'package:simple_audio_player/data/db/settings_repository.dart';
import 'package:simple_audio_player/data/db/track_repository.dart';
import 'package:simple_audio_player/data/engines/audio_engine.dart';
import 'package:simple_audio_player/data/models/app_settings.dart';
import 'package:simple_audio_player/data/models/track.dart';
import 'package:simple_audio_player/data/services/artwork_service.dart';
import 'package:simple_audio_player/data/services/library_scanner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('SQLite インメモリDB リポジトリ統合テスト', () {
    late AppDatabase appDatabase;
    late TrackRepository trackRepo;
    late PlaylistRepository playlistRepo;
    late SettingsRepository settingsRepo;

    setUp(() {
      appDatabase = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: inMemoryDatabasePath,
      );
      trackRepo = TrackRepository(appDatabase);
      playlistRepo = PlaylistRepository(appDatabase);
      settingsRepo = SettingsRepository(appDatabase);
    });

    tearDown(() async {
      await appDatabase.close();
    });

    test('TrackRepository: キャッシュ登録・検索（特殊文字含む）・カテゴリ取得が動作すること', () async {
      final t1 = const Track(
        filePath: 'C:/Music/AlbumA/01_朝露.mp3',
        title: '朝露のメロディ',
        artist: '佐藤花子',
        album: 'Morning_100%',
        durationMs: 200000,
        folderPath: 'C:/Music/AlbumA',
        trackNumber: 1,
      );
      final t2 = const Track(
        filePath: 'C:/Music/AlbumB/02_夜風.flac',
        title: '夜風のブルース',
        artist: '鈴木太郎',
        album: 'Night Drive',
        durationMs: 240000,
        folderPath: 'C:/Music/AlbumB',
        trackNumber: 2,
      );
      final t3 = const Track(
        filePath: 'C:/Music/AlbumA/02_木陰.wav',
        title: '木陰でひと休み',
        artist: '佐藤花子',
        album: 'Morning_100%',
        durationMs: 180000,
        folderPath: 'C:/Music/AlbumA',
        trackNumber: 2,
      );

      final id1 = await trackRepo.upsertTrack(t1);
      final id2 = await trackRepo.upsertTrack(t2);
      final id3 = await trackRepo.upsertTrack(t3);
      expect(id1, greaterThan(0));
      expect(id2, greaterThan(id1));
      expect(id3, greaterThan(id2));

      // 同一 filePath で Upsert した場合はIDが維持されメタデータだけ更新されること
      final updatedId1 = await trackRepo.upsertTrack(
        t1.copyWith(title: '朝露のメロディ (Remaster)'),
      );
      expect(updatedId1, id1);

      final all = await trackRepo.getAllTracks();
      expect(all.length, 3);
      expect(all.first.title, '朝露のメロディ (Remaster)');

      // 空検索は全件返却
      expect((await trackRepo.searchTracks('   ')).length, 3);

      // キーワード検索（アーティスト名）
      final satoTracks = await trackRepo.searchTracks('佐藤');
      expect(satoTracks.length, 2);

      // LIKE 特殊文字（% や _）を含む検索がワイルドカード誤爆しないこと
      final specialTracks = await trackRepo.searchTracks('100%');
      expect(specialTracks.length, 2);
      expect((await trackRepo.searchTracks('100%_xyz')).length, 0);

      // ユニーク一覧取得
      expect(await trackRepo.getFolders(), [
        'C:/Music/AlbumA',
        'C:/Music/AlbumB',
      ]);
      expect(await trackRepo.getArtists(), ['佐藤花子', '鈴木太郎']);
      expect(await trackRepo.getAlbums(), ['Morning_100%', 'Night Drive']);
    });

    test('TrackRepository.syncScannedTracks でプレイリスト紐づけを維持しつつ差分同期できること', () async {
      final t1 = const Track(
        filePath: 'C:/Music/keep.mp3',
        title: '残る曲',
        durationMs: 100000,
      );
      final t2 = const Track(
        filePath: 'C:/Music/remove.mp3',
        title: '消える曲',
        durationMs: 120000,
      );

      final keepId = await trackRepo.upsertTrack(t1);
      await trackRepo.upsertTrack(t2);

      final pl = await playlistRepo.createPlaylist(
        '保持テスト',
        initialTracks: [t1, t2],
      );
      expect(pl.tracks.length, 2);

      // 再スキャン結果: t1はタイトル更新で残存、t2は削除、t3が新規追加
      final synced = await trackRepo.syncScannedTracks([
        t1.copyWith(title: '残る曲・更新'),
        const Track(
          filePath: 'C:/Music/added.mp3',
          title: '新曲',
          durationMs: 150000,
        ),
      ]);

      expect(synced.length, 2);
      final reloadedKeep = await trackRepo.getTrackByPath('C:/Music/keep.mp3');
      expect(reloadedKeep?.id, keepId);
      expect(reloadedKeep?.title, '残る曲・更新');

      // プレイリスト側でも t1 の紐づけが残っており、削除された t2 だけ除かれること
      final reloadedPlaylist = await playlistRepo.getPlaylistById(pl.id!);
      expect(reloadedPlaylist, isNotNull);
      expect(reloadedPlaylist!.tracks.length, 1);
      expect(reloadedPlaylist.tracks.first.id, keepId);
      expect(reloadedPlaylist.tracks.first.title, '残る曲・更新');
    });

    test('PlaylistRepository: CRUD・曲追加/削除・並び替えが正しく動作すること', () async {
      final tracks = List<Track>.generate(
        4,
        (i) => Track(
          filePath: 'C:/Music/song_$i.mp3',
          title: '曲$i',
          durationMs: (i + 1) * 60000,
        ),
      );
      for (final t in tracks) {
        await trackRepo.upsertTrack(t);
      }

      // 作成
      final created = await playlistRepo.createPlaylist(
        '  マイリスト  ',
        initialTracks: [tracks[0], tracks[1]],
      );
      expect(created.id, isNotNull);
      expect(created.name, 'マイリスト');
      expect(created.tracks.map((e) => e.title).toList(), ['曲0', '曲1']);

      // 名称変更
      await playlistRepo.renamePlaylist(created.id!, 'ドライブ用');
      var fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(fetched?.name, 'ドライブ用');

      // 曲追加
      await playlistRepo.addTracksToPlaylist(created.id!, [tracks[2], tracks[3]]);
      fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(
        fetched?.tracks.map((e) => e.title).toList(),
        ['曲0', '曲1', '曲2', '曲3'],
      );

      // 並び替え: 先頭(0) -> 末尾付近(2)へ移動
      await playlistRepo.reorderTrack(created.id!, 0, 2);
      fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(
        fetched?.tracks.map((e) => e.title).toList(),
        ['曲1', '曲2', '曲0', '曲3'],
      );

      // 並び替え: 末尾(3) -> 先頭(0)へ移動
      await playlistRepo.reorderTrack(created.id!, 3, 0);
      fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(
        fetched?.tracks.map((e) => e.title).toList(),
        ['曲3', '曲1', '曲2', '曲0'],
      );

      // インデックス指定削除
      await playlistRepo.removeTrackAt(created.id!, 1);
      fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(
        fetched?.tracks.map((e) => e.title).toList(),
        ['曲3', '曲2', '曲0'],
      );

      // 置換
      await playlistRepo.replacePlaylistTracks(created.id!, [tracks[1]]);
      fetched = await playlistRepo.getPlaylistById(created.id!);
      expect(fetched?.tracks.map((e) => e.title).toList(), ['曲1']);

      // 削除
      await playlistRepo.deletePlaylist(created.id!);
      expect(await playlistRepo.getPlaylistById(created.id!), isNull);
      expect(await playlistRepo.getAllPlaylists(), isEmpty);
    });

    test('SettingsRepository: アプリ設定の保存と復元が行えること', () async {
      final initial = await settingsRepo.loadSettings();
      expect(initial, const AppSettings());

      const updated = AppSettings(
        musicFolderPaths: ['D:/Audio/Collection', 'E:/HiRes'],
        selectedCharacterId: 'pixel_runner',
        powerSavingMode: true,
        isDarkMode: false,
        playMode: PlayMode.shuffle,
        volume: 0.75,
        showWaveformVisualizer: false,
        enableCharacterBackground: false,
        keepAnimatingWhenUnfocused: false,
        characterSize: 96.0,
        widgetCharacterId: 'horn_girl',
        widgetPlayingMotionKey: 'on_seek_fast',
        widgetIdleMotionKey: 'sleep',
        widgetAnimationEnabled: false,
      );
      await settingsRepo.saveSettings(updated);

      final loaded = await settingsRepo.loadSettings();
      expect(loaded, updated);
      expect(loaded.hashCode, updated.hashCode);
      expect(loaded.musicRootPath, 'D:/Audio/Collection');

      // copyWith のクリアフラグが機能すること
      final cleared = updated.copyWith(
        clearWidgetCharacterId: true,
        clearWidgetPlayingMotionKey: true,
        clearWidgetIdleMotionKey: true,
        widgetAnimationEnabled: true,
      );
      expect(cleared.widgetCharacterId, isNull);
      expect(cleared.widgetPlayingMotionKey, isNull);
      expect(cleared.widgetIdleMotionKey, isNull);
      expect(cleared.widgetAnimationEnabled, isTrue);

      // 旧バージョン (music_root_path のみ) からの自動移行を確認
      final legacyMigrated = AppSettings.fromSettingsMap({
        'music_root_path': 'C:/LegacyMusic',
        'volume': '1.5', // 0..1 クランプ確認
        'character_size': '200', // 48..108 クランプ確認
      });
      expect(legacyMigrated.musicFolderPaths, ['C:/LegacyMusic']);
      expect(legacyMigrated.musicRootPath, 'C:/LegacyMusic');
      expect(legacyMigrated.volume, 1.0);
      expect(legacyMigrated.characterSize, 108.0);
    });

    test('Track.audioFormatBadge と DB v1 -> v2 マイグレーションが既存データを維持すること', () async {
      expect(
        const Track(
          filePath: 'C:/Music/a.mp3',
          title: 'A',
          bitrateKbps: 320,
        ).audioFormatBadge,
        'MP3 320kbps',
      );
      expect(
        const Track(filePath: 'C:/Music/b.flac', title: 'B').audioFormatBadge,
        'FLAC',
      );
      expect(
        const Track(filePath: 'C:/Music/noext', title: 'C').audioFormatBadge,
        '',
      );

      final tempDir = await Directory.systemTemp.createTemp('db_v1_to_v2_');
      final dbFilePath = p.join(tempDir.path, 'legacy_v1.db');
      try {
        // v1 スキーマを手動作成して1曲保存してから close
        final v1Db = await databaseFactoryFfi.openDatabase(
          dbFilePath,
          options: OpenDatabaseOptions(
            version: 1,
            singleInstance: false,
            onCreate: (db, version) async {
              await db.execute('''
                CREATE TABLE tracks (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  file_path TEXT NOT NULL UNIQUE,
                  title TEXT NOT NULL,
                  artist TEXT NOT NULL DEFAULT '',
                  album TEXT NOT NULL DEFAULT '',
                  duration_ms INTEGER NOT NULL DEFAULT 0,
                  folder_path TEXT NOT NULL DEFAULT '',
                  track_number INTEGER,
                  file_size INTEGER,
                  last_modified_ms INTEGER
                )
              ''');
              await db.execute('''
                CREATE TABLE playlists (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  name TEXT NOT NULL,
                  created_at_ms INTEGER,
                  updated_at_ms INTEGER
                )
              ''');
              await db.execute('''
                CREATE TABLE playlist_tracks (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  playlist_id INTEGER NOT NULL,
                  track_id INTEGER NOT NULL,
                  position INTEGER NOT NULL
                )
              ''');
              await db.execute('''
                CREATE TABLE settings (
                  key TEXT PRIMARY KEY,
                  value TEXT NOT NULL
                )
              ''');
              await db.insert('tracks', {
                'file_path': 'C:/Music/old.mp3',
                'title': '旧DB曲',
                'artist': '旧歌手',
                'album': '旧アルバム',
                'duration_ms': 100000,
                'folder_path': 'C:/Music',
              });
            },
          ),
        );
        await v1Db.close();

        // AppDatabase (v2) で開くと onUpgrade が実行され、既存曲保持＋bitrate_kbps 利用可能
        final upgradedDb = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          dbPath: dbFilePath,
        );
        try {
          final upgradedTrackRepo = TrackRepository(upgradedDb);
          final existing = await upgradedTrackRepo.getAllTracks();
          expect(existing.length, 1);
          expect(existing.first.title, '旧DB曲');
          expect(existing.first.bitrateKbps, isNull);

          await upgradedTrackRepo.upsertTrack(
            const Track(
              filePath: 'C:/Music/new.flac',
              title: '新DB曲',
              bitrateKbps: 1411,
            ),
          );
          final reloaded = await upgradedTrackRepo.getTrackByPath('C:/Music/new.flac');
          expect(reloaded?.bitrateKbps, 1411);
          expect(reloaded?.audioFormatBadge, 'FLAC 1411kbps');
        } finally {
          await upgradedDb.close();
        }
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('LibraryScanner.scanDirectories で重複パス排除され、ArtworkService でカバー画像フォールバックが動作すること', () async {
      final tempDir = await Directory.systemTemp.createTemp('scanner_art_test_');
      try {
        final parentFolder = Directory(p.join(tempDir.path, 'MusicRoot'));
        final childFolder = Directory(p.join(parentFolder.path, 'SubAlbum'));
        await childFolder.create(recursive: true);

        final trackFile = File(p.join(childFolder.path, 'sample.mp3'));
        await trackFile.writeAsBytes([0x00, 0x01, 0x02]);

        // カバー画像フォールバック用 cover.jpg を配置
        final coverBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02]);
        await File(p.join(childFolder.path, 'Cover.JPG')).writeAsBytes(coverBytes);

        // 親子フォルダ両方渡しても1曲だけ検出されること
        const scanner = LibraryScanner();
        final scanned = await scanner.scanDirectories([
          parentFolder.path,
          childFolder.path,
        ]);
        expect(scanned.length, 1);
        expect(scanned.first.title, 'sample');

        // ArtworkService でフォルダカバー画像が読み込まれキャッシュされること
        final artworkService = ArtworkService();
        final loadedArt = await artworkService.loadArtwork(scanned.first);
        expect(loadedArt, coverBytes);

        // カバーファイルを消してもメモリキャッシュから返却されること
        await File(p.join(childFolder.path, 'Cover.JPG')).delete();
        expect(await artworkService.loadArtwork(scanned.first), coverBytes);

        // キャッシュクリア後は null（ネガティブキャッシュ）になること
        artworkService.clearCache();
        expect(await artworkService.loadArtwork(scanned.first), isNull);
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('未作成のネストされたディレクトリ（日本語パス含む）でも親フォルダを自動作成してDBを読み書きできること', () async {
      final tempDir = await Directory.systemTemp.createTemp('app_db_nested_');
      final nestedDbPath = p.join(
        tempDir.path,
        'ネスト階層',
        'シンプル省電力音楽プレーヤー',
        'databases',
        'nested_player.db',
      );
      final fileDb = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: nestedDbPath,
      );
      try {
        expect(await Directory(p.dirname(nestedDbPath)).exists(), isFalse);

        final fileTrackRepo = TrackRepository(fileDb);
        final fileSettingsRepo = SettingsRepository(fileDb);

        final trackId = await fileTrackRepo.upsertTrack(
          const Track(
            filePath: 'C:/Music/nested_test.mp3',
            title: 'ネストDBテスト曲',
            durationMs: 123000,
          ),
        );
        expect(trackId, greaterThan(0));
        expect(await File(nestedDbPath).exists(), isTrue);

        await fileSettingsRepo.saveSettings(
          const AppSettings(selectedCharacterId: 'pixel_runner'),
        );
        final loadedSettings = await fileSettingsRepo.loadSettings();
        expect(loadedSettings.selectedCharacterId, 'pixel_runner');

        final tracks = await fileTrackRepo.getAllTracks();
        expect(tracks.length, 1);
        expect(tracks.first.title, 'ネストDBテスト曲');
      } finally {
        await fileDb.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('AppDatabase.migrateLegacyDatabaseIfNeeded で旧DB（-wal/-shm含む）が自動移行され既存新DBは上書きされないこと', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_legacy_migrate_');
      try {
        final legacyDbPath = p.join(
          tempDir.path,
          'シンプル省電力音楽プレーヤー',
          'databases',
          'simple_audio_player.db',
        );
        final targetDbPath = p.join(
          tempDir.path,
          'StepTune',
          'databases',
          'simple_audio_player.db',
        );

        await Directory(p.dirname(legacyDbPath)).create(recursive: true);
        await File(legacyDbPath).writeAsBytes([1, 2, 3, 4]);
        await File('$legacyDbPath-wal').writeAsBytes([5, 6]);
        await File('$legacyDbPath-shm').writeAsBytes([7, 8]);

        // 初回: 移行が実行されること
        final migrated = await AppDatabase.migrateLegacyDatabaseIfNeeded(
          targetDbPath: targetDbPath,
          legacyDbPath: legacyDbPath,
        );
        expect(migrated, isTrue);
        expect(await File(targetDbPath).readAsBytes(), [1, 2, 3, 4]);
        expect(await File('$targetDbPath-wal').readAsBytes(), [5, 6]);
        expect(await File('$targetDbPath-shm').readAsBytes(), [7, 8]);

        // 既に新DBが存在する場合は上書きせず false を返すこと
        await File(targetDbPath).writeAsBytes([99, 99]);
        final migratedAgain = await AppDatabase.migrateLegacyDatabaseIfNeeded(
          targetDbPath: targetDbPath,
          legacyDbPath: legacyDbPath,
        );
        expect(migratedAgain, isFalse);
        expect(await File(targetDbPath).readAsBytes(), [99, 99]);
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
