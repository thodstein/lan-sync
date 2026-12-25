/// «Машина времени»: история версий файлов в .lansync_trash с предпросмотром,
/// восстановлением и настройкой срока хранения.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/file_models.dart';
import '../l10n_ui.dart';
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
  String? _previewKey;
  int _retentionDays = 14;

  static const List<int> _retentionOptions = <int>[7, 14, 30, 60, 90];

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

  String _keyOf(TrashItem item) => '${item.batchName}|${item.relativePath}';

  Future<void> _restore(TrashItem item) async {
    if (_busyKey != null) {
      return;
    }
    final key = _keyOf(item);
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

  Future<void> _setRetention(int days) async {
    final services = ref.read(appServicesProvider);
    await services.db.updateSettings(
      AppSettingsCompanion(trashRetentionDays: Value(days)),
    );
    final removed = await services.engine.cleanupTrash();
    await _reload();
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              removed > 0
                  ? 'Срок хранения: $days дн. Удалено старых версий: $removed.'
                  : 'Срок хранения версий: $days дн.',
            ),
          ),
        );
    }
  }

  bool _isImage(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp');
  }

  bool _isText(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.txt') ||
        lower.endsWith('.md') ||
        lower.endsWith('.json') ||
        lower.endsWith('.csv') ||
        lower.endsWith('.log') ||
        lower.endsWith('.xml') ||
        lower.endsWith('.yaml') ||
        lower.endsWith('.yml') ||
        lower.endsWith('.ini') ||
        lower.endsWith('.conf') ||
        lower.endsWith('.dart');
  }

  Future<void> _preview(TrashItem item) async {
    if (_previewKey != null) {
      return;
    }
    if (!_isImage(item.fileName) && !_isText(item.fileName)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Предпросмотр доступен для изображений и текстовых файлов',
            ),
          ),
        );
      return;
    }
    final key = _keyOf(item);
    setState(() => _previewKey = key);
    try {
      final services = ref.read(appServicesProvider);
      final path = await services.engine.trashItemFilePath(item);
      if (!mounted) {
        return;
      }
      final Widget content;
      if (_isImage(item.fileName)) {
        content = Image.file(
          File(path),
          fit: BoxFit.contain,
          errorBuilder: (context, error, stackTrace) =>
              const Center(child: Text('Не удалось отобразить изображение')),
        );
      } else {
        final bytes = await File(path).readAsBytes();
        if (!mounted) {
          return;
        }
        final clipped = bytes.length > 200 * 1024
            ? bytes.sublist(0, 200 * 1024)
            : bytes;
        final text = utf8.decode(clipped, allowMalformed: true);
        content = SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            text.isEmpty ? 'Файл пуст' : text,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontFamily: 'monospace'),
          ),
        );
      }
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            item.fileName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          content: SizedBox(
            width: 720,
            height: 500,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(child: content),
                const SizedBox(height: 8),
                Text(
                  'Версия от ${formatDateTime(item.deletedAt)} · ${formatBytes(item.size)} · ${item.relativePath}',
                  style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                    color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Не удалось открыть версию: $error')),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _previewKey = null);
      }
    }
  }

  Widget _buildVersionTile(ThemeData theme, TrashItem item) {
    final key = _keyOf(item);
    final busy = _busyKey == key;
    final previewable = _isImage(item.fileName) || _isText(item.fileName);
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.only(left: 12),
      leading: const Icon(Icons.history_rounded, size: 20),
      title: Text(
        'Версия от ${formatDateTime(item.deletedAt)}',
        style: theme.textTheme.bodyMedium,
      ),
      subtitle: Text(
        '${formatBytes(item.size)}${item.legacy ? ' · старый формат' : ''} · ${item.relativePath}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (previewable)
            IconButton(
              tooltip: 'Предпросмотр',
              icon: _previewKey == key
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.visibility_outlined, size: 20),
              onPressed: _busyKey == null && _previewKey == null
                  ? () => unawaited(_preview(item))
                  : null,
            ),
          OutlinedButton.icon(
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
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = _items;
    final totalBytes = items?.fold<int>(0, (sum, item) => sum + item.size) ?? 0;
    final groups = <String, List<TrashItem>>{};
    if (items != null) {
      for (final item in items) {
        groups.putIfAbsent(item.relativePath, () => <TrashItem>[]).add(item);
      }
      for (final versions in groups.values) {
        versions.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
      }
    }
    final groupKeys = groups.keys.toList()
      ..sort((a, b) {
        final aTime = groups[a]!.first.deletedAt;
        final bTime = groups[b]!.first.deletedAt;
        return bTime.compareTo(aTime);
      });
    final screen = MediaQuery.sizeOf(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      icon: const Icon(Icons.history_rounded),
      title: const Text('Машина времени: версии файлов (.lansync_trash)'),
      content: SizedBox(
        width: (screen.width - 80).clamp(240.0, 700.0),
        height: (screen.height - 180).clamp(260.0, 540.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (items != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Файлов: ${items.length} (${groupKeys.length} путей) · ${formatBytes(totalBytes)}. '
                  'Каждый путь сгруппирован по версиям; восстановление возвращает выбранную версию на исходное место '
                  '(при занятом пути создаётся копия .conflict_Restored_…).',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.schedule_rounded, size: 18),
                    SizedBox(width: 8),
                    Text('Срок хранения версий:'),
                  ],
                ),
                DropdownButton<int>(
                  value: _retentionOptions.contains(_retentionDays)
                      ? _retentionDays
                      : 14,
                  items: <DropdownMenuItem<int>>[
                    for (final days in _retentionOptions)
                      DropdownMenuItem<int>(
                        value: days,
                        child: Text('$days дн.'),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      unawaited(_setRetention(value));
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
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
                          Text(
                            'Корзина пуста',
                            style: theme.textTheme.titleMedium,
                          ),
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
                  : ListView.builder(
                      itemCount: groupKeys.length,
                      itemBuilder: (context, index) {
                        final relativePath = groupKeys[index];
                        final versions = groups[relativePath]!;
                        final latest = versions.first;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ExpansionTile(
                            leading: const Icon(
                              Icons.insert_drive_file_outlined,
                            ),
                            title: Text(
                              latest.fileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              'Версий: ${versions.length} · последняя ${formatDateTime(latest.deletedAt)}',
                              style: theme.textTheme.bodySmall,
                            ),
                            children: <Widget>[
                              for (final item in versions)
                                _buildVersionTile(theme, item),
                            ],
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
          onPressed: _busyKey == null && _previewKey == null ? _reload : null,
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
