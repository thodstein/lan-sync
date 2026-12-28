/// Реестр сопряжённых устройств для мультиустройства (3+ узла).
///
/// Хранит роли, группы, сетевые политики, отзыв доступа и присутствие
/// устройств поверх таблицы `PairedDevices` и KV-кэша `devicePresenceCache`.
/// Device ID вычисляется из публичного ключа Ed25519; повреждённые ключи
/// пропускаются и не роняют список. Отзыв устройства не удаляет запись и не
/// затрагивает другие пиры, но исключает пира из активных получателей и
/// авто-подключений.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';

/// Роль устройства в сети пользователя.
enum DeviceRole { owner, trusted, guest }

/// Сетевая политика устройства по умолчанию для исходящих передач.
enum NetworkPolicy { auto, lanOnly, cloudOnly, wifiOnly, mobileAllowed }

/// Последний известный маршрут связи с устройством.
enum DeviceRoute { lan, cloud, offline }

/// Тип события реестра устройств.
enum DeviceRegistryEventType { added, updated, revoked, restored, presence }

/// Ошибка реестра устройств.
class DeviceRegistryException implements Exception {
  const DeviceRegistryException(this.message);

  final String message;

  @override
  String toString() => 'DeviceRegistryException: $message';
}

/// Попытка использовать отозванное устройство как получателя.
class DeviceRevokedException extends DeviceRegistryException {
  DeviceRevokedException(this.deviceId)
    : super('Устройство $deviceId отозвано и не может быть получателем');

  final String deviceId;
}

/// Запись реестра сопряжённого устройства.
class DeviceRegistryEntry {
  const DeviceRegistryEntry({
    required this.dbId,
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.role,
    required this.groupLabel,
    required this.keyId,
    required this.fingerprint,
    required this.x25519PublicKey,
    required this.networkPolicy,
    required this.revoked,
    required this.revokedAt,
    required this.lastSeenAt,
    required this.lastRoute,
    required this.online,
  });

  /// Первичный ключ строки `PairedDevices`.
  final int dbId;

  /// Идентификатор устройства (hex из SHA-256 публичного ключа Ed25519).
  final String deviceId;

  final String name;
  final String platform;

  /// Публичный ключ Ed25519 в base64 (не секрет, но в логи не пишется).
  final String publicKey;

  final DeviceRole role;
  final String groupLabel;

  /// Идентификатор/отпечаток ключа E2EE из БД (fallback — [deviceId]).
  final String keyId;

  /// SHA-256 отпечаток публичного ключа Ed25519 (hex, 64 символа).
  final String fingerprint;

  final String x25519PublicKey;
  final NetworkPolicy networkPolicy;
  final bool revoked;
  final DateTime? revokedAt;
  final DateTime? lastSeenAt;
  final DeviceRoute lastRoute;
  final bool online;

  /// Можно ли использовать устройство как активного получателя.
  bool get isActiveRecipient => !revoked;

  DeviceRegistryEntry copyWith({
    String? name,
    String? platform,
    DeviceRole? role,
    String? groupLabel,
    NetworkPolicy? networkPolicy,
    bool? revoked,
    Object? revokedAt = _unset,
    Object? lastSeenAt = _unset,
    DeviceRoute? lastRoute,
    bool? online,
  }) {
    return DeviceRegistryEntry(
      dbId: dbId,
      deviceId: deviceId,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      publicKey: publicKey,
      role: role ?? this.role,
      groupLabel: groupLabel ?? this.groupLabel,
      keyId: keyId,
      fingerprint: fingerprint,
      x25519PublicKey: x25519PublicKey,
      networkPolicy: networkPolicy ?? this.networkPolicy,
      revoked: revoked ?? this.revoked,
      revokedAt: identical(revokedAt, _unset)
          ? this.revokedAt
          : revokedAt as DateTime?,
      lastSeenAt: identical(lastSeenAt, _unset)
          ? this.lastSeenAt
          : lastSeenAt as DateTime?,
      lastRoute: lastRoute ?? this.lastRoute,
      online: online ?? this.online,
    );
  }

  @override
  String toString() =>
      'DeviceRegistryEntry($deviceId, $name, role: ${role.name}, '
      'policy: ${networkPolicy.name}, revoked: $revoked, '
      'route: ${lastRoute.name})';
}

/// Событие изменения реестра устройств (без секретов).
class DeviceRegistryEvent {
  const DeviceRegistryEvent({
    required this.type,
    required this.deviceId,
    required this.at,
    this.entry,
  });

  final DeviceRegistryEventType type;
  final String deviceId;
  final DateTime at;
  final DeviceRegistryEntry? entry;

  @override
  String toString() =>
      'DeviceRegistryEvent(${type.name}, $deviceId, ${entry?.name ?? ''})';
}

const Object _unset = Object();

class _PresenceRecord {
  const _PresenceRecord({
    required this.route,
    required this.online,
    required this.at,
  });

  final DeviceRoute route;
  final bool online;
  final DateTime at;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'route': route.name,
    'online': online,
    'at': at.toUtc().millisecondsSinceEpoch,
  };

  static _PresenceRecord? fromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final rawAt = map['at'];
    final atMs = rawAt is num
        ? rawAt.toInt()
        : rawAt is String
        ? int.tryParse(rawAt.trim())
        : null;
    if (atMs == null) {
      return null;
    }
    return _PresenceRecord(
      route: _parseRoute('${map['route'] ?? ''}'),
      online: map['online'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(atMs, isUtc: true),
    );
  }
}

DeviceRole parseDeviceRole(String raw) {
  final value = raw.trim().toLowerCase();
  for (final role in DeviceRole.values) {
    if (role.name == value) {
      return role;
    }
  }
  return DeviceRole.trusted;
}

NetworkPolicy parseNetworkPolicy(String raw) {
  final value = raw.trim().toLowerCase();
  for (final policy in NetworkPolicy.values) {
    if (policy.name.toLowerCase() == value) {
      return policy;
    }
  }
  return NetworkPolicy.auto;
}

DeviceRoute _parseRoute(String raw) {
  final value = raw.trim().toLowerCase();
  for (final route in DeviceRoute.values) {
    if (route.name == value) {
      return route;
    }
  }
  return DeviceRoute.offline;
}

/// Сервис реестра сопряжённых устройств и их присутствия.
class DeviceRegistryService {
  DeviceRegistryService({
    required AppDatabase db,
    DateTime Function()? clock,
    this.onLog,
  }) : _db = db,
       _clock = clock ?? DateTime.now;

  /// Максимум записей в KV-кэше присутствия.
  static const int maxPresenceEntries = 200;

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Обезличенный журнал событий (без публичных ключей и секретов).
  final void Function(String message)? onLog;

  final StreamController<DeviceRegistryEvent> _eventsController =
      StreamController<DeviceRegistryEvent>.broadcast(sync: true);

  /// Поток событий реестра: добавление, изменение, отзыв, восстановление,
  /// обновление присутствия.
  Stream<DeviceRegistryEvent> get events => _eventsController.stream;

  bool _disposed = false;

  Future<void> _emit(DeviceRegistryEvent event) async {
    if (_disposed || _eventsController.isClosed) {
      return;
    }
    _eventsController.add(event);
    try {
      onLog?.call(
        'реестр устройств: ${event.type.name} ${event.deviceId}'
        '${event.entry != null ? ' (${event.entry!.name})' : ''}',
      );
    } catch (_) {
      // Ошибка журналирования не должна ломать операцию реестра.
    }
  }

  /// Вычисляет deviceId из base64 публичного ключа Ed25519.
  ///
  /// Возвращает `null` для пустого, повреждённого или не 32-байтового ключа.
  static String? tryDeviceId(String publicKeyBase64) {
    final raw = publicKeyBase64.trim();
    if (raw.isEmpty) {
      return null;
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length != 32) {
        return null;
      }
      return CryptoService.deviceIdFromPublicKey(bytes);
    } catch (_) {
      return null;
    }
  }

  /// Список устройств реестра.
  ///
  /// [activePeerIds] — устройства с активным E2EE-соединением (для флага
  /// [DeviceRegistryEntry.online]). Если не передан, используется кэш
  /// присутствия из KV. Повреждённые записи ключей пропускаются.
  /// [includeRevoked] = false исключает отозванных из списка.
  Future<List<DeviceRegistryEntry>> listDevices({
    Set<String>? activePeerIds,
    bool includeRevoked = true,
  }) async {
    final rows = await _db.getPairedDevices();
    final presence = await _readPresenceCache();
    final entries = <DeviceRegistryEntry>[];
    for (final row in rows) {
      final decoded = _decodeRow(row.publicKey);
      if (decoded == null) {
        continue;
      }
      final revoked = row.revokedAt != null;
      if (revoked && !includeRevoked) {
        continue;
      }
      final deviceId = decoded.deviceId;
      final presenceRecord = presence[deviceId];
      final bool online;
      if (revoked) {
        online = false;
      } else if (activePeerIds != null) {
        online = activePeerIds.contains(deviceId);
      } else {
        online = presenceRecord?.online ?? false;
      }
      final DeviceRoute parsedRowRoute = _parseRoute(row.lastRoute);
      final DeviceRoute routeValue = revoked
          ? DeviceRoute.offline
          : parsedRowRoute != DeviceRoute.offline
          ? parsedRowRoute
          : presenceRecord?.route ?? DeviceRoute.offline;
      entries.add(
        DeviceRegistryEntry(
          dbId: row.id,
          deviceId: deviceId,
          name: row.name,
          platform: row.platform,
          publicKey: row.publicKey,
          role: parseDeviceRole(row.role),
          groupLabel: row.groupLabel,
          keyId: row.keyId.trim().isEmpty ? deviceId : row.keyId.trim(),
          fingerprint: decoded.fingerprint,
          x25519PublicKey: row.x25519PublicKey,
          networkPolicy: parseNetworkPolicy(row.networkPolicy),
          revoked: revoked,
          revokedAt: row.revokedAt,
          lastSeenAt: row.lastSeenAt,
          lastRoute: routeValue,
          online: revoked ? false : online,
        ),
      );
    }
    return entries;
  }

  /// Активные (не отозванные) получатели.
  Future<List<DeviceRegistryEntry>> listActiveDevices({
    Set<String>? activePeerIds,
  }) {
    return listDevices(activePeerIds: activePeerIds, includeRevoked: false);
  }

  /// Идентификаторы активных получателей (отозванные исключены).
  Future<Set<String>> activeRecipientIds({Set<String>? activePeerIds}) async {
    final entries = await listActiveDevices(activePeerIds: activePeerIds);
    return entries.map((entry) => entry.deviceId).toSet();
  }

  /// Поток снимков списка устройств при изменениях в БД.
  Stream<List<DeviceRegistryEntry>> watchDevices({
    Set<String>? activePeerIds,
    bool includeRevoked = true,
  }) {
    return _db.watchPairedDevices().asyncMap(
      (_) => listDevices(
        activePeerIds: activePeerIds,
        includeRevoked: includeRevoked,
      ),
    );
  }

  /// Находит запись устройства по deviceId.
  Future<DeviceRegistryEntry?> findDevice(String deviceId) async {
    final target = deviceId.trim();
    if (target.isEmpty) {
      return null;
    }
    final entries = await listDevices();
    for (final entry in entries) {
      if (entry.deviceId == target) {
        return entry;
      }
    }
    return null;
  }

  /// Отозвано ли устройство.
  Future<bool> isRevoked(String deviceId) async {
    final entry = await findDevice(deviceId);
    return entry?.revoked ?? false;
  }

  Future<PairedDevice?> _findRow(String deviceId) async {
    final target = deviceId.trim();
    if (target.isEmpty) {
      return null;
    }
    final rows = await _db.getPairedDevices();
    for (final row in rows) {
      final decoded = _decodeRow(row.publicKey);
      if (decoded != null && decoded.deviceId == target) {
        return row;
      }
    }
    return null;
  }

  Future<DeviceRegistryEntry?> _entryForRow(PairedDevice row) async {
    final entries = await listDevices();
    for (final entry in entries) {
      if (entry.dbId == row.id) {
        return entry;
      }
    }
    return null;
  }

  /// Меняет роль устройства (owner/trusted/guest).
  Future<DeviceRegistryEntry?> setRole(String deviceId, DeviceRole role) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    await _db.updatePairedDevicePolicy(id: row.id, role: role.name);
    final entry = await _entryForRow(row);
    if (entry != null) {
      await _emit(
        DeviceRegistryEvent(
          type: DeviceRegistryEventType.updated,
          deviceId: entry.deviceId,
          at: _clock().toUtc(),
          entry: entry,
        ),
      );
    }
    return entry;
  }

  /// Меняет пользовательскую группу/метку устройства.
  Future<DeviceRegistryEntry?> setGroupLabel(
    String deviceId,
    String label,
  ) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    final normalized = label.trim();
    await _db.updatePairedDevicePolicy(id: row.id, groupLabel: normalized);
    final entry = await _entryForRow(row);
    if (entry != null) {
      await _emit(
        DeviceRegistryEvent(
          type: DeviceRegistryEventType.updated,
          deviceId: entry.deviceId,
          at: _clock().toUtc(),
          entry: entry,
        ),
      );
    }
    return entry;
  }

  /// Меняет сетевую политику устройства по умолчанию.
  Future<DeviceRegistryEntry?> setNetworkPolicy(
    String deviceId,
    NetworkPolicy policy,
  ) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    await _db.updatePairedDevicePolicy(id: row.id, networkPolicy: policy.name);
    final entry = await _entryForRow(row);
    if (entry != null) {
      await _emit(
        DeviceRegistryEvent(
          type: DeviceRegistryEventType.updated,
          deviceId: entry.deviceId,
          at: _clock().toUtc(),
          entry: entry,
        ),
      );
    }
    return entry;
  }

  /// Отзывает доступ устройства, не удаляя запись и не затрагивая другие пиры.
  Future<DeviceRegistryEvent?> revokeDevice(String deviceId) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    final now = _clock().toUtc();
    await _db.setPairedDeviceRevoked(row.id, now);
    final decoded = _decodeRow(row.publicKey);
    if (decoded != null) {
      await _writePresenceRecord(
        decoded.deviceId,
        _PresenceRecord(route: DeviceRoute.offline, online: false, at: now),
      );
    }
    final entry = await _entryForRow(row);
    final event = DeviceRegistryEvent(
      type: DeviceRegistryEventType.revoked,
      deviceId: entry?.deviceId ?? decoded?.deviceId ?? deviceId,
      at: now,
      entry: entry,
    );
    await _emit(event);
    return event;
  }

  /// Восстанавливает ранее отозванное устройство (без повторного сопряжения).
  Future<DeviceRegistryEvent?> restoreDevice(String deviceId) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    final now = _clock().toUtc();
    await _db.setPairedDeviceRevoked(row.id, null);
    final entry = await _entryForRow(row);
    final event = DeviceRegistryEvent(
      type: DeviceRegistryEventType.restored,
      deviceId: entry?.deviceId ?? deviceId,
      at: now,
      entry: entry,
    );
    await _emit(event);
    return event;
  }

  /// Добавляет или обновляет сопряжённое устройство.
  ///
  /// Повторное сопряжение (upsert) снимает отзыв (`revokedAt = null`) и
  /// порождает событие [DeviceRegistryEventType.restored] для отозванной
  /// записи либо `added`/`updated` для остальных.
  Future<DeviceRegistryEntry?> upsertDevice({
    required String name,
    required String platform,
    required String publicKey,
    String x25519PublicKey = '',
    String lastIp = '',
    int port = 48720,
    DeviceRole role = DeviceRole.trusted,
    String groupLabel = '',
    DateTime? pairedAt,
  }) async {
    final normalizedKey = publicKey.trim();
    final decoded = _decodeRow(normalizedKey);
    if (decoded == null) {
      throw const DeviceRegistryException(
        'Публичный ключ устройства должен быть base64 32 байт Ed25519',
      );
    }
    final existing = await _db.getPairedDeviceByPublicKey(normalizedKey);
    final wasRevoked = existing?.revokedAt != null;
    final row = await _db.upsertPairedDevice(
      name: name,
      platform: platform,
      publicKey: normalizedKey,
      x25519PublicKey: x25519PublicKey,
      lastIp: lastIp,
      port: port,
      pairedAt: pairedAt,
      role: role.name,
      groupLabel: groupLabel,
    );
    final entry = await _entryForRow(row);
    final type = wasRevoked
        ? DeviceRegistryEventType.restored
        : existing == null
        ? DeviceRegistryEventType.added
        : DeviceRegistryEventType.updated;
    if (entry != null) {
      await _emit(
        DeviceRegistryEvent(
          type: type,
          deviceId: entry.deviceId,
          at: _clock().toUtc(),
          entry: entry,
        ),
      );
    }
    return entry;
  }

  /// Обновляет присутствие/маршрут устройства в БД и KV-кэше.
  ///
  /// Для отозванного устройства маршрут принудительно остаётся `offline`.
  Future<DeviceRegistryEntry?> updatePresence(
    String deviceId,
    DeviceRoute route, {
    required bool online,
    DateTime? at,
  }) async {
    final row = await _findRow(deviceId);
    if (row == null) {
      return null;
    }
    final now = (at ?? _clock()).toUtc();
    final revoked = row.revokedAt != null;
    final effectiveRoute = revoked ? DeviceRoute.offline : route;
    final effectiveOnline = revoked ? false : online;
    if (!revoked) {
      await _db.touchPairedDevicePresence(
        id: row.id,
        route: effectiveRoute.name,
        seenAt: now,
      );
    }
    final decoded = _decodeRow(row.publicKey);
    if (decoded != null) {
      await _writePresenceRecord(
        decoded.deviceId,
        _PresenceRecord(
          route: effectiveRoute,
          online: effectiveOnline,
          at: now,
        ),
      );
    }
    final entry = await _entryForRow(row);
    if (entry != null) {
      await _emit(
        DeviceRegistryEvent(
          type: DeviceRegistryEventType.presence,
          deviceId: entry.deviceId,
          at: now,
          entry: entry,
        ),
      );
    }
    return entry;
  }

  /// Разрешает сетевую политику получателя: сохранённая по умолчанию или
  /// переопределённая запросом.
  ///
  /// Бросает [DeviceRevokedException], если устройство отозвано.
  Future<NetworkPolicy> resolveRecipientPolicy(
    String peerId, {
    NetworkPolicy? override,
  }) async {
    final row = await _findRow(peerId);
    if (row == null) {
      return override ?? NetworkPolicy.auto;
    }
    if (row.revokedAt != null) {
      throw DeviceRevokedException(peerId);
    }
    return override ?? parseNetworkPolicy(row.networkPolicy);
  }

  /// Очищает KV-кэш присутствия.
  Future<void> clearPresenceCache() async {
    try {
      await _db.removeKv(KvKeys.devicePresenceCache);
    } catch (_) {
      // Некритично: кэш будет перезаписан следующим обновлением.
    }
  }

  Future<Map<String, _PresenceRecord>> _readPresenceCache() async {
    try {
      final raw = await _db.getKv(KvKeys.devicePresenceCache);
      if (raw == null || raw.trim().isEmpty) {
        return <String, _PresenceRecord>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return <String, _PresenceRecord>{};
      }
      final result = <String, _PresenceRecord>{};
      for (final entry in decoded.entries) {
        final id = '${entry.key}'.trim();
        if (id.isEmpty) {
          continue;
        }
        final record = _PresenceRecord.fromJson(entry.value);
        if (record != null) {
          result[id] = record;
        }
      }
      return result;
    } catch (_) {
      return <String, _PresenceRecord>{};
    }
  }

  Future<void> _writePresenceRecord(
    String deviceId,
    _PresenceRecord record,
  ) async {
    try {
      final cache = await _readPresenceCache();
      cache[deviceId] = record;
      if (cache.length > maxPresenceEntries) {
        final ordered = cache.entries.toList(growable: false)
          ..sort((a, b) => a.value.at.compareTo(b.value.at));
        final excess = cache.length - maxPresenceEntries;
        for (var i = 0; i < excess; i++) {
          cache.remove(ordered[i].key);
        }
      }
      final encoded = <String, dynamic>{
        for (final entry in cache.entries) entry.key: entry.value.toJson(),
      };
      await _db.setKv(KvKeys.devicePresenceCache, jsonEncode(encoded));
    } catch (_) {
      // Ошибка кэша присутствия не должна ломать обновление БД.
    }
  }

  _DecodedKey? _decodeRow(String publicKeyBase64) {
    final raw = publicKeyBase64.trim();
    if (raw.isEmpty) {
      return null;
    }
    try {
      final bytes = Uint8List.fromList(base64Decode(raw));
      if (bytes.length != 32) {
        return null;
      }
      final deviceId = CryptoService.deviceIdFromPublicKey(bytes);
      final fingerprint = crypto.sha256.convert(bytes).toString();
      return _DecodedKey(deviceId: deviceId, fingerprint: fingerprint);
    } catch (_) {
      return null;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}

class _DecodedKey {
  const _DecodedKey({required this.deviceId, required this.fingerprint});

  final String deviceId;
  final String fingerprint;
}
