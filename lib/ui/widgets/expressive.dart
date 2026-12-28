/// Экспрессивные визуальные примитивы LAN Sync (Material 3 Expressive-inspired):
/// фирменный знак, мягкая «аврора»-поверхность, плитки быстрых действий и
/// круговой индикатор прогресса. Все цвета берутся из [ColorScheme], поэтому
/// примитивы автоматически работают в светлой/тёмной теме и с любым акцентом.
library;

import 'dart:math' as math;

import '../l10n_ui.dart';
import '../theme.dart';
import 'brand.dart';

/// Фирменный знак LAN Sync: градиентный контейнер с замком-синхронизацией.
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
    final variant = LanSyncAppearanceScope.iconVariantOf(context);
    final radius = size * 0.3;

    // Фирменный стиль (по умолчанию): градиент primary/tertiary + sync_lock.
    if (variant == LanSyncIconVariants.brand) {
      return Semantics(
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
                  Color.lerp(
                        scheme.primaryContainer,
                        scheme.tertiaryContainer,
                        0.8,
                      ) ??
                      scheme.tertiaryContainer,
                  scheme.tertiaryContainer,
                ],
                stops: const <double>[0.0, 0.55, 1.0],
              ),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.18),
                width: 1,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.18),
                  blurRadius: size * 0.28,
                  offset: Offset(0, size * 0.1),
                ),
              ],
            ),
            child: Icon(
              icon,
              size: size * 0.52,
              color: scheme.onPrimaryContainer,
            ),
          ),
        ),
      );
    }

    // Монохромный стиль: спокойная поверхность без градиента и тени.
    if (variant == LanSyncIconVariants.mono) {
      return Semantics(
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
    }

    // Классический стиль: плотная заливка primary и синхронизация.
    return Semantics(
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
}

/// Мягкая «аврора»-поверхность: тональная подложка с деликатными пятнами
/// primary/tertiary и тонкой рамкой. Контраст текста сохраняется, так как
/// подложка — это surfaceContainerLow с полупрозрачными акцентами.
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
    final scheme = Theme.of(context).colorScheme;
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
                        color: scheme.primary.withValues(alpha: 0.07),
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
                        color: scheme.tertiary.withValues(alpha: 0.06),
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
    final pair = _tonePair(scheme, accentIndex);
    final titleRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: pair.$1,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, size: 20, color: pair.$2),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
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
        const SizedBox(height: 8),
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
class QuickActionTile extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pair = _tonePair(scheme, accentIndex);
    final radius = BorderRadius.circular(18);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: pair.$1,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, size: 20, color: pair.$2),
        ),
        const SizedBox(height: 10),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 3),
          Text(
            subtitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.3,
            ),
          ),
        ],
      ],
    );
    return Semantics(
      button: true,
      label: subtitle == null ? label : '$label, $subtitle',
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // В широких плитках (одна колонка на телефоне) размещаем
                // иконку слева — текст не сжимается в узкий столбец.
                if (constraints.maxWidth >= 230) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: pair.$1,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(icon, size: 21, color: pair.$2),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                            if (subtitle != null &&
                                subtitle!.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 3),
                              Text(
                                subtitle!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  height: 1.3,
                                ),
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
              glow: accent.withValues(alpha: active ? 0.22 : 0.12),
            ),
            child: Center(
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
    );
  }
}

class _SyncGaugePainter extends CustomPainter {
  const _SyncGaugePainter({
    required this.value,
    required this.track,
    required this.accent,
    required this.glow,
  });

  final double value;
  final Color track;
  final Color accent;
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
      ..color = accent;
    final sweep = 2 * math.pi * value;
    canvas.drawArc(rect, -math.pi / 2, sweep, false, glowPaint);
    canvas.drawArc(rect, -math.pi / 2, sweep, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _SyncGaugePainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.track != track ||
        oldDelegate.accent != accent ||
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
