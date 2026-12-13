import 'package:path/path.dart' as p;

/// 楽曲メタデータを表現する不変モデルクラス。
///
/// ローカルストレージ上の音声ファイル1曲分の情報（パス、タグ、再生時間等）を保持し、
/// データベースおよびUI層の間で受け渡す。
class Track {
  /// DB上の主キーID（未永続化の場合は null）
  final int? id;

  /// 音声ファイルの正規化済みフルパス
  final String filePath;

  /// 楽曲タイトル
  final String title;

  /// アーティスト名（未設定時は空文字）
  final String artist;

  /// アルバム名（未設定時は空文字）
  final String album;

  /// 再生時間（ミリ秒）
  final int durationMs;

  /// 親フォルダの正規化済みパス
  final String folderPath;

  /// トラック番号（未設定時は null）
  final int? trackNumber;

  /// ファイルサイズ（バイト、未取得時は null）
  final int? fileSize;

  /// ファイル最終更新日時（Unixエポックミリ秒、未取得時は null）
  final int? lastModifiedMs;

  /// 音声ビットレート（kbps、未取得時は null）
  final int? bitrateKbps;

  /// [Track] インスタンスを生成する。
  ///
  /// @param id DB上の主キーID
  /// @param filePath 音声ファイルの正規化済みフルパス
  /// @param title 楽曲タイトル
  /// @param artist アーティスト名
  /// @param album アルバム名
  /// @param durationMs 再生時間（ミリ秒）
  /// @param folderPath 親フォルダパス
  /// @param trackNumber トラック番号
  /// @param fileSize ファイルサイズ（バイト）
  /// @param lastModifiedMs ファイル最終更新日時（ミリ秒）
  /// @param bitrateKbps 音声ビットレート（kbps）
  const Track({
    this.id,
    required this.filePath,
    required this.title,
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
    this.folderPath = '',
    this.trackNumber,
    this.fileSize,
    this.lastModifiedMs,
    this.bitrateKbps,
  });

  /// 再生時間を [Duration] として取得する。
  ///
  /// @return 再生時間
  Duration get duration => Duration(milliseconds: durationMs);

  /// 表示用アーティスト名を取得する（空の場合はフォールバック文言を返す）。
  ///
  /// @return 表示用アーティスト名
  String get displayArtist => artist.trim().isEmpty ? '不明なアーティスト' : artist;

  /// 表示用アルバム名を取得する（空の場合はフォールバック文言を返す）。
  ///
  /// @return 表示用アルバム名
  String get displayAlbum => album.trim().isEmpty ? '不明なアルバム' : album;

  /// ファイル形式とビットレートを表す表示用バッジ文字列を取得する。
  ///
  /// 例: `'MP3 320kbps'`、ビットレート不明時は `'FLAC'`、拡張子不明時は空文字。
  ///
  /// @return フォーマットバッジ文字列
  String get audioFormatBadge {
    final ext = p.extension(filePath).replaceFirst('.', '').trim().toUpperCase();
    if (ext.isEmpty) {
      return '';
    }
    final kbps = bitrateKbps;
    if (kbps != null && kbps > 0) {
      return '$ext ${kbps}kbps';
    }
    return ext;
  }

  /// 指定フィールドのみ差し替えた新しい [Track] を生成する。
  ///
  /// @return 更新後の [Track] インスタンス
  Track copyWith({
    int? id,
    bool clearId = false,
    String? filePath,
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    String? folderPath,
    int? trackNumber,
    bool clearTrackNumber = false,
    int? fileSize,
    int? lastModifiedMs,
    int? bitrateKbps,
    bool clearBitrateKbps = false,
  }) {
    return Track(
      id: clearId ? null : (id ?? this.id),
      filePath: filePath ?? this.filePath,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      folderPath: folderPath ?? this.folderPath,
      trackNumber: clearTrackNumber ? null : (trackNumber ?? this.trackNumber),
      fileSize: fileSize ?? this.fileSize,
      lastModifiedMs: lastModifiedMs ?? this.lastModifiedMs,
      bitrateKbps: clearBitrateKbps ? null : (bitrateKbps ?? this.bitrateKbps),
    );
  }

  /// SQLite等のマップ表現へ変換する。
  ///
  /// @return カラム名をキーとしたマップ
  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'file_path': filePath,
      'title': title,
      'artist': artist,
      'album': album,
      'duration_ms': durationMs,
      'folder_path': folderPath,
      'track_number': trackNumber,
      'file_size': fileSize,
      'last_modified_ms': lastModifiedMs,
      'bitrate_kbps': bitrateKbps,
    };
  }

  /// SQLite等のマップ表現から [Track] を復元する。
  ///
  /// @param map DBレコードマップ
  /// @return 復元された [Track] インスタンス
  factory Track.fromMap(Map<String, dynamic> map) {
    return Track(
      id: map['id'] as int?,
      filePath: (map['file_path'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      artist: (map['artist'] as String?) ?? '',
      album: (map['album'] as String?) ?? '',
      durationMs: (map['duration_ms'] as num?)?.toInt() ?? 0,
      folderPath: (map['folder_path'] as String?) ?? '',
      trackNumber: (map['track_number'] as num?)?.toInt(),
      fileSize: (map['file_size'] as num?)?.toInt(),
      lastModifiedMs: (map['last_modified_ms'] as num?)?.toInt(),
      bitrateKbps: (map['bitrate_kbps'] as num?)?.toInt(),
    );
  }

  /// JSONシリアライズ用マップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() => toMap();

  /// JSONマップから [Track] を生成する。
  ///
  /// @param json JSONマップ
  /// @return 生成された [Track] インスタンス
  factory Track.fromJson(Map<String, dynamic> json) => Track.fromMap(json);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Track &&
        other.id == id &&
        other.filePath == filePath &&
        other.title == title &&
        other.artist == artist &&
        other.album == album &&
        other.durationMs == durationMs &&
        other.folderPath == folderPath &&
        other.trackNumber == trackNumber &&
        other.fileSize == fileSize &&
        other.lastModifiedMs == lastModifiedMs &&
        other.bitrateKbps == bitrateKbps;
  }

  @override
  int get hashCode => Object.hash(
        id,
        filePath,
        title,
        artist,
        album,
        durationMs,
        folderPath,
        trackNumber,
        fileSize,
        lastModifiedMs,
        bitrateKbps,
      );

  @override
  String toString() =>
      'Track(id: $id, title: $title, artist: $artist, filePath: $filePath)';
}
