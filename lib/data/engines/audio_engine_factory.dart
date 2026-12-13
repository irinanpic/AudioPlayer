import 'dart:io';

import 'package:flutter/foundation.dart';

import 'android_audio_engine.dart';
import 'audio_engine.dart';
import 'mock_audio_engine.dart';
import 'windows_audio_engine.dart';

/// 実行プラットフォームやテストフラグに応じて適切な [AudioEngine] を生成するファクトリ。
///
/// Androidでは [AndroidAudioEngine]、Windowsでは [WindowsAudioEngine]、
/// テスト時や未対応プラットフォームでは [MockAudioEngine] を返す。
class AudioEngineFactory {
  const AudioEngineFactory._();

  /// プラットフォームに応じた再生エンジンの事前初期化を実行する。
  ///
  /// `main.dart` で `runApp` 前に呼び出すことで、Androidの `AudioService` 登録や
  /// Windowsの `MediaKit` 初期化を安全に完了させる。
  ///
  /// @param useMock テスト用モックモード（true の場合は初期化をスキップ）
  /// @param isAndroidOverride テスト用のAndroid判定上書き値
  /// @param isWindowsOverride テスト用のWindows判定上書き値
  /// @return 初期化完了Future
  static Future<void> ensurePlatformInitialized({
    bool useMock = false,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) async {
    if (useMock || kIsWeb) return;

    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    final isWindows = isWindowsOverride ?? Platform.isWindows;

    if (isAndroid) {
      await AndroidAudioEngine.ensureInitialized();
    } else if (isWindows) {
      WindowsAudioEngine.ensureMediaKitInitialized();
    }
  }

  /// 実行環境またはテストフラグに応じた [AudioEngine] インスタンスを生成する。
  ///
  /// @param useMock true の場合はネイティブ環境であっても [MockAudioEngine] を返す
  /// @param isAndroidOverride テスト用のAndroid判定上書き値
  /// @param isWindowsOverride テスト用のWindows判定上書き値
  /// @return 生成された [AudioEngine] 実装インスタンス
  static AudioEngine create({
    bool useMock = false,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) {
    if (useMock || kIsWeb) {
      return MockAudioEngine();
    }

    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    if (isAndroid) {
      return AndroidAudioEngine();
    }

    final isWindows = isWindowsOverride ?? Platform.isWindows;
    if (isWindows) {
      return WindowsAudioEngine();
    }

    return MockAudioEngine();
  }
}
