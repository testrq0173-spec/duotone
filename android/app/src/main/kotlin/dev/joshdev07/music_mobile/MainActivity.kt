package dev.joshdev07.music_mobile

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.media.AudioManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : AudioServiceActivity() {
    private val locks = mutableMapOf<String, WifiManager.MulticastLock>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MusicWidget.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "duotone/update").setMethodCallHandler { call, result ->
            if (call.method == "install") install(call.arguments as String, result) else result.notImplemented()
        }
        // Lets answers from Chromecast speakers in while they're looked for.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "duotone/wifi").setMethodCallHandler { call, result ->
            val audio = applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val most = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            when (call.method) {
                "search" -> { hold("cast", call.arguments == true); result.success(null) }
                // Other devices with Duotone say they're here by broadcast.
                "find" -> { hold("find", call.arguments == true); result.success(null) }
                "name" -> result.success(
                    Settings.Global.getString(contentResolver, "device_name") ?: "${Build.MANUFACTURER} ${Build.MODEL}"
                )
                "volume" -> result.success(audio.getStreamVolume(AudioManager.STREAM_MUSIC).toDouble() / most)
                "setVolume" -> {
                    audio.setStreamVolume(AudioManager.STREAM_MUSIC, Math.round((call.arguments as Double) * most).toInt(), 0)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Hands a downloaded new version to Android, which asks the listener if it must. */
    private fun install(path: String, result: MethodChannel.Result) {
        val app = applicationContext
        thread {
            val said = runCatching {
                val installer = app.packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setAppPackageName(app.packageName)
                if (Build.VERSION.SDK_INT >= 31) {
                    params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                }
                val id = installer.createSession(params)
                installer.openSession(id).use { session ->
                    val file = File(path)
                    session.openWrite("duotone", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out) }
                        session.fsync(out)
                    }
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val back = PendingIntent.getBroadcast(app, id, Intent(INSTALLED).setPackage(app.packageName), flags)
                    session.commit(back.intentSender)
                }
            }
            runOnUiThread { said.fold({ result.success(null) }, { result.error("install", it.message, null) }) }
        }
    }

    private val installed = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, 0) != PackageInstaller.STATUS_PENDING_USER_ACTION) return
            @Suppress("DEPRECATION")
            val ask = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
            startActivity(ask)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val which = IntentFilter(INSTALLED)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(installed, which, RECEIVER_NOT_EXPORTED)
        else @Suppress("UnspecifiedRegisterReceiverFlag") registerReceiver(installed, which)
    }

    override fun onDestroy() {
        unregisterReceiver(installed)
        super.onDestroy()
    }

    private companion object {
        const val INSTALLED = "dev.joshdev07.music_mobile.INSTALLED"
    }

    private fun hold(name: String, on: Boolean) {
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val lock = locks.getOrPut(name) { wifi.createMulticastLock("duotone $name").apply { setReferenceCounted(false) } }
        if (on) lock.acquire() else if (lock.isHeld) lock.release()
    }
}
