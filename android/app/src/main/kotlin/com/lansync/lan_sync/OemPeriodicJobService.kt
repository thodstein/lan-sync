package com.lansync.lan_sync

import android.app.job.JobParameters
import android.app.job.JobService

/**
 * Периодическая фоновая задача OEM-режима (≥15 минут).
 *
 * При каждом запуске фиксирует время выполнения и перепланирует следующее
 * выполнение с сохранёнными параметрами (интервал, зарядка, сеть). Реальной
 * синхронизации здесь нет — задача поддерживает «живой» фон и может быть
 * расширена без изменения контракта расписания.
 */
class OemPeriodicJobService : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        try {
            val app = applicationContext
            OemBackgroundScheduler.markRun(app)
            // JobScheduler автоматически повторяет периодическую задачу, но на
            // агрессивных OEM-прошивках явное перепланирование повышает шансы
            // восстановления после сбоя/выгрузки.
            OemBackgroundScheduler.rescheduleFromPrefs(app)
        } catch (_: Exception) {
            // Задача не должна ронять процесс из-за ошибок планировщика.
        }
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = true
}
