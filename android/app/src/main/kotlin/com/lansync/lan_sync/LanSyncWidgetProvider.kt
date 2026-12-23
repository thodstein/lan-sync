package com.lansync.lan_sync

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews

/**
 * Виджет главного экрана Android «LAN Sync 2.0»: открывает приложение,
 * карточку LAN Clipboard, запускает синхронизацию или быструю отправку.
 */
class LanSyncWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (appWidgetId in appWidgetIds) {
            updateWidget(context, appWidgetManager, appWidgetId)
        }
    }

    private fun baseIntent(context: Context): Intent =
        Intent(context, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP,
            )
        }

    private fun pendingIntent(
        context: Context,
        requestCode: Int,
        intent: Intent,
    ): PendingIntent {
        val flags =
            PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_IMMUTABLE
                } else {
                    0
                }
        return PendingIntent.getActivity(context, requestCode, intent, flags)
    }

    private fun updateWidget(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
    ) {
        val views = RemoteViews(context.packageName, R.layout.lan_sync_widget)
        val openPending = pendingIntent(context, 0, baseIntent(context))
        views.setOnClickPendingIntent(R.id.widget_root, openPending)
        views.setOnClickPendingIntent(R.id.widget_open, openPending)

        val clipboardIntent =
            baseIntent(context).apply {
                putExtra(MainActivity.EXTRA_OPEN_ACTION, "clipboard")
            }
        views.setOnClickPendingIntent(
            R.id.widget_clipboard,
            pendingIntent(context, 1, clipboardIntent),
        )

        val syncIntent =
            baseIntent(context).apply {
                putExtra(MainActivity.EXTRA_OPEN_ACTION, "sync")
            }
        views.setOnClickPendingIntent(
            R.id.widget_sync,
            pendingIntent(context, 2, syncIntent),
        )

        val quickShareIntent =
            baseIntent(context).apply {
                putExtra(MainActivity.EXTRA_OPEN_ACTION, "quick_share")
            }
        views.setOnClickPendingIntent(
            R.id.widget_quick_share,
            pendingIntent(context, 3, quickShareIntent),
        )

        appWidgetManager.updateAppWidget(appWidgetId, views)
    }
}
