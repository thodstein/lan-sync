/// Бренд-контекст LAN Sync: вариант значков/логотипа и настройка движения.
///
/// Значения задаются в [LanSyncApp] из KeyValueStore (`app_icon_variant`,
/// `app_motion_enabled`) и доступны всем экранам/диалогам через
/// [LanSyncAppearanceScope]; [LanSyncBrandMark] и анимации читают их без
/// изменения контрактов Riverpod-провайдеров.
library;

import '../l10n_ui.dart';
import '../theme.dart';

/// Наследуемые параметры оформления приложения.
class LanSyncAppearanceScope extends InheritedWidget {
  const LanSyncAppearanceScope({
    super.key,
    required this.iconVariant,
    required this.motionEnabled,
    required super.child,
  });

  /// Вариант значков в интерфейсе: `brand` / `mono` / `classic`.
  final String iconVariant;

  /// Разрешены ли плавные анимации интерфейса.
  final bool motionEnabled;

  static LanSyncAppearanceScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<LanSyncAppearanceScope>();
  }

  /// Нормализованный вариант значков (по умолчанию `brand`).
  static String iconVariantOf(BuildContext context) {
    return LanSyncIconVariants.normalize(maybeOf(context)?.iconVariant);
  }

  @override
  bool updateShouldNotify(LanSyncAppearanceScope oldWidget) {
    return oldWidget.iconVariant != iconVariant ||
        oldWidget.motionEnabled != motionEnabled;
  }
}

/// Нужно ли уменьшить движение: системный `disableAnimations` или выключенная
/// пользователем настройка `app_motion_enabled`.
bool lanSyncReduceMotion(BuildContext context) {
  final media = MediaQuery.maybeOf(context);
  if (media != null && media.disableAnimations) {
    return true;
  }
  final scope = LanSyncAppearanceScope.maybeOf(context);
  if (scope != null) {
    return !scope.motionEnabled;
  }
  return false;
}

/// Длительность анимации с учётом reduce motion (0 при уменьшении движения).
Duration lanSyncMotion(BuildContext context, Duration duration) {
  return lanSyncReduceMotion(context) ? Duration.zero : duration;
}

/// Кривая анимации с учётом reduce motion (линейная при уменьшении движения).
Curve lanSyncCurve(BuildContext context, Curve curve) {
  return lanSyncReduceMotion(context) ? Curves.linear : curve;
}
