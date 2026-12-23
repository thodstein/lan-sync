/// Диалог-хаб «Мои устройства 2.0»: список всех сопряжённых устройств с
/// online/offline-статусом, платформой, адресом, временем последней
/// синхронизации, удалённым статусом (батарея, свободное место, версия) и
/// действиями: синхронизировать, проводник, чат, отправить файл, найти
/// устройство, переименовать, отвязать.
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/rules/device_sync_overrides.dart';
import '../../sync/device/device_control_service.dart';
import '../../sync/device/paired_devices_service.dart';
import '../dashboard/remote_browser_dialog.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Состояние загрузки файла на конкретное устройство для индикатора прогресса.
class _UploadProgress {
  const _UploadProgress({
    required this.received,
    required this.total,
    required this.speed,
  });

  final int received;
  final int total;
  final double speed;

  double? get fraction =>
      total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null;
}

/// Открывается через `showDialog` с `DevicesHubDialog()` в `builder`.
class DevicesHubDialog extends ConsumerStatefulWidget {
  const DevicesHubDialog({super.key});

  @override
  ConsumerState<DevicesHubDialog> createState() => _DevicesHubDialogState();
}

class _DevicesHubDialogState extends ConsumerState<DevicesHubDialog> {
  late final AppServices _services;
  late final PairedDevicesService _service;
  Timer? _onlineTimer;
  int _loadToken = 0;

  List<PairedDeviceView> _devices = const <PairedDeviceView>[];
  bool _loading = true;
  String? _error;

  final Map<String, DeviceStatus> _statuses = <String, DeviceStatus>{};
  final Map<String, DateTime> _statusAt = <String, DateTime>{};
  final Map<String, String> _statusErrors = <String, String>{};
  final Set<String> _statusBusy = <String>{};
  final Map<String, int> _queueCounts = <String, int>{};
  final Set<String> _queueBusy = <String>{};
  final Set<int> _busyIds = <int>{};
  final Map<int, _UploadProgress> _uploads = <int, _UploadProgress>{};

  @override
  void initState() {
    super.initState();
    _services = ref.read(appServicesProvider);
    _service = PairedDevicesService(
      db: _services.db,
      activePeerIdsProvider: () async =>
          _activePeerIds(_services).toList(growable: false),
      deviceControl: _services.deviceControl,
      disconnectDevice: (deviceId) =>
          _services.server.disconnectDevice(deviceId),
    );
    _onlineTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      _refreshOnline();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  @override
  void dispose() {
    _onlineTimer?.cancel();
    _onlineTimer = null;
    _service.dispose();
    super.dispose();
  }

  Set<String> _activePeerIds(AppServices services) {
    final ids = <String>{};
    try {
      for (final connection in services.engine.activeConnections) {
        final id = connection.remoteDeviceId?.trim() ?? '';
        if (id.isNotEmpty) {
          ids.add(id);
        }
      }
    } catch (_) {
      // Движок может быть ещё не инициализирован — соединений нет.
    }
    return ids;
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    if (!mounted) {
      return;
    }
    final token = ++_loadToken;
    setState(() {
      if (_devices.isEmpty) {
        _loading = true;
      }
      _error = null;
    });
    try {
      final devices = await _service.listDevices(
        activePeerIds: _activePeerIds(_services),
      );
      if (!mounted || token != _loadToken) {
        return;
      }
      final validIds = devices
          .map((view) => view.deviceId)
          .where((id) => id.isNotEmpty)
          .toSet();
      final queueCounts = await _fetchQueueCounts(validIds);
      if (!mounted || token != _loadToken) {
        return;
      }
      _statuses.removeWhere((id, _) => !validIds.contains(id));
      _statusAt.removeWhere((id, _) => !validIds.contains(id));
      _statusErrors.removeWhere((id, _) => !validIds.contains(id));
      _statusBusy.removeWhere((id) => !validIds.contains(id));
      _queueCounts.removeWhere((id, _) => !validIds.contains(id));
      _queueBusy.removeWhere((id) => !validIds.contains(id));
      for (final view in devices) {
        final id = view.deviceId;
        if (id.isEmpty) {
          continue;
        }
        final cached = view.cachedStatus;
        if (cached == null) {
          continue;
        }
        final cachedAt = view.cachedStatusAt;
        final knownAt = _statusAt[id];
        if (knownAt == null ||
            (cachedAt != null && cachedAt.isAfter(knownAt))) {
          _statuses[id] = cached;
          _statusAt[id] = cachedAt ?? DateTime.now().toUtc();
        }
      }
      setState(() {
        _devices = devices;
        _queueCounts.addAll(queueCounts);
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  /// Загружает количество отложенных операций для каждого устройства.
  Future<Map<String, int>> _fetchQueueCounts(Iterable<String> peerIds) async {
    final result = <String, int>{};
    await Future.wait(
      peerIds.map((peerId) async {
        result[peerId] = await _queueCountFor(peerId);
      }),
    );
    return result;
  }

  Future<int> _queueCountFor(String peerId) async {
    if (peerId.isEmpty) {
      return 0;
    }
    try {
      return await _services.engine.pendingRemoteQueueCount(peerId: peerId);
    } catch (_) {
      return 0;
    }
  }

  Future<void> _refreshQueueCountFor(String peerId) async {
    final count = await _queueCountFor(peerId);
    if (!mounted) {
      return;
    }
    setState(() => _queueCounts[peerId] = count);
  }

  /// Периодически обновляет только признак online, не перезагружая список.
  void _refreshOnline() {
    if (!mounted || _devices.isEmpty) {
      return;
    }
    final active = _activePeerIds(_services);
    var changed = false;
    final next = <PairedDeviceView>[];
    for (final view in _devices) {
      final online = view.deviceId.isNotEmpty && active.contains(view.deviceId);
      if (online != view.online) {
        changed = true;
        next.add(view.copyWith(online: online));
      } else {
        next.add(view);
      }
    }
    if (changed) {
      setState(() {
        _devices = List<PairedDeviceView>.unmodifiable(next);
      });
    }
  }

  bool _isBusy(PairedDeviceView view) {
    if (_busyIds.contains(view.device.id)) {
      return true;
    }
    final peerId = view.deviceId;
    if (peerId.isEmpty) {
      return false;
    }
    return _statusBusy.contains(peerId) || _queueBusy.contains(peerId);
  }

  bool _canRunNetworkAction(PairedDeviceView view) =>
      view.deviceId.isNotEmpty && !_isBusy(view);

  // ---------------------------------------------------------------------------
  // Действия с устройством
  // ---------------------------------------------------------------------------

  void _syncDevice(PairedDeviceView view) {
    if (!_canRunNetworkAction(view)) {
      return;
    }
    final deviceId = view.deviceId;
    final name = view.device.name;
    try {
      final future = _services.engine.syncNow(peerId: deviceId);
      unawaited(
        future.catchError((Object error) {
          if (mounted) {
            _snack('Не удалось синхронизировать с «$name»: $error');
          }
        }),
      );
      _snack('Синхронизация с «$name» запущена');
    } catch (error) {
      _snack('Не удалось запустить синхронизацию: $error');
    }
  }

  Future<void> _openBrowser(PairedDeviceView view) async {
    if (!_canRunNetworkAction(view)) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => RemoteBrowserDialog(
        peerId: view.deviceId,
        peerName: view.device.name,
      ),
    );
    if (mounted) {
      _refreshOnline();
      unawaited(_refreshQueueCountFor(view.deviceId));
    }
  }

  Future<void> _openChat(PairedDeviceView view) async {
    if (!_canRunNetworkAction(view)) {
      return;
    }
    final rowId = view.device.id;
    final deviceId = view.deviceId;
    final name = view.device.name;
    setState(() => _busyIds.add(rowId));
    try {
      await _services.engine.ensureConnection(peerId: deviceId);
      if (!mounted) {
        return;
      }
      final selectedTab = ref.read(selectedTabProvider.notifier);
      Navigator.of(context).pop();
      selectedTab.select(3);
    } catch (error) {
      if (mounted) {
        _snack('Не удалось подключиться к «$name»: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(rowId));
      }
    }
  }

  Future<void> _sendFile(PairedDeviceView view) async {
    if (!_canRunNetworkAction(view)) {
      return;
    }
    final rowId = view.device.id;
    final deviceId = view.deviceId;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: context.tr('Выберите файл для отправки на устройство'),
      );
      if (file == null || !mounted) {
        return;
      }
      final path = file.path;
      if (path == null || path.isEmpty) {
        _snack('Не удалось получить путь к выбранному файлу');
        return;
      }
      final fileName = file.name.isEmpty ? path : file.name;
      setState(() {
        _busyIds.add(rowId);
        _uploads[rowId] = const _UploadProgress(
          received: 0,
          total: 0,
          speed: 0,
        );
      });
      await _services.engine.uploadFileToRemote(
        localPath: path,
        peerId: deviceId,
        onProgress: (sent, total, speed) {
          if (!mounted) {
            return;
          }
          setState(() {
            _uploads[rowId] = _UploadProgress(
              received: sent,
              total: total,
              speed: speed,
            );
          });
        },
      );
      if (!mounted) {
        return;
      }
      _snack('Файл отправлен: $fileName');
    } catch (error) {
      if (mounted) {
        _snack('Не удалось отправить файл: $error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyIds.remove(rowId);
          _uploads.remove(rowId);
        });
      }
    }
  }

  Future<void> _ringDevice(PairedDeviceView view) async {
    if (!_canRunNetworkAction(view)) {
      return;
    }
    final rowId = view.device.id;
    setState(() => _busyIds.add(rowId));
    try {
      final result = await _service.ring(view.deviceId);
      if (!mounted) {
        return;
      }
      if (result == null) {
        _snack('Не удалось отправить сигнал на устройство');
      } else if (result.ok) {
        _snack('Сигнал отправлен на устройство');
      } else {
        _snack(result.error ?? 'Не удалось отправить сигнал на устройство');
      }
    } catch (error) {
      if (mounted) {
        _snack('Не удалось отправить сигнал: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(rowId));
      }
    }
  }

  Future<void> _openDeviceRules(PairedDeviceView view) async {
    final deviceId = view.deviceId;
    if (deviceId.isEmpty || _isBusy(view)) {
      return;
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _DeviceRulesDialog(
        db: _services.db,
        deviceId: deviceId,
        deviceName: view.device.name,
      ),
    );
    if (saved == true && mounted) {
      _snack('Правила для устройства сохранены');
    }
  }

  Future<void> _processQueue(PairedDeviceView view) async {
    final peerId = view.deviceId;
    if (peerId.isEmpty || _queueBusy.contains(peerId) || _isBusy(view)) {
      return;
    }
    setState(() => _queueBusy.add(peerId));
    try {
      final done = await _services.engine.processRemoteQueue(
        peerId: peerId,
        includeFailed: true,
      );
      await _refreshQueueCountFor(peerId);
      if (!mounted) {
        return;
      }
      if (done > 0) {
        _snack('Очередь устройства обработана: выполнено $done');
      } else {
        _snack('Очередь пуста или операции не выполнены');
      }
    } catch (error) {
      if (mounted) {
        _snack('Не удалось обработать очередь: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _queueBusy.remove(peerId));
      }
    }
  }

  Future<void> _clearQueue(PairedDeviceView view) async {
    final peerId = view.deviceId;
    if (peerId.isEmpty || _queueBusy.contains(peerId) || _isBusy(view)) {
      return;
    }
    final name = view.device.name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: const Icon(Icons.delete_sweep_outlined),
          title: const Text('Очистить очередь устройства?'),
          content: Text(
            'Удалить все отложенные операции для устройства «$name»?',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Очистить'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _queueBusy.add(peerId));
    try {
      await _services.engine.clearRemoteQueue(peerId: peerId);
      await _refreshQueueCountFor(peerId);
      if (mounted) {
        _snack('Очередь устройства очищена');
      }
    } catch (error) {
      if (mounted) {
        _snack('Не удалось очистить очередь: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _queueBusy.remove(peerId));
      }
    }
  }

  Future<void> _checkStatus(PairedDeviceView view) async {
    final peerId = view.deviceId;
    if (peerId.isEmpty || _statusBusy.contains(peerId)) {
      return;
    }
    final hadCached = _statuses.containsKey(peerId);
    setState(() {
      _statusBusy.add(peerId);
      _statusErrors.remove(peerId);
    });
    DeviceStatus? fetched;
    try {
      fetched = await _service.fetchStatus(peerId);
    } catch (_) {
      fetched = null;
    }
    if (!mounted) {
      return;
    }
    final status = fetched;
    final failureMessage = hadCached
        ? 'Не удалось обновить статус устройства (устройство не в сети?) — показаны последние данные'
        : 'Не удалось получить статус устройства (устройство не в сети?)';
    setState(() {
      _statusBusy.remove(peerId);
      if (status != null) {
        _statuses[peerId] = status;
        _statusAt[peerId] = DateTime.now().toUtc();
        _statusErrors.remove(peerId);
      } else {
        _statusErrors[peerId] = failureMessage;
      }
    });
    if (status == null) {
      _snack(failureMessage);
    }
  }

  Future<void> _renameDevice(PairedDeviceView view) async {
    if (_isBusy(view)) {
      return;
    }
    final controller = TextEditingController(text: view.device.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final trimmed = controller.text.trim();
            final valid =
                trimmed.isNotEmpty &&
                trimmed.length <= PairedDevicesService.maxNameLength;
            return AlertDialog(
              icon: const Icon(Icons.edit_outlined),
              title: const Text('Переименовать устройство'),
              content: SizedBox(
                width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
                  220.0,
                  380.0,
                ),
                child: TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: PairedDevicesService.maxNameLength,
                  onChanged: (_) => setDialogState(() {}),
                  onSubmitted: (value) {
                    final next = value.trim();
                    if (next.isNotEmpty &&
                        next.length <= PairedDevicesService.maxNameLength) {
                      Navigator.of(dialogContext).pop(next);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: context.tr('Имя устройства'),
                    prefixIcon: const Icon(Icons.devices_other_rounded),
                    errorText: trimmed.isEmpty
                        ? context.tr('Имя не может быть пустым')
                        : null,
                  ),
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: valid
                      ? () => Navigator.of(dialogContext).pop(trimmed)
                      : null,
                  child: const Text('Сохранить'),
                ),
              ],
            );
          },
        );
      },
    );
    if (name == null || !mounted) {
      return;
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      _snack('Имя устройства не может быть пустым');
      return;
    }
    final rowId = view.device.id;
    setState(() => _busyIds.add(rowId));
    try {
      final ok = await _service.rename(rowId, trimmed);
      if (!mounted) {
        return;
      }
      if (!ok) {
        _snack(
          'Не удалось переименовать устройство (имя должно быть непустым и не длиннее ${PairedDevicesService.maxNameLength} символов)',
        );
        return;
      }
      await _load();
      if (mounted) {
        _snack('Устройство переименовано');
      }
    } catch (error) {
      if (mounted) {
        _snack('Не удалось переименовать устройство: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(rowId));
      }
    }
  }

  Future<void> _unpairDevice(PairedDeviceView view) async {
    if (_isBusy(view)) {
      return;
    }
    final name = view.device.name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: const Icon(Icons.link_off_rounded),
          title: const Text('Отвязать устройство?'),
          content: Text(
            'Отвязать устройство «$name»? Повторное подключение потребует нового QR-сопряжения.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Отвязать'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final rowId = view.device.id;
    final deviceId = view.deviceId;
    setState(() => _busyIds.add(rowId));
    try {
      final ok = await _service.unpair(rowId);
      if (!mounted) {
        return;
      }
      if (!ok) {
        _snack('Не удалось отвязать устройство');
        return;
      }
      setState(() {
        _devices = _devices
            .where((item) => item.device.id != rowId)
            .toList(growable: false);
        if (deviceId.isNotEmpty) {
          _statuses.remove(deviceId);
          _statusAt.remove(deviceId);
          _statusErrors.remove(deviceId);
          _statusBusy.remove(deviceId);
          _queueCounts.remove(deviceId);
          _queueBusy.remove(deviceId);
        }
        _uploads.remove(rowId);
      });
      _snack('Доступ устройства «$name» отозван.');
      await _load();
    } catch (error) {
      if (mounted) {
        _snack('Не удалось отвязать устройство: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(rowId));
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Построение UI
  // ---------------------------------------------------------------------------

  String _platformLabel(String platform) =>
      DevicePlatformX.parse(platform).label;

  IconData _platformIcon(String platform) {
    switch (DevicePlatformX.parse(platform)) {
      case DevicePlatform.android:
        return Icons.phone_android_rounded;
      case DevicePlatform.windows:
        return Icons.computer_rounded;
      case DevicePlatform.unknown:
        return Icons.devices_other_rounded;
    }
  }

  String _versionLabel(String version) {
    final trimmed = version.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
      return trimmed;
    }
    return 'v$trimmed';
  }

  String _batteryLabel(DeviceStatus status) {
    final parts = <String>[];
    if (status.batteryLevel != null) {
      parts.add('${status.batteryLevel}%');
    }
    if (status.isCharging != null) {
      parts.add(status.isCharging == true ? 'зарядка' : 'от батареи');
    }
    return parts.join(' · ');
  }

  String _semanticLabel(
    PairedDeviceView view,
    DeviceStatus? status, {
    DateTime? statusAt,
    int queueCount = 0,
  }) {
    final device = view.device;
    final address = device.lastIp.trim().isEmpty
        ? 'IP не определён'
        : '${device.lastIp.trim()}:${device.port}';
    final lastSync = device.lastSyncAt == null
        ? 'синхронизация ещё не выполнялась'
        : 'последняя синхронизация ${formatDateTime(device.lastSyncAt)}';
    final parts = <String>[
      device.name,
      view.online ? 'в сети' : 'не в сети',
      _platformLabel(device.platform),
      address,
      lastSync,
    ];
    if (view.deviceId.isEmpty) {
      parts.add('ключ устройства повреждён');
    }
    if (status != null) {
      if (status.batteryLevel != null) {
        parts.add('батарея ${status.batteryLevel}%');
      }
      if (status.isCharging != null) {
        parts.add(status.isCharging == true ? 'зарядка' : 'от батареи');
      }
      if (status.freeStorageBytes != null) {
        parts.add('свободно ${formatBytes(status.freeStorageBytes!)}');
      }
      final version = _versionLabel(status.appVersion);
      if (version.isNotEmpty) {
        parts.add('версия $version');
      }
      if (statusAt != null) {
        parts.add('последние данные ${formatDateTime(statusAt)}');
      }
    }
    if (view.deviceId.isNotEmpty && queueCount > 0) {
      parts.add('операций в очереди $queueCount');
    }
    if (_isBusy(view)) {
      parts.add('выполняется действие');
    }
    return parts.join(', ');
  }

  Widget _onlineBadge(BuildContext context, bool online) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = online
        ? (theme.brightness == Brightness.dark
              ? Colors.green.shade300
              : Colors.green.shade800)
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: online
            ? color.withValues(alpha: 0.14)
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: online ? color : scheme.outline,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            online ? 'В сети' : 'Не в сети',
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(
    BuildContext context, {
    required IconData icon,
    required String label,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusButton(
    BuildContext context,
    PairedDeviceView view, {
    required bool hasStatus,
    required bool enabled,
  }) {
    final statusBusy =
        view.deviceId.isNotEmpty && _statusBusy.contains(view.deviceId);
    if (hasStatus) {
      return IconButton(
        tooltip: context.tr('Проверить статус'),
        onPressed: enabled ? () => unawaited(_checkStatus(view)) : null,
        icon: statusBusy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.network_check_rounded, size: 20),
      );
    }
    return Tooltip(
      message: context.tr('Проверить статус'),
      child: OutlinedButton.icon(
        onPressed: enabled ? () => unawaited(_checkStatus(view)) : null,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
        icon: statusBusy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.network_check_rounded, size: 18),
        label: const Text('Проверить статус'),
      ),
    );
  }

  Widget _actionButton(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    Color? foregroundColor,
  }) {
    return Tooltip(
      message: context.tr(label),
      child: OutlinedButton.icon(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          foregroundColor: foregroundColor,
        ),
        icon: Icon(icon, size: 18),
        label: Text(label),
      ),
    );
  }

  Widget _buildDeviceCard(BuildContext context, PairedDeviceView view) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final device = view.device;
    final peerId = view.deviceId;
    final validId = peerId.isNotEmpty;
    final status = validId ? (_statuses[peerId] ?? view.cachedStatus) : null;
    final statusAt = validId
        ? (_statusAt[peerId] ?? view.cachedStatusAt)
        : null;
    final queueCount = validId ? (_queueCounts[peerId] ?? 0) : 0;
    final statusError = validId ? _statusErrors[peerId] : null;
    final busy = _isBusy(view);
    final actionBusy = _busyIds.contains(device.id);
    final queueBusy = validId && _queueBusy.contains(peerId);
    final showSpinner = actionBusy || queueBusy;
    final canRun = _canRunNetworkAction(view);
    final upload = _uploads[device.id];
    final lastSync = device.lastSyncAt;
    final address = device.lastIp.trim().isEmpty
        ? 'IP не определён'
        : '${device.lastIp.trim()}:${device.port}';
    final platformLabel = _platformLabel(device.platform);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Semantics(
              container: true,
              label: _semanticLabel(
                view,
                validId ? status : null,
                statusAt: statusAt,
                queueCount: queueCount,
              ),
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            _platformIcon(device.platform),
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Text(
                                      device.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                  if (showSpinner) ...<Widget>[
                                    const SizedBox(width: 8),
                                    const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 8),
                                  _onlineBadge(context, view.online),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '$platformLabel · $address',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                lastSync == null
                                    ? 'Последняя синхронизация: ещё не выполнялась'
                                    : 'Последняя синхронизация: ${formatDateTime(lastSync)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (!validId) ...<Widget>[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 16,
                            color: scheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Ключ устройства повреждён — сетевые действия недоступны.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (status != null) ...<Widget>[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          if (_batteryLabel(status).isNotEmpty)
                            _statusChip(
                              context,
                              icon: status.isCharging == true
                                  ? Icons.battery_charging_full_rounded
                                  : Icons.battery_full_rounded,
                              label: _batteryLabel(status),
                            ),
                          if (status.freeStorageBytes != null)
                            _statusChip(
                              context,
                              icon: Icons.sd_storage_outlined,
                              label:
                                  'Свободно: ${formatBytes(status.freeStorageBytes!)}',
                            ),
                          if (_versionLabel(status.appVersion).isNotEmpty)
                            _statusChip(
                              context,
                              icon: Icons.info_outline_rounded,
                              label: _versionLabel(status.appVersion),
                            ),
                        ],
                      ),
                      if (statusAt != null) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          'Последние данные: ${formatDateTime(statusAt)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                    if (status != null && statusError != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        statusError,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (validId) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                'Операций в очереди: $queueCount',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: queueCount > 0
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                  fontWeight: queueCount > 0 ? FontWeight.w600 : null,
                ),
              ),
              const SizedBox(height: 6),
              if (status != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: _buildStatusButton(
                    context,
                    view,
                    hasStatus: true,
                    enabled: !busy,
                  ),
                )
              else
                Row(
                  children: <Widget>[
                    if (statusError != null)
                      Expanded(
                        child: Text(
                          statusError,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ),
                    if (statusError != null) const SizedBox(width: 8),
                    _buildStatusButton(
                      context,
                      view,
                      hasStatus: false,
                      enabled: !busy,
                    ),
                  ],
                ),
            ],
            const SizedBox(height: 10),
            Divider(height: 1, color: scheme.outlineVariant),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _actionButton(
                  context,
                  icon: Icons.sync_rounded,
                  label: 'Синхронизировать',
                  onPressed: canRun ? () => _syncDevice(view) : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.folder_shared_outlined,
                  label: 'Проводник',
                  onPressed: canRun
                      ? () => unawaited(_openBrowser(view))
                      : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.chat_bubble_outline_rounded,
                  label: 'Чат',
                  onPressed: canRun ? () => unawaited(_openChat(view)) : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.upload_file_rounded,
                  label: 'Отправить файл',
                  onPressed: canRun ? () => unawaited(_sendFile(view)) : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.phonelink_ring_rounded,
                  label: 'Найти устройство',
                  onPressed: canRun ? () => unawaited(_ringDevice(view)) : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.tune_rounded,
                  label: 'Правила синхронизации',
                  onPressed: validId && !busy
                      ? () => unawaited(_openDeviceRules(view))
                      : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.playlist_play_rounded,
                  label: 'Выполнить очередь',
                  onPressed: canRun
                      ? () => unawaited(_processQueue(view))
                      : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.delete_sweep_outlined,
                  label: 'Очистить очередь',
                  onPressed: canRun ? () => unawaited(_clearQueue(view)) : null,
                ),
                _actionButton(
                  context,
                  icon: Icons.edit_outlined,
                  label: 'Переименовать',
                  onPressed: busy ? null : () => unawaited(_renameDevice(view)),
                ),
                _actionButton(
                  context,
                  icon: Icons.link_off_rounded,
                  label: 'Отвязать',
                  foregroundColor: scheme.error,
                  onPressed: busy ? null : () => unawaited(_unpairDevice(view)),
                ),
              ],
            ),
            if (upload != null) ...<Widget>[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: upload.fraction,
                  minHeight: 8,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Отправка файла: ${formatBytes(upload.received)} / ${formatBytes(upload.total)}'
                '${upload.speed > 0 ? ' · ${formatSpeed(upload.speed)}' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _buildContent(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (_loading && _devices.isEmpty) {
      return const <Widget>[
        Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    if (_error != null && _devices.isEmpty) {
      return <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 46, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                'Не удалось загрузить устройства:\n$_error',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      ];
    }
    if (_devices.isEmpty) {
      return <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.devices_other_rounded,
                size: 46,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                'Нет сопряжённых устройств. Сопрягите телефон или ПК по QR-коду в разделе «Устройства и безопасность».',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ];
    }
    return <Widget>[
      if (_error != null)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: 20,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Не удалось обновить список устройств: $_error',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => unawaited(_load()),
                child: const Text('Повторить'),
              ),
            ],
          ),
        ),
      for (var i = 0; i < _devices.length; i++) ...<Widget>[
        if (i > 0) const SizedBox(height: 12),
        _buildDeviceCard(context, _devices[i]),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dialogWidth = (MediaQuery.sizeOf(context).width - 48).clamp(
      300.0,
      640.0,
    );
    return AlertDialog(
      icon: const Icon(Icons.devices_rounded),
      title: const Text('Мои устройства'),
      scrollable: true,
      content: SizedBox(
        width: dialogWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Сопряжённые устройства, их статус и быстрые действия по E2EE-каналу.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            ..._buildContent(context, theme, scheme),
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

/// Локальное состояние строки правила в диалоге переопределений устройства.
class _RuleEditState {
  _RuleEditState({
    required this.rule,
    required this.enabled,
    required this.direction,
  });

  final SyncRule rule;
  bool enabled;
  SyncDirection direction;
}

/// Диалог per-device переопределений правил синхронизации.
class _DeviceRulesDialog extends StatefulWidget {
  const _DeviceRulesDialog({
    required this.db,
    required this.deviceId,
    required this.deviceName,
  });

  final AppDatabase db;
  final String deviceId;
  final String deviceName;

  @override
  State<_DeviceRulesDialog> createState() => _DeviceRulesDialogState();
}

class _DeviceRulesDialogState extends State<_DeviceRulesDialog> {
  List<_RuleEditState> _edits = const <_RuleEditState>[];
  Set<String> _overrideCategories = <String>{};
  bool _loading = true;
  bool _saving = false;
  bool _resetting = false;
  String? _error;
  int _loadToken = 0;

  bool get _busy => _saving || _resetting;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    final token = ++_loadToken;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rules = await widget.db.getRules();
      final all = await DeviceSyncOverrides.load(widget.db);
      if (!mounted || token != _loadToken) {
        return;
      }
      final forDevice = all[widget.deviceId];
      final edits = <_RuleEditState>[];
      for (final rule in rules) {
        final override = forDevice?[rule.category];
        final overrideDirection = override?.direction?.trim() ?? '';
        edits.add(
          _RuleEditState(
            rule: rule,
            enabled: override?.enabled ?? rule.enabled,
            direction: overrideDirection.isEmpty
                ? SyncDirectionX.parse(rule.direction)
                : SyncDirectionX.parse(overrideDirection),
          ),
        );
      }
      setState(() {
        _edits = edits;
        _overrideCategories = forDevice?.keys.toSet() ?? <String>{};
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  bool _matchesGlobal(_RuleEditState edit) {
    return edit.enabled == edit.rule.enabled &&
        edit.direction.name == SyncDirectionX.parse(edit.rule.direction).name;
  }

  bool _differsFromGlobal(_RuleEditState edit) => !_matchesGlobal(edit);

  Future<void> _save() async {
    if (_busy || _loading || _error != null) {
      return;
    }
    setState(() => _saving = true);
    try {
      for (final edit in _edits) {
        final category = edit.rule.category;
        if (_matchesGlobal(edit)) {
          await DeviceSyncOverrides.clearOverride(
            widget.db,
            widget.deviceId,
            category,
          );
        } else {
          await DeviceSyncOverrides.setOverride(
            widget.db,
            widget.deviceId,
            category,
            enabled: edit.enabled,
            direction: edit.direction.name,
          );
        }
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        _snack('Не удалось сохранить правила: $error');
      }
    }
  }

  Future<void> _resetOverrides() async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restart_alt_rounded),
        title: const Text('Сбросить переопределения?'),
        content: Text(
          'Для устройства «${widget.deviceName}» снова будут действовать общие правила синхронизации.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Сбросить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _resetting = true);
    try {
      await DeviceSyncOverrides.clearDevice(widget.db, widget.deviceId);
      if (!mounted) {
        return;
      }
      setState(() {
        _resetting = false;
        _overrideCategories = <String>{};
        _edits = <_RuleEditState>[
          for (final edit in _edits)
            _RuleEditState(
              rule: edit.rule,
              enabled: edit.rule.enabled,
              direction: SyncDirectionX.parse(edit.rule.direction),
            ),
        ];
      });
      _snack('Переопределения для устройства сброшены');
    } catch (error) {
      if (mounted) {
        setState(() => _resetting = false);
        _snack('Не удалось сбросить переопределения: $error');
      }
    }
  }

  String _categoryLabel(String raw) {
    final category = fileCategoryFromWire(raw);
    for (final item in FileCategory.values) {
      if (item.name == raw) {
        return category.label;
      }
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? category.label : trimmed;
  }

  Widget _buildRuleTile(BuildContext context, _RuleEditState edit) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final overridden =
        _overrideCategories.contains(edit.rule.category) ||
        _differsFromGlobal(edit);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      _categoryLabel(edit.rule.category),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (overridden) ...<Widget>[
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.tertiaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Переопределено',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onTertiaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: edit.enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => edit.enabled = value),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Text(
                'Направление:',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButton<SyncDirection>(
                  value: edit.direction,
                  isExpanded: true,
                  onChanged: _busy
                      ? null
                      : (value) {
                          if (value == null) {
                            return;
                          }
                          setState(() => edit.direction = value);
                        },
                  items: <DropdownMenuItem<SyncDirection>>[
                    for (final direction in SyncDirection.values)
                      DropdownMenuItem<SyncDirection>(
                        value: direction,
                        child: Text(direction.label),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (overridden)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Общее правило: '
                '${edit.rule.enabled ? context.tr('включено') : context.tr('выключено')} · '
                '${context.tr(SyncDirectionX.parse(edit.rule.direction).label)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, ThemeData theme, ColorScheme scheme) {
    if (_loading) {
      return const SizedBox(
        height: 120,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return SizedBox(
        height: 170,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 40, color: scheme.error),
              const SizedBox(height: 8),
              Text(
                'Не удалось загрузить правила синхронизации:\n$_error',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_edits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(
          'Нет категорий синхронизации',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final maxListHeight = (MediaQuery.sizeOf(context).height - 300).clamp(
      180.0,
      460.0,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'Устройство: ${widget.deviceName}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge?.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Переопределения действуют только для этого устройства и имеют приоритет над общими правилами.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxListHeight),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: _edits.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) =>
                _buildRuleTile(context, _edits[index]),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final width = (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 520.0);
    final hasAnyOverride =
        _overrideCategories.isNotEmpty || _edits.any(_differsFromGlobal);
    final actionsEnabled = !_busy && !_loading && _error == null;
    return AlertDialog(
      icon: const Icon(Icons.tune_rounded),
      title: const Text('Правила синхронизации'),
      content: SizedBox(
        width: width,
        child: _buildBody(context, theme, scheme),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: actionsEnabled && hasAnyOverride
              ? () => unawaited(_resetOverrides())
              : null,
          child: const Text('Сбросить переопределения'),
        ),
        FilledButton(
          onPressed: actionsEnabled ? () => unawaited(_save()) : null,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}
