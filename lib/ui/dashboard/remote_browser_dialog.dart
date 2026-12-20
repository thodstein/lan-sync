/// Удалённый проводник: просмотр файлов сопряжённого устройства и скачивание
/// выбранных файлов по требованию через E2EE-канал (без полной синхронизации).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class RemoteBrowserDialog extends ConsumerStatefulWidget {
  const RemoteBrowserDialog({super.key});

  @override
  ConsumerState<RemoteBrowserDialog> createState() => _RemoteBrowserDialogState();
}

class _RemoteBrowserDialogState extends ConsumerState<RemoteBrowserDialog> {
  final TextEditingController _searchController = TextEditingController();
  List<RemoteFileEntry> _entries = const <RemoteFileEntry>[];
  FileCategory? _category;
  bool _loading = false;
  String? _error;
  String? _activeKey;
  int _received = 0;
  int _total = 0;
  double _speed = 0;
  final Map<String, String> _downloaded = <String, String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _keyOf(RemoteFileEntry entry) => '${entry.category.name}|${entry.relativePath}|${entry.sha256}';

  Future<void> _load() async {
    if (_loading) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final services = ref.read(appServicesProvider);
      final entries = await services.engine.browseRemoteFiles(
        query: _searchController.text.trim(),
        category: _category?.name,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _download(RemoteFileEntry entry) async {
    if (_activeKey != null) {
      return;
    }
    final key = _keyOf(entry);
    setState(() {
      _activeKey = key;
      _received = 0;
      _total = entry.size;
      _speed = 0;
    });
    try {
      final services = ref.read(appServicesProvider);
      final path = await services.engine.downloadRemoteFile(
        entry,
        onProgress: (received, total, speed) {
          if (!mounted) {
            return;
          }
          setState(() {
            _received = received;
            _total = total;
            _speed = speed;
          });
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _downloaded[key] = path;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Файл скачан: $path')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('Не удалось скачать файл: $error')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeKey = null;
          _speed = 0;
        });
      }
    }
  }

  IconData _iconFor(FileCategory category) {
    switch (category) {
      case FileCategory.photos:
      case FileCategory.screenshots:
        return Icons.image_outlined;
      case FileCategory.videos:
        return Icons.videocam_outlined;
      case FileCategory.documents:
        return Icons.description_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  double? get _progress {
    if (_total <= 0) {
      return null;
    }
    return (_received / _total).clamp(0.0, 1.0).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final downloading = _activeKey != null;
    return Dialog(
      child: SizedBox(
        width: 780,
        height: 600,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.folder_shared_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Удалённый проводник',
                          style: theme.textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          'Файлы на сопряжённом устройстве — скачивайте выбранные по E2EE-каналу с докачкой.',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onSubmitted: (_) => unawaited(_load()),
                      decoration: InputDecoration(
                        labelText: 'Поиск файлов на устройстве',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: IconButton(
                          tooltip: 'Найти',
                          onPressed: downloading ? null : _load,
                          icon: const Icon(Icons.arrow_forward_rounded),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 190,
                    child: DropdownButtonFormField<FileCategory?>(
                      initialValue: _category,
                      decoration: const InputDecoration(
                        labelText: 'Категория',
                        prefixIcon: Icon(Icons.filter_list_rounded),
                      ),
                      items: <DropdownMenuItem<FileCategory?>>[
                        const DropdownMenuItem<FileCategory?>(
                          value: null,
                          child: Text('Все'),
                        ),
                        for (final category in FileCategory.values)
                          if (category.isFileCategory)
                            DropdownMenuItem<FileCategory?>(
                              value: category,
                              child: Text(category.label),
                            ),
                      ],
                      onChanged: downloading
                          ? null
                          : (value) {
                              setState(() {
                                _category = value;
                              });
                              unawaited(_load());
                            },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Обновить',
                    onPressed: downloading ? null : _load,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (downloading) ...<Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: _progress,
                          minHeight: 8,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${formatBytes(_received)} / ${formatBytes(_total)} · ${formatSpeed(_speed)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
              Expanded(
                child: _loading && _entries.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.cloud_off_outlined,
                                  size: 46,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Не удалось получить список файлов:\n$_error',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                                const SizedBox(height: 12),
                                FilledButton.tonalIcon(
                                  onPressed: _load,
                                  icon: const Icon(Icons.refresh_rounded),
                                  label: const Text('Повторить'),
                                ),
                              ],
                            ),
                          )
                        : _entries.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.folder_off_outlined,
                                      size: 46,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'Файлов не найдено. Убедитесь, что нужные категории включены на обоих устройствах, и нажмите «Обновить».',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodyMedium,
                                    ),
                                  ],
                                ),
                              )
                            : ListView.separated(
                                itemCount: _entries.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  final entry = _entries[index];
                                  final key = _keyOf(entry);
                                  final savedPath = _downloaded[key];
                                  final isActive = _activeKey == key;
                                  return ListTile(
                                    leading: Icon(_iconFor(entry.category)),
                                    title: Text(
                                      entry.fileName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(
                                      '${entry.category.label} · ${formatBytes(entry.size)} · ${formatDateTime(entry.modifiedAt)}\n${entry.relativePath}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    isThreeLine: true,
                                    trailing: savedPath != null
                                        ? Tooltip(
                                            message: 'Сохранено: $savedPath',
                                            child: Icon(
                                              Icons.check_circle_rounded,
                                              color: scheme.primary,
                                            ),
                                          )
                                        : IconButton.filledTonal(
                                            tooltip: 'Скачать',
                                            onPressed: downloading
                                                ? null
                                                : () => unawaited(_download(entry)),
                                            icon: Icon(
                                              isActive
                                                  ? Icons.hourglass_top_rounded
                                                  : Icons.download_rounded,
                                            ),
                                          ),
                                  );
                                },
                              ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Найдено файлов: ${_entries.length}. Скачанные файлы сохраняются в «Загрузки/LAN Sync Remote/<устройство>/».',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Закрыть'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
