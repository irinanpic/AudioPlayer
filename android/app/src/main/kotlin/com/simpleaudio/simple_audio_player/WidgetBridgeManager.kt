package com.simpleaudio.simple_audio_player

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import com.ryanheise.audioservice.AudioServicePlugin
import com.ryanheise.audioservice.MediaButtonReceiver
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android ホーム画面ウィジェットと Flutter（Dart）間の `MethodChannel` ブリッジを一元管理するシングルトン。
 *
 * アプリ画面（Activity）を起動せずに、`AudioServicePlugin.getFlutterEngine` による
 * ヘッドレス `FlutterEngine` 起動および実行中エンジンへの直接コマンド送信を担う。
 */
object WidgetBridgeManager {
    private const val TAG = "WidgetBridgeManager"

    /** Dart 側 `AppConstants.homeWidgetChannelName` と一致させるチャネル名。 */
    const val CHANNEL_NAME = "com.simpleaudio.simple_audio_player/widget"

    /** ウィジェット操作アクション定数（Dart 側契約と一致）。 */
    const val ACTION_PLAY_PAUSE = "play_pause"
    const val ACTION_NEXT = "next"
    const val ACTION_PREVIOUS = "previous"

    private const val METHOD_SYNC_WIDGET_STATE = "syncWidgetState"
    private const val METHOD_GET_PENDING_WIDGET_ACTION = "getPendingWidgetAction"
    private const val METHOD_ACK_WIDGET_ACTION = "ackWidgetAction"
    private const val METHOD_ON_WIDGET_ACTION = "onWidgetAction"

    private const val MAX_FRAME_COUNT = 8
    private const val DEFAULT_PLAYING_FPS = 8
    private const val DEFAULT_IDLE_FPS = 4

    /** BroadcastReceiver.PendingResult を ANR 回避のため必ず終了させる安全タイムアウト（ミリ秒）。 */
    private const val PENDING_RESULT_TIMEOUT_MS = 6000L

    private val SUPPORTED_ACTIONS = setOf(ACTION_PLAY_PAUSE, ACTION_NEXT, ACTION_PREVIOUS)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    private var channel: MethodChannel? = null
    private var attachedMessenger: BinaryMessenger? = null
    private var attachedEngine: FlutterEngine? = null

    @Volatile
    private var dartReady: Boolean = false

    private var pendingAction: String? = null
    private var pendingBroadcastResult: BroadcastReceiver.PendingResult? = null
    private var pendingTimeoutRunnable: Runnable? = null

    /**
     * 指定された [FlutterEngine] へウィジェット用 `MethodChannel` を登録する。
     *
     * 同じ `BinaryMessenger` への重複登録を防ぎつつ、エンジン再起動・破棄ライフサイクルを監視して
     * 古いチャネル参照が残留しないようにする。
     *
     * @param context アプリケーションコンテキスト
     * @param flutterEngine アタッチ対象の FlutterEngine
     */
    fun attachEngine(context: Context, flutterEngine: FlutterEngine) {
        val appContext = context.applicationContext
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        synchronized(lock) {
            if (attachedMessenger === messenger && channel != null) {
                return
            }

            // 別のエンジンへ切り替わる場合は前のチャネルハンドラを解除し、準備完了フラグを初期化する
            if (attachedEngine !== flutterEngine) {
                channel?.setMethodCallHandler(null)
                dartReady = false
                registerEngineLifecycleListener(flutterEngine)
            }

            val methodChannel = MethodChannel(messenger, CHANNEL_NAME)
            methodChannel.setMethodCallHandler { call, result ->
                handleMethodCall(appContext, call, result)
            }

            channel = methodChannel
            attachedMessenger = messenger
            attachedEngine = flutterEngine
        }
    }

    /**
     * ウィジェットからの操作アクションを Dart 側へ配信する。
     *
     * 1. 既に Dart が準備完了していれば、Activity を開かずに `onWidgetAction` を即送信する。
     * 2. 未起動または Dart 未準備の場合は、アクションと `PendingResult` を保持したうえで
     *    `AudioServicePlugin.getFlutterEngine` をメインスレッドで呼び出し、画面なしの
     *    ヘッドレスエンジンを起動して Dart 側の `getPendingWidgetAction` 回収へつなぐ。
     * 3. ヘッドレス起動自体が例外で失敗した場合のみ、`MediaButtonReceiver` へフォールバックする。
     *
     * @param context アプリケーションまたはレシーバのコンテキスト
     * @param action ウィジェットアクション（`play_pause` / `next` / `previous`）
     * @param pendingResult 非同期ブロードキャスト完了通知用の `PendingResult`（任意）
     */
    fun dispatchWidgetAction(
        context: Context,
        action: String,
        pendingResult: BroadcastReceiver.PendingResult? = null
    ) {
        if (action !in SUPPORTED_ACTIONS) {
            finishResultSafely(pendingResult)
            return
        }

        val appContext = context.applicationContext
        mainHandler.post {
            invalidateEngineIfDisposed()

            val activeChannel: MethodChannel?
            val isReady: Boolean
            synchronized(lock) {
                activeChannel = channel
                isReady = dartReady
            }

            if (activeChannel != null && isReady) {
                try {
                    activeChannel.invokeMethod(METHOD_ON_WIDGET_ACTION, action)
                } catch (e: Exception) {
                    Log.w(TAG, "onWidgetAction の送信に失敗しました: ${e.message}")
                } finally {
                    finishResultSafely(pendingResult)
                }
                return@post
            }

            // Dart 未起動時はペンディングアクションとして保持し、最大6秒の安全タイムアウトを設定する
            holdPendingActionAndResult(action, pendingResult)

            try {
                val engine = AudioServicePlugin.getFlutterEngine(appContext)
                attachEngine(appContext, engine)
            } catch (e: Exception) {
                Log.e(
                    TAG,
                    "ヘッドレス FlutterEngine の起動に失敗したため MediaButtonReceiver へフォールバックします",
                    e
                )
                synchronized(lock) {
                    if (pendingAction == action) {
                        pendingAction = null
                    }
                }
                dispatchMediaButtonFallback(appContext, action)
                finishHeldPendingResult()
            }
        }
    }

    /**
     * Dart 側から呼び出される `MethodChannel` メソッドを処理する。
     *
     * @param appContext アプリケーションコンテキスト
     * @param call 受信したメソッド呼び出し
     * @param result Dart 側への応答返却オブジェクト
     */
    private fun handleMethodCall(
        appContext: Context,
        call: MethodCall,
        result: MethodChannel.Result
    ) {
        when (call.method) {
            METHOD_SYNC_WIDGET_STATE -> {
                dartReady = true
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error("INVALID_ARGS", "syncWidgetState の引数が不正です", null)
                    return
                }
                val state = parseWidgetState(args)
                WidgetStateStore.save(appContext, state)
                StepTuneWidgetProvider.updateAllWidgets(appContext)
                result.success(null)
            }

            METHOD_GET_PENDING_WIDGET_ACTION -> {
                dartReady = true
                val action = synchronized(lock) {
                    val current = pendingAction
                    pendingAction = null
                    current
                }
                result.success(action)
            }

            METHOD_ACK_WIDGET_ACTION -> {
                dartReady = true
                finishHeldPendingResult()
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    /**
     * エンジンの再起動・破棄イベントを監視し、無効なチャネル参照を残さないようにする。
     *
     * @param flutterEngine 監視対象の FlutterEngine
     */
    private fun registerEngineLifecycleListener(flutterEngine: FlutterEngine) {
        flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() {
                // ホットリスタート等で Dart Isolate が再初期化される前に準備完了状態をリセット
                dartReady = false
            }

            override fun onEngineWillDestroy() {
                synchronized(lock) {
                    if (attachedEngine === flutterEngine) {
                        channel?.setMethodCallHandler(null)
                        channel = null
                        attachedMessenger = null
                        attachedEngine = null
                        dartReady = false
                    }
                }
            }
        })
    }

    /**
     * `AudioServicePlugin` 管理下のキャッシュからエンジンが破棄済みでないかを検査し、
     * 破棄済みであればブリッジ状態をリセットする。
     */
    private fun invalidateEngineIfDisposed() {
        val engineId = AudioServicePlugin.getFlutterEngineId()
        val cachedEngine = FlutterEngineCache.getInstance().get(engineId)
        synchronized(lock) {
            if (attachedEngine != null && cachedEngine !== attachedEngine) {
                channel?.setMethodCallHandler(null)
                channel = null
                attachedMessenger = null
                attachedEngine = null
                dartReady = false
            }
        }
    }

    /**
     * ペンディングアクションと `BroadcastReceiver.PendingResult` を保持し、
     * 多重タップ時の古い `PendingResult` リークおよび 6 秒超過タイムアウトを防ぐ。
     *
     * @param action 保持するウィジェットアクション
     * @param newResult 今回取得した `PendingResult`
     */
    private fun holdPendingActionAndResult(
        action: String,
        newResult: BroadcastReceiver.PendingResult?
    ) {
        var previousResult: BroadcastReceiver.PendingResult? = null
        synchronized(lock) {
            pendingAction = action
            pendingTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingTimeoutRunnable = null

            if (pendingBroadcastResult != null && pendingBroadcastResult !== newResult) {
                previousResult = pendingBroadcastResult
            }
            pendingBroadcastResult = newResult

            if (newResult != null) {
                val timeoutRunnable = Runnable {
                    Log.w(TAG, "ackWidgetAction の応答がタイムアウトしたため PendingResult を終了します")
                    finishHeldPendingResult()
                }
                pendingTimeoutRunnable = timeoutRunnable
                mainHandler.postDelayed(timeoutRunnable, PENDING_RESULT_TIMEOUT_MS)
            }
        }
        // ロック外で安全に前の PendingResult を完了させる
        finishResultSafely(previousResult)
    }

    /**
     * 保持中の `BroadcastReceiver.PendingResult` とタイムアウト監視を解放・終了する。
     */
    private fun finishHeldPendingResult() {
        var resultToFinish: BroadcastReceiver.PendingResult? = null
        synchronized(lock) {
            pendingTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingTimeoutRunnable = null
            resultToFinish = pendingBroadcastResult
            pendingBroadcastResult = null
        }
        finishResultSafely(resultToFinish)
    }

    /**
     * `PendingResult.finish()` を二重呼び出し・例外に対して安全に実行する。
     *
     * @param pendingResult 終了対象の `PendingResult`
     */
    private fun finishResultSafely(pendingResult: BroadcastReceiver.PendingResult?) {
        if (pendingResult == null) {
            return
        }
        try {
            pendingResult.finish()
        } catch (_: IllegalStateException) {
            // 既に finish() 済み、または OS 側でタイムアウト回収済みの場合は無視する
        }
    }

    /**
     * ヘッドレス起動が利用できない場合の最終フォールバックとして `MediaButtonReceiver` へキーイベントを送信する。
     *
     * @param context アプリケーションコンテキスト
     * @param action ウィジェットアクション
     */
    private fun dispatchMediaButtonFallback(context: Context, action: String) {
        val keyCode = when (action) {
            ACTION_PLAY_PAUSE -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            ACTION_NEXT -> KeyEvent.KEYCODE_MEDIA_NEXT
            ACTION_PREVIOUS -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> return
        }
        val intent = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
            component = ComponentName(context, MediaButtonReceiver::class.java)
            putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
        }
        try {
            context.sendBroadcast(intent)
        } catch (e: Exception) {
            Log.w(TAG, "MediaButtonReceiver フォールバック送信に失敗しました: ${e.message}")
        }
    }

    /**
     * Dart 側から渡された Map 引数を [WidgetState] へ安全に変換する。
     *
     * @param args `syncWidgetState` の引数マップ
     * @return パース済みの [WidgetState]
     */
    private fun parseWidgetState(args: Map<*, *>): WidgetState {
        return WidgetState(
            isPlaying = (args["isPlaying"] as? Boolean) ?: false,
            hasTrack = (args["hasTrack"] as? Boolean) ?: false,
            title = (args["title"] as? String) ?: "",
            artist = (args["artist"] as? String) ?: "",
            isDarkMode = (args["isDarkMode"] as? Boolean) ?: true,
            animationEnabled = (args["animationEnabled"] as? Boolean) ?: true,
            playingFrames = parseStringList(args["playingFrames"]),
            playingFps = (args["playingFps"] as? Number)?.toInt()?.coerceAtLeast(1)
                ?: DEFAULT_PLAYING_FPS,
            idleFrames = parseStringList(args["idleFrames"]),
            idleFps = (args["idleFps"] as? Number)?.toInt()?.coerceAtLeast(1)
                ?: DEFAULT_IDLE_FPS,
            characterName = (args["characterName"] as? String) ?: ""
        )
    }

    /**
     * 動的リストから最大8件の非空文字列リストを抽出する。
     *
     * @param raw 動的リストオブジェクト
     * @return 文字列リスト
     */
    private fun parseStringList(raw: Any?): List<String> {
        val list = raw as? List<*> ?: return emptyList()
        return list.mapNotNull { it as? String }
            .filter { it.isNotBlank() }
            .take(MAX_FRAME_COUNT)
    }
}
