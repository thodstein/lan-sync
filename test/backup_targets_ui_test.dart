import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/backup_target_service.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/settings/backup_schedule_section.dart';
import 'package:lan_sync/ui/settings/backup_targets_dialog.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

class _UiFakeFactory implements BackupTargetAdapterFactory {
  bool failProbe = false;
  bool failUploads = false;
  bool failList = false;
  int probeCalls = 0;
  int uploadCalls = 0;
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<Map<String, String>> seenSecrets = <Map<String, String>>[];

  @override
  BackupTargetAdapter create(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  ) {
    seenSecrets.add(secrets.toSecretMap());
    return _UiFakeAdapter(this);
  }
}

class _UiFakeAdapter implements BackupTargetAdapter {
  _UiFakeAdapter(this.factory);

  final _UiFakeFactory factory;

  @override
  Future<BackupTargetProbeResult> probe() async {
    factory.probeCalls++;
    if (factory.failProbe) {
      return const BackupTargetProbeResult(
        ok: false,
        message: 'Нет подключения к серверу',
        kind: BackupTargetErrorKind.network,
      );
    }
    return const BackupTargetProbeResult(
      ok: true,
      message: 'Подключение установлено',
    );
  }

  @override
  Future<List<RemoteBackupFile>> list() async {
    if (factory.failList) {
      throw const BackupTargetException(
        BackupTargetErrorKind.server,
        message: 'Сервер недоступен',
      );
    }
    return <RemoteBackupFile>[
      for (final entry in factory.files.entries)
        RemoteBackupFile(
          name: entry.key,
          size: entry.value.length,
          modifiedAt: DateTime.utc(2026, 12, 26, 12, 0, 0),
        ),
    ];
  }

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    factory.uploadCalls++;
    if (factory.failUploads) {
      throw const BackupTargetException(
        BackupTargetErrorKind.server,
        message: 'Сбой загрузки на сервер',
      );
    }
    final copy = Uint8List.fromList(bytes);
    factory.files[fileName] = copy;
    return RemoteBackupFile(
      name: fileName,
      size: copy.length,
      modifiedAt: DateTime.utc(2026, 12, 26, 12, 0, 0),
      etag: 'etag',
    );
  }

  @override
  Future<Uint8List> download(String fileName) async {
    final data = factory.files[fileName];
    if (data == null) {
      throw const BackupTargetException(
        BackupTargetErrorKind.notFound,
        statusCode: 404,
        message: 'Файл не найден на сервере',
      );
    }
    return Uint8List.fromList(data);
  }

  @override
  Future<void> delete(String fileName) async {
    factory.files.remove(fileName);
  }

  @override
  Future<void> dispose() async {}
}

class _FailingSecretStore implements SecretStore {
  _FailingSecretStore(this.inner);

  final SecretStore inner;
  bool failWrites = false;

  @override
  Future<String?> read(String key) => inner.read(key);

  @override
  Future<void> delete(String key) => inner.delete(key);

  @override
  Future<void> write(String key, String? value) {
    if (failWrites) {
      return Future<void>.error(StateError('secret store unavailable'));
    }
    return inner.write(key, value);
  }
}

BackupTargetService _createService(
  TestServices test,
  BackupTargetAdapterFactory factory, {
  SecretStore? secretStore,
  Future<int> Function()? retentionProvider,
}) {
  final service = BackupTargetService(
    db: test.services.db,
    secretStore: secretStore ?? test.services.secretStore,
    backup: test.services.backup,
    adapterFactory: factory,
    clock: () => DateTime.utc(2026, 12, 26, 12, 0, 0),
    retentionProvider: retentionProvider,
  );
  test.services.backup.attachTargetUploader(service);
  return service;
}

BackupTargetConfig _webdav(String id, {String name = 'Домашний NAS'}) {
  return BackupTargetConfig(
    id: id,
    kind: BackupTargetKind.webdav,
    name: name,
    endpoint: 'https://nas.example.com/dav/',
    remotePath: 'backups',
    username: 'alice',
  );
}

String _knownHostsLine(String host, String keyType, List<int> material) {
  List<int> sshString(List<int> bytes) {
    final view = ByteData(4)..setUint32(0, bytes.length, Endian.big);
    return <int>[...view.buffer.asUint8List(), ...bytes];
  }

  final blob = Uint8List.fromList(<int>[
    ...sshString(utf8.encode(keyType)),
    ...sshString(material),
  ]);
  final fingerprint =
      'SHA256:${base64.encode(crypto.sha256.convert(blob).bytes).replaceAll('=', '')}';
  return <String>[
    '$host $keyType ${base64.encode(blob)}',
    fingerprint,
  ].join('\n');
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump(const Duration(milliseconds: 150));
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
}

Future<void> _pumpWidget(
  WidgetTester tester,
  Widget child, {
  double width = 411,
  double height = 1400,
  TestServices? test,
  BackupTargetService? targetService,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  Widget app = child;
  if (test != null) {
    app = ProviderScope(
      overrides: [
        appServicesProvider.overrideWithValue(test.services),
        if (targetService != null)
          backupTargetServiceProvider.overrideWithValue(targetService),
      ],
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[
          Locale('ru'),
          Locale('en'),
          Locale('de'),
          Locale('es'),
        ],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildLanSyncTheme(Brightness.light),
        home: Scaffold(body: SafeArea(child: app)),
      ),
    );
  } else {
    app = MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      home: Scaffold(body: SafeArea(child: app)),
    );
  }
  await tester.pumpWidget(app);
  await _flush(tester);
}

Future<void> _openDialog(
  WidgetTester tester,
  Widget Function() dialogBuilder, {
  double width = 411,
  double height = 1400,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (_) => dialogBuilder(),
                );
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(find.text('Открыть'));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'форма WebDAV: валидация URL, подтверждение HTTP, проверка подключения и сохранение',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      try {
        await _openDialog(
          tester,
          () => BackupTargetFormDialog(service: service),
        );
        expect(find.text('Добавить внешнее хранилище'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('backup-target-name')),
          'Мой NAS',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'http://insecure.example/dav/',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-remote-path')),
          'backups',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-username')),
          'alice',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-password')),
          'top-secret-password',
        );
        final passwordField = tester.widget<TextField>(
          find.byKey(const Key('backup-target-password')),
        );
        expect(passwordField.obscureText, isTrue);

        await tester.tap(find.byKey(const Key('backup-target-test')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('backup-target-form-error')),
          findsOneWidget,
        );
        expect(find.textContaining('HTTPS'), findsWidgets);
        expect(factory.probeCalls, 0);

        // Включение HTTP требует явного подтверждения.
        await tester.ensureVisible(
          find.byKey(const Key('backup-target-allow-http')),
        );
        await tester.tap(find.byKey(const Key('backup-target-allow-http')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text('Разрешить небезопасное подключение по HTTP?'),
          findsOneWidget,
        );
        await tester.tap(find.text('Отмена').last);
        await tester.pump(const Duration(milliseconds: 250));
        final switchAfterCancel = tester.widget<SwitchListTile>(
          find.byKey(const Key('backup-target-allow-http')),
        );
        expect(switchAfterCancel.value, isFalse);

        await tester.tap(find.byKey(const Key('backup-target-allow-http')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Разрешить'));
        await tester.pump(const Duration(milliseconds: 300));
        final switchAfterConfirm = tester.widget<SwitchListTile>(
          find.byKey(const Key('backup-target-allow-http')),
        );
        expect(switchAfterConfirm.value, isTrue);
        expect(
          find.textContaining('данные авторизации будут передаваться по HTTP'),
          findsOneWidget,
        );

        // HTTP с явным флагом проходит валидацию, но пробел в URL — нет.
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'https://bad url.example/dav/',
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-test')));
        await tester.tap(find.byKey(const Key('backup-target-test')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.textContaining('пробелы'), findsWidgets);
        expect(factory.probeCalls, 0);

        // Корректный HTTPS + проверка подключения. Выключаем HTTP-флаг обратно.
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'https://nas.example.com/dav/',
        );
        await tester.ensureVisible(
          find.byKey(const Key('backup-target-allow-http')),
        );
        await tester.tap(find.byKey(const Key('backup-target-allow-http')));
        await tester.pump(const Duration(milliseconds: 250));
        final allowSwitch = tester.widget<SwitchListTile>(
          find.byKey(const Key('backup-target-allow-http')),
        );
        expect(allowSwitch.value, isFalse);

        await tester.ensureVisible(find.byKey(const Key('backup-target-test')));
        await tester.tap(find.byKey(const Key('backup-target-test')));
        await _flush(tester);
        expect(find.text('Подключение установлено'), findsOneWidget);
        expect(factory.probeCalls, 1);
        expect(factory.seenSecrets.last['password'], 'top-secret-password');

        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Добавить внешнее хранилище'), findsNothing);

        final targets = await tester.runAsync(service.loadTargets);
        expect(targets, hasLength(1));
        expect(targets!.single.name, 'Мой NAS');
        expect(targets.single.allowInsecureHttp, isFalse);
        final kv = await tester.runAsync(
          () => test.services.db.getKv(backupTargetsKvKey),
        );
        expect(kv, isNot(contains('top-secret-password')));
        final storedSecret = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              targets.single.id,
              BackupTargetSecretFields.password,
            ),
          ),
        );
        expect(storedSecret, 'top-secret-password');
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'форма S3: поля, ошибка probe и ошибка SecretStore отображаются в диалоге',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final failingStore = _FailingSecretStore(test.services.secretStore);
      final service = _createService(test, factory, secretStore: failingStore);
      try {
        await _openDialog(
          tester,
          () => BackupTargetFormDialog(service: service),
        );
        await tester.tap(find.byKey(const Key('backup-target-kind')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('S3-совместимое хранилище').last);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byKey(const Key('backup-target-region')), findsOneWidget);
        expect(find.byKey(const Key('backup-target-bucket')), findsOneWidget);
        expect(
          find.byKey(const Key('backup-target-access-key')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('backup-target-secret-key')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('backup-target-path-style')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('backup-target-name')),
          'S3',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'https://s3.us-east-1.amazonaws.com',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-remote-path')),
          'lan-sync',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-region')),
          'us-east-1',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-bucket')),
          'my-bucket',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-access-key')),
          'AKIAEXAMPLE123',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-secret-key')),
          'secret-key-value',
        );
        // Access Key ID не скрывается, Secret Access Key — скрыт.
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('backup-target-access-key')),
              )
              .obscureText,
          isFalse,
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('backup-target-secret-key')),
              )
              .obscureText,
          isTrue,
        );

        factory.failProbe = true;
        await tester.ensureVisible(find.byKey(const Key('backup-target-test')));
        await tester.tap(find.byKey(const Key('backup-target-test')));
        await _flush(tester);
        expect(find.text('Нет подключения к серверу'), findsOneWidget);

        // Ошибка SecretStore показывается в диалоге, цель не сохраняется.
        failingStore.failWrites = true;
        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const Key('backup-target-form-error')),
          findsOneWidget,
        );
        expect(find.textContaining('защищённом хранилище'), findsWidgets);
        expect(find.text('Добавить внешнее хранилище'), findsOneWidget);
        final targets = await tester.runAsync(service.loadTargets);
        expect(targets, isEmpty);

        failingStore.failWrites = false;
        factory.failProbe = false;
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Добавить внешнее хранилище'), findsNothing);
        final saved = await tester.runAsync(service.loadTargets);
        expect(saved, hasLength(1));
        expect(saved!.single.kind, BackupTargetKind.s3);
        expect(saved.single.region, 'us-east-1');
        expect(saved.single.bucket, 'my-bucket');
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'панель: пустое состояние, добавление, редактирование без замены секрета, проверка и удаление',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      try {
        await _pumpWidget(
          tester,
          SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: BackupTargetsPanel(service: service),
          ),
          test: test,
          targetService: service,
          height: 1800,
        );
        expect(
          find.text('Внешние хранилища (WebDAV / S3 / SFTP)'),
          findsOneWidget,
        );
        expect(find.text('Внешние хранилища не настроены.'), findsOneWidget);

        await tester.tap(find.text('Добавить хранилище'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Добавить внешнее хранилище'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('backup-target-name')),
          'NAS',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'https://nas.example.com/dav/',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-remote-path')),
          'backups',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-username')),
          'alice',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-password')),
          'my-secret-pass',
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('NAS'), findsOneWidget);
        expect(
          find.textContaining('https://nas.example.com/dav/backups'),
          findsOneWidget,
        );
        expect(find.text('Не проверено'), findsOneWidget);

        // Редактирование: поле пароля пустое, подпись о сохранённом секрете.
        await tester.tap(find.text('Изменить'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Изменить внешнее хранилище'), findsOneWidget);
        final passwordField = tester.widget<TextField>(
          find.byKey(const Key('backup-target-password')),
        );
        expect(passwordField.controller?.text ?? '', isEmpty);
        expect(
          find.textContaining('Секрет сохранён в защищённом хранилище'),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-name')),
          'NAS 2',
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('NAS 2'), findsOneWidget);
        final targets = await tester.runAsync(service.loadTargets);
        expect(targets!.single.name, 'NAS 2');
        final savedSecret = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              targets.single.id,
              BackupTargetSecretFields.password,
            ),
          ),
        );
        expect(savedSecret, 'my-secret-pass');

        // Проверка подключения из карточки.
        await tester.tap(find.text('Проверить'));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 200));
        expect(factory.probeCalls, 1);
        expect(find.text('Исправно'), findsOneWidget);

        // Удаление: отмена, затем подтверждение (файлы на сервере по умолчанию остаются).
        await tester.tap(find.text('Удалить'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Удалить внешнее хранилище?'), findsOneWidget);
        final deleteRemoteCheckbox = tester.widget<CheckboxListTile>(
          find.widgetWithText(
            CheckboxListTile,
            'Удалить резервные копии на сервере',
          ),
        );
        expect(deleteRemoteCheckbox.value, isFalse);
        await tester.tap(find.text('Отмена').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('NAS 2'), findsOneWidget);

        await tester.tap(find.text('Удалить'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Удалить').last);
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('NAS 2'), findsNothing);
        expect(find.text('Внешние хранилища не настроены.'), findsOneWidget);
        expect(await tester.runAsync(service.loadTargets), isEmpty);
        expect(
          await tester.runAsync(
            () => test.services.secretStore.read(
              backupTargetSecretStoreKey(
                targets.single.id,
                BackupTargetSecretFields.password,
              ),
            ),
          ),
          isNull,
        );
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('панель: статусы и повтор отправки из очереди', (tester) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    final factory = _UiFakeFactory();
    final service = _createService(test, factory);
    try {
      const fileName = 'lan-sync-backup-20261226-120000.lsyncbackup';
      final bytes = Uint8List.fromList(<int>[1, 2, 3]);
      await tester.runAsync(() async {
        await service.saveTarget(
          _webdav('aaaaaaaaaaaaaaaa', name: 'Рабочий NAS'),
          secrets: const <String, String?>{'password': 'pass-A'},
        );
        await service.saveTarget(
          _webdav(
            'bbbbbbbbbbbbbbbb',
            name: 'Выключенный NAS',
          ).copyWith(enabled: false),
          secrets: const <String, String?>{'password': 'pass-B'},
        );
        factory.failUploads = true;
        await service.uploadBackup(fileName: fileName, bytes: bytes);
        // Новый NAS добавляется после загрузки и остаётся «Не проверено».
        await service.saveTarget(
          _webdav('cccccccccccccccc', name: 'Новый NAS'),
          secrets: const <String, String?>{'password': 'pass-C'},
        );
        final dir = await test.services.backup.primaryDirectory();
        await File(p.join(dir.path, fileName)).writeAsBytes(bytes, flush: true);
      });

      await _pumpWidget(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: BackupTargetsPanel(service: service),
        ),
        test: test,
        targetService: service,
        width: 320,
        height: 2400,
      );
      expect(find.text('Рабочий NAS'), findsOneWidget);
      expect(find.text('Выключенный NAS'), findsOneWidget);
      expect(find.text('Новый NAS'), findsOneWidget);
      expect(find.text('Ошибка'), findsOneWidget);
      expect(find.text('Выключено'), findsOneWidget);
      expect(find.text('Не проверено'), findsOneWidget);
      expect(find.text('В очереди: 1'), findsOneWidget);
      expect(find.text('Повторить отправку'), findsOneWidget);
      expect(find.text('Сбой загрузки на сервер'), findsOneWidget);

      factory.failUploads = false;
      await tester.tap(find.text('Повторить отправку'));
      await _waitFor(tester, find.text('Очередь отправлена: успешно 1.'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Очередь отправлена: успешно 1.'), findsOneWidget);
      await _waitFor(tester, find.text('Исправно'));
      expect(find.text('Исправно'), findsOneWidget);
      expect(find.text('В очереди: 1'), findsNothing);
      expect(find.text('Повторить отправку'), findsNothing);
      expect(find.text('Копий на сервере: 1'), findsOneWidget);
      expect(factory.files.containsKey(fileName), isTrue);
      final outbox = await tester.runAsync(service.loadOutbox);
      expect(outbox, isEmpty);
      await tester.runAsync(service.dispose);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'диалог файлов на сервере: пусто/ошибка, проверка и восстановление',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      const id = 'aaaaaaaaaaaaaaaa';
      final config = _webdav(id);
      late String fileName;
      try {
        await tester.runAsync(() async {
          await service.saveTarget(
            config,
            secrets: const <String, String?>{'password': 'pass-A'},
          );
        });
        final created = await tester.runAsync(
          () =>
              test.services.backup.createBackup(passphrase: 'backup-pass-123'),
        );
        fileName = created!.fileName;
        expect(factory.files.containsKey(fileName), isTrue);

        // Сначала ошибка списка, затем успешный список.
        factory.failList = true;
        await _openDialog(
          tester,
          () => RemoteBackupsDialog(service: service, target: config),
        );
        await _flush(tester);
        expect(find.text('Не удалось получить список файлов.'), findsOneWidget);
        expect(find.text('Повторить'), findsOneWidget);

        factory.failList = false;
        await tester.tap(find.text('Повторить'));
        await _flush(tester);
        expect(find.text(fileName), findsOneWidget);
        expect(find.text('Проверить'), findsOneWidget);
        expect(find.text('Восстановить'), findsOneWidget);

        // Проверка с верной фразой.
        await tester.tap(find.text('Проверить'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(
          find.byKey(const Key('remote-backup-passphrase')),
          'backup-pass-123',
        );
        await tester.tap(find.text('Проверить').last);
        await _waitFor(tester, find.byKey(const Key('remote-backup-message')));
        expect(find.byKey(const Key('remote-backup-message')), findsOneWidget);

        // Проверка с неверной фразой.
        await tester.tap(find.text('Проверить'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(
          find.byKey(const Key('remote-backup-passphrase')),
          'wrong-passphrase',
        );
        await tester.tap(find.text('Проверить').last);
        await _waitFor(tester, find.byKey(const Key('remote-backup-error')));
        final errorText = tester.widget<Text>(
          find.byKey(const Key('remote-backup-error')),
        );
        expect(errorText.data, contains('Не удалось расшифровать'));

        // Восстановление: подтверждение, фраза, сообщение о перезапуске.
        await tester.tap(find.text('Восстановить'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text('Восстановить данные из внешней копии?'),
          findsOneWidget,
        );
        await tester.tap(find.text('Восстановить').last);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(
          find.byKey(const Key('remote-backup-passphrase')),
          'backup-pass-123',
        );
        await tester.tap(find.text('Восстановить').last);
        await _waitFor(tester, find.byKey(const Key('remote-backup-message')));
        await tester.pump(const Duration(milliseconds: 200));
        final message = tester.widget<Text>(
          find.byKey(const Key('remote-backup-message')),
        );
        expect(message.data, contains('Перезапустите LAN Sync'));
        expect(find.textContaining('Перезапустите LAN Sync'), findsWidgets);
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('диалог файлов: пустой список', (tester) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    final factory = _UiFakeFactory();
    final service = _createService(test, factory);
    try {
      final config = _webdav('aaaaaaaaaaaaaaaa');
      await tester.runAsync(
        () => service.saveTarget(
          config,
          secrets: const <String, String?>{'password': 'pass-A'},
        ),
      );
      await _openDialog(
        tester,
        () => RemoteBackupsDialog(service: service, target: config),
      );
      await _flush(tester);
      expect(
        find.text('На сервере пока нет резервных копий LAN Sync.'),
        findsOneWidget,
      );
      await tester.runAsync(service.dispose);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'BackupScheduleSection показывает внешние хранилища; форма не переполняется на 320dp',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      try {
        await tester.runAsync(
          () => service.saveTarget(
            _webdav('aaaaaaaaaaaaaaaa', name: 'Домашний NAS'),
            secrets: const <String, String?>{'password': 'pass-A'},
          ),
        );
        await _pumpWidget(
          tester,
          const SingleChildScrollView(
            padding: EdgeInsets.all(12),
            child: BackupScheduleSection(),
          ),
          test: test,
          targetService: service,
          width: 411,
          height: 2600,
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Хранилища 3-2-1'), findsOneWidget);
        expect(
          find.text('Внешние хранилища (WebDAV / S3 / SFTP)'),
          findsOneWidget,
        );
        expect(find.text('Домашний NAS'), findsOneWidget);
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'форма SFTP: пароль, приватный ключ, отпечаток сервера, проверка и сохранение',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      const fingerprint = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
      try {
        await _openDialog(
          tester,
          () => BackupTargetFormDialog(service: service),
          height: 1900,
        );
        await tester.tap(find.byKey(const Key('backup-target-kind')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('SFTP (SSH)').last);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.byKey(const Key('backup-target-sftp-auth-type')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('backup-target-username')), findsOneWidget);
        expect(find.byKey(const Key('backup-target-password')), findsOneWidget);
        expect(
          find.byKey(const Key('backup-target-host-key-fingerprint')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('backup-target-private-key')),
          findsNothing,
        );
        expect(find.byKey(const Key('backup-target-allow-http')), findsNothing);

        await tester.enterText(
          find.byKey(const Key('backup-target-name')),
          'SFTP NAS',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-endpoint')),
          'sftp://nas.example.com:2222',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-remote-path')),
          'backups',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-username')),
          'alice',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-password')),
          'ssh-secret-pass',
        );

        // Без отпечатка ключа сервера проверка не запускается.
        await tester.ensureVisible(find.byKey(const Key('backup-target-test')));
        await tester.tap(find.byKey(const Key('backup-target-test')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.textContaining('отпечаток ключа SFTP-сервера'),
          findsWidgets,
        );
        expect(factory.probeCalls, 0);

        await tester.enterText(
          find.byKey(const Key('backup-target-host-key-fingerprint')),
          'sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=',
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-test')));
        await tester.tap(find.byKey(const Key('backup-target-test')));
        await _flush(tester);
        expect(find.text('Подключение установлено'), findsOneWidget);
        expect(factory.probeCalls, 1);
        expect(factory.seenSecrets.last['password'], 'ssh-secret-pass');

        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Добавить внешнее хранилище'), findsNothing);
        final targets = await tester.runAsync(service.loadTargets);
        expect(targets, hasLength(1));
        final saved = targets!.single;
        expect(saved.kind, BackupTargetKind.sftp);
        expect(saved.authType, BackupTargetAuthType.basic);
        expect(saved.endpoint, 'sftp://nas.example.com:2222');
        expect(saved.username, 'alice');
        expect(saved.remotePath, 'backups');
        expect(saved.hostKeyFingerprint, fingerprint);
        final storedPassword = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              saved.id,
              BackupTargetSecretFields.password,
            ),
          ),
        );
        expect(storedPassword, 'ssh-secret-pass');

        // Редактирование: сохранённый пароль не показывается, есть подсказка.
        await _openDialog(
          tester,
          () => BackupTargetFormDialog(service: service, initial: saved),
          height: 1900,
        );
        await _flush(tester);
        expect(find.text('Изменить внешнее хранилище'), findsOneWidget);
        expect(
          find.textContaining('Секрет сохранён в защищённом хранилище'),
          findsOneWidget,
        );

        // Переключение на приватный ключ SSH.
        await tester.tap(find.byKey(const Key('backup-target-sftp-auth-type')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Приватный ключ SSH').last);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('backup-target-private-key')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('backup-target-private-key-passphrase')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('backup-target-password')), findsNothing);
        const keyPem =
            '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----';
        await tester.enterText(
          find.byKey(const Key('backup-target-private-key')),
          '  $keyPem  ',
        );
        await tester.enterText(
          find.byKey(const Key('backup-target-private-key-passphrase')),
          'key-passphrase',
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Изменить внешнее хранилище'), findsNothing);

        final updated = await tester.runAsync(service.loadTargets);
        final updatedTarget = updated!.single;
        expect(updatedTarget.authType, BackupTargetAuthType.privateKey);
        final keySecret = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              saved.id,
              BackupTargetSecretFields.privateKey,
            ),
          ),
        );
        expect(keySecret, keyPem);
        final passSecret = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              saved.id,
              BackupTargetSecretFields.privateKeyPassphrase,
            ),
          ),
        );
        expect(passSecret, 'key-passphrase');
        final oldPassword = await tester.runAsync(
          () => test.services.secretStore.read(
            backupTargetSecretStoreKey(
              saved.id,
              BackupTargetSecretFields.password,
            ),
          ),
        );
        expect(oldPassword, isNull);

        // Панель показывает описание SFTP-цели.
        await _pumpWidget(
          tester,
          SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: BackupTargetsPanel(service: service),
          ),
          test: test,
          targetService: service,
          height: 1900,
        );
        await _waitFor(
          tester,
          find.textContaining(
            'SFTP · Ключ SSH · alice@nas.example.com:2222/backups',
          ),
        );
        expect(
          find.textContaining(
            'SFTP · Ключ SSH · alice@nas.example.com:2222/backups',
          ),
          findsOneWidget,
        );

        // Повторное открытие: ключ и фраза сохранены, поля пустые.
        await tester.tap(find.text('Изменить'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await _flush(tester);
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('backup-target-private-key')),
              )
              .controller
              ?.text,
          isEmpty,
        );
        expect(
          find.textContaining('Секрет сохранён в защищённом хранилище'),
          findsNWidgets(2),
        );
        await tester.tap(find.byKey(const Key('backup-target-cancel')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'форма SFTP: импорт отпечатка из known_hosts и подтверждение ротации',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final factory = _UiFakeFactory();
      final service = _createService(test, factory);
      final newFingerprint = _knownHostsLine(
        'nas.example.com',
        'ssh-ed25519',
        List<int>.generate(32, (i) => i + 1),
      ).split('\n')[1];
      const oldFingerprint =
          'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      final config = BackupTargetConfig(
        id: 'aaaaaaaaaaaaaaaa',
        kind: BackupTargetKind.sftp,
        name: 'SFTP NAS',
        endpoint: 'sftp://nas.example.com:2222',
        remotePath: 'backups',
        username: 'alice',
        hostKeyFingerprint: oldFingerprint,
      );
      try {
        await tester.runAsync(
          () => service.saveTarget(
            config,
            secrets: const <String, String?>{'password': 'ssh-pass'},
          ),
        );
        await _openDialog(
          tester,
          () => BackupTargetFormDialog(service: service, initial: config),
          height: 1900,
        );
        await _flush(tester);

        await tester.ensureVisible(
          find.byKey(const Key('backup-target-known-hosts-import')),
        );
        await tester.tap(
          find.byKey(const Key('backup-target-known-hosts-import')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Импорт отпечатка из known_hosts'), findsOneWidget);

        // Нет совпадения — понятная ошибка.
        await tester.enterText(
          find.byKey(const Key('known-hosts-content')),
          'other.example.com ssh-ed25519 AAAA',
        );
        await tester.tap(find.byKey(const Key('known-hosts-search')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          tester.widget<Text>(find.byKey(const Key('known-hosts-error'))).data,
          contains('не найден в known_hosts'),
        );

        final lines = _knownHostsLine(
          '[nas.example.com]:2222',
          'ssh-ed25519',
          List<int>.generate(32, (i) => i + 1),
        ).split('\n');
        await tester.enterText(
          find.byKey(const Key('known-hosts-content')),
          lines.first,
        );
        await tester.tap(find.byKey(const Key('known-hosts-search')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text(lines[1]), findsOneWidget);
        await tester.tap(find.byKey(const Key('known-hosts-apply')));
        await tester.pump(const Duration(milliseconds: 300));

        // Ротация: применение нового отпечатка требует подтверждения.
        expect(find.text('Отпечаток ключа сервера изменился'), findsOneWidget);
        await tester.tap(find.byKey(const Key('known-hosts-rotation-cancel')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('backup-target-host-key-fingerprint')),
              )
              .controller
              ?.text,
          oldFingerprint,
        );

        await tester.ensureVisible(
          find.byKey(const Key('backup-target-known-hosts-import')),
        );
        await tester.tap(
          find.byKey(const Key('backup-target-known-hosts-import')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(
          find.byKey(const Key('known-hosts-content')),
          lines.first,
        );
        await tester.tap(find.byKey(const Key('known-hosts-search')));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('known-hosts-apply')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('known-hosts-rotation-confirm')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('backup-target-host-key-fingerprint')),
              )
              .controller
              ?.text,
          newFingerprint,
        );

        // Ручное изменение отпечатка тоже требует подтверждения при сохранении.
        const thirdFingerprint =
            'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAE';
        await tester.enterText(
          find.byKey(const Key('backup-target-host-key-fingerprint')),
          thirdFingerprint,
        );
        await tester.ensureVisible(find.byKey(const Key('backup-target-save')));
        await tester.tap(find.byKey(const Key('backup-target-save')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Отпечаток ключа сервера изменился'), findsOneWidget);
        await tester.tap(find.byKey(const Key('known-hosts-rotation-cancel')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Изменить внешнее хранилище'), findsOneWidget);

        await tester.tap(find.byKey(const Key('backup-target-save')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('known-hosts-rotation-confirm')));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        final saved = await tester.runAsync(service.loadTargets);
        expect(saved!.single.hostKeyFingerprint, thirdFingerprint);
        await tester.runAsync(service.dispose);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('форма на 320dp не переполняется', (tester) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    final factory = _UiFakeFactory();
    final service = _createService(test, factory);
    try {
      await _openDialog(
        tester,
        () => BackupTargetFormDialog(service: service),
        width: 320,
        height: 900,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('Добавить внешнее хранилище'), findsOneWidget);

      // Форма SFTP с приватным ключом также не переполняется на 320dp.
      await tester.tap(find.byKey(const Key('backup-target-kind')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('SFTP (SSH)').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const Key('backup-target-sftp-auth-type')),
      );
      await tester.tap(find.byKey(const Key('backup-target-sftp-auth-type')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Приватный ключ SSH').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('backup-target-private-key')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('backup-target-host-key-fingerprint')),
        findsOneWidget,
      );

      await tester.ensureVisible(find.byKey(const Key('backup-target-cancel')));
      await tester.tap(find.byKey(const Key('backup-target-cancel')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(service.dispose);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
