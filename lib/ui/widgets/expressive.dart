/// Экспрессивные визуальные примитивы LAN Sync (Material 3 Expressive-inspired):
/// фирменный знак, мягкая «аврора»-поверхность, заголовки секций, плитки
/// быстрых действий, метрики, статус-пилюли и круговой индикатор прогресса.
/// Все цвета берутся из [ColorScheme] и [LanSyncThemeTokens], поэтому
/// примитивы автоматически работают в светлой/тёмной теме и с любым акцентом.
library;

import 'dart:math' as math;

import '../l10n_ui.dart';
import '../theme.dart';
import 'brand.dart';

/// Фирменный знак LAN Sync: градиентный контейнер с замком-синхронизацией.
///
/// При включённом движении знак мягко «проявляется» (scale/rotate за
/// [LanSyncMotion.medium]); при reduce motion анимация отключается.
class LanSyncBrandMark extends StatelessWidget {
  const LanSyncBrandMark({
    super.key,
    this.size = 44,
    this.icon = Icons.sync_lock_rounded,
  });

  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
    final variant = LanSyncAppearanceScope.iconVariantOf(context);
    final reduceMotion = lanSyncReduceMotion(context);

    Widget mark;
    // Фирменный стиль (по умолчанию): градиент primary/tertiary + sync_lock.
    if (variant == LanSyncIconVariants.brand) {
      final radius = size * 0.3;
      final mid =
          Color.lerp(scheme.primaryContainer, scheme.tertiaryContainer, 0.55) ??
          scheme.primaryContainer;
      mark = Semantics(
        image: true,
        label: context.tr('Логотип LAN Sync'),
        child: ExcludeSemantics(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  scheme.primaryContainer,
                  mid,
                  scheme.tertiaryContainer,
                ],
                stops: const <double>[0.0, 0.55, 1.0],
              ),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.22),
                width: 1,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.20),
                  blurRadius: size * 0.32,
                  offset: Offset(0, size * 0.12),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: Stack(
                children: <Widget>[
                  Positioned(
                    left: size * 0.12,
                    top: size * 0.10,
                    child: Container(
                      width: size * 0.34,
                      height: size * 0.20,
                      decoration: BoxDecoration(
                        color: tokens.heroGradientHighlight.withValues(
                          alpha: 0.28,
                        ),
                        borderRadius: BorderRadius.circular(size),
                      ),
                    ),
                  ),
                  Center(
                    child: Icon(
                      icon,
                      size: size * 0.52,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else if (variant == LanSyncIconVariants.mono) {
      // Монохромный стиль: спокойная поверхность без градиента и тени.
      mark = Semantics(
        image: true,
        label: context.tr('Логотип LAN Sync'),
        child: ExcludeSemantics(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(size * 0.22),
              border: Border.all(color: scheme.outlineVariant, width: 1),
            ),
            child: Icon(
              Icons.lock_outline_rounded,
              size: size * 0.5,
              color: scheme.onSurface,
            ),
          ),
        ),
      );
    } else {
      // Классический стиль: плотная заливка primary и синхронизация.
      mark = Semantics(
        image: true,
        label: context.tr('Логотип LAN Sync'),
        child: ExcludeSemantics(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(size * 0.18),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.5),
                width: 1,
              ),
            ),
            child: Icon(
              Icons.sync_rounded,
              size: size * 0.54,
              color: scheme.onPrimary,
            ),
          ),
        ),
      );
    }

    if (reduceMotion) {
      return mark;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: tokens.motionMedium,
      curve: tokens.motionCurveEmphasized,
      builder: (context, value, child) {
        return Transform.scale(
          scale: 0.94 + 0.06 * value,
          child: Transform.rotate(angle: -0.04 * (1 - value), child: child),
        );
      },
      child: mark,
    );
  }
}

/// Мягкая «аврора»-поверхность: тональная подложка с деликатными пятнами
/// primary/tertiary, тонкой рамкой и мягкой тенью. Контраст текста сохраняется,
/// так как подложка — это surfaceContainerLow с полупрозрачными акцентами.
class ExpressiveSurface extends StatelessWidget {
  const ExpressiveSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 24,
    this.margin = EdgeInsets.zero,
    this.showGlow = true,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final EdgeInsetsGeometry margin;
  final bool showGlow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
    final base = scheme.surfaceContainerLow;
    final topLeft = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.10),
      base,
    );
    final bottomRight = Color.alphaBlend(
      scheme.tertiary.withValues(alpha: 0.08),
      base,
    );
    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[topLeft, base, bottomRight],
            stops: const <double>[0.0, 0.55, 1.0],
          ),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: tokens.brandSeed.withValues(alpha: 0.08),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Stack(
            children: <Widget>[
              if (showGlow) ...<Widget>[
                Positioned(
                  right: -42,
                  top: -54,
                  child: IgnorePointer(
                    child: Container(
                      width: 180,
                      height: 180,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scheme.primary.withValues(alpha: 0.08),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: -56,
                  bottom: -74,
                  child: IgnorePointer(
                    child: Container(
                      width: 200,
                      height: 200,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scheme.tertiary.withValues(alpha: 0.07),
                      ),
                    ),
                  ),
                ),
              ],
              Padding(padding: padding, child: child),
            ],
          ),
        ),
      ),
    );
  }
}

/// Заголовок секции с градиентной иконкой, заголовком, подзаголовком и
/// опциональным элементом справа (чип, кнопка, счётчик).
class ExpressiveSectionTitle extends StatelessWidget {
  const ExpressiveSectionTitle({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.accentIndex = 0,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final int accentIndex;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
    final pair = _tonePair(scheme, accentIndex);
    final iconBg = Color.lerp(
      pair.$1,
      Color.alphaBlend(scheme.primary.withValues(alpha: 0.18), pair.$1),
      0.5,
    )!;
    final titleRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: iconBg,
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            border: Border.all(
              color: pair.$2.withValues(alpha: 0.12),
              width: 1,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: pair.$1.withValues(alpha: 0.55),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Icon(icon, size: 20, color: pair.$2),
        ),
        SizedBox(width: tokens.spacingMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spacingXs / 2),
                Text(
                  subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    if (trailing == null) {
      return titleRow;
    }
    // Действие под заголовком, а не в узкой строке справа: так заголовок и
    // длинные подписи не сжимаются в вертикальный столбец на телефоне.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        titleRow,
        SizedBox(height: tokens.spacingSm),
        Padding(
          padding: const EdgeInsets.only(left: 50),
          child: Align(alignment: Alignment.centerLeft, child: trailing!),
        ),
      ],
    );
  }
}

/// Плитка быстрого действия: крупная иконка в тональном контейнере, подпись
/// и короткая подсказка. Используется в сетке «Быстрые действия» на дашборде.
///
/// Поддерживает hover/focus/pressed-состояния, мягкий градиент, рамку фокуса
/// и корректные Semantics (button + label + enabled).
class QuickActionTile extends StatefulWidget {
  const QuickActionTile({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    required this.onTap,
    this.accentIndex = 0,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final int accentIndex;

  @override
  State<QuickActionTile> createState() => _QuickActionTileState();
}

class _QuickActionTileState extends State<QuickActionTile> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
    final dark = scheme.brightness == Brightness.dark;
    final pair = _tonePair(scheme, widget.accentIndex);
    final radius = BorderRadius.circular(tokens.cardRadius);
    final enabled = widget.onTap != null;
    final duration = lanSyncMotion(context, tokens.motionFast);
    final highlighted = enabled && (_hovered || _focused || _pressed);

    final surfaceBase = scheme.surfaceContainerLow;
    final topLeft = Color.alphaBlend(
      pair.$1.withValues(alpha: highlighted ? (dark ? 0.16 : 0.10) : 0.04),
      surfaceBase,
    );
    final bottomRight = Color.alphaBlend(
      scheme.primary.withValues(alpha: dark ? 0.06 : 0.03),
      scheme.surfaceContainerLow,
    );
    final borderColor = !enabled
        ? scheme.outlineVariant.withValues(alpha: 0.40)
        : _focused
        ? scheme.primary
        : highlighted
        ? scheme.primary.withValues(alpha: 0.45)
        : scheme.outlineVariant.withValues(alpha: 0.55);

    final iconBox = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            pair.$1,
            Color.lerp(pair.$1, pair.$2, 0.12) ?? pair.$1,
          ],
        ),
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(
          color: pair.$2.withValues(alpha: enabled ? 0.16 : 0.08),
          width: 1,
        ),
      ),
      child: Icon(
        widget.icon,
        size: 21,
        color: pair.$2.withValues(alpha: enabled ? 1 : 0.72),
      ),
    );

    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.2,
      color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
    );
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
      height: 1.3,
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        iconBox,
        const SizedBox(height: 10),
        Text(
          widget.label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: titleStyle,
        ),
        if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 3),
          Text(
            widget.subtitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: subtitleStyle,
          ),
        ],
      ],
    );

    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: widget.subtitle == null
          ? widget.label
          : '${widget.label}, ${widget.subtitle}',
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: duration,
          curve: tokens.motionCurveStandard,
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[topLeft, bottomRight],
            ),
            border: Border.all(color: borderColor, width: _focused ? 2 : 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: tokens.brandSeed.withValues(
                  alpha: highlighted ? (dark ? 0.28 : 0.16) : 0.06,
                ),
                blurRadius: highlighted ? 16 : 10,
                offset: Offset(0, highlighted ? 6 : 3),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(borderRadius: radius),
            child: InkWell(
              onTap: widget.onTap,
              onHover: (value) {
                if (_hovered != value) {
                  setState(() {
                    _hovered = value;
                  });
                }
              },
              onFocusChange: (value) {
                if (_focused != value) {
                  setState(() {
                    _focused = value;
                  });
                }
              },
              onHighlightChanged: (value) {
                if (_pressed != value) {
                  setState(() {
                    _pressed = value;
                  });
                }
              },
              borderRadius: radius,
              splashColor: scheme.primary.withValues(alpha: 0.12),
              highlightColor: scheme.primary.withValues(alpha: 0.08),
              hoverColor: scheme.primary.withValues(alpha: 0.05),
              focusColor: scheme.primary.withValues(alpha: 0.10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // В широких плитках размещаем иконку слева — текст не
                    // сжимается в узкий столбец.
                    if (constraints.maxWidth >= 230) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          iconBox,
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  widget.label,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: titleStyle,
                                ),
                                if (widget.subtitle != null &&
                                    widget.subtitle!.isNotEmpty) ...<Widget>[
                                  const SizedBox(height: 3),
                                  Text(
                                    widget.subtitle!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: subtitleStyle,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    }
                    return body;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Статус-пилюля: тональный контейнер с иконкой/индикатором и подписью.
/// Использует только цвета scheme/status, поэтому контраст AA сохраняется.
class ExpressiveStatusPill extends StatelessWidget {
  const ExpressiveStatusPill({
    super.key,
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
    this.leading,
  }) : assert(icon != null || leading != null);

  final String label;
  final Color background;
  final Color foreground;
  final IconData? icon;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: foreground.withValues(alpha: 0.16), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          leading ?? Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: foreground,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Компактная метрика hero-блока: «стеклянная» тональная карточка с иконкой,
/// подписью, значением и подсказкой. Контраст текста остаётся AA, так как
/// тонировка поверх surfaceContainerLow не превышает 12%.
class ExpressiveMetricCard extends StatelessWidget {
  const ExpressiveMetricCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.hint,
    this.accentIndex = 0,
    this.emphasize = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String hint;
  final int accentIndex;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
    final pair = _tonePair(scheme, accentIndex);
    final surface = Color.alphaBlend(
      pair.$1.withValues(alpha: 0.10),
      scheme.surfaceContainerLow,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            surface,
            Color.alphaBlend(
              scheme.surfaceContainerHigh.withValues(alpha: 0.55),
              surface,
            ),
          ],
        ),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.50),
          width: 1,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: tokens.brandSeed.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: pair.$1,
              borderRadius: BorderRadius.circular(tokens.controlRadius),
            ),
            child: Icon(icon, size: 20, color: pair.$2),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: emphasize ? scheme.error : scheme.onSurface,
                  ),
                ),
                Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Круговой индикатор прогресса синхронизации с иконкой/процентами в центре.
/// Детерминированный (без бесконечных анимаций), чтобы не мешать тестам.
class SyncGauge extends StatelessWidget {
  const SyncGauge({
    super.key,
    required this.value,
    required this.icon,
    this.size = 88,
    this.active = false,
    this.color,
  });

  final double value;
  final IconData icon;
  final double size;
  final bool active;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final clamped = value.clamp(0.0, 1.0).toDouble();
    final accent = color ?? scheme.primary;
    final percent = (clamped * 100).round();
    return Semantics(
      label: '${context.tr('Прогресс')} $percent%',
      child: ExcludeSemantics(
        child: SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _SyncGaugePainter(
              value: clamped,
              track: scheme.surfaceContainerHighest,
              accent: accent,
              secondary: Color.lerp(accent, scheme.tertiary, 0.35) ?? accent,
              glow: accent.withValues(alpha: active ? 0.24 : 0.12),
            ),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.4,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(icon, size: size * 0.27, color: accent),
                      if (clamped > 0) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          '$percent%',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncGaugePainter extends CustomPainter {
  const _SyncGaugePainter({
    required this.value,
    required this.track,
    required this.accent,
    required this.secondary,
    required this.glow,
  });

  final double value;
  final Color track;
  final Color accent;
  final Color secondary;
  final Color glow;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.shortestSide * 0.085;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide - stroke) / 2 - 4;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawCircle(center, radius, trackPaint);
    if (value <= 0) {
      return;
    }
    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke * 1.8
      ..strokeCap = StrokeCap.round
      ..color = glow;
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: -math.pi / 2,
        endAngle: 3 * math.pi / 2,
        colors: <Color>[accent, secondary],
        tileMode: TileMode.clamp,
      ).createShader(rect);
    final sweep = 2 * math.pi * value;
    canvas.drawArc(rect, -math.pi / 2, sweep, false, glowPaint);
    canvas.drawArc(rect, -math.pi / 2, sweep, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _SyncGaugePainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.track != track ||
        oldDelegate.accent != accent ||
        oldDelegate.secondary != secondary ||
        oldDelegate.glow != glow;
  }
}

/// Пара тональных цветов (контейнер, содержимое) для акцентов по индексу.
(Color, Color) _tonePair(ColorScheme scheme, int index) {
  switch (index % 3) {
    case 1:
      return (scheme.tertiaryContainer, scheme.onTertiaryContainer);
    case 2:
      return (scheme.secondaryContainer, scheme.onSecondaryContainer);
    default:
      return (scheme.primaryContainer, scheme.onPrimaryContainer);
  }
}
