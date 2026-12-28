/// Адресная отправка «кому × что × по какой сети» (v3.10.0).
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sync/device/device_registry_service.dart';
import '../../sync/device/transfer_router_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';

enum _PayloadMode { files, text, link, clipboard, chat, contact, vaultItem }

extension _PayloadModeX on _PayloadMode {
  TransferPayloadType get wireType {
    switch (this) {
      case _PayloadMode.files:
        return TransferPayloadType.files;
      case _PayloadMode.text:
        return TransferPayloadType.text;
      case _PayloadMode.link:
        return TransferPayloadType.link;
      case _PayloadMode.clipboard:
        return TransferPayloadType.clipboard;
      case _PayloadMode.chat:
        return TransferPayloadType.chat;
      case _PayloadMode.contact:
        return TransferPayloadType.contact;
      case _PayloadMode.vaultItem:
        return TransferPayloadType.vaultItem;
    }
  }

  String get label {
    switch (this) {
      case _PayloadMode.files:
        return 'Файлы и папки';
      case _PayloadMode.text:
        return 'Текст';
      case _PayloadMode.link:
        return 'Ссылка';
      case _PayloadMode.clipboard:
        return 'Буфер обмена';
      case _PayloadMode.chat:
        return 'Сообщение в чат';
      case _PayloadMode.contact:
        return 'Контакт';
      case _PayloadMode.vaultItem:
        return 'Элемент Vault';
    }
  }

  bool get needsPath => this == _PayloadMode.files;
  bool get needsText =>
      this == _PayloadMode.text ||
      this == _PayloadMode.link ||
      this == _PayloadMode.clipboard ||
      this == _PayloadMode.chat;
}

class SendToDeviceDialog extends ConsumerStatefulWidget {
  const SendToDeviceDialog({super.key});

  @override
  ConsumerState<SendToDeviceDialog> createState() => _SendToDeviceDialogState();
}

class _SendToDeviceDialogState extends ConsumerState<SendToDeviceDialog> {
  List<DeviceRegistryEntry> _devices = const <DeviceRegistryEntry>[];
  final Set<String> _selected = <String>{};
  _PayloadMode _mode = _PayloadMode.files;
  NetworkPreference _preference = NetworkPreference.auto;
  final TextEditingController _textController = TextEditingController();
  String _pickedPath = '';
  bool _pickedIsFolder = false;
  final TextEditingController _speedController = TextEditingController();
  bool _loading = true;
  bool _sending = false;
  String? _error;
  RoutedTransferReport? _report;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_loadDevices());
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _textController.dispose();
    _speedController.dispose();
    super.dispose();
  }

  Future<void> _loadDevices() async {
    final services = ref.read(appServicesProvider);
    final registry = services.deviceRegistry;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    if (registry == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Реестр устройств недоступен';
        });
      }
      return;
    }
    try {
      final activeIds = <String>{
        for (final connection in services.engine.activeConnections)
          if ((connection.remoteDeviceId ?? '').isNotEmpty)
            connection.remoteDeviceId!,
      };
      final devices = await registry.listDevices(
        activePeerIds: activeIds,
        includeRevoked: false,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _devices = devices;
        _selected.removeWhere(
          (id) => !devices.any((device) => device.deviceId == id),
        );
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _pickPath() async {
    try {
      final folder = _pickedIsFolder;
      if (folder) {
        final dir = await FilePicker.pickDirectory(
          dialogTitle: 'Выберите папку для отправки',
        );
        if (dir != null && mounted) {
          var folderPath = dir.path;
          if (dir.scheme == 'file') {
            folderPath = dir.toFilePath();
          } else if (folderPath.startsWith('file://')) {
            folderPath = Uri.decodeComponent(folderPath.substring(7));
          }
          setState(() => _pickedPath = folderPath);
        }
      } else {
        final file = await FilePicker.pickFile(
          dialogTitle: 'Выберите файл для отправки',
        );
        if (file != null && mounted) {
          final path = file.path ?? '';
          if (path.isNotEmpty) {
            setState(() {
              _pickedPath = path;
              _pickedIsFolder = false;
            });
          }
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error');
      }
    }
  }

  RoutedTransferPayload? _buildPayload() {
    switch (_mode) {
      case _PayloadMode.files:
        if (_pickedPath.trim().isEmpty) {
          setState(() => _error = 'Выберите файл или папку');
          return null;
        }
        return RoutedTransferPayload(
          type: _pickedIsFolder
              ? TransferPayloadType.folders
              : TransferPayloadType.files,
          data: <String, dynamic>{'path': _pickedPath},
        );
      case _PayloadMode.text:
      case _PayloadMode.link:
      case _PayloadMode.clipboard:
      case _PayloadMode.chat:
        final text = _textController.text.trim();
        if (text.isEmpty) {
          setState(() => _error = 'Введите текст для отправки');
          return null;
        }
        return RoutedTransferPayload(
          type: _mode.wireType,
          data: <String, dynamic>{
            _mode == _PayloadMode.link ? 'url' : 'text': text,
          },
        );
      case _PayloadMode.contact:
      case _PayloadMode.vaultItem:
        return RoutedTransferPayload(type: _mode.wireType);
    }
  }

  Future<void> _send() async {
    if (_sending) {
      return;
    }
    final services = ref.read(appServicesProvider);
    final router = services.transferRouter;
    if (router == null) {
      setState(() => _error = 'Маршрутизатор передач недоступен');
      return;
    }
    if (_selected.isEmpty) {
      setState(() => _error = 'Выберите хотя бы одно устройство');
      return;
    }
    final payload = _buildPayload();
    if (payload == null) {
      return;
    }
    final speedMb = double.tryParse(
      _speedController.text.trim().replaceAll(',', '.'),
    );
    final speedBytes = speedMb != null && speedMb > 0
        ? (speedMb * 1024 * 1024).round()
        : null;
    setState(() {
      _sending = true;
      _error = null;
      _report = null;
    });
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (mounted) {
        setState(() {});
      }
    });
    try {
      final report = await router.send(
        RoutedTransferRequest(
          recipients: _selected.toList(growable: false),
          payload: payload,
          networkPreference: _preference,
          speedLimitBytesPerSecond: speedBytes,
        ),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _sending = false;
      });
    } on TransferRouterException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _sending = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _sending = false;
        });
      }
    } finally {
      _ticker?.cancel();
      _ticker = null;
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  String _routeLabel(TransferRoute route) {
    switch (route) {
      case TransferRoute.lan:
        return 'LAN';
      case TransferRoute.cloud:
        return 'Облако';
      case TransferRoute.offline:
        return 'Офлайн-очередь';
    }
  }

  String _statusLabel(TransferJobStatus status) {
    switch (status) {
      case TransferJobStatus.queued:
        return 'В очереди';
      case TransferJobStatus.running:
        return 'Отправка…';
      case TransferJobStatus.paused:
        return 'Пауза';
      case TransferJobStatus.completed:
        return 'Доставлено';
      case TransferJobStatus.failed:
        return 'Ошибка';
      case TransferJobStatus.cancelled:
        return 'Отменено';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final router = services.transferRouter;
    final deviceNames = <String, String>{
      for (final device in _devices) device.deviceId: device.name,
    };
    final activeJobs =
        router?.jobs.where((job) => !job.isTerminal).toList(growable: false) ??
        const <RoutedTransferJob>[];
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 48).clamp(300.0, 700.0).toDouble();
    final height = (screen.height * 0.76).clamp(280.0, 660.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.send_to_mobile_rounded),
      title: const Text('Отправить на устройство'),
      content: SizedBox(
        width: width,
        height: height,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: <Widget>[
                  if (_error != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  Text(
                    'Кому',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (_devices.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Нет активных сопряжённых устройств.'),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final device in _devices)
                          FilterChip(
                            label: Text(
                              '${device.name} · ${device.online ? 'онлайн' : 'офлайн'}',
                            ),
                            selected: _selected.contains(device.deviceId),
                            onSelected: _sending
                                ? null
                                : (selected) {
                                    setState(() {
                                      if (selected) {
                                        _selected.add(device.deviceId);
                                      } else {
                                        _selected.remove(device.deviceId);
                                      }
                                    });
                                  },
                          ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<_PayloadMode>(
                    initialValue: _mode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Что отправить',
                      prefixIcon: Icon(Icons.category_outlined),
                    ),
                    items: <DropdownMenuItem<_PayloadMode>>[
                      for (final mode in _PayloadMode.values)
                        DropdownMenuItem<_PayloadMode>(
                          value: mode,
                          child: Text(mode.label),
                        ),
                    ],
                    onChanged: _sending
                        ? null
                        : (value) => setState(() {
                            _mode = value ?? _PayloadMode.files;
                            _error = null;
                          }),
                  ),
                  const SizedBox(height: 10),
                  if (_mode.needsPath) ...<Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            _pickedPath.isEmpty
                                ? 'Файл или папка не выбраны'
                                : _pickedPath,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: _sending ? null : _pickPath,
                          icon: const Icon(Icons.folder_open_rounded, size: 18),
                          label: const Text('Выбрать'),
                        ),
                      ],
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _pickedIsFolder,
                      onChanged: _sending
                          ? null
                          : (value) => setState(() {
                              _pickedIsFolder = value ?? false;
                              _pickedPath = '';
                            }),
                      title: const Text('Отправить папку целиком'),
                    ),
                  ],
                  if (_mode.needsText)
                    TextField(
                      controller: _textController,
                      enabled: !_sending,
                      minLines: 2,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: _mode == _PayloadMode.link
                            ? 'Ссылка'
                            : _mode == _PayloadMode.chat
                            ? 'Текст сообщения'
                            : 'Текст',
                        prefixIcon: const Icon(Icons.text_fields_rounded),
                      ),
                    ),
                  if (_mode == _PayloadMode.contact ||
                      _mode == _PayloadMode.vaultItem)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'Будет запущена адресная E2EE-синхронизация выбранного раздела с получателями.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<NetworkPreference>(
                    initialValue: _preference,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'По какой сети',
                      prefixIcon: Icon(Icons.network_check_rounded),
                    ),
                    items: const <DropdownMenuItem<NetworkPreference>>[
                      DropdownMenuItem(
                        value: NetworkPreference.auto,
                        child: Text('Авто (LAN, затем облако)'),
                      ),
                      DropdownMenuItem(
                        value: NetworkPreference.lanOnly,
                        child: Text('Только LAN'),
                      ),
                      DropdownMenuItem(
                        value: NetworkPreference.cloudOnly,
                        child: Text('Только облако'),
                      ),
                      DropdownMenuItem(
                        value: NetworkPreference.wifiOnly,
                        child: Text('Только Wi-Fi'),
                      ),
                      DropdownMenuItem(
                        value: NetworkPreference.mobileAllowed,
                        child: Text('Мобильная сеть разрешена'),
                      ),
                    ],
                    onChanged: _sending
                        ? null
                        : (value) => setState(
                            () => _preference = value ?? NetworkPreference.auto,
                          ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _speedController,
                    enabled: !_sending,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Лимит скорости, МБ/с (пусто — без лимита)',
                      prefixIcon: Icon(Icons.speed_rounded),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _sending ? null : () => unawaited(_send()),
                        icon: _sending
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.send_rounded),
                        label: Text(_sending ? 'Отправка…' : 'Отправить'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _sending
                            ? null
                            : () => unawaited(_loadDevices()),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Обновить'),
                      ),
                    ],
                  ),
                  if (activeJobs.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 14),
                    Text(
                      'Активные задания',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    for (final job in activeJobs)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${deviceNames[job.peerId] ?? job.peerId} · ${_routeLabel(job.route)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${_statusLabel(job.status)}'
                          '${job.error == null || job.error!.isEmpty ? '' : ' · ${job.error}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (job.status == TransferJobStatus.paused)
                              IconButton(
                                tooltip: context.tr('Продолжить'),
                                onPressed: () =>
                                    unawaited(router!.resumeJob(job.id)),
                                icon: const Icon(Icons.play_arrow_rounded),
                              )
                            else
                              IconButton(
                                tooltip: context.tr('Пауза'),
                                onPressed: () =>
                                    unawaited(router!.pauseJob(job.id)),
                                icon: const Icon(Icons.pause_rounded),
                              ),
                            IconButton(
                              tooltip: context.tr('Отмена'),
                              onPressed: () =>
                                  unawaited(router!.cancelJob(job.id)),
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                      ),
                  ],
                  if (_report != null) ...<Widget>[
                    const SizedBox(height: 14),
                    Text(
                      'Отчёт об отправке',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final receipt in _report!.receipts)
                      Card(
                        elevation: 0,
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          leading: Icon(
                            receipt.status == TransferJobStatus.completed
                                ? Icons.check_circle_outline_rounded
                                : receipt.status == TransferJobStatus.queued
                                ? Icons.schedule_rounded
                                : Icons.error_outline_rounded,
                          ),
                          title: Text(
                            '${deviceNames[receipt.peerId] ?? receipt.peerId} · ${_routeLabel(receipt.route)}',
                          ),
                          subtitle: Text(
                            '${_statusLabel(receipt.status)} · ${receipt.reason}'
                            '${receipt.error == null || receipt.error!.isEmpty ? '' : '\n${receipt.error}'}',
                          ),
                        ),
                      ),
                  ],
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
