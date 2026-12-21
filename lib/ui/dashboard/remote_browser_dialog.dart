/// Удалённый проводник: просмотр файлов сопряжённого устройства и скачивание
/// выбранных файлов по требованию через E2EE-канал (без полной синхронизации).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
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
  bool _uploading = false;
  int _uploadReceived = 0;
  int _uploadTotal = 0;
  double _uploadSpeed = 0;
  String? _previewKey;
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

  Future<void> _pickAndUpload() async {
    if (_uploading || _downloading) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл для отправки на устройство',
      );
      if (file == null || !mounted) {
        return;
      }
      final path = file.path;
      if (path == null || path.isEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Не удалось получить путь к выбранному файлу')),
          );
        return;
      }
      setState(() {
        _uploading = true;
        _uploadReceived = 0;
        _uploadTotal = 0;
        _uploadSpeed = 0;
      });
      final services = ref.read(appServicesProvider);
      final relativePath = await services.engine.uploadFileToRemote(
        localPath: path,
        category: _category,
        onProgress: (sent, total, speed) {
          if (!mounted) {
            return;
          }
          setState(() {
            _uploadReceived = sent;
            _uploadTotal = total;
            _uploadSpeed = speed;
          });
        },
      );
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Файл отправлен на устройство: $relativePath')),
        );
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Не удалось отправить файл на устройство: $error')),
          );
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _uploadSpeed = 0;
        });
      }
    }
  }

  bool get _downloading => _activeKey != null;

  bool _isPreviewable(RemoteFileEntry entry) {
    final ext = entry.fileName.contains('.')
        ? '.${entry.fileName.split('.').last.toLowerCase()}'
        : '';
    const images = <String>{'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp'};
    const texts = <String>{
      '.txt', '.md', '.json', '.csv', '.log', '.xml', '.yaml', '.yml', '.ini', '.conf', '.dart',
    };
    return images.contains(ext) || texts.contains(ext);
  }

  bool _isImageFile(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp');
  }

  Future<void> _previewFile(RemoteFileEntry entry) async {
    final key = _keyOf(entry);
    if (_previewKey != null) {
      return;
    }
    setState(() => _previewKey = key);
    try {
      final services = ref.read(appServicesProvider);
      final path = await services.engine.fetchRemoteFileToTemp(entry);
      if (!mounted) {
        return;
      }
      Widget content;
      if (_isImageFile(entry.fileName)) {
        content = Image.file(
          File(path),
          fit: BoxFit.contain,
          errorBuilder: (context, error, stackTrace) => const Center(
            child: Text('Не удалось отобразить изображение'),
          ),
        );
      } else {
        final bytes = await File(path).readAsBytes();
        if (!mounted) {
          return;
        }
        final clipped = bytes.length > 200 * 1024 ? bytes.sublist(0, 200 * 1024) : bytes;
        final text = utf8.decode(clipped, allowMalformed: true);
        content = SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            text.isEmpty ? 'Файл пуст' : text,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          ),
        );
      }
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Row(
            children: <Widget>[
              const Icon(Icons.visibility_outlined),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 760,
            height: 540,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(child: content),
                const SizedBox(height: 8),
                Text(
                  '${entry.category.label} · ${formatBytes(entry.size)} · ${formatDateTime(entry.modifiedAt)} · ${entry.relativePath}',
                  style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                        color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                      ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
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
            SnackBar(content: Text('Не удалось открыть предпросмотр: $error')),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _previewKey = null);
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
    final downloading = _downloading;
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
                    tooltip: context.tr('Закрыть'),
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
                        labelText: context.tr('Поиск файлов на устройстве'),
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: IconButton(
                          tooltip: context.tr('Найти'),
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
                      decoration: InputDecoration(
                        labelText: context.tr('Категория'),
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
                    tooltip: context.tr('Обновить'),
                    onPressed: downloading || _uploading ? null : _load,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    onPressed: downloading || _uploading ? null : _pickAndUpload,
                    icon: Icon(
                      _uploading ? Icons.hourglass_top_rounded : Icons.upload_file_rounded,
                    ),
                    label: Text(_uploading ? 'Отправка…' : 'Загрузить на устройство'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_uploading) ...<Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: _uploadTotal > 0
                              ? (_uploadReceived / _uploadTotal).clamp(0.0, 1.0)
                              : null,
                          minHeight: 8,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${formatBytes(_uploadReceived)} / ${formatBytes(_uploadTotal)} · ${formatSpeed(_uploadSpeed)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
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
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        if (_isPreviewable(entry))
                                          IconButton.filledTonal(
                                            tooltip: context.tr('Предпросмотр'),
                                            onPressed: !_uploading &&
                                                    _previewKey == null
                                                ? () => unawaited(_previewFile(entry))
                                                : null,
                                            icon: Icon(
                                              _previewKey == key
                                                  ? Icons.hourglass_top_rounded
                                                  : Icons.visibility_outlined,
                                            ),
                                          ),
                                        if (_isPreviewable(entry)) const SizedBox(width: 6),
                                        if (savedPath != null)
                                          Tooltip(
                                            message: 'Сохранено: $savedPath',
                                            child: Icon(
                                              Icons.check_circle_rounded,
                                              color: scheme.primary,
                                            ),
                                          )
                                        else
                                          IconButton.filledTonal(
                                            tooltip: context.tr('Скачать'),
                                            onPressed: downloading
                                                ? null
                                                : () => unawaited(_download(entry)),
                                            icon: Icon(
                                              isActive
                                                  ? Icons.hourglass_top_rounded
                                                  : Icons.download_rounded,
                                            ),
                                          ),
                                      ],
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
