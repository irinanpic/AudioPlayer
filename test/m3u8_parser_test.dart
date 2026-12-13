import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:simple_audio_player/core/m3u8_parser.dart';
import 'package:simple_audio_player/core/path_normalizer.dart';
import 'package:simple_audio_player/data/models/playlist.dart';
import 'package:simple_audio_player/data/models/track.dart';

void main() {
  group('PathNormalizer および M3U8Parser テスト', () {
    test(r'音楽ルートからの相対パス生成と \ / / 正規化が正しく動作すること', () {
      const rootWin = r'D:\Music\Library';
      const fileWin = r'D:\Music\Library\J-Pop\お気に入り\夜に駆ける.mp3';

      final rel = PathNormalizer.toRelativePath(fileWin, rootWin);
      expect(rel, 'J-Pop/お気に入り/夜に駆ける.mp3');

      expect(
        PathNormalizer.toPosix(r'Anime\OST\01_オープニング.flac'),
        'Anime/OST/01_オープニング.flac',
      );

      // Windows 形式の区切りへ解決
      expect(
        PathNormalizer.resolveRelativePath(
          'J-Pop/お気に入り/夜に駆ける.mp3',
          r'D:\Music\Library',
          separator: r'\',
        ),
        r'D:\Music\Library\J-Pop\お気に入り\夜に駆ける.mp3',
      );

      // Android (POSIX) 形式の区切りへ解決
      expect(
        PathNormalizer.resolveRelativePath(
          r'J-Pop\お気に入り\夜に駆ける.mp3',
          '/storage/emulated/0/Music',
          separator: '/',
        ),
        '/storage/emulated/0/Music/J-Pop/お気に入り/夜に駆ける.mp3',
      );
    });

    test('M3U8 encode で UTF-8 相対パス形式のテキストが生成されること', () {
      const root = r'C:\Users\arr\Music';
      const playlist = Playlist(
        id: 1,
        name: '通勤リラックス',
        tracks: [
          Track(
            filePath: r'C:\Users\arr\Music\邦楽\春の小川.mp3',
            title: '春の小川',
            artist: 'テスト歌手',
            durationMs: 185400,
          ),
          Track(
            filePath: 'c:/Users/arr/Music/インスト/Rain_Drop.flac',
            title: 'Rain_Drop',
            durationMs: 0,
          ),
        ],
      );

      // 小文字ドライブレターや / 区切り混在も正規化されて相対パス化されること
      final encoded = M3U8Parser.encode(playlist, musicRootPath: root);
      final lines = encoded.trim().split(RegExp(r'\r?\n'));

      expect(lines[0], '#EXTM3U');
      expect(lines[1], '#PLAYLIST:通勤リラックス');
      expect(lines[2], '#EXTINF:185,テスト歌手 - 春の小川');
      expect(lines[3], '邦楽/春の小川.mp3');
      expect(lines[4], '#EXTINF:-1,Rain_Drop');
      expect(lines[5], 'インスト/Rain_Drop.flac');
    });

    test('BOM付き・CRLF/LF混在・\\ / / 混在の M3U8 を正しくパースできること', () {
      const raw = '\uFEFF#EXTM3U\r\n'
          '#PLAYLIST:日本語プレイリスト名\r\n'
          '#EXTINF:240,アーティストA - タイトルA\r\n'
          r'FolderA\SubFolder\曲01.mp3' '\r\n'
          '\n'
          '#EXTINF:120,タイトルB\n'
          'FolderB/曲02.ogg\n';

      final result = M3U8Parser.parseWithMetadata(raw);
      expect(result.playlistName, '日本語プレイリスト名');
      expect(result.entries.length, 2);

      expect(result.entries[0].path, 'FolderA/SubFolder/曲01.mp3');
      expect(result.entries[0].title, 'アーティストA - タイトルA');
      expect(result.entries[0].durationSeconds, 240);

      expect(result.entries[1].path, 'FolderB/曲02.ogg');
      expect(result.entries[1].title, 'タイトルB');
      expect(result.entries[1].durationSeconds, 120);
    });

    test('resolveTracks で既知トラックと突合しつつ未知トラックも補完解決できること', () {
      const knownTrack = Track(
        id: 10,
        filePath: '/storage/emulated/0/Music/アニメ/主題歌.flac',
        title: '主題歌 (DBキャッシュ)',
        artist: '声優ユニット',
        album: 'ベスト盤',
        durationMs: 210000,
        folderPath: '/storage/emulated/0/Music/アニメ',
      );

      const m3u8 = '''
#EXTM3U
#EXTINF:210,主題歌
アニメ\\主題歌.flac
#EXTINF:90,未登録トラック
別フォルダ/新規曲.wav
''';

      final tracks = M3U8Parser.resolveTracks(
        m3u8,
        musicRootPath: '/storage/emulated/0/Music',
        knownTracks: [knownTrack],
        pathSeparator: '/',
      );

      expect(tracks.length, 2);
      // 既知トラックが優先採用されること
      expect(tracks[0].id, 10);
      expect(tracks[0].title, '主題歌 (DBキャッシュ)');
      expect(tracks[0].album, 'ベスト盤');

      // 未知トラックはパスとEXTINFメタデータから生成されること
      expect(tracks[1].id, isNull);
      expect(tracks[1].filePath, '/storage/emulated/0/Music/別フォルダ/新規曲.wav');
      expect(tracks[1].title, '未登録トラック');
      expect(tracks[1].durationMs, 90000);
      expect(tracks[1].folderPath, '/storage/emulated/0/Music/別フォルダ');
    });

    test('UTF-8 日本語パスを含むファイルへの exportToFile / parseFile ラウンドトリップ', () async {
      final tempDir = await Directory.systemTemp.createTemp('m3u8_utf8_test_');
      try {
        final musicRoot = p.join(tempDir.path, '音楽ライブラリ');
        final subFolder = p.join(musicRoot, 'ゲーム音楽', '森の章');
        final trackPath = p.join(subFolder, '木漏れ日の散歩道.mp3');
        final m3u8Path = p.join(tempDir.path, 'エクスポート済み', '旅の記憶.m3u8');

        final playlist = Playlist(
          name: '旅の記憶',
          tracks: [
            Track(
              filePath: trackPath,
              title: '木漏れ日の散歩道',
              artist: '作曲家X',
              durationMs: 150000,
              folderPath: subFolder,
            ),
          ],
        );

        await M3U8Parser.exportToFile(
          playlist,
          m3u8Path,
          musicRootPath: musicRoot,
        );

        final parsed = await M3U8Parser.parseFile(m3u8Path);
        expect(parsed.playlistName, '旅の記憶');
        expect(parsed.entries.length, 1);
        expect(parsed.entries.first.path, 'ゲーム音楽/森の章/木漏れ日の散歩道.mp3');
        expect(parsed.entries.first.title, '作曲家X - 木漏れ日の散歩道');
        expect(parsed.entries.first.durationSeconds, 150);
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
