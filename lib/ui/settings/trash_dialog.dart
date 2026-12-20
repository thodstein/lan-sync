/// Диалог просмотра и восстановления файлов из локальной корзины версий .lansync_trash.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/file_models.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class TrashDialog extends ConsumerStatefulWidget {
  const TrashDialog({super.key});

  @override
  ConsumerState<TrashDialog> createState() => _TrashDialogState();
}

class _TrashDialogState extends ConsumerState<TrashDialog> {
  List<TrashItem>? _items;
  String? _busyKey;
  String? _error;
  int _retentionDays = 14;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reload();
    });
  }

  Future<void> _reload() async {
    if (mounted) {
      setState(() {
        _items = null;
        _error = null;
      });
    }
    try {
      final services = ref.read(appServicesProvider);
      final items = await services.engine.listTrashItems();
      final settings = await services.db.getSettings();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _retentionDays = settings.trashRetentionDays;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось прочитать корзину: $error';
        });
      }
    }
  }

  Future<void> _restore(TrashItem item) async {
    if (_busyKey != null) {
      return;
    }
    final key = '${item.batchName}|${item.relativePath}';
    setState(() {
      _busyKey = key;
      _error = null;
    });
    try {
      final path = await ref
          .read(appServicesProvider)
          .engine
          .restoreTrashItem(item);
      if (!mounted) {
        return;
      }
      setState(() {
        _items = _items
            ?.where(
              (candidate) =>
                  !(candidate.batchName == item.batchName &&
                      candidate.relativePath == item.relativePath),
            )
            .toList(growable: false);
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Файл восстановлен: $path')));
      // Возвращённый файл сразу индексируется и при необходимости отправляется партнёру.
      unawaited(ref.read(appServicesProvider).engine.syncNow());
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось восстановить файл: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyKey = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = _items;
    final totalBytes = items?.fold<int>(0, (sum, item) => sum + item.size) ?? 0;
    return AlertDialog(
      icon: const Icon(Icons.restore_from_trash_rounded),
      title: const Text('Корзина версий .lansync_trash'),
      content: SizedBox(
        width: 620,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (items != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'Файлов: ${items.length} · ${formatBytes(totalBytes)} · '
                  'срок хранения: $_retentionDays дн. (более старые версии удаляются автоматически). '
                  'Восстановление возвращает файл на исходное место; при занятом пути создаётся копия .conflict_Restored_….',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                ),
              ),
            Expanded(
              child: items == null
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.inbox_rounded,
                                size: 48,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 10),
                              Text('Корзина пуста', style: theme.textTheme.titleMedium),
                              const SizedBox(height: 4),
                              Text(
                                'Сюда попадают перезаписанные и удалённые копии файлов на ПК.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final item = items[index];
                            final key = '${item.batchName}|${item.relativePath}';
                            final busy = _busyKey == key;
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 4),
                              leading: const Icon(Icons.insert_drive_file_outlined),
                              title: Text(
                                item.fileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${item.relativePath}${item.legacy ? ' · старый формат' : ''}\n'
                                'Перемещён: ${formatDateTime(item.deletedAt)} · ${formatBytes(item.size)}',
                                style: theme.textTheme.bodySmall,
                              ),
                              isThreeLine: true,
                              trailing: OutlinedButton.icon(
                                onPressed: _busyKey == null ? () => _restore(item) : null,
                                icon: busy
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.restore_rounded, size: 18),
                                label: const Text('Вернуть'),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton.icon(
          onPressed: _busyKey == null ? _reload : null,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Обновить'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
