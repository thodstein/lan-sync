/// Диалог отчёта о дубликатах файлов по SHA-256.
library;

import '../l10n_ui.dart';

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../ui_formatters.dart';

class DuplicatesDialog extends StatelessWidget {
  const DuplicatesDialog({super.key, required this.report});

  final DuplicateReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.filter_none_rounded),
      title: const Text('Дубликаты файлов по SHA-256'),
      content: SizedBox(
        width: 640,
        height: 470,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              report.isEmpty
                  ? 'Дубликатов не найдено: все проиндексированные файлы уникальны по содержимому.'
                  : 'Групп дубликатов: ${report.totalGroups} · лишних копий: ${report.totalDuplicateFiles} · '
                        'потенциально можно освободить: ${formatBytes(report.reclaimableBytes)}. '
                        'Файлы не удаляются автоматически — отчёт показывает, где лежат одинаковые копии.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: report.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.check_circle_outline_rounded,
                            size: 48,
                            color: scheme.primary,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Дубликатов нет',
                            style: theme.textTheme.titleMedium,
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      itemCount: report.groups.length,
                      itemBuilder: (context, index) {
                        final group = report.groups[index];
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Icon(
                                      Icons.copy_all_rounded,
                                      size: 18,
                                      color: scheme.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${group.count} копии · ${formatBytes(group.size)} каждая · '
                                        'экономия ${formatBytes(group.wastedBytes)}',
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'SHA-256: ${group.sha256.length > 24 ? '${group.sha256.substring(0, 24)}…' : group.sha256}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontFamily: 'monospace',
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                for (final entry in group.entries)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        const Padding(
                                          padding: EdgeInsets.only(top: 2),
                                          child: Icon(
                                            Icons.description_outlined,
                                            size: 14,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            '${entry.relativePath}  ·  ${fileCategoryFromWire(entry.category).label}',
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
