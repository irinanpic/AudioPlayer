import 'package:flutter/foundation.dart';

import 'track.dart';

/// プレイリストを表現する不変モデルクラス。
///
/// プレイリストのメタデータおよび収録されている [Track] の順序付きリストを保持する。
class Playlist {
  /// DB上の主キーID（未永続化の場合は null）
  final int? id;

  /// プレイリスト名
  final String name;

  /// 収録トラック一覧（再生順）
  final List<Track> tracks;

  /// 作成日時（任意）
  final DateTime? createdAt;

  /// 最終更新日時（任意）
  final DateTime? updatedAt;

  /// [Playlist] インスタンスを生成する。
  ///
  /// @param id DB上の主キーID
  /// @param name プレイリスト名
  /// @param tracks 収録トラック一覧
  /// @param createdAt 作成日時
  /// @param updatedAt 最終更新日時
  const Playlist({
    this.id,
    required this.name,
    this.tracks = const [],
    this.createdAt,
    this.updatedAt,
  });

  /// プレイリスト内の曲数を取得する。
  ///
  /// @return トラック数
  int get trackCount => tracks.length;

  /// プレイリスト全体の合計再生時間を算出する。
  ///
  /// @return 合計再生時間
  Duration get totalDuration => Duration(
        milliseconds: tracks.fold<int>(
          0,
          (sum, track) => sum + track.durationMs,
        ),
      );

  /// 指定フィールドのみ差し替えた新しい [Playlist] を生成する。
  ///
  /// @return 更新後の [Playlist] インスタンス
  Playlist copyWith({
    int? id,
    bool clearId = false,
    String? name,
    List<Track>? tracks,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Playlist(
      id: clearId ? null : (id ?? this.id),
      name: name ?? this.name,
      tracks: tracks ?? this.tracks,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// DB保存用マップへ変換する（トラック一覧は中間テーブルで管理するため除外）。
  ///
  /// @return カラム名をキーとしたマップ
  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'created_at_ms': createdAt?.millisecondsSinceEpoch,
      'updated_at_ms': updatedAt?.millisecondsSinceEpoch,
    };
  }

  /// DBレコードマップとトラック一覧から [Playlist] を復元する。
  ///
  /// @param map DBレコードマップ
  /// @param tracks 紐づく収録トラック一覧
  /// @return 復元された [Playlist] インスタンス
  factory Playlist.fromMap(
    Map<String, dynamic> map, {
    List<Track> tracks = const [],
  }) {
    final createdMs = (map['created_at_ms'] as num?)?.toInt();
    final updatedMs = (map['updated_at_ms'] as num?)?.toInt();
    return Playlist(
      id: map['id'] as int?,
      name: (map['name'] as String?) ?? '',
      tracks: List<Track>.unmodifiable(tracks),
      createdAt: createdMs != null
          ? DateTime.fromMillisecondsSinceEpoch(createdMs)
          : null,
      updatedAt: updatedMs != null
          ? DateTime.fromMillisecondsSinceEpoch(updatedMs)
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Playlist &&
        other.id == id &&
        other.name == name &&
        listEquals(other.tracks, tracks) &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        Object.hashAll(tracks),
        createdAt,
        updatedAt,
      );

  @override
  String toString() =>
      'Playlist(id: $id, name: $name, trackCount: ${tracks.length})';
}
