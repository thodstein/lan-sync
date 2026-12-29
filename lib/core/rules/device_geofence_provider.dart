/// Продуктовый провайдер геозон для Rules Engine 4.0 (Dart-часть).
///
/// Наружу и в хранилище передаются только безопасный идентификатор зоны
/// (`zoneId`) и метки; координаты не хранятся и не покидают устройство.
/// Проверка выполняется платформенным мостом (Android/Windows через
/// MethodChannel `lan_sync/native` → `checkGeofence` с `{zoneId: ...}`).
/// По умолчанию согласие на геозоны выключено; без согласия проверка сразу
/// возвращает `false` с причиной и не обращается к платформе.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import '../database/app_database.dart';
import 'rule_automation_service.dart';

/// KV-ключ согласия пользователя на использование геозон (по умолчанию false).
const String geofenceConsentKvKey = 'geofence_consent_v1';

/// Имя нативного метода проверки геозоны в канале `lan_sync/native`.
const String geofenceNativeCheckMethod = 'checkGeofence';

/// Канал нативных методов Android/Windows.
const MethodChannel geofenceNativeChannel = MethodChannel('lan_sync/native');

/// Источник согласия пользователя на использование геозон.
typedef GeofenceConsentProvider = Future<bool> Function();

/// Причина отказа/ошибки проверки геозоны.
enum GeofenceFailureKind {
  none,
  consentRequired,
  invalidZone,
  unsupportedPlatform,
  permissionDenied,
  timeout,
  rateLimited,
  platformError,
}

/// Ошибка платформенного моста геозон (без координат и чувствительных данных).
class GeofencePlatformException implements Exception {
  const GeofencePlatformException(this.kind, this.message);

  final GeofenceFailureKind kind;
  final String message;

  @override
  String toString() => 'GeofencePlatformException(${kind.name}): $message';
}

/// Результат проверки зоны: `inside` + причина отказа (если есть).
class GeofenceCheckResult {
  const GeofenceCheckResult({
    required this.inside,
    this.reason,
    this.failure = GeofenceFailureKind.none,
    this.fromCache = false,
  });

  final bool inside;
  final String? reason;
  final GeofenceFailureKind failure;
  final bool fromCache;

  bool get ok => failure == GeofenceFailureKind.none;
}

/// Контракт платформенного моста проверки геозоны по zoneId.
abstract class GeofencePlatformBridge {
  /// Возвращает `true`, если устройство находится в зоне [zoneId].
  ///
  /// При отсутствии разрешений/ошибке платформы бросает
  /// [GeofencePlatformException].
  Future<bool> checkGeofence(String zoneId);
}

/// Мост по умолчанию: MethodChannel `lan_sync/native`, метод `checkGeofence`
/// с аргументом `{'zoneId': zoneId}` на Android/Windows.
class MethodChannelGeofenceBridge implements GeofencePlatformBridge {
  const MethodChannelGeofenceBridge({
    this.channel = geofenceNativeChannel,
    this.isPlatformSupported,
  });

  final MethodChannel channel;

  /// Инъекция проверки платформы для тестов (по умолчанию Android/Windows).
  final bool Function()? isPlatformSupported;

  bool get _supported {
    final override = isPlatformSupported;
    if (override != null) {
      return override();
    }
    if (kIsWeb) {
      return false;
    }
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows;
  }

  @override
  Future<bool> checkGeofence(String zoneId) async {
    final id = zoneId.trim();
    if (!_supported) {
      throw const GeofencePlatformException(
        GeofenceFailureKind.unsupportedPlatform,
        'Геозоны не поддерживаются на этой платформе',
      );
    }
    if (id.isEmpty) {
      throw const GeofencePlatformException(
        GeofenceFailureKind.invalidZone,
        'Некорректный идентификатор геозоны',
      );
    }
    try {
      final result = await channel.invokeMethod<bool>(
        geofenceNativeCheckMethod,
        <String, dynamic>{'zoneId': id},
      );
      return result ?? false;
    } on MissingPluginException {
      throw const GeofencePlatformException(
        GeofenceFailureKind.unsupportedPlatform,
        'Нативный модуль геозон недоступен',
      );
    } on PlatformException catch (error) {
      throw _mapPlatformException(error);
    } on GeofencePlatformException {
      rethrow;
    } catch (_) {
      throw const GeofencePlatformException(
        GeofenceFailureKind.platformError,
        'Не удалось проверить геозону',
      );
    }
  }

  GeofencePlatformException _mapPlatformException(PlatformException error) {
    final text = '${error.code} ${error.message ?? ''}'.toLowerCase();
    if (text.contains('permission') ||
        text.contains('denied') ||
        text.contains('security')) {
      return const GeofencePlatformException(
        GeofenceFailureKind.permissionDenied,
        'Нет разрешения на доступ к геозонам — разрешите его в настройках приложения',
      );
    }
    if (text.contains('timeout')) {
      return const GeofencePlatformException(
        GeofenceFailureKind.timeout,
        'Превышено время ожидания проверки геозоны',
      );
    }
    if (text.contains('unsupported') ||
        text.contains('not_implemented') ||
        text.contains('missing')) {
      return const GeofencePlatformException(
        GeofenceFailureKind.unsupportedPlatform,
        'Геозоны не поддерживаются на этой платформе',
      );
    }
    if (text.contains('invalid') || text.contains('zone')) {
      return const GeofencePlatformException(
        GeofenceFailureKind.invalidZone,
        'Некорректный идентификатор геозоны',
      );
    }
    return const GeofencePlatformException(
      GeofenceFailureKind.platformError,
      'Ошибка платформенного модуля геозон',
    );
  }
}

/// Простой fake-мост для тестов и сценариев без платформы.
class FakeGeofenceBridge implements GeofencePlatformBridge {
  final Map<String, bool> zones = <String, bool>{};
  final List<String> checkedZones = <String>[];
  int callCount = 0;

  /// Исключение, выбрасываемое при следующей проверке (если задано).
  Object? error;

  /// Искусственная задержка ответа (для проверки таймаута).
  Duration? delay;

  void setInside(String zoneId, bool inside) {
    zones[zoneId] = inside;
  }

  @override
  Future<bool> checkGeofence(String zoneId) async {
    callCount++;
    checkedZones.add(zoneId);
    final wait = delay;
    if (wait != null && wait > Duration.zero) {
      await Future<void>.delayed(wait);
    }
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return zones[zoneId] ?? false;
  }
}

class _GeofenceCacheEntry {
  const _GeofenceCacheEntry({required this.inside, required this.at});

  final bool inside;
  final DateTime at;
}

/// Провайдер геозон с согласием, кэшем LRU и лимитом частоты проверок.
class DeviceGeofenceProvider implements GeofenceProvider {
  DeviceGeofenceProvider({
    GeofencePlatformBridge? bridge,
    this.consentProvider,
    AppDatabase? db,
    DateTime Function()? clock,
    this.cacheTtl = const Duration(seconds: 10),
    this.minCheckInterval = const Duration(seconds: 2),
    this.checkTimeout = const Duration(seconds: 5),
    int maxCacheEntries = 64,
  }) : _bridge = bridge ?? const MethodChannelGeofenceBridge(),
       _db = db,
       _clock = clock ?? DateTime.now,
       _maxCacheEntries = maxCacheEntries < 1 ? 1 : maxCacheEntries;

  final GeofencePlatformBridge _bridge;

  /// Инъектируемый источник согласия; по умолчанию читается KV-флаг
  /// [geofenceConsentKvKey] (выключен, пока пользователь не дал согласие).
  final GeofenceConsentProvider? consentProvider;
  final AppDatabase? _db;
  final DateTime Function() _clock;
  final Duration cacheTtl;
  final Duration minCheckInterval;
  final Duration checkTimeout;
  final int _maxCacheEntries;

  final LinkedHashMap<String, _GeofenceCacheEntry> _cache =
      LinkedHashMap<String, _GeofenceCacheEntry>();
  final LinkedHashMap<String, DateTime> _lastPlatformCallByZone =
      LinkedHashMap<String, DateTime>();
  static final RegExp _zoneIdPattern = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
  bool _memoryConsent = false;
  GeofenceCheckResult? _lastResult;

  /// Последний результат проверки (включая причину отказа), без координат.
  GeofenceCheckResult? get lastResult => _lastResult;

  /// Размер кэша (для диагностики/тестов).
  int get cachedZoneCount => _cache.length;

  /// Текущее согласие (инъектированный провайдер или KV/память).
  Future<bool> hasConsent() async {
    final provider = consentProvider;
    if (provider != null) {
      try {
        return await provider();
      } catch (_) {
        return false;
      }
    }
    final db = _db;
    if (db != null) {
      try {
        final raw = await db.getKv(geofenceConsentKvKey, defaultValue: 'false');
        return raw == 'true';
      } catch (_) {
        return _memoryConsent;
      }
    }
    return _memoryConsent;
  }

  /// Устанавливает согласие на геозоны (в KV при наличии БД).
  Future<void> setConsent(bool granted) async {
    _memoryConsent = granted;
    final db = _db;
    if (db != null) {
      try {
        await db.setKv(geofenceConsentKvKey, granted ? 'true' : 'false');
      } catch (_) {
        // Согласие остаётся в памяти до следующей успешной записи.
      }
    }
    if (!granted) {
      clearCache();
    }
  }

  void clearCache() {
    _cache.clear();
    _lastPlatformCallByZone.clear();
  }

  @override
  Future<bool> isInsideZone(String zoneId) async {
    return (await checkZone(zoneId)).inside;
  }

  /// Подробная проверка зоны с причиной отказа и признаком кэша.
  Future<GeofenceCheckResult> checkZone(String zoneId) async {
    final id = zoneId.trim();
    if (id.isEmpty || !_zoneIdPattern.hasMatch(id)) {
      return _record(
        const GeofenceCheckResult(
          inside: false,
          failure: GeofenceFailureKind.invalidZone,
          reason: 'Некорректный идентификатор геозоны',
        ),
      );
    }
    if (!await hasConsent()) {
      _cache.clear();
      return _record(
        const GeofenceCheckResult(
          inside: false,
          failure: GeofenceFailureKind.consentRequired,
          reason: 'Нет согласия на использование геозон — включите его в настройках',
        ),
      );
    }

    final now = _clock();
    if (cacheTtl > Duration.zero) {
      final cached = _cache.remove(id);
      if (cached != null) {
        final age = now.difference(cached.at);
        if (!age.isNegative && age <= cacheTtl) {
          _cache[id] = cached;
          return _record(
            GeofenceCheckResult(inside: cached.inside, fromCache: true),
          );
        }
      }
    }

    if (minCheckInterval > Duration.zero) {
      final lastCall = _lastPlatformCallByZone.remove(id);
      if (lastCall != null) {
        final elapsed = now.difference(lastCall);
        if (!elapsed.isNegative && elapsed < minCheckInterval) {
          _lastPlatformCallByZone[id] = lastCall;
          return _record(
            const GeofenceCheckResult(
              inside: false,
              failure: GeofenceFailureKind.rateLimited,
              reason: 'Проверка геозоны выполняется слишком часто — повторите позже',
            ),
          );
        }
      }
    }

    _lastPlatformCallByZone[id] = now;
    while (_lastPlatformCallByZone.length > 256) {
      _lastPlatformCallByZone.remove(_lastPlatformCallByZone.keys.first);
    }

    try {
      final inside = await _bridge.checkGeofence(id).timeout(checkTimeout);
      if (cacheTtl > Duration.zero) {
        _cache.remove(id);
        _cache[id] = _GeofenceCacheEntry(inside: inside, at: _clock());
        while (_cache.length > _maxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
      }
      return _record(GeofenceCheckResult(inside: inside));
    } on GeofencePlatformException catch (error) {
      return _record(
        GeofenceCheckResult(
          inside: false,
          failure: error.kind,
          reason: error.message,
        ),
      );
    } on TimeoutException {
      return _record(
        const GeofenceCheckResult(
          inside: false,
          failure: GeofenceFailureKind.timeout,
          reason: 'Превышено время ожидания проверки геозоны',
        ),
      );
    } catch (_) {
      return _record(
        const GeofenceCheckResult(
          inside: false,
          failure: GeofenceFailureKind.platformError,
          reason: 'Не удалось проверить геозону',
        ),
      );
    }
  }

  GeofenceCheckResult _record(GeofenceCheckResult result) {
    _lastResult = result;
    return result;
  }
}
