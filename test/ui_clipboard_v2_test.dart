import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/dashboard/dashboard_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

const String _onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

Future<void> _pumpDashboard(
  WidgetTester tester,
  TestServices test, {
  Future<String?> Function()? pickImage,
  Future<List<String>> Function()? pickFiles,
  Size physicalSize = const Size(1080, 2400),
  double devicePixelRatio = 2.625,
}) async {
  tester.view.physicalSize = physicalSize;
  tester.view.devicePixelRatio = devicePixelRatio;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(
        body: SafeArea(
          child: DashboardScreen(
            pickClipboardImage: pickImage,
            pickClipboardFiles: pickFiles,
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull);
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      350,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 150,
    );
  }
  final elements = finder.evaluate();
  if (elements.isNotEmpty) {
    await Scrollable.ensureVisible(elements.first, alignment: 0.5);
  }
  await tester.pump(const Duration(milliseconds: 150));
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await _scrollTo(tester, finder);
  await tester.tap(finder.first);
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _expectSnackText(WidgetTester tester, String fragment) async {
  final finder = find.textContaining(fragment);
  for (var i = 0; i < 80; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isNotEmpty) {
      break;
    }
  }
  expect(finder, findsOneWidget);
}

Future<void> _disposeAll(WidgetTester tester, TestServices test) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
  await tester.runAsync(() => test.services.clipboard.dispose());
  await tester.runAsync(test.dispose);
}

void main() {
  testWidgets(
    'LAN Clipboard: вкладки Текст/Изображение/Файлы и пустая история',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await _pumpDashboard(tester, test);
        await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));
        expect(find.byTooltip('Отправка текста и ссылок'), findsOneWidget);
        expect(find.byTooltip('Отправка изображений'), findsOneWidget);
        expect(find.byTooltip('Отправка файлов'), findsOneWidget);
        expect(find.text('Отправить текст'), findsOneWidget);

        await _tapVisible(
          tester,
          find.widgetWithText(ChoiceChip, 'Изображение'),
        );
        expect(find.text('Выбрать изображение'), findsOneWidget);
        expect(find.text('Отправить изображение'), findsOneWidget);
        expect(find.textContaining('Изображение не выбрано'), findsOneWidget);

        await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Файлы'));
        expect(find.text('Выбрать файлы'), findsOneWidget);
        expect(find.text('Отправить файлы'), findsOneWidget);
        expect(find.textContaining('Файлы не выбраны'), findsOneWidget);

        await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Текст'));
        expect(find.text('Отправить текст'), findsOneWidget);
        expect(find.text('Сохранить шаблон'), findsOneWidget);

        await _scrollTo(tester, find.text('История LAN Clipboard'));
        expect(find.textContaining('История пуста'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeAll(tester, test);
      }
    },
  );

  testWidgets(
    'LAN Clipboard: вставка изображения из буфера, превью и ошибка отправки',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        late String imagePath;
        await tester.runAsync(() async {
          final file = File(p.join(test.tempDir.path, 'photo.png'));
          await file.writeAsBytes(base64Decode(_onePixelPngBase64));
          imagePath = file.path;
          await test.clipboardPort.writeImage(imagePath, 'image/png');
        });
        await _pumpDashboard(tester, test);
        await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));
        await _tapVisible(
          tester,
          find.widgetWithText(ChoiceChip, 'Изображение'),
        );
        await _tapVisible(tester, find.text('Вставить из буфера'));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('photo.png'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is Image && widget.image is FileImage,
          ),
          findsOneWidget,
        );

        await _tapVisible(tester, find.text('Отправить изображение'));
        await _expectSnackText(tester, 'Нет активного защищённого соединения');
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeAll(tester, test);
      }
    },
  );

  testWidgets(
    'LAN Clipboard: выбор файлов, список с размерами, удаление и ошибка отправки',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        late List<String> pickedPaths;
        await tester.runAsync(() async {
          final first = File(p.join(test.tempDir.path, 'report.txt'));
          await first.writeAsString('hello');
          final second = File(p.join(test.tempDir.path, 'data.bin'));
          await second.writeAsBytes(List<int>.filled(10, 7));
          pickedPaths = <String>[first.path, second.path];
        });
        await _pumpDashboard(tester, test, pickFiles: () async => pickedPaths);
        await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));
        await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Файлы'));
        await _tapVisible(tester, find.text('Выбрать файлы'));
        await tester.pump(const Duration(milliseconds: 250));
        await _scrollTo(tester, find.text('report.txt'));
        expect(find.text('data.bin'), findsOneWidget);
        expect(find.text('5 Б'), findsOneWidget);
        expect(find.text('10 Б'), findsOneWidget);
        expect(find.byTooltip('Убрать файл'), findsNWidgets(2));

        await _tapVisible(tester, find.byTooltip('Убрать файл'));
        expect(find.text('report.txt'), findsNothing);
        expect(find.text('data.bin'), findsOneWidget);

        await _tapVisible(tester, find.text('Отправить файлы'));
        await _expectSnackText(tester, 'Нет активного защищённого соединения');
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeAll(tester, test);
      }
    },
  );

  testWidgets(
    'LAN Clipboard: opt-in переключатели приёма и автоотправки файлов',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await _pumpDashboard(tester, test);
        await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));
        await tester.runAsync(() async {
          expect(
            await test.services.clipboard.isAutoReceiveFilesEnabled(),
            isFalse,
          );
          expect(
            await test.services.clipboard.isAutoSendFilesEnabled(),
            isFalse,
          );
        });
        await _tapVisible(
          tester,
          find.text('Принимать изображения и файлы в буфер обмена'),
        );
        await tester.runAsync(() async {
          expect(
            await test.services.clipboard.isAutoReceiveFilesEnabled(),
            isTrue,
          );
        });

        await _tapVisible(
          tester,
          find.text('Автоматически отправлять копируемые изображения и файлы'),
        );
        await tester.runAsync(() async {
          expect(
            await test.services.clipboard.isAutoSendFilesEnabled(),
            isTrue,
          );
        });
        await _scrollTo(tester, find.text('Пауза автоотправки буфера'));
        expect(find.text('Пауза автоотправки буфера'), findsOneWidget);
        expect(
          find.text('Автоматически принимать входящий текст в буфер обмена'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeAll(tester, test);
      }
    },
  );

  testWidgets(
    'LAN Clipboard: история отображает kind/имя/размер и маскирует секреты',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.runAsync(() async {
          final clipboard = test.services.clipboard;
          await clipboard.setAutoReceiveFilesEnabled(true);
          final image = File(p.join(test.tempDir.path, 'photo.png'));
          final imageBytes = base64Decode(_onePixelPngBase64);
          await image.writeAsBytes(imageBytes);
          await clipboard.handleIncomingFile(
            null,
            filePath: image.path,
            kind: 'image',
            fileName: 'photo.png',
            mime: 'image/png',
            size: imageBytes.length,
          );
          final doc = File(p.join(test.tempDir.path, 'doc.pdf'));
          await doc.writeAsBytes(<int>[1, 2, 3, 4, 5]);
          await clipboard.handleIncomingFile(
            null,
            filePath: doc.path,
            kind: 'file',
            fileName: 'doc.pdf',
            mime: 'application/pdf',
            size: 5,
          );
          await clipboard.handleIncomingPush(null, <String, dynamic>{
            'text': 'password: VerySecret123',
            'autoClearSeconds': 30,
          });
          await clipboard.handleIncomingPush(null, <String, dynamic>{
            'text': 'Обычный текст для истории',
            'autoClearSeconds': 30,
          });
        });
        await _pumpDashboard(tester, test);
        await _scrollTo(tester, find.text('История LAN Clipboard'));
        await _scrollTo(tester, find.text('Обычный текст для истории'));
        expect(find.text('Обычный текст для истории'), findsOneWidget);
        expect(find.text('photo.png'), findsOneWidget);
        expect(find.textContaining('Изображение ·'), findsOneWidget);
        expect(find.text('doc.pdf'), findsOneWidget);
        expect(find.textContaining('Файлы ·'), findsOneWidget);
        expect(
          find.text('Содержимое скрыто (похоже на секрет)'),
          findsOneWidget,
        );
        expect(find.textContaining('VerySecret123'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeAll(tester, test);
      }
    },
  );

  testWidgets('LAN Clipboard: узкий экран 320×720 без overflow', (
    tester,
  ) async {
    final test = await createTestServices(tester, isAndroid: true);
    try {
      late String imagePath;
      late List<String> pickedPaths;
      await tester.runAsync(() async {
        final image = File(p.join(test.tempDir.path, 'narrow_image_name.png'));
        await image.writeAsBytes(base64Decode(_onePixelPngBase64));
        imagePath = image.path;
        final doc = File(
          p.join(
            test.tempDir.path,
            'very_long_clipboard_file_name_for_narrow_layout_check.bin',
          ),
        );
        await doc.writeAsBytes(List<int>.filled(2048, 1));
        pickedPaths = <String>[doc.path];
        await test.clipboardPort.writeImage(imagePath, 'image/png');
      });
      await _pumpDashboard(
        tester,
        test,
        physicalSize: const Size(320, 720),
        devicePixelRatio: 1.0,
        pickImage: () async => imagePath,
        pickFiles: () async => pickedPaths,
      );
      await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));

      await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Текст'));
      expect(tester.takeException(), isNull);

      await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Изображение'));
      await _tapVisible(tester, find.text('Выбрать изображение'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('narrow_image_name.png'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _tapVisible(tester, find.widgetWithText(ChoiceChip, 'Файлы'));
      await _tapVisible(tester, find.text('Выбрать файлы'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.textContaining('very_long_clipboard_file_name'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await _scrollTo(
        tester,
        find.text('Автоматически отправлять копируемые изображения и файлы'),
      );
      expect(tester.takeException(), isNull);
      await _scrollTo(tester, find.text('История LAN Clipboard'));
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeAll(tester, test);
    }
  });

  testWidgets('LAN Clipboard: текстовая регрессия поля и пустой отправки', (
    tester,
  ) async {
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await _pumpDashboard(tester, test);
      await _scrollTo(tester, find.text('LAN Clipboard — общий буфер'));
      await _tapVisible(tester, find.text('Отправить текст'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.text('Введите текст или ссылку для отправки'),
        findsOneWidget,
      );
      final field = find.byType(TextField).first;
      await _scrollTo(tester, field);
      await tester.enterText(field, 'привет');
      await _tapVisible(tester, find.text('Отправить текст'));
      await _expectSnackText(tester, 'Нет активного защищённого соединения');
      expect(tester.takeException(), isNull);
    } finally {
      await _disposeAll(tester, test);
    }
  });
}
