import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/l10n/translations_de.dart';
import 'package:lan_sync/l10n/translations_en.dart';
import 'package:lan_sync/l10n/translations_es.dart';
import 'package:lan_sync/sync/clipboard/clipboard_snippet_store.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:lan_sync/sync/device/paired_devices_service.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/expressive.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: const <Locale>[
      Locale('ru'),
      Locale('en'),
      Locale('de'),
      Locale('es'),
    ],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildLanSyncTheme(Brightness.light),
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClipboardSnippetStore (v3.2)', () {
    late AppDatabase db;
    late ClipboardSnippetStore store;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = ClipboardSnippetStore(
        db: db,
        clock: () => DateTime.utc(2026, 12, 24, 12),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'сохраняет, дедуплицирует и удаляет шаблоны без записи в журнал',
      () async {
        expect(await store.saveText('  https://example.com/path  '), isTrue);
        expect(await store.saveText('https://example.com/path'), isFalse);
        final loaded = await store.load();
        expect(loaded, hasLength(1));
        expect(loaded.single.text, 'https://example.com/path');
        expect(loaded.single.title, 'https://example.com/path');
        // Содержимое шаблонов не переносится с резервной копией настроек.
        expect(
          SettingsBackupService.portableKvKeys,
          isNot(contains(KvKeys.clipboardSnippets)),
        );
        // И не попадает в журнал синхронизации.
        expect(await db.getLogs(limit: 10), isEmpty);
        expect(await store.remove(loaded.single.id), isTrue);
        expect(await store.remove(loaded.single.id), isFalse);
        expect(await store.load(), isEmpty);
      },
    );

    test('валидирует текст и обрезает длинный заголовок', () async {
      await expectLater(
        store.saveText('   '),
        throwsA(isA<ClipboardSnippetException>()),
      );
      await expectLater(
        store.saveText('x' * (ClipboardSnippetStore.maxTextLength + 1)),
        throwsA(isA<ClipboardSnippetException>()),
      );
      await store.saveText('x' * 80);
      final loaded = await store.load();
      expect(loaded.single.title.length, ClipboardSnippetStore.maxTitleLength);
      expect(loaded.single.title.endsWith('…'), isTrue);
    });

    test('ограничивает число шаблонов и вытесняет старые', () async {
      for (var i = 0; i < ClipboardSnippetStore.maxSnippets + 2; i++) {
        expect(await store.saveText('snippet-$i'), isTrue);
      }
      final loaded = await store.load();
      expect(loaded, hasLength(ClipboardSnippetStore.maxSnippets));
      expect(
        loaded.first.text,
        'snippet-${ClipboardSnippetStore.maxSnippets + 1}',
      );
      expect(loaded.any((snippet) => snippet.text == 'snippet-0'), isFalse);
    });

    test('устойчиво разбирает повреждённый JSON и записи', () async {
      expect(ClipboardSnippetStore.decode(null), isEmpty);
      expect(ClipboardSnippetStore.decode('{bad'), isEmpty);
      expect(ClipboardSnippetStore.decode('{"a":1}'), isEmpty);
      final raw = jsonEncode(<dynamic>[
        <String, dynamic>{
          'id': 'ok',
          'title': '',
          'text': '  hello  ',
          'createdAt': 1700000000000,
        },
        <String, dynamic>{'id': '', 'text': 'skip', 'createdAt': 1700000000000},
        <String, dynamic>{'id': 'bad-time', 'text': 'skip', 'createdAt': 'no'},
        'not-a-map',
        <String, dynamic>{
          'id': 'ok',
          'text': 'dup-id',
          'createdAt': 1700000000000,
        },
      ]);
      final parsed = ClipboardSnippetStore.decode(raw);
      expect(parsed, hasLength(1));
      expect(parsed.single.title, 'hello');
      await db.setKv(KvKeys.clipboardSnippets, '{broken');
      expect(await store.load(), isEmpty);
    });
  });

  group('PairedDevicesService.parseStatusCache', () {
    test('разбирает корректный кэш и пропускает повреждённые записи', () {
      final status = DeviceStatus(
        deviceName: 'Pixel',
        platform: 'android',
        appVersion: '3.2.0',
        batteryLevel: 77,
        isCharging: true,
        freeStorageBytes: 1024 * 1024 * 512,
        timestamp: DateTime.utc(2026, 12, 24),
      );
      final raw = jsonEncode(<String, dynamic>{
        'peer-1': <String, dynamic>{
          'status': status.toJson(),
          'savedAt': 1700000000000,
        },
        'peer-2': <String, dynamic>{
          'status': <String, dynamic>{},
          'savedAt': 1700000000000,
        },
        '': <String, dynamic>{
          'status': status.toJson(),
          'savedAt': 1700000000000,
        },
        'peer-3': <String, dynamic>{
          'status': status.toJson(),
          'savedAt': 'oops',
        },
        'peer-4': 'broken',
      });
      final parsed = PairedDevicesService.parseStatusCache(raw);
      expect(parsed.keys, <String>['peer-1']);
      expect(parsed['peer-1']!.status.batteryLevel, 77);
      expect(parsed['peer-1']!.status.isCharging, isTrue);
      expect(
        parsed['peer-1']!.savedAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      expect(PairedDevicesService.parseStatusCache(null), isEmpty);
      expect(PairedDevicesService.parseStatusCache('[]'), isEmpty);
      expect(PairedDevicesService.parseStatusCache('{bad'), isEmpty);
    });
  });

  group('Expressive UI (v3.2)', () {
    testWidgets('QuickActionTile показывает подписи и вызывает onTap', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 220,
            child: QuickActionTile(
              icon: Icons.send_rounded,
              label: 'Быстрая отправка',
              subtitle: 'Приём и отправка без сопряжения',
              onTap: () => taps++,
            ),
          ),
        ),
      );
      expect(find.text('Быстрая отправка'), findsOneWidget);
      expect(find.text('Приём и отправка без сопряжения'), findsOneWidget);
      await tester.tap(find.byType(QuickActionTile));
      expect(taps, 1);
    });

    testWidgets('SyncGauge показывает процент и иконку', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const SyncGauge(value: 0.42, icon: Icons.sync_rounded, active: true),
        ),
      );
      expect(find.text('42%'), findsOneWidget);
      expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('ExpressiveSurface и бренд-знак рендерятся', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const SizedBox(
            width: 420,
            child: ExpressiveSurface(
              child: Row(
                children: <Widget>[
                  LanSyncBrandMark(),
                  SizedBox(width: 12),
                  Expanded(child: Text('LAN Sync')),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text('LAN Sync'), findsOneWidget);
      expect(find.byIcon(Icons.sync_lock_rounded), findsOneWidget);
    });
  });

  group('Локализация v3.2', () {
    const keys = <String>[
      'Отправить файлы',
      'Быстрые действия',
      'Все инструменты',
      'Сохранённые шаблоны',
      'Последние события',
      'Предпросмотр оформления',
      'Шаблон сохранён — он доступен для быстрой отправки.',
      'Введите текст для шаблона',
      'Добавьте ПК или смартфон по QR-коду в «Мои устройства» — статус, батарея и свободное место появятся здесь.',
    ];

    test('новые строки переведены на en/de/es', () {
      for (final key in keys) {
        expect(translationsRuToEn[key], isNotNull, reason: 'en: $key');
        expect(translationsRuToDe[key], isNotNull, reason: 'de: $key');
        expect(translationsRuToEs[key], isNotNull, reason: 'es: $key');
      }
      for (final map in <Map<String, String>>[
        dynamicTranslationsRuToEn,
        dynamicTranslationsRuToDe,
        dynamicTranslationsRuToEs,
      ]) {
        expect(map.containsKey('До завершения: '), isTrue);
      }
    });
  });
}
