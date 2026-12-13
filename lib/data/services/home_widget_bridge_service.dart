import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/app_constants.dart';
import '../models/app_settings.dart';
import '../models/character_config.dart';
import '../models/track.dart';

/// ホームウィジェットからの操作アクションを受信するコールバック型。
typedef WidgetActionHandler = FutureOr<void> Function(String action);

/// Android ホーム画面ウィジェット（`StepTuneWidgetProvider`）との連携ブリッジサービス。
///
/// `MethodChannel`（[AppConstants.homeWidgetChannelName]）を介して再生状態・楽曲情報・
/// キャラクターの縮小用 PNG フレームパスをネイティブ側へ同期し、
/// ウィジェットボタン操作（`onWidgetAction` / `getPendingWidgetAction` / `ackWidgetAction`）を中継する。
///
/// 非 Android 環境やテスト環境でネイティブ実装が未接続の場合は、例外を外へ漏らさず
/// 安全な No-Op として動作する。
class HomeWidgetBridgeService {
  static const String _cacheRootFolderName = 'widget_frames';
  static const String _signatureFileName = '.signature';

  final MethodChannel _channel;
  /// プラットフォーム有効フラグの上書き値（テスト用）
  final bool? isSupportedOverride;
  final AssetBundle _assetBundle;
  final Future<Directory> Function() _supportDirectoryProvider;

  WidgetActionHandler? _actionHandler;
  Future<void> _syncQueue = Future<void>.value();
  final Map<String, Future<List<String>>> _slotInFlight = {};

  /// [HomeWidgetBridgeService] を生成する。
  ///
  /// テスト容易性のため、チャネル・プラットフォーム対応フラグ・アセットバンドル・
  /// サポートディレクトリ解決関数を任意に注入できる。
  ///
  /// @param channel 差し替え用 [MethodChannel]（省略時は既定チャネル）
  /// @param isSupportedOverride プラットフォーム有効フラグの上書き（省略時は Android 実機のみ true）
  /// @param assetBundle アセット読込用 [AssetBundle]（省略時は [rootBundle]）
  /// @param supportDirectoryProvider キャッシュ基準ディレクトリ解決関数（省略時は `getApplicationSupportDirectory`）
  HomeWidgetBridgeService({
    MethodChannel? channel,
    this.isSupportedOverride,
    AssetBundle? assetBundle,
    Future<Directory> Function()? supportDirectoryProvider,
  })  : _channel =
            channel ?? const MethodChannel(AppConstants.homeWidgetChannelName),
        _assetBundle = assetBundle ?? rootBundle,
        _supportDirectoryProvider =
            supportDirectoryProvider ?? getApplicationSupportDirectory;

  /// この実行環境でホームウィジェット連携が有効かどうかを返す。
  ///
  /// @return Android 環境またはテスト上書きで有効な場合 true
  bool get isSupported =>
      isSupportedOverride ?? (!kIsWeb && Platform.isAndroid);

  /// キャラクターと解決済みモーションから最大 [AppConstants.widgetMaxFrameCount] 枚の
  /// PNG フレームを読み込み、`getApplicationSupportDirectory()/widget_frames/` 配下へ書き出す。
  ///
  /// 入力署名（キャラID・モーションキー・FPS・各フレームのパス／外部ファイル更新情報）が
  /// 前回書き出し時と一致し、かつ全出力ファイルが揃っている場合はディスク書き込みをスキップして
  /// フラッシュ I/O を最小化する。フレーム数が減った場合は古い余剰ファイルも削除する。
  ///
  /// @param character 対象のキャラクター設定
  /// @param motion 解決済みのウィジェットモーション
  /// @param slot 用途別スロット名（例: `playing`, `idle`）
  /// @return ネイティブ側へ渡すキャッシュ済み PNG ファイルの絶対パス一覧
  Future<List<String>> resolveAndCacheFrames({
    required CharacterConfig character,
    required ResolvedWidgetMotion motion,
    String slot = 'default',
  }) async {
    final safeSlot = _sanitizeSlotName(slot);
    final previous = _slotInFlight[safeSlot];
    final completer = Completer<List<String>>();
    _slotInFlight[safeSlot] = completer.future;

    try {
      if (previous != null) {
        await previous.catchError((_) => const <String>[]);
      }
      final result = await _resolveAndCacheFramesInternal(
        character: character,
        motion: motion,
        safeSlot: safeSlot,
      );
      completer.complete(result);
      return result;
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
      rethrow;
    } finally {
      if (identical(_slotInFlight[safeSlot], completer.future)) {
        _slotInFlight.remove(safeSlot);
      }
    }
  }

  Future<List<String>> _resolveAndCacheFramesInternal({
    required CharacterConfig character,
    required ResolvedWidgetMotion motion,
    required String safeSlot,
  }) async {
    final limitedFrames = motion.frames
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(AppConstants.widgetMaxFrameCount)
        .toList(growable: false);

    final supportDir = await _supportDirectoryProvider();
    final slotDir = Directory(
      p.join(supportDir.path, _cacheRootFolderName, safeSlot),
    );

    if (limitedFrames.isEmpty) {
      await _cleanupSlotDirectory(slotDir, keepNames: const {});
      return const [];
    }

    final resolvedSources = [
      for (final frameName in limitedFrames) character.resolveFramePath(frameName),
    ];

    final signature = await _buildInputSignature(
      character: character,
      motion: motion,
      resolvedSources: resolvedSources,
    );

    final sigFile = File(p.join(slotDir.path, _signatureFileName));
    final expectedFileNames = [
      for (var i = 0; i < resolvedSources.length; i++) _frameFileName(i),
    ];
    final expectedPaths = [
      for (final name in expectedFileNames) p.join(slotDir.path, name),
    ];

    if (await _isCacheValid(
      slotDir: slotDir,
      sigFile: sigFile,
      expectedSignature: signature,
      expectedFileNames: expectedFileNames,
      expectedPaths: expectedPaths,
    )) {
      return List<String>.unmodifiable(expectedPaths);
    }

    if (!await slotDir.exists()) {
      await slotDir.create(recursive: true);
    }

    final writtenPaths = <String>[];
    final keepNames = <String>{_signatureFileName};

    for (var i = 0; i < resolvedSources.length; i++) {
      final bytes = await _readFrameBytes(
        sourcePath: resolvedSources[i],
        assetSource: character.assetSource,
      );
      if (bytes == null || bytes.isEmpty) {
        continue;
      }

      final fileName = _frameFileName(writtenPaths.length);
      final targetPath = p.join(slotDir.path, fileName);
      final targetFile = File(targetPath);
      await targetFile.writeAsBytes(bytes, flush: true);
      writtenPaths.add(targetPath);
      keepNames.add(fileName);
    }

    if (writtenPaths.isEmpty) {
      await _cleanupSlotDirectory(slotDir, keepNames: const {});
      return const [];
    }

    await _cleanupSlotDirectory(slotDir, keepNames: keepNames);
    await sigFile.writeAsString(signature, flush: true);

    return List<String>.unmodifiable(writtenPaths);
  }

  /// ネイティブ側の `syncWidgetState` 契約に準拠した送信ペイロードを構築する。
  ///
  /// 完全省電力モードが有効な場合は、`widgetAnimationEnabled` が true でも
  /// 送信する `animationEnabled` を `false` に抑える。
  ///
  /// @param isPlaying 現在再生中かどうか
  /// @param currentTrack 現在選択・再生中の楽曲（未選択時は null）
  /// @param settings アプリ設定
  /// @param character 表示対象キャラクター設定（未読込時は null）
  /// @param playingFrames キャッシュ済み再生中フレームパス一覧
  /// @param playingFps 再生中モーションFPS
  /// @param idleFrames キャッシュ済み休憩中フレームパス一覧
  /// @param idleFps 休憩中モーションFPS
  /// @return MethodChannel 送信用のマップ
  Map<String, dynamic> buildWidgetStatePayload({
    required bool isPlaying,
    required Track? currentTrack,
    required AppSettings settings,
    required CharacterConfig? character,
    required List<String> playingFrames,
    required int playingFps,
    required List<String> idleFrames,
    required int idleFps,
  }) {
    final effectiveTitle = currentTrack == null
        ? ''
        : (currentTrack.title.trim().isNotEmpty
            ? currentTrack.title.trim()
            : p.basenameWithoutExtension(currentTrack.filePath));
    final effectiveArtist = currentTrack?.artist.trim() ?? '';
    final effectiveAnimationEnabled =
        !settings.powerSavingMode && settings.widgetAnimationEnabled;

    return <String, dynamic>{
      'isPlaying': isPlaying,
      'hasTrack': currentTrack != null,
      'title': effectiveTitle,
      'artist': effectiveArtist,
      'isDarkMode': settings.isDarkMode,
      'animationEnabled': effectiveAnimationEnabled,
      'playingFrames': List<String>.unmodifiable(
        playingFrames.take(AppConstants.widgetMaxFrameCount),
      ),
      'playingFps': playingFps < 1 ? 1 : playingFps,
      'idleFrames': List<String>.unmodifiable(
        idleFrames.take(AppConstants.widgetMaxFrameCount),
      ),
      'idleFps': idleFps < 1 ? 1 : idleFps,
      'characterName': character?.name ?? '',
    };
  }

  /// 現在の再生状態・楽曲・設定・キャラクターフレームを Android ウィジェットへ同期する。
  ///
  /// 連続呼び出し時は内部キューで直列化し、フレーム書き出しと送信順序の競合を防止する。
  /// 非 Android 環境またはネイティブ未接続時は安全に No-Op となる。
  ///
  /// @param isPlaying 現在再生中かどうか
  /// @param currentTrack 現在選択・再生中の楽曲
  /// @param settings アプリ設定
  /// @param character ウィジェット表示用キャラクター設定
  /// @return 同期完了Future
  Future<void> syncWidgetState({
    required bool isPlaying,
    required Track? currentTrack,
    required AppSettings settings,
    required CharacterConfig? character,
  }) {
    if (!isSupported) {
      return Future<void>.value();
    }

    final task = _syncQueue.then((_) async {
      await _syncWidgetStateInternal(
        isPlaying: isPlaying,
        currentTrack: currentTrack,
        settings: settings,
        character: character,
      );
    });

    // 1回の同期失敗で後続の同期チェーンが詰まらないように握りつぶす
    _syncQueue = task.catchError((_) {});
    return task;
  }

  Future<void> _syncWidgetStateInternal({
    required bool isPlaying,
    required Track? currentTrack,
    required AppSettings settings,
    required CharacterConfig? character,
  }) async {
    var playingFrames = const <String>[];
    var playingFps = AppConstants.defaultCharacterFps;
    var idleFrames = const <String>[];
    var idleFps = AppConstants.defaultCharacterFps;

    if (character != null) {
      final playingMotion = character.resolveWidgetMotion(
        isPlaying: true,
        motionKey: settings.widgetPlayingMotionKey,
      );
      final idleMotion = character.resolveWidgetMotion(
        isPlaying: false,
        motionKey: settings.widgetIdleMotionKey,
      );

      playingFps = playingMotion.fps;
      idleFps = idleMotion.fps;

      try {
        playingFrames = await resolveAndCacheFrames(
          character: character,
          motion: playingMotion,
          slot: 'playing',
        );
        idleFrames = await resolveAndCacheFrames(
          character: character,
          motion: idleMotion,
          slot: 'idle',
        );
      } catch (_) {
        // ストレージ書込エラー時も楽曲名や再生状態だけはウィジェットへ届ける
      }
    }

    final payload = buildWidgetStatePayload(
      isPlaying: isPlaying,
      currentTrack: currentTrack,
      settings: settings,
      character: character,
      playingFrames: playingFrames,
      playingFps: playingFps,
      idleFrames: idleFrames,
      idleFps: idleFps,
    );

    try {
      await _channel.invokeMethod<void>('syncWidgetState', payload);
    } on MissingPluginException {
      // テスト環境やネイティブ未接続時は No-Op
    } on PlatformException {
      // プラットフォームエラー時もアプリ本体を落とさない
    } catch (_) {
      // 予期せぬチャネル例外を握りつぶす
    }
  }

  /// ヘッドレス起動時に Android 側が保持している保留中のウィジェット操作を取得する。
  ///
  /// Android 側で取得と同時にクリアされる。未サポート環境や未保留時は `null` を返す。
  ///
  /// @return アクション名（`play_pause` / `next` / `previous`）、または `null`
  Future<String?> getPendingWidgetAction() async {
    if (!isSupported) return null;
    try {
      final action =
          await _channel.invokeMethod<String>('getPendingWidgetAction');
      final trimmed = action?.trim();
      if (trimmed == null || trimmed.isEmpty) {
        return null;
      }
      return trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Android 側へ保留中ウィジェット操作の処理完了を通知する。
  ///
  /// ヘッドレス起動時の `BroadcastReceiver.PendingResult` を安全に `finish()` させる。
  ///
  /// @return 通知が正常に処理された場合は true、未サポート／失敗時は false
  Future<bool> ackWidgetAction() async {
    if (!isSupported) return false;
    try {
      final acked = await _channel.invokeMethod<bool>('ackWidgetAction');
      return acked ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// ネイティブ側からの `onWidgetAction` 呼び出しを受け取るハンドラを登録する。
  ///
  /// `null` を渡すとハンドラを解除する。非 Android 環境では何もしない。
  ///
  /// @param handler アクション名を受け取るコールバック（解除時は `null`）
  void setActionHandler(WidgetActionHandler? handler) {
    _actionHandler = handler;
    if (!isSupported) return;

    if (handler == null) {
      try {
        _channel.setMethodCallHandler(null);
      } catch (_) {}
      return;
    }

    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'onWidgetAction') {
          return null;
        }
        final action = (call.arguments as String?)?.trim();
        if (action == null || action.isEmpty) {
          return null;
        }
        await _actionHandler?.call(action);
        return null;
      });
    } catch (_) {
      // バインディング未初期化等の環境では安全に無視する
    }
  }

  Future<String> _buildInputSignature({
    required CharacterConfig character,
    required ResolvedWidgetMotion motion,
    required List<String> resolvedSources,
  }) async {
    final buffer = StringBuffer()
      ..writeln(character.id)
      ..writeln(character.assetSource.name)
      ..writeln(character.basePath)
      ..writeln(motion.key)
      ..writeln(motion.fps);

    for (final source in resolvedSources) {
      if (character.assetSource == CharacterAssetSource.file) {
        try {
          final stat = await File(source).stat();
          buffer.writeln(
            '$source|${stat.size}|${stat.modified.millisecondsSinceEpoch}',
          );
        } catch (_) {
          buffer.writeln('$source|missing');
        }
      } else {
        buffer.writeln(source);
      }
    }
    return buffer.toString();
  }

  Future<bool> _isCacheValid({
    required Directory slotDir,
    required File sigFile,
    required String expectedSignature,
    required List<String> expectedFileNames,
    required List<String> expectedPaths,
  }) async {
    if (!await slotDir.exists() || !await sigFile.exists()) {
      return false;
    }
    try {
      final currentSignature = await sigFile.readAsString();
      if (currentSignature != expectedSignature) {
        return false;
      }

      for (final filePath in expectedPaths) {
        final file = File(filePath);
        if (!await file.exists() || await file.length() <= 0) {
          return false;
        }
      }

      final allowedNames = <String>{_signatureFileName, ...expectedFileNames};
      await for (final entity in slotDir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (!allowedNames.contains(name)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Uint8List?> _readFrameBytes({
    required String sourcePath,
    required CharacterAssetSource assetSource,
  }) async {
    try {
      if (assetSource == CharacterAssetSource.asset) {
        final byteData = await _assetBundle.load(sourcePath);
        return byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
      }
      final file = File(sourcePath);
      if (!await file.exists()) {
        return null;
      }
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> _cleanupSlotDirectory(
    Directory slotDir, {
    required Set<String> keepNames,
  }) async {
    if (!await slotDir.exists()) return;
    try {
      await for (final entity in slotDir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (!keepNames.contains(name)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  String _frameFileName(int index) {
    final padded = index.toString().padLeft(2, '0');
    return 'frame_$padded.png';
  }

  String _sanitizeSlotName(String raw) {
    final sanitized = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return sanitized.isEmpty ? 'default' : sanitized;
  }
}

/// [HomeWidgetBridgeService] インスタンスを提供する Riverpod プロバイダー。
final homeWidgetBridgeServiceProvider = Provider<HomeWidgetBridgeService>((ref) {
  final service = HomeWidgetBridgeService();
  ref.onDispose(() {
    service.setActionHandler(null);
  });
  return service;
});
