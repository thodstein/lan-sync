/// Виджеты Vault: индикатор стойкости пароля и карточка аудита надёжности.
library;

import '../l10n_ui.dart';

import '../../vault/passwords/password_generator.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../ui_formatters.dart';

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

/// Карточка аудита надёжности Vault: короткие/пустые, повторяющиеся и
/// устаревшие пароли с быстрым переходом к исправлению записи.
///
/// Пересчитывает отчёт при изменении [signature] (подпись списка записей).
class PasswordHealthCard extends StatefulWidget {
  const PasswordHealthCard({
    super.key,
    required this.vault,
    required this.signature,
    this.onOpenEntry,
  });

  final PasswordVaultService vault;
  final String signature;

  /// Вызывается с id записи при нажатии «Открыть» в списке проблемных записей.
  final ValueChanged<String>? onOpenEntry;

  @override
  State<PasswordHealthCard> createState() => _PasswordHealthCardState();
}

class _PasswordHealthCardState extends State<PasswordHealthCard> {
  PasswordHealthReport? _report;
  List<BreachedPasswordInfo> _breached = const <BreachedPasswordInfo>[];
  bool _expanded = false;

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
    var breached = const <BreachedPasswordInfo>[];
    try {
      breached = await widget.vault.lastBreachFindings();
    } catch (_) {
      breached = const <BreachedPasswordInfo>[];
    }
    if (!mounted || signature != widget.signature) {
      return;
    }
    setState(() {
      _report = report;
      _breached = breached;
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
              Text(
                'Аудит надёжности паролей…',
                style: theme.textTheme.bodySmall,
              ),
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
    final breached = _breached;
    final hasBreaches = breached.isNotEmpty;
    final hasAnyIssues = report.hasIssues || hasBreaches;
    final accent = !hasAnyIssues
        ? scheme.primary
        : ((report.weakEntries > 0 || hasBreaches)
              ? scheme.error
              : scheme.tertiary);
    final score = (report.healthScore * 100).round();
    final breachedIds = <String>{
      for (final item in breached)
        if (item.entryId.isNotEmpty) item.entryId,
    };
    final reportIssueIds = <String>{
      for (final issue in report.issues) issue.entryId,
    };
    final breachedOnlyIssues = <PasswordHealthIssue>[];
    final seenBreachIds = <String>{};
    for (final breach in breached) {
      if (breach.entryId.isEmpty || !seenBreachIds.add(breach.entryId)) {
        continue;
      }
      if (reportIssueIds.contains(breach.entryId)) {
        continue;
      }
      breachedOnlyIssues.add(
        PasswordHealthIssue(
          entryId: breach.entryId,
          title: breach.title,
          username: breach.username,
          reason: 'breached',
        ),
      );
    }
    final issues = <PasswordHealthIssue>[
      ...breachedOnlyIssues,
      ...report.issues,
    ];
    final String tip;
    if (report.totalEntries == 0) {
      tip = 'Добавьте первую запись — генератор паролей поможет создать надёжный пароль.';
    } else if (!hasAnyIssues) {
      tip =
          'Все пароли уникальны и достаточной длины (${report.minimumLength}+ символов).';
    } else if (hasBreaches) {
      final buffer = StringBuffer(
        'Обнаружены пароли из утечек: смените их в первую очередь.',
      );
      if (!report.isHealthy) {
        buffer.write(
          ' Также замените короткие и повторяющиеся пароли с помощью генератора.',
        );
      }
      if (report.oldEntries > 0) {
        buffer.write(' Устаревшие записи (>365 дн.) тоже стоит обновить.');
      }
      tip = buffer.toString();
    } else if (report.isHealthy) {
      tip = 'Пароли надёжны и уникальны, но есть устаревшие записи (>365 дн.). Откройте их и обновите пароль.';
    } else if (report.oldEntries > 0) {
      tip = 'Откройте проблемную запись и воспользуйтесь генератором паролей, чтобы заменить короткие и повторяющиеся пароли. Устаревшие записи тоже стоит обновить.';
    } else {
      tip = 'Откройте проблемную запись и воспользуйтесь генератором паролей, чтобы заменить короткие и повторяющиеся пароли.';
    }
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
                  hasAnyIssues
                      ? Icons.health_and_safety_outlined
                      : Icons.verified_user_rounded,
                  color: accent,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Аудит надёжности Vault',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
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
                  label:
                      'Коротких/пустых (<${report.minimumLength}): ${report.weakEntries}',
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
                _HealthChip(
                  icon: Icons.schedule_rounded,
                  label: 'Устаревших (>365 дн.): ${report.oldEntries}',
                  background: report.oldEntries > 0
                      ? scheme.tertiaryContainer
                      : scheme.surfaceContainerHighest,
                  foreground: report.oldEntries > 0
                      ? scheme.onTertiaryContainer
                      : scheme.onSurface,
                ),
                _HealthChip(
                  icon: Icons.gpp_maybe_outlined,
                  label: 'Утечки (HIBP): ${breached.length}',
                  background: hasBreaches
                      ? scheme.errorContainer
                      : scheme.surfaceContainerHighest,
                  foreground: hasBreaches
                      ? scheme.onErrorContainer
                      : scheme.onSurface,
                ),
              ],
            ),
            if (issues.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _expanded
                        ? 'Скрыть'
                        : 'Показать проблемные записи (${issues.length})',
                  ),
                ),
              ),
              if (_expanded)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: issues.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final issue = issues[index];
                      final callback = widget.onOpenEntry;
                      return _HealthIssueTile(
                        issue: issue,
                        breached: breachedIds.contains(issue.entryId),
                        onOpen: callback == null
                            ? null
                            : () => callback(issue.entryId),
                      );
                    },
                  ),
                ),
            ],
            const SizedBox(height: 8),
            Text(
              tip,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HealthIssueTile extends StatelessWidget {
  const _HealthIssueTile({
    required this.issue,
    this.breached = false,
    this.onOpen,
  });

  final PasswordHealthIssue issue;

  /// Запись также найдена в утечках HIBP (показывается дополнительный бейдж).
  final bool breached;
  final VoidCallback? onOpen;

  String _reasonLabel() {
    switch (issue.reason) {
      case 'empty':
        return 'Пустой пароль';
      case 'weak':
        return 'Короткий/пустой';
      case 'reused':
        return 'Повторяется';
      case 'old':
        return 'Устарел';
      case 'breached':
        return 'Найден в утечках';
      default:
        return 'Требует внимания';
    }
  }

  IconData _reasonIcon() {
    switch (issue.reason) {
      case 'empty':
        return Icons.key_off_rounded;
      case 'weak':
        return Icons.warning_amber_rounded;
      case 'reused':
        return Icons.copy_all_rounded;
      case 'old':
        return Icons.schedule_rounded;
      case 'breached':
        return Icons.gpp_maybe_outlined;
      default:
        return Icons.health_and_safety_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isBreachedReason = issue.reason == 'breached';
    final isWeak = issue.reason == 'weak' || issue.reason == 'empty';
    final isReused = issue.reason == 'reused';
    final background = (isWeak || isBreachedReason)
        ? scheme.errorContainer
        : (isReused
              ? scheme.tertiaryContainer
              : scheme.surfaceContainerHighest);
    final foreground = (isWeak || isBreachedReason)
        ? scheme.onErrorContainer
        : (isReused ? scheme.onTertiaryContainer : scheme.onSurface);
    final title = issue.title.trim().isEmpty
        ? 'Без названия'
        : issue.title.trim();
    final username = issue.username.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (username.isNotEmpty)
                  Text(
                    username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    _HealthChip(
                      icon: _reasonIcon(),
                      label: _reasonLabel(),
                      background: background,
                      foreground: foreground,
                    ),
                    if (breached && !isBreachedReason)
                      _HealthChip(
                        icon: Icons.gpp_maybe_outlined,
                        label: 'Найден в утечках',
                        background: scheme.errorContainer,
                        foreground: scheme.onErrorContainer,
                      ),
                    if (issue.updatedAt != null)
                      Text(
                        'Обновлено: ${formatDateTime(issue.updatedAt)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (onOpen != null)
            IconButton(
              tooltip: context.tr('Открыть'),
              icon: const Icon(Icons.edit_outlined),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: onOpen,
            ),
        ],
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
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}
