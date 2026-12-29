/// OEM-фон и автозапуск Android (Xiaomi/Huawei/Samsung/OnePlus/Oppo/Vivo).
///
/// Канал `lan_sync/native` → `OemBackgroundScheduler.kt` (JobScheduler,
/// периодическая задача ≥15 минут, восстановление после перезагрузки,
/// системные экраны автозапуска и оптимизации батареи). Модели подсказок
/// строятся по бренду через инъектируемый [OemBrandProvider] (fallback, если
/// нативный канал недоступен).
library;

import 'package:flutter/services.dart';

import '../../core/utils/native_bridge.dart';

/// Минимальный интервал периодической OEM-задачи (минуты).
const int oemBackgroundMinIntervalMinutes = 15;

/// Максимальный интервал периодической OEM-задачи (минуты).
const int oemBackgroundMaxIntervalMinutes = 1440;

/// Провайдер строки бренда/производителя устройства для локальных подсказок.
typedef OemBrandProvider = Future<String?> Function();

/// Статус периодической OEM-задачи (из SharedPreferences + JobScheduler).
class OemBackgroundStatus {
  const OemBackgroundStatus({
    required this.scheduled,
    required this.intervalMinutes,
    required this.requireCharging,
    required this.requireUnmetered,
    required this.requireNetwork,
    required this.lastRunMs,
    required this.lastScheduleMs,
    required this.jobId,
  });

  final bool scheduled;
  final int intervalMinutes;
  final bool requireCharging;
  final bool requireUnmetered;
  final bool requireNetwork;
  final int lastRunMs;
  final int lastScheduleMs;
  final int jobId;

  DateTime? get lastRun =>
      lastRunMs > 0 ? DateTime.fromMillisecondsSinceEpoch(lastRunMs) : null;

  DateTime? get lastSchedule => lastScheduleMs > 0
      ? DateTime.fromMillisecondsSinceEpoch(lastScheduleMs)
      : null;

  factory OemBackgroundStatus.fromMap(Map<String, dynamic> map) {
    return OemBackgroundStatus(
      scheduled: map['scheduled'] == true,
      intervalMinutes: _intOf(
        map['intervalMinutes'],
        oemBackgroundMinIntervalMinutes,
      ),
      requireCharging: map['requireCharging'] == true,
      requireUnmetered: map['requireUnmetered'] == true,
      requireNetwork: map['requireNetwork'] == true,
      lastRunMs: _intOf(map['lastRunMs'], 0),
      lastScheduleMs: _intOf(map['lastScheduleMs'], 0),
      jobId: _intOf(map['jobId'], 0),
    );
  }
}

/// Один шаг настройки OEM-фона.
class OemBackgroundHintStep {
  const OemBackgroundHintStep({
    required this.id,
    required this.title,
    required this.description,
  });

  final String id;
  final String title;
  final String description;

  factory OemBackgroundHintStep.fromMap(Map<String, dynamic> map) {
    return OemBackgroundHintStep(
      id: '${map['id'] ?? ''}',
      title: '${map['title'] ?? ''}',
      description: '${map['description'] ?? ''}',
    );
  }
}

/// Подсказки по бренду: автозапуск, батарея без ограничений, недавние
/// приложения, точные будильники.
class OemBackgroundHints {
  const OemBackgroundHints({
    required this.brand,
    required this.brandRaw,
    required this.manufacturer,
    required this.model,
    required this.exactAlarmsRecommended,
    required this.steps,
  });

  /// Ключ бренда: `xiaomi`, `huawei`, `samsung`, `oneplus`, `oppo`, `vivo`
  /// или `generic`.
  final String brand;
  final String brandRaw;
  final String manufacturer;
  final String model;
  final bool exactAlarmsRecommended;
  final List<OemBackgroundHintStep> steps;

  factory OemBackgroundHints.fromMap(Map<String, dynamic> map) {
    final manufacturer = '${map['manufacturer'] ?? ''}'.trim();
    final brandRaw = '${map['brandRaw'] ?? ''}'.trim();
    final rawSteps = map['steps'];
    final steps = <OemBackgroundHintStep>[];
    if (rawSteps is List) {
      for (final entry in rawSteps) {
        if (entry is Map) {
          steps.add(
            OemBackgroundHintStep.fromMap(Map<String, dynamic>.from(entry)),
          );
        }
      }
    }
    final rawBrand = '${map['brand'] ?? ''}'.trim();
    final brand = rawBrand.isNotEmpty
        ? resolveOemBrand(rawBrand)
        : resolveOemBrand('$manufacturer $brandRaw');
    return OemBackgroundHints(
      brand: brand,
      brandRaw: brandRaw.isEmpty ? manufacturer : brandRaw,
      manufacturer: manufacturer,
      model: '${map['model'] ?? ''}'.trim(),
      exactAlarmsRecommended: map['exactAlarmsRecommended'] is bool
          ? map['exactAlarmsRecommended'] as bool
          : true,
      steps: List<OemBackgroundHintStep>.unmodifiable(
        steps.isEmpty ? buildOemHintsForBrand(brand) : steps,
      ),
    );
  }
}

/// Результат планирования OEM-фоновой задачи.
class OemBackgroundScheduleResult {
  const OemBackgroundScheduleResult({required this.scheduled, this.reason});

  final bool scheduled;
  final String? reason;

  bool get ok => scheduled;
}

/// Определяет ключ бренда по строке производителя/бренда.
String resolveOemBrand(String? raw) {
  final lower = (raw ?? '').toLowerCase();
  if (lower.contains('xiaomi') ||
      lower.contains('redmi') ||
      lower.contains('poco')) {
    return 'xiaomi';
  }
  if (lower.contains('huawei') || lower.contains('honor')) {
    return 'huawei';
  }
  if (lower.contains('samsung')) {
    return 'samsung';
  }
  if (lower.contains('oneplus')) {
    return 'oneplus';
  }
  if (lower.contains('oppo') || lower.contains('realme')) {
    return 'oppo';
  }
  if (lower.contains('vivo') || lower.contains('iqoo')) {
    return 'vivo';
  }
  return 'generic';
}

/// Локальные подсказки по бренду (совпадают с нативным
/// `OemBackgroundScheduler.getHints`).
List<OemBackgroundHintStep> buildOemHintsForBrand(String brand) {
  final List<OemBackgroundHintStep> brandSteps;
  switch (brand) {
    case 'xiaomi':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск',
          description: 'Настройки → Приложения → Разрешения → Автозапуск → включите LAN Sync (в MIUI/HyperOS: Безопасность → Автозапуск).',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Приложения → LAN Sync → Батарея → Без ограничений (No restrictions).',
        ),
      ];
    case 'huawei':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Запуск приложений',
          description: 'Настройки → Батарея → Запуск приложений → LAN Sync → Управлять вручную: включите «Автозапуск», «Дополнительный запуск» и «Работа в фоне».',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Батарея → Запуск приложений → LAN Sync → снимите «Управлять автоматически» и выберите «Не ограничивать».',
        ),
      ];
    case 'samsung':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск и сон приложений',
          description: 'Настройки → Обслуживание устройства → Батарея → Ограничения использования: уберите LAN Sync из «Спящих приложений» и добавьте в «Не ограничиваемые».',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Приложения → LAN Sync → Батарея → Без ограничений (Unrestricted).',
        ),
      ];
    case 'oneplus':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск',
          description: 'Настройки → Приложения → LAN Sync → Автозапуск (Auto-launch) → включить.',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Батарея → Оптимизация батареи → LAN Sync → Не оптимизировать.',
        ),
      ];
    case 'oppo':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск',
          description: 'Настройки → Приложения → LAN Sync → Автозапуск (Auto-launch) → включить.',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Батарея → Оптимизация батареи → LAN Sync → Не оптимизировать (Allow background activity).',
        ),
      ];
    case 'vivo':
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск',
          description: 'Настройки → Приложения → LAN Sync → Автозапуск (Autostart) → включить; в iManager → Управление фоновой энергией → разрешить LAN Sync.',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Батарея → Высокое энергопотребление в фоне → разрешить LAN Sync.',
        ),
      ];
    default:
      brandSteps = const <OemBackgroundHintStep>[
        OemBackgroundHintStep(
          id: 'autostart',
          title: 'Автозапуск',
          description: 'Настройки → Приложения → LAN Sync → Автозапуск (если пункт доступен на вашей прошивке).',
        ),
        OemBackgroundHintStep(
          id: 'battery_unrestricted',
          title: 'Батарея без ограничений',
          description: 'Настройки → Приложения → LAN Sync → Батарея → Без ограничений (Unrestricted).',
        ),
      ];
  }
  return <OemBackgroundHintStep>[
    ...brandSteps,
    const OemBackgroundHintStep(
      id: 'recent_apps',
      title: 'Закрепите в недавних',
      description: 'Откройте список недавних приложений, нажмите и удерживайте карточку LAN Sync и выберите закрепление (замок), чтобы система не выгружала приложение.',
    ),
    const OemBackgroundHintStep(
      id: 'exact_alarms',
      title: 'Точные будильники',
      description: 'Настройки → Приложения → LAN Sync → Будильники и напоминания → Разрешить (если пункт доступен), чтобы фоновые задачи запускались вовремя.',
    ),
  ];
}

/// Локальные подсказки без обращения к нативному каналу.
OemBackgroundHints buildLocalOemHints({String? brandRaw}) {
  final raw = (brandRaw ?? '').trim();
  final brand = resolveOemBrand(raw);
  return OemBackgroundHints(
    brand: brand,
    brandRaw: raw,
    manufacturer: '',
    model: '',
    exactAlarmsRecommended: true,
    steps: List<OemBackgroundHintStep>.unmodifiable(
      buildOemHintsForBrand(brand),
    ),
  );
}

/// Dart-обёртка над OEM-планировщиком и системными экранами настроек.
class OemBackgroundService {
  OemBackgroundService({
    MethodChannel? channel,
    bool? androidOverride,
    OemBrandProvider? brandProvider,
  }) : _channel = channel ?? NativeBridge.channel,
       _androidOverride = androidOverride,
       _brandProvider = brandProvider ?? _defaultBrandProvider;

  final MethodChannel _channel;
  final bool? _androidOverride;
  final OemBrandProvider _brandProvider;

  bool get _isAndroid => _androidOverride ?? NativeBridge.isAndroid;

  static Future<String?> _defaultBrandProvider() async {
    final info = await NativeBridge.getBackgroundRestrictions();
    if (info == null) {
      return null;
    }
    final manufacturer = '${info['manufacturer'] ?? ''}'.trim();
    final brand = '${info['brand'] ?? ''}'.trim();
    final combined = '$manufacturer $brand'.trim();
    return combined.isEmpty ? null : combined;
  }

  /// Планирует периодическую OEM-задачу (15..1440 минут).
  Future<OemBackgroundScheduleResult> schedule({
    required int intervalMinutes,
    bool requireCharging = false,
    bool requireUnmetered = false,
    bool requireNetwork = false,
  }) async {
    if (intervalMinutes < oemBackgroundMinIntervalMinutes ||
        intervalMinutes > oemBackgroundMaxIntervalMinutes) {
      return const OemBackgroundScheduleResult(
        scheduled: false,
        reason: 'invalid_interval',
      );
    }
    if (!_isAndroid) {
      return const OemBackgroundScheduleResult(
        scheduled: false,
        reason: 'unsupported_platform',
      );
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'scheduleOemBackground',
        <String, dynamic>{
          'intervalMinutes': intervalMinutes,
          'requireCharging': requireCharging,
          'requireUnmetered': requireUnmetered,
          'requireNetwork': requireNetwork,
        },
      );
      final scheduled = ok ?? false;
      return OemBackgroundScheduleResult(
        scheduled: scheduled,
        reason: scheduled ? null : 'rejected',
      );
    } on MissingPluginException {
      return const OemBackgroundScheduleResult(
        scheduled: false,
        reason: 'missing_plugin',
      );
    } on PlatformException catch (error) {
      return OemBackgroundScheduleResult(
        scheduled: false,
        reason: 'platform_error:${error.code}',
      );
    } catch (_) {
      return const OemBackgroundScheduleResult(
        scheduled: false,
        reason: 'unavailable',
      );
    }
  }

  /// Отменяет периодическую OEM-задачу.
  Future<bool> cancel() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('cancelOemBackground') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Текущий статус задачи; `null` вне Android/при ошибке канала.
  Future<OemBackgroundStatus?> getStatus() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'getOemBackgroundStatus',
      );
      if (raw is Map) {
        return OemBackgroundStatus.fromMap(Map<String, dynamic>.from(raw));
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Подсказки по бренду: сначала нативный канал (бренд + шаги), при
  /// недоступности — локальное построение через [OemBrandProvider].
  Future<OemBackgroundHints> getHints() async {
    if (_isAndroid) {
      try {
        final raw = await _channel.invokeMethod<dynamic>(
          'getOemBackgroundHints',
        );
        if (raw is Map) {
          final hints = OemBackgroundHints.fromMap(
            Map<String, dynamic>.from(raw),
          );
          if (hints.steps.isNotEmpty) {
            return hints;
          }
        }
      } on MissingPluginException {
        // Fallback ниже.
      } on PlatformException {
        // Fallback ниже.
      } catch (_) {
        // Fallback ниже.
      }
    }
    try {
      final rawBrand = await _brandProvider();
      return buildLocalOemHints(brandRaw: rawBrand);
    } catch (_) {
      return buildLocalOemHints();
    }
  }

  /// Открывает OEM-экран автозапуска (или экран приложения как fallback).
  Future<bool> openOemAutostartSettings() async {
    return _invokeBool('openOemAutostartSettings');
  }

  /// Открывает системный список оптимизации батареи.
  Future<bool> openBatteryOptimizationSettings() async {
    return _invokeBool('openBatteryOptimizationSettings');
  }

  /// Запрашивает исключение из оптимизации батареи для LAN Sync.
  Future<bool> requestIgnoreBatteryOptimization() async {
    return _invokeBool('requestIgnoreBatteryOptimization');
  }

  Future<bool> _invokeBool(String method) async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

int _intOf(dynamic raw, int fallback) {
  if (raw is int) {
    return raw;
  }
  if (raw is num) {
    return raw.toInt();
  }
  return fallback;
}
