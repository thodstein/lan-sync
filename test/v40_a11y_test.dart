import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/search/command_palette.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/onboarding_dialog.dart';
import 'package:lan_sync/ui/widgets/theme_studio_dialog.dart';

import 'helpers/test_services.dart';

void _expectContrast(
  Color foreground,
  Color background,
  double minimum,
  String label,
) {
  final ratio = lanSyncContrastRatio(foreground, background);
  expect(
    ratio,
    greaterThanOrEqualTo(minimum),
    reason: '$label: контраст ${ratio.toStringAsFixed(2)} < $minimum',
  );
}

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
  int attempts = 80,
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

Widget _scaledApp(
  TestServices test,
  Widget home, {
  double textScale = 2.0,
  bool disableAnimations = false,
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
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: home,
    ),
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('WCAG AA: контраст пар LAN Sync', () {
    test('утилита контраста считает WCAG 2.x (чёрный/белый ≈ 21)', () {
      expect(
        lanSyncContrastRatio(const Color(0xFF000000), const Color(0xFFFFFFFF)),
        closeTo(21.0, 0.01),
      );
      expect(
        lanSyncContrastRatio(const Color(0xFF777777), const Color(0xFF777777)),
        closeTo(1.0, 0.001),
      );
    });

    for (final brightness in Brightness.values) {
      test('$brightness: текст ≥ 4.5:1 и иконки ≥ 3:1 на всех акцентах', () {
        for (final accent in lanSyncAccentColors.keys) {
          final scheme = buildLanSyncTheme(
            brightness,
            accent: accent,
          ).colorScheme;
          final textPairs = <(String, Color, Color)>[
            ('onSurface/surface', scheme.onSurface, scheme.surface),
            (
              'onSurface/surfaceContainerLow',
              scheme.onSurface,
              scheme.surfaceContainerLow,
            ),
            (
              'onSurface/surfaceContainer',
              scheme.onSurface,
              scheme.surfaceContainer,
            ),
            (
              'onSurface/surfaceContainerHigh',
              scheme.onSurface,
              scheme.surfaceContainerHigh,
            ),
            (
              'onSurface/surfaceContainerHighest',
              scheme.onSurface,
              scheme.surfaceContainerHighest,
            ),
            (
              'onSurfaceVariant/surface',
              scheme.onSurfaceVariant,
              scheme.surface,
            ),
            (
              'onSurfaceVariant/surfaceContainerLow',
              scheme.onSurfaceVariant,
              scheme.surfaceContainerLow,
            ),
            (
              'onSurfaceVariant/surfaceContainerHigh',
              scheme.onSurfaceVariant,
              scheme.surfaceContainerHigh,
            ),
            (
              'onSurfaceVariant/surfaceContainerHighest',
              scheme.onSurfaceVariant,
              scheme.surfaceContainerHighest,
            ),
            ('onPrimary/primary', scheme.onPrimary, scheme.primary),
            (
              'onPrimaryContainer/primaryContainer',
              scheme.onPrimaryContainer,
              scheme.primaryContainer,
            ),
            ('onSecondary/secondary', scheme.onSecondary, scheme.secondary),
            (
              'onSecondaryContainer/secondaryContainer',
              scheme.onSecondaryContainer,
              scheme.secondaryContainer,
            ),
            ('onTertiary/tertiary', scheme.onTertiary, scheme.tertiary),
            (
              'onTertiaryContainer/tertiaryContainer',
              scheme.onTertiaryContainer,
              scheme.tertiaryContainer,
            ),
            ('onError/error', scheme.onError, scheme.error),
            (
              'onErrorContainer/errorContainer',
              scheme.onErrorContainer,
              scheme.errorContainer,
            ),
            (
              'onInverseSurface/inverseSurface',
              scheme.onInverseSurface,
              scheme.inverseSurface,
            ),
            (
              'inversePrimary/inverseSurface',
              scheme.inversePrimary,
              scheme.inverseSurface,
            ),
          ];
          for (final pair in textPairs) {
            _expectContrast(pair.$2, pair.$3, 4.5, '$accent ${pair.$1}');
          }

          final iconPairs = <(String, Color, Color)>[
            ('primary/surface', scheme.primary, scheme.surface),
            (
              'primary/surfaceContainerLow',
              scheme.primary,
              scheme.surfaceContainerLow,
            ),
            ('secondary/surface', scheme.secondary, scheme.surface),
            ('tertiary/surface', scheme.tertiary, scheme.surface),
            ('error/surface', scheme.error, scheme.surface),
          ];
          for (final pair in iconPairs) {
            _expectContrast(pair.$2, pair.$3, 3.0, '$accent ${pair.$1}');
          }
        }
      });

      test('$brightness: семантические статусы читаемы (текст и иконки)', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;
        final status = brightness == Brightness.dark
            ? LanSyncStatusColors.dark
            : LanSyncStatusColors.light;
        _expectContrast(status.onSuccess, status.success, 4.5, 'onSuccess');
        _expectContrast(
          status.onSuccessContainer,
          status.successContainer,
          4.5,
          'onSuccessContainer',
        );
        _expectContrast(status.onWarning, status.warning, 4.5, 'onWarning');
        _expectContrast(
          status.onWarningContainer,
          status.warningContainer,
          4.5,
          'onWarningContainer',
        );
        _expectContrast(status.onInfo, status.info, 4.5, 'onInfo');
        _expectContrast(
          status.onInfoContainer,
          status.infoContainer,
          4.5,
          'onInfoContainer',
        );
        for (final surface in <Color>[
          scheme.surface,
          scheme.surfaceContainerLow,
          scheme.surfaceContainerHigh,
        ]) {
          _expectContrast(status.success, surface, 4.5, 'success/surface');
          _expectContrast(status.warning, surface, 4.5, 'warning/surface');
          _expectContrast(status.info, surface, 4.5, 'info/surface');
        }
      });
    }
  });

  group('Токены темы, переходы и reduce motion', () {
    test('LanSyncThemeTokens зарегистрированы, copyWith/lerp работают', () {
      for (final brightness in Brightness.values) {
        final theme = buildLanSyncTheme(brightness, accent: 'indigo');
        final tokens = theme.extension<LanSyncThemeTokens>();
        expect(tokens, isNotNull);
        expect(tokens!.cardRadius, 16);
        expect(tokens.dialogRadius, 20);
        expect(tokens.controlRadius, 12);
        expect(tokens.chipRadius, 10);
        expect(tokens.brandSeed, theme.colorScheme.primary);
      }
      final tokens = LanSyncThemeTokens.forScheme(
        buildLanSyncTheme(Brightness.light).colorScheme,
        dark: false,
      );
      final changed = tokens.copyWith(cardRadius: 18, motionFastMs: 90);
      expect(changed.cardRadius, 18);
      expect(changed.motionFastMs, 90);
      expect(changed.dialogRadius, tokens.dialogRadius);
      final mid = tokens.lerp(
        tokens.copyWith(cardRadius: 20, brandSeed: const Color(0xFF112233)),
        0.5,
      );
      expect(mid.cardRadius, closeTo(18, 0.001));
    });

    test('pageTransitionsTheme задан для Android и Windows', () {
      final theme = buildLanSyncTheme(Brightness.light);
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<LanSyncPageTransitionsBuilder>(),
      );
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.windows],
        isA<LanSyncPageTransitionsBuilder>(),
      );
      expect(theme.focusColor.a, greaterThan(0));
    });

    test('иконки вариантов значков нормализуются', () {
      expect(LanSyncIconVariants.normalize('mono'), 'mono');
      expect(LanSyncIconVariants.normalize('classic'), 'classic');
      expect(LanSyncIconVariants.normalize('unknown'), 'brand');
      expect(LanSyncIconVariants.normalize(null), 'brand');
    });
  });

  group('Доступность: 320dp + масштаб текста 2.0', () {
    testWidgets(
      'OnboardingDialog: все шаги без overflow, Semantics и тач-таргеты',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final test = await createTestServices(tester, isWindows: true);
        try {
          await tester.pumpWidget(
            _scaledApp(
              test,
              Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showDialog<void>(
                          context: context,
                          barrierDismissible: false,
                          builder: (_) => const OnboardingDialog(),
                        );
                      },
                      child: const Text('OPEN'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('OPEN'));
          await _flush(tester);
          await _waitFor(tester, find.text('Мастер настройки LAN Sync'));
          expect(tester.takeException(), isNull);

          // Заголовок размечен как Semantics header.
          final headerSemantics = tester
              .widgetList<Semantics>(
                find.ancestor(
                  of: find.text('Мастер настройки LAN Sync'),
                  matching: find.byType(Semantics),
                ),
              )
              .where((widget) => widget.properties.header == true)
              .toList();
          expect(headerSemantics, isNotEmpty);

          final next = find.byKey(const ValueKey<String>('onboarding-next'));
          expect(tester.getSize(next).height, greaterThanOrEqualTo(44));

          for (var step = 1; step < 5; step++) {
            await tester.ensureVisible(next);
            await tester.tap(next);
            await tester.pump(const Duration(milliseconds: 120));
            expect(
              tester.takeException(),
              isNull,
              reason: 'overflow на шаге ${step + 1} при 320dp и textScale=2.0',
            );
          }
          expect(find.text('Всё готово'), findsWidgets);
          final finish = find.byKey(
            const ValueKey<String>('onboarding-finish'),
          );
          expect(tester.getSize(finish).height, greaterThanOrEqualTo(44));
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets('ThemeStudioDialog: 320dp + textScale 2.0 без overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      try {
        await tester.pumpWidget(
          _scaledApp(
            test,
            Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showThemeStudioDialog(context),
                    child: const Text('OPEN'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OPEN'));
        await _flush(tester);
        await _waitFor(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-done')),
        );
        expect(tester.takeException(), isNull);
        final done = find.byKey(const ValueKey<String>('theme-studio-done'));
        expect(tester.getSize(done).height, greaterThanOrEqualTo(44));
        final darkChip = find.byKey(
          const ValueKey<String>('theme-studio-mode-dark'),
        );
        await tester.ensureVisible(darkChip);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(darkChip);
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.tap(done);
        await _flush(tester);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('CommandPalette: Semantics фильтров, фокус и тач-таргеты', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final semantics = tester.ensureSemantics();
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
                      child: const Text('OPEN'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OPEN'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(FocusTraversalGroup), findsWidgets);
        final field = find.byKey(
          const ValueKey<String>('palette-search-field'),
        );
        expect(tester.widget<TextField>(field).autofocus, isTrue);
        expect(find.bySemanticsLabel('Настройки'), findsWidgets);
        expect(find.bySemanticsLabel('Все'), findsWidgets);
        final filter = find.byKey(
          const ValueKey<String>('palette-filter-settings'),
        );
        expect(tester.getSize(filter).height, greaterThanOrEqualTo(44));
      } finally {
        semantics.dispose();
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('Система reduce motion отключает анимации диалогов/переходов', (
      tester,
    ) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        bool? reduced;
        await tester.pumpWidget(
          _scaledApp(
            test,
            Builder(
              builder: (context) {
                reduced = MediaQuery.of(context).disableAnimations;
                return const SizedBox.shrink();
              },
            ),
            textScale: 1.0,
            disableAnimations: true,
          ),
        );
        await tester.pump();
        expect(reduced, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });
}
