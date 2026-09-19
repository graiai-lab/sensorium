package ai.graiai.sensorium

import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEBUG_EXPORT_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "exportToDownloads" -> handleExport(call, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, GENERATION_SERVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                val intent = Intent(this, GenerationService::class.java)
                when (call.method) {
                    "start" -> try {
                        startForegroundService(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("START_FAILED", e.toString(), null)
                    }
                    "stop" -> result.success(stopService(intent))
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RECORDING_SERVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                val intent = Intent(this, RecordingService::class.java)
                when (call.method) {
                    "start" -> try {
                        startForegroundService(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("START_FAILED", e.toString(), null)
                    }
                    "stop" -> result.success(stopService(intent))
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleExport(call: MethodCall, result: MethodChannel.Result) {
        try {
            val subdir = call.argument<String>("subdir") ?: "sensorium_debug"
            val rootFiles = call.argument<List<String>>("rootFiles") ?: emptyList()
            val encounterFiles = call.argument<List<String>>("encounterFiles") ?: emptyList()

            val root = "$DOWNLOADS/$subdir"
            val captureCount = copyAll(rootFiles, root)
            val encounterCount = copyAll(encounterFiles, "$root/encounters")

            val destDir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                subdir,
            ).absolutePath
            result.success(
                mapOf(
                    "destDir" to destDir,
                    "captureCount" to captureCount,
                    "encounterCount" to encounterCount,
                ),
            )
        } catch (e: Exception) {
            result.error("EXPORT_FAILED", e.message, null)
        }
    }

    /** Copy every existing source path into [relativePath] under shared storage. */
    private fun copyAll(paths: List<String>, relativePath: String): Int {
        var count = 0
        for (path in paths) {
            val src = File(path)
            if (!src.exists()) continue
            writeToSharedDownloads(src, relativePath)
            count++
        }
        return count
    }

    /**
     * Write [src] into the public Downloads tree at [relativePath] (e.g.
     * `Download/sensorium_debug`). On API 29+ this goes through MediaStore, which
     * needs no storage permission and lands where `adb pull` can read it — unlike
     * the app's own `Android/data/` dir, which OxygenOS walls off from adb. On API
     * 28 it falls back to a direct legacy write (WRITE_EXTERNAL_STORAGE, capped at
     * SDK 28 in the manifest).
     */
    private fun writeToSharedDownloads(src: File, relativePath: String) {
        val name = src.name
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val collection =
                MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            // Drop any prior copy so a re-export overwrites instead of making "name (1)".
            resolver.delete(
                collection,
                "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND " +
                    "${MediaStore.MediaColumns.DISPLAY_NAME}=?",
                arrayOf("$relativePath/", name),
            )
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
                put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(collection, values)
                ?: throw IllegalStateException("MediaStore insert failed for $name")
            resolver.openOutputStream(uri)?.use { out ->
                src.inputStream().use { it.copyTo(out) }
            } ?: throw IllegalStateException("openOutputStream failed for $name")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } else {
            val dir = File(Environment.getExternalStorageDirectory(), relativePath)
            dir.mkdirs()
            src.copyTo(File(dir, name), overwrite = true)
        }
    }

    companion object {
        private const val DEBUG_EXPORT_CHANNEL = "ai.graiai.sensorium/debug_export"
        private const val GENERATION_SERVICE_CHANNEL = "ai.graiai.sensorium/generation_service"
        private const val RECORDING_SERVICE_CHANNEL = "ai.graiai.sensorium/recording_service"
        private const val DOWNLOADS = "Download"
    }
}
