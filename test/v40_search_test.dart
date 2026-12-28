import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/search/fuzzy_matcher.dart';
import 'package:lan_sync/core/search/global_search_service.dart';
import 'package:material_ui/material_ui.dart' as material show Text;
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/search/command_palette.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/theme_studio_dialog.dart';

import 'helpers/test_services.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  int attempts = 60,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 120));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('FuzzyMatcher', () {
    const matcher = FuzzyMatcher();

    test('пустой запрос и несовпадение дают null / 0', () {
      expect(matcher.match('', 'report.txt'), isNull);
      expect(matcher.match('   ', 'report.txt'), isNull);
      expect(matcher.score('', 'report.txt'), 0);
      expect(matcher.match('xyz', 'report.txt'), isNull);
      expect(matcher.score('xyz', 'report.txt'), 0);
      expect(matcher.matches('zzzz', 'report.txt'), isFalse);
      expect(matcher.match('очень длинный запрос', 'short'), isNull);
    });

    test('регистр, ё→е, диакритика и trim нормализуются', () {
      final exact = matcher.match('  REPORT  ', 'Report');
      expect(exact, isNotNull);
      expect(exact!.isExact, isTrue);
      expect(exact.score, greaterThanOrEqualTo(1000));

      final yo = matcher.match('ежик', 'Ёжик');
      expect(yo, isNotNull);
      expect(yo!.isExact, isTrue);

      final cafe = matcher.match('cafe', 'Café');
      expect(cafe, isNotNull);
      expect(cafe!.isExact, isTrue);

      expect(matcher.match('github', 'GitHub repo'), isNotNull);
    });

    test('подпоследовательность, бонусы за начало слова и подряд идущие', () {
      final fuzzy = matcher.match('qurtrly', 'quarterly-report.pdf');
      expect(fuzzy, isNotNull);
      expect(fuzzy!.isExact, isFalse);
      expect(fuzzy.isSubstring, isFalse);
      expect(fuzzy.score, greaterThan(0));
      expect(fuzzy.matchedIndices, isNotEmpty);
      expect(
        fuzzy.matchedIndices,
        orderedEquals(List<int>.of(fuzzy.matchedIndices)..sort()),
      );
      expect(fuzzy.matchedIndices.every((i) => i >= 0 && i < 14), isTrue);

      // Точное совпадение лучше префикса, префикс лучше подстроки/подпоследовательности.
      final exact = matcher.match('report', 'report')!;
      final prefix = matcher.match('report', 'report-2026.pdf')!;
      final substring = matcher.match('report', 'other-report.pdf')!;
      final subsequence = matcher.match('report', 'r-e-p-o-r-t.txt')!;
      expect(exact.score, greaterThan(prefix.score));
      expect(prefix.score, greaterThan(substring.score));
      expect(substring.score, greaterThan(subsequence.score));

      // Совпадение в начале слова ценнее совпадения в середине слова.
      final wordStart = matcher.match('port', 're-port.txt')!;
      final middle = matcher.match('port', 'report.txt')!;
      expect(wordStart.score, greaterThan(middle.score));
    });

    test(
      'caseSensitive учитывает регистр, matchedIndices пригодны для подсветки',
      () {
        const sensitive = FuzzyMatcher(caseSensitive: true);
        expect(sensitive.match('report', 'Report'), isNull);
        expect(sensitive.match('Report', 'Report'), isNotNull);

        final match = matcher.match('qurtrly', 'quarterly');
        expect(match, isNotNull);
        expect(match!.matchedIndices.length, 'qurtrly'.length);
        final restored = match.matchedIndices
            .map((index) => 'quarterly'[index])
            .join();
        expect(restored.toLowerCase(), 'qurtrly');
      },
    );
  });

  group('GlobalSearchResults (совместимость модели)', () {
    test('новые группы учитываются в isEmpty/totalCount, старый конструктор работает', () {
      const empty = GlobalSearchResults();
      expect(empty.isEmpty, isTrue);
      expect(empty.totalCount, 0);
      expect(empty.rules, isEmpty);
      expect(empty.settings, isEmpty);
      expect(empty.attachments, isEmpty);

      const withRules = GlobalSearchResults(
        rules: <GlobalSearchRuleHit>[
          GlobalSearchRuleHit(
            id: 'r1',
            name: 'Night',
            type: 'schedule',
            action: 'pause',
          ),
        ],
      );
      expect(withRules.isEmpty, isFalse);
      expect(withRules.totalCount, 1);

      const withSettings = GlobalSearchResults(
        settings: <GlobalSearchSettingHit>[
          GlobalSearchSettingHit(
            section: 'relay',
            title: 'Relay',
            subtitle: 'Remote',
          ),
        ],
      );
      expect(withSettings.totalCount, 1);
      expect(withSettings.isEmpty, isFalse);

      final withAttachments = GlobalSearchResults(
        attachments: <GlobalSearchAttachmentHit>[
          GlobalSearchAttachmentHit(
            id: 'm1',
            name: 'photo.jpg',
            kind: 'image',
            senderName: 'Alice',
            sentAt: DateTime.utc(2026, 1, 1),
          ),
        ],
      );
      expect(withAttachments.totalCount, 1);
    });
  });

  group('GlobalSearchService: правила, настройки, вложения и fuzzy', () {
    Future<AppDatabase> openDb() async => AppDatabase(NativeDatabase.memory());

    test('правила автоматизации: имя, сообщение, тип, действие; секреты не индексируются', () async {
      final db = await openDb();
      try {
        const rule = AutomationRule(
          id: 'r1',
          name: 'Night sync',
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.notify,
          message: 'Pause uploads at night',
        );
        final json = rule.toJson()
          ..['webhookUrl'] = 'https://secret.example/hook?token=TOPSECRET'
          ..['scriptPath'] = 'C:/private/secret-script.ps1';
        await db.setKv(
          KvKeys.automationRules,
          jsonEncode(<Map<String, dynamic>>[json]),
        );
        final service = GlobalSearchService(db: db, perGroupLimit: 20);

        final byName = await service.search('night');
        expect(byName.rules.map((hit) => hit.id), <String>['r1']);
        final hit = byName.rules.single;
        expect(hit.name, 'Night sync');
        expect(hit.type, 'schedule');
        expect(hit.action, 'notify');
        expect(hit.typeLabel, isNotEmpty);
        expect(hit.actionLabel, isNotEmpty);

        final byMessage = await service.search('uploads');
        expect(byMessage.rules.map((item) => item.id), <String>['r1']);

        final byAction = await service.search('notify');
        expect(byAction.rules.map((item) => item.id), <String>['r1']);

        final byTypeLabel = await service.search('расписание');
        expect(byTypeLabel.rules.map((item) => item.id), <String>['r1']);

        // Секреты правила не участвуют в поиске.
        expect((await service.search('TOPSECRET')).rules, isEmpty);
        expect((await service.search('secret-script')).rules, isEmpty);
      } finally {
        await db.close();
      }
    });

    test('настройки: Vault, резервные копии, Relay, тема, правила', () async {
      final db = await openDb();
      try {
        final service = GlobalSearchService(db: db, perGroupLimit: 20);

        final vault = await service.search('Vault');
        expect(
          vault.settings.any(
            (hit) => hit.title.toLowerCase().contains('vault'),
          ),
          isTrue,
        );

        final backups = await service.search('резервные копии');
        expect(
          backups.settings.any((hit) => hit.section == 'reliability'),
          isTrue,
        );

        final relay = await service.search('relay');
        expect(relay.settings.any((hit) => hit.section == 'relay'), isTrue);

        final theme = await service.search('тема');
        expect(
          theme.settings.any(
            (hit) =>
                hit.section == 'themeStudio' || hit.section == 'appearance',
          ),
          isTrue,
        );

        final rules = await service.search('правила');
        expect(
          rules.settings.any((hit) => hit.section == 'automation'),
          isTrue,
        );

        // Fuzzy-поиск по настройкам: подпоследовательность без подстроки.
        final fuzzy = await service.search('rely');
        expect(fuzzy.settings.any((hit) => hit.section == 'relay'), isTrue);
      } finally {
        await db.close();
      }
    });

    test('вложения чата: имя и kind, группы totalCount/isEmpty', () async {
      final db = await openDb();
      try {
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm1',
            body: '',
            senderName: const Value('Alice'),
            attachmentName: const Value('birthday-photo.jpg'),
            kind: const Value('image'),
            attachmentSize: const Value(2048),
            sentAt: DateTime.utc(2026, 2, 1),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm2',
            body: '',
            senderName: const Value('Bob'),
            attachmentName: const Value('voice-note.ogg'),
            kind: const Value('voice'),
            sentAt: DateTime.utc(2026, 2, 2),
          ),
        );

        final service = GlobalSearchService(db: db, perGroupLimit: 10);
        final byName = await service.search('birthday');
        expect(byName.attachments, hasLength(1));
        final attachment = byName.attachments.single;
        expect(attachment.id, 'm1');
        expect(attachment.name, 'birthday-photo.jpg');
        expect(attachment.kind, 'image');
        expect(attachment.senderName, 'Alice');
        expect(attachment.sizeBytes, 2048);
        expect(byName.isEmpty, isFalse);
        expect(byName.totalCount, greaterThanOrEqualTo(1));

        final byKind = await service.search('voice');
        expect(byKind.attachments.map((hit) => hit.id), <String>['m2']);
        expect(byKind.attachments.single.kind, 'voice');

        final byKindLabel = await service.search('голосовое');
        expect(byKindLabel.attachments.map((hit) => hit.id), <String>['m2']);
      } finally {
        await db.close();
      }
    });

    test(
      'fuzzy-поиск по файлам находит опечатки и не обгоняет точные совпадения',
      () async {
        final db = await openDb();
        try {
          await db.upsertIndexEntry(
            relativePath: 'docs/quarterly-report.pdf',
            absolutePath: 'C:/sync/docs/quarterly-report.pdf',
            category: FileCategory.documents.name,
            size: 100,
            modifiedAt: DateTime.utc(2026, 1, 1),
            sha256: 'sha1',
          );
          await db.upsertIndexEntry(
            relativePath: 'report.pdf',
            absolutePath: 'C:/sync/report.pdf',
            category: FileCategory.documents.name,
            size: 100,
            modifiedAt: DateTime.utc(2026, 1, 1),
            sha256: 'sha2',
          );
          await db.upsertIndexEntry(
            relativePath: 'r-e-p-o-r-t.txt',
            absolutePath: 'C:/sync/r-e-p-o-r-t.txt',
            category: FileCategory.documents.name,
            size: 100,
            modifiedAt: DateTime.utc(2026, 1, 2),
            sha256: 'sha3',
          );

          final service = GlobalSearchService(db: db, perGroupLimit: 10);

          final fuzzy = await service.search('qurtrly');
          expect(
            fuzzy.files.map((hit) => hit.relativePath),
            contains('docs/quarterly-report.pdf'),
          );

          final ranked = await service.search('report');
          expect(ranked.files, isNotEmpty);
          expect(ranked.files.first.relativePath, 'report.pdf');
          final fuzzyIndex = ranked.files.indexWhere(
            (hit) => hit.relativePath == 'r-e-p-o-r-t.txt',
          );
          expect(fuzzyIndex, greaterThanOrEqualTo(0));
        } finally {
          await db.close();
        }
      },
    );

    test('10k записей: поиск укладывается в разумное время', () async {
      final db = await openDb();
      try {
        final now = DateTime.utc(2026, 1, 1);
        final entries = <FileIndexCompanion>[
          for (var i = 0; i < 10000; i++)
            FileIndexCompanion.insert(
              relativePath: 'docs/2026/file-$i-report.txt',
              absolutePath: 'C:/sync/docs/2026/file-$i-report.txt',
              category: FileCategory.documents.name,
              size: Value(i),
              modifiedAt: now,
              sha256: Value('sha-$i'),
              syncState: const Value('synced'),
            ),
          FileIndexCompanion.insert(
            relativePath: 'archive/quarterly-report-2026.pdf',
            absolutePath: 'C:/sync/archive/quarterly-report-2026.pdf',
            category: FileCategory.documents.name,
            size: const Value(42),
            modifiedAt: now,
            sha256: const Value('sha-q'),
            syncState: const Value('synced'),
          ),
        ];
        await db.batch((batch) {
          batch.insertAll(db.fileIndex, entries);
        });

        final service = GlobalSearchService(db: db, perGroupLimit: 10);

        final fuzzyWatch = Stopwatch()..start();
        final fuzzy = await service.search('qurtrly');
        fuzzyWatch.stop();
        expect(
          fuzzy.files.map((hit) => hit.relativePath),
          contains('archive/quarterly-report-2026.pdf'),
        );
        expect(
          fuzzyWatch.elapsedMilliseconds,
          lessThan(3000),
          reason:
              'fuzzy по 10k записей занял ${fuzzyWatch.elapsedMilliseconds} мс',
        );

        final exactWatch = Stopwatch()..start();
        final exact = await service.search('report');
        exactWatch.stop();
        expect(exact.files, hasLength(10));
        expect(
          exactWatch.elapsedMilliseconds,
          lessThan(3000),
          reason:
              'подстрочный поиск по 10k записей занял ${exactWatch.elapsedMilliseconds} мс',
        );
      } finally {
        await db.close();
      }
    });

    test('пустой запрос не обращается к БД и новые группы пусты', () async {
      final db = await openDb();
      try {
        await db.setKv(
          KvKeys.automationRules,
          jsonEncode(<Map<String, dynamic>>[
            const AutomationRule(
              id: 'r1',
              name: 'Rule',
              type: AutomationRuleType.cron,
              action: AutomationRuleAction.syncNow,
            ).toJson(),
          ]),
        );
        final result = await GlobalSearchService(db: db).search('   ');
        expect(result.isEmpty, isTrue);
        expect(result.rules, isEmpty);
        expect(result.settings, isEmpty);
        expect(result.attachments, isEmpty);
      } finally {
        await db.close();
      }
    });
  });

  group('CommandPaletteDialog: фильтры, клавиатура, действия', () {
    testWidgets('открытие, фильтры категорий, fuzzy и выбор действия', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(
        tester,
        isAndroid: true,
        seedVault: true,
      );
      try {
        final db = test.services.db;
        await tester.runAsync(() async {
          await test.services.vault.saveEntry(
            title: 'GitHub',
            username: 'octocat',
            password: 'SuperSecret123!',
            url: 'https://github.com',
            notes: 'Note',
          );
          await db.upsertIndexEntry(
            relativePath: 'photos/photo.jpg',
            absolutePath: '/tmp/photos/photo.jpg',
            category: FileCategory.photos.name,
            size: 1024,
            modifiedAt: DateTime.utc(2026, 12, 26),
            sha256: 'abc',
          );
          await db.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'm1',
              peerId: const Value('peer-1'),
              senderName: const Value('Pixel'),
              body: 'Привет из чата',
              sentAt: DateTime.utc(2026, 12, 26, 12),
            ),
          );
          await db.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'm2',
              peerId: const Value('peer-1'),
              senderName: const Value('Pixel'),
              body: '',
              attachmentName: const Value('birthday-photo.jpg'),
              kind: const Value('image'),
              sentAt: DateTime.utc(2026, 12, 26, 13),
            ),
          );
          await db.setKv(
            KvKeys.automationRules,
            jsonEncode(<Map<String, dynamic>>[
              const AutomationRule(
                id: 'r1',
                name: 'Night sync',
                type: AutomationRuleType.schedule,
                action: AutomationRuleAction.notify,
                message: 'Pause uploads at night',
              ).toJson(),
            ]),
          );
        });

        await tester.pumpWidget(
          testApp(
            test,
            Consumer(
              builder: (context, ref, _) => Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      onPressed: () => showCommandPalette(ctx, ref),
                      child: const Text('open-palette'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open-palette'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(CommandPaletteDialog), findsOneWidget);
        expect(find.text('Синхронизировать сейчас'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('palette-filter-settings')),
          findsOneWidget,
        );
        // «Настройки» не показываются как пункт списка до ввода запроса.
        expect(find.text('Настройки'), findsNothing);

        final field = find.byKey(
          const ValueKey<String>('palette-search-field'),
        );
        await tester.enterText(field, 'GitHub');
        await _flush(tester);
        expect(find.text('GitHub'), findsWidgets);
        // Подсветка совпадения: заголовок отрисован как rich-text span.
        final richTitles = find
            .text('GitHub')
            .evaluate()
            .map((element) => element.widget)
            .whereType<material.Text>()
            .where((widget) => widget.textSpan != null)
            .toList();
        expect(richTitles, isNotEmpty);

        // Фильтр «Чат» показывает сообщения и вложения.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('palette-filter-chat')),
        );
        await tester.enterText(field, 'birthday');
        await _flush(tester);
        expect(find.textContaining('birthday'), findsWidgets);
        await tester.enterText(field, 'Привет');
        await _flush(tester);
        expect(find.textContaining('Привет'), findsWidgets);

        // Фильтр «Правила».
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('palette-filter-rules')),
        );
        await tester.enterText(field, 'night');
        await _flush(tester);
        expect(find.textContaining('Night'), findsWidgets);

        // Фильтр «Настройки».
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('palette-filter-settings')),
        );
        await tester.enterText(field, 'relay');
        await _flush(tester);
        expect(find.textContaining('relay'), findsWidgets);

        // Фильтр «Действия» + нечёткий запрос.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('palette-filter-actions')),
        );
        await tester.enterText(field, 'настрой');
        await _flush(tester);
        expect(find.text('Поиск по настройкам'), findsWidgets);

        // Пустое состояние.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('palette-filter-all')),
        );
        await tester.enterText(field, 'zzz-no-such-item');
        await _flush(tester);
        expect(find.textContaining('ничего не найдено'), findsOneWidget);

        // Очистка возвращает действия; выбор «Дашборд» закрывает палитру.
        await tester.enterText(field, '');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Дашборд').first);
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.byType(CommandPaletteDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('клавиатура: стрелки, Enter, Escape и открытие студии темы', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.pumpWidget(
          testApp(
            test,
            Consumer(
              builder: (context, ref, _) => Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      onPressed: () => showCommandPalette(ctx, ref),
                      child: const Text('open-palette'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open-palette'));
        await _flush(tester);
        final field = find.byKey(
          const ValueKey<String>('palette-search-field'),
        );
        await tester.enterText(field, 'Дашборд');
        await _flush(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(find.byType(CommandPaletteDialog), findsNothing);

        // Escape закрывает палитру.
        await tester.tap(find.text('open-palette'));
        await _flush(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(find.byType(CommandPaletteDialog), findsNothing);

        // Реальное действие: «Студия темы и значков» открывает диалог.
        await tester.tap(find.text('open-palette'));
        await _flush(tester);
        await tester.enterText(field, 'Студия темы');
        await _flush(tester);
        expect(find.text('Студия темы и значков'), findsWidgets);
        await tester.tap(find.text('Студия темы и значков').first);
        await _flush(tester);
        expect(find.byType(ThemeStudioDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _waitFor(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-done')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('theme-studio-done')),
        );
        await _flush(tester);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });

  testWidgets(
    'CommandPaletteDialog: 320dp, масштаб текста 2.0 — без overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appServicesProvider.overrideWithValue(test.services)],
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
              builder: (context, child) {
                final mq = MediaQuery.of(context);
                return MediaQuery(
                  data: mq.copyWith(textScaler: const TextScaler.linear(2.0)),
                  child: child ?? const SizedBox.shrink(),
                );
              },
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: TextButton(
                        onPressed: () => showCommandPalette(ctx, ref),
                        child: const Text('open'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(CommandPaletteDialog), findsOneWidget);
        final field = find.byKey(
          const ValueKey<String>('palette-search-field'),
        );
        await tester.enterText(field, 'photo');
        await _flush(tester);
        expect(tester.takeException(), isNull);
        await tester.enterText(field, 'zzz-no-such');
        await _flush(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}
