import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';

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
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  if (settle) {
    await _settle(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _installPlatform() async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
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
  Object? error;
  int pickCalls = 0;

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
}

_FakePicker _installPicker() {
  final old = FilePickerPlatform.instance;
  final picker = _FakePicker();
  FilePickerPlatform.instance = picker;
  addTearDown(() => FilePickerPlatform.instance = old);
  return picker;
}

Future<void> _disposeVault(WidgetTester tester, TestServices test) async {
  test.services.vault.cancelClipboardTimer();
  await disposeTestServices(tester, test);
  await tester.runAsync(test.services.engine.dispose);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('Contacts: список, добавление/редактирование, импорт и restore', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
      seedVault: true,
    );
    try {
      await _installPlatform();
      final picker = _installPicker();
      await tester.runAsync(() => test.services.auth.setPin('1234'));
      const pngBase64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('v6_contacts_');
        final db = test.services.db;
        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c1',
            displayName: const Value('Алиса Иванова'),
            firstName: const Value('Алиса'),
            lastName: const Value('Иванова'),
            phonesJson: const Value('["+79991234567"]'),
            emailsJson: const Value('["alice@example.com"]'),
            company: const Value('ACME'),
            address: const Value('ул. Ленина, 1'),
            birthday: const Value('1990-05-01'),
            website: const Value('https://alice.example'),
            groupsJson: const Value('["Семья","Работа"]'),
            photoBase64: const Value(pngBase64),
            notes: const Value('заметка'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c2',
            displayName: const Value(''),
            photoBase64: const Value('!!!invalid-base64'),
            updatedAt: DateTime.utc(2026, 12, 25),
          ),
        );
        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c3',
            displayName: const Value('Один'),
            updatedAt: DateTime.utc(2026, 12, 24),
          ),
        );
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });
      tester.view.physicalSize = const Size(3000, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        testApp(
          test,
          const Scaffold(body: SafeArea(child: PasswordsContactsScreen())),
        ),
      );
      await _settle(tester);
      await _tap(tester, find.byType(Tab).at(4));
      await _until(
        tester,
        () => find.text('Алиса Иванова').evaluate().isNotEmpty,
      );
      expect(find.text('Алиса Иванова'), findsOneWidget);
      expect(
        find.textContaining('+79991234567 · alice@example.com'),
        findsOneWidget,
      );
      expect(find.textContaining('ACME'), findsOneWidget);
      expect(find.textContaining('День рождения: 1990-05-01'), findsOneWidget);
      expect(find.textContaining('Группы: Семья, Работа'), findsOneWidget);
      expect(find.text('Без имени'), findsOneWidget);
      expect(find.text('Один'), findsOneWidget);
      expect(find.textContaining('3 контактов'), findsOneWidget);
      await _tap(tester, find.text('Обновить'));
      await _settle(tester);

      // Добавление контакта: валидация, фото (ошибка/успех), сохранение.
      await _tap(tester, find.text('Добавить контакт'));
      await _until(
        tester,
        () => find.text('Новый контакт').evaluate().isNotEmpty,
      );
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _settle(tester, rounds: 2);
      expect(find.text('Введите имя или название контакта'), findsOneWidget);
      var fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Боб');
      await tester.enterText(fields.at(1), 'Боб');
      await tester.enterText(fields.at(2), 'Смит');
      await tester.enterText(fields.at(3), '123, 456');
      await tester.enterText(fields.at(4), 'b@e.com; c@e.com');
      await tester.enterText(fields.at(5), 'ACME2');
      await tester.enterText(fields.at(6), 'Улица 2');
      await tester.enterText(fields.at(7), '2000-01-01');
      await tester.enterText(fields.at(8), 'Друзья');
      await tester.enterText(fields.at(9), 'https://bob.example');
      await tester.enterText(fields.at(10), 'note');
      picker.nextFile = null;
      await _tap(tester, find.text('Выбрать фото'));
      await _settle(tester, rounds: 2);
      picker.nextFile = _FakePlatformFile(
        name: 'empty.png',
        bytes: Uint8List(0),
      );
      await _tap(tester, find.text('Выбрать фото'));
      await _settle(tester, rounds: 2);
      picker.nextFile = _FakePlatformFile(
        name: 'big.png',
        bytes: Uint8List(512 * 1024 + 1),
        syncLength: 512 * 1024 + 1,
      );
      await _tap(tester, find.text('Выбрать фото'));
      await _settle(tester, rounds: 2);
      expect(
        find.text('Фото слишком большое (максимум 512 КБ)'),
        findsOneWidget,
      );
      picker.error = StateError('photo boom');
      await _tap(tester, find.text('Выбрать фото'));
      await _settle(tester, rounds: 2);
      expect(find.textContaining('Не удалось загрузить фото'), findsOneWidget);
      picker.error = null;
      late String photoPath;
      await tester.runAsync(() async {
        final f = File('${tempDir.path}/photo.png');
        await f.writeAsBytes(base64Decode(pngBase64), flush: true);
        photoPath = f.path;
      });
      picker.nextFile = _FakePlatformFile(
        name: 'photo.png',
        path: photoPath,
        bytes: base64Decode(pngBase64),
      );
      await _tap(tester, find.text('Выбрать фото'));
      await _settle(tester, rounds: 3);
      expect(find.text('Удалить фото'), findsOneWidget);
      await _tap(tester, find.text('Удалить фото'));
      expect(find.text('Удалить фото'), findsNothing);
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _until(
        tester,
        () => find.textContaining('Контакт добавлен').evaluate().isNotEmpty,
      );
      await _settle(tester);
      expect(find.textContaining('Контакт добавлен'), findsOneWidget);

      // Редактирование.
      await _tap(tester, find.byTooltip('Изменить').first);
      await _until(
        tester,
        () => find.text('Редактирование контакта').evaluate().isNotEmpty,
      );
      fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Боб Изменённый');
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _until(
        tester,
        () => find.textContaining('Контакт обновлён').evaluate().isNotEmpty,
      );
      await _settle(tester);
      expect(find.textContaining('Контакт обновлён'), findsOneWidget);

      // Удаление: отмена и подтверждение.
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить контакт?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.byTooltip('Удалить').first);
      await _until(
        tester,
        () => find.text('Удалить контакт?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Удалить').last);
      await _until(
        tester,
        () => find.textContaining('Контакт удалён').evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Контакт удалён'), findsOneWidget);

      // Импорт vCard: отмена файла и ошибка чтения.
      picker.nextFile = null;
      await _tap(tester, find.text('Импорт .vcf'));
      await _settle(tester, rounds: 2);
      picker.nextFile = _FakePlatformFile(
        name: 'bad.vcf',
        error: StateError('vcf boom'),
      );
      await _tap(tester, find.text('Импорт .vcf'));
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось импортировать .vcf'),
        findsOneWidget,
      );

      // Восстановление из бэкапа: отмена и попытка без корневой папки.
      await _tap(tester, find.text('Восстановить из .vcf'));
      await _until(
        tester,
        () => find
            .text('Восстановить контакты из contacts_backup.vcf?')
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Восстановить из .vcf'));
      await _until(
        tester,
        () => find
            .text('Восстановить контакты из contacts_backup.vcf?')
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.text('Восстановить').last);
      await _settle(tester, rounds: 4);
      expect(picker.pickCalls, greaterThan(0));
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeVault(tester, test);
    }
  });
}
