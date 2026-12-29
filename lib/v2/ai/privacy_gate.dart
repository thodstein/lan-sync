/// Privacy Gate для гибридного AI LAN Sync v2.0.
///
/// Детерминированный шлюз перед каждым исходящим AI-запросом:
/// * [AiPrivacyLevel.strictLocal] — облако и Telegram-боты запрещены на
///   уровне кода (локальные провайдеры разрешены), директории
///   «Документы/Личное/Семья» по умолчанию работают только локально;
/// * [AiPrivacyLevel.sanitizedCloud] — удаление EXIF/XMP/GPS/IPTC, ресайз до
///   1024px по длинной стороне, маскирование PII в тексте (паспорт РФ,
///   банковские карты с проверкой Луна, телефоны, e-mail, СНИЛС/ИНН, дата
///   рождения в чувствительном контексте, ФИО в контексте паспорта) на
///   `[MASKED]`;
/// * [AiPrivacyLevel.fullCloud] — только при явном согласии пользователя
///   (`KvKeys.v2PrivacyConsentCloud`) и явном действии.
///
/// Аудит-журнал пишется в `privacy_audit_entries` без промптов, координат,
/// ключей и расшифрованных персональных данных.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/utils/path_sanitizer.dart';
import '../../sync/media/exif_sanitizer.dart';

/// Уровень приватности AI-запроса.
enum AiPrivacyLevel { strictLocal, sanitizedCloud, fullCloud }

extension AiPrivacyLevelX on AiPrivacyLevel {
  /// Строковое представление для БД/KV/JSON.
  String get wireName {
    switch (this) {
      case AiPrivacyLevel.strictLocal:
        return 'STRICT_LOCAL';
      case AiPrivacyLevel.sanitizedCloud:
        return 'SANITIZED_CLOUD';
      case AiPrivacyLevel.fullCloud:
        return 'FULL_CLOUD';
    }
  }

  String get displayNameRu {
    switch (this) {
      case AiPrivacyLevel.strictLocal:
        return 'Строго локально';
      case AiPrivacyLevel.sanitizedCloud:
        return 'Облако после очистки';
      case AiPrivacyLevel.fullCloud:
        return 'Полное облако';
    }
  }

  String get descriptionRu {
    switch (this) {
      case AiPrivacyLevel.strictLocal:
        return 'Только локальные модели: облачные API и Telegram-боты '
            'заблокированы.';
      case AiPrivacyLevel.sanitizedCloud:
        return 'Удаляются EXIF/GPS/XMP, изображения сжимаются до 1024px, '
            'персональные данные маскируются.';
      case AiPrivacyLevel.fullCloud:
        return 'Оригинальный запрос и метаданные уходят в облако только по '
            'явному согласию и явному действию пользователя.';
    }
  }

  int get severity {
    switch (this) {
      case AiPrivacyLevel.strictLocal:
        return 0;
      case AiPrivacyLevel.sanitizedCloud:
        return 1;
      case AiPrivacyLevel.fullCloud:
        return 2;
    }
  }

  String toJson() => wireName;

  static AiPrivacyLevel? tryParse(String? raw) {
    if (raw == null) {
      return null;
    }
    final normalized = raw.trim().toLowerCase().replaceAll(
      RegExp(r'[\s_\-]+'),
      '',
    );
    switch (normalized) {
      case 'strictlocal':
      case 'strict':
      case 'local':
        return AiPrivacyLevel.strictLocal;
      case 'sanitizedcloud':
      case 'sanitized':
      case 'sanitisedcloud':
        return AiPrivacyLevel.sanitizedCloud;
      case 'fullcloud':
      case 'full':
      case 'rawcloud':
        return AiPrivacyLevel.fullCloud;
      default:
        return null;
    }
  }

  static AiPrivacyLevel parse(
    String? raw, {
    AiPrivacyLevel fallback = AiPrivacyLevel.sanitizedCloud,
  }) {
    return tryParse(raw) ?? fallback;
  }

  static AiPrivacyLevel moreRestrictive(AiPrivacyLevel a, AiPrivacyLevel b) {
    return a.severity <= b.severity ? a : b;
  }
}

/// Конфигурация Privacy Gate (не содержит секретов, сериализуется в KV
/// `KvKeys.v2PrivacyGateConfig`).
class PrivacyGateConfig {
  const PrivacyGateConfig({
    this.sensitiveDirectories = defaultSensitiveDirectories,
    this.defaultLevel = AiPrivacyLevel.sanitizedCloud,
    this.whitelistDirectories = const <String>[],
    this.maxImageSide = defaultMaxImageSide,
    this.cloudEnabled = true,
    this.telegramBotsAllowed = false,
    this.piiExtraPatterns = const <String>[],
    this.blockedExtensions = defaultBlockedExtensions,
    this.blockedCategories = const <String>[],
    this.sensitiveCategories = defaultSensitiveCategories,
    this.maskPii = true,
    this.auditRetentionLimit = defaultAuditRetentionLimit,
    this.auditEnabled = true,
  });

  static const List<String> defaultSensitiveDirectories = <String>[
    'Документы',
    'Личное',
    'Семья',
  ];

  static const int defaultMaxImageSide = 1024;
  static const int defaultAuditRetentionLimit = 500;

  static const List<String> defaultBlockedExtensions = <String>[
    'key',
    'pem',
    'p12',
    'pfx',
    'jks',
    'kdbx',
    'keystore',
    'env',
    'sqlite',
    'db',
  ];

  static const List<String> defaultSensitiveCategories = <String>[
    'documents',
    'passwords',
    'banking',
    'identity',
  ];

  final List<String> sensitiveDirectories;
  final AiPrivacyLevel defaultLevel;
  final List<String> whitelistDirectories;
  final int maxImageSide;
  final bool cloudEnabled;
  final bool telegramBotsAllowed;
  final List<String> piiExtraPatterns;
  final List<String> blockedExtensions;
  final List<String> blockedCategories;
  final List<String> sensitiveCategories;
  final bool maskPii;
  final int auditRetentionLimit;
  final bool auditEnabled;

  PrivacyGateConfig copyWith({
    List<String>? sensitiveDirectories,
    AiPrivacyLevel? defaultLevel,
    List<String>? whitelistDirectories,
    int? maxImageSide,
    bool? cloudEnabled,
    bool? telegramBotsAllowed,
    List<String>? piiExtraPatterns,
    List<String>? blockedExtensions,
    List<String>? blockedCategories,
    List<String>? sensitiveCategories,
    bool? maskPii,
    int? auditRetentionLimit,
    bool? auditEnabled,
  }) {
    return PrivacyGateConfig(
      sensitiveDirectories: sensitiveDirectories ?? this.sensitiveDirectories,
      defaultLevel: defaultLevel ?? this.defaultLevel,
      whitelistDirectories: whitelistDirectories ?? this.whitelistDirectories,
      maxImageSide: maxImageSide ?? this.maxImageSide,
      cloudEnabled: cloudEnabled ?? this.cloudEnabled,
      telegramBotsAllowed: telegramBotsAllowed ?? this.telegramBotsAllowed,
      piiExtraPatterns: piiExtraPatterns ?? this.piiExtraPatterns,
      blockedExtensions: blockedExtensions ?? this.blockedExtensions,
      blockedCategories: blockedCategories ?? this.blockedCategories,
      sensitiveCategories: sensitiveCategories ?? this.sensitiveCategories,
      maskPii: maskPii ?? this.maskPii,
      auditRetentionLimit: auditRetentionLimit ?? this.auditRetentionLimit,
      auditEnabled: auditEnabled ?? this.auditEnabled,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'sensitiveDirectories': sensitiveDirectories,
      'defaultLevel': defaultLevel.wireName,
      'whitelistDirectories': whitelistDirectories,
      'maxImageSide': maxImageSide,
      'cloudEnabled': cloudEnabled,
      'telegramBotsAllowed': telegramBotsAllowed,
      'piiExtraPatterns': piiExtraPatterns,
      'blockedExtensions': blockedExtensions,
      'blockedCategories': blockedCategories,
      'sensitiveCategories': sensitiveCategories,
      'maskPii': maskPii,
      'auditRetentionLimit': auditRetentionLimit,
      'auditEnabled': auditEnabled,
    };
  }

  factory PrivacyGateConfig.fromJson(Map<String, Object?> json) {
    const defaults = PrivacyGateConfig();
    List<String> strings(Object? value, List<String> fallback) {
      if (value is List) {
        return value
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      }
      return fallback;
    }

    int intValue(Object? value, int fallback, {int min = 1, int max = 100000}) {
      final parsed = value is int
          ? value
          : int.tryParse(value?.toString() ?? '');
      if (parsed == null) {
        return fallback;
      }
      return parsed.clamp(min, max);
    }

    bool boolValue(Object? value, bool fallback) {
      if (value is bool) {
        return value;
      }
      if (value is num) {
        return value != 0;
      }
      final raw = value?.toString().trim().toLowerCase();
      if (raw == 'true' || raw == '1' || raw == 'yes') {
        return true;
      }
      if (raw == 'false' || raw == '0' || raw == 'no') {
        return false;
      }
      return fallback;
    }

    return PrivacyGateConfig(
      sensitiveDirectories: strings(
        json['sensitiveDirectories'],
        defaults.sensitiveDirectories,
      ),
      defaultLevel: AiPrivacyLevelX.parse(
        json['defaultLevel']?.toString(),
        fallback: defaults.defaultLevel,
      ),
      whitelistDirectories: strings(
        json['whitelistDirectories'],
        defaults.whitelistDirectories,
      ),
      maxImageSide: intValue(
        json['maxImageSide'],
        defaults.maxImageSide,
        min: 64,
        max: 4096,
      ),
      cloudEnabled: boolValue(json['cloudEnabled'], defaults.cloudEnabled),
      telegramBotsAllowed: boolValue(
        json['telegramBotsAllowed'],
        defaults.telegramBotsAllowed,
      ),
      piiExtraPatterns: strings(
        json['piiExtraPatterns'],
        defaults.piiExtraPatterns,
      ),
      blockedExtensions: strings(
        json['blockedExtensions'],
        defaults.blockedExtensions,
      ),
      blockedCategories: strings(
        json['blockedCategories'],
        defaults.blockedCategories,
      ),
      sensitiveCategories: strings(
        json['sensitiveCategories'],
        defaults.sensitiveCategories,
      ),
      maskPii: boolValue(json['maskPii'], defaults.maskPii),
      auditRetentionLimit: intValue(
        json['auditRetentionLimit'],
        defaults.auditRetentionLimit,
        min: 0,
        max: 100000,
      ),
      auditEnabled: boolValue(json['auditEnabled'], defaults.auditEnabled),
    );
  }
}

/// Входное изображение для Privacy Gate / AI-запроса.
class PrivacyImageInput {
  const PrivacyImageInput({
    required this.bytes,
    this.mimeType = 'image/jpeg',
    this.metadata = const <String, Object?>{},
    this.relativePath,
    this.category,
    this.fileName,
  });

  final Uint8List bytes;
  final String mimeType;
  final Map<String, Object?> metadata;
  final String? relativePath;
  final String? category;
  final String? fileName;

  PrivacyImageInput copyWith({
    Uint8List? bytes,
    String? mimeType,
    Map<String, Object?>? metadata,
    String? relativePath,
    String? category,
    String? fileName,
  }) {
    return PrivacyImageInput(
      bytes: bytes ?? this.bytes,
      mimeType: mimeType ?? this.mimeType,
      metadata: metadata ?? this.metadata,
      relativePath: relativePath ?? this.relativePath,
      category: category ?? this.category,
      fileName: fileName ?? this.fileName,
    );
  }
}

/// Результат маскирования текста.
class MaskedTextResult {
  const MaskedTextResult({
    required this.text,
    required this.masks,
    required this.replacements,
  });

  final String text;
  final List<String> masks;
  final int replacements;

  bool get changed => replacements > 0;
}

/// Результат очистки изображения Privacy Gate.
class PrivacyImageSanitization {
  const PrivacyImageSanitization({
    required this.bytes,
    required this.format,
    required this.width,
    required this.height,
    required this.resized,
    required this.metadataRemoved,
    required this.originalBytes,
  });

  final Uint8List bytes;
  final String format;
  final int width;
  final int height;
  final bool resized;
  final bool metadataRemoved;
  final int originalBytes;
}

/// Ошибка очистки изображения (без деталей содержимого).
class PrivacySanitizationException implements Exception {
  const PrivacySanitizationException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() => 'PrivacySanitizationException($code)';
}

/// Решение Privacy Gate по конкретному запросу.
class PrivacyGateDecision {
  const PrivacyGateDecision({
    required this.allowed,
    required this.level,
    required this.providerAllowed,
    required this.sanitizedPrompt,
    this.sanitizedHistory = const <String>[],
    this.sanitizedImages = const <PrivacyImageInput>[],
    this.masks = const <String>[],
    required this.reason,
    required this.auditSummary,
  });

  final bool allowed;
  final AiPrivacyLevel level;
  final bool providerAllowed;
  final String sanitizedPrompt;
  final List<String> sanitizedHistory;
  final List<PrivacyImageInput> sanitizedImages;
  final List<String> masks;
  final String reason;
  final String auditSummary;

  bool get blocked => !allowed;

  Uint8List? get sanitizedImageBytes =>
      sanitizedImages.isEmpty ? null : sanitizedImages.first.bytes;

  Map<String, Object?> get sanitizedMetadata => sanitizedImages.isEmpty
      ? const <String, Object?>{}
      : sanitizedImages.first.metadata;
}

/// Строка матрицы Privacy Gate для UI.
class PrivacyGateMatrixRow {
  const PrivacyGateMatrixRow({
    required this.level,
    required this.titleRu,
    required this.cloudAllowed,
    required this.telegramAllowed,
    required this.localAllowed,
    required this.requiresCloudConsent,
    required this.requiresExplicitAction,
    required this.maskingRu,
    required this.defaultUsageRu,
  });

  final AiPrivacyLevel level;
  final String titleRu;
  final bool cloudAllowed;
  final bool telegramAllowed;
  final bool localAllowed;
  final bool requiresCloudConsent;
  final bool requiresExplicitAction;
  final String maskingRu;
  final String defaultUsageRu;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'level': level.wireName,
      'titleRu': titleRu,
      'cloudAllowed': cloudAllowed,
      'telegramAllowed': telegramAllowed,
      'localAllowed': localAllowed,
      'requiresCloudConsent': requiresCloudConsent,
      'requiresExplicitAction': requiresExplicitAction,
      'maskingRu': maskingRu,
      'defaultUsageRu': defaultUsageRu,
    };
  }
}

/// Матрица «уровень → облако/боты/локально/что маскируется» для UI.
class PrivacyGateMatrix {
  PrivacyGateMatrix._();

  static const List<PrivacyGateMatrixRow> rows = <PrivacyGateMatrixRow>[
    PrivacyGateMatrixRow(
      level: AiPrivacyLevel.strictLocal,
      titleRu: 'Строго локально',
      cloudAllowed: false,
      telegramAllowed: false,
      localAllowed: true,
      requiresCloudConsent: false,
      requiresExplicitAction: false,
      maskingRu: 'Маскирование не требуется: данные не покидают устройство.',
      defaultUsageRu:
          'Документы, Личное, Семья, пароли, сканы, '
          'приватные фото.',
    ),
    PrivacyGateMatrixRow(
      level: AiPrivacyLevel.sanitizedCloud,
      titleRu: 'Облако после очистки',
      cloudAllowed: true,
      telegramAllowed: true,
      localAllowed: true,
      requiresCloudConsent: true,
      requiresExplicitAction: false,
      maskingRu:
          'EXIF/GPS/XMP/IPTC удаляются, ресайз до 1024px, паспорт, '
          'карты, телефоны, e-mail, СНИЛС/ИНН, дата рождения, ФИО → [MASKED].',
      defaultUsageRu: 'Обычные фотографии и общие вопросы.',
    ),
    PrivacyGateMatrixRow(
      level: AiPrivacyLevel.fullCloud,
      titleRu: 'Полное облако',
      cloudAllowed: true,
      telegramAllowed: true,
      localAllowed: true,
      requiresCloudConsent: true,
      requiresExplicitAction: true,
      maskingRu: 'Без маскирования: требуется явное согласие и явное действие.',
      defaultUsageRu: 'Только по явному подтверждению пользователя.',
    ),
  ];

  static PrivacyGateMatrixRow rowFor(AiPrivacyLevel level) {
    return rows.firstWhere((row) => row.level == level);
  }

  static List<Map<String, Object?>> toJson() {
    return rows.map((row) => row.toJson()).toList(growable: false);
  }
}

/// Privacy Gate: единственная точка принятия решений о передаче данных
/// внешним AI-провайдерам и Telegram-ботам.
class PrivacyGate {
  PrivacyGate({
    required this.db,
    PrivacyGateConfig? config,
    DateTime Function()? now,
  }) : _configOverride = config,
       _now = now ?? DateTime.now;

  final AppDatabase db;
  final PrivacyGateConfig? _configOverride;
  final DateTime Function() _now;
  int _auditCounter = 0;
  final math.Random _random = math.Random();

  static const Set<String> _localKinds = <String>{
    'ollama',
    'lmstudio',
    'mistralrs',
    'llamacpp',
  };

  Future<PrivacyGateConfig> loadConfig() async {
    final raw = await db.getKv(KvKeys.v2PrivacyGateConfig);
    if (raw == null || raw.trim().isEmpty) {
      return const PrivacyGateConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return PrivacyGateConfig.fromJson(
          decoded.map((key, value) => MapEntry(key.toString(), value)),
        );
      }
    } catch (_) {
      // Повреждённый JSON — возвращаем безопасные значения по умолчанию.
    }
    return const PrivacyGateConfig();
  }

  Future<void> saveConfig(PrivacyGateConfig config) async {
    await db.setKv(KvKeys.v2PrivacyGateConfig, jsonEncode(config.toJson()));
  }

  Future<bool> cloudConsentGranted() async {
    return _readConsent(KvKeys.v2PrivacyConsentCloud);
  }

  Future<void> setCloudConsent(bool granted) async {
    await db.setKv(KvKeys.v2PrivacyConsentCloud, granted ? 'true' : 'false');
  }

  Future<bool> telegramConsentGranted() async {
    return _readConsent(KvKeys.v2PrivacyConsentTelegram);
  }

  Future<void> setTelegramConsent(bool granted) async {
    await db.setKv(KvKeys.v2PrivacyConsentTelegram, granted ? 'true' : 'false');
  }

  Future<bool> _readConsent(String key) async {
    final value = await db.getKv(key);
    final normalized = value?.trim().toLowerCase();
    return normalized == 'true' || normalized == '1' || normalized == 'yes';
  }

  /// Маскирует PII в тексте детерминированно, не затрагивая остальной текст.
  /// Маскирует PII в тексте детерминированно, не затрагивая остальной текст.
  MaskedTextResult maskPromptText(String text, {PrivacyGateConfig? config}) {
    final cfg = config ?? _configOverride ?? const PrivacyGateConfig();
    return _PiiMasker.mask(text, cfg);
  }

  /// Очищает изображение для SANITIZED_CLOUD: удаляет EXIF/XMP/GPS/IPTC,
  /// ресайзит до [maxImageSide] по длинной стороне и перекодирует в JPEG.
  PrivacyImageSanitization sanitizeImageBytes(
    Uint8List bytes, {
    int maxImageSide = PrivacyGateConfig.defaultMaxImageSide,
  }) {
    if (bytes.isEmpty) {
      throw const PrivacySanitizationException('empty_image');
    }
    final limitedSide = maxImageSide.clamp(64, 4096);
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded != null) {
        var image = img.bakeOrientation(decoded);
        var resized = false;
        final longSide = math.max(image.width, image.height);
        if (longSide > limitedSide) {
          final scale = limitedSide / longSide;
          final newWidth = math.max(1, (image.width * scale).round());
          final newHeight = math.max(1, (image.height * scale).round());
          image = img.copyResize(
            image,
            width: newWidth,
            height: newHeight,
            interpolation: img.Interpolation.linear,
          );
          resized = true;
        }
        var encoded = Uint8List.fromList(img.encodeJpg(image, quality: 84));
        if (containsMetadataMarkers(encoded) ||
            ExifSanitizer.hasExifGps(encoded)) {
          encoded = ExifSanitizer.sanitizeBytes(encoded);
        }
        if (containsMetadataMarkers(encoded) ||
            ExifSanitizer.hasExifGps(encoded)) {
          throw const PrivacySanitizationException('metadata_strip_failed');
        }
        return PrivacyImageSanitization(
          bytes: encoded,
          format: 'jpeg',
          width: image.width,
          height: image.height,
          resized: resized,
          metadataRemoved: true,
          originalBytes: bytes.length,
        );
      }
    } on PrivacySanitizationException {
      rethrow;
    } catch (_) {
      // Повреждённый/неподдерживаемый декодером файл пробуем очистить
      // структурно ниже.
    }
    final known =
        ExifSanitizer.isJpeg(bytes) ||
        ExifSanitizer.isPng(bytes) ||
        ExifSanitizer.isWebp(bytes);
    if (!known) {
      throw const PrivacySanitizationException('unsupported_image_format');
    }
    final cleaned = ExifSanitizer.sanitizeBytes(bytes);
    if (containsMetadataMarkers(cleaned) || ExifSanitizer.hasExifGps(cleaned)) {
      throw const PrivacySanitizationException('metadata_strip_failed');
    }
    final format = ExifSanitizer.isJpeg(cleaned)
        ? 'jpeg'
        : ExifSanitizer.isPng(cleaned)
        ? 'png'
        : 'webp';
    return PrivacyImageSanitization(
      bytes: cleaned,
      format: format,
      width: 0,
      height: 0,
      resized: false,
      metadataRemoved: true,
      originalBytes: bytes.length,
    );
  }

  /// Структурная проверка наличия EXIF/XMP/IPTC/текстовых метаданных.
  static bool containsMetadataMarkers(Uint8List bytes) {
    if (ExifSanitizer.isJpeg(bytes)) {
      var pos = 2;
      while (pos + 4 <= bytes.length) {
        if (bytes[pos] != 0xFF) {
          return false;
        }
        while (pos < bytes.length && bytes[pos] == 0xFF) {
          pos++;
        }
        if (pos >= bytes.length) {
          return false;
        }
        final marker = bytes[pos++];
        if (marker == 0xD9 || marker == 0xDA) {
          return false;
        }
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          continue;
        }
        if (pos + 2 > bytes.length) {
          return false;
        }
        final length = (bytes[pos] << 8) | bytes[pos + 1];
        if (length < 2 || pos + length > bytes.length) {
          return false;
        }
        // APP1 (EXIF/XMP), APP13 (IPTC) и COM-комментарии.
        if (marker == 0xE1 || marker == 0xED || marker == 0xFE) {
          return true;
        }
        pos += length;
      }
      return false;
    }
    if (ExifSanitizer.isPng(bytes)) {
      const metadataChunks = <String>{'eXIf', 'tEXt', 'iTXt', 'zTXt', 'tIME'};
      var pos = 8;
      while (pos + 12 <= bytes.length) {
        final length =
            ((bytes[pos] << 24) |
                (bytes[pos + 1] << 16) |
                (bytes[pos + 2] << 8) |
                bytes[pos + 3]) &
            0xFFFFFFFF;
        if (pos + 12 + length > bytes.length) {
          return false;
        }
        final type = String.fromCharCodes(bytes, pos + 4, pos + 8);
        if (metadataChunks.contains(type)) {
          return true;
        }
        pos += 12 + length;
        if (type == 'IEND') {
          return false;
        }
      }
      return false;
    }
    if (ExifSanitizer.isWebp(bytes)) {
      var pos = 12;
      while (pos + 8 <= bytes.length) {
        final fourcc = String.fromCharCodes(bytes, pos, pos + 4);
        if (fourcc == 'EXIF' || fourcc == 'XMP ') {
          return true;
        }
        final size =
            (bytes[pos + 4] |
                (bytes[pos + 5] << 8) |
                (bytes[pos + 6] << 16) |
                (bytes[pos + 7] << 24)) &
            0xFFFFFFFF;
        final padded = size.isOdd ? size + 1 : size;
        pos += 8 + padded;
      }
      return false;
    }
    // Неизвестный формат: ищем сигнатуры EXIF/XMP в сырых байтах.
    final ascii = latin1.decode(bytes, allowInvalid: true);
    return ascii.contains('Exif\x00\x00') ||
        ascii.contains('<x:xmpmeta') ||
        ascii.contains('http://ns.adobe.com/xap');
  }

  /// Основная проверка Privacy Gate перед сетевым AI-вызовом.
  Future<PrivacyGateDecision> evaluate({
    required String action,
    AiPrivacyLevel? requestedLevel,
    String? providerId,
    String? providerKind,
    bool providerIsCloud = false,
    bool providerIsLocal = false,
    bool providerIsTelegram = false,
    String prompt = '',
    List<String> history = const <String>[],
    List<PrivacyImageInput> images = const <PrivacyImageInput>[],
    String? relativePath,
    String? rootDirectory,
    String? fullPath,
    String? category,
    String? privacyOverride,
    bool explicitUserAction = false,
    bool? cloudConsentOverride,
    bool? telegramConsentOverride,
    bool recordAudit = true,
    bool Function()? networkGuard,
  }) async {
    final config = _configOverride ?? await loadConfig();
    final kindKey = (providerKind ?? '').trim().toLowerCase().replaceAll(
      RegExp(r'[\s_\-]+'),
      '',
    );
    final isTelegram =
        providerIsTelegram || kindKey == 'telegrambot' || kindKey == 'telegram';
    final isLocal = providerIsLocal || _localKinds.contains(kindKey);
    final isCloud = providerIsCloud || (!isLocal && !isTelegram);
    final requested = requestedLevel ?? config.defaultLevel;

    // --- Политика путей и белый список директорий ---
    var pathBlocked = false;
    String? pathBlockReason;
    var pathStrict = false;
    var pathStrictPriority = 0;
    String? pathStrictReason;

    final sensitiveDirs = config.sensitiveDirectories
        .map((dir) => dir.trim().toLowerCase())
        .where((dir) => dir.isNotEmpty)
        .toSet();
    final blockedExtensions = config.blockedExtensions
        .map((ext) => ext.trim().toLowerCase().replaceFirst('.', ''))
        .where((ext) => ext.isNotEmpty)
        .toSet();
    final blockedCategories = config.blockedCategories
        .map((c) => c.trim().toLowerCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    final sensitiveCategories = config.sensitiveCategories
        .map((c) => c.trim().toLowerCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    final whitelist = config.whitelistDirectories
        .map(
          (dir) =>
              PathSanitizer.splitRelativeSegments(dir)
                  .map((s) => s.toLowerCase())
                  .toList(growable: false),
        )
        .where((parts) => parts.isNotEmpty)
        .toList(growable: false);

    void noteStrict(String code, int priority) {
      if (!pathStrict || priority > pathStrictPriority) {
        pathStrict = true;
        pathStrictPriority = priority;
        pathStrictReason = code;
      }
    }

    void checkExtension(String fileName) {
      final dot = fileName.lastIndexOf('.');
      if (dot > 0 && dot < fileName.length - 1) {
        final extension = fileName.substring(dot + 1).toLowerCase();
        if (blockedExtensions.contains(extension)) {
          noteStrict('blocked_extension', 4);
        }
      }
    }

    void checkRelativePath(String? rawPath, {String? fileNameOverride}) {
      if (pathBlocked) {
        return;
      }
      final normalized = rawPath?.trim() ?? '';
      if (normalized.isEmpty) {
        if (fileNameOverride != null && fileNameOverride.trim().isNotEmpty) {
          checkExtension(fileNameOverride.trim());
        }
        return;
      }
      if (!PathSanitizer.isSafeRelativePath(normalized)) {
        pathBlocked = true;
        pathBlockReason = 'path_outside_root';
        return;
      }
      final segments = PathSanitizer.splitRelativeSegments(normalized);
      final lowerSegments = segments
          .map((segment) => segment.toLowerCase())
          .toList(growable: false);
      if (lowerSegments.any(sensitiveDirs.contains)) {
        noteStrict('sensitive_directory', 5);
      }
      checkExtension(fileNameOverride ?? PathSanitizer.fileNameOf(normalized));
      if (whitelist.isNotEmpty) {
        final allowed = whitelist.any((prefix) {
          if (prefix.length > lowerSegments.length) {
            return false;
          }
          for (var i = 0; i < prefix.length; i++) {
            if (lowerSegments[i] != prefix[i]) {
              return false;
            }
          }
          return true;
        });
        if (!allowed) {
          noteStrict('not_in_whitelist', 3);
        }
      }
    }

    void checkCategory(String? rawCategory) {
      if (pathBlocked || rawCategory == null) {
        return;
      }
      final normalizedCategory = rawCategory.trim().toLowerCase();
      if (normalizedCategory.isEmpty) {
        return;
      }
      if (blockedCategories.contains(normalizedCategory)) {
        noteStrict('blocked_category', 4);
      } else if (sensitiveCategories.contains(normalizedCategory)) {
        noteStrict('sensitive_category', 4);
      }
    }

    if (fullPath != null &&
        fullPath.trim().isNotEmpty &&
        rootDirectory != null &&
        rootDirectory.trim().isNotEmpty) {
      if (!_isWithinRoot(rootDirectory, fullPath)) {
        pathBlocked = true;
        pathBlockReason = 'path_outside_root';
      }
    }

    checkRelativePath(relativePath);
    checkCategory(category);
    for (final image in images) {
      checkRelativePath(image.relativePath, fileNameOverride: image.fileName);
      checkCategory(image.category);
    }

    // --- Определение эффективного уровня ---
    final override = AiPrivacyLevelX.tryParse(privacyOverride);
    var policy = AiPrivacyLevel.fullCloud;
    var reason = 'allowed';
    if (override == AiPrivacyLevel.strictLocal) {
      policy = AiPrivacyLevel.strictLocal;
      reason = 'privacy_override_strict_local';
    } else if (pathStrict) {
      policy = override ?? AiPrivacyLevel.strictLocal;
      reason = override == null
          ? 'strict_local_${pathStrictReason ?? 'sensitive_path'}'
          : 'privacy_override_${override.wireName.toLowerCase()}';
    } else if (override != null) {
      policy = override;
      reason = 'privacy_override_${override.wireName.toLowerCase()}';
    }
    final effective = AiPrivacyLevelX.moreRestrictive(requested, policy);

    PrivacyGateDecision block(String code) {
      final summary = _auditSummary(
        action: action,
        level: effective,
        providerId: providerId,
        prompt: prompt,
        imageCount: images.length,
        masks: const <String>[],
        allowed: false,
      );
      final decision = PrivacyGateDecision(
        allowed: false,
        level: effective,
        providerAllowed: false,
        sanitizedPrompt: '',
        masks: const <String>[],
        reason: code,
        auditSummary: summary,
      );
      return decision;
    }

    if (pathBlocked) {
      final decision = block(pathBlockReason ?? 'path_outside_root');
      if (recordAudit) {
        await _recordAudit(
          config: config,
          action: action,
          providerId: providerId,
          allowed: false,
          reason: decision.reason,
          summary: decision.auditSummary,
        );
      }
      return decision;
    }

    // --- STRICT_LOCAL: аппаратный/кодовый запрет сети для облака/ботов ---
    if (effective == AiPrivacyLevel.strictLocal) {
      if (isCloud || isTelegram) {
        // Даже если сетевой callback разрешает сеть, strict_local запрещает
        // внешние вызовы; callback проверяется на уровне политики.
        networkGuard?.call();
        final code = isTelegram
            ? 'strict_local_blocks_telegram'
            : (reason == 'allowed' ? 'strict_local_blocks_cloud' : reason);
        final decision = block(isCloud && reason != 'allowed' ? reason : code);
        if (recordAudit) {
          await _recordAudit(
            config: config,
            action: action,
            providerId: providerId,
            allowed: false,
            reason: decision.reason,
            summary: decision.auditSummary,
          );
        }
        return decision;
      }
      // Локальный провайдер разрешён: данные не покидают устройство.
      final decision = PrivacyGateDecision(
        allowed: true,
        level: AiPrivacyLevel.strictLocal,
        providerAllowed: true,
        sanitizedPrompt: prompt,
        sanitizedHistory: history,
        sanitizedImages: images,
        masks: const <String>[],
        reason: reason == 'allowed' ? 'strict_local_allowed' : reason,
        auditSummary: _auditSummary(
          action: action,
          level: AiPrivacyLevel.strictLocal,
          providerId: providerId,
          prompt: prompt,
          imageCount: images.length,
          masks: const <String>[],
          allowed: true,
        ),
      );
      if (recordAudit) {
        await _recordAudit(
          config: config,
          action: action,
          providerId: providerId,
          allowed: true,
          reason: decision.reason,
          summary: decision.auditSummary,
        );
      }
      return decision;
    }

    // --- Проверка согласий/разрешений для внешних провайдеров ---
    final external = isCloud || isTelegram;
    if (external) {
      if (!isLocal) {
        if (networkGuard != null && !networkGuard()) {
          final decision = block('network_disabled');
          if (recordAudit) {
            await _recordAudit(
              config: config,
              action: action,
              providerId: providerId,
              allowed: false,
              reason: decision.reason,
              summary: decision.auditSummary,
            );
          }
          return decision;
        }
      }
      if (isCloud) {
        if (!config.cloudEnabled) {
          final decision = block('cloud_disabled');
          if (recordAudit) {
            await _recordAudit(
              config: config,
              action: action,
              providerId: providerId,
              allowed: false,
              reason: decision.reason,
              summary: decision.auditSummary,
            );
          }
          return decision;
        }
        final consent = cloudConsentOverride ?? await cloudConsentGranted();
        if (!consent) {
          final decision = block('cloud_consent_required');
          if (recordAudit) {
            await _recordAudit(
              config: config,
              action: action,
              providerId: providerId,
              allowed: false,
              reason: decision.reason,
              summary: decision.auditSummary,
            );
          }
          return decision;
        }
      }
      if (isTelegram) {
        if (!config.telegramBotsAllowed) {
          final decision = block('telegram_bots_disabled');
          if (recordAudit) {
            await _recordAudit(
              config: config,
              action: action,
              providerId: providerId,
              allowed: false,
              reason: decision.reason,
              summary: decision.auditSummary,
            );
          }
          return decision;
        }
        final consent =
            telegramConsentOverride ?? await telegramConsentGranted();
        if (!consent) {
          final decision = block('telegram_consent_required');
          if (recordAudit) {
            await _recordAudit(
              config: config,
              action: action,
              providerId: providerId,
              allowed: false,
              reason: decision.reason,
              summary: decision.auditSummary,
            );
          }
          return decision;
        }
      }
      if (effective == AiPrivacyLevel.fullCloud && !explicitUserAction) {
        final decision = block('explicit_user_action_required');
        if (recordAudit) {
          await _recordAudit(
            config: config,
            action: action,
            providerId: providerId,
            allowed: false,
            reason: decision.reason,
            summary: decision.auditSummary,
          );
        }
        return decision;
      }
    }

    // --- Санитизация ---
    if (effective == AiPrivacyLevel.sanitizedCloud) {
      final maskedPrompt = maskPromptText(prompt, config: config);
      final sanitizedHistory = <String>[];
      final masks = <String>[...maskedPrompt.masks];
      for (final entry in history) {
        final masked = maskPromptText(entry, config: config);
        sanitizedHistory.add(masked.text);
        for (final mask in masked.masks) {
          if (!masks.contains(mask)) {
            masks.add(mask);
          }
        }
      }
      final sanitizedImages = <PrivacyImageInput>[];
      try {
        for (final image in images) {
          final result = sanitizeImageBytes(
            image.bytes,
            maxImageSide: config.maxImageSide,
          );
          sanitizedImages.add(
            PrivacyImageInput(
              bytes: result.bytes,
              mimeType: result.format == 'jpeg'
                  ? 'image/jpeg'
                  : 'image/${result.format}',
              metadata: <String, Object?>{
                'sanitized': true,
                'format': result.format,
                'width': result.width,
                'height': result.height,
                'resized': result.resized,
                'metadataRemoved': result.metadataRemoved,
                'originalBytes': result.originalBytes,
                'sizeBytes': result.bytes.length,
              },
              relativePath: image.relativePath,
              category: image.category,
              fileName: image.fileName,
            ),
          );
        }
      } on PrivacySanitizationException catch (error) {
        final decision = block('image_sanitization_failed:${error.code}');
        if (recordAudit) {
          await _recordAudit(
            config: config,
            action: action,
            providerId: providerId,
            allowed: false,
            reason: decision.reason,
            summary: decision.auditSummary,
          );
        }
        return decision;
      }
      if (sanitizedImages.isNotEmpty && !masks.contains('image_metadata')) {
        masks.add('image_metadata');
      }
      final decision = PrivacyGateDecision(
        allowed: true,
        level: AiPrivacyLevel.sanitizedCloud,
        providerAllowed: true,
        sanitizedPrompt: maskedPrompt.text,
        sanitizedHistory: sanitizedHistory,
        sanitizedImages: sanitizedImages,
        masks: List<String>.unmodifiable(masks),
        reason: reason,
        auditSummary: _auditSummary(
          action: action,
          level: AiPrivacyLevel.sanitizedCloud,
          providerId: providerId,
          prompt: prompt,
          imageCount: images.length,
          masks: masks,
          allowed: true,
        ),
      );
      if (recordAudit) {
        await _recordAudit(
          config: config,
          action: action,
          providerId: providerId,
          allowed: true,
          reason: decision.reason,
          summary: decision.auditSummary,
        );
      }
      return decision;
    }

    // FULL_CLOUD (или локальный провайдер на уровне fullCloud) — оригинал.
    final decision = PrivacyGateDecision(
      allowed: true,
      level: AiPrivacyLevel.fullCloud,
      providerAllowed: true,
      sanitizedPrompt: prompt,
      sanitizedHistory: history,
      sanitizedImages: images,
      masks: const <String>[],
      reason: reason,
      auditSummary: _auditSummary(
        action: action,
        level: AiPrivacyLevel.fullCloud,
        providerId: providerId,
        prompt: prompt,
        imageCount: images.length,
        masks: const <String>[],
        allowed: true,
      ),
    );
    if (recordAudit) {
      await _recordAudit(
        config: config,
        action: action,
        providerId: providerId,
        allowed: true,
        reason: decision.reason,
        summary: decision.auditSummary,
      );
    }
    return decision;
  }

  static bool _isWithinRoot(String root, String candidate) {
    var normalizedRoot = p.normalize(root);
    var normalizedCandidate = p.normalize(candidate);
    if (p.isAbsolute(root) != p.isAbsolute(candidate)) {
      normalizedCandidate = p.normalize(p.join(root, candidate));
    }
    if (p.isAbsolute(root) || root.contains(':')) {
      normalizedRoot = normalizedRoot.toLowerCase();
      normalizedCandidate = normalizedCandidate.toLowerCase();
    }
    if (normalizedCandidate == normalizedRoot) {
      return false;
    }
    final prefix = normalizedRoot.endsWith(p.separator)
        ? normalizedRoot
        : '$normalizedRoot${p.separator}';
    return normalizedCandidate.startsWith(prefix);
  }

  String _auditSummary({
    required String action,
    required AiPrivacyLevel level,
    required String? providerId,
    required String prompt,
    required int imageCount,
    required List<String> masks,
    required bool allowed,
  }) {
    final parts = <String>[
      'action=${_shortAction(action)}',
      'level=${level.wireName}',
      'provider=${providerId ?? '-'}',
      'allowed=$allowed',
      if (prompt.isNotEmpty) 'prompt_chars=${prompt.length}',
      if (imageCount > 0) 'images=$imageCount',
      if (masks.isNotEmpty) 'masks=${masks.join(',')}',
    ];
    return redactForLogText(parts.join(' '), maxLength: 300);
  }

  static String _shortAction(String action) {
    final cleaned = action.replaceAll(RegExp(r'[^A-Za-z0-9_.\-]'), '_');
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }

  Future<void> _recordAudit({
    required PrivacyGateConfig config,
    required String action,
    required String? providerId,
    required bool allowed,
    required String reason,
    required String summary,
  }) async {
    if (!config.auditEnabled) {
      return;
    }
    final nowMs = _now().millisecondsSinceEpoch;
    final id = 'pa_${nowMs}_${_auditCounter++}_${_random.nextInt(1 << 20)}';
    await db
        .into(db.privacyAuditEntries)
        .insert(
          PrivacyAuditEntriesCompanion.insert(
            id: id,
            timestampMs: nowMs,
            action: _shortAction(action),
            providerId: Value<String?>(providerId),
            decision: allowed ? 'ALLOWED' : 'BLOCKED',
            reason: Value<String>(
              reason.length > 160 ? reason.substring(0, 160) : reason,
            ),
            redactedSummary: Value<String>(
              redactForLogText(summary, maxLength: 300),
            ),
          ),
        );
    if (config.auditRetentionLimit >= 0) {
      await trimAuditLog(limit: config.auditRetentionLimit);
    }
  }

  /// Удаляет самые старые записи аудит-журнала сверх лимита.
  Future<int> trimAuditLog({int? limit}) async {
    final config = _configOverride ?? await loadConfig();
    final maxEntries = limit ?? config.auditRetentionLimit;
    if (maxEntries <= 0) {
      await clearAuditLog();
      return 0;
    }
    final rows = await (db.select(
      db.privacyAuditEntries,
    )..orderBy([(t) => OrderingTerm.asc(t.timestampMs)])).get();
    if (rows.length <= maxEntries) {
      return 0;
    }
    final excess = rows.length - maxEntries;
    final ids = rows.take(excess).map((row) => row.id).toList(growable: false);
    await (db.delete(
      db.privacyAuditEntries,
    )..where((t) => t.id.isIn(ids))).go();
    return ids.length;
  }

  Future<void> clearAuditLog() async {
    await db.delete(db.privacyAuditEntries).go();
  }

  Future<List<PrivacyAuditEntry>> recentAudit({int limit = 50}) async {
    final safeLimit = limit.clamp(1, 1000);
    return (db.select(db.privacyAuditEntries)
          ..orderBy([(t) => OrderingTerm.desc(t.timestampMs)])
          ..limit(safeLimit))
        .get();
  }

  /// Редакция строки для логов: без PII, токенов, ключей и координат.
  String redactForLog(String value, {int maxLength = 200}) {
    final config = _configOverride ?? const PrivacyGateConfig();
    final masked = maskPromptText(value, config: config).text;
    return redactForLogText(masked, maxLength: maxLength);
  }
}

/// Безопасная редакция строки для логов (без промптов/ключей/координат).
String redactForLogText(String value, {int maxLength = 200}) {
  if (value.isEmpty) {
    return '';
  }
  var out = value;
  // Токены/ключи.
  out = out.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._\-+/=]+', caseSensitive: false),
    'Bearer [REDACTED]',
  );
  out = out.replaceAll(RegExp(r'\bsk-[A-Za-z0-9_\-]{6,}\b'), '[REDACTED]');
  out = out.replaceAll(RegExp(r'\bAIza[0-9A-Za-z_\-]{10,}\b'), '[REDACTED]');
  out = out.replaceAll(
    RegExp(r'\b\d{6,12}:[A-Za-z0-9_\-]{20,}\b'),
    '[REDACTED]',
  );
  out = out.replaceAll(
    RegExp(
      r'(?:api[_-]?key|apikey|token|password|passwd|secret|authorization)'
      r'\s*[:=]\s*[^\s,;]+',
      caseSensitive: false,
    ),
    '[REDACTED]',
  );
  // Координаты.
  out = out.replaceAll(
    RegExp(r'-?\d{1,3}\.\d{4,}\s*[,;]\s*-?\d{1,3}\.\d{4,}'),
    '[COORDS]',
  );
  // PII (email/телефон/карта/паспорт и т.п.).
  out = _PiiMasker.mask(out, const PrivacyGateConfig()).text;
  out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (out.length > maxLength) {
    out = '${out.substring(0, maxLength)}…';
  }
  return out;
}

/// Детерминированный маскировщик PII (не требует БД).
class _PiiMasker {
  _PiiMasker._();

  static final RegExp _emailRe = RegExp(
    r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}',
  );
  static final RegExp _passportRe = RegExp(
    r'(?<!\d)(?:\d{2}\s?\d{2}\s?\d{6}|\d{4}\s?\d{6})(?!\d)',
  );
  static final RegExp _cardCandidateRe = RegExp(
    r'(?<!\d)\d(?:[ -]?\d){12,18}(?!\d)',
  );
  static final RegExp _snilsRe = RegExp(
    r'(?<!\d)\d{3}[-\s]\d{3}[-\s]\d{3}[-\s]\d{2}(?!\d)',
  );
  static final RegExp _innLabeledRe = RegExp(
    r'(ИНН\s*[:№]?\s*)(\d{10,12})',
    caseSensitive: false,
  );
  static final RegExp _innStandaloneRe = RegExp(r'(?<!\d)\d{12}(?!\d)');
  static final RegExp _phoneCandidateRe = RegExp(
    r'(?<![\d+])(?:\+?\d[\d\s\-()]{7,20}\d)(?!\d)',
  );
  static final RegExp _birthDateRe = RegExp(
    r'((?:дата\s+рождения|д\.?\s*р\.?|родил(?:ся|ась)|день\s+рождения|'
    r'birth\s*date|date\s+of\s+birth|born)[^\n]{0,24}?)'
    r'(\d{1,2}[./\-\s]\d{1,2}[./\-\s]\d{2,4}|\d{4}-\d{2}-\d{2})',
    caseSensitive: false,
  );
  static final RegExp _fioLabeledRe = RegExp(
    r'([Фф][Ии][Оо]\s*[:—-]?\s*)'
    r'([А-ЯЁ][а-яё]+(?:[ -][А-ЯЁ][а-яё]+){1,2})',
  );
  static final RegExp _passportContextRe = RegExp(
    r'паспорт|выдан|отделом|УМВД|ОВД|подразделения|код\s+подразделения',
    caseSensitive: false,
  );
  static final RegExp _capitalizedNameRe = RegExp(
    r'(?<![А-ЯЁа-яё])[А-ЯЁ][а-яё]{1,}'
    r'(?:[ -][А-ЯЁ][а-яё]{1,}){1,2}(?![А-ЯЁа-яё])',
  );
  static final RegExp _initialsNameRe = RegExp(
    r'(?<![А-ЯЁа-яё])[А-ЯЁ][а-яё]+\s+[А-ЯЁ]\.\s?[А-ЯЁ]\.',
  );

  static MaskedTextResult mask(String text, PrivacyGateConfig cfg) {
    if (!cfg.maskPii || text.isEmpty) {
      return MaskedTextResult(
        text: text,
        masks: const <String>[],
        replacements: 0,
      );
    }
    var out = text;
    final masks = <String>[];
    var replacements = 0;

    void record(String mask) {
      if (!masks.contains(mask)) {
        masks.add(mask);
      }
      replacements++;
    }

    String replaceMatches(
      RegExp regex,
      String mask, {
      String? Function(Match)? replacement,
    }) {
      final matches = regex.allMatches(out).toList();
      if (matches.isEmpty) {
        return out;
      }
      final buffer = StringBuffer();
      var last = 0;
      for (final match in matches) {
        buffer.write(out.substring(last, match.start));
        buffer.write(replacement?.call(match) ?? '[MASKED]');
        last = match.end;
        record(mask);
      }
      buffer.write(out.substring(last));
      out = buffer.toString();
      return out;
    }

    // 1. E-mail.
    replaceMatches(_emailRe, 'email');

    // 2. ИНН с явной меткой (до паспорта, чтобы 10-значный ИНН не
    // маскировался как серия/номер паспорта) и 12-значный ИНН.
    replaceMatches(
      _innLabeledRe,
      'inn',
      replacement: (m) => '${m.group(1)}[MASKED]',
    );
    replaceMatches(_innStandaloneRe, 'inn');

    // 3. Паспорт РФ: серия/номер (4+6 или 2+2+6 цифр).
    replaceMatches(_passportRe, 'passport');

    // 4. Банковские карты: 13–19 цифр с пробелами/дефисами, Luhn.
    final cardMatches = _cardCandidateRe.allMatches(out).toList();
    if (cardMatches.isNotEmpty) {
      final buffer = StringBuffer();
      var last = 0;
      var changed = false;
      for (final match in cardMatches) {
        final raw = match.group(0)!;
        final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.length >= 13 && digits.length <= 19 && _luhnValid(digits)) {
          buffer.write(out.substring(last, match.start));
          buffer.write('[MASKED]');
          last = match.end;
          record('bank_card');
          changed = true;
        }
      }
      if (changed) {
        buffer.write(out.substring(last));
        out = buffer.toString();
      }
    }

    // 5. СНИЛС.
    replaceMatches(_snilsRe, 'snils');

    // 6. Телефоны (RU/международные).
    final phoneMatches = _phoneCandidateRe.allMatches(out).toList();
    if (phoneMatches.isNotEmpty) {
      final buffer = StringBuffer();
      var last = 0;
      var changed = false;
      for (final match in phoneMatches) {
        final raw = match.group(0)!;
        final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
        if (_looksLikePhone(raw, digits)) {
          buffer.write(out.substring(last, match.start));
          buffer.write('[MASKED]');
          last = match.end;
          record('phone');
          changed = true;
        }
      }
      if (changed) {
        buffer.write(out.substring(last));
        out = buffer.toString();
      }
    }

    // 7. Дата рождения в чувствительном контексте.
    replaceMatches(
      _birthDateRe,
      'birth_date',
      replacement: (m) => '${m.group(1)}[MASKED]',
    );

    // 8. ФИО: явная метка и контекст паспорта.
    replaceMatches(
      _fioLabeledRe,
      'fio',
      replacement: (m) => '${m.group(1)}[MASKED]',
    );
    final lines = out.split('\n');
    var linesChanged = false;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!_passportContextRe.hasMatch(line)) {
        continue;
      }
      var updated = line;
      updated = updated.replaceAllMapped(_initialsNameRe, (m) {
        record('fio');
        return '[MASKED]';
      });
      updated = updated.replaceAllMapped(_capitalizedNameRe, (m) {
        record('fio');
        return '[MASKED]';
      });
      if (updated != line) {
        lines[i] = updated;
        linesChanged = true;
      }
    }
    if (linesChanged) {
      out = lines.join('\n');
    }

    // 9. Пользовательские regex-паттерны.
    for (final pattern in cfg.piiExtraPatterns) {
      try {
        final regex = RegExp(pattern);
        if (regex.hasMatch(out)) {
          replaceMatches(regex, 'custom');
        }
      } catch (_) {
        // Некорректный пользовательский паттерн игнорируется.
      }
    }

    return MaskedTextResult(
      text: out,
      masks: List<String>.unmodifiable(masks),
      replacements: replacements,
    );
  }

  static bool _luhnValid(String digits) {
    var sum = 0;
    var doubleDigit = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var value = digits.codeUnitAt(i) - 0x30;
      if (value < 0 || value > 9) {
        return false;
      }
      if (doubleDigit) {
        value *= 2;
        if (value > 9) {
          value -= 9;
        }
      }
      sum += value;
      doubleDigit = !doubleDigit;
    }
    return digits.isNotEmpty && sum % 10 == 0;
  }

  static bool _looksLikePhone(String raw, String digits) {
    if (digits.length < 10 || digits.length > 15) {
      return false;
    }
    if (raw.trimLeft().startsWith('+')) {
      return true;
    }
    if (digits.length == 11 &&
        (digits.startsWith('7') || digits.startsWith('8'))) {
      return true;
    }
    if (digits.length == 10 && digits.startsWith('9')) {
      return true;
    }
    // Международный номер с разделителями (например, 44 20 7946 0958).
    return digits.length >= 11 &&
        digits.length <= 15 &&
        RegExp(r'[\s\-()]').hasMatch(raw);
  }
}
