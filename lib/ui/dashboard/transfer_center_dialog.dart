/// Центр передач: активные файлы, история, скорость, ошибки и прогресс.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../network/transport/transfer_tuning.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class TransferCenterDialog extends ConsumerStatefulWidget {
  const TransferCenterDialog({super.key, required this.records});

  final List<TransferRecord> records;

  @override
  ConsumerState<TransferCenterDialog> createState() => _TransferCenterDialogState();
}

class _TransferCenterDialogState extends ConsumerState<TransferCenterDialog> {
  final SpeedHistory _history = SpeedHistory(maxPoints: 48);
  DateTime _lastSampleAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _sample(double speed) {
    final now = DateTime.now();
    if (now.difference(_lastSampleAt).inMilliseconds < 300) {
      return;
    }
    _lastSampleAt = now;
    _history.add(speed);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(engineStateProvider, (previous, next) {
      final snapshot = next.asData?.value;
      if (snapshot != null) {
        _sample(snapshot.speedBytesPerSecond);
      }
    });
    final liveRecords = ref.watch(transfersProvider).asData?.value ?? widget.records;
    final snapshot = ref.watch(engineStateProvider).asData?.value;
    final records = liveRecords;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = records
        .where((record) => record.status == TransferRecordStatus.active)
        .length;
    final failed = records
        .where((record) => record.status == TransferRecordStatus.failed)
        .length;
    final completed = records
        .where((record) => record.status == TransferRecordStatus.completed)
        .length;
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
    return AlertDialog(
      icon: const Icon(Icons.swap_vert_circle_outlined),
      title: const Text('Центр передач'),
      content: SizedBox(
        width: 700,
        height: 580,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                Chip(label: Text('Активных: $active')),
                Chip(label: Text('Завершено: $completed')),
                Chip(label: Text('С ошибкой: $failed')),
                Chip(label: Text('Всего записей: ${records.length}')),
                if (liveSpeed > 0) Chip(label: Text('Скорость: ${formatSpeed(liveSpeed)}')),
                if (active > 0 && eta != null) Chip(label: Text('ETA: ${formatEta(eta)}')),
              ],
            ),
            const SizedBox(height: 8),
            if (_history.values.length >= 2) ...<Widget>[
              Container(
                height: 56,
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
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
              const SizedBox(height: 8),
            ],
            Text(
              'Очередь и история передач в обоих направлениях (синхронизация и удалённый проводник). '
              'Дельта-синхронизация переиспользует совпадающие блоки, сжатие gzip уменьшает трафик, '
              'а незавершённый .part докачивается при следующем запуске.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: records.isEmpty
                  ? Center(
                      child: Text(
                        'Передач пока не было.',
                        style: theme.textTheme.bodyMedium,
                      ),
                    )
                  : ListView.separated(
                      itemCount: records.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        return TransferRecordTile(record: records[index]);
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
  const TransferRecordTile({super.key, required this.record});

  final TransferRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = record.status;
    final Color color;
    final IconData icon;
    switch (status) {
      case TransferRecordStatus.active:
        color = scheme.primary;
        icon = Icons.sync_rounded;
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
    final eta = status == TransferRecordStatus.active
        ? estimateEta(
            remainingBytes: record.totalBytes - record.receivedBytes,
            speedBytesPerSecond: record.speedBytesPerSecond,
          )
        : null;
    final subtitleParts = <String>[
      record.peerName.isEmpty ? '—' : record.peerName,
      record.category.label,
      '${formatBytes(record.receivedBytes)} / ${formatBytes(record.totalBytes)}',
      if (status == TransferRecordStatus.active && record.speedBytesPerSecond > 0)
        formatSpeed(record.speedBytesPerSecond),
      if (eta != null) 'ETA ${formatEta(eta)}',
      status.label,
    ];
    return Semantics(
      container: true,
      label: '${record.fileName}. ${subtitleParts.join(', ')}',
      child: ExcludeSemantics(
        child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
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
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${subtitleParts.join(' · ')}${record.error == null ? '' : '\n${record.error}'}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: status == TransferRecordStatus.failed ? scheme.error : null,
              ),
            ),
            trailing: Text(
              formatTime(record.updatedAt),
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (status == TransferRecordStatus.active)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: record.totalBytes > 0 ? record.fraction : null,
                  minHeight: 5,
                ),
              ),
            ),
        ],
      ),
        ),
      ),
    );
  }
}
