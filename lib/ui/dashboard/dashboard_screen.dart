/// Главный экран (Дашборд): статус, очередь, LAN Clipboard, лимиты и очистка телефона.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../sync/clipboard/lan_clipboard_service.dart';
import '../providers.dart';
import '../search/command_palette.dart';
import '../settings/diagnostics_dialog.dart';
import '../settings/trash_dialog.dart';
import '../settings/update_section.dart';
import '../ui_formatters.dart';
import 'cleanup_candidates_dialog.dart';
import 'device_control_dialog.dart';
import 'duplicates_dialog.dart';
import 'photo_backup_dialog.dart';
import 'quick_share_dialog.dart';
import 'remote_browser_dialog.dart';
import 'share_links_dialog.dart';
import 'transfer_center_dialog.dart';
import '../devices/devices_hub_dialog.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  final TextEditingController _clipboardController = TextEditingController();
  bool _autoReceive = true;
  CleanupPlan? _cleanupPlan;
  bool _cleanupBusy = false;
  String? _cleanupMessage;
  DuplicateReport? _duplicateReport;
  bool _duplicatesBusy = false;
  int _cleanupDays = 30;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadClipboardPrefs();
    });
  }

  @override
  void dispose() {
    _clipboardController.dispose();
    super.dispose();
  }

  Future<void> _loadClipboardPrefs() async {
    final services = ref.read(appServicesProvider);
    final auto = await services.clipboard.isAutoReceiveEnabled();
    if (mounted) {
      setState(() {
        _autoReceive = auto;
      });
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _togglePause() {
    final services = ref.read(appServicesProvider);
    services.engine.togglePause();
    if (services.isWindows) {
      unawaited(services.trayService.setPaused(services.engine.isPaused));
    }
  }

  Future<void> _syncNow() async {
    final services = ref.read(appServicesProvider);
    // Запуск без блокировки UI: прогресс и ошибки приходят через stateStream.
    unawaited(services.engine.syncAllPeers());
  }

  Future<void> _sendClipboardText() async {
    final text = _clipboardController.text;
    if (text.trim().isEmpty) {
      _snack('Введите текст или ссылку для отправки');
      return;
    }
    try {
      final services = ref.read(appServicesProvider);
      await services.clipboard.sendText(text);
      _clipboardController.clear();
      _snack(
        'Текст отправлен по E2EE-каналу. Буфер обмена очистится автоматически.',
      );
    } on ClipboardException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить текст: $error');
    }
  }

  Future<void> _sendSystemClipboard() async {
    try {
      final services = ref.read(appServicesProvider);
      final text = await services.clipboard.sendCurrentClipboard();
      _clipboardController.text = text;
      _snack('Содержимое буфера обмена отправлено на сопряжённое устройство.');
    } on ClipboardException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить буфер обмена: $error');
    }
  }

  Future<void> _pasteFromSystem() async {
    try {
      final services = ref.read(appServicesProvider);
      final text = await services.clipboard.readLocalClipboard();
      if (text == null || text.trim().isEmpty) {
        _snack('Буфер обмена пуст');
        return;
      }
      setState(() {
        _clipboardController.text = text;
      });
    } catch (error) {
      _snack('Не удалось прочитать буфер обмена: $error');
    }
  }

  Future<void> _toggleAutoReceive(bool value) async {
    setState(() {
      _autoReceive = value;
    });
    final services = ref.read(appServicesProvider);
    await services.clipboard.setAutoReceiveEnabled(value);
  }

  Future<void> _findDuplicates() async {
    if (_duplicatesBusy) {
      return;
    }
    setState(() {
      _duplicatesBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final report = await services.duplicateFinder.findDuplicates();
      if (!mounted) {
        return;
      }
      setState(() {
        _duplicateReport = report;
      });
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => DuplicatesDialog(report: report),
      );
    } catch (error) {
      _snack('Не удалось найти дубликаты: $error');
    } finally {
      if (mounted) {
        setState(() {
          _duplicatesBusy = false;
        });
      }
    }
  }

  Future<void> _calculateCleanup() async {
    if (_cleanupBusy) {
      return;
    }
    setState(() {
      _cleanupBusy = true;
      _cleanupMessage = null;
    });
    try {
      final services = ref.read(appServicesProvider);
      final plan = await services.cleaner.findCandidates(
        olderThanDays: _cleanupDays,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _cleanupPlan = plan;
        _cleanupMessage = plan.note;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _cleanupMessage = 'Ошибка расчёта: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _cleanupBusy = false;
        });
      }
    }
  }

  Future<void> _deleteConfirmed() async {
    final plan = _cleanupPlan;
    if (plan == null || plan.candidates.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_forever_outlined),
        title: const Text('Удалить файлы с телефона?'),
        content: Text(
          'Будет удалено файлов: ${plan.candidates.length} на ${formatBytes(plan.totalBytes)}.\n\n'
          'Удаляются только фото и видео старше ${plan.olderThanDays} дн., чья точная копия подтверждена на ПК сверкой SHA-256. '
          'Действие необратимо.',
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
    if (confirmed != true) {
      return;
    }
    setState(() {
      _cleanupBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final result = await services.cleaner.deleteConfirmed(plan);
      _snack(
        'Удалено файлов: ${result.deletedCount}, освобождено ${formatBytes(result.freedBytes)}'
        '${result.failedPaths.isEmpty ? '' : ', не удалось удалить: ${result.failedPaths.length}'}.',
      );
      if (mounted) {
        setState(() {
          _cleanupPlan = null;
          _cleanupMessage = null;
        });
      }
    } catch (error) {
      _snack('Ошибка удаления: $error');
    } finally {
      if (mounted) {
        setState(() {
          _cleanupBusy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final services = ref.read(appServicesProvider);
    final engineAsync = ref.watch(engineStateProvider);
    final snapshot = engineAsync.asData?.value ?? services.engine.snapshot;
    final settings = ref.watch(settingsProvider).asData?.value;
    // Перерисовка истории LAN Clipboard при каждом новом событии.
    ref.watch(clipboardEventsProvider);
    final history = services.clipboard.history;
    final transfers =
        ref.watch(transfersProvider).asData?.value ?? services.engine.transfers;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1100;
        if (!wide) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              const UpdateBanner(),
              _buildOverviewCard(context, theme, snapshot),
              _buildStatusCard(context, theme, snapshot),
              _buildTransfersCard(context, theme, transfers, snapshot),
              _buildLimitsCard(context, theme, settings, snapshot),
              _buildClipboardCard(context, theme, settings),
              _buildRemoteBrowserCard(context, theme),
              if (services.isAndroid)
                _buildCleanerCard(context, theme)
              else
                _buildDesktopCleanerHint(context, theme),
              _buildDuplicatesCard(context, theme),
              if (history.isNotEmpty)
                _buildClipboardHistoryCard(context, theme, history),
            ],
          );
        }
        // Двухпанельная раскладка для широких экранов: статус и передачи
        // слева, лимиты/буфер/проводник справа.
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const UpdateBanner(),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildOverviewCard(context, theme, snapshot),
                        _buildStatusCard(context, theme, snapshot),
                        _buildTransfersCard(
                          context,
                          theme,
                          transfers,
                          snapshot,
                        ),
                        _buildDuplicatesCard(context, theme),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildLimitsCard(context, theme, settings, snapshot),
                        _buildClipboardCard(context, theme, settings),
                        _buildRemoteBrowserCard(context, theme),
                        if (services.isAndroid)
                          _buildCleanerCard(context, theme)
                        else
                          _buildDesktopCleanerHint(context, theme),
                        if (history.isNotEmpty)
                          _buildClipboardHistoryCard(context, theme, history),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildOverviewCard(
    BuildContext context,
    ThemeData theme,
    SyncEngineSnapshot snapshot,
  ) {
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final indexEntries =
        ref.watch(indexEntriesProvider).asData?.value ??
        const <FileIndexEntry>[];
    final activeFiles = indexEntries
        .where(
          (row) =>
              row.syncState != SyncFileState.deleted.name &&
              row.syncState != SyncFileState.failed.name,
        )
        .toList(growable: false);
    final indexedBytes = activeFiles.fold<int>(0, (sum, row) => sum + row.size);
    final pairedCount =
        ref.watch(pairedDevicesProvider).asData?.value.length ?? 0;
    final vaultCount = ref.watch(vaultEntryCountProvider).asData?.value ?? 0;
    final lastBackup = ref.watch(backupLastAtProvider).asData?.value;
    final backupAgeDays = lastBackup == null
        ? null
        : DateTime.now().toUtc().difference(lastBackup).inDays;
    final backupText = lastBackup == null
        ? 'ещё не создавалась'
        : backupAgeDays! <= 0
        ? 'сегодня'
        : '$backupAgeDays дн. назад';
    final backupOk = lastBackup != null && backupAgeDays! <= 7;
    return Semantics(
      container: true,
      label:
          'Обзор LAN Sync: файлов ${activeFiles.length}, устройств $pairedCount, '
          'записей Vault $vaultCount, резервная копия $backupText',
      child: ExcludeSemantics(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: <Color>[
                            scheme.primary,
                            Color.lerp(scheme.primary, scheme.tertiary, 0.55) ??
                                scheme.tertiary,
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        Icons.sync_lock_rounded,
                        color: scheme.onPrimary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'LAN Sync',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                            ),
                          ),
                          Text(
                            '${services.deviceName} · локальная сеть, E2EE, без облака',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (snapshot.isBusy)
                      Chip(
                        avatar: const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        label: const Text('Синхронизация'),
                      )
                    else if (snapshot.paused)
                      Chip(
                        avatar: const Icon(
                          Icons.pause_circle_outline_rounded,
                          size: 16,
                        ),
                        label: const Text('Пауза'),
                      )
                    else
                      Chip(
                        avatar: Icon(
                          Icons.shield_outlined,
                          size: 16,
                          color: scheme.primary,
                        ),
                        label: const Text('Защищено'),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= 620 ? 4 : 2;
                    final width =
                        (constraints.maxWidth - (columns - 1) * 10) / columns;
                    return Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: <Widget>[
                        SizedBox(
                          width: width,
                          child: _OverviewMetric(
                            icon: Icons.folder_copy_outlined,
                            label: 'Файлов в индексе',
                            value: '${activeFiles.length}',
                            hint: formatBytes(indexedBytes),
                          ),
                        ),
                        SizedBox(
                          width: width,
                          child: _OverviewMetric(
                            icon: Icons.devices_other_rounded,
                            label: 'Устройств',
                            value: '$pairedCount',
                            hint: pairedCount == 0
                                ? 'ожидают сопряжения'
                                : 'доверенные',
                          ),
                        ),
                        SizedBox(
                          width: width,
                          child: _OverviewMetric(
                            icon: Icons.key_rounded,
                            label: 'Записей Vault',
                            value: '$vaultCount',
                            hint: vaultCount == 0
                                ? 'хранилище пусто'
                                : 'зашифровано',
                          ),
                        ),
                        SizedBox(
                          width: width,
                          child: _OverviewMetric(
                            icon: Icons.backup_outlined,
                            label: 'Резервная копия',
                            value: backupText,
                            hint: backupOk
                                ? '3-2-1 актуальна'
                                : 'нужен свежий бэкап',
                            emphasize: !backupOk && lastBackup != null,
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: () =>
                          unawaited(showCommandPalette(context, ref)),
                      icon: const Icon(Icons.search_rounded),
                      label: const Text('Поиск и действия · Ctrl+K'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const RemoteBrowserDialog(),
                      ),
                      icon: const Icon(Icons.folder_shared_outlined),
                      label: const Text('Удалённый проводник'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const TrashDialog(),
                      ),
                      icon: const Icon(Icons.history_rounded),
                      label: const Text('Машина времени'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const ShareLinksDialog(),
                      ),
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Ссылки для скачивания'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const DevicesHubDialog(),
                      ),
                      icon: const Icon(Icons.devices_rounded),
                      label: const Text('Мои устройства'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => PhotoBackupDialog(
                          service: ref.read(appServicesProvider).photoBackup,
                        ),
                      ),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Фото-бэкап'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => QuickShareDialog(
                          service: ref.read(appServicesProvider).quickShare,
                        ),
                      ),
                      icon: const Icon(Icons.send_rounded),
                      label: const Text('Быстрая отправка'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const DeviceControlDialog(),
                      ),
                      icon: const Icon(Icons.phonelink_ring_rounded),
                      label: const Text('Найти устройство'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const DiagnosticsDialog(),
                      ),
                      icon: const Icon(Icons.health_and_safety_outlined),
                      label: const Text('Диагностика'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          ref.read(selectedTabProvider.notifier).select(4),
                      icon: const Icon(Icons.tune_rounded),
                      label: const Text('Настройки'),
                    ),
                  ],
                ),
                if (services.isWindows) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    'Горячие клавиши: Ctrl+K — поиск · Ctrl+R — синхронизация · '
                    'Ctrl+P — пауза · Ctrl+L — блокировка',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard(
    BuildContext context,
    ThemeData theme,
    SyncEngineSnapshot snapshot,
  ) {
    final scheme = theme.colorScheme;
    final peerText = snapshot.peerName == null
        ? 'Сопряжённое устройство ещё не подключено'
        : '${snapshot.peerName}${snapshot.peerPlatform == null ? '' : ' (${snapshot.peerPlatform})'} · ${snapshot.peerIp ?? 'IP уточняется'}';
    final fraction = snapshot.totalBytes > 0
        ? snapshot.fraction
        : (snapshot.filesTotal > 0 ? snapshot.fraction : null);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  radius: 24,
                  backgroundColor: scheme.primaryContainer,
                  child: Icon(
                    snapshot.isBusy
                        ? Icons.sync_rounded
                        : snapshot.phase == EnginePhase.error
                        ? Icons.error_outline_rounded
                        : snapshot.paused
                        ? Icons.pause_circle_outline_rounded
                        : Icons.check_circle_outline_rounded,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Состояние синхронизации',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        snapshot.phase.label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (snapshot.lastSyncAt != null)
                  Text(
                    'Последняя: ${formatDateTime(snapshot.lastSyncAt)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Icon(
                  Icons.devices_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(peerText, style: theme.textTheme.bodyMedium),
                ),
              ],
            ),
            if (snapshot.lastError != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline_rounded,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        snapshot.lastError!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (snapshot.pauseReason != null &&
                snapshot.pauseReason != snapshot.lastError) ...<Widget>[
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Icon(
                    snapshot.phase == EnginePhase.waitingForCharge
                        ? Icons.battery_alert_rounded
                        : snapshot.phase == EnginePhase.lowDisk
                        ? Icons.sd_storage_rounded
                        : Icons.pause_circle_outline_rounded,
                    size: 18,
                    color: scheme.tertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      snapshot.pauseReason!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (snapshot.isBusy || snapshot.filesTotal > 0) ...<Widget>[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(value: fraction, minHeight: 10),
              ),
              const SizedBox(height: 10),
              if (snapshot.currentFile != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Текущий файл: ${snapshot.currentFile}'
                    '${snapshot.currentCategory == null ? '' : ' · ${snapshot.currentCategory!.label}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: <Widget>[
                  _StatItem(
                    icon: Icons.description_outlined,
                    text:
                        'Файлы: ${snapshot.filesTransferred}/${snapshot.filesTotal}',
                  ),
                  _StatItem(
                    icon: Icons.hourglass_bottom_rounded,
                    text: 'Осталось: ${snapshot.filesRemaining}',
                  ),
                  _StatItem(
                    icon: Icons.speed_rounded,
                    text:
                        'Скорость: ${formatSpeed(snapshot.speedBytesPerSecond)}',
                  ),
                  _StatItem(
                    icon: Icons.data_usage_rounded,
                    text:
                        'Объём: ${formatBytes(snapshot.bytesTransferred)} / ${formatBytes(snapshot.totalBytes)}',
                  ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: snapshot.isBusy ? null : _syncNow,
                  icon: Icon(
                    snapshot.isBusy
                        ? Icons.hourglass_top_rounded
                        : Icons.sync_rounded,
                  ),
                  label: Text(
                    snapshot.isBusy
                        ? 'Синхронизация…'
                        : 'Синхронизировать сейчас',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _togglePause,
                  icon: Icon(
                    snapshot.paused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                  ),
                  label: Text(snapshot.paused ? 'Возобновить' : 'Пауза'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTransfersCard(
    BuildContext context,
    ThemeData theme,
    List<TransferRecord> transfers,
    SyncEngineSnapshot snapshot,
  ) {
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final active = transfers
        .where((record) => record.status == TransferRecordStatus.active)
        .toList(growable: false);
    final failed = transfers
        .where((record) => record.status == TransferRecordStatus.failed)
        .toList(growable: false);
    final recent = transfers.take(3).toList(growable: false);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.swap_vert_circle_outlined, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Центр передач',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (active.isNotEmpty)
                  Chip(
                    avatar: const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    label: Text('Активных: ${active.length}'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (transfers.isEmpty)
              Text(
                'Пока нет передач. Здесь появится очередь файлов, скорость, история и ошибки с возможностью отмены и повтора.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              for (final record in recent) TransferRecordTile(record: record),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: <Widget>[
                if (snapshot.isBusy || active.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () =>
                        unawaited(services.engine.cancelCurrentSync()),
                    icon: const Icon(Icons.cancel_outlined),
                    label: const Text('Отменить синхронизацию'),
                  ),
                if (transfers.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) =>
                          TransferCenterDialog(records: transfers),
                    ),
                    icon: const Icon(Icons.list_alt_rounded),
                    label: Text('Открыть центр (${transfers.length})'),
                  ),
                if (snapshot.phase == EnginePhase.error || failed.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(services.engine.syncAllPeers()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Повторить'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLimitsCard(
    BuildContext context,
    ThemeData theme,
    AppSetting? settings,
    SyncEngineSnapshot snapshot,
  ) {
    final scheme = theme.colorScheme;
    final bandwidth = settings?.bandwidthLimitMbPerSec ?? 0;
    final battery = settings?.batteryThreshold ?? 20;
    final videoOnlyCharging = settings?.syncVideoOnlyWhileCharging ?? false;
    final diskMb = settings?.diskSpaceThresholdMb ?? 2048;
    final trashDays = settings?.trashRetentionDays ?? 14;
    final clipboardSeconds = settings?.clipboardAutoClearSeconds ?? 30;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Активные ограничения',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _LimitChip(
                  icon: Icons.speed_rounded,
                  label: bandwidth > 0
                      ? 'Лимит скорости: $bandwidth МБ/с'
                      : 'Скорость без лимита',
                  active: bandwidth > 0,
                ),
                _LimitChip(
                  icon: Icons.battery_charging_full_rounded,
                  label: 'Пауза при заряде < $battery%',
                  active: false,
                ),
                _LimitChip(
                  icon: Icons.videocam_outlined,
                  label: videoOnlyCharging
                      ? 'Видео только на зарядке'
                      : 'Видео в любой сети',
                  active: videoOnlyCharging,
                ),
                _LimitChip(
                  icon: Icons.sd_storage_outlined,
                  label:
                      'Порог диска: ${(diskMb / 1024).toStringAsFixed(diskMb % 1024 == 0 ? 0 : 1)} ГБ',
                  active: snapshot.phase == EnginePhase.lowDisk,
                ),
                _LimitChip(
                  icon: Icons.restore_from_trash_outlined,
                  label: 'Корзина .lansync_trash: $trashDays дн.',
                  active: false,
                ),
                _LimitChip(
                  icon: Icons.content_paste_off_outlined,
                  label: 'Автоочистка буфера: $clipboardSeconds с',
                  active: false,
                ),
              ],
            ),
            if (snapshot.limitNotice != null) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      snapshot.limitNotice!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildClipboardCard(
    BuildContext context,
    ThemeData theme,
    AppSetting? settings,
  ) {
    final scheme = theme.colorScheme;
    final seconds = settings?.clipboardAutoClearSeconds ?? 30;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.content_paste_go_rounded, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'LAN Clipboard — общий буфер',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Быстрая отправка скопированного текста или ссылок между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через $seconds с.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _clipboardController,
              minLines: 2,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: context.tr('Текст или ссылка'),
                prefixIcon: Icon(Icons.link_rounded),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: _sendClipboardText,
                  icon: const Icon(Icons.send_rounded),
                  label: const Text('Отправить текст'),
                ),
                OutlinedButton.icon(
                  onPressed: _sendSystemClipboard,
                  icon: const Icon(Icons.content_copy_rounded),
                  label: const Text('Отправить буфер'),
                ),
                TextButton.icon(
                  onPressed: _pasteFromSystem,
                  icon: const Icon(Icons.paste_rounded),
                  label: const Text('Вставить из буфера'),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Автоматически принимать входящий текст в буфер обмена',
              ),
              subtitle: Text(
                _autoReceive
                    ? 'Входящий текст сразу помещается в буфер и очищается через $seconds с.'
                    : 'Входящий текст сохраняется только в истории LAN Clipboard.',
                style: theme.textTheme.bodySmall,
              ),
              value: _autoReceive,
              onChanged: _toggleAutoReceive,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRemoteBrowserCard(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.folder_shared_outlined, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Удалённый проводник',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Просматривайте файлы на сопряжённом устройстве (фото, видео, документы) и скачивайте выбранные по требованию через E2EE-канал — без полной синхронизации. Докачка поддерживается.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) => const RemoteBrowserDialog(),
                    ),
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Открыть проводник устройства'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCleanerCard(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final plan = _cleanupPlan;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.cleaning_services_rounded, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Освободить место на телефоне',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Безопасная очистка: фото и видео старше выбранного срока удаляются только после подтверждения их наличия на ПК сверкой SHA-256 и только по явному подтверждению.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text('Старше:', style: theme.textTheme.bodySmall),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const <ButtonSegment<int>>[
                    ButtonSegment<int>(value: 30, label: Text('30 дней')),
                    ButtonSegment<int>(value: 60, label: Text('60 дней')),
                    ButtonSegment<int>(value: 90, label: Text('90 дней')),
                  ],
                  selected: <int>{_cleanupDays},
                  onSelectionChanged: (selection) {
                    setState(() {
                      _cleanupDays = selection.first;
                      _cleanupPlan = null;
                      _cleanupMessage = null;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: _cleanupBusy ? null : _calculateCleanup,
                  icon: Icon(
                    _cleanupBusy
                        ? Icons.hourglass_top_rounded
                        : Icons.calculate_outlined,
                  ),
                  label: Text(
                    _cleanupBusy
                        ? 'Проверка…'
                        : 'Рассчитать освобождаемое место (старше $_cleanupDays дн.)',
                  ),
                ),
                if (plan != null && plan.candidates.isNotEmpty) ...<Widget>[
                  OutlinedButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) =>
                          CleanupCandidatesDialog(plan: plan),
                    ),
                    icon: const Icon(Icons.list_alt_rounded),
                    label: Text('Список файлов (${plan.candidates.length})'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _cleanupBusy ? null : _deleteConfirmed,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text('Удалить (${plan.candidates.length})'),
                  ),
                ],
              ],
            ),
            if (plan != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Подтверждено на ПК: ${plan.candidates.length} файл(ов) старше ${plan.olderThanDays} дн. '
                      'Можно освободить: ${formatBytes(plan.totalBytes)}. '
                      'Не прошли сверку SHA-256: ${plan.skippedUnverified}.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    if (_cleanupMessage != null) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        _cleanupMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: plan.remoteChecked
                              ? scheme.onSurfaceVariant
                              : scheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ] else if (_cleanupMessage != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _cleanupMessage!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopCleanerHint(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.phone_android_rounded, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Освободить место на телефоне',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Функция выполняется на смартфоне Android: LAN Sync сверит SHA-256 фото и видео старше выбранного срока (30/60/90 дней) с копиями на ПК и удалит только подтверждённые файлы после явного подтверждения.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDuplicatesCard(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final report = _duplicateReport;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.filter_none_rounded, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Дубликаты файлов (SHA-256)',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Поиск одинаковых файлов в локальном индексе по контрольной сумме — без автоматического удаления. '
              'Помогает найти лишние копии фото, видео и документов и понять, сколько места они занимают.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _duplicatesBusy ? null : _findDuplicates,
                  icon: Icon(
                    _duplicatesBusy
                        ? Icons.hourglass_top_rounded
                        : Icons.search_rounded,
                  ),
                  label: Text(_duplicatesBusy ? 'Поиск…' : 'Найти дубликаты'),
                ),
                if (report != null)
                  Text(
                    report.isEmpty
                        ? 'Дубликатов не найдено'
                        : 'Групп: ${report.totalGroups} · лишних копий: ${report.totalDuplicateFiles} · ${formatBytes(report.reclaimableBytes)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (report != null && !report.isEmpty)
                  TextButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) =>
                          DuplicatesDialog(report: report),
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const Text('Открыть отчёт'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildClipboardHistoryCard(
    BuildContext context,
    ThemeData theme,
    List<ClipboardEvent> history,
  ) {
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'История LAN Clipboard',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            for (final event in history.take(8))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  event.outgoing
                      ? Icons.upload_rounded
                      : Icons.download_rounded,
                  color: event.outgoing ? scheme.primary : scheme.tertiary,
                ),
                title: Text(
                  _preview(event.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${event.outgoing ? 'Отправлено' : 'Получено от ${event.senderName ?? 'устройства'}'} · '
                  '${formatTime(event.receivedAt)} · автоочистка ${event.autoClearedAfterSeconds} с',
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _preview(String text) {
    final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= 60) {
      return singleLine;
    }
    return '${singleLine.substring(0, 60)}…';
  }
}

class _OverviewMetric extends StatelessWidget {
  const _OverviewMetric({
    required this.icon,
    required this.label,
    required this.value,
    required this.hint,
    this.emphasize = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String hint;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: scheme.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: emphasize ? scheme.error : scheme.onSurface,
                  ),
                ),
                Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  const _StatItem({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(text, style: theme.textTheme.bodySmall),
      ],
    );
  }
}

class _LimitChip extends StatelessWidget {
  const _LimitChip({
    required this.icon,
    required this.label,
    required this.active,
  });

  final IconData icon;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Chip(
      avatar: Icon(
        icon,
        size: 16,
        color: active ? scheme.onTertiaryContainer : scheme.onSurfaceVariant,
      ),
      label: Text(label),
      backgroundColor: active
          ? scheme.tertiaryContainer
          : scheme.surfaceContainerHighest,
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
    );
  }
}
