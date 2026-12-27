/// Экран «Журнал»: история операций с фильтрами по категориям и статусам.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/updates/update_service.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/skeleton.dart';

class LogsScreen extends ConsumerStatefulWidget {
  const LogsScreen({super.key});

  @override
  ConsumerState<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends ConsumerState<LogsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _categoryFilter;
  SyncLogStatus? _statusFilter;
  bool _busy = false;

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _clearLogs() async {
    if (_busy) {
      return;
    }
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
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(appServicesProvider).db.clearLogs();
      if (mounted) {
        ref.invalidate(logsProvider);
        _snack('Журнал очищен.');
      }
    } catch (error) {
      _snack('Не удалось очистить журнал: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _exportDiagnostics() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    final services = ref.read(appServicesProvider);
    final buffer = StringBuffer()
      ..writeln('LAN Sync — диагностический отчёт')
      ..writeln('Версия: ${AppVersion.display}')
      ..writeln('Устройство: ${services.deviceName} (${services.deviceId})')
      ..writeln('Платформа: ${services.isAndroid ? 'Android' : 'Windows'}')
      ..writeln('Сформирован: ${formatDateTime(DateTime.now())}')
      ..writeln();
    try {
      final report = await services.diagnostics.runDiagnostics();
      buffer
        ..writeln('=== ДИАГНОСТИКА СЕТИ ===')
        ..writeln(report.summary)
        ..writeln('Сформирован: ${formatDateTime(report.generatedAt)}');
      for (final item in report.items) {
        buffer
          ..writeln('- [${item.level.name}] ${item.title}: ${item.details}')
          ..writeln('  Подсказка: ${item.hint ?? '—'}');
      }
    } catch (error) {
      buffer.writeln('Диагностика сети недоступна: $error');
    }
    buffer
      ..writeln()
      ..writeln('=== ЖУРНАЛ ОПЕРАЦИЙ ===');
    final logs = await services.db.getLogs(limit: 2000);
    for (final entry in logs) {
      buffer.writeln(
        '${entry.timestamp.toIso8601String()} [${entry.status}] '
        '(${entry.category}/${entry.direction}) ${entry.fileName}: ${entry.message}',
      );
    }
    buffer.writeln();
    buffer.writeln(
      'Секреты, пароли, мастер-ключи и содержимое буфера обмена в отчёт не включаются.',
    );
    try {
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-')
          .substring(0, 19);
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Сохранить диагностический отчёт LAN Sync',
        fileName: 'lan_sync_diagnostics_$stamp.txt',
        bytes: Uint8List.fromList(utf8.encode(buffer.toString())),
        mimeType: 'text/plain',
      );
      if (uri != null && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Диагностика экспортирована: $uri')),
          );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Не удалось сохранить диагностику: $error')),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _directionLabel(String raw) {
    return switch (raw) {
      'upload' => 'Отправка',
      'download' => 'Получение',
      'local' => 'Локально',
      'remote' => 'Удалённо',
      'backup' => 'Резервная копия',
      'web' => 'Веб-доступ',
      'chat' => 'Чат',
      'clipboard' => 'Буфер обмена',
      'share' => 'Обмен',
      'notification' => 'Уведомления',
      'guest' => 'Гостевой приём',
      _ => raw,
    };
  }

  String _categoryLabel(String raw) {
    if (raw == 'system') {
      return 'Система';
    }
    return fileCategoryFromWire(raw).label;
  }

  Widget _buildSearchField(BuildContext context) {
    return TextField(
      controller: _searchController,
      onChanged: (value) => setState(() => _query = value),
      decoration: InputDecoration(
        labelText: context.tr('Поиск по журналу'),
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: context.tr('Очистить'),
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _query = '');
                },
              ),
      ),
    );
  }

  Widget _buildFilterControls(BuildContext context) {
    return Wrap(
      spacing: 14,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: DropdownButton<String?>(
            value: _categoryFilter,
            isExpanded: true,
            items: <DropdownMenuItem<String?>>[
              const DropdownMenuItem<String?>(
                value: null,
                child: Text(
                  'Все категории',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const DropdownMenuItem<String?>(
                value: 'system',
                child: Text(
                  'Система',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              for (final category in FileCategory.values)
                DropdownMenuItem<String?>(
                  value: category.name,
                  child: Text(
                    category.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) {
              setState(() {
                _categoryFilter = value;
              });
            },
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: DropdownButton<SyncLogStatus?>(
            value: _statusFilter,
            isExpanded: true,
            items: <DropdownMenuItem<SyncLogStatus?>>[
              const DropdownMenuItem<SyncLogStatus?>(
                value: null,
                child: Text(
                  'Все статусы',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              for (final status in SyncLogStatus.values)
                DropdownMenuItem<SyncLogStatus?>(
                  value: status,
                  child: Text(
                    status.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) {
              setState(() {
                _statusFilter = value;
              });
            },
          ),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _exportDiagnostics,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.file_download_outlined),
          label: const Text('Экспорт диагностики'),
        ),
        OutlinedButton.icon(
          onPressed: _busy || _logsEmpty ? null : _clearLogs,
          icon: const Icon(Icons.delete_sweep_outlined),
          label: const Text('Очистить журнал'),
        ),
      ],
    );
  }

  // Кэш для кнопки очистки в панели фильтров (обновляется в build).
  bool _logsEmpty = false;

  Widget _buildStats(
    ThemeData theme,
    ColorScheme scheme,
    int shown,
    int total,
  ) {
    return Text(
      'Показано записей: $shown из $total (Успешно / Ошибка / Конфликт)',
      style: theme.textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    );
  }

  Widget _buildResults(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    AsyncValue<List<SyncLogEntry>> logsAsync,
    List<SyncLogEntry> logs,
    List<SyncLogEntry> filtered,
    String normalizedQuery,
  ) {
    if (logsAsync.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 44, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                'Не удалось загрузить журнал: ${logsAsync.error}',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => ref.invalidate(logsProvider),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (logsAsync.isLoading && !logsAsync.hasValue) {
      return const SkeletonList(itemCount: 6);
    }
    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              logs.isEmpty && normalizedQuery.isEmpty
                  ? Icons.receipt_long_outlined
                  : Icons.search_off_rounded,
              size: 48,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              logs.isEmpty && normalizedQuery.isEmpty
                  ? 'Записей пока нет'
                  : 'По запросу ничего не найдено',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              logs.isEmpty && normalizedQuery.isEmpty
                  ? 'Выполните синхронизацию или измените фильтры.'
                  : 'Измените поисковый запрос или сбросьте фильтры.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: filtered.length,
      itemBuilder: (context, index) =>
          _buildLogCard(theme, scheme, filtered[index]),
    );
  }

  Widget _buildLogCard(
    ThemeData theme,
    ColorScheme scheme,
    SyncLogEntry entry,
  ) {
    final status = SyncLogStatusX.parse(entry.status);
    final statusColor = switch (status) {
      SyncLogStatus.success => scheme.primary,
      SyncLogStatus.error => scheme.error,
      SyncLogStatus.conflict => scheme.tertiary,
      SyncLogStatus.warning => scheme.tertiary,
    };
    final statusIcon = switch (status) {
      SyncLogStatus.success => Icons.check_circle_rounded,
      SyncLogStatus.error => Icons.error_rounded,
      SyncLogStatus.conflict => Icons.warning_amber_rounded,
      SyncLogStatus.warning => Icons.info_rounded,
    };
    final fileName = entry.fileName.isEmpty ? '—' : entry.fileName;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(statusIcon, color: statusColor),
        title: Text(
          '$fileName · ${status.label}',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '${entry.message}\n'
            '${_categoryLabel(entry.category)} · ${_directionLabel(entry.direction)} · ${formatDateTime(entry.timestamp)}',
          ),
        ),
        isThreeLine: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final logsAsync = ref.watch(logsProvider);
    final logs = logsAsync.asData?.value ?? const <SyncLogEntry>[];
    _logsEmpty = logs.isEmpty;
    final normalizedQuery = _query.trim().toLowerCase();
    final filtered = logs
        .where((entry) {
          if (_categoryFilter != null && entry.category != _categoryFilter) {
            return false;
          }
          if (_statusFilter != null && entry.status != _statusFilter!.name) {
            return false;
          }
          if (normalizedQuery.isNotEmpty) {
            final haystack =
                '${entry.fileName} ${entry.message} ${entry.category} ${entry.direction}'
                    .toLowerCase();
            if (!haystack.contains(normalizedQuery)) {
              return false;
            }
          }
          return true;
        })
        .toList(growable: false);
    final results = _buildResults(
      context,
      theme,
      scheme,
      logsAsync,
      logs,
      filtered,
      normalizedQuery,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 1000) {
          return Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: _buildSearchField(context),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: _buildFilterControls(context),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _buildStats(
                    theme,
                    scheme,
                    filtered.length,
                    logs.length,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              const Divider(height: 1),
              Expanded(child: results),
            ],
          );
        }
        // Двухпанельная раскладка для широких экранов: фильтры слева,
        // результаты справа.
        return Row(
          children: <Widget>[
            SizedBox(
              width: 340,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  Text(
                    'Фильтры журнала',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildSearchField(context),
                  const SizedBox(height: 12),
                  _buildFilterControls(context),
                  const SizedBox(height: 12),
                  _buildStats(theme, scheme, filtered.length, logs.length),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.receipt_long_rounded, color: scheme.primary),
                        const SizedBox(width: 8),
                        Text(
                          'Журнал операций',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(child: results),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
