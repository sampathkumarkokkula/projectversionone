package app.bvm.messenger

import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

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
    }
}
