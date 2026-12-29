import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/media/exif_sanitizer.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';

Uint8List _makeJpeg(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 255) ~/ width, (y * 255) ~/ height, 128);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 80));
}

Uint8List _injectGpsExif(Uint8List jpeg) {
  final tiff = BytesBuilder()
    ..add(<int>[0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00])
    ..add(<int>[0x25, 0x88])
    ..add(<int>[0x04, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x00, 0x00, 0x00, 0x00]);
  final payload = <int>[0x45, 0x78, 0x69, 0x66, 0x00, 0x00, ...tiff.toBytes()];
  final length = payload.length + 2;
  final out = BytesBuilder()
    ..add(<int>[0xFF, 0xD8, 0xFF, 0xE1, (length >> 8) & 0xFF, length & 0xFF])
    ..add(payload)
    ..add(jpeg.sublist(2));
  return out.toBytes();
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >> 1) ^ 0xEDB88320;
      } else {
        crc = crc >> 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

List<int> _u32be(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

Uint8List _makePngWithText() {
  final image = img.Image(width: 48, height: 32);
  for (var y = 0; y < 32; y++) {
    for (var x = 0; x < 48; x++) {
      image.setPixelRgb(x, y, 200, 100, 50);
    }
  }
  final png = Uint8List.fromList(img.encodePng(image));
  var pos = 8;
  while (pos + 12 <= png.length) {
    final length =
        ((png[pos] << 24) |
            (png[pos + 1] << 16) |
            (png[pos + 2] << 8) |
            png[pos + 3]) &
        0xFFFFFFFF;
    final type = String.fromCharCodes(png, pos + 4, pos + 8);
    if (type == 'IEND') {
      final typeBytes = utf8.encode('tEXt');
      final data = <int>[
        ...utf8.encode('Comment'),
        0,
        ...utf8.encode('secret'),
      ];
      final crc = _crc32(<int>[...typeBytes, ...data]);
      final chunk = <int>[
        ..._u32be(data.length),
        ...typeBytes,
        ...data,
        ..._u32be(crc),
      ];
      return Uint8List.fromList(<int>[
        ...png.sublist(0, pos),
        ...chunk,
        ...png.sublist(pos),
      ]);
    }
    pos += 12 + length;
  }
  return png;
}

void main() {
  late AppDatabase db;
  late PrivacyGate gate;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    gate = PrivacyGate(
      db: db,
      now: () => DateTime.fromMillisecondsSinceEpoch(1767225600000),
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('AiPrivacyLevel / PrivacyGateConfig', () {
    test('парсинг уровней и JSON', () {
      expect(AiPrivacyLevelX.parse('STRICT_LOCAL'), AiPrivacyLevel.strictLocal);
      expect(
        AiPrivacyLevelX.parse('sanitized-cloud'),
        AiPrivacyLevel.sanitizedCloud,
      );
      expect(AiPrivacyLevelX.parse('FULL_CLOUD'), AiPrivacyLevel.fullCloud);
      expect(AiPrivacyLevelX.tryParse('unknown'), isNull);
      expect(AiPrivacyLevelX.parse(null), AiPrivacyLevel.sanitizedCloud);
      expect(AiPrivacyLevel.strictLocal.toJson(), 'STRICT_LOCAL');
      expect(AiPrivacyLevel.sanitizedCloud.wireName, 'SANITIZED_CLOUD');
      expect(
        AiPrivacyLevelX.moreRestrictive(
          AiPrivacyLevel.fullCloud,
          AiPrivacyLevel.strictLocal,
        ),
        AiPrivacyLevel.strictLocal,
      );
    });

    test(
      'конфигурация сериализуется без секретов и сохраняется в KV',
      () async {
        const config = PrivacyGateConfig(
          sensitiveDirectories: <String>['Секреты', 'Семья'],
          whitelistDirectories: <String>['Фото'],
          maxImageSide: 512,
          telegramBotsAllowed: true,
          piiExtraPatterns: <String>[r'ACC-\d+'],
          auditRetentionLimit: 25,
        );
        final json = config.toJson();
        final encoded = jsonEncode(json);
        expect(encoded.toLowerCase().contains('secret'), isFalse);
        expect(encoded.contains('api'), isFalse);
        final decoded = PrivacyGateConfig.fromJson(
          (jsonDecode(encoded) as Map).cast<String, Object?>(),
        );
        expect(decoded.sensitiveDirectories, <String>['Секреты', 'Семья']);
        expect(decoded.whitelistDirectories, <String>['Фото']);
        expect(decoded.maxImageSide, 512);
        expect(decoded.telegramBotsAllowed, isTrue);
        expect(decoded.piiExtraPatterns, <String>[r'ACC-\d+']);
        expect(decoded.auditRetentionLimit, 25);

        await gate.saveConfig(config);
        final reloaded = await PrivacyGate(db: db).loadConfig();
        expect(reloaded.maxImageSide, 512);
        expect(reloaded.telegramBotsAllowed, isTrue);
        expect(reloaded.auditRetentionLimit, 25);

        expect(await gate.cloudConsentGranted(), isFalse);
        await gate.setCloudConsent(true);
        expect(await gate.cloudConsentGranted(), isTrue);
        await gate.setTelegramConsent(true);
        expect(await gate.telegramConsentGranted(), isTrue);
      },
    );
  });

  group('STRICT_LOCAL', () {
    test(
      'блокирует облако и Telegram-бота, но пропускает локального',
      () async {
        final cloud = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.strictLocal,
          providerId: 'gemini',
          providerKind: 'gemini',
          providerIsCloud: true,
          prompt: 'секретный промпт',
        );
        expect(cloud.allowed, isFalse);
        expect(cloud.blocked, isTrue);
        expect(cloud.providerAllowed, isFalse);
        expect(cloud.level, AiPrivacyLevel.strictLocal);
        expect(cloud.reason, contains('strict_local_blocks_cloud'));
        expect(cloud.sanitizedPrompt, isEmpty);
        expect(cloud.auditSummary, isNot(contains('секретный промпт')));

        final telegram = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.strictLocal,
          providerId: 'tg',
          providerKind: 'telegramBot',
          providerIsTelegram: true,
          prompt: 'привет',
        );
        expect(telegram.allowed, isFalse);
        expect(telegram.reason, contains('strict_local_blocks_telegram'));

        final local = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.strictLocal,
          providerId: 'ollama',
          providerKind: 'ollama',
          providerIsLocal: true,
          prompt: 'Паспорт 4510 123456',
        );
        expect(local.allowed, isTrue);
        expect(local.providerAllowed, isTrue);
        expect(local.level, AiPrivacyLevel.strictLocal);
        expect(local.sanitizedPrompt, 'Паспорт 4510 123456');
        expect(local.masks, isEmpty);

        final audit = await gate.recentAudit(limit: 10);
        expect(audit.length, 3);
        expect(audit.any((entry) => entry.decision == 'BLOCKED'), isTrue);
        expect(audit.any((entry) => entry.decision == 'ALLOWED'), isTrue);
        for (final entry in audit) {
          expect(entry.redactedSummary, isNot(contains('секретный промпт')));
          expect(entry.redactedSummary, isNot(contains('4510')));
        }
      },
    );

    test(
      'директории Документы/Личное/Семья по умолчанию STRICT_LOCAL',
      () async {
        await gate.setCloudConsent(true);
        for (final path in <String>[
          'Документы/скан.jpg',
          'Фото/Личное/отпуск.jpg',
          'Семья/ужин.jpg',
        ]) {
          final decision = await gate.evaluate(
            action: 'ask',
            requestedLevel: AiPrivacyLevel.sanitizedCloud,
            providerId: 'gemini',
            providerKind: 'gemini',
            providerIsCloud: true,
            prompt: 'что на фото?',
            relativePath: path,
          );
          expect(decision.allowed, isFalse, reason: path);
          expect(decision.level, AiPrivacyLevel.strictLocal, reason: path);
          expect(
            decision.reason,
            contains('sensitive_directory'),
            reason: path,
          );
        }
        // Обычное фото проходит SANITIZED_CLOUD.
        final ordinary = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.sanitizedCloud,
          providerId: 'gemini',
          providerKind: 'gemini',
          providerIsCloud: true,
          prompt: 'что на фото?',
          relativePath: 'Фото/Отпуск/пляж.jpg',
        );
        expect(ordinary.allowed, isTrue);
        expect(ordinary.level, AiPrivacyLevel.sanitizedCloud);
      },
    );

    test('privacyOverride=strict_local и sensitive category', () async {
      await gate.setCloudConsent(true);
      final override = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.fullCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'x',
        explicitUserAction: true,
        relativePath: 'Фото/обычное.jpg',
        privacyOverride: 'STRICT_LOCAL',
      );
      expect(override.allowed, isFalse);
      expect(override.level, AiPrivacyLevel.strictLocal);
      expect(override.reason, contains('privacy_override_strict_local'));

      final category = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'x',
        relativePath: 'Фото/photo.jpg',
        category: 'passwords',
      );
      expect(category.allowed, isFalse);
      expect(category.level, AiPrivacyLevel.strictLocal);
      expect(category.reason, contains('sensitive_category'));

      final blockedCategory = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        category: 'secrets',
        recordAudit: false,
      );
      // Категория secrets не входит в дефолтный sensitiveCategories.
      expect(blockedCategory.allowed, isTrue);
    });

    test('белый список директорий и запрет выхода за корень', () async {
      final whitelistGate = PrivacyGate(
        db: db,
        config: const PrivacyGateConfig(
          whitelistDirectories: <String>['Разрешено'],
          cloudEnabled: true,
        ),
        now: () => DateTime.fromMillisecondsSinceEpoch(1767225600000),
      );
      final outsideWhitelist = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        relativePath: 'Другое/photo.jpg',
      );
      expect(outsideWhitelist.level, AiPrivacyLevel.strictLocal);
      expect(outsideWhitelist.reason, contains('not_in_whitelist'));

      final insideWhitelist = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        relativePath: 'Разрешено/2026/photo.jpg',
      );
      expect(insideWhitelist.level, AiPrivacyLevel.sanitizedCloud);
      expect(insideWhitelist.allowed, isTrue);

      final traversal = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        relativePath: '../secret.jpg',
      );
      expect(traversal.allowed, isFalse);
      expect(traversal.reason, 'path_outside_root');

      final absolute = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        relativePath: 'C:/Windows/win.ini',
      );
      expect(absolute.allowed, isFalse);
      expect(absolute.reason, 'path_outside_root');

      final fullOutside = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        fullPath: r'C:\Other\photo.jpg',
        rootDirectory: r'C:\Root',
      );
      expect(fullOutside.allowed, isFalse);
      expect(fullOutside.reason, 'path_outside_root');

      final blockedExt = await whitelistGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'ollama',
        providerIsLocal: true,
        prompt: 'x',
        relativePath: 'Разрешено/id_rsa.pem',
      );
      expect(blockedExt.level, AiPrivacyLevel.strictLocal);
      expect(blockedExt.reason, contains('blocked_extension'));
    });

    test(
      'networkGuard и отсутствие записи аудита при recordAudit=false',
      () async {
        await gate.setCloudConsent(true);
        final denied = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.sanitizedCloud,
          providerKind: 'groq',
          providerIsCloud: true,
          prompt: 'x',
          networkGuard: () => false,
          recordAudit: false,
        );
        expect(denied.allowed, isFalse);
        expect(denied.reason, 'network_disabled');
        expect((await gate.recentAudit()).length, 0);

        final before = (await gate.recentAudit()).length;
        final allowed = await gate.evaluate(
          action: 'ask',
          requestedLevel: AiPrivacyLevel.sanitizedCloud,
          providerKind: 'groq',
          providerIsCloud: true,
          prompt: 'x',
          networkGuard: () => true,
          recordAudit: false,
        );
        expect(allowed.allowed, isTrue);
        expect((await gate.recentAudit()).length, before);
      },
    );
  });

  group('SANITIZED_CLOUD', () {
    test('без согласия блокирует облако', () async {
      final decision = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerId: 'gemini',
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'привет',
        relativePath: 'Фото/photo.jpg',
      );
      expect(decision.allowed, isFalse);
      expect(decision.providerAllowed, isFalse);
      expect(decision.reason, 'cloud_consent_required');
    });

    test('маскирует PII, удаляет EXIF/GPS и ресайзит до 1024px', () async {
      await gate.setCloudConsent(true);
      final original = _injectGpsExif(_makeJpeg(1600, 1200));
      expect(ExifSanitizer.hasExifGps(original), isTrue);
      expect(PrivacyGate.containsMetadataMarkers(original), isTrue);

      const prompt =
          'Паспорт 4510 123456 выдан Иванову Ивану Ивановичу, '
          'ФИО: Петров Пётр Петрович, дата рождения: 15.05.1990, '
          'карта 4111 1111 1111 1111, телефон +7 999 123-45-67, '
          'email ivan.petrov@example.com, СНИЛС 112-233-445 95, '
          'ИНН 7707083893. Обычный текст 1024px, версия 4.0.';
      final decision = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerId: 'gemini',
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: prompt,
        history: const <String>['Мой телефон +7 999 123-45-67'],
        images: <PrivacyImageInput>[
          PrivacyImageInput(
            bytes: original,
            mimeType: 'image/jpeg',
            metadata: const <String, Object?>{
              'gps': '55.7558,37.6173',
              'make': 'SecretCamera',
            },
            relativePath: 'Фото/Отпуск/пляж.jpg',
            category: 'photo',
          ),
        ],
      );
      expect(decision.allowed, isTrue);
      expect(decision.level, AiPrivacyLevel.sanitizedCloud);
      expect(decision.providerAllowed, isTrue);
      expect(decision.sanitizedPrompt, contains('[MASKED]'));
      expect(decision.sanitizedPrompt, isNot(contains('4510')));
      expect(decision.sanitizedPrompt, isNot(contains('4111')));
      expect(decision.sanitizedPrompt, isNot(contains('999 123')));
      expect(decision.sanitizedPrompt, isNot(contains('example.com')));
      expect(decision.sanitizedPrompt, isNot(contains('112-233')));
      expect(decision.sanitizedPrompt, isNot(contains('7707083893')));
      expect(decision.sanitizedPrompt, isNot(contains('15.05.1990')));
      expect(decision.sanitizedPrompt, isNot(contains('Иванову')));
      expect(decision.sanitizedPrompt, isNot(contains('Петров')));
      expect(
        decision.sanitizedPrompt,
        contains('Обычный текст 1024px, версия 4.0.'),
      );
      for (final mask in <String>[
        'passport',
        'bank_card',
        'phone',
        'email',
        'snils',
        'inn',
        'birth_date',
        'fio',
        'image_metadata',
      ]) {
        expect(decision.masks, contains(mask), reason: mask);
      }
      expect(decision.sanitizedHistory.single, contains('[MASKED]'));

      final bytes = decision.sanitizedImageBytes!;
      expect(bytes, isNot(equals(original)));
      expect(PrivacyGate.containsMetadataMarkers(bytes), isFalse);
      expect(ExifSanitizer.hasExifGps(bytes), isFalse);
      final decoded = img.decodeImage(bytes)!;
      expect(decoded.width, 1024);
      expect(decoded.height, 768);
      expect(decision.sanitizedMetadata['sanitized'], isTrue);
      expect(decision.sanitizedMetadata['width'], 1024);
      expect(decision.sanitizedMetadata['resized'], isTrue);
      expect(decision.sanitizedMetadata.containsKey('gps'), isFalse);

      final audit = await gate.recentAudit(limit: 1);
      expect(audit.single.decision, 'ALLOWED');
      expect(audit.single.redactedSummary, isNot(contains('Иванову')));
      expect(audit.single.redactedSummary, isNot(contains('4510')));
      expect(audit.single.redactedSummary, isNot(contains('55.7558')));
    });

    test('PNG с текстовым чанком очищается, неподдерживаемое изображение блокируется', () async {
      final png = _makePngWithText();
      expect(PrivacyGate.containsMetadataMarkers(png), isTrue);
      final sanitized = gate.sanitizeImageBytes(png);
      expect(sanitized.metadataRemoved, isTrue);
      expect(PrivacyGate.containsMetadataMarkers(sanitized.bytes), isFalse);
      expect(img.decodeImage(sanitized.bytes), isNotNull);

      await gate.setCloudConsent(true);
      final invalid = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'x',
        relativePath: 'Фото/broken.jpg',
        images: <PrivacyImageInput>[
          PrivacyImageInput(bytes: Uint8List.fromList(<int>[1, 2, 3])),
        ],
      );
      expect(invalid.allowed, isFalse);
      expect(invalid.reason, startsWith('image_sanitization_failed'));
    });

    test('кастомные regex-паттерны и пользовательский текст не портятся', () {
      const config = PrivacyGateConfig(
        piiExtraPatterns: <String>[r'ACC-\d{4}'],
      );
      final result = gate.maskPromptText(
        'Код ACC-4242 и простое число 42, версия v2.5',
        config: config,
      );
      expect(result.text, 'Код [MASKED] и простое число 42, версия v2.5');
      expect(result.masks, contains('custom'));
    });
  });

  group('FULL_CLOUD, Telegram, аудит и redactForLog', () {
    test('FULL_CLOUD требует согласие и явное действие', () async {
      final noConsent = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.fullCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'Паспорт 4510 123456',
        explicitUserAction: true,
      );
      expect(noConsent.allowed, isFalse);
      expect(noConsent.reason, 'cloud_consent_required');

      await gate.setCloudConsent(true);
      final noAction = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.fullCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'Паспорт 4510 123456',
        explicitUserAction: false,
      );
      expect(noAction.allowed, isFalse);
      expect(noAction.reason, 'explicit_user_action_required');

      final original = _makeJpeg(32, 24);
      final allowed = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.fullCloud,
        providerKind: 'gemini',
        providerIsCloud: true,
        prompt: 'Паспорт 4510 123456',
        explicitUserAction: true,
        images: <PrivacyImageInput>[
          PrivacyImageInput(bytes: original, relativePath: 'Фото/x.jpg'),
        ],
      );
      expect(allowed.allowed, isTrue);
      expect(allowed.level, AiPrivacyLevel.fullCloud);
      expect(allowed.sanitizedPrompt, 'Паспорт 4510 123456');
      expect(allowed.masks, isEmpty);
      expect(allowed.sanitizedImageBytes, equals(original));
    });

    test('Telegram-бот требует разрешения и согласия', () async {
      final telegramGate = PrivacyGate(
        db: db,
        config: const PrivacyGateConfig(telegramBotsAllowed: true),
        now: () => DateTime.fromMillisecondsSinceEpoch(1767225600000),
      );
      final noConsent = await telegramGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'telegramBot',
        providerIsTelegram: true,
        prompt: 'привет',
      );
      expect(noConsent.allowed, isFalse);
      expect(noConsent.reason, 'telegram_consent_required');

      await telegramGate.setTelegramConsent(true);
      final allowed = await telegramGate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'telegramBot',
        providerIsTelegram: true,
        prompt: 'Мой телефон +7 999 123-45-67',
      );
      expect(allowed.allowed, isTrue);
      expect(allowed.sanitizedPrompt, contains('[MASKED]'));
      expect(allowed.sanitizedPrompt, isNot(contains('999')));

      final disabled = await gate.evaluate(
        action: 'ask',
        requestedLevel: AiPrivacyLevel.sanitizedCloud,
        providerKind: 'telegramBot',
        providerIsTelegram: true,
        prompt: 'привет',
        telegramConsentOverride: true,
      );
      expect(disabled.allowed, isFalse);
      expect(disabled.reason, 'telegram_bots_disabled');
    });

    test('аудит-журнал ограничивается лимитом и очищается', () async {
      final limited = PrivacyGate(
        db: db,
        config: const PrivacyGateConfig(auditRetentionLimit: 2),
        now: () => DateTime.fromMillisecondsSinceEpoch(1767225600000),
      );
      for (var i = 0; i < 5; i++) {
        await limited.evaluate(
          action: 'act$i',
          requestedLevel: AiPrivacyLevel.strictLocal,
          providerKind: 'gemini',
          providerIsCloud: true,
          prompt: 'секрет$i',
        );
      }
      final entries = await limited.recentAudit(limit: 100);
      expect(entries.length, 2);
      for (final entry in entries) {
        expect(entry.redactedSummary, isNot(contains('секрет')));
        expect(entry.redactedSummary, contains('prompt_chars'));
      }
      await limited.clearAuditLog();
      expect((await limited.recentAudit()).isEmpty, isTrue);
    });

    test('redactForLog убирает токены, PII и координаты', () {
      final redacted = gate.redactForLog(
        'Bearer sk-abcdef123456 email test@example.com '
        'phone +7 999 123-45-67 coords 55.7558, 37.6173 '
        'token=super_secret_value',
      );
      expect(redacted, isNot(contains('sk-abcdef')));
      expect(redacted, isNot(contains('test@example.com')));
      expect(redacted, isNot(contains('999')));
      expect(redacted, isNot(contains('55.7558')));
      expect(redacted, isNot(contains('super_secret_value')));
      expect(redacted, contains('[REDACTED]'));
      expect(redacted, contains('[COORDS]'));
    });

    test('матрица Privacy Gate для UI', () {
      expect(PrivacyGateMatrix.rows.length, 3);
      final strict = PrivacyGateMatrix.rowFor(AiPrivacyLevel.strictLocal);
      expect(strict.cloudAllowed, isFalse);
      expect(strict.telegramAllowed, isFalse);
      expect(strict.localAllowed, isTrue);
      final sanitized = PrivacyGateMatrix.rowFor(AiPrivacyLevel.sanitizedCloud);
      expect(sanitized.cloudAllowed, isTrue);
      expect(sanitized.requiresCloudConsent, isTrue);
      expect(sanitized.maskingRu, contains('EXIF'));
      final full = PrivacyGateMatrix.rowFor(AiPrivacyLevel.fullCloud);
      expect(full.requiresExplicitAction, isTrue);
      expect(PrivacyGateMatrix.toJson().length, 3);
    });
  });
}
