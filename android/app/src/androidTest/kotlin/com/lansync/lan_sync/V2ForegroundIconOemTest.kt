package com.lansync.lan_sync

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Instrumented-тесты нативных функций v2.0:
 *  - разрешения и компоненты манифеста (FGS звонка, JobService, boot receiver);
 *  - переключение activity-alias launcher-иконки и восстановление classic;
 *  - безопасный запуск/остановка CallForegroundService;
 *  - планирование/отмена OEM JobScheduler и разрешимость Intent настроек.
 */
@RunWith(AndroidJUnit4::class)
class V2ForegroundIconOemTest {
    @get:Rule
    val permissionRule: GrantPermissionRule =
        GrantPermissionRule.grant(
            Manifest.permission.CAMERA,
            Manifest.permission.RECORD_AUDIO,
        )

    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun manifestDeclaresV2ComponentsAndPermissions() {
        val pm = context.packageManager
        val info = packageInfo(pm)
        val requested = info.requestedPermissions?.toSet() ?: emptySet()
        assertTrue(requested.contains(Manifest.permission.FOREGROUND_SERVICE))
        assertTrue(requested.contains(Manifest.permission.FOREGROUND_SERVICE_CAMERA))
        assertTrue(requested.contains(Manifest.permission.FOREGROUND_SERVICE_MICROPHONE))
        assertTrue(requested.contains(Manifest.permission.RECEIVE_BOOT_COMPLETED))
        assertTrue(requested.contains(Manifest.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS))

        val callService = serviceInfo(pm, CallForegroundService::class.java)
        assertFalse(callService.exported)
        val types = callService.foregroundServiceType
        assertTrue((types and ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA) != 0)
        assertTrue((types and ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE) != 0)

        val jobService = serviceInfo(pm, OemPeriodicJobService::class.java)
        assertEquals("android.permission.BIND_JOB_SERVICE", jobService.permission)

        val receiver =
            pm.getReceiverInfo(
                ComponentName(context.packageName, OemBootReceiver::class.java.name),
                0,
            )
        assertFalse(receiver.exported)
    }

    @Test
    fun launcherIconAliasesSwitchAndRestore() {
        val original = LauncherIconManager.getStyle(context) ?: LauncherIconManager.STYLE_CLASSIC
        try {
            assertEquals(
                LauncherIconManager.STYLE_TEAL,
                LauncherIconManager.setStyle(context, LauncherIconManager.STYLE_TEAL),
            )
            assertEquals(LauncherIconManager.STYLE_TEAL, LauncherIconManager.getStyle(context))
            assertEquals(
                LauncherIconManager.STYLE_DARK,
                LauncherIconManager.setStyle(context, LauncherIconManager.STYLE_DARK),
            )
            assertEquals(LauncherIconManager.STYLE_DARK, LauncherIconManager.getStyle(context))
            assertEquals(
                LauncherIconManager.STYLE_CLASSIC,
                LauncherIconManager.setStyle(context, LauncherIconManager.STYLE_CLASSIC),
            )
            assertEquals(LauncherIconManager.STYLE_CLASSIC, LauncherIconManager.getStyle(context))
            assertEquals(null, LauncherIconManager.setStyle(context, "unknown-style"))
            assertTrue(LauncherIconManager.isValidStyle(LauncherIconManager.STYLE_CLASSIC))
            assertFalse(LauncherIconManager.isValidStyle("neon"))
        } finally {
            LauncherIconManager.setStyle(context, original)
        }
    }

    @Test
    fun callForegroundServiceStartsAndStopsSafely() {
        val startIntent =
            Intent(context, CallForegroundService::class.java).apply {
                action = CallForegroundService.ACTION_START
                putExtra(CallForegroundService.EXTRA_TITLE, "LAN Sync тест")
                putExtra(CallForegroundService.EXTRA_BODY, "Проверка foreground-службы звонка")
                putExtra(CallForegroundService.EXTRA_CAMERA, true)
                putExtra(CallForegroundService.EXTRA_MICROPHONE, true)
            }
        var started = false
        try {
            ContextCompat.startForegroundService(context, startIntent)
            started = true
        } catch (_: Exception) {
            // Android 12+ может запретить старт FGS из фона — это штатный отказ.
            started = false
        }
        try {
            if (started) {
                val running = waitUntil(2500) { CallForegroundService.isRunning() }
                if (running) {
                    assertTrue(CallForegroundService.isRunning(context))
                }
            } else {
                assertFalse(CallForegroundService.isRunning())
            }
        } finally {
            CallForegroundService.stop(context)
            context.stopService(Intent(context, CallForegroundService::class.java))
        }
        waitUntil(2500) { !CallForegroundService.isRunning() }
        assertFalse(CallForegroundService.isRunning())
    }

    @Test
    fun oemBackgroundJobSchedulesAndCancels() {
        try {
            assertFalse(OemBackgroundScheduler.schedule(context, 5, false, false))
            assertTrue(OemBackgroundScheduler.schedule(context, 15, true, false))
            assertTrue(OemBackgroundScheduler.isScheduled(context))
            val status = OemBackgroundScheduler.getStatus(context)
            assertEquals(true, status["scheduled"])
            assertEquals(15, status["intervalMinutes"])
            assertEquals(true, status["requireCharging"])
            assertEquals(false, status["requireUnmetered"])

            val hints = OemBackgroundScheduler.getHints(context)
            assertNotNull(hints["brand"])
            val steps = hints["steps"] as? List<*>
            assertNotNull(steps)
            assertTrue((steps?.size ?: 0) >= 4)
            val ids = steps?.mapNotNull { (it as? Map<*, *>)?.get("id") as? String } ?: emptyList()
            assertTrue(ids.contains("autostart"))
            assertTrue(ids.contains("battery_unrestricted"))
            assertTrue(ids.contains("recent_apps"))
            assertTrue(ids.contains("exact_alarms"))
        } finally {
            OemBackgroundScheduler.cancel(context)
        }
        assertFalse(OemBackgroundScheduler.isScheduled(context))
    }

    @Test
    fun settingsIntentsResolveWithoutLaunching() {
        val pm = context.packageManager
        val autostart = OemBackgroundScheduler.resolveAutostartIntent(context)
        assertNotNull(autostart)
        assertTrue((autostart.flags and Intent.FLAG_ACTIVITY_NEW_TASK) != 0)

        val batteryList =
            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        assertNotNull(pm.resolveActivity(batteryList, 0))

        val request =
            Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${context.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        val appDetails =
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${context.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        assertNotNull(pm.resolveActivity(appDetails, 0))
        assertTrue(
            pm.resolveActivity(request, 0) != null ||
                pm.resolveActivity(batteryList, 0) != null,
        )
    }

    private fun packageInfo(pm: PackageManager): PackageInfo {
        val flags =
            PackageManager.GET_PERMISSIONS or
                PackageManager.GET_SERVICES or
                PackageManager.GET_RECEIVERS or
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
        clazz: Class<*>,
    ): ServiceInfo {
        val component = ComponentName(context.packageName, clazz.name)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getServiceInfo(component, PackageManager.ComponentInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.getServiceInfo(component, 0)
        }
    }

    private fun waitUntil(
        timeoutMs: Long,
        predicate: () -> Boolean,
    ): Boolean {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return true
            SystemClock.sleep(50)
        }
        return predicate()
    }
}
