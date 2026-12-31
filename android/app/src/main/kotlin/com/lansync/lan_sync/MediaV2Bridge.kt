package com.lansync.lan_sync

import android.Manifest
import android.app.Activity
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * Нативный мост MediaStore для Offline-First коллектора LAN Sync v2.0.
 *
 * Канал `lan_sync/media_v2`:
 *  - checkMediaPermissions / requestMediaPermissions;
 *  - queryMedia (курсор по DATE_MODIFIED и _ID, лимит, частичный доступ Android 14+);
 *  - readMediaBytes (лимит maxBytes, без загрузки лишнего в память);
 *  - schedulePeriodicWork / cancelPeriodicWork (JobScheduler, >=15 мин, persisted).
 * EventChannel `lan_sync/media_v2/events` получает события ContentObserver.
 */
class MediaV2Bridge(
    private val activity: Activity,
) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var eventSink: EventChannel.EventSink? = null
    private var observer: ContentObserver? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    companion object {
        const val METHOD_CHANNEL = "lan_sync/media_v2"
        const val EVENT_CHANNEL = "lan_sync/media_v2/events"
        private const val PREFS = "lan_sync_media_v2"
        private const val KEY_LAST_RUN_MS = "last_run_ms"
        private const val KEY_SCHEDULED = "scheduled"
        private const val KEY_INTERVAL = "interval_minutes"
        private const val KEY_CHARGING = "requires_charging"
        private const val KEY_UNMETERED = "requires_unmetered"
        private const val KEY_UNIQUE_NAME = "unique_name"
        private const val REQUEST_CODE = 48723
        private const val JOB_ID_BASE = 48730
        private val IMAGE_URI: Uri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        private val VIDEO_URI: Uri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI

        private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "checkMediaPermissions" -> result.success(permissionMap())
            "requestMediaPermissions" ->
                requestPermissions(
                    images = call.argument<Boolean>("images") ?: true,
                    video = call.argument<Boolean>("video") ?: true,
                    result = result,
                )
            "queryMedia" -> queryMedia(call, result)
            "readMediaBytes" -> readMediaBytes(call, result)
            "schedulePeriodicWork" -> schedulePeriodicWork(call, result)
            "cancelPeriodicWork" -> cancelPeriodicWork(call, result)
            "getMediaCollectorStatus" -> result.success(collectorStatus())
            else -> result.notImplemented()
        }
    }

    override fun onListen(
        arguments: Any?,
        events: EventChannel.EventSink?,
    ) {
        eventSink = events
        registerObserver()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        unregisterObserver()
    }

    fun dispose() {
        unregisterObserver()
        eventSink = null
        pendingPermissionResult = null
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) {
            return false
        }
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        pending?.success(permissionMap())
        return true
    }

    private fun permissionMap(): Map<String, Boolean> {
        val images =
            granted(Manifest.permission.READ_MEDIA_IMAGES) ||
                (
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU &&
                        granted(Manifest.permission.READ_EXTERNAL_STORAGE)
                )
        val video =
            granted(Manifest.permission.READ_MEDIA_VIDEO) ||
                (
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU &&
                        granted(Manifest.permission.READ_EXTERNAL_STORAGE)
                )
        val visualSelected =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        return mapOf(
            "images" to images,
            "video" to video,
            "visualUserSelected" to visualSelected,
        )
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(activity, permission) == PackageManager.PERMISSION_GRANTED

    private fun requestPermissions(
        images: Boolean,
        video: Boolean,
        result: MethodChannel.Result,
    ) {
        val current = permissionMap()
        val needImages = images && current["images"] != true
        val needVideo = video && current["video"] != true
        if (!needImages && !needVideo) {
            result.success(current)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("BUSY", "Запрос разрешений уже выполняется", null)
            return
        }
        val permissions = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (needImages) permissions.add(Manifest.permission.READ_MEDIA_IMAGES)
            if (needVideo) permissions.add(Manifest.permission.READ_MEDIA_VIDEO)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                permissions.add(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            }
        } else {
            permissions.add(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            activity,
            permissions.distinct().toTypedArray(),
            REQUEST_CODE,
        )
    }

    private fun queryMedia(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val collection = call.argument<String>("collection") ?: "images"
        val modifiedAfterMs = call.argument<Number>("modifiedAfterMs")?.toLong()
        val afterId = call.argument<String>("afterId")
        val limit = (call.argument<Int>("limit") ?: 200).coerceIn(1, 1000)
        val isVideo = collection == "video"
        val uri = if (isVideo) VIDEO_URI else IMAGE_URI
        val projection =
            arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.RELATIVE_PATH,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_ADDED,
                MediaStore.MediaColumns.WIDTH,
                MediaStore.MediaColumns.HEIGHT,
            )
        var selection: String? = null
        val selectionArgs: Array<String>?
        if (modifiedAfterMs != null && modifiedAfterMs > 0) {
            val seconds = (modifiedAfterMs / 1000L).toString()
            selection =
                if (afterId != null) {
                    "(DATE_MODIFIED > ? OR (DATE_MODIFIED = ? AND CAST(_ID AS TEXT) > ?))"
                } else {
                    "DATE_MODIFIED >= ?"
                }
            selectionArgs =
                if (afterId != null) {
                    arrayOf(seconds, seconds, afterId)
                } else {
                    arrayOf(seconds)
                }
        } else {
            selectionArgs = null
        }
        val sortOrder =
            "${MediaStore.MediaColumns.DATE_MODIFIED} ASC, " +
                "CAST(${MediaStore.MediaColumns._ID} AS TEXT) ASC"
        val items = ArrayList<Map<String, Any?>>()
        try {
            activity.contentResolver
                .query(
                    uri,
                    projection,
                    selection,
                    selectionArgs,
                    sortOrder,
                )?.use { cursor ->
                    val idIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                    val nameIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                    val relIdx = cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                    val mimeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
                    val sizeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    val modifiedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                    val addedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
                    val widthIdx = cursor.getColumnIndex(MediaStore.MediaColumns.WIDTH)
                    val heightIdx = cursor.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
                    while (cursor.moveToNext() && items.size < limit) {
                        val id = cursor.getLong(idIdx)
                        val relativePath = if (relIdx >= 0) cursor.getString(relIdx) ?: "" else ""
                        val modifiedSec = if (modifiedIdx >= 0) cursor.getLong(modifiedIdx) else 0L
                        val addedSec = if (addedIdx >= 0) cursor.getLong(addedIdx) else 0L
                        val map = HashMap<String, Any?>()
                        map["id"] = id.toString()
                        map["collection"] = collection
                        map["uri"] = ContentUris.withAppendedId(uri, id).toString()
                        map["displayName"] = if (nameIdx >= 0) cursor.getString(nameIdx) ?: "" else ""
                        map["relativePath"] = relativePath
                        map["mimeType"] = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
                        map["sizeBytes"] = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                        map["dateModifiedMs"] = modifiedSec * 1000L
                        map["dateAddedMs"] = addedSec * 1000L
                        if (widthIdx >= 0 && !cursor.isNull(widthIdx)) {
                            map["width"] = cursor.getInt(widthIdx)
                        }
                        if (heightIdx >= 0 && !cursor.isNull(heightIdx)) {
                            map["height"] = cursor.getInt(heightIdx)
                        }
                        map["isScreenshotHint"] =
                            relativePath.lowercase().contains("screenshot") ||
                            relativePath.lowercase().contains("скриншот")
                        map["exifDocumentHint"] = false
                        items.add(map)
                    }
                }
            result.success(items)
        } catch (error: SecurityException) {
            result.error("PERMISSION_DENIED", "Нет доступа к MediaStore", null)
        } catch (error: Exception) {
            result.error("QUERY_FAILED", error.message ?: "Ошибка запроса MediaStore", null)
        }
    }

    private fun readMediaBytes(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val uriString = call.argument<String>("uri") ?: ""
        val maxBytes =
            (call.argument<Number>("maxBytes")?.toLong() ?: (32L * 1024L * 1024L))
                .coerceIn(1L, 512L * 1024L * 1024L)
        if (uriString.isBlank()) {
            result.error("INVALID_ARGUMENT", "Пустой URI", null)
            return
        }
        try {
            val uri = Uri.parse(uriString)
            activity.contentResolver.openInputStream(uri)?.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    total += read
                    if (total > maxBytes) {
                        result.error("TOO_LARGE", "Файл превышает лимит $maxBytes байт", null)
                        return
                    }
                    output.write(buffer, 0, read)
                }
                result.success(output.toByteArray())
            } ?: result.error("NOT_FOUND", "Не удалось открыть файл", null)
        } catch (error: SecurityException) {
            result.error("PERMISSION_DENIED", "Нет доступа к файлу", null)
        } catch (error: Exception) {
            result.error("READ_FAILED", error.message ?: "Ошибка чтения файла", null)
        }
    }

    private fun schedulePeriodicWork(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val interval = (call.argument<Int>("intervalMinutes") ?: 30).coerceIn(15, 7 * 24 * 60)
            val charging = call.argument<Boolean>("requiresCharging") ?: true
            val unmetered = call.argument<Boolean>("requiresUnmetered") ?: true
            val uniqueName = call.argument<String>("uniqueName") ?: "lan_sync_media_v2_collector"
            val context = activity.applicationContext
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            val component = ComponentName(context, MediaV2JobService::class.java)
            val extras =
                PersistableBundle().apply {
                    putString(KEY_UNIQUE_NAME, uniqueName)
                    putInt(KEY_INTERVAL, interval)
                    putBoolean(KEY_CHARGING, charging)
                    putBoolean(KEY_UNMETERED, unmetered)
                }
            val builder =
                JobInfo
                    .Builder(JOB_ID_BASE, component)
                    .setPeriodic(interval * 60L * 1000L)
                    .setPersisted(true)
                    .setRequiresCharging(charging)
                    .setExtras(extras)
            if (unmetered) {
                builder.setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
            } else {
                builder.setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            }
            val code = scheduler.schedule(builder.build())
            if (code <= 0) {
                result.error("SCHEDULE_FAILED", "JobScheduler вернул код $code", null)
                return
            }
            prefs(context)
                .edit()
                .putBoolean(KEY_SCHEDULED, true)
                .putInt(KEY_INTERVAL, interval)
                .putBoolean(KEY_CHARGING, charging)
                .putBoolean(KEY_UNMETERED, unmetered)
                .putString(KEY_UNIQUE_NAME, uniqueName)
                .apply()
            result.success(null)
        } catch (error: Exception) {
            result.error("SCHEDULE_FAILED", error.message ?: "Ошибка планирования", null)
        }
    }

    private fun cancelPeriodicWork(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            val context = activity.applicationContext
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            scheduler.cancel(JOB_ID_BASE)
            prefs(context).edit().putBoolean(KEY_SCHEDULED, false).apply()
            result.success(null)
        } catch (error: Exception) {
            result.error("CANCEL_FAILED", error.message ?: "Ошибка отмены", null)
        }
    }

    private fun collectorStatus(): Map<String, Any?> {
        val p = prefs(activity)
        return mapOf(
            "scheduled" to p.getBoolean(KEY_SCHEDULED, false),
            "intervalMinutes" to p.getInt(KEY_INTERVAL, 30),
            "requiresCharging" to p.getBoolean(KEY_CHARGING, true),
            "requiresUnmetered" to p.getBoolean(KEY_UNMETERED, true),
            "lastRunMs" to p.getLong(KEY_LAST_RUN_MS, 0L),
            "uniqueName" to p.getString(KEY_UNIQUE_NAME, "lan_sync_media_v2_collector"),
        )
    }

    private fun registerObserver() {
        if (observer != null) return
        val contentObserver =
            object : ContentObserver(mainHandler) {
                override fun onChange(
                    selfChange: Boolean,
                    uri: Uri?,
                ) {
                    super.onChange(selfChange, uri)
                    val collection =
                        if (uri?.toString()?.contains("video", ignoreCase = true) == true) {
                            "video"
                        } else {
                            "images"
                        }
                    mainHandler.post {
                        try {
                            eventSink?.success(
                                mapOf(
                                    "collection" to collection,
                                    "timestampMs" to System.currentTimeMillis(),
                                ),
                            )
                        } catch (_: Exception) {
                            // Поток событий мог быть закрыт при отмене подписки.
                        }
                    }
                }
            }
        try {
            activity.contentResolver.registerContentObserver(IMAGE_URI, true, contentObserver)
            activity.contentResolver.registerContentObserver(VIDEO_URI, true, contentObserver)
            observer = contentObserver
        } catch (_: SecurityException) {
            observer = null
        }
    }

    private fun unregisterObserver() {
        val current = observer
        observer = null
        if (current != null) {
            try {
                activity.contentResolver.unregisterContentObserver(current)
            } catch (_: Exception) {
                // Наблюдатель уже мог быть снят системой.
            }
        }
    }
}
