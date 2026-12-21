/// Виджеты Vault: индикатор стойкости пароля и карточка аудита надёжности.
library;

import '../l10n_ui.dart';

import '../../vault/passwords/password_generator.dart';
import '../../vault/passwords/password_vault_service.dart';

/// Пятисегментный индикатор стойкости пароля с энтропией и подсказкой.
class PasswordStrengthView extends StatelessWidget {
  const PasswordStrengthView({super.key, required this.password});

  final String password;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = evaluatePasswordStrength(password);
    final colors = <Color>[
      theme.colorScheme.error,
      Colors.deepOrange,
      Colors.amber,
      Colors.lightGreen,
      Colors.green,
    ];
    final color = colors[(info.score - 1).clamp(0, colors.length - 1)];
    return Semantics(
      container: true,
      label:
          'Надёжность пароля: ${info.label}, ${info.entropyBits.round()} бит. ${info.advice}',
      child: ExcludeSemantics(
        child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Row(
                  children: <Widget>[
                    for (var i = 0; i < 5; i++)
                      Expanded(
                        child: Container(
                          height: 6,
                          margin: EdgeInsets.only(right: i == 4 ? 0 : 3),
                          decoration: BoxDecoration(
                            color: i < info.score
                                ? color
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '${info.label} · ${info.entropyBits.round()} бит',
              style: theme.textTheme.bodySmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          info.advice,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
        ),
      ),
    );
  }
}

/// Карточка аудита надёжности Vault: короткие/пустые и повторяющиеся пароли.
///
/// Пересчитывает отчёт при изменении [signature] (подпись списка записей).
class PasswordHealthCard extends StatefulWidget {
  const PasswordHealthCard({
    super.key,
    required this.vault,
    required this.signature,
  });

  final PasswordVaultService vault;
  final String signature;

  @override
  State<PasswordHealthCard> createState() => _PasswordHealthCardState();
}

class _PasswordHealthCardState extends State<PasswordHealthCard> {
  PasswordHealthReport? _report;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PasswordHealthCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.signature != widget.signature) {
      _load();
    }
  }

  Future<void> _load() async {
    final signature = widget.signature;
    final report = await widget.vault.analyzeHealth();
    if (!mounted || signature != widget.signature) {
      return;
    }
    setState(() {
      _report = report;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = _report;
    if (report == null) {
      return Card(
        margin: const EdgeInsets.only(bottom: 0),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: <Widget>[
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text('Аудит надёжности паролей…', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      );
    }
    if (report.hasError) {
      return Card(
        margin: const EdgeInsets.only(bottom: 0),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(
            'Аудит недоступен: ${report.error}',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ),
      );
    }
    final accent = report.isHealthy
        ? scheme.primary
        : (report.weakEntries > 0 ? scheme.error : scheme.tertiary);
    final score = (report.healthScore * 100).round();
    return Card(
      margin: const EdgeInsets.only(bottom: 0),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  report.isHealthy
                      ? Icons.verified_user_rounded
                      : Icons.health_and_safety_outlined,
                  color: accent,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Аудит надёжности Vault',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  '$score%',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: report.healthScore,
                minHeight: 6,
                color: accent,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                _HealthChip(
                  icon: Icons.key_rounded,
                  label: 'Записей: ${report.totalEntries}',
                  background: scheme.surfaceContainerHighest,
                  foreground: scheme.onSurface,
                ),
                _HealthChip(
                  icon: Icons.warning_amber_rounded,
                  label: 'Коротких/пустых (<${report.minimumLength}): ${report.weakEntries}',
                  background: report.weakEntries > 0
                      ? scheme.errorContainer
                      : scheme.surfaceContainerHighest,
                  foreground: report.weakEntries > 0
                      ? scheme.onErrorContainer
                      : scheme.onSurface,
                ),
                _HealthChip(
                  icon: Icons.copy_all_rounded,
                  label:
                      'Повторяются: ${report.reusedEntries} в ${report.reusedGroups} групп(ах)',
                  background: report.reusedGroups > 0
                      ? scheme.tertiaryContainer
                      : scheme.surfaceContainerHighest,
                  foreground: report.reusedGroups > 0
                      ? scheme.onTertiaryContainer
                      : scheme.onSurface,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              report.totalEntries == 0
                  ? 'Добавьте первую запись — генератор паролей поможет создать надёжный пароль.'
                  : report.isHealthy
                      ? 'Все пароли уникальны и достаточной длины (${report.minimumLength}+ символов).'
                      : 'Откройте запись и воспользуйтесь генератором паролей, чтобы заменить короткие и повторяющиеся пароли.',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _HealthChip extends StatelessWidget {
  const _HealthChip({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: foreground),
          ),
        ],
      ),
    );
  }
}
