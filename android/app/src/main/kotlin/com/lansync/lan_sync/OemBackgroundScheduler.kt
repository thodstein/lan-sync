package com.lansync.lan_sync

import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings

/**
 * Планировщик OEM-фоновой задачи и навигация по системным настройкам
 * энергосбережения/автозапуска (Xiaomi, Huawei, Samsung, OnePlus, Oppo, Vivo).
 *
 * Периодическая задача выполняется через JobScheduler (минимальный интервал
 * 15 минут) и восстанавливается после перезагрузки в [OemBootReceiver].
 */
object OemBackgroundScheduler {
    const val JOB_ID = 48730
    const val MIN_INTERVAL_MINUTES = 15
    const val MAX_INTERVAL_MINUTES = 1440

    private const val PREFS_NAME = "lan_sync_oem_background"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_INTERVAL_MIN = "intervalMinutes"
    private const val KEY_REQUIRE_CHARGING = "requireCharging"
    private const val KEY_REQUIRE_UNMETERED = "requireUnmetered"
    private const val KEY_REQUIRE_NETWORK = "requireNetwork"
    private const val KEY_LAST_RUN_MS = "lastRunMs"
    private const val KEY_LAST_SCHEDULE_MS = "lastScheduleMs"

    private val brandTokens: Map<String, List<String>> =
        linkedMapOf(
            "xiaomi" to listOf("xiaomi", "redmi", "poco"),
            "huawei" to listOf("huawei", "honor"),
            "samsung" to listOf("samsung"),
            "oneplus" to listOf("oneplus"),
            "oppo" to listOf("oppo", "realme"),
            "vivo" to listOf("vivo", "iqoo"),
        )

    private val autostartComponents: Map<String, List<Pair<String, String>>> =
        mapOf(
            "xiaomi" to
                listOf(
                    "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
                ),
            "huawei" to
                listOf(
                    "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
                    "com.huawei.systemmanager" to "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity",
                ),
            "samsung" to
                listOf(
                    "com.samsung.android.lool" to "com.samsung.android.sm.battery.ui.BatteryActivity",
                    "com.samsung.android.sm_cn" to "com.samsung.android.sm.ui.battery.BatteryActivity",
                ),
            "oneplus" to
                listOf(
                    "com.oneplus.security" to "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity",
                ),
            "oppo" to
                listOf(
                    "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
                    "com.oplus.safecenter" to "com.oplus.safecenter.permission.startup.StartupAppListActivity",
                ),
            "vivo" to
                listOf(
                    "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
                    "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
                ),
        )

    fun schedule(
        context: Context,
        intervalMinutes: Int,
        requireCharging: Boolean,
        requireUnmetered: Boolean,
        requireNetwork: Boolean = false,
    ): Boolean {
        if (intervalMinutes < MIN_INTERVAL_MINUTES || intervalMinutes > MAX_INTERVAL_MINUTES) {
            return false
        }
        val app = context.applicationContext
        val scheduler = app.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return false
        val component = ComponentName(app, OemPeriodicJobService::class.java)
        return try {
            val extras =
                Bundle().apply {
                    putInt("intervalMinutes", intervalMinutes)
                    putBoolean("requireCharging", requireCharging)
                    putBoolean("requireUnmetered", requireUnmetered)
                    putBoolean("requireNetwork", requireNetwork && !requireUnmetered)
                }
            val builder =
                JobInfo
                    .Builder(JOB_ID, component)
                    .setPeriodic(intervalMinutes * 60_000L)
                    .setPersisted(true)
                    .setRequiresCharging(requireCharging)
                    .setTransientExtras(extras)
            when {
                requireUnmetered -> builder.setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
                requireNetwork -> builder.setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                else -> builder.setRequiredNetworkType(JobInfo.NETWORK_TYPE_NONE)
            }
            val result = scheduler.schedule(builder.build())
            if (result == JobScheduler.RESULT_SUCCESS) {
                prefs(app)
                    .edit()
                    .putBoolean(KEY_ENABLED, true)
                    .putInt(KEY_INTERVAL_MIN, intervalMinutes)
                    .putBoolean(KEY_REQUIRE_CHARGING, requireCharging)
                    .putBoolean(KEY_REQUIRE_UNMETERED, requireUnmetered)
                    .putBoolean(KEY_REQUIRE_NETWORK, requireNetwork && !requireUnmetered)
                    .putLong(KEY_LAST_SCHEDULE_MS, System.currentTimeMillis())
                    .apply()
                true
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    fun cancel(context: Context): Boolean {
        val app = context.applicationContext
        return try {
            val scheduler = app.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return false
            scheduler.cancel(JOB_ID)
            prefs(app).edit().putBoolean(KEY_ENABLED, false).apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    fun isScheduled(context: Context): Boolean {
        val app = context.applicationContext
        return try {
            val scheduler = app.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return false
            val component = ComponentName(app, OemPeriodicJobService::class.java)
            scheduler.allPendingJobs.any { job -> job.id == JOB_ID && job.service == component }
        } catch (_: Exception) {
            false
        }
    }

    fun getStatus(context: Context): Map<String, Any?> {
        val app = context.applicationContext
        val prefs = prefs(app)
        return mapOf(
            "scheduled" to isScheduled(app),
            "intervalMinutes" to prefs.getInt(KEY_INTERVAL_MIN, MIN_INTERVAL_MINUTES),
            "requireCharging" to prefs.getBoolean(KEY_REQUIRE_CHARGING, false),
            "requireUnmetered" to prefs.getBoolean(KEY_REQUIRE_UNMETERED, false),
            "requireNetwork" to prefs.getBoolean(KEY_REQUIRE_NETWORK, false),
            "lastRunMs" to prefs.getLong(KEY_LAST_RUN_MS, 0L),
            "lastScheduleMs" to prefs.getLong(KEY_LAST_SCHEDULE_MS, 0L),
            "jobId" to JOB_ID,
        )
    }

    fun markRun(context: Context) {
        try {
            prefs(context.applicationContext)
                .edit()
                .putLong(KEY_LAST_RUN_MS, System.currentTimeMillis())
                .apply()
        } catch (_: Exception) {
        }
    }

    fun rescheduleFromPrefs(context: Context): Boolean {
        val app = context.applicationContext
        val prefs = prefs(app)
        if (!prefs.getBoolean(KEY_ENABLED, false)) return false
        return schedule(
            app,
            prefs.getInt(KEY_INTERVAL_MIN, MIN_INTERVAL_MINUTES),
            prefs.getBoolean(KEY_REQUIRE_CHARGING, false),
            prefs.getBoolean(KEY_REQUIRE_UNMETERED, false),
            prefs.getBoolean(KEY_REQUIRE_NETWORK, false),
        )
    }

    fun resolveBrand(raw: String): String {
        val lower = raw.lowercase()
        for ((brand, tokens) in brandTokens) {
            if (tokens.any { token -> lower.contains(token) }) return brand
        }
        return "generic"
    }

    fun getHints(context: Context): Map<String, Any?> {
        val manufacturer = (Build.MANUFACTURER ?: "").trim()
        val brandRaw = (Build.BRAND ?: "").trim()
        val model = (Build.MODEL ?: "").trim()
        val combined = "$manufacturer $brandRaw".trim()
        val brand = resolveBrand(combined)
        return mapOf(
            "brand" to brand,
            "brandRaw" to brandRaw.ifEmpty { manufacturer },
            "manufacturer" to manufacturer,
            "model" to model,
            "exactAlarmsRecommended" to true,
            "steps" to hintsForBrand(brand),
        )
    }

    private fun hintsForBrand(brand: String): List<Map<String, String>> {
        val step = { id: String, title: String, description: String ->
            mapOf("id" to id, "title" to title, "description" to description)
        }
        val autostart: Map<String, String>
        val battery: Map<String, String>
        when (brand) {
            "xiaomi" -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск",
                        "Настройки → Приложения → Разрешения → Автозапуск → включите LAN Sync (в MIUI/HyperOS: Безопасность → Автозапуск).",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Приложения → LAN Sync → Батарея → Без ограничений (No restrictions).",
                    )
            }
            "huawei" -> {
                autostart =
                    step(
                        "autostart",
                        "Запуск приложений",
                        "Настройки → Батарея → Запуск приложений → LAN Sync → Управлять вручную: включите «Автозапуск», «Дополнительный запуск» и «Работа в фоне».",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Батарея → Запуск приложений → LAN Sync → снимите «Управлять автоматически» и выберите «Не ограничивать».",
                    )
            }
            "samsung" -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск и сон приложений",
                        "Настройки → Обслуживание устройства → Батарея → Ограничения использования: уберите LAN Sync из «Спящих приложений» и добавьте в «Не ограничиваемые».",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Приложения → LAN Sync → Батарея → Без ограничений (Unrestricted).",
                    )
            }
            "oneplus" -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск",
                        "Настройки → Приложения → LAN Sync → Автозапуск (Auto-launch) → включить.",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Батарея → Оптимизация батареи → LAN Sync → Не оптимизировать.",
                    )
            }
            "oppo" -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск",
                        "Настройки → Приложения → LAN Sync → Автозапуск (Auto-launch) → включить.",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Батарея → Оптимизация батареи → LAN Sync → Не оптимизировать (Allow background activity).",
                    )
            }
            "vivo" -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск",
                        "Настройки → Приложения → LAN Sync → Автозапуск (Autostart) → включить; в iManager → Управление фоновой энергией → разрешить LAN Sync.",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Батарея → Высокое энергопотребление в фоне → разрешить LAN Sync.",
                    )
            }
            else -> {
                autostart =
                    step(
                        "autostart",
                        "Автозапуск",
                        "Настройки → Приложения → LAN Sync → Автозапуск (если пункт доступен на вашей прошивке).",
                    )
                battery =
                    step(
                        "battery_unrestricted",
                        "Батарея без ограничений",
                        "Настройки → Приложения → LAN Sync → Батарея → Без ограничений (Unrestricted).",
                    )
            }
        }
        return listOf(
            autostart,
            battery,
            step(
                "recent_apps",
                "Закрепите в недавних",
                "Откройте список недавних приложений, нажмите и удерживайте карточку LAN Sync и выберите закрепление (замок), чтобы система не выгружала приложение.",
            ),
            step(
                "exact_alarms",
                "Точные будильники",
                "Настройки → Приложения → LAN Sync → Будильники и напоминания → Разрешить (если пункт доступен), чтобы фоновые задачи запускались вовремя.",
            ),
        )
    }

    private fun matchingBrands(raw: String): List<String> {
        val lower = raw.lowercase()
        return brandTokens.entries
            .filter { (_, tokens) -> tokens.any { token -> lower.contains(token) } }
            .map { it.key }
    }

    private fun deviceBrandString(context: Context): String {
        val manufacturer = (Build.MANUFACTURER ?: "").trim()
        val brand = (Build.BRAND ?: "").trim()
        return "$manufacturer $brand".trim()
    }

    private fun appDetailsIntent(context: Context): Intent =
        Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${context.packageName}"),
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

    private fun autostartCandidateIntents(context: Context): List<Intent> {
        val app = context.applicationContext
        val intents = mutableListOf<Intent>()
        for (brand in matchingBrands(deviceBrandString(app))) {
            val components = autostartComponents[brand] ?: continue
            for ((pkg, cls) in components) {
                intents.add(
                    Intent().apply {
                        component = ComponentName(pkg, cls)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    },
                )
            }
        }
        return intents
    }

    /** Возвращает Intent автозапуска OEM или запасной экран настроек приложения. */
    fun resolveAutostartIntent(context: Context): Intent {
        val app = context.applicationContext
        for (intent in autostartCandidateIntents(app)) {
            try {
                if (app.packageManager.resolveActivity(intent, 0) != null) {
                    return intent
                }
            } catch (_: Exception) {
            }
        }
        return appDetailsIntent(app)
    }

    fun openAutostartSettings(context: Context): Boolean {
        val app = context.applicationContext
        val candidates = mutableListOf<Intent>()
        candidates.addAll(autostartCandidateIntents(app))
        candidates.add(appDetailsIntent(app))
        for (intent in candidates) {
            try {
                app.startActivity(intent)
                return true
            } catch (_: Exception) {
                // Компонент отсутствует/недоступен на этой прошивке — пробуем следующий.
            }
        }
        try {
            app.startActivity(
                Intent(Settings.ACTION_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                },
            )
            return true
        } catch (_: Exception) {
            return false
        }
    }

    fun openBatteryOptimizationSettings(context: Context): Boolean {
        val app = context.applicationContext
        val candidates =
            listOf(
                Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                },
                appDetailsIntent(app),
                Intent(Settings.ACTION_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                },
            )
        for (intent in candidates) {
            try {
                app.startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    fun requestIgnoreBatteryOptimization(context: Context): Boolean {
        val app = context.applicationContext
        val alreadyIgnoring =
            try {
                val power = app.getSystemService(Context.POWER_SERVICE) as? PowerManager
                power?.isIgnoringBatteryOptimizations(app.packageName) == true
            } catch (_: Exception) {
                false
            }
        if (alreadyIgnoring) return true
        val request =
            Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${app.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        try {
            app.startActivity(request)
            return true
        } catch (_: Exception) {
            // Некоторые прошивки не поддерживают прямой запрос — открываем список.
        }
        return openBatteryOptimizationSettings(app)
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
}
