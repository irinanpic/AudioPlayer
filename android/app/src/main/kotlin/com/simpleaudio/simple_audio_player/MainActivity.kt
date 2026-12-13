package com.simpleaudio.simple_audio_player

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * StepTune 用メインアクティビティ（`audio_service` によるバックグラウンド再生および
 * ホーム画面ウィジェット用 `MethodChannel` 連携に対応）。
 */
class MainActivity : AudioServiceActivity() {

    /**
     * `FlutterEngine` 構成時に標準プラグイン登録とウィジェット用チャネル登録を実行する。
     *
     * @param flutterEngine 構成対象の FlutterEngine
     */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WidgetBridgeManager.attachEngine(applicationContext, flutterEngine)
    }
}
