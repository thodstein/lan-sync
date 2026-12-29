package com.lansync.lan_sync

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Восстанавливает периодическую OEM-задачу после перезагрузки устройства или
 * обновления приложения (если пользователь включил OEM-фон).
 */
class OemBootReceiver : BroadcastReceiver() {
    override fun onReceive(
        context: Context?,
        intent: Intent?,
    ) {
        if (context == null || intent == null) return
        val action = intent.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            try {
                OemBackgroundScheduler.rescheduleFromPrefs(context.applicationContext)
            } catch (_: Exception) {
                // Планировщик недоступен — повторим при следующем запуске.
            }
        }
    }
}
