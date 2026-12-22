import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/health/self_healing_service.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/file_transfer.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/ui/ui_formatters.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/vault_bridge_service.dart';
import 'package:path/path.dart' as p;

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

Future<({int status, String body, String? acao})> _getWithOrigin(
  HttpClient client,
  String url, {
  String? origin,
}) async {
  final request = await client.getUrl(Uri.parse(url));
  if (origin != null) {
    request.headers.set('origin', origin);
  }
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  return (
    status: response.statusCode,
    body: body,
    acao: response.headers.value('access-control-allow-origin'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Rules Engine: allow не зависит от порядка правил', () {
    test('allow перекрывает pause независимо от порядка, шаблон', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final engine = RulesEngine(
          db: db,
          clock: () => DateTime.utc(2026, 12, 22, 12),
        );
        const pauseRule = AutomationRule(
          id: 'pause-untrusted',
          name: 'Только доверенные сети',
          type: AutomationRuleType.network,
          action: AutomationRuleAction.pause,
          requireTrusted: true,
        );
        const allowRule = AutomationRule(
          id: 'allow-office',
          name: 'Офис',
          type: AutomationRuleType.network,
          action: AutomationRuleAction.allow,
          ssidPattern: 'Office*',
        );
        const ctx = SyncRuleContext(
          weekday: DateTime.tuesday,
          minuteOfDay: 12 * 60,
          ssid: 'Office-5G',
          trustedNetwork: false,
        );
        final pausedFirst = engine.evaluateAutoSyncRules(const <AutomationRule>[
          pauseRule,
          allowRule,
        ], ctx);
        expect(pausedFirst.allowed, isTrue);
        expect(pausedFirst.matchedRuleId, 'allow-office');
        final allowedFirst = engine.evaluateAutoSyncRules(
          const <AutomationRule>[allowRule, pauseRule],
          ctx,
        );
        expect(allowedFirst.allowed, isTrue);
        expect(allowedFirst.matchedRuleId, 'allow-office');
        // Без allow-правила pause срабатывает.
        final paused = engine.evaluateAutoSyncRules(const <AutomationRule>[
          pauseRule,
        ], ctx);
        expect(paused.allowed, isFalse);
        expect(paused.matchedRuleId, 'pause-untrusted');

        final workdays = engine.templates().firstWhere(
          (rule) => rule.id == 'tpl-workdays',
        );
        expect(workdays.name, 'Без автосинхронизации по выходным');
        expect(workdays.action, AutomationRuleAction.pause);
      } finally {
        await db.close();
      }
    });
  });

  group('Резервная копия: ключевой материал Vault и уникальные имена', () {
    test(
      'восстановление на новом устройстве возвращает доступ к Vault',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_sec_bk_',
        );
        final dbA = AppDatabase(NativeDatabase.memory());
        final dbB = AppDatabase(NativeDatabase.memory());
        final storeA = InMemorySecretStore();
        final storeB = InMemorySecretStore();
        try {
          final cryptoA = CryptoService(secretStore: storeA);
          final cryptoB = CryptoService(secretStore: storeB);
          final vaultA = PasswordVaultService(
            db: dbA,
            crypto: cryptoA,
            secretStore: storeA,
          );
          await vaultA.createVault();
          await vaultA.confirmRecoveryKeySaved();
          final entry = await vaultA.saveEntry(
            title: 'Example',
            username: 'alice',
            password: 's3cret-pass-1',
            url: 'https://example.com',
          );
          expect(await vaultA.revealPassword(entry.id), 's3cret-pass-1');

          final primary = Directory(p.join(tempDir.path, 'primary'));
          final backupA = BackupService(
            db: dbA,
            crypto: cryptoA,
            deviceName: 'PC-A',
            secretStore: storeA,
            primaryDirProvider: () async => primary,
            clock: () => DateTime.utc(2026, 12, 22, 9, 30),
          );
          final result = await backupA.createBackup(
            passphrase: 'super-secret-passphrase',
          );

          // Второй бэкап в ту же секунду получает уникальное имя.
          final second = await backupA.createBackup(
            passphrase: 'super-secret-passphrase',
          );
          expect(second.fileName, isNot(result.fileName));
          expect(await File(second.primaryPath).exists(), isTrue);
          expect(await File(result.primaryPath).exists(), isTrue);

          final backupB = BackupService(
            db: dbB,
            crypto: cryptoB,
            deviceName: 'PC-B',
            secretStore: storeB,
            primaryDirProvider: () async =>
                Directory(p.join(tempDir.path, 'b')),
          );
          await backupB.restoreBackup(
            filePath: result.primaryPath,
            passphrase: 'super-secret-passphrase',
          );
          final vaultB = PasswordVaultService(
            db: dbB,
            crypto: cryptoB,
            secretStore: storeB,
          );
          try {
            expect(await vaultB.isInitialized(), isTrue);
            expect(await vaultB.revealPassword(entry.id), 's3cret-pass-1');
            final entries = await vaultB.searchEntries(query: 'Example');
            expect(entries.map((row) => row.id), contains(entry.id));
          } finally {
            vaultB.dispose();
          }
          vaultA.dispose();
        } finally {
          await dbA.close();
          await dbB.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test('восстановление игнорирует неизвестные имена колонок', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_sec_col_');
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final cryptoService = CryptoService(secretStore: InMemorySecretStore());
        final salt = cryptoService.randomBytes(16);
        final key = await cryptoService.derivePasswordKey(
          'super-secret-passphrase',
          salt,
          iterations: 100000,
        );
        final payload = <String, dynamic>{
          'format': BackupService.format,
          'version': BackupService.formatVersion,
          'createdAt': DateTime.utc(2026, 12, 22).millisecondsSinceEpoch,
          'deviceName': 'Crafted',
          'appVersion': '2.0.0',
          'tables': <String, dynamic>{
            'app_settings': <Map<String, dynamic>>[
              <String, dynamic>{
                'not_a_column"; DROP TABLE app_settings; --': '1',
              },
            ],
          },
        };
        final encrypted = await cryptoService.encryptBytes(
          gzip.encode(utf8.encode(jsonEncode(payload))),
          key,
          aad: utf8.encode('lansync-backup-v1'),
        );
        final file = File(p.join(tempDir.path, 'crafted.lsyncbackup'));
        await file.writeAsString(
          jsonEncode(<String, dynamic>{
            'format': BackupService.format,
            'version': BackupService.formatVersion,
            'createdAt': DateTime.utc(2026, 12, 22).millisecondsSinceEpoch,
            'deviceName': 'Crafted',
            'appVersion': '2.0.0',
            'salt': base64Encode(salt),
            'iterations': 100000,
            'counts': <String, int>{'app_settings': 1},
            'data': base64Encode(encrypted),
          }),
        );
        final backup = BackupService(
          db: db,
          crypto: cryptoService,
          deviceName: 'Test-PC',
          primaryDirProvider: () async => tempDir,
        );
        final restored = await backup.restoreBackup(
          filePath: file.path,
          passphrase: 'super-secret-passphrase',
        );
        expect(restored.tablesRestored, 1);
        expect(restored.rowsRestored, 0);
        // Таблица не пострадала — БД отвечает на запросы.
        expect((await db.getSettings()).batteryThreshold, isNotNull);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('SettingsBackup: новые переносимые ключи', () {
    test(
      'updateChannel и chatGroups переносятся, device-specific остаются',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final service = SettingsBackupService(
            db: db,
            clock: () => DateTime.utc(2026, 12, 22),
          );
          await db.setKv(KvKeys.updateChannel, 'beta');
          await db.setKv(KvKeys.chatGroups, '[{"id":"g1"}]');
          await db.setKv(KvKeys.relayUrl, 'wss://relay.example/ws');
          await db.setKv(KvKeys.relayEnabled, 'true');
          await db.setKv(KvKeys.rootFolderPath, r'D:\SyncRoot');
          await db.setKv(KvKeys.androidAutoStart, 'true');
          final exported = await service.exportJson(deviceName: 'PC');

          await db.setKv(KvKeys.updateChannel, 'stable');
          await db.removeKv(KvKeys.chatGroups);
          await db.setKv(KvKeys.relayUrl, '');
          await db.setKv(KvKeys.relayEnabled, 'false');
          await service.importJson(exported);

          expect(await db.getKv(KvKeys.updateChannel), 'beta');
          expect(await db.getKv(KvKeys.chatGroups), '[{"id":"g1"}]');
          expect(await db.getKv(KvKeys.relayUrl), 'wss://relay.example/ws');
          expect(await db.getKv(KvKeys.relayEnabled), 'true');
          expect(await db.getKv(KvKeys.rootFolderPath), r'D:\SyncRoot');
          expect(await db.getKv(KvKeys.androidAutoStart), 'true');

          // Отсутствие ключа в файле импорта сбрасывает переносимое значение.
          final decoded = jsonDecode(exported) as Map<String, dynamic>;
          final kv = Map<String, dynamic>.from(decoded['kv'] as Map);
          kv.remove(KvKeys.chatGroups);
          decoded['kv'] = kv;
          await service.importJson(jsonEncode(decoded));
          expect(await db.getKv(KvKeys.chatGroups), isNull);
          expect(await db.getKv(KvKeys.rootFolderPath), r'D:\SyncRoot');
        } finally {
          await db.close();
        }
      },
    );
  });

  group('Самовосстановление: защита от ложных удалений', () {
    test('недоступная корневая папка и массовая недоступность', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sec_heal_',
      );
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final healer = SelfHealingService(
          db: db,
          tempDirProvider: () async => tempDir,
          stalePartAge: const Duration(days: 7),
        );
        // 1. Корневая папка недоступна (отключённый диск).
        await db.setKv(
          KvKeys.rootFolderPath,
          p.join(tempDir.path, 'disconnected-drive'),
        );
        await db.upsertIndexEntry(
          relativePath: 'documents/a.txt',
          absolutePath: p.join(tempDir.path, 'nowhere', 'a.txt'),
          category: 'documents',
          size: 2,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: 'aa',
          syncState: SyncFileState.synced.name,
        );
        final reportMissingRoot = await healer.run();
        expect(
          reportMissingRoot.issues.any((issue) => issue.contains('недоступна')),
          isTrue,
        );
        var row = (await db.getAllIndexEntries()).single;
        expect(row.syncState, SyncFileState.synced.name);

        // 2. Корневая папка есть, но пропала большая часть файлов.
        await db.setKv(KvKeys.rootFolderPath, tempDir.path);
        await db.clearIndex();
        for (var i = 0; i < 6; i++) {
          await db.upsertIndexEntry(
            relativePath: 'documents/missing_$i.txt',
            absolutePath: p.join(tempDir.path, 'documents', 'missing_$i.txt'),
            category: 'documents',
            size: 2,
            modifiedAt: DateTime.utc(2026, 12, 22),
            sha256: 'hash-$i',
            syncState: SyncFileState.synced.name,
          );
        }
        final reportMassMissing = await healer.run();
        expect(
          reportMassMissing.issues.any(
            (issue) => issue.contains('сверка пропущена'),
          ),
          isTrue,
        );
        final rows = await db.getAllIndexEntries();
        expect(rows.length, 6);
        expect(
          rows.every((item) => item.syncState == SyncFileState.synced.name),
          isTrue,
        );
        row = rows.first;
        expect(row.relativePath, isNotEmpty);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Обновления: строгая проверка SHA-256', () {
    test('манифест без корректного SHA-256 ассета отклоняется', () async {
      final kv = InMemoryUpdateKvStore();
      await kv.set(KvKeys.updateChannel, 'beta');
      final cryptoService = CryptoService(secretStore: InMemorySecretStore());
      final bytes = List<int>.generate(128, (i) => i);
      final version = '9.9.9';
      final manifestUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.updateManifestAssetName}';
      final assetUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.androidAssetName}';
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('/releases?per_page=20')) {
          return http.Response(
            jsonEncode(<Map<String, dynamic>>[
              <String, dynamic>{
                'tag_name': 'v$version',
                'draft': false,
                'prerelease': false,
                'assets': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': UpdateService.updateManifestAssetName,
                    'browser_download_url': manifestUrl,
                    'size': 400,
                  },
                  <String, dynamic>{
                    'name': UpdateService.androidAssetName,
                    'browser_download_url': assetUrl,
                    'size': bytes.length,
                  },
                ],
              },
            ]),
            200,
          );
        }
        if (url == manifestUrl) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'version': version,
              'build': AppVersion.build + 1,
              'notes': 'x',
              'assets': <String, dynamic>{
                'android': <String, String>{
                  'name': UpdateService.androidAssetName,
                  'sha256': 'not-a-sha256',
                },
              },
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });
      final service = UpdateService(
        kvStore: kv,
        crypto: cryptoService,
        httpClient: client,
        updatesDirProvider: () async => Directory.systemTemp,
        isAndroidOverride: true,
        isWindowsOverride: false,
        clock: () => DateTime.utc(2026, 12, 22, 9),
        exitCallback: (_) {},
      );
      try {
        final state = await service.checkForUpdates();
        expect(state.phase, UpdatePhase.error);
        expect(state.message, contains('нет сборки'));
      } finally {
        await service.dispose();
      }
    });

    test('скачанный файл с неверной SHA-256 отклоняется', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_sec_upd_');
      final kv = InMemoryUpdateKvStore();
      await kv.set(KvKeys.updateChannel, 'beta');
      final cryptoService = CryptoService(secretStore: InMemorySecretStore());
      final bytes = List<int>.generate(128, (i) => i);
      final otherBytes = List<int>.generate(128, (i) => (i + 5) % 256);
      final goodSha = crypto.sha256.convert(bytes).toString();
      final version = '9.9.9';
      final manifestUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.updateManifestAssetName}';
      final assetUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.androidAssetName}';
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('/releases?per_page=20')) {
          return http.Response(
            jsonEncode(<Map<String, dynamic>>[
              <String, dynamic>{
                'tag_name': 'v$version',
                'draft': false,
                'prerelease': false,
                'assets': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': UpdateService.updateManifestAssetName,
                    'browser_download_url': manifestUrl,
                    'size': 400,
                  },
                  <String, dynamic>{
                    'name': UpdateService.androidAssetName,
                    'browser_download_url': assetUrl,
                    'size': otherBytes.length,
                  },
                ],
              },
            ]),
            200,
          );
        }
        if (url == manifestUrl) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'version': version,
              'build': AppVersion.build + 1,
              'notes': 'x',
              'assets': <String, dynamic>{
                'android': <String, String>{
                  'name': UpdateService.androidAssetName,
                  'sha256': goodSha,
                },
              },
            }),
            200,
          );
        }
        if (url == assetUrl) {
          return http.Response.bytes(otherBytes, 200);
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
      try {
        final checked = await service.checkForUpdates();
        expect(checked.phase, UpdatePhase.available);
        final downloaded = await service.downloadLatest();
        expect(downloaded.phase, UpdatePhase.error);
        expect(downloaded.message, contains('SHA-256'));
        final leftovers = tempDir
            .listSync()
            .where((entity) => entity.path.endsWith('.part'))
            .toList();
        expect(leftovers, isEmpty);
      } finally {
        await service.dispose();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Чат: владение сообщениями при входящих RPC', () {
    test('чужое устройство не может менять/удалять сообщения', () async {
      final link = await _openLoopback();
      final chatB = LanChatService(db: link.dbB, localName: 'Phone');
      try {
        await link.dbB.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'foreign',
            peerId: const Value('stranger-device'),
            body: 'Чужое сообщение',
            sentAt: DateTime.utc(2026, 12, 22),
          ),
        );
        await chatB.handleIncomingReaction(link.serverConn, <String, dynamic>{
          'id': 'foreign',
          'reaction': '😀',
        });
        expect((await link.dbB.getChatMessage('foreign'))?.reaction, isEmpty);
        await chatB.handleIncomingDelete(link.serverConn, <String, dynamic>{
          'id': 'foreign',
        });
        expect(await link.dbB.getChatMessage('foreign'), isNotNull);

        // Исходящее сообщение нельзя перезаписать входящим push.
        await link.dbB.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'outgoing-1',
            peerId: Value(link.idA.deviceId),
            body: 'Исходящее',
            outgoing: const Value(true),
            sentAt: DateTime.utc(2026, 12, 22),
          ),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'outgoing-1',
            'body': 'Подмена',
          }),
          throwsA(isA<ChatException>()),
        );
        final stillOutgoing = await link.dbB.getChatMessage('outgoing-1');
        expect(stillOutgoing?.body, 'Исходящее');
        expect(stillOutgoing?.outgoing, isTrue);
      } finally {
        await chatB.dispose();
        await link.close();
      }
    });
  });

  group('Веб-доступ: ограничение попыток подбора токена', () {
    test('после серии неверных токенов возвращается 429', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_sec_web_');
      final db = AppDatabase(NativeDatabase.memory());
      final cryptoService = CryptoService(secretStore: InMemorySecretStore());
      final previousHttpOverrides = HttpOverrides.current;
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
          final token = await web.setPersistentEnabled(true);
          final client = HttpClient();
          try {
            for (
              var i = 0;
              i < WebAccessService.maxFailedAttemptsPerWindow;
              i++
            ) {
              final response = await client.getUrl(
                Uri.parse(
                  'http://127.0.0.1:${web.boundPort}/api/status?token=bad-$i',
                ),
              );
              final closed = await response.close();
              await closed.drain<void>();
              expect(closed.statusCode, 403);
            }
            final blocked = await client.getUrl(
              Uri.parse(
                'http://127.0.0.1:${web.boundPort}/api/status?token=another-bad',
              ),
            );
            final blockedResponse = await blocked.close();
            await blockedResponse.drain<void>();
            expect(blockedResponse.statusCode, 429);

            // Даже корректный токен временно блокируется с этого адреса.
            final validWhileBlocked = await client.getUrl(
              Uri.parse(
                'http://127.0.0.1:${web.boundPort}/api/status?token=$token',
              ),
            );
            final validResponse = await validWhileBlocked.close();
            await validResponse.drain<void>();
            expect(validResponse.statusCode, 429);
          } finally {
            client.close(force: true);
          }
        } finally {
          await web.dispose();
        }
      } finally {
        HttpOverrides.global = previousHttpOverrides;
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Vault Bridge: домен, Origin и сравнение токена', () {
    test('пароль отдаётся только для домена страницы и своего Origin', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      final cryptoService = CryptoService(secretStore: store);
      final previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final vault = PasswordVaultService(
        db: db,
        crypto: cryptoService,
        secretStore: store,
      );
      final bridge = VaultBridgeService(
        db: db,
        vault: vault,
        bindAddress: InternetAddress.loopbackIPv4,
        portOverride: 0,
      );
      try {
        await vault.createVault();
        await vault.confirmRecoveryKeySaved();
        final entry = await vault.saveEntry(
          title: 'Example',
          username: 'alice',
          password: 'bridge-secret',
          url: 'https://example.com/login',
        );
        final tokenValue = await bridge.setEnabled(true);
        final base = 'http://127.0.0.1:${bridge.boundPort}';
        final client = HttpClient();
        try {
          // Неверный токен.
          final bad = await _getWithOrigin(
            client,
            '$base/api/ping?token=wrong-token',
          );
          expect(bad.status, 403);

          // Сторонний сайт (Origin) отклоняется.
          final evil = await _getWithOrigin(
            client,
            '$base/api/ping?token=$tokenValue',
            origin: 'https://evil.example',
          );
          expect(evil.status, 403);
          expect(evil.acao, isNull);

          // Расширение браузера допускается, CORS эхо-отвечает на его Origin.
          final ext = await _getWithOrigin(
            client,
            '$base/api/ping?token=$tokenValue',
            origin: 'chrome-extension://abcdef',
          );
          expect(ext.status, 200);
          expect(ext.acao, 'chrome-extension://abcdef');

          // Пароль без домена не отдаётся.
          final noDomain = await _getWithOrigin(
            client,
            '$base/api/password?token=$tokenValue&id=${entry.id}',
          );
          expect(noDomain.status, 400);
          // Пароль для чужого домена не отдаётся.
          final wrongDomain = await _getWithOrigin(
            client,
            '$base/api/password?token=$tokenValue&id=${entry.id}&domain=evil.example',
          );
          expect(wrongDomain.status, 403);
          // Пароль для своего домена (включая поддомен) отдаётся.
          final ownDomain = await _getWithOrigin(
            client,
            '$base/api/password?token=$tokenValue&id=${entry.id}&domain=example.com',
          );
          expect(ownDomain.status, 200);
          expect(jsonDecode(ownDomain.body)['password'], 'bridge-secret');
          final subDomain = await _getWithOrigin(
            client,
            '$base/api/password?token=$tokenValue&id=${entry.id}&domain=login.example.com',
          );
          expect(subDomain.status, 200);
        } finally {
          client.close(force: true);
        }
      } finally {
        await bridge.dispose();
        vault.dispose();
        HttpOverrides.global = previousHttpOverrides;
        await db.close();
      }
    });
  });

  group('Приём push-загрузки: idle-таймаут', () {
    test('зависшая загрузка обрывается, .part удаляется', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sec_push_',
      );
      final link = await _openLoopback();
      try {
        final target = p.join(tempDir.path, 'incoming.bin');
        await expectLater(
          FilePushReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'idle-1',
            expectedSha256: 'no-sha',
            expectedSize: 100,
            targetAbsolutePath: target,
            timeout: const Duration(milliseconds: 150),
          ),
          throwsA(isA<FileTransferException>()),
        );
        expect(await File('$target.part').exists(), isFalse);
        expect(await File(target).exists(), isFalse);
      } finally {
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Маскирование секретов в UI', () {
    test('maskSecret скрывает середину токена', () {
      const token = 'abcdef1234567890abcdef1234567890';
      final masked = maskSecret(token);
      expect(masked, isNot(contains('1234567890')));
      expect(masked.startsWith('abcd'), isTrue);
      expect(masked.endsWith('7890'), isTrue);
      expect(maskSecret('short'), '•••••');
      expect(maskSecret(''), '');
    });
  });

  group('Дельта-запрос: недопустимые параметры от пира', () {
    test('file_pull игнорирует неверный deltaBlockSize', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sec_delta_',
      );
      final link = await _openLoopback();
      SyncEngine? engine;
      try {
        final root = Directory(p.join(tempDir.path, 'root'));
        await root.create(recursive: true);
        await link.dbB.setKv(KvKeys.rootFolderPath, root.path);
        final file = File(p.join(root.path, 'documents', 'file.bin'));
        await file.parent.create(recursive: true);
        final bytes = List<int>.generate(4096, (i) => i % 256);
        await file.writeAsBytes(bytes);
        final sha = crypto.sha256.convert(bytes).toString();
        await link.dbB.upsertIndexEntry(
          relativePath: 'documents/file.bin',
          absolutePath: file.path,
          category: FileCategory.documents.name,
          size: bytes.length,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: sha,
          syncState: SyncFileState.synced.name,
        );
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

        final result = await link.clientConn.request(
          'file_pull',
          params: <String, dynamic>{
            'transferId': 'delta-invalid',
            'relativePath': 'documents/file.bin',
            'category': 'documents',
            'sha256': sha,
            'offset': 0,
            'delta': true,
            'deltaBlockSize': 1,
            'deltaHashes': <String>['not-a-block-hash'],
          },
        );
        expect(result['deltaUsed'], isNot(isTrue));
      } finally {
        await engine?.dispose();
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });
}
