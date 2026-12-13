import 'dart:io';

import 'package:path/path.dart' as p;

/// Windows / Android 間でパス区切り文字や相対パス表現を統一するユーティリティ。
///
/// M3U8 プレイリストのOS間互換性を保つため、保存時は POSIX 形式（`/` 区切り）、
/// 読み込み時は実行環境または指定セパレータに合わせて正規化する。
abstract final class PathNormalizer {
  static final RegExp _windowsDrivePrefix = RegExp(r'^([a-zA-Z]):/');

  /// すべてのバックスラッシュ（`\`）をスラッシュ（`/`）に変換し、冗長な区切りを整理する。
  ///
  /// @param rawPath 正規化対象のパス文字列
  /// @return POSIX区切りへ正規化されたパス
  static String toPosix(String rawPath) {
    if (rawPath.isEmpty) return '';
    final replaced = rawPath.replaceAll('\\', '/');
    // 先頭のUNCパス（//server/...）だけは維持しつつ、それ以外の重複スラッシュを圧縮
    final isUnc = replaced.startsWith('//');
    final normalized = p.posix.normalize(replaced);
    if (isUnc && !normalized.startsWith('//')) {
      return '/$normalized';
    }
    return normalized;
  }

  /// 実行環境（または指定したセパレータ）のネイティブパス区切りへ変換する。
  ///
  /// @param rawPath 入力パス文字列
  /// @param separator 使用するパス区切り文字（省略時は `Platform.pathSeparator`）
  /// @return 区切り文字変換後のパス
  static String toNative(String rawPath, {String? separator}) {
    if (rawPath.isEmpty) return '';
    final sep = separator ?? Platform.pathSeparator;
    final posixPath = toPosix(rawPath);
    if (sep == '/') {
      return posixPath;
    }
    return posixPath.replaceAll('/', sep);
  }

  /// パス比較用に区切り文字を `/` に統一し、末尾のスラッシュを除去する。
  ///
  /// @param rawPath 比較対象のパス
  /// @return 比較用正規化パス
  static String normalizeForComparison(String rawPath) {
    var posix = toPosix(rawPath).trim();
    if (posix.length > 1 && posix.endsWith('/')) {
      // Windows ドライブルート（例: C:/）は維持する
      if (!RegExp(r'^[a-zA-Z]:/$').hasMatch(posix)) {
        posix = posix.substring(0, posix.length - 1);
      }
    }
    return _normalizeDriveLetter(posix);
  }

  /// 音楽ルートフォルダからの相対パス（POSIX `/` 区切り）を算出する。
  ///
  /// 対象パスがルート外にある場合やルートが空の場合は、POSIX正規化済みパスを返す。
  ///
  /// @param filePath 対象音声ファイルの絶対または相対パス
  /// @param rootPath 音楽ルートフォルダパス
  /// @return ルートからの相対パス（`/` 区切り）
  static String toRelativePath(String filePath, String rootPath) {
    final normFile = normalizeForComparison(filePath);
    final normRoot = normalizeForComparison(rootPath);
    if (normFile.isEmpty || normRoot.isEmpty) {
      return normFile;
    }
    final relative = p.posix.relative(normFile, from: normRoot);
    return toPosix(relative);
  }

  /// M3U8 等に記録された相対パスを、音楽ルートフォルダ基準のファイルパスへ解決する。
  ///
  /// 読み込み元OSが Windows（`\`）であっても Android（`/`）であっても
  /// 透過的に結合・正規化する。相対パスが絶対パス形式の場合は正規化のみ行う。
  ///
  /// @param entryPath M3U8 等から読み込んだパス
  /// @param rootPath 音楽ルートフォルダパス
  /// @param separator 出力するパス区切り文字（省略時は `Platform.pathSeparator`）
  /// @return 解決済みのファイルパス
  static String resolveRelativePath(
    String entryPath,
    String rootPath, {
    String? separator,
  }) {
    final trimmed = entryPath.trim();
    if (trimmed.isEmpty) return '';

    final posixEntry = toPosix(trimmed);
    final posixRoot = normalizeForComparison(rootPath);

    // Windows絶対パス（C:/...）またはPOSIX絶対パス（/...）の場合はそのままネイティブ化
    if (_windowsDrivePrefix.hasMatch(posixEntry) ||
        posixEntry.startsWith('/')) {
      return toNative(posixEntry, separator: separator);
    }

    if (posixRoot.isEmpty) {
      return toNative(posixEntry, separator: separator);
    }

    final joined = p.posix.normalize(p.posix.join(posixRoot, posixEntry));
    return toNative(joined, separator: separator);
  }

  static String _normalizeDriveLetter(String posixPath) {
    return posixPath.replaceFirstMapped(
      _windowsDrivePrefix,
      (match) => '${match.group(1)!.toUpperCase()}:/',
    );
  }
}
