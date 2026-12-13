import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../core/app_constants.dart';
import '../../core/path_normalizer.dart';
import '../models/track.dart';

/// 楽曲の埋め込みアルバムアートおよびフォルダ内カバー画像を遅延取得・キャッシュするサービス。
///
/// 省電力・軽量性を保つため、UI表示中の曲についてのみオンデマンドで [Isolate.run] を用いて
/// 埋め込み画像を抽出し、見つからない場合は親フォルダ内の `cover.jpg` 等へフォールバックする。
/// 結果は最大60件のメモリ内LRUキャッシュ（未発見のネガティブキャッシュ含む）に保持する。
class ArtworkService {
  /// メモリ内LRUキャッシュの最大保持件数
  static const int maxCacheEntries = 60;

  final LinkedHashMap<String, Uint8List?> _cache =
      LinkedHashMap<String, Uint8List?>();

  /// [ArtworkService] インスタンスを生成する。
  ArtworkService();

  /// 指定された [Track] のアルバムアートワーク画像バイト列を取得する。
  ///
  /// キャッシュに存在しない場合はバックグラウンド Isolate で埋め込み画像を抽出し、
  /// 無ければ親フォルダ内のカバー画像ファイルを探索する。見つからない場合は null を返す。
  ///
  /// @param track アートワークを取得したい楽曲
  /// @return 画像のバイト列（見つからない場合は null）
  Future<Uint8List?> loadArtwork(Track track) async {
    final filePath = track.filePath.trim();
    if (filePath.isEmpty) {
      return null;
    }

    final fileKey = _normalizeKey(filePath);
    if (_cache.containsKey(fileKey)) {
      return _touchAndGet(fileKey);
    }

    final albumKey = _buildAlbumCacheKey(track);
    if (albumKey != null && _cache.containsKey(albumKey)) {
      final cachedAlbumArt = _touchAndGet(albumKey);
      if (cachedAlbumArt != null) {
        _putLru(fileKey, cachedAlbumArt);
        return cachedAlbumArt;
      }
    }

    Uint8List? bytes;
    try {
      bytes = await Isolate.run(() => _extractEmbeddedArtwork(filePath));
    } catch (_) {
      bytes = null;
    }

    if (bytes == null || bytes.isEmpty) {
      final parentDirPath = track.folderPath.trim().isNotEmpty
          ? track.folderPath.trim()
          : p.dirname(filePath);
      bytes = await _findFolderCoverImage(parentDirPath);
    }

    final result = (bytes != null && bytes.isNotEmpty) ? bytes : null;
    _putLru(fileKey, result);
    if (result != null && albumKey != null) {
      _putLru(albumKey, result);
    }
    return result;
  }

  /// メモリ内のアートワークキャッシュ（ネガティブキャッシュ含む）をすべてクリアする。
  void clearCache() {
    _cache.clear();
  }

  String? _buildAlbumCacheKey(Track track) {
    final folder = track.folderPath.trim();
    final album = track.album.trim();
    if (folder.isEmpty || album.isEmpty) {
      return null;
    }
    return '${_normalizeKey(folder)}::${album.toLowerCase()}';
  }

  String _normalizeKey(String rawPath) {
    final norm = PathNormalizer.normalizeForComparison(rawPath);
    return Platform.isWindows ? norm.toLowerCase() : norm;
  }

  Uint8List? _touchAndGet(String key) {
    final value = _cache.remove(key);
    _cache[key] = value;
    return value;
  }

  void _putLru(String key, Uint8List? value) {
    if (_cache.containsKey(key)) {
      _cache.remove(key);
    } else if (_cache.length >= maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = value;
  }

  Future<Uint8List?> _findFolderCoverImage(String folderPath) async {
    if (folderPath.isEmpty) return null;
    final dir = Directory(folderPath);
    if (!await dir.exists()) return null;

    try {
      final fileByLowerName = <String, File>{};
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final lowerName = p.basename(entity.path).toLowerCase();
          fileByLowerName.putIfAbsent(lowerName, () => entity);
        }
      }

      for (final candidate in AppConstants.coverImageFileNames) {
        final match = fileByLowerName[candidate.toLowerCase()];
        if (match != null) {
          final data = await match.readAsBytes();
          if (data.isNotEmpty) {
            return data;
          }
        }
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }
}

/// Isolate 内で音声ファイルから埋め込みアートワークを抽出するトップレベル関数。
///
/// @param filePath 音声ファイルパス
/// @return 抽出された画像バイト列（未埋め込みまたは失敗時は null）
Uint8List? _extractEmbeddedArtwork(String filePath) {
  final file = File(filePath);
  if (!file.existsSync()) {
    return null;
  }
  try {
    final metadata = readMetadata(file, getImage: true);
    final pictures = metadata.pictures;
    if (pictures.isEmpty) {
      return null;
    }
    for (final pic in pictures) {
      if (pic.pictureType == PictureType.coverFront && pic.bytes.isNotEmpty) {
        return pic.bytes;
      }
    }
    for (final pic in pictures) {
      if (pic.bytes.isNotEmpty) {
        return pic.bytes;
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}
