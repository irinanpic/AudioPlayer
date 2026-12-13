package com.simpleaudio.simple_audio_player

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.View
import android.widget.RemoteViews
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * StepTune ホーム画面ウィジェットの描画更新および操作ブロードキャスト受信を担う AppWidgetProvider。
 *
 * キャラクターのフレーム画像を最大 112x112px（最大8枚）へ縮小デコードして
 * `ViewFlipper` または静止画 `ImageView` へ反映し、ボタン操作時はアプリ本体を開かずに
 * [WidgetBridgeManager] 経由でバックグラウンド制御を実行する。
 */
class StepTuneWidgetProvider : AppWidgetProvider() {

    /**
     * ウィジェット更新要求時に全インスタンスへ最新状態の [RemoteViews] を適用する。
     *
     * @param context ウィジェットコンテキスト
     * @param appWidgetManager AppWidgetManager インスタンス
     * @param appWidgetIds 更新対象のウィジェット ID 配列
     */
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        if (appWidgetIds.isEmpty()) {
            return
        }
        val views = buildRemoteViews(context)
        appWidgetManager.updateAppWidget(appWidgetIds, views)
    }

    /**
     * ウィジェット操作ボタンからのブロードキャストおよび標準イベントを受信する。
     *
     * 操作ボタン受信時は `goAsync()` で非同期完了権を確保し、ヘッドレス FlutterEngine の
     * 起動・操作完了まで OS にプロセスを破棄されにくくする。
     *
     * @param context レシーバコンテキスト
     * @param intent 受信インテント
     */
    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)

        val widgetAction = when (intent.action) {
            ACTION_PLAY_PAUSE -> WidgetBridgeManager.ACTION_PLAY_PAUSE
            ACTION_NEXT -> WidgetBridgeManager.ACTION_NEXT
            ACTION_PREVIOUS -> WidgetBridgeManager.ACTION_PREVIOUS
            else -> null
        } ?: return

        val pendingResult = goAsync()
        WidgetBridgeManager.dispatchWidgetAction(
            context = context.applicationContext,
            action = widgetAction,
            pendingResult = pendingResult
        )
    }

    companion object {
        /** ウィジェット操作用の明示的ブロードキャストアクション定数。 */
        const val ACTION_PLAY_PAUSE = "com.simpleaudio.simple_audio_player.widget.ACTION_PLAY_PAUSE"
        const val ACTION_NEXT = "com.simpleaudio.simple_audio_player.widget.ACTION_NEXT"
        const val ACTION_PREVIOUS = "com.simpleaudio.simple_audio_player.widget.ACTION_PREVIOUS"

        /** RemoteViews の Binder IPC 上限（約1MB）を超えないためのフレーム上限・解像度上限。 */
        private const val MAX_FRAME_COUNT = 8
        private const val MAX_FRAME_PIXEL_SIZE = 112
        private const val MIN_FLIP_INTERVAL_MS = 80
        private const val MAX_FLIP_INTERVAL_MS = 2000

        private const val REQUEST_CODE_OPEN_APP = 100
        private const val REQUEST_CODE_PREVIOUS = 101
        private const val REQUEST_CODE_PLAY_PAUSE = 102
        private const val REQUEST_CODE_NEXT = 103

        private const val DARK_TITLE_COLOR = 0xFFF5F3FF.toInt()
        private const val DARK_ARTIST_COLOR = 0xFFB8B5CC.toInt()
        private const val DARK_ICON_COLOR = 0xFFF5F3FF.toInt()

        private const val LIGHT_TITLE_COLOR = 0xFF1C1B22.toInt()
        private const val LIGHT_ARTIST_COLOR = 0xFF5D5A6E.toInt()
        private const val LIGHT_ICON_COLOR = 0xFF2B2838.toInt()

        /**
         * 配置済みのすべての StepTune ウィジェットを最新状態で再描画する。
         *
         * @param context アプリケーションコンテキスト
         */
        fun updateAllWidgets(context: Context) {
            val appContext = context.applicationContext
            val manager = AppWidgetManager.getInstance(appContext) ?: return
            val componentName = ComponentName(appContext, StepTuneWidgetProvider::class.java)
            val widgetIds = manager.getAppWidgetIds(componentName)
            if (widgetIds.isEmpty()) {
                return
            }
            val views = buildRemoteViews(appContext)
            manager.updateAppWidget(widgetIds, views)
        }

        /**
         * 保存状態とプロセス生存判定をもとにウィジェット用 [RemoteViews] を構築する。
         *
         * @param context アプリケーションまたはウィジェットのコンテキスト
         * @return 構築済みの [RemoteViews]
         */
        private fun buildRemoteViews(context: Context): RemoteViews {
            val state = WidgetStateStore.load(context)
            val effectivePlaying = WidgetStateStore.resolveEffectiveIsPlaying(context)
            val views = RemoteViews(context.packageName, R.layout.step_tune_widget)

            applyThemeAndTexts(context, views, state, effectivePlaying)
            applyCharacterFrames(context, views, state, effectivePlaying)
            applyClickIntents(context, views)

            return views
        }

        /**
         * ダーク／ライト配色、楽曲情報、操作ボタンアイコンを [RemoteViews] へ反映する。
         *
         * @param context コンテキスト
         * @param views 更新対象の RemoteViews
         * @param state 永続化済みウィジェット状態
         * @param effectivePlaying 実効上の再生状態
         */
        private fun applyThemeAndTexts(
            context: Context,
            views: RemoteViews,
            state: WidgetState,
            effectivePlaying: Boolean
        ) {
            val bgRes = if (state.isDarkMode) {
                R.drawable.widget_background_dark
            } else {
                R.drawable.widget_background_light
            }
            val titleColor = if (state.isDarkMode) DARK_TITLE_COLOR else LIGHT_TITLE_COLOR
            val artistColor = if (state.isDarkMode) DARK_ARTIST_COLOR else LIGHT_ARTIST_COLOR
            val iconColor = if (state.isDarkMode) DARK_ICON_COLOR else LIGHT_ICON_COLOR

            views.setInt(R.id.widget_root, "setBackgroundResource", bgRes)

            val displayTitle = if (state.hasTrack && state.title.isNotBlank()) {
                state.title
            } else {
                context.getString(R.string.widget_default_title)
            }
            val displayArtist = when {
                state.hasTrack && state.artist.isNotBlank() -> state.artist
                state.hasTrack && state.characterName.isNotBlank() -> state.characterName
                else -> context.getString(R.string.widget_default_artist)
            }

            views.setTextViewText(R.id.widget_track_title, displayTitle)
            views.setTextViewText(R.id.widget_track_artist, displayArtist)
            views.setTextColor(R.id.widget_track_title, titleColor)
            views.setTextColor(R.id.widget_track_artist, artistColor)

            val playPauseIcon = if (effectivePlaying) {
                R.drawable.ic_widget_pause
            } else {
                R.drawable.ic_widget_play
            }
            views.setImageViewResource(R.id.widget_btn_play_pause, playPauseIcon)
            views.setInt(R.id.widget_btn_prev, "setColorFilter", iconColor)
            views.setInt(R.id.widget_btn_play_pause, "setColorFilter", iconColor)
            views.setInt(R.id.widget_btn_next, "setColorFilter", iconColor)
        }

        /**
         * 再生状態に応じたキャラクターフレームを読み込み、`ViewFlipper` または静止画へ設定する。
         *
         * @param context コンテキスト
         * @param views 更新対象の RemoteViews
         * @param state 永続化済みウィジェット状態
         * @param effectivePlaying 実効上の再生状態
         */
        private fun applyCharacterFrames(
            context: Context,
            views: RemoteViews,
            state: WidgetState,
            effectivePlaying: Boolean
        ) {
            val framePaths = if (effectivePlaying) state.playingFrames else state.idleFrames
            val targetFps = if (effectivePlaying) state.playingFps else state.idleFps

            val bitmaps = framePaths
                .take(MAX_FRAME_COUNT)
                .mapNotNull { decodeScaledBitmap(it, MAX_FRAME_PIXEL_SIZE) }

            if (state.animationEnabled && bitmaps.size >= 2) {
                views.setViewVisibility(R.id.widget_character_static, View.GONE)
                views.setViewVisibility(R.id.widget_character_flipper, View.VISIBLE)
                views.removeAllViews(R.id.widget_character_flipper)

                for (bitmap in bitmaps) {
                    val frameView = RemoteViews(context.packageName, R.layout.widget_character_frame)
                    frameView.setImageViewBitmap(R.id.widget_character_frame_image, bitmap)
                    views.addView(R.id.widget_character_flipper, frameView)
                }

                val safeFps = targetFps.coerceAtLeast(1)
                val intervalMs = (1000 / safeFps).coerceIn(MIN_FLIP_INTERVAL_MS, MAX_FLIP_INTERVAL_MS)
                // ViewFlipper.setAutoStart(boolean) は @RemotableViewMethod 非対応でランチャー側 RemoteViews 展開時に
                // ActionException を起こすため、XML の android:autoStart="true" と対応済みの setFlipInterval のみを使用する
                views.setInt(R.id.widget_character_flipper, "setFlipInterval", intervalMs)
            } else {
                views.setViewVisibility(R.id.widget_character_flipper, View.GONE)
                views.removeAllViews(R.id.widget_character_flipper)
                views.setViewVisibility(R.id.widget_character_static, View.VISIBLE)

                val staticBitmap = bitmaps.firstOrNull()
                if (staticBitmap != null) {
                    views.setImageViewBitmap(R.id.widget_character_static, staticBitmap)
                } else {
                    views.setImageViewResource(R.id.widget_character_static, R.mipmap.ic_launcher)
                }
            }
        }

        /**
         * 領域タップ時のアプリ起動および3ボタンのバックグラウンド操作用 `PendingIntent` を設定する。
         *
         * @param context コンテキスト
         * @param views 更新対象の RemoteViews
         */
        private fun applyClickIntents(context: Context, views: RemoteViews) {
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openAppPendingIntent = PendingIntent.getActivity(
                context,
                REQUEST_CODE_OPEN_APP,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            views.setOnClickPendingIntent(R.id.widget_character_container, openAppPendingIntent)
            views.setOnClickPendingIntent(R.id.widget_track_info_container, openAppPendingIntent)

            views.setOnClickPendingIntent(
                R.id.widget_btn_prev,
                createActionPendingIntent(context, ACTION_PREVIOUS, REQUEST_CODE_PREVIOUS)
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_play_pause,
                createActionPendingIntent(context, ACTION_PLAY_PAUSE, REQUEST_CODE_PLAY_PAUSE)
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_next,
                createActionPendingIntent(context, ACTION_NEXT, REQUEST_CODE_NEXT)
            )
        }

        /**
         * Android 8+ の暗黙的ブロードキャスト制限を回避するため、明示的コンポーネント指定で
         * 操作ボタン用 `PendingIntent` を生成する。
         *
         * @param context コンテキスト
         * @param action ブロードキャストアクション名
         * @param requestCode 衝突防止用リクエストコード
         * @return 生成された [PendingIntent]
         */
        private fun createActionPendingIntent(
            context: Context,
            action: String,
            requestCode: Int
        ): PendingIntent {
            val intent = Intent(context, StepTuneWidgetProvider::class.java).apply {
                this.action = action
            }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /**
         * 指定された PNG ファイルパスを最大 [maxSizePx] 四方以下に縮小デコードする。
         *
         * 高解像度スプライトをそのまま RemoteViews へ渡すと Binder 転送上限に達して
         * ウィジェット更新が失敗するため、サンプリングと比例縮小の2段階で安全にサイズを抑える。
         *
         * @param filePath PNG ファイルの絶対パス
         * @param maxSizePx 長辺の最大ピクセル数
         * @return 縮小済みの [Bitmap]、または読み込み不可時は `null`
         */
        private fun decodeScaledBitmap(filePath: String, maxSizePx: Int): Bitmap? {
            val file = File(filePath)
            if (!file.exists() || !file.isFile) {
                return null
            }

            return try {
                val boundsOptions = BitmapFactory.Options().apply {
                    inJustDecodeBounds = true
                }
                BitmapFactory.decodeFile(filePath, boundsOptions)
                val srcWidth = boundsOptions.outWidth
                val srcHeight = boundsOptions.outHeight
                if (srcWidth <= 0 || srcHeight <= 0) {
                    return null
                }

                var sampleSize = 1
                while ((srcWidth / (sampleSize * 2)) >= maxSizePx &&
                    (srcHeight / (sampleSize * 2)) >= maxSizePx
                ) {
                    sampleSize *= 2
                }

                val decodeOptions = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                val decoded = BitmapFactory.decodeFile(filePath, decodeOptions) ?: return null

                val maxDim = max(decoded.width, decoded.height)
                if (maxDim <= maxSizePx) {
                    return decoded
                }

                val scale = maxSizePx.toFloat() / maxDim.toFloat()
                val targetWidth = (decoded.width * scale).roundToInt().coerceAtLeast(1)
                val targetHeight = (decoded.height * scale).roundToInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(decoded, targetWidth, targetHeight, true)
                if (scaled !== decoded) {
                    decoded.recycle()
                }
                scaled
            } catch (_: OutOfMemoryError) {
                null
            } catch (_: Exception) {
                null
            }
        }
    }
}
