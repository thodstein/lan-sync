import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/auth/auth_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/contact_models.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/notifications/notification_mirror_service.dart';
import 'package:lan_sync/vault/contacts/contacts_sync_service.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

class _FakeContactsGateway implements SystemContactsGateway {
  _FakeContactsGateway({List<ContactRecord>? initial})
    : contacts = initial ?? <ContactRecord>[];

  @override
  bool get isSupported => true;

  bool granted = true;
  final List<ContactRecord> contacts;

  @override
  Future<String> create(ContactRecord record) async {
    final id = 'sys-${contacts.length + 1}';
    contacts.add(record.copyWith(systemId: id));
    return id;
  }

  @override
  Future<void> delete(String systemId) async {
    contacts.removeWhere((item) => item.systemId == systemId);
  }

  @override
  Future<List<ContactRecord>> readAll() async =>
      List<ContactRecord>.of(contacts);

  @override
  Future<bool> requestPermission() async => granted;

  @override
  Future<void> update(ContactRecord record, String systemId) async {
    final index = contacts.indexWhere((item) => item.systemId == systemId);
    if (index >= 0) {
      contacts[index] = record.copyWith(systemId: systemId);
    }
  }
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('AuthService: PIN, смена, блокировка, таймаут и secure-флаги', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    final auth = AuthService(
      db: db,
      crypto: CryptoService(secretStore: store),
      secretStore: store,
    );
    try {
      var states = <AuthState>[];
      final sub = auth.stateStream.listen(states.add);
      await auth.initialize();
      expect(auth.isPinSet, isFalse);
      await expectLater(auth.setPin('12'), throwsFormatException);
      await auth.setPin('1234');
      expect(auth.isPinSet, isTrue);
      final wrong = await auth.verifyPinOnly('0000');
      expect(wrong.success, isFalse);
      final ok = await auth.verifyPinOnly('1234');
      expect(ok.success, isTrue);
      auth.lock();
      expect(auth.isLocked, isTrue);
      final submitted = await auth.submitPin('1234');
      expect(submitted.success, isTrue);
      expect(auth.isLocked, isFalse);
      final changed = await auth.changePin(currentPin: '1234', newPin: '5678');
      expect(changed.success, isTrue);
      expect((await auth.verifyPinOnly('5678')).success, isTrue);
      await auth.setBiometricsEnabled(false);
      expect(auth.state.biometricEnabled, isFalse);
      await auth.setBiometricsEnabled(true);
      await auth.setLockTimeoutMinutes(5);
      expect(auth.state.lockTimeoutMinutes, 5);
      await expectLater(auth.setLockTimeoutMinutes(999), throwsArgumentError);
      expect(auth.state.lockTimeoutMinutes, 5);
      auth.addSecureReason('test');
      expect(auth.isSecureFlagActive, isTrue);
      auth.addSecureReason('vault');
      auth.removeSecureReason('test');
      expect(auth.isSecureFlagActive, isTrue);
      auth.removeSecureReason('vault');
      expect(auth.isSecureFlagActive, isFalse);
      auth.handleLifecycleState(AppLifecycleState.paused);
      auth.handleLifecycleState(AppLifecycleState.resumed);
      auth.unlock();
      expect(await auth.authenticateWithBiometrics(reason: 'test'), isFalse);
      expect(states, isNotEmpty);
      await sub.cancel();
    } finally {
      await auth.dispose();
      await db.close();
    }
  });

  test(
    'DuplicateFinderService и StorageCleanerService: SHA-проверки и удаление',
    () async {
      final test = await TestServices.create(isWindows: true);
      final db = test.services.db;
      final now = DateTime.utc(2026, 12, 26, 12);
      try {
        final fileA = File(p.join(test.tempDir.path, 'a.jpg'));
        final fileB = File(p.join(test.tempDir.path, 'b.jpg'));
        final fileC = File(p.join(test.tempDir.path, 'c.jpg'));
        await fileA.writeAsBytes(List<int>.filled(64, 1));
        await fileB.writeAsBytes(List<int>.filled(64, 1));
        await fileC.writeAsBytes(List<int>.filled(32, 2));
        final shaA = await test.services.crypto.sha256File(fileA.path);
        final shaC = await test.services.crypto.sha256File(fileC.path);
        final old = now.subtract(const Duration(days: 60));
        final e1 = await db.upsertIndexEntry(
          relativePath: 'photos/a.jpg',
          absolutePath: fileA.path,
          category: FileCategory.photos.name,
          size: 64,
          modifiedAt: old,
          sha256: shaA,
          syncState: SyncFileState.synced.name,
        );
        await db.upsertIndexEntry(
          relativePath: 'photos/b.jpg',
          absolutePath: fileB.path,
          category: FileCategory.photos.name,
          size: 64,
          modifiedAt: old,
          sha256: shaA,
          syncState: SyncFileState.synced.name,
        );
        final e3 = await db.upsertIndexEntry(
          relativePath: 'photos/c.jpg',
          absolutePath: fileC.path,
          category: FileCategory.photos.name,
          size: 32,
          modifiedAt: old,
          sha256: shaC,
          syncState: SyncFileState.synced.name,
        );
        final dup = await test.services.duplicateFinder.findDuplicates();
        expect(dup.groups, hasLength(1));
        expect(dup.groups.single.entries, hasLength(2));

        final plan = await test.services.cleaner.findCandidates(
          olderThanDays: 30,
        );
        expect(plan.remoteChecked, isFalse);
        expect(plan.candidates, isEmpty);
        expect(plan.note, contains('Не удалось связаться'));

        final deletePlan = CleanupPlan(
          generatedAt: now,
          olderThanDays: 30,
          skippedUnverified: 0,
          remoteChecked: true,
          candidates: <CleanupCandidate>[
            CleanupCandidate(
              indexId: e1.id,
              relativePath: 'photos/a.jpg',
              absolutePath: fileA.path,
              category: FileCategory.photos,
              size: 64,
              modifiedAt: old,
              sha256: shaA,
              verifiedOnPc: true,
            ),
            CleanupCandidate(
              indexId: e3.id,
              relativePath: 'photos/c.jpg',
              absolutePath: fileC.path,
              category: FileCategory.photos,
              size: 32,
              modifiedAt: old,
              sha256: shaC,
              verifiedOnPc: false,
            ),
          ],
        );
        final result = await test.services.cleaner.deleteConfirmed(deletePlan);
        expect(result.deletedCount, 1);
        expect(result.freedBytes, 64);
        expect(result.failedPaths, contains(fileC.path));
        expect(await fileA.exists(), isFalse);
        expect(await fileC.exists(), isTrue);
        expect(await db.getLogs(), isNotEmpty);
      } finally {
        await test.dispose();
      }
    },
  );

  test('ContactsSyncService: vCard, бэкап-файлы, tombstone и синхронизация avec gateway', () async {
    final test = await TestServices.create(isWindows: true);
    final db = test.services.db;
    try {
      final service = test.services.contacts;
      final record = ContactRecord(
        id: 'c1',
        displayName: 'Алиса Иванова',
        firstName: 'Алиса',
        lastName: 'Иванова',
        phones: const <String>['+7 999 123-45-67'],
        emails: const <String>['alice@example.com'],
        company: 'LAN Sync',
        notes: 'Заметка\nстрока',
        updatedAt: DateTime.utc(2026, 12, 26),
      );
      final saved = await service.saveContact(record);
      expect(saved.id, 'c1');
      expect(await service.loadRecords(), hasLength(1));
      final backupDir = Directory(p.join(test.tempDir.path, 'Contacts'));
      expect(
        await File(
          p.join(backupDir.path, ContactsSyncService.contactsBackupFileName),
        ).exists(),
        isTrue,
      );
      expect(
        await File(
          p.join(backupDir.path, ContactsSyncService.contactsMetadataFileName),
        ).exists(),
        isTrue,
      );

      await service.deleteContact('c1');
      expect(await service.loadRecords(), isEmpty);
      expect(await service.loadRecords(includeDeleted: true), hasLength(1));

      final vcard =
          'BEGIN:VCARD\r\nVERSION:3.0\r\n'
          'UID:c2\r\nFN:Боб Петров\r\nN:Петров;Боб;;;\r\n'
          'TEL;TYPE=CELL:+7 888 111-22-33\r\nEMAIL:bob@example.com\r\n'
          'ORG:Example\r\nEND:VCARD\r\n';
      final imported = await service.importVCardContent(vcard);
      expect(imported, 1);
      final active = await service.loadRecords();
      expect(active, hasLength(1));
      expect(active.single.displayName, 'Боб Петров');
      expect(await service.importVCardContent(''), 0);

      await db.setKv(KvKeys.rootFolderPath, '');
      final restored = await service.restoreFromBackupFile();
      expect(restored, greaterThanOrEqualTo(1));

      final gateway = _FakeContactsGateway(
        initial: <ContactRecord>[
          ContactRecord(
            id: 'remote-1',
            displayName: 'Системный',
            systemId: 'sys-1',
            phones: const <String>['+79990000000'],
            updatedAt: DateTime.utc(2026, 1, 1),
          ),
        ],
      );
      final gatewayService = ContactsSyncService(
        db: db,
        scanner: test.services.scanner,
        gateway: gateway,
        clock: () => DateTime.utc(2026, 12, 26),
      );
      await gatewayService.syncFromSystem();
      expect(
        (await gatewayService.loadRecords()).any(
          (c) => c.displayName == 'Системный',
        ),
        isTrue,
      );
      final newContact = await gatewayService.saveContact(
        ContactRecord(
          id: 'c3',
          displayName: 'Новый',
          updatedAt: DateTime.utc(2026, 12, 26),
        ),
      );
      expect(newContact.systemId, isNotNull);
      await gatewayService.deleteContact('c3');
      expect(gateway.contacts.any((c) => c.id == 'c3'), isFalse);

      gateway.granted = false;
      await expectLater(
        gatewayService.syncFromSystem(),
        throwsA(isA<ContactsSyncException>()),
      );
      await gatewayService.applyToSystem(const <ContactRecord>[]);
    } finally {
      await test.dispose();
    }
  });

  test(
    'NotificationMirrorService: настройки, фильтры и ответ через loopback',
    () async {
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
      SecureConnection? clientConn;
      SecureConnection? serverConn;
      final mirror = NotificationMirrorService(db: dbA);
      try {
        expect(await mirror.isMirroringEnabled(), isTrue);
        await mirror.setMirroringEnabled(false);
        expect(await mirror.isMirroringEnabled(), isFalse);
        await mirror.setMirroringEnabled(true);
        expect(await mirror.isImportantOnlyEnabled(), isFalse);
        await mirror.setIgnoredPatterns('com.example, Telegram;;  ,');
        expect(await mirror.ignoredPatterns(), <String>[
          'com.example',
          'telegram',
        ]);
        await mirror.setIgnoredPatterns('');
        expect(await mirror.ignoredPatterns(), isEmpty);
        await mirror.initialize();
        expect(mirror.isSupportedSource, isFalse);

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
        clientConn = await client.connect(
          host: '127.0.0.1',
          port: port,
          expectedDeviceId: idB.deviceId,
        );
        serverConn = await serverConnFuture.timeout(const Duration(seconds: 5));
        serverConn.registerMethodHandler('notification_reply', (params) async {
          return <String, dynamic>{
            'ok': params['replyKey'] == 'key-1' && params['text'] == 'Ответ',
          };
        });
        mirror.setActiveConnection(clientConn);
        final now = DateTime.utc(2026, 12, 26);
        await dbA.upsertNotificationEntry(
          NotificationEntriesCompanion.insert(
            id: 'n1',
            postedAt: now,
            canReply: const Value(true),
            replyKey: const Value('key-1'),
          ),
        );
        final entry = (await dbA.getNotificationEntries()).single;
        expect(await mirror.replyToNotification(entry, 'Ответ'), isTrue);
        expect(await mirror.replyToNotification(entry, 'Другой'), isFalse);
        expect(await mirror.replyToNotification(entry, '   '), isFalse);
        final noKey = entry.copyWith(replyKey: '');
        expect(await mirror.replyToNotification(noKey, 'Ответ'), isFalse);
        mirror.setActiveConnection(null);
        mirror.attachConnectionProvider(() async => clientConn!);
        expect(await mirror.replyToNotification(entry, 'Ответ'), isTrue);
      } finally {
        await mirror.dispose();
        try {
          await clientConn?.close();
        } catch (_) {}
        try {
          await serverConn?.close();
        } catch (_) {}
        await server.dispose();
        await dbA.close();
        await dbB.close();
      }
    },
  );
}
