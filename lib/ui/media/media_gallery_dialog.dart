/// Диалог медиа-галереи LAN Sync: единая адаптивная лента фото, видео и
/// голосовых сообщений с фильтрами, поиском, предпросмотром, безопасным
/// сохранением без EXIF и очисткой кэша.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../../core/utils/path_sanitizer.dart';
import '../../sync/media/exif_sanitizer.dart';
import '../../sync/media/media_gallery_service.dart';
import '../l10n_ui.dart';

/// Поставщик каталога для сохранения очищенных копий (для тестов).
typedef MediaExportDirectoryProvider = Future<Directory> Function();

/// Создаёт видеоконтроллер для предпросмотра (инъекция в тестах).
typedef MediaVideoControllerFactory = VideoPlayerController Function(File file);

/// Диалог медиа-галереи.
class MediaGalleryDialog extends StatefulWidget {
  const MediaGalleryDialog({
    super.key,
    required this.service,
    this.exportDirectoryProvider,
    this.videoControllerFactory,
    this.initialFilter = const MediaGalleryFilter(),
  });

  final MediaGalleryService service;
  final MediaExportDirectoryProvider? exportDirectoryProvider;

  /// Фабрика видеоконтроллера; по умолчанию [VideoPlayerController.file].
  final MediaVideoControllerFactory? videoControllerFactory;
  final MediaGalleryFilter initialFilter;

  /// Открывает диалог галереи поверх текущего экрана.
  static Future<void> show(
    BuildContext context, {
    required MediaGalleryService service,
    MediaExportDirectoryProvider? exportDirectoryProvider,
    MediaVideoControllerFactory? videoControllerFactory,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => MediaGalleryDialog(
        service: service,
        exportDirectoryProvider: exportDirectoryProvider,
        videoControllerFactory: videoControllerFactory,
      ),
    );
  }

  @override
  State<MediaGalleryDialog> createState() => _MediaGalleryDialogState();
}

class _MediaGalleryDialogState extends State<MediaGalleryDialog> {
  static const int _pageSize = 60;

  late MediaGalleryFilter _filter;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  List<MediaItem> _items = <MediaItem>[];
  int _total = 0;
  bool _hasMore = false;
  int? _nextOffset;
  bool _loading = true;
  bool _loadingMore = false;
  bool _clearingCache = false;
  String? _error;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter.copyWith(
      limit: _pageSize,
      offset: 0,
      search: widget.initialFilter.search,
    );
    _searchController.text = _filter.search;
    unawaited(_reload());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  MediaGalleryFilter _withFilter({
    MediaGalleryKindFilter? kind,
    MediaGalleryPeriod? period,
    MediaGallerySourceFilter? source,
    String? search,
  }) {
    return _filter.copyWith(
      kind: kind,
      period: period,
      source: source,
      search: search,
      offset: 0,
    );
  }

  bool get _hasActiveFilters =>
      _filter.kind != MediaGalleryKindFilter.all ||
      _filter.period != MediaGalleryPeriod.all ||
      _filter.source != MediaGallerySourceFilter.all ||
      _filter.search.trim().isNotEmpty;

  Future<void> _reload() async {
    final request = ++_requestId;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _loadingMore = false;
      });
    }
    try {
      final page = await widget.service.loadItems(_filter.copyWith(offset: 0));
      if (!mounted || request != _requestId) {
        return;
      }
      setState(() {
        _items = page.items;
        _total = page.total;
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || request != _requestId) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) {
      return;
    }
    final offset = _nextOffset ?? _items.length;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.service.loadItems(
        _filter.copyWith(offset: offset, limit: _pageSize),
      );
      if (!mounted) {
        return;
      }
      final known = _items.map((item) => item.id).toSet();
      setState(() {
        _items = <MediaItem>[
          ..._items,
          ...page.items.where((item) => known.add(item.id)),
        ];
        _total = page.total;
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _error = '$error';
      });
      _showSnack('Не удалось загрузить вложения: $error');
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    setState(() {
      _filter = _withFilter(search: value);
    });
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        unawaited(_reload());
      }
    });
  }

  Future<void> _clearCache() async {
    if (_clearingCache) {
      return;
    }
    setState(() => _clearingCache = true);
    try {
      await widget.service.cache.clear();
      if (!mounted) {
        return;
      }
      setState(() => _clearingCache = false);
      _showSnack('Очистка выполнена');
      unawaited(_reload());
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _clearingCache = false);
      _showSnack('Ошибка: $error');
    }
  }

  void _showSnack(String text) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openPreview(MediaItem item) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _MediaPreviewDialog(
        item: item,
        exportDirectoryProvider: widget.exportDirectoryProvider,
        videoControllerFactory: widget.videoControllerFactory,
      ),
    );
  }

  String _kindLabel(MediaKind kind) {
    switch (kind) {
      case MediaKind.image:
        return context.tr('Фото');
      case MediaKind.video:
        return context.tr('Видео');
      case MediaKind.voice:
        return context.tr('Голосовые');
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes Б';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.toStringAsFixed(1)} КБ';
    }
    final mb = kb / 1024;
    if (mb < 1024) {
      return '${mb.toStringAsFixed(1)} МБ';
    }
    final gb = mb / 1024;
    return '${gb.toStringAsFixed(2)} ГБ';
  }

  String _formatDurationMs(int? millis) {
    final totalSeconds = ((millis ?? 0) / 1000).round();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = MediaQuery.sizeOf(context);
    final maxHeight = math.max(320.0, media.height * 0.9);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 1100, maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildHeader(context),
              const SizedBox(height: 8),
              _buildSearchAndActions(context),
              const SizedBox(height: 8),
              _buildFilters(context),
              const SizedBox(height: 8),
              if (_total > 0 && !_loading)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Всего записей: $_total',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              Flexible(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: <Widget>[
        Icon(Icons.photo_library_outlined, color: theme.colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Галерея вложений',
            style: theme.textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        IconButton(
          key: const Key('media-gallery-close'),
          tooltip: context.tr('Закрыть'),
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  Widget _buildSearchAndActions(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: TextField(
            key: const Key('media-gallery-search'),
            controller: _searchController,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: context.tr('Поиск…'),
              prefixIcon: const Icon(Icons.search_rounded),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          key: const Key('media-gallery-refresh'),
          tooltip: context.tr('Обновить'),
          onPressed: _loading ? null : _reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
        IconButton(
          key: const Key('media-gallery-clear-cache'),
          tooltip: context.tr('Очистить временные файлы'),
          onPressed: _clearingCache ? null : _clearCache,
          icon: _clearingCache
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cleaning_services_outlined),
        ),
      ],
    );
  }

  Widget _buildFilters(BuildContext context) {
    final theme = Theme.of(context);
    Widget chip(MediaGalleryKindFilter value, String label) {
      final selected = _filter.kind == value;
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: ChoiceChip(
          key: ValueKey<String>('media-filter-${value.name}'),
          label: Text(label),
          selected: selected,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onSelected: (_) {
            if (_filter.kind == value) {
              return;
            }
            setState(() => _filter = _withFilter(kind: value));
            unawaited(_reload());
          },
        ),
      );
    }

    Widget dropdown<T>({
      required T value,
      required List<(T, String)> options,
      required ValueChanged<T> onChanged,
      required String fieldLabel,
    }) {
      return InputDecorator(
        decoration: InputDecoration(
          labelText: fieldLabel,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isDense: true,
            isExpanded: true,
            items: <DropdownMenuItem<T>>[
              for (final option in options)
                DropdownMenuItem<T>(
                  value: option.$1,
                  child: Text(option.$2, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (next) {
              if (next == null || next == value) {
                return;
              }
              onChanged(next);
            },
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            chip(MediaGalleryKindFilter.all, 'Все'),
            chip(MediaGalleryKindFilter.photos, 'Фото'),
            chip(MediaGalleryKindFilter.videos, 'Видео'),
            chip(MediaGalleryKindFilter.voice, 'Голосовые'),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: dropdown<MediaGalleryPeriod>(
                value: _filter.period,
                fieldLabel: context.tr('Период'),
                options: const <(MediaGalleryPeriod, String)>[
                  (MediaGalleryPeriod.all, 'За всё время'),
                  (MediaGalleryPeriod.last7Days, '7 дней'),
                  (MediaGalleryPeriod.last30Days, '30 дней'),
                  (MediaGalleryPeriod.last90Days, '90 дней'),
                ],
                onChanged: (value) {
                  setState(() => _filter = _withFilter(period: value));
                  unawaited(_reload());
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: dropdown<MediaGallerySourceFilter>(
                value: _filter.source,
                fieldLabel: context.tr('Источник'),
                options: const <(MediaGallerySourceFilter, String)>[
                  (MediaGallerySourceFilter.all, 'Все'),
                  (MediaGallerySourceFilter.indexed, 'Файлы'),
                  (MediaGallerySourceFilter.chat, 'LAN-чат'),
                ],
                onChanged: (value) {
                  setState(() => _filter = _withFilter(source: value));
                  unawaited(_reload());
                },
              ),
            ),
          ],
        ),
        if (_error != null && _items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading && _items.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Загрузка…'),
            ],
          ),
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                'Не удалось загрузить вложения: $_error',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const Key('media-gallery-retry'),
                onPressed: _reload,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.perm_media_outlined,
                size: 48,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                _hasActiveFilters
                    ? 'Вложений по выбранному фильтру нет.'
                    : 'Вложений пока нет.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      children: <Widget>[
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return GridView.builder(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 190,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.86,
                ),
                itemCount: _items.length,
                itemBuilder: (context, index) {
                  final item = _items[index];
                  return _MediaTile(
                    key: ValueKey<String>('media-tile-${item.id}'),
                    item: item,
                    kindLabel: _kindLabel(item.kind),
                    sizeLabel: _formatBytes(item.size),
                    dateLabel: _formatDate(item.modifiedAt),
                    durationLabel: item.kind == MediaKind.voice
                        ? _formatDurationMs(item.durationMs)
                        : null,
                    onTap: () => unawaited(_openPreview(item)),
                  );
                },
              );
            },
          ),
        ),
        if (_hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FilledButton.tonal(
              key: const Key('media-gallery-load-more'),
              onPressed: _loadingMore ? null : _loadMore,
              child: _loadingMore
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Показать ещё'),
            ),
          ),
      ],
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    super.key,
    required this.item,
    required this.kindLabel,
    required this.sizeLabel,
    required this.dateLabel,
    required this.durationLabel,
    required this.onTap,
  });

  final MediaItem item;
  final String kindLabel;
  final String sizeLabel;
  final String dateLabel;
  final String? durationLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      label: '${item.name} · $kindLabel · $sizeLabel',
      child: Card(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _buildPreview(context),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '$kindLabel · $sizeLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (durationLabel != null)
                      Text(
                        durationLabel!,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                Text(
                  item.source == MediaItemSource.chat
                      ? (item.chatSenderName.isNotEmpty
                            ? '${item.chatSenderName} · $dateLabel'
                            : dateLabel)
                      : dateLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (item.kind) {
      case MediaKind.image:
        return Image.file(
          File(item.path),
          fit: BoxFit.cover,
          cacheWidth: 512,
          errorBuilder: (context, error, stackTrace) => Container(
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(
              Icons.broken_image_outlined,
              color: scheme.onSurfaceVariant,
            ),
          ),
        );
      case MediaKind.video:
        return Container(
          color: scheme.surfaceContainerHighest,
          alignment: Alignment.center,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Icon(
                Icons.play_circle_outline_rounded,
                size: 40,
                color: scheme.primary,
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: Icon(
                  Icons.videocam_outlined,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case MediaKind.voice:
        return Container(
          color: scheme.secondaryContainer,
          padding: const EdgeInsets.all(8),
          child: item.waveform.isEmpty
              ? Center(
                  child: Icon(
                    Icons.mic_none_rounded,
                    color: scheme.onSecondaryContainer,
                  ),
                )
              : CustomPaint(
                  painter: _WaveformPainter(
                    values: item.waveform,
                    color: scheme.onSecondaryContainer,
                  ),
                  child: const SizedBox.expand(),
                ),
        );
    }
  }
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({required this.values, required this.color});

  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) {
      return;
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final count = values.length;
    final step = size.width / count;
    final middle = size.height / 2;
    for (var i = 0; i < count; i++) {
      final amplitude = values[i].clamp(0.0, 1.0);
      final barHeight = math.max(2.0, amplitude * size.height * 0.9);
      final x = step * (i + 0.5);
      canvas.drawLine(
        Offset(x, middle - barHeight / 2),
        Offset(x, middle + barHeight / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.values != values;
  }
}

class _MediaPreviewDialog extends StatefulWidget {
  const _MediaPreviewDialog({
    required this.item,
    required this.exportDirectoryProvider,
    this.videoControllerFactory,
  });

  final MediaItem item;
  final MediaExportDirectoryProvider? exportDirectoryProvider;
  final MediaVideoControllerFactory? videoControllerFactory;

  @override
  State<_MediaPreviewDialog> createState() => _MediaPreviewDialogState();
}

class _MediaPreviewDialogState extends State<_MediaPreviewDialog> {
  VideoPlayerController? _videoController;
  bool _videoLoading = false;
  String? _videoError;
  bool _disposed = false;

  AudioPlayer? _audioPlayer;
  StreamSubscription<void>? _audioCompleteSubscription;
  bool _audioPlaying = false;
  bool _audioBusy = false;
  String? _audioError;

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.item.kind == MediaKind.video) {
      unawaited(_initVideo());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final controller = _videoController;
    _videoController = null;
    if (controller != null) {
      unawaited(_releaseVideoController(controller));
    }
    unawaited(_disposeAudio());
    super.dispose();
  }

  /// Освобождает контроллер в фоне и никогда не бросает синхронных ошибок.
  Future<void> _releaseVideoController(VideoPlayerController controller) async {
    try {
      await controller.dispose();
    } catch (_) {
      // Контроллер мог не успеть инициализироваться или уже быть освобождён.
    }
  }

  Future<void> _disposeAudio() async {
    await _audioCompleteSubscription?.cancel();
    _audioCompleteSubscription = null;
    final player = _audioPlayer;
    _audioPlayer = null;
    if (player != null) {
      try {
        await player.stop();
      } catch (_) {
        // Плеер мог быть уже освобождён.
      }
      try {
        await player.dispose();
      } catch (_) {
        // Игнорируем ошибку освобождения плеера.
      }
    }
  }

  Future<void> _initVideo() async {
    if (!mounted) {
      return;
    }
    final previous = _videoController;
    _videoController = null;
    if (previous != null) {
      unawaited(_releaseVideoController(previous));
    }
    setState(() {
      _videoLoading = true;
      _videoError = null;
    });
    VideoPlayerController? controller;
    var ownedByState = false;
    try {
      final factory =
          widget.videoControllerFactory ?? VideoPlayerController.file;
      controller = factory(File(widget.item.path));
      await controller.initialize();
      if (!mounted) {
        unawaited(_releaseVideoController(controller));
        return;
      }
      _videoController = controller;
      ownedByState = true;
      await controller.play();
      if (!mounted) {
        if (identical(_videoController, controller)) {
          _videoController = null;
          unawaited(_releaseVideoController(controller));
        }
        return;
      }
      setState(() => _videoLoading = false);
    } catch (error) {
      final failed = controller;
      if (failed != null) {
        if (ownedByState) {
          if (identical(_videoController, failed)) {
            _videoController = null;
            unawaited(_releaseVideoController(failed));
          }
          // Иначе контроллер уже освобождён в dispose() состояния.
        } else {
          // Ошибка до передачи контроллера состоянию — освобождаем локально.
          unawaited(_releaseVideoController(failed));
        }
      }
      // Не блокируем обработку ошибки ожиданием dispose().
      if (!mounted || _disposed) {
        return;
      }
      setState(() {
        _videoLoading = false;
        _videoError = '$error';
      });
    }
  }

  Future<void> _toggleAudio() async {
    if (_audioBusy) {
      return;
    }
    final path = widget.item.path;
    if (!await File(path).exists()) {
      if (!mounted) {
        return;
      }
      setState(() => _audioError = null);
      _showSnack('Аудиофайл ещё не получен или отсутствует.');
      return;
    }
    setState(() {
      _audioBusy = true;
      _audioError = null;
    });
    try {
      var player = _audioPlayer;
      if (player == null) {
        player = AudioPlayer();
        _audioPlayer = player;
        _audioCompleteSubscription = player.onPlayerComplete.listen((_) {
          if (mounted) {
            setState(() => _audioPlaying = false);
          }
        });
      }
      if (_audioPlaying) {
        await player.pause();
        if (mounted) {
          setState(() {
            _audioPlaying = false;
            _audioBusy = false;
          });
        }
      } else {
        await player.play(DeviceFileSource(path));
        if (mounted) {
          setState(() {
            _audioPlaying = true;
            _audioBusy = false;
          });
        }
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _audioBusy = false;
        _audioPlaying = false;
        _audioError = '$error';
      });
      _showSnack('Не удалось воспроизвести аудио: $error');
    }
  }

  Future<void> _saveWithoutExif() async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      final source = File(widget.item.path);
      if (!await source.exists()) {
        throw const FileSystemException('Исходный файл не найден');
      }
      final dir = await _resolveExportDirectory();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final target = await _uniqueTargetFile(dir, widget.item.name);
      await ExifSanitizer.sanitizeFile(source, target);
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      _showSnack('Файл сохранён: ${target.path}');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      _showSnack('Не удалось сохранить вложение: $error');
    }
  }

  Future<Directory> _resolveExportDirectory() async {
    final provider = widget.exportDirectoryProvider;
    if (provider != null) {
      return provider();
    }
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        return downloads;
      }
    } catch (_) {
      // На некоторых платформах каталог загрузок недоступен.
    }
    return getApplicationDocumentsDirectory();
  }

  Future<File> _uniqueTargetFile(Directory dir, String originalName) async {
    final safeName = PathSanitizer.sanitizeFileName(
      originalName.trim().isEmpty ? 'media.bin' : originalName.trim(),
    );
    final dot = safeName.lastIndexOf('.');
    final stem = dot > 0 ? safeName.substring(0, dot) : safeName;
    final extension = dot > 0 ? safeName.substring(dot) : '';
    var candidate = File(p.join(dir.path, '${stem}_clean$extension'));
    var counter = 1;
    while (await candidate.exists()) {
      candidate = File(p.join(dir.path, '${stem}_clean_$counter$extension'));
      counter++;
    }
    return candidate;
  }

  void _showSnack(String text) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  String _formatDuration(int? millis) {
    final totalSeconds = ((millis ?? 0) / 1000).round();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes Б';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.toStringAsFixed(1)} КБ';
    }
    final mb = kb / 1024;
    return '${mb.toStringAsFixed(1)} МБ';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = MediaQuery.sizeOf(context);
    final maxHeight = math.max(320.0, media.height * 0.9);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 900, maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    _iconForKind(widget.item.kind),
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Предпросмотр',
                      style: theme.textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const Key('media-preview-close'),
                    tooltip: context.tr('Закрыть'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Flexible(child: _buildPreviewBody(context)),
              const SizedBox(height: 8),
              Text(
                '${widget.item.name} · ${_formatBytes(widget.item.size)}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    key: const Key('media-preview-save'),
                    onPressed: _saving ? null : _saveWithoutExif,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_alt_rounded),
                    label: const Text('Сохранить вложение'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _iconForKind(MediaKind kind) {
    switch (kind) {
      case MediaKind.image:
        return Icons.image_outlined;
      case MediaKind.video:
        return Icons.videocam_outlined;
      case MediaKind.voice:
        return Icons.mic_none_rounded;
    }
  }

  Widget _buildPreviewBody(BuildContext context) {
    final theme = Theme.of(context);
    switch (widget.item.kind) {
      case MediaKind.image:
        final cacheWidth =
            (MediaQuery.sizeOf(context).width *
                    MediaQuery.devicePixelRatioOf(context))
                .clamp(512.0, 2048.0)
                .round();
        return InteractiveViewer(
          minScale: 0.5,
          maxScale: 5,
          child: Center(
            child: Image.file(
              File(widget.item.path),
              fit: BoxFit.contain,
              cacheWidth: cacheWidth,
              errorBuilder: (context, error, stackTrace) => const Center(
                child: Text('Не удалось отобразить изображение'),
              ),
            ),
          ),
        );
      case MediaKind.video:
        return _buildVideoPreview(context);
      case MediaKind.voice:
        return _buildAudioPreview(context, theme);
    }
  }

  Widget _buildVideoPreview(BuildContext context) {
    if (_videoLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 10),
              Text('Загрузка…'),
            ],
          ),
        ),
      );
    }
    if (_videoError != null) {
      final theme = Theme.of(context);
      final message =
          'Видео-предпросмотр недоступен на этой платформе ($_videoError). Скачайте файл, чтобы открыть его.';
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Semantics(
            container: true,
            liveRegion: true,
            label: message,
            child: Column(
              key: const Key('media-preview-video-error'),
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.error_outline_rounded,
                  size: 40,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 8),
                ExcludeSemantics(
                  child: Text(message, textAlign: TextAlign.center),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  key: const Key('media-preview-video-retry'),
                  onPressed: _initVideo,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final controller = _videoController;
    if (controller == null) {
      return const Center(child: Text('Ошибка'));
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final aspect = value.aspectRatio > 0 ? value.aspectRatio : 16 / 9;
        return Center(
          child: AspectRatio(
            aspectRatio: aspect,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: <Widget>[
                VideoPlayer(controller),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      if (value.isPlaying) {
                        unawaited(controller.pause());
                      } else {
                        unawaited(controller.play());
                      }
                    },
                    icon: Icon(
                      value.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(value.isPlaying ? 'Пауза' : 'Воспроизвести'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAudioPreview(BuildContext context, ThemeData theme) {
    final item = widget.item;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            height: 96,
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.all(12),
            child: item.waveform.isEmpty
                ? Center(
                    child: Icon(
                      Icons.mic_none_rounded,
                      size: 40,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                  )
                : CustomPaint(
                    painter: _WaveformPainter(
                      values: item.waveform,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                    child: const SizedBox.expand(),
                  ),
          ),
          const SizedBox(height: 12),
          Text(
            _formatDuration(item.durationMs),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            key: const Key('media-preview-audio-toggle'),
            onPressed: _audioBusy ? null : _toggleAudio,
            icon: Icon(
              _audioPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            ),
            label: Text(_audioPlaying ? 'Пауза' : 'Воспроизвести'),
          ),
          if (_audioError != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              'Не удалось воспроизвести аудио: $_audioError',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
