package dev.joshdev07.music_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Shader
import android.view.View
import android.widget.RemoteViews
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URL
import kotlin.concurrent.thread

/**
 * The song that plays, with its buttons, on the home screen. `lib/player/home_widget.dart`
 * says what to show and does what's pressed; with the app not running, a press opens it.
 */
class MusicWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = draw(context)

    override fun onReceive(context: Context, intent: Intent) {
        val act = intent.action?.takeIf { it.startsWith(PRESSED) }?.removePrefix(PRESSED)
            ?: return super.onReceive(context, intent)
        channel?.let { return it.invokeMethod("pressed", act) }
        pending = act
        context.startActivity(open(context))
    }

    companion object {
        private const val PRESSED = "dev.joshdev07.music_mobile.widget."
        private var channel: MethodChannel? = null
        /** Pressed before the app was there to do it. */
        private var pending: String? = null

        fun attach(context: Context, messenger: BinaryMessenger) {
            val app = context.applicationContext
            channel = MethodChannel(messenger, "duotone/widget").apply {
                setMethodCallHandler { call, result ->
                    when (call.method) {
                        "pending" -> { result.success(pending); pending = null }
                        "show" -> { show(app, call.arguments as Map<*, *>); result.success(null) }
                        else -> result.notImplemented()
                    }
                }
            }
        }

        private fun kept(context: Context) = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
        private fun cover(context: Context) = File(context.filesDir, "widget_cover.png")

        private fun open(context: Context) = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        private fun show(context: Context, said: Map<*, *>) {
            val art = said["art"] as String?
            val same = art == kept(context).getString("art", null)
            kept(context).edit()
                .putString("title", said["title"] as String?)
                .putString("artist", said["artist"] as String?)
                .putBoolean("playing", said["playing"] == true)
                .putString("art", art)
                .apply()
            if (!same) cover(context).delete()
            draw(context)
            if (same || art == null) return
            thread {
                val got = runCatching {
                    val from = URL(art).openConnection().apply { connectTimeout = 8000; readTimeout = 8000 }
                    from.getInputStream().use { BitmapFactory.decodeStream(it) }?.let(::rounded)
                }.getOrNull() ?: return@thread
                // Another song by now.
                synchronized(this) {
                    if (kept(context).getString("art", null) != art) return@thread
                    cover(context).outputStream().use { got.compress(Bitmap.CompressFormat.PNG, 100, it) }
                }
                draw(context)
            }
        }

        /** Square, 240 px, with round corners: a widget can't clip a picture itself before Android 12. */
        private fun rounded(from: Bitmap): Bitmap {
            val side = minOf(from.width, from.height)
            val square = Bitmap.createBitmap(from, (from.width - side) / 2, (from.height - side) / 2, side, side)
            val small = Bitmap.createScaledBitmap(square, 240, 240, true)
            val out = Bitmap.createBitmap(240, 240, Bitmap.Config.ARGB_8888)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = BitmapShader(small, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            }
            Canvas(out).drawRoundRect(0f, 0f, 240f, 240f, 36f, 36f, paint)
            return out
        }

        private fun draw(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val me = ComponentName(context, MusicWidget::class.java)
            if (manager.getAppWidgetIds(me).isEmpty()) return
            val now = kept(context)
            val title = now.getString("title", null)
            val playing = now.getBoolean("playing", false)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            fun press(what: String) = PendingIntent.getBroadcast(
                context, 0, Intent(context, MusicWidget::class.java).setAction(PRESSED + what), flags
            )
            val views = RemoteViews(context.packageName, R.layout.music_widget).apply {
                setTextViewText(R.id.widget_title, title ?: "Duotone")
                setTextViewText(R.id.widget_artist, now.getString("artist", null).orEmpty())
                setViewVisibility(R.id.widget_artist, if (now.getString("artist", null).isNullOrEmpty()) View.GONE else View.VISIBLE)
                val art = cover(context).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path) }
                if (art != null) setImageViewBitmap(R.id.widget_cover, art)
                else setImageViewResource(R.id.widget_cover, R.drawable.widget_cover)
                setImageViewResource(R.id.widget_play, if (playing) R.drawable.widget_pause else R.drawable.widget_play)
                setOnClickPendingIntent(R.id.widget_play, press("play"))
                setOnClickPendingIntent(R.id.widget_next, press("next"))
                setOnClickPendingIntent(R.id.widget_prev, press("prev"))
                setOnClickPendingIntent(R.id.widget, PendingIntent.getActivity(context, 0, open(context), flags))
            }
            manager.updateAppWidget(me, views)
        }
    }
}
