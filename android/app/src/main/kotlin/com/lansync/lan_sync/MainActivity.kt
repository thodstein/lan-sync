package com.lansync.lan_sync

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.StatFs
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.WindowManager
import android.webkit.MimeTypeMap
import android.widget.Toast
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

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
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var wifiDirectManager: WifiDirectManager? = null
    private var pendingLaunchAction: String? = null
    private var ringtone: Ringtone? = null
    private var ringHandler: Handler? = null
    private var ringRunnable: Runnable? = null
    private var ringVibrator: Vibrator? = null
    private var clipboardReadCacheKey: String? = null
    private var clipboardReadCachePayload: Map<String, Any?>? = null
    private var mediaV2Bridge: MediaV2Bridge? = null

    // PCM-плеер голосового звонка (AudioTrack в отдельном потоке).
    private val pcmLock = Any()
    private val pcmWriteLock = Any()
    private var pcmThread: HandlerThread? = null
    private var pcmHandler: Handler? = null
    private var pcmTrack: AudioTrack? = null
    private var pcmQueue: ArrayDeque<ByteArray>? = null
    private var pcmDrainScheduled: Boolean = false
    private var pcmGeneration: Int = 0
    private val pcmDrainRunnable = Runnable { drainPcmQueue() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    private fun handleLaunchIntent(intent: Intent?) {
        if (intent == null) {
            return
        }
        if (intent.getBooleanExtra(LanQuickTileService.EXTRA_OPEN_CLIPBOARD, false)) {
            pendingLaunchAction = "clipboard"
            intent.removeExtra(LanQuickTileService.EXTRA_OPEN_CLIPBOARD)
        }
        val action = intent.getStringExtra(EXTRA_OPEN_ACTION)
        if (!action.isNullOrBlank()) {
            pendingLaunchAction = action
            intent.removeExtra(EXTRA_OPEN_ACTION)
        }
        if (intent.action == Intent.ACTION_VIEW) {
            val data = intent.dataString
            if (!data.isNullOrBlank() && data.startsWith("lansync:", ignoreCase = true)) {
                pendingLaunchAction = data
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireMulticastLock" -> acquireMulticastLock(result)
                "releaseMulticastLock" -> releaseMulticastLock(result)
                "isMulticastLockHeld" -> result.success(isMulticastLockHeld())
                "setSecureFlag" -> setSecureFlag(call, result)
                "isSecureFlagEnabled" -> result.success(isSecureFlagEnabled())
                "getFreeSpace" -> getFreeSpace(call, result)
                "getBackgroundRestrictions" -> getBackgroundRestrictions(result)
                "getNetworkTransport" -> getNetworkTransport(result)
                "installApk" -> installApk(call, result)
                "verifyApkSignature" -> verifyApkSignature(call, result)
                "pickDirectory" -> pickDirectory(result)
                "ringDevice" -> ringDevice(call, result)
                "stopRing" -> stopRing(result)
                "pcmPlayStart" -> pcmPlayStart(call, result)
                "pcmPlayChunk" -> pcmPlayChunk(call, result)
                "pcmPlayStop" -> {
                    try {
                        pcmPlayStopInternal()
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "callSetSpeaker" -> callSetSpeaker(call, result)
                "showNotification" -> showNotification(call, result)
                "cancelNotification" -> {
                    try {
                        val id = call.argument<Int>("id") ?: NOTIFICATION_ID
                        val manager =
                            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        manager.cancel(id)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "isNotificationListenerEnabled" -> result.success(isNotificationListenerEnabled())
                "openNotificationListenerSettings" -> openNotificationListenerSettings(result)
                "setNotificationImportantOnly" -> {
                    LanNotificationBridge.importantOnly = call.argument<Boolean>("enabled") ?: false
                    result.success(true)
                }
                "isAutofillServiceEnabled" -> result.success(isAutofillServiceEnabled())
                "openAutofillSettings" -> openAutofillSettings(result)
                "setAutofillEntries" -> setAutofillEntries(call, result)
                "clearAutofillEntries" -> {
                    LanAutofillStore.clear()
                    result.success(true)
                }
                "consumeLaunchAction" -> {
                    val action = pendingLaunchAction
                    pendingLaunchAction = null
                    result.success(action)
                }
                "replyNotification" -> {
                    val replyKey = call.argument<String>("replyKey") ?: ""
                    val text = call.argument<String>("text") ?: ""
                    val ok =
                        if (replyKey.isEmpty() || text.isEmpty()) {
                            false
                        } else {
                            LanNotificationListenerService.sendReply(applicationContext, replyKey, text)
                        }
                    result.success(ok)
                }
                "startCallForegroundService" -> {
                    val title = call.argument<String>("title")
                    val body = call.argument<String>("body")
                    val camera = call.argument<Boolean>("camera") ?: true
                    val microphone = call.argument<Boolean>("microphone") ?: true
                    result.success(
                        CallForegroundService.start(
                            applicationContext,
                            title,
                            body,
                            camera,
                            microphone,
                        ),
                    )
                }
                "stopCallForegroundService" ->
                    result.success(CallForegroundService.stop(applicationContext))
                "isCallForegroundServiceRunning" ->
                    result.success(CallForegroundService.isRunning(applicationContext))
                "getLauncherIconStyle" -> {
                    val style = LauncherIconManager.getStyle(applicationContext)
                    if (style == null) {
                        result.error(
                            "UNSUPPORTED",
                            "Динамическая иконка запуска недоступна на этом устройстве",
                            null,
                        )
                    } else {
                        result.success(style)
                    }
                }
                "setLauncherIconStyle" -> {
                    val style = call.argument<String>("style")
                    if (!LauncherIconManager.isValidStyle(style)) {
                        result.error(
                            "INVALID_ARGUMENT",
                            "Неизвестный стиль иконки: $style",
                            null,
                        )
                    } else {
                        val actual = LauncherIconManager.setStyle(applicationContext, style)
                        if (actual == null) {
                            result.error(
                                "LAUNCHER_ICON_ERROR",
                                "Не удалось переключить иконку запуска",
                                null,
                            )
                        } else {
                            result.success(actual)
                        }
                    }
                }
                "scheduleOemBackground" -> {
                    val interval = call.argument<Int>("intervalMinutes") ?: 0
                    if (interval < OemBackgroundScheduler.MIN_INTERVAL_MINUTES ||
                        interval > OemBackgroundScheduler.MAX_INTERVAL_MINUTES
                    ) {
                        result.error(
                            "INVALID_ARGUMENT",
                            "Интервал должен быть от 15 до 1440 минут",
                            null,
                        )
                    } else {
                        val requireCharging = call.argument<Boolean>("requireCharging") ?: false
                        val requireUnmetered = call.argument<Boolean>("requireUnmetered") ?: false
                        val requireNetwork = call.argument<Boolean>("requireNetwork") ?: false
                        result.success(
                            OemBackgroundScheduler.schedule(
                                applicationContext,
                                interval,
                                requireCharging,
                                requireUnmetered,
                                requireNetwork,
                            ),
                        )
                    }
                }
                "cancelOemBackground" ->
                    result.success(OemBackgroundScheduler.cancel(applicationContext))
                "getOemBackgroundStatus" ->
                    result.success(OemBackgroundScheduler.getStatus(applicationContext))
                "getOemBackgroundHints" ->
                    result.success(OemBackgroundScheduler.getHints(applicationContext))
                "openOemAutostartSettings" ->
                    result.success(OemBackgroundScheduler.openAutostartSettings(applicationContext))
                "openBatteryOptimizationSettings" ->
                    result.success(
                        OemBackgroundScheduler.openBatteryOptimizationSettings(applicationContext),
                    )
                "requestIgnoreBatteryOptimization" ->
                    result.success(
                        OemBackgroundScheduler.requestIgnoreBatteryOptimization(applicationContext),
                    )
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CLIPBOARD_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "readClipboard" -> readClipboard(result)
                "writeClipboardText" -> writeClipboardText(call, result)
                "writeClipboardImage" -> writeClipboardImage(call, result)
                "writeClipboardFiles" -> writeClipboardFiles(call, result)
                "clearClipboard" -> clearClipboard(result)
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTIFICATIONS_CHANNEL,
        ).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: EventChannel.EventSink?,
                ) {
                    LanNotificationBridge.setSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    LanNotificationBridge.setSink(null)
                }
            },
        )
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            WIFI_DIRECT_CHANNEL,
        ).setMethodCallHandler { call, result ->
            val manager =
                wifiDirectManager ?: WifiDirectManager(this).also {
                    wifiDirectManager = it
                }
            when (call.method) {
                "requestPermissions" -> requestWifiDirectPermissions(result)
                "discover" -> manager.discover(result, call.argument<Int>("timeoutSeconds") ?: 8)
                "requestPeers" -> manager.requestPeers(result)
                "connect" -> manager.connect(call.argument<String>("address") ?: "", result)
                "disconnect" -> manager.disconnect(result)
                "connectionInfo" -> manager.connectionInfo(result)
                else -> result.notImplemented()
            }
        }
        val mediaBridge = MediaV2Bridge(this)
        mediaV2Bridge = mediaBridge
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MediaV2Bridge.METHOD_CHANNEL,
        ).setMethodCallHandler(mediaBridge)
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MediaV2Bridge.EVENT_CHANNEL,
        ).setStreamHandler(mediaBridge)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (mediaV2Bridge?.onRequestPermissionsResult(requestCode, grantResults) == true) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        stopRingInternal()
        try {
            pcmPlayStopInternal()
            releasePcmThread()
        } catch (_: Exception) {
            // Не роняем завершение Activity из-за аудио-ресурсов.
        }
        wifiDirectManager?.dispose()
        wifiDirectManager = null
        mediaV2Bridge?.dispose()
        mediaV2Bridge = null
        super.onDestroy()
    }

    // ---------------------------------------------------------------------
    // MulticastLock для mDNS (bonsoir) в Wi-Fi сетях
    // ---------------------------------------------------------------------

    private fun acquireMulticastLock(result: MethodChannel.Result) {
        try {
            val lock =
                multicastLock ?: run {
                    val wifiManager =
                        applicationContext.getSystemService(
                            Context.WIFI_SERVICE,
                        ) as WifiManager
                    wifiManager
                        .createMulticastLock(MULTICAST_LOCK_TAG)
                        .apply {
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
                null,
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
                null,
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

    private fun setSecureFlag(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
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
                        null,
                    )
                }
            }
        } catch (error: Exception) {
            result.error(
                "SECURE_FLAG_ERROR",
                "Не удалось применить FLAG_SECURE: ${error.message}",
                null,
            )
        }
    }

    private fun isSecureFlagEnabled(): Boolean = (window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0

    // ---------------------------------------------------------------------
    // Свободное место на диске через StatFs
    // ---------------------------------------------------------------------

    private fun getFreeSpace(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val requestedPath = call.argument<String>("path")
            val target = resolveStatPath(requestedPath)
            val stat = StatFs(target.path)
            val availableBytes = stat.availableBytes
            val totalBytes = stat.totalBytes
            val response =
                mapOf(
                    "freeBytes" to availableBytes,
                    "totalBytes" to totalBytes,
                    "path" to target.path,
                )
            result.success(response)
        } catch (error: Exception) {
            result.error(
                "FREE_SPACE_ERROR",
                "Не удалось получить свободное место: ${error.message}",
                null,
            )
        }
    }

    // ---------------------------------------------------------------------
    // Диагностика ограничений фоновой работы (OEM-прошивки, экономия заряда)
    // ---------------------------------------------------------------------

    private fun getBackgroundRestrictions(result: MethodChannel.Result) {
        try {
            val power = getSystemService(POWER_SERVICE) as? android.os.PowerManager
            val activity = getSystemService(ACTIVITY_SERVICE) as? android.app.ActivityManager
            val ignoringBattery =
                try {
                    power?.isIgnoringBatteryOptimizations(packageName) == true
                } catch (_: Exception) {
                    false
                }
            val powerSave =
                try {
                    power?.isPowerSaveMode == true
                } catch (_: Exception) {
                    false
                }
            val backgroundRestricted =
                try {
                    activity?.isBackgroundRestricted == true
                } catch (_: Exception) {
                    false
                }
            val manufacturer = (android.os.Build.MANUFACTURER ?: "").trim()
            val brand = (android.os.Build.BRAND ?: "").trim()
            val model = (android.os.Build.MODEL ?: "").trim()
            result.success(
                mapOf(
                    "manufacturer" to manufacturer,
                    "brand" to brand,
                    "model" to model,
                    "sdkInt" to android.os.Build.VERSION.SDK_INT,
                    "ignoringBatteryOptimizations" to ignoringBattery,
                    "powerSaveMode" to powerSave,
                    "backgroundRestricted" to backgroundRestricted,
                ),
            )
        } catch (error: Exception) {
            result.error(
                "BACKGROUND_DIAGNOSTICS_ERROR",
                "Не удалось получить ограничения фона: ${error.message}",
                null,
            )
        }
    }

    // ---------------------------------------------------------------------
    // Тип активной сети для политик облачного режима и правил (без координат)
    // ---------------------------------------------------------------------

    private fun getNetworkTransport(result: MethodChannel.Result) {
        try {
            val cm =
                getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
            val network = cm.activeNetwork
            val caps =
                if (network != null) {
                    cm.getNetworkCapabilities(network)
                } else {
                    null
                }
            val wifi =
                caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true ||
                    caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) == true
            val cellular =
                caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) == true
            val vpn = caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true
            val online =
                caps?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
            val metered =
                caps != null &&
                    !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            result.success(
                mapOf(
                    "online" to online,
                    "wifi" to wifi,
                    "cellular" to cellular,
                    "vpn" to vpn,
                    "metered" to metered,
                ),
            )
        } catch (error: Exception) {
            result.error(
                "NETWORK_TRANSPORT_ERROR",
                "Не удалось определить тип сети: ${error.message}",
                null,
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

    // ---------------------------------------------------------------------
    // Встроенное обновление: установка скачанного APK поверх текущей версии
    // (данные и настройки приложения сохраняются)
    // ---------------------------------------------------------------------

    private fun installApk(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("INVALID_ARGUMENT", "Не передан путь к APK", null)
            return
        }
        try {
            val file = File(path)
            if (!file.exists()) {
                result.error("FILE_NOT_FOUND", "APK-файл не найден: $path", null)
                return
            }
            // Android 8+: установка неизвестных приложений разрешается пользователем один раз.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                val settingsIntent =
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName"),
                    ).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                startActivity(settingsIntent)
                result.success(mapOf("status" to "permission_required"))
                return
            }
            val uri =
                FileProvider.getUriForFile(
                    this,
                    "$packageName.fileprovider",
                    file,
                )
            val intent =
                Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            startActivity(intent)
            result.success(mapOf("status" to "started"))
        } catch (error: Exception) {
            result.error(
                "INSTALL_ERROR",
                "Не удалось запустить установку обновления: ${error.message}",
                null,
            )
        }
    }

    // ---------------------------------------------------------------------
    // Проверка подписи скачанного APK: обновление принимается только если
    // сертификат подписи архива совпадает с сертификатом текущего приложения
    // ---------------------------------------------------------------------

    private fun certificateDigests(info: PackageInfo): Set<String> {
        val digests = mutableSetOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = info.signingInfo
            if (signingInfo != null) {
                val signatures =
                    if (signingInfo.hasMultipleSigners()) {
                        signingInfo.apkContentsSigners
                    } else {
                        signingInfo.signingCertificateHistory
                    }
                signatures?.forEach { signature ->
                    digests.add(sha256Hex(signature.toByteArray()))
                }
            }
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.forEach { signature ->
                digests.add(sha256Hex(signature.toByteArray()))
            }
        }
        return digests
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest =
            java.security.MessageDigest
                .getInstance("SHA-256")
                .digest(bytes)
        return buildString(digest.size * 2) {
            for (byte in digest) {
                val value = byte.toInt() and 0xFF
                append("0123456789abcdef"[value ushr 4])
                append("0123456789abcdef"[value and 0x0F])
            }
        }
    }

    private fun verifyApkSignature(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.success(false)
            return
        }
        try {
            val pm = packageManager
            val flags =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    PackageManager.GET_SIGNING_CERTIFICATES
                } else {
                    @Suppress("DEPRECATION")
                    PackageManager.GET_SIGNATURES
                }
            val current =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(flags.toLong()))
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(packageName, flags)
                }
            val archive =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageArchiveInfo(path, PackageManager.PackageInfoFlags.of(flags.toLong()))
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageArchiveInfo(path, flags)
                }
            if (archive == null) {
                result.success(false)
                return
            }
            val currentDigests = certificateDigests(current)
            val archiveDigests = certificateDigests(archive)
            val matches =
                currentDigests.isNotEmpty() &&
                    currentDigests.any { archiveDigests.contains(it) }
            result.success(matches)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    // ---------------------------------------------------------------------
    // Выбор произвольной папки через SAF (ACTION_OPEN_DOCUMENT_TREE) с
    // преобразованием document tree в реальный путь файловой системы
    // ---------------------------------------------------------------------

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingDirectoryResult != null) {
            result.error("BUSY", "Диалог выбора папки уже открыт", null)
            return
        }
        pendingDirectoryResult = result
        try {
            val intent =
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                    )
                }
            startActivityForResult(intent, REQUEST_PICK_DIRECTORY)
        } catch (error: Exception) {
            pendingDirectoryResult = null
            result.error(
                "PICK_DIRECTORY_ERROR",
                "Не удалось открыть выбор папки: ${error.message}",
                null,
            )
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK_DIRECTORY) {
            return
        }
        val callback = pendingDirectoryResult ?: return
        pendingDirectoryResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return
        }
        try {
            val path = treeUriToFilesystemPath(uri)
            if (path == null) {
                callback.error(
                    "UNSUPPORTED_TREE",
                    "Не удалось определить путь выбранной папки. Выберите папку во внутренней памяти устройства (например, Documents, Download или DCIM).",
                    null,
                )
            } else {
                callback.success(path)
            }
        } catch (error: Exception) {
            callback.error(
                "PICK_DIRECTORY_ERROR",
                "Не удалось определить путь папки: ${error.message}",
                null,
            )
        }
    }

    private fun treeUriToFilesystemPath(uri: Uri): String? {
        val docId =
            try {
                DocumentsContract.getTreeDocumentId(uri)
            } catch (_: Exception) {
                null
            } ?: return null
        val parts = docId.split(":", limit = 2)
        val volume = parts[0]
        val relative = if (parts.size > 1) parts[1] else ""
        val base =
            when (volume) {
                "primary", "home" -> Environment.getExternalStorageDirectory().absolutePath
                else -> "/storage/$volume"
            }
        val candidate = if (relative.isEmpty()) base else "$base/$relative"
        val file = File(candidate)
        return if (file.exists() && file.isDirectory) file.absolutePath else null
    }

    // ---------------------------------------------------------------------
    // Системные уведомления Android: пауза по батарее / нехватка места и т.п.
    // ---------------------------------------------------------------------

    private fun showNotification(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val title = call.argument<String>("title") ?: "LAN Sync"
            val body = call.argument<String>("body") ?: ""
            val id = call.argument<Int>("id") ?: NOTIFICATION_ID
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID) == null) {
                    val channel =
                        NotificationChannel(
                            NOTIFICATION_CHANNEL_ID,
                            "LAN Sync — важные события",
                            NotificationManager.IMPORTANCE_HIGH,
                        ).apply {
                            description = "Пауза синхронизации по заряду батареи или нехватке места на диске"
                        }
                    manager.createNotificationChannel(channel)
                }
            }
            val intent =
                Intent(this, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                }
            val pendingIntent =
                PendingIntent.getActivity(
                    this,
                    0,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            val notification =
                Notification
                    .Builder(this, NOTIFICATION_CHANNEL_ID)
                    .setSmallIcon(R.mipmap.ic_launcher)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(Notification.BigTextStyle().bigText(body))
                    .setAutoCancel(true)
                    .setContentIntent(pendingIntent)
                    .build()
            manager.notify(id, notification)
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "NOTIFICATION_ERROR",
                "Не удалось показать уведомление: ${error.message}",
                null,
            )
        }
    }

    // ---------------------------------------------------------------------
    // Доступ к уведомлениям (NotificationListenerService) и Wi-Fi Direct
    // ---------------------------------------------------------------------

    private fun isNotificationListenerEnabled(): Boolean {
        val enabled =
            Settings.Secure.getString(
                contentResolver,
                "enabled_notification_listeners",
            ) ?: return false
        val component = ComponentName(this, LanNotificationListenerService::class.java)
        return enabled.split(":").any {
            it == component.flattenToString() || it == component.flattenToShortString()
        }
    }

    private fun openNotificationListenerSettings(result: MethodChannel.Result) {
        try {
            val intent =
                Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            try {
                val fallback =
                    Intent(Settings.ACTION_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                startActivity(fallback)
                result.success(true)
            } catch (error: Exception) {
                result.error(
                    "SETTINGS_ERROR",
                    "Не удалось открыть настройки доступа к уведомлениям: ${error.message}",
                    null,
                )
            }
        }
    }

    private fun isAutofillServiceEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, "autofill_service") ?: return false
        val component = ComponentName(this, LanAutofillService::class.java)
        return enabled.split(":").any {
            it == component.flattenToString() || it == component.flattenToShortString()
        }
    }

    private fun openAutofillSettings(result: MethodChannel.Result) {
        try {
            val intent =
                Intent(
                    Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE,
                    Uri.parse("package:$packageName"),
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            try {
                val fallback =
                    Intent(Settings.ACTION_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                startActivity(fallback)
                result.success(true)
            } catch (error: Exception) {
                result.error(
                    "SETTINGS_ERROR",
                    "Не удалось открыть настройки автозаполнения: ${error.message}",
                    null,
                )
            }
        }
    }

    private fun setAutofillEntries(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val raw = call.argument<List<*>>("entries") ?: emptyList<Any>()
            LanAutofillStore.setEntries(raw)
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "AUTOFILL_ERROR",
                "Не удалось обновить данные автозаполнения: ${error.message}",
                null,
            )
        }
    }

    private fun requestWifiDirectPermissions(result: MethodChannel.Result) {
        val required =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                arrayOf(
                    Manifest.permission.NEARBY_WIFI_DEVICES,
                    Manifest.permission.ACCESS_FINE_LOCATION,
                )
            } else {
                arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
            }
        val missing =
            required.filter {
                checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
            }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        try {
            requestPermissions(missing.toTypedArray(), REQUEST_WIFI_DIRECT_PERMISSIONS)
            result.success(false)
        } catch (error: Exception) {
            result.error(
                "PERMISSION_ERROR",
                "Не удалось запросить разрешения Wi-Fi Direct: ${error.message}",
                null,
            )
        }
    }

    // ---------------------------------------------------------------------
    // «Найти устройство»: громкий сигнал будильника + вибрация
    // ---------------------------------------------------------------------

    private fun ringDevice(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val requested = call.argument<Int>("durationSeconds") ?: 10
            val durationSeconds = requested.coerceIn(1, 60)
            val message = call.argument<String>("message") ?: ""
            stopRingInternal()

            val uri =
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            if (uri != null) {
                val tone = RingtoneManager.getRingtone(applicationContext, uri)
                if (tone != null) {
                    try {
                        tone.setAudioAttributes(
                            AudioAttributes
                                .Builder()
                                .setUsage(AudioAttributes.USAGE_ALARM)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build(),
                        )
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            tone.setLooping(true)
                        }
                        tone.play()
                        ringtone = tone
                    } catch (_: Exception) {
                        // Звук недоступен (режим «не беспокоить»/нет рингтона).
                    }
                }
            }
            startRingVibration()
            if (message.isNotBlank()) {
                try {
                    Toast.makeText(applicationContext, message, Toast.LENGTH_LONG).show()
                } catch (_: Exception) {
                    // Toast не критичен для сигнала.
                }
            }
            val handler =
                ringHandler ?: Handler(Looper.getMainLooper()).also {
                    ringHandler = it
                }
            val runnable = Runnable { stopRingInternal() }
            ringRunnable = runnable
            handler.postDelayed(runnable, durationSeconds * 1000L)
            result.success(true)
        } catch (_: Exception) {
            stopRingInternal()
            result.success(false)
        }
    }

    private fun startRingVibration() {
        try {
            val vibrator: Vibrator? =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    getSystemService(VibratorManager::class.java)?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                }
            if (vibrator == null || !vibrator.hasVibrator()) {
                return
            }
            val pattern = longArrayOf(0, 400, 300)
            vibrator.vibrate(VibrationEffect.createWaveform(pattern, 0))
            ringVibrator = vibrator
        } catch (_: Exception) {
            // Вибрация недоступна.
        }
    }

    private fun stopRing(result: MethodChannel.Result) {
        try {
            stopRingInternal()
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun stopRingInternal() {
        try {
            val handler = ringHandler
            val runnable = ringRunnable
            if (handler != null && runnable != null) {
                handler.removeCallbacks(runnable)
            }
            ringRunnable = null
            val tone = ringtone
            ringtone = null
            if (tone != null) {
                try {
                    if (tone.isPlaying) {
                        tone.stop()
                    }
                } catch (_: Exception) {
                    // Игнорируем ошибки остановки рингтона.
                }
            }
            val vibrator = ringVibrator
            ringVibrator = null
            if (vibrator != null) {
                try {
                    vibrator.cancel()
                } catch (_: Exception) {
                    // Игнорируем ошибки остановки вибрации.
                }
            }
        } catch (_: Exception) {
            // Никогда не роняем обработку сигнала.
        }
    }

    // ---------------------------------------------------------------------
    // Голосовой звонок 2.2: потоковый PCM16-плеер (AudioTrack) и маршрут
    // звука (громкая связь). Очередь ограничена, чтобы не копить задержку.
    // ---------------------------------------------------------------------

    private fun pcmPlayStart(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val requestedRate = call.argument<Int>("sampleRate") ?: 16000
        val sampleRate = if (requestedRate in 8000..48000) requestedRate else 16000
        val channels = if ((call.argument<Int>("channels") ?: 1) == 2) 2 else 1
        var createdTrack: AudioTrack? = null
        try {
            pcmPlayStopInternal()
            val channelMask =
                if (channels == 2) {
                    AudioFormat.CHANNEL_OUT_STEREO
                } else {
                    AudioFormat.CHANNEL_OUT_MONO
                }
            val minBuffer =
                AudioTrack.getMinBufferSize(
                    sampleRate,
                    channelMask,
                    AudioFormat.ENCODING_PCM_16BIT,
                )
            if (minBuffer <= 0) {
                result.success(false)
                return
            }
            val bufferSize = maxOf(minBuffer * 4, 4096)
            val attributes =
                AudioAttributes
                    .Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            val format =
                AudioFormat
                    .Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelMask)
                    .build()
            val track =
                AudioTrack
                    .Builder()
                    .setAudioAttributes(attributes)
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(bufferSize)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
            createdTrack = track
            if (track.state != AudioTrack.STATE_INITIALIZED) {
                try {
                    track.release()
                } catch (_: Exception) {
                }
                createdTrack = null
                result.success(false)
                return
            }
            track.play()
            synchronized(pcmLock) {
                pcmGeneration++
                pcmTrack = track
                pcmQueue = ArrayDeque()
                pcmDrainScheduled = false
                ensurePcmHandlerLocked()
            }
            createdTrack = null
            result.success(true)
        } catch (_: Exception) {
            val track = createdTrack
            if (track != null) {
                try {
                    track.release()
                } catch (_: Exception) {
                }
            }
            result.success(false)
        }
    }

    private fun pcmPlayChunk(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val bytes = call.argument<ByteArray>("bytes")
        if (bytes == null || bytes.isEmpty() || bytes.size > PCM_MAX_CHUNK_BYTES) {
            result.success(false)
            return
        }
        try {
            var accepted = false
            synchronized(pcmLock) {
                if (pcmTrack != null) {
                    val queue = pcmQueue ?: ArrayDeque<ByteArray>().also { pcmQueue = it }
                    while (queue.size >= PCM_MAX_QUEUE) {
                        queue.removeFirst()
                    }
                    queue.addLast(bytes)
                    if (!pcmDrainScheduled) {
                        pcmDrainScheduled = true
                        val handler = ensurePcmHandlerLocked()
                        val posted = handler?.post(pcmDrainRunnable) ?: false
                        if (!posted) {
                            pcmDrainScheduled = false
                        }
                        accepted = posted
                    } else {
                        accepted = true
                    }
                }
            }
            result.success(accepted)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun ensurePcmHandlerLocked(): Handler? {
        val existing = pcmHandler
        if (existing != null) {
            return existing
        }
        return try {
            val thread = HandlerThread("LanSyncPcmAudio").also { it.start() }
            val handler = Handler(thread.looper)
            pcmThread = thread
            pcmHandler = handler
            handler
        } catch (_: Exception) {
            pcmThread = null
            pcmHandler = null
            null
        }
    }

    private fun releasePcmThread() {
        val thread: HandlerThread?
        synchronized(pcmLock) {
            pcmHandler?.removeCallbacks(pcmDrainRunnable)
            pcmHandler = null
            thread = pcmThread
            pcmThread = null
        }
        try {
            thread?.quitSafely()
        } catch (_: Exception) {
        }
    }

    private fun drainPcmQueue() {
        while (true) {
            val track: AudioTrack
            val chunk: ByteArray
            val generation: Int
            synchronized(pcmLock) {
                val queue = pcmQueue
                val currentTrack = pcmTrack
                if (queue == null || queue.isEmpty() || currentTrack == null) {
                    pcmDrainScheduled = false
                    return
                }
                chunk = queue.removeFirst()
                track = currentTrack
                generation = pcmGeneration
            }
            synchronized(pcmWriteLock) {
                val stillCurrent =
                    synchronized(pcmLock) {
                        generation == pcmGeneration && pcmTrack === track
                    }
                if (stillCurrent) {
                    try {
                        track.write(chunk, 0, chunk.size, AudioTrack.WRITE_BLOCKING)
                    } catch (_: Exception) {
                        // Трек остановлен или ошибка устройства — пропускаем чанк.
                    }
                }
            }
            synchronized(pcmLock) {
                if (generation != pcmGeneration) {
                    return
                }
            }
        }
    }

    private fun pcmPlayStopInternal() {
        var track: AudioTrack? = null
        val handler: Handler?
        synchronized(pcmLock) {
            pcmGeneration++
            track = pcmTrack
            pcmTrack = null
            pcmQueue?.clear()
            pcmQueue = null
            pcmDrainScheduled = false
            handler = pcmHandler
            handler?.removeCallbacks(pcmDrainRunnable)
        }
        val oldTrack = track
        if (oldTrack != null) {
            synchronized(pcmWriteLock) {
                try {
                    if (oldTrack.playState == AudioTrack.PLAYSTATE_PLAYING) {
                        oldTrack.pause()
                    }
                    oldTrack.flush()
                    oldTrack.stop()
                } catch (_: Exception) {
                    // Игнорируем ошибки остановки трека.
                }
                try {
                    oldTrack.release()
                } catch (_: Exception) {
                    // Игнорируем ошибки освобождения трека.
                }
            }
        }
        resetCallAudioRoute()
    }

    private fun callSetSpeaker(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val enabled = call.argument<Boolean>("enabled") ?: false
        try {
            val audioManager =
                getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audioManager == null) {
                result.success(false)
                return
            }
            // Включение громкой связи переводит аудио в режим звонка
            // (MODE_IN_COMMUNICATION). При выключении динамика в активном
            // звонке режим сохраняется (звук идёт в разговорный динамик),
            // а pcmPlayStop возвращает MODE_NORMAL.
            if (enabled) {
                @Suppress("DEPRECATION")
                audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            }
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = enabled
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun resetCallAudioRoute() {
        try {
            val audioManager =
                getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = false
            if (audioManager.mode == AudioManager.MODE_IN_COMMUNICATION) {
                @Suppress("DEPRECATION")
                audioManager.mode = AudioManager.MODE_NORMAL
            }
        } catch (_: Exception) {
            // Маршрут звука не критичен при завершении звонка.
        }
    }

    // ---------------------------------------------------------------------
    // Буфер обмена 2.0: текст, изображения и файлы (канал lan_sync/clipboard)
    // ---------------------------------------------------------------------

    private fun clipboardManager(): ClipboardManager? = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager

    private fun safeClipboardName(
        raw: String?,
        fallback: String,
    ): String {
        val source = (raw ?: "").substringAfterLast('/').substringAfterLast('\\')
        var name = source.replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_")
        name = name.trim().trimEnd('.', ' ')
        while (name.contains("..")) {
            name = name.replace("..", "_")
        }
        if (name.isEmpty() || name == "." || name == "..") {
            name = fallback
        }
        if (name.length > 120) {
            val dot = name.lastIndexOf('.')
            val ext = if (dot > 0 && name.length - dot <= 16) name.substring(dot) else ""
            val stem = if (ext.isEmpty()) name else name.substring(0, dot)
            name = stem.take(maxOf(1, 120 - ext.length)) + ext
        }
        return name.ifEmpty { fallback }
    }

    private fun deleteClipboardEntry(file: File) {
        try {
            if (file.isDirectory) {
                file.listFiles()?.forEach { deleteClipboardEntry(it) }
            }
            file.delete()
        } catch (_: Exception) {
        }
    }

    private fun cleanupClipboardDir(
        dir: File,
        keep: File? = null,
        maxEntries: Int = 30,
    ) {
        try {
            if (!dir.exists() || !dir.isDirectory) {
                return
            }
            val now = System.currentTimeMillis()
            val entries = dir.listFiles() ?: return
            val survivors = mutableListOf<File>()
            for (entry in entries) {
                if (keep != null && entry.absolutePath == keep.absolutePath) {
                    survivors.add(entry)
                    continue
                }
                if (now - entry.lastModified() > CLIPBOARD_TEMP_MAX_AGE_MS) {
                    deleteClipboardEntry(entry)
                } else {
                    survivors.add(entry)
                }
            }
            if (survivors.size > maxEntries) {
                survivors.sortBy { it.lastModified() }
                var excess = survivors.size - maxEntries
                for (victim in survivors) {
                    if (excess <= 0) {
                        break
                    }
                    if (keep != null && victim.absolutePath == keep.absolutePath) {
                        continue
                    }
                    deleteClipboardEntry(victim)
                    excess--
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun escapeClipboardMime(raw: String?): String {
        val mime = raw?.trim()?.lowercase() ?: ""
        return if (mime.startsWith("image/")) mime else ""
    }

    private fun resolveImageMime(
        requested: String?,
        fileName: String,
    ): String {
        val explicit = escapeClipboardMime(requested)
        if (explicit.isNotEmpty()) {
            return explicit
        }
        val dot = fileName.lastIndexOf('.')
        val ext = if (dot > 0) fileName.substring(dot + 1).lowercase() else ""
        val guessed =
            try {
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            } catch (_: Exception) {
                null
            }
        return if (guessed != null && guessed.startsWith("image/")) guessed else "image/*"
    }

    private fun ensureImageExtension(
        name: String,
        mime: String,
    ): String {
        val preferred =
            when (mime) {
                "image/png" -> "png"
                "image/jpeg" -> "jpg"
                "image/gif" -> "gif"
                "image/webp" -> "webp"
                "image/bmp" -> "bmp"
                else -> return name
            }
        val dot = name.lastIndexOf('.')
        val current = if (dot > 0) name.substring(dot + 1).lowercase() else ""
        if (current == preferred || (preferred == "jpg" && current == "jpeg")) {
            return name
        }
        val stem = if (dot > 0) name.substring(0, dot) else name
        return "$stem.$preferred"
    }

    private fun writeClipboardText(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val text = call.argument<String>("text") ?: ""
        runOnUiThread {
            try {
                val clipboard = clipboardManager()
                if (clipboard == null) {
                    result.error("CLIPBOARD_UNAVAILABLE", "Буфер обмена недоступен", null)
                    return@runOnUiThread
                }
                clipboard.setPrimaryClip(ClipData.newPlainText("LAN Sync", text))
                result.success(true)
            } catch (error: Exception) {
                result.error(
                    "CLIPBOARD_ERROR",
                    error.message ?: "Не удалось записать текст в буфер обмена",
                    null,
                )
            }
        }
    }

    private fun clearClipboard(result: MethodChannel.Result) {
        runOnUiThread {
            try {
                val clipboard = clipboardManager()
                if (clipboard == null) {
                    result.success(false)
                    return@runOnUiThread
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }
    }

    private fun readClipboard(result: MethodChannel.Result) {
        Thread {
            val payload =
                try {
                    readClipboardInternal()
                } catch (_: Exception) {
                    null
                }
            runOnUiThread {
                try {
                    result.success(payload)
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    private fun readClipboardInternal(): Map<String, Any?>? {
        val clipboard = clipboardManager() ?: return null
        if (!clipboard.hasPrimaryClip()) {
            return null
        }
        val clip =
            try {
                clipboard.primaryClip
            } catch (_: Exception) {
                null
            } ?: return null
        if (clip.itemCount <= 0) {
            return null
        }
        val cacheKey = buildClipboardCacheKey(clip)
        if (cacheKey != null && cacheKey == clipboardReadCacheKey) {
            val cached = clipboardReadCachePayload
            if (cached != null && clipboardPayloadStillValid(cached)) {
                return cached
            }
        }
        val payload = readClipboardFromClip(clip)
        if (payload != null && cacheKey != null) {
            clipboardReadCacheKey = cacheKey
            clipboardReadCachePayload = payload
        }
        return payload
    }

    private fun buildClipboardCacheKey(clip: ClipData): String? {
        val timestamp =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                clip.description.timestamp
            } else {
                0L
            }
        if (timestamp <= 0L) {
            return null
        }
        val builder = StringBuilder()
        builder.append(timestamp).append(':').append(clip.itemCount)
        val count = minOf(clip.itemCount, MAX_CLIPBOARD_FILES)
        for (index in 0 until count) {
            val item =
                try {
                    clip.getItemAt(index)
                } catch (_: Exception) {
                    null
                } ?: continue
            val uri = item.uri
            if (uri != null) {
                builder.append('|').append(uri)
            } else {
                val text = item.text?.toString()
                if (text != null) {
                    builder
                        .append('|')
                        .append(text.length)
                        .append(':')
                        .append(text.hashCode())
                }
            }
        }
        return builder.toString()
    }

    private fun clipboardPayloadStillValid(payload: Map<String, Any?>): Boolean {
        val kind = payload["kind"] as? String
        if (kind == "text") {
            return true
        }
        if (kind == "image") {
            val image = payload["image"] as? Map<*, *> ?: return false
            val path = image["path"] as? String ?: return false
            return File(path).exists()
        }
        if (kind == "files") {
            val files = payload["files"] as? List<*> ?: return false
            if (files.isEmpty()) {
                return false
            }
            for (entry in files) {
                val map = entry as? Map<*, *> ?: return false
                val path = map["path"] as? String ?: return false
                if (!File(path).exists()) {
                    return false
                }
            }
            return true
        }
        return false
    }

    private fun readClipboardFromClip(clip: ClipData): Map<String, Any?>? {
        val text =
            try {
                val item = clip.getItemAt(0)
                item.text?.toString() ?: item.htmlText?.toString()
            } catch (_: Exception) {
                null
            }
        val uris = mutableListOf<Pair<Uri, String?>>()
        val count = minOf(clip.itemCount, MAX_CLIPBOARD_FILES)
        for (index in 0 until count) {
            val item =
                try {
                    clip.getItemAt(index)
                } catch (_: Exception) {
                    null
                } ?: continue
            val uri = item.uri ?: continue
            val mime =
                try {
                    contentResolver.getType(uri)
                } catch (_: Exception) {
                    null
                }
            uris.add(uri to mime)
        }
        if (uris.isEmpty()) {
            if (!text.isNullOrEmpty()) {
                return mapOf("kind" to "text", "text" to text)
            }
            return null
        }
        val incomingRoot = File(cacheDir, "clipboard_incoming")
        cleanupClipboardDir(incomingRoot, maxEntries = 30)
        val batchDir = File(incomingRoot, UUID.randomUUID().toString())
        val copied = mutableListOf<Map<String, Any?>>()
        var totalBytes = 0L
        var allImages = true
        for ((uri, mime) in uris) {
            if (copied.size >= MAX_CLIPBOARD_FILES) {
                break
            }
            val remainingTotal = MAX_CLIPBOARD_TOTAL_BYTES - totalBytes
            if (remainingTotal <= 0L) {
                break
            }
            val resolvedMime =
                if (!mime.isNullOrBlank()) {
                    mime
                } else {
                    guessClipboardMime(uri) ?: "application/octet-stream"
                }
            val isImage = resolvedMime.startsWith("image/")
            val perItemLimit =
                if (isImage) MAX_CLIPBOARD_IMAGE_BYTES else MAX_CLIPBOARD_FILE_BYTES
            val limit = minOf(perItemLimit, remainingTotal)
            val copy = copyUriToClipboardDir(uri, batchDir, limit, resolvedMime)
            if (copy == null) {
                if (uris.size == 1) {
                    allImages = false
                }
                continue
            }
            if (!isImage) {
                allImages = false
            }
            totalBytes += copy.second
            copied.add(
                mapOf(
                    "path" to copy.first.absolutePath,
                    "name" to copy.first.name,
                    "size" to copy.second,
                    "mime" to resolvedMime,
                ),
            )
        }
        if (copied.isEmpty()) {
            deleteClipboardEntry(batchDir)
            return null
        }
        if (copied.size == 1 && allImages) {
            val only = copied[0]
            return mapOf(
                "kind" to "image",
                "image" to
                    mapOf(
                        "path" to only["path"],
                        "mime" to only["mime"],
                        "size" to only["size"],
                    ),
            )
        }
        val files =
            copied.map {
                mapOf("path" to it["path"], "name" to it["name"], "size" to it["size"])
            }
        return mapOf("kind" to "files", "files" to files)
    }

    private fun guessClipboardMime(uri: Uri): String? {
        try {
            val name =
                if (uri.scheme == "file") {
                    uri.path
                } else {
                    uri.lastPathSegment
                } ?: return null
            val dot = name.lastIndexOf('.')
            if (dot <= 0 || dot >= name.length - 1) {
                return null
            }
            val ext = name.substring(dot + 1).lowercase()
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
        } catch (_: Exception) {
            return null
        }
    }

    private fun copyUriToClipboardDir(
        uri: Uri,
        dir: File,
        maxBytes: Long,
        mime: String,
    ): Pair<File, Long>? {
        var dest: File? = null
        var success = false
        try {
            var displayName: String? = null
            var knownSize: Long? = null
            if (uri.scheme == "file") {
                val source = File(uri.path ?: return null)
                if (!source.exists() || !source.isFile) {
                    return null
                }
                displayName = source.name
                knownSize = source.length()
            } else {
                try {
                    contentResolver
                        .query(
                            uri,
                            arrayOf(
                                android.provider.OpenableColumns.DISPLAY_NAME,
                                android.provider.OpenableColumns.SIZE,
                            ),
                            null,
                            null,
                            null,
                        )?.use { cursor ->
                            if (cursor.moveToFirst()) {
                                val nameIdx =
                                    cursor.getColumnIndex(
                                        android.provider.OpenableColumns.DISPLAY_NAME,
                                    )
                                val sizeIdx =
                                    cursor.getColumnIndex(
                                        android.provider.OpenableColumns.SIZE,
                                    )
                                if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                                    displayName = cursor.getString(nameIdx)
                                }
                                if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                                    knownSize = cursor.getLong(sizeIdx)
                                }
                            }
                        }
                } catch (_: Exception) {
                }
                if (displayName.isNullOrBlank()) {
                    displayName = uri.lastPathSegment?.substringAfterLast('/')
                }
            }
            val knownLength = knownSize
            if (knownLength != null && knownLength > maxBytes) {
                return null
            }
            if (!dir.exists() && !dir.mkdirs()) {
                return null
            }
            val fallback = "clipboard_${System.currentTimeMillis()}"
            var safeName = safeClipboardName(displayName, fallback)
            if (mime.startsWith("image/")) {
                safeName = ensureImageExtension(safeName, mime)
            }
            var candidate = File(dir, safeName)
            var counter = 1
            while (candidate.exists()) {
                val dot = safeName.lastIndexOf('.')
                val stem = if (dot > 0) safeName.substring(0, dot) else safeName
                val ext = if (dot > 0) safeName.substring(dot) else ""
                candidate = File(dir, "${stem}_$counter$ext")
                counter++
            }
            val input =
                try {
                    contentResolver.openInputStream(uri)
                } catch (_: Exception) {
                    null
                } ?: return null
            dest = candidate
            var total = 0L
            input.use { stream ->
                FileOutputStream(candidate).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) {
                            break
                        }
                        total += read
                        if (total > maxBytes) {
                            return null
                        }
                        output.write(buffer, 0, read)
                    }
                    output.flush()
                }
            }
            success = true
            return Pair(candidate, total)
        } catch (_: Exception) {
            return null
        } finally {
            if (!success) {
                dest?.let { deleteClipboardEntry(it) }
            }
        }
    }

    private fun writeClipboardImage(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val path = call.argument<String>("path")
        val requestedMime = call.argument<String>("mime")
        if (path.isNullOrBlank()) {
            result.error("INVALID_ARGUMENT", "Не передан путь к изображению", null)
            return
        }
        Thread {
            var prepared: File? = null
            var workDir: File? = null
            var failure: String? = null
            var resolvedMime = "image/*"
            try {
                val source = File(path)
                if (!source.exists() || !source.isFile) {
                    failure = "Файл изображения не найден"
                } else if (source.length() > MAX_CLIPBOARD_IMAGE_BYTES) {
                    failure = "Изображение больше 16 МБ"
                } else {
                    val baseName = safeClipboardName(source.name, "image")
                    resolvedMime = resolveImageMime(requestedMime, baseName)
                    val outRoot = File(cacheDir, "clipboard_out")
                    cleanupClipboardDir(outRoot, maxEntries = 30)
                    val dir = File(outRoot, UUID.randomUUID().toString())
                    workDir = dir
                    if (!dir.exists() && !dir.mkdirs()) {
                        failure = "Не удалось подготовить временный файл"
                    } else {
                        val name = ensureImageExtension(baseName, resolvedMime)
                        val target = File(dir, name)
                        var total = 0L
                        var tooBig = false
                        source.inputStream().use { input ->
                            FileOutputStream(target).use { output ->
                                val buffer = ByteArray(64 * 1024)
                                while (true) {
                                    val read = input.read(buffer)
                                    if (read < 0) {
                                        break
                                    }
                                    total += read
                                    if (total > MAX_CLIPBOARD_IMAGE_BYTES) {
                                        tooBig = true
                                        break
                                    }
                                    output.write(buffer, 0, read)
                                }
                                output.flush()
                            }
                        }
                        if (tooBig) {
                            deleteClipboardEntry(dir)
                            failure = "Изображение больше 16 МБ"
                        } else {
                            prepared = target
                        }
                    }
                }
            } catch (error: Exception) {
                failure = error.message ?: "Не удалось подготовить изображение"
            }
            if (prepared == null) {
                workDir?.let { deleteClipboardEntry(it) }
            }
            val imageFile = prepared
            val errorText = failure
            val mime = resolvedMime
            runOnUiThread {
                if (imageFile == null) {
                    result.error(
                        "CLIPBOARD_ERROR",
                        errorText ?: "Не удалось записать изображение в буфер обмена",
                        null,
                    )
                    return@runOnUiThread
                }
                try {
                    val clipboard = clipboardManager()
                    if (clipboard == null) {
                        imageFile.parentFile?.let { deleteClipboardEntry(it) }
                        result.error("CLIPBOARD_UNAVAILABLE", "Буфер обмена недоступен", null)
                        return@runOnUiThread
                    }
                    val uri =
                        FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            imageFile,
                        )
                    val uriClip = ClipData.newUri(contentResolver, "LAN Sync", uri)
                    val description = uriClip.description
                    val hasMime =
                        description.mimeTypeCount > 0 &&
                            !description.getMimeType(0).isNullOrBlank()
                    val clip =
                        if (hasMime) {
                            uriClip
                        } else {
                            ClipData(
                                ClipDescription("LAN Sync", arrayOf(mime)),
                                ClipData.Item(uri),
                            )
                        }
                    clipboard.setPrimaryClip(clip)
                    cleanupClipboardDir(
                        File(cacheDir, "clipboard_out"),
                        keep = imageFile.parentFile,
                        maxEntries = 30,
                    )
                    result.success(true)
                } catch (error: Exception) {
                    imageFile.parentFile?.let { deleteClipboardEntry(it) }
                    result.error(
                        "CLIPBOARD_ERROR",
                        error.message ?: "Не удалось записать изображение в буфер обмена",
                        null,
                    )
                }
            }
        }.start()
    }

    private fun writeClipboardFiles(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val rawPaths =
            call
                .argument<List<*>>("paths")
                ?.mapNotNull { it as? String }
                ?.filter { it.isNotBlank() }
                ?: emptyList()
        if (rawPaths.isEmpty()) {
            result.error("INVALID_ARGUMENT", "Не переданы файлы", null)
            return
        }
        if (rawPaths.size > MAX_CLIPBOARD_FILES) {
            result.error("INVALID_ARGUMENT", "Можно передать не более 20 файлов", null)
            return
        }
        Thread {
            var batchDir: File? = null
            val copied = mutableListOf<File>()
            var failure: String? = null
            try {
                val sources = mutableListOf<File>()
                var total = 0L
                for (raw in rawPaths) {
                    val source =
                        if (raw.startsWith("file://")) {
                            File(Uri.parse(raw).path ?: "")
                        } else {
                            File(raw)
                        }
                    if (!source.exists() || !source.isFile) {
                        failure = "Файл не найден"
                        break
                    }
                    val size = source.length()
                    if (size > MAX_CLIPBOARD_FILE_BYTES) {
                        failure = "Файл больше 100 МБ"
                        break
                    }
                    total += size
                    if (total > MAX_CLIPBOARD_TOTAL_BYTES) {
                        failure = "Суммарный размер файлов больше 200 МБ"
                        break
                    }
                    sources.add(source)
                }
                if (failure == null) {
                    val outRoot = File(cacheDir, "clipboard_out")
                    cleanupClipboardDir(outRoot, maxEntries = 30)
                    val filesRoot = File(outRoot, "files")
                    cleanupClipboardDir(filesRoot, maxEntries = 30)
                    val dir = File(filesRoot, UUID.randomUUID().toString())
                    if (!dir.exists() && !dir.mkdirs()) {
                        failure = "Не удалось подготовить временную папку"
                    } else {
                        batchDir = dir
                        val usedNames = mutableSetOf<String>()
                        for (source in sources) {
                            val baseName = safeClipboardName(source.name, "file")
                            var candidateName = baseName
                            var counter = 1
                            while (!usedNames.add(candidateName.lowercase())) {
                                val dot = baseName.lastIndexOf('.')
                                val stem = if (dot > 0) baseName.substring(0, dot) else baseName
                                val ext = if (dot > 0) baseName.substring(dot) else ""
                                candidateName = "${stem}_$counter$ext"
                                counter++
                            }
                            val target = File(dir, candidateName)
                            source.inputStream().use { input ->
                                FileOutputStream(target).use { output ->
                                    val buffer = ByteArray(64 * 1024)
                                    var copiedBytes = 0L
                                    while (true) {
                                        val read = input.read(buffer)
                                        if (read < 0) {
                                            break
                                        }
                                        copiedBytes += read
                                        if (copiedBytes > MAX_CLIPBOARD_FILE_BYTES) {
                                            failure = "Файл больше 100 МБ"
                                            break
                                        }
                                        output.write(buffer, 0, read)
                                    }
                                    output.flush()
                                }
                            }
                            if (failure != null) {
                                break
                            }
                            copied.add(target)
                        }
                    }
                }
            } catch (error: Exception) {
                failure = error.message ?: "Не удалось подготовить файлы"
            }
            val errorText = failure
            val files = copied.toList()
            val dir = batchDir
            runOnUiThread {
                if (errorText != null || files.isEmpty()) {
                    dir?.let { deleteClipboardEntry(it) }
                    result.error(
                        "CLIPBOARD_ERROR",
                        errorText ?: "Не удалось записать файлы в буфер обмена",
                        null,
                    )
                    return@runOnUiThread
                }
                try {
                    val clipboard = clipboardManager()
                    if (clipboard == null) {
                        dir?.let { deleteClipboardEntry(it) }
                        result.error("CLIPBOARD_UNAVAILABLE", "Буфер обмена недоступен", null)
                        return@runOnUiThread
                    }
                    val firstUri =
                        FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            files[0],
                        )
                    val clip = ClipData.newUri(contentResolver, "LAN Sync files", firstUri)
                    for (index in 1 until files.size) {
                        val uri =
                            FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                files[index],
                            )
                        clip.addItem(ClipData.Item(uri))
                    }
                    clipboard.setPrimaryClip(clip)
                    cleanupClipboardDir(
                        File(cacheDir, "clipboard_out"),
                        keep = dir?.parentFile,
                        maxEntries = 30,
                    )
                    result.success(true)
                } catch (error: Exception) {
                    dir?.let { deleteClipboardEntry(it) }
                    result.error(
                        "CLIPBOARD_ERROR",
                        error.message ?: "Не удалось записать файлы в буфер обмена",
                        null,
                    )
                }
            }
        }.start()
    }

    companion object {
        private const val CHANNEL_NAME = "lan_sync/native"
        private const val CLIPBOARD_CHANNEL = "lan_sync/clipboard"
        private const val NOTIFICATIONS_CHANNEL = "lan_sync/notifications"
        private const val WIFI_DIRECT_CHANNEL = "lan_sync/wifi_direct"
        private const val MAX_CLIPBOARD_IMAGE_BYTES = 16L * 1024 * 1024
        private const val MAX_CLIPBOARD_FILES = 20
        private const val MAX_CLIPBOARD_FILE_BYTES = 100L * 1024 * 1024
        private const val MAX_CLIPBOARD_TOTAL_BYTES = 200L * 1024 * 1024
        private const val CLIPBOARD_TEMP_MAX_AGE_MS = 24L * 60 * 60 * 1000
        private const val MULTICAST_LOCK_TAG = "lan_sync_multicast_lock"
        private const val REQUEST_PICK_DIRECTORY = 4101
        private const val REQUEST_WIFI_DIRECT_PERMISSIONS = 4102
        private const val NOTIFICATION_CHANNEL_ID = "lan_sync_alerts"
        private const val NOTIFICATION_ID = 48721
        private const val PCM_MAX_QUEUE = 50
        private const val PCM_MAX_CHUNK_BYTES = 64 * 1024
        const val EXTRA_OPEN_ACTION = "open_action"
    }
}
