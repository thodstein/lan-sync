import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/app.dart';
import 'package:lan_sync/core/auth/auth_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/ui/auth/lock_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/brand.dart';
import 'package:lan_sync/ui/widgets/expressive.dart';
import 'package:lan_sync/ui/widgets/onboarding_controller.dart';
import 'package:lan_sync/ui/widgets/onboarding_dialog.dart';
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

Future<void> _waitForGone(
  WidgetTester tester,
  Finder finder, {
  int attempts = 80,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (finder.evaluate().isEmpty) {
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

Future<void> _openOnboarding(
  WidgetTester tester,
  TestServices test, {
  OnboardingDirectoryPicker? pickDirectory,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) =>
                      OnboardingDialog(pickDirectory: pickDirectory),
                );
              },
              child: const Text('OPEN_ONBOARDING'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN_ONBOARDING'));
  await _flush(tester);
  await _waitFor(tester, find.text('Мастер настройки LAN Sync'));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('OnboardingController / OnboardingDraft', () {
    test('шаги, переходы, профили и сериализация профиля', () {
      final controller = OnboardingController();
      expect(controller.step, 0);
      expect(controller.isFirst, isTrue);
      expect(controller.isLast, isFalse);
      expect(controller.progress, closeTo(1 / 5, 0.0001));
      expect(controller.back(), isFalse);
      expect(controller.next(), isTrue);
      expect(controller.step, 1);
      expect(controller.progress, closeTo(2 / 5, 0.0001));
      controller.goTo(99);
      expect(controller.step, 4);
      expect(controller.isLast, isTrue);
      expect(controller.next(), isFalse);
      controller.reset();
      expect(controller.step, 0);

      controller
        ..setLanguage('en')
        ..setThemeMode('dark')
        ..setAccent('violet');
      expect(controller.draft.language, 'en');
      expect(controller.draft.themeMode, 'dark');
      expect(controller.draft.accent, 'violet');

      controller.applyProfile(OnboardingProfiles.work);
      expect(controller.draft.usageProfile, OnboardingProfiles.work);
      expect(controller.draft.categories, <String>{'documents', 'custom'});
      controller.toggleCategory('photos');
      expect(controller.draft.categories, contains('photos'));
      controller.setCategoryEnabled('custom', false);
      expect(controller.draft.categories, isNot(contains('custom')));

      controller
        ..setRootFolderPath('D:/Sync')
        ..setBandwidthLimit(10)
        ..setBatteryThreshold(40)
        ..setVideoOnlyWhileCharging(true)
        ..setBackupReminderEnabled(false)
        ..setBackupScheduleEnabled(true);

      final encoded = controller.draft.encode(completed: true);
      final decoded = jsonDecode(encoded) as Map<String, dynamic>;
      expect(decoded['version'], OnboardingController.version);
      expect(decoded['completed'], isTrue);
      expect(decoded['usageProfile'], 'work');
      final restored = OnboardingDraft.fromJson(decoded);
      expect(restored.language, 'en');
      expect(restored.themeMode, 'dark');
      expect(restored.accent, 'violet');
      expect(restored.usageProfile, 'work');
      expect(restored.categories, containsAll(<String>['documents', 'photos']));
      expect(restored.rootFolderPath, 'D:/Sync');
      expect(restored.bandwidthLimitMbPerSec, 10);
      expect(restored.batteryThreshold, 40);
      expect(restored.videoOnlyWhileCharging, isTrue);
      expect(restored.backupReminderEnabled, isFalse);
      expect(restored.backupScheduleEnabled, isTrue);

      final sanitized = OnboardingDraft.fromJson(<String, dynamic>{
        'language': 'xx',
        'themeMode': 'weird',
        'accent': 'nope',
        'usageProfile': 'unknown',
        'batteryThreshold': 500,
        'bandwidthLimitMbPerSec': -5,
      });
      expect(sanitized.language, 'system');
      expect(sanitized.themeMode, 'system');
      expect(sanitized.accent, 'teal');
      expect(sanitized.usageProfile, OnboardingProfiles.personal);
      expect(sanitized.batteryThreshold, 100);
      expect(sanitized.bandwidthLimitMbPerSec, 0);
    });
  });

  group('OnboardingDialog 2.0', () {
    testWidgets(
      'прохождение всех шагов сохраняет язык, тему, папки, лимиты, бэкапы и профиль',
      (tester) async {
        final test = await createTestServices(tester, isWindows: true);
        try {
          await _openOnboarding(
            tester,
            test,
            pickDirectory: () async => 'D:\\Picked',
          );
          expect(tester.takeException(), isNull);
          expect(find.text('Шаг 1 из 5'), findsOneWidget);
          expect(find.byType(OnboardingDialog), findsOneWidget);

          // Шаг 1: язык, тема, акцент.
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-language-en')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-theme-dark')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-accent-violet')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-next')),
          );
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('Шаг 2 из 5'), findsOneWidget);
          expect(find.text('Профиль и папки'), findsWidgets);

          // Шаг 2: профиль, категории, папка, лимиты.
          final rootField = find.byKey(
            const ValueKey<String>('onboarding-root-folder'),
          );
          await tester.ensureVisible(rootField);
          await tester.pump(const Duration(milliseconds: 80));
          await tester.enterText(rootField, 'D:\\Manual');
          await tester.pump(const Duration(milliseconds: 80));
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-pick-folder')),
          );
          await _flush(tester);
          expect(
            tester.widget<TextField>(rootField).controller?.text,
            'D:\\Picked',
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-profile-work')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-category-photos')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-bandwidth-10')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-battery-40')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-video-charging')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-next')),
          );
          expect(find.text('Шаг 3 из 5'), findsOneWidget);
          expect(find.text('Сопряжение устройств'), findsWidgets);
          expect(
            find.text('Открыть Устройства и безопасность'),
            findsOneWidget,
          );

          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-next')),
          );
          expect(find.text('Шаг 4 из 5'), findsOneWidget);
          expect(find.text('Резервные копии'), findsWidgets);
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-backup-schedule')),
          );
          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-next')),
          );
          expect(find.text('Шаг 5 из 5'), findsOneWidget);
          expect(find.text('Всё готово'), findsWidgets);
          expect(find.text('Чек-лист безопасности'), findsOneWidget);
          expect(find.text('Начать пользоваться'), findsOneWidget);
          expect(tester.takeException(), isNull);

          await _tap(
            tester,
            find.byKey(const ValueKey<String>('onboarding-finish')),
          );
          await _waitForGone(tester, find.byType(OnboardingDialog));
          await _flush(tester);
          expect(find.byType(OnboardingDialog), findsNothing);

          final db = test.services.db;
          expect(await db.getKv(KvKeys.onboardingSeen), 'true');
          expect(await db.getKv(KvKeys.onboardingVersion), '2');
          expect(await db.getKv(KvKeys.appLanguage), 'en');
          expect(await db.getKv(KvKeys.appThemeMode), 'dark');
          expect(await db.getKv(KvKeys.appAccent), 'violet');
          expect(await db.getKv(KvKeys.rootFolderPath), 'D:\\Picked');
          expect(await db.getKv(KvKeys.backupReminderEnabled), 'true');
          expect(await db.getKv(KvKeys.backupScheduleEnabled), 'true');

          final categoriesRaw = await db.getKv(KvKeys.enabledCategories);
          final categories = (jsonDecode(categoriesRaw!) as List)
              .map((item) => '$item')
              .toSet();
          expect(
            categories,
            containsAll(<String>['documents', 'custom', 'photos']),
          );
          expect(categories, isNot(contains('videos')));

          final settings = await db.getSettings();
          expect(settings.bandwidthLimitMbPerSec, 10);
          expect(settings.batteryThreshold, 40);
          expect(settings.syncVideoOnlyWhileCharging, isTrue);

          final profileRaw = await db.getKv(KvKeys.onboardingProfile);
          expect(profileRaw, isNotNull);
          final profile = jsonDecode(profileRaw!) as Map<String, dynamic>;
          expect(profile['version'], 2);
          expect(profile['completed'], isTrue);
          expect(profile['language'], 'en');
          expect(profile['themeMode'], 'dark');
          expect(profile['accent'], 'violet');
          expect(profile['usageProfile'], 'work');
          expect(profile['role'], 'work');
          expect(profile['rootFolderPath'], 'D:\\Picked');
          expect(profile['bandwidthLimitMbPerSec'], 10);
          expect(profile['batteryThreshold'], 40);
          expect(profile['videoOnlyWhileCharging'], isTrue);
          expect(profile['backupReminderEnabled'], isTrue);
          expect(profile['backupScheduleEnabled'], isTrue);
          expect(
            (profile['categories'] as List).map((item) => '$item'),
            containsAll(<String>['documents', 'custom', 'photos']),
          );

          final rules = await db.getRules();
          expect(rules, isNotEmpty);
          expect(
            (await db.getRuleForCategory(FileCategory.documents))!.enabled,
            isTrue,
          );
          expect(
            (await db.getRuleForCategory(FileCategory.photos))!.enabled,
            isTrue,
          );
          expect(
            (await db.getRuleForCategory(FileCategory.custom))!.enabled,
            isTrue,
          );
          expect(
            (await db.getRuleForCategory(FileCategory.videos))!.enabled,
            isFalse,
          );
          expect(
            (await db.getRuleForCategory(FileCategory.screenshots))!.enabled,
            isFalse,
          );
          expect(
            (await db.getRuleForCategory(FileCategory.documents))!
                .syncDeletions,
            isFalse,
          );
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets('пропуск сохраняет onboardingSeen/onboardingVersion', (
      tester,
    ) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        await _openOnboarding(tester, test);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('onboarding-skip')),
        );
        await _waitForGone(tester, find.byType(OnboardingDialog));
        await _flush(tester);
        final db = test.services.db;
        expect(await db.getKv(KvKeys.onboardingSeen), 'true');
        expect(await db.getKv(KvKeys.onboardingVersion), '2');
        final profile = jsonDecode(
          (await db.getKv(KvKeys.onboardingProfile))!,
        ) as Map<String, dynamic>;
        expect(profile['completed'], isFalse);
        expect(profile['version'], 2);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('загружает существующие настройки и поддерживает Назад', (
      tester,
    ) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final db = test.services.db;
        await tester.runAsync(() async {
          await db.setKv(KvKeys.appLanguage, 'de');
          await db.setKv(KvKeys.appThemeMode, 'dark');
          await db.setKv(KvKeys.appAccent, 'blue');
          await db.setKv(KvKeys.rootFolderPath, 'C:\\Sync');
          await db.setKv(
            KvKeys.enabledCategories,
            jsonEncode(<String>['documents']),
          );
          await db.setKv(KvKeys.backupReminderEnabled, 'false');
        });
        await _openOnboarding(tester, test);
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey<String>('onboarding-language-de')),
              )
              .selected,
          isTrue,
        );
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey<String>('onboarding-theme-dark')),
              )
              .selected,
          isTrue,
        );
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey<String>('onboarding-accent-blue')),
              )
              .selected,
          isTrue,
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('onboarding-next')),
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey<String>('onboarding-root-folder')),
              )
              .controller
              ?.text,
          'C:\\Sync',
        );
        expect(
          tester
              .widget<FilterChip>(
                find.byKey(
                  const ValueKey<String>('onboarding-category-documents'),
                ),
              )
              .selected,
          isTrue,
        );
        expect(
          tester
              .widget<FilterChip>(
                find.byKey(
                  const ValueKey<String>('onboarding-category-photos'),
                ),
              )
              .selected,
          isFalse,
        );
        // Назад возвращает на шаг 1 без потери выбора.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('onboarding-back')),
        );
        expect(find.text('Шаг 1 из 5'), findsOneWidget);
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey<String>('onboarding-language-de')),
              )
              .selected,
          isTrue,
        );
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });

  group('ThemeStudioDialog', () {
    testWidgets('сохраняет тему, акцент, значки и анимации; сброс работает', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      try {
        await tester.pumpWidget(
          testApp(
            test,
            Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showThemeStudioDialog(context),
                    child: const Text('OPEN_STUDIO'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OPEN_STUDIO'));
        await _flush(tester);
        await _waitFor(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-done')),
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(ThemeStudioDialog), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-mode-dark')),
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-accent-blue')),
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-icon-mono')),
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-motion')),
        );
        await _flush(tester);
        final db = test.services.db;
        expect(await db.getKv(KvKeys.appThemeMode), 'dark');
        expect(await db.getKv(KvKeys.appAccent), 'blue');
        expect(await db.getKv(KvKeys.appIconVariant), 'mono');
        expect(await db.getKv(KvKeys.appMotionEnabled), 'false');

        // Предпросмотр применяет выбранный вариант значков.
        final scopes = tester
            .widgetList<LanSyncAppearanceScope>(
              find.byType(LanSyncAppearanceScope),
            )
            .toList();
        expect(scopes.any((scope) => scope.iconVariant == 'mono'), isTrue);
        expect(scopes.any((scope) => !scope.motionEnabled), isTrue);

        // Сброс возвращает значения по умолчанию.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-reset')),
        );
        await _flush(tester);
        expect(await db.getKv(KvKeys.appThemeMode), 'system');
        expect(await db.getKv(KvKeys.appAccent), 'teal');
        expect(await db.getKv(KvKeys.appIconVariant), 'brand');
        expect(await db.getKv(KvKeys.appMotionEnabled), 'true');

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('theme-studio-done')),
        );
        await _flush(tester);
        expect(find.byType(ThemeStudioDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });

  group('LanSyncApp: тема, значки, reduce motion и бренд', () {
    testWidgets(
      'применяет тему/акцент/вариант значков и отключает анимации при appMotionEnabled=false',
      (tester) async {
        final test = await createTestServices(tester, isWindows: true);
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appServicesProvider.overrideWithValue(test.services),
                authStateProvider.overrideWith(
                  (ref) => Stream<AuthState>.value(
                    const AuthState(
                      status: AuthStatus.locked,
                      initializing: false,
                    ),
                  ),
                ),
                appLanguageProvider.overrideWith(
                  (ref) => Stream<String?>.value('ru'),
                ),
                appThemeModeProvider.overrideWith(
                  (ref) => Stream<String?>.value('light'),
                ),
                appAccentProvider.overrideWith(
                  (ref) => Stream<String?>.value('blue'),
                ),
                appIconVariantProvider.overrideWith(
                  (ref) => Stream<String?>.value('mono'),
                ),
                appMotionEnabledProvider.overrideWith(
                  (ref) => Stream<String?>.value('false'),
                ),
              ],
              child: const LanSyncApp(),
            ),
          );
          await _flush(tester);
          expect(tester.takeException(), isNull);

          final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
          final expectedLight = buildLanSyncTheme(
            Brightness.light,
            accent: 'blue',
          );
          expect(app.themeMode, ThemeMode.light);
          expect(
            app.theme?.colorScheme.primary,
            expectedLight.colorScheme.primary,
          );
          expect(app.themeAnimationDuration, Duration.zero);

          final scope = tester.widget<LanSyncAppearanceScope>(
            find.byType(LanSyncAppearanceScope),
          );
          expect(scope.iconVariant, 'mono');
          expect(scope.motionEnabled, isFalse);

          await _waitFor(tester, find.byType(LockScreen));
          final media = MediaQuery.of(tester.element(find.byType(LockScreen)));
          expect(media.disableAnimations, isTrue);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets('варианты LanSyncBrandMark различаются иконками', (
      tester,
    ) async {
      Future<void> pumpVariant(String variant) {
        return tester.pumpWidget(
          MaterialApp(
            theme: buildLanSyncTheme(Brightness.light),
            home: LanSyncAppearanceScope(
              iconVariant: variant,
              motionEnabled: true,
              child: const Scaffold(
                body: Center(child: LanSyncBrandMark(size: 48)),
              ),
            ),
          ),
        );
      }

      await pumpVariant(LanSyncIconVariants.brand);
      expect(find.byIcon(Icons.sync_lock_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpVariant(LanSyncIconVariants.mono);
      expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpVariant(LanSyncIconVariants.classic);
      expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lanSyncReduceMotion учитывает MediaQuery и scope', (
      tester,
    ) async {
      bool? systemValue;
      bool? scopeValue;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (outer) => MediaQuery(
              data: MediaQuery.of(outer).copyWith(disableAnimations: true),
              child: Builder(
                builder: (context) {
                  systemValue = lanSyncReduceMotion(context);
                  return LanSyncAppearanceScope(
                    iconVariant: LanSyncIconVariants.brand,
                    motionEnabled: false,
                    child: Builder(
                      builder: (inner) {
                        scopeValue = lanSyncReduceMotion(inner);
                        return const SizedBox.shrink();
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(systemValue, isTrue);
      expect(scopeValue, isTrue);
    });
  });
}
