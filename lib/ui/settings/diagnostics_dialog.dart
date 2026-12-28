/// Диалог «Диагностика и здоровье»: единая проверка состояния приложения
/// (шифрование БД, самовосстановление, сеть, устройства, резервные копии,
/// Vault, свободное место, версия) с действиями «Повторить»,
/// «Самовосстановление» и «Копировать отчёт».
library;

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/diagnostics/log_export_service.dart';
import '../../core/health/health_check_service.dart';
import '../../core/updates/update_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import 'battery_diagnostics_dialog.dart';

void _showSnack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class DiagnosticsDialog extends ConsumerStatefulWidget {
  const DiagnosticsDialog({super.key});

  @override
  ConsumerState<DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends ConsumerState<DiagnosticsDialog> {
  HealthCheckReport? _report;
  String? _error;
  bool _loading = true;
  bool _healing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_run());
      }
    });
  }

  Future<void> _run() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await ref.read(appServicesProvider).healthCheck.runCheck();
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _runSelfHealing() async {
    if (_healing || _loading) {
      return;
    }
    setState(() => _healing = true);
    try {
      final result = await ref
          .read(appServicesProvider)
          .healthCheck
          .runSelfHealing();
      if (!mounted) {
        return;
      }
      _showSnack(
        context,
        'Самовосстановление: исправлено ${result.repaired}, проблем ${result.issues.length}.',
      );
      await _run();
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Ошибка самовосстановления: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _healing = false);
      }
    }
  }

  Future<void> _copyReport() async {
    final report = _report;
    if (report == null) {
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: report.toPlainText()));
      if (mounted) {
        _showSnack(context, 'Отчёт скопирован в буфер обмена.');
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось скопировать отчёт: $error');
      }
    }
  }

  Future<void> _copyRedactedLogs() async {
    try {
      final services = ref.read(appServicesProvider);
      final exporter = LogExportService(
        db: services.db,
        appVersion: AppVersion.version,
        deviceName: services.deviceName,
      );
      final export = await exporter.buildExport(
        extra: <String, dynamic>{
          'platform': services.isAndroid
              ? 'android'
              : services.isWindows
              ? 'windows'
              : 'unknown',
          'healthOk': _report?.okCount ?? 0,
          'healthWarnings': _report?.warningCount ?? 0,
          'healthErrors': _report?.errorCount ?? 0,
        },
      );
      await Clipboard.setData(ClipboardData(text: export.toPrettyJson()));
      if (mounted) {
        _showSnack(
          context,
          'Журнал без секретов скопирован в буфер обмена (${export.entries.length} записей).',
        );
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось экспортировать журнал: $error');
      }
    }
  }

  Future<void> _openBatteryDiagnostics() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const BatteryDiagnosticsDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 48).clamp(300.0, 680.0).toDouble();
    final height = (screen.height * 0.7).clamp(240.0, 560.0).toDouble();
    final report = _report;

    return AlertDialog(
      icon: const Icon(Icons.health_and_safety_outlined),
      title: const Text('Диагностика и здоровье'),
      content: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: _buildBody(theme, scheme)),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: _loading || _healing
                      ? null
                      : () => unawaited(_run()),
                  icon: _loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                  label: const Text('Повторить'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _healing || _loading
                      ? null
                      : () => unawaited(_runSelfHealing()),
                  icon: _healing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.healing_rounded),
                  label: const Text('Самовосстановление'),
                ),
                OutlinedButton.icon(
                  onPressed: report == null || _loading || _healing
                      ? null
                      : () => unawaited(_copyReport()),
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Копировать отчёт'),
                ),
                OutlinedButton.icon(
                  onPressed: _loading || _healing
                      ? null
                      : () => unawaited(_copyRedactedLogs()),
                  icon: const Icon(Icons.file_download_outlined),
                  label: const Text('Экспорт журнала'),
                ),
                OutlinedButton.icon(
                  onPressed: _loading || _healing
                      ? null
                      : () => unawaited(_openBatteryDiagnostics()),
                  icon: const Icon(Icons.battery_saver_rounded),
                  label: const Text('Фон и батарея'),
                ),
              ],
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

  Widget _buildBody(ThemeData theme, ColorScheme scheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, color: scheme.error, size: 36),
              const SizedBox(height: 8),
              Text(
                'Не удалось выполнить проверку',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                error,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => unawaited(_run()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    final report = _report;
    if (report == null) {
      return const SizedBox.shrink();
    }
    final hasErrors = report.errorCount > 0;
    final hasWarnings = report.warningCount > 0;
    final overallColor = hasErrors
        ? scheme.error
        : hasWarnings
        ? scheme.tertiary
        : scheme.primary;
    final overallIcon = hasErrors
        ? Icons.error_rounded
        : hasWarnings
        ? Icons.warning_amber_rounded
        : Icons.check_circle_rounded;
    final overallTitle = hasErrors
        ? 'Обнаружены ошибки: ${report.errorCount}'
        : hasWarnings
        ? 'Есть предупреждения: ${report.warningCount}'
        : 'Всё в порядке';

    return ListView(
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: overallColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(overallIcon, color: overallColor, size: 26),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      overallTitle,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  _CountChip(
                    label: 'Ошибок: ${report.errorCount}',
                    color: scheme.error,
                  ),
                  _CountChip(
                    label: 'Предупреждений: ${report.warningCount}',
                    color: scheme.tertiary,
                  ),
                  _CountChip(
                    label: 'В порядке: ${report.okCount}',
                    color: scheme.primary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Проверено: ${formatDateTime(report.generatedAt)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final item in report.items)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _HealthCheckTile(item: item),
          ),
      ],
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _HealthCheckTile extends StatelessWidget {
  const _HealthCheckTile({required this.item});

  final HealthCheckItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (Color color, IconData icon) = switch (item.status) {
      HealthStatus.ok => (scheme.primary, Icons.check_circle_rounded),
      HealthStatus.warning => (scheme.tertiary, Icons.warning_amber_rounded),
      HealthStatus.error => (scheme.error, Icons.error_rounded),
    };
    final details = item.details.trim();
    final hint = item.hint?.trim() ?? '';

    final semantics = StringBuffer('${item.title}: ${item.summary}');
    if (details.isNotEmpty) {
      semantics.write('. $details');
    }
    if (hint.isNotEmpty) {
      semantics.write('. Подсказка: $hint');
    }

    return Semantics(
      container: true,
      label: semantics.toString(),
      child: ExcludeSemantics(
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.summary,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (details.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        details,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (hint.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Icon(
                            Icons.lightbulb_outline_rounded,
                            size: 16,
                            color: scheme.tertiary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              hint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.tertiary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
