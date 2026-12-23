package com.lansync.lan_sync

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService

/**
 * Базовая плитка быстрых настроек Android: открывает LAN Sync с внешним
 * действием (MainActivity передаёт его в Dart через consumeLaunchAction).
 */
abstract class LanActionTileService : TileService() {
    protected abstract val action: String

    override fun onClick() {
        super.onClick()
        val intent =
            Intent(this, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
                putExtra(MainActivity.EXTRA_OPEN_ACTION, action)
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pending =
                PendingIntent.getActivity(
                    this,
                    action.hashCode(),
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            startActivityAndCollapse(pending)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}

/** Плитка «LAN Sync: Быстрая отправка без сопряжения». */
class LanQuickShareTileService : LanActionTileService() {
    override val action: String = "quick_share"
}

/** Плитка «LAN Sync: Фото-бэкап Android → ПК». */
class LanPhotoBackupTileService : LanActionTileService() {
    override val action: String = "photo_backup"
}

/** Плитка «LAN Sync: Синхронизировать сейчас». */
class LanSyncNowTileService : LanActionTileService() {
    override val action: String = "sync"
}
