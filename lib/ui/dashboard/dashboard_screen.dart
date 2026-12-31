/// Главный экран (Дашборд): статус, очередь, LAN Clipboard, лимиты и очистка телефона.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../l10n_ui.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/updates/update_service.dart';
import '../../core/utils/clipboard_port.dart';
import '../../sync/clipboard/clipboard_snippet_store.dart';
import '../../sync/clipboard/lan_clipboard_service.dart';
import '../../sync/device/paired_devices_service.dart';
import '../providers.dart';
import '../search/command_palette.dart';
import '../theme.dart';
import '../media/media_gallery_dialog.dart';
import '../settings/backup_chain_dialog.dart';
import '../settings/diagnostics_dialog.dart';
import '../settings/settings_search_dialog.dart';
import '../settings/trash_dialog.dart';
import '../settings/update_section.dart';
import '../ui_formatters.dart';
import '../widgets/expressive.dart';
import '../widgets/hotkeys_help_dialog.dart';
import 'cleanup_candidates_dialog.dart';
import 'cloud_mode_dialog.dart';
import 'device_control_dialog.dart';
import 'duplicates_dialog.dart';
import 'photo_backup_dialog.dart';
import 'quick_share_dialog.dart';
import 'remote_browser_dialog.dart';
import 'send_to_device_dialog.dart';
import 'share_links_dialog.dart';
import 'transfer_center_dialog.dart';
import '../devices/devices_hub_dialog.dart';
import '../v2/v2_hub_dialog.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({
    super.key,
    this.pickClipboardImage,
    this.pickClipboardFiles,
  });

  /// Хук выбора изображения для карточки LAN Clipboard (по умолчанию
  /// используется FilePicker; хук упрощает widget-тесты).
  final Future<String?> Function()? pickClipboardImage;

  /// Хук выбора файлов для карточки LAN Clipboard.
  final Future<List<String>> Function()? pickClipboardFiles;

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  final TextEditingController _clipboardController = TextEditingController();
  bool _autoReceive = true;
  bool _autoSend = false;
  bool _autoSendPaused = false;
  bool _autoReceiveFiles = false;
  bool _autoSendFiles = false;
  bool _clipboardBusy = false;
  int _clipboardTab = 0;
  String? _clipboardImagePath;
  final List<String> _clipboardFilePaths = <String>[];
  bool _refreshingStatuses = false;
  Timer? _deviceStatusTimer;
  CleanupPlan? _cleanupPlan;
  bool _cleanupBusy = false;
  String? _cleanupMessage;
  DuplicateReport? _duplicateReport;
  bool _duplicatesBusy = false;
  int _cleanupDays = 30;
  bool _sendingFiles = false;

  @override
  void initState() {
    super.initState();
    _deviceStatusTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(_refreshDeviceStatuses());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadClipboardPrefs();
      unawaited(_refreshDeviceStatuses());
    });
  }

  @override
  void dispose() {
    _deviceStatusTimer?.cancel();
    _deviceStatusTimer = null;
    _clipboardController.dispose();
    super.dispose();
  }

  Future<void> _refreshDeviceStatuses() async {
    if (_refreshingStatuses || !mounted) {
      return;
    }
    _refreshingStatuses = true;
    try {
      final services = ref.read(appServicesProvider);
      final ids = services.engine.activeConnections
          .map((connection) => connection.remoteDeviceId?.trim() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();
      if (ids.isEmpty) {
        return;
      }
      final store = PairedDevicesService(db: services.db);
      for (final id in ids) {
        final status = await services.deviceControl.fetchRemoteStatus(
          peerId: id,
        );
        if (status != null) {
          await store.cacheStatus(id, status);
        }
      }
      store.dispose();
    } catch (_) {
      // Статусы устройств не критичны для работы дашборда.
    } finally {
      _refreshingStatuses = false;
    }
  }

  Future<void> _loadClipboardPrefs() async {
    final services = ref.read(appServicesProvider);
    final auto = await services.clipboard.isAutoReceiveEnabled();
    final autoSend = await services.clipboard.isAutoSendEnabled();
    final autoSendPaused = await services.clipboard.isAutoSendPaused();
    final autoReceiveFiles = await services.clipboard
        .isAutoReceiveFilesEnabled();
    final autoSendFiles = await services.clipboard.isAutoSendFilesEnabled();
    if (mounted) {
      setState(() {
        _autoReceive = auto;
        _autoSend = autoSend;
        _autoSendPaused = autoSendPaused;
        _autoReceiveFiles = autoReceiveFiles;
        _autoSendFiles = autoSendFiles;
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
      final snapshot = await services.clipboard.sendCurrentClipboardRich();
      if (mounted && snapshot != null) {
        if (snapshot.kind == ClipboardPayloadKind.text) {
          _clipboardController.text = snapshot.text ?? '';
        } else if (snapshot.kind == ClipboardPayloadKind.image &&
            snapshot.image != null) {
          setState(() {
            _clipboardTab = 1;
            _clipboardImagePath = snapshot.image!.path;
          });
        } else if (snapshot.kind == ClipboardPayloadKind.files) {
          final paths = snapshot.files
              .map((file) => file.path)
              .where((path) => path.trim().isNotEmpty)
              .toList(growable: false);
          setState(() {
            _clipboardTab = 2;
            _clipboardFilePaths
              ..clear()
              ..addAll(paths);
          });
        }
      }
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
      final snapshot = await services.clipboard.readCurrentClipboard();
      if (!mounted) {
        return;
      }
      if (snapshot == null || snapshot.kind == null) {
        _snack('Буфер обмена пуст');
        return;
      }
      switch (snapshot.kind!) {
        case ClipboardPayloadKind.text:
          final text = snapshot.text ?? '';
          if (text.trim().isEmpty) {
            _snack('Буфер обмена пуст');
            return;
          }
          setState(() {
            _clipboardTab = 0;
            _clipboardController.text = text;
          });
        case ClipboardPayloadKind.image:
          final image = snapshot.image;
          if (image == null || image.path.trim().isEmpty) {
            _snack('Буфер обмена пуст');
            return;
          }
          setState(() {
            _clipboardTab = 1;
            _clipboardImagePath = image.path;
          });
        case ClipboardPayloadKind.files:
          final paths = snapshot.files
              .map((file) => file.path)
              .where((path) => path.trim().isNotEmpty)
              .toList(growable: false);
          if (paths.isEmpty) {
            _snack('Буфер обмена пуст');
            return;
          }
          setState(() {
            _clipboardTab = 2;
            _clipboardFilePaths
              ..clear()
              ..addAll(paths);
          });
      }
    } on ClipboardException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось прочитать буфер обмена: $error');
    }
  }

  Future<void> _pickClipboardImage() async {
    try {
      String? path;
      if (widget.pickClipboardImage != null) {
        path = await widget.pickClipboardImage!();
      } else {
        final file = await FilePicker.pickFile(
          dialogTitle: context.tr('Выберите изображение для отправки'),
          type: FileType.image,
        );
        path = file?.path;
      }
      if (!mounted || path == null || path.trim().isEmpty) {
        return;
      }
      setState(() {
        _clipboardTab = 1;
        _clipboardImagePath = path;
      });
    } catch (error) {
      _snack('Не удалось выбрать изображение: $error');
    }
  }

  Future<void> _pickClipboardFiles() async {
    try {
      List<String> paths;
      if (widget.pickClipboardFiles != null) {
        paths = await widget.pickClipboardFiles!();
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
      if (!mounted || paths.isEmpty) {
        return;
      }
      setState(() {
        _clipboardTab = 2;
        for (final path in paths) {
          if (!_clipboardFilePaths.contains(path)) {
            _clipboardFilePaths.add(path);
          }
        }
      });
    } catch (error) {
      _snack('Не удалось выбрать файлы: $error');
    }
  }

  Future<void> _sendClipboardImage() async {
    final path = _clipboardImagePath;
    if (path == null || path.trim().isEmpty) {
      _snack('Выберите изображение для отправки');
      return;
    }
    if (_clipboardBusy) {
      return;
    }
    setState(() {
      _clipboardBusy = true;
    });
    try {
      await ref.read(appServicesProvider).clipboard.sendImage(path);
      _snack('Изображение отправлено по E2EE-каналу.');
    } on ClipboardException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить изображение: $error');
    } finally {
      if (mounted) {
        setState(() {
          _clipboardBusy = false;
        });
      }
    }
  }

  Future<void> _sendClipboardFiles() async {
    if (_clipboardFilePaths.isEmpty) {
      _snack('Выберите файлы для отправки');
      return;
    }
    if (_clipboardBusy) {
      return;
    }
    setState(() {
      _clipboardBusy = true;
    });
    try {
      final count = _clipboardFilePaths.length;
      await ref
          .read(appServicesProvider)
          .clipboard
          .sendFiles(List<String>.of(_clipboardFilePaths));
      _snack('Файлы отправлены по E2EE-каналу: $count.');
    } on ClipboardException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить файлы: $error');
    } finally {
      if (mounted) {
        setState(() {
          _clipboardBusy = false;
        });
      }
    }
  }

  Future<void> _sendFiles() async {
    if (_sendingFiles) {
      return;
    }
    setState(() {
      _sendingFiles = true;
    });
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: context.tr('Выберите файлы для отправки'),
      );
      final paths = result
          .map((file) => file.path)
          .whereType<String>()
          .where((path) => path.trim().isNotEmpty)
          .toList(growable: false);
      if (paths.isEmpty || !mounted) {
        return;
      }
      final added = await ref
          .read(appServicesProvider)
          .engine
          .handleSharedFiles(paths, senderHint: 'Дашборд');
      if (!mounted) {
        return;
      }
      if (added > 0) {
        _snack(
          '${context.tr('Файлов добавлено')}: $added. '
          '${context.tr('Запущена отправка на сопряжённое устройство.')}',
        );
      } else {
        _snack(
          context.tr(
            'Не удалось добавить файлы: проверьте путь и права доступа.',
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        _snack('${context.tr('Ошибка выбора файлов')}: $error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _sendingFiles = false;
        });
      }
    }
  }

  Future<void> _openDevicesHub() {
    return showDialog<void>(
      context: context,
      builder: (_) => const DevicesHubDialog(),
    );
  }

  void _openChatTab() {
    // Открытие чата сбрасывает счётчик непрочитанных сообщений.
    unawaited(ref.read(appServicesProvider).db.setKv(KvKeys.chatUnread, '0'));
    ref.read(selectedTabProvider.notifier).select(3);
  }

  Future<void> _saveSnippet() async {
    try {
      final added = await ClipboardSnippetStore(
        db: ref.read(appServicesProvider).db,
      ).saveText(_clipboardController.text);
      if (!mounted) {
        return;
      }
      _snack(
        context.tr(
          added
              ? 'Шаблон сохранён — он доступен для быстрой отправки.'
              : 'Такой шаблон уже сохранён.',
        ),
      );
    } on ClipboardSnippetException catch (error) {
      if (mounted) {
        _snack(context.tr(error.message));
      }
    } catch (error) {
      if (mounted) {
        _snack('${context.tr('Не удалось сохранить шаблон')}: $error');
      }
    }
  }

  Future<void> _removeSnippet(String id) async {
    try {
      final removed = await ClipboardSnippetStore(
        db: ref.read(appServicesProvider).db,
      ).remove(id);
      if (!mounted) {
        return;
      }
      _snack(context.tr(removed ? 'Шаблон удалён.' : 'Шаблон уже удалён.'));
    } catch (error) {
      if (mounted) {
        _snack('${context.tr('Не удалось удалить шаблон')}: $error');
      }
    }
  }

  Future<void> _toggleAutoReceive(bool value) async {
    setState(() {
      _autoReceive = value;
    });
    final services = ref.read(appServicesProvider);
    await services.clipboard.setAutoReceiveEnabled(value);
  }

  Future<void> _toggleAutoSend(bool value) async {
    setState(() {
      _autoSend = value;
    });
    await ref.read(appServicesProvider).clipboard.setAutoSendEnabled(value);
  }

  Future<void> _toggleAutoSendPaused(bool value) async {
    setState(() {
      _autoSendPaused = value;
    });
    await ref.read(appServicesProvider).clipboard.setAutoSendPaused(value);
  }

  Future<void> _toggleAutoReceiveFiles(bool value) async {
    setState(() {
      _autoReceiveFiles = value;
    });
    await ref
        .read(appServicesProvider)
        .clipboard
        .setAutoReceiveFilesEnabled(value);
  }

  Future<void> _toggleAutoSendFiles(bool value) async {
    setState(() {
      _autoSendFiles = value;
    });
    await ref
        .read(appServicesProvider)
        .clipboard
        .setAutoSendFilesEnabled(value);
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
    final snippets =
        ref.watch(clipboardSnippetsProvider).asData?.value ??
        const <ClipboardSnippet>[];
    final logs =
        ref.watch(logsProvider).asData?.value ?? const <SyncLogEntry>[];
    final pairedDevices =
        ref.watch(pairedDevicesProvider).asData?.value ??
        const <PairedDevice>[];
    final statusCache =
        ref.watch(deviceStatusCacheProvider).asData?.value ??
        const <String, DeviceStatusCacheEntry>{};
    final updateState =
        ref.watch(updateStateProvider).asData?.value ?? services.update.state;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1100;
        if (!wide) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1360),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: <Widget>[
                  const UpdateBanner(),
                  _buildHeroCard(context, theme, snapshot),
                  _buildQuickActionsCard(context, theme, updateState),
                  _buildStatusCard(context, theme, snapshot),
                  _buildTransfersCard(context, theme, transfers, snapshot),
                  _buildDevicesCard(context, theme, pairedDevices, statusCache),
                  _buildRecentActivityCard(context, theme, logs),
                  _buildLimitsCard(context, theme, settings, snapshot),
                  _buildClipboardCard(context, theme, settings, snippets),
                  _buildRemoteBrowserCard(context, theme),
                  if (services.isAndroid)
                    _buildCleanerCard(context, theme)
                  else
                    _buildDesktopCleanerHint(context, theme),
                  _buildDuplicatesCard(context, theme),
                  _buildClipboardHistoryCard(context, theme, history),
                ],
              ),
            ),
          );
        }
        // Двухпанельная раскладка для широких экранов: hero и быстрые
        // действия во всю ширину, ниже — статус/передачи слева и
        // лимиты/буфер/проводник справа.
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1360),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const UpdateBanner(),
                  _buildHeroCard(context, theme, snapshot),
                  _buildQuickActionsCard(context, theme, updateState),
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _buildStatusCard(context, theme, snapshot),
                            _buildTransfersCard(
                              context,
                              theme,
                              transfers,
                              snapshot,
                            ),
                            _buildDevicesCard(
                              context,
                              theme,
                              pairedDevices,
                              statusCache,
                            ),
                            _buildRecentActivityCard(context, theme, logs),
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
                            _buildLimitsCard(
                              context,
                              theme,
                              settings,
                              snapshot,
                            ),
                            _buildClipboardCard(
                              context,
                              theme,
                              settings,
                              snippets,
                            ),
                            _buildRemoteBrowserCard(context, theme),
                            if (services.isAndroid)
                              _buildCleanerCard(context, theme)
                            else
                              _buildDesktopCleanerHint(context, theme),
                            _buildClipboardHistoryCard(context, theme, history),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeroCard(
    BuildContext context,
    ThemeData theme,
    SyncEngineSnapshot snapshot,
  ) {
    final scheme = theme.colorScheme;
    final tokens = LanSyncThemeTokens.of(context);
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
    final overviewLabel =
        'Обзор LAN Sync: файлов ${activeFiles.length}, устройств $pairedCount, '
        'записей Vault $vaultCount, резервная копия $backupText';
    final titleInfo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          'LAN Sync',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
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
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(tokens.heroRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            tokens.heroGradientStart,
            tokens.surfaceLow,
            tokens.heroGradientEnd,
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: scheme.primary.withValues(alpha: 0.14),
            blurRadius: 26,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(tokens.heroRadius),
        child: Stack(
          children: <Widget>[
            Positioned(
              right: -50,
              top: -60,
              child: IgnorePointer(
                child: Container(
                  width: 190,
                  height: 190,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary.withValues(alpha: 0.10),
                  ),
                ),
              ),
            ),
            Positioned(
              left: -60,
              bottom: -80,
              child: IgnorePointer(
                child: Container(
                  width: 220,
                  height: 220,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.tertiary.withValues(alpha: 0.08),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Semantics(
                    container: true,
                    label: overviewLabel,
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final compactHeader = constraints.maxWidth < 360;
                              if (compactHeader) {
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Row(
                                      children: <Widget>[
                                        const LanSyncBrandMark(size: 44),
                                        const SizedBox(width: 12),
                                        Expanded(child: titleInfo),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    _buildStatusPill(theme, snapshot),
                                  ],
                                );
                              }
                              return Row(
                                children: <Widget>[
                                  const LanSyncBrandMark(size: 48),
                                  const SizedBox(width: 12),
                                  Expanded(child: titleInfo),
                                  const SizedBox(width: 8),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 200,
                                    ),
                                    child: _buildStatusPill(theme, snapshot),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 18),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final columns = constraints.maxWidth >= 620
                                  ? 4
                                  : constraints.maxWidth >= 420
                                  ? 2
                                  : 1;
                              final width =
                                  (constraints.maxWidth - (columns - 1) * 10) /
                                  columns;
                              return Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: <Widget>[
                                  SizedBox(
                                    width: width,
                                    child: ExpressiveMetricCard(
                                      icon: Icons.folder_copy_outlined,
                                      label: 'Файлов в индексе',
                                      value: '${activeFiles.length}',
                                      hint: formatBytes(indexedBytes),
                                    ),
                                  ),
                                  SizedBox(
                                    width: width,
                                    child: ExpressiveMetricCard(
                                      icon: Icons.devices_other_rounded,
                                      label: 'Устройств',
                                      value: '$pairedCount',
                                      hint: pairedCount == 0
                                          ? 'ожидают сопряжения'
                                          : 'доверенные',
                                      accentIndex: 1,
                                    ),
                                  ),
                                  SizedBox(
                                    width: width,
                                    child: ExpressiveMetricCard(
                                      icon: Icons.key_rounded,
                                      label: 'Записей Vault',
                                      value: '$vaultCount',
                                      hint: vaultCount == 0
                                          ? 'хранилище пусто'
                                          : 'зашифровано',
                                      accentIndex: 2,
                                    ),
                                  ),
                                  SizedBox(
                                    width: width,
                                    child: ExpressiveMetricCard(
                                      icon: Icons.backup_outlined,
                                      label: 'Резервная копия',
                                      value: backupText,
                                      hint: backupOk
                                          ? '3-2-1 актуальна'
                                          : 'нужен свежий бэкап',
                                      emphasize:
                                          !backupOk && lastBackup != null,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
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
                      FilledButton.tonalIcon(
                        onPressed: _sendingFiles ? null : _sendFiles,
                        icon: Icon(
                          _sendingFiles
                              ? Icons.hourglass_top_rounded
                              : Icons.upload_file_rounded,
                        ),
                        label: const Text('Отправить файлы'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            unawaited(showCommandPalette(context, ref)),
                        icon: const Icon(Icons.search_rounded),
                        label: const Text('Поиск и действия · Ctrl+K'),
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
          ],
        ),
      ),
    );
  }

  Widget _buildStatusPill(ThemeData theme, SyncEngineSnapshot snapshot) {
    final scheme = theme.colorScheme;
    final Color background;
    final Color foreground;
    final Widget leading;
    final String label;
    if (snapshot.isBusy) {
      background = scheme.primaryContainer;
      foreground = scheme.onPrimaryContainer;
      leading = SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(strokeWidth: 2, color: foreground),
      );
      label = 'Синхронизация';
    } else if (snapshot.paused) {
      background = scheme.tertiaryContainer;
      foreground = scheme.onTertiaryContainer;
      leading = Icon(Icons.pause_rounded, size: 14, color: foreground);
      label = 'Пауза';
    } else if (snapshot.phase == EnginePhase.error) {
      background = scheme.errorContainer;
      foreground = scheme.onErrorContainer;
      leading = Icon(Icons.error_outline_rounded, size: 14, color: foreground);
      label = 'Ошибка';
    } else {
      background = scheme.primaryContainer;
      foreground = scheme.onPrimaryContainer;
      leading = Icon(Icons.verified_user_rounded, size: 14, color: foreground);
      label = 'Защищено';
    }
    return ExpressiveStatusPill(
      label: label,
      background: background,
      foreground: foreground,
      leading: leading,
    );
  }

  Widget _buildQuickActionsCard(
    BuildContext context,
    ThemeData theme,
    UpdateState updateState,
  ) {
    final services = ref.read(appServicesProvider);
    final updateBusy = updateState.isBusy;
    final String updateSubtitle;
    if (updateState.phase == UpdatePhase.checking) {
      updateSubtitle = context.tr('Поиск обновлений…');
    } else if (updateState.phase == UpdatePhase.downloading) {
      final percent = (updateState.progress * 100).clamp(0, 100).round();
      updateSubtitle = '${context.tr('Загрузка…')} $percent%';
    } else if (updateState.phase == UpdatePhase.installing) {
      updateSubtitle = context.tr('Установка…');
    } else if (updateState.phase == UpdatePhase.readyToInstall) {
      updateSubtitle =
          '${context.tr('Готово к установке')} v${updateState.latest?.version ?? ''}';
    } else if (updateState.hasUpdate) {
      updateSubtitle =
          '${context.tr('Доступно обновление')} v${updateState.latest?.version ?? ''}';
    } else if (updateState.phase == UpdatePhase.upToDate) {
      updateSubtitle = context.tr('Установлена последняя версия');
    } else if (updateState.phase == UpdatePhase.error) {
      updateSubtitle = context.tr('Нажмите, чтобы повторить поиск');
    } else {
      updateSubtitle = context.tr('Само найдёт и предложит установку');
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const ExpressiveSectionTitle(
              icon: Icons.bolt_rounded,
              title: 'Быстрые действия',
              subtitle: 'Главные инструменты в один тап',
            ),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 900
                    ? 4
                    : constraints.maxWidth >= 540
                    ? 3
                    : constraints.maxWidth >= 350
                    ? 2
                    : 1;
                final width =
                    (constraints.maxWidth - (columns - 1) * 10) / columns;
                final tiles = <Widget>[
                  QuickActionTile(
                    icon: updateBusy
                        ? Icons.sync_rounded
                        : Icons.system_update_rounded,
                    label: 'Автообновление',
                    subtitle: updateSubtitle,
                    onTap: updateBusy
                        ? null
                        : () => unawaited(runAutoUpdate(context, ref)),
                  ),
                  QuickActionTile(
                    icon: Icons.send_rounded,
                    label: 'Быстрая отправка',
                    subtitle: 'Приём и отправка без сопряжения',
                    accentIndex: 1,
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) =>
                          QuickShareDialog(service: services.quickShare),
                    ),
                  ),
                  QuickActionTile(
                    icon: Icons.cloud_outlined,
                    label: 'Облако',
                    subtitle: 'Один тумблер: LAN и мобильная сеть',
                    accentIndex: 1,
                    onTap: () => unawaited(toggleCloudMode(context, ref)),
                  ),
                  QuickActionTile(
                    icon: Icons.send_to_mobile_rounded,
                    label: 'Отправить на устройство',
                    subtitle: 'Кому, что и по какой сети',
                    accentIndex: 2,
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) => const SendToDeviceDialog(),
                    ),
                  ),
                  QuickActionTile(
                    icon: Icons.photo_library_outlined,
                    label: 'Фото-бэкап',
                    subtitle: 'Фото и видео на ПК',
                    accentIndex: 2,
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) =>
                          PhotoBackupDialog(service: services.photoBackup),
                    ),
                  ),
                  QuickActionTile(
                    icon: Icons.collections_outlined,
                    label: 'Медиа-галерея',
                    subtitle: 'Фото, видео и голосовые',
                    onTap: () {
                      final gallery = services.mediaGallery;
                      if (gallery == null) {
                        return;
                      }
                      showDialog<void>(
                        context: context,
                        builder: (_) => MediaGalleryDialog(service: gallery),
                      );
                    },
                  ),
                  if (services.v2 != null)
                    QuickActionTile(
                      key: const Key('v2-hub-quick-action'),
                      icon: Icons.auto_awesome_rounded,
                      label: 'V2: AI и медиатека',
                      subtitle: 'AI-центр, галерея, Telegram и ПРО',
                      accentIndex: 1,
                      onTap: () {
                        final v2 = services.v2;
                        if (v2 == null) {
                          return;
                        }
                        showDialog<void>(
                          context: context,
                          builder: (_) => V2HubDialog(services: v2),
                        );
                      },
                    ),
                  QuickActionTile(
                    icon: Icons.folder_shared_outlined,
                    label: 'Удалённый проводник',
                    subtitle: 'Файлы устройства по требованию',
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) => const RemoteBrowserDialog(),
                    ),
                  ),
                  QuickActionTile(
                    icon: Icons.devices_rounded,
                    label: 'Мои устройства',
                    subtitle: 'Статус и управление',
                    accentIndex: 1,
                    onTap: _openDevicesHub,
                  ),
                  QuickActionTile(
                    icon: Icons.phonelink_ring_rounded,
                    label: 'Найти устройство',
                    subtitle: 'Сигнал на устройстве',
                    accentIndex: 2,
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) => const DeviceControlDialog(),
                    ),
                  ),
                  QuickActionTile(
                    icon: Icons.forum_outlined,
                    label: 'Чат',
                    subtitle: 'Текст, файлы и звонки',
                    onTap: _openChatTab,
                  ),
                  QuickActionTile(
                    icon: Icons.widgets_rounded,
                    label: 'Все инструменты',
                    subtitle: 'Ссылки, история и диагностика',
                    accentIndex: 1,
                    onTap: () => unawaited(_showAllToolsSheet(context)),
                  ),
                  QuickActionTile(
                    icon: Icons.palette_outlined,
                    label: 'Настройки',
                    subtitle: 'Тема, язык и правила',
                    accentIndex: 2,
                    onTap: () =>
                        ref.read(selectedTabProvider.notifier).select(4),
                  ),
                ];
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: <Widget>[
                    for (final tile in tiles)
                      SizedBox(width: width, child: tile),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAllToolsSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final scheme = theme.colorScheme;

        void closeAndRun(VoidCallback action) {
          Navigator.of(sheetContext).pop();
          if (!mounted) {
            return;
          }
          action();
        }

        Widget tile({
          required IconData icon,
          required String title,
          required String subtitle,
          required VoidCallback onTap,
        }) {
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: scheme.onPrimaryContainer),
            ),
            title: Text(
              title,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(subtitle),
            onTap: () => closeAndRun(onTap),
          );
        }

        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 8),
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Все инструменты',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              tile(
                icon: Icons.history_rounded,
                title: 'Машина времени',
                subtitle: 'Корзина .lansync_trash и восстановление файлов',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const TrashDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.link_rounded,
                title: 'Ссылки для скачивания',
                subtitle: 'Временные ссылки для браузера',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const ShareLinksDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.cloud_outlined,
                title: 'Настройки облака',
                subtitle: 'Согласие, лимиты, квитанции и kill switch',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const CloudModeDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.send_to_mobile_rounded,
                title: 'Отправить на устройство',
                subtitle: 'Адресная передача: кому, что и по какой сети',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const SendToDeviceDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.account_tree_outlined,
                title: 'Инкрементальные бэкапы',
                subtitle:
                    'Цепочка полный + инкременты и восстановление на точку',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const BackupChainDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.collections_outlined,
                title: 'Медиа-галерея',
                subtitle: 'Фото, видео и голосовые с безопасным предпросмотром',
                onTap: () {
                  final gallery = ref.read(appServicesProvider).mediaGallery;
                  if (gallery == null) {
                    return;
                  }
                  unawaited(
                    showDialog<void>(
                      context: context,
                      builder: (_) => MediaGalleryDialog(service: gallery),
                    ),
                  );
                },
              ),
              if (ref.read(appServicesProvider).v2 != null)
                tile(
                  icon: Icons.auto_awesome_rounded,
                  title: 'V2: AI и медиатека',
                  subtitle:
                      'AI-центр, помощник галереи, питание ПК, Telegram и ПРО',
                  onTap: () {
                    final v2 = ref.read(appServicesProvider).v2;
                    if (v2 == null) {
                      return;
                    }
                    unawaited(
                      showDialog<void>(
                        context: context,
                        builder: (_) => V2HubDialog(services: v2),
                      ),
                    );
                  },
                ),
              tile(
                icon: Icons.health_and_safety_outlined,
                title: 'Диагностика',
                subtitle: 'Сеть, разрешения и отчёты',
                onTap: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const DiagnosticsDialog(),
                  ),
                ),
              ),
              tile(
                icon: Icons.search_rounded,
                title: 'Поиск и действия',
                subtitle: 'Ctrl+K — команды и переходы',
                onTap: () => unawaited(showCommandPalette(context, ref)),
              ),
              tile(
                icon: Icons.manage_search_rounded,
                title: 'Поиск по настройкам',
                subtitle: 'Ctrl+/ — разделы настроек',
                onTap: () => unawaited(showSettingsSearchDialog(context)),
              ),
              tile(
                icon: Icons.keyboard_alt_outlined,
                title: 'Горячие клавиши',
                subtitle: 'F1 — справка по сочетаниям',
                onTap: () => unawaited(showHotkeysHelpDialog(context)),
              ),
              tile(
                icon: Icons.palette_outlined,
                title: 'Оформление и тема',
                subtitle: 'Тема, язык и акцентный цвет',
                onTap: () {
                  ref.read(selectedTabProvider.notifier).select(4);
                  ref.read(settingsFocusProvider.notifier).focus('appearance');
                },
              ),
            ],
          ),
        );
      },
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
    final eta = _estimateEta(snapshot);
    final statusColor = snapshot.phase == EnginePhase.error
        ? scheme.error
        : snapshot.paused
        ? scheme.tertiary
        : scheme.primary;
    final gaugeIcon = snapshot.isBusy
        ? Icons.sync_rounded
        : snapshot.phase == EnginePhase.error
        ? Icons.error_outline_rounded
        : snapshot.paused
        ? Icons.pause_rounded
        : Icons.verified_rounded;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExpressiveSectionTitle(
              icon: Icons.sync_rounded,
              title: 'Состояние синхронизации',
              subtitle: snapshot.phase.label,
              accentIndex: 1,
            ),
            if (snapshot.lastError != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.22),
                  ),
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
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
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
              ),
            ],
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                SyncGauge(
                  value: fraction ?? 0,
                  icon: gaugeIcon,
                  active: snapshot.isBusy,
                  color: statusColor,
                  size: 76,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.devices_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              peerText,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (snapshot.lastSyncAt != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          'Последняя: ${formatDateTime(snapshot.lastSyncAt)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (snapshot.currentFile != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          'Текущий файл: ${snapshot.currentFile}'
                          '${snapshot.currentCategory == null ? '' : ' · ${snapshot.currentCategory!.label}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (snapshot.isBusy ||
                          snapshot.filesTotal > 0 ||
                          snapshot.totalBytes > 0) ...<Widget>[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 14,
                          runSpacing: 6,
                          children: <Widget>[
                            if (snapshot.filesTotal > 0 ||
                                snapshot.filesTransferred > 0)
                              _StatItem(
                                icon: Icons.description_outlined,
                                text:
                                    'Файлы: ${snapshot.filesTransferred}/${snapshot.filesTotal}',
                              ),
                            if (snapshot.filesTotal > 0 || snapshot.isBusy)
                              _StatItem(
                                icon: Icons.hourglass_bottom_rounded,
                                text: 'Осталось: ${snapshot.filesRemaining}',
                              ),
                            if (snapshot.speedBytesPerSecond > 0 ||
                                snapshot.isBusy)
                              _StatItem(
                                icon: Icons.speed_rounded,
                                text:
                                    'Скорость: ${formatSpeed(snapshot.speedBytesPerSecond)}',
                              ),
                            if (snapshot.totalBytes > 0)
                              _StatItem(
                                icon: Icons.data_usage_rounded,
                                text:
                                    'Объём: ${formatBytes(snapshot.bytesTransferred)} / ${formatBytes(snapshot.totalBytes)}',
                              ),
                            if (eta != null)
                              _StatItem(
                                icon: Icons.timer_outlined,
                                text: 'До завершения: ${formatDuration(eta)}',
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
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

  Duration? _estimateEta(SyncEngineSnapshot snapshot) {
    if (!snapshot.isBusy || snapshot.speedBytesPerSecond <= 0) {
      return null;
    }
    final remaining = snapshot.totalBytes - snapshot.bytesTransferred;
    if (remaining <= 0) {
      return null;
    }
    final seconds = (remaining / snapshot.speedBytesPerSecond).ceil();
    if (seconds <= 0) {
      return null;
    }
    return Duration(seconds: seconds.clamp(1, 359999).toInt());
  }

  String _deviceIdFor(String publicKey) {
    final raw = publicKey.trim();
    if (raw.isEmpty) {
      return '';
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length != 32) {
        return '';
      }
      return CryptoService.deviceIdFromPublicKey(bytes);
    } catch (_) {
      return '';
    }
  }

  Widget _buildDevicesCard(
    BuildContext context,
    ThemeData theme,
    List<PairedDevice> devices,
    Map<String, DeviceStatusCacheEntry> statusCache,
  ) {
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final activeIds = <String>{};
    for (final connection in services.engine.activeConnections) {
      final id = connection.remoteDeviceId?.trim() ?? '';
      if (id.isNotEmpty) {
        activeIds.add(id);
      }
    }
    final onlineCount = devices
        .where((device) => activeIds.contains(_deviceIdFor(device.publicKey)))
        .length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExpressiveSectionTitle(
              icon: Icons.devices_rounded,
              title: 'Сопряжённые устройства',
              subtitle: devices.isEmpty
                  ? context.tr('Пока никого нет')
                  : '${context.tr('В сети')}: $onlineCount / ${devices.length}',
              accentIndex: 2,
            ),
            const SizedBox(height: 8),
            if (devices.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      scheme.surfaceContainerHigh.withValues(alpha: 0.6),
                      scheme.surfaceContainerLow,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Добавьте ПК или смартфон по QR-коду в «Мои устройства» — статус, батарея и свободное место появятся здесь.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () => unawaited(_openDevicesHub()),
                      icon: const Icon(Icons.add_link_rounded),
                      label: const Text('Открыть мои устройства'),
                    ),
                  ],
                ),
              )
            else
              for (final device in devices.take(3))
                _buildDeviceRow(context, theme, device, activeIds, statusCache),
            if (devices.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => unawaited(_openDevicesHub()),
                  icon: const Icon(Icons.devices_rounded, size: 18),
                  label: const Text('Мои устройства'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceRow(
    BuildContext context,
    ThemeData theme,
    PairedDevice device,
    Set<String> activeIds,
    Map<String, DeviceStatusCacheEntry> statusCache,
  ) {
    final scheme = theme.colorScheme;
    final deviceId = _deviceIdFor(device.publicKey);
    final online = deviceId.isNotEmpty && activeIds.contains(deviceId);
    final cached = statusCache[deviceId];
    final platform = DevicePlatformX.parse(device.platform);
    final IconData icon;
    switch (platform) {
      case DevicePlatform.android:
        icon = Icons.phone_android_rounded;
      case DevicePlatform.windows:
        icon = Icons.computer_rounded;
      case DevicePlatform.unknown:
        icon = Icons.devices_other_rounded;
    }
    final details = <String>[];
    final status = cached?.status;
    if (status != null) {
      if (status.batteryLevel != null) {
        final charging = status.isCharging == true
            ? ' · ${context.tr('зарядка')}'
            : '';
        details.add(
          '${context.tr('Батарея')}: ${status.batteryLevel}%$charging',
        );
      }
      if (status.freeStorageBytes != null) {
        details.add(
          '${context.tr('Свободно')}: ${formatBytes(status.freeStorageBytes!)}',
        );
      }
    }
    if (device.lastSyncAt != null) {
      details.add(
        '${context.tr('Синхронизация')}: ${formatDateTime(device.lastSyncAt)}',
      );
    }
    if (details.isEmpty) {
      details.add(
        context.tr(
          online ? 'Готово к синхронизации' : 'Ещё не синхронизировалось',
        ),
      );
    }
    final statusBackground = online
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final statusColor = online
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: online
                ? scheme.primary.withValues(alpha: 0.28)
                : scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => unawaited(_openDevicesHub()),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: <Widget>[
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: online
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    icon,
                    size: 21,
                    color: online
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              device.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: statusBackground,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              online ? 'В сети' : 'Не в сети',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: statusColor,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        details.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecentActivityCard(
    BuildContext context,
    ThemeData theme,
    List<SyncLogEntry> logs,
  ) {
    final scheme = theme.colorScheme;
    final recent = logs.toList(growable: false)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final top = recent.take(4).toList(growable: false);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const ExpressiveSectionTitle(
              icon: Icons.timeline_rounded,
              title: 'Последние события',
              subtitle: 'Журнал синхронизации и действий',
              accentIndex: 1,
            ),
            const SizedBox(height: 6),
            if (top.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.timeline_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Событий пока нет — журнал заполнится после первых действий.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else ...<Widget>[
              for (final entry in top) _buildActivityRow(theme, entry),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () =>
                      ref.read(selectedTabProvider.notifier).select(5),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('Открыть журнал'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActivityRow(ThemeData theme, SyncLogEntry entry) {
    final scheme = theme.colorScheme;
    final status = SyncLogStatusX.parse(entry.status);
    final IconData icon;
    final Color color;
    final Color background;
    switch (status) {
      case SyncLogStatus.success:
        icon = Icons.check_rounded;
        color = scheme.primary;
        background = scheme.primaryContainer;
      case SyncLogStatus.conflict:
        icon = Icons.swap_horiz_rounded;
        color = scheme.tertiary;
        background = scheme.tertiaryContainer;
      case SyncLogStatus.error:
        icon = Icons.priority_high_rounded;
        color = scheme.error;
        background = scheme.errorContainer;
      case SyncLogStatus.warning:
        icon = Icons.info_outline_rounded;
        color = scheme.tertiary;
        background = scheme.tertiaryContainer;
    }
    final subtitleParts = <String>[
      formatDateTime(entry.timestamp),
      if (entry.fileName.trim().isNotEmpty) entry.fileName.trim(),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  entry.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitleParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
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
            ExpressiveSectionTitle(
              icon: Icons.swap_vert_circle_outlined,
              title: 'Центр передач',
              accentIndex: 1,
              trailing: active.isEmpty
                  ? null
                  : Chip(
                      avatar: const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      label: Text('Активных: ${active.length}'),
                    ),
            ),
            const SizedBox(height: 6),
            if (transfers.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Пока нет передач. Здесь появится очередь файлов, скорость, история и ошибки с возможностью отмены и повтора.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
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
            const ExpressiveSectionTitle(
              icon: Icons.speed_rounded,
              title: 'Активные ограничения',
              accentIndex: 0,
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
    List<ClipboardSnippet> snippets,
  ) {
    final scheme = theme.colorScheme;
    final seconds = settings?.clipboardAutoClearSeconds ?? 30;
    return Semantics(
      container: true,
      label: 'LAN Clipboard — общий буфер обмена',
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const ExpressiveSectionTitle(
                icon: Icons.content_paste_go_rounded,
                title: 'LAN Clipboard — общий буфер',
                accentIndex: 2,
              ),
              const SizedBox(height: 8),
              Text(
                'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через $seconds с.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  Tooltip(
                    message: context.tr('Отправка текста и ссылок'),
                    child: ChoiceChip(
                      label: const Text('Текст'),
                      selected: _clipboardTab == 0,
                      onSelected: _clipboardBusy
                          ? null
                          : (_) => setState(() {
                              _clipboardTab = 0;
                            }),
                    ),
                  ),
                  Tooltip(
                    message: context.tr('Отправка изображений'),
                    child: ChoiceChip(
                      label: const Text('Изображение'),
                      selected: _clipboardTab == 1,
                      onSelected: _clipboardBusy
                          ? null
                          : (_) => setState(() {
                              _clipboardTab = 1;
                            }),
                    ),
                  ),
                  Tooltip(
                    message: context.tr('Отправка файлов'),
                    child: ChoiceChip(
                      label: const Text('Файлы'),
                      selected: _clipboardTab == 2,
                      onSelected: _clipboardBusy
                          ? null
                          : (_) => setState(() {
                              _clipboardTab = 2;
                            }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_clipboardTab == 0) ...<Widget>[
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
                    TextButton.icon(
                      onPressed: _saveSnippet,
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('Сохранить шаблон'),
                    ),
                  ],
                ),
                if (snippets.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    'Сохранённые шаблоны',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final snippet in snippets)
                        InputChip(
                          avatar: const Icon(
                            Icons.sticky_note_2_outlined,
                            size: 16,
                          ),
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 130),
                            child: Text(
                              snippet.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          tooltip: context.tr('Подставить текст шаблона'),
                          onPressed: () {
                            setState(() {
                              _clipboardController.text = snippet.text;
                            });
                          },
                          onDeleted: () =>
                              unawaited(_removeSnippet(snippet.id)),
                        ),
                    ],
                  ),
                ],
              ],
              if (_clipboardTab == 1)
                ..._buildClipboardImageTab(context, theme),
              if (_clipboardTab == 2)
                ..._buildClipboardFilesTab(context, theme),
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
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Автоматически отправлять копируемый текст на сопряжённое устройство',
                ),
                subtitle: Text(
                  _autoSend
                      ? 'Opt-in: при активном E2EE-соединении текст до 4000 символов уходит автоматически. Пароли, токены, PIN и ключи фильтруются.'
                      : 'Выключено. Включите, чтобы копируемый текст сам отправлялся на сопряжённое устройство.',
                  style: theme.textTheme.bodySmall,
                ),
                value: _autoSend,
                onChanged: _toggleAutoSend,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Принимать изображения и файлы в буфер обмена',
                ),
                subtitle: Text(
                  _autoReceiveFiles
                      ? 'Opt-in: входящие изображения и файлы помещаются в системный буфер и очищаются через $seconds с.'
                      : 'Выключено: изображения и файлы не попадают в буфер обмена без вашего согласия.',
                  style: theme.textTheme.bodySmall,
                ),
                value: _autoReceiveFiles,
                onChanged: _toggleAutoReceiveFiles,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Автоматически отправлять копируемые изображения и файлы',
                ),
                subtitle: Text(
                  _autoSendFiles
                      ? 'Opt-in: при активном E2EE-соединении скопированные изображения и файлы отправляются автоматически. На Android фоновая отправка работает только при активном приложении.'
                      : 'Выключено. Включите, чтобы копируемые изображения и файлы отправлялись на сопряжённое устройство.',
                  style: theme.textTheme.bodySmall,
                ),
                value: _autoSendFiles,
                onChanged: _toggleAutoSendFiles,
              ),
              if (_autoSend || _autoSendFiles)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Пауза автоотправки буфера'),
                  subtitle: Text(
                    _autoSendPaused
                        ? 'Автоотправка приостановлена до снятия паузы.'
                        : 'Временно не отправлять копируемый текст, изображения и файлы.',
                    style: theme.textTheme.bodySmall,
                  ),
                  value: _autoSendPaused,
                  onChanged: _toggleAutoSendPaused,
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildClipboardImageTab(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final rawPath = _clipboardImagePath;
    final imagePath = (rawPath != null && rawPath.trim().isNotEmpty)
        ? rawPath
        : null;
    return <Widget>[
      if (imagePath != null) ...<Widget>[
        Semantics(
          container: true,
          label: 'Выбранное изображение: ${p.basename(imagePath)}',
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                File(imagePath),
                height: 160,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) => const SizedBox(
                  height: 120,
                  child: Center(
                    child: Icon(Icons.broken_image_outlined, size: 40),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          p.basename(imagePath),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ] else
        Text(
          'Изображение не выбрано. Поддерживаются PNG, JPEG, GIF, WebP и BMP до 16 МБ.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 10,
        runSpacing: 8,
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: _clipboardBusy ? null : _pickClipboardImage,
            icon: const Icon(Icons.photo_library_outlined),
            label: const Text('Выбрать изображение'),
          ),
          FilledButton.icon(
            onPressed: _clipboardBusy ? null : _sendClipboardImage,
            icon: _clipboardBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded),
            label: const Text('Отправить изображение'),
          ),
          OutlinedButton.icon(
            onPressed: _clipboardBusy ? null : _sendSystemClipboard,
            icon: const Icon(Icons.content_copy_rounded),
            label: const Text('Отправить буфер'),
          ),
          TextButton.icon(
            onPressed: _clipboardBusy ? null : _pasteFromSystem,
            icon: const Icon(Icons.paste_rounded),
            label: const Text('Вставить из буфера'),
          ),
          if (imagePath != null)
            TextButton.icon(
              onPressed: _clipboardBusy
                  ? null
                  : () => setState(() {
                      _clipboardImagePath = null;
                    }),
              icon: const Icon(Icons.close_rounded),
              label: const Text('Убрать'),
            ),
        ],
      ),
    ];
  }

  List<Widget> _buildClipboardFilesTab(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    return <Widget>[
      if (_clipboardFilePaths.isEmpty)
        Text(
          'Файлы не выбраны. Можно отправить до 20 файлов, каждый до 100 МБ (суммарно до 200 МБ).',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        )
      else
        Column(
          children: <Widget>[
            for (final path in _clipboardFilePaths)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.insert_drive_file_outlined),
                title: Text(
                  p.basename(path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_clipboardFileSubtitle(path)),
                trailing: IconButton(
                  tooltip: context.tr('Убрать файл'),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: _clipboardBusy
                      ? null
                      : () => setState(() {
                          _clipboardFilePaths.remove(path);
                        }),
                ),
              ),
          ],
        ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 10,
        runSpacing: 8,
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: _clipboardBusy ? null : _pickClipboardFiles,
            icon: const Icon(Icons.attach_file_rounded),
            label: const Text('Выбрать файлы'),
          ),
          FilledButton.icon(
            onPressed: _clipboardBusy ? null : _sendClipboardFiles,
            icon: _clipboardBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded),
            label: const Text('Отправить файлы'),
          ),
          OutlinedButton.icon(
            onPressed: _clipboardBusy ? null : _sendSystemClipboard,
            icon: const Icon(Icons.content_copy_rounded),
            label: const Text('Отправить буфер'),
          ),
          TextButton.icon(
            onPressed: _clipboardBusy ? null : _pasteFromSystem,
            icon: const Icon(Icons.paste_rounded),
            label: const Text('Вставить из буфера'),
          ),
          if (_clipboardFilePaths.isNotEmpty)
            TextButton.icon(
              onPressed: _clipboardBusy
                  ? null
                  : () => setState(() {
                      _clipboardFilePaths.clear();
                    }),
              icon: const Icon(Icons.clear_all_rounded),
              label: const Text('Очистить список'),
            ),
        ],
      ),
    ];
  }

  String _clipboardFileSubtitle(String path) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        return formatBytes(file.lengthSync());
      }
    } catch (_) {
      // Файл мог быть удалён/недоступен — показываем прочерк.
    }
    return '—';
  }

  Widget _buildRemoteBrowserCard(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const ExpressiveSectionTitle(
                    icon: Icons.folder_shared_outlined,
                    title: 'Удалённый проводник',
                    accentIndex: 1,
                  ),
                  const SizedBox(height: 8),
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
            const ExpressiveSectionTitle(
              icon: Icons.cleaning_services_rounded,
              title: 'Освободить место на телефоне',
              accentIndex: 2,
            ),
            const SizedBox(height: 8),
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
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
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
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.phone_android_rounded,
                size: 20,
                color: scheme.onPrimaryContainer,
              ),
            ),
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
            const ExpressiveSectionTitle(
              icon: Icons.filter_none_rounded,
              title: 'Дубликаты файлов (SHA-256)',
              accentIndex: 0,
            ),
            const SizedBox(height: 8),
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
            const ExpressiveSectionTitle(
              icon: Icons.history_rounded,
              title: 'История LAN Clipboard',
              accentIndex: 1,
            ),
            const SizedBox(height: 6),
            if (history.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'История пуста. Отправленные и полученные элементы появятся здесь и хранятся 24 часа.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final event in history.take(8))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _clipboardEventIcon(event),
                    color: event.outgoing ? scheme.primary : scheme.tertiary,
                  ),
                  title: Text(
                    _clipboardEventTitle(event),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    _clipboardEventSubtitle(event),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
          ],
        ),
      ),
    );
  }

  IconData _clipboardEventIcon(ClipboardEvent event) {
    switch (event.kind) {
      case ClipboardPayloadKind.text:
        return event.outgoing ? Icons.upload_rounded : Icons.download_rounded;
      case ClipboardPayloadKind.image:
        return event.outgoing
            ? Icons.image_outlined
            : Icons.photo_library_outlined;
      case ClipboardPayloadKind.files:
        return event.outgoing
            ? Icons.file_upload_outlined
            : Icons.file_download_outlined;
    }
  }

  String _clipboardEventTitle(ClipboardEvent event) {
    switch (event.kind) {
      case ClipboardPayloadKind.text:
        if (LanClipboardService.isSensitiveAutoSendText(event.text)) {
          return 'Содержимое скрыто (похоже на секрет)';
        }
        return _preview(event.text);
      case ClipboardPayloadKind.image:
        return event.imageName ?? event.fileName ?? 'Изображение';
      case ClipboardPayloadKind.files:
        final name = event.fileName ?? 'Файл';
        if (event.fileCount > 1) {
          return '${event.fileCount} файлов · $name';
        }
        return name;
    }
  }

  String _clipboardEventSubtitle(ClipboardEvent event) {
    final String kindLabel;
    switch (event.kind) {
      case ClipboardPayloadKind.text:
        kindLabel = 'Текст';
      case ClipboardPayloadKind.image:
        kindLabel = 'Изображение';
      case ClipboardPayloadKind.files:
        kindLabel = 'Файлы';
    }
    final parts = <String>[
      kindLabel,
      event.outgoing
          ? 'Отправлено'
          : 'Получено от ${event.senderName ?? 'устройства'}',
    ];
    if (event.size != null && event.size! > 0) {
      parts.add(formatBytes(event.size!));
    }
    parts.add(formatTime(event.receivedAt));
    parts.add('автоочистка ${event.autoClearedAfterSeconds} с');
    return parts.join(' · ');
  }

  String _preview(String text) {
    final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= 60) {
      return singleLine;
    }
    return '${singleLine.substring(0, 60)}…';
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
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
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
    final activeForeground = scheme.onTertiaryContainer;
    final idleForeground = scheme.onSurfaceVariant;
    return Chip(
      avatar: Icon(
        icon,
        size: 16,
        color: active ? activeForeground : idleForeground,
      ),
      label: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: active ? activeForeground : idleForeground,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: active
          ? scheme.tertiaryContainer
          : scheme.surfaceContainerHigh.withValues(alpha: 0.6),
      side: BorderSide(
        color: active
            ? scheme.tertiary.withValues(alpha: 0.24)
            : scheme.outlineVariant.withValues(alpha: 0.45),
      ),
      visualDensity: VisualDensity.compact,
    );
  }
}
