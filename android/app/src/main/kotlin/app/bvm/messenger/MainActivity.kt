package app.bvm.messenger

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Blocks screenshots, screen recording and casting of the app window,
        // and keeps the app-switcher (recents) thumbnail blank. Debuggable
        // builds (`flutter run`, never distributed) skip it so store
        // screenshots can be taken; release APKs and AABs always set it.
        val debuggable = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (!debuggable) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE,
            )
        }
        super.onCreate(savedInstanceState)
        if (!debuggable && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // Android 13+: never take a recents screenshot at all.
            setRecentsScreenshotEnabled(false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Monotonic time for the password lockout: unaffected by changes of
        // the date or time, and the boot count tells a reboot apart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bvm/uptime").setMethodCallHandler { call, result ->
            if (call.method == "now") {
                val boot = Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, -1)
                result.success(mapOf("elapsed" to SystemClock.elapsedRealtime(), "boot" to boot))
            } else {
                result.notImplemented()
            }
        }
        // "Open" for a received file: a decrypted copy in cache/open/<random>/
        // handed to the chosen app through OpenFileProvider (read-only grant).
        // Copies are deleted with "clear" when BVM starts and when it locks.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bvm/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime") ?: "application/octet-stream"
                    if (bytes == null || name == null) {
                        result.error("args", "bytes and name are required", null)
                        return@setMethodCallHandler
                    }
                    var dir: File? = null
                    try {
                        dir = File(File(cacheDir, OPEN_DIR), UUID.randomUUID().toString()).apply { mkdirs() }
                        val safeName = name.replace('/', '_').replace('\\', '_').trim('.', ' ').ifEmpty { "file" }
                        val file = File(dir, safeName)
                        file.writeBytes(bytes)
                        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, mime)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: ActivityNotFoundException) {
                        dir?.deleteRecursively()
                        result.success(false)
                    } catch (e: Exception) {
                        dir?.deleteRecursively()
                        result.error("open", e.javaClass.simpleName, null)
                    }
                }
                "clear" -> {
                    File(cacheDir, OPEN_DIR).deleteRecursively()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private companion object {
        const val OPEN_DIR = "open"
    }
}
