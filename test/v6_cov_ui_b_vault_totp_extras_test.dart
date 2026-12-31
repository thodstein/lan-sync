import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';
import 'package:lan_sync/vault/passwords/totp.dart';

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
  int maxRounds = 160,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (condition()) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  if (settle) {
    await _settle(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _disposeVault(WidgetTester tester, TestServices test) async {
  test.services.vault.cancelClipboardTimer();
  await disposeTestServices(tester, test);
  await tester.runAsync(test.services.engine.dispose);
}

Future<void> _setPin(WidgetTester tester, TestServices test) async {
  await tester.runAsync(() => test.services.auth.setPin('1234'));
}

Future<void> _waitSync(WidgetTester tester) async {
  await _until(
    tester,
    () =>
        find
            .textContaining('Контакты синхронизированы')
            .evaluate()
            .isNotEmpty ||
        find.textContaining('Ошибка синхронизации').evaluate().isNotEmpty,
    maxRounds: 400,
  );
  await _settle(tester, rounds: 3);
}

Future<void> _reauth(
  WidgetTester tester, {
  bool confirm = true,
  String pin = '1234',
}) async {
  await _until(
    tester,
    () => find.text('Подтвердите личность').evaluate().isNotEmpty,
  );
  expect(find.text('Подтвердите личность'), findsOneWidget);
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

Future<void> _pumpVault(
  WidgetTester tester,
  TestServices test, {
  Size size = const Size(3000, 3200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      const Scaffold(body: SafeArea(child: PasswordsContactsScreen())),
    ),
  );
  await _settle(tester);
  expect(tester.takeException(), isNull);
}

Future<void> _openTab(WidgetTester tester, int index) async {
  await _tap(tester, find.byType(Tab).at(index));
  await _settle(tester);
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required String name,
    Uint8List? bytes,
    String? path,
    Object? error,
    int? syncLength,
  }) : _name = name,
       _bytes = bytes,
       _path = path,
       _error = error,
       _syncLength = syncLength;

  final String _name;
  final Uint8List? _bytes;
  final String? _path;
  final Object? _error;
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
    if (_error != null) {
      throw _error;
    }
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

Future<void> _installClipboard() async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'Vault: вкладки без созданного хранилища (Passkeys/Заметки/TOTP)',
    (tester) async {
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: false,
      );
      try {
        await _installClipboard();
        await _setPin(tester, test);
        await _pumpVault(tester, test);

        await _openTab(tester, 1);
        await _until(
          tester,
          () => find.textContaining('Passkeys пока нет').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Passkeys пока нет'), findsOneWidget);
        await _tap(tester, find.text('Экспорт passkeys'));
        await _settle(tester);
        expect(
          find.text('Сначала создайте хранилище паролей.'),
          findsOneWidget,
        );
        await _tap(tester, find.text('Импорт passkeys'));
        await _settle(tester);
        expect(
          find.text('Сначала создайте хранилище паролей.'),
          findsOneWidget,
        );
        await _tap(tester, find.text('Создать passkey'));
        await _until(
          tester,
          () => find.text('Новый passkey (ECDSA P-256)').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester);

        await _openTab(tester, 2);
        await _until(
          tester,
          () => find
              .textContaining('Защищённых заметок пока нет')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.textContaining('Защищённых заметок пока нет'),
          findsOneWidget,
        );
        await _tap(tester, find.text('Новая заметка'));
        await _until(
          tester,
          () => find.text('Новая защищённая заметка').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester);

        await _openTab(tester, 3);
        await _until(
          tester,
          () => find
              .textContaining('Сначала создайте хранилище паролей')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text('Проверить снова'), findsOneWidget);
        await _tap(tester, find.text('Проверить снова'));
        await _settle(tester);
        expect(find.textContaining('TOTP-записей пока нет'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeVault(tester, test);
      }
    },
  );

  testWidgets(
    'TOTP: добавление, валидация, редактирование, копия, QR и удаление',
    (tester) async {
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: true,
      );
      try {
        await _installClipboard();
        tester.platformDispatcher.textScaleFactorTestValue = 0.85;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _setPin(tester, test);
        await _pumpVault(tester, test);
        await _openTab(tester, 3);
        await _until(
          tester,
          () => find.text('TOTP-аутентификатор').evaluate().isNotEmpty,
        );
        expect(find.textContaining('TOTP-записей пока нет'), findsOneWidget);
        await _tap(tester, find.text('Обновить'));
        await _settle(tester);

        // Добавление: отмена reauth.
        await _tap(tester, find.text('Добавить TOTP'));
        await _reauth(tester, confirm: false);
        expect(find.text('Добавить TOTP'), findsOneWidget);

        // Добавление: валидация и успешное сохранение.
        await _tap(tester, find.text('Добавить TOTP'));
        await _reauth(tester);
        await _until(
          tester,
          () => find.text('Добавить TOTP').evaluate().length > 1,
        );
        final dialog = find.byType(AlertDialog);
        final fields = find.descendant(
          of: dialog,
          matching: find.byType(TextField),
        );
        await tester.tap(find.text('Сохранить'));
        await _settle(tester, rounds: 2);
        expect(
          find.text('Введите Base32-секрет (например, JBSWY3DPEHPK3PXP)'),
          findsOneWidget,
        );
        await tester.enterText(fields.at(2), 'JBSWY3DPEHPK3PXP');
        await tester.tap(find.text('Сохранить'));
        await _settle(tester, rounds: 2);
        expect(
          find.text('Укажите сервис (issuer) или аккаунт'),
          findsOneWidget,
        );
        await tester.enterText(fields.at(0), 'GitHub');
        await tester.enterText(fields.at(1), 'octocat');
        await _tap(
          tester,
          find.descendant(of: dialog, matching: find.byTooltip('Показать')),
        );
        expect(
          find.descendant(of: dialog, matching: find.byTooltip('Скрыть')),
          findsOneWidget,
        );
        // Алгоритм/цифры/период.
        await _tap(tester, find.byType(DropdownButtonFormField<TotpAlgorithm>));
        await _tap(tester, find.text('SHA256').last);
        await _tap(tester, find.byType(DropdownButtonFormField<int>).at(0));
        await _tap(tester, find.text('8').last);
        await _tap(tester, find.byType(DropdownButtonFormField<int>).at(1));
        await _tap(tester, find.text('60 с').last);
        await _tap(
          tester,
          find.descendant(of: dialog, matching: find.text('Сохранить')),
        );
        await _until(
          tester,
          () =>
              find.text('GitHub').evaluate().isNotEmpty &&
              find.text('GitHub').evaluate().first.widget is Text,
        );
        await _settle(tester);
        expect(find.textContaining('TOTP-запись сохранена'), findsOneWidget);
        expect(find.text('GitHub'), findsWidgets);
        expect(find.textContaining('SHA256 · 8 цифр · 60 с'), findsOneWidget);

        // Копирование кода.
        await _tap(tester, find.byTooltip('Скопировать код').first);
        await _settle(tester);
        expect(find.textContaining('Код TOTP скопирован'), findsOneWidget);
        test.services.vault.cancelClipboardTimer();

        // Редактирование: отмена reauth и успешное изменение.
        await _tap(tester, find.byTooltip('Действия').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Изменить').last);
        await _reauth(tester, confirm: false);
        await _tap(tester, find.byTooltip('Действия').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Изменить').last);
        await _reauth(tester);
        await _until(
          tester,
          () => find.text('Изменить TOTP').evaluate().isNotEmpty,
        );
        final editFields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        expect(
          tester.widget<TextField>(editFields.at(0)).controller?.text,
          'GitHub',
        );
        await tester.enterText(editFields.at(0), 'GitHub Updated');
        await _tap(
          tester,
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Сохранить'),
          ),
        );
        await _until(
          tester,
          () => find.text('GitHub Updated').evaluate().isNotEmpty,
        );
        await _settle(tester);
        expect(find.textContaining('TOTP-запись обновлена'), findsOneWidget);

        // Показ QR-кода: отмена и подтверждение.
        await _tap(tester, find.byTooltip('Действия').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Показать QR-код').last);
        await _reauth(tester, confirm: false);
        await _tap(tester, find.byTooltip('Действия').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Показать QR-код').last);
        await _reauth(tester);
        await _until(
          tester,
          () => find.textContaining('QR-код TOTP:').evaluate().isNotEmpty,
        );
        expect(
          find.textContaining('QR-код TOTP: GitHub Updated'),
          findsOneWidget,
        );
        expect(find.textContaining('8 цифр · 60 с.'), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await _settle(tester);

        // Импорт из otpauth://: невалидная ссылка и успех.
        await _tap(tester, find.text('Импорт из ссылки otpauth://'));
        await _reauth(tester, confirm: false);
        await _tap(tester, find.text('Импорт из ссылки otpauth://'));
        await _reauth(tester);
        await _until(
          tester,
          () => find.text('Импорт из ссылки otpauth://').evaluate().length > 1,
        );
        final uriField = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(uriField.last, 'not-an-otpauth-uri');
        await tester.tap(find.text('Импортировать').last);
        await _settle(tester);
        expect(tester.takeException(), isNull);
        await _until(
          tester,
          () => find.textContaining('otpauth').evaluate().length > 1,
        );

        await _tap(tester, find.text('Импорт из ссылки otpauth://'));
        await _reauth(tester);
        await _until(
          tester,
          () => find.text('Импорт из ссылки otpauth://').evaluate().length > 1,
        );
        await tester.enterText(
          uriField.last,
          'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example&algorithm=SHA1&digits=6&period=30',
        );
        await tester.tap(find.text('Импортировать').last);
        await _until(tester, () => find.text('Example').evaluate().isNotEmpty);
        await _settle(tester);
        expect(find.textContaining('TOTP добавлен: Example'), findsOneWidget);
        expect(find.text('Example'), findsWidgets);

        // Удаление: отмена и подтверждение.
        await _tap(tester, find.byTooltip('Действия').first);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Удалить').last);
        await _until(
          tester,
          () => find.textContaining('Удалить TOTP').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        expect(find.text('Example'), findsWidgets);
        await _tap(tester, find.byTooltip('Действия').first);
        await tester.pump(const Duration(milliseconds: 300));
        await _tap(tester, find.text('Удалить').last);
        await _until(
          tester,
          () => find.textContaining('Удалить TOTP').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Удалить').last);
        await _settle(tester, rounds: 5);
        await _until(tester, () => find.text('Example').evaluate().isEmpty);
        expect(find.textContaining('TOTP-запись удалена'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeVault(tester, test);
      }
    },
  );

  testWidgets('Passkeys: создание, экспорт/импорт, дескриптор и удаление', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _installClipboard();
      final picker = _installPicker();
      await _setPin(tester, test);
      late String exportPayload;
      await tester.runAsync(() async {
        final v = test.services.vault;
        await v.createPasskey(
          rpId: 'example.com',
          rpName: 'Example',
          username: 'alice',
        );
        await v.createPasskey(rpId: 'naked.example', username: 'bob');
      });
      await _pumpVault(tester, test);
      await _openTab(tester, 1);
      await _until(
        tester,
        () =>
            find.textContaining('Example (example.com)').evaluate().isNotEmpty,
      );
      expect(find.text('Example (example.com)'), findsOneWidget);
      expect(find.text('naked.example'), findsOneWidget);

      // Копирование публичного дескриптора.
      await _tap(
        tester,
        find.byTooltip('Копировать публичный дескриптор').first,
      );
      await _settle(tester);
      expect(
        find.textContaining('Публичный дескриптор passkey скопирован'),
        findsOneWidget,
      );

      // Создание passkey: пустой домен → ошибка, затем успех.
      await _tap(tester, find.text('Создать passkey'));
      await _until(
        tester,
        () => find.text('Новый passkey (ECDSA P-256)').evaluate().isNotEmpty,
      );
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Создать passkey'),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('Укажите домен сайта'), findsOneWidget);
      await _tap(tester, find.text('Создать passkey'));
      await _until(
        tester,
        () => find.text('Новый passkey (ECDSA P-256)').evaluate().isNotEmpty,
      );
      final createFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(createFields.at(0), 'site.example');
      await tester.enterText(createFields.at(1), 'Site');
      await tester.enterText(createFields.at(2), 'carol');
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Создать passkey'),
        ),
      );
      await _until(
        tester,
        () => find.textContaining('Site (site.example)').evaluate().isNotEmpty,
      );
      await _settle(tester);
      expect(
        find.textContaining('Passkey создан и сохранён в Vault'),
        findsOneWidget,
      );
      expect(find.text('Site (site.example)'), findsOneWidget);

      // Экспорт passkeys: отмена, пустая фраза, затем полный цикл.
      await _tap(tester, find.text('Экспорт passkeys'));
      await _until(
        tester,
        () => find.text('Экспорт passkeys').evaluate().length > 1,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Экспорт passkeys'));
      await _until(
        tester,
        () => find.text('Экспорт passkeys').evaluate().length > 1,
      );
      await tester.tap(find.text('Продолжить'));
      await _settle(tester, rounds: 2);
      expect(find.text('Зашифрованный экспорт passkeys'), findsNothing);
      await _tap(tester, find.text('Экспорт passkeys'));
      await _until(
        tester,
        () => find.text('Экспорт passkeys').evaluate().length > 1,
      );
      final exportDialog = find.byType(AlertDialog);
      final passField = find.descendant(
        of: exportDialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(passField.last, 'Passphrase123!');
      await _tap(
        tester,
        find.descendant(
          of: exportDialog,
          matching: find.byTooltip('Показать фразу'),
        ),
      );
      expect(
        find.descendant(
          of: exportDialog,
          matching: find.byTooltip('Скрыть фразу'),
        ),
        findsOneWidget,
      );
      await _tap(
        tester,
        find.descendant(of: exportDialog, matching: find.text('Продолжить')),
      );
      await _until(
        tester,
        () => find.text('Зашифрованный экспорт passkeys').evaluate().isNotEmpty,
      );
      expect(find.text('Копировать'), findsOneWidget);
      await _tap(tester, find.text('Копировать'));
      await _settle(tester);
      expect(
        find.textContaining('Конверт passkeys скопирован'),
        findsOneWidget,
      );
      // Сохранение в файл: ошибка и успех.
      picker.error = StateError('save boom');
      await _tap(tester, find.text('Сохранить в файл'));
      await _settle(tester);
      expect(find.textContaining('Не удалось сохранить файл'), findsOneWidget);
      picker.error = null;
      picker.nextSaveUri = Uri.file('/tmp/passkeys.lsyncpasskeys');
      await _tap(tester, find.text('Сохранить в файл'));
      await _settle(tester);
      expect(find.textContaining('Файл сохранён'), findsOneWidget);
      expect(picker.lastSaveName, startsWith('lan_sync_passkeys_'));
      exportPayload = utf8.decode(picker.lastSaveBytes!);
      await _tap(tester, find.text('Готово'));
      await _until(
        tester,
        () => find.text('Зашифрованный экспорт passkeys').evaluate().isEmpty,
      );
      expect(
        find.textContaining('Passkeys экспортированы в зашифрованный конверт'),
        findsOneWidget,
      );
      expect(exportPayload, contains('lsync-passkeys'));

      // Удаление passkey: отмена и подтверждение.
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить passkey?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить passkey?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Удалить').last);
      await _settle(tester, rounds: 4);
      await _until(
        tester,
        () => find.text('Example (example.com)').evaluate().isEmpty,
      );
      expect(find.text('Example (example.com)'), findsNothing);
      expect(tester.takeException(), isNull);

      // Импорт passkeys: диалог и выбор файла. Диалог не закрываем, чтобы
      // не провоцировать известную ошибку с dispose контроллеров до
      // завершения reverse-анимации маршрута.
      await _tap(tester, find.text('Импорт passkeys'));
      await _until(
        tester,
        () => find.text('Импорт passkeys').evaluate().length > 1,
      );
      expect(find.text('Выбрать файл'), findsOneWidget);
      picker.nextFile = null;
      await _tap(tester, find.text('Выбрать файл'));
      await _settle(tester, rounds: 2);
      picker.nextFile = _FakePlatformFile(
        name: 'passkeys.lsyncpasskeys',
        bytes: Uint8List.fromList(utf8.encode(exportPayload)),
      );
      await _tap(tester, find.text('Выбрать файл'));
      await _settle(tester);
      final importDialog = find.byType(AlertDialog);
      final importFields = find.descendant(
        of: importDialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(importFields.at(1), 'Passphrase123!');
      expect(
        tester.widget<TextField>(importFields.at(0)).controller?.text,
        isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Notes: создание, шаблоны, редактирование, вложения и удаление', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _installClipboard();
      final picker = _installPicker();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('v6_notes_attach_');
        await test.services.vault.saveNote(
          title: 'Заметка',
          content: 'Текст заметки',
        );
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        ),
      );
      await _setPin(tester, test);
      await _pumpVault(tester, test);
      await _openTab(tester, 2);
      await _until(tester, () => find.text('Заметка').evaluate().isNotEmpty);
      expect(find.text('Заметка'), findsOneWidget);
      expect(find.textContaining('Обновлена:'), findsOneWidget);

      // Новая заметка: отмена, сохранение и шаблон.
      await _tap(tester, find.text('Новая заметка'));
      await _until(
        tester,
        () => find.text('Новая защищённая заметка').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Новая заметка'));
      await _until(
        tester,
        () => find.text('Новая защищённая заметка').evaluate().isNotEmpty,
      );
      final newFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(newFields.at(0), 'Своя заметка');
      await tester.enterText(newFields.at(1), 'Секретный текст');
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _until(
        tester,
        () => find.text('Своя заметка').evaluate().isNotEmpty,
      );
      expect(
        find.textContaining('Заметка сохранена в зашифрованном виде'),
        findsOneWidget,
      );

      // Шаблон «Сервер».
      await _tap(tester, find.byTooltip('Шаблоны заметок'));
      await _settle(tester, rounds: 2);
      expect(find.text('Сервер'), findsWidgets);
      await _tap(tester, find.text('Сервер').last);
      await _until(
        tester,
        () => find.text('Новая защищённая заметка').evaluate().isNotEmpty,
      );
      final tplFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(tplFields.at(0)).controller?.text,
        'Сервер',
      );
      expect(
        tester.widget<TextField>(tplFields.at(1)).controller?.text,
        contains('Хост:'),
      );
      await tester.tap(find.text('Сохранить'));
      await _until(tester, () => find.text('Сервер').evaluate().isNotEmpty);
      expect(find.text('Сервер'), findsWidgets);

      // Редактирование существующей заметки.
      await _tap(tester, find.text('Заметка').first);
      await _until(tester, () => find.text('Заметка').evaluate().length > 1);
      final editFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(editFields.at(1)).controller?.text,
        'Текст заметки',
      );
      await tester.enterText(editFields.at(1), 'Обновлённый текст');
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _settle(tester, rounds: 5);
      expect(tester.takeException(), isNull);

      // Вложения: пусто, добавление (png, pdf, txt), ошибка, извлечение, удаление.
      await _tap(tester, find.byTooltip('Вложения').first);
      await _until(
        tester,
        () => find.textContaining('Вложения ·').evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);
      expect(find.text('Вложений пока нет'), findsOneWidget);
      picker.nextFile = null;
      await _tap(tester, find.text('Добавить вложение'));
      await _settle(tester, rounds: 2);
      expect(find.text('Вложений пока нет'), findsOneWidget);

      Future<void> addFile(String name, List<int> bytes) async {
        final path = '${tempDir.path}${Platform.pathSeparator}$name';
        await tester.runAsync(() async {
          await File(path).writeAsBytes(bytes, flush: true);
        });
        picker.nextFile = _FakePlatformFile(
          name: name,
          path: path,
          bytes: Uint8List.fromList(bytes),
        );
        await _tap(tester, find.text('Добавить вложение'));
        await _settle(tester, rounds: 4);
      }

      await addFile('photo.png', <int>[1, 2, 3, 4]);
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.textContaining('image/png'), findsOneWidget);
      await addFile('doc.pdf', <int>[5, 6]);
      expect(find.text('doc.pdf'), findsOneWidget);
      expect(find.textContaining('application/pdf'), findsOneWidget);
      await addFile('note.txt', utf8.encode('hello'));
      expect(find.text('note.txt'), findsOneWidget);
      expect(find.textContaining('text/plain'), findsOneWidget);
      await addFile('data.json', utf8.encode('{}'));
      await addFile('image.jpg', <int>[1]);
      await addFile('blob.bin', <int>[2]);
      expect(find.textContaining('application/json'), findsOneWidget);
      expect(find.textContaining('image/jpeg'), findsOneWidget);
      expect(find.textContaining('application/octet-stream'), findsOneWidget);

      // Ошибка чтения файла.
      picker.nextFile = _FakePlatformFile(
        name: 'missing.png',
        path: '${tempDir.path}/missing.png',
        bytes: Uint8List.fromList(<int>[1]),
      );
      // Файл отсутствует: читаем через File(path) в _addAttachment.
      // _FakePlatformFile.path задан, но File(path).readAsBytes выбросит.
      await _tap(tester, find.text('Добавить вложение'));
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось добавить вложение'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // Извлечение вложения во временную папку.
      await _tap(
        tester,
        find.byTooltip('Извлечь (расшифровать во временную папку)').first,
      );
      await _settle(tester, rounds: 5);
      final extracted = File(
        '${tempDir.path}${Platform.pathSeparator}lan_sync_vault_notes'
        '${Platform.pathSeparator}photo.png',
      );
      expect(extracted.existsSync(), isTrue);
      await _until(
        tester,
        () => find.textContaining('Файл расшифрован:').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Файл расшифрован:'), findsOneWidget);

      // Удаление вложения.
      await _tap(
        tester,
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byTooltip('Удалить'),
            )
            .first,
      );
      await _settle(tester, rounds: 4);
      expect(find.text('photo.png'), findsNothing);

      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);

      // Удаление заметки: отмена и подтверждение.
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить заметку?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      expect(find.text('Заметка'), findsWidgets);
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить заметку?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Удалить').last);
      await _settle(tester, rounds: 4);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Contacts Android: синхронизация системной адресной книги', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _installClipboard();
      await _setPin(tester, test);
      await _pumpVault(tester, test);
      await _openTab(tester, 4);
      await _until(
        tester,
        () => find.textContaining('Контактов пока нет').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Контактов пока нет'), findsOneWidget);
      expect(find.textContaining('Windows:'), findsOneWidget);
      await _tap(tester, find.text('Синхронизировать контакты с ПК'));
      await _waitSync(tester);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });
}
