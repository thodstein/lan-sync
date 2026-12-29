package com.lansync.lan_sync

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager

/**
 * Динамическая launcher-иконка Android через activity-alias
 * (LauncherDefault / LauncherTeal / LauncherDark).
 *
 * Переключение выполняется через PackageManager.setComponentEnabledSetting
 * с флагом DONT_KILL_APP: процесс приложения не убивается, но лаунчер может
 * перерисовать иконку с задержкой или перезапуститься (поведение зависит от
 * прошивки). Включён всегда ровно один алиас.
 */
object LauncherIconManager {
    const val STYLE_CLASSIC = "classic"
    const val STYLE_TEAL = "teal"
    const val STYLE_DARK = "dark"

    val supportedStyles: List<String> = listOf(STYLE_CLASSIC, STYLE_TEAL, STYLE_DARK)

    private val styleAliasSuffixes: Map<String, String> =
        linkedMapOf(
            STYLE_CLASSIC to "LauncherDefault",
            STYLE_TEAL to "LauncherTeal",
            STYLE_DARK to "LauncherDark",
        )

    fun isValidStyle(style: String?): Boolean = style != null && styleAliasSuffixes.containsKey(style)

    /** Возвращает фактически включённый стиль или null, если алиасы отсутствуют. */
    fun getStyle(context: Context): String? {
        return try {
            val pm = context.packageManager
            val components = resolveComponents(context) ?: return null
            var fallback: String? = null
            var activeCount = 0
            for ((style, component) in components) {
                val enabled = isComponentEnabled(pm, component)
                if (!enabled) continue
                activeCount++
                if (style == STYLE_CLASSIC) return STYLE_CLASSIC
                if (fallback == null) fallback = style
            }
            if (activeCount == 0) null else fallback
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Включает выбранный алиас и выключает остальные. Возвращает фактический
     * стиль после переключения или null при ошибке/неподдерживаемом стиле.
     */
    fun setStyle(
        context: Context,
        style: String?,
    ): String? {
        if (!isValidStyle(style)) return null
        val targetStyle = style ?: return null
        return try {
            val pm = context.packageManager
            val components = resolveComponents(context) ?: return null
            val target = components[targetStyle] ?: return null
            // Сначала включаем новый алиас, затем выключаем старые — на экране
            // не должно быть момента без единой иконки запуска.
            pm.setComponentEnabledSetting(
                target,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
            for ((otherStyle, component) in components) {
                if (otherStyle == targetStyle) continue
                pm.setComponentEnabledSetting(
                    component,
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP,
                )
            }
            getStyle(context) ?: targetStyle
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveComponents(context: Context): Map<String, ComponentName>? {
        val pm = context.packageManager
        val result = linkedMapOf<String, ComponentName>()
        for ((style, suffix) in styleAliasSuffixes) {
            val component = ComponentName(context.packageName, "${context.packageName}.$suffix")
            val exists =
                try {
                    pm.getActivityInfo(component, PackageManager.MATCH_DISABLED_COMPONENTS)
                    true
                } catch (_: PackageManager.NameNotFoundException) {
                    false
                } catch (_: Exception) {
                    false
                }
            if (!exists) return null
            result[style] = component
        }
        return result
    }

    private fun isComponentEnabled(
        pm: PackageManager,
        component: ComponentName,
    ): Boolean =
        when (pm.getComponentEnabledSetting(component)) {
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED_USER,
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED_UNTIL_USED,
            -> false
            else -> {
                try {
                    pm.getActivityInfo(component, PackageManager.MATCH_DISABLED_COMPONENTS).enabled
                } catch (_: Exception) {
                    false
                }
            }
        }
}
