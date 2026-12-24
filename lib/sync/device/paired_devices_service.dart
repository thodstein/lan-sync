/// Сервис сопряжённых устройств «Мои устройства 2.0»: вычисляет deviceId из
/// публичного ключа Ed25519, объединяет записи БД с активными E2EE-соединениями,
/// переименовывает и отвязывает устройства (с отзывом доступа и записью в
/// журнал), запрашивает статус и отправляет команду «Найти устройство».
library;

import 'dart:convert';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import 'device_control_service.dart';

const Object _unset = Object();

/// Внутренняя запись кэша статусов устройств из KV.
class _CachedDeviceStatus {
  const _CachedDeviceStatus({required this.status, required this.savedAt});

  final DeviceStatus status;
  final DateTime savedAt;
}

/// Публичная запись кэша статусов устройств (для дашборда и других экранов).
class DeviceStatusCacheEntry {
  const DeviceStatusCacheEntry({required this.status, required this.savedAt});

  final DeviceStatus status;
  final DateTime savedAt;
}

/// Представление сопряжённого устройства для UI-хаба «Мои устройства».
class PairedDeviceView {
  const PairedDeviceView({
    required this.device,
    required this.deviceId,
    required this.online,
    this.remoteStatus,
    this.cachedStatus,
    this.cachedStatusAt,
  });

  /// Запись из таблицы `PairedDevices`.
  final PairedDevice device;

  /// Идентификатор устройства (hex из ключа Ed25519); `''`, если ключ повреждён.
  final String deviceId;

  /// Есть ли активное E2EE-соединение с этим устройством.
  final bool online;

  /// Последний полученный удалённый статус (может быть `null`).
  final DeviceStatus? remoteStatus;

  /// Последний сохранённый в KV статус устройства (кэш между запусками).
  final DeviceStatus? cachedStatus;

  /// Момент сохранения кэша статуса (UTC); `null`, если кэша нет.
  final DateTime? cachedStatusAt;

  /// Можно ли выполнять сетевые действия с устройством.
  bool get hasValidId => deviceId.isNotEmpty;

  PairedDeviceView copyWith({
    PairedDevice? device,
    String? deviceId,
    bool? online,
    Object? remoteStatus = _unset,
    Object? cachedStatus = _unset,
    Object? cachedStatusAt = _unset,
  }) {
    return PairedDeviceView(
      device: device ?? this.device,
      deviceId: deviceId ?? this.deviceId,
      online: online ?? this.online,
      remoteStatus: identical(remoteStatus, _unset)
          ? this.remoteStatus
          : remoteStatus as DeviceStatus?,
      cachedStatus: identical(cachedStatus, _unset)
          ? this.cachedStatus
          : cachedStatus as DeviceStatus?,
      cachedStatusAt: identical(cachedStatusAt, _unset)
          ? this.cachedStatusAt
          : cachedStatusAt as DateTime?,
    );
  }
}

/// Сервис над [AppDatabase] и [DeviceControlService] без зависимостей от UI.
///
/// Активные соединения и отключение передаются колбэками, чтобы не связывать
/// сервис с движком синхронизации напрямую и упростить тестирование.
class PairedDevicesService {
  PairedDevicesService({
    required this.db,
    Future<List<String>> Function()? activePeerIdsProvider,
    Future<void> Function(String deviceId)? disconnectDevice,
    this.deviceControl,
    DateTime Function()? clock,
  }) : _activePeerIdsProvider = activePeerIdsProvider,
       _disconnectDevice = disconnectDevice,
       _clock = clock ?? DateTime.now;

  /// Максимально допустимая длина имени устройства.
  static const int maxNameLength = 80;

  /// Максимальное число устройств в кэше статусов.
  static const int maxCachedStatuses = 100;

  /// Контейнер локальной БД.
  final AppDatabase db;

  /// Контроллер статуса/команды «Найти устройство» (может отсутствовать).
  final DeviceControlService? deviceControl;

  final Future<List<String>> Function()? _activePeerIdsProvider;
  final Future<void> Function(String deviceId)? _disconnectDevice;
  final DateTime Function() _clock;

  /// Вычисляет deviceId из публичного ключа Ed25519 записи.
  ///
  /// Возвращает `''`, если ключ пустой, повреждён (не base64) или не является
  /// 32-байтовым публичным ключом Ed25519.
  Future<String> deviceIdFor(PairedDevice device) async {
    final raw = device.publicKey.trim();
    if (raw.isEmpty) {
      return '';
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length != 32) {
        return '';
      }
      return CryptoService.deviceIdFromPublicKey(bytes);
    } catch (_) {
      return '';
    }
  }

  /// Загружает сопряжённые устройства с признаком [PairedDeviceView.online].
  ///
  /// [activePeerIds] — идентификаторы устройств с активным E2EE-соединением.
  /// Если набор не передан, используется [_activePeerIdsProvider]; ошибки
  /// провайдера трактуются как отсутствие соединений. Повреждённые ключи не
  /// роняют список: у таких записей `deviceId == ''` и `online == false`.
  Future<List<PairedDeviceView>> listDevices({
    Set<String>? activePeerIds,
  }) async {
    final rows = await db.getPairedDevices();
    Set<String> active;
    if (activePeerIds != null) {
      active = activePeerIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toSet();
    } else {
      active = const <String>{};
      final provider = _activePeerIdsProvider;
      if (provider != null) {
        try {
          final ids = await provider();
          active = ids
              .map((id) => id.trim())
              .where((id) => id.isNotEmpty)
              .toSet();
        } catch (_) {
          active = const <String>{};
        }
      }
    }
    final deviceIds = await Future.wait(rows.map(deviceIdFor));
    final statusCache = await _readStatusCache();
    final views = <PairedDeviceView>[];
    for (var i = 0; i < rows.length; i++) {
      final deviceId = deviceIds[i];
      final cached = deviceId.isEmpty ? null : statusCache[deviceId];
      views.add(
        PairedDeviceView(
          device: rows[i],
          deviceId: deviceId,
          online: deviceId.isNotEmpty && active.contains(deviceId),
          cachedStatus: cached?.status,
          cachedStatusAt: cached?.savedAt,
        ),
      );
    }
    return views;
  }

  /// Безопасно разбирает JSON-кэш статусов устройств из KV.
  ///
  /// Битый JSON, неверные типы и повреждённые записи игнорируются без
  /// исключений. Формат: `{peerId: {"status": {...}, "savedAt": ms | "ms"}}`.
  static Map<String, DeviceStatusCacheEntry> parseStatusCache(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const <String, DeviceStatusCacheEntry>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const <String, DeviceStatusCacheEntry>{};
      }
      final result = <String, DeviceStatusCacheEntry>{};
      for (final entry in decoded.entries) {
        final peerId = '${entry.key}'.trim();
        if (peerId.isEmpty) {
          continue;
        }
        final value = entry.value;
        if (value is! Map) {
          continue;
        }
        final rawStatus = value['status'];
        if (rawStatus is! Map || rawStatus.isEmpty) {
          continue;
        }
        final rawSavedAt = value['savedAt'];
        int? savedAtMs;
        if (rawSavedAt is num) {
          savedAtMs = rawSavedAt.toInt();
        } else if (rawSavedAt is String) {
          savedAtMs = int.tryParse(rawSavedAt.trim());
        }
        if (savedAtMs == null) {
          continue;
        }
        try {
          final status = DeviceStatus.fromJson(
            Map<String, dynamic>.from(rawStatus),
          );
          result[peerId] = DeviceStatusCacheEntry(
            status: status,
            savedAt: DateTime.fromMillisecondsSinceEpoch(
              savedAtMs,
              isUtc: true,
            ),
          );
        } catch (_) {
          // Повреждённая запись пропускается.
        }
      }
      return result;
    } catch (_) {
      return const <String, DeviceStatusCacheEntry>{};
    }
  }

  /// Читает кэш статусов из KV.
  ///
  /// Битый JSON и повреждённые записи игнорируются без исключений.
  Future<Map<String, _CachedDeviceStatus>> _readStatusCache() async {
    try {
      final raw = await db.getKv(KvKeys.deviceStatusCache);
      final parsed = parseStatusCache(raw);
      return <String, _CachedDeviceStatus>{
        for (final entry in parsed.entries)
          entry.key: _CachedDeviceStatus(
            status: entry.value.status,
            savedAt: entry.value.savedAt,
          ),
      };
    } catch (_) {
      return const <String, _CachedDeviceStatus>{};
    }
  }

  Map<String, dynamic> _encodeStatusCache(
    Map<String, _CachedDeviceStatus> cache,
  ) {
    return <String, dynamic>{
      for (final entry in cache.entries)
        entry.key: <String, dynamic>{
          'status': entry.value.status.toJson(),
          'savedAt': entry.value.savedAt.toUtc().millisecondsSinceEpoch,
        },
    };
  }

  /// Сохраняет последний статус устройства в KV-кэш.
  ///
  /// Кэш мержится с существующими записями и ограничивается
  /// [maxCachedStatuses] устройствами (самые старые удаляются). Ошибки
  /// сохранения не пробрасываются.
  Future<void> cacheStatus(String peerId, DeviceStatus status) async {
    final id = peerId.trim();
    if (id.isEmpty) {
      return;
    }
    try {
      final cache = Map<String, _CachedDeviceStatus>.from(
        await _readStatusCache(),
      );
      cache[id] = _CachedDeviceStatus(
        status: status,
        savedAt: _clock().toUtc(),
      );
      if (cache.length > maxCachedStatuses) {
        final ordered = cache.entries.toList(growable: false)
          ..sort((a, b) => a.value.savedAt.compareTo(b.value.savedAt));
        final excess = cache.length - maxCachedStatuses;
        for (var i = 0; i < excess; i++) {
          cache.remove(ordered[i].key);
        }
      }
      await db.setKv(
        KvKeys.deviceStatusCache,
        jsonEncode(_encodeStatusCache(cache)),
      );
    } catch (_) {
      // Ошибка кэширования не должна ломать основной сценарий.
    }
  }

  /// Возвращает последний сохранённый статус устройства из KV-кэша.
  Future<DeviceStatus?> cachedStatusFor(String peerId) async {
    final id = peerId.trim();
    if (id.isEmpty) {
      return null;
    }
    final cache = await _readStatusCache();
    return cache[id]?.status;
  }

  /// Очищает кэш статусов устройств в KV.
  Future<void> clearStatusCache() async {
    try {
      await db.removeKv(KvKeys.deviceStatusCache);
    } catch (_) {
      // Некритично: кэш будет перезаписан при следующем сохранении.
    }
  }

  /// Переименовывает устройство.
  ///
  /// Имя обрезается по краям; пустое или длиннее [maxNameLength] отклоняется.
  /// Возвращает `true`, если имя сохранено.
  Future<bool> rename(int id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > maxNameLength) {
      return false;
    }
    try {
      await db.renamePairedDevice(id, trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Отвязывает устройство: удаляет запись, разрывает активное соединение и
  /// добавляет запись в журнал.
  ///
  /// Возвращает `false`, если устройство с [id] не найдено или операция не
  /// удалась на уровне БД. Ошибка отключения соединения и записи в журнал не
  /// мешает удалению записи устройства.
  Future<bool> unpair(int id) async {
    try {
      final rows = await db.getPairedDevices();
      PairedDevice? device;
      for (final row in rows) {
        if (row.id == id) {
          device = row;
          break;
        }
      }
      if (device == null) {
        return false;
      }
      final deviceId = await deviceIdFor(device);
      await db.deletePairedDevice(id);
      if (deviceId.isNotEmpty) {
        try {
          await _disconnectDevice?.call(deviceId);
        } catch (_) {
          // Соединение могло уже отсутствовать — запись уже удалена.
        }
      }
      try {
        await db.addLog(
          category: 'system',
          fileName: device.name,
          direction: 'local',
          status: SyncLogStatus.success.name,
          message: 'Доступ устройства «${device.name}» отозван.',
          timestamp: _clock(),
        );
      } catch (_) {
        // Журнал не должен препятствовать отвязке устройства.
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Запрашивает удалённый статус устройства по E2EE-каналу.
  ///
  /// Успешный статус сохраняется в KV-кэш ([cacheStatus]). Возвращает `null`,
  /// если контроллер не задан, идентификатор пуст или запрос не удался;
  /// исключения не пробрасываются.
  Future<DeviceStatus?> fetchStatus(String peerId) async {
    final control = deviceControl;
    final id = peerId.trim();
    if (control == null || id.isEmpty) {
      return null;
    }
    try {
      final status = await control.fetchRemoteStatus(peerId: id);
      if (status != null) {
        await cacheStatus(id, status);
      }
      return status;
    } catch (_) {
      return null;
    }
  }

  /// Отправляет команду «Найти устройство» по E2EE-каналу.
  ///
  /// Возвращает `null`, если контроллер не задан, идентификатор пуст или
  /// вызов завершился ошибкой; исключения не пробрасываются.
  Future<DeviceControlResult?> ring(String peerId) async {
    final control = deviceControl;
    final id = peerId.trim();
    if (control == null || id.isEmpty) {
      return null;
    }
    try {
      return await control.ringRemote(peerId: id);
    } catch (_) {
      return null;
    }
  }

  /// Освобождает ресурсы сервиса (подписок и таймеров сервис не держит).
  void dispose() {}
}
