package com.lansync.lan_sync

import android.app.job.JobParameters
import android.app.job.JobService
import android.content.Context

/**
 * Периодическая задача MediaStore v2.0 (JobScheduler, >=15 мин, persisted).
 *
 * Нативный job фиксирует время запуска и обновляет статус; тяжёлая обработка
 * MediaStore/индексация выполняется в foreground-сессии приложения (Dart
 * AndroidMediaCollector) — job не запускает второй процесс и не дублирует
 * изоляты. Если приложение активно, MainActivity получает событие через
 * локальный broadcast/ContentObserver.
 */
class MediaV2JobService : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        try {
            val app = applicationContext
            app
                .getSharedPreferences("lan_sync_media_v2", Context.MODE_PRIVATE)
                .edit()
                .putLong("last_run_ms", System.currentTimeMillis())
                .apply()
            val intent =
                android.content
                    .Intent(ACTION_MEDIA_V2_JOB_RUN)
                    .setPackage(app.packageName)
            app.sendBroadcast(intent)
        } catch (_: Exception) {
            // Ошибка фонового job не должна ронять процесс.
        }
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = true

    companion object {
        const val ACTION_MEDIA_V2_JOB_RUN = "com.lansync.lan_sync.MEDIA_V2_JOB_RUN"
    }
}
