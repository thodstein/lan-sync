import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/brand.dart';
import 'package:lan_sync/ui/widgets/expressive.dart';
import 'package:lan_sync/ui/widgets/skeleton.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color a, Color b) => lanSyncContrastRatio(a, b);

void _expectContrast(
  Color foreground,
  Color background,
  double minimum,
  String label,
) {
  final ratio = _contrast(foreground, background);
  expect(
    ratio,
    greaterThanOrEqualTo(minimum),
    reason: '$label: ${ratio.toStringAsFixed(2)} < $minimum',
  );
}

double _radiusOf(RoundedRectangleBorder shape) {
  final radius = shape.borderRadius;
  if (radius is! BorderRadius) {
    fail('Ожидался BorderRadius, получено $radius');
  }
  return radius.topLeft.x;
}

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool reduceMotion = false,
  double textScale = 1,
}) {
  return MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: const <Locale>[
      Locale('ru'),
      Locale('en'),
      Locale('de'),
      Locale('es'),
    ],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildLanSyncTheme(brightness),
    builder: (context, appChild) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: LanSyncAppearanceScope(
          iconVariant: LanSyncIconVariants.brand,
          motionEnabled: !reduceMotion,
          child: appChild ?? const SizedBox.shrink(),
        ),
      );
    },
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  group('LanSyncSpacing / Motion / Typography', () {
    test('шкала отступов, высот и движения зафиксирована', () {
      expect(LanSyncSpacing.xs, 4);
      expect(LanSyncSpacing.sm, 8);
      expect(LanSyncSpacing.md, 12);
      expect(LanSyncSpacing.lg, 16);
      expect(LanSyncSpacing.xl, 24);
      expect(LanSyncSpacing.xxl, 32);
      expect(LanSyncSpacing.screen, const EdgeInsets.fromLTRB(16, 12, 16, 4));
      expect(LanSyncSpacing.card, const EdgeInsets.all(20));
      expect(LanSyncElevation.flat, 0);
      expect(LanSyncElevation.overlay, 3);
      expect(LanSyncElevation.minTouchTarget, 44);
      expect(LanSyncMotion.fast, const Duration(milliseconds: 120));
      expect(LanSyncMotion.medium, const Duration(milliseconds: 240));
      expect(LanSyncMotion.slow, const Duration(milliseconds: 360));
      // Кривые различимы и детерминированы (значения 0..1).
      expect(LanSyncMotion.standard.transform(0.5), inInclusiveRange(0, 1));
      expect(LanSyncMotion.emphasized.transform(0.5), inInclusiveRange(0, 1));
      expect(
        LanSyncMotion.emphasized.transform(0.5),
        isNot(closeTo(LanSyncMotion.standard.transform(0.5), 0.0001)),
      );
      expect(LanSyncTypography.displaySize, 28);
      expect(LanSyncTypography.titleSize, 22);
      expect(LanSyncTypography.sectionSize, 16);
      expect(LanSyncTypography.bodySize, 14);
      expect(LanSyncTypography.labelSize, 12);
    });

    test('типографические помощники возвращают согласованные стили', () {
      final theme = buildLanSyncTheme(Brightness.light);
      final text = theme.textTheme;
      expect(LanSyncTypography.display(text)?.fontWeight, FontWeight.w700);
      expect(LanSyncTypography.title(text)?.fontWeight, FontWeight.w700);
      expect(LanSyncTypography.section(text)?.fontWeight, FontWeight.w700);
      expect(LanSyncTypography.body(text)?.height, greaterThanOrEqualTo(1.4));
      expect(LanSyncTypography.label(text)?.fontWeight, FontWeight.w600);
    });
  });

  group('LanSyncThemeTokens v6', () {
    test('конструктор обратно совместим со старым набором полей', () {
      const legacy = LanSyncThemeTokens(
        cardRadius: 16,
        dialogRadius: 20,
        controlRadius: 12,
        chipRadius: 10,
        focusRingWidth: 2,
        motionFastMs: 120,
        motionMediumMs: 240,
        brandSeed: Color(0xFF00695C),
        gradientStart: Color(0xFFAAEEEE),
        gradientEnd: Color(0xFFBBDDEE),
      );
      expect(legacy.cardRadius, 16);
      expect(legacy.spacingMd, LanSyncSpacing.md);
      expect(legacy.minTouchTarget, 44);
      expect(legacy.elevationCard, 0);
      expect(legacy.motionSlowMs, 360);
      expect(legacy.motionCurveStandard, LanSyncMotion.standard);
      expect(legacy.heroRadius, 24);
      expect(legacy.sheetRadius, 20);
    });

    for (final brightness in Brightness.values) {
      for (final accent in lanSyncAccentColors.keys) {
        test('$brightness/$accent: токены заполнены и контрастны (AA)', () {
          final theme = buildLanSyncTheme(brightness, accent: accent);
          final scheme = theme.colorScheme;
          final tokens = theme.extension<LanSyncThemeTokens>()!;
          expect(tokens.brandSeed, scheme.primary);
          expect(tokens.surfaceLow, scheme.surfaceContainerLow);
          expect(tokens.surfaceContainer, scheme.surfaceContainer);
          expect(tokens.surfaceHigh, scheme.surfaceContainerHigh);
          expect(tokens.outline, scheme.outline);
          expect(tokens.cardRadius, 16);
          expect(tokens.dialogRadius, 20);
          expect(tokens.controlRadius, 12);
          expect(tokens.chipRadius, 10);
          expect(tokens.spacingXs, 4);
          expect(tokens.spacingSm, 8);
          expect(tokens.spacingMd, 12);
          expect(tokens.spacingLg, 16);
          expect(tokens.spacingXl, 24);
          expect(tokens.spacingXxl, 32);
          expect(tokens.cardPadding, const EdgeInsets.all(20));
          expect(
            tokens.screenPadding,
            const EdgeInsets.fromLTRB(16, 12, 16, 4),
          );
          expect(tokens.motionFast, const Duration(milliseconds: 120));
          expect(tokens.motionMedium, const Duration(milliseconds: 240));
          expect(tokens.motionSlow, const Duration(milliseconds: 360));
          expect(tokens.elevationCard, 0);
          expect(tokens.elevationDialog, 3);
          expect(tokens.elevationOverlay, 3);
          expect(tokens.displaySize, 28);
          expect(tokens.titleSize, 22);
          expect(tokens.sectionSize, 16);
          expect(tokens.bodySize, 14);
          expect(tokens.labelSize, 12);

          // Текст на тонированных поверхностях hero/метрик остаётся AA.
          for (final surface in <Color>[
            tokens.heroGradientStart,
            tokens.surfaceLow,
            tokens.heroGradientEnd,
            tokens.surfaceContainer,
            tokens.surfaceHigh,
            Color.alphaBlend(
              scheme.primaryContainer.withValues(alpha: 0.10),
              scheme.surfaceContainerLow,
            ),
            Color.alphaBlend(
              scheme.tertiaryContainer.withValues(alpha: 0.10),
              scheme.surfaceContainerLow,
            ),
            Color.alphaBlend(
              scheme.secondaryContainer.withValues(alpha: 0.10),
              scheme.surfaceContainerLow,
            ),
          ]) {
            _expectContrast(
              scheme.onSurface,
              surface,
              4.5,
              '$brightness/$accent onSurface',
            );
            _expectContrast(
              scheme.onSurfaceVariant,
              surface,
              4.5,
              '$brightness/$accent onSurfaceVariant',
            );
          }

          // Ключевые пары схемы и границы контролов.
          _expectContrast(
            scheme.onPrimary,
            scheme.primary,
            4.5,
            '$brightness/$accent onPrimary/primary',
          );
          _expectContrast(
            scheme.onSecondary,
            scheme.secondary,
            4.5,
            '$brightness/$accent onSecondary/secondary',
          );
          _expectContrast(
            scheme.onError,
            scheme.error,
            4.5,
            '$brightness/$accent onError/error',
          );
          _expectContrast(
            scheme.outline,
            scheme.surface,
            3.0,
            '$brightness/$accent outline/surface',
          );
          _expectContrast(
            scheme.outline,
            scheme.surfaceContainerLow,
            3.0,
            '$brightness/$accent outline/surfaceContainerLow',
          );

          // Активный пункт sidebar (secondaryContainer с лёгким тоном primary).
          final navEnd = Color.alphaBlend(
            scheme.primary.withValues(
              alpha: brightness == Brightness.dark ? 0.12 : 0.07,
            ),
            scheme.secondaryContainer,
          );
          for (final bg in <Color>[scheme.secondaryContainer, navEnd]) {
            _expectContrast(
              scheme.onSecondaryContainer,
              bg,
              4.5,
              '$brightness/$accent onSecondaryContainer/nav',
            );
          }
        });
      }
    }

    test('copyWith и lerp поддерживают новые поля', () {
      final tokens = LanSyncThemeTokens.forScheme(
        buildLanSyncTheme(Brightness.light).colorScheme,
        dark: false,
      );
      final changed = tokens.copyWith(
        spacingMd: 14,
        heroRadius: 28,
        elevationCard: 2,
        heroGradientStart: const Color(0xFF112233),
        motionSlowMs: 500,
        displaySize: 30,
        motionCurveEmphasized: LanSyncMotion.exit,
      );
      expect(changed.spacingMd, 14);
      expect(changed.heroRadius, 28);
      expect(changed.elevationCard, 2);
      expect(changed.heroGradientStart, const Color(0xFF112233));
      expect(changed.motionSlowMs, 500);
      expect(changed.displaySize, 30);
      expect(changed.motionCurveEmphasized, LanSyncMotion.exit);
      expect(changed.spacingXs, tokens.spacingXs);
      expect(changed.cardRadius, tokens.cardRadius);

      final mid = tokens.lerp(changed, 0.5);
      expect(mid.spacingMd, closeTo(13, 0.001));
      expect(mid.heroRadius, closeTo(26, 0.001));
      expect(mid.elevationCard, closeTo(1, 0.001));
      expect(mid.motionSlowMs, 430);
      expect(mid.displaySize, closeTo(29, 0.001));
      expect(
        mid.heroGradientStart,
        Color.lerp(tokens.heroGradientStart, const Color(0xFF112233), 0.5),
      );
      final same = tokens.lerp(null, 0.5);
      expect(same.spacingMd, tokens.spacingMd);
      expect(same.heroGradientEnd, tokens.heroGradientEnd);
    });
  });

  group('buildLanSyncTheme v6 — компонентные темы', () {
    for (final brightness in Brightness.values) {
      test('$brightness: навигация, кнопки, пикеры и поверхности', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;
        final tokens = theme.extension<LanSyncThemeTokens>()!;

        expect(
          theme.navigationBarTheme.backgroundColor,
          scheme.surfaceContainer,
        );
        expect(theme.navigationBarTheme.elevation, 0);
        expect(
          theme.navigationBarTheme.indicatorColor,
          scheme.secondaryContainer,
        );
        final barShape =
            theme.navigationBarTheme.indicatorShape as RoundedRectangleBorder;
        expect(_radiusOf(barShape), 12);
        final selectedLabel = theme.navigationBarTheme.labelTextStyle!.resolve(
          const <WidgetState>{WidgetState.selected},
        );
        final unselectedLabel = theme.navigationBarTheme.labelTextStyle!
            .resolve(const <WidgetState>{});
        expect(selectedLabel?.fontWeight, FontWeight.w700);
        expect(selectedLabel?.color, scheme.onSurface);
        expect(unselectedLabel?.fontWeight, FontWeight.w500);
        expect(unselectedLabel?.color, scheme.onSurfaceVariant);
        final selectedIcon = theme.navigationBarTheme.iconTheme!.resolve(
          const <WidgetState>{WidgetState.selected},
        );
        expect(selectedIcon?.color, scheme.onSecondaryContainer);
        expect(
          theme.navigationRailTheme.selectedLabelTextStyle?.fontWeight,
          FontWeight.w700,
        );

        // Кнопки: радиус 12 и минимальная высота тач-таргета ≥ 44.
        for (final style in <ButtonStyle?>[
          theme.filledButtonTheme.style,
          theme.outlinedButtonTheme.style,
          theme.textButtonTheme.style,
          theme.elevatedButtonTheme.style,
        ]) {
          expect(style, isNotNull);
          final shape = style!.shape!.resolve(
            const <WidgetState>{},
          ) as RoundedRectangleBorder;
          expect(_radiusOf(shape), 12);
          final minSize = style.minimumSize!.resolve(const <WidgetState>{});
          expect(minSize, isNotNull);
          expect(minSize!.height, greaterThanOrEqualTo(44));
        }
        final iconMin = theme.iconButtonTheme.style!.minimumSize!.resolve(
          const <WidgetState>{},
        );
        expect(iconMin!.width, greaterThanOrEqualTo(44));
        expect(iconMin.height, greaterThanOrEqualTo(44));
        final iconShape = theme.iconButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(iconShape), 12);

        // Диалоги: insetPadding и радиус 20.
        expect(theme.dialogTheme.insetPadding, isNotNull);
        expect(
          _radiusOf(theme.dialogTheme.shape as RoundedRectangleBorder),
          20,
        );
        expect(theme.dialogTheme.backgroundColor, scheme.surfaceContainerHigh);

        // Пикеры даты/времени оформлены в стиле темы.
        expect(
          theme.datePickerTheme.backgroundColor,
          scheme.surfaceContainerHigh,
        );
        expect(
          _radiusOf(theme.datePickerTheme.shape as RoundedRectangleBorder),
          20,
        );
        expect(
          theme.datePickerTheme.dayForegroundColor!.resolve(const <WidgetState>{
            WidgetState.selected,
          }),
          scheme.onPrimary,
        );
        expect(
          theme.datePickerTheme.todayForegroundColor!.resolve(
            const <WidgetState>{},
          ),
          scheme.primary,
        );
        expect(
          theme.timePickerTheme.backgroundColor,
          scheme.surfaceContainerHigh,
        );
        expect(theme.timePickerTheme.dialHandColor, scheme.primary);
        expect(
          _radiusOf(theme.timePickerTheme.shape as RoundedRectangleBorder),
          20,
        );

        // Инпуты: сохранённые инварианты + contentPadding.
        expect(theme.inputDecorationTheme.contentPadding, isNotNull);
        expect(theme.inputDecorationTheme.filled, isTrue);
        expect(theme.inputDecorationTheme.isDense, isTrue);

        // Чипы и списки.
        expect(theme.chipTheme.elevation, 0);
        expect(theme.chipTheme.pressElevation, 0);
        expect(theme.chipTheme.padding, isNotNull);
        expect(theme.chipTheme.selectedColor, scheme.secondaryContainer);
        expect(theme.listTileTheme.selectedColor, scheme.primary);

        // Прогресс/скроллбар/тултип/снекбар.
        expect(theme.progressIndicatorTheme.color, scheme.primary);
        expect(theme.progressIndicatorTheme.linearMinHeight, 4);
        expect(theme.scrollbarTheme.thickness, isNotNull);
        expect(theme.tooltipTheme.decoration, isA<BoxDecoration>());
        expect(theme.snackBarTheme.behavior, SnackBarBehavior.floating);
        expect(
          _radiusOf(theme.snackBarTheme.shape as RoundedRectangleBorder),
          12,
        );
        expect(tokens.spacingSm, 8);
      });
    }

    test('светлая и тёмная темы различаются палитрой, но не структурой', () {
      final light = buildLanSyncTheme(Brightness.light);
      final dark = buildLanSyncTheme(Brightness.dark);
      expect(light.cardTheme.elevation, dark.cardTheme.elevation);
      expect(
        light.navigationBarTheme.backgroundColor,
        isNot(dark.navigationBarTheme.backgroundColor),
      );
      expect(
        (light.dialogTheme.shape as RoundedRectangleBorder).borderRadius,
        (dark.dialogTheme.shape as RoundedRectangleBorder).borderRadius,
      );
      expect(
        light.textTheme.titleLarge?.fontWeight,
        dark.textTheme.titleLarge?.fontWeight,
      );
      expect(light.colorScheme.brightness, Brightness.light);
      expect(dark.colorScheme.brightness, Brightness.dark);
    });
  });

  group('Выразительные компоненты и reduce motion', () {
    testWidgets(
      'LanSyncBrandMark: reduce motion отключает анимацию, Semantics сохранён',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(_wrap(const LanSyncBrandMark(size: 48)));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.sync_lock_rounded), findsOneWidget);
        expect(find.bySemanticsLabel('Логотип LAN Sync'), findsOneWidget);
        expect(tester.takeException(), isNull);
        handle.dispose();
      },
    );

    testWidgets('LanSyncBrandMark при reduce motion не планирует кадры', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const LanSyncBrandMark(size: 48), reduceMotion: true),
      );
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.byIcon(Icons.sync_lock_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lanSyncMotion/lanSyncCurve учитывают reduce motion', (
      tester,
    ) async {
      late Duration normalDuration;
      late Duration reducedDuration;
      late Curve reducedCurve;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (outer) => MediaQuery(
              data: MediaQuery.of(outer).copyWith(disableAnimations: true),
              child: Builder(
                builder: (context) {
                  reducedDuration = lanSyncMotion(
                    context,
                    const Duration(milliseconds: 240),
                  );
                  reducedCurve = lanSyncCurve(
                    context,
                    LanSyncMotion.emphasized,
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              normalDuration = lanSyncMotion(
                context,
                const Duration(milliseconds: 240),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(reducedDuration, Duration.zero);
      expect(reducedCurve, Curves.linear);
      expect(normalDuration, const Duration(milliseconds: 240));
      expect(
        lanSyncCurve(
          tester.element(find.byType(SizedBox).first),
          LanSyncMotion.emphasized,
        ),
        LanSyncMotion.emphasized,
      );
    });

    testWidgets(
      'QuickActionTile: Semantics, onTap, disabled и 320dp textScale 2',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final handle = tester.ensureSemantics();
        var taps = 0;
        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 280,
              child: QuickActionTile(
                icon: Icons.send_rounded,
                label: 'Быстрая отправка',
                subtitle: 'Приём и отправка без сопряжения',
                onTap: () => taps++,
              ),
            ),
            textScale: 2.0,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel(RegExp('Быстрая отправка')), findsWidgets);
        await tester.tap(find.byType(QuickActionTile));
        expect(taps, 1);

        await tester.pumpWidget(
          _wrap(
            const SizedBox(
              width: 280,
              child: QuickActionTile(
                icon: Icons.system_update_rounded,
                label: 'Автообновление',
                subtitle: 'Само найдёт и предложит установку',
                onTap: null,
              ),
            ),
            textScale: 2.0,
          ),
        );
        expect(tester.takeException(), isNull);
        final semantics = tester.widget<Semantics>(
          find
              .descendant(
                of: find.byType(QuickActionTile),
                matching: find.byType(Semantics),
              )
              .first,
        );
        expect(semantics.properties.button, isTrue);
        expect(semantics.properties.enabled, isFalse);
        handle.dispose();
      },
    );

    testWidgets(
      'ExpressiveStatusPill и ExpressiveMetricCard рендерятся в dark',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ExpressiveStatusPill(
                  label: 'Защищено',
                  background: Color(0xFF0B3D1A),
                  foreground: Color(0xFFFFFFFF),
                  icon: Icons.verified_user_rounded,
                ),
                SizedBox(height: 12),
                SizedBox(
                  width: 240,
                  child: ExpressiveMetricCard(
                    icon: Icons.key_rounded,
                    label: 'Записей Vault',
                    value: '3',
                    hint: 'зашифровано',
                  ),
                ),
              ],
            ),
            brightness: Brightness.dark,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Защищено'), findsOneWidget);
        expect(find.text('Записей Vault'), findsOneWidget);
      },
    );

    testWidgets('SkeletonList на 320dp: Semantics загрузки и без overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrap(const SkeletonList(itemCount: 3), textScale: 2.0),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(SkeletonBox), findsWidgets);
      expect(find.bySemanticsLabel('Загрузка…'), findsOneWidget);
      handle.dispose();
    });
  });
}
