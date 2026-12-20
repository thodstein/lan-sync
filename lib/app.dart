/// Корневой виджет приложения LAN Sync.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'ui/app_shell.dart';
import 'ui/theme.dart';

class LanSyncApp extends ConsumerWidget {
  const LanSyncApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'LAN Sync',
      debugShowCheckedModeBanner: false,
      theme: buildLanSyncTheme(Brightness.light),
      darkTheme: buildLanSyncTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: const LanSyncRoot(),
    );
  }
}
