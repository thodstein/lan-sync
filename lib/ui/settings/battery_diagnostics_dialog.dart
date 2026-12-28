/// Диалог «Фоновая работа и батарея»: диагностика ограничений Android/OEM,
/// объяснение лимитов Android 15+ и переход к системным настройкам.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../sync/background/battery_diagnostics_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';

class BatteryDiagnosticsDialog extends ConsumerStatefulWidget {
  const BatteryDiagnosticsDialog({super.key, this.service});

  /// Инъекция для тестов; по умолчанию создаётся из сервисов приложения.
  final BatteryDiagnosticsService? service;

  @override
  ConsumerState<BatteryDiagnosticsDialog> createState() =>
      _BatteryDiagnosticsDialogState();
}

class _BatteryDiagnosticsDialogState
    extends ConsumerState<BatteryDiagnosticsDialog> {
  BackgroundDiagnosticsReport? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  Future<void> _load() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service =
          widget.service ??
          BatteryDiagnosticsService(
            androidOverride: ref.read(appServicesProvider).isAndroid,
          );
      final report = await service.diagnose();
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _loading = false;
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

  Future<void> _requestBatteryExemption() async {
    try {
      await Permission.ignoreBatteryOptimizations.request();
    } catch (_) {}
    if (mounted) {
      await _load();
    }
  }

  Future<void> _openSystemSettings() async {
    final services = ref.read(appServicesProvider);
    if (services.isAndroid) {
      await services.backgroundService.openAppSettingsPage();
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Откройте настройки приложения и разрешите автозапуск и фоновую активность.',
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = _report;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 48).clamp(300.0, 640.0).toDouble();
    final height = (screen.height * 0.68).clamp(240.0, 540.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.battery_saver_rounded),
      title: const Text('Фоновая работа и батарея'),
      content: SizedBox(
        width: width,
        height: height,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.error_outline_rounded, color: scheme.error),
                    const SizedBox(height: 8),
                    Text(
                      'Не удалось проверить фоновые ограничения',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_load()),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Повторить'),
                    ),
                  ],
                ),
              )
            : report == null
            ? const SizedBox.shrink()
            : ListView(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: (report.healthy ? scheme.primary : scheme.tertiary)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          report.healthy
                              ? Icons.check_circle_rounded
                              : Icons.warning_amber_rounded,
                          color: report.healthy
                              ? scheme.primary
                              : scheme.tertiary,
                          size: 28,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                report.info.readable
                                    ? 'Надёжность фоновой работы: ${report.score}%'
                                    : 'Диагностика фоновых ограничений доступна на Android',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (report.info.readable) ...<Widget>[
                                const SizedBox(height: 2),
                                Text(
                                  '${report.info.manufacturer} ${report.info.model} · Android API ${report.info.sdkInt}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (report.info.readable)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        Chip(
                          avatar: Icon(
                            report.info.ignoringBatteryOptimizations
                                ? Icons.check_circle_outline_rounded
                                : Icons.battery_alert_rounded,
                            size: 16,
                          ),
                          label: Text(
                            report.info.ignoringBatteryOptimizations
                                ? 'Оптимизация батареи отключена'
                                : 'Оптимизация батареи включена',
                          ),
                        ),
                        Chip(
                          avatar: const Icon(
                            Icons.energy_savings_leaf_outlined,
                            size: 16,
                          ),
                          label: Text(
                            report.info.powerSaveMode
                                ? 'Режим экономии заряда'
                                : 'Обычный режим питания',
                          ),
                        ),
                        if (report.info.backgroundRestricted)
                          const Chip(
                            avatar: Icon(Icons.block_rounded, size: 16),
                            label: Text('Фон ограничен системой'),
                          ),
                      ],
                    ),
                  const SizedBox(height: 8),
                  for (final recommendation in report.recommendations)
                    Card(
                      elevation: 0,
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Icon(
                                  Icons.tips_and_updates_outlined,
                                  size: 20,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    recommendation.title,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              recommendation.details,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (!report.info.readable)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'На Windows и в тестовой среде ограничения фоновой работы Android не применяются. На Android здесь появятся рекомендации для вашей прошивки.',
                      ),
                    ),
                ],
              ),
      ),
      actions: <Widget>[
        if (!_loading && (report?.info.isAndroid ?? false))
          TextButton.icon(
            onPressed: () => unawaited(_requestBatteryExemption()),
            icon: const Icon(Icons.battery_charging_full_rounded),
            label: const Text('Разрешить фон'),
          ),
        if (!_loading && (report?.info.isAndroid ?? false))
          TextButton.icon(
            onPressed: () => unawaited(_openSystemSettings()),
            icon: const Icon(Icons.settings_rounded),
            label: const Text('Настройки приложения'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
