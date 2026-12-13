package com.simpleaudio.simple_audio_player

import android.app.ActivityManager
import android.content.Context
import android.media.AudioManager
import android.os.Process
import org.json.JSONArray

/**
 * ホーム画面ウィジェットの表示・動作状態を保持するデータモデル。
 *
 * @property isPlaying 保存時点の再生中フラグ
 * @property hasTrack 再生対象または復元対象の楽曲が存在するか
 * @property title 表示用の楽曲タイトル
 * @property artist 表示用のアーティスト名
 * @property isDarkMode ダークテーマ配色の適用有無
 * @property animationEnabled キャラクターのコマ送りアニメーション有効フラグ
 * @property playingFrames 再生中モーションの PNG 絶対パス一覧（最大8枚・順序維持）
 * @property playingFps 再生中モーションの FPS
 * @property idleFrames 休憩中モーションの PNG 絶対パス一覧（最大8枚・順序維持）
 * @property idleFps 休憩中モーションの FPS
 * @property characterName 表示中のキャラクター名
 * @property processPid 状態保存時のアプリプロセス PID（再起動・タスクキル検知用）
 */
data class WidgetState(
    val isPlaying: Boolean = false,
    val hasTrack: Boolean = false,
    val title: String = "",
    val artist: String = "",
    val isDarkMode: Boolean = true,
    val animationEnabled: Boolean = true,
    val playingFrames: List<String> = emptyList(),
    val playingFps: Int = 8,
    val idleFrames: List<String> = emptyList(),
    val idleFps: Int = 4,
    val characterName: String = "",
    val processPid: Int = 0
)

/**
 * ウィジェット表示状態を `SharedPreferences` へ永続化・復元し、
 * 実プロセスの生存状況に基づいた再生状態の整合性補正を担うストア。
 */
object WidgetStateStore {
    private const val PREFS_NAME = "step_tune_widget_prefs"
    private const val AUDIO_SERVICE_CLASS_NAME = "com.ryanheise.audioservice.AudioService"

    private const val KEY_IS_PLAYING = "is_playing"
    private const val KEY_HAS_TRACK = "has_track"
    private const val KEY_TITLE = "title"
    private const val KEY_ARTIST = "artist"
    private const val KEY_IS_DARK_MODE = "is_dark_mode"
    private const val KEY_ANIMATION_ENABLED = "animation_enabled"
    private const val KEY_PLAYING_FRAMES = "playing_frames"
    private const val KEY_PLAYING_FPS = "playing_fps"
    private const val KEY_IDLE_FRAMES = "idle_frames"
    private const val KEY_IDLE_FPS = "idle_fps"
    private const val KEY_CHARACTER_NAME = "character_name"
    private const val KEY_PROCESS_PID = "process_pid"

    private const val DEFAULT_PLAYING_FPS = 8
    private const val DEFAULT_IDLE_FPS = 4
    private const val MAX_FRAME_COUNT = 8

    /**
     * ウィジェット状態を `SharedPreferences` へ保存する。
     *
     * フレーム順序を保持するため、`StringSet`（順不同）ではなく JSON 配列文字列として保存する。
     * あわせて現在のプロセス PID を記録し、OS 再起動やタスクキル後の状態判定に用いる。
     *
     * @param context アプリケーションまたはウィジェットのコンテキスト
     * @param state 保存するウィジェット状態
     */
    fun save(context: Context, state: WidgetState) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val playingJson = JSONArray(state.playingFrames.take(MAX_FRAME_COUNT)).toString()
        val idleJson = JSONArray(state.idleFrames.take(MAX_FRAME_COUNT)).toString()

        prefs.edit()
            .putBoolean(KEY_IS_PLAYING, state.isPlaying)
            .putBoolean(KEY_HAS_TRACK, state.hasTrack)
            .putString(KEY_TITLE, state.title)
            .putString(KEY_ARTIST, state.artist)
            .putBoolean(KEY_IS_DARK_MODE, state.isDarkMode)
            .putBoolean(KEY_ANIMATION_ENABLED, state.animationEnabled)
            .putString(KEY_PLAYING_FRAMES, playingJson)
            .putInt(KEY_PLAYING_FPS, state.playingFps.coerceAtLeast(1))
            .putString(KEY_IDLE_FRAMES, idleJson)
            .putInt(KEY_IDLE_FPS, state.idleFps.coerceAtLeast(1))
            .putString(KEY_CHARACTER_NAME, state.characterName)
            .putInt(KEY_PROCESS_PID, Process.myPid())
            .apply()
    }

    /**
     * 保存済みのウィジェット状態を読み込む。
     *
     * @param context アプリケーションまたはウィジェットのコンテキスト
     * @return 読み込まれた [WidgetState]（未保存項目は既定値）
     */
    fun load(context: Context): WidgetState {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return WidgetState(
            isPlaying = prefs.getBoolean(KEY_IS_PLAYING, false),
            hasTrack = prefs.getBoolean(KEY_HAS_TRACK, false),
            title = prefs.getString(KEY_TITLE, "") ?: "",
            artist = prefs.getString(KEY_ARTIST, "") ?: "",
            isDarkMode = prefs.getBoolean(KEY_IS_DARK_MODE, true),
            animationEnabled = prefs.getBoolean(KEY_ANIMATION_ENABLED, true),
            playingFrames = decodeFrameList(prefs.getString(KEY_PLAYING_FRAMES, null)),
            playingFps = prefs.getInt(KEY_PLAYING_FPS, DEFAULT_PLAYING_FPS).coerceAtLeast(1),
            idleFrames = decodeFrameList(prefs.getString(KEY_IDLE_FRAMES, null)),
            idleFps = prefs.getInt(KEY_IDLE_FPS, DEFAULT_IDLE_FPS).coerceAtLeast(1),
            characterName = prefs.getString(KEY_CHARACTER_NAME, "") ?: "",
            processPid = prefs.getInt(KEY_PROCESS_PID, 0)
        )
    }

    /**
     * 実際に再生中とみなしてよいかを判定し、プロセス終了後の古い再生フラグを自動修復する。
     *
     * OS 再起動やタスクキル後は `SharedPreferences` 上で `isPlaying = true` が残留しうるため、
     * 保存時の PID と現プロセスの PID を比較する。さらに同一プロセス内でも通知削除等で
     * 再生実体が終了しているケースを検知するため、自アプリの `AudioService` 稼働状況と
     * `AudioManager.isMusicActive` の双方を確認し、非稼働時は休憩状態（`false`）へ修復する。
     * （`com.ryanheise.audioservice.AudioService.instance` はパッケージプライベートのため、
     * リフレクションに頼らず公開 API の組み合わせで安全に判定する。）
     *
     * @param context アプリケーションまたはウィジェットのコンテキスト
     * @return 実効上の再生状態（再生中なら `true`、休憩状態なら `false`）
     */
    fun resolveEffectiveIsPlaying(context: Context): Boolean {
        val appContext = context.applicationContext
        val state = load(appContext)
        if (!state.isPlaying) {
            return false
        }

        val sameProcess = state.processPid != 0 && state.processPid == Process.myPid()
        if (!sameProcess) {
            repairPlayingFlagToFalse(appContext)
            return false
        }

        val serviceAlive = isOwnAudioServiceRunning(appContext)
        val musicActive = isMusicActive(appContext)
        if (!serviceAlive && !musicActive) {
            repairPlayingFlagToFalse(appContext)
            return false
        }

        return true
    }

    /**
     * 保存された再生中フラグのみを安全に `false`（休憩状態）へ修復する。
     *
     * @param context アプリケーションコンテキスト
     */
    private fun repairPlayingFlagToFalse(context: Context) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_IS_PLAYING, false)
            .apply()
    }

    /**
     * 自プロセス内で `audio_service` の再生サービスが稼働中かを判定する。
     *
     * `ActivityManager.getRunningServices` は他アプリ向けには制限されているが、
     * Android 公式仕様上、自アプリ自身のサービス取得には継続して利用できるため採用している。
     *
     * @param context アプリケーションコンテキスト
     * @return `AudioService` が稼働中であれば `true`
     */
    private fun isOwnAudioServiceRunning(context: Context): Boolean {
        val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return false
        @Suppress("DEPRECATION")
        val services = try {
            activityManager.getRunningServices(Int.MAX_VALUE)
        } catch (_: SecurityException) {
            null
        } ?: return false
        return services.any { it.service.className == AUDIO_SERVICE_CLASS_NAME }
    }

    /**
     * 端末のオーディオストリームが現在アクティブかを判定する。
     *
     * @param context アプリケーションコンテキスト
     * @return 音声出力がアクティブであれば `true`
     */
    private fun isMusicActive(context: Context): Boolean {
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return false
        return audioManager.isMusicActive
    }

    /**
     * JSON 配列文字列からフレームパス一覧（最大8件）を順序を維持して復元する。
     *
     * @param rawJson JSON 配列文字列
     * @return ファイルパスのリスト
     */
    private fun decodeFrameList(rawJson: String?): List<String> {
        if (rawJson.isNullOrBlank()) {
            return emptyList()
        }
        return try {
            val array = JSONArray(rawJson)
            val result = ArrayList<String>(minOf(array.length(), MAX_FRAME_COUNT))
            for (i in 0 until minOf(array.length(), MAX_FRAME_COUNT)) {
                val path = array.optString(i, "")
                if (path.isNotBlank()) {
                    result.add(path)
                }
            }
            result
        } catch (_: Exception) {
            emptyList()
        }
    }
}
