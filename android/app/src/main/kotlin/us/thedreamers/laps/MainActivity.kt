package us.thedreamers.laps

import android.Manifest.permission.WRITE_SECURE_SETTINGS
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var bell: AudioTrack? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val power = getSystemService(PowerManager::class.java)
        MethodChannel(engine.dartExecutor.binaryMessenger, "laps").setMethodCallHandler { call, result ->
            when (call.method) {
                "bell" -> result.success(ring(call.arguments as ByteArray))
                "canSave" -> result.success(canSave())
                "saver" -> result.success(saver(power, call.arguments as Boolean))
                "unrestrict" -> {
                    if (!power.isIgnoringBatteryOptimizations(packageName)) {
                        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
                    }
                    result.success(null)
                }
                "appVersion" -> result.success(appVersion())
                "shareRunJson" -> {
                    try {
                        val name = call.argument<String>("name") ?: error("Missing export name")
                        val json = call.argument<String>("json") ?: error("Missing export content")
                        result.success(shareRunJson(name, json))
                    } catch (e: Exception) {
                        result.error("share_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun appVersion(): String {
        val info = packageManager.getPackageInfo(packageName, 0)
        val build = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        return "${info.versionName} ($build)"
    }

    private fun shareRunJson(name: String, json: String): Boolean {
        require(Regex("run-laps-[0-9T-]+\\.json").matches(name))
        val directory = File(cacheDir, "run_exports").apply { mkdirs() }
        val keepSince = System.currentTimeMillis() - 86_400_000L
        directory.listFiles()?.forEach { if (it.lastModified() < keepSince) it.deleteRecursively() }
        val shareDir = File(directory, UUID.randomUUID().toString()).apply { mkdir() }
        val file = File(shareDir, name).apply { writeText(json, Charsets.UTF_8) }
        val uri = FileProvider.getUriForFile(this, "$packageName.run-exports", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            // Matches document share targets, including those that do not declare application/json.
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(send, null))
        return true
    }

    // 16-bit mono PCM at 44.1 kHz, mixed over any music (no audio focus taken)
    private fun ring(pcm: ByteArray): Boolean {
        bell?.release()
        bell = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(44100)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(pcm.size)
            .build()
            .apply { write(pcm, 0, pcm.size); play() }
        return true
    }

    // Battery saver needs WRITE_SECURE_SETTINGS: adb shell pm grant us.thedreamers.laps android.permission.WRITE_SECURE_SETTINGS
    private fun canSave() = checkSelfPermission(WRITE_SECURE_SETTINGS) == PERMISSION_GRANTED

    private fun saver(power: PowerManager, on: Boolean): Boolean {
        if (!canSave() || power.isPowerSaveMode == on) return false
        Settings.Global.putInt(contentResolver, "low_power", if (on) 1 else 0)
        // where battery saver turns GPS off with the screen off, laps would stop counting: undo it
        if (on && Build.VERSION.SDK_INT >= 28) Handler(mainLooper).postDelayed({
            val mode = power.locationPowerSaveMode
            if (mode == PowerManager.LOCATION_MODE_GPS_DISABLED_WHEN_SCREEN_OFF ||
                mode == PowerManager.LOCATION_MODE_ALL_DISABLED_WHEN_SCREEN_OFF) {
                Settings.Global.putInt(contentResolver, "low_power", 0)
            }
        }, 1000)
        return true
    }

    override fun onDestroy() {
        bell?.release()
        super.onDestroy()
    }
}
