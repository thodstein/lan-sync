/// Удалённый проводник 2.1: дерево папок с навигацией, сортировка и пагинация,
/// live-поиск, мультивыбор и пакетные операции, медиа-предпросмотр, загрузка
/// файлов в текущую папку, выбор политики конфликта при скачивании, создание/
/// переименование/удаление файлов и папок, а также офлайн-очередь операций.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:video_player/video_player.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class RemoteBrowserDialog extends ConsumerStatefulWidget {
  const RemoteBrowserDialog({
    super.key,
    this.peerId,
    this.peerName,
    this.pickFiles,
    this.openLocalPath,
  });

  /// Идентификатор целевого сопряжённого устройства (deviceId). Если не задан,
  /// используется текущее активное E2EE-соединение (поведение по умолчанию).
  final String? peerId;

  /// Отображаемое имя целевого устройства для заголовка диалога.
  final String? peerName;

  /// Необязательный выбор файлов для загрузки (используется в тестах/обёртках).
  /// По умолчанию вызывается [FilePicker.pickFiles].
  final Future<List<String>> Function()? pickFiles;

  /// Необязательное открытие локального пути (используется в тестах/обёртках).
  /// Возвращает true, если путь удалось открыть.
  final Future<bool> Function(String path)? openLocalPath;

  @override
  ConsumerState<RemoteBrowserDialog> createState() =>
      _RemoteBrowserDialogState();
}

class _ConflictChoice {
  const _ConflictChoice(this.policy, this.applyToAll);

  final RemoteDownloadConflictPolicy policy;
  final bool applyToAll;
}

String _queueTypeLabel(String type) {
  switch (type) {
    case 'upload':
      return 'Загрузка файла на устройство';
    case 'download':
      return 'Скачивание файла';
    case 'mkdir':
      return 'Создание папки';
    case 'rename':
      return 'Переименование файла';
    case 'delete':
      return 'Удаление файла';
    case 'rename_folder':
      return 'Переименование папки';
    case 'delete_folder':
      return 'Удаление папки';
    default:
      return type;
  }
}

class _RemoteBrowserDialogState extends ConsumerState<RemoteBrowserDialog> {
  static const int _pageSize = 200;

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  List<RemoteFileEntry> _entries = const <RemoteFileEntry>[];
  List<RemoteFolderEntry> _folders = const <RemoteFolderEntry>[];
  String _folder = '';
  FileCategory? _category;
  RemoteSortField _sort = RemoteSortField.modified;
  RemoteSortOrder _order = RemoteSortOrder.desc;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  int _listingTotal = 0;
  bool _hasMore = false;
  int? _nextCursor;
  int _loadGeneration = 0;

  final Set<String> _selected = <String>{};
  String? _activeKey;
  String? _activeRemotePath;
  String? _activeDownloadName;
  int _received = 0;
  int _total = 0;
  double _speed = 0;
  int _batchDone = 0;
  int _batchTotal = 0;
  bool _operationCancelled = false;

  bool _uploading = false;
  String? _activeUploadPath;
  String? _uploadFileName;
  int _uploadIndex = 0;
  int _uploadCount = 0;
  int _uploadReceived = 0;
  int _uploadTotal = 0;
  double _uploadSpeed = 0;

  String? _previewKey;
  int _queueCount = 0;
  final Map<String, String> _downloaded = <String, String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
      unawaited(_refreshQueueCount());
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  String _keyOf(RemoteFileEntry entry) =>
      '${entry.category.name}|${entry.relativePath}|${entry.sha256}';

  String? _normalizedPeerId() {
    final raw = widget.peerId;
    if (raw == null) {
      return null;
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  bool get _downloading => _activeKey != null;

  bool get _busy => _downloading || _uploading;

  Future<void> _refreshQueueCount() async {
    try {
      final services = ref.read(appServicesProvider);
      final rows = await services.db.getRemoteQueueEntries();
      final peerId = _normalizedPeerId();
      final count = rows.where((row) {
        if (row.status != 'pending' && row.status != 'failed') {
          return false;
        }
        return peerId == null || row.peerId == peerId;
      }).length;
      if (mounted) {
        setState(() => _queueCount = count);
      }
    } catch (_) {}
  }

  Future<void> _load({bool reset = true}) async {
    if (!reset && (_loadingMore || !_hasMore)) {
      return;
    }
    final generation = ++_loadGeneration;
    final offset = reset ? 0 : (_nextCursor ?? 0);
    if (mounted) {
      setState(() {
        if (reset) {
          _loading = true;
          _loadingMore = false;
          _error = null;
        } else {
          _loadingMore = true;
        }
      });
    }
    try {
      final services = ref.read(appServicesProvider);
      final listing = await services.engine.browseRemoteDirectory(
        peerId: widget.peerId,
        folder: _folder,
        query: _searchController.text.trim(),
        category: _category?.name,
        sort: _sort,
        order: _order,
        offset: offset,
        limit: _pageSize,
      );
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        if (reset) {
          _folders = listing.folders;
          _entries = listing.entries;
        } else {
          final folderPaths = _folders.map((folder) => folder.path).toSet();
          _folders = <RemoteFolderEntry>[
            ..._folders,
            ...listing.folders.where(
              (folder) => !folderPaths.contains(folder.path),
            ),
          ];
          final entryKeys = _entries.map(_keyOf).toSet();
          _entries = <RemoteFileEntry>[
            ..._entries,
            ...listing.entries.where(
              (entry) => !entryKeys.contains(_keyOf(entry)),
            ),
          ];
        }
        _listingTotal = listing.total;
        _hasMore = listing.hasMore;
        final loadedInPage = listing.folders.length + listing.entries.length;
        _nextCursor =
            listing.nextCursor ??
            (listing.hasMore ? offset + loadedInPage : null);
        final presentKeys = _entries.map(_keyOf).toSet();
        _selected.removeWhere((key) => !presentKeys.contains(key));
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _error = '$error';
      });
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    if (mounted) {
      setState(() {});
    }
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) {
        return;
      }
      setState(_selected.clear);
      unawaited(_load());
    });
  }

  void _submitSearch() {
    _searchDebounce?.cancel();
    setState(_selected.clear);
    unawaited(_load());
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(_selected.clear);
    unawaited(_load());
  }

  void _openFolder(String folder) {
    _searchDebounce?.cancel();
    setState(() {
      _folder = folder;
      _entries = const <RemoteFileEntry>[];
      _folders = const <RemoteFolderEntry>[];
      _listingTotal = 0;
      _hasMore = false;
      _nextCursor = null;
      _error = null;
      _selected.clear();
    });
    unawaited(_load());
  }

  void _changeSort(RemoteSortField sort) {
    setState(() {
      _sort = sort;
      _order = sort == RemoteSortField.modified
          ? RemoteSortOrder.desc
          : RemoteSortOrder.asc;
    });
    unawaited(_load());
  }

  void _toggleOrder() {
    setState(() {
      _order = _order == RemoteSortOrder.asc
          ? RemoteSortOrder.desc
          : RemoteSortOrder.asc;
    });
    unawaited(_load());
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ---------------------------------------------------------------------------
  // Мультивыбор
  // ---------------------------------------------------------------------------

  bool get _allSelected =>
      _entries.isNotEmpty &&
      _entries.every((entry) => _selected.contains(_keyOf(entry)));

  List<RemoteFileEntry> get _selectedEntries => _entries
      .where((entry) => _selected.contains(_keyOf(entry)))
      .toList(growable: false);

  void _toggleSelection(RemoteFileEntry entry) {
    setState(() {
      final key = _keyOf(entry);
      if (!_selected.add(key)) {
        _selected.remove(key);
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      final keys = _entries.map(_keyOf).toSet();
      if (keys.isNotEmpty && keys.every(_selected.contains)) {
        _selected.removeAll(keys);
      } else {
        _selected.addAll(keys);
      }
    });
  }

  void _clearSelection() {
    setState(_selected.clear);
  }

  // ---------------------------------------------------------------------------
  // Отмена активной операции и открытие локального пути
  // ---------------------------------------------------------------------------

  Future<void> _cancelActiveOperation() async {
    if (!_busy) {
      return;
    }
    setState(() => _operationCancelled = true);
    final engine = ref.read(appServicesProvider).engine;
    try {
      if (_downloading) {
        await engine.cancelActiveRemoteTransfer(
          remoteRelativePath: _activeRemotePath,
        );
      } else if (_uploading) {
        await engine.cancelActiveRemoteTransfer(localPath: _activeUploadPath);
      }
    } catch (_) {}
  }

  Future<void> _openLocalPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return;
    }
    try {
      if (widget.openLocalPath != null) {
        final opened = await widget.openLocalPath!(trimmed);
        if (!mounted) {
          return;
        }
        if (opened) {
          _snack('Папка открыта в проводнике');
          return;
        }
      }
      if (Platform.isWindows) {
        final isFile = await File(trimmed).exists();
        final isDir = await Directory(trimmed).exists();
        final parent = p.dirname(trimmed);
        if (isFile) {
          await Process.start('explorer', <String>['/select,', trimmed]);
        } else if (isDir) {
          await Process.start('explorer', <String>[trimmed]);
        } else if (await Directory(parent).exists()) {
          await Process.start('explorer', <String>[parent]);
        } else {
          throw StateError('Путь не найден');
        }
        if (mounted) {
          _snack('Папка открыта в проводнике');
        }
        return;
      }
      await Clipboard.setData(ClipboardData(text: trimmed));
      if (mounted) {
        _snack('Путь скопирован в буфер обмена');
      }
    } catch (error) {
      try {
        await Clipboard.setData(ClipboardData(text: trimmed));
      } catch (_) {}
      _snack('Не удалось открыть папку: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Скачивание (одно/пакетное) с политикой конфликта
  // ---------------------------------------------------------------------------

  bool _isCancellation(Object error) {
    final text = '$error'.toLowerCase();
    return text.contains('отмен') || text.contains('cancel');
  }

  Future<_ConflictChoice?> _askConflictPolicy(
    String fileName,
    String targetPath, {
    required bool isBatch,
  }) {
    var applyToAll = false;
    return showDialog<_ConflictChoice>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(Icons.file_present_rounded),
              title: const Text('Файл уже существует'),
              content: SizedBox(
                width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
                  200.0,
                  460.0,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Файл «$fileName» уже есть в папке загрузок. Выберите действие:',
                      style: Theme.of(dialogContext).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      targetPath,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(dialogContext).textTheme.bodySmall
                          ?.copyWith(
                            color: Theme.of(dialogContext)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                    ),
                    if (isBatch) ...<Widget>[
                      const SizedBox(height: 4),
                      CheckboxListTile(
                        key: const ValueKey('remote-conflict-apply-all'),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: applyToAll,
                        onChanged: (value) {
                          setDialogState(() => applyToAll = value ?? false);
                        },
                        title: const Text('Применить ко всем'),
                      ),
                    ],
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Отмена'),
                ),
                TextButton(
                  key: const ValueKey('remote-conflict-skip'),
                  onPressed: () => Navigator.of(dialogContext).pop(
                    _ConflictChoice(
                      RemoteDownloadConflictPolicy.skip,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Пропустить'),
                ),
                TextButton(
                  key: const ValueKey('remote-conflict-rename'),
                  onPressed: () => Navigator.of(dialogContext).pop(
                    _ConflictChoice(
                      RemoteDownloadConflictPolicy.rename,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Сохранить с новым именем'),
                ),
                FilledButton(
                  key: const ValueKey('remote-conflict-overwrite'),
                  onPressed: () => Navigator.of(dialogContext).pop(
                    _ConflictChoice(
                      RemoteDownloadConflictPolicy.overwrite,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Заменить'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _downloadEntries(List<RemoteFileEntry> entries) async {
    if (entries.isEmpty || _busy) {
      return;
    }
    final engine = ref.read(appServicesProvider).engine;
    final isBatch = entries.length > 1;
    RemoteDownloadConflictPolicy? applyAllPolicy;
    var downloaded = 0;
    var renamed = 0;
    var skipped = 0;
    var queued = 0;
    var failed = 0;
    var cancelled = false;
    String? lastPath;
    if (mounted) {
      setState(() {
        _operationCancelled = false;
        _batchDone = 0;
        _batchTotal = entries.length;
        _selected.clear();
      });
    }
    try {
      for (var index = 0; index < entries.length; index++) {
        if (_operationCancelled) {
          cancelled = true;
          break;
        }
        final entry = entries[index];
        final key = _keyOf(entry);
        var effectivePolicy =
            applyAllPolicy ?? RemoteDownloadConflictPolicy.overwrite;
        try {
          if (applyAllPolicy == null) {
            final probe = await engine.probeRemoteDownload(
              entry,
              peerId: widget.peerId,
            );
            if (!mounted) {
              return;
            }
            if (probe.exists) {
              final choice = await _askConflictPolicy(
                entry.fileName,
                probe.targetPath,
                isBatch: isBatch,
              );
              if (!mounted) {
                return;
              }
              if (choice == null) {
                cancelled = true;
                break;
              }
              effectivePolicy = choice.policy;
              if (choice.applyToAll) {
                applyAllPolicy = choice.policy;
              }
            }
          }
          if (_operationCancelled) {
            cancelled = true;
            break;
          }
          setState(() {
            _activeKey = key;
            _activeRemotePath = entry.relativePath;
            _activeDownloadName = entry.fileName;
            _received = 0;
            _total = entry.size;
            _speed = 0;
          });
          final result = await engine.downloadRemoteFileWithPolicy(
            entry,
            peerId: widget.peerId,
            policy: effectivePolicy,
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
          if (result.skipped) {
            skipped++;
          } else {
            setState(() {
              _downloaded[key] = result.path;
            });
            if (result.renamed) {
              renamed++;
            } else {
              downloaded++;
            }
            lastPath = result.path;
          }
        } catch (error) {
          if (_operationCancelled || _isCancellation(error)) {
            cancelled = true;
            break;
          }
          try {
            await engine.enqueueRemoteOperation(
              peerId: widget.peerId,
              type: 'download',
              payload: <String, dynamic>{
                ...entry.toJson(),
                'policy': effectivePolicy.name,
              },
            );
            queued++;
          } catch (_) {
            failed++;
          }
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _batchDone = index + 1;
          _activeKey = null;
          _activeRemotePath = null;
          _activeDownloadName = null;
          _speed = 0;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeKey = null;
          _activeRemotePath = null;
          _activeDownloadName = null;
          _received = 0;
          _total = 0;
          _speed = 0;
          _batchDone = 0;
          _batchTotal = 0;
        });
        await _refreshQueueCount();
      }
    }
    if (!mounted) {
      return;
    }
    if (cancelled) {
      _snack('Скачивание отменено');
      return;
    }
    if (!isBatch) {
      if (downloaded + renamed > 0) {
        _snack('Файл скачан: ${lastPath ?? ''}');
      } else if (skipped > 0) {
        _snack('Скачивание пропущено: файл уже существует');
      } else if (queued > 0) {
        _snack('Связи нет — операция добавлена в офлайн-очередь');
      } else {
        _snack('Не удалось выполнить операцию и поставить в очередь');
      }
      return;
    }
    final parts = <String>[
      'Скачано: $downloaded',
      if (renamed > 0) 'с новым именем: $renamed',
      if (skipped > 0) 'Пропущено: $skipped',
      if (queued > 0) 'В очередь: $queued',
      if (failed > 0) 'Ошибок: $failed',
    ];
    _snack(parts.join(' · '));
  }

  Future<void> _download(RemoteFileEntry entry) =>
      _downloadEntries(<RemoteFileEntry>[entry]);

  // ---------------------------------------------------------------------------
  // Офлайн-очередь
  // ---------------------------------------------------------------------------

  Future<bool> _enqueueOperation({
    required String type,
    required Map<String, dynamic> payload,
  }) async {
    try {
      final engine = ref.read(appServicesProvider).engine;
      await engine.enqueueRemoteOperation(
        peerId: widget.peerId,
        type: type,
        payload: payload,
      );
      await _refreshQueueCount();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _queueOperation({
    required String type,
    required Map<String, dynamic> payload,
    required Object error,
  }) async {
    final queued = await _enqueueOperation(type: type, payload: payload);
    if (queued) {
      _snack('Связи нет — операция добавлена в офлайн-очередь ($error)');
    } else {
      _snack('Не удалось выполнить операцию и поставить в очередь: $error');
    }
  }

  Future<void> _queueSelected() async {
    final entries = _selectedEntries;
    if (entries.isEmpty) {
      return;
    }
    var queued = 0;
    for (final entry in entries) {
      final ok = await _enqueueOperation(
        type: 'download',
        payload: <String, dynamic>{
          ...entry.toJson(),
          'policy': RemoteDownloadConflictPolicy.rename.name,
        },
      );
      if (ok) {
        queued++;
      }
    }
    if (!mounted) {
      return;
    }
    setState(_selected.clear);
    _snack('В очередь добавлено: $queued');
  }

  // ---------------------------------------------------------------------------
  // Загрузка файлов на устройство (в текущую папку)
  // ---------------------------------------------------------------------------

  Future<void> _pickAndUpload() async {
    if (_busy) {
      return;
    }
    List<String> paths = const <String>[];
    try {
      if (widget.pickFiles != null) {
        paths = await widget.pickFiles!();
      } else {
        final files = await FilePicker.pickFiles(
          dialogTitle: context.tr('Выберите файлы для отправки'),
        );
        paths = files
            .map((file) => file.path)
            .whereType<String>()
            .where((path) => path.trim().isNotEmpty)
            .toList(growable: false);
      }
    } catch (error) {
      _snack('Не удалось выбрать файлы: $error');
      return;
    }
    if (paths.isEmpty || !mounted) {
      return;
    }
    await _uploadPaths(paths);
  }

  Future<void> _uploadPaths(List<String> rawPaths) async {
    final paths = rawPaths
        .map((path) => path.trim())
        .where((path) => path.isNotEmpty)
        .toList(growable: false);
    if (paths.isEmpty || _busy) {
      return;
    }
    final engine = ref.read(appServicesProvider).engine;
    final targetFolder = _folder;
    var uploaded = 0;
    var queued = 0;
    var failed = 0;
    var cancelled = false;
    String? lastRelativePath;
    if (mounted) {
      setState(() {
        _uploading = true;
        _operationCancelled = false;
        _uploadCount = paths.length;
        _uploadIndex = 0;
        _uploadFileName = null;
        _uploadReceived = 0;
        _uploadTotal = 0;
        _uploadSpeed = 0;
      });
    }
    try {
      for (var index = 0; index < paths.length; index++) {
        if (_operationCancelled) {
          cancelled = true;
          break;
        }
        final path = paths[index];
        if (!mounted) {
          return;
        }
        setState(() {
          _uploadIndex = index + 1;
          _activeUploadPath = path;
          _uploadFileName = p.basename(path);
          _uploadReceived = 0;
          _uploadTotal = 0;
          _uploadSpeed = 0;
        });
        try {
          final relativePath = await engine.uploadFileToRemote(
            localPath: path,
            peerId: widget.peerId,
            category: _category,
            targetFolder: targetFolder,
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
          uploaded++;
          lastRelativePath = relativePath;
        } catch (error) {
          if (_operationCancelled || _isCancellation(error)) {
            cancelled = true;
            break;
          }
          final ok = await _enqueueOperation(
            type: 'upload',
            payload: <String, dynamic>{
              'localPath': path,
              'category': _category?.name ?? '',
              'folder': targetFolder,
            },
          );
          if (ok) {
            queued++;
          } else {
            failed++;
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _activeUploadPath = null;
          _uploadFileName = null;
          _uploadReceived = 0;
          _uploadTotal = 0;
          _uploadSpeed = 0;
          _uploadIndex = 0;
          _uploadCount = 0;
        });
        await _refreshQueueCount();
      }
    }
    if (!mounted) {
      return;
    }
    if (cancelled) {
      _snack('Загрузка отменена');
    } else if (paths.length == 1 && uploaded == 1) {
      _snack('Файл отправлен на устройство: ${lastRelativePath ?? ''}');
    } else {
      final parts = <String>[
        'Загружено: $uploaded из ${paths.length}',
        if (queued > 0) 'В очередь: $queued',
        if (failed > 0) 'Ошибок: $failed',
      ];
      _snack(parts.join(' · '));
    }
    if (uploaded > 0) {
      await _load();
    }
  }

  // ---------------------------------------------------------------------------
  // Папки: создание, переименование, удаление
  // ---------------------------------------------------------------------------

  Future<void> _createFolder() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.create_new_folder_outlined),
        title: const Text('Новая папка на устройстве'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
            200.0,
            380.0,
          ),
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.tr('Имя папки'),
              prefixIcon: const Icon(Icons.folder_outlined),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Создать'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) {
      return;
    }
    try {
      final path = await ref
          .read(appServicesProvider)
          .engine
          .createRemoteFolder(
            parentFolder: _folder,
            name: name,
            peerId: widget.peerId,
          );
      _snack('Папка создана: $path');
      await _load();
    } catch (error) {
      await _queueOperation(
        type: 'mkdir',
        payload: <String, dynamic>{'folder': _folder, 'name': name},
        error: error,
      );
    }
  }

  Future<void> _renameFolder(RemoteFolderEntry folder) async {
    final controller = TextEditingController(text: folder.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.drive_file_rename_outline_rounded),
        title: const Text('Переименовать папку на устройстве'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
            200.0,
            420.0,
          ),
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.tr('Новое имя'),
              prefixIcon: const Icon(Icons.edit_outlined),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Переименовать'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == folder.name || !mounted) {
      return;
    }
    try {
      final newPath = await ref
          .read(appServicesProvider)
          .engine
          .renameRemoteFolder(
            path: folder.path,
            newName: name,
            peerId: widget.peerId,
          );
      _snack('Папка переименована: $newPath');
      await _load();
    } catch (error) {
      await _queueOperation(
        type: 'rename_folder',
        payload: <String, dynamic>{
          'relativePath': folder.path,
          'newName': name,
        },
        error: error,
      );
    }
  }

  Future<void> _deleteFolder(RemoteFolderEntry folder) async {
    final hasIndexedFiles = folder.count > 0;
    Future<bool?> confirm({required bool showRecursive}) async {
      var recursive = false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (context, setDialogState) {
              final canDelete = !showRecursive || recursive;
              return AlertDialog(
                icon: const Icon(Icons.delete_outline_rounded),
                title: const Text('Удалить папку на устройстве?'),
                content: SizedBox(
                  width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
                    200.0,
                    440.0,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Папка «${folder.name}» будет удалена на сопряжённом устройстве'
                        '${hasIndexedFiles ? ' (файлов в индексе: ${folder.count})' : ''}. '
                        'На ПК файлы перемещаются в корзину версий, на Android удаляются безвозвратно.',
                      ),
                      if (showRecursive) ...<Widget>[
                        const SizedBox(height: 6),
                        CheckboxListTile(
                          key: const ValueKey('remote-folder-recursive'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: recursive,
                          onChanged: (value) {
                            setDialogState(() => recursive = value ?? false);
                          },
                          title: const Text('Удалить папку со всем содержимым'),
                        ),
                      ],
                    ],
                  ),
                ),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: const Text('Отмена'),
                  ),
                  FilledButton(
                    key: const ValueKey('remote-folder-delete-confirm'),
                    onPressed: canDelete
                        ? () => Navigator.of(dialogContext).pop(true)
                        : null,
                    child: const Text('Удалить'),
                  ),
                ],
              );
            },
          );
        },
      );
      if (confirmed != true) {
        return null;
      }
      return recursive;
    }

    final engine = ref.read(appServicesProvider).engine;
    final recursive = await confirm(showRecursive: hasIndexedFiles);
    if (recursive == null || !mounted) {
      return;
    }
    Future<void> runDelete(bool useRecursive) async {
      try {
        await engine.deleteRemoteFolder(
          path: folder.path,
          recursive: useRecursive,
          peerId: widget.peerId,
        );
        _snack('Папка удалена: ${folder.name}');
        await _load();
      } catch (error) {
        final message = '$error';
        if (message.contains('не пуста') && !useRecursive) {
          if (!mounted) {
            return;
          }
          final retryRecursive = await confirm(showRecursive: true);
          if (retryRecursive == null || !mounted) {
            return;
          }
          await runDelete(true);
          return;
        }
        await _queueOperation(
          type: 'delete_folder',
          payload: <String, dynamic>{
            'relativePath': folder.path,
            'recursive': useRecursive,
          },
          error: error,
        );
      }
    }

    await runDelete(recursive);
  }

  // ---------------------------------------------------------------------------
  // Файлы: переименование и удаление (одно/пакетное)
  // ---------------------------------------------------------------------------

  Future<void> _renameEntry(RemoteFileEntry entry) async {
    final controller = TextEditingController(text: entry.fileName);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.drive_file_rename_outline_rounded),
        title: const Text('Переименовать файл на устройстве'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 128).clamp(
            200.0,
            420.0,
          ),
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.tr('Новое имя'),
              prefixIcon: const Icon(Icons.edit_outlined),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Переименовать'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == entry.fileName || !mounted) {
      return;
    }
    try {
      final newPath = await ref
          .read(appServicesProvider)
          .engine
          .renameRemoteEntry(
            entry: entry,
            newName: name,
            peerId: widget.peerId,
          );
      _snack('Файл переименован: $newPath');
      await _load();
    } catch (error) {
      await _queueOperation(
        type: 'rename',
        payload: <String, dynamic>{...entry.toJson(), 'newName': name},
        error: error,
      );
    }
  }

  Future<void> _deleteEntry(RemoteFileEntry entry) =>
      _deleteEntries(<RemoteFileEntry>[entry]);

  Future<void> _deleteSelected() async {
    final entries = _selectedEntries;
    if (entries.isEmpty) {
      return;
    }
    await _deleteEntries(entries);
  }

  Future<void> _deleteEntries(List<RemoteFileEntry> entries) async {
    if (entries.isEmpty || _busy) {
      return;
    }
    final isBatch = entries.length > 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: Text(
          isBatch
              ? 'Удалить файлы на устройстве?'
              : 'Удалить файл на устройстве?',
        ),
        content: Text(
          isBatch
              ? 'Выбранные файлы (${entries.length}) будут удалены на сопряжённом устройстве. '
                    'На ПК они перемещаются в корзину версий, на Android удаляются безвозвратно.'
              : 'Файл «${entries.first.fileName}» будет удалён на сопряжённом устройстве'
                    '${entries.first.category == FileCategory.custom ? '' : ' (на ПК — с перемещением в корзину версий)'}.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('remote-delete-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final engine = ref.read(appServicesProvider).engine;
    var deleted = 0;
    var queued = 0;
    var failed = 0;
    for (final entry in entries) {
      try {
        await engine.deleteRemoteEntry(entry, peerId: widget.peerId);
        deleted++;
      } catch (error) {
        final ok = await _enqueueOperation(
          type: 'delete',
          payload: entry.toJson(),
        );
        if (ok) {
          queued++;
        } else {
          failed++;
        }
      }
    }
    if (!mounted) {
      return;
    }
    setState(_selected.clear);
    if (!isBatch) {
      if (deleted > 0) {
        _snack('Файл удалён: ${entries.first.fileName}');
      } else if (queued > 0) {
        _snack('Связи нет — операция добавлена в офлайн-очередь');
      } else {
        _snack('Не удалось выполнить операцию и поставить в очередь');
      }
    } else {
      final parts = <String>[
        'Удалено файлов: $deleted',
        if (queued > 0) 'В очередь: $queued',
        if (failed > 0) 'Ошибок: $failed',
      ];
      _snack(parts.join(' · '));
    }
    if (deleted > 0) {
      await _load();
    }
  }

  Future<void> _showQueue() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _RemoteQueueDialog(
        peerId: _normalizedPeerId(),
        peerName: widget.peerName,
      ),
    );
    if (!mounted) {
      return;
    }
    await _refreshQueueCount();
    await _load();
  }

  // ---------------------------------------------------------------------------
  // Предпросмотр
  // ---------------------------------------------------------------------------

  static const Set<String> _imageExt = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.heic',
  };
  static const Set<String> _textExt = <String>{
    '.txt',
    '.md',
    '.json',
    '.csv',
    '.log',
    '.xml',
    '.yaml',
    '.yml',
    '.ini',
    '.conf',
    '.dart',
  };
  static const Set<String> _audioExt = <String>{
    '.mp3',
    '.m4a',
    '.aac',
    '.wav',
    '.ogg',
    '.opus',
    '.flac',
  };
  static const Set<String> _videoExt = <String>{
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.3gp',
    '.m4v',
  };

  String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot).toLowerCase();
  }

  bool _isPreviewable(RemoteFileEntry entry) {
    final ext = _extensionOf(entry.fileName);
    return _imageExt.contains(ext) ||
        _textExt.contains(ext) ||
        _audioExt.contains(ext) ||
        _videoExt.contains(ext);
  }

  Future<void> _previewFile(RemoteFileEntry entry) async {
    final key = _keyOf(entry);
    if (_previewKey != null) {
      return;
    }
    setState(() => _previewKey = key);
    try {
      final services = ref.read(appServicesProvider);
      final path = await services.engine.fetchRemoteFileToTemp(
        entry,
        peerId: widget.peerId,
      );
      if (!mounted) {
        return;
      }
      final ext = _extensionOf(entry.fileName);
      if (_imageExt.contains(ext)) {
        await _showImagePreview(entry, path);
      } else if (_audioExt.contains(ext)) {
        await _showAudioPreview(entry, path);
      } else if (_videoExt.contains(ext)) {
        await _showVideoPreview(entry, path);
      } else {
        await _showTextPreview(entry, path);
      }
    } catch (error) {
      _snack('Не удалось открыть предпросмотр: $error');
    } finally {
      if (mounted) {
        setState(() => _previewKey = null);
      }
    }
  }

  Widget _previewFrame({
    required RemoteFileEntry entry,
    required Widget child,
    List<Widget> actions = const <Widget>[],
  }) {
    return AlertDialog(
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
        width: (MediaQuery.sizeOf(context).width - 112).clamp(260.0, 760.0),
        height: (MediaQuery.sizeOf(context).height - 260).clamp(220.0, 540.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: child),
            const SizedBox(height: 8),
            Text(
              '${entry.category.label} · ${formatBytes(entry.size)} · ${formatDateTime(entry.modifiedAt)} · ${entry.relativePath}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
      actions: <Widget>[
        ...actions,
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Future<void> _showImagePreview(RemoteFileEntry entry, String path) {
    return showDialog<void>(
      context: context,
      builder: (_) => _previewFrame(
        entry: entry,
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 5,
          child: Center(
            child: Image.file(
              File(path),
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) => const Center(
                child: Text('Не удалось отобразить изображение'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showTextPreview(RemoteFileEntry entry, String path) async {
    final bytes = await File(path).readAsBytes();
    if (!mounted) {
      return;
    }
    final clipped = bytes.length > 200 * 1024
        ? bytes.sublist(0, 200 * 1024)
        : bytes;
    final text = utf8.decode(clipped, allowMalformed: true);
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _previewFrame(
        entry: entry,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            text.isEmpty ? 'Файл пуст' : text,
            style: Theme.of(dialogContext).textTheme.bodySmall
                ?.copyWith(fontFamily: 'monospace'),
          ),
        ),
      ),
    );
  }

  Future<void> _showAudioPreview(RemoteFileEntry entry, String path) async {
    final player = AudioPlayer();
    var playing = false;
    Duration position = Duration.zero;
    Duration duration = Duration.zero;
    try {
      await player.play(DeviceFileSource(path));
      playing = true;
    } catch (_) {}
    if (!mounted) {
      await player.dispose();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return _previewFrame(
              entry: entry,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(Icons.audiotrack_rounded, size: 72),
                    const SizedBox(height: 12),
                    Text(entry.fileName, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    Slider(
                      value: duration.inMilliseconds > 0
                          ? (position.inMilliseconds / duration.inMilliseconds)
                                .clamp(0.0, 1.0)
                          : 0,
                      onChanged: (value) {
                        final target = Duration(
                          milliseconds: (duration.inMilliseconds * value)
                              .round(),
                        );
                        unawaited(player.seek(target));
                      },
                    ),
                    Text(
                      '${_formatDuration(position)} / ${_formatDuration(duration)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        if (playing) {
                          await player.pause();
                        } else {
                          await player.resume();
                        }
                        setDialogState(() => playing = !playing);
                      },
                      icon: Icon(
                        playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                      label: Text(playing ? 'Пауза' : 'Играть'),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    await player.dispose();
  }

  String _formatDuration(Duration value) {
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Future<void> _showVideoPreview(RemoteFileEntry entry, String path) async {
    VideoPlayerController? controller;
    try {
      controller = VideoPlayerController.file(File(path));
      await controller.initialize();
      await controller.play();
    } catch (error) {
      await controller?.dispose();
      if (mounted) {
        _snack(
          'Видео-предпросмотр недоступен на этой платформе ($error). Скачайте файл, чтобы открыть его.',
        );
      }
      return;
    }
    if (!mounted) {
      await controller.dispose();
      return;
    }
    final active = controller;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return _previewFrame(
              entry: entry,
              child: Center(
                child: AspectRatio(
                  aspectRatio: active.value.aspectRatio > 0
                      ? active.value.aspectRatio
                      : 16 / 9,
                  child: Stack(
                    alignment: Alignment.bottomCenter,
                    children: <Widget>[
                      VideoPlayer(active),
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: FilledButton.tonalIcon(
                          onPressed: () {
                            if (active.value.isPlaying) {
                              unawaited(active.pause());
                            } else {
                              unawaited(active.play());
                            }
                            setDialogState(() {});
                          },
                          icon: Icon(
                            active.value.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(
                            active.value.isPlaying ? 'Пауза' : 'Играть',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    await controller.dispose();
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

  Widget _buildBreadcrumbs(ThemeData theme) {
    final segments = _folder.isEmpty ? const <String>[] : _folder.split('/');
    final children = <Widget>[];
    children.add(
      TextButton.icon(
        onPressed: _folder.isEmpty ? null : () => _openFolder(''),
        icon: const Icon(Icons.home_rounded, size: 18),
        label: const Text('Корень'),
      ),
    );
    var accumulated = '';
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      accumulated = accumulated.isEmpty ? segment : '$accumulated/$segment';
      final target = accumulated;
      children.add(const Icon(Icons.chevron_right_rounded, size: 16));
      children.add(
        TextButton(
          onPressed: i == segments.length - 1
              ? null
              : () => _openFolder(target),
          child: Text(segment),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: children),
    );
  }

  Widget _buildProgressPanels(ThemeData theme) {
    final children = <Widget>[];
    if (_uploading) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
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
                  const SizedBox(width: 8),
                  Text(
                    '$_uploadIndex / $_uploadCount',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${_uploadFileName ?? ''} · ${formatBytes(_uploadReceived)} / ${formatBytes(_uploadTotal)} · ${formatSpeed(_uploadSpeed)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('remote-cancel-upload'),
                    onPressed: _cancelActiveOperation,
                    icon: const Icon(Icons.close_rounded, size: 16),
                    label: const Text('Отмена'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_downloading) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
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
                  const SizedBox(width: 8),
                  if (_batchTotal > 1)
                    Text(
                      '${_batchDone + 1 > _batchTotal ? _batchTotal : _batchDone + 1} / $_batchTotal',
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${_activeDownloadName ?? ''} · ${formatBytes(_received)} / ${formatBytes(_total)} · ${formatSpeed(_speed)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('remote-cancel-operation'),
                    onPressed: _cancelActiveOperation,
                    icon: const Icon(Icons.close_rounded, size: 16),
                    label: const Text('Отмена'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _buildSelectionBar(ThemeData theme, ColorScheme scheme) {
    if (_entries.isEmpty) {
      return const SizedBox.shrink();
    }
    final selectedCount = _selected.length;
    final checkboxValue = selectedCount == 0
        ? false
        : (_allSelected ? true : null);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Checkbox(
                key: const ValueKey('remote-select-all'),
                value: checkboxValue,
                tristate: true,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: _busy ? null : (_) => _toggleSelectAll(),
              ),
              Text(
                selectedCount == 0 ? 'Выбрать все' : 'Выбрано: $selectedCount',
                style: theme.textTheme.labelLarge,
              ),
            ],
          ),
          if (selectedCount > 0) ...<Widget>[
            TextButton.icon(
              key: const ValueKey('remote-clear-selection'),
              onPressed: _busy ? null : _clearSelection,
              icon: const Icon(Icons.check_box_outline_blank_rounded, size: 16),
              label: const Text('Снять выбор'),
            ),
            FilledButton.tonalIcon(
              key: const ValueKey('remote-download-selected'),
              onPressed: _busy ? null : () => unawaited(_downloadSelected()),
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text('Скачать ($selectedCount)'),
            ),
            FilledButton.tonalIcon(
              key: const ValueKey('remote-queue-selected'),
              onPressed: _busy ? null : () => unawaited(_queueSelected()),
              icon: const Icon(Icons.cloud_queue_rounded, size: 18),
              label: const Text('В очередь'),
            ),
            TextButton.icon(
              key: const ValueKey('remote-delete-selected'),
              onPressed: _busy ? null : () => unawaited(_deleteSelected()),
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              label: Text('Удалить ($selectedCount)'),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _downloadSelected() async {
    final entries = _selectedEntries;
    if (entries.isEmpty) {
      return;
    }
    await _downloadEntries(entries);
  }

  Widget _buildFolderTile(
    RemoteFolderEntry folder,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    return ListTile(
      key: ValueKey('remote-folder-${folder.path}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(Icons.folder_rounded, color: scheme.primary),
      title: Text(folder.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        'Папка · файлов: ${folder.count} · ${formatDateTime(folder.modifiedAt)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: PopupMenuButton<String>(
        key: ValueKey('remote-folder-menu-${folder.path}'),
        tooltip: context.tr('Действия'),
        padding: EdgeInsets.zero,
        onSelected: (action) {
          switch (action) {
            case 'open':
              _openFolder(folder.path);
            case 'rename':
              unawaited(_renameFolder(folder));
            case 'delete':
              unawaited(_deleteFolder(folder));
          }
        },
        itemBuilder: (menuContext) => const <PopupMenuEntry<String>>[
          PopupMenuItem<String>(
            value: 'open',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.folder_open_rounded),
              title: Text('Открыть'),
            ),
          ),
          PopupMenuItem<String>(
            value: 'rename',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined),
              title: Text('Переименовать'),
            ),
          ),
          PopupMenuItem<String>(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline_rounded),
              title: Text('Удалить'),
            ),
          ),
        ],
      ),
      onTap: () => _openFolder(folder.path),
    );
  }

  Widget _buildFileTile(
    RemoteFileEntry entry,
    ThemeData theme,
    ColorScheme scheme, {
    required bool compact,
  }) {
    final key = _keyOf(entry);
    final selected = _selected.contains(key);
    final savedPath = _downloaded[key];
    final isActive = _activeKey == key;
    final iconButtonConstraints = compact
        ? const BoxConstraints.tightFor(width: 36, height: 36)
        : null;
    return ListTile(
      key: ValueKey('remote-file-${entry.relativePath}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Checkbox(
            key: ValueKey('remote-select-${entry.relativePath}'),
            value: selected,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: _busy ? null : (_) => _toggleSelection(entry),
          ),
          Icon(_iconFor(entry.category), size: compact ? 18 : 22),
        ],
      ),
      title: Text(entry.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${entry.category.label} · ${formatBytes(entry.size)} · ${formatDateTime(entry.modifiedAt)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!compact && _isPreviewable(entry))
            IconButton(
              tooltip: context.tr('Предпросмотр'),
              visualDensity: VisualDensity.compact,
              onPressed: !_uploading && _previewKey == null
                  ? () => unawaited(_previewFile(entry))
                  : null,
              icon: Icon(
                _previewKey == key
                    ? Icons.hourglass_top_rounded
                    : Icons.visibility_outlined,
              ),
            ),
          if (savedPath != null)
            IconButton(
              key: ValueKey('remote-open-folder-${entry.relativePath}'),
              tooltip: context.tr('Открыть папку'),
              visualDensity: VisualDensity.compact,
              constraints: iconButtonConstraints,
              onPressed: () => unawaited(_openLocalPath(savedPath)),
              icon: const Icon(Icons.folder_open_rounded),
            )
          else
            IconButton(
              key: ValueKey('remote-download-${entry.relativePath}'),
              tooltip: context.tr('Скачать'),
              visualDensity: VisualDensity.compact,
              constraints: iconButtonConstraints,
              onPressed: _busy ? null : () => unawaited(_download(entry)),
              icon: Icon(
                isActive ? Icons.hourglass_top_rounded : Icons.download_rounded,
              ),
            ),
          PopupMenuButton<String>(
            key: ValueKey('remote-file-menu-${entry.relativePath}'),
            tooltip: context.tr('Действия'),
            padding: EdgeInsets.zero,
            onSelected: (action) {
              switch (action) {
                case 'preview':
                  unawaited(_previewFile(entry));
                case 'download':
                  unawaited(_download(entry));
                case 'rename':
                  unawaited(_renameEntry(entry));
                case 'delete':
                  unawaited(_deleteEntry(entry));
              }
            },
            itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
              if ((compact || savedPath != null) && _isPreviewable(entry))
                const PopupMenuItem<String>(
                  value: 'preview',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.visibility_outlined),
                    title: Text('Предпросмотр'),
                  ),
                ),
              if (compact || savedPath != null)
                const PopupMenuItem<String>(
                  value: 'download',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.download_rounded),
                    title: Text('Скачать'),
                  ),
                ),
              const PopupMenuItem<String>(
                value: 'rename',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.edit_outlined),
                  title: Text('Переименовать'),
                ),
              ),
              const PopupMenuItem<String>(
                value: 'delete',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.delete_outline_rounded),
                  title: Text('Удалить'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    ThemeData theme,
    ColorScheme scheme, {
    required bool compactTiles,
  }) {
    final isEmpty = _entries.isEmpty && _folders.isEmpty;
    if (_loading && isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.cloud_off_outlined,
                size: 46,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'Не удалось получить список файлов:\n$_error',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.folder_off_outlined,
                size: 46,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  _searchController.text.trim().isEmpty
                      ? 'Папка пуста. Можно создать папку или загрузить файл на устройство.'
                      : 'По запросу ничего не найдено.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: scheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Ошибка: $_error',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                TextButton(
                  onPressed: () => unawaited(_load()),
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(),
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: _folders.length + _entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index < _folders.length) {
                  return _buildFolderTile(_folders[index], theme, scheme);
                }
                return _buildFileTile(
                  _entries[index - _folders.length],
                  theme,
                  scheme,
                  compact: compactTiles,
                );
              },
            ),
          ),
        ),
        if (_hasMore || _loadingMore)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Center(
              child: _loadingMore
                  ? const Padding(
                      padding: EdgeInsets.all(8),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : TextButton.icon(
                      key: const ValueKey('remote-load-more'),
                      onPressed: () => unawaited(_load(reset: false)),
                      icon: const Icon(Icons.expand_more_rounded),
                      label: const Text('Загрузить ещё'),
                    ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(280.0, 900.0);
    final dialogHeight = (screen.height - 32).clamp(320.0, 780.0);
    final compactTiles = screen.width < 400;
    final loadedCount = _folders.length + _entries.length;
    final topMaxHeight = (dialogHeight - 180).clamp(180.0, 560.0);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: topMaxHeight),
                child: SingleChildScrollView(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.folder_shared_outlined,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  'Удалённый проводник 2.1',
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (widget.peerName != null &&
                                    widget.peerName!.trim().isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      'Устройство: ${widget.peerName!.trim()}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: scheme.primary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                Text(
                                  'Дерево папок, медиа-предпросмотр, переименование/удаление и офлайн-очередь операций по E2EE-каналу.',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_queueCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Badge(
                                label: Text('$_queueCount'),
                                child: IconButton(
                                  tooltip: 'Офлайн-очередь',
                                  onPressed: () => unawaited(_showQueue()),
                                  icon: const Icon(Icons.cloud_queue_rounded),
                                ),
                              ),
                            )
                          else
                            IconButton(
                              tooltip: 'Офлайн-очередь',
                              onPressed: () => unawaited(_showQueue()),
                              icon: const Icon(Icons.cloud_queue_rounded),
                            ),
                          IconButton(
                            tooltip: context.tr('Закрыть'),
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      _buildProgressPanels(theme),
                      const SizedBox(height: 6),
                      _buildSelectionBar(theme, scheme),
                      const SizedBox(height: 6),
                      LayoutBuilder(
                        builder: (context, toolbarConstraints) {
                          final compactToolbar =
                              toolbarConstraints.maxWidth < 720;
                          final searchField = TextField(
                            key: const ValueKey('remote-search-field'),
                            controller: _searchController,
                            onChanged: _onSearchChanged,
                            onSubmitted: (_) => _submitSearch(),
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              labelText: context.tr(
                                'Поиск файлов на устройстве',
                              ),
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (_searchController.text.isNotEmpty)
                                    IconButton(
                                      tooltip: context.tr('Очистить'),
                                      onPressed: _clearSearch,
                                      icon: const Icon(
                                        Icons.clear_rounded,
                                        size: 18,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: context.tr('Найти'),
                                    onPressed: _busy ? null : _submitSearch,
                                    icon: const Icon(
                                      Icons.arrow_forward_rounded,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                          final categoryField =
                              DropdownButtonFormField<FileCategory?>(
                                initialValue: _category,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: context.tr('Категория'),
                                  prefixIcon: const Icon(
                                    Icons.filter_list_rounded,
                                  ),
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
                                onChanged: _busy
                                    ? null
                                    : (value) {
                                        setState(() {
                                          _category = value;
                                          _selected.clear();
                                        });
                                        unawaited(_load());
                                      },
                              );
                          final sortField =
                              DropdownButtonFormField<RemoteSortField>(
                                key: const ValueKey('remote-sort-field'),
                                initialValue: _sort,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: context.tr('Сортировка'),
                                  prefixIcon: const Icon(Icons.sort_rounded),
                                ),
                                items:
                                    const <DropdownMenuItem<RemoteSortField>>[
                                      DropdownMenuItem<RemoteSortField>(
                                        value: RemoteSortField.name,
                                        child: Text('По имени'),
                                      ),
                                      DropdownMenuItem<RemoteSortField>(
                                        value: RemoteSortField.size,
                                        child: Text('По размеру'),
                                      ),
                                      DropdownMenuItem<RemoteSortField>(
                                        value: RemoteSortField.modified,
                                        child: Text('По дате'),
                                      ),
                                    ],
                                onChanged: _busy
                                    ? null
                                    : (value) {
                                        if (value != null) {
                                          _changeSort(value);
                                        }
                                      },
                              );
                          final orderButton = IconButton.filledTonal(
                            key: const ValueKey('remote-sort-order'),
                            tooltip: _order == RemoteSortOrder.asc
                                ? context.tr('По возрастанию')
                                : context.tr('По убыванию'),
                            onPressed: _busy ? null : _toggleOrder,
                            icon: Icon(
                              _order == RemoteSortOrder.asc
                                  ? Icons.arrow_upward_rounded
                                  : Icons.arrow_downward_rounded,
                            ),
                          );
                          final actionButtons = <Widget>[
                            IconButton.filledTonal(
                              tooltip: context.tr('Обновить'),
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_load()),
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                            IconButton.filledTonal(
                              tooltip: 'Новая папка',
                              onPressed: _busy ? null : _createFolder,
                              icon: const Icon(
                                Icons.create_new_folder_outlined,
                              ),
                            ),
                            FilledButton.tonalIcon(
                              key: const ValueKey('remote-upload-button'),
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_pickAndUpload()),
                              icon: Icon(
                                _uploading
                                    ? Icons.hourglass_top_rounded
                                    : Icons.upload_file_rounded,
                              ),
                              label: Text(
                                _uploading ? 'Отправка…' : 'Загрузить',
                              ),
                            ),
                          ];
                          if (compactToolbar) {
                            // Узкие экраны (Android): поиск отдельной строкой, а
                            // фильтры и действия переносятся через Wrap без overflow.
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                searchField,
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    SizedBox(width: 150, child: categoryField),
                                    SizedBox(width: 150, child: sortField),
                                    orderButton,
                                    ...actionButtons,
                                  ],
                                ),
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(child: searchField),
                                  const SizedBox(width: 10),
                                  SizedBox(width: 160, child: categoryField),
                                  const SizedBox(width: 6),
                                  SizedBox(width: 150, child: sortField),
                                  const SizedBox(width: 4),
                                  orderButton,
                                  const SizedBox(width: 6),
                                  for (final button
                                      in actionButtons) ...<Widget>[
                                    button,
                                    const SizedBox(width: 6),
                                  ],
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 6),
                      _buildBreadcrumbs(theme),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _buildBody(theme, scheme, compactTiles: compactTiles),
              ),
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Показано $loadedCount из $_listingTotal',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: _showQueue,
                    icon: const Icon(Icons.cloud_queue_rounded, size: 18),
                    label: Text('Очередь: $_queueCount'),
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

class _RemoteQueueDialog extends ConsumerStatefulWidget {
  const _RemoteQueueDialog({this.peerId, this.peerName});

  final String? peerId;
  final String? peerName;

  @override
  ConsumerState<_RemoteQueueDialog> createState() => _RemoteQueueDialogState();
}

class _RemoteQueueDialogState extends ConsumerState<_RemoteQueueDialog> {
  List<RemoteQueueEntry> _rows = const <RemoteQueueEntry>[];
  bool _loading = true;
  bool _busy = false;
  bool _autoEnabled = true;
  String? _error;
  int? _busyRowId;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _reload() async {
    try {
      final services = ref.read(appServicesProvider);
      final rows = await services.db.getRemoteQueueEntries();
      final peer = widget.peerId;
      final filtered = rows
          .where((row) {
            if (row.status != 'pending' && row.status != 'failed') {
              return false;
            }
            if (peer != null && row.peerId != peer) {
              return false;
            }
            return true;
          })
          .toList(growable: false);
      var auto = true;
      try {
        auto = await services.engine.isRemoteQueueAutoEnabled();
      } catch (_) {}
      if (!mounted) {
        return;
      }
      setState(() {
        _rows = filtered;
        _autoEnabled = auto;
        _loading = false;
        _error = null;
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

  Future<void> _removeRow(RemoteQueueEntry row) async {
    if (_busy || _busyRowId != null) {
      return;
    }
    setState(() => _busyRowId = row.id);
    try {
      await ref.read(appServicesProvider).db.deleteRemoteQueueEntry(row.id);
    } catch (error) {
      _snack('Не удалось убрать операцию из очереди: $error');
    } finally {
      if (mounted) {
        setState(() => _busyRowId = null);
      }
      await _reload();
    }
  }

  Future<void> _retryRow(RemoteQueueEntry row) async {
    if (_busy || _busyRowId != null) {
      return;
    }
    setState(() => _busyRowId = row.id);
    var done = false;
    Object? failure;
    try {
      done = await ref
          .read(appServicesProvider)
          .engine
          .retryRemoteQueueEntry(row.id, runNow: true);
    } catch (error) {
      failure = error;
    }
    if (mounted) {
      setState(() => _busyRowId = null);
    }
    await _reload();
    if (!mounted) {
      return;
    }
    final remaining = _rows.where((item) => item.id == row.id).toList();
    if (failure != null) {
      _snack('Не удалось выполнить операцию: $failure');
    } else if (done || remaining.isEmpty) {
      _snack('Операция выполнена');
    } else if (remaining.first.status == 'failed') {
      _snack('Ошибка: ${remaining.first.error}');
    } else {
      _snack('Нет связи — операция остаётся в очереди');
    }
  }

  Future<void> _processAll() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    var done = 0;
    Object? failure;
    try {
      done = await ref
          .read(appServicesProvider)
          .engine
          .processRemoteQueue(
            peerId: widget.peerId,
            includeFailed: true,
            ignoreBackoff: true,
          );
    } catch (error) {
      failure = error;
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    await _reload();
    if (!mounted) {
      return;
    }
    if (failure != null) {
      _snack('Не удалось выполнить очередь: $failure');
    } else if (done > 0) {
      _snack('Очередь устройства обработана: выполнено $done');
    } else if (_rows.isNotEmpty) {
      _snack('Нет связи — операции остаются в очереди');
    } else {
      _snack('Очередь пуста или операции не выполнены');
    }
  }

  Future<void> _clear() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(appServicesProvider)
          .engine
          .clearRemoteQueue(peerId: widget.peerId);
    } catch (error) {
      _snack('Не удалось очистить очередь: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
      await _reload();
    }
  }

  String _rowSubtitle(RemoteQueueEntry row) {
    if (row.status == 'failed') {
      return 'Ошибка: ${row.error}\n${formatDateTime(row.createdAt)}';
    }
    final engine = ref.read(appServicesProvider).engine;
    final meta = engine.remoteQueueEntryMeta(row);
    final header = meta.attempts > 0
        ? 'Ожидает связи · попытка ${meta.attempts} · ${formatDateTime(row.createdAt)}'
        : 'Ожидает связи · ${formatDateTime(row.createdAt)}';
    if (meta.lastError.isEmpty) {
      return header;
    }
    return '$header\n${meta.lastError}';
  }

  @override
  Widget build(BuildContext context) {
    final peerName = widget.peerName?.trim();
    return AlertDialog(
      icon: const Icon(Icons.cloud_queue_rounded),
      title: Text(
        peerName != null && peerName.isNotEmpty
            ? 'Офлайн-очередь · $peerName'
            : 'Офлайн-очередь удалённого проводника',
      ),
      content: SizedBox(
        width: (MediaQuery.sizeOf(context).width - 132).clamp(150.0, 620.0),
        height: (MediaQuery.sizeOf(context).height - 300).clamp(180.0, 420.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.info_outline_rounded, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _autoEnabled
                        ? 'Автозапуск включён.'
                        : 'Автозапуск выключен.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
            if (_busy) ...<Widget>[
              const SizedBox(height: 6),
              const LinearProgressIndicator(minHeight: 4),
            ],
            const SizedBox(height: 6),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            'Ошибка: $_error',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () => unawaited(_reload()),
                            child: const Text('Повторить'),
                          ),
                        ],
                      ),
                    )
                  : _rows.isEmpty
                  ? const Center(child: Text('Очередь пуста'))
                  : ListView.separated(
                      itemCount: _rows.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = _rows[index];
                        final failed = row.status == 'failed';
                        final rowBusy =
                            _busy ||
                            (_busyRowId != null && _busyRowId == row.id);
                        return ListTile(
                          key: ValueKey('remote-queue-row-${row.id}'),
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 2,
                          ),
                          leading: Icon(
                            failed
                                ? Icons.error_outline_rounded
                                : Icons.schedule_rounded,
                            color: failed
                                ? Theme.of(context).colorScheme.error
                                : null,
                          ),
                          title: Text(
                            _queueTypeLabel(row.type),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            _rowSubtitle(row),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              IconButton(
                                key: ValueKey('remote-queue-retry-${row.id}'),
                                tooltip: context.tr('Повторить'),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 34,
                                  height: 34,
                                ),
                                onPressed: rowBusy
                                    ? null
                                    : () => unawaited(_retryRow(row)),
                                icon: Icon(
                                  _busyRowId == row.id
                                      ? Icons.hourglass_top_rounded
                                      : Icons.replay_rounded,
                                  size: 18,
                                ),
                              ),
                              IconButton(
                                key: ValueKey('remote-queue-remove-${row.id}'),
                                tooltip: context.tr('Убрать из очереди'),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 34,
                                  height: 34,
                                ),
                                onPressed: rowBusy
                                    ? null
                                    : () => unawaited(_removeRow(row)),
                                icon: const Icon(Icons.close_rounded, size: 18),
                              ),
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
        TextButton(
          onPressed: _busy ? null : () => unawaited(_clear()),
          child: const Text('Очистить очередь'),
        ),
        FilledButton.icon(
          key: const ValueKey('remote-queue-process-all'),
          onPressed: _busy ? null : () => unawaited(_processAll()),
          icon: const Icon(Icons.play_arrow_rounded),
          label: const Text('Выполнить сейчас'),
        ),
      ],
    );
  }
}
