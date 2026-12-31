/// Скелетон-заглушки для состояний загрузки (без бесконечных анимаций,
/// чтобы не мешать тестам `pumpAndSettle` и не утомлять пользователя).
library;

import '../l10n_ui.dart';
import '../theme.dart';

/// Прямоугольная скелетон-плашка с мягким градиентом и токен-радиусом.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width = double.infinity,
    this.height = 14,
    this.radius = 8,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final base = scheme.surfaceContainerHigh;
    final highlight = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: reducedMotion ? 0.04 : 0.06),
      base,
    );
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[base, highlight, base],
            stops: const <double>[0.1, 0.5, 0.9],
          ),
        ),
      ),
    );
  }
}

/// Карточка-скелетон с несколькими строками. Ширина длинных строк
/// ограничивается доступной шириной, чтобы не переполняться на 320 dp.
class SkeletonCard extends StatelessWidget {
  const SkeletonCard({super.key, this.lines = 3});

  final int lines;

  @override
  Widget build(BuildContext context) {
    final tokens = LanSyncThemeTokens.of(context);
    return Card(
      margin: EdgeInsets.only(bottom: tokens.spacingMd),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                SkeletonBox(
                  width: 32,
                  height: 32,
                  radius: tokens.controlRadius,
                ),
                SizedBox(width: tokens.spacingMd),
                const Expanded(child: SkeletonBox(width: 160, height: 16)),
              ],
            ),
            for (var i = 0; i < lines; i++) ...<Widget>[
              SizedBox(height: tokens.spacingSm + 2),
              if (i.isEven)
                const SkeletonBox(height: 12)
              else
                // Длинная строка занимает ~72% ширины карточки и не
                // переполняет узкие диалоги/экран 320 dp.
                const Row(
                  children: <Widget>[
                    Expanded(flex: 72, child: SkeletonBox(height: 12)),
                    Spacer(flex: 28),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Список скелетон-карточек с единой семантической меткой «Загрузка…».
class SkeletonList extends StatelessWidget {
  const SkeletonList({
    super.key,
    this.itemCount = 6,
    this.padding = const EdgeInsets.all(LanSyncSpacing.md),
    this.lines = 2,
  });

  final int itemCount;
  final EdgeInsetsGeometry padding;
  final int lines;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: context.tr('Загрузка…'),
      child: ExcludeSemantics(
        // Column вместо ListView(shrinkWrap): скелетоны используются внутри
        // AlertDialog/Dialog, где IntrinsicWidth не умеет измерять
        // shrink-wrapping viewport.
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (var i = 0; i < itemCount; i++) SkeletonCard(lines: lines),
            ],
          ),
        ),
      ),
    );
  }
}
