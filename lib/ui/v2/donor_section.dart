/// Раздел «Доноры» LAN Sync v2.0: умные альбомы, инсайты медиатеки,
/// здоровье устройств, шаблоны промптов, быстрые действия и матрица доноров.
///
/// Все данные берутся из [DonorFeatureService] поверх реальных таблиц
/// (`media_assets`, `paired_devices`, `transfer_history`, `sync_logs`).
/// Секреты и ключи устройств не отображаются.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../v2/donors/donor_feature_service.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class DonorSection extends StatefulWidget {
  const DonorSection({
    super.key,
    required this.services,
    required this.onOpenGallery,
    required this.onOpenAssistant,
    required this.onOpenAiModels,
    required this.onOpenSystem,
    required this.onOpenProModules,
  });

  final V2Services services;

  /// Переход в Offline-галерею; [album] не null — с фильтром по альбому.
  final ValueChanged<SmartAlbum?> onOpenGallery;

  /// Переход в AI-помощник; [template] не null — с подставленным промптом.
  final ValueChanged<PromptTemplate?> onOpenAssistant;

  /// Переход в AI-центр на вкладку локальных моделей.
  final VoidCallback onOpenAiModels;

  /// Переход в раздел «Система».
  final VoidCallback onOpenSystem;

  /// Переход в раздел «Экосистема ПРО».
  final VoidCallback onOpenProModules;

  @override
  State<DonorSection> createState() => _DonorSectionState();
}

class _DonorSectionState extends State<DonorSection> {
  final TextEditingController _matrixController = TextEditingController();
  final GlobalKey _deviceHealthKey = GlobalKey();

  bool _loading = true;
  String? _error;
  List<SmartAlbum> _albums = const <SmartAlbum>[];
  MediaInsights? _insights;
  DeviceHealthSummary? _devices;

  late List<PromptTemplate> _templates;
  late List<DonorHint> _hints;
  late List<DonorQuickAction> _actions;
  late List<DonorMatrixEntry> _matrix;

  String _matrixQuery = '';
  DonorImplementationStatus? _matrixFilter;
  bool _copyingReport = false;

  DonorFeatureService get _donors => widget.services.donors;

  @override
  void initState() {
    super.initState();
    _loadStaticLists();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant DonorSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.services != widget.services) {
      _loadStaticLists();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _matrixController.dispose();
    super.dispose();
  }

  void _loadStaticLists() {
    _templates = _donors.promptTemplates();
    _hints = _donors.nearbyShareHints();
    _actions = _donors.quickActions();
    _matrix = _donors.donorMatrix();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait<Object>(<Future<Object>>[
        _donors.smartAlbums(limit: 24),
        _donors.mediaInsights(),
        _donors.deviceHealth(),
      ]);
      if (!mounted) {
        return;
      }
      setState(() {
        _albums = results[0] as List<SmartAlbum>;
        _insights = results[1] as MediaInsights;
        _devices = results[2] as DeviceHealthSummary;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = v2ErrorText(error);
      });
    }
  }

  Future<void> _scrollToDeviceHealth() async {
    final target = _deviceHealthKey.currentContext;
    if (target == null) {
      return;
    }
    await Scrollable.ensureVisible(
      target,
      duration: v2ReduceMotion(context)
          ? Duration.zero
          : V2Style.of(context).motionMedium,
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  Future<void> _copyInsightsReport() async {
    final insights = _insights;
    if (insights == null || _copyingReport) {
      return;
    }
    setState(() => _copyingReport = true);
    final text = StringBuffer()
      ..writeln('LAN Sync — медиатека')
      ..writeln('Всего ассетов: ${insights.totalAssets}')
      ..writeln('Активных: ${insights.activeAssets}')
      ..writeln('В корзине: ${insights.trashedAssets}')
      ..writeln('Объём: ${v2FormatBytes(insights.totalBytes)}')
      ..writeln('Фото: ${insights.photos}, видео: ${insights.videos}')
      ..writeln(
        'Документы: ${insights.documents}, скриншоты: ${insights.screenshots}',
      )
      ..writeln('Синхронизировано: ${insights.syncedAny}')
      ..writeln('Ожидают синхронизации: ${insights.pendingSync}')
      ..writeln('Здоровье медиатеки: ${insights.health.score}/100');
    try {
      await Clipboard.setData(ClipboardData(text: text.toString()));
      if (mounted) {
        v2Snack(context, 'Сводка медиатеки скопирована');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось скопировать')}: ${v2ErrorText(error)}',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _copyingReport = false);
      }
    }
  }

  void _runQuickAction(String id) {
    switch (id) {
      case 'open_gallery':
        widget.onOpenGallery(null);
      case 'ask_ai':
        widget.onOpenAssistant(null);
      case 'check_local_ai':
        widget.onOpenAiModels();
      case 'open_device_health':
        unawaited(_scrollToDeviceHealth());
      case 'copy_media_report':
        unawaited(_copyInsightsReport());
      case 'open_system':
        widget.onOpenSystem();
      default:
        break;
    }
  }

  void _runHintAction(String actionId) {
    switch (actionId) {
      case 'open_gallery':
        widget.onOpenGallery(null);
      case 'open_pro_clipboard':
        widget.onOpenProModules();
      case 'open_device_health':
        unawaited(_scrollToDeviceHealth());
      default:
        _runQuickAction(actionId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      key: const Key('v2-donors-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          V2HeroCard(
            icon: Icons.handshake_outlined,
            title: 'Доноры и возможности',
            subtitle:
                'Идеи открытых проектов, встроенные в реальные данные LAN Sync: '
                'альбомы, инсайты, здоровье устройств, промпты и матрица.',
            pills: <Widget>[
              V2Pill(
                label: '${context.tr('Доноров в матрице')}: ${_matrix.length}',
                icon: Icons.grid_view_rounded,
              ),
              V2Pill(
                label:
                    '${context.tr('Шаблонов промптов')}: ${_templates.length}',
                icon: Icons.auto_awesome_rounded,
              ),
            ],
            trailing: IconButton(
              key: const Key('v2-donor-refresh'),
              tooltip: context.tr('Обновить'),
              onPressed: _loading ? null : () => unawaited(_load()),
              icon: _loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
          ),
          const SizedBox(height: 12),
          if (_error != null) ...<Widget>[
            V2ErrorBanner(message: _error!, onRetry: () => unawaited(_load())),
            const SizedBox(height: 10),
          ],
          if (_loading && _insights == null && _albums.isEmpty)
            const V2LoadingState(label: 'Загрузка данных доноров…')
          else ...<Widget>[
            _buildQuickActions(context),
            const SizedBox(height: 12),
            _buildHints(context),
            const SizedBox(height: 12),
            _buildSmartAlbums(context),
            const SizedBox(height: 12),
            _buildInsights(context, scheme),
            const SizedBox(height: 12),
            _buildDeviceHealth(context, scheme),
            const SizedBox(height: 12),
            _buildTemplates(context),
            const SizedBox(height: 12),
            _buildMatrix(context, scheme),
          ],
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Быстрые действия и подсказки
  // -------------------------------------------------------------------------

  Widget _buildQuickActions(BuildContext context) {
    return V2SectionCard(
      icon: Icons.bolt_rounded,
      title: 'Быстрые действия',
      subtitle: 'Реальные переходы, диалоги и копирование — без заглушек',
      children: <Widget>[
        V2TileGrid(
          minTileWidth: 190,
          maxColumns: 3,
          children: <Widget>[
            for (final action in _actions)
              V2ActionTile(
                key: Key('v2-donor-action-${action.id}'),
                icon: _quickActionIcon(action.iconKey),
                title: context.tr(action.titleKey),
                subtitle: context.tr(action.descriptionKey),
                onTap: () => _runQuickAction(action.id),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildHints(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return V2SectionCard(
      icon: Icons.near_me_outlined,
      title: 'Подсказки Nearby',
      subtitle: 'LocalSend и KDE Connect: быстрый обмен рядом с устройством',
      children: <Widget>[
        V2TileGrid(
          minTileWidth: 200,
          maxColumns: 3,
          children: <Widget>[
            for (final hint in _hints)
              V2ActionTile(
                key: Key('v2-donor-hint-${hint.id}'),
                icon: Icons.wifi_tethering_rounded,
                color: scheme.tertiary,
                title: context.tr(hint.titleKey),
                subtitle: '${context.tr(hint.descriptionKey)} · ${hint.donor}',
                onTap: () => _runHintAction(hint.actionId),
              ),
          ],
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Умные альбомы
  // -------------------------------------------------------------------------

  Widget _buildSmartAlbums(BuildContext context) {
    return V2SectionCard(
      key: const Key('v2-donor-albums'),
      icon: Icons.photo_library_outlined,
      title: 'Умные альбомы',
      subtitle:
          'Immich-подобная группировка по годам, месяцам, типам и статусу',
      trailing: V2Pill(
        label: '${_albums.length}',
        icon: Icons.collections_outlined,
      ),
      children: <Widget>[
        if (_albums.isEmpty)
          const V2EmptyState(
            icon: Icons.photo_library_outlined,
            title: 'Умных альбомов пока нет',
            subtitle:
                'Добавьте фото, видео или документы в офлайн-медиатеку — '
                'альбомы появятся автоматически.',
          )
        else
          V2TileGrid(
            minTileWidth: 170,
            maxColumns: 3,
            children: <Widget>[
              for (final album in _albums) _buildAlbumTile(context, album),
            ],
          ),
      ],
    );
  }

  Widget _buildAlbumTile(BuildContext context, SmartAlbum album) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final title = _albumTitle(context, album);
    final preview = album.coverPreviewPath?.trim() ?? '';
    final hasPreview = preview.isNotEmpty && File(preview).existsSync();
    final cover = Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(style.controlRadius - 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: hasPreview
          ? Image.file(
              File(preview),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  Icon(_albumIcon(album.kind), color: scheme.primary),
            )
          : Icon(_albumIcon(album.kind), color: scheme.primary, size: 22),
    );
    return Container(
      key: ValueKey<String>('v2-donor-album-${album.id}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(style.controlRadius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.32),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              cover,
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${context.tr('Ассетов')}: ${album.count} · '
                      '${v2FormatBytes(album.totalBytes)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextButton(
            key: Key('v2-donor-album-open-${album.id}'),
            onPressed: () => widget.onOpenGallery(album),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              minimumSize: const Size(0, 40),
            ),
            child: const Text('Открыть в галерее', textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }

  String _albumTitle(BuildContext context, SmartAlbum album) {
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

  IconData _albumIcon(SmartAlbumKind kind) {
    switch (kind) {
      case SmartAlbumKind.year:
        return Icons.calendar_today_outlined;
      case SmartAlbumKind.month:
        return Icons.date_range_outlined;
      case SmartAlbumKind.photos:
        return Icons.image_outlined;
      case SmartAlbumKind.videos:
        return Icons.videocam_outlined;
      case SmartAlbumKind.screenshots:
        return Icons.screenshot_outlined;
      case SmartAlbumKind.documents:
        return Icons.description_outlined;
      case SmartAlbumKind.audio:
        return Icons.audiotrack_rounded;
      case SmartAlbumKind.pinned:
        return Icons.push_pin_outlined;
      case SmartAlbumKind.geotagged:
        return Icons.location_on_outlined;
      case SmartAlbumKind.synced:
        return Icons.cloud_done_outlined;
      case SmartAlbumKind.pending:
        return Icons.cloud_upload_outlined;
    }
  }

  // -------------------------------------------------------------------------
  // Инсайты медиатеки
  // -------------------------------------------------------------------------

  Widget _buildInsights(BuildContext context, ColorScheme scheme) {
    final insights = _insights;
    if (insights == null) {
      return const SizedBox.shrink();
    }
    final health = insights.health;
    final healthColor = switch (health.level) {
      MediaHealthLevel.healthy => scheme.primary,
      MediaHealthLevel.warning => scheme.tertiary,
      MediaHealthLevel.critical => scheme.error,
    };
    final healthIcon = switch (health.level) {
      MediaHealthLevel.healthy => Icons.verified_outlined,
      MediaHealthLevel.warning => Icons.warning_amber_rounded,
      MediaHealthLevel.critical => Icons.error_outline_rounded,
    };
    return V2SectionCard(
      key: const Key('v2-donor-insights'),
      icon: Icons.insights_rounded,
      title: 'Инсайты медиатеки',
      subtitle: 'Syncthing/Immich-style статистика и здоровье офлайн-кэша',
      trailing: V2Pill(
        label: '${health.score}/100',
        icon: healthIcon,
        color: healthColor,
      ),
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: _healthLevelLabel(context, health.level),
              icon: healthIcon,
              color: healthColor,
            ),
            for (final issue in health.issues)
              V2Pill(
                label: _healthIssueLabel(context, issue),
                icon: Icons.report_problem_outlined,
                color: issue.level == MediaHealthLevel.critical
                    ? scheme.error
                    : scheme.tertiary,
              ),
          ],
        ),
        const SizedBox(height: 10),
        V2TileGrid(
          minTileWidth: 130,
          maxColumns: 4,
          children: <Widget>[
            V2MetricTile(
              icon: Icons.collections_outlined,
              label: context.tr('Всего ассетов'),
              value: '${insights.totalAssets}',
              caption: '${context.tr('Активных')}: ${insights.activeAssets}',
            ),
            V2MetricTile(
              icon: Icons.delete_outline_rounded,
              label: context.tr('В корзине'),
              value: '${insights.trashedAssets}',
              caption: v2FormatBytes(insights.trashedBytes),
              color: insights.trashedAssets > 0
                  ? scheme.tertiary
                  : scheme.primary,
            ),
            V2MetricTile(
              icon: Icons.sd_storage_outlined,
              label: context.tr('Объём медиатеки'),
              value: v2FormatBytes(insights.totalBytes),
              caption:
                  '${context.tr('Активно')}: ${v2FormatBytes(insights.activeBytes)}',
            ),
            V2MetricTile(
              icon: Icons.push_pin_outlined,
              label: context.tr('Pinned (Tier 0)'),
              value: '${insights.pinnedAssets}',
              caption:
                  'Tier 0: ${insights.tierCounts[0] ?? 0} · '
                  'Tier 1: ${insights.tierCounts[1] ?? 0} · '
                  'Tier 2: ${insights.tierCounts[2] ?? 0}',
            ),
            V2MetricTile(
              icon: Icons.image_outlined,
              label: context.tr('Фото'),
              value: '${insights.photos}',
            ),
            V2MetricTile(
              icon: Icons.videocam_outlined,
              label: context.tr('Видео'),
              value: '${insights.videos}',
            ),
            V2MetricTile(
              icon: Icons.screenshot_outlined,
              label: context.tr('Скриншоты'),
              value: '${insights.screenshots}',
            ),
            V2MetricTile(
              icon: Icons.description_outlined,
              label: context.tr('Документы'),
              value: '${insights.documents}',
            ),
            V2MetricTile(
              icon: Icons.audiotrack_rounded,
              label: context.tr('Аудио'),
              value: '${insights.audio}',
            ),
            V2MetricTile(
              icon: Icons.cloud_done_outlined,
              label: context.tr('Синхронизировано'),
              value: '${insights.syncedAny}',
              caption:
                  '${context.tr('Проверено')}: ${insights.syncedVerified} · '
                  '${context.tr('ПК')}: ${insights.syncedLocalPc}',
            ),
            V2MetricTile(
              icon: Icons.cloud_upload_outlined,
              label: context.tr('Ожидают синхронизации'),
              value: '${insights.pendingSync}',
              color: insights.pendingSync > 0
                  ? scheme.tertiary
                  : scheme.primary,
            ),
            V2MetricTile(
              icon: Icons.send_rounded,
              label: 'Telegram',
              value: '${insights.syncedTelegram}',
              caption: '${context.tr('С геолокацией')}: ${insights.geotagged}',
            ),
          ],
        ),
      ],
    );
  }

  String _healthLevelLabel(BuildContext context, MediaHealthLevel level) {
    switch (level) {
      case MediaHealthLevel.healthy:
        return context.tr('Здоровье в норме');
      case MediaHealthLevel.warning:
        return context.tr('Требует внимания');
      case MediaHealthLevel.critical:
        return context.tr('Критическое состояние');
    }
  }

  String _healthIssueLabel(BuildContext context, MediaHealthIssue issue) {
    switch (issue.code) {
      case 'trash_not_empty':
        return '${context.tr('Файлы в корзине')}: ${issue.count}';
      case 'pending_sync':
        return '${context.tr('Ожидают синхронизации')}: ${issue.count}';
      case 'no_backup_copy':
        return '${context.tr('Нет резервной копии')}: ${issue.count}';
      case 'verified_missing':
        return '${context.tr('Нет проверенной копии')}: ${issue.count}';
      case 'all_trashed':
        return '${context.tr('Все файлы в корзине')}: ${issue.count}';
      default:
        return '${context.tr('Замечание')}: ${issue.code}';
    }
  }

  // -------------------------------------------------------------------------
  // Здоровье устройств
  // -------------------------------------------------------------------------

  Widget _buildDeviceHealth(BuildContext context, ColorScheme scheme) {
    final summary = _devices;
    if (summary == null) {
      return const SizedBox.shrink();
    }
    final levelColor = switch (summary.level) {
      DeviceHealthLevel.good => scheme.primary,
      DeviceHealthLevel.warning => scheme.tertiary,
      DeviceHealthLevel.critical => scheme.error,
    };
    return V2SectionCard(
      key: _deviceHealthKey,
      icon: Icons.devices_rounded,
      title: 'Здоровье устройств',
      subtitle:
          'Сопряжённые устройства, передачи и журнал синхронизации без '
          'ключей и адресов',
      trailing: V2Pill(
        label: '${summary.score}/100',
        icon: Icons.health_and_safety_outlined,
        color: levelColor,
      ),
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label:
                  '${context.tr('Онлайн')}: ${summary.onlineDevices}/'
                  '${summary.totalDevices}',
              icon: Icons.wifi_rounded,
              color: summary.onlineDevices > 0
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
            V2Pill(
              label:
                  '${context.tr('Активные передачи')}: ${summary.activeTransfers}',
              icon: Icons.swap_horiz_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Ошибки передач')}: ${summary.failedTransfers}',
              icon: Icons.error_outline_rounded,
              color: summary.failedTransfers > 0
                  ? scheme.error
                  : scheme.primary,
            ),
            V2Pill(
              label:
                  '${context.tr('Ошибки журнала')}: ${summary.recentSyncErrors}',
              icon: Icons.receipt_long_outlined,
              color: summary.recentSyncErrors > 0
                  ? scheme.tertiary
                  : scheme.primary,
            ),
            if (summary.revokedDevices > 0)
              V2Pill(
                label: '${context.tr('Отозвано')}: ${summary.revokedDevices}',
                icon: Icons.link_off_rounded,
                color: scheme.error,
              ),
            V2Pill(
              label:
                  '${context.tr('Последний журнал')}: '
                  '${v2FormatDateTime(summary.lastLogAt)}',
              icon: Icons.schedule_rounded,
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (summary.devices.isEmpty)
          const V2EmptyState(
            icon: Icons.devices_other_outlined,
            title: 'Устройства не сопряжены',
            subtitle:
                'Сопрягите телефон или ПК — здесь появится онлайн, последняя '
                'синхронизация, очередь и ошибки передач.',
          )
        else
          for (final device in summary.devices)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildDeviceCard(context, device),
            ),
      ],
    );
  }

  Widget _buildDeviceCard(BuildContext context, DeviceHealthInfo device) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final statusColor = switch (device.status) {
      DeviceHealthStatus.online => scheme.primary,
      DeviceHealthStatus.offline => scheme.onSurfaceVariant,
      DeviceHealthStatus.attention => scheme.tertiary,
      DeviceHealthStatus.revoked => scheme.error,
    };
    final statusIcon = switch (device.status) {
      DeviceHealthStatus.online => Icons.wifi_rounded,
      DeviceHealthStatus.offline => Icons.wifi_off_rounded,
      DeviceHealthStatus.attention => Icons.warning_amber_rounded,
      DeviceHealthStatus.revoked => Icons.link_off_rounded,
    };
    return Container(
      key: ValueKey<String>('v2-donor-device-${device.id}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.30),
        borderRadius: BorderRadius.circular(style.controlRadius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.32),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                device.name,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              V2Pill(
                label: _deviceStatusLabel(context, device.status),
                icon: statusIcon,
                color: statusColor,
              ),
              V2Pill(
                label: _roleLabel(context, device.role),
                icon: device.trusted
                    ? Icons.verified_user_outlined
                    : Icons.person_outline_rounded,
                color: device.trusted ? scheme.primary : scheme.tertiary,
              ),
              if (device.groupLabel.trim().isNotEmpty)
                V2Pill(
                  label: device.groupLabel.trim(),
                  icon: Icons.folder_shared_outlined,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${device.platform.isEmpty ? context.tr('Платформа не указана') : device.platform} · '
            '${context.tr('Маршрут')}: ${device.lastRoute.trim().isEmpty ? '—' : device.lastRoute} · '
            '${context.tr('Политика сети')}: ${device.networkPolicy}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${context.tr('Последняя активность')}: ${v2FormatDateTime(device.lastSeenAt)} · '
            '${context.tr('Последняя синхронизация')}: ${v2FormatDateTime(device.lastSyncAt)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(
                label:
                    '${context.tr('Активные передачи')}: ${device.activeTransfers}',
                icon: Icons.swap_horiz_rounded,
              ),
              V2Pill(
                label: '${context.tr('Ошибки')}: ${device.failedTransfers}',
                icon: Icons.error_outline_rounded,
                color: device.failedTransfers > 0
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
              V2Pill(
                label:
                    '${context.tr('Завершено')}: ${device.completedTransfers}',
                icon: Icons.task_alt_rounded,
              ),
              V2Pill(
                label: '${context.tr('Здоровье')}: ${device.healthScore}/100',
                icon: Icons.health_and_safety_outlined,
                color: statusColor,
              ),
              for (final issue in device.issues)
                V2Pill(
                  label: _deviceIssueLabel(context, issue),
                  icon: Icons.info_outline_rounded,
                  color: issue == 'revoked' || issue == 'transfer_failures'
                      ? scheme.error
                      : scheme.tertiary,
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _deviceStatusLabel(BuildContext context, DeviceHealthStatus status) {
    switch (status) {
      case DeviceHealthStatus.online:
        return context.tr('Онлайн');
      case DeviceHealthStatus.offline:
        return context.tr('Офлайн');
      case DeviceHealthStatus.attention:
        return context.tr('Требует внимания');
      case DeviceHealthStatus.revoked:
        return context.tr('Отозвано');
    }
  }

  String _roleLabel(BuildContext context, String role) {
    switch (role) {
      case 'owner':
        return context.tr('Владелец');
      case 'trusted':
        return context.tr('Доверенное');
      case 'guest':
        return context.tr('Гость');
      default:
        return role;
    }
  }

  String _deviceIssueLabel(BuildContext context, String issue) {
    switch (issue) {
      case 'revoked':
        return context.tr('Доступ отозван');
      case 'offline':
        return context.tr('Не в сети');
      case 'transfer_failures':
        return context.tr('Ошибки передач');
      case 'never_synced':
        return context.tr('Ещё не синхронизировалось');
      case 'sync_stale':
        return context.tr('Давно не синхронизировалось');
      case 'no_route':
        return context.tr('Маршрут не определён');
      default:
        return issue;
    }
  }

  // -------------------------------------------------------------------------
  // Шаблоны промптов
  // -------------------------------------------------------------------------

  Widget _buildTemplates(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    return V2SectionCard(
      key: const Key('v2-donor-templates'),
      icon: Icons.auto_awesome_rounded,
      title: 'Шаблоны промптов',
      subtitle:
          'Open WebUI / LibreChat / Jan: безопасные заготовки для AI-помощника',
      children: <Widget>[
        for (final template in _templates)
          Container(
            key: ValueKey<String>('v2-donor-template-${template.id}'),
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.30),
              borderRadius: BorderRadius.circular(style.controlRadius),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.32),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      context.tr(template.titleKey),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    V2Pill(
                      label: template.source,
                      icon: Icons.lightbulb_outline_rounded,
                      color: scheme.tertiary,
                    ),
                    V2Pill(label: template.category, icon: Icons.sell_outlined),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  template.prompt,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    key: Key('v2-donor-template-use-${template.id}'),
                    onPressed: () => widget.onOpenAssistant(template),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('Использовать'),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Матрица доноров
  // -------------------------------------------------------------------------

  List<DonorMatrixEntry> get _filteredMatrix {
    final query = _matrixQuery.trim().toLowerCase();
    return _matrix
        .where((entry) {
          if (_matrixFilter != null && entry.status != _matrixFilter) {
            return false;
          }
          if (query.isEmpty) {
            return true;
          }
          return entry.donor.toLowerCase().contains(query) ||
              entry.featureKey.toLowerCase().contains(query) ||
              entry.files.toLowerCase().contains(query) ||
              entry.license.toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  Widget _buildMatrix(BuildContext context, ColorScheme scheme) {
    final filtered = _filteredMatrix;
    return V2SectionCard(
      key: const Key('v2-donor-matrix'),
      icon: Icons.grid_view_rounded,
      title: 'Матрица доноров',
      subtitle: 'Донор → фича/UX → файлы/сервисы → честный статус',
      trailing: V2Pill(
        label: '${filtered.length}/${_matrix.length}',
        icon: Icons.filter_alt_outlined,
      ),
      children: <Widget>[
        TextField(
          key: const Key('v2-donor-matrix-search'),
          controller: _matrixController,
          onChanged: (value) => setState(() => _matrixQuery = value),
          decoration: InputDecoration(
            labelText: context.tr('Поиск по донорам и фичам'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _matrixQuery.isEmpty
                ? null
                : IconButton(
                    key: const Key('v2-donor-matrix-clear'),
                    tooltip: context.tr('Очистить'),
                    onPressed: () {
                      _matrixController.clear();
                      setState(() => _matrixQuery = '');
                    },
                    icon: const Icon(Icons.close_rounded),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            ChoiceChip(
              key: const Key('v2-donor-filter-all'),
              label: Text(context.tr('Все')),
              selected: _matrixFilter == null,
              onSelected: (_) => setState(() => _matrixFilter = null),
            ),
            for (final status in DonorImplementationStatus.values)
              ChoiceChip(
                key: Key('v2-donor-filter-${status.wireName}'),
                label: Text(_donorStatusLabel(context, status)),
                selected: _matrixFilter == status,
                onSelected: (_) => setState(() => _matrixFilter = status),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (filtered.isEmpty)
          V2EmptyState(
            icon: Icons.search_off_rounded,
            title: 'Ничего не найдено',
            subtitle: 'Измените запрос или сбросьте фильтр статуса.',
            actionLabel: 'Сбросить фильтры',
            onAction: () {
              _matrixController.clear();
              setState(() {
                _matrixQuery = '';
                _matrixFilter = null;
              });
            },
          )
        else
          for (final entry in filtered)
            _buildMatrixEntry(context, entry, _matrix.indexOf(entry)),
      ],
    );
  }

  Widget _buildMatrixEntry(
    BuildContext context,
    DonorMatrixEntry entry,
    int index,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final tone = switch (entry.status) {
      DonorImplementationStatus.implemented => scheme.primary,
      DonorImplementationStatus.adapter => scheme.tertiary,
      DonorImplementationStatus.external => scheme.secondary,
    };
    final icon = switch (entry.status) {
      DonorImplementationStatus.implemented =>
        Icons.check_circle_outline_rounded,
      DonorImplementationStatus.adapter => Icons.tune_rounded,
      DonorImplementationStatus.external => Icons.open_in_new_rounded,
    };
    return Container(
      key: ValueKey<String>('v2-donor-matrix-$index'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(style.controlRadius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.32),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                entry.donor,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              V2Pill(
                label: _donorStatusLabel(context, entry.status),
                icon: icon,
                color: tone,
              ),
              V2Pill(label: entry.license, icon: Icons.balance_rounded),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            context.tr(entry.featureKey),
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.3),
          ),
          const SizedBox(height: 3),
          Text(
            entry.files,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontFamily: 'monospace',
            ),
          ),
          if (entry.noteKey != null &&
              entry.noteKey!.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              context.tr(entry.noteKey!),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _donorStatusLabel(
    BuildContext context,
    DonorImplementationStatus status,
  ) {
    switch (status) {
      case DonorImplementationStatus.implemented:
        return context.tr('Реализовано');
      case DonorImplementationStatus.adapter:
        return context.tr('Адаптер');
      case DonorImplementationStatus.external:
        return context.tr('Внешний слой');
    }
  }

  IconData _quickActionIcon(String iconKey) {
    switch (iconKey) {
      case 'gallery':
        return Icons.photo_library_outlined;
      case 'ai':
        return Icons.chat_bubble_outline_rounded;
      case 'radar':
        return Icons.radar_rounded;
      case 'devices':
        return Icons.devices_rounded;
      case 'copy':
        return Icons.copy_all_rounded;
      case 'system':
        return Icons.settings_suggest_outlined;
      default:
        return Icons.bolt_rounded;
    }
  }
}
