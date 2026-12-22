import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

/// Контраст по WCAG 2.x: (L1 + 0.05) / (L2 + 0.05).
double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la >= lb ? la : lb;
  final darker = la >= lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

void _expectReadable(Color foreground, Color background, String label) {
  final ratio = _contrastRatio(foreground, background);
  expect(
    ratio,
    greaterThanOrEqualTo(4.5),
    reason: '$label: контраст ${ratio.toStringAsFixed(2)} < 4.5',
  );
}

double _radiusOf(RoundedRectangleBorder shape) {
  final radius = shape.borderRadius;
  if (radius is! BorderRadius) {
    fail('Ожидался BorderRadius, получено $radius');
  }
  return radius.topLeft.x;
}

void main() {
  group('LAN Sync акценты', () {
    test('фирменный seed и набор акцентов сохранены', () {
      expect(lanSyncAccentColors.keys.toSet(), <String>{
        'teal',
        'blue',
        'indigo',
        'violet',
        'orange',
      });
      expect(lanSyncAccentColors['teal'], const Color(0xFF00695C));
      expect(lanSyncAccentColors['blue'], const Color(0xFF1565C0));
      expect(lanSyncAccentColors['indigo'], const Color(0xFF3949AB));
      expect(lanSyncAccentColors['violet'], const Color(0xFF7B1FA2));
      expect(lanSyncAccentColors['orange'], const Color(0xFFE65100));
    });
  });

  group('buildLanSyncTheme — Material 3 и палитра', () {
    for (final brightness in Brightness.values) {
      test('$brightness: тема Material 3, seed и акценты', () {
        for (final entry in lanSyncAccentColors.entries) {
          final theme = buildLanSyncTheme(brightness, accent: entry.key);
          final expected = ColorScheme.fromSeed(
            seedColor: entry.value,
            brightness: brightness,
          );
          expect(theme.useMaterial3, isTrue);
          expect(theme.brightness, brightness);
          expect(theme.colorScheme.brightness, brightness);
          expect(theme.scaffoldBackgroundColor, theme.colorScheme.surface);
          expect(
            theme.colorScheme.primary,
            expected.primary,
            reason: entry.key,
          );
          expect(
            theme.colorScheme.secondary,
            expected.secondary,
            reason: entry.key,
          );
          expect(
            theme.colorScheme.tertiary,
            expected.tertiary,
            reason: entry.key,
          );
          expect(
            theme.colorScheme.surface,
            expected.surface,
            reason: entry.key,
          );
        }

        // По умолчанию используется фирменный teal.
        final defaultTheme = buildLanSyncTheme(brightness);
        final tealTheme = buildLanSyncTheme(brightness, accent: 'teal');
        expect(defaultTheme.colorScheme.primary, tealTheme.colorScheme.primary);
        expect(defaultTheme.colorScheme.surface, tealTheme.colorScheme.surface);

        // Неизвестный акцент безопасно откатывается к teal.
        final fallback = buildLanSyncTheme(
          brightness,
          accent: 'unknown-accent',
        );
        expect(fallback.colorScheme.primary, tealTheme.colorScheme.primary);
        expect(fallback.colorScheme.secondary, tealTheme.colorScheme.secondary);
        expect(fallback.colorScheme.surface, tealTheme.colorScheme.surface);

        // Все акценты дают различимые primary-цвета.
        final primaries = lanSyncAccentColors.keys
            .map(
              (key) => buildLanSyncTheme(
                brightness,
                accent: key,
              ).colorScheme.primary,
            )
            .toSet();
        expect(primaries.length, lanSyncAccentColors.length);
      });
    }
  });

  group('формы и компонентные темы', () {
    for (final brightness in Brightness.values) {
      test('$brightness: радиусы карточек/диалогов/полей/кнопок/чипов', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;

        final cardShape = theme.cardTheme.shape as RoundedRectangleBorder;
        expect(_radiusOf(cardShape), 16);
        expect(theme.cardTheme.elevation, 0);
        expect(theme.cardTheme.color, scheme.surfaceContainerLow);
        expect(theme.cardTheme.margin, const EdgeInsets.only(bottom: 12));

        final dialogShape = theme.dialogTheme.shape as RoundedRectangleBorder;
        expect(_radiusOf(dialogShape), 20);

        final inputTheme = theme.inputDecorationTheme;
        expect(inputTheme.filled, isTrue);
        expect(inputTheme.isDense, isTrue);
        for (final border in <InputBorder?>[
          inputTheme.border,
          inputTheme.enabledBorder,
          inputTheme.focusedBorder,
          inputTheme.errorBorder,
          inputTheme.focusedErrorBorder,
          inputTheme.disabledBorder,
        ]) {
          expect(border, isA<OutlineInputBorder>());
          final outline = border! as OutlineInputBorder;
          expect(outline.borderRadius.topLeft.x, 12);
        }
        expect(
          (inputTheme.enabledBorder! as OutlineInputBorder).borderSide.color,
          scheme.outlineVariant,
        );
        final focused = inputTheme.focusedBorder! as OutlineInputBorder;
        expect(focused.borderSide.color, scheme.primary);
        expect(focused.borderSide.width, 2);
        expect(
          (inputTheme.errorBorder! as OutlineInputBorder).borderSide.color,
          scheme.error,
        );
        final focusedError =
            inputTheme.focusedErrorBorder! as OutlineInputBorder;
        expect(focusedError.borderSide.color, scheme.error);
        expect(focusedError.borderSide.width, 2);

        // Подпись с ошибкой и в фокусе получает понятные цвета.
        final errorLabel = WidgetStateProperty.resolveAs<TextStyle?>(
          inputTheme.floatingLabelStyle,
          const <WidgetState>{WidgetState.error},
        );
        expect(errorLabel?.color, scheme.error);
        final focusedLabel = WidgetStateProperty.resolveAs<TextStyle?>(
          inputTheme.floatingLabelStyle,
          const <WidgetState>{WidgetState.focused},
        );
        expect(focusedLabel?.color, scheme.primary);

        final buttonShape = theme.filledButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(buttonShape), 12);
        final outlinedShape = theme.outlinedButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(outlinedShape), 12);
        final textShape = theme.textButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(textShape), 12);
        expect(theme.elevatedButtonTheme.style, isNotNull);
        final elevatedShape = theme.elevatedButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(elevatedShape), 12);

        final iconShape = theme.iconButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(iconShape), 12);
        final segmentedShape = theme.segmentedButtonTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(segmentedShape), 12);

        final chipShape = theme.chipTheme.shape! as RoundedRectangleBorder;
        expect(_radiusOf(chipShape), 10);

        final railShape =
            theme.navigationRailTheme.indicatorShape as RoundedRectangleBorder;
        expect(_radiusOf(railShape), 12);
        final barShape =
            theme.navigationBarTheme.indicatorShape as RoundedRectangleBorder;
        expect(_radiusOf(barShape), 12);

        final snackShape = theme.snackBarTheme.shape as RoundedRectangleBorder;
        expect(_radiusOf(snackShape), 12);
        expect(theme.snackBarTheme.behavior, SnackBarBehavior.floating);

        final sheetShape =
            theme.bottomSheetTheme.shape as RoundedRectangleBorder;
        expect(_radiusOf(sheetShape), 20);

        final menuShape = theme.menuTheme.style!.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(menuShape), 12);
        final popupShape = theme.popupMenuTheme.shape as RoundedRectangleBorder;
        expect(_radiusOf(popupShape), 12);

        final searchShape = theme.searchBarTheme.shape!.resolve(
          const <WidgetState>{},
        ) as RoundedRectangleBorder;
        expect(_radiusOf(searchShape), 12);
        final searchFocusedSide = theme.searchBarTheme.side!.resolve(
          const <WidgetState>{WidgetState.focused},
        );
        expect(searchFocusedSide?.color, scheme.primary);
        expect(searchFocusedSide?.width, 2);
        final searchIdleSide = theme.searchBarTheme.side!.resolve(
          const <WidgetState>{},
        );
        expect(searchIdleSide?.color, scheme.outlineVariant);
      });

      test('$brightness: остальные компонентные темы заполнены', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;

        expect(theme.appBarTheme.backgroundColor, scheme.surface);
        expect(theme.appBarTheme.elevation, 0);
        expect(theme.appBarTheme.foregroundColor, scheme.onSurface);
        expect(theme.appBarTheme.titleTextStyle, isNotNull);

        expect(theme.dialogTheme.backgroundColor, scheme.surfaceContainerHigh);
        expect(theme.dialogTheme.titleTextStyle?.color, scheme.onSurface);
        expect(
          theme.dialogTheme.contentTextStyle?.color,
          scheme.onSurfaceVariant,
        );

        expect(theme.dividerTheme.color, scheme.outlineVariant);
        expect(theme.dividerTheme.thickness, 1);

        expect(theme.listTileTheme.titleTextStyle?.color, scheme.onSurface);
        expect(
          theme.listTileTheme.subtitleTextStyle?.color,
          scheme.onSurfaceVariant,
        );

        expect(theme.switchTheme.thumbColor, isNotNull);
        expect(theme.switchTheme.trackColor, isNotNull);
        expect(theme.switchTheme.trackOutlineColor, isNotNull);
        expect(
          theme.switchTheme.trackColor!.resolve(const <WidgetState>{
            WidgetState.selected,
          }),
          scheme.primary,
        );
        expect(
          theme.switchTheme.thumbColor!.resolve(const <WidgetState>{
            WidgetState.selected,
          }),
          scheme.onPrimary,
        );

        expect(theme.checkboxTheme.fillColor, isNotNull);
        expect(
          theme.checkboxTheme.fillColor!.resolve(const <WidgetState>{
            WidgetState.selected,
          }),
          scheme.primary,
        );
        expect(theme.checkboxTheme.shape, isA<RoundedRectangleBorder>());

        expect(theme.radioTheme.fillColor, isNotNull);
        expect(
          theme.radioTheme.fillColor!.resolve(const <WidgetState>{
            WidgetState.selected,
          }),
          scheme.primary,
        );

        expect(theme.sliderTheme.activeTrackColor, scheme.primary);
        expect(theme.sliderTheme.thumbColor, scheme.primary);
        expect(
          theme.sliderTheme.inactiveTrackColor,
          scheme.surfaceContainerHighest,
        );

        expect(theme.tooltipTheme.decoration, isA<BoxDecoration>());
        expect(theme.tooltipTheme.textStyle?.color, scheme.onInverseSurface);

        expect(theme.popupMenuTheme.color, scheme.surfaceContainerHigh);
        expect(theme.popupMenuTheme.labelTextStyle, isNotNull);

        expect(theme.progressIndicatorTheme.color, scheme.primary);
        expect(theme.badgeTheme.backgroundColor, scheme.error);
        expect(theme.badgeTheme.textColor, scheme.onError);

        expect(theme.scrollbarTheme.thickness, isNotNull);
        expect(theme.scrollbarTheme.thumbColor, isNotNull);

        expect(theme.chipTheme.side?.color, scheme.outlineVariant);
        expect(theme.chipTheme.selectedColor, scheme.secondaryContainer);

        expect(
          theme.navigationRailTheme.selectedIconTheme?.color,
          scheme.onSecondaryContainer,
        );
        expect(
          theme.navigationRailTheme.unselectedIconTheme?.color,
          scheme.onSurfaceVariant,
        );
        expect(theme.navigationBarTheme.labelTextStyle, isNotNull);
        expect(theme.navigationBarTheme.iconTheme, isNotNull);

        expect(theme.textSelectionTheme.cursorColor, scheme.primary);
        expect(theme.textSelectionTheme.selectionColor, isNotNull);
      });
    }
  });

  group('типографика', () {
    for (final brightness in Brightness.values) {
      test('$brightness: согласованные веса, высоты строк и цвета', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;
        final text = theme.textTheme;

        expect(text.titleLarge?.fontWeight, FontWeight.w700);
        expect(text.titleMedium?.fontWeight, FontWeight.w600);
        expect(text.titleSmall?.fontWeight, FontWeight.w600);
        expect(text.headlineSmall?.fontWeight, FontWeight.w700);
        expect(text.labelLarge?.fontWeight, FontWeight.w600);
        expect(text.labelMedium?.fontWeight, FontWeight.w500);
        expect(text.bodyMedium?.height, greaterThanOrEqualTo(1.4));
        expect(text.bodyMedium?.color, scheme.onSurface);
        expect(text.bodyLarge?.color, scheme.onSurface);
        expect(text.headlineSmall?.color, scheme.onSurface);
        expect(text.labelLarge?.color, scheme.onSurface);
      });
    }
  });

  group('контрастность (WCAG AA ≥ 4.5)', () {
    for (final brightness in Brightness.values) {
      test('$brightness: основные пары ColorScheme для всех акцентов', () {
        for (final accent in lanSyncAccentColors.keys) {
          final scheme = buildLanSyncTheme(
            brightness,
            accent: accent,
          ).colorScheme;
          final pairs = <(String, Color, Color)>[
            ('onSurface/surface', scheme.onSurface, scheme.surface),
            (
              'onSurface/surfaceContainerLow',
              scheme.onSurface,
              scheme.surfaceContainerLow,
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
          for (final pair in pairs) {
            _expectReadable(pair.$2, pair.$3, '$accent ${pair.$1}');
          }
        }
      });

      test('$brightness: семантические цвета статусов читаемы', () {
        final theme = buildLanSyncTheme(brightness);
        final scheme = theme.colorScheme;

        final colors = brightness == Brightness.dark
            ? LanSyncStatusColors.dark
            : LanSyncStatusColors.light;

        _expectReadable(colors.onSuccess, colors.success, 'onSuccess/success');
        _expectReadable(
          colors.onSuccessContainer,
          colors.successContainer,
          'onSuccessContainer/successContainer',
        );
        _expectReadable(colors.onWarning, colors.warning, 'onWarning/warning');
        _expectReadable(
          colors.onWarningContainer,
          colors.warningContainer,
          'onWarningContainer/warningContainer',
        );
        _expectReadable(colors.onInfo, colors.info, 'onInfo/info');
        _expectReadable(
          colors.onInfoContainer,
          colors.infoContainer,
          'onInfoContainer/infoContainer',
        );

        for (final surface in <Color>[
          scheme.surface,
          scheme.surfaceContainerLow,
        ]) {
          _expectReadable(colors.success, surface, 'success/surface');
          _expectReadable(colors.warning, surface, 'warning/surface');
          _expectReadable(colors.info, surface, 'info/surface');
        }
      });
    }
  });

  group('LanSyncStatusColors (ThemeExtension)', () {
    for (final brightness in Brightness.values) {
      test('$brightness: зарегистрирована в extensions', () {
        final theme = buildLanSyncTheme(brightness);
        final extension = theme.extension<LanSyncStatusColors>();
        expect(extension, isNotNull);
        final expected = brightness == Brightness.dark
            ? LanSyncStatusColors.dark
            : LanSyncStatusColors.light;
        expect(extension!.success, expected.success);
        expect(extension.onSuccess, expected.onSuccess);
        expect(extension.successContainer, expected.successContainer);
        expect(extension.onSuccessContainer, expected.onSuccessContainer);
        expect(extension.warning, expected.warning);
        expect(extension.onWarning, expected.onWarning);
        expect(extension.warningContainer, expected.warningContainer);
        expect(extension.onWarningContainer, expected.onWarningContainer);
        expect(extension.info, expected.info);
        expect(extension.onInfo, expected.onInfo);
        expect(extension.infoContainer, expected.infoContainer);
        expect(extension.onInfoContainer, expected.onInfoContainer);
      });
    }

    test('copyWith и lerp работают корректно', () {
      const replacement = Color(0xFF123456);
      final changed = LanSyncStatusColors.light.copyWith(success: replacement);
      expect(changed.success, replacement);
      expect(changed.onSuccess, LanSyncStatusColors.light.onSuccess);
      expect(changed.warning, LanSyncStatusColors.light.warning);
      expect(changed.infoContainer, LanSyncStatusColors.light.infoContainer);

      final mid = LanSyncStatusColors.light.lerp(LanSyncStatusColors.dark, 0.5);
      expect(
        mid.success,
        Color.lerp(
          LanSyncStatusColors.light.success,
          LanSyncStatusColors.dark.success,
          0.5,
        ),
      );
      expect(
        mid.infoContainer,
        Color.lerp(
          LanSyncStatusColors.light.infoContainer,
          LanSyncStatusColors.dark.infoContainer,
          0.5,
        ),
      );

      final same = LanSyncStatusColors.light.lerp(null, 0.5);
      expect(same.success, LanSyncStatusColors.light.success);
      expect(same.warning, LanSyncStatusColors.light.warning);
    });
  });

  group('виджеты с темой', () {
    testWidgets('LanSyncStatusColors.of берёт палитру из темы', (tester) async {
      LanSyncStatusColors? resolved;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLanSyncTheme(Brightness.dark),
          home: Builder(
            builder: (context) {
              resolved = LanSyncStatusColors.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolved, isNotNull);
      expect(resolved!.success, LanSyncStatusColors.dark.success);
      expect(resolved!.warning, LanSyncStatusColors.dark.warning);
      expect(resolved!.info, LanSyncStatusColors.dark.info);
    });

    testWidgets('основные компоненты собираются в light/dark без ошибок', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLanSyncTheme(brightness, accent: 'blue'),
            home: Scaffold(
              appBar: AppBar(title: const Text('LAN Sync')),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Text('Карточка'),
                      ),
                    ),
                    const TextField(
                      decoration: InputDecoration(
                        labelText: 'Имя',
                        helperText: 'Подсказка',
                      ),
                    ),
                    const TextField(
                      decoration: InputDecoration(
                        labelText: 'Ошибка',
                        errorText: 'Некорректное значение',
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton(onPressed: () {}, child: const Text('Ок')),
                        OutlinedButton(
                          onPressed: () {},
                          child: const Text('Отмена'),
                        ),
                        TextButton(onPressed: () {}, child: const Text('Ещё')),
                        ElevatedButton(
                          onPressed: () {},
                          child: const Text('Выше'),
                        ),
                        FilterChip(
                          label: const Text('Фильтр'),
                          selected: true,
                          onSelected: (_) {},
                        ),
                        ActionChip(
                          label: const Text('Действие'),
                          onPressed: () {},
                        ),
                      ],
                    ),
                    Switch(value: true, onChanged: (_) {}),
                    Checkbox(value: true, onChanged: (_) {}),
                    const SizedBox(
                      height: 4,
                      child: LinearProgressIndicator(value: 0.5),
                    ),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Badge(
                        label: Text('3'),
                        child: Icon(Icons.notifications),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SegmentedButton<int>(
                        segments: const <ButtonSegment<int>>[
                          ButtonSegment<int>(value: 1, label: Text('A')),
                          ButtonSegment<int>(value: 2, label: Text('B')),
                        ],
                        selected: const <int>{1},
                        onSelectionChanged: (_) {},
                      ),
                    ),
                    const SizedBox(
                      width: 320,
                      child: Slider(value: 0.5, onChanged: null),
                    ),
                    const SizedBox(
                      width: 320,
                      child: SearchBar(
                        hintText: 'Поиск',
                        leading: Icon(Icons.search),
                      ),
                    ),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: IconButton(
                        tooltip: 'Закрепить',
                        onPressed: null,
                        icon: Icon(Icons.push_pin_outlined),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'brightness=$brightness',
        );
      }
    });
  });
}
