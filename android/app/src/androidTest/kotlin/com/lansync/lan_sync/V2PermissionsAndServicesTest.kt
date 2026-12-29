package com.lansync.lan_sync

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Instrumented-тесты v2.0: обязательные разрешения и компоненты манифеста,
 * публикация/отмена foreground-уведомления через контекст без падения,
 * доступность системных Intent настроек батареи.
 */
@RunWith(AndroidJUnit4::class)
class V2PermissionsAndServicesTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun manifestDeclaresRequiredPermissions() {
        val info = packageInfo(context.packageManager)
        val requested = info.requestedPermissions?.toSet() ?: emptySet()
        val required =
            listOf(
                "android.permission.READ_MEDIA_IMAGES",
                "android.permission.READ_MEDIA_VIDEO",
                "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
                "android.permission.POST_NOTIFICATIONS",
                "android.permission.FOREGROUND_SERVICE",
                "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
                "android.permission.FOREGROUND_SERVICE_CAMERA",
                "android.permission.FOREGROUND_SERVICE_MICROPHONE",
                "android.permission.CAMERA",
                "android.permission.RECORD_AUDIO",
                "android.permission.ACCESS_FINE_LOCATION",
                "android.permission.RECEIVE_BOOT_COMPLETED",
                "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
            )
        for (permission in required) {
            assertTrue("В манифесте отсутствует разрешение $permission", requested.contains(permission))
        }
    }

    @Test
    fun manifestDeclaresServicesAndReceivers() {
        val pm = context.packageManager
        val info = packageInfo(pm)
        val services = info.services?.map { it.name }?.toSet() ?: emptySet()
        val receivers = info.receivers?.map { it.name }?.toSet() ?: emptySet()
        val providers = info.providers?.map { it.name }?.toSet() ?: emptySet()
        val pkg = context.packageName

        val expectedServices =
            listOf(
                "$pkg.LanNotificationListenerService",
                "$pkg.LanQuickTileService",
                "$pkg.LanQuickShareTileService",
                "$pkg.LanPhotoBackupTileService",
                "$pkg.LanSyncNowTileService",
                "$pkg.LanAutofillService",
                "$pkg.CallForegroundService",
                "$pkg.OemPeriodicJobService",
                "com.pravera.flutter_foreground_task.service.ForegroundService",
            )
        for (service in expectedServices) {
            assertTrue("В манифесте отсутствует service $service", services.contains(service))
        }
        assertTrue(
            "В манифесте отсутствует receiver LanSyncWidgetProvider",
            receivers.contains("$pkg.LanSyncWidgetProvider"),
        )
        assertTrue(
            "В манифесте отсутствует receiver OemBootReceiver",
            receivers.contains("$pkg.OemBootReceiver"),
        )
        assertTrue(
            "В манифесте отсутствует FileProvider",
            providers.contains("androidx.core.content.FileProvider"),
        )

        val listener =
            serviceInfo(pm, "$pkg.LanNotificationListenerService")
        assertEquals(
            "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE",
            listener.permission,
        )
        assertTrue(listener.exported)
        val autofill = serviceInfo(pm, "$pkg.LanAutofillService")
        assertEquals("android.permission.BIND_AUTOFILL_SERVICE", autofill.permission)
        val quickTile = serviceInfo(pm, "$pkg.LanQuickTileService")
        assertEquals(
            "android.permission.BIND_QUICK_SETTINGS_TILE",
            quickTile.permission,
        )
        val callFgs = serviceInfo(pm, "$pkg.CallForegroundService")
        assertFalse(callFgs.exported)
    }

    @Test
    fun foregroundNotificationPostsAndCancelsThroughContext() {
        val manager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = "lan_sync_v2_test_channel"
        val notificationId = 48801
        val channel =
            NotificationChannel(
                channelId,
                "LAN Sync test",
                NotificationManager.IMPORTANCE_LOW,
            )
        manager.createNotificationChannel(channel)
        assertNotNull(manager.getNotificationChannel(channelId))

        val notification =
            Notification
                .Builder(context, channelId)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("LAN Sync")
                .setContentText("Проверка foreground-уведомления")
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
                .build()
        try {
            manager.notify(notificationId, notification)
        } finally {
            manager.cancel(notificationId)
        }
        // Отмена идемпотентна и не бросает исключений.
        manager.cancel(notificationId)
    }

    @Test
    fun batterySettingsIntentsAreResolvable() {
        val pm = context.packageManager
        val batteryList =
            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        assertNotNull(pm.resolveActivity(batteryList, 0))

        val appDetails =
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${context.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        assertNotNull(pm.resolveActivity(appDetails, 0))

        val requestIgnore =
            Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${context.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        assertTrue(
            pm.resolveActivity(requestIgnore, 0) != null ||
                pm.resolveActivity(batteryList, 0) != null,
        )
    }

    private fun packageInfo(pm: PackageManager): PackageInfo {
        val flags =
            PackageManager.GET_PERMISSIONS or
                PackageManager.GET_SERVICES or
                PackageManager.GET_RECEIVERS or
                PackageManager.GET_PROVIDERS or
                PackageManager.GET_ACTIVITIES
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(context.packageName, flags)
        }
    }

    private fun serviceInfo(
        pm: PackageManager,
        className: String,
    ): android.content.pm.ServiceInfo {
        val component = ComponentName(context.packageName, className)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getServiceInfo(component, PackageManager.ComponentInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.getServiceInfo(component, 0)
        }
    }
}
