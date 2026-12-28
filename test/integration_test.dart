import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/file_transfer.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/totp.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'рукопожатие, RPC, докачка файла и синхронизация Vault по loopback',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_it_transport_',
      );
      final dbA = AppDatabase(NativeDatabase.memory());
      final dbB = AppDatabase(NativeDatabase.memory());
      final storeA = InMemorySecretStore();
      final storeB = InMemorySecretStore();
      final cryptoA = CryptoService(secretStore: storeA);
      final cryptoB = CryptoService(secretStore: storeB);
      final idA = await cryptoA.loadOrCreateIdentity();
      final idB = await cryptoB.loadOrCreateIdentity();
      final port = await _freePort();

      final server = TransportServer(
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
        onPairChannel: (_) async {},
        port: port,
      );
      SecureConnection? clientConn;
      SecureConnection? serverConn;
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
          crypto: cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
        );
        clientConn = await client.connect(
          host: '127.0.0.1',
          port: port,
          expectedDeviceId: idA.deviceId,
        );
        serverConn = await serverConnFuture.timeout(const Duration(seconds: 5));
        expect(clientConn.peer?.deviceId, idA.deviceId);
        expect(serverConn.peer?.deviceId, idB.deviceId);

        // RPC поверх AES-256-GCM сессии.
        serverConn.registerMethodHandler('echo', (params) async {
          return <String, dynamic>{'echo': params['value']};
        });
        final echo = await clientConn.request(
          'echo',
          params: <String, dynamic>{'value': 'ping'},
        );
        expect(echo['echo'], 'ping');

        // Потоковая передача чанками с докачкой из .part.
        final sourceBytes = List<int>.generate(
          200 * 1024 + 123,
          (i) => (i * 31 + 7) % 256,
        );
        final sourceFile = File(p.join(tempDir.path, 'source.bin'));
        await sourceFile.writeAsBytes(sourceBytes);
        final sha = await cryptoA.sha256File(sourceFile.path);
        const chunkSize = 64 * 1024;
        serverConn.registerMethodHandler('file_pull', (params) async {
          return FileTransferSender.sendFile(
            connection: serverConn!,
            transferId: '${params['transferId']}',
            file: sourceFile,
            remoteRelativePath: '${params['relativePath']}',
            category: fileCategoryFromWire('${params['category']}'),
            sha256: sha,
            size: sourceBytes.length,
            startOffset: (params['offset'] as num?)?.toInt() ?? 0,
            chunkSize: chunkSize,
          );
        });
        final targetPath = p.join(tempDir.path, 'received.bin');
        final partFile = File('$targetPath.part');
        await partFile.writeAsBytes(sourceBytes.sublist(0, chunkSize + 100));
        final received = await FileTransferReceiver.receive(
          connection: clientConn,
          crypto: cryptoB,
          transferId: 'it-transfer-1',
          remoteRelativePath: 'videos/source.bin',
          category: FileCategory.videos,
          expectedSha256: sha,
          expectedSize: sourceBytes.length,
          targetAbsolutePath: targetPath,
          chunkSize: chunkSize,
        );
        expect(received.resumedFromOffset, chunkSize);
        expect(await File(targetPath).readAsBytes(), equals(sourceBytes));
        expect(await partFile.exists(), isFalse);

        // Синхронизация Vault с разными мастер-ключами и авторезервной копией на ПК.
        final backupDir = Directory(p.join(tempDir.path, 'VaultBackup'));
        var clockA = DateTime.utc(2026, 12, 21, 5, 0);
        final vaultA = PasswordVaultService(
          db: dbA,
          crypto: cryptoA,
          secretStore: storeA,
          recoveryIterations: 2000,
          clock: () => clockA,
          backupDirectoryProvider: () async => backupDir,
        );
        final vaultB = PasswordVaultService(
          db: dbB,
          crypto: cryptoB,
          secretStore: storeB,
          recoveryIterations: 2000,
          clock: () => DateTime.utc(2026, 12, 21, 5, 1),
        );
        await vaultA.createVault();
        await vaultB.createVault();
        final entryA = await vaultA.saveEntry(
          title: 'SiteA',
          username: 'ua',
          password: 'Pa55word!A',
        );
        final entryB = await vaultB.saveEntry(
          title: 'SiteB',
          username: 'ub',
          password: 'Pa55word!B',
        );
        await vaultA.waitForAutoBackup();
        final backupFile = File(
          p.join(backupDir.path, PasswordVaultService.automaticBackupFileName),
        );
        expect(await backupFile.exists(), isTrue);
        final backupStatus = await vaultA.getAutomaticBackupStatus();
        expect(backupStatus.exists, isTrue);
        expect(backupStatus.updatedAt, isNotNull);
        expect(await backupFile.readAsString(), contains('lsyncvault'));

        serverConn.registerMethodHandler(
          'vault_snapshot',
          (params) => vaultA.handleSnapshotRequest(params),
        );
        serverConn.registerMethodHandler(
          'vault_apply',
          (params) => vaultA.handleApplyRequest(params),
        );
        await vaultB.syncWithConnection(
          clientConn,
          canSend: true,
          canReceive: true,
        );
        await vaultA.waitForAutoBackup();

        final entriesA = await vaultA.searchEntries();
        final entriesB = await vaultB.searchEntries();
        expect(entriesA.map((e) => e.title).toSet(), <String>{
          'SiteA',
          'SiteB',
        });
        expect(entriesB.map((e) => e.title).toSet(), <String>{
          'SiteA',
          'SiteB',
        });
        for (final vault in <PasswordVaultService>[vaultA, vaultB]) {
          expect(await vault.revealPassword(entryA.id), 'Pa55word!A');
          expect(await vault.revealPassword(entryB.id), 'Pa55word!B');
        }

        // TOTP и новые метаданные/история паролей переживают слияние Vault.
        await vaultA.saveTotpItem(
          issuer: 'GitHub',
          account: 'a@example.com',
          secret: 'JBSWY3DPEHPK3PXP',
          algorithm: TotpAlgorithm.sha256,
          digits: 8,
          period: 60,
        );
        await vaultB.saveTotpItem(
          issuer: 'Google',
          account: 'b@example.com',
          secret: 'GEZDGNBVGY3TQOJQ',
        );
        await vaultB.syncWithConnection(
          clientConn,
          canSend: true,
          canReceive: true,
        );
        await vaultA.waitForAutoBackup();
        clockA = DateTime.utc(2026, 12, 21, 5, 5);
        final updatedA = await vaultA.saveEntry(
          id: entryA.id,
          title: 'SiteA',
          username: 'ua',
          password: 'NewPa55!A',
          category: 'Work',
          tags: 'job, mail',
          isFavorite: true,
        );
        expect(updatedA.category, 'Work');
        expect(updatedA.isFavorite, isTrue);
        await vaultA.waitForAutoBackup();
        expect(await backupFile.readAsString(), contains('totpEntries'));
        await vaultB.syncWithConnection(
          clientConn,
          canSend: true,
          canReceive: true,
        );
        final entriesBAfter = await vaultB.searchEntries();
        final syncedSite = entriesBAfter.firstWhere(
          (entry) => entry.id == entryA.id,
        );
        expect(syncedSite.category, 'Work');
        expect(syncedSite.tags, 'job, mail');
        expect(syncedSite.isFavorite, isTrue);
        expect(await vaultB.revealPassword(entryA.id), 'NewPa55!A');
        final historyA = await vaultA.revealPasswordHistory(entryA.id);
        expect(historyA.map((item) => item.password), contains('Pa55word!A'));
        final historyB = await vaultB.revealPasswordHistory(entryA.id);
        expect(historyB.map((item) => item.password), contains('Pa55word!A'));
        for (final vault in <PasswordVaultService>[vaultA, vaultB]) {
          final totp = await vault.listTotpItems();
          expect(totp.map((item) => item.issuer).toSet(), <String>{
            'GitHub',
            'Google',
          });
          final github = totp.firstWhere((item) => item.issuer == 'GitHub');
          expect(github.secret, 'JBSWY3DPEHPK3PXP');
          expect(github.algorithm, TotpAlgorithm.sha256);
          expect(github.digits, 8);
          expect(github.period, 60);
        }
        await vaultA.waitForAutoBackup();
        vaultA.dispose();
        vaultB.dispose();
      } finally {
        await clientConn?.close();
        await server.stop();
        await dbA.close();
        await dbB.close();
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {
          // Windows может ещё держать файл резервной копии после синхронизации.
        }
      }
    },
  );

  test('движок синхронизации: телефон -> ПК, раскладка [Категория]/[ГГГГ]/[ММ] и FileIndex', () async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_it_engine_');
    final rootA = Directory(p.join(tempDir.path, 'pc_root'));
    final rootB = Directory(p.join(tempDir.path, 'phone_root'));
    await rootA.create(recursive: true);
    await rootB.create(recursive: true);
    final sourceFile = File(p.join(rootB.path, 'Docs', 'report.pdf'));
    await sourceFile.parent.create(recursive: true);
    final sourceBytes = utf8.encode('%PDF-1.4 LAN Sync integration test');
    await sourceFile.writeAsBytes(sourceBytes);

    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final cryptoA = CryptoService(secretStore: InMemorySecretStore());
    final cryptoB = CryptoService(secretStore: InMemorySecretStore());
    final idA = await cryptoA.loadOrCreateIdentity();
    final idB = await cryptoB.loadOrCreateIdentity();
    final portA = await _freePort();
    final portB = await _freePort();

    TransportServer? serverA;
    TransportServer? serverB;
    SyncEngine? engineA;
    SyncEngine? engineB;
    try {
      for (final db in <AppDatabase>[dbA, dbB]) {
        await db.setKv(
          KvKeys.rootFolderPath,
          identical(db, dbA) ? rootA.path : rootB.path,
        );
        for (final category in FileCategory.values) {
          if (!category.isFileCategory) {
            continue;
          }
          await db.setCategoryRule(
            category,
            enabled: category == FileCategory.documents,
            direction: SyncDirection.phoneToPc.name,
          );
        }
        await db.setCategoryRule(FileCategory.contacts, enabled: false);
        await db.setCategoryRule(FileCategory.passwords, enabled: false);
      }
      await dbA.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: idB.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: portB,
      );
      await dbB.upsertPairedDevice(
        name: 'PC',
        platform: 'windows',
        publicKey: idA.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: portA,
      );

      final scannerA = FileScanner(
        db: dbA,
        crypto: cryptoA,
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      final scannerB = FileScanner(
        db: dbB,
        crypto: cryptoB,
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      final discoveryA = DiscoveryService(
        db: dbA,
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        port: portA,
      );
      final discoveryB = DiscoveryService(
        db: dbB,
        crypto: cryptoB,
        localName: 'Phone',
        localPlatform: 'android',
        port: portB,
      );
      serverA = TransportServer(
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
        onPairChannel: (_) async {},
        port: portA,
      );
      serverB = TransportServer(
        crypto: cryptoB,
        localName: 'Phone',
        localPlatform: 'android',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
        onPairChannel: (_) async {},
        port: portB,
      );
      final clientA = TransportClient(
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
      );
      final clientB = TransportClient(
        crypto: cryptoB,
        localName: 'Phone',
        localPlatform: 'android',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
      );
      engineA = SyncEngine(
        db: dbA,
        crypto: cryptoA,
        scanner: scannerA,
        server: serverA,
        client: clientA,
        discovery: discoveryA,
        localName: 'PC',
        localPlatform: 'windows',
        localIsPcOverride: true,
      );
      engineB = SyncEngine(
        db: dbB,
        crypto: cryptoB,
        scanner: scannerB,
        server: serverB,
        client: clientB,
        discovery: discoveryB,
        localName: 'Phone',
        localPlatform: 'android',
        localIsPcOverride: false,
      );

      final chatA = LanChatService(db: dbA, localName: 'PC');
      final chatB = LanChatService(db: dbB, localName: 'Phone');
      engineA.attachServices(chatService: chatA);
      engineB.attachServices(chatService: chatB);

      final scanB = await scannerB.scan();
      expect(scanB.added, 1, reason: scanB.errors.join('; '));
      await serverB.start();
      await engineA.initialize();
      await engineB.initialize();

      // ПК (PC) подключается к телефону (Phone) и забирает манифест/файлы (phoneToPc).
      await engineA.syncNow(manualHost: '127.0.0.1', manualPort: portB);
      expect(
        engineA.snapshot.phase,
        EnginePhase.idle,
        reason: engineA.snapshot.lastError,
      );
      expect(engineA.snapshot.lastError, isNull);

      final receivedFiles = <File>[];
      await for (final entity in rootA.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          receivedFiles.add(entity);
        }
      }
      expect(receivedFiles, hasLength(1));
      final receivedFile = receivedFiles.single;
      final relative = p
          .relative(receivedFile.path, from: rootA.path)
          .replaceAll('\\', '/');
      expect(
        RegExp(r'^documents/\d{4}/\d{2}/report\.pdf$').hasMatch(relative),
        isTrue,
        reason: relative,
      );
      expect(await receivedFile.readAsBytes(), equals(sourceBytes));

      final indexRows = await dbA.getAllIndexEntries();
      expect(
        indexRows.where(
          (row) => row.category == 'documents' && row.syncState == 'synced',
        ),
        hasLength(1),
      );
      expect(indexRows.where((row) => row.sha256.isNotEmpty), isNotEmpty);
      final logs = await dbA.getLogs(limit: 50);
      expect(
        logs.any(
          (entry) =>
              entry.status == SyncLogStatus.success.name &&
              entry.message.contains('Синхронизация завершена'),
        ),
        isTrue,
      );

      // Загрузка файла с телефона на ПК по push (центр передач + индекс ПК).
      final uploadSource = File(p.join(tempDir.path, 'upload_note.txt'));
      final uploadBytes = utf8.encode('LAN Sync push upload integration test');
      await uploadSource.writeAsBytes(uploadBytes);
      final uploadedRelative = await engineB.uploadFileToRemote(
        localPath: uploadSource.path,
        category: FileCategory.documents,
      );
      expect(uploadedRelative, startsWith('documents/'));
      expect(engineB.transfers.first.status, TransferRecordStatus.completed);
      final uploadedIndex = await dbA.findIndexEntry(
        uploadedRelative,
        'documents',
      );
      expect(uploadedIndex, isNotNull);
      expect(
        await File(uploadedIndex!.absolutePath).readAsBytes(),
        equals(uploadBytes),
      );

      // LAN-чат: текст и вложение с телефона на ПК по E2EE-каналу.
      final sent = await chatB.sendMessage('Hello from Phone');
      expect(sent.status, 'sent', reason: sent.body);
      final messagesA = await dbA.getChatMessages();
      final incomingText = messagesA.firstWhere(
        (message) => message.id == sent.id,
      );
      expect(incomingText.body, 'Hello from Phone');
      expect(incomingText.outgoing, isFalse);

      final attachSource = File(p.join(tempDir.path, 'chat_attach.txt'));
      final attachBytes = utf8.encode('LAN Sync chat attachment payload');
      await attachSource.writeAsBytes(attachBytes);
      final attached = await chatB.sendAttachment(
        attachSource.path,
        caption: 'Файл',
      );
      expect(attached.status, 'sent');
      final messagesA2 = await dbA.getChatMessages();
      final incomingAttach = messagesA2.firstWhere(
        (message) => message.id == attached.id,
      );
      expect(incomingAttach.attachmentName, 'chat_attach.txt');
      expect(incomingAttach.attachmentPath, isNotEmpty);
      expect(
        await File(incomingAttach.attachmentPath).readAsBytes(),
        equals(attachBytes),
      );
      final messagesB = await dbB.getChatMessages();
      expect(
        messagesB.firstWhere((message) => message.id == attached.id).status,
        'sent',
      );

      // Удалённый проводник: список файлов и предпросмотр (временная копия).
      final remoteFiles = await engineA.browseRemoteFiles(query: 'report.pdf');
      final reportEntry = remoteFiles.firstWhere(
        (entry) => entry.fileName == 'report.pdf',
      );
      final previewPath = await engineA.fetchRemoteFileToTemp(reportEntry);
      expect(await File(previewPath).readAsBytes(), equals(sourceBytes));
    } finally {
      await engineA?.dispose();
      await engineB?.dispose();
      await serverA?.dispose();
      await serverB?.dispose();
      await dbA.close();
      await dbB.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });

  test(
    'LAN-чат: офлайн-очередь сохраняет текст и вложение со статусом pending',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'Phone');
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_chat_offline_',
      );
      try {
        final message = await chat.sendMessage('offline message');
        expect(message.status, 'pending');
        final file = File(p.join(tempDir.path, 'offline.txt'));
        await file.writeAsString('offline attachment');
        final attachment = await chat.sendAttachment(
          file.path,
          caption: 'caption',
        );
        expect(attachment.status, 'pending');
        expect(attachment.attachmentName, 'offline.txt');
        final rows = await db.getChatMessages();
        expect(rows.map((row) => row.body).toSet(), <String>{
          'offline message',
          'caption',
        });
        expect(rows.every((row) => row.status == 'pending'), isTrue);
      } finally {
        await chat.dispose();
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    },
  );

  test(
    'Резервная копия настроек: экспорт и импорт правил, Ignore, сетей и KV',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = SettingsBackupService(
        db: db,
        clock: () => DateTime.utc(2026, 12, 21),
      );
      try {
        await db.updateSettings(
          const AppSettingsCompanion(
            batteryThreshold: Value(35),
            bandwidthLimitMbPerSec: Value(5),
            clipboardAutoClearSeconds: Value(45),
          ),
        );
        await db.setCategoryRule(
          FileCategory.documents,
          enabled: false,
          direction: SyncDirection.pcToPhone.name,
        );
        await db.addIgnorePattern('*.bak', isDefault: false);
        await db.addTrustedNetwork(
          ssid: 'HomeWiFi',
          bssid: 'AA:BB:CC:DD:EE:FF',
        );
        await db.setKv(KvKeys.appLanguage, 'en');
        await db.setKv(KvKeys.conflictPolicy, 'preferRemote');
        await db.setKv(KvKeys.maxReceiveFileSizeMb, '256');
        final exported = await service.exportJson(deviceName: 'PC');

        // Меняем настройки после экспорта.
        await db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(10)),
        );
        await db.setCategoryRule(
          FileCategory.documents,
          enabled: true,
          direction: SyncDirection.bidirectional.name,
        );
        await db.addIgnorePattern('*.tmp2', isDefault: false);
        await db.setKv(KvKeys.appLanguage, 'ru');

        final sections = await service.importJson(exported);
        expect(sections, 5);
        final settings = await db.getSettings();
        expect(settings.batteryThreshold, 35);
        expect(settings.bandwidthLimitMbPerSec, 5);
        expect(settings.clipboardAutoClearSeconds, 45);
        final docRule = (await db.getRules()).firstWhere(
          (rule) => rule.category == FileCategory.documents.name,
        );
        expect(docRule.enabled, isFalse);
        expect(docRule.direction, SyncDirection.pcToPhone.name);
        final ignores = await db.getIgnorePatterns();
        expect(
          ignores.any((row) => row.pattern == '*.bak' && row.enabled),
          isTrue,
        );
        expect(ignores.any((row) => row.pattern == '*.tmp2'), isFalse);
        expect(
          (await db.getTrustedNetworks()).any((row) => row.ssid == 'HomeWiFi'),
          isTrue,
        );
        expect(await db.getKv(KvKeys.appLanguage), 'en');
        expect(await db.getKv(KvKeys.conflictPolicy), 'preferRemote');
        expect(await db.getKv(KvKeys.maxReceiveFileSizeMb), '256');
        await expectLater(
          service.importJson('{"format":"other"}'),
          throwsA(isA<SettingsBackupException>()),
        );
      } finally {
        await db.close();
      }
    },
  );

  test('Vault: восстановление .lsyncvault с merge сохраняет локальные данные, историю и TOTP', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final storeA = InMemorySecretStore();
    final storeB = InMemorySecretStore();
    final cryptoA = CryptoService(secretStore: storeA);
    final cryptoB = CryptoService(secretStore: storeB);
    var clockA = DateTime.utc(2026, 12, 21, 10);
    final clockB = DateTime.utc(2026, 12, 21, 11);
    final vaultA = PasswordVaultService(
      db: dbA,
      crypto: cryptoA,
      secretStore: storeA,
      recoveryIterations: 2000,
      clock: () => clockA,
    );
    final vaultB = PasswordVaultService(
      db: dbB,
      crypto: cryptoB,
      secretStore: storeB,
      recoveryIterations: 2000,
      clock: () => clockB,
    );
    try {
      final initA = await vaultA.createVault();
      final entryA = await vaultA.saveEntry(
        title: 'BackupEntry',
        username: 'a',
        password: 'oldA',
      );
      clockA = DateTime.utc(2026, 12, 21, 12);
      await vaultA.saveEntry(
        id: entryA.id,
        title: 'BackupEntry',
        username: 'a',
        password: 'newA',
      );
      await vaultA.saveTotpItem(
        issuer: 'BackupTOTP',
        account: 'a',
        secret: 'JBSWY3DPEHPK3PXP',
        algorithm: TotpAlgorithm.sha256,
        digits: 8,
        period: 30,
      );
      await vaultB.createVault();
      final localB = await vaultB.saveEntry(
        title: 'LocalEntry',
        username: 'b',
        password: 'localB',
      );
      final exported = await vaultA.exportVaultFile(deviceName: 'A');
      final merged = await vaultB.restoreVaultFile(
        exported,
        initA.recoveryKey.phrase,
        merge: true,
      );
      expect(merged.restoredEntries, 2);
      final entries = await vaultB.searchEntries();
      expect(entries.map((entry) => entry.title).toSet(), <String>{
        'BackupEntry',
        'LocalEntry',
      });
      expect(await vaultB.revealPassword(entryA.id), 'newA');
      expect(await vaultB.revealPassword(localB.id), 'localB');
      final totp = await vaultB.listTotpItems();
      expect(totp, hasLength(1));
      expect(totp.single.issuer, 'BackupTOTP');
      expect(totp.single.algorithm, TotpAlgorithm.sha256);
      expect(totp.single.digits, 8);
      final history = await vaultB.revealPasswordHistory(entryA.id);
      expect(history.map((item) => item.password), contains('oldA'));

      final replaced = await vaultB.restoreVaultFile(
        exported,
        initA.recoveryKey.phrase,
        merge: false,
      );
      expect(replaced.restoredEntries, 1);
      final replacedEntries = await vaultB.searchEntries();
      expect(replacedEntries.map((entry) => entry.title).toSet(), <String>{
        'BackupEntry',
      });
      await expectLater(
        vaultB.revealPassword(localB.id),
        throwsA(isA<VaultException>()),
      );
    } finally {
      vaultA.dispose();
      vaultB.dispose();
      await dbA.close();
      await dbB.close();
    }
  });
}
