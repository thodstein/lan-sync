/// Центр передач: активные файлы, история, скорость, ошибки, фильтры и действия.
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../network/transport/transfer_tuning.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import 'transfer_details_dialog.dart';

/// Фильтры списка передач.
enum _TransferFilter {
  all,
  active,
  completed,
  failed,
  cancelled;

  String get label {
    switch (this) {
      case _TransferFilter.all:
        return 'Все';
      case _TransferFilter.active:
        return 'Активные';
      case _TransferFilter.completed:
        return 'Завершённые';
      case _TransferFilter.failed:
        return 'Ошибки';
      case _TransferFilter.cancelled:
        return 'Отменённые';
    }
  }
}

/// Операции движка над одной записью передачи.
enum _TransferAction { pause, resume, cancel, retry }

class TransferCenterDialog extends ConsumerStatefulWidget {
  const TransferCenterDialog({super.key, required this.records});

  final List<TransferRecord> records;

  @override
  ConsumerState<TransferCenterDialog> createState() =>
      _TransferCenterDialogState();
}

class _TransferCenterDialogState extends ConsumerState<TransferCenterDialog> {
  final SpeedHistory _history = SpeedHistory(maxPoints: 48);
  DateTime _lastSampleAt = DateTime.fromMillisecondsSinceEpoch(0);
  _TransferFilter _filter = _TransferFilter.all;
  final Set<String> _busyIds = <String>{};
  bool _clearing = false;

  void _sample(double speed) {
    final now = DateTime.now();
    if (now.difference(_lastSampleAt).inMilliseconds < 300) {
      return;
    }
    _lastSampleAt = now;
    _history.add(speed);
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool _matchesFilter(TransferRecord record) {
    switch (_filter) {
      case _TransferFilter.all:
        return true;
      case _TransferFilter.active:
        return record.status == TransferRecordStatus.active;
      case _TransferFilter.completed:
        return record.status == TransferRecordStatus.completed;
      case _TransferFilter.failed:
        return record.status == TransferRecordStatus.failed;
      case _TransferFilter.cancelled:
        return record.status == TransferRecordStatus.cancelled;
    }
  }

  Future<void> _perform(TransferRecord record, _TransferAction action) async {
    if (_busyIds.contains(record.id)) {
      return;
    }
    setState(() {
      _busyIds.add(record.id);
    });
    try {
      final engine = ref.read(appServicesProvider).engine;
      bool ok;
      String successMessage;
      switch (action) {
        case _TransferAction.pause:
          ok = await engine.pauseTransfer(record.id);
          successMessage = 'Передача поставлена на паузу';
        case _TransferAction.resume:
          ok = await engine.resumeTransfer(record.id);
          successMessage = 'Передача возобновлена';
        case _TransferAction.cancel:
          ok = await engine.cancelTransfer(record.id);
          successMessage = 'Передача отменена';
        case _TransferAction.retry:
          ok = await engine.retryTransfer(record.id);
          successMessage = 'Повтор передачи запущен';
      }
      if (!mounted) {
        return;
      }
      if (ok) {
        _snack(successMessage);
      } else if (action == _TransferAction.retry) {
        _snack('Повтор недоступен для этой записи');
      } else {
        _snack('Не удалось выполнить действие');
      }
    } catch (_) {
      _snack('Не удалось выполнить действие');
    } finally {
      if (mounted) {
        setState(() {
          _busyIds.remove(record.id);
        });
      }
    }
  }

  Future<void> _confirmCancel(TransferRecord record) async {
    if (_busyIds.contains(record.id)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.cancel_outlined),
        title: const Text('Отменить передачу?'),
        content: Text(
          'Передача «${record.fileName}» будет остановлена. '
          'Незавершённый файл можно будет докачать при следующем запуске.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Нет'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Отменить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _perform(record, _TransferAction.cancel);
  }

  Future<void> _openLocal(TransferRecord record) async {
    final path = record.localPath;
    if (path.isEmpty) {
      return;
    }
    if (Platform.isWindows) {
      try {
        final isFile = await File(path).exists();
        final isDir = await Directory(path).exists();
        final parent = File(path).parent.path;
        if (isFile) {
          await Process.start('explorer', <String>['/select,', path]);
        } else if (isDir) {
          await Process.start('explorer', <String>[path]);
        } else if (await Directory(parent).exists()) {
          await Process.start('explorer', <String>[parent]);
        } else {
          throw StateError('Путь не найден');
        }
        if (!mounted) {
          return;
        }
        _snack(
          isFile ? 'Файл открыт в проводнике' : 'Папка открыта в проводнике',
        );
        return;
      } catch (_) {
        // При ошибке откроем запасной вариант — копирование пути.
      }
    }
    try {
      await Clipboard.setData(ClipboardData(text: path));
      if (!mounted) {
        return;
      }
      _snack('Путь скопирован в буфер обмена');
    } catch (_) {
      _snack('Не удалось открыть папку или файл');
    }
  }

  Future<void> _showDetails(TransferRecord record) {
    return showDialog<void>(
      context: context,
      builder: (_) => TransferDetailsDialog(record: record),
    );
  }

  Future<void> _clearFinished(int count) async {
    if (_clearing) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.cleaning_services_outlined),
        title: const Text('Очистить завершённые?'),
        content: Text(
          'Будет удалено записей: $count. Активные передачи не затрагиваются.',
        ),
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
    setState(() {
      _clearing = true;
    });
    try {
      final engine = ref.read(appServicesProvider).engine;
      final cleared = await engine.clearFinishedTransfers();
      if (!mounted) {
        return;
      }
      _snack('Завершённые передачи очищены ($cleared)');
    } catch (_) {
      _snack('Не удалось выполнить действие');
    } finally {
      if (mounted) {
        setState(() {
          _clearing = false;
        });
      }
    }
  }

  Future<void> _clearHistory() async {
    if (_clearing) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_sweep_outlined),
        title: const Text('Очистить всю историю?'),
        content: const Text(
          'Все записи центра передач будут удалены. Действие необратимо.',
        ),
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
    setState(() {
      _clearing = true;
    });
    try {
      final engine = ref.read(appServicesProvider).engine;
      await engine.clearTransferHistory();
      if (!mounted) {
        return;
      }
      _snack('История передач очищена');
    } catch (_) {
      _snack('Не удалось выполнить действие');
    } finally {
      if (mounted) {
        setState(() {
          _clearing = false;
        });
      }
    }
  }

  Future<void> _setSpeedLimit(int value) async {
    try {
      final services = ref.read(appServicesProvider);
      await services.db.updateSettings(
        AppSettingsCompanion(bandwidthLimitMbPerSec: Value(value)),
      );
      // Применяем лимит к активным соединениям сразу, без ожидания нового
      // цикла синхронизации.
      await services.engine.reloadSettings();
      if (!mounted) {
        return;
      }
      _snack(
        value <= 0
            ? context.tr('Лимит скорости снят — применён сразу')
            : '${context.tr('Лимит скорости')} $value ${context.tr('МБ/с')} — '
                  '${context.tr('применён сразу')}',
      );
    } catch (_) {
      _snack(context.tr('Не удалось изменить лимит скорости'));
    }
  }

  Widget _statChip(String label) {
    return Chip(
      label: Text(label),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(engineStateProvider, (previous, next) {
      final snapshot = next.asData?.value;
      if (snapshot != null) {
        _sample(snapshot.speedBytesPerSecond);
      }
    });
    final liveRecords =
        ref.watch(transfersProvider).asData?.value ?? widget.records;
    final snapshot = ref.watch(engineStateProvider).asData?.value;
    final settings = ref.watch(settingsProvider).asData?.value;
    final rawSpeedLimit = settings?.bandwidthLimitMbPerSec ?? 0;
    final speedLimit = rawSpeedLimit < 0 ? 0 : rawSpeedLimit;
    final speedOptions = <int>{
      0,
      1,
      2,
      5,
      10,
      25,
      if (speedLimit > 0) speedLimit,
    }.toList()..sort();
    final records = liveRecords;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 48).clamp(300.0, 780.0);
    final dialogHeight = (screen.height - 96).clamp(360.0, 660.0);
    var active = 0;
    var completed = 0;
    var failed = 0;
    var cancelled = 0;
    for (final record in records) {
      switch (record.status) {
        case TransferRecordStatus.active:
          active++;
        case TransferRecordStatus.completed:
          completed++;
        case TransferRecordStatus.failed:
          failed++;
        case TransferRecordStatus.cancelled:
          cancelled++;
      }
    }
    final finishedCount = completed + failed + cancelled;
    final liveSpeed = snapshot?.speedBytesPerSecond ?? 0;
    if (liveSpeed > 0) {
      _sample(liveSpeed);
    }
    final remainingBytes = snapshot == null
        ? 0
        : (snapshot.totalBytes - snapshot.bytesTransferred).clamp(0, 1 << 62);
    final eta = estimateEta(
      remainingBytes: remainingBytes,
      speedBytesPerSecond: liveSpeed,
    );
    final filtered = _filter == _TransferFilter.all
        ? records
        : records.where(_matchesFilter).toList(growable: false);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: Row(
        children: <Widget>[
          const Icon(Icons.swap_vert_circle_outlined),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Центр передач',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tight = constraints.maxHeight < 420;
            final compact = tight || constraints.maxWidth < 420;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: <Widget>[
                    _statChip('Активных: $active'),
                    _statChip('Завершено: $completed'),
                    _statChip('С ошибкой: $failed'),
                    _statChip('Отменено: $cancelled'),
                    _statChip('Всего записей: ${records.length}'),
                    if (liveSpeed > 0)
                      _statChip('Скорость: ${formatSpeed(liveSpeed)}'),
                    if (active > 0 && eta != null)
                      _statChip('ETA: ${formatEta(eta)}'),
                  ],
                ),
                if (!tight && _history.values.length >= 2) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    height: 56,
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: CustomPaint(
                      painter: _SpeedGraphPainter(
                        values: _history.values,
                        color: scheme.primary,
                      ),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Text(
                          'График скорости · пик ${formatSpeed(_history.peak)}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (!compact) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    'Очередь и история передач в обоих направлениях (синхронизация и удалённый проводник). '
                    'Дельта-синхронизация переиспользует совпадающие блоки, сжатие gzip уменьшает трафик, '
                    'а незавершённый .part докачивается при следующем запуске.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: <Widget>[
                    for (final filter in _TransferFilter.values)
                      ChoiceChip(
                        label: Text(filter.label),
                        selected: _filter == filter,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          if (_filter != filter) {
                            setState(() {
                              _filter = filter;
                            });
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.speed_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Лимит скорости:',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    DropdownButton<int>(
                      value: speedLimit,
                      isDense: true,
                      underline: const SizedBox.shrink(),
                      items: <DropdownMenuItem<int>>[
                        for (final value in speedOptions)
                          DropdownMenuItem<int>(
                            value: value,
                            child: Text(
                              value == 0
                                  ? 'Без лимита'
                                  : '$value ${context.tr('МБ/с')}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null && value != speedLimit) {
                          unawaited(_setSpeedLimit(value));
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: records.isEmpty
                      ? const _TransferEmptyState(
                          icon: Icons.swap_vert_circle_outlined,
                          title: 'Передач пока не было.',
                          subtitle: 'Здесь появится очередь файлов, скорость, история и ошибки.',
                        )
                      : filtered.isEmpty
                      ? const _TransferEmptyState(
                          icon: Icons.filter_alt_off_outlined,
                          title: 'Нет передач по выбранному фильтру.',
                          subtitle: 'Выберите другой фильтр или откройте все передачи.',
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final record = filtered[index];
                            return TransferRecordTile(
                              record: record,
                              busy: _busyIds.contains(record.id),
                              onPause: () => unawaited(
                                _perform(record, _TransferAction.pause),
                              ),
                              onResume: () => unawaited(
                                _perform(record, _TransferAction.resume),
                              ),
                              onCancel: () => unawaited(_confirmCancel(record)),
                              onRetry: () => unawaited(
                                _perform(record, _TransferAction.retry),
                              ),
                              onOpen: () => unawaited(_openLocal(record)),
                              onDetails: () => unawaited(_showDetails(record)),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
      actions: <Widget>[
        if (finishedCount > 0)
          TextButton.icon(
            onPressed: _clearing
                ? null
                : () => unawaited(_clearFinished(finishedCount)),
            icon: const Icon(Icons.cleaning_services_outlined, size: 18),
            label: const Text('Очистить завершённые'),
          ),
        IconButton(
          tooltip: context.tr('Очистить всю историю'),
          onPressed: _clearing || records.isEmpty
              ? null
              : () => unawaited(_clearHistory()),
          icon: const Icon(Icons.delete_sweep_outlined),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

class _TransferEmptyState extends StatelessWidget {
  const _TransferEmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 42, color: scheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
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

class _SpeedGraphPainter extends CustomPainter {
  _SpeedGraphPainter({required this.values, required this.color});

  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) {
      return;
    }
    var peak = 0.0;
    for (final value in values) {
      if (value > peak) {
        peak = value;
      }
    }
    if (peak <= 0) {
      return;
    }
    final top = 16.0;
    final height = (size.height - top).clamp(1.0, size.height);
    final width = size.width;
    final step = width / (values.length - 1);
    final path = Path();
    final fill = Path();
    for (var i = 0; i < values.length; i++) {
      final x = step * i;
      final y = top + height - (values[i] / peak).clamp(0.0, 1.0) * height;
      if (i == 0) {
        path.moveTo(x, y);
        fill.moveTo(x, size.height);
        fill.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill.lineTo(width, size.height);
    fill.close();
    final fillPaint = Paint()
      ..color = color.withValues(alpha: 0.18)
      ..style = PaintingStyle.fill;
    final linePaint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(fill, fillPaint);
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant _SpeedGraphPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}

/// Строка передачи для центра передач и карточки на дашборде.
class TransferRecordTile extends StatelessWidget {
  const TransferRecordTile({
    super.key,
    required this.record,
    this.busy = false,
    this.onPause,
    this.onResume,
    this.onCancel,
    this.onRetry,
    this.onOpen,
    this.onDetails,
  });

  final TransferRecord record;

  /// Идёт запрос к движку по этой записи — кнопки действий блокируются.
  final bool busy;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;
  final VoidCallback? onOpen;
  final VoidCallback? onDetails;

  Widget _actionButton(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: context.tr(tooltip),
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      padding: const EdgeInsets.all(8),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = record.status;
    final active = status == TransferRecordStatus.active;
    final paused = active && record.paused;
    final statusLabel = paused ? 'Пауза' : status.label;
    final Color color;
    final IconData icon;
    switch (status) {
      case TransferRecordStatus.active:
        if (paused) {
          color = scheme.tertiary;
          icon = Icons.pause_circle_outline_rounded;
        } else {
          color = scheme.primary;
          icon = Icons.sync_rounded;
        }
      case TransferRecordStatus.completed:
        color = scheme.primary;
        icon = Icons.check_circle_rounded;
      case TransferRecordStatus.failed:
        color = scheme.error;
        icon = Icons.error_rounded;
      case TransferRecordStatus.cancelled:
        color = scheme.onSurfaceVariant;
        icon = Icons.cancel_rounded;
    }
    final eta = active && !paused
        ? estimateEta(
            remainingBytes: record.totalBytes - record.receivedBytes,
            speedBytesPerSecond: record.speedBytesPerSecond,
          )
        : null;
    final subtitleParts = <String>[
      record.peerName.isEmpty ? '—' : record.peerName,
      record.category.label,
      '${formatBytes(record.receivedBytes)} / ${formatBytes(record.totalBytes)}',
      if (active && !paused && record.speedBytesPerSecond > 0)
        formatSpeed(record.speedBytesPerSecond),
      if (eta != null) 'ETA ${formatEta(eta)}',
      statusLabel,
    ];
    final actions = <Widget>[];
    if (active) {
      if (paused) {
        if (onResume != null) {
          actions.add(
            _actionButton(
              context,
              tooltip: context.tr('Продолжить'),
              icon: Icons.play_circle_outline_rounded,
              onPressed: busy ? null : onResume,
            ),
          );
        }
      } else if (onPause != null) {
        actions.add(
          _actionButton(
            context,
            tooltip: context.tr('Пауза'),
            icon: Icons.pause_circle_outline_rounded,
            onPressed: busy ? null : onPause,
          ),
        );
      }
      if (onCancel != null) {
        actions.add(
          _actionButton(
            context,
            tooltip: context.tr('Отменить'),
            icon: Icons.cancel_outlined,
            onPressed: busy ? null : onCancel,
          ),
        );
      }
    } else if (status == TransferRecordStatus.failed ||
        status == TransferRecordStatus.cancelled) {
      if (onRetry != null) {
        actions.add(
          _actionButton(
            context,
            tooltip: context.tr('Повторить'),
            icon: Icons.refresh_rounded,
            onPressed: busy ? null : onRetry,
          ),
        );
      }
    }
    if (record.localPath.isNotEmpty && onOpen != null) {
      actions.add(
        _actionButton(
          context,
          tooltip: context.tr('Открыть папку или файл'),
          icon: Icons.folder_open_rounded,
          onPressed: onOpen,
        ),
      );
    }
    if (onDetails != null) {
      actions.add(
        _actionButton(
          context,
          tooltip: context.tr('Подробнее'),
          icon: Icons.info_outline_rounded,
          onPressed: onDetails,
        ),
      );
    }
    return Semantics(
      container: true,
      label: '${record.fileName}. ${subtitleParts.join(', ')}',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(icon, color: color),
                    title: Text(
                      record.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      '${subtitleParts.join(' · ')}${record.error == null ? '' : '\n${record.error}'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: status == TransferRecordStatus.failed
                            ? scheme.error
                            : null,
                      ),
                    ),
                    trailing: Text(
                      formatTime(record.updatedAt),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (active)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: record.totalBytes > 0 ? record.fraction : null,
                          minHeight: 5,
                          color: paused ? scheme.tertiary : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (actions.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 2,
                  runSpacing: 2,
                  children: actions,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
