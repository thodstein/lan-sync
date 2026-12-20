/// Тема оформления LAN Sync (Material 3): светлая/тёмная тема и акценты.
library;

import 'l10n_ui.dart';

const Color _brandSeed = Color(0xFF00695C);

/// Доступные акцентные палитры (ключ хранится в KeyValueStore).
const Map<String, Color> lanSyncAccentColors = <String, Color>{
  'teal': Color(0xFF00695C),
  'blue': Color(0xFF1565C0),
  'indigo': Color(0xFF3949AB),
  'violet': Color(0xFF7B1FA2),
  'orange': Color(0xFFE65100),
};

/// Светлая/тёмная тема Material 3 на основе фирменного цвета/акцента.
ThemeData buildLanSyncTheme(Brightness brightness, {String accent = 'teal'}) {
  final seed = lanSyncAccentColors[accent] ?? _brandSeed;
  final scheme = ColorScheme.fromSeed(
    seedColor: seed,
    brightness: brightness,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 2,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      isDense: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 24),
    listTileTheme: const ListTileThemeData(
      minVerticalPadding: 8,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      side: BorderSide(color: scheme.outlineVariant),
    ),
  );
}
