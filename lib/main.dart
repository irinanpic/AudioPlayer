import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/app_constants.dart';
import 'core/app_theme.dart';
import 'data/engines/audio_engine_factory.dart';
import 'providers/app_bootstrap_provider.dart';
import 'providers/settings_providers.dart';
import 'ui/screens/home_screen.dart';

/// アプリケーションのエントリポイント。
///
/// プラットフォーム別にローカルDB（Windows向け `sqflite_common_ffi`）および
/// 再生エンジン（Windows: `MediaKit` / Android: `AudioService`）を初期化した上で、
/// ヘッドレス起動にも対応する [appBootstrapProvider] をフレーム描画前に開始し、
/// [UncontrolledProviderScope] 配下にルートウィジェットを起動する。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!kIsWeb && Platform.isWindows) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  try {
    await AudioEngineFactory.ensurePlatformInitialized();
  } catch (error) {
    // ネイティブサービス初期化が一時的に失敗してもアプリ画面は安全に起動させる
    debugPrint('再生エンジン事前初期化中にエラーが発生しました: $error');
  }

  final container = ProviderContainer();
  // ヘッドレス起動時も画面描画を待たずに前回曲復元・保留ウィジェット操作を実行する
  unawaited(container.read(appBootstrapProvider).initialize());

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const SimpleAudioPlayerApp(),
    ),
  );
}

/// シンプル省電力音楽プレーヤーのルートウィジェット。
///
/// 設定状態からダークモード／ライトモードを動的に適用し、[HomeScreen] を表示する。
class SimpleAudioPlayerApp extends ConsumerWidget {
  /// [SimpleAudioPlayerApp] を生成する。
  const SimpleAudioPlayerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDarkMode = ref.watch(
      settingsProvider.select((async) => async.value?.isDarkMode ?? true),
    );

    return MaterialApp(
      title: AppConstants.appTitle,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: isDarkMode ? ThemeMode.dark : ThemeMode.light,
      home: const HomeScreen(),
    );
  }
}
