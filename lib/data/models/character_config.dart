import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// キャラクター画像の読み込み元種別。
enum CharacterAssetSource {
  /// アプリ同梱のアセット（`Image.asset`）
  asset,

  /// ローカルストレージの外部フォルダ（`Image.file`）
  file,
}

/// キャラクターに連動するプレイヤー背景およびテーマカラー設定。
///
/// `character.json` の `background` セクションを表現する。
class CharacterBackgroundConfig {
  /// 背景画像ファイル名（未指定時はグラデーションのみで描画）
  final String? image;

  /// 背景グラデーション用の16進カラー文字列一覧（例: `["#1A1530", "#2A1F4A"]`）
  final List<String> gradientColors;

  /// キャラクター連動のアクセントカラー文字列（例: `"#C5B0FF"`）
  final String? accentColor;

  /// ダークモード時の背景暗幕オーバーレイ不透明度（0.0〜1.0）
  final double darkOverlayOpacity;

  /// ライトモード時の背景明幕オーバーレイ不透明度（0.0〜1.0）
  final double lightOverlayOpacity;

  /// [CharacterBackgroundConfig] インスタンスを生成する。
  ///
  /// @param image 背景画像ファイル名
  /// @param gradientColors グラデーションカラー一覧
  /// @param accentColor アクセントカラー文字列
  /// @param darkOverlayOpacity ダークモード用オーバーレイ不透明度
  /// @param lightOverlayOpacity ライトモード用オーバーレイ不透明度
  const CharacterBackgroundConfig({
    this.image,
    this.gradientColors = const [],
    this.accentColor,
    this.darkOverlayOpacity = 0.52,
    this.lightOverlayOpacity = 0.62,
  });

  /// JSONマップから [CharacterBackgroundConfig] を安全に生成する。
  ///
  /// `dark_overlay_opacity` / `light_overlay_opacity` が省略され、
  /// 互換キー `overlay_opacity` が指定されている場合はそれをフォールバックとして採用する。
  ///
  /// @param json JSONオブジェクト
  /// @return 生成された [CharacterBackgroundConfig]
  factory CharacterBackgroundConfig.fromJson(Map<String, dynamic> json) {
    final rawImage = (json['image'] as String?)?.trim();
    final image = (rawImage != null && rawImage.isNotEmpty) ? rawImage : null;

    final rawColors = json['gradient_colors'];
    final gradientColors = rawColors is List
        ? rawColors
            .whereType<String>()
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];

    final rawAccent = (json['accent_color'] as String?)?.trim();
    final accentColor =
        (rawAccent != null && rawAccent.isNotEmpty) ? rawAccent : null;

    final legacyOverlay = (json['overlay_opacity'] as num?)?.toDouble();
    final darkOpacity =
        ((json['dark_overlay_opacity'] as num?)?.toDouble() ??
                legacyOverlay ??
                0.52)
            .clamp(0.0, 1.0)
            .toDouble();
    final lightOpacity =
        ((json['light_overlay_opacity'] as num?)?.toDouble() ??
                legacyOverlay ??
                0.62)
            .clamp(0.0, 1.0)
            .toDouble();

    return CharacterBackgroundConfig(
      image: image,
      gradientColors: List<String>.unmodifiable(gradientColors),
      accentColor: accentColor,
      darkOverlayOpacity: darkOpacity,
      lightOverlayOpacity: lightOpacity,
    );
  }

  /// JSONマップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() {
    return {
      if (image != null) 'image': image,
      if (gradientColors.isNotEmpty) 'gradient_colors': gradientColors,
      if (accentColor != null) 'accent_color': accentColor,
      'dark_overlay_opacity': darkOverlayOpacity,
      'light_overlay_opacity': lightOverlayOpacity,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CharacterBackgroundConfig &&
        other.image == image &&
        listEquals(other.gradientColors, gradientColors) &&
        other.accentColor == accentColor &&
        other.darkOverlayOpacity == darkOverlayOpacity &&
        other.lightOverlayOpacity == lightOverlayOpacity;
  }

  @override
  int get hashCode => Object.hash(
        image,
        Object.hashAll(gradientColors),
        accentColor,
        darkOverlayOpacity,
        lightOverlayOpacity,
      );
}

/// 状態内のランダム割り込み／放置演出バリエーション定義。
///
/// 基本設計書 3.4 節の `variants` 要素を表現する。
class CharacterVariantConfig {
  /// バリエーション識別子（例: `stumble`, `look_back`, `sleep`, `tea_break`）
  final String id;

  /// コマ画像ファイル名一覧
  final List<String> frames;

  /// この演出専用のFPS（未指定時はキャラクター既定の `defaultFps` を使用）
  final int? fps;

  /// 1分間あたりの発生確率（0.0〜1.0、未指定時は null）
  final double? chancePerMinute;

  /// 再発生までのクールダウン秒数（未指定時は null）
  final int? cooldownSec;

  /// `idle` 等で放置後に自動遷移するまでの待機秒数（未指定時は null）
  final int? afterIdleSec;

  /// アニメーションをループ再生するかどうか
  final bool loop;

  /// 再生完了後に戻る状態名（例: `run`, `idle`）
  final String? returnTo;

  /// [CharacterVariantConfig] インスタンスを生成する。
  ///
  /// @param id バリエーション識別子
  /// @param frames コマ画像ファイル名一覧
  /// @param fps 個別FPS上書き値
  /// @param chancePerMinute 1分間あたりの発生確率
  /// @param cooldownSec クールダウン秒数
  /// @param afterIdleSec 放置遷移までの秒数
  /// @param loop ループ再生有無
  /// @param returnTo 完了後の戻り先状態名
  const CharacterVariantConfig({
    required this.id,
    required this.frames,
    this.fps,
    this.chancePerMinute,
    this.cooldownSec,
    this.afterIdleSec,
    this.loop = false,
    this.returnTo,
  });

  /// JSONマップから [CharacterVariantConfig] を安全に生成する。
  ///
  /// @param json JSONオブジェクト
  /// @return 生成された [CharacterVariantConfig]
  factory CharacterVariantConfig.fromJson(Map<String, dynamic> json) {
    final rawFrames = json['frames'];
    final frames = rawFrames is List
        ? rawFrames.whereType<String>().where((e) => e.isNotEmpty).toList()
        : const <String>[];

    return CharacterVariantConfig(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : 'variant',
      frames: List<String>.unmodifiable(frames),
      fps: (json['fps'] as num?)?.toInt(),
      chancePerMinute: (json['chance_per_minute'] as num?)?.toDouble(),
      cooldownSec: (json['cooldown_sec'] as num?)?.toInt(),
      afterIdleSec: (json['after_idle_sec'] as num?)?.toInt(),
      loop: (json['loop'] as bool?) ?? false,
      returnTo: json['return_to'] as String?,
    );
  }

  /// JSONマップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'frames': frames,
      if (fps != null) 'fps': fps,
      if (chancePerMinute != null) 'chance_per_minute': chancePerMinute,
      if (cooldownSec != null) 'cooldown_sec': cooldownSec,
      if (afterIdleSec != null) 'after_idle_sec': afterIdleSec,
      'loop': loop,
      if (returnTo != null) 'return_to': returnTo,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CharacterVariantConfig &&
        other.id == id &&
        listEquals(other.frames, frames) &&
        other.fps == fps &&
        other.chancePerMinute == chancePerMinute &&
        other.cooldownSec == cooldownSec &&
        other.afterIdleSec == afterIdleSec &&
        other.loop == loop &&
        other.returnTo == returnTo;
  }

  @override
  int get hashCode => Object.hash(
        id,
        Object.hashAll(frames),
        fps,
        chancePerMinute,
        cooldownSec,
        afterIdleSec,
        loop,
        returnTo,
      );
}

/// キャラクターの基本状態（`run`, `idle` 等）定義。
///
/// 基本設計書 3.4 節の `states` 要素を表現する。
class CharacterStateConfig {
  /// コマ画像ファイル名一覧
  final List<String> frames;

  /// この状態専用のFPS（任意）
  final int? fps;

  /// ループ再生するかどうか（基本状態は既定で true）
  final bool loop;

  /// この状態から派生する割り込み演出一覧
  final List<CharacterVariantConfig> variants;

  /// [CharacterStateConfig] インスタンスを生成する。
  ///
  /// @param frames コマ画像ファイル名一覧
  /// @param fps 個別FPS上書き値
  /// @param loop ループ再生有無
  /// @param variants 割り込み演出一覧
  const CharacterStateConfig({
    required this.frames,
    this.fps,
    this.loop = true,
    this.variants = const [],
  });

  /// JSONマップから [CharacterStateConfig] を安全に生成する。
  ///
  /// @param json JSONオブジェクト
  /// @return 生成された [CharacterStateConfig]
  factory CharacterStateConfig.fromJson(Map<String, dynamic> json) {
    final rawFrames = json['frames'];
    final frames = rawFrames is List
        ? rawFrames.whereType<String>().where((e) => e.isNotEmpty).toList()
        : const <String>[];

    final rawVariants = json['variants'];
    final variants = <CharacterVariantConfig>[];
    if (rawVariants is List) {
      for (final item in rawVariants) {
        if (item is Map<String, dynamic>) {
          final parsed = CharacterVariantConfig.fromJson(item);
          if (parsed.frames.isNotEmpty) {
            variants.add(parsed);
          }
        } else if (item is Map) {
          final parsed = CharacterVariantConfig.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.frames.isNotEmpty) {
            variants.add(parsed);
          }
        }
      }
    }

    return CharacterStateConfig(
      frames: List<String>.unmodifiable(frames),
      fps: (json['fps'] as num?)?.toInt(),
      loop: (json['loop'] as bool?) ?? true,
      variants: List<CharacterVariantConfig>.unmodifiable(variants),
    );
  }

  /// JSONマップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() {
    return {
      'frames': frames,
      if (fps != null) 'fps': fps,
      'loop': loop,
      if (variants.isNotEmpty)
        'variants': variants.map((v) => v.toJson()).toList(),
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CharacterStateConfig &&
        listEquals(other.frames, frames) &&
        other.fps == fps &&
        other.loop == loop &&
        listEquals(other.variants, variants);
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(frames),
        fps,
        loop,
        Object.hashAll(variants),
      );
}

/// 操作連動・バックグラウンド復帰イベント演出定義。
///
/// 基本設計書 3.4 節の `events` 要素（`on_seek_fast`, `on_track_change`,
/// `on_resume_playing`, `on_resume_idle` 等）を表現する。
class CharacterEventConfig {
  /// コマ画像ファイル名一覧
  final List<String> frames;

  /// イベント演出専用のFPS（未指定時はキャラクター既定の `defaultFps` を使用）
  final int? fps;

  /// ループ再生するかどうか（イベント演出は既定で false）
  final bool loop;

  /// バックグラウンド復帰イベント発動に必要な最小経過秒数
  final int? minBackgroundSec;

  /// イベント発生確率（0.0〜1.0、未指定時は確定発生として扱う想定）
  final double? chance;

  /// 再生完了後の戻り先状態名
  final String? returnTo;

  /// [CharacterEventConfig] インスタンスを生成する。
  ///
  /// @param frames コマ画像ファイル名一覧
  /// @param fps 個別FPS上書き値
  /// @param loop ループ再生有無
  /// @param minBackgroundSec 最小バックグラウンド経過秒数
  /// @param chance 発生確率（0.0〜1.0）
  /// @param returnTo 完了後の戻り先状態名
  const CharacterEventConfig({
    required this.frames,
    this.fps,
    this.loop = false,
    this.minBackgroundSec,
    this.chance,
    this.returnTo,
  });

  /// JSONマップから [CharacterEventConfig] を安全に生成する。
  ///
  /// @param json JSONオブジェクト
  /// @return 生成された [CharacterEventConfig]
  factory CharacterEventConfig.fromJson(Map<String, dynamic> json) {
    final rawFrames = json['frames'];
    final frames = rawFrames is List
        ? rawFrames.whereType<String>().where((e) => e.isNotEmpty).toList()
        : const <String>[];

    return CharacterEventConfig(
      frames: List<String>.unmodifiable(frames),
      fps: (json['fps'] as num?)?.toInt(),
      loop: (json['loop'] as bool?) ?? false,
      minBackgroundSec: (json['min_background_sec'] as num?)?.toInt(),
      chance: (json['chance'] as num?)?.toDouble(),
      returnTo: json['return_to'] as String?,
    );
  }

  /// JSONマップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() {
    return {
      'frames': frames,
      if (fps != null) 'fps': fps,
      'loop': loop,
      if (minBackgroundSec != null) 'min_background_sec': minBackgroundSec,
      if (chance != null) 'chance': chance,
      if (returnTo != null) 'return_to': returnTo,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CharacterEventConfig &&
        listEquals(other.frames, frames) &&
        other.fps == fps &&
        other.loop == loop &&
        other.minBackgroundSec == minBackgroundSec &&
        other.chance == chance &&
        other.returnTo == returnTo;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(frames),
        fps,
        loop,
        minBackgroundSec,
        chance,
        returnTo,
      );
}

/// シークバー上を走るキャラクターパック全体の設定モデル。
///
/// `character.json` の内容を表現し、`run` のみの最小構成JSONでも
/// 例外なく読み込んで基本状態へフォールバックできるよう設計されている。
class CharacterConfig {
  /// キャラクター固有ID（例: `horn_girl`, `pixel_runner`）
  final String id;

  /// UI表示用のキャラクター名
  final String name;

  /// 基本アニメーションFPS（最小1）
  final int defaultFps;

  /// 基本状態マップ（`run`, `idle` 等）
  final Map<String, CharacterStateConfig> states;

  /// イベント演出マップ（`on_seek_fast`, `on_track_change` 等）
  final Map<String, CharacterEventConfig> events;

  /// キャラクター連動背景設定（未定義時は null）
  final CharacterBackgroundConfig? background;

  /// 画像ファイルの基準ディレクトリパス（アセットパスまたはローカルディレクトリパス）
  final String basePath;

  /// 画像読み込み元種別
  final CharacterAssetSource assetSource;

  /// [CharacterConfig] インスタンスを生成する。
  ///
  /// @param id キャラクター固有ID
  /// @param name UI表示名
  /// @param defaultFps 基本FPS
  /// @param states 基本状態マップ
  /// @param events イベント演出マップ
  /// @param background 連動背景設定
  /// @param basePath 基準ディレクトリパス
  /// @param assetSource アセット読み込み元種別
  const CharacterConfig({
    required this.id,
    required this.name,
    this.defaultFps = 10,
    required this.states,
    this.events = const {},
    this.background,
    this.basePath = '',
    this.assetSource = CharacterAssetSource.asset,
  });

  /// `run` 基本状態を取得する。
  ///
  /// @return `run` 状態定義（未定義時は null）
  CharacterStateConfig? get runState => states['run'];

  /// `idle` 基本状態が明示的に定義されているかを返す。
  ///
  /// @return `idle` 定義が存在する場合は true
  bool get hasIdleState => states.containsKey('idle');

  /// `idle` 基本状態を取得する（未定義時は `run` へフォールバックする）。
  ///
  /// @return `idle` または `run` 状態定義
  CharacterStateConfig? get idleState => states['idle'] ?? states['run'];

  /// 指定状態名を取得し、未定義の場合は `run` へフォールバックする。
  ///
  /// @param stateKey 取得したい状態名（例: `run`, `idle`）
  /// @return 該当状態定義（存在しない場合は `run` または null）
  CharacterStateConfig? stateOrFallback(String stateKey) {
    final target = states[stateKey];
    if (target != null && target.frames.isNotEmpty) {
      return target;
    }
    return states['run'];
  }

  /// 指定イベント定義を取得する。
  ///
  /// @param eventKey イベント名（例: `on_seek_fast`）
  /// @return イベント定義（未定義またはフレーム空の場合は null）
  CharacterEventConfig? event(String eventKey) {
    final target = events[eventKey];
    if (target == null || target.frames.isEmpty) {
      return null;
    }
    return target;
  }

  /// 個別FPS上書き値と既定FPSから有効FPSを決定する。
  ///
  /// @param overrideFps 演出個別のFPS（null または 0以下の場合は既定値を採用）
  /// @return 1以上の有効FPS
  int resolveFps(int? overrideFps) {
    if (overrideFps != null && overrideFps > 0) {
      return overrideFps;
    }
    return defaultFps > 0 ? defaultFps : 10;
  }

  /// フレームファイル名を読み込み元の形式に応じたフルパスへ解決する。
  ///
  /// @param frameName `character.json` 内のフレームファイル名
  /// @return アセットパスまたはファイルシステムパス
  String resolveFramePath(String frameName) {
    if (basePath.isEmpty) {
      return frameName;
    }
    if (assetSource == CharacterAssetSource.asset) {
      final cleanBase = basePath.endsWith('/')
          ? basePath.substring(0, basePath.length - 1)
          : basePath;
      final cleanFrame =
          frameName.startsWith('/') ? frameName.substring(1) : frameName;
      return '$cleanBase/$cleanFrame';
    }
    return p.join(basePath, frameName);
  }

  /// 連動背景画像が定義されている場合、読み込み元形式に応じたフルパスへ解決する。
  ///
  /// @return 解決済み背景画像パス（未定義時は null）
  String? resolveBackgroundImagePath() {
    final image = background?.image;
    if (image == null || image.isEmpty) {
      return null;
    }
    return resolveFramePath(image);
  }

  /// JSON文字列から [CharacterConfig] を生成する。
  ///
  /// @param jsonString `character.json` の生テキスト
  /// @param basePath 画像ディレクトリ基準パス
  /// @param assetSource 画像読み込み元種別
  /// @return 生成された [CharacterConfig]
  /// @throws FormatException JSON構文が不正な場合
  factory CharacterConfig.fromJsonString(
    String jsonString, {
    String basePath = '',
    CharacterAssetSource assetSource = CharacterAssetSource.asset,
  }) {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map) {
      throw const FormatException('character.json のルートはJSONオブジェクトである必要があります。');
    }
    return CharacterConfig.fromJson(
      Map<String, dynamic>.from(decoded),
      basePath: basePath,
      assetSource: assetSource,
    );
  }

  /// JSONマップから [CharacterConfig] を安全に生成する。
  ///
  /// 最小構成（`states.run` のみ等）で他項目が欠落している場合も
  /// デフォルト値を補完し、例外を発生させずにパースする。
  ///
  /// @param json JSONオブジェクト
  /// @param basePath 画像ディレクトリ基準パス
  /// @param assetSource 画像読み込み元種別
  /// @return 生成された [CharacterConfig]
  factory CharacterConfig.fromJson(
    Map<String, dynamic> json, {
    String basePath = '',
    CharacterAssetSource assetSource = CharacterAssetSource.asset,
  }) {
    final rawId = (json['id'] as String?)?.trim();
    final id = (rawId != null && rawId.isNotEmpty) ? rawId : 'unknown';
    final rawName = (json['name'] as String?)?.trim();
    final name = (rawName != null && rawName.isNotEmpty) ? rawName : id;

    final rawDefaultFps = (json['default_fps'] as num?)?.toInt() ?? 10;
    final defaultFps = rawDefaultFps > 0 ? rawDefaultFps : 10;

    final parsedStates = <String, CharacterStateConfig>{};
    final rawStates = json['states'];
    if (rawStates is Map) {
      rawStates.forEach((key, value) {
        if (key is String && value is Map) {
          final state = CharacterStateConfig.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (state.frames.isNotEmpty) {
            parsedStates[key] = state;
          }
        }
      });
    }

    final parsedEvents = <String, CharacterEventConfig>{};
    final rawEvents = json['events'];
    if (rawEvents is Map) {
      rawEvents.forEach((key, value) {
        if (key is String && value is Map) {
          final event = CharacterEventConfig.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (event.frames.isNotEmpty) {
            parsedEvents[key] = event;
          }
        }
      });
    }

    CharacterBackgroundConfig? background;
    final rawBackground = json['background'];
    if (rawBackground is Map) {
      background = CharacterBackgroundConfig.fromJson(
        Map<String, dynamic>.from(rawBackground),
      );
    }

    return CharacterConfig(
      id: id,
      name: name,
      defaultFps: defaultFps,
      states: Map<String, CharacterStateConfig>.unmodifiable(parsedStates),
      events: Map<String, CharacterEventConfig>.unmodifiable(parsedEvents),
      background: background,
      basePath: basePath,
      assetSource: assetSource,
    );
  }

  /// JSONマップへ変換する。
  ///
  /// @return JSONマップ
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'default_fps': defaultFps,
      'states': states.map((key, value) => MapEntry(key, value.toJson())),
      if (events.isNotEmpty)
        'events': events.map((key, value) => MapEntry(key, value.toJson())),
      if (background != null) 'background': background!.toJson(),
    };
  }

  /// 一部フィールドを変更したコピーを生成する。
  ///
  /// @return 更新後の [CharacterConfig]
  CharacterConfig copyWith({
    String? id,
    String? name,
    int? defaultFps,
    Map<String, CharacterStateConfig>? states,
    Map<String, CharacterEventConfig>? events,
    CharacterBackgroundConfig? background,
    bool clearBackground = false,
    String? basePath,
    CharacterAssetSource? assetSource,
  }) {
    return CharacterConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      defaultFps: defaultFps ?? this.defaultFps,
      states: states ?? this.states,
      events: events ?? this.events,
      background: clearBackground ? null : (background ?? this.background),
      basePath: basePath ?? this.basePath,
      assetSource: assetSource ?? this.assetSource,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CharacterConfig &&
        other.id == id &&
        other.name == name &&
        other.defaultFps == defaultFps &&
        mapEquals(other.states, states) &&
        mapEquals(other.events, events) &&
        other.background == background &&
        other.basePath == basePath &&
        other.assetSource == assetSource;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        defaultFps,
        background,
        basePath,
        assetSource,
        Object.hashAll(states.entries.map((e) => Object.hash(e.key, e.value))),
        Object.hashAll(events.entries.map((e) => Object.hash(e.key, e.value))),
      );
}
