/// Раздел «Offline-First галерея» LAN Sync v2.0: виртуализированный
/// таймлайн из SQLCipher-кэша, квоты 2/5/10/20 ГБ, pinned/hot/cold и
/// ручной запуск Android-коллектора.
library;

import 'dart:async';
import 'dart:io';

import '../../core/database/app_database.dart' show MediaAsset;
import '../../v2/donors/donor_feature_service.dart';
import '../../v2/media/android_media_collector.dart';
import '../../v2/media/offline_media_repository.dart';
import '../../v2/media/tiered_storage_manager.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class OfflineGallerySection extends StatefulWidget {
  const OfflineGallerySection({
    super.key,
    required this.services,
    this.initialAlbum,
  });

  final V2Services services;

  /// Умный альбом, открытый из донорского раздела (фильтр по альбому).
  final SmartAlbum? initialAlbum;

  @override
  State<OfflineGallerySection> createState() => _OfflineGallerySectionState();
}

class _OfflineGallerySectionState extends State<OfflineGallerySection> {
  static const int _pageSize = 60;

  MediaTypeFilter _type = MediaTypeFilter.all;
  bool _includeTrashed = false;
  String _tierFilter = 'all';
  SmartAlbum? _album;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _search = '';
  int _offset = 0;
  List<SmartAlbum> _albums = const <SmartAlbum>[];

  List<MediaAsset> _items = const <MediaAsset>[];
  MediaTimelineCursor? _cursor;
  bool _hasMore = false;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _requestId = 0;

  StorageReport? _report;
  MediaCounts? _counts;
  bool _reportLoading = true;
  String? _reportError;
  int _quotaBusyGb = 0;
  bool _evictBusy = false;
  String? _evictMessage;

  bool _scanBusy = false;
  String? _scanError;
  MediaSyncSummary? _scanSummary;

  V2Services get _services => widget.services;

  @override
  void initState() {
    super.initState();
    _album = widget.initialAlbum;
    unawaited(_loadReport());
    unawaited(_loadAlbums());
    unawaited(_reload());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  TimelineQuery _query({MediaTimelineCursor? cursor}) {
    int? tier;
    bool? pinnedOnly;
    switch (_tierFilter) {
      case 'pinned':
        pinnedOnly = true;
        tier = TieredStorageManager.tierPinned;
        break;
      case 'hot':
        tier = TieredStorageManager.tierHot;
        break;
      case 'cold':
        tier = TieredStorageManager.tierCold;
        break;
      default:
        break;
    }
    return TimelineQuery(
      type: _type,
      includeTrashed: _includeTrashed,
      pinnedOnly: pinnedOnly,
      tierLevel: tier,
      limit: _pageSize,
      cursor: cursor,
    );
  }

  int? _tierLevelForFilter() {
    switch (_tierFilter) {
      case 'pinned':
        return TieredStorageManager.tierPinned;
      case 'hot':
        return TieredStorageManager.tierHot;
      case 'cold':
        return TieredStorageManager.tierCold;
      default:
        return null;
    }
  }

  Future<void> _loadAlbums() async {
    try {
      final albums = await _services.donors.smartAlbums(limit: 8);
      if (!mounted) {
        return;
      }
      setState(() => _albums = albums);
    } catch (_) {
      // Умные альбомы — дополнение к таймлайну; ошибка не ломает галерею.
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) {
        return;
      }
      final next = value.trim();
      if (next == _search) {
        return;
      }
      setState(() {
        _search = next;
        _album = null;
      });
      unawaited(_reload());
    });
  }

  void _applySearch() {
    _searchDebounce?.cancel();
    final next = _searchController.text.trim();
    setState(() {
      _search = next;
      _album = null;
    });
    unawaited(_reload());
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() => _search = '');
    unawaited(_reload());
  }

  void _openAlbum(SmartAlbum? album) {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _album = album;
      _search = '';
    });
    unawaited(_reload());
  }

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
      final album = _album;
      final search = _search.trim();
      if (album != null) {
        final page = await _services.donors.albumAssets(
          album,
          limit: _pageSize,
          offset: 0,
        );
        if (!mounted || request != _requestId) {
          return;
        }
        setState(() {
          _items = page.items;
          _cursor = null;
          _offset = page.items.length;
          _hasMore = page.hasMore;
          _total = page.total;
          _loading = false;
        });
        return;
      }
      if (search.isNotEmpty) {
        final page = await _services.offlineMedia.search(
          search,
          limit: _pageSize,
          offset: 0,
          type: _type,
          includeTrashed: _includeTrashed,
          tierLevel: _tierLevelForFilter(),
        );
        if (!mounted || request != _requestId) {
          return;
        }
        setState(() {
          _items = page.items;
          _cursor = null;
          _offset = page.items.length;
          _hasMore = page.hasMore;
          _total = page.total;
          _loading = false;
        });
        return;
      }
      final page = await _services.offlineMedia.loadTimeline(_query());
      if (!mounted || request != _requestId) {
        return;
      }
      setState(() {
        _items = page.items;
        _cursor = page.nextCursor;
        _offset = 0;
        _hasMore = page.hasMore;
        _total = page.total;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _requestId) {
        return;
      }
      setState(() {
        _loading = false;
        _error = v2ErrorText(error);
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) {
      return;
    }
    final request = _requestId;
    setState(() => _loadingMore = true);
    try {
      final album = _album;
      final search = _search.trim();
      List<MediaAsset> nextItems;
      int nextTotal;
      bool nextHasMore;
      MediaTimelineCursor? nextCursor;
      if (album != null) {
        final page = await _services.donors.albumAssets(
          album,
          limit: _pageSize,
          offset: _offset,
        );
        nextItems = page.items;
        nextTotal = page.total;
        nextHasMore = page.hasMore;
      } else if (search.isNotEmpty) {
        final page = await _services.offlineMedia.search(
          search,
          limit: _pageSize,
          offset: _offset,
          type: _type,
          includeTrashed: _includeTrashed,
          tierLevel: _tierLevelForFilter(),
        );
        nextItems = page.items;
        nextTotal = page.total;
        nextHasMore = page.hasMore;
      } else {
        final page = await _services.offlineMedia.loadTimeline(
          _query(cursor: _cursor),
        );
        nextItems = page.items;
        nextTotal = page.total;
        nextHasMore = page.hasMore;
        nextCursor = page.nextCursor;
      }
      if (!mounted || request != _requestId) {
        return;
      }
      final known = _items.map((item) => item.id).toSet();
      setState(() {
        _items = <MediaAsset>[
          ..._items,
          ...nextItems.where((item) => known.add(item.id)),
        ];
        if (album != null || search.isNotEmpty) {
          _offset += nextItems.length;
        } else {
          _cursor = nextCursor;
        }
        _hasMore = nextHasMore;
        _total = nextTotal;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _loadingMore = false);
      v2Snack(
        context,
        '${context.tr('Не удалось загрузить ещё')}: ${v2ErrorText(error)}',
      );
    }
  }

  Future<void> _loadReport() async {
    if (mounted) {
      setState(() {
        _reportLoading = true;
        _reportError = null;
      });
    }
    try {
      final report = await _services.tieredStorage.buildReport();
      final counts = await _services.offlineMedia.counts();
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _counts = counts;
        _reportLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _reportLoading = false;
        _reportError = v2ErrorText(error);
      });
    }
  }

  Future<void> _setQuota(int gb) async {
    if (_quotaBusyGb != 0) {
      return;
    }
    setState(() => _quotaBusyGb = gb);
    try {
      final report = await _services.tieredStorage.setQuotaGb(gb);
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _quotaBusyGb = 0;
      });
      v2Snack(context, '${context.tr('Квота кэша')}: $gb ${context.tr('ГБ')}');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _quotaBusyGb = 0);
      v2Snack(
        context,
        '${context.tr('Не удалось изменить квоту')}: ${v2ErrorText(error)}',
      );
    }
  }

  Future<void> _enforceQuota() async {
    if (_evictBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Освободить место по квоте?',
      message:
          'Будут вытеснены в холодный Tier 2 самые давние hot-ассеты, у '
          'которых есть проверенная копия на ПК или в Telegram. Pinned, '
          'корзина и ассеты без копии не затрагиваются.',
      confirmLabel: 'Освободить место',
      icon: Icons.cleaning_services_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _evictBusy = true;
      _evictMessage = null;
    });
    try {
      final result = await _services.tieredStorage.enforceQuota();
      if (!mounted) {
        return;
      }
      setState(() {
        _evictBusy = false;
        _evictMessage =
            '${context.tr('Вытеснено')}: ${result.evictedCount} · '
            '${v2FormatBytes(result.freedBytes)} · '
            '${context.tr('пропущено без копии')}: ${result.skippedUnsynced}';
      });
      await _loadReport();
      await _reload();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _evictBusy = false;
        _evictMessage = v2ErrorText(error);
      });
    }
  }

  Future<void> _togglePin(MediaAsset asset) async {
    try {
      final updated = asset.isPinned
          ? await _services.tieredStorage.unpin(asset.id)
          : await _services.tieredStorage.pin(asset.id);
      if (!mounted) {
        return;
      }
      v2Snack(
        context,
        asset.isPinned
            ? context.tr('Ассет откреплён')
            : context.tr('Ассет закреплён (Tier 0)'),
      );
      if (_tierFilter != 'all') {
        await _reload();
      } else {
        setState(() {
          _items = <MediaAsset>[
            for (final item in _items)
              if (item.id == updated.id) updated else item,
          ];
        });
      }
      await _loadReport();
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось изменить закрепление')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _softDelete(MediaAsset asset) async {
    final confirmed = await v2Confirm(
      context,
      title: 'Переместить в корзину?',
      message: 'Ассет «${asset.relativePath}» будет перемещён в корзину.',
      confirmLabel: 'В корзину',
      destructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _services.offlineMedia.softDelete(asset.id);
      await _reload();
      await _loadReport();
      if (mounted) {
        v2Snack(context, 'Ассет перемещён в корзину');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(context, v2ErrorText(error));
      }
    }
  }

  Future<void> _restore(MediaAsset asset) async {
    try {
      await _services.offlineMedia.restore(asset.id);
      await _reload();
      await _loadReport();
      if (mounted) {
        v2Snack(context, 'Ассет восстановлен');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(context, v2ErrorText(error));
      }
    }
  }

  Future<void> _runAndroidScan() async {
    if (_scanBusy) {
      return;
    }
    setState(() {
      _scanBusy = true;
      _scanError = null;
      _scanSummary = null;
    });
    try {
      final summary = await _services.androidCollector.runAll(
        requestPermissions: true,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _scanBusy = false;
        _scanSummary = summary;
      });
      if (summary.waitingForPermission) {
        v2Snack(
          context,
          context.tr('Нужно разрешение на доступ к фото и видео'),
        );
      } else {
        v2Snack(
          context,
          '${context.tr('Просканировано')}: ${summary.totalScanned} · '
          '${context.tr('импортировано')}: ${summary.totalImported}',
        );
      }
      await _reload();
      await _loadReport();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _scanBusy = false;
        _scanError = v2ErrorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final estimate = OfflineMediaRepository.estimateFor30kAssets();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: _buildSearchField(context),
        ),
        Expanded(
          child: CustomScrollView(
            key: const Key('v2-offline-scroll'),
            slivers: <Widget>[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const V2InfoBanner(
                        message:
                            'Offline-First: таймлайн и метаданные читаются из '
                            'локального SQLCipher-кэша — галерея доступна без ПК и '
                            'сети.',
                        icon: Icons.offline_bolt_outlined,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${context.tr('Оценка кэша для 30 000 ассетов')}: '
                        '~${estimate.totalMegabytes.toStringAsFixed(0)} ${context.tr('МБ')} '
                        '(${context.tr('метаданные')} ${v2FormatBytes(estimate.metadataBytes)}, '
                        '${context.tr('лица/векторы')} ${v2FormatBytes(estimate.facesVectorsBytes)}, '
                        '${context.tr('превью')} ${v2FormatBytes(estimate.previewsBytes)})',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _buildAlbumsSection(context),
                      const SizedBox(height: 8),
                      _buildStorageCard(context),
                      const SizedBox(height: 4),
                      if (_album == null) _buildFilters(context),
                      const SizedBox(height: 8),
                      if (_services.isAndroid)
                        _buildAndroidCard(context)
                      else
                        const V2InfoBanner(
                          message:
                              'Сбор медиа из MediaStore доступен на '
                              'Android-устройстве (READ_MEDIA_IMAGES/VIDEO и '
                              'частичный доступ READ_MEDIA_VISUAL_USER_SELECTED).',
                          icon: Icons.android_rounded,
                        ),
                      const SizedBox(height: 10),
                      if (_error != null && _items.isNotEmpty) ...<Widget>[
                        V2ErrorBanner(
                          message: _error!,
                          onRetry: () => unawaited(_reload()),
                        ),
                        const SizedBox(height: 8),
                      ],
                      Text(
                        '${context.tr('Ассетов по фильтру')}: $_total',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
              if (_loading && _items.isEmpty)
                const SliverToBoxAdapter(
                  child: V2LoadingState(label: 'Загрузка таймлайна…'),
                )
              else if (_error != null && _items.isEmpty)
                SliverToBoxAdapter(
                  child: V2ErrorState(
                    message: _error!,
                    onRetry: () => unawaited(_reload()),
                  ),
                )
              else if (_items.isEmpty)
                SliverToBoxAdapter(
                  child: V2EmptyState(
                    key: const Key('v2-offline-empty'),
                    icon: _album != null
                        ? Icons.photo_album_outlined
                        : (_search.trim().isNotEmpty
                              ? Icons.search_off_rounded
                              : Icons.photo_library_outlined),
                    title: _album != null
                        ? 'В альбоме нет ассетов'
                        : (_search.trim().isNotEmpty
                              ? 'Ничего не найдено'
                              : 'Ассетов пока нет'),
                    subtitle: _album != null
                        ? 'Попробуйте открыть другой умный альбом или сбросьте фильтр.'
                        : (_search.trim().isNotEmpty
                              ? 'Измените запрос или сбросьте фильтры типа и уровня.'
                              : (_includeTrashed
                                    ? 'В корзине пусто.'
                                    : 'Импортируйте фото/видео с Android или добавьте ассеты '
                                          'в офлайн-кэш, чтобы увидеть таймлайн.')),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: _items.length,
                    itemBuilder: (context, index) =>
                        _buildAssetTile(context, _items[index]),
                  ),
                ),
              if (_items.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_hasMore)
                          OutlinedButton.icon(
                            key: const Key('v2-offline-load-more'),
                            onPressed: _loadingMore
                                ? null
                                : () => unawaited(_loadMore()),
                            icon: _loadingMore
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.expand_more_rounded),
                            label: Text(
                              _loadingMore
                                  ? context.tr('Загрузка…')
                                  : '${context.tr('Загрузить ещё')} '
                                        '(${_items.length}/$_total)',
                            ),
                          )
                        else
                          Text(
                            context.tr('Загружены все ассеты по фильтру'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSearchField(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _searchController,
      builder: (context, value, _) {
        final hasText = value.text.trim().isNotEmpty;
        return TextField(
          key: const Key('v2-offline-search'),
          controller: _searchController,
          onChanged: _onSearchChanged,
          onSubmitted: (_) => _applySearch(),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            isDense: true,
            hintText: context.tr('Поиск по имени, метаданным и OCR'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (hasText)
                  IconButton(
                    key: const Key('v2-offline-search-clear'),
                    tooltip: context.tr('Очистить поиск'),
                    onPressed: _clearSearch,
                    icon: const Icon(Icons.close_rounded),
                  ),
                IconButton(
                  key: const Key('v2-offline-search-apply'),
                  tooltip: context.tr('Найти'),
                  onPressed: _applySearch,
                  icon: const Icon(Icons.arrow_forward_rounded),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAlbumsSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final album = _album;
    final hasSearch = _search.trim().isNotEmpty;
    if (album == null && _albums.isEmpty && !hasSearch) {
      return const SizedBox.shrink();
    }
    return V2SectionCard(
      icon: Icons.auto_awesome_mosaic_outlined,
      title: 'Умные альбомы и поиск',
      subtitle: 'Immich-style: фильтр по альбому и полнотекстовый поиск',
      children: <Widget>[
        if (hasSearch) ...<Widget>[
          Text(
            '${context.tr('Поиск')}: «${_search.trim()}» · ${context.tr('Найдено')}: $_total',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
        ],
        if (album != null) ...<Widget>[
          Container(
            key: const Key('v2-offline-album-banner'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(style.controlRadius),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.photo_album_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${context.tr('Альбом')}: ${_albumLabel(context, album)} · '
                    '${context.tr('Ассетов')}: ${album.count}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  key: const Key('v2-offline-album-clear'),
                  onPressed: () => _openAlbum(null),
                  child: const Text('Сбросить'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_albums.isNotEmpty) ...<Widget>[
          Text(
            context.tr('Умные альбомы'),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final item in _albums)
                ChoiceChip(
                  key: Key('v2-offline-album-${item.id}'),
                  label: Text('${_albumLabel(context, item)} · ${item.count}'),
                  selected: _album?.id == item.id,
                  onSelected: (_) =>
                      _openAlbum(_album?.id == item.id ? null : item),
                ),
            ],
          ),
        ],
      ],
    );
  }

  String _albumLabel(BuildContext context, SmartAlbum album) {
    switch (album.kind) {
      case SmartAlbumKind.year:
        return '${context.tr('Год')} ${album.period ?? album.title}';
      case SmartAlbumKind.month:
        final period = album.period ?? '';
        final year = period.length >= 4 ? period.substring(0, 4) : '';
        return '${context.tr(album.titleKey)} $year'.trim();
      default:
        return context.tr(album.titleKey);
    }
  }

  Widget _buildStorageCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = _report;
    final counts = _counts;
    return V2SectionCard(
      icon: Icons.sd_storage_outlined,
      title: 'Квота и уровни хранения',
      subtitle: 'Tier 0 pinned · Tier 1 hot LRU · Tier 2 cold (превью+вектор)',
      trailing: IconButton(
        tooltip: context.tr('Обновить'),
        onPressed: () => unawaited(_loadReport()),
        icon: const Icon(Icons.refresh_rounded, size: 20),
      ),
      children: <Widget>[
        if (_reportLoading && report == null)
          const V2LoadingState(label: 'Расчёт квоты…')
        else if (_reportError != null && report == null)
          V2ErrorState(
            message: _reportError!,
            onRetry: () => unawaited(_loadReport()),
          )
        else if (report != null) ...<Widget>[
          Text(
            context.tr('Квота кэша'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              for (final gb in TieredStorageManager.presetQuotaGb)
                ChoiceChip(
                  key: Key('v2-offline-quota-$gb'),
                  label: Text(
                    _quotaBusyGb == gb ? '…' : '$gb ${context.tr('ГБ')}',
                  ),
                  selected: report.quotaGb == gb,
                  onSelected: _quotaBusyGb != 0
                      ? null
                      : (_) => unawaited(_setQuota(gb)),
                ),
            ],
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: report.usageFraction.clamp(0.0, 1.0).toDouble(),
            minHeight: 8,
            color: report.overThreshold ? scheme.error : scheme.primary,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(
                label:
                    '${report.usagePercent.toStringAsFixed(1)}% · '
                    '${v2FormatBytes(report.usedBytes)} / '
                    '${v2FormatBytes(report.quotaBytes)}',
                icon: Icons.pie_chart_outline_rounded,
                color: report.overThreshold ? scheme.error : scheme.primary,
              ),
              V2Pill(
                label:
                    '${context.tr('Порог')}: ${v2FormatBytes(report.thresholdBytes)}',
                icon: Icons.speed_rounded,
              ),
              if (report.overThreshold)
                V2Pill(
                  label: context.tr('Порог 90% превышен'),
                  icon: Icons.warning_amber_rounded,
                  color: scheme.error,
                ),
              if (report.overQuota)
                V2Pill(
                  label: context.tr('Квота превышена'),
                  icon: Icons.error_outline_rounded,
                  color: scheme.error,
                ),
              V2Pill(
                label: 'Pinned: ${report.pinnedCount}',
                icon: Icons.push_pin_outlined,
              ),
              V2Pill(
                label:
                    'Tier 0: ${report.tier0Count} · ${v2FormatBytes(report.tier0Bytes)}',
                icon: Icons.star_outline_rounded,
              ),
              V2Pill(
                label:
                    'Tier 1: ${report.tier1Count} · ${v2FormatBytes(report.tier1Bytes)}',
                icon: Icons.local_fire_department_outlined,
              ),
              V2Pill(
                label:
                    'Tier 2: ${report.tier2Count} · ${v2FormatBytes(report.tier2Bytes)}',
                icon: Icons.ac_unit_rounded,
              ),
              V2Pill(
                label: '${context.tr('Корзина')}: ${report.trashedCount}',
                icon: Icons.delete_outline_rounded,
              ),
              V2Pill(
                label:
                    '${context.tr('Можно вытеснить')}: ${v2FormatBytes(report.evictableBytes)}',
                icon: Icons.cleaning_services_outlined,
              ),
            ],
          ),
          if (counts != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              '${context.tr('Всего ассетов')}: ${counts.totalAssets} · '
              '${context.tr('Фото')}: ${counts.images} · '
              '${context.tr('Видео')}: ${counts.videos} · '
              '${context.tr('Аудио')}: ${counts.audio} · '
              '${context.tr('Документы')}: ${counts.documents}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              OutlinedButton.icon(
                key: const Key('v2-offline-enforce'),
                onPressed: _evictBusy ? null : () => unawaited(_enforceQuota()),
                icon: _evictBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cleaning_services_outlined, size: 18),
                label: const Text('Освободить место'),
              ),
            ],
          ),
          if (_evictMessage != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              _evictMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (_reportError != null) ...<Widget>[
            const SizedBox(height: 6),
            V2ErrorBanner(message: _reportError!),
          ],
        ],
      ],
    );
  }

  Widget _buildFilters(BuildContext context) {
    Widget chip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return ChoiceChip(
        key: key,
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[
            chip(
              key: const Key('v2-offline-type-all'),
              label: context.tr('Все'),
              selected: _type == MediaTypeFilter.all,
              onTap: () {
                if (_type == MediaTypeFilter.all) {
                  return;
                }
                setState(() => _type = MediaTypeFilter.all);
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-type-images'),
              label: context.tr('Фото'),
              selected: _type == MediaTypeFilter.images,
              onTap: () {
                if (_type == MediaTypeFilter.images) {
                  return;
                }
                setState(() => _type = MediaTypeFilter.images);
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-type-videos'),
              label: context.tr('Видео'),
              selected: _type == MediaTypeFilter.videos,
              onTap: () {
                if (_type == MediaTypeFilter.videos) {
                  return;
                }
                setState(() => _type = MediaTypeFilter.videos);
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-type-audio'),
              label: context.tr('Аудио'),
              selected: _type == MediaTypeFilter.audio,
              onTap: () {
                if (_type == MediaTypeFilter.audio) {
                  return;
                }
                setState(() => _type = MediaTypeFilter.audio);
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-type-documents'),
              label: context.tr('Документы'),
              selected: _type == MediaTypeFilter.documents,
              onTap: () {
                if (_type == MediaTypeFilter.documents) {
                  return;
                }
                setState(() => _type = MediaTypeFilter.documents);
                unawaited(_reload());
              },
            ),
            FilterChip(
              key: const Key('v2-offline-trashed'),
              avatar: const Icon(Icons.delete_outline_rounded, size: 17),
              label: const Text('Корзина'),
              selected: _includeTrashed,
              onSelected: (value) {
                setState(() => _includeTrashed = value);
                unawaited(_reload());
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[
            chip(
              key: const Key('v2-offline-tier-all'),
              label: context.tr('Все уровни'),
              selected: _tierFilter == 'all',
              onTap: () {
                if (_tierFilter == 'all') {
                  return;
                }
                setState(() => _tierFilter = 'all');
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-tier-pinned'),
              label: context.tr('Pinned (Tier 0)'),
              selected: _tierFilter == 'pinned',
              onTap: () {
                if (_tierFilter == 'pinned') {
                  return;
                }
                setState(() => _tierFilter = 'pinned');
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-tier-hot'),
              label: context.tr('Hot (Tier 1)'),
              selected: _tierFilter == 'hot',
              onTap: () {
                if (_tierFilter == 'hot') {
                  return;
                }
                setState(() => _tierFilter = 'hot');
                unawaited(_reload());
              },
            ),
            chip(
              key: const Key('v2-offline-tier-cold'),
              label: context.tr('Cold (Tier 2)'),
              selected: _tierFilter == 'cold',
              onTap: () {
                if (_tierFilter == 'cold') {
                  return;
                }
                setState(() => _tierFilter = 'cold');
                unawaited(_reload());
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAndroidCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final summary = _scanSummary;
    return V2SectionCard(
      icon: Icons.android_rounded,
      title: 'Коллектор Android MediaStore',
      subtitle: 'Ручной скан Images/Video с BLAKE3-дедупликацией и курсором',
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.tonalIcon(
              key: const Key('v2-offline-scan'),
              onPressed: _scanBusy ? null : () => unawaited(_runAndroidScan()),
              icon: _scanBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded, size: 18),
              label: const Text('Сканировать медиа'),
            ),
          ],
        ),
        if (_scanError != null) ...<Widget>[
          const SizedBox(height: 8),
          V2ErrorBanner(message: _scanError!),
        ],
        if (summary != null) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(
                label:
                    '${context.tr('Просканировано')}: ${summary.totalScanned}',
                icon: Icons.search_rounded,
              ),
              V2Pill(
                label:
                    '${context.tr('Импортировано')}: ${summary.totalImported}',
                icon: Icons.download_done_rounded,
                color: scheme.primary,
              ),
              V2Pill(
                label: '${context.tr('Дубликаты')}: ${summary.totalDuplicates}',
                icon: Icons.copy_all_rounded,
              ),
              if (summary.totalErrors > 0)
                V2Pill(
                  label: '${context.tr('Ошибки')}: ${summary.totalErrors}',
                  icon: Icons.error_outline_rounded,
                  color: scheme.error,
                ),
            ],
          ),
          if (summary.waitingForPermission) ...<Widget>[
            const SizedBox(height: 6),
            const V2InfoBanner(
              message:
                  'Нет разрешения на доступ к медиа. Выдайте разрешение в '
                  'системном диалоге и повторите сканирование.',
              icon: Icons.lock_outline_rounded,
            ),
          ] else if (summary.partialAccess) ...<Widget>[
            const SizedBox(height: 6),
            const V2InfoBanner(
              message:
                  'Частичный доступ (READ_MEDIA_VISUAL_USER_SELECTED): '
                  'видны только выбранные пользователем фото и видео.',
              icon: Icons.visibility_outlined,
            ),
          ],
          for (final report in summary.reports)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${report.collection.wireName}: '
                '${report.itemsScanned} ${context.tr('просмотрено')}, '
                '${report.imported} ${context.tr('импортировано')}'
                '${report.errors.isEmpty ? '' : ' · ${context.tr('Ошибки')}: ${report.errors.take(2).join('; ')}'}',
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildAssetTile(BuildContext context, MediaAsset asset) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tier = asset.tierLevel;
    final tierLabel = tier == TieredStorageManager.tierPinned
        ? context.tr('Pinned')
        : (tier == TieredStorageManager.tierHot
              ? context.tr('Hot')
              : context.tr('Cold'));
    final tierColor = tier == TieredStorageManager.tierPinned
        ? scheme.primary
        : (tier == TieredStorageManager.tierHot
              ? scheme.tertiary
              : scheme.secondary);
    final previewPath = asset.previewPath?.trim() ?? '';
    final preview = previewPath.isNotEmpty
        ? ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(
              File(previewPath),
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _previewPlaceholder(asset, scheme),
            ),
          )
        : _previewPlaceholder(asset, scheme);
    return V2SectionCard(
      key: ValueKey<String>('v2-offline-asset-${asset.id}'),
      padding: const EdgeInsets.all(10),
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            preview,
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _fileName(asset.relativePath),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${asset.mimeType} · ${v2FormatBytes(asset.sizeBytes)} · '
                    '${v2FormatDateTime(DateTime.fromMillisecondsSinceEpoch(asset.createdAtMs))}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: <Widget>[
                      V2Pill(
                        label: '$tierLabel (Tier $tier)',
                        icon: tier == TieredStorageManager.tierPinned
                            ? Icons.push_pin_rounded
                            : (tier == TieredStorageManager.tierHot
                                  ? Icons.local_fire_department_outlined
                                  : Icons.ac_unit_rounded),
                        color: tierColor,
                      ),
                      if (asset.isTrashed)
                        V2Pill(
                          label: context.tr('В корзине'),
                          icon: Icons.delete_outline_rounded,
                          color: scheme.error,
                        ),
                      if (asset.syncedLocalPc)
                        V2Pill(
                          label: context.tr('Копия на ПК'),
                          icon: Icons.computer_rounded,
                        ),
                      if (asset.syncedTg)
                        V2Pill(label: 'Telegram', icon: Icons.send_rounded),
                      if (asset.syncedVerified)
                        V2Pill(
                          label: context.tr('Проверено'),
                          icon: Icons.verified_outlined,
                        ),
                      if (asset.privacyOverride != null &&
                          asset.privacyOverride!.isNotEmpty)
                        V2Pill(
                          label: asset.privacyOverride!,
                          icon: Icons.shield_outlined,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: <Widget>[
            if (!asset.isTrashed)
              TextButton.icon(
                key: Key('v2-offline-pin-${asset.id}'),
                onPressed: () => unawaited(_togglePin(asset)),
                icon: Icon(
                  asset.isPinned
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  size: 17,
                ),
                label: Text(
                  asset.isPinned
                      ? context.tr('Открепить')
                      : context.tr('Закрепить'),
                ),
              ),
            if (asset.isTrashed)
              TextButton.icon(
                key: Key('v2-offline-restore-${asset.id}'),
                onPressed: () => unawaited(_restore(asset)),
                icon: const Icon(Icons.restore_rounded, size: 17),
                label: const Text('Восстановить'),
              )
            else
              TextButton.icon(
                key: Key('v2-offline-trash-${asset.id}'),
                onPressed: () => unawaited(_softDelete(asset)),
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: const Text('В корзину'),
                style: TextButton.styleFrom(foregroundColor: scheme.error),
              ),
          ],
        ),
      ],
    );
  }

  Widget _previewPlaceholder(MediaAsset asset, ColorScheme scheme) {
    final mime = asset.mimeType.toLowerCase();
    final icon = mime.startsWith('video/')
        ? Icons.videocam_outlined
        : (mime.startsWith('audio/')
              ? Icons.audiotrack_rounded
              : (mime.startsWith('image/')
                    ? Icons.image_outlined
                    : Icons.insert_drive_file_outlined));
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: scheme.onSurfaceVariant),
    );
  }

  String _fileName(String relativePath) {
    final normalized = relativePath.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    final name = index >= 0 ? normalized.substring(index + 1) : normalized;
    return name.isEmpty ? relativePath : name;
  }
}
