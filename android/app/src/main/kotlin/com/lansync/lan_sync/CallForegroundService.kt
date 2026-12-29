package com.lansync.lan_sync

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder

/**
 * Foreground-служба активного видеозвонка LAN Sync (типы camera|microphone).
 *
 * Запускается на время звонка, показывает постоянное уведомление с кнопкой
 * «Завершить» и автоматически останавливается при потере разрешений или
 * запрете фонового запуска (Android 12+ / 14+). Секреты и содержимое звонка
 * в уведомление и логи не попадают.
 */
class CallForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        if (intent?.action == ACTION_STOP) {
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }
        val title =
            intent
                ?.getStringExtra(EXTRA_TITLE)
                ?.trim()
                .orEmpty()
                .ifEmpty { DEFAULT_TITLE }
        val body =
            intent
                ?.getStringExtra(EXTRA_BODY)
                ?.trim()
                .orEmpty()
                .ifEmpty { DEFAULT_BODY }
        val cameraRequested = intent?.getBooleanExtra(EXTRA_CAMERA, true) ?: true
        val microphoneRequested = intent?.getBooleanExtra(EXTRA_MICROPHONE, true) ?: true
        val typeMask = resolveTypeMask(this, cameraRequested, microphoneRequested)
        if (typeMask == 0) {
            running = false
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            ensureChannel()
            val notification = buildNotification(title, body)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, typeMask)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            running = true
        } catch (_: Exception) {
            // SecurityException / ForegroundServiceStartNotAllowedException /
            // MissingForegroundServiceTypeException — не роняем приложение.
            running = false
            stopForegroundCompat()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        stopForegroundCompat()
        super.onDestroy()
    }

    private fun stopForegroundCompat() {
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
            try {
                @Suppress("DEPRECATION")
                stopForeground(true)
            } catch (_: Exception) {
            }
        }
    }

    private fun ensureChannel() {
        try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            val channel =
                NotificationChannel(
                    CHANNEL_ID,
                    "LAN Sync — звонок",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "Активный видеозвонок LAN Sync"
                    setShowBadge(false)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                }
            manager.createNotificationChannel(channel)
        } catch (_: Exception) {
            // Канал уведомлений недоступен — startForeground обработает ошибку.
        }
    }

    private fun buildNotification(
        title: String,
        body: String,
    ): Notification {
        val openIntent =
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
        val openPending =
            PendingIntent.getActivity(
                this,
                0,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val stopIntent =
            Intent(this, CallForegroundService::class.java).apply {
                action = ACTION_STOP
            }
        val stopPending =
            PendingIntent.getService(
                this,
                1,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val stopAction =
            Notification.Action
                .Builder(
                    Icon.createWithResource(this, R.mipmap.ic_launcher),
                    "Завершить",
                    stopPending,
                ).build()
        return Notification
            .Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setContentIntent(openPending)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPriority(Notification.PRIORITY_LOW)
            .addAction(stopAction)
            .build()
    }

    companion object {
        const val ACTION_START = "com.lansync.lan_sync.action.START_CALL_FGS"
        const val ACTION_STOP = "com.lansync.lan_sync.action.STOP_CALL_FGS"
        const val EXTRA_TITLE = "title"
        const val EXTRA_BODY = "body"
        const val EXTRA_CAMERA = "camera"
        const val EXTRA_MICROPHONE = "microphone"
        const val CHANNEL_ID = "lan_sync_call_fgs"
        const val NOTIFICATION_ID = 48722
        const val DEFAULT_TITLE = "LAN Sync — видеозвонок"
        const val DEFAULT_BODY = "Идёт защищённый звонок"

        @Volatile
        private var running: Boolean = false

        fun isRunning(): Boolean = running

        fun isRunning(context: Context): Boolean {
            if (running) return true
            return try {
                val app = context.applicationContext
                val activityManager =
                    app.getSystemService(Context.ACTIVITY_SERVICE) as? android.app.ActivityManager
                        ?: return false
                @Suppress("DEPRECATION")
                activityManager.getRunningServices(64).any { service ->
                    service.service.className == CallForegroundService::class.java.name &&
                        service.foreground
                }
            } catch (_: Exception) {
                false
            }
        }

        fun resolveTypeMask(
            context: Context,
            camera: Boolean,
            microphone: Boolean,
        ): Int {
            var mask = 0
            if (camera && hasPermission(context, Manifest.permission.CAMERA)) {
                mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            }
            if (microphone && hasPermission(context, Manifest.permission.RECORD_AUDIO)) {
                mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            return mask
        }

        fun start(
            context: Context,
            title: String?,
            body: String?,
            camera: Boolean,
            microphone: Boolean,
        ): Map<String, Any?> {
            val app = context.applicationContext
            val cameraAllowed = camera && hasPermission(app, Manifest.permission.CAMERA)
            val microphoneAllowed = microphone && hasPermission(app, Manifest.permission.RECORD_AUDIO)
            if (!cameraAllowed && !microphoneAllowed) {
                return mapOf(
                    "started" to false,
                    "running" to isRunning(),
                    "camera" to false,
                    "microphone" to false,
                    "reason" to "permission_denied",
                )
            }
            return try {
                val intent =
                    Intent(app, CallForegroundService::class.java).apply {
                        action = ACTION_START
                        putExtra(EXTRA_TITLE, title?.trim().orEmpty().ifEmpty { DEFAULT_TITLE })
                        putExtra(EXTRA_BODY, body?.trim().orEmpty().ifEmpty { DEFAULT_BODY })
                        putExtra(EXTRA_CAMERA, cameraAllowed)
                        putExtra(EXTRA_MICROPHONE, microphoneAllowed)
                    }
                app.startForegroundService(intent)
                mapOf(
                    "started" to true,
                    "running" to true,
                    "camera" to cameraAllowed,
                    "microphone" to microphoneAllowed,
                    "reason" to null,
                )
            } catch (error: Exception) {
                val reason =
                    when (error) {
                        is SecurityException -> "permission_denied"
                        is IllegalStateException -> "foreground_start_not_allowed"
                        else -> "start_failed"
                    }
                mapOf(
                    "started" to false,
                    "running" to isRunning(),
                    "camera" to cameraAllowed,
                    "microphone" to microphoneAllowed,
                    "reason" to reason,
                )
            }
        }

        fun stop(context: Context): Boolean {
            val app = context.applicationContext
            return try {
                val wasRunning = running || isRunning(app)
                val stopped =
                    app.stopService(
                        Intent(app, CallForegroundService::class.java),
                    )
                running = false
                stopped || !wasRunning
            } catch (_: Exception) {
                running = false
                false
            }
        }

        private fun hasPermission(
            context: Context,
            permission: String,
        ): Boolean =
            try {
                context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
            } catch (_: Exception) {
                false
            }
    }
}
