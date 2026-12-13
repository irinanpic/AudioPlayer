import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/models/playlist.dart';
import '../data/models/track.dart';
import 'app_constants.dart';
import 'path_normalizer.dart';

/// M3U8 プレイリストの1エントリを表すデータクラス。
class M3u8Entry {
  /// パス区切り文字を `/` に正規化した相対（または絶対）パス
  final String path;

  /// `#EXTINF` から取得した表示タイトル（未指定時は null）
  final String? title;

  /// `#EXTINF` から取得した再生時間（秒、未指定・負数の場合は null）
  final int? durationSeconds;

  /// [M3u8Entry] を生成する。
  ///
  /// @param path 正規化済みパス
  /// @param title 楽曲タイトル
  /// @param durationSeconds 再生時間（秒）
  const M3u8Entry({
    required this.path,
    this.title,
    this.durationSeconds,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is M3u8Entry &&
        other.path == path &&
        other.title == title &&
        other.durationSeconds == durationSeconds;
  }

  @override
  int get hashCode => Object.hash(path, title, durationSeconds);
}

/// M3U8 全体のパース結果。
class M3u8ParseResult {
  /// `#PLAYLIST:` 行から取得したプレイリスト名（未指定時は null）
  final String? playlistName;

  /// パースされた曲エントリ一覧
  final List<M3u8Entry> entries;

  /// [M3u8ParseResult] を生成する。
  ///
  /// @param playlistName プレイリスト名
  /// @param entries 曲エントリ一覧
  const M3u8ParseResult({
    this.playlistName,
    required this.entries,
  });
}

/// UTF-8 相対パス形式の M3U8 プレイリストを読み書きするパーサー／シリアライザー。
///
/// 音楽ルートフォルダからの相対パスを用いてエクスポートし、インポート時は
/// Windows（`\`）と POSIX（`/`）の両方の区切り文字を自動正規化して解決する。
abstract final class M3U8Parser {
  /// [Playlist] を UTF-8 M3U8 テキストへエンコードする。
  ///
  /// @param playlist エクスポート対象のプレイリスト
  /// @param musicRootPath 相対パス算出の基準となる音楽ルートフォルダパス
  /// @return M3U8 フォーマットの文字列
  static String encode(
    Playlist playlist, {
    required String musicRootPath,
  }) {
    final buffer = StringBuffer()
      ..writeln(AppConstants.m3u8Header);

    if (playlist.name.trim().isNotEmpty) {
      buffer.writeln('${AppConstants.m3u8PlaylistPrefix}${playlist.name.trim()}');
    }

    for (final track in playlist.tracks) {
      final durationSec = track.durationMs > 0
          ? (track.durationMs / 1000).round()
          : -1;
      final displayName = track.artist.trim().isNotEmpty
          ? '${track.artist.trim()} - ${track.title}'
          : track.title;
      buffer.writeln(
        '${AppConstants.m3u8ExtInfPrefix}$durationSec,$displayName',
      );
      final relativePath = PathNormalizer.toRelativePath(
        track.filePath,
        musicRootPath,
      );
      buffer.writeln(relativePath);
    }

    return buffer.toString();
  }

  /// M3U8 文字列を解析し、プレイリスト名と正規化済みエントリ一覧を返す。
  ///
  /// UTF-8 BOM の除去、CRLF/LF 混在、`\` / `/` 区切り正規化に対応する。
  ///
  /// @param content M3U8 ファイルの全文文字列
  /// @return [M3u8ParseResult] インスタンス
  static M3u8ParseResult parseWithMetadata(String content) {
    final cleaned = content.startsWith('\uFEFF')
        ? content.substring(1)
        : content;
    final lines = const LineSplitter().convert(cleaned);

    String? playlistName;
    String? pendingTitle;
    int? pendingDurationSec;
    final entries = <M3u8Entry>[];

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#')) {
        if (line.startsWith(AppConstants.m3u8PlaylistPrefix)) {
          final rawName =
              line.substring(AppConstants.m3u8PlaylistPrefix.length).trim();
          if (rawName.isNotEmpty) {
            playlistName = rawName;
          }
        } else if (line.startsWith(AppConstants.m3u8ExtInfPrefix)) {
          final info =
              line.substring(AppConstants.m3u8ExtInfPrefix.length);
          final commaIndex = info.indexOf(',');
          if (commaIndex >= 0) {
            final secStr = info.substring(0, commaIndex).trim();
            final titleStr = info.substring(commaIndex + 1).trim();
            final parsedSec = int.tryParse(secStr);
            pendingDurationSec =
                (parsedSec != null && parsedSec >= 0) ? parsedSec : null;
            pendingTitle = titleStr.isNotEmpty ? titleStr : null;
          }
        }
        continue;
      }

      final normalizedPath = PathNormalizer.toPosix(line);
      entries.add(
        M3u8Entry(
          path: normalizedPath,
          title: pendingTitle,
          durationSeconds: pendingDurationSec,
        ),
      );
      pendingTitle = null;
      pendingDurationSec = null;
    }

    return M3u8ParseResult(
      playlistName: playlistName,
      entries: List<M3u8Entry>.unmodifiable(entries),
    );
  }

  /// M3U8 文字列から曲エントリ一覧のみを抽出する。
  ///
  /// @param content M3U8 ファイルの全文文字列
  /// @return パースされた [M3u8Entry] 一覧
  static List<M3u8Entry> parse(String content) {
    return parseWithMetadata(content).entries;
  }

  /// M3U8 文字列を解析し、既知の楽曲一覧またはルートパス基準で [Track] 一覧へ解決する。
  ///
  /// @param content M3U8 テキスト
  /// @param musicRootPath 音楽ルートフォルダパス
  /// @param knownTracks DB等にキャッシュ済みの既知トラック一覧（高速突合用）
  /// @param pathSeparator 解決後のパス区切り文字（テスト用オーバーライド可）
  /// @return 解決された [Track] 一覧
  static List<Track> resolveTracks(
    String content, {
    required String musicRootPath,
    List<Track> knownTracks = const [],
    String? pathSeparator,
  }) {
    final parsed = parseWithMetadata(content);
    final knownByNormPath = <String, Track>{};
    for (final track in knownTracks) {
      knownByNormPath[PathNormalizer.normalizeForComparison(track.filePath)] =
          track;
    }

    final resolved = <Track>[];
    for (final entry in parsed.entries) {
      final fullPath = PathNormalizer.resolveRelativePath(
        entry.path,
        musicRootPath,
        separator: pathSeparator,
      );
      final comparisonKey = PathNormalizer.normalizeForComparison(fullPath);
      final existing = knownByNormPath[comparisonKey];
      if (existing != null) {
        resolved.add(existing);
        continue;
      }

      final fallbackTitle = entry.title ??
          p.posix.basenameWithoutExtension(PathNormalizer.toPosix(entry.path));
      final sep = pathSeparator ?? Platform.pathSeparator;
      final folder = sep == '/'
          ? p.posix.dirname(fullPath)
          : PathNormalizer.toNative(
              p.posix.dirname(PathNormalizer.toPosix(fullPath)),
              separator: sep,
            );

      resolved.add(
        Track(
          filePath: fullPath,
          title: fallbackTitle,
          durationMs: (entry.durationSeconds ?? 0) * 1000,
          folderPath: folder,
        ),
      );
    }
    return resolved;
  }

  /// プレイリストを UTF-8 エンコーディングで `.m3u8` ファイルへ書き出す。
  ///
  /// @param playlist エクスポート対象のプレイリスト
  /// @param outputFilePath 出力先ファイルパス
  /// @param musicRootPath 相対パスの基準とする音楽ルートフォルダ
  /// @return 書き込み完了Future
  static Future<void> exportToFile(
    Playlist playlist,
    String outputFilePath, {
    required String musicRootPath,
  }) async {
    final file = File(outputFilePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final content = encode(playlist, musicRootPath: musicRootPath);
    await file.writeAsString(content, encoding: utf8);
  }

  /// UTF-8 エンコーディングの `.m3u8` ファイルを読み込んで解析する。
  ///
  /// @param filePath 読み込む M3U8 ファイルパス
  /// @return パース結果 [M3u8ParseResult]
  /// @throws FileSystemException ファイルが存在しない、または読み込みに失敗した場合
  static Future<M3u8ParseResult> parseFile(String filePath) async {
    final file = File(filePath);
    final content = await file.readAsString(encoding: utf8);
    return parseWithMetadata(content);
  }
}
