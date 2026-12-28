/// Корневой виджет приложения LAN Sync.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/database/app_database.dart';
import 'l10n/l10n.dart';
import 'ui/app_shell.dart';
import 'ui/providers.dart';
import 'ui/theme.dart';
import 'ui/widgets/brand.dart';

/// Вариант значков в интерфейсе (`brand` / `mono` / `classic`).
final appIconVariantProvider = StreamProvider<String?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.appIconVariant);
});

/// Плавность анимаций интерфейса (`true`/`false`, по умолчанию включена).
final appMotionEnabledProvider = StreamProvider<String?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.appMotionEnabled);
});

class LanSyncApp extends ConsumerWidget {
  const LanSyncApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language =
        ref.watch(appLanguageProvider).asData?.value ?? AppLanguage.system;
    final themeModeRaw =
        ref.watch(appThemeModeProvider).asData?.value ?? 'system';
    final accent = ref.watch(appAccentProvider).asData?.value ?? 'teal';
    final iconVariant = LanSyncIconVariants.normalize(
      ref.watch(appIconVariantProvider).asData?.value,
    );
    final motionEnabled =
        ref.watch(appMotionEnabledProvider).asData?.value != 'false';

    final Locale? locale;
    switch (language) {
      case AppLanguage.english:
        locale = const Locale('en');
      case AppLanguage.russian:
        locale = const Locale('ru');
      case AppLanguage.german:
        locale = const Locale('de');
      case AppLanguage.spanish:
        locale = const Locale('es');
      default:
        locale = null;
    }

    final ThemeMode themeMode;
    switch (themeModeRaw) {
      case 'light':
        themeMode = ThemeMode.light;
      case 'dark':
        themeMode = ThemeMode.dark;
      default:
        themeMode = ThemeMode.system;
    }

    final systemReduceMotion = MediaQuery.maybeDisableAnimationsOf(context);
    final animationDuration = (motionEnabled && !(systemReduceMotion ?? false))
        ? const Duration(milliseconds: 240)
        : Duration.zero;

    return MaterialApp(
      title: 'LAN Sync',
      debugShowCheckedModeBanner: false,
      theme: buildLanSyncTheme(Brightness.light, accent: accent),
      darkTheme: buildLanSyncTheme(Brightness.dark, accent: accent),
      themeMode: themeMode,
      themeAnimationDuration: animationDuration,
      themeAnimationCurve: Curves.easeOutCubic,
      locale: locale,
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (builderContext, child) {
        final media = MediaQuery.maybeOf(builderContext);
        final reduceMotion =
            !motionEnabled || (media?.disableAnimations ?? false);
        final content = LanSyncAppearanceScope(
          iconVariant: iconVariant,
          motionEnabled: !reduceMotion,
          child: child ?? const SizedBox.shrink(),
        );
        if (media == null) {
          return content;
        }
        return MediaQuery(
          data: media.copyWith(disableAnimations: reduceMotion),
          child: content,
        );
      },
      home: const LanSyncRoot(),
    );
  }
}
