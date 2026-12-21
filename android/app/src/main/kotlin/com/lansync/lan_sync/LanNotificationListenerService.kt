package com.lansync.lan_sync

import android.app.Notification
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.EventChannel

/**
 * Служба доступа к уведомлениям Android: передаёт заголовок/текст уведомлений
 * в Flutter (EventChannel "lan_sync/notifications") для зеркалирования на ПК.
 * Собственные уведомления LAN Sync и групповые сводки игнорируются.
 */
class LanNotificationListenerService : NotificationListenerService() {
    override fun onListenerConnected() {
        super.onListenerConnected()
        connected = true
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        connected = false
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val statusBarNotification = sbn ?: return
        if (!connected) {
            connected = true
        }
        val packageName = statusBarNotification.packageName ?: return
        if (packageName == applicationContext.packageName) {
            return
        }
        val notification = statusBarNotification.notification ?: return
        val flags = notification.flags
        if (flags and Notification.FLAG_GROUP_SUMMARY != 0) {
            return
        }
        if (statusBarNotification.isOngoing && flags and Notification.FLAG_FOREGROUND_SERVICE != 0) {
            return
        }
        if (LanNotificationBridge.importantOnly) {
            @Suppress("DEPRECATION")
            val priority = notification.priority
            val category = notification.category
            val important = priority >= Notification.PRIORITY_HIGH ||
                category == Notification.CATEGORY_MESSAGE ||
                category == Notification.CATEGORY_CALL ||
                category == Notification.CATEGORY_ALARM ||
                category == Notification.CATEGORY_REMINDER ||
                category == Notification.CATEGORY_EVENT
            if (!important) {
                return
            }
        }
        val extras = notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val body = (
            extras.getCharSequence(Notification.EXTRA_TEXT)
                ?: extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            )?.toString()?.trim().orEmpty()
        if (title.isEmpty() && body.isEmpty()) {
            return
        }
        val appName = try {
            val info = applicationContext.packageManager.getApplicationInfo(packageName, 0)
            applicationContext.packageManager.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            packageName
        }
        LanNotificationBridge.emit(
            mapOf(
                "packageName" to packageName,
                "appName" to appName,
                "title" to title,
                "body" to body,
                "postedAt" to statusBarNotification.postTime
            )
        )
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        // Удаление не зеркалируется.
    }

    companion object {
        @Volatile
        var connected: Boolean = false
    }
}

/** Мост из службы уведомлений в EventChannel Flutter. */
object LanNotificationBridge {
    @Volatile
    private var sink: EventChannel.EventSink? = null

    /** Фильтр «только важные уведомления» (устанавливается из Flutter). */
    @Volatile
    var importantOnly: Boolean = false

    fun setSink(value: EventChannel.EventSink?) {
        sink = value
    }

    fun emit(payload: Map<String, Any?>) {
        val target = sink ?: return
        Handler(Looper.getMainLooper()).post {
            try {
                target.success(payload)
            } catch (_: Exception) {
                // Flutter-движок уже остановлен.
            }
        }
    }
}
