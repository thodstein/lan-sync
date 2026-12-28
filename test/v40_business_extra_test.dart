import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/diagnostics/log_export_service.dart';
import 'package:lan_sync/sync/chat/group_key_service.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/media/exif_sanitizer.dart';

Uint8List _le32(int v) => Uint8List.fromList(<int>[
  v & 0xFF,
  (v >> 8) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 24) & 0xFF,
]);

Uint8List _be32(int v) => Uint8List.fromList(<int>[
  (v >> 24) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 8) & 0xFF,
  v & 0xFF,
]);

Uint8List _webp({
  required bool withExif,
  bool vp8xFlags = false,
  bool truncated = false,
}) {
  final chunks = BytesBuilder();
  if (withExif || vp8xFlags) {
    final data = Uint8List(10);
    data[0] = withExif ? 0x0C : 0x00;
    chunks.add(ascii.encode('VP8X'));
    chunks.add(_le32(10));
    chunks.add(data);
  }
  if (withExif) {
    // Минимальный little-endian TIFF с IFD0-записью GPSInfoIFDPointer.
    final exif = Uint8List.fromList(<int>[
      0x49,
      0x49,
      0x2A,
      0x00,
      0x08,
      0x00,
      0x00,
      0x00,
      0x01,
      0x00,
      0x25,
      0x88,
      0x04,
      0x00,
      0x01,
      0x00,
      0x00,
      0x00,
      0x1A,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
    ]);
    chunks.add(ascii.encode('EXIF'));
    chunks.add(_le32(exif.length));
    chunks.add(exif);
  }
  final image = Uint8List.fromList(<int>[9, 8, 7, 6]);
  chunks.add(ascii.encode('VP8 '));
  chunks.add(_le32(image.length));
  chunks.add(image);
  final body = chunks.takeBytes();
  final out = BytesBuilder()
    ..add(ascii.encode('RIFF'))
    ..add(_le32(body.length + 4))
    ..add(ascii.encode('WEBP'))
    ..add(body);
  final bytes = out.takeBytes();
  if (truncated) {
    return Uint8List.sublistView(bytes, 0, bytes.length - 2);
  }
  return bytes;
}

Uint8List _pngChunk(String type, List<int> data) {
  return Uint8List.fromList(<int>[
    ..._be32(data.length),
    ...ascii.encode(type),
    ...data,
    ..._be32(0),
  ]);
}

Uint8List _png({required bool metadata, bool truncated = false}) {
  final out = BytesBuilder()
    ..add(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', List<int>.filled(13, 1)));
  if (metadata) {
    out.add(_pngChunk('eXIf', <int>[1, 2, 3]));
    out.add(_pngChunk('tEXt', ascii.encode('Comment\x00secret')));
  }
  out.add(_pngChunk('IDAT', <int>[1, 2, 3, 4]));
  out.add(_pngChunk('IEND', const <int>[]));
  final bytes = out.takeBytes();
  if (truncated) {
    return Uint8List.fromList(<int>[...bytes, 0xDE, 0xAD]);
  }
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExifSanitizer: дополнительные форматы и повреждённые данные', () {
    test('WebP: удаляет EXIF/XMP, чистит VP8X и пересчитывает RIFF', () {
      final webp = _webp(withExif: true);
      expect(ExifSanitizer.isWebp(webp), isTrue);
      expect(ExifSanitizer.hasExifGps(webp), isTrue);
      final cleaned = ExifSanitizer.sanitizeWebp(webp);
      expect(ExifSanitizer.hasExifGps(cleaned), isFalse);
      final text = latin1.decode(cleaned);
      expect(text, isNot(contains('EXIF')));
      expect(cleaned.sublist(0, 4), ascii.encode('RIFF'));
      expect(cleaned.sublist(8, 12), ascii.encode('WEBP'));
      final riffSize = _readLe32(cleaned, 4);
      expect(riffSize, cleaned.length - 8);
      // Повторная очистка идемпотентна.
      expect(ExifSanitizer.sanitizeWebp(cleaned), cleaned);

      // Не-WebP и обрезанный WebP не ломают парсер.
      final other = Uint8List.fromList(<int>[1, 2, 3]);
      expect(ExifSanitizer.sanitizeWebp(other), other);
      final truncated = _webp(withExif: true, truncated: true);
      expect(ExifSanitizer.sanitizeWebp(truncated), isNotEmpty);
      expect(
        ExifSanitizer.hasExifGps(
          <int>[
            0,
            1,
            2,
            3,
            4,
            5,
            6,
            7,
            8,
            9,
            10,
            11,
          ].toList().let(Uint8List.fromList),
        ),
        isFalse,
      );
      expect(ExifSanitizer.sanitizeBytes(other), other);
      expect(
        ExifSanitizer.isPng(<int>[1, 2, 3, 4, 5, 6, 7].let(Uint8List.fromList)),
        isFalse,
      );
    });

    test('JPEG: повреждённые маркеры, RST, EOI с хвостом, не-JPEG', () {
      final short = Uint8List.fromList(<int>[0xFF, 0xD8]);
      expect(ExifSanitizer.sanitizeJpeg(short), short);
      final notJpeg = Uint8List.fromList(<int>[1, 2, 3, 4]);
      expect(ExifSanitizer.sanitizeJpeg(notJpeg), notJpeg);
      // Corrupt marker after SOI.
      final corrupt = Uint8List.fromList(<int>[0xFF, 0xD8, 0x00, 0x01, 0x02]);
      expect(ExifSanitizer.sanitizeJpeg(corrupt), corrupt);
      // Truncated marker (FF FF ... end).
      final truncatedMarker = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xFF]);
      expect(ExifSanitizer.sanitizeJpeg(truncatedMarker), truncatedMarker);
      // Truncated segment length.
      final shortLen = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0]);
      expect(ExifSanitizer.sanitizeJpeg(shortLen), shortLen);
      // Standalone RST marker (D0) then EOI with trailing byte.
      final withRst = Uint8List.fromList(<int>[
        0xFF,
        0xD8,
        0xFF,
        0xD0,
        0xFF,
        0xD9,
        0xAA,
      ]);
      final cleanedRst = ExifSanitizer.sanitizeJpeg(withRst);
      expect(cleanedRst, containsAllInOrder(<int>[0xFF, 0xD0, 0xFF, 0xD9]));
      expect(cleanedRst.last, 0xAA);
      // Bad segment length (1) -> preserves tail.
      final badLen = Uint8List.fromList(<int>[
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0x00,
        0x01,
        0x12,
      ]);
      expect(ExifSanitizer.sanitizeJpeg(badLen), badLen);
      // Segment length beyond end.
      final overLen = Uint8List.fromList(<int>[
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0x00,
        0xFF,
        0x12,
      ]);
      expect(ExifSanitizer.sanitizeJpeg(overLen), overLen);
      expect(ExifSanitizer.hasExifGps(short), isFalse);
    });

    test('PNG: обрезанный чанк и хвостовые байты', () {
      expect(ExifSanitizer.sanitizePng(Uint8List.fromList(<int>[1, 2])), <int>[
        1,
        2,
      ]);
      final png = _png(metadata: true, truncated: true);
      final cleaned = ExifSanitizer.sanitizePng(png);
      expect(String.fromCharCodes(cleaned), isNot(contains('eXIf')));
      // Повреждённая длина чанка -> остаток копируется как есть.
      final bad = Uint8List.fromList(<int>[
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        ..._be32(0x7FFFFFFF),
        ...ascii.encode('IDAT'),
        1,
        2,
        3,
      ]);
      expect(ExifSanitizer.sanitizePng(bad), bad);
      expect(ExifSanitizer.hasExifGps(bad), isFalse);
      final plain = _png(metadata: false);
      expect(ExifSanitizer.sanitizePng(plain), plain);
    });

    test(
      'sanitizeFile: WebP, замена существующего файла и ошибка отсутствия',
      () async {
        final dir = await Directory.systemTemp.createTemp('lansync_exif2_');
        try {
          final missing = File('${dir.path}/nope.jpg');
          await expectLater(
            ExifSanitizer.sanitizeFile(missing, File('${dir.path}/out.jpg')),
            throwsA(isA<FileSystemException>()),
          );
          final webpIn = File('${dir.path}/in.webp');
          final webpOut = File('${dir.path}/nested/out.webp');
          await webpIn.writeAsBytes(_webp(withExif: true), flush: true);
          // Создаём существующий output, чтобы проверить перезапись.
          await webpOut.parent.create(recursive: true);
          await webpOut.writeAsBytes(<int>[1, 2, 3]);
          final result = await ExifSanitizer.sanitizeFile(webpIn, webpOut);
          expect(result.format, 'webp');
          expect(result.changed, isTrue);
          expect(result.hadGpsExif, isTrue);
          expect(
            ExifSanitizer.hasExifGps(await webpOut.readAsBytes()),
            isFalse,
          );

          final pngIn = File('${dir.path}/in.png');
          final pngOut = File('${dir.path}/out.png');
          await pngIn.writeAsBytes(_png(metadata: false), flush: true);
          final pngResult = await ExifSanitizer.sanitizeFile(pngIn, pngOut);
          expect(pngResult.format, 'png');
          expect(pngResult.changed, isFalse);

          final jpgIn = File('${dir.path}/in.jpg');
          final jpgOut = File('${dir.path}/out.jpg');
          await jpgIn.writeAsBytes(
            Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]),
            flush: true,
          );
          final jpgResult = await ExifSanitizer.sanitizeFile(jpgIn, jpgOut);
          expect(jpgResult.format, 'jpeg');
          expect(await jpgOut.readAsBytes(), <int>[0xFF, 0xD8, 0xFF, 0xD9]);
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );
  });

  group('LogExportService: все коды ошибок и редакция', () {
    test('каталог классифицирует все категории и неизвестные ошибки', () {
      final samples = <String, String>{
        'network unreachable': 'NETWORK_UNREACHABLE',
        'host key mismatch': 'AUTH_HOST_KEY',
        'auth failed': 'AUTH_FAILED',
        'no space left': 'DISK_FULL',
        'permission denied': 'PERMISSION_DENIED',
        'timeout waiting': 'TIMEOUT',
        'sha256 mismatch': 'CHECKSUM_MISMATCH',
        'manifest signature invalid': 'UPDATE_SIGNATURE',
        'sqlcipher error': 'DB_ENCRYPTION',
        'cloud_consent required': 'CLOUD_CONSENT',
        'cloud_limit reached': 'CLOUD_LIMIT',
        'pairing failed': 'PAIRING_REJECTED',
        'call_failed': 'CALL_FAILED',
        'path traversal blocked': 'PATH_BLOCKED',
      };
      samples.forEach((text, code) {
        expect(DiagnosticErrorCatalog.classify(text)?.code, code, reason: text);
      });
      expect(
        DiagnosticErrorCatalog.classify(
          'что-то пошло не так',
          status: 'error',
        )?.code,
        'UNKNOWN_ERROR',
      );
      expect(DiagnosticErrorCatalog.classify('ok', status: 'success'), isNull);
    });

    test(
      'экспорт собирает issues по всем кодам и чистит вложенные extra',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final lines = <String>[
            'network unreachable token=abc',
            'host key mismatch',
            'auth failed password=secret',
            'disk full',
            'permission denied',
            'timeout',
            'sha256 mismatch',
            'signature invalid',
            'sqlcipher',
            'cloud_consent',
            'cloud_limit',
            'pairing failed',
            'call_failed',
            'недопустимый путь',
            'unknown failure',
          ];
          for (final line in lines) {
            await db.addLog(
              category: 'system',
              fileName: 'f',
              direction: 'x',
              status: 'error',
              message: line,
            );
          }
          final service = LogExportService(
            db: db,
            appVersion: '4.0.0',
            deviceName: 'PC token=devsecret',
            clock: () => DateTime.utc(2026, 12, 29),
            maxEntries: 100,
          );
          final export = await service.buildExport(
            extra: <String, dynamic>{
              'nested': <String, dynamic>{
                'password': 'nested-secret',
                'safe': 'token=inline-secret',
              },
              'list': <dynamic>['password=xyz', 42],
            },
          );
          expect(export.entries, hasLength(15));
          expect(export.issues.length, greaterThanOrEqualTo(14));
          expect(export.deviceName, isNot(contains('devsecret')));
          final text = export.toPrettyJson();
          expect(text, isNot(contains('nested-secret')));
          expect(text, isNot(contains('inline-secret')));
          expect(text, isNot(contains('xyz')));
          expect(text, contains('UNKNOWN_ERROR'));
          // Обрезка лимитом записей и пустой журнал.
          final limited = LogExportService(
            db: db,
            appVersion: '4.0.0',
            deviceName: 'PC',
            maxEntries: 3,
          );
          expect((await limited.buildExport()).entries, hasLength(3));
        } finally {
          await db.close();
        }
      },
    );

    test('редактор маскирует PEM, recovery-фразу и Basic', () {
      const pem =
          '-----BEGIN OPENSSH PRIVATE KEY-----\nabcdefghijklmnop\n-----END OPENSSH PRIVATE KEY-----';
      expect(
        LogSecretRedactor.redactLine(pem),
        isNot(contains('abcdefghijklmnop')),
      );
      expect(
        LogSecretRedactor.redactLine('recovery phrase: one two three four'),
        isNot(contains('one two three')),
      );
      expect(
        LogSecretRedactor.redactLine('Authorization: Basic dXNlcjpwYXNz'),
        isNot(contains('dXNlcjpwYXNz')),
      );
      expect(
        LogSecretRedactor.redact('a=1\npassword=secret'),
        isNot(contains('secret')),
      );
    });
  });

  group('DeviceRegistryService: CRUD, присутствие, отзыв и потоки', () {
    late AppDatabase db;
    late DeviceRegistryService registry;
    late CryptoService crypto;
    late DeviceIdentity identity;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      crypto = CryptoService(secretStore: InMemorySecretStore());
      identity = await crypto.loadOrCreateIdentity();
      registry = DeviceRegistryService(db: db);
      // Повреждённая запись не ломает список.
      await db.upsertPairedDevice(
        name: 'Broken',
        platform: 'android',
        publicKey: 'not-base64',
      );
    });

    tearDown(() async {
      await registry.dispose();
      await db.close();
    });

    test(
      'роль, метка, политика, отзыв/восстановление, presence, watch',
      () async {
        final events = <DeviceRegistryEvent>[];
        final sub = registry.events.listen(events.add);
        final added = await registry.upsertDevice(
          name: 'Phone',
          platform: 'android',
          publicKey: identity.ed25519PublicKeyBase64,
          x25519PublicKey: identity.x25519PublicKeyBase64,
          role: DeviceRole.guest,
          groupLabel: 'Test',
        );
        expect(added, isNotNull);
        expect(added!.role, DeviceRole.guest);
        expect(events.last.type, DeviceRegistryEventType.added);
        expect(await registry.listDevices(), hasLength(1));
        expect(await registry.findDevice('missing'), isNull);
        expect(await registry.findDevice(added.deviceId), isNotNull);
        expect(await registry.activeRecipientIds(), <String>{added.deviceId});

        final watcher = registry.watchDevices(
          activePeerIds: <String>{added.deviceId},
        );
        final first = await watcher.first;
        expect(first, hasLength(1));

        final role = await registry.setRole(added.deviceId, DeviceRole.owner);
        expect(role?.role, DeviceRole.owner);
        expect(await registry.setRole('missing', DeviceRole.guest), isNull);
        final group = await registry.setGroupLabel(added.deviceId, ' Семья ');
        expect(group?.groupLabel, 'Семья');
        expect(await registry.setGroupLabel('missing', 'x'), isNull);
        final policy = await registry.setNetworkPolicy(
          added.deviceId,
          NetworkPolicy.wifiOnly,
        );
        expect(policy?.networkPolicy, NetworkPolicy.wifiOnly);
        expect(
          await registry.setNetworkPolicy('missing', NetworkPolicy.auto),
          isNull,
        );

        final presence = await registry.updatePresence(
          added.deviceId,
          DeviceRoute.lan,
          online: true,
          at: DateTime.utc(2026, 12, 29),
        );
        expect(presence?.online, isTrue);
        expect(presence?.lastRoute, DeviceRoute.lan);
        expect(
          await registry.updatePresence(
            'missing',
            DeviceRoute.lan,
            online: true,
          ),
          isNull,
        );

        expect(
          await registry.resolveRecipientPolicy(added.deviceId),
          NetworkPolicy.wifiOnly,
        );
        expect(
          await registry.resolveRecipientPolicy(
            added.deviceId,
            override: NetworkPolicy.cloudOnly,
          ),
          NetworkPolicy.cloudOnly,
        );
        expect(
          await registry.resolveRecipientPolicy('missing'),
          NetworkPolicy.auto,
        );

        final revoked = await registry.revokeDevice(added.deviceId);
        expect(revoked?.type, DeviceRegistryEventType.revoked);
        expect(await registry.isRevoked(added.deviceId), isTrue);
        expect(await registry.activeRecipientIds(), isEmpty);
        expect(await registry.listDevices(includeRevoked: false), isEmpty);
        await expectLater(
          registry.resolveRecipientPolicy(added.deviceId),
          throwsA(isA<DeviceRevokedException>()),
        );
        // Присутствие отозванного принудительно offline.
        final offline = await registry.updatePresence(
          added.deviceId,
          DeviceRoute.cloud,
          online: true,
        );
        expect(offline?.lastRoute, DeviceRoute.offline);
        expect(offline?.online, isFalse);
        expect(await registry.revokeDevice('missing'), isNull);

        final restored = await registry.restoreDevice(added.deviceId);
        expect(restored?.type, DeviceRegistryEventType.restored);
        expect(await registry.restoreDevice('missing'), isNull);
        // Повторное сопряжение отозванного устройства.
        await registry.revokeDevice(added.deviceId);
        final repaired = await registry.upsertDevice(
          name: 'Phone 2',
          platform: 'android',
          publicKey: identity.ed25519PublicKeyBase64,
        );
        expect(repaired?.revoked, isFalse);
        await expectLater(
          registry.upsertDevice(
            name: 'Bad',
            platform: 'android',
            publicKey: 'bad',
          ),
          throwsA(isA<DeviceRegistryException>()),
        );
        await registry.clearPresenceCache();
        await registry.updatePresence(
          added.deviceId,
          DeviceRoute.cloud,
          online: true,
        );
        expect(await registry.isRevoked(added.deviceId), isFalse);
        await sub.cancel();
      },
    );
  });

  group('GroupKeyService: дополнительные ветки', () {
    test('clear/has/removeMember/addMember и неверные конверты', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final cryptoA = CryptoService(secretStore: InMemorySecretStore());
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final a = await cryptoA.loadOrCreateIdentity();
        final b = await cryptoB.loadOrCreateIdentity();
        await db.upsertPairedDevice(
          name: 'B',
          platform: 'android',
          publicKey: b.ed25519PublicKeyBase64,
          x25519PublicKey: b.x25519PublicKeyBase64,
        );
        final service = GroupKeyService(
          db: db,
          crypto: cryptoA,
          clock: () => DateTime.utc(2026, 12, 29),
        );
        expect(await service.hasGroupKeys('g'), isFalse);
        expect(await service.unwrapLocalKey('g'), isNull);
        expect(await service.latestGroupKeyInfo('g'), isNull);
        final info = await service.ensureGroupKey('g', <String>[
          a.deviceId,
          b.deviceId,
        ]);
        expect(await service.hasGroupKeys('g'), isTrue);
        expect(info.epoch, 1);
        expect(await service.latestGroupKeyInfo('g'), isNotNull);
        // Исключение участника ротирует эпоху.
        final rotated = await service.removeMember(
          'g',
          b.deviceId,
          memberIds: <String>[a.deviceId, b.deviceId],
        );
        expect(rotated.epoch, 2);
        expect(rotated.envelopeMemberIds, <String>[a.deviceId]);
        // Добавление участника.
        final added = await service.addMember(
          'g',
          b.deviceId,
          memberIds: <String>[a.deviceId],
        );
        expect(added.epoch, 3);
        // Шифрование с явной эпохой и расшифровка.
        final cipher = await service.encryptTextForGroup(
          'g',
          'secret',
          messageId: 'm1',
        );
        expect(
          await service.decryptTextFromGroup('g', cipher, messageId: 'm1'),
          'secret',
        );
        await expectLater(
          service.decryptTextFromGroup('g', cipher, messageId: 'm2'),
          throwsA(isA<GroupKeyException>()),
        );
        expect(await service.exportKeyEnvelopes('g'), isNotEmpty);
        // Битые входные данные не роняют сервис.
        await expectLater(
          service.handleIncomingGroupKeyEnvelope(<String, dynamic>{
            'bad': true,
          }),
          throwsA(isA<GroupKeyException>()),
        );
        await service.clearGroupKeys('g');
        expect(await service.hasGroupKeys('g'), isFalse);
      } finally {
        await db.close();
      }
    });
  });
}

int _readLe32(Uint8List bytes, int offset) {
  return bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);
}

extension _Let<T> on T {
  R let<R>(R Function(T) block) => block(this);
}
