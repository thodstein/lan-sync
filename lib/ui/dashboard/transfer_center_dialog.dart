/// Центр передач: активные файлы, история, скорость, ошибки и прогресс.
library;

import '../l10n_ui.dart';

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../ui_formatters.dart';

class TransferCenterDialog extends StatelessWidget {
  const TransferCenterDialog({super.key, required this.records});

  final List<TransferRecord> records;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = records
        .where((record) => record.status == TransferRecordStatus.active)
        .length;
    final failed = records
        .where((record) => record.status == TransferRecordStatus.failed)
        .length;
    final completed = records
        .where((record) => record.status == TransferRecordStatus.completed)
        .length;
    return AlertDialog(
      icon: const Icon(Icons.swap_vert_circle_outlined),
      title: const Text('Центр передач'),
      content: SizedBox(
        width: 700,
        height: 540,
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
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Очередь и история передач в обоих направлениях (синхронизация и удалённый проводник). '
              'Отмена синхронизации прерывает текущий файл; незавершённый .part будет докачан при следующем запуске.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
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
    final subtitleParts = <String>[
      record.peerName.isEmpty ? '—' : record.peerName,
      record.category.label,
      '${formatBytes(record.receivedBytes)} / ${formatBytes(record.totalBytes)}',
      if (status == TransferRecordStatus.active && record.speedBytesPerSecond > 0)
        formatSpeed(record.speedBytesPerSecond),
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
