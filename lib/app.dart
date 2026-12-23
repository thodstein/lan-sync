/// Корневой виджет приложения LAN Sync.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n/l10n.dart';
import 'ui/app_shell.dart';
import 'ui/providers.dart';
import 'ui/theme.dart';

class LanSyncApp extends ConsumerWidget {
  const LanSyncApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language =
        ref.watch(appLanguageProvider).asData?.value ?? AppLanguage.system;
    final themeModeRaw =
        ref.watch(appThemeModeProvider).asData?.value ?? 'system';
    final accent = ref.watch(appAccentProvider).asData?.value ?? 'teal';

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

    return MaterialApp(
      title: 'LAN Sync',
      debugShowCheckedModeBanner: false,
      theme: buildLanSyncTheme(Brightness.light, accent: accent),
      darkTheme: buildLanSyncTheme(Brightness.dark, accent: accent),
      themeMode: themeMode,
      locale: locale,
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const LanSyncRoot(),
    );
  }
}
