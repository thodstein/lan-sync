import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/auth/auth_service.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/database/db_encryption.dart';
import 'package:lan_sync/core/diagnostics/crash_reporting_service.dart';
import 'package:lan_sync/core/health/self_healing_service.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/security/security_audit_service.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/network/transport/file_transfer.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transfer_tuning.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' as pc;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:web_socket_channel/io.dart';

import '../tool/relay_server.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Loopback {
  _Loopback({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
    required this.port,
    required this.server,
    required this.clientConn,
    required this.serverConn,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final int port;
  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;

  Future<void> close() async {
    try {
      await clientConn.close();
    } catch (_) {}
    try {
      await serverConn.close();
    } catch (_) {}
    await server.dispose();
    await dbA.close();
    await dbB.close();
  }
}

Future<_Loopback> _openLoopback() async {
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
    return _Loopback(
      dbA: dbA,
      dbB: dbB,
      cryptoA: cryptoA,
      cryptoB: cryptoB,
      idA: idA,
      idB: idB,
      port: port,
      server: server,
      clientConn: clientConn,
      serverConn: serverConn,
    );
  } catch (error) {
    await server.dispose();
    await dbA.close();
    await dbB.close();
    rethrow;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Rules Engine 2.0', () {
    test('глобальные маски, расписание, сеть и шаблоны', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final engine = RulesEngine(
          db: db,
          clock: () => DateTime.utc(2026, 12, 22, 12),
        );
        final quietNight = AutomationRule(
          id: 'night',
          name: 'Ночь',
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.pause,
          startMinute: 23 * 60,
          endMinute: 7 * 60,
          daysMask: 127,
        );
        final workdays = AutomationRule(
          id: 'workdays',
          name: 'Будни',
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.pause,
          daysMask: 0x60,
        );
        final trusted = AutomationRule(
          id: 'trusted',
          name: 'Доверенные сети',
          type: AutomationRuleType.network,
          action: AutomationRuleAction.pause,
          requireTrusted: true,
        );
        final rules = <AutomationRule>[quietNight, workdays, trusted];

        final night = engine.evaluateAutoSyncRules(
          rules,
          const SyncRuleContext(
            weekday: DateTime.tuesday,
            minuteOfDay: 23 * 60 + 30,
            trustedNetwork: true,
          ),
        );
        expect(night.allowed, isFalse);
        expect(night.reason, contains('Ночь'));

        final morning = engine.evaluateAutoSyncRules(
          rules,
          const SyncRuleContext(
            weekday: DateTime.tuesday,
            minuteOfDay: 6 * 60 + 30,
            trustedNetwork: true,
          ),
        );
        expect(morning.allowed, isFalse);

        final noon = engine.evaluateAutoSyncRules(
          rules,
          const SyncRuleContext(
            weekday: DateTime.tuesday,
            minuteOfDay: 12 * 60,
            trustedNetwork: true,
          ),
        );
        expect(noon.allowed, isTrue);

        final weekend = engine.evaluateAutoSyncRules(
          rules,
          const SyncRuleContext(
            weekday: DateTime.saturday,
            minuteOfDay: 12 * 60,
            trustedNetwork: true,
          ),
        );
        expect(weekend.allowed, isFalse);
        expect(weekend.reason, contains('Будни'));

        final publicWifi = engine.evaluateAutoSyncRules(
          rules,
          const SyncRuleContext(
            weekday: DateTime.monday,
            minuteOfDay: 12 * 60,
            trustedNetwork: false,
          ),
        );
        expect(publicWifi.allowed, isFalse);
        expect(publicWifi.reason, contains('Доверенные сети'));

        final allowOverride = engine.evaluateAutoSyncRules(
          <AutomationRule>[
            ...rules,
            const AutomationRule(
              id: 'office-allow',
              name: 'Офис',
              type: AutomationRuleType.network,
              action: AutomationRuleAction.allow,
              ssidPattern: 'Office*',
            ),
          ],
          const SyncRuleContext(
            weekday: DateTime.tuesday,
            minuteOfDay: 12 * 60,
            ssid: 'Office-5G',
            trustedNetwork: true,
          ),
        );
        expect(allowOverride.allowed, isTrue);

        expect(ruleGlobMatch('*.tmp', 'FILE.TMP'), isTrue);
        expect(ruleGlobMatch('photo_?.jpg', 'photo_3.jpg'), isTrue);
        expect(ruleGlobMatch('photo_?.jpg', 'photo_33.jpg'), isFalse);
        expect(ruleGlobMatch('**/cache/*', 'a/b/cache/x'), isTrue);

        // Сохранение/загрузка из KV.
        await engine.saveRules(rules);
        final loaded = await engine.loadRules();
        expect(loaded.length, 3);
        expect(loaded.first.name, 'Ночь');
        expect(
          engine.templates().map((rule) => rule.id),
          contains('tpl-night'),
        );
      } finally {
        await db.close();
      }
    });

    test('фильтры файлов и ограничения по устройствам', () {
      final engine = RulesEngine(db: AppDatabase(NativeDatabase.memory()));
      final rules = <AutomationRule>[
        const AutomationRule(
          id: 'skip-videos',
          name: 'Крупные видео',
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          category: 'videos',
          minSizeMb: 500,
        ),
        const AutomationRule(
          id: 'skip-tmp',
          name: 'Временные',
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          pattern: '*.tmp',
        ),
        const AutomationRule(
          id: 'block-old-phone',
          name: 'Старый телефон',
          type: AutomationRuleType.device,
          action: AutomationRuleAction.skip,
          devicePattern: 'Old*',
          platform: 'android',
        ),
        const AutomationRule(
          id: 'skip-installers',
          name: 'Установщики',
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          pattern: '*.exe, *.msi, *.apk',
        ),
      ];

      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'documents',
            relativePath: 'documents/setup.msi',
            sizeBytes: 1024,
          ),
        ),
        isTrue,
      );
      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'documents',
            relativePath: 'documents/app.apk',
            sizeBytes: 1024,
          ),
        ),
        isTrue,
      );
      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'documents',
            relativePath: 'documents/notes.txt',
            sizeBytes: 1024,
          ),
        ),
        isFalse,
      );

      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'videos',
            relativePath: 'videos/2026/movie.mp4',
            sizeBytes: 700 * 1024 * 1024,
          ),
        ),
        isTrue,
      );
      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'videos',
            relativePath: 'videos/2026/clip.mp4',
            sizeBytes: 30 * 1024 * 1024,
          ),
        ),
        isFalse,
      );
      expect(
        engine.shouldSkipFile(
          rules,
          const FileRuleContext(
            peerName: 'Phone',
            peerPlatform: 'android',
            category: 'documents',
            relativePath: 'documents/report.tmp',
            sizeBytes: 10,
          ),
        ),
        isTrue,
      );
      expect(
        engine.allowsPeer(
          rules,
          const FileRuleContext(peerName: 'Old Phone', peerPlatform: 'android'),
        ),
        isFalse,
      );
      expect(
        engine.allowsPeer(
          rules,
          const FileRuleContext(peerName: 'Old Phone', peerPlatform: 'windows'),
        ),
        isTrue,
      );
      expect(
        engine.allowsPeer(
          rules,
          const FileRuleContext(peerName: 'New Phone', peerPlatform: 'android'),
        ),
        isTrue,
      );
    });
  });

  group('Быстрый транспорт', () {
    test('утилиты: сжатие, ETA, история скорости, блочные хеши', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_tuning_');
      try {
        final repetitive = List<int>.filled(4096, 65);
        final compressed = compressChunk(repetitive);
        expect(compressed.compressed, isTrue);
        expect(compressed.data.length, lessThan(repetitive.length));
        expect(decompressChunk(compressed.data), equals(repetitive));

        final random = Random(424242);
        final randomLike = List<int>.generate(4096, (_) => random.nextInt(256));
        final raw = compressChunk(randomLike);
        expect(raw.compressed, isFalse);
        expect(raw.data.length, randomLike.length);

        expect(
          estimateEta(remainingBytes: 0, speedBytesPerSecond: 0),
          Duration.zero,
        );
        expect(
          estimateEta(remainingBytes: 1000, speedBytesPerSecond: 0),
          isNull,
        );
        expect(
          estimateEta(
            remainingBytes: 10 * 1024 * 1024,
            speedBytesPerSecond: 1024 * 1024,
          ),
          const Duration(seconds: 10),
        );
        expect(formatEta(const Duration(seconds: 10)), contains('10'));

        final history = SpeedHistory(maxPoints: 3);
        history.add(100);
        history.add(0);
        history.add(300);
        history.add(200);
        expect(history.values, <double>[0, 300, 200]);
        expect(history.peak, 300);

        final file = File(p.join(tempDir.path, 'blocks.bin'));
        await file.writeAsBytes(List<int>.generate(600 * 1024, (i) => i % 251));
        final hashes = await computeBlockHashes(file, 256 * 1024);
        expect(hashes.length, 3);
        expect(blockCountForSize(600 * 1024, 256 * 1024), 3);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('дельта-синхронизация блоков и gzip поверх E2EE loopback', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_delta_');
      final link = await _openLoopback();
      try {
        const chunkSize = 64 * 1024;
        const deltaBlockSize = 256 * 1024;
        final sourceFile = File(p.join(tempDir.path, 'source.bin'));
        final original = List<int>.generate(
          700 * 1024,
          (i) => (i * 17 + (i ~/ 97)) % 256,
        );
        await sourceFile.writeAsBytes(original);
        var currentBytes = original;
        var currentSha = await link.cryptoB.sha256File(sourceFile.path);

        link.serverConn.registerMethodHandler('file_pull', (params) async {
          final rawHashes = params['deltaHashes'];
          final hashes = params['delta'] == true && rawHashes is List
              ? rawHashes.map((item) => '$item').toList(growable: false)
              : null;
          return FileTransferSender.sendFile(
            connection: link.serverConn,
            transferId: '${params['transferId']}',
            file: sourceFile,
            remoteRelativePath: '${params['relativePath']}',
            category: fileCategoryFromWire('${params['category']}'),
            sha256: currentSha,
            size: currentBytes.length,
            startOffset: (params['offset'] as num?)?.toInt() ?? 0,
            chunkSize: chunkSize,
            compress: params['compress'] != false,
            deltaBlockHashes: hashes,
            deltaBlockSize:
                (params['deltaBlockSize'] as num?)?.toInt() ?? deltaBlockSize,
          );
        });

        final targetPath = p.join(tempDir.path, 'target.bin');
        final first = await FileTransferReceiver.receive(
          connection: link.clientConn,
          crypto: link.cryptoA,
          transferId: 'delta-1',
          remoteRelativePath: 'documents/source.bin',
          category: FileCategory.documents,
          expectedSha256: currentSha,
          expectedSize: currentBytes.length,
          targetAbsolutePath: targetPath,
          chunkSize: chunkSize,
          deltaBlockSize: deltaBlockSize,
        );
        expect(first.deltaSkippedBlocks, 0);
        expect(await File(targetPath).readAsBytes(), equals(original));

        // Меняем только один блок из трёх — остальные должны переиспользоваться.
        final modified = List<int>.of(original);
        for (var i = deltaBlockSize; i < deltaBlockSize + 2048; i++) {
          modified[i] = (modified[i] + 33) % 256;
        }
        currentBytes = modified;
        await sourceFile.writeAsBytes(currentBytes);
        currentSha = await link.cryptoB.sha256File(sourceFile.path);

        final second = await FileTransferReceiver.receive(
          connection: link.clientConn,
          crypto: link.cryptoA,
          transferId: 'delta-2',
          remoteRelativePath: 'documents/source.bin',
          category: FileCategory.documents,
          expectedSha256: currentSha,
          expectedSize: currentBytes.length,
          targetAbsolutePath: targetPath,
          chunkSize: chunkSize,
          deltaBlockSize: deltaBlockSize,
        );
        expect(second.deltaSkippedBlocks, 2);
        expect(
          second.deltaReusedBytes,
          deltaBlockSize + (currentBytes.length - 2 * deltaBlockSize),
        );
        expect(await File(targetPath).readAsBytes(), equals(modified));
      } finally {
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Relay (NAT traversal)', () {
    test('пересылает E2EE-соединение между двумя устройствами через relay', () async {
      final linkInfo = await _prepareRelayPeers();
      final relay = RelayServer(host: '127.0.0.1', port: 0);
      await relay.start();
      SecureConnection? connA;
      SecureConnection? connB;
      IOWebSocketChannel? wsA;
      IOWebSocketChannel? wsB;
      try {
        final base = 'ws://127.0.0.1:${relay.boundPort}/ws';
        wsA = IOWebSocketChannel.connect(
          Uri.parse(
            '$base?self=${linkInfo.idA.deviceId}&peer=${linkInfo.idB.deviceId}',
          ),
        );
        wsB = IOWebSocketChannel.connect(
          Uri.parse(
            '$base?self=${linkInfo.idB.deviceId}&peer=${linkInfo.idA.deviceId}',
          ),
        );
        await Future.wait<dynamic>(<Future<dynamic>>[wsA.ready, wsB.ready]);
        connA = SecureConnection(
          channel: wsA,
          crypto: linkInfo.cryptoA,
          localName: 'PC',
          localPlatform: 'windows',
          lookupPairedPeer: (deviceId) =>
              lookupPairedPeer(linkInfo.dbA, deviceId),
          isServer: false,
          expectedDeviceId: linkInfo.idB.deviceId,
        );
        connB = SecureConnection(
          channel: wsB,
          crypto: linkInfo.cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) =>
              lookupPairedPeer(linkInfo.dbB, deviceId),
          isServer: true,
        );
        await Future.wait<SecurePeerInfo>(<Future<SecurePeerInfo>>[
          connA.handshakeFuture,
          connB.handshakeFuture,
        ]).timeout(const Duration(seconds: 10));
        expect(connA.peer?.deviceId, linkInfo.idB.deviceId);
        expect(connB.peer?.deviceId, linkInfo.idA.deviceId);

        connB.registerMethodHandler('echo', (params) async {
          return <String, dynamic>{'echo': '${params['value']} через relay'};
        });
        final response = await connA.request(
          'echo',
          params: <String, dynamic>{'value': 'привет'},
        );
        expect(response['echo'], 'привет через relay');
        expect(parseRelayUrls('ws://a/ws, wss://b/ws\nws://c/ws').length, 3);

        await connA.close();
        await connB.close();
        await relay.stop();
        connA = null;
        connB = null;

        final service = RelayTunnelService(
          db: linkInfo.dbA,
          crypto: linkInfo.cryptoA,
          lookupPairedPeer: (deviceId) =>
              lookupPairedPeer(linkInfo.dbA, deviceId),
          localName: 'PC',
          localPlatform: 'windows',
          localDeviceId: linkInfo.idA.deviceId,
          onConnection: (_) {},
        );
        await service.configure(enabled: true, url: 'ws://127.0.0.1:1/ws');
        expect(await service.isEnabled(), isTrue);
        await service.configure(enabled: false);
        expect(await service.isEnabled(), isFalse);
        await expectLater(
          service.configure(enabled: true, url: 'http://не-ws'),
          throwsArgumentError,
        );
        expect(await service.isEnabled(), isFalse);
        await service.dispose();
      } finally {
        await connA?.close();
        await connB?.close();
        try {
          await wsA?.sink.close();
          await wsB?.sink.close();
        } catch (_) {}
        await relay.stop();
        await linkInfo.dispose();
      }
    });
  });

  group('Резервные копии 3-2-1', () {
    test('создаёт три копии, перечисляет, восстанавливает и отклоняет неверную фразу', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_backup_');
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final cryptoService = CryptoService(secretStore: InMemorySecretStore());
        final primary = Directory(p.join(tempDir.path, 'primary'));
        final secondary = Directory(p.join(tempDir.path, 'secondary'));
        final tertiary = Directory(p.join(tempDir.path, 'tertiary'));
        final backup = BackupService(
          db: db,
          crypto: cryptoService,
          deviceName: 'Test-PC',
          appVersion: '2.0.0',
          primaryDirProvider: () async => primary,
          clock: () => DateTime.utc(2026, 12, 22, 9, 30),
        );
        await backup.configure(
          secondaryDir: secondary.path,
          tertiaryDir: tertiary.path,
          retentionCount: 3,
        );
        await db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(33)),
        );
        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-1',
            displayName: const Value('Алиса'),
            phonesJson: const Value('["+7 900 000-00-00"]'),
            updatedAt: DateTime.utc(2026, 12, 22),
          ),
        );
        await db.setKv('custom_key', 'custom_value');

        final result = await backup.createBackup(
          passphrase: 'super-secret-passphrase',
        );
        expect(result.copyCount, 3);
        expect(
          await File(primary.path + Platform.pathSeparator + result.fileName)
              .exists(),
          isTrue,
        );
        expect(
          await File(secondary.path + Platform.pathSeparator + result.fileName)
              .exists(),
          isTrue,
        );
        expect(
          await File(tertiary.path + Platform.pathSeparator + result.fileName)
              .exists(),
          isTrue,
        );
        expect(result.tableCounts['contact_records'], 1);

        final listed = await backup.listBackups();
        expect(listed.length, 1);
        expect(listed.first.deviceName, 'Test-PC');
        expect(listed.first.fileName, result.fileName);

        // Меняем данные и восстанавливаем.
        await db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(99)),
        );
        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-2',
            displayName: const Value('Боб'),
            updatedAt: DateTime.utc(2026, 12, 22),
          ),
        );
        await db.setKv('custom_key', 'broken');

        await expectLater(
          backup.restoreBackup(
            filePath: result.primaryPath,
            passphrase: 'wrong-passphrase',
          ),
          throwsA(isA<BackupException>()),
        );
        final restored = await backup.restoreBackup(
          filePath: result.primaryPath,
          passphrase: 'super-secret-passphrase',
        );
        expect(restored.tablesRestored, greaterThan(10));
        expect(restored.rowsRestored, greaterThan(0));
        expect((await db.getSettings()).batteryThreshold, 33);
        expect(await db.getKv('custom_key'), 'custom_value');
        final contacts = await db.getContactRecords();
        expect(contacts.map((row) => row.id), <String>['contact-1']);
        expect(contacts.first.displayName, 'Алиса');

        // Одинаковые вторичное и внешнее хранилища не дублируют копию.
        await backup.configure(
          secondaryDir: tertiary.path,
          tertiaryDir: tertiary.path,
        );
        final deduped = await backup.createBackup(
          passphrase: 'super-secret-passphrase',
        );
        expect(deduped.copyCount, 2);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Надёжность и доверие', () {
    test('аудит безопасности: оценка, критические пункты и рекомендации', () {
      final now = DateTime.utc(2026, 12, 22, 9);
      final healthy = buildSecurityAuditReport(
        now: now,
        facts: AuditFacts(
          dbEncrypted: true,
          dbCipher: '4.6.1',
          pinSet: true,
          biometricsEnabled: true,
          lockTimeoutMinutes: 5,
          vaultInitialized: true,
          recoveryConfirmed: true,
          weakPasswords: 0,
          reusedPasswords: 0,
          breachedPasswords: 0,
          pairedDevices: 2,
          trustedOnlyNetwork: true,
          webAccessEnabled: false,
          relayEnabled: false,
          autoUpdateEnabled: true,
          betaChannel: false,
          lastBackupAt: now.subtract(const Duration(days: 1)),
          lastBreachCheckAt: now.subtract(const Duration(days: 2)),
        ),
      );
      expect(healthy.score, 100);
      expect(healthy.grade, 'Отлично');
      expect(healthy.isHealthy, isTrue);

      final risky = buildSecurityAuditReport(
        now: now,
        facts: const AuditFacts(
          dbEncrypted: false,
          pinSet: false,
          biometricsEnabled: false,
          lockTimeoutMinutes: 60,
          vaultInitialized: true,
          recoveryConfirmed: false,
          weakPasswords: 7,
          reusedPasswords: 3,
          breachedPasswords: 2,
          pairedDevices: 0,
          trustedOnlyNetwork: false,
          webAccessEnabled: true,
          relayEnabled: true,
          autoUpdateEnabled: false,
          betaChannel: true,
        ),
      );
      expect(risky.score, lessThan(40));
      expect(risky.criticalCount, greaterThanOrEqualTo(2));
      expect(risky.warningCount, greaterThan(0));
      expect(
        risky.items.any(
          (item) =>
              item.severity == AuditSeverity.critical &&
              item.recommendation != null,
        ),
        isTrue,
      );
    });

    test('SecurityAuditService собирает факты из БД', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final store = InMemorySecretStore();
        final cryptoService = CryptoService(secretStore: store);
        final vault = PasswordVaultService(
          db: db,
          crypto: cryptoService,
          secretStore: store,
        );
        final auth = AuthService(
          db: db,
          crypto: cryptoService,
          secretStore: store,
        );
        await db.setKv(KvKeys.trustedOnlyMode, 'true');
        await db.setKv(KvKeys.autoCheckUpdates, 'false');
        final service = SecurityAuditService(
          db: db,
          vault: vault,
          auth: auth,
          clock: () => DateTime.utc(2026, 12, 22, 9),
        );
        final report = await service.run();
        expect(report.items.any((item) => item.id == 'vault'), isTrue);
        expect(report.items.any((item) => item.id == 'updates'), isTrue);
        expect(report.items.any((item) => item.id == 'network'), isTrue);
        expect(report.score, lessThan(100));
        expect(await db.getKv(KvKeys.securityAuditLastAt), isNotNull);
        vault.dispose();
        await auth.dispose();
      } finally {
        await db.close();
      }
    });

    test('самовосстановление: чинит индекс, вложения и старые .part', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_heal_');
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final existing = File(p.join(tempDir.path, 'exists.txt'));
        await existing.writeAsString('ok');
        final missingPath = p.join(tempDir.path, 'missing.txt');
        await db.upsertIndexEntry(
          relativePath: 'documents/exists.txt',
          absolutePath: existing.path,
          category: 'documents',
          size: 2,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: 'aa',
          syncState: SyncFileState.synced.name,
        );
        await db.upsertIndexEntry(
          relativePath: 'documents/missing.txt',
          absolutePath: missingPath,
          category: 'documents',
          size: 5,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: 'bb',
          syncState: SyncFileState.synced.name,
        );
        await db.upsertVaultNoteAttachment(
          VaultNoteAttachmentsCompanion.insert(
            id: 'orphan-attachment',
            noteId: 'no-such-note',
            name: 'orphan.bin',
            encryptedData: 'AAAA',
            createdAt: DateTime.utc(2026, 12, 22),
          ),
        );
        final stalePart = File(p.join(tempDir.path, 'old.part'));
        await stalePart.writeAsBytes(<int>[1, 2, 3]);
        final oldTime = DateTime.now().subtract(const Duration(days: 10));
        await stalePart.setLastModified(oldTime);

        final healer = SelfHealingService(
          db: db,
          tempDirProvider: () async => tempDir,
          stalePartAge: const Duration(days: 7),
        );
        final report = await healer.run();
        expect(report.dbIntegrityOk, isTrue);
        expect(report.repaired, greaterThanOrEqualTo(3));
        expect(
          report.issues.any((issue) => issue.contains('missing.txt')),
          isTrue,
        );
        expect(await stalePart.exists(), isFalse);
        expect(await db.getAllVaultNoteAttachments(), isEmpty);
        final rows = await db.getAllIndexEntries();
        final missingRow = rows.firstWhere(
          (row) => row.relativePath == 'documents/missing.txt',
        );
        expect(missingRow.syncState, SyncFileState.deleted.name);
        final existingRow = rows.firstWhere(
          (row) => row.relativePath == 'documents/exists.txt',
        );
        expect(existingRow.syncState, SyncFileState.synced.name);
        expect(await healer.lastRunAt(), isNotNull);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('история уведомлений обрезается до лимита', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        for (var i = 0; i < 6; i++) {
          await db.upsertNotificationEntry(
            NotificationEntriesCompanion.insert(
              id: 'n-$i',
              title: Value('Заголовок $i'),
              postedAt: DateTime.utc(2026, 12, 22, 9, i),
            ),
          );
        }
        expect(await db.pruneNotificationEntries(keep: 3), 3);
        final rows = await db.getNotificationEntries();
        expect(rows.length, 3);
        expect(rows.map((row) => row.id).toSet(), <String>{
          'n-3',
          'n-4',
          'n-5',
        });
      } finally {
        await db.close();
      }
    });

    test('opt-in отчёты о сбоях: без согласия ничего не пишется', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_crash_');
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final service = CrashReportingService(
          db: db,
          appVersion: '2.0.0',
          reportsDirProvider: () async =>
              Directory(p.join(tempDir.path, 'reports')),
          clock: () => DateTime.utc(2026, 12, 22, 9),
        );
        expect(await service.isEnabled(), isFalse);
        expect(
          await service.capture(StateError('boom'), StackTrace.current),
          isNull,
        );
        expect(await service.listReports(), isEmpty);

        await service.setEnabled(true);
        final path = await service.capture(
          StateError('boom-test'),
          StackTrace.current,
          context: 'unit-test',
        );
        expect(path, isNotNull);
        final reports = await service.listReports();
        expect(reports.length, 1);
        expect(reports.first.message, contains('boom-test'));
        final text = await service.exportReportText(reports.first.path);
        expect(text, contains('LAN Sync crash report'));
        expect(text, contains('unit-test'));
        expect(text, contains('boom-test'));
        await service.clearReports();
        expect(await service.listReports(), isEmpty);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('UpdateService: beta-канал и откат на предыдущую версию', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_update_beta_',
      );
      try {
        final kv = InMemoryUpdateKvStore();
        await kv.set(KvKeys.updateChannel, 'beta');
        await kv.set(KvKeys.updatePreviousVersion, '1.9.0');
        final cryptoService = CryptoService(secretStore: InMemorySecretStore());
        final apkBytes = List<int>.generate(256, (i) => i % 251);
        final apkSha = crypto.sha256.convert(apkBytes).toString();
        final betaVersion = '9.9.9-beta.1';
        final betaBuild = AppVersion.build + 1;
        final manifest = <String, dynamic>{
          'version': betaVersion,
          'build': betaBuild,
          'notes': 'Beta release',
          'assets': <String, dynamic>{
            'android': <String, String>{
              'name': UpdateService.androidAssetName,
              'sha256': apkSha,
            },
          },
        };
        final rollbackManifest = <String, dynamic>{
          'version': '1.9.0',
          'build': 11,
          'notes': 'Stable previous',
          'assets': <String, dynamic>{
            'android': <String, String>{
              'name': UpdateService.androidAssetName,
              'sha256': apkSha,
            },
          },
        };
        final manifestUrl =
            'https://github.com/thodstein/lan-sync/releases/download/v$betaVersion/${UpdateService.updateManifestAssetName}';
        final rollbackManifestUrl =
            'https://github.com/thodstein/lan-sync/releases/download/v1.9.0/${UpdateService.updateManifestAssetName}';
        final client = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/releases?per_page=20')) {
            return http.Response(
              jsonEncode(<Map<String, dynamic>>[
                <String, dynamic>{
                  'tag_name': 'v$betaVersion',
                  'draft': false,
                  'prerelease': true,
                  'assets': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name': UpdateService.updateManifestAssetName,
                      'browser_download_url': manifestUrl,
                      'size': 400,
                    },
                    <String, dynamic>{
                      'name': UpdateService.androidAssetName,
                      'browser_download_url':
                          'https://github.com/thodstein/lan-sync/releases/download/v$betaVersion/${UpdateService.androidAssetName}',
                      'size': apkBytes.length,
                    },
                  ],
                },
              ]),
              200,
              headers: <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }
          if (url == manifestUrl) {
            return http.Response(jsonEncode(manifest), 200);
          }
          if (url.contains('/releases/tags/v1.9.0')) {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'tag_name': 'v1.9.0',
                'draft': false,
                'assets': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': UpdateService.updateManifestAssetName,
                    'browser_download_url': rollbackManifestUrl,
                    'size': 400,
                  },
                  <String, dynamic>{
                    'name': UpdateService.androidAssetName,
                    'browser_download_url':
                        'https://github.com/thodstein/lan-sync/releases/download/v1.9.0/${UpdateService.androidAssetName}',
                    'size': apkBytes.length,
                  },
                ],
              }),
              200,
              headers: <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }
          if (url == rollbackManifestUrl) {
            return http.Response(jsonEncode(rollbackManifest), 200);
          }
          return http.Response('not found', 404);
        });
        final service = UpdateService(
          kvStore: kv,
          crypto: cryptoService,
          httpClient: client,
          updatesDirProvider: () async => tempDir,
          isAndroidOverride: true,
          isWindowsOverride: false,
          clock: () => DateTime.utc(2026, 12, 22, 9),
          exitCallback: (_) {},
        );
        expect(await service.updateChannel(), 'beta');
        expect(await service.isRollbackAvailable(), isTrue);
        final checked = await service.checkForUpdates();
        expect(checked.phase, UpdatePhase.available);
        expect(checked.latest?.version, betaVersion);
        expect(checked.latest?.build, betaBuild);

        final rollback = await service.prepareRollback();
        expect(rollback.phase, UpdatePhase.available);
        expect(rollback.latest?.version, '1.9.0');
        expect(rollback.message, contains('откат'));
        await service.dispose();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('SQLCipher (шифрование БД)', () {
    test(
      'ключ из SecretStore, миграция открытой БД и повторное открытие',
      () async {
        final cipher = DbEncryptionManager.detectCipherVersion();
        if (cipher == null) {
          markTestSkipped('SQLCipher недоступен в тестовом раннере');
          return;
        }
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_sqlcipher_',
        );
        try {
          final store = InMemorySecretStore();
          final key = await DbEncryptionManager.loadOrCreateKey(store);
          expect(key.length, 32);
          expect(await DbEncryptionManager.loadOrCreateKey(store), equals(key));

          final dbPath = p.join(tempDir.path, 'plain.sqlite');
          final raw = sqlite3.sqlite3.open(dbPath);
          raw.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT);');
          raw.execute("INSERT INTO t (name) VALUES ('hello');");
          raw.close();
          expect(
            DbEncryptionManager.isPlaintextSqliteFile(File(dbPath)),
            isTrue,
          );

          final status = await DbEncryptionManager.prepare(
            dbPath: dbPath,
            key: key,
          );
          expect(status.encrypted, isTrue, reason: status.warning);
          expect(status.migratedFromPlaintext, isTrue);
          expect(status.cipher, isNotEmpty);
          expect(
            DbEncryptionManager.isPlaintextSqliteFile(File(dbPath)),
            isFalse,
          );
          expect(File('$dbPath.plain-backup').existsSync(), isFalse);

          final encrypted = sqlite3.sqlite3.open(dbPath);
          encrypted.execute(DbEncryptionManager.pragmaKeySql(key));
          final rows = encrypted.select('SELECT name FROM t;');
          expect(rows.first['name'], 'hello');
          encrypted.close();

          final second = await DbEncryptionManager.prepare(
            dbPath: dbPath,
            key: key,
          );
          expect(second.encrypted, isTrue, reason: second.warning);
          expect(second.migratedFromPlaintext, isFalse);
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('Vault 3.0', () {
    test('passkeys: создание, подпись ECDSA P-256, дескриптор', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      final cryptoService = CryptoService(secretStore: store);
      final vault = PasswordVaultService(
        db: db,
        crypto: cryptoService,
        secretStore: store,
      );
      try {
        await vault.createVault();
        await vault.confirmRecoveryKeySaved();
        final entry = await vault.createPasskey(
          rpId: 'Example.COM',
          rpName: 'Example',
          username: 'alice@example.com',
        );
        expect(entry.rpId, 'example.com');
        expect(entry.algorithm, 'ES256');
        expect(entry.credentialId, isNotEmpty);
        final list = await vault.listPasskeys();
        expect(list.length, 1);

        final challenge = utf8.encode('webauthn-challenge-bytes');
        final signatureB64 = await vault.signPasskeyChallenge(
          entry.id,
          challenge,
        );
        final publicBytes = base64Url.decode(
          base64Url.normalize(entry.publicKey),
        );
        expect(publicBytes.length, 65);
        expect(publicBytes.first, 0x04);
        BigInt bigIntFrom(List<int> bytes) {
          var result = BigInt.zero;
          for (final byte in bytes) {
            result = (result << 8) | BigInt.from(byte & 0xFF);
          }
          return result;
        }

        final x = bigIntFrom(publicBytes.sublist(1, 33));
        final y = bigIntFrom(publicBytes.sublist(33, 65));
        final domain = pc.ECCurve_prime256v1();
        final publicPoint = domain.curve.createPoint(x, y);
        final verifier = pc.ECDSASigner(
          pc.SHA256Digest(),
          pc.HMac(pc.SHA256Digest(), 64),
        );
        verifier.init(
          false,
          pc.PublicKeyParameter<pc.ECPublicKey>(
            pc.ECPublicKey(publicPoint, domain),
          ),
        );
        final signatureBytes = base64Url.decode(
          base64Url.normalize(signatureB64),
        );
        expect(signatureBytes.length, 64);
        final ecSignature = pc.ECSignature(
          bigIntFrom(signatureBytes.sublist(0, 32)),
          bigIntFrom(signatureBytes.sublist(32, 64)),
        );
        expect(
          verifier.verifySignature(Uint8List.fromList(challenge), ecSignature),
          isTrue,
        );
        expect((await vault.listPasskeys()).first.signCount, 1);

        final descriptor = jsonDecode(
          await vault.exportPasskeyDescriptor(entry.id),
        );
        expect(descriptor['rpId'], 'example.com');
        expect(descriptor['username'], 'alice@example.com');
        expect(descriptor.containsKey('d'), isFalse);

        await vault.deletePasskey(entry.id);
        expect(await vault.listPasskeys(), isEmpty);
      } finally {
        vault.dispose();
        await db.close();
      }
    });

    test('защищённые заметки, вложения и шаринг записей', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      final cryptoService = CryptoService(secretStore: store);
      final vault = PasswordVaultService(
        db: db,
        crypto: cryptoService,
        secretStore: store,
      );
      try {
        await vault.createVault();
        await vault.confirmRecoveryKeySaved();
        final note = await vault.saveNote(
          title: 'Коды восстановления',
          content: 'секретный текст заметки',
        );
        expect(
          await vault.revealNoteContent(note.id),
          'секретный текст заметки',
        );
        final attachment = await vault.addNoteAttachment(
          noteId: note.id,
          name: 'recovery.txt',
          bytes: utf8.encode('резервные коды'),
          mimeType: 'text/plain',
        );
        expect(attachment.size, utf8.encode('резервные коды').length);
        expect(
          utf8.decode(await vault.readNoteAttachment(attachment.id)),
          'резервные коды',
        );
        final rawRow = await db.getAllVaultNoteAttachments();
        expect(rawRow.first.encryptedData, isNot(contains('резервные')));
        await vault.deleteNoteAttachment(attachment.id);
        expect(await vault.listNoteAttachments(note.id), isEmpty);
        await vault.deleteNote(note.id);
        expect(await vault.listNotes(), isEmpty);

        final saved = await vault.saveEntry(
          title: 'Bank',
          username: 'user@bank.test',
          password: 'P@ssw0rd!Strong',
          url: 'https://bank.test',
        );
        final share = await vault.exportEntryShare(
          saved.id,
          'share-phrase-123',
        );
        await expectLater(
          vault.importEntryShare(share, 'wrong-phrase-123'),
          throwsA(isA<VaultException>()),
        );
        final imported = await vault.importEntryShare(
          share,
          'share-phrase-123',
        );
        expect(imported.id, isNot(saved.id));
        expect(await vault.revealPassword(imported.id), 'P@ssw0rd!Strong');
        expect(await vault.revealPassword(saved.id), 'P@ssw0rd!Strong');

        expect(await vault.isBreachMonitorEnabled(), isFalse);
        await vault.setBreachMonitorEnabled(true);
        expect(await vault.isBreachMonitorEnabled(), isTrue);
      } finally {
        vault.dispose();
        await db.close();
      }
    });
  });

  group('Гостевой режим и веб-кабинет', () {
    test('гостевая сессия принимает файл по одноразовому коду без сопряжения', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_guest_');
      final db = AppDatabase(NativeDatabase.memory());
      final cryptoService = CryptoService(secretStore: InMemorySecretStore());
      final previousHttpOverrides = HttpOverrides.current;
      // В flutter_test по умолчанию HttpClient замокан (400) — разрешаем
      // реальные запросы к локальному loopback-серверу веб-доступа.
      HttpOverrides.global = null;
      try {
        final scanner = FileScanner(
          db: db,
          crypto: cryptoService,
          isAndroidOverride: false,
          isWindowsOverride: true,
        );
        final web = WebAccessService(
          db: db,
          scanner: scanner,
          localName: 'Test-PC',
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          downloadsDirProvider: () async => tempDir,
        );
        try {
          final session = await web.startGuest(ttl: const Duration(minutes: 5));
          expect(session.code.length, 6);
          expect(session.expiresAt.isAfter(DateTime.now()), isTrue);
          expect(session.urls.single, contains('token=${session.code}'));
          expect(session.urls.single, contains('guest=1'));

          final client = HttpClient();
          try {
            final page = await client.getUrl(Uri.parse(session.urls.first));
            final pageResponse = await page.close();
            final pageBody = await pageResponse.transform(utf8.decoder).join();
            expect(pageResponse.statusCode, 200);
            expect(pageBody, contains('отправить файл рядом'));

            final badUpload = await client.postUrl(
              Uri.parse(
                'http://127.0.0.1:${web.boundPort}/api/guest/upload?token=000000&name=bad.txt',
              ),
            );
            badUpload.add(utf8.encode('nope'));
            final badResponse = await badUpload.close();
            await badResponse.drain<void>();
            expect(badResponse.statusCode, 403);

            final upload = await client.postUrl(
              Uri.parse(
                'http://127.0.0.1:${web.boundPort}/api/guest/upload?token=${session.code}&name=hello.txt',
              ),
            );
            upload.add(utf8.encode('guest-payload'));
            final response = await upload.close();
            final body = await response.transform(utf8.decoder).join();
            expect(response.statusCode, 200);
            expect(jsonDecode(body)['ok'], isTrue);
            final saved = File(
              p.join(tempDir.path, 'LAN Sync Guest', 'hello.txt'),
            );
            expect(await saved.exists(), isTrue);
            expect(await saved.readAsString(), 'guest-payload');
            expect(await web.listGuestFiles(), contains('hello.txt'));
          } finally {
            client.close(force: true);
          }
          await web.stopGuest();
          expect(await web.listGuestFiles(), contains('hello.txt'));
        } finally {
          await web.dispose();
        }

        // Постоянный веб-доступ и статус.
        final web2 = WebAccessService(
          db: db,
          scanner: scanner,
          localName: 'Test-PC',
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          downloadsDirProvider: () async => tempDir,
        );
        try {
          final token = await web2.setPersistentEnabled(true);
          expect(token.length, 32);
          final urls = await web2.persistentUrls();
          expect(urls, isNotEmpty);
          final client = HttpClient();
          try {
            final req = await client.getUrl(
              Uri.parse(
                'http://127.0.0.1:${web2.boundPort}/api/status?token=$token',
              ),
            );
            final response = await req.close();
            final body = await response.transform(utf8.decoder).join();
            expect(response.statusCode, 200);
            final decoded = jsonDecode(body);
            expect(decoded['ok'], isTrue);
            expect(decoded['deviceName'], 'Test-PC');
          } finally {
            client.close(force: true);
          }
        } finally {
          await web2.dispose();
        }
      } finally {
        HttpOverrides.global = previousHttpOverrides;
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Центр общения 2.0', () {
    test(
      'ответы, реакции, статусы, группы, квитанции прочтения и удаление',
      () async {
        final link = await _openLoopback();
        final chatA = LanChatService(db: link.dbA, localName: 'PC');
        final chatB = LanChatService(db: link.dbB, localName: 'Phone');
        try {
          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          var peerOffline = false;
          chatA.attachPeerConnectionProvider((peerId) async {
            if (peerOffline) {
              return null;
            }
            return peerId == link.idB.deviceId ? link.clientConn : null;
          });
          link.serverConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatB.handleIncomingPush(
              link.serverConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.serverConn.registerMethodHandler('chat_react', (params) async {
            await chatB.handleIncomingReaction(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });
          link.serverConn.registerMethodHandler('chat_read', (params) async {
            await chatB.handleIncomingRead(params);
            return <String, dynamic>{'ok': true};
          });
          link.serverConn.registerMethodHandler('chat_presence', (
            params,
          ) async {
            await chatB.handleIncomingPresence(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });
          link.serverConn.registerMethodHandler('chat_delete', (params) async {
            await chatB.handleIncomingDelete(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });
          link.clientConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatA.handleIncomingPush(
              link.clientConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.clientConn.registerMethodHandler('chat_read', (params) async {
            await chatA.handleIncomingRead(params);
            return <String, dynamic>{'ok': true};
          });
          link.clientConn.registerMethodHandler('chat_delete', (params) async {
            await chatA.handleIncomingDelete(link.clientConn, params);
            return <String, dynamic>{'ok': true};
          });

          // Личное сообщение.
          final sent = await chatA.sendMessage('Привет с ПК');
          expect(sent.status, 'sent');
          final receivedOnB = (await link.dbB.getChatMessages()).single;
          expect(receivedOnB.body, 'Привет с ПК');
          expect(receivedOnB.outgoing, isFalse);

          // Реакция.
          await chatA.setReaction(sent.id, '👍');
          expect((await link.dbA.getChatMessage(sent.id))?.reaction, '👍');
          expect((await link.dbB.getChatMessage(sent.id))?.reaction, '👍');

          // Ответ.
          final reply = await chatB.sendMessage(
            'Ответ с телефона',
            replyToId: sent.id,
            replyPreview: 'Привет с ПК',
          );
          expect(reply.status, 'sent');
          final replyOnA = await link.dbA.getChatMessage(reply.id);
          expect(replyOnA?.body, 'Ответ с телефона');
          expect(replyOnA?.replyToId, sent.id);
          expect(replyOnA?.replyPreview, 'Привет с ПК');

          // Квитанция прочтения: телефон отмечает входящее прочитанным.
          await chatB.markIncomingRead();
          expect((await link.dbA.getChatMessage(sent.id))?.status, 'read');

          // Статус присутствия.
          await chatA.setLocalPresence('busy', 'на встрече');
          expect(chatB.remotePresenceFor(link.idA.deviceId)?.status, 'busy');
          expect(
            chatB.remotePresenceFor(link.idA.deviceId)?.text,
            'на встрече',
          );

          // Групповой чат.
          final group = await chatA.createGroup(
            name: 'Семья',
            memberIds: <String>[link.idB.deviceId],
            memberNames: <String, String>{link.idB.deviceId: 'Phone'},
          );
          expect((await chatA.loadGroups()).single.name, 'Семья');
          final groupMessage = await chatA.sendMessage(
            'Всем привет!',
            groupId: group.id,
          );
          expect(groupMessage.groupId, group.id);
          expect(groupMessage.status, 'sent');
          final groupOnB = await link.dbB.getChatMessage(groupMessage.id);
          expect(groupOnB?.groupId, group.id);
          expect(groupOnB?.body, 'Всем привет!');
          expect((await chatB.loadGroups()).single.id, group.id);

          // Групповое сообщение в офлайн-очереди отправляется при появлении
          // связи, даже если прямого соединения нет.
          chatA.setActiveConnection(null);
          peerOffline = true;
          final queuedGroup = await chatA.sendMessage(
            'Офлайн-группа',
            groupId: group.id,
          );
          expect(queuedGroup.status, 'pending');
          peerOffline = false;
          await chatA.flushPendingMessages();
          expect(
            (await link.dbA.getChatMessage(queuedGroup.id))?.status,
            'sent',
          );
          expect(
            (await link.dbB.getChatMessage(queuedGroup.id))?.body,
            'Офлайн-группа',
          );
          chatA.setActiveConnection(link.clientConn);

          // Удаление сообщения синхронизируется.
          await chatA.deleteMessage(sent.id);
          expect(await link.dbA.getChatMessage(sent.id), isNull);
          expect(await link.dbB.getChatMessage(sent.id), isNull);

          // Голосовое сообщение (без загрузчика вложения — только статус очереди не проверяем).
          final tempFile = File(
            p.join(Directory.systemTemp.path, 'lsync_voice_test.m4a'),
          );
          await tempFile.writeAsBytes(List<int>.generate(128, (i) => i));
          final voice = await chatB.sendVoice(
            tempFile.path,
            durationMs: 3200,
            groupId: group.id,
          );
          expect(voice.kind, 'voice');
          expect(voice.voiceDurationMs, 3200);
          await tempFile.delete();
        } finally {
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
        }
      },
    );
  });

  group('Удалённый проводник 2.0', () {
    test('дерево папок, mkdir, rename, delete и очередь операций', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_explorer_',
      );
      final link = await _openLoopback();
      SyncEngine? engine;
      try {
        final root = Directory(p.join(tempDir.path, 'remote_root'));
        await root.create(recursive: true);
        await link.dbB.setKv(KvKeys.rootFolderPath, root.path);
        final reportPath = p.join(
          root.path,
          'documents',
          '2026',
          '12',
          'report.pdf',
        );
        final reportFile = File(reportPath);
        await reportFile.parent.create(recursive: true);
        final bytes = utf8.encode('%PDF-1.7 explorer test');
        await reportFile.writeAsBytes(bytes);
        await link.dbB.upsertIndexEntry(
          relativePath: 'documents/2026/12/report.pdf',
          absolutePath: reportPath,
          category: FileCategory.documents.name,
          size: bytes.length,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: 'sha-report',
          syncState: SyncFileState.synced.name,
        );
        // Включаем только документы для удалённого проводника.
        for (final category in FileCategory.values) {
          await link.dbB.setCategoryRule(
            category,
            enabled: category == FileCategory.documents,
          );
        }

        final scanner = FileScanner(
          db: link.dbB,
          crypto: link.cryptoB,
          isAndroidOverride: false,
          isWindowsOverride: true,
        );
        final discovery = DiscoveryService(
          db: link.dbB,
          crypto: link.cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          port: await _freePort(),
        );
        final clientB = TransportClient(
          crypto: link.cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(link.dbB, deviceId),
        );
        engine = SyncEngine(
          db: link.dbB,
          crypto: link.cryptoB,
          scanner: scanner,
          server: link.server,
          client: clientB,
          discovery: discovery,
          localName: 'Phone',
          localPlatform: 'android',
          localIsPcOverride: true,
        );
        await engine.initialize();

        final rootListing = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{'folder': ''},
        );
        final rootFolders = (rootListing['folders'] as List)
            .map((item) => '${(item as Map)['path']}')
            .toList();
        expect(rootFolders, contains('documents'));

        final docsListing = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{'folder': 'documents'},
        );
        expect(
          (docsListing['folders'] as List).map(
            (item) => '${(item as Map)['path']}',
          ),
          contains('documents/2026'),
        );

        final leafListing = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{'folder': 'documents/2026/12'},
        );
        final entries = leafListing['entries'] as List;
        expect(entries.length, 1);
        expect(
          (entries.first as Map)['relativePath'],
          'documents/2026/12/report.pdf',
        );

        // Поиск по имени в конкретной папке.
        final searchListing = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{
            'folder': 'documents/2026/12',
            'query': 'report',
          },
        );
        expect(
          (searchListing['entries'] as List).any(
            (item) => '${(item as Map)['relativePath']}'.endsWith('report.pdf'),
          ),
          isTrue,
        );

        // Создание папки.
        final mkdir = await link.clientConn.request(
          'remote_mkdir',
          params: <String, dynamic>{
            'folder': 'documents/2026/12',
            'name': 'Archive',
          },
        );
        expect(mkdir['ok'], isTrue);
        expect(
          await Directory(
            p.join(root.path, 'documents', '2026', '12', 'Archive'),
          ).exists(),
          isTrue,
        );
        final afterMkdir = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{'folder': 'documents/2026/12'},
        );
        expect(
          (afterMkdir['folders'] as List).any(
            (item) => '${(item as Map)['path']}' == 'documents/2026/12/Archive',
          ),
          isTrue,
        );

        // Переименование.
        final rename = await link.clientConn.request(
          'remote_rename',
          params: <String, dynamic>{
            'relativePath': 'documents/2026/12/report.pdf',
            'newName': 'renamed.pdf',
          },
        );
        expect(rename['ok'], isTrue);
        expect(rename['relativePath'], 'documents/2026/12/renamed.pdf');
        expect(await reportFile.exists(), isFalse);
        expect(
          await File(
            p.join(root.path, 'documents', '2026', '12', 'renamed.pdf'),
          ).exists(),
          isTrue,
        );

        // Запрет path traversal в имени.
        final badMkdir = await link.clientConn.request(
          'remote_mkdir',
          params: <String, dynamic>{'folder': 'documents', 'name': ''},
        );
        expect(badMkdir['ok'], isFalse);

        // Удаление (на ПК — в корзину версий).
        final delete = await link.clientConn.request(
          'remote_delete',
          params: <String, dynamic>{
            'relativePath': 'documents/2026/12/renamed.pdf',
          },
        );
        expect(delete['ok'], isTrue);
        expect(
          await File(
            p.join(root.path, 'documents', '2026', '12', 'renamed.pdf'),
          ).exists(),
          isFalse,
        );
        final afterDelete = await link.clientConn.request(
          'remote_list',
          params: <String, dynamic>{'folder': 'documents/2026/12'},
        );
        expect((afterDelete['entries'] as List), isEmpty);
        expect(
          await Directory(p.join(root.path, '.lansync_trash')).exists(),
          isTrue,
        );

        // Очередь операций (БД + счётчик).
        final queueId = await engine.enqueueRemoteOperation(
          peerId: link.idA.deviceId,
          type: 'mkdir',
          payload: <String, dynamic>{
            'folder': 'documents',
            'name': 'OfflineFolder',
          },
        );
        expect(queueId, greaterThan(0));
        expect(await engine.pendingRemoteQueueCount(), 1);
        final queueRows = await link.dbB.getRemoteQueueEntries();
        expect(queueRows.single.type, 'mkdir');
        expect(queueRows.single.status, 'pending');
        await link.dbB.updateRemoteQueueEntry(
          queueId,
          status: 'failed',
          error: 'нет связи',
        );
        expect(await engine.pendingRemoteQueueCount(), 0);
        final reset = await link.dbB.resetFailedRemoteQueueEntries();
        expect(reset, 1);
        expect(await engine.pendingRemoteQueueCount(), 1);
        await link.dbB.updateRemoteQueueEntry(queueId, status: 'done');
        expect(await engine.pendingRemoteQueueCount(), 0);
      } finally {
        if (engine != null) {
          await engine.dispose();
        }
        // link.close() закрывает БД; TransportServer уже используется движком.
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });
}

class _RelayPeers {
  _RelayPeers({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;

  Future<void> dispose() async {
    await dbA.close();
    await dbB.close();
  }
}

Future<_RelayPeers> _prepareRelayPeers() async {
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  await dbA.upsertPairedDevice(
    name: 'Phone',
    platform: 'android',
    publicKey: idB.ed25519PublicKeyBase64,
  );
  await dbB.upsertPairedDevice(
    name: 'PC',
    platform: 'windows',
    publicKey: idA.ed25519PublicKeyBase64,
  );
  return _RelayPeers(
    dbA: dbA,
    dbB: dbB,
    cryptoA: cryptoA,
    cryptoB: cryptoB,
    idA: idA,
    idB: idB,
  );
}
