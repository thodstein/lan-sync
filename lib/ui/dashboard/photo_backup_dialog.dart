/// Диалог настройки и ручного запуска фото-бэкапа Android → ПК.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../sync/backup/photo_backup_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/skeleton.dart';

/// Диалог «Фото-бэкап Android → ПК».
///
/// Открывается через `showDialog` с `PhotoBackupDialog(service: ...)`.
class PhotoBackupDialog extends ConsumerStatefulWidget {
  const PhotoBackupDialog({super.key, required this.service});

  final PhotoBackupService service;

  @override
  ConsumerState<PhotoBackupDialog> createState() => _PhotoBackupDialogState();
}

class _PhotoBackupDialogState extends ConsumerState<PhotoBackupDialog> {
  late final AppServices _services;
  StreamSubscription<PhotoBackupProgress>? _progressSubscription;

  PhotoBackupConfig _config = const PhotoBackupConfig();
  List<PairedDevice> _devices = const <PairedDevice>[];
  PhotoBackupProgress? _progress;
  PhotoBackupSummary? _summary;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _services = ref.read(appServicesProvider);
    _progress = widget.service.progress;
    _summary = widget.service.lastSummary;
    _progressSubscription = widget.service.progressStream.listen(_onProgress);
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_progressSubscription?.cancel());
    super.dispose();
  }

  void _onProgress(PhotoBackupProgress progress) {
    if (!mounted) {
      return;
    }
    setState(() {
      _progress = progress;
      if (!progress.running) {
        _summary = widget.service.lastSummary ?? _summary;
      }
    });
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
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final config = await widget.service.loadConfig();
      final savedSummary = await widget.service.loadLastSummary();
      final devices = await _services.db.getPairedDevices();
      if (!mounted) {
        return;
      }
      setState(() {
        _config = config;
        _summary = widget.service.lastSummary ?? savedSummary;
        _devices = devices;
        _progress = widget.service.progress ?? _progress;
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = 'Не удалось загрузить настройки фото-бэкапа: $error';
      });
    }
  }

  Future<void> _applyConfig(PhotoBackupConfig next) async {
    if (_saving) {
      return;
    }
    final previous = _config;
    setState(() {
      _saving = true;
      _config = next;
    });
    try {
      await widget.service.saveConfig(next);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _config = previous);
      _snack('Не удалось сохранить настройки фото-бэкапа: $error');
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  PairedDevice? get _selectedDevice {
    final targetId = _config.targetPeerId.trim();
    if (targetId.isEmpty) {
      return null;
    }
    for (final device in _devices) {
      if (PhotoBackupService.peerIdForDevice(device) == targetId) {
        return device;
      }
    }
    return null;
  }

  Future<void> _startBackup() async {
    if (_saving || widget.service.isRunning) {
      return;
    }
    final selected = _selectedDevice;
    final peerId = selected == null
        ? null
        : PhotoBackupService.peerIdForDevice(selected);
    final future = widget.service.runBackup(
      manual: true,
      peerIdOverride: peerId,
    );
    if (mounted) {
      setState(() {});
    }
    try {
      final summary = await future;
      if (!mounted) {
        return;
      }
      if (summary == null) {
        _snack('Фото-бэкап уже выполняется');
        return;
      }
      setState(() => _summary = summary);
      if (summary.error != null && summary.error!.isNotEmpty) {
        _snack('Фото-бэкап: ${summary.error}');
      } else {
        _snack(
          'Фото-бэкап завершён: загружено ${summary.uploaded}, '
          'пропущено ${summary.skipped}, ошибок ${summary.failed}',
        );
      }
    } catch (error) {
      if (mounted) {
        _snack('Не удалось выполнить фото-бэкап: $error');
      }
    }
  }

  void _cancelBackup() {
    widget.service.cancel();
    if (mounted) {
      setState(() {});
    }
    _snack('Фото-бэкап будет остановлен после текущего файла');
  }

  String _platformLabel(String platform) {
    return DevicePlatformX.parse(platform).label;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dialogWidth = (MediaQuery.sizeOf(context).width - 48)
        .clamp(320.0, 560.0)
        .toDouble();
    final running = widget.service.isRunning || (_progress?.running ?? false);
    return AlertDialog(
      icon: const Icon(Icons.photo_library_outlined),
      title: const Text('Фото-бэкап Android → ПК'),
      scrollable: true,
      content: SizedBox(
        width: dialogWidth,
        child: _buildContent(context, theme, scheme),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
        if (running)
          FilledButton.tonalIcon(
            onPressed: widget.service.isRunning ? _cancelBackup : null,
            icon: const Icon(Icons.stop_rounded),
            label: const Text('Остановить'),
          )
        else
          FilledButton.icon(
            onPressed: (_loading || _saving || _loadError != null)
                ? null
                : () => unawaited(_startBackup()),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('Запустить сейчас'),
          ),
      ],
    );
  }

  Widget _buildContent(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: SkeletonList(itemCount: 3, padding: EdgeInsets.zero, lines: 2),
      );
    }
    final loadError = _loadError;
    if (loadError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 42, color: scheme.error),
            const SizedBox(height: 10),
            Text(
              loadError,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => unawaited(_load()),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    final running = widget.service.isRunning || (_progress?.running ?? false);
    final progress = _progress;
    final summary = _summary;
    final selected = _selectedDevice;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'Автоматически копирует фото, скриншоты и видео с Android-устройства '
          'на сопряжённый ПК по E2EE-каналу. Уже загруженные файлы повторно не '
          'отправляются.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (!_services.isAndroid) ...<Widget>[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.computer_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Фото-бэкап настраивается на Android-устройстве. Файлы '
                    'приходят на этот ПК в корневую папку синхронизации. '
                    'Настройки ниже можно просматривать и редактировать.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Автоматический фото-бэкап'),
          subtitle: const Text(
            'Проверять новые фото и видео по таймеру при выполнении условий.',
          ),
          value: _config.enabled,
          onChanged: _saving
              ? null
              : (value) =>
                    unawaited(_applyConfig(_config.copyWith(enabled: value))),
        ),
        const SizedBox(height: 6),
        DropdownButtonFormField<PairedDevice>(
          key: ValueKey<String>(
            'photo-backup-target-${_config.targetPeerId}-${_devices.length}',
          ),
          initialValue: selected,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: context.tr('Целевой ПК'),
            prefixIcon: const Icon(Icons.computer_rounded),
            helperText: _devices.isEmpty
                ? context.tr(
                    'Нет сопряжённых устройств — сопрягите ПК в разделе «Устройства и безопасность».',
                  )
                : null,
          ),
          hint: const Text('Первый сопряжённый ПК'),
          items: <DropdownMenuItem<PairedDevice>>[
            for (final device in _devices)
              DropdownMenuItem<PairedDevice>(
                value: device,
                child: Text(
                  '${device.name} · ${_platformLabel(device.platform)}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (_saving || _devices.isEmpty)
              ? null
              : (device) {
                  if (device == null) {
                    return;
                  }
                  unawaited(
                    _applyConfig(
                      _config.copyWith(
                        targetPeerId: PhotoBackupService.peerIdForDevice(
                          device,
                        ),
                      ),
                    ),
                  );
                },
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Только при зарядке'),
          subtitle: const Text(
            'Запускать автоматический бэкап только на зарядке.',
          ),
          value: _config.chargingOnly,
          onChanged: _saving
              ? null
              : (value) => unawaited(
                  _applyConfig(_config.copyWith(chargingOnly: value)),
                ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Только по Wi-Fi'),
          subtitle: const Text('Не передавать файлы через мобильную сеть.'),
          value: _config.wifiOnly,
          onChanged: _saving
              ? null
              : (value) =>
                    unawaited(_applyConfig(_config.copyWith(wifiOnly: value))),
        ),
        const Divider(height: 24),
        Text(
          'Что копировать',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilterChip(
              avatar: const Icon(Icons.image_outlined, size: 18),
              label: const Text('Фото'),
              selected: _config.includePhotos,
              onSelected: _saving
                  ? null
                  : (value) => unawaited(
                      _applyConfig(_config.copyWith(includePhotos: value)),
                    ),
            ),
            FilterChip(
              avatar: const Icon(Icons.photo_camera_outlined, size: 18),
              label: const Text('Скриншоты'),
              selected: _config.includeScreenshots,
              onSelected: _saving
                  ? null
                  : (value) => unawaited(
                      _applyConfig(_config.copyWith(includeScreenshots: value)),
                    ),
            ),
            FilterChip(
              avatar: const Icon(Icons.videocam_outlined, size: 18),
              label: const Text('Видео'),
              selected: _config.includeVideos,
              onSelected: _saving
                  ? null
                  : (value) => unawaited(
                      _applyConfig(_config.copyWith(includeVideos: value)),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (running && progress != null) ...<Widget>[
          _buildProgressCard(theme, scheme, progress),
          const SizedBox(height: 10),
        ],
        if (summary != null)
          _buildSummaryCard(theme, scheme, summary)
        else
          Text(
            'Последний фото-бэкап ещё не выполнялся.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _buildProgressCard(
    ThemeData theme,
    ColorScheme scheme,
    PhotoBackupProgress progress,
  ) {
    final currentFile = progress.currentFile;
    final hasFile = currentFile != null && currentFile.isNotEmpty;
    final label =
        'Прогресс фото-бэкапа: ${progress.doneFiles} из ${progress.totalFiles}'
        '${hasFile ? ', текущий файл $currentFile' : ''}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Semantics(
        container: true,
        liveRegion: true,
        label: label,
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Фото-бэкап выполняется',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${progress.doneFiles} из ${progress.totalFiles}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progress.totalFiles > 0 ? progress.fraction : null,
                  minHeight: 8,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                hasFile
                    ? '${progress.doneFiles} из ${progress.totalFiles} · '
                          '$currentFile'
                    : '${progress.doneFiles} из ${progress.totalFiles} · '
                          'подготовка файлов…',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Загружено: ${formatBytes(progress.bytesUploaded)} из '
                '${formatBytes(progress.totalBytes)} · '
                '${progress.uploaded} загружено, ${progress.skipped} пропущено, '
                '${progress.failed} ошибок',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryCard(
    ThemeData theme,
    ColorScheme scheme,
    PhotoBackupSummary summary,
  ) {
    final error = summary.error;
    final peerName = summary.targetPeerName;
    final label =
        'Последний фото-бэкап ${formatDateTime(summary.finishedAt)}: '
        'загружено ${summary.uploaded}, пропущено ${summary.skipped}, '
        'ошибок ${summary.failed}, объём '
        '${formatBytes(summary.bytesUploaded)}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Semantics(
        container: true,
        label: label,
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.history_rounded, size: 18, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Последний бэкап',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatDateTime(summary.finishedAt),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (peerName != null && peerName.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  'Целевой ПК: $peerName',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: <Widget>[
                  Text(
                    'Загружено: ${summary.uploaded}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    'Пропущено: ${summary.skipped}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    'Ошибок: ${summary.failed}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    'Объём: ${formatBytes(summary.bytesUploaded)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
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
          ),
        ),
      ),
    );
  }
}
