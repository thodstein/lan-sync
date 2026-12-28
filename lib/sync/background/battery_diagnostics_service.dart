/// Диагностика фоновых ограничений Android и OEM-прошивок (Xiaomi/Huawei/
/// Samsung и др.): экономия заряда, запрет фоновой активности, отсутствие
/// исключения из оптимизации батареи. Сервис не меняет системные настройки
/// сам — он формирует понятные коды проблем и рекомендации для UI.
library;

import '../../core/utils/native_bridge.dart';

/// Сводка системных ограничений фоновой работы.
class BackgroundRestrictionInfo {
  const BackgroundRestrictionInfo({
    this.manufacturer = '',
    this.brand = '',
    this.model = '',
    this.sdkInt = 0,
    this.ignoringBatteryOptimizations = false,
    this.powerSaveMode = false,
    this.backgroundRestricted = false,
    this.isAndroid = false,
    this.readable = false,
  });

  final String manufacturer;
  final String brand;
  final String model;
  final int sdkInt;
  final bool ignoringBatteryOptimizations;
  final bool powerSaveMode;
  final bool backgroundRestricted;
  final bool isAndroid;

  /// Удалось ли прочитать данные через MethodChannel.
  final bool readable;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'manufacturer': manufacturer,
    'brand': brand,
    'model': model,
    'sdkInt': sdkInt,
    'ignoringBatteryOptimizations': ignoringBatteryOptimizations,
    'powerSaveMode': powerSaveMode,
    'backgroundRestricted': backgroundRestricted,
    'isAndroid': isAndroid,
    'readable': readable,
  };

  factory BackgroundRestrictionInfo.fromMap(Map<String, dynamic> map) {
    final sdkRaw = map['sdkInt'];
    return BackgroundRestrictionInfo(
      manufacturer: '${map['manufacturer'] ?? ''}'.trim(),
      brand: '${map['brand'] ?? ''}'.trim(),
      model: '${map['model'] ?? ''}'.trim(),
      sdkInt: sdkRaw is num ? sdkRaw.toInt() : 0,
      ignoringBatteryOptimizations: map['ignoringBatteryOptimizations'] == true,
      powerSaveMode: map['powerSaveMode'] == true,
      backgroundRestricted: map['backgroundRestricted'] == true,
      isAndroid: true,
      readable: true,
    );
  }
}

/// Код проблемы фоновой работы (для локализации в UI).
enum BackgroundIssueCode {
  batteryOptimizationIgnoredMissing,
  powerSaveMode,
  backgroundRestricted,
  aggressiveOem,
  dataSyncLimit,
}

/// Рекомендация по устранению ограничения.
class BackgroundRecommendation {
  const BackgroundRecommendation({
    required this.code,
    required this.title,
    required this.details,
    required this.actionUrl,
  });

  final BackgroundIssueCode code;
  final String title;
  final String details;

  /// `lansync://...` или системная подсказка; открывается в UI/настройках.
  final String actionUrl;
}

/// Итог диагностики.
class BackgroundDiagnosticsReport {
  const BackgroundDiagnosticsReport({
    required this.info,
    required this.issues,
    required this.recommendations,
    required this.score,
  });

  final BackgroundRestrictionInfo info;
  final List<BackgroundIssueCode> issues;
  final List<BackgroundRecommendation> recommendations;

  /// 0–100: чем выше, тем надёжнее фоновая работа.
  final int score;

  bool get healthy => issues.isEmpty;
}

/// Сервис диагностики фоновых ограничений.
class BatteryDiagnosticsService {
  BatteryDiagnosticsService({
    Future<Map<String, dynamic>?> Function()? nativeReader,
    bool? androidOverride,
  }) : _nativeReader = nativeReader ?? NativeBridge.getBackgroundRestrictions,
       _androidOverride = androidOverride;

  final Future<Map<String, dynamic>?> Function() _nativeReader;
  final bool? _androidOverride;

  static const Set<String> aggressiveOemBrands = <String>{
    'xiaomi',
    'redmi',
    'poco',
    'huawei',
    'honor',
    'samsung',
    'oppo',
    'realme',
    'oneplus',
    'vivo',
    'iqoo',
    'meizu',
    'transsion',
    'tecno',
    'infinix',
    'asus',
  };

  /// Читает системные ограничения. В тестовой среде/на Windows возвращает
  /// нечитаемую сводку без обращения к каналу.
  Future<BackgroundRestrictionInfo> inspect() async {
    if (_androidOverride == false) {
      return const BackgroundRestrictionInfo(isAndroid: false, readable: false);
    }
    try {
      final map = await _nativeReader();
      if (map == null || map.isEmpty) {
        return const BackgroundRestrictionInfo(
          isAndroid: false,
          readable: false,
        );
      }
      return BackgroundRestrictionInfo.fromMap(map);
    } catch (_) {
      return const BackgroundRestrictionInfo(isAndroid: false, readable: false);
    }
  }

  /// Проверяет, относится ли производитель к агрессивным OEM-прошивкам.
  static bool isAggressiveOem(BackgroundRestrictionInfo info) {
    final brand = info.brand.toLowerCase();
    final manufacturer = info.manufacturer.toLowerCase();
    for (final key in aggressiveOemBrands) {
      if (brand.contains(key) || manufacturer.contains(key)) {
        return true;
      }
    }
    return false;
  }

  /// Строит отчёт и рекомендации.
  Future<BackgroundDiagnosticsReport> diagnose() async {
    final info = await inspect();
    return evaluate(info);
  }

  static BackgroundDiagnosticsReport evaluate(BackgroundRestrictionInfo info) {
    final issues = <BackgroundIssueCode>[];
    final recommendations = <BackgroundRecommendation>[];
    if (!info.readable) {
      return BackgroundDiagnosticsReport(
        info: info,
        issues: const <BackgroundIssueCode>[],
        recommendations: const <BackgroundRecommendation>[],
        score: 100,
      );
    }
    if (!info.ignoringBatteryOptimizations) {
      issues.add(BackgroundIssueCode.batteryOptimizationIgnoredMissing);
      recommendations.add(
        const BackgroundRecommendation(
          code: BackgroundIssueCode.batteryOptimizationIgnoredMissing,
          title: 'Разрешите работу в фоне',
          details: 'Отключите оптимизацию батареи для LAN Sync, чтобы синхронизация и звонки не прерывались при выключенном экране.',
          actionUrl: 'lansync://settings/permissions',
        ),
      );
    }
    if (info.powerSaveMode) {
      issues.add(BackgroundIssueCode.powerSaveMode);
      recommendations.add(
        const BackgroundRecommendation(
          code: BackgroundIssueCode.powerSaveMode,
          title: 'Включена экономия заряда',
          details: 'Режим энергосбережения ограничивает сеть и фоновые задачи. На время большой синхронизации его лучше отключить или поставить зарядку.',
          actionUrl: 'lansync://settings/battery',
        ),
      );
    }
    if (info.backgroundRestricted) {
      issues.add(BackgroundIssueCode.backgroundRestricted);
      recommendations.add(
        const BackgroundRecommendation(
          code: BackgroundIssueCode.backgroundRestricted,
          title: 'Фоновая активность ограничена системой',
          details: 'В настройках приложения снимите ограничение фоновой активности и разрешите автозапуск.',
          actionUrl: 'lansync://settings/app',
        ),
      );
    }
    if (isAggressiveOem(info)) {
      issues.add(BackgroundIssueCode.aggressiveOem);
      recommendations.add(
        BackgroundRecommendation(
          code: BackgroundIssueCode.aggressiveOem,
          title:
              'Прошивка ${info.brand.isEmpty ? info.manufacturer : info.brand}',
          details: 'Разрешите автозапуск LAN Sync, снимите ограничение фоновой активности и закрепите приложение в списке недавних задач. Точные названия пунктов зависят от прошивки.',
          actionUrl: 'lansync://settings/oem',
        ),
      );
    }
    if (info.sdkInt >= 35) {
      issues.add(BackgroundIssueCode.dataSyncLimit);
      recommendations.add(
        const BackgroundRecommendation(
          code: BackgroundIssueCode.dataSyncLimit,
          title: 'Лимит фоновой службы Android 15+',
          details: 'Android ограничивает dataSync-службу 6 часами за 24 часа. После паузы просто откройте LAN Sync — таймер сбросится, а незавершённые передачи продолжатся.',
          actionUrl: 'lansync://settings/battery',
        ),
      );
    }
    var score = 100;
    for (final issue in issues) {
      switch (issue) {
        case BackgroundIssueCode.batteryOptimizationIgnoredMissing:
          score -= 30;
        case BackgroundIssueCode.powerSaveMode:
          score -= 15;
        case BackgroundIssueCode.backgroundRestricted:
          score -= 35;
        case BackgroundIssueCode.aggressiveOem:
          score -= 15;
        case BackgroundIssueCode.dataSyncLimit:
          score -= 5;
      }
    }
    if (score < 0) {
      score = 0;
    }
    return BackgroundDiagnosticsReport(
      info: info,
      issues: List<BackgroundIssueCode>.unmodifiable(issues),
      recommendations: List<BackgroundRecommendation>.unmodifiable(
        recommendations,
      ),
      score: score,
    );
  }
}
