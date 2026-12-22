/// Диалог подробностей одной записи центра передач.
library;

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../network/transport/transfer_tuning.dart';
import '../l10n_ui.dart';
import '../ui_formatters.dart';

class TransferDetailsDialog extends StatefulWidget {
  const TransferDetailsDialog({super.key, required this.record});

  final TransferRecord record;

  @override
  State<TransferDetailsDialog> createState() => _TransferDetailsDialogState();
}

class _TransferDetailsDialogState extends State<TransferDetailsDialog> {
  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copyToClipboard(String text, String successMessage) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) {
        return;
      }
      _snack(successMessage);
    } catch (_) {
      if (!mounted) {
        return;
      }
      _snack('Не удалось скопировать в буфер обмена');
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = record.status;
    final active = status == TransferRecordStatus.active;
    final paused = active && record.paused;
    final statusLabel = paused ? 'Пауза' : status.label;
    final IconData statusIcon;
    final Color statusColor;
    switch (status) {
      case TransferRecordStatus.active:
        if (paused) {
          statusIcon = Icons.pause_circle_outline_rounded;
          statusColor = scheme.tertiary;
        } else {
          statusIcon = Icons.sync_rounded;
          statusColor = scheme.primary;
        }
      case TransferRecordStatus.completed:
        statusIcon = Icons.check_circle_rounded;
        statusColor = scheme.primary;
      case TransferRecordStatus.failed:
        statusIcon = Icons.error_rounded;
        statusColor = scheme.error;
      case TransferRecordStatus.cancelled:
        statusIcon = Icons.cancel_rounded;
        statusColor = scheme.onSurfaceVariant;
    }
    final eta = active && !paused
        ? estimateEta(
            remainingBytes: record.totalBytes - record.receivedBytes,
            speedBytesPerSecond: record.speedBytesPerSecond,
          )
        : null;
    final peerText = record.peerName.isEmpty
        ? (record.peerId.isEmpty ? '—' : record.peerId)
        : '${record.peerName}${record.peerId.isEmpty ? '' : ' (${record.peerId})'}';
    final width = (MediaQuery.sizeOf(context).width - 96).clamp(260.0, 560.0);
    final error = record.error;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      icon: Icon(statusIcon, color: statusColor),
      title: Text(
        record.fileName,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: width,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: record.fraction,
                  minHeight: 8,
                  color: paused ? scheme.tertiary : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Прогресс: ${(record.fraction * 100).toStringAsFixed(0)}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              _infoRow(
                context,
                'Направление',
                record.incoming ? 'Входящая' : 'Исходящая',
              ),
              _infoRow(context, 'Пир', peerText),
              _infoRow(context, 'Категория', record.category.label),
              _infoRow(context, 'Статус', statusLabel),
              _infoRow(
                context,
                'Получено / всего',
                '${formatBytes(record.receivedBytes)} / ${formatBytes(record.totalBytes)}',
              ),
              _infoRow(
                context,
                'Скорость',
                active ? formatSpeed(record.speedBytesPerSecond) : '—',
              ),
              _infoRow(context, 'ETA', eta == null ? '—' : formatEta(eta)),
              _infoRow(context, 'Начало', formatDateTime(record.startedAt)),
              _infoRow(context, 'Обновлено', formatDateTime(record.updatedAt)),
              const SizedBox(height: 8),
              _codeBlock(
                context,
                label: 'SHA-256',
                value: record.sha256,
                monospace: true,
              ),
              const SizedBox(height: 4),
              _codeBlock(
                context,
                label: 'Локальный путь',
                value: record.localPath,
                monospace: false,
              ),
              if (error != null && error.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Ошибка',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onErrorContainer,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              error,
                              style: TextStyle(color: scheme.onErrorContainer),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (record.sha256.isNotEmpty)
          TextButton.icon(
            onPressed: () => unawaited(
              _copyToClipboard(
                record.sha256,
                'SHA-256 скопирован в буфер обмена',
              ),
            ),
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Копировать SHA-256'),
          ),
        if (record.localPath.isNotEmpty)
          TextButton.icon(
            onPressed: () => unawaited(
              _copyToClipboard(
                record.localPath,
                'Путь скопирован в буфер обмена',
              ),
            ),
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Копировать путь'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _infoRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }

  Widget _codeBlock(
    BuildContext context, {
    required String label,
    required String value,
    required bool monospace,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (value.isEmpty) {
      return _infoRow(context, label, '—');
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: SelectableText(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: monospace ? 'monospace' : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
