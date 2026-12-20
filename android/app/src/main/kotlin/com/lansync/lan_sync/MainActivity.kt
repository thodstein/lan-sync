package com.lansync.lan_sync

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * MainActivity LAN Sync.
 *
 * Наследуется от FlutterFragmentActivity, чтобы local_auth (BiometricPrompt)
 * корректно работал на Android. Через MethodChannel "lan_sync/native"
 * предоставляет:
 *  - acquireMulticastLock / releaseMulticastLock / isMulticastLockHeld;
 *  - setSecureFlag (FLAG_SECURE: запрет скриншотов и скрытие в недавних задачах);
 *  - getFreeSpace (StatFs: свободное место на диске в байтах).
 */
class MainActivity : FlutterFragmentActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireMulticastLock" -> acquireMulticastLock(result)
                "releaseMulticastLock" -> releaseMulticastLock(result)
                "isMulticastLockHeld" -> result.success(isMulticastLockHeld())
                "setSecureFlag" -> setSecureFlag(call, result)
                "isSecureFlagEnabled" -> result.success(isSecureFlagEnabled())
                "getFreeSpace" -> getFreeSpace(call, result)
                else -> result.notImplemented()
            }
        }
    }

    // ---------------------------------------------------------------------
    // MulticastLock для mDNS (bonsoir) в Wi-Fi сетях
    // ---------------------------------------------------------------------

    private fun acquireMulticastLock(result: MethodChannel.Result) {
        try {
            val lock = multicastLock ?: run {
                val wifiManager = applicationContext.getSystemService(
                    Context.WIFI_SERVICE
                ) as WifiManager
                wifiManager.createMulticastLock(MULTICAST_LOCK_TAG).apply {
                    setReferenceCounted(false)
                }.also { multicastLock = it }
            }
            if (!lock.isHeld) {
                lock.acquire()
            }
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "MULTICAST_LOCK_ERROR",
                "Не удалось захватить MulticastLock: ${error.message}",
                null
            )
        }
    }

    private fun releaseMulticastLock(result: MethodChannel.Result) {
        try {
            val lock = multicastLock
            if (lock != null && lock.isHeld) {
                lock.release()
            }
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "MULTICAST_LOCK_ERROR",
                "Не удалось освободить MulticastLock: ${error.message}",
                null
            )
        }
    }

    private fun isMulticastLockHeld(): Boolean {
        val lock = multicastLock ?: return false
        return try {
            lock.isHeld
        } catch (_: Exception) {
            false
        }
    }

    // ---------------------------------------------------------------------
    // FLAG_SECURE: защита от скриншотов и скрытие содержимого в недавних задачах
    // ---------------------------------------------------------------------

    private fun setSecureFlag(call: MethodCall, result: MethodChannel.Result) {
        val enabled = call.argument<Boolean>("enabled")
        if (enabled == null) {
            result.error("INVALID_ARGUMENT", "Не передан параметр enabled", null)
            return
        }
        try {
            runOnUiThread {
                try {
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        // Android 13+: дополнительно запрещаем превью в списке недавних задач,
                        // когда включена защита (экран блокировки / раздел «Пароли»).
                        setRecentsScreenshotEnabled(!enabled)
                    }
                    result.success(true)
                } catch (error: Exception) {
                    result.error(
                        "SECURE_FLAG_ERROR",
                        "Не удалось изменить FLAG_SECURE: ${error.message}",
                        null
                    )
                }
            }
        } catch (error: Exception) {
            result.error(
                "SECURE_FLAG_ERROR",
                "Не удалось применить FLAG_SECURE: ${error.message}",
                null
            )
        }
    }

    private fun isSecureFlagEnabled(): Boolean {
        return (window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
    }

    // ---------------------------------------------------------------------
    // Свободное место на диске через StatFs
    // ---------------------------------------------------------------------

    private fun getFreeSpace(call: MethodCall, result: MethodChannel.Result) {
        try {
            val requestedPath = call.argument<String>("path")
            val target = resolveStatPath(requestedPath)
            val stat = StatFs(target.path)
            val availableBytes = stat.availableBytes
            val totalBytes = stat.totalBytes
            val response = mapOf(
                "freeBytes" to availableBytes,
                "totalBytes" to totalBytes,
                "path" to target.path
            )
            result.success(response)
        } catch (error: Exception) {
            result.error(
                "FREE_SPACE_ERROR",
                "Не удалось получить свободное место: ${error.message}",
                null
            )
        }
    }

    private fun resolveStatPath(requestedPath: String?): File {
        if (!requestedPath.isNullOrBlank()) {
            var file = File(requestedPath)
            // Для несуществующего пути поднимаемся к ближайшему существующему родителю.
            while (!file.exists() && file.parentFile != null) {
                val parent = file.parentFile
                if (parent == null) break
                file = parent
            }
            if (file.exists()) {
                return file
            }
        }
        val external = Environment.getExternalStorageDirectory()
        return if (external != null && external.exists()) external else filesDir
    }

    companion object {
        private const val CHANNEL_NAME = "lan_sync/native"
        private const val MULTICAST_LOCK_TAG = "lan_sync_multicast_lock"
    }
}
