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

/// Шкала отступов LAN Sync (логические пиксели). Единая сетка 4/8/12/16/24/32.
class LanSyncSpacing {
  LanSyncSpacing._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;

  /// Стандартный внешний отступ экранных секций.
  static const EdgeInsets screen = EdgeInsets.fromLTRB(16, 12, 16, 4);

  /// Внутренний отступ карточек.
  static const EdgeInsets card = EdgeInsets.all(20);
}

/// Токены высот, подъёмов (elevation) и минимальных тач-таргетов.
class LanSyncElevation {
  LanSyncElevation._();

  static const double flat = 0;
  static const double raised = 1;
  static const double overlay = 3;
  static const double dialog = 3;
  static const double minTouchTarget = 44;
  static const double minNavigationTarget = 48;
}

/// Токены движения: длительности и кривые (совместимы с reduce motion).
class LanSyncMotion {
  LanSyncMotion._();

  static const Duration instant = Duration.zero;
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration medium = Duration(milliseconds: 240);
  static const Duration slow = Duration(milliseconds: 360);

  /// Стандартная кривая Material 3 (плавный выход).
  static const Curve standard = Cubic(0.2, 0.0, 0.0, 1.0);

  /// Акцентная кривая для hero/бренд-элементов.
  static const Curve emphasized = Cubic(0.05, 0.7, 0.1, 1.0);

  /// Кривая ухода/сворачивания.
  static const Curve exit = Cubic(0.3, 0.0, 1.0, 1.0);
}

/// Типографические токены-помощники поверх [TextTheme] Material 3.
///
/// Не задают внешних шрифтов: только вес, трекинг и межстрочный интервал.
class LanSyncTypography {
  LanSyncTypography._();

  static const double displaySize = 28;
  static const double titleSize = 22;
  static const double sectionSize = 16;
  static const double bodySize = 14;
  static const double labelSize = 12;

  /// Крупный заголовок экрана/hero.
  static TextStyle? display(TextTheme text) => text.headlineMedium?.copyWith(
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    height: 1.2,
  );

  /// Заголовок экрана.
  static TextStyle? title(TextTheme text) => text.titleLarge?.copyWith(
    fontWeight: FontWeight.w700,
    letterSpacing: -0.1,
    height: 1.28,
  );

  /// Заголовок секции/карточки.
  static TextStyle? section(TextTheme text) => text.titleMedium?.copyWith(
    fontWeight: FontWeight.w700,
    letterSpacing: -0.1,
    height: 1.3,
  );

  /// Основной читаемый текст.
  static TextStyle? body(TextTheme text) =>
      text.bodyMedium?.copyWith(height: 1.45, letterSpacing: 0.1);

  /// Подпись/метка.
  static TextStyle? label(TextTheme text) => text.labelLarge?.copyWith(
    fontWeight: FontWeight.w600,
    letterSpacing: 0.15,
    height: 1.3,
  );
}

/// Экспрессивные токены форм/градиентов/движения LAN Sync.
///
/// Подключены как [ThemeExtension] в [buildLanSyncTheme]; значения совпадают
/// с радиусом и акцентами компонентных тем, чтобы новые экраны и студия темы
/// использовали единую шкалу. Новые поля имеют значения по умолчанию, поэтому
/// прежние вызовы конструктора остаются совместимыми.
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
    this.spacingXs = LanSyncSpacing.xs,
    this.spacingSm = LanSyncSpacing.sm,
    this.spacingMd = LanSyncSpacing.md,
    this.spacingLg = LanSyncSpacing.lg,
    this.spacingXl = LanSyncSpacing.xl,
    this.spacingXxl = LanSyncSpacing.xxl,
    this.minTouchTarget = LanSyncElevation.minTouchTarget,
    this.heroRadius = 24,
    this.pillRadius = 999,
    this.sheetRadius = 20,
    this.elevationCard = LanSyncElevation.flat,
    this.elevationRaised = LanSyncElevation.raised,
    this.elevationDialog = LanSyncElevation.dialog,
    this.elevationOverlay = LanSyncElevation.overlay,
    this.surfaceLow = const Color(0xFFF1F7F5),
    this.surfaceContainer = const Color(0xFFEAF2EF),
    this.surfaceHigh = const Color(0xFFE3ECE9),
    this.outline = const Color(0xFF6F7976),
    this.heroGradientStart = const Color(0xFFD5EFE8),
    this.heroGradientEnd = const Color(0xFFDDE7F8),
    this.heroGradientHighlight = const Color(0xFFFFFFFF),
    this.motionSlowMs = 360,
    this.motionCurveStandard = LanSyncMotion.standard,
    this.motionCurveEmphasized = LanSyncMotion.emphasized,
    this.displaySize = LanSyncTypography.displaySize,
    this.titleSize = LanSyncTypography.titleSize,
    this.sectionSize = LanSyncTypography.sectionSize,
    this.bodySize = LanSyncTypography.bodySize,
    this.labelSize = LanSyncTypography.labelSize,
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

  /// Шкала отступов (dp).
  final double spacingXs;
  final double spacingSm;
  final double spacingMd;
  final double spacingLg;
  final double spacingXl;
  final double spacingXxl;

  /// Минимальный тач-таргет (dp).
  final double minTouchTarget;

  /// Радиусы крупных поверхностей.
  final double heroRadius;
  final double pillRadius;
  final double sheetRadius;

  /// Подъёмы слоёв.
  final double elevationCard;
  final double elevationRaised;
  final double elevationDialog;
  final double elevationOverlay;

  /// Поверхностные уровни текущей схемы.
  final Color surfaceLow;
  final Color surfaceContainer;
  final Color surfaceHigh;
  final Color outline;

  /// Градиент hero-блока и мягкий блик.
  final Color heroGradientStart;
  final Color heroGradientEnd;
  final Color heroGradientHighlight;

  /// Медленное движение и кривые.
  final int motionSlowMs;
  final Curve motionCurveStandard;
  final Curve motionCurveEmphasized;

  /// Размеры типографической шкалы.
  final double displaySize;
  final double titleSize;
  final double sectionSize;
  final double bodySize;
  final double labelSize;

  /// Длительности движения в виде [Duration].
  Duration get motionFast => Duration(milliseconds: motionFastMs);
  Duration get motionMedium => Duration(milliseconds: motionMediumMs);
  Duration get motionSlow => Duration(milliseconds: motionSlowMs);

  /// Внутренний отступ карточки (20 при базовой шкале).
  EdgeInsets get cardPadding => EdgeInsets.all(spacingLg + spacingXs);

  /// Внешний отступ экранных секций.
  EdgeInsets get screenPadding =>
      EdgeInsets.fromLTRB(spacingLg, spacingMd, spacingLg, spacingXs);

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
    final surfaceLow = scheme.surfaceContainerLow;
    final heroStart = Color.alphaBlend(
      scheme.primary.withValues(alpha: dark ? 0.24 : 0.11),
      surfaceLow,
    );
    final heroEnd = Color.alphaBlend(
      scheme.tertiary.withValues(alpha: dark ? 0.20 : 0.08),
      surfaceLow,
    );
    return LanSyncThemeTokens(
      cardRadius: 16,
      dialogRadius: 20,
      controlRadius: 12,
      chipRadius: 10,
      focusRingWidth: 2,
      motionFastMs: LanSyncMotion.fast.inMilliseconds,
      motionMediumMs: LanSyncMotion.medium.inMilliseconds,
      brandSeed: scheme.primary,
      gradientStart: scheme.primaryContainer,
      gradientEnd: scheme.tertiaryContainer,
      spacingXs: LanSyncSpacing.xs,
      spacingSm: LanSyncSpacing.sm,
      spacingMd: LanSyncSpacing.md,
      spacingLg: LanSyncSpacing.lg,
      spacingXl: LanSyncSpacing.xl,
      spacingXxl: LanSyncSpacing.xxl,
      minTouchTarget: LanSyncElevation.minTouchTarget,
      heroRadius: 24,
      pillRadius: 999,
      sheetRadius: 20,
      elevationCard: LanSyncElevation.flat,
      elevationRaised: LanSyncElevation.raised,
      elevationDialog: LanSyncElevation.dialog,
      elevationOverlay: LanSyncElevation.overlay,
      surfaceLow: surfaceLow,
      surfaceContainer: scheme.surfaceContainer,
      surfaceHigh: scheme.surfaceContainerHigh,
      outline: scheme.outline,
      heroGradientStart: heroStart,
      heroGradientEnd: heroEnd,
      heroGradientHighlight: scheme.onPrimaryContainer.withValues(alpha: 0.10),
      motionSlowMs: LanSyncMotion.slow.inMilliseconds,
      motionCurveStandard: LanSyncMotion.standard,
      motionCurveEmphasized: LanSyncMotion.emphasized,
      displaySize: LanSyncTypography.displaySize,
      titleSize: LanSyncTypography.titleSize,
      sectionSize: LanSyncTypography.sectionSize,
      bodySize: LanSyncTypography.bodySize,
      labelSize: LanSyncTypography.labelSize,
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
    double? spacingXs,
    double? spacingSm,
    double? spacingMd,
    double? spacingLg,
    double? spacingXl,
    double? spacingXxl,
    double? minTouchTarget,
    double? heroRadius,
    double? pillRadius,
    double? sheetRadius,
    double? elevationCard,
    double? elevationRaised,
    double? elevationDialog,
    double? elevationOverlay,
    Color? surfaceLow,
    Color? surfaceContainer,
    Color? surfaceHigh,
    Color? outline,
    Color? heroGradientStart,
    Color? heroGradientEnd,
    Color? heroGradientHighlight,
    int? motionSlowMs,
    Curve? motionCurveStandard,
    Curve? motionCurveEmphasized,
    double? displaySize,
    double? titleSize,
    double? sectionSize,
    double? bodySize,
    double? labelSize,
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
      spacingXs: spacingXs ?? this.spacingXs,
      spacingSm: spacingSm ?? this.spacingSm,
      spacingMd: spacingMd ?? this.spacingMd,
      spacingLg: spacingLg ?? this.spacingLg,
      spacingXl: spacingXl ?? this.spacingXl,
      spacingXxl: spacingXxl ?? this.spacingXxl,
      minTouchTarget: minTouchTarget ?? this.minTouchTarget,
      heroRadius: heroRadius ?? this.heroRadius,
      pillRadius: pillRadius ?? this.pillRadius,
      sheetRadius: sheetRadius ?? this.sheetRadius,
      elevationCard: elevationCard ?? this.elevationCard,
      elevationRaised: elevationRaised ?? this.elevationRaised,
      elevationDialog: elevationDialog ?? this.elevationDialog,
      elevationOverlay: elevationOverlay ?? this.elevationOverlay,
      surfaceLow: surfaceLow ?? this.surfaceLow,
      surfaceContainer: surfaceContainer ?? this.surfaceContainer,
      surfaceHigh: surfaceHigh ?? this.surfaceHigh,
      outline: outline ?? this.outline,
      heroGradientStart: heroGradientStart ?? this.heroGradientStart,
      heroGradientEnd: heroGradientEnd ?? this.heroGradientEnd,
      heroGradientHighlight:
          heroGradientHighlight ?? this.heroGradientHighlight,
      motionSlowMs: motionSlowMs ?? this.motionSlowMs,
      motionCurveStandard: motionCurveStandard ?? this.motionCurveStandard,
      motionCurveEmphasized:
          motionCurveEmphasized ?? this.motionCurveEmphasized,
      displaySize: displaySize ?? this.displaySize,
      titleSize: titleSize ?? this.titleSize,
      sectionSize: sectionSize ?? this.sectionSize,
      bodySize: bodySize ?? this.bodySize,
      labelSize: labelSize ?? this.labelSize,
    );
  }

  @override
  LanSyncThemeTokens lerp(ThemeExtension<LanSyncThemeTokens>? other, double t) {
    if (other is! LanSyncThemeTokens) {
      return this;
    }
    double mix(double a, double b) => a + (b - a) * t;
    int mixInt(int a, int b) => (a + (b - a) * t).round();
    return LanSyncThemeTokens(
      cardRadius: mix(cardRadius, other.cardRadius),
      dialogRadius: mix(dialogRadius, other.dialogRadius),
      controlRadius: mix(controlRadius, other.controlRadius),
      chipRadius: mix(chipRadius, other.chipRadius),
      focusRingWidth: mix(focusRingWidth, other.focusRingWidth),
      motionFastMs: mixInt(motionFastMs, other.motionFastMs),
      motionMediumMs: mixInt(motionMediumMs, other.motionMediumMs),
      brandSeed: Color.lerp(brandSeed, other.brandSeed, t)!,
      gradientStart: Color.lerp(gradientStart, other.gradientStart, t)!,
      gradientEnd: Color.lerp(gradientEnd, other.gradientEnd, t)!,
      spacingXs: mix(spacingXs, other.spacingXs),
      spacingSm: mix(spacingSm, other.spacingSm),
      spacingMd: mix(spacingMd, other.spacingMd),
      spacingLg: mix(spacingLg, other.spacingLg),
      spacingXl: mix(spacingXl, other.spacingXl),
      spacingXxl: mix(spacingXxl, other.spacingXxl),
      minTouchTarget: mix(minTouchTarget, other.minTouchTarget),
      heroRadius: mix(heroRadius, other.heroRadius),
      pillRadius: mix(pillRadius, other.pillRadius),
      sheetRadius: mix(sheetRadius, other.sheetRadius),
      elevationCard: mix(elevationCard, other.elevationCard),
      elevationRaised: mix(elevationRaised, other.elevationRaised),
      elevationDialog: mix(elevationDialog, other.elevationDialog),
      elevationOverlay: mix(elevationOverlay, other.elevationOverlay),
      surfaceLow: Color.lerp(surfaceLow, other.surfaceLow, t)!,
      surfaceContainer: Color.lerp(
        surfaceContainer,
        other.surfaceContainer,
        t,
      )!,
      surfaceHigh: Color.lerp(surfaceHigh, other.surfaceHigh, t)!,
      outline: Color.lerp(outline, other.outline, t)!,
      heroGradientStart: Color.lerp(
        heroGradientStart,
        other.heroGradientStart,
        t,
      )!,
      heroGradientEnd: Color.lerp(heroGradientEnd, other.heroGradientEnd, t)!,
      heroGradientHighlight: Color.lerp(
        heroGradientHighlight,
        other.heroGradientHighlight,
        t,
      )!,
      motionSlowMs: mixInt(motionSlowMs, other.motionSlowMs),
      motionCurveStandard: t < 0.5
          ? motionCurveStandard
          : other.motionCurveStandard,
      motionCurveEmphasized: t < 0.5
          ? motionCurveEmphasized
          : other.motionCurveEmphasized,
      displaySize: mix(displaySize, other.displaySize),
      titleSize: mix(titleSize, other.titleSize),
      sectionSize: mix(sectionSize, other.sectionSize),
      bodySize: mix(bodySize, other.bodySize),
      labelSize: mix(labelSize, other.labelSize),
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
  const chipRadius = BorderRadius.all(Radius.circular(10));
  const controlRadius = BorderRadius.all(Radius.circular(12));

  final mutedText = scheme.onSurface.withValues(alpha: 0.38);
  final subtleBorder = scheme.onSurface.withValues(alpha: 0.12);
  final buttonMinSize = Size(64, tokens.minTouchTarget);
  final iconMinSize = Size(tokens.minTouchTarget, tokens.minTouchTarget);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    textTheme: textTheme,
    primaryTextTheme: textTheme,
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
      shadowColor: Colors.transparent,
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
      elevation: tokens.elevationCard,
      color: scheme.surfaceContainerLow,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.cardRadius)),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: tokens.elevationDialog,
      shadowColor: Colors.black.withValues(alpha: 0.28),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.dialogRadius)),
      ),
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
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      prefixIconColor: scheme.onSurfaceVariant,
      suffixIconColor: scheme.onSurfaceVariant,
      errorMaxLines: 3,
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
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        minimumSize: buttonMinSize,
        textStyle: buttonTextStyle,
        elevation: 0,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: buttonMinSize,
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        minimumSize: Size(48, tokens.minTouchTarget),
        textStyle: buttonTextStyle,
        shape: const RoundedRectangleBorder(borderRadius: controlRadius),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        elevation: 1,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        minimumSize: buttonMinSize,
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
        minimumSize: WidgetStatePropertyAll<Size>(iconMinSize),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: controlRadius),
        ),
        textStyle: WidgetStatePropertyAll<TextStyle?>(buttonTextStyle),
        visualDensity: VisualDensity.standard,
        minimumSize: WidgetStatePropertyAll<Size>(
          Size(48, tokens.minTouchTarget),
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainer,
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
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.secondaryContainer,
      indicatorShape: const RoundedRectangleBorder(borderRadius: controlRadius),
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>((states) {
        final selected = states.contains(WidgetState.selected);
        return textTheme.labelMedium?.copyWith(
          color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.pressed)) {
          return scheme.primary.withValues(alpha: 0.12);
        }
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return scheme.primary.withValues(alpha: 0.08);
        }
        return null;
      }),
    ),
    chipTheme: ChipThemeData(
      shape: const RoundedRectangleBorder(borderRadius: chipRadius),
      side: BorderSide(color: scheme.outlineVariant),
      backgroundColor: scheme.surfaceContainerLow,
      selectedColor: scheme.secondaryContainer,
      disabledColor: scheme.onSurface.withValues(alpha: 0.08),
      checkmarkColor: scheme.onSecondaryContainer,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      pressElevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      iconTheme: IconThemeData(size: 18, color: scheme.onSurfaceVariant),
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
    datePickerTheme: DatePickerThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.black.withValues(alpha: 0.28),
      elevation: tokens.elevationDialog,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.dialogRadius)),
      ),
      headerBackgroundColor: Colors.transparent,
      headerForegroundColor: scheme.onSurface,
      dividerColor: scheme.outlineVariant,
      dayStyle: textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      dayForegroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return mutedText;
        if (states.contains(WidgetState.selected)) return scheme.onPrimary;
        return scheme.onSurface;
      }),
      dayBackgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) return scheme.primary;
        return Colors.transparent;
      }),
      dayOverlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return scheme.primary.withValues(alpha: 0.08);
        }
        return null;
      }),
      todayForegroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) return scheme.onPrimary;
        return scheme.primary;
      }),
      todayBorder: BorderSide(color: scheme.primary),
      yearStyle: textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      yearForegroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return mutedText;
        if (states.contains(WidgetState.selected)) return scheme.onPrimary;
        return scheme.onSurface;
      }),
      yearBackgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) return scheme.primary;
        return Colors.transparent;
      }),
      cancelButtonStyle: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        minimumSize: Size(48, tokens.minTouchTarget),
      ),
      confirmButtonStyle: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        minimumSize: Size(48, tokens.minTouchTarget),
      ),
    ),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      elevation: tokens.elevationDialog,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.dialogRadius)),
      ),
      dialBackgroundColor: scheme.surfaceContainerHighest,
      dialHandColor: scheme.primary,
      dialTextColor: scheme.onSurface,
      entryModeIconColor: scheme.onSurfaceVariant,
      helpTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
      hourMinuteColor: WidgetStateColor.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primaryContainer;
        }
        return scheme.surfaceContainerHighest;
      }),
      hourMinuteTextColor: WidgetStateColor.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.onPrimaryContainer;
        }
        return scheme.onSurface;
      }),
      hourMinuteShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.controlRadius)),
      ),
      dayPeriodColor: WidgetStateColor.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.secondaryContainer;
        }
        return Colors.transparent;
      }),
      dayPeriodTextColor: WidgetStateColor.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.onSecondaryContainer;
        }
        return scheme.onSurfaceVariant;
      }),
      dayPeriodBorderSide: BorderSide(color: scheme.outlineVariant),
      dayPeriodShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(tokens.controlRadius)),
      ),
      cancelButtonStyle: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        minimumSize: Size(48, tokens.minTouchTarget),
      ),
      confirmButtonStyle: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        minimumSize: Size(48, tokens.minTouchTarget),
      ),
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
