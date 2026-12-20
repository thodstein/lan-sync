/// Экран «Журнал»: история операций с фильтрами по категориям и статусам.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class LogsScreen extends ConsumerStatefulWidget {
  const LogsScreen({super.key});

  @override
  ConsumerState<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends ConsumerState<LogsScreen> {
  String? _categoryFilter;
  SyncLogStatus? _statusFilter;

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Очистить журнал?'),
        content: const Text('Все записи журнала синхронизации будут удалены.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(appServicesProvider).db.clearLogs();
    }
  }

  String _categoryLabel(String raw) {
    if (raw == 'system') {
      return 'Система';
    }
    return fileCategoryFromWire(raw).label;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final logs = ref.watch(logsProvider).asData?.value ?? const <SyncLogEntry>[];
    final filtered = logs.where((entry) {
      if (_categoryFilter != null && entry.category != _categoryFilter) {
        return false;
      }
      if (_statusFilter != null && entry.status != _statusFilter!.name) {
        return false;
      }
      return true;
    }).toList(growable: false);

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 14,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              DropdownButton<String?>(
                value: _categoryFilter,
                items: <DropdownMenuItem<String?>>[
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Все категории'),
                  ),
                  const DropdownMenuItem<String?>(
                    value: 'system',
                    child: Text('Система'),
                  ),
                  for (final category in FileCategory.values)
                    DropdownMenuItem<String?>(
                      value: category.name,
                      child: Text(category.label),
                    ),
                ],
                onChanged: (value) {
                  setState(() {
                    _categoryFilter = value;
                  });
                },
              ),
              DropdownButton<SyncLogStatus?>(
                value: _statusFilter,
                items: <DropdownMenuItem<SyncLogStatus?>>[
                  const DropdownMenuItem<SyncLogStatus?>(
                    value: null,
                    child: Text('Все статусы'),
                  ),
                  for (final status in SyncLogStatus.values)
                    DropdownMenuItem<SyncLogStatus?>(
                      value: status,
                      child: Text(status.label),
                    ),
                ],
                onChanged: (value) {
                  setState(() {
                    _statusFilter = value;
                  });
                },
              ),
              OutlinedButton.icon(
                onPressed: _clearLogs,
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Очистить журнал'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Показано записей: ${filtered.length} из ${logs.length} (Успешно / Ошибка / Конфликт)',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ),
        const SizedBox(height: 4),
        const Divider(height: 1),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.receipt_long_outlined, size: 48, color: scheme.onSurfaceVariant),
                      const SizedBox(height: 10),
                      Text(
                        'Записей пока нет',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Выполните синхронизацию или измените фильтры.',
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final entry = filtered[index];
                    final status = SyncLogStatusX.parse(entry.status);
                    final statusColor = switch (status) {
                      SyncLogStatus.success => scheme.primary,
                      SyncLogStatus.error => scheme.error,
                      SyncLogStatus.conflict => scheme.tertiary,
                    };
                    final statusIcon = switch (status) {
                      SyncLogStatus.success => Icons.check_circle_rounded,
                      SyncLogStatus.error => Icons.error_rounded,
                      SyncLogStatus.conflict => Icons.warning_amber_rounded,
                    };
                    final fileName = entry.fileName.isEmpty ? '—' : entry.fileName;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: Icon(statusIcon, color: statusColor),
                        title: Text(
                          '$fileName · ${status.label}',
                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${entry.message}\n'
                            '${_categoryLabel(entry.category)} · ${entry.direction} · ${formatDateTime(entry.timestamp)}',
                          ),
                        ),
                        isThreeLine: true,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
