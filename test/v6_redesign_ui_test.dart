import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/app_shell.dart';
import 'package:lan_sync/ui/dashboard/dashboard_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/logs/logs_screen.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/search/command_palette.dart';
import 'package:lan_sync/ui/settings/categories_screen.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/brand.dart';
import 'package:lan_sync/ui/widgets/expressive.dart';

import 'helpers/test_services.dart';

Future<void> _flush(WidgetTester tester, {int rounds = 5}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump(const Duration(milliseconds: 80));
}

Future<void> _seedShellKv(WidgetTester tester, TestServices test) async {
  await tester.runAsync(() async {
    final db = test.services.db;
    await db.setKv(KvKeys.onboardingSeen, 'true');
    await db.setKv(KvKeys.autoCheckUpdates, 'false');
  });
}

Widget _wrapApp(
  TestServices test,
  Widget home, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
  bool reduceMotion = false,
}) {
  return ProviderScope(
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
      darkTheme: buildLanSyncTheme(Brightness.dark),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: LanSyncAppearanceScope(
            iconVariant: 'brand',
            motionEnabled: !reduceMotion,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: home,
    ),
  );
}

Future<void> _dispose(WidgetTester tester, TestServices test) async {
  await disposeTestServices(tester, test);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('AppShell v6: адаптивная навигация', () {
    for (final brightness in Brightness.values) {
      testWidgets(
        '320dp textScale 2.0 ($brightness): NavigationBar, «Ещё» и разделы без overflow',
        (tester) async {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final test = await createTestServices(tester, isAndroid: true);
          try {
            await _seedShellKv(tester, test);
            await tester.pumpWidget(
              _wrapApp(
                test,
                const AppShell(),
                brightness: brightness,
                textScale: 2.0,
              ),
            );
            await _flush(tester);
            expect(tester.takeException(), isNull);
            expect(find.byType(NavigationBar), findsOneWidget);
            expect(find.byTooltip('Поиск и действия'), findsOneWidget);
            expect(find.byTooltip('Заблокировать'), findsOneWidget);
            for (final label in const <String>[
              'Дашборд',
              'Категории',
              'Пароли',
              'Чат',
              'Ещё',
            ]) {
              expect(
                find.descendant(
                  of: find.byType(NavigationBar),
                  matching: find.text(label),
                ),
                findsOneWidget,
                reason: label,
              );
            }
            expect(find.text('Синхронизировать сейчас'), findsOneWidget);
            await tester.ensureVisible(find.text('Синхронизировать сейчас'));
            await tester.pump(const Duration(milliseconds: 80));
            expect(tester.takeException(), isNull);

            // Переключение на «Категории» без reauth.
            await tester.tap(
              find.descendant(
                of: find.byType(NavigationBar),
                matching: find.text('Категории'),
              ),
            );
            await _flush(tester);
            expect(tester.takeException(), isNull);
            expect(find.byType(CategoriesScreen), findsOneWidget);

            // Лист «Ещё» открывается, выбираем «Журнал».
            await tester.tap(
              find.descendant(
                of: find.byType(NavigationBar),
                matching: find.text('Ещё'),
              ),
            );
            await _flush(tester);
            expect(tester.takeException(), isNull);
            expect(find.text('Ещё разделы и инструменты'), findsWidgets);
            expect(find.text('Устройства и безопасность'), findsWidgets);
            await tester.scrollUntilVisible(
              find.text('Журнал'),
              160,
              scrollable: find.byType(Scrollable).last,
              maxScrolls: 30,
            );
            await tester.pump(const Duration(milliseconds: 80));
            expect(find.text('Журнал'), findsWidgets);
            // Закрываем лист без перехода (LogsScreen вне shell-редизайна).
            Navigator.of(tester.element(find.text('Журнал').last)).pop();
            await _flush(tester);
            expect(tester.takeException(), isNull);
            expect(find.text('Ещё разделы и инструменты'), findsNothing);
          } finally {
            await _dispose(tester, test);
          }
        },
      );
    }

    testWidgets(
      '760–1080dp: компактный sidebar 88px; ≥1080dp: расширенный 264px с брендом',
      (tester) async {
        tester.view.physicalSize = const Size(800, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final test = await createTestServices(tester, isWindows: true);
        try {
          await _seedShellKv(tester, test);
          await tester.pumpWidget(_wrapApp(test, const AppShell()));
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.byType(NavigationBar), findsNothing);
          final sidebar = find.byKey(
            const ValueKey<String>('app-shell-sidebar'),
          );
          expect(sidebar, findsOneWidget);
          expect(tester.getSize(sidebar).width, 88);
          expect(find.byTooltip('Поиск и действия (Ctrl+K)'), findsOneWidget);
          expect(find.byTooltip('Заблокировать'), findsOneWidget);

          // Навигация по ключу пункта в компактном режиме.
          await tester.tap(
            find.byKey(const ValueKey<String>('app-shell-nav-1')),
          );
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.byType(CategoriesScreen), findsOneWidget);

          // Расширяем окно до ≥1080dp: sidebar расширенный, бренд-блок виден.
          tester.view.physicalSize = const Size(1280, 900);
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(tester.getSize(sidebar).width, 264);
          expect(
            find.descendant(of: sidebar, matching: find.text('LAN Sync')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sidebar,
              matching: find.textContaining('локальная сеть, E2EE'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sidebar, matching: find.text('Categories')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: sidebar,
              matching: find.text('Категории и папки'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sidebar, matching: find.text('Автообновление')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sidebar, matching: find.text('Заблокировать')),
            findsOneWidget,
          );

          // Переход в «Журнал» из sidebar.
          await tester.tap(
            find.byKey(const ValueKey<String>('app-shell-nav-5')),
          );
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.byType(LogsScreen), findsOneWidget);
        } finally {
          await _dispose(tester, test);
        }
      },
    );

    testWidgets('reduce motion: sidebar/brand без запланированных анимаций', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      try {
        await _seedShellKv(tester, test);
        await tester.pumpWidget(
          _wrapApp(test, const AppShell(), reduceMotion: true),
        );
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
        expect(find.byType(LanSyncBrandMark), findsWidgets);
        expect(
          find.byKey(const ValueKey<String>('app-shell-sidebar')),
          findsOneWidget,
        );
      } finally {
        await _dispose(tester, test);
      }
    });
  });

  group('Dashboard v6: hero, метрики, быстрые действия', () {
    testWidgets(
      '320dp textScale 2.0 (dark): hero, Semantics, скролл всех секций без overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final semantics = tester.ensureSemantics();
        final test = await createTestServices(tester, isAndroid: true);
        try {
          await tester.pumpWidget(
            _wrapApp(
              test,
              const Scaffold(body: SafeArea(child: DashboardScreen())),
              brightness: Brightness.dark,
              textScale: 2.0,
            ),
          );
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('LAN Sync'), findsOneWidget);
          expect(find.byType(ExpressiveMetricCard), findsNWidgets(4));
          expect(
            find.bySemanticsLabel(RegExp(r'^Обзор LAN Sync:')),
            findsOneWidget,
          );
          // Кнопки hero доступны для Semantics (не спрятаны под ExcludeSemantics).
          expect(
            find.bySemanticsLabel(RegExp('Синхронизировать сейчас')),
            findsWidgets,
          );
          await tester.ensureVisible(find.text('Синхронизировать сейчас'));
          await tester.pump(const Duration(milliseconds: 80));
          expect(tester.takeException(), isNull);

          // Прокручиваем весь дашборд: ни одна секция не переполняется.
          final scrollable = find.byType(Scrollable).first;
          var sawClipboard = false;
          var sawHistory = false;
          var sawQuickAction = false;
          for (var i = 0; i < 75 && !sawHistory; i++) {
            await tester.drag(scrollable, const Offset(0, -760));
            await tester.pump(const Duration(milliseconds: 60));
            expect(tester.takeException(), isNull, reason: 'scroll $i');
            if (find.byType(QuickActionTile).evaluate().isNotEmpty) {
              sawQuickAction = true;
            }
            if (find
                .text('LAN Clipboard — общий буфер')
                .evaluate()
                .isNotEmpty) {
              sawClipboard = true;
            }
            if (find.text('История LAN Clipboard').evaluate().isNotEmpty) {
              sawHistory = true;
            }
          }
          expect(sawQuickAction, isTrue);
          expect(sawClipboard, isTrue);
          expect(sawHistory, isTrue);
        } finally {
          semantics.dispose();
          await _dispose(tester, test);
        }
      },
    );

    testWidgets('1280px (light): двухпанельная раскладка и ключевые действия', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      try {
        await tester.pumpWidget(
          _wrapApp(
            test,
            const Scaffold(body: SafeArea(child: DashboardScreen())),
          ),
        );
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(ExpressiveMetricCard), findsNWidgets(4));
        expect(find.byType(QuickActionTile), findsNWidgets(12));
        expect(find.text('Синхронизировать сейчас'), findsNWidgets(2));
        expect(find.text('Отправить файлы'), findsOneWidget);
        expect(find.text('Поиск и действия · Ctrl+K'), findsOneWidget);
        expect(find.text('LAN Clipboard — общий буфер'), findsOneWidget);
        expect(find.text('Состояние синхронизации'), findsOneWidget);
        expect(find.text('Быстрые действия'), findsOneWidget);
        expect(find.byKey(const Key('v2-hub-quick-action')), findsNothing);
        expect(find.text('История LAN Clipboard'), findsOneWidget);

        // Ключевое действие «Поиск и действия · Ctrl+K» открывает палитру.
        await tester.tap(find.text('Поиск и действия · Ctrl+K'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(CommandPaletteDialog), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _flush(tester);
        expect(find.byType(CommandPaletteDialog), findsNothing);

        // Плитка «Все инструменты» открывает лист инструментов.
        final allTools = find.widgetWithText(
          QuickActionTile,
          'Все инструменты',
        );
        await tester.ensureVisible(allTools);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(allTools);
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Машина времени'), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await _flush(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, test);
      }
    });

    testWidgets('QuickActionTile и hero в светлой теме на 320dp', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      try {
        await tester.pumpWidget(
          _wrapApp(
            test,
            const Scaffold(body: SafeArea(child: DashboardScreen())),
          ),
        );
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(ExpressiveMetricCard), findsNWidgets(4));
        expect(find.text('Защищено'), findsOneWidget);
        final tile = find.widgetWithText(QuickActionTile, 'Настройки');
        await tester.scrollUntilVisible(
          tile,
          300,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 60,
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(tile);
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, test);
      }
    });
  });
}
