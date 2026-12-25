/// Скелетон-заглушки для состояний загрузки (без бесконечных анимаций,
/// чтобы не мешать тестам `pumpAndSettle` и не утомлять пользователя).
library;

import '../l10n_ui.dart';

/// Прямоугольная скелетон-плашка с мягким градиентом.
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
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[
              scheme.surfaceContainerHighest,
              scheme.surfaceContainerHigh,
              scheme.surfaceContainerHighest,
            ],
            stops: const <double>[0.1, 0.5, 0.9],
          ),
        ),
      ),
    );
  }
}

/// Карточка-скелетон с несколькими строками.
class SkeletonCard extends StatelessWidget {
  const SkeletonCard({super.key, this.lines = 3});

  final int lines;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Row(
              children: <Widget>[
                SkeletonBox(width: 28, height: 28, radius: 14),
                SizedBox(width: 12),
                Expanded(child: SkeletonBox(width: 160, height: 16)),
              ],
            ),
            for (var i = 0; i < lines; i++) ...<Widget>[
              const SizedBox(height: 10),
              SkeletonBox(height: 12, width: i.isEven ? double.infinity : 260),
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
    this.padding = const EdgeInsets.all(12),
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
