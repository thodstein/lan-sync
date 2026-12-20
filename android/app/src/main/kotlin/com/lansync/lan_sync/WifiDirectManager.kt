package com.lansync.lan_sync

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pDevice
import android.net.wifi.p2p.WifiP2pManager
import android.net.wifi.WpsInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

/**
 * Wi-Fi Direct (P2P) без роутера: поиск соседних устройств, подключение по
 * WPS PBC и информация о группе (IP владельца группы = адрес для LAN Sync).
 */
class WifiDirectManager(private val activity: Activity) {
    private val manager: WifiP2pManager? =
        activity.applicationContext.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
    private val channel: WifiP2pManager.Channel? =
        manager?.initialize(activity, Looper.getMainLooper(), null)
    private val handler = Handler(Looper.getMainLooper())
    private var receiverRegistered = false

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            // Приём системных событий P2P; список запрашивается по команде из UI.
        }
    }

    private fun hasPermission(): Boolean {
        val fineLocation = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val nearby = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.NEARBY_WIFI_DEVICES
            ) == PackageManager.PERMISSION_GRANTED
            if (!nearby) {
                return false
            }
        }
        if (!fineLocation) {
            return false
        }
        // На Android 10+ для поиска P2P также требуется включённая геолокация.
        val locationEnabled = try {
            val lm = activity.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                lm?.isLocationEnabled ?: true
            } else {
                @Suppress("DEPRECATION")
                (lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true ||
                    lm?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) == true)
            }
        } catch (_: Exception) {
            true
        }
        return locationEnabled
    }

    private fun ensureReceiver() {
        if (receiverRegistered) {
            return
        }
        try {
            val filter = IntentFilter().apply {
                addAction(WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION)
            }
            ContextCompat.registerReceiver(
                activity,
                receiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            receiverRegistered = true
        } catch (_: Exception) {
            // Ресивер не критичен для разового поиска.
        }
    }

    private fun fail(result: MethodChannel.Result, prefix: String, reason: Int) {
        val detail = when (reason) {
            WifiP2pManager.P2P_UNSUPPORTED -> "Wi-Fi Direct не поддерживается устройством"
            WifiP2pManager.BUSY -> "Wi-Fi Direct занят другим запросом"
            WifiP2pManager.ERROR -> "Внутренняя ошибка Wi-Fi Direct"
            WifiP2pManager.NO_SERVICE_REQUESTS -> "Приложение не зарегистрировало запросы"
            else -> "код ошибки $reason"
        }
        result.error("WIFI_P2P_ERROR", "$prefix: $detail", null)
    }

    fun discover(result: MethodChannel.Result, timeoutSeconds: Int) {
        val p2p = manager
        val ch = channel
        if (p2p == null || ch == null) {
            result.error("WIFI_P2P_UNSUPPORTED", "Wi-Fi Direct недоступен на устройстве", null)
            return
        }
        if (!hasPermission()) {
            result.error(
                "PERMISSION_REQUIRED",
                "Разрешите «Устройства рядом» (Android 13+) и «Местоположение», а также включите геолокацию для поиска Wi-Fi Direct.",
                null
            )
            return
        }
        ensureReceiver()
        try {
            p2p.discoverPeers(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    val delayMs = timeoutSeconds.coerceIn(2, 30) * 1000L
                    handler.postDelayed({ requestPeers(result) }, delayMs)
                }

                override fun onFailure(reason: Int) {
                    fail(result, "Не удалось запустить поиск Wi-Fi Direct", reason)
                }
            })
        } catch (error: SecurityException) {
            result.error("PERMISSION_REQUIRED", "Нет разрешения для Wi-Fi Direct: ${error.message}", null)
        } catch (error: Exception) {
            result.error("WIFI_P2P_ERROR", "Ошибка Wi-Fi Direct: ${error.message}", null)
        }
    }

    fun requestPeers(result: MethodChannel.Result) {
        val p2p = manager
        val ch = channel
        if (p2p == null || ch == null) {
            result.success(emptyList<Map<String, Any>>())
            return
        }
        try {
            p2p.requestPeers(ch) { peers ->
                val list = peers?.deviceList?.map { device ->
                    mapOf(
                        "name" to (device.deviceName?.takeIf { it.isNotBlank() } ?: device.deviceAddress),
                        "address" to device.deviceAddress,
                        "status" to device.status
                    )
                } ?: emptyList()
                result.success(list)
            }
        } catch (error: SecurityException) {
            result.error("PERMISSION_REQUIRED", "Нет разрешения для Wi-Fi Direct: ${error.message}", null)
        } catch (error: Exception) {
            result.error("WIFI_P2P_ERROR", "Не удалось получить список устройств: ${error.message}", null)
        }
    }

    fun connect(address: String, result: MethodChannel.Result) {
        val p2p = manager
        val ch = channel
        if (p2p == null || ch == null) {
            result.error("WIFI_P2P_UNSUPPORTED", "Wi-Fi Direct недоступен на устройстве", null)
            return
        }
        if (address.isBlank()) {
            result.error("INVALID_ARGUMENT", "Не передан адрес устройства", null)
            return
        }
        try {
            val config = WifiP2pConfig().apply {
                deviceAddress = address
                wps.setup = WpsInfo.PBC
                groupOwnerIntent = 0
            }
            p2p.connect(ch, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    result.success(true)
                }

                override fun onFailure(reason: Int) {
                    fail(result, "Не удалось подключиться", reason)
                }
            })
        } catch (error: SecurityException) {
            result.error("PERMISSION_REQUIRED", "Нет разрешения для Wi-Fi Direct: ${error.message}", null)
        } catch (error: Exception) {
            result.error("WIFI_P2P_ERROR", "Ошибка подключения: ${error.message}", null)
        }
    }

    fun disconnect(result: MethodChannel.Result) {
        val p2p = manager
        val ch = channel
        if (p2p == null || ch == null) {
            result.success(true)
            return
        }
        try {
            p2p.removeGroup(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    result.success(true)
                }

                override fun onFailure(reason: Int) {
                    if (reason == WifiP2pManager.BUSY) {
                        result.success(true)
                    } else {
                        fail(result, "Не удалось разорвать P2P-соединение", reason)
                    }
                }
            })
        } catch (error: Exception) {
            result.error("WIFI_P2P_ERROR", "Ошибка отключения: ${error.message}", null)
        }
    }

    fun connectionInfo(result: MethodChannel.Result) {
        val p2p = manager
        val ch = channel
        if (p2p == null || ch == null) {
            result.success(mapOf("connected" to false))
            return
        }
        try {
            p2p.requestConnectionInfo(ch) { info ->
                if (info == null || !info.groupFormed) {
                    result.success(mapOf("connected" to false))
                    return@requestConnectionInfo
                }
                val ownerAddress = info.groupOwnerAddress?.hostAddress ?: ""
                p2p.requestGroupInfo(ch) { group ->
                    val clients = group?.clientList?.map { client: WifiP2pDevice ->
                        client.deviceName?.takeIf { it.isNotBlank() } ?: client.deviceAddress
                    } ?: emptyList()
                    result.success(
                        mapOf(
                            "connected" to true,
                            "isGroupOwner" to info.isGroupOwner,
                            "groupOwnerAddress" to ownerAddress,
                            "networkName" to (group?.networkName ?: ""),
                            "clients" to clients
                        )
                    )
                }
            }
        } catch (error: SecurityException) {
            result.error("PERMISSION_REQUIRED", "Нет разрешения для Wi-Fi Direct: ${error.message}", null)
        } catch (error: Exception) {
            result.error("WIFI_P2P_ERROR", "Не удалось получить состояние группы: ${error.message}", null)
        }
    }

    fun dispose() {
        if (receiverRegistered) {
            try {
                activity.unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            receiverRegistered = false
        }
        try {
            channel?.close()
        } catch (_: Exception) {
        }
    }
}
