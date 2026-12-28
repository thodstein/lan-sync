import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/backup_target_service.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late InMemorySecretStore store;
  late BackupTargetService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = InMemorySecretStore();
    final crypto = CryptoService(secretStore: store);
    final backup = BackupService(
      db: db,
      crypto: crypto,
      deviceName: 'PC',
      secretStore: store,
    );
    service = BackupTargetService(
      db: db,
      secretStore: store,
      backup: backup,
      adapterFactory: CallbackBackupTargetAdapterFactory((config, secrets) {
        throw UnimplementedError();
      }),
    );
  });

  tearDown(() async {
    await db.close();
  });

  BackupTargetConfig webdav({
    String id = 'aaaaaaaaaaaaaaaa',
    String name = 'NAS',
    String endpoint = 'https://nas.example/dav',
  }) {
    return BackupTargetConfig(
      id: id,
      kind: BackupTargetKind.webdav,
      name: name,
      endpoint: endpoint,
      remotePath: 'lansync',
      username: 'user',
      authType: BackupTargetAuthType.basic,
    );
  }

  test(
    'экспорт не содержит секретов и импортируется с сохранением секретов',
    () async {
      await service.saveTarget(
        webdav(),
        secrets: <String, String?>{
          BackupTargetSecretFields.password: 'p@ss-123',
        },
      );
      final exported = await service.exportConfigJson();
      expect(exported, isNot(contains('p@ss-123')));
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded['format'], BackupTargetService.configExportFormat);
      expect(decoded['version'], 1);
      expect((decoded['targets'] as List).length, 1);

      // Импорт обновляет конфигурацию, не затирая пароль в SecretStore.
      final changed = webdav(name: 'NAS 2');
      final updatedPayload = jsonEncode(<String, dynamic>{
        'format': BackupTargetService.configExportFormat,
        'version': 1,
        'targets': <Map<String, dynamic>>[changed.toJson()],
      });
      final result = await service.importConfigJson(updatedPayload);
      expect(result.updated, 1);
      expect(result.imported, 0);
      expect(result.total, 1);
      final loaded = await service.loadTargets();
      expect(loaded.single.name, 'NAS 2');
      expect(
        await store.read(
          backupTargetSecretStoreKey(
            changed.id,
            BackupTargetSecretFields.password,
          ),
        ),
        'p@ss-123',
      );
    },
  );

  test('импорт новой цели без секрета и replace', () async {
    await service.saveTarget(
      webdav(),
      secrets: <String, String?>{BackupTargetSecretFields.password: 'old'},
    );
    final other = BackupTargetConfig(
      id: 'bbbbbbbbbbbbbbbb',
      kind: BackupTargetKind.webdav,
      name: 'Other',
      endpoint: 'https://other.example/dav',
      remotePath: 'x',
      username: 'u',
      authType: BackupTargetAuthType.basic,
    );
    final raw = jsonEncode(<String, dynamic>{
      'format': BackupTargetService.configExportFormat,
      'version': 1,
      'targets': <Map<String, dynamic>>[other.toJson()],
    });
    final result = await service.importConfigJson(raw, replace: true);
    expect(result.imported, 1);
    expect(result.total, 1);
    final loaded = await service.loadTargets();
    expect(loaded.single.id, other.id);
    expect(await service.hasRequiredSecrets(loaded.single), isFalse);
  });

  test(
    'отклоняет повреждённый JSON, чужой формат и слишком большой файл',
    () async {
      await expectLater(
        service.importConfigJson('{'),
        throwsA(isA<BackupTargetException>()),
      );
      await expectLater(
        service.importConfigJson('{"format":"other","version":1,"targets":[]}'),
        throwsA(isA<BackupTargetException>()),
      );
      await expectLater(
        service.importConfigJson(
          ' ' * (BackupTargetService.maxConfigExportBytes + 1),
        ),
        throwsA(isA<BackupTargetException>()),
      );
    },
  );
}
