import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';
import 'package:lan_sync/ui/vault_ui/password_widgets.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

import 'helpers/test_services.dart';

// ---------------------------------------------------------------------------
// Общие помощники
// ---------------------------------------------------------------------------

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
  int maxRounds = 100,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
  if (condition()) {
    await tester.pump(const Duration(milliseconds: 250));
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
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _pumpScreen(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  Size size = const Size(4000, 3600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: child))),
  );
  await _settle(tester);
  expect(tester.takeException(), isNull);
}

Future<void> _setPin(WidgetTester tester, TestServices test) async {
  await tester.runAsync(() => test.services.auth.setPin('1234'));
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
    await tester.pump(const Duration(milliseconds: 300));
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
    this.error,
    int? syncLength,
  }) : _name = name,
       _bytes = bytes,
       _path = path,
       _syncLength = syncLength;

  final String _name;
  final Uint8List? _bytes;
  final String? _path;
  final Object? error;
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
    if (error != null) {
      throw error!;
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
  String? lastSaveMime;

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
    lastSaveMime = mimeType;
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
    if (call.method.startsWith('Clipboard.')) {
      return null;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

Future<PasswordSeed> _seedVaultData(
  WidgetTester tester,
  TestServices test,
) async {
  late PasswordSeed seed;
  await tester.runAsync(() async {
    final v = test.services.vault;
    final github = await v.saveEntry(
      title: 'GitHub',
      username: 'octocat',
      password: 'SuperSecret123!',
      url: 'https://github.com',
      notes: 'Заметка',
      category: 'Работа',
      tags: 'dev, git',
      isFavorite: true,
    );
    final weak = await v.saveEntry(
      title: 'Weak',
      username: 'user',
      password: '123',
      url: 'https://weak.example',
      notes: 'old',
      category: 'Личное',
    );
    await v.saveEntry(
      id: weak.id,
      title: 'Weak',
      username: 'user',
      password: 'UpdatedPass123!',
      url: 'https://weak.example',
      notes: 'new',
      category: 'Личное',
    );
    final sharePayload = await v.exportEntryShare(github.id, 'SharePass123!');
    seed = PasswordSeed(github: github, weak: weak, sharePayload: sharePayload);
  });
  return seed;
}

class PasswordSeed {
  const PasswordSeed({
    required this.github,
    required this.weak,
    required this.sharePayload,
  });

  final PasswordEntry github;
  final PasswordEntry weak;
  final String sharePayload;
}

Future<void> _disposeVault(WidgetTester tester, TestServices test) async {
  test.services.vault.cancelClipboardTimer();
  await disposeTestServices(tester, test);
}

Future<void> _pumpVaultScreen(
  WidgetTester tester,
  TestServices test, {
  Size size = const Size(4000, 3600),
}) async {
  await _pumpScreen(tester, test, const PasswordsContactsScreen(), size: size);
  await _until(
    tester,
    () =>
        find.text('Аудит надёжности Vault').evaluate().isNotEmpty ||
        find.text('Хранилище паролей LAN Sync (Vault)').evaluate().isNotEmpty,
  );
  await _settle(tester);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'Vault: создание хранилища, Recovery Key и баннер подтверждения',
    (tester) async {
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: false,
      );
      try {
        await _setPin(tester, test);
        await _pumpVaultScreen(tester, test);
        expect(
          find.text('Создать хранилище и получить Recovery Key'),
          findsOneWidget,
        );
        expect(find.text('Восстановить из .lsyncvault'), findsOneWidget);
        // Восстановление из файла: reauth отменяется.
        await _tap(tester, find.text('Восстановить из .lsyncvault'));
        await _reauth(tester, confirm: false);
        expect(
          find.text('Создать хранилище и получить Recovery Key'),
          findsOneWidget,
        );

        await _tap(
          tester,
          find.text('Создать хранилище и получить Recovery Key'),
        );
        await _until(
          tester,
          () => find
              .text('Ключ восстановления Vault (Recovery Key)')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.text('Ключ восстановления Vault (Recovery Key)'),
          findsOneWidget,
        );
        expect(find.textContaining('Отпечаток ключа:'), findsOneWidget);
        // «Позже» — ключ не подтверждён, показывается баннер.
        await tester.tap(find.text('Позже'));
        await _settle(tester);
        await _until(
          tester,
          () => find
              .textContaining('Ключ восстановления не подтверждён')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.textContaining('Ключ восстановления не подтверждён'),
          findsOneWidget,
        );
        expect(find.text('Показать новый ключ'), findsOneWidget);

        // Перегенерация: отмена подтверждения, затем подтверждение.
        await _tap(tester, find.text('Показать новый ключ'));
        await _until(
          tester,
          () => find
              .text('Создать новый ключ восстановления?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Показать новый ключ'));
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
          () => find
              .text('Ключ восстановления Vault (Recovery Key)')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Я сохранил(а) ключ'));
        await _settle(tester);
        expect(find.text('Ключ восстановления подтверждён.'), findsOneWidget);
        expect(
          find.textContaining('Ключ восстановления не подтверждён'),
          findsNothing,
        );
        await _until(
          tester,
          () => find.textContaining('Записей пока нет').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Записей пока нет'), findsOneWidget);

        // Проверка Recovery Key: reauth отменяется — мастер не открывается.
        await _tap(tester, find.text('Проверить Recovery Key'));
        await _reauth(tester, confirm: false);
        expect(find.text('Проверить Recovery Key'), findsOneWidget);
      } finally {
        await _disposeVault(tester, test);
      }
    },
  );

  testWidgets('Vault: поиск, фильтры, избранное, копирование и история', (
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
      final seed = await _seedVaultData(tester, test);
      await _pumpVaultScreen(tester, test);

      expect(find.text('GitHub'), findsWidgets);
      expect(find.text('Weak'), findsWidgets);
      expect(find.text('Работа'), findsWidgets);
      expect(find.text('Личное'), findsWidgets);
      expect(find.text('#dev #git'), findsOneWidget);
      expect(find.text('octocat'), findsOneWidget);
      expect(find.text('https://github.com'), findsOneWidget);

      // Поиск.
      final search = find.byType(TextField).first;
      await tester.enterText(search, 'Git');
      await _settle(tester);
      expect(find.text('Weak'), findsNothing);
      expect(find.byTooltip('Очистить'), findsWidgets);
      await tester.enterText(search, 'zzz-no-match');
      await _settle(tester);
      expect(
        find.textContaining('Ничего не найдено по запросу'),
        findsOneWidget,
      );
      await _tap(tester, find.byTooltip('Очистить').first);
      await _settle(tester);
      expect(find.text('Weak'), findsWidgets);

      // Фильтр по категории.
      await _tap(tester, find.text('Личное').first);
      await _settle(tester);
      expect(find.text('GitHub'), findsNothing);
      expect(find.text('Weak'), findsWidgets);
      await _tap(tester, find.text('Все').first);
      await _settle(tester);
      expect(find.text('GitHub'), findsWidgets);

      // Фильтр «Избранное».
      await _tap(tester, find.text('Избранное'));
      await _settle(tester);
      expect(find.text('Weak'), findsNothing);
      expect(find.text('GitHub'), findsWidgets);
      await _tap(tester, find.text('Избранное'));
      await _settle(tester);
      expect(find.text('Weak'), findsWidgets);

      // Переключение избранного у Weak.
      final weakTile = find.ancestor(
        of: find.text('Weak').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(of: weakTile, matching: find.byTooltip('В избранное')),
      );
      await _settle(tester);
      expect(find.byTooltip('Убрать из избранного'), findsWidgets);

      // Копирование пароля: отмена reauth, затем успех.
      final copyButton = find.byTooltip(
        'Скопировать пароль (буфер очистится автоматически)',
      );
      await _tap(tester, copyButton.first);
      await _reauth(tester, confirm: false);
      expect(find.textContaining('Пароль скопирован'), findsNothing);
      await _tap(tester, copyButton.first);
      await _reauth(tester);
      await _settle(tester);
      expect(find.textContaining('Пароль скопирован'), findsOneWidget);

      // История Weak: есть старая запись, копирование и восстановление.
      final weakTile2 = find.ancestor(
        of: find.text('Weak').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(of: weakTile2, matching: find.byTooltip('Действия')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('История паролей').last);
      await _reauth(tester);
      await _until(
        tester,
        () =>
            find.textContaining('История паролей: Weak').evaluate().isNotEmpty,
      );
      expect(find.textContaining('История паролей: Weak'), findsOneWidget);
      expect(find.text('123'), findsOneWidget);
      await _tap(tester, find.byTooltip('Скопировать').first);
      await _settle(tester);
      expect(find.textContaining('Старый пароль скопирован'), findsOneWidget);
      await _tap(tester, find.byTooltip('Восстановить этот пароль').first);
      await _settle(tester);
      await _until(
        tester,
        () => find.text('Восстановить этот пароль').evaluate().isEmpty,
      );
      expect(
        find.textContaining('Пароль восстановлен из истории'),
        findsOneWidget,
      );

      // История GitHub: история появится после следующей смены пароля.
      final githubTile = find.ancestor(
        of: find.text('GitHub').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(of: githubTile, matching: find.byTooltip('Действия')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('История паролей').last);
      await _reauth(tester);
      await _until(
        tester,
        () => find
            .textContaining('Старых паролей пока нет')
            .evaluate()
            .isNotEmpty,
      );
      expect(find.textContaining('Старых паролей пока нет'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);
      expect(tester.takeException(), isNull);

      // Seed used above to ensure data seeded correctly.
      expect(seed.github.title, 'GitHub');
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Vault: редактор пароля, генератор, профили и сохранение', (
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
      await _seedVaultData(tester, test);
      await _pumpVaultScreen(tester, test);

      // Новый пароль: пустое название → ошибка.
      await _tap(tester, find.text('Добавить пароль'));
      await _until(
        tester,
        () => find.text('Новый пароль').evaluate().isNotEmpty,
      );
      expect(find.text('Новый пароль'), findsOneWidget);
      await _tap(tester, find.text('Сохранить'));
      await _settle(tester, rounds: 2);
      expect(
        find.text('Введите название (например, сайт или сервис)'),
        findsOneWidget,
      );
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      // 0 название, 1 логин, 2 пароль, 3 URL, 4 категория, 5 теги, 6 заметки.
      await tester.enterText(fields.at(0), 'MySite');
      await tester.enterText(fields.at(1), 'alice');
      await tester.enterText(fields.at(2), 'P@ssw0rd!123');
      await tester.enterText(fields.at(3), 'https://mysite.example');
      await tester.enterText(fields.at(4), 'Работа');
      await tester.enterText(fields.at(5), 'work, mail');
      await tester.enterText(fields.at(6), 'Заметка редактора');
      await _settle(tester, rounds: 2);

      // Переключатель «Избранное» и видимость пароля.
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Избранное'),
        ),
      );
      await _tap(tester, find.byTooltip('Показать').first);
      expect(find.byTooltip('Скрыть'), findsWidgets);

      // Генератор паролей: открыть, сменить длину, наборы, фразу.
      await _tap(tester, find.text('Генератор паролей'));
      expect(find.text('Скрыть генератор паролей'), findsOneWidget);
      expect(find.textContaining('Длина пароля:'), findsOneWidget);
      final slider = find.byType(Slider).first;
      await tester.drag(slider, const Offset(-150, 0));
      await tester.pump(const Duration(milliseconds: 200));
      // Отключить все наборы — включится нижний регистр.
      await _tap(tester, find.text('A-Z'));
      await _tap(tester, find.text('a-z'));
      await _tap(tester, find.text('0-9'));
      await _tap(tester, find.text('Символы !@#…'));
      await _tap(tester, find.text('Без похожих (i l 1 L o 0 O)'));
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Сгенерировать ещё'));
      await _settle(tester, rounds: 1);

      // Режим парольной фразы.
      await _tap(tester, find.text('Парольная фраза'));
      await _settle(tester, rounds: 2);
      expect(find.textContaining('Слов:'), findsOneWidget);
      expect(find.text('Заглавные'), findsOneWidget);
      await _tap(tester, find.text('Заглавные'));
      await _tap(tester, find.text('Добавить число'));
      await _tap(tester, find.text('пробел'));
      await _tap(tester, find.text('дефис'));
      final phraseSlider = find.byType(Slider).first;
      await tester.drag(phraseSlider, const Offset(120, 0));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Пароль').last);
      await _settle(tester, rounds: 2);

      // Профили: сохранить (отмена, затем имя), применить, удалить.
      await _tap(tester, find.text('Сохранить профиль'));
      await _until(
        tester,
        () => find.text('Сохранить профиль генератора').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Сохранить профиль'));
      await _until(
        tester,
        () => find.text('Сохранить профиль генератора').evaluate().isNotEmpty,
      );
      final nameField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(nameField.last, 'Профиль 1');
      await tester.tap(find.text('Сохранить').last);
      await _settle(tester);
      expect(
        find.textContaining('Профиль «Профиль 1» сохранён'),
        findsOneWidget,
      );
      final dropdown = find.byType(DropdownButton<String>);
      await _tap(tester, dropdown);
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.textContaining('Профиль 1 (').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Применить'));
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Удалить профиль'));
      await _until(
        tester,
        () => find.text('Удалить профиль генератора?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Удалить профиль'));
      await _until(
        tester,
        () => find.text('Удалить профиль генератора?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Удалить').last);
      await _settle(tester);
      expect(find.text('Профиль удалён.'), findsOneWidget);

      // Сохранение новой записи.
      await _tap(tester, find.text('Сохранить').last);
      await _settle(tester);
      expect(find.textContaining('Пароль сохранён в Vault'), findsOneWidget);
      expect(find.text('MySite'), findsWidgets);

      // Редактирование существующей записи.
      final tile = find.ancestor(
        of: find.text('GitHub').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(of: tile, matching: find.byTooltip('Действия')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('Изменить').last);
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Редактирование пароля').evaluate().isNotEmpty,
      );
      expect(find.text('Редактирование пароля'), findsOneWidget);
      final editFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(editFields.at(0)).controller?.text,
        'GitHub',
      );
      await tester.enterText(editFields.at(0), 'GitHub Updated');
      await _tap(tester, find.text('Сохранить').last);
      await _settle(tester);
      expect(find.textContaining('Запись обновлена'), findsOneWidget);
      expect(find.text('GitHub Updated'), findsWidgets);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Vault: шаринг записи, импорт кода шаринга и удаление', (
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
      final seed = await _seedVaultData(tester, test);
      await _pumpVaultScreen(tester, test);

      // Шаринг: отмена passphrase, затем успешный экспорт.
      final githubTile = find.ancestor(
        of: find.text('GitHub').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(of: githubTile, matching: find.byTooltip('Действия')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('Поделиться записью (код)').last);
      await _reauth(tester);
      await _until(
        tester,
        () => find.textContaining('Шаринг записи').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);

      await _tap(
        tester,
        find.descendant(
          of: find.ancestor(
            of: find.text('GitHub').first,
            matching: find.byType(ListTile),
          ),
          matching: find.byTooltip('Действия'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('Поделиться записью (код)').last);
      await _reauth(tester);
      await _until(
        tester,
        () => find.textContaining('Шаринг записи').evaluate().isNotEmpty,
      );
      final passField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(passField.last, 'SharePass123!');
      await tester.tap(find.text('Продолжить'));
      await _until(
        tester,
        () => find.text('Код шаринга записи Vault').evaluate().isNotEmpty,
      );
      expect(find.text('Код шаринга записи Vault'), findsOneWidget);
      expect(find.text('Копировать код'), findsOneWidget);
      expect(find.text('Копировать фразу'), findsOneWidget);
      await _tap(tester, find.text('Копировать код'));
      expect(find.textContaining('Код шаринга скопирован'), findsOneWidget);
      await _tap(tester, find.text('Копировать фразу'));
      expect(
        find.textContaining('Парольная фраза скопирована'),
        findsOneWidget,
      );
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);
      expect(find.text('Код шаринга записи Vault'), findsNothing);

      // Импорт из кода шаринга: отмена passphrase и неверный payload.
      await _tap(tester, find.text('Импорт из кода шаринга'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Импорт записи из кода шаринга').evaluate().isNotEmpty,
      );
      final shareFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(shareFields.at(0), 'not-a-valid-payload');
      await tester.enterText(shareFields.at(1), 'SharePass123!');
      await tester.tap(find.text('Импортировать'));
      await _until(
        tester,
        () =>
            find.text('Не удалось импортировать запись').evaluate().isNotEmpty,
      );
      expect(find.text('Не удалось импортировать запись'), findsOneWidget);
      await _tap(tester, find.text('Понятно').last);
      await _until(tester, () => find.text('Понятно').evaluate().isEmpty);

      // Успешный импорт реального payload.
      await _tap(tester, find.text('Импорт из кода шаринга'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Импорт записи из кода шаринга').evaluate().isNotEmpty,
      );
      final shareFields2 = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(shareFields2.at(0), seed.sharePayload);
      await tester.enterText(shareFields2.at(1), 'SharePass123!');
      await tester.tap(find.text('Импортировать'));
      await _until(
        tester,
        () => find
            .textContaining('импортирована из кода шаринга')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.textContaining('импортирована из кода шаринга'),
        findsOneWidget,
      );

      // Удаление: отмена и подтверждение.
      await _tap(
        tester,
        find.descendant(
          of: find.ancestor(
            of: find.text('Weak').first,
            matching: find.byType(ListTile),
          ),
          matching: find.byTooltip('Действия'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('Удалить').last);
      await _until(
        tester,
        () => find.text('Удалить запись?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      expect(find.text('Weak'), findsWidgets);

      await _tap(
        tester,
        find.descendant(
          of: find.ancestor(
            of: find.text('Weak').first,
            matching: find.byType(ListTile),
          ),
          matching: find.byTooltip('Действия'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text('Удалить').last);
      await _until(
        tester,
        () => find.text('Удалить запись?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Удалить').last);
      await _settle(tester);
      expect(find.text('Запись удалена.'), findsOneWidget);
      await _until(tester, () => find.text('Weak').evaluate().isEmpty);
      expect(find.text('Weak'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Vault: экспорт CSV/.lsyncvault, импорт CSV/Bitwarden и ошибки', (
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
      await _seedVaultData(tester, test);
      await _pumpVaultScreen(tester, test);

      // Экспорт CSV.
      picker.nextSaveUri = Uri.file('/tmp/passwords.csv');
      await _tap(tester, find.text('Экспорт CSV'));
      await _reauth(tester);
      await _settle(tester);
      expect(find.textContaining('CSV экспортирован'), findsOneWidget);
      expect(picker.lastSaveName, 'lan_sync_passwords.csv');
      expect(utf8.decode(picker.lastSaveBytes!), contains('GitHub'));

      // Экспорт .lsyncvault.
      picker.nextSaveUri = Uri.file('/tmp/backup.lsyncvault');
      await _tap(tester, find.text('Экспорт .lsyncvault'));
      await _reauth(tester);
      await _settle(tester);
      expect(find.textContaining('.lsyncvault экспортирован'), findsOneWidget);
      expect(picker.lastSaveName, 'lan_sync_backup.lsyncvault');

      // Импорт CSV с реальным файлом.
      final csvBytes = Uint8List.fromList(
        utf8.encode(
          'name,url,username,password,note\nCsvSite,https://csv.example,bob,CsvPass123!,n\n',
        ),
      );
      picker.nextFile = _FakePlatformFile(
        name: 'passwords.csv',
        bytes: csvBytes,
      );
      await _tap(tester, find.text('Импорт CSV'));
      await _reauth(tester);
      await _settle(tester);
      expect(
        find.textContaining('Импортировано записей из CSV: 1'),
        findsOneWidget,
      );
      expect(find.text('CsvSite'), findsWidgets);

      // Импорт CSV: ошибка парсера.
      picker.nextFile = _FakePlatformFile(
        name: 'bad.csv',
        error: StateError('read csv boom'),
      );
      await _tap(tester, find.text('Импорт CSV'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Ошибка импорта CSV').evaluate().isNotEmpty,
      );
      expect(find.text('Ошибка импорта CSV'), findsOneWidget);
      await _tap(tester, find.text('Понятно').last);

      // Импорт Bitwarden JSON.
      final bwBytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode(<String, dynamic>{
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'name': 'BitwardenSite',
                'notes': 'bw note',
                'login': <String, dynamic>{
                  'username': 'bwuser',
                  'password': 'BwPass123!',
                  'uris': <Map<String, dynamic>>[
                    <String, dynamic>{'uri': 'https://bw.example'},
                  ],
                },
              },
            ],
          }),
        ),
      );
      picker.nextFile = _FakePlatformFile(
        name: 'bitwarden.json',
        bytes: bwBytes,
      );
      await _tap(tester, find.text('Импорт Bitwarden JSON'));
      await _reauth(tester);
      await _settle(tester);
      expect(
        find.textContaining('Импортировано записей из Bitwarden: 1'),
        findsOneWidget,
      );
      expect(find.text('BitwardenSite'), findsWidgets);

      // Импорт Bitwarden JSON: повреждённый JSON.
      picker.nextFile = _FakePlatformFile(
        name: 'bad.json',
        bytes: Uint8List.fromList(utf8.encode('{oops')),
      );
      await _tap(tester, find.text('Импорт Bitwarden JSON'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Ошибка импорта Bitwarden').evaluate().isNotEmpty,
      );
      expect(find.text('Ошибка импорта Bitwarden'), findsOneWidget);
      await _tap(tester, find.text('Понятно').last);

      // Импорт 1Password .1pux: повреждённый файл → диалог ошибки.
      picker.nextFile = _FakePlatformFile(
        name: 'export.1pux',
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );
      await _tap(tester, find.text('Импорт 1Password .1pux'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Ошибка импорта 1Password').evaluate().isNotEmpty,
      );
      expect(find.text('Ошибка импорта 1Password'), findsOneWidget);
      await _tap(tester, find.text('Понятно').last);

      // Импорт KeePass .kdbx: диалог пароля/keyfile и ошибка расшифровки.
      picker.nextFile = _FakePlatformFile(
        name: 'base.kdbx',
        bytes: Uint8List.fromList(<int>[9, 8, 7, 6]),
      );
      await _tap(tester, find.text('Импорт KeePass .kdbx'));
      await _reauth(tester);
      await _until(
        tester,
        () => find.text('Пароль базы KeePass').evaluate().isNotEmpty,
      );
      expect(find.text('Пароль базы KeePass'), findsOneWidget);
      await _tap(tester, find.text('Импортировать').last);
      await _settle(tester, rounds: 2);
      expect(find.text('Введите пароль или выберите keyfile'), findsOneWidget);
      await _tap(tester, find.byTooltip('Показать пароль'));
      await _tap(tester, find.text('Выбрать keyfile (необязательно)'));
      // Keyfile: пустой файл.
      picker.nextFile = _FakePlatformFile(
        name: 'empty.key',
        bytes: Uint8List(0),
      );
      await _tap(tester, find.text('Выбрать keyfile (необязательно)'));
      await _settle(tester);
      expect(find.text('Файл keyfile пуст'), findsOneWidget);
      // Слишком большой keyfile.
      picker.nextFile = _FakePlatformFile(
        name: 'big.key',
        bytes: Uint8List(maxKdbxKeyfileBytes + 1),
        syncLength: maxKdbxKeyfileBytes + 1,
      );
      await _tap(tester, find.text('Выбрать keyfile (необязательно)'));
      await _settle(tester);
      expect(
        find.text('Файл keyfile слишком большой (максимум 1 МиБ)'),
        findsOneWidget,
      );
      // Корректный keyfile.
      picker.nextFile = _FakePlatformFile(
        name: 'good.key',
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        syncLength: 3,
      );
      await _tap(tester, find.text('Выбрать keyfile (необязательно)'));
      await _settle(tester);
      expect(find.text('good.key'), findsOneWidget);
      await _tap(tester, find.byTooltip('Убрать keyfile'));
      expect(find.text('good.key'), findsNothing);
      // Ошибка чтения keyfile.
      picker.nextFile = _FakePlatformFile(
        name: 'broken.key',
        error: StateError('read key boom'),
        syncLength: 10,
      );
      await _tap(tester, find.text('Выбрать keyfile (необязательно)'));
      await _settle(tester);
      expect(find.text('Не удалось прочитать файл keyfile'), findsOneWidget);

      final kdbxField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(kdbxField.last, 'badpass');
      await tester.tap(find.text('Импортировать').last);
      await _settle(tester);
      await _until(
        tester,
        () => find.text('Ошибка импорта KeePass').evaluate().isNotEmpty,
      );
      expect(find.text('Ошибка импорта KeePass'), findsOneWidget);
      await _tap(tester, find.text('Понятно').last);

      expect(picker.pickCalls, greaterThan(0));
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Vault: восстановление .lsyncvault (ошибки и успех)', (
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
      late String phrase;
      late String vaultContent;
      await tester.runAsync(() async {
        final v = test.services.vault;
        await v.saveEntry(
          title: 'RestoreMe',
          username: 'u',
          password: 'RestorePass123!',
        );
        phrase = (await v.regenerateRecoveryKey()).phrase;
        vaultContent = await v.exportVaultFile(deviceName: 'Test-PC');
      });
      await _pumpVaultScreen(tester, test);

      // Ошибка импорта .lsyncvault: файл повреждён → диалог ошибки.
      picker.nextFile = _FakePlatformFile(
        name: 'bad.lsyncvault',
        bytes: Uint8List.fromList(utf8.encode('{"format":"bad"}')),
      );
      await _tap(tester, find.text('Импорт .lsyncvault'));
      await _reauth(tester);
      await _until(
        tester,
        () =>
            find.text('Ключ восстановления Recovery Key').evaluate().isNotEmpty,
      );
      expect(find.text('Ключ восстановления Recovery Key'), findsOneWidget);
      await tester.enterText(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            )
            .last,
        phrase,
      );
      await tester.tap(find.text('Продолжить'));
      await _until(
        tester,
        () => find.text('Восстановление из .lsyncvault').evaluate().isNotEmpty,
      );
      expect(find.text('Восстановление из .lsyncvault'), findsOneWidget);
      expect(find.text('Объединить'), findsOneWidget);
      expect(find.text('Заменить'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      expect(find.text('Восстановление из .lsyncvault'), findsNothing);

      // Успешное объединение.
      picker.nextFile = _FakePlatformFile(
        name: 'good.lsyncvault',
        bytes: Uint8List.fromList(utf8.encode(vaultContent)),
      );
      await _tap(tester, find.text('Импорт .lsyncvault'));
      await _reauth(tester);
      await _until(
        tester,
        () =>
            find.text('Ключ восстановления Recovery Key').evaluate().isNotEmpty,
      );
      await tester.enterText(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            )
            .last,
        phrase,
      );
      await tester.tap(find.text('Продолжить'));
      await _until(
        tester,
        () => find.text('Восстановление из .lsyncvault').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Объединить'));
      await _settle(tester, rounds: 5);
      await _until(
        tester,
        () => find
            .textContaining('Хранилище объединено с .lsyncvault')
            .evaluate()
            .isNotEmpty,
        maxRounds: 120,
      );
      expect(
        find.textContaining('Хранилище объединено с .lsyncvault'),
        findsOneWidget,
      );
      expect(find.text('RestoreMe'), findsWidgets);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('Vault: аудит надёжности, HIBP-проверка и мост автозаполнения', (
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
      await _seedVaultData(tester, test);
      await tester.runAsync(
        () => test.services.vault.saveEntry(
          title: 'Short',
          username: 'short-user',
          password: '123',
        ),
      );
      await _pumpVaultScreen(tester, test);

      // Раскрыть/problems в карточке здоровья.
      expect(find.text('Аудит надёжности Vault'), findsOneWidget);
      expect(find.textContaining('Записей: 3'), findsOneWidget);
      final issuesButton = find.textContaining('Показать проблемные записи');
      expect(issuesButton, findsOneWidget);
      await _tap(tester, issuesButton);
      expect(find.text('Скрыть'), findsOneWidget);
      expect(find.text('Короткий/пустой'), findsWidgets);
      // Кнопка «Открыть» у проблемной записи → reauth → редактор.
      await _tap(tester, find.byTooltip('Открыть').first);
      await _reauth(tester, confirm: false);
      expect(find.text('Редактирование пароля'), findsNothing);

      // HIBP-проверка: в тестовой среде HTTP недоступен; проверяем, что
      // ошибка обрабатывается и показывается диалог/сообщение без падения.
      await _tap(tester, find.text('Проверить утечки'));
      await _reauth(tester);
      await _settle(tester, rounds: 6);
      final hasHibpDialog = find
          .text('Проверка утечек HIBP')
          .evaluate()
          .isNotEmpty;
      final hasHibpError = find
          .text('Ошибка проверки утечек')
          .evaluate()
          .isNotEmpty;
      expect(hasHibpDialog || hasHibpError, isTrue);
      if (hasHibpDialog) {
        expect(find.text('Закрыть'), findsWidgets);
        await tester.tap(find.text('Закрыть').last);
      } else {
        await tester.tap(find.text('Понятно').last);
      }
      await _settle(tester, rounds: 2);

      // Мост автозаполнения.
      await _tap(tester, find.text('Автозаполнение в браузере'));
      await _until(
        tester,
        () => find
            .text('Автозаполнение в браузере и мониторинг утечек')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text('Автозаполнение в браузере и мониторинг утечек'),
        findsOneWidget,
      );
      expect(find.text('Включить мост автозаполнения'), findsOneWidget);
      await _tap(tester, find.byTooltip('Показать').first);
      await _tap(tester, find.byTooltip('Скрыть').first);
      await _tap(tester, find.byTooltip('Копировать токен'));
      expect(find.text('Токен скопирован.'), findsOneWidget);
      await _tap(tester, find.byTooltip('Копировать URL и токен'));
      expect(find.text('URL и токен скопированы.'), findsOneWidget);
      await _tap(tester, find.text('Обновить токен'));
      await _settle(tester);
      expect(find.textContaining('Токен моста обновлён'), findsOneWidget);
      await _tap(tester, find.text('Фоновая проверка утечек'));
      await _settle(tester);
      await _tap(tester, find.text('Проверить сейчас'));
      await _until(
        tester,
        () =>
            find.textContaining('HIBP').evaluate().length > 1 ||
            find.textContaining('утечк').evaluate().isNotEmpty ||
            find.textContaining('Проверка').evaluate().length > 1,
      );
      await _settle(tester, rounds: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });

  testWidgets('VaultImportPreviewDialog и PasswordHealthCard: полный цикл', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _installClipboard();
      await tester.runAsync(() async {
        final v = test.services.vault;
        await v.saveEntry(
          title: 'Good',
          username: 'good-user',
          password: 'VeryStrongUniquePass!42',
        );
        await v.saveEntry(title: 'EmptyPassword', username: '', password: '');
        await v.saveEntry(
          title: 'Reused',
          username: 'reuse-user',
          password: 'ReusedPass123!',
        );
        await v.saveEntry(
          title: 'Reused',
          username: 'reuse-user-2',
          password: 'ReusedPass123!',
        );
        await v.saveEntry(title: 'Short', username: 'shorty', password: '123');
      });

      const preview = VaultImportPreview(
        total: 3,
        newCount: 1,
        duplicateCount: 2,
        items: <VaultImportPreviewItem>[
          VaultImportPreviewItem(
            title: 'New Item',
            username: 'user',
            url: 'https://new.example',
            hasPassword: true,
            hasNotes: true,
            isDuplicate: false,
          ),
          VaultImportPreviewItem(
            title: 'Dup Item',
            username: '',
            url: '',
            hasPassword: true,
            hasNotes: false,
            isDuplicate: true,
          ),
          VaultImportPreviewItem(
            title: 'NoSecrets',
            username: 'u2',
            url: '',
            hasPassword: false,
            hasNotes: false,
            isDuplicate: false,
          ),
        ],
      );
      VaultImportConflictPolicy? result;
      final emptyPreview = const VaultImportPreview(
        total: 1,
        newCount: 0,
        duplicateCount: 1,
        items: <VaultImportPreviewItem>[
          VaultImportPreviewItem(
            title: 'OnlyDup',
            username: 'u',
            url: 'https://dup.example',
            hasPassword: true,
            hasNotes: false,
            isDuplicate: true,
          ),
        ],
      );
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        testApp(
          test,
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: <Widget>[
                  ElevatedButton(
                    onPressed: () async {
                      result = await showDialog<VaultImportConflictPolicy>(
                        context: context,
                        builder: (_) => VaultImportPreviewDialog(
                          fileName: 'export.1pux',
                          preview: preview,
                        ),
                      );
                    },
                    child: const Text('open-preview'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      result = await showDialog<VaultImportConflictPolicy>(
                        context: context,
                        builder: (_) => VaultImportPreviewDialog(
                          fileName: 'empty-preview',
                          preview: emptyPreview,
                        ),
                      );
                    },
                    child: const Text('open-empty'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-preview'));
      await _settle(tester);
      expect(find.text('Предпросмотр импорта'), findsOneWidget);
      expect(find.text('export.1pux'), findsOneWidget);
      expect(find.text('New Item'), findsOneWidget);
      expect(find.text('Dup Item'), findsOneWidget);
      expect(find.text('NoSecrets'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(find.byTooltip('Есть пароль'), findsNWidgets(2));
      expect(find.byTooltip('Есть заметки'), findsOneWidget);
      expect(find.text('Дубликат'), findsOneWidget);
      expect(find.text('Новый'), findsNWidgets(2));
      final radios = find.byType(RadioListTile<VaultImportConflictPolicy>);
      await _tap(tester, radios.at(1));
      await _tap(tester, radios.at(2));
      await _tap(tester, radios.at(0));
      await tester.tap(find.text('Импортировать').last);
      await _settle(tester);
      expect(result, VaultImportConflictPolicy.skipExisting);

      await tester.tap(find.text('open-empty'));
      await _settle(tester);
      expect(
        find.text('Нет записей для применения с выбранной политикой.'),
        findsOneWidget,
      );
      expect(find.text('Импортировать'), findsOneWidget);
      await _tap(tester, radios.at(1));
      await _settle(tester, rounds: 2);
      expect(
        find.text('Нет записей для применения с выбранной политикой.'),
        findsNothing,
      );
      await tester.tap(find.text('Импортировать').last);
      await _settle(tester);
      expect(result, VaultImportConflictPolicy.replaceExisting);

      // PasswordHealthCard: проблемные записи, раскрытие и переход.
      String? openedId;
      tester.view.physicalSize = const Size(1000, 1800);
      await tester.pumpWidget(
        testApp(
          test,
          Scaffold(
            body: SingleChildScrollView(
              child: PasswordHealthCard(
                vault: test.services.vault,
                signature: 'seed',
                onOpenEntry: (id) => openedId = id,
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Аудит надёжности Vault'), findsOneWidget);
      expect(find.textContaining('Коротких/пустых'), findsOneWidget);
      expect(find.textContaining('Повторяются:'), findsOneWidget);
      await _tap(tester, find.textContaining('Показать проблемные записи'));
      expect(find.text('Скрыть'), findsOneWidget);
      await _tap(tester, find.byTooltip('Открыть').first);
      expect(openedId, isNotNull);
      await _tap(tester, find.text('Скрыть'));
      expect(find.textContaining('Показать проблемные записи'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });
}
