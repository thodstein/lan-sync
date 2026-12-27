import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/contact_models.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/contacts/contacts_sync_service.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Link {
  _Link({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
    required this.server,
    required this.clientConn,
    required this.serverConn,
    required this.tempDir,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;
  final Directory tempDir;

  static Future<_Link> open() async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_v39_svc_');
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final cryptoA = CryptoService(secretStore: InMemorySecretStore());
    final cryptoB = CryptoService(secretStore: InMemorySecretStore());
    final idA = await cryptoA.loadOrCreateIdentity();
    final idB = await cryptoB.loadOrCreateIdentity();
    final port = await _freePort();
    final server = TransportServer(
      crypto: cryptoB,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
      onPairChannel: (_) async {},
      port: port,
    );
    try {
      await dbA.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: idB.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: port,
      );
      await dbB.upsertPairedDevice(
        name: 'PC',
        platform: 'windows',
        publicKey: idA.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: port,
      );
      await server.start();
      final serverConnFuture = server.connections.first;
      final client = TransportClient(
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
      );
      final clientConn = await client.connect(
        host: '127.0.0.1',
        port: port,
        expectedDeviceId: idB.deviceId,
      );
      final serverConn = await serverConnFuture.timeout(
        const Duration(seconds: 5),
      );
      return _Link(
        dbA: dbA,
        dbB: dbB,
        cryptoA: cryptoA,
        cryptoB: cryptoB,
        idA: idA,
        idB: idB,
        server: server,
        clientConn: clientConn,
        serverConn: serverConn,
        tempDir: tempDir,
      );
    } catch (error) {
      await server.dispose();
      await dbA.close();
      await dbB.close();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  Future<FileScanner> scannerFor(
    AppDatabase db,
    CryptoService crypto,
    Directory root,
  ) async {
    await db.setKv(KvKeys.rootFolderPath, root.path);
    return FileScanner(
      db: db,
      crypto: crypto,
      isAndroidOverride: false,
      isWindowsOverride: true,
      documentsDirProvider: () async => root,
    );
  }

  Future<void> dispose() async {
    try {
      await clientConn.close();
    } catch (_) {}
    try {
      await serverConn.close();
    } catch (_) {}
    try {
      await server.dispose();
    } catch (_) {}
    try {
      await dbA.close();
    } catch (_) {}
    try {
      await dbB.close();
    } catch (_) {}
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

class _FakeGateway implements SystemContactsGateway {
  _FakeGateway({this.supported = true});

  bool supported;

  bool granted = true;
  bool failDelete = false;
  bool failUpdate = false;
  bool failCreate = false;
  List<ContactRecord> records = <ContactRecord>[];
  final List<String> created = <String>[];
  final List<String> updated = <String>[];
  final List<String> deleted = <String>[];
  int counter = 0;

  @override
  bool get isSupported => supported;

  @override
  Future<bool> requestPermission() async => granted;

  @override
  Future<List<ContactRecord>> readAll() async => records;

  @override
  Future<String> create(ContactRecord record) async {
    if (failCreate) throw StateError('create failed');
    created.add(record.id);
    counter++;
    return 'sys-$counter';
  }

  @override
  Future<void> update(ContactRecord record, String systemId) async {
    if (failUpdate) throw StateError('update failed');
    updated.add(systemId);
  }

  @override
  Future<void> delete(String systemId) async {
    if (failDelete) throw StateError('delete failed');
    deleted.add(systemId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VCardCodec (v3.9)', () {
    test('кодирование/декодирование всех полей, data-URI фото и коллизий', () {
      final record = ContactRecord(
        id: 'id-1',
        displayName: 'Иван, Петров; Тест',
        firstName: 'Иван',
        lastName: 'Петров',
        phones: const <String>['+7 999 000-00-00', ''],
        emails: const <String>['ivan@example.com'],
        company: 'ООО "Ромашка"',
        notes: 'строка 1\nстрока 2',
        address: 'ул. Ленина, 1',
        birthday: '1990-05-06',
        website: 'https://example.com',
        groups: const <String>['Друзья', 'Работа'],
        photoBase64: 'QUJD',
        updatedAt: DateTime.utc(2026, 12, 27, 10, 11, 12),
      );
      final encoded = VCardCodec.encode(record);
      expect(encoded, contains('ORG:ООО "Ромашка"'));
      expect(encoded, contains('CATEGORIES:Друзья,Работа'));
      final decoded = VCardCodec.decodeAll(encoded).single;
      expect(decoded.id, 'id-1');
      expect(decoded.displayName, record.displayName);
      expect(decoded.firstName, 'Иван');
      expect(decoded.lastName, 'Петров');
      expect(decoded.phones, <String>['+7 999 000-00-00']);
      expect(decoded.emails, <String>['ivan@example.com']);
      expect(decoded.company, record.company);
      expect(decoded.notes, record.notes);
      expect(decoded.address, 'ул. Ленина, 1');
      expect(decoded.birthday, '1990-05-06');
      expect(decoded.website, record.website);
      expect(decoded.groups, record.groups);
      expect(decoded.photoBase64, 'QUJD');
      expect(decoded.updatedAt, record.updatedAt);

      final all = VCardCodec.encodeAll(<ContactRecord>[
        record,
        record.copyWith(id: 'del', isDeleted: true),
      ]);
      expect(VCardCodec.decodeAll(all), hasLength(1));

      final tricky = VCardCodec.decodeAll(
        'BEGIN:VCARD\n'
        'VERSION:3.0\n'
        'N:Фамилия;Имя;;;\n'
        'TEL;TYPE=CELL:\n'
        'EMAIL;TYPE=INTERNET:\n'
        'ADR;TYPE=HOME:;;Улица 1;Город;;;\n'
        'BDAY:\n'
        'URL:\n'
        'CATEGORIES:A\\,B,C,C\n'
        'PHOTO;ENCODING=b;TYPE=JPEG:data:image/jpeg;base64, QUJD REVG\n'
        'NOTE:line1\\nline2\\, x\\; y\\\\z\n'
        'X-LANSYNC-UPDATED:not-a-number\n'
        'NO_COLON_LINE\n'
        'END:VCARD\n'
        'OUTSIDE:ignored\n',
      ).single;
      expect(tricky.displayName, 'Имя Фамилия');
      expect(tricky.id, startsWith('vcf-'));
      expect(tricky.phones, isEmpty);
      expect(tricky.emails, isEmpty);
      expect(tricky.address, 'Улица 1, Город');
      expect(tricky.groups, <String>['A,B', 'C']);
      expect(tricky.photoBase64, 'QUJDREVG');
      expect(tricky.notes, 'line1\nline2, x; y\\z');

      final emptyName = VCardCodec.decodeAll('BEGIN:VCARD\nEND:VCARD\n').single;
      expect(emptyName.displayName, 'Без имени');
      expect(VCardCodec.decodeAll('END:VCARD\n'), isEmpty);
    });
  });

  group('ContactsSyncService (v3.9)', () {
    test('бэкапы, восстановление, статус и очистка устаревших .vcf', () async {
      final link = await _Link.open();
      final root = Directory(p.join(link.tempDir.path, 'root_a'));
      await root.create(recursive: true);
      final scanner = await link.scannerFor(link.dbA, link.cryptoA, root);
      final service = ContactsSyncService(
        db: link.dbA,
        scanner: scanner,
        gateway: _FakeGateway(supported: false),
        clock: () => DateTime.utc(2026, 12, 27, 12),
      );
      try {
        expect(service.isSystemContactsSupported, isFalse);
        final saved = await service.saveContact(
          ContactRecord(
            id: 'c1',
            displayName: 'Алиса',
            phones: const <String>['+7 999 111-22-33'],
            emails: const <String>['alice@example.com'],
            updatedAt: DateTime.utc(2026),
          ),
        );
        expect(saved.id, 'c1');

        final dir = Directory(p.join(root.path, 'Contacts'));
        expect(
          await File(
            p.join(dir.path, ContactsSyncService.contactsBackupFileName),
          ).exists(),
          isTrue,
        );
        expect(
          await File(
            p.join(dir.path, ContactsSyncService.contactsMetadataFileName),
          ).exists(),
          isTrue,
        );
        // Старый .vcf и посторонний файл: .vcf удаляется, прочие остаются.
        final stale = File(p.join(dir.path, 'stale_contact.vcf'));
        await stale.writeAsString('BEGIN:VCARD\nEND:VCARD\n');
        final other = File(p.join(dir.path, 'keep.txt'));
        await other.writeAsString('x');
        await service.exportBackupFiles();
        expect(await stale.exists(), isFalse);
        expect(await other.exists(), isTrue);

        final status = await service.getBackupStatus();
        expect(status.activeContacts, 1);
        expect(status.backupExists, isTrue);
        expect(status.backupFilePath, endsWith('contacts_backup.vcf'));
        expect(status.updatedAt, isNotNull);

        // Импорт vCard изменяет существующий и добавляет новый контакт.
        final imported = await service.importVCardContent(
          'BEGIN:VCARD\nVERSION:3.0\nFN:Алиса Новая\n'
          'X-LANSYNC-ID:c1\nX-LANSYNC-UPDATED:2000\nTEL:+79990000000\n'
          'END:VCARD\n'
          'BEGIN:VCARD\nVERSION:3.0\nFN:Боб\nTEL:+79991112233\n'
          'END:VCARD\n',
        );
        expect(imported, 2);
        final records = await service.loadRecords();
        expect(records, hasLength(2));
        expect(
          records.any((r) => r.id == 'c1' && r.displayName == 'Алиса Новая'),
          isTrue,
        );

        // Удаление контакта: tombstone и обновлённый бэкап без удалённого.
        await service.deleteContact('c1');
        await service.deleteContact('missing');
        expect((await service.loadRecords()).any((r) => r.id == 'c1'), isFalse);
        expect(
          (await service.loadRecords(includeDeleted: true))
              .any((r) => r.id == 'c1' && r.isDeleted),
          isTrue,
        );

        // Восстановление из файла.
        final restored = await service.restoreFromBackupFile();
        expect(restored, greaterThanOrEqualTo(1));

        // Ошибки восстановления.
        await File(p.join(dir.path, ContactsSyncService.contactsBackupFileName))
            .delete();
        await expectLater(
          service.restoreFromBackupFile(),
          throwsA(isA<ContactsSyncException>()),
        );
        await link.dbA.setKv(KvKeys.rootFolderPath, '');
        final androidScanner = FileScanner(
          db: link.dbA,
          crypto: link.cryptoA,
          isAndroidOverride: true,
          isWindowsOverride: false,
        );
        final androidService = ContactsSyncService(
          db: link.dbA,
          scanner: androidScanner,
          gateway: _FakeGateway(supported: false),
        );
        await expectLater(
          androidService.restoreFromBackupFile(),
          throwsA(isA<ContactsSyncException>()),
        );
        final statusNoRoot = await androidService.getBackupStatus();
        expect(statusNoRoot.directoryPath, isNull);
        expect(statusNoRoot.backupExists, isFalse);
        expect(statusNoRoot.updatedAt, isNotNull);
      } finally {
        await link.dispose();
      }
    });

    test('gateway: синхронизация, tombstone, retry при ошибках update/create/delete', () async {
      final link = await _Link.open();
      final root = Directory(p.join(link.tempDir.path, 'root_b'));
      await root.create(recursive: true);
      final scanner = await link.scannerFor(link.dbB, link.cryptoB, root);
      final gateway = _FakeGateway(supported: true);
      final now = DateTime.utc(2026, 12, 27, 12);
      final service = ContactsSyncService(
        db: link.dbB,
        scanner: scanner,
        gateway: gateway,
        clock: () => now,
      );
      try {
        expect(service.isSystemContactsSupported, isTrue);
        // Предварительно: локальный контакт с systemId, совпадающий с системным.
        await link.dbB.upsertContactRecords(<ContactRecordsCompanion>[
          ContactRecord(
            id: 'local-sys',
            displayName: 'Старое имя',
            systemId: 'sys-1',
            phones: const <String>['+7 999 000-00-00'],
            updatedAt: DateTime.utc(2026, 1, 1),
          ).toCompanion(),
          ContactRecord(
            id: 'local-phone',
            displayName: 'По телефону',
            phones: const <String>['+7 999 555-55-55'],
            updatedAt: DateTime.utc(2026, 1, 1),
          ).toCompanion(),
          ContactRecord(
            id: 'local-only',
            displayName: 'Только локально',
            updatedAt: DateTime.utc(2026, 1, 1),
          ).toCompanion(),
          ContactRecord(
            id: 'local-gone',
            displayName: 'Удалён в системе',
            systemId: 'sys-gone',
            updatedAt: DateTime.utc(2026, 1, 1),
          ).toCompanion(),
          ContactRecord(
            id: 'local-deleted',
            displayName: 'Уже удалён',
            systemId: 'sys-deleted',
            isDeleted: true,
            updatedAt: DateTime.utc(2026, 1, 1),
          ).toCompanion(),
        ]);
        gateway.records = <ContactRecord>[
          ContactRecord(
            id: 'raw-1',
            displayName: 'Новое имя',
            systemId: 'sys-1',
            phones: const <String>['+7 999 000-00-00'],
            updatedAt: now,
          ),
          ContactRecord(
            id: 'raw-2',
            displayName: 'Тот же телефон',
            phones: const <String>['8 (999) 555-55-55'],
            updatedAt: now,
          ),
          ContactRecord(
            id: 'raw-3',
            displayName: 'Совсем новый',
            systemId: 'sys-new',
            emails: const <String>['new@example.com'],
            updatedAt: now,
          ),
          ContactRecord(
            id: 'raw-4',
            displayName: 'Без systemId',
            updatedAt: now,
          ),
        ];
        await service.syncFromSystem();
        final synced = await service.loadRecords(includeDeleted: true);
        expect(
          synced.firstWhere((r) => r.id == 'local-sys').displayName,
          'Новое имя',
        );
        expect(synced.any((r) => r.id == 'local-phone'), isTrue);
        expect(synced.any((r) => r.id == 'local-only' && !r.isDeleted), isTrue);
        expect(synced.any((r) => r.id == 'local-gone' && r.isDeleted), isTrue);
        expect(synced.any((r) => r.id == 'local-deleted'), isTrue);
        expect(synced.any((r) => r.displayName == 'Совсем новый'), isTrue);

        // Повторный проход без изменений — updatedAt не меняется.
        final beforeSecond = synced
            .where((r) => r.id == 'local-phone')
            .single
            .updatedAt;
        await service.syncFromSystem();
        final afterSecond = (await service.loadRecords(includeDeleted: true))
            .where((r) => r.id == 'local-phone')
            .single
            .updatedAt;
        expect(afterSecond, beforeSecond);

        // applyToSystem: удаление, update→create fallback, create failure.
        gateway
          ..failDelete = true
          ..failUpdate = true
          ..failCreate = false;
        await service.applyToSystem(<ContactRecord>[
          ContactRecord(
            id: 'd1',
            displayName: 'Удалить',
            systemId: 'sys-del',
            isDeleted: true,
            updatedAt: now,
          ),
          ContactRecord(
            id: 'd2',
            displayName: 'Удалить без id',
            isDeleted: true,
            updatedAt: now,
          ),
          ContactRecord(
            id: 'u1',
            displayName: 'Обновить',
            systemId: 'sys-upd',
            updatedAt: now,
          ),
          ContactRecord(id: 'n1', displayName: 'Создать', updatedAt: now),
        ]);
        expect(gateway.created, containsAll(<String>['u1', 'n1']));

        gateway.failCreate = true;
        await service.applyToSystem(<ContactRecord>[
          ContactRecord(id: 'n2', displayName: 'Не создать', updatedAt: now),
          ContactRecord(
            id: 'u2',
            displayName: 'Не обновить',
            systemId: 'sys-upd2',
            updatedAt: now,
          ),
        ]);

        // saveContact/deleteContact с gateway.
        gateway.failCreate = false;
        gateway.failUpdate = false;
        final created = await service.saveContact(
          ContactRecord(id: 'c-new', displayName: 'Новый', updatedAt: now),
        );
        expect(created.id, 'c-new');
        await service.deleteContact('c-new');

        // Отказ в разрешении.
        gateway.granted = false;
        await expectLater(
          service.syncFromSystem(),
          throwsA(isA<ContactsSyncException>()),
        );
        // Неподдерживаемый gateway: методы безопасно пропускаются.
        final unsupported = ContactsSyncService(
          db: link.dbB,
          scanner: scanner,
          gateway: _FakeGateway(supported: false),
        );
        await unsupported.syncFromSystem();
        await unsupported.applyToSystem(const <ContactRecord>[]);
      } finally {
        await link.dispose();
      }
    });

    test('RPC snapshot/apply и syncWithConnection через loopback', () async {
      final link = await _Link.open();
      final rootA = Directory(p.join(link.tempDir.path, 'root_rpc_a'));
      final rootB = Directory(p.join(link.tempDir.path, 'root_rpc_b'));
      await rootA.create(recursive: true);
      await rootB.create(recursive: true);
      final scannerA = await link.scannerFor(link.dbA, link.cryptoA, rootA);
      final scannerB = await link.scannerFor(link.dbB, link.cryptoB, rootB);
      final serviceA = ContactsSyncService(
        db: link.dbA,
        scanner: scannerA,
        gateway: _FakeGateway(supported: false),
        clock: () => DateTime.utc(2026, 12, 27, 12),
      );
      final serviceB = ContactsSyncService(
        db: link.dbB,
        scanner: scannerB,
        gateway: _FakeGateway(supported: false),
        clock: () => DateTime.utc(2026, 12, 27, 12),
      );
      try {
        await serviceA.saveContact(
          ContactRecord(
            id: 'a-1',
            displayName: 'Алиса',
            phones: const <String>['+7 999 123-45-67'],
            updatedAt: DateTime.utc(2026, 12, 27, 10),
          ),
        );
        await serviceB.saveContact(
          ContactRecord(
            id: 'b-1',
            displayName: 'Боб',
            emails: const <String>['bob@example.com'],
            updatedAt: DateTime.utc(2026, 12, 27, 9),
          ),
        );

        final snapshot = await serviceA.handleSnapshotRequest(
          const <String, dynamic>{},
        );
        expect((snapshot['records'] as List), hasLength(1));

        // Некорректные записи игнорируются, применяется только валидная.
        final applied = await serviceB.handleApplyRequest(<String, dynamic>{
          'records': <dynamic>[
            <String, dynamic>{
              'id': 'a-1',
              'displayName': 'Алиса',
              'phones': <String>['+7 999 123-45-67'],
              'updatedAt': DateTime.utc(
                2026,
                12,
                27,
                10,
              ).millisecondsSinceEpoch,
            },
            'bad-record',
            <String, dynamic>{'id': null, 'updatedAt': 'bad'},
          ],
        });
        expect(applied['applied'], isTrue);
        expect(applied['count'], greaterThanOrEqualTo(2));

        // Только отправка (canReceive=false): сервер получает снимок.
        final receivedByServer = <Map<String, dynamic>>[];
        link.serverConn.registerMethodHandler('contacts_apply', (params) async {
          receivedByServer.add(params);
          return serviceB.handleApplyRequest(params);
        });
        link.serverConn.registerMethodHandler('contacts_snapshot', (
          params,
        ) async {
          return serviceB.handleSnapshotRequest(params);
        });
        await serviceA.syncWithConnection(
          link.clientConn,
          canSend: true,
          canReceive: false,
        );
        expect(receivedByServer, hasLength(1));
        expect(receivedByServer.single['records'], isA<List<dynamic>>());

        // Полная синхронизация: A получает снимок B, B получает снимок A.
        await serviceA.saveContact(
          ContactRecord(
            id: 'a-2',
            displayName: 'Алиса 2',
            updatedAt: DateTime.utc(2026, 12, 27, 11),
          ),
        );
        await serviceA.syncWithConnection(
          link.clientConn,
          canSend: true,
          canReceive: true,
        );
        final recordsA = await serviceA.loadRecords();
        expect(recordsA.any((r) => r.id == 'a-2'), isTrue);
        expect(recordsA.any((r) => r.id == 'b-1'), isTrue);
        final recordsB = await serviceB.loadRecords();
        expect(recordsB.any((r) => r.id == 'a-2'), isTrue);

        // canSend=false, canReceive=true: только приём снимка B.
        await serviceA.syncWithConnection(
          link.clientConn,
          canSend: false,
          canReceive: true,
        );
        // Оба флага false — ранний выход.
        await serviceA.syncWithConnection(
          link.clientConn,
          canSend: false,
          canReceive: false,
        );
      } finally {
        await link.dispose();
      }
    });
  });

  group('DeviceCallAudioBackend и NativeBridge (v3.9)', () {
    test(
      'аудио-бэкенд: playback PCM, speaker, ошибки плагинов и dispose',
      () async {
        const channel = MethodChannel('lan_sync/native');
        final calls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              if (call.method == 'pcmPlayStart' ||
                  call.method == 'pcmPlayChunk' ||
                  call.method == 'pcmPlayStop' ||
                  call.method == 'callSetSpeaker') {
                return true;
              }
              return null;
            });
        final backend = DeviceCallAudioBackend(sampleRate: 16000, channels: 1);
        try {
          expect(
            await backend.startCapture((_) {}),
            isFalse,
            reason: 'без плагина record захват недоступен',
          );
          final playbackSupported = Platform.isWindows || Platform.isAndroid;
          expect(await backend.startPlayback(), playbackSupported);
          await backend.writePlayback(Uint8List(0));
          await backend.writePlayback(Uint8List.fromList(<int>[1, 2, 3]));
          await backend.stopPlayback();
          await backend.setSpeaker(true);
          await backend.startRingtone();
          await backend.stopRingtone();
          await backend.dispose();
          await backend.dispose();
          expect(
            await backend.startPlayback(),
            isFalse,
            reason: 'после dispose playback недоступен',
          );
          expect(await backend.startCapture((_) {}), isFalse);
          await backend.stopCapture();
          if (playbackSupported) {
            expect(
              calls,
              containsAll(<String>['pcmPlayStart', 'callSetSpeaker']),
            );
            expect(calls.where((method) => method == 'pcmPlayChunk').length, 1);
            expect(
              calls.where((method) => method == 'callSetSpeaker').length,
              1,
            );
          } else {
            expect(calls, isEmpty);
          }
        } finally {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        }
      },
    );

    test(
      'CallHistoryEntry JSON и NativeBridge: launch actions, free space, PCM',
      () async {
        const channel = MethodChannel('lan_sync/native');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              switch (call.method) {
                case 'getFreeSpace':
                  return <String, dynamic>{'freeBytes': 123456789};
                case 'pcmPlayStart':
                case 'pcmPlayChunk':
                case 'pcmPlayStop':
                case 'callSetSpeaker':
                  return true;
                case 'consumeLaunchAction':
                  return 'lansync://from-native';
                default:
                  return null;
              }
            });
        try {
          final entry = CallHistoryEntry(
            id: 'h1',
            callId: 'call-1',
            peerId: 'peer-1',
            peerName: 'Phone',
            incoming: true,
            outcome: CallOutcome.answered,
            startedAt: DateTime.utc(2026, 12, 27, 10),
            connectedAt: DateTime.utc(2026, 12, 27, 10, 0, 1),
            endedAt: DateTime.utc(2026, 12, 27, 10, 1, 0),
            durationMs: 59000,
            error: 'none',
          );
          final json = entry.toJson();
          expect(json['outcome'], 'answered');
          final parsed = CallHistoryEntry.fromJson(json);
          expect(parsed.connectedAt, entry.connectedAt);
          expect(parsed.durationMs, 59000);
          expect(parsed.toString(), contains('call-1'));

          final stringDates = CallHistoryEntry.fromJson(<String, dynamic>{
            'id': 'h2',
            'callId': 'call-2',
            'outcome': 'unknown',
            'startedAt': '2026-12-27T10:00:00Z',
            'endedAt': '2026-12-27T10:00:01Z',
            'durationMs': -5,
            'error': '  ',
          });
          expect(stringDates.outcome, CallOutcome.ended);
          expect(stringDates.durationMs, 0);
          expect(stringDates.error, isNull);
          final emptyJson = CallHistoryEntry.fromJson(<String, dynamic>{});
          expect(emptyJson.outcome, CallOutcome.ended);
          expect(emptyJson.startedAt.millisecondsSinceEpoch, 0);
          expect(emptyJson.endedAt, emptyJson.startedAt);

          // launch actions: pending-очередь и поток с подписчиком.
          NativeBridge.resetLaunchActionsForTesting();
          NativeBridge.setInitialLaunchAction('  ');
          expect(await NativeBridge.consumeLaunchAction(), isNull);
          NativeBridge.setInitialLaunchAction('lansync://pending');
          expect(await NativeBridge.consumeLaunchAction(), 'lansync://pending');
          expect(await NativeBridge.consumeLaunchAction(), isNull);
          NativeBridge.pushLaunchAction('   ');
          final streamed = <String>[];
          final sub = NativeBridge.launchActions.listen(streamed.add);
          NativeBridge.pushLaunchAction('lansync://stream');
          NativeBridge.enqueueLaunchAction('lansync://enqueue');
          await Future<void>.delayed(Duration.zero);
          await sub.cancel();
          expect(streamed, <String>['lansync://stream', 'lansync://enqueue']);

          // getFreeSpace / PCM / speaker.
          expect(await NativeBridge.getFreeSpace(path: '/tmp'), 123456789);
          expect(await NativeBridge.getFreeSpaceMb(path: '/tmp'), 117);
          final native = Platform.isWindows || Platform.isAndroid;
          expect(await NativeBridge.pcmPlayStart(), native);
          expect(await NativeBridge.pcmPlayChunk(Uint8List(0)), isFalse);
          expect(
            await NativeBridge.pcmPlayChunk(Uint8List.fromList(<int>[1, 2])),
            native,
          );
          expect(await NativeBridge.pcmPlayStop(), native);
          expect(await NativeBridge.callSetSpeaker(true), native);
          // На не-Android платформе Android-методы безопасно возвращают false.
          expect(await NativeBridge.acquireMulticastLock(), isFalse);
          expect(await NativeBridge.releaseMulticastLock(), isFalse);
          expect(await NativeBridge.isMulticastLockHeld(), isFalse);
          expect(await NativeBridge.setSecureFlag(true), isFalse);
          expect(await NativeBridge.pickDirectory(), isNull);
          expect(await NativeBridge.isNotificationListenerEnabled(), isFalse);
          expect(
            await NativeBridge.replyToNotification(replyKey: 'k', text: 't'),
            isFalse,
          );
          expect(await NativeBridge.isAutofillServiceEnabled(), isFalse);
          expect(
            await NativeBridge.setAutofillEntries(
              const <Map<String, String>>[],
            ),
            isFalse,
          );
          expect(await NativeBridge.verifyApkSignature('/tmp/a.apk'), isFalse);
          expect(await NativeBridge.installApk('/tmp/a.apk'), 'unsupported');
        } finally {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
          NativeBridge.resetLaunchActionsForTesting();
        }
      },
    );
  });
}
