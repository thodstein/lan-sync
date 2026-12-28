/// Тема оформления LAN Sync (Material 3): светлая/тёмная тема и акценты.
library;

import 'l10n_ui.dart';

const Color _brandSeed = Color(0xFF00695C);

/// Контраст двух цветов по WCAG 2.x: `(L1 + 0.05) / (L2 + 0.05)`.
///
/// Используется в аудите доступности (обычный текст ≥ 4.5:1, крупный
/// текст/иконки ≥ 3:1).
double lanSyncContrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la >= lb ? la : lb;
  final darker = la >= lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// Доступные акцентные палитры (ключ хранится в KeyValueStore).
const Map<String, Color> lanSyncAccentColors = <String, Color>{
  'teal': Color(0xFF00695C),
  'blue': Color(0xFF1565C0),
  'indigo': Color(0xFF3949AB),
  'violet': Color(0xFF7B1FA2),
  'orange': Color(0xFFE65100),
};

/// Варианты стиля значков/логотипа внутри приложения (KeyValueStore).
class LanSyncIconVariants {
  LanSyncIconVariants._();

  static const String brand = 'brand';
  static const String mono = 'mono';
  static const String classic = 'classic';

  static const List<String> values = <String>[brand, mono, classic];

  static String normalize(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    return values.contains(value) ? value : brand;
  }
}

/// Экспрессивные токены форм/градиентов/движения LAN Sync.
///
/// Подключены как [ThemeExtension] в [buildLanSyncTheme]; значения совпадают
/// с радиусом и акцентами компонентных тем, чтобы новые экраны и студия темы
/// использовали единую шкалу.
class LanSyncThemeTokens extends ThemeExtension<LanSyncThemeTokens> {
  const LanSyncThemeTokens({
    required this.cardRadius,
    required this.dialogRadius,
    required this.controlRadius,
    required this.chipRadius,
    required this.focusRingWidth,
    required this.motionFastMs,
    required this.motionMediumMs,
    required this.brandSeed,
    required this.gradientStart,
    required this.gradientEnd,
  });

  final double cardRadius;
  final double dialogRadius;
  final double controlRadius;
  final double chipRadius;
  final double focusRingWidth;
  final int motionFastMs;
  final int motionMediumMs;
  final Color brandSeed;
  final Color gradientStart;
  final Color gradientEnd;

  static LanSyncThemeTokens of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<LanSyncThemeTokens>() ??
        (theme.brightness == Brightness.dark
            ? LanSyncThemeTokens.forScheme(theme.colorScheme, dark: true)
            : LanSyncThemeTokens.forScheme(theme.colorScheme, dark: false));
  }

  static LanSyncThemeTokens forScheme(
    ColorScheme scheme, {
    required bool dark,
  }) {
    return LanSyncThemeTokens(
      cardRadius: 16,
      dialogRadius: 20,
      controlRadius: 12,
      chipRadius: 10,
      focusRingWidth: 2,
      motionFastMs: 120,
      motionMediumMs: 240,
      brandSeed: scheme.primary,
      gradientStart: scheme.primaryContainer,
      gradientEnd: scheme.tertiaryContainer,
    );
  }

  @override
  LanSyncThemeTokens copyWith({
    double? cardRadius,
    double? dialogRadius,
    double? controlRadius,
    double? chipRadius,
    double? focusRingWidth,
    int? motionFastMs,
    int? motionMediumMs,
    Color? brandSeed,
    Color? gradientStart,
    Color? gradientEnd,
  }) {
    return LanSyncThemeTokens(
      cardRadius: cardRadius ?? this.cardRadius,
      dialogRadius: dialogRadius ?? this.dialogRadius,
      controlRadius: controlRadius ?? this.controlRadius,
      chipRadius: chipRadius ?? this.chipRadius,
      focusRingWidth: focusRingWidth ?? this.focusRingWidth,
      motionFastMs: motionFastMs ?? this.motionFastMs,
      motionMediumMs: motionMediumMs ?? this.motionMediumMs,
      brandSeed: brandSeed ?? this.brandSeed,
      gradientStart: gradientStart ?? this.gradientStart,
      gradientEnd: gradientEnd ?? this.gradientEnd,
    );
  }

  @override
  LanSyncThemeTokens lerp(ThemeExtension<LanSyncThemeTokens>? other, double t) {
    if (other is! LanSyncThemeTokens) {
      return this;
    }
    return LanSyncThemeTokens(
      cardRadius: cardRadius + (other.cardRadius - cardRadius) * t,
      dialogRadius: dialogRadius + (other.dialogRadius - dialogRadius) * t,
      controlRadius: controlRadius + (other.controlRadius - controlRadius) * t,
      chipRadius: chipRadius + (other.chipRadius - chipRadius) * t,
      focusRingWidth:
          focusRingWidth + (other.focusRingWidth - focusRingWidth) * t,
      motionFastMs: (motionFastMs + (other.motionFastMs - motionFastMs) * t)
          .round(),
      motionMediumMs:
          (motionMediumMs + (other.motionMediumMs - motionMediumMs) * t)
              .round(),
      brandSeed: Color.lerp(brandSeed, other.brandSeed, t)!,
      gradientStart: Color.lerp(gradientStart, other.gradientStart, t)!,
      gradientEnd: Color.lerp(gradientEnd, other.gradientEnd, t)!,
    );
  }
}

/// Плавный переход страниц (fade + лёгкий сдвиг), уважающий reduce motion:
/// при `MediaQuery.disableAnimations` переходы отключаются.
class LanSyncPageTransitionsBuilder extends PageTransitionsBuilder {
  const LanSyncPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return child;
    }
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

/// Семантические цвета статусов (успех / предупреждение / информация),
/// которых нет в стандартной [ColorScheme].
///
/// Подключены как [ThemeExtension] в результате [buildLanSyncTheme]; получить
/// их можно через `Theme.of(context).extension<LanSyncStatusColors>()` или
/// [LanSyncStatusColors.of]. Для обеих тем подобраны контрастные пары
/// (`color` на `surface` и `on*` на соответствующем цвете/контейнере).
class LanSyncStatusColors extends ThemeExtension<LanSyncStatusColors> {
  const LanSyncStatusColors({
    required this.success,
    required this.onSuccess,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.onWarning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.info,
    required this.onInfo,
    required this.infoContainer,
    required this.onInfoContainer,
  });

  /// Палитра для светлой темы.
  static const LanSyncStatusColors light = LanSyncStatusColors(
    success: Color(0xFF1B5E20),
    onSuccess: Color(0xFFFFFFFF),
    successContainer: Color(0xFFD7F2DC),
    onSuccessContainer: Color(0xFF0B3D1A),
    warning: Color(0xFF7A4100),
    onWarning: Color(0xFFFFFFFF),
    warningContainer: Color(0xFFFFE7C2),
    onWarningContainer: Color(0xFF3D2200),
    info: Color(0xFF0D47A1),
    onInfo: Color(0xFFFFFFFF),
    infoContainer: Color(0xFFD9E8FF),
    onInfoContainer: Color(0xFF0A2E5C),
  );

  /// Палитра для тёмной темы.
  static const LanSyncStatusColors dark = LanSyncStatusColors(
    success: Color(0xFF7BD88F),
    onSuccess: Color(0xFF003915),
    successContainer: Color(0xFF14512A),
    onSuccessContainer: Color(0xFFC2F5CD),
    warning: Color(0xFFFFC46B),
    onWarning: Color(0xFF3D2200),
    warningContainer: Color(0xFF5C3A00),
    onWarningContainer: Color(0xFFFFE0B2),
    info: Color(0xFF9CC9FF),
    onInfo: Color(0xFF0A2E5C),
    infoContainer: Color(0xFF15406E),
    onInfoContainer: Color(0xFFD6E8FF),
  );

  /// Основной цвет успеха (иконки/акцент текста на surface).
  final Color success;
  final Color onSuccess;
  final Color successContainer;
  final Color onSuccessContainer;

  /// Основной цвет предупреждения.
  final Color warning;
  final Color onWarning;
  final Color warningContainer;
  final Color onWarningContainer;

  /// Основной информационный цвет.
  final Color info;
  final Color onInfo;
  final Color infoContainer;
  final Color onInfoContainer;

  /// Возвращает палитру статусов из текущей темы с безопасным fallback.
  static LanSyncStatusColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<LanSyncStatusColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  LanSyncStatusColors copyWith({
    Color? success,
    Color? onSuccess,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? onWarning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? info,
    Color? onInfo,
    Color? infoContainer,
    Color? onInfoContainer,
  }) {
    return LanSyncStatusColors(
      success: success ?? this.success,
      onSuccess: onSuccess ?? this.onSuccess,
      successContainer: successContainer ?? this.successContainer,
      onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
      warning: warning ?? this.warning,
      onWarning: onWarning ?? this.onWarning,
      warningContainer: warningContainer ?? this.warningContainer,
      onWarningContainer: onWarningContainer ?? this.onWarningContainer,
      info: info ?? this.info,
      onInfo: onInfo ?? this.onInfo,
      infoContainer: infoContainer ?? this.infoContainer,
      onInfoContainer: onInfoContainer ?? this.onInfoContainer,
    );
  }

  @override
  LanSyncStatusColors lerp(
    ThemeExtension<LanSyncStatusColors>? other,
    double t,
  ) {
    if (other is! LanSyncStatusColors) return this;
    return LanSyncStatusColors(
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      onSuccessContainer: Color.lerp(
        onSuccessContainer,
        other.onSuccessContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      onWarning: Color.lerp(onWarning, other.onWarning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      info: Color.lerp(info, other.info, t)!,
      onInfo: Color.lerp(onInfo, other.onInfo, t)!,
      infoContainer: Color.lerp(infoContainer, other.infoContainer, t)!,
      onInfoContainer: Color.lerp(onInfoContainer, other.onInfoContainer, t)!,
    );
  }
}

/// Аккуратная типографика без внешних шрифтов: выверенные вес, межстрочный
/// интервал и трекинг для заголовков, основного текста и подписей.
TextTheme _buildTextTheme(ThemeData base, ColorScheme scheme) {
  final text = base.textTheme.apply(
    bodyColor: scheme.onSurface,
    displayColor: scheme.onSurface,
  );
  return text.copyWith(
    displayLarge: text.displayLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.12,
      letterSpacing: -0.5,
    ),
    displayMedium: text.displayMedium?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.16,
      letterSpacing: -0.5,
    ),
    displaySmall: text.displaySmall?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.2,
      letterSpacing: -0.4,
    ),
    headlineLarge: text.headlineLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.2,
      letterSpacing: -0.4,
    ),
    headlineMedium: text.headlineMedium?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.24,
      letterSpacing: -0.3,
    ),
    headlineSmall: text.headlineSmall?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.28,
      letterSpacing: -0.2,
    ),
    titleLarge: text.titleLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.28,
      letterSpacing: -0.1,
    ),
    titleMedium: text.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.32,
      letterSpacing: 0,
    ),
    titleSmall: text.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.36,
      letterSpacing: 0.1,
    ),
    bodyLarge: text.bodyLarge?.copyWith(height: 1.5, letterSpacing: 0.1),
    bodyMedium: text.bodyMedium?.copyWith(height: 1.45, letterSpacing: 0.1),
    bodySmall: text.bodySmall?.copyWith(height: 1.4, letterSpacing: 0.15),
    labelLarge: text.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.3,
      letterSpacing: 0.15,
    ),
    labelMedium: text.labelMedium?.copyWith(
      fontWeight: FontWeight.w500,
      height: 1.3,
      letterSpacing: 0.2,
    ),
    labelSmall: text.labelSmall?.copyWith(
      fontWeight: FontWeight.w500,
      height: 1.35,
      letterSpacing: 0.3,
    ),
  );
}

/// Светлая/тёмная тема Material 3 на основе фирменного цвета/акцента.
ThemeData buildLanSyncTheme(Brightness brightness, {String accent = 'teal'}) {
  final seed = lanSyncAccentColors[accent] ?? _brandSeed;
  final isDark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: brightness);

  // Базовые текстовые стили платформы (Typography.material2021) без внешних
  // шрифтов; цвета берём из сгенерированной схемы.
  final base = ThemeData(
    brightness: brightness,
    useMaterial3: true,
    colorScheme: scheme,
  );
  final textTheme = _buildTextTheme(base, scheme);
  final buttonTextStyle = textTheme.labelLarge?.copyWith(
    fontWeight: FontWeight.w600,
    letterSpacing: 0.15,
  );

  final statusColors = isDark
      ? LanSyncStatusColors.dark
      : LanSyncStatusColors.light;
  final tokens = LanSyncThemeTokens.forScheme(scheme, dark: isDark);

  const inputRadius = BorderRadius.all(Radius.circular(12));
  const cardRadius = BorderRadius.all(Radius.circular(16));
  const dialogRadius = BorderRadius.all(Radius.circular(20));
  const chipRadius = BorderRadius.all(Radius.circular(10));
  const controlRadius = BorderRadius.all(Radius.circular(12));

  final mutedText = scheme.onSurface.withValues(alpha: 0.38);
  final subtleBorder = scheme.onSurface.withValues(alpha: 0.12);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    textTheme: textTheme,
    extensions: <ThemeExtension<dynamic>>[statusColors, tokens],
    focusColor: scheme.primary.withValues(alpha: 0.16),
    hoverColor: scheme.onSurface.withValues(alpha: 0.06),
    highlightColor: scheme.primary.withValues(alpha: 0.10),
    splashColor: scheme.primary.withValues(alpha: 0.12),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.android: LanSyncPageTransitionsBuilder(),
        TargetPlatform.windows: LanSyncPageTransitionsBuilder(),
        TargetPlatform.linux: LanSyncPageTransitionsBuilder(),
        TargetPlatform.macOS: LanSyncPageTransitionsBuilder(),
        TargetPlatform.iOS: LanSyncPageTransitionsBuilder(),
        TargetPlatform.fuchsia: LanSyncPageTransitionsBuilder(),
      },
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: scheme.primary,
      selectionColor: scheme.primary.withValues(alpha: 0.3),
      selectionHandleColor: scheme.primary,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 2,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      iconTheme: IconThemeData(color: scheme.onSurface),
      actionsIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: cardRadius,
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: const RoundedRectangleBorder(borderRadius: dialogRadius),
      iconColor: scheme.primary,
      titleTextStyle: textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      contentTextStyle: textTheme.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        height: 1.45,
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      isDense: true,
      labelStyle: WidgetStateTextStyle.resolveWith((states) {
        final Color color;
        if (states.contains(WidgetState.disabled)) {
          color = mutedText;
        } else if (states.contains(WidgetState.error)) {
          color = scheme.error;
        } else {
          color = scheme.onSurfaceVariant;
        }
        return (textTheme.bodyLarge ?? const TextStyle()).copyWith(
          color: color,
        );
      }),
      floatingLabelStyle: WidgetStateTextStyle.resolveWith((states) {
        final Color color;
        if (states.contains(WidgetState.disabled)) {
          color = mutedText;
        } else if (states.contains(WidgetState.error)) {
          color = scheme.error;
        } else if (states.contains(WidgetState.focused)) {
          color = scheme.primary;
        } else {
          color = scheme.onSurfaceVariant;
        }
        return (textTheme.bodyMedium ?? const TextStyle()).copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        );
      }),
      hintStyle: textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
      helperStyle: textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      errorStyle: textTheme.bodySmall?.copyWith(
        color: scheme.error,
        fontWeight: FontWeight.w500,
      ),
      border: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: scheme.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: scheme.error, width: 2),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: subtleBorder),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        minimumSize: const Size(64, 44),
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        minimumSize: const Size(64, 44),
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        elevation: 1,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        minimumSize: const Size(64, 44),
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: controlRadius),
        ),
        visualDensity: VisualDensity.standard,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: controlRadius),
        ),
        textStyle: WidgetStatePropertyAll<TextStyle?>(buttonTextStyle),
        visualDensity: VisualDensity.standard,
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surface,
      elevation: 0,
      useIndicator: true,
      indicatorColor: scheme.secondaryContainer,
      indicatorShape: const RoundedRectangleBorder(borderRadius: controlRadius),
      selectedIconTheme: IconThemeData(
        color: scheme.onSecondaryContainer,
        size: 24,
      ),
      unselectedIconTheme: IconThemeData(
        color: scheme.onSurfaceVariant,
        size: 24,
      ),
      selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurface,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.secondaryContainer,
      indicatorShape: const RoundedRectangleBorder(borderRadius: controlRadius),
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>((states) {
        final selected = states.contains(WidgetState.selected);
        return textTheme.labelMedium?.copyWith(
          color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData?>((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected
              ? scheme.onSecondaryContainer
              : scheme.onSurfaceVariant,
          size: 24,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      shape: const RoundedRectangleBorder(borderRadius: chipRadius),
      side: BorderSide(color: scheme.outlineVariant),
      backgroundColor: Colors.transparent,
      selectedColor: scheme.secondaryContainer,
      disabledColor: scheme.onSurface.withValues(alpha: 0.08),
      checkmarkColor: scheme.onSecondaryContainer,
      labelStyle: textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w500,
        color: WidgetStateColor.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return mutedText;
          if (states.contains(WidgetState.selected)) {
            return scheme.onSecondaryContainer;
          }
          return scheme.onSurfaceVariant;
        }),
      ),
      secondaryLabelStyle: textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return states.contains(WidgetState.selected)
              ? mutedText
              : scheme.outline.withValues(alpha: 0.6);
        }
        return states.contains(WidgetState.selected)
            ? scheme.onPrimary
            : scheme.outline;
      }),
      trackColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return states.contains(WidgetState.selected)
              ? scheme.onSurface.withValues(alpha: 0.12)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.6);
        }
        return states.contains(WidgetState.selected)
            ? scheme.primary
            : scheme.surfaceContainerHighest;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) return Colors.transparent;
        return states.contains(WidgetState.disabled)
            ? subtleBorder
            : scheme.outline;
      }),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(4)),
      ),
      fillColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return states.contains(WidgetState.selected)
              ? scheme.onSurface.withValues(alpha: 0.38)
              : Colors.transparent;
        }
        return states.contains(WidgetState.selected)
            ? scheme.primary
            : Colors.transparent;
      }),
      checkColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return states.contains(WidgetState.selected) ? scheme.surface : null;
        }
        return scheme.onPrimary;
      }),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primary.withValues(alpha: 0.12);
        }
        return scheme.onSurface.withValues(alpha: 0.08);
      }),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return mutedText;
        return states.contains(WidgetState.selected)
            ? scheme.primary
            : scheme.onSurfaceVariant;
      }),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primary.withValues(alpha: 0.12);
        }
        return scheme.onSurface.withValues(alpha: 0.08);
      }),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.surfaceContainerHighest,
      thumbColor: scheme.primary,
      overlayColor: scheme.primary.withValues(alpha: 0.12),
      valueIndicatorColor: scheme.primary,
      valueIndicatorTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onPrimary,
        fontWeight: FontWeight.w600,
      ),
    ),
    listTileTheme: ListTileThemeData(
      minVerticalPadding: 8,
      shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      iconColor: scheme.onSurfaceVariant,
      textColor: scheme.onSurface,
      selectedColor: scheme.primary,
      selectedTileColor: scheme.primary.withValues(alpha: 0.08),
      titleTextStyle: textTheme.bodyLarge?.copyWith(
        color: scheme.onSurface,
        fontWeight: FontWeight.w500,
      ),
      subtitleTextStyle: textTheme.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        height: 1.4,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      space: 24,
      thickness: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: textTheme.bodyMedium?.copyWith(
        color: scheme.onInverseSurface,
        height: 1.4,
      ),
      actionTextColor: scheme.inversePrimary,
      disabledActionTextColor: scheme.onInverseSurface.withValues(alpha: 0.38),
      elevation: 3,
      shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: textTheme.bodySmall?.copyWith(
        color: scheme.onInverseSurface,
        fontWeight: FontWeight.w500,
        height: 1.3,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      waitDuration: const Duration(milliseconds: 400),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      textStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      labelTextStyle: WidgetStatePropertyAll<TextStyle?>(
        textTheme.labelLarge?.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
      ),
      iconColor: scheme.onSurfaceVariant,
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll<Color?>(
          scheme.surfaceContainer,
        ),
        surfaceTintColor: const WidgetStatePropertyAll<Color?>(
          Colors.transparent,
        ),
        elevation: const WidgetStatePropertyAll<double?>(3),
        shape: const WidgetStatePropertyAll<OutlinedBorder?>(
          RoundedRectangleBorder(borderRadius: controlRadius),
        ),
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry?>(
          EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        ),
      ),
    ),
    searchBarTheme: SearchBarThemeData(
      elevation: const WidgetStatePropertyAll<double?>(0),
      backgroundColor: WidgetStatePropertyAll<Color?>(
        scheme.surfaceContainerHigh,
      ),
      shadowColor: const WidgetStatePropertyAll<Color?>(Colors.transparent),
      surfaceTintColor: const WidgetStatePropertyAll<Color?>(
        Colors.transparent,
      ),
      side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
        if (states.contains(WidgetState.focused)) {
          return BorderSide(color: scheme.primary, width: 2);
        }
        return BorderSide(color: scheme.outlineVariant);
      }),
      shape: const WidgetStatePropertyAll<OutlinedBorder>(
        RoundedRectangleBorder(borderRadius: controlRadius),
      ),
      textStyle: WidgetStatePropertyAll<TextStyle?>(
        textTheme.bodyLarge?.copyWith(color: scheme.onSurface),
      ),
      hintStyle: WidgetStatePropertyAll<TextStyle?>(
        textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
      ),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry?>(
        EdgeInsets.symmetric(horizontal: 12),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
      circularTrackColor: scheme.primary.withValues(alpha: 0.12),
      linearMinHeight: 4,
      borderRadius: const BorderRadius.all(Radius.circular(4)),
    ),
    badgeTheme: BadgeThemeData(
      backgroundColor: scheme.error,
      textColor: scheme.onError,
      textStyle: textTheme.labelSmall?.copyWith(
        color: scheme.onError,
        fontWeight: FontWeight.w700,
        height: 1.1,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 5),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      modalBackgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalElevation: 2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      showDragHandle: true,
      dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.4),
      clipBehavior: Clip.antiAlias,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll<double?>(8),
      radius: const Radius.circular(4),
      crossAxisMargin: 2,
      interactive: true,
      thumbColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.dragged) ||
            states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.pressed)) {
          return scheme.onSurface.withValues(alpha: 0.55);
        }
        return scheme.onSurface.withValues(alpha: 0.35);
      }),
      trackColor: WidgetStatePropertyAll<Color?>(
        scheme.surfaceContainerHighest.withValues(alpha: 0.4),
      ),
    ),
  );
}
