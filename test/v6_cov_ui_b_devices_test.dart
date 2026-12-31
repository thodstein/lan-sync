import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/devices_security_screen.dart';

import 'helpers/test_services.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 200,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (condition()) {
    await tester.pump(const Duration(milliseconds: 220));
  }
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 80));
  final center = tester.getCenter(finder);
  final view = tester.view.physicalSize / tester.view.devicePixelRatio;
  final scrollables = find.byType(Scrollable);
  if (scrollables.evaluate().isNotEmpty) {
    if (center.dy < 110) {
      await tester.drag(scrollables.first, const Offset(0, 220));
      await tester.pump(const Duration(milliseconds: 80));
    } else if (center.dy > view.height - 110) {
      await tester.drag(scrollables.first, const Offset(0, -220));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }
  await tester.tap(finder);
  if (settle) {
    await _settle(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    280,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 150,
  );
  await tester.pump(const Duration(milliseconds: 120));
}

Finder _fieldByLabel(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Finder _fieldByLabelPart(String part) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.decoration?.labelText?.contains(part) ?? false),
);

Future<void> _reauth(
  WidgetTester tester, {
  bool confirm = true,
  String pin = '1234',
}) async {
  await _until(
    tester,
    () => find.text('Подтвердите личность').evaluate().isNotEmpty,
  );
  if (!confirm) {
    await tester.tap(find.text('Отмена').last);
    await _settle(tester, rounds: 2);
    return;
  }
  final field = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(TextField),
  );
  await tester.enterText(field.last, pin);
  await tester.tap(find.text('Подтвердить PIN'));
  await _until(
    tester,
    () => find.text('Подтвердите личность').evaluate().isEmpty,
  );
  await _settle(tester, rounds: 2);
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required String name,
    Uint8List? bytes,
    String? path,
    int? syncLength,
  }) : _name = name,
       _bytes = bytes,
       _path = path,
       _syncLength = syncLength;

  final String _name;
  final Uint8List? _bytes;
  final String? _path;
  final int? _syncLength;

  @override
  String get name => _name;

  @override
  Uri get uri => Uri.file(_path ?? _name);

  @override
  String? get path => _path;

  @override
  XFile get xFile => XFile(_path ?? _name);

  @override
  int? lengthSync() => _syncLength ?? _bytes?.length;

  @override
  Future<int?> length() async => _syncLength ?? _bytes?.length;

  @override
  Future<Uint8List> readAsBytes() async {
    if (_bytes != null) {
      return _bytes;
    }
    if (_path != null) {
      return File(_path).readAsBytes();
    }
    return Uint8List(0);
  }

  @override
  Stream<Uint8List> readAsByteStream() => const Stream<Uint8List>.empty();
}

class _FakePicker extends FilePickerPlatform {
  PlatformFile? nextFile;
  Uri? nextDirectory;
  Uri? nextSaveUri;
  Object? error;
  int pickCalls = 0;
  int dirCalls = 0;
  int saveCalls = 0;
  String? lastSaveName;
  Uint8List? lastSaveBytes;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickCalls++;
    if (error != null) {
      throw error!;
    }
    return nextFile;
  }

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    dirCalls++;
    if (error != null) {
      throw error!;
    }
    return nextDirectory;
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saveCalls++;
    if (error != null) {
      throw error!;
    }
    lastSaveName = fileName;
    lastSaveBytes = bytes;
    return nextSaveUri;
  }
}

_FakePicker _installPicker() {
  final old = FilePickerPlatform.instance;
  final picker = _FakePicker();
  FilePickerPlatform.instance = picker;
  addTearDown(() => FilePickerPlatform.instance = old);
  return picker;
}

Future<void> _installMocks() async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    return null;
  });
  messenger.setMockMethodCallHandler(
    const MethodChannel('lan_sync/native'),
    (call) async => call.method == 'isAutofillServiceEnabled' ? false : null,
  );
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('lan_sync/native'),
      null,
    );
  });
}

Future<void> _pumpScreen(
  WidgetTester tester,
  TestServices test, {
  Size size = const Size(2200, 7000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      const Scaffold(body: SafeArea(child: DevicesSecurityScreen())),
    ),
  );
  await _settle(tester, rounds: 6);
  expect(tester.takeException(), isNull);
}

Future<void> _dispose(WidgetTester tester, TestServices test) async {
  test.services.vault.cancelClipboardTimer();
  await disposeTestServices(tester, test);
  await tester.runAsync(test.services.engine.dispose);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'DevicesSecurityScreen Android: оформление, сопряжение, PIN, vault',
    (tester) async {
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: true,
      );
      try {
        await _installMocks();
        final picker = _installPicker();
        await tester.runAsync(() async {
          await test.services.auth.setPin('1234');
          final db = test.services.db;
          await db.upsertPairedDevice(
            name: 'Pixel 8',
            platform: 'android',
            publicKey: base64Encode(List<int>.filled(32, 7)),
            lastIp: '192.168.1.5',
            port: 48720,
          );
          await db.upsertPairedDevice(
            name: 'Broken Key',
            platform: 'windows',
            publicKey: '!!!not-base64',
          );
          await db.addTrustedNetwork(
            ssid: 'HomeWiFi',
            bssid: 'AA:BB:CC:DD:EE:FF',
          );
        });
        await _pumpScreen(tester, test);

        // Оформление.
        await _tap(tester, find.byType(DropdownButton<String>).first);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('English').last);
        expect(
          await tester.runAsync(
            () => test.services.db.getKv(KvKeys.appLanguage),
          ),
          AppLanguage.english,
        );
        await _tap(tester, find.text('Тёмная'));
        expect(
          await tester.runAsync(
            () => test.services.db.getKv(KvKeys.appThemeMode),
          ),
          'dark',
        );
        await _tap(tester, find.text('Синий'));
        expect(
          await tester.runAsync(() => test.services.db.getKv(KvKeys.appAccent)),
          'blue',
        );

        // Сопряжение.
        expect(find.text('Pixel 8'), findsOneWidget);
        await _tap(
          tester,
          find.byTooltip('Синхронизировать с устройством').first,
        );
        await _settle(tester, rounds: 3);
        expect(
          find.textContaining('Синхронизация с Pixel 8 запущена'),
          findsOneWidget,
        );
        await _tap(
          tester,
          find.byTooltip('Синхронизировать с устройством').last,
        );
        await _settle(tester, rounds: 2);
        expect(
          find.textContaining('Не удалось запустить синхронизацию'),
          findsOneWidget,
        );
        await _tap(tester, find.byTooltip('Отозвать доступ').first);
        await _until(
          tester,
          () => find.text('Отозвать доступ устройства?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.byTooltip('Отозвать доступ').first);
        await _until(
          tester,
          () => find.text('Отозвать доступ устройства?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отозвать').last);
        await _settle(tester, rounds: 4);
        expect(find.textContaining('отозван'), findsOneWidget);
        await _until(tester, () => find.text('Pixel 8').evaluate().isEmpty);

        // Ручное подключение и код.
        await _tap(tester, find.text('Подключить ПК по IP вручную'));
        expect(find.text('Введите IP-адрес устройства'), findsOneWidget);
        await tester.enterText(
          _fieldByLabel('IP-адрес ПК/телефона'),
          '127.0.0.1',
        );
        await tester.enterText(_fieldByLabel('Порт'), '1');
        await _tap(tester, find.text('Подключить ПК по IP вручную'));
        expect(find.textContaining('Запущено подключение'), findsOneWidget);
        await _tap(tester, find.text('Сопрячь по 6-значному коду'));
        expect(find.text('Введите 6-значный код с экрана ПК'), findsOneWidget);
        await tester.enterText(_fieldByLabel('6-значный код'), '123456');
        await _tap(tester, find.text('Сопрячь по 6-значному коду'));
        await _until(
          tester,
          () =>
              find.text('Ошибка сопряжения по коду').evaluate().isNotEmpty ||
              find.text('Сканировать QR-код на ПК').evaluate().isNotEmpty,
          maxRounds: 400,
        );
        if (find.text('Ошибка сопряжения по коду').evaluate().isNotEmpty) {
          await tester.tap(find.text('Понятно').last);
          await _settle(tester, rounds: 3);
        }
        await _until(
          tester,
          () => find.text('Сканировать QR-код на ПК').evaluate().isNotEmpty,
          maxRounds: 200,
        );
        expect(find.text('Сканировать QR-код на ПК'), findsOneWidget);

        // Доверенные сети.
        await _reveal(tester, find.text('Доверенные Wi-Fi сети'));
        await _tap(tester, find.text('Добавить текущую сеть в доверенные'));
        await _settle(tester, rounds: 3);
        expect(find.text('HomeWiFi'), findsOneWidget);
        await _tap(
          tester,
          find.text('Автосинхронизация только в доверенных сетях'),
        );
        await _settle(tester, rounds: 2);
        expect(
          await tester.runAsync(
            () => test.services.db.getKv(KvKeys.trustedOnlyMode),
          ),
          'true',
        );
        await _tap(tester, find.byTooltip('Удалить из доверенных').first);
        await _settle(tester, rounds: 4);

        // PIN и автоблокировка.
        await _reveal(tester, find.text('Биометрия, PIN и автоблокировка'));
        await _tap(tester, find.byType(DropdownButton<int>).first);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('5 минут').last);
        await _settle(tester, rounds: 2);
        expect(test.services.auth.lockTimeoutMinutes, 5);
        await _tap(tester, find.text('Изменить PIN-код'));
        await _until(
          tester,
          () => find.text('Изменение PIN-кода').evaluate().isNotEmpty,
        );
        var pinFields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(pinFields.at(0), '0000');
        await tester.enterText(pinFields.at(1), '5678');
        await tester.enterText(pinFields.at(2), '5678');
        await _tap(tester, find.text('Изменить PIN'));
        await _until(
          tester,
          () =>
              find.text('Изменить PIN').evaluate().isNotEmpty ||
              find.text('Изменение PIN-кода').evaluate().isEmpty,
          maxRounds: 300,
        );
        await _settle(tester, rounds: 2);
        expect(find.text('Изменение PIN-кода'), findsOneWidget);
        pinFields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(pinFields.at(0), '1234');
        await tester.enterText(pinFields.at(1), '5678');
        await tester.enterText(pinFields.at(2), '5678');
        await _tap(tester, find.text('Изменить PIN'));
        await _until(
          tester,
          () =>
              find.text('Изменение PIN-кода').evaluate().isEmpty ||
              find.textContaining('PIN-код изменён').evaluate().isNotEmpty,
          maxRounds: 300,
        );
        await _settle(tester, rounds: 2);
        expect(find.textContaining('PIN-код изменён'), findsOneWidget);

        // Recovery Key.
        await _reveal(
          tester,
          find.text('Ключ восстановления Vault (Recovery Key)'),
        );
        await _tap(tester, find.text('Перегенерировать ключ'));
        await _until(
          tester,
          () => find
              .text('Создать новый ключ восстановления?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Создать новый ключ').last);
        await _until(
          tester,
          () => find.text('Ключ восстановления Vault').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Я сохранил(а) ключ'));
        await _settle(tester, rounds: 3);
        expect(
          find.textContaining('Ключ восстановления подтверждён'),
          findsOneWidget,
        );
        await _tap(tester, find.text('Восстановить доступ по фразе'));
        await _until(
          tester,
          () => find.text('Ввод ключа восстановления').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Восстановить доступ по фразе'));
        await _until(
          tester,
          () => find.text('Ввод ключа восстановления').evaluate().isNotEmpty,
        );
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'bad phrase',
        );
        await _tap(tester, find.text('Восстановить доступ'));
        await _until(
          tester,
          () =>
              find.text('Не удалось восстановить доступ').evaluate().isNotEmpty,
        );
        expect(find.text('Не удалось восстановить доступ'), findsOneWidget);
        await _tap(tester, find.text('Понятно').last);

        // Настройки: экспорт/импорт.
        picker.nextSaveUri = Uri.file('/tmp/settings.json');
        await _reveal(tester, find.text('Резервная копия настроек'));
        await _tap(tester, find.text('Экспорт настроек'));
        await _settle(tester, rounds: 3);
        expect(find.textContaining('Настройки экспортированы'), findsOneWidget);
        expect(picker.lastSaveName, 'lan_sync_settings_backup.json');
        late String backupJson;
        await tester.runAsync(() async {
          backupJson = await SettingsBackupService(db: test.services.db)
              .exportJson(deviceName: 'Test-PC');
        });
        picker.nextFile = _FakePlatformFile(
          name: 'settings.json',
          bytes: Uint8List.fromList(utf8.encode(backupJson)),
        );
        await _tap(tester, find.text('Импорт настроек'));
        await _until(
          tester,
          () => find
              .text('Восстановить настройки из файла?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Импорт настроек'));
        await _until(
          tester,
          () => find
              .text('Восстановить настройки из файла?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Восстановить').last);
        await _settle(tester, rounds: 6);
        expect(find.textContaining('Настройки восстановлены'), findsOneWidget);
        picker.nextFile = _FakePlatformFile(
          name: 'bad.json',
          bytes: Uint8List.fromList(utf8.encode('{"broken":true}')),
        );
        await _tap(tester, find.text('Импорт настроек'));
        await _until(
          tester,
          () => find
              .text('Восстановить настройки из файла?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Восстановить').last);
        await _until(
          tester,
          () => find
              .text('Не удалось восстановить настройки')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text('Не удалось восстановить настройки'), findsOneWidget);
        await _tap(tester, find.text('Понятно').last);

        // Диагностика и мастер разрешений.
        await _reveal(tester, find.text('Диагностика сети'));
        await _tap(tester, find.text('Диагностика сети'));
        await _settle(tester, rounds: 6);
        await _until(
          tester,
          () => find
              .textContaining('Чек-лист диагностики сети')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.textContaining('Чек-лист диагностики сети'),
          findsOneWidget,
        );
        await _tap(tester, find.text('Мастер разрешений Android'));
        await _until(
          tester,
          () => find.text('Мастер разрешений Android').evaluate().length > 1,
        );
        await tester.tap(find.text('Закрыть').last);
        await _settle(tester, rounds: 3);
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, test);
      }
    },
  );

  testWidgets(
    'DevicesSecurityScreen Android: уведомления, autofill, конфликты, '
    'тихие часы, веб-доступ',
    (tester) async {
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: true,
      );
      try {
        await _installMocks();
        await tester.runAsync(() async {
          await test.services.auth.setPin('1234');
          await test.services.vault.confirmRecoveryKeySaved();
        });
        await _pumpScreen(tester, test);

        // Зеркалирование.
        await _reveal(tester, find.text('Зеркалирование уведомлений'));
        await _tap(
          tester,
          find.text('Зеркалировать уведомления Android на ПК'),
        );
        await _settle(tester, rounds: 2);
        expect(
          await tester.runAsync(
            () => test.services.notificationMirror.isMirroringEnabled(),
          ),
          isFalse,
        );
        await _tap(
          tester,
          find.text('Зеркалировать уведомления Android на ПК'),
        );
        await _tap(
          tester,
          find.text('Зеркалировать только важные уведомления'),
        );
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Открыть доступ к уведомлениям'));
        await _settle(tester, rounds: 4);
        await tester.enterText(
          _fieldByLabelPart('Игнорировать приложения'),
          'com.example.app',
        );
        await _tap(tester, find.byTooltip('Сохранить фильтр'));
        await _settle(tester, rounds: 3);
        expect(find.textContaining('Фильтр сохранён'), findsOneWidget);
        await tester.enterText(
          _fieldByLabelPart('Игнорировать приложения'),
          '',
        );
        await _tap(tester, find.byTooltip('Сохранить фильтр'));
        await _settle(tester, rounds: 3);
        expect(
          find.textContaining('Фильтр уведомлений очищен'),
          findsOneWidget,
        );

        // Autofill.
        await _reveal(tester, find.text('Автозаполнение Android (Autofill)'));
        await _tap(
          tester,
          find.text('Автозаполнение логинов и паролей из Vault'),
        );
        await _reauth(tester, confirm: false);
        await _tap(
          tester,
          find.text('Автозаполнение логинов и паролей из Vault'),
        );
        await _reauth(tester);
        await _settle(tester, rounds: 3);
        expect(
          await tester.runAsync(() => test.services.vault.isAutofillEnabled()),
          isTrue,
        );
        await _tap(tester, find.text('Выбрать службу'));
        await _settle(tester, rounds: 4);

        // Конфликты.
        await _reveal(tester, find.text('Конфликты файлов'));
        final conflictDropdown = find.byWidgetPredicate(
          (w) => w is DropdownButton<String> && w.value == 'keepBoth',
        );
        await _tap(tester, conflictDropdown);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Оставлять локальную версию').last);
        await _settle(tester, rounds: 2);
        final maxSizeField = find
            .byWidgetPredicate(
              (widget) =>
                  widget is TextField &&
                  (widget.decoration?.labelText?.contains('Лимит размера') ??
                      false),
            )
            .first;
        await tester.enterText(maxSizeField, '-5');
        await _tap(tester, find.byTooltip('Сохранить').first);
        await _settle(tester, rounds: 2);
        expect(find.textContaining('Введите целое число МБ'), findsOneWidget);
        await tester.enterText(maxSizeField, '10');
        await _tap(tester, find.byTooltip('Сохранить').first);
        await _settle(tester, rounds: 2);
        expect(
          find.textContaining('Лимит размера принимаемого файла: 10 МБ'),
          findsOneWidget,
        );

        // Тихие часы.
        await _reveal(tester, find.text('Расписание и тихие часы'));
        await _tap(
          tester,
          find.text('Не запускать автосинхронизацию в тихие часы'),
        );
        await _settle(tester, rounds: 2);
        expect(
          await tester.runAsync(
            () => test.services.db.getKv(KvKeys.quietHoursEnabled),
          ),
          'true',
        );
        await _tap(tester, find.text('22:00'));
        await _until(
          tester,
          () => find.byType(TimePickerDialog).evaluate().isNotEmpty,
        );
        if (find.text('Отмена').evaluate().isNotEmpty) {
          await tester.tap(find.text('Отмена').last);
        } else {
          await tester.tap(find.byTooltip('Закрыть').last);
        }
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('07:00'));
        await _until(
          tester,
          () => find.byType(TimePickerDialog).evaluate().isNotEmpty,
        );
        if (find.text('ОК').evaluate().isNotEmpty) {
          await tester.tap(find.text('ОК').last);
        } else if (find.text('Отмена').evaluate().isNotEmpty) {
          await tester.tap(find.text('Отмена').last);
        }
        await _settle(tester, rounds: 3);
        await _tap(tester, find.text('Пн').first);
        await _tap(tester, find.text('Вт').first);
        expect(
          await tester.runAsync(
            () => test.services.db.getKv(KvKeys.syncDaysMask),
          ),
          isNot('127'),
        );
        await _tap(tester, find.text('Пн').first);
        await _tap(tester, find.text('Вт').first);
        await _tap(tester, find.text('Автосинхронизация только на зарядке'));
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Экономия'));
        await _settle(tester, rounds: 3);
        expect(find.textContaining('Профиль «Экономия»'), findsOneWidget);
        await _tap(tester, find.text('Баланс'));
        await _settle(tester, rounds: 3);
        expect(find.textContaining('Профиль «Баланс»'), findsOneWidget);
        await _tap(tester, find.text('Максимум'));
        await _settle(tester, rounds: 3);
        expect(find.textContaining('Профиль «Максимум»'), findsOneWidget);

        // Веб-доступ.
        await _reveal(tester, find.text('Веб-доступ и гостевой приём файлов'));
        await _tap(
          tester,
          find.text('Включить веб-доступ (браузерный кабинет)'),
        );
        await _settle(tester, rounds: 6);
        if (find.textContaining('Веб-доступ включён').evaluate().isNotEmpty) {
          expect(find.textContaining('Токен доступа:'), findsOneWidget);
          await _tap(tester, find.byTooltip('Скопировать').first);
          await _settle(tester, rounds: 2);
          expect(
            find.textContaining('Токен веб-доступа скопирован'),
            findsOneWidget,
          );
          await _tap(tester, find.text('Обновить токен'));
          await _settle(tester, rounds: 3);
          expect(
            find.textContaining('Токен веб-доступа обновлён'),
            findsOneWidget,
          );
          await _tap(tester, find.text('Копировать все ссылки'));
          await _settle(tester, rounds: 2);
          expect(
            find.textContaining('Ссылки веб-доступа скопированы'),
            findsOneWidget,
          );
          await _tap(
            tester,
            find.text('Включить веб-доступ (браузерный кабинет)'),
          );
          await _settle(tester, rounds: 4);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, test);
      }
    },
  );

  testWidgets('DevicesSecurityScreen Windows: QR-приглашение, vault, relay', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
      seedVault: false,
    );
    try {
      await _installMocks();
      final picker = _installPicker();
      await tester.runAsync(() => test.services.auth.setPin('1234'));
      await _pumpScreen(tester, test);
      expect(
        find.text('Сопряжение с Android (ПК создаёт QR-код)'),
        findsOneWidget,
      );
      await _tap(tester, find.text('Создать QR-код и 6-значный код'));
      await _until(
        tester,
        () => find.text('Резервный 6-значный код').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Действует ещё'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Обновить QR'));
      await _settle(tester, rounds: 3);
      expect(find.text('Резервный 6-значный код'), findsOneWidget);

      final ipFields = find.byType(TextField);
      await tester.enterText(ipFields.at(0), '127.0.0.1');
      await tester.enterText(ipFields.at(1), '1');
      await _tap(tester, find.text('Подключить ПК по IP вручную'));
      expect(find.textContaining('Запущено подключение'), findsOneWidget);
      await _reveal(tester, find.text('Автозапуск LAN Sync вместе с Windows'));
      await _tap(tester, find.text('Автозапуск LAN Sync вместе с Windows'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Автозапуск'), findsWidgets);

      await _reveal(
        tester,
        find.text('Ключ восстановления Vault (Recovery Key)'),
      );
      expect(
        find.textContaining('Хранилище паролей ещё не создано'),
        findsOneWidget,
      );
      await _tap(tester, find.text('Создать ключ восстановления'));
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Сначала создайте хранилище паролей'),
        findsOneWidget,
      );
      await _tap(tester, find.text('Восстановить доступ по фразе'));
      await _until(
        tester,
        () => find.text('Ввод ключа восстановления').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);

      await _reveal(
        tester,
        find.text('Удалённый доступ вне LAN (relay / NAT traversal)'),
      );
      await _settle(tester, rounds: 4);
      await _tap(tester, find.text('Включить удалённый доступ через relay'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Укажите URL relay-сервера'), findsOneWidget);
      await _tap(tester, find.text('Сохранить'));
      await _settle(tester, rounds: 4);
      expect(
        find.textContaining('Relay-туннель выключен').evaluate().isNotEmpty ||
            find
                .textContaining('Не удалось применить настройки relay')
                .evaluate()
                .isNotEmpty ||
            find.text('Туннель выключен').evaluate().isNotEmpty,
        isTrue,
      );
      expect(picker.dirCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester, test);
    }
  });
}
