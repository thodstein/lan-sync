/// Диалог «Управление устройством»: статус этого и сопряжённого устройства
/// (заряд батареи, свободное место, платформа, версия) и команда
/// «Найти устройство» (громкий сигнал/вибрация по E2EE-каналу).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sync/device/device_control_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Открывается через `showDialog` с `DeviceControlDialog()` в `builder`.
class DeviceControlDialog extends ConsumerStatefulWidget {
  const DeviceControlDialog({super.key});

  @override
  ConsumerState<DeviceControlDialog> createState() =>
      _DeviceControlDialogState();
}

class _DeviceControlDialogState extends ConsumerState<DeviceControlDialog> {
  DeviceStatus? _localStatus;
  DeviceStatus? _remoteStatus;
  bool _loadingLocal = true;
  bool _loadingRemote = false;
  bool _ringing = false;
  String? _localError;
  String? _remoteError;
  String? _ringError;

  /// Сервис управления устройством из контейнера сервисов приложения
  /// (`AppServices.deviceControl`).
  DeviceControlService get _service =>
      ref.read(appServicesProvider).deviceControl;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLocal());
  }

  Future<void> _loadLocal() async {
    if (mounted) {
      setState(() {
        _loadingLocal = true;
        _localError = null;
      });
    }
    try {
      final status = await _service.localStatus();
      if (!mounted) {
        return;
      }
      setState(() {
        _localStatus = status;
        _loadingLocal = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _localError = 'Не удалось получить статус: $error';
        _loadingLocal = false;
      });
    }
  }

  Future<void> _refreshRemote() async {
    if (_loadingRemote || _ringing) {
      return;
    }
    setState(() {
      _loadingRemote = true;
      _remoteError = null;
    });
    try {
      final status = await _service.fetchRemoteStatus();
      if (!mounted) {
        return;
      }
      setState(() {
        _remoteStatus = status;
        if (status == null) {
          _remoteError = 'Статус недоступен';
        }
        _loadingRemote = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _remoteStatus = null;
        _remoteError = 'Статус недоступен: $error';
        _loadingRemote = false;
      });
    }
  }

  Future<void> _sendFind({required bool stop}) async {
    if (_ringing) {
      return;
    }
    setState(() {
      _ringing = true;
      _ringError = null;
    });
    try {
      final result = await _service.ringRemote(
        durationSeconds: DeviceControlService.ringDefaultSeconds,
        stop: stop,
      );
      if (!mounted) {
        return;
      }
      if (result.ok) {
        _snack(stop ? 'Сигнал остановлен' : 'Сигнал отправлен на устройство');
      } else {
        final message = result.error ?? 'Не удалось выполнить команду';
        setState(() => _ringError = message);
        _snack(message);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      final message = 'Не удалось выполнить команду: $error';
      setState(() => _ringError = message);
      _snack(message);
    } finally {
      if (mounted) {
        setState(() => _ringing = false);
      }
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _platformLabel(String platform) {
    final trimmed = platform.trim();
    switch (trimmed.toLowerCase()) {
      case 'android':
        return 'Android';
      case 'windows':
        return 'Windows';
      case '':
        return 'Неизвестно';
      default:
        return trimmed;
    }
  }

  String _batteryLabel(DeviceStatus status) {
    final level = status.batteryLevel;
    final charging = status.isCharging;
    final parts = <String>[];
    if (level != null) {
      parts.add('$level%');
    }
    if (charging != null) {
      parts.add(charging ? 'зарядка' : 'от батареи');
    }
    if (parts.isEmpty) {
      return 'Неизвестно';
    }
    return parts.join(' · ');
  }

  String _storageLabel(DeviceStatus status) {
    final free = status.freeStorageBytes;
    if (free == null) {
      return 'Неизвестно';
    }
    final total = status.totalStorageBytes;
    if (total != null && total > 0) {
      return '${formatBytes(free)} свободно из ${formatBytes(total)}';
    }
    return formatBytes(free);
  }

  String _versionLabel(String version) {
    final trimmed = version.trim();
    if (trimmed.isEmpty) {
      return '—';
    }
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
      return trimmed;
    }
    return 'v$trimmed';
  }

  Widget _statusRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(
    BuildContext context, {
    required String title,
    required IconData icon,
    required DeviceStatus? status,
    required bool loading,
    required String emptyText,
    String? error,
    Widget? trailing,
    VoidCallback? onRetry,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 8),
            if (loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              )
            else if (status == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.link_off_rounded,
                      size: 22,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        error ?? emptyText,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (onRetry != null)
                      IconButton.filledTonal(
                        tooltip: context.tr('Повторить'),
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                      ),
                  ],
                ),
              )
            else ...<Widget>[
              _statusRow(
                context,
                icon: Icons.badge_outlined,
                label: 'Имя устройства',
                value: status.deviceName.isEmpty ? '—' : status.deviceName,
              ),
              _statusRow(
                context,
                icon: Icons.devices_other_rounded,
                label: 'Платформа',
                value: _platformLabel(status.platform),
              ),
              _statusRow(
                context,
                icon: status.isCharging == true
                    ? Icons.battery_charging_full_rounded
                    : Icons.battery_full_rounded,
                label: 'Батарея',
                value: _batteryLabel(status),
              ),
              _statusRow(
                context,
                icon: Icons.sd_storage_outlined,
                label: 'Свободно',
                value: _storageLabel(status),
              ),
              _statusRow(
                context,
                icon: Icons.info_outline_rounded,
                label: 'Версия',
                value: _versionLabel(status.appVersion),
              ),
              if (error != null && error.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 96).clamp(280.0, 520.0);
    final busy = _ringing || _loadingRemote;
    return AlertDialog(
      icon: const Icon(Icons.phonelink_ring_rounded),
      title: const Text('Управление устройством'),
      scrollable: true,
      content: SizedBox(
        width: dialogWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Статус сопряжённого устройства и громкий сигнал «Найти устройство» по E2EE-каналу.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _buildDeviceCard(
              context,
              title: 'Это устройство',
              icon: Icons.smartphone_rounded,
              status: _localStatus,
              loading: _loadingLocal,
              emptyText: 'Статус недоступен',
              error: _localError,
              onRetry: _loadingLocal ? null : () => unawaited(_loadLocal()),
            ),
            const SizedBox(height: 12),
            _buildDeviceCard(
              context,
              title: 'Сопряжённое устройство',
              icon: Icons.devices_rounded,
              status: _remoteStatus,
              loading: _loadingRemote,
              emptyText: _remoteError ?? 'Нет соединения',
              trailing: IconButton.filledTonal(
                tooltip: context.tr('Обновить статус'),
                onPressed: busy ? null : () => unawaited(_refreshRemote()),
                icon: _loadingRemote
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
              ),
            ),
            if (_ringError != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                _ringError!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: busy
                      ? null
                      : () => unawaited(_sendFind(stop: false)),
                  icon: _ringing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.notifications_active_rounded),
                  label: Text(_ringing ? 'Отправка…' : 'Найти устройство'),
                ),
                OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () => unawaited(_sendFind(stop: true)),
                  icon: const Icon(Icons.volume_off_rounded),
                  label: const Text('Остановить сигнал'),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
