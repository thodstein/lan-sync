package com.lansync.lan_sync

import android.app.Notification
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.EventChannel

/**
 * Служба доступа к уведомлениям Android: передаёт заголовок/текст уведомлений
 * в Flutter (EventChannel "lan_sync/notifications") для зеркалирования на ПК,
 * а также умеет отправлять ответ (RemoteInput) в исходное приложение по
 * запросу с ПК (RPC notification_reply).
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
        val replyAction = findReplyAction(notification)
        var replyKey: String? = null
        if (replyAction != null) {
            replyKey = "${statusBarNotification.key}|${replyAction.first}|${replyAction.second}"
            rememberReply(replyKey, statusBarNotification, replyAction.first)
        }
        val payload = mutableMapOf<String, Any?>(
            "packageName" to packageName,
            "appName" to appName,
            "title" to title,
            "body" to body,
            "postedAt" to statusBarNotification.postTime,
            "key" to statusBarNotification.key
        )
        if (replyKey != null) {
            payload["replyKey"] = replyKey
            payload["canReply"] = true
        }
        LanNotificationBridge.emit(payload)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        pendingReplies.entries.removeAll { it.value.notificationKey == key }
    }

    private fun findReplyAction(notification: Notification): Pair<Int, String>? {
        val actions = notification.actions ?: return null
        for ((index, action) in actions.withIndex()) {
            val inputs = action.remoteInputs ?: continue
            for (input in inputs) {
                val resultKey = input.resultKey ?: continue
                if (input.allowFreeFormInput) {
                    return Pair(index, resultKey)
                }
            }
        }
        return null
    }

    companion object {
        @Volatile
        var connected: Boolean = false

        private data class PendingReply(
            val notificationKey: String,
            val sbn: StatusBarNotification,
            val actionIndex: Int
        )

        private val pendingReplies = LinkedHashMap<String, PendingReply>()

        private fun rememberReply(
            replyKey: String,
            sbn: StatusBarNotification,
            actionIndex: Int
        ) {
            synchronized(pendingReplies) {
                if (pendingReplies.size > 80) {
                    val oldest = pendingReplies.keys.firstOrNull()
                    if (oldest != null) {
                        pendingReplies.remove(oldest)
                    }
                }
                pendingReplies[replyKey] = PendingReply(sbn.key ?: "", sbn, actionIndex)
            }
        }

        /**
         * Отправляет текстовый ответ в приложение-источник через RemoteInput
         * действия уведомления. Вызывается из MainActivity по MethodChannel.
         */
        fun sendReply(context: Context, replyKey: String, text: String): Boolean {
            val entry = synchronized(pendingReplies) { pendingReplies[replyKey] } ?: return false
            return try {
                val notification = entry.sbn.notification ?: return false
                val actions = notification.actions ?: return false
                if (entry.actionIndex < 0 || entry.actionIndex >= actions.size) {
                    return false
                }
                val action = actions[entry.actionIndex]
                val remoteInputs = action.remoteInputs ?: return false
                val intent = Intent()
                val results = Bundle()
                for (input in remoteInputs) {
                    val resultKey = input.resultKey ?: continue
                    results.putCharSequence(resultKey, text)
                }
                RemoteInput.addResultsToIntent(remoteInputs, intent, results)
                @Suppress("DEPRECATION")
                action.actionIntent.send(context, 0, intent)
                true
            } catch (_: Exception) {
                false
            }
        }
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
