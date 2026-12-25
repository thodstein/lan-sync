/// Удалённый проводник 2.0: дерево папок с навигацией, поиск, медиа-предпросмотр
/// (изображения, текст, аудио, видео), создание папок, переименование и удаление
/// файлов, а также офлайн-очередь операций при отсутствии связи.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class RemoteBrowserDialog extends ConsumerStatefulWidget {
  const RemoteBrowserDialog({super.key, this.peerId, this.peerName});

  /// Идентификатор целевого сопряжённого устройства (deviceId). Если не задан,
  /// используется текущее активное E2EE-соединение (поведение по умолчанию).
  final String? peerId;

  /// Отображаемое имя целевого устройства для заголовка диалога.
  final String? peerName;

  @override
  ConsumerState<RemoteBrowserDialog> createState() =>
      _RemoteBrowserDialogState();
}

class _RemoteBrowserDialogState extends ConsumerState<RemoteBrowserDialog> {
  final TextEditingController _searchController = TextEditingController();
  List<RemoteFileEntry> _entries = const <RemoteFileEntry>[];
  List<RemoteFolderEntry> _folders = const <RemoteFolderEntry>[];
  String _folder = '';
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

  Future<void> _refreshQueueCount() async {
    try {
      final count = await ref
          .read(appServicesProvider)
          .engine
          .pendingRemoteQueueCount(peerId: _normalizedPeerId());
      if (mounted) {
        setState(() => _queueCount = count);
      }
    } catch (_) {}
  }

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
      final listing = await services.engine.browseRemoteDirectory(
        peerId: widget.peerId,
        folder: _folder,
        query: _searchController.text.trim(),
        category: _category?.name,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = listing.entries;
        _folders = listing.folders;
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

  void _openFolder(String folder) {
    setState(() {
      _folder = folder;
      _entries = const <RemoteFileEntry>[];
      _folders = const <RemoteFolderEntry>[];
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
        peerId: widget.peerId,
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
      _snack('Файл скачан: $path');
    } catch (error) {
      await _queueOperation(
        type: 'download',
        payload: entry.toJson(),
        error: error,
      );
    } finally {
      if (mounted) {
        setState(() {
          _activeKey = null;
          _speed = 0;
        });
      }
    }
  }

  Future<void> _queueOperation({
    required String type,
    required Map<String, dynamic> payload,
    required Object error,
  }) async {
    try {
      final engine = ref.read(appServicesProvider).engine;
      await engine.enqueueRemoteOperation(
        peerId: widget.peerId,
        type: type,
        payload: payload,
      );
      await _refreshQueueCount();
      _snack('Связи нет — операция добавлена в офлайн-очередь ($error)');
    } catch (queueError) {
      _snack(
        'Не удалось выполнить операцию и поставить в очередь: $error / $queueError',
      );
    }
  }

  Future<void> _pickAndUpload() async {
    if (_uploading || _downloading) {
      return;
    }
    String? pickedPath;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл для отправки на устройство',
      );
      if (file == null || !mounted) {
        return;
      }
      final path = file.path;
      if (path == null || path.isEmpty) {
        _snack('Не удалось получить путь к выбранному файлу');
        return;
      }
      pickedPath = path;
      setState(() {
        _uploading = true;
        _uploadReceived = 0;
        _uploadTotal = 0;
        _uploadSpeed = 0;
      });
      final services = ref.read(appServicesProvider);
      final relativePath = await services.engine.uploadFileToRemote(
        localPath: path,
        peerId: widget.peerId,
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
      _snack('Файл отправлен на устройство: $relativePath');
      await _load();
    } catch (error) {
      if (pickedPath != null) {
        await _queueOperation(
          type: 'upload',
          payload: <String, dynamic>{
            'localPath': pickedPath,
            'category': _category?.name ?? '',
          },
          error: error,
        );
      } else {
        _snack('Не удалось отправить файл на устройство: $error');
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

  Future<void> _deleteEntry(RemoteFileEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('Удалить файл на устройстве?'),
        content: Text(
          'Файл «${entry.fileName}» будет удалён на сопряжённом устройстве'
          '${entry.category == FileCategory.custom ? '' : ' (на ПК — с перемещением в корзину версий)'}.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      await ref
          .read(appServicesProvider)
          .engine
          .deleteRemoteEntry(entry, peerId: widget.peerId);
      _snack('Файл удалён: ${entry.fileName}');
      await _load();
    } catch (error) {
      await _queueOperation(
        type: 'delete',
        payload: entry.toJson(),
        error: error,
      );
    }
  }

  Future<void> _showQueue() async {
    final peerId = _normalizedPeerId();
    final peerName = widget.peerName?.trim();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        Future<List<RemoteQueueEntry>> loader() async {
          final db = ref.read(appServicesProvider).db;
          final rows = await db.getRemoteQueueEntries(peerId: peerId);
          if (peerId == null) {
            return rows;
          }
          return rows
              .where((row) => row.peerId == peerId)
              .toList(growable: false);
        }

        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(Icons.cloud_queue_rounded),
              title: Text(
                peerName != null && peerName.isNotEmpty
                    ? 'Офлайн-очередь · $peerName'
                    : 'Офлайн-очередь удалённого проводника',
              ),
              content: SizedBox(
                width: (MediaQuery.sizeOf(context).width - 96).clamp(
                  260.0,
                  620.0,
                ),
                height: (MediaQuery.sizeOf(context).height - 280).clamp(
                  200.0,
                  420.0,
                ),
                child: FutureBuilder<List<RemoteQueueEntry>>(
                  future: loader(),
                  builder: (context, snapshot) {
                    final rows = snapshot.data ?? const <RemoteQueueEntry>[];
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (rows.isEmpty) {
                      return const Center(child: Text('Очередь пуста'));
                    }
                    return ListView.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            row.status == 'failed'
                                ? Icons.error_outline_rounded
                                : Icons.schedule_rounded,
                            color: row.status == 'failed'
                                ? Theme.of(context).colorScheme.error
                                : null,
                          ),
                          title: Text(_queueTypeLabel(row.type)),
                          subtitle: Text(
                            row.status == 'failed' && row.error.isNotEmpty
                                ? 'Ошибка: ${row.error}\n${formatDateTime(row.createdAt)}'
                                : 'Ожидает связи · ${formatDateTime(row.createdAt)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          trailing: IconButton(
                            tooltip: context.tr('Убрать из очереди'),
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: busy
                                ? null
                                : () async {
                                    await ref
                                        .read(appServicesProvider)
                                        .db
                                        .deleteRemoteQueueEntry(row.id);
                                    await _refreshQueueCount();
                                    if (dialogContext.mounted) {
                                      setDialogState(() {});
                                    }
                                  },
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          setDialogState(() => busy = true);
                          try {
                            await ref
                                .read(appServicesProvider)
                                .engine
                                .clearRemoteQueue(peerId: peerId);
                            await _refreshQueueCount();
                          } catch (error) {
                            _snack('Не удалось очистить очередь: $error');
                          } finally {
                            if (dialogContext.mounted) {
                              setDialogState(() => busy = false);
                            }
                          }
                        },
                  child: const Text('Очистить очередь'),
                ),
                FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDialogState(() => busy = true);
                          try {
                            final done = await ref
                                .read(appServicesProvider)
                                .engine
                                .processRemoteQueue(
                                  peerId: peerId,
                                  includeFailed: true,
                                );
                            await _refreshQueueCount();
                            if (done > 0) {
                              _snack(
                                'Очередь устройства обработана: выполнено $done',
                              );
                            } else {
                              _snack('Очередь пуста или операции не выполнены');
                            }
                          } catch (error) {
                            _snack('Не удалось выполнить очередь: $error');
                          } finally {
                            if (dialogContext.mounted) {
                              setDialogState(() => busy = false);
                            }
                          }
                        },
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Выполнить сейчас'),
                ),
              ],
            );
          },
        );
      },
    );
    unawaited(_load());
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
      default:
        return type;
    }
  }

  bool get _downloading => _activeKey != null;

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final downloading = _downloading;
    final isEmpty = _entries.isEmpty && _folders.isEmpty;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(280.0, 860.0);
    // На узких экранах панель поиска/действий занимает две строки, поэтому
    // даём диалогу больше высоты (но не выходим за пределы экрана).
    final dialogHeight = (screen.height - 32).clamp(320.0, 760.0);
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
              Row(
                children: <Widget>[
                  Icon(Icons.folder_shared_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Удалённый проводник 2.0',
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
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        Text(
                          'Дерево папок, медиа-предпросмотр, переименование/удаление и офлайн-очередь операций по E2EE-каналу.',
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
                          onPressed: _showQueue,
                          icon: const Icon(Icons.cloud_queue_rounded),
                        ),
                      ),
                    )
                  else
                    IconButton(
                      tooltip: 'Офлайн-очередь',
                      onPressed: _showQueue,
                      icon: const Icon(Icons.cloud_queue_rounded),
                    ),
                  IconButton(
                    tooltip: context.tr('Закрыть'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, toolbarConstraints) {
                  final compactToolbar = toolbarConstraints.maxWidth < 640;
                  final searchField = TextField(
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
                  );
                  final categoryField = DropdownButtonFormField<FileCategory?>(
                    initialValue: _category,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.tr('Категория'),
                      prefixIcon: const Icon(Icons.filter_list_rounded),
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
                  );
                  final actionButtons = <Widget>[
                    IconButton.filledTonal(
                      tooltip: context.tr('Обновить'),
                      onPressed: downloading || _uploading ? null : _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                    IconButton.filledTonal(
                      tooltip: 'Новая папка',
                      onPressed: downloading || _uploading
                          ? null
                          : _createFolder,
                      icon: const Icon(Icons.create_new_folder_outlined),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: downloading || _uploading
                          ? null
                          : _pickAndUpload,
                      icon: Icon(
                        _uploading
                            ? Icons.hourglass_top_rounded
                            : Icons.upload_file_rounded,
                      ),
                      label: Text(_uploading ? 'Отправка…' : 'Загрузить'),
                    ),
                  ];
                  if (compactToolbar) {
                    // Узкие экраны (Android): поиск отдельной строкой, а
                    // фильтр и действия переносятся через Wrap без overflow.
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
                            SizedBox(width: 170, child: categoryField),
                            ...actionButtons,
                          ],
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(child: searchField),
                      const SizedBox(width: 10),
                      SizedBox(width: 170, child: categoryField),
                      const SizedBox(width: 6),
                      for (final button in actionButtons) ...<Widget>[
                        button,
                        const SizedBox(width: 6),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 6),
              _buildBreadcrumbs(theme),
              if (_uploading) ...<Widget>[
                const SizedBox(height: 6),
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
              ],
              if (downloading) ...<Widget>[
                const SizedBox(height: 6),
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
              ],
              const SizedBox(height: 8),
              Expanded(
                child: _loading && isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null && isEmpty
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
                    : isEmpty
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
                              _searchController.text.trim().isEmpty
                                  ? 'Папка пуста. Можно создать папку или загрузить файл на устройство.'
                                  : 'По запросу ничего не найдено.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: _folders.length + _entries.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          if (index < _folders.length) {
                            final folder = _folders[index];
                            return ListTile(
                              leading: Icon(
                                Icons.folder_rounded,
                                color: scheme.primary,
                              ),
                              title: Text(folder.name),
                              subtitle: Text(
                                'Папка · файлов: ${folder.count} · ${formatDateTime(folder.modifiedAt)}',
                                style: theme.textTheme.bodySmall,
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _openFolder(folder.path),
                            );
                          }
                          final entry = _entries[index - _folders.length];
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
                              '${entry.category.label} · ${formatBytes(entry.size)} · ${formatDateTime(entry.modifiedAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (_isPreviewable(entry))
                                  IconButton.filledTonal(
                                    tooltip: context.tr('Предпросмотр'),
                                    onPressed:
                                        !_uploading && _previewKey == null
                                        ? () => unawaited(_previewFile(entry))
                                        : null,
                                    icon: Icon(
                                      _previewKey == key
                                          ? Icons.hourglass_top_rounded
                                          : Icons.visibility_outlined,
                                    ),
                                  ),
                                if (_isPreviewable(entry))
                                  const SizedBox(width: 4),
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
                                PopupMenuButton<String>(
                                  tooltip: 'Действия',
                                  onSelected: (action) {
                                    switch (action) {
                                      case 'rename':
                                        unawaited(_renameEntry(entry));
                                      case 'delete':
                                        unawaited(_deleteEntry(entry));
                                    }
                                  },
                                  itemBuilder: (menuContext) =>
                                      const <PopupMenuEntry<String>>[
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
                                            leading: Icon(
                                              Icons.delete_outline_rounded,
                                            ),
                                            title: Text('Удалить'),
                                          ),
                                        ),
                                      ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Текущая папка: ${_folder.isEmpty ? '/' : '/$_folder'} · файлов: ${_entries.length}, папок: ${_folders.length}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: _queueCount > 0 ? _showQueue : null,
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
