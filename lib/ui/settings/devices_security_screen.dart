/// Экран «Устройства и безопасность»: QR/PIN-сопряжение, IP, доверенные сети,
/// биометрия/PIN, Recovery Key, мастер разрешений Android и диагностика сети.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart' hide DiagnosticLevel;

import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/backup/settings_backup_service.dart';
import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/native_bridge.dart';
import '../../l10n/l10n.dart';
import '../../network/discovery/wifi_direct_service.dart';
import '../../network/pairing/pairing_service.dart';
import '../../network/web/web_access_service.dart';
import 'automation_rules_section.dart';
import 'reliability_sections.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../providers.dart';
import '../theme.dart';
import '../ui_formatters.dart';
import '../widgets/expressive.dart';
import '../widgets/reauth_dialog.dart';
import '../widgets/theme_studio_dialog.dart';
import 'update_section.dart';

part 'devices_security_dialogs.dart';
part 'devices_security_sections.dart';
part 'devices_security_widgets.dart';

class DevicesSecurityScreen extends ConsumerStatefulWidget {
  const DevicesSecurityScreen({super.key});

  @override
  ConsumerState<DevicesSecurityScreen> createState() =>
      _DevicesSecurityScreenState();
}

class _DevicesSecurityScreenState extends ConsumerState<DevicesSecurityScreen> {
  final TextEditingController _ipController = TextEditingController();
  final TextEditingController _portController = TextEditingController(
    text: '48720',
  );
  final TextEditingController _codeController = TextEditingController();

  PairingOffer? _offer;
  Timer? _offerTimer;
  bool _pairingBusy = false;

  TrustedNetworkStatus? _networkStatus;
  bool _trustedOnly = false;

  NetworkDiagnosticReport? _report;
  bool _diagnosticsBusy = false;

  bool _vaultInitialized = false;
  bool _recoveryConfirmed = false;
  bool _hasRecoveryKey = false;
  bool _vaultStatusLoaded = false;

  bool _autoStart = false;

  String _language = AppLanguage.system;
  String _themeMode = 'system';
  String _accent = 'teal';

  bool _mirrorEnabled = true;
  bool _mirrorPermission = false;
  bool _mirrorImportantOnly = false;
  final TextEditingController _notificationIgnoreController =
      TextEditingController();

  bool _autofillEnabled = false;
  bool _autofillPermission = false;
  String _conflictPolicy = 'keepBoth';
  bool _quietEnabled = false;
  String _quietStart = '22:00';
  String _quietEnd = '07:00';
  int _syncDaysMask = 127;
  bool _syncOnlyWhileCharging = false;
  final TextEditingController _maxFileSizeController = TextEditingController(
    text: '0',
  );
  bool _settingsBusy = false;
  bool _webEnabled = false;
  bool _webBusy = false;
  bool _showWebToken = false;
  String _webToken = '';
  List<String> _webUrls = const <String>[];

  List<WifiDirectPeer> _p2pPeers = const <WifiDirectPeer>[];
  WifiDirectConnection _p2pConnection = const WifiDirectConnection();
  bool _p2pBusy = false;
  bool _p2pSearched = false;
  String? _p2pStatus;

  final Map<String, GlobalKey> _sectionKeys = <String, GlobalKey>{};

  GlobalKey _sectionKey(String section) =>
      _sectionKeys.putIfAbsent(section, GlobalKey.new);

  Widget _anchor(String section, Widget child) =>
      KeyedSubtree(key: _sectionKey(section), child: child);

  void _scrollToSection(String section) {
    final context = _sectionKeys[section]?.currentContext;
    if (mounted) {
      ref.read(settingsFocusProvider.notifier).clear();
    }
    if (context == null || !context.mounted) {
      return;
    }
    unawaited(
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
        alignment: 0.05,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshAll();
      final pending = ref.read(settingsFocusProvider);
      if (pending != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToSection(pending.section),
        );
      }
    });
  }

  @override
  void dispose() {
    _offerTimer?.cancel();
    _ipController.dispose();
    _portController.dispose();
    _codeController.dispose();
    _notificationIgnoreController.dispose();
    _maxFileSizeController.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait<void>(<Future<void>>[
      _refreshNetwork(),
      _refreshVaultStatus(),
      _refreshAutoStart(),
      _refreshAppearance(),
      _refreshNotificationMirror(),
      _refreshAutofill(),
      _refreshConflictPolicy(),
      _refreshQuietHours(),
      _refreshWebAccess(),
      _refreshWifiDirect(),
    ]);
  }

  Future<void> _refreshWebAccess() async {
    final service = ref.read(appServicesProvider).webAccess;
    final enabled = await service.isPersistentEnabled();
    final token = await service.persistentToken();
    final urls = enabled ? await service.persistentUrls() : const <String>[];
    if (!mounted) {
      return;
    }
    setState(() {
      _webEnabled = enabled;
      _webToken = token;
      _webUrls = urls;
    });
  }

  Future<void> _toggleWebAccess(bool value) async {
    if (_webBusy) {
      return;
    }
    setState(() => _webBusy = true);
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final token = await service.setPersistentEnabled(value);
      final urls = value ? await service.persistentUrls() : const <String>[];
      if (mounted) {
        setState(() {
          _webEnabled = value;
          _webToken = token;
          _webUrls = urls;
        });
      }
      _snack(
        value
            ? 'Веб-доступ включён. Ссылка содержит токен — не передавайте её посторонним.'
            : 'Веб-доступ выключен.',
      );
    } catch (error) {
      await _showMessage('Не удалось изменить веб-доступ', '$error');
    } finally {
      if (mounted) {
        setState(() => _webBusy = false);
      }
    }
  }

  Future<void> _regenerateWebToken() async {
    if (_webBusy) {
      return;
    }
    setState(() => _webBusy = true);
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final token = await service.regenerateToken();
      final urls = await service.isPersistentEnabled()
          ? await service.persistentUrls()
          : const <String>[];
      if (mounted) {
        setState(() {
          _webToken = token;
          _webUrls = urls;
        });
      }
      _snack('Токен веб-доступа обновлён — старые ссылки перестали работать.');
    } catch (error) {
      await _showMessage('Не удалось обновить токен', '$error');
    } finally {
      if (mounted) {
        setState(() => _webBusy = false);
      }
    }
  }

  void _toggleWebTokenVisibility() {
    setState(() => _showWebToken = !_showWebToken);
  }

  Future<void> _startGuestSession() async {
    if (_webBusy) {
      return;
    }
    setState(() => _webBusy = true);
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final session = await service.startGuest();
      if (!mounted) {
        return;
      }
      await _showGuestSessionDialog(session);
    } catch (error) {
      await _showMessage('Не удалось запустить гостевой приём', '$error');
    } finally {
      if (mounted) {
        setState(() => _webBusy = false);
      }
    }
  }

  Future<void> _showGuestSessionDialog(GuestSession session) async {
    final service = ref.read(appServicesProvider).webAccess;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(Icons.qr_code_2_rounded),
              title: const Text('Гостевой приём файлов (5 минут)'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        'Отсканируйте QR-код или откройте ссылку на любом устройстве в этой сети и выберите файл. '
                        'Действует до ${formatTime(session.expiresAt)}, код сессии: ${session.code}.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      if (session.urls.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: QrImageView(
                            data: session.urls.first,
                            version: QrVersions.auto,
                            size: 220,
                            backgroundColor: Colors.white,
                          ),
                        ),
                      const SizedBox(height: 10),
                      if (session.urls.isNotEmpty)
                        SelectableText(
                          session.urls.first,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontFamily: 'monospace'),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        'Файлы сохраняются в: ${session.folderPath}',
                        style: Theme.of(context).textTheme.bodySmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final files = await service.listGuestFiles();
                          if (!context.mounted) {
                            return;
                          }
                          setDialogState(() {});
                          await showDialog<void>(
                            context: context,
                            builder: (listContext) => AlertDialog(
                              title: const Text('Принятые файлы'),
                              content: SizedBox(
                                width: 420,
                                height: 280,
                                child: files.isEmpty
                                    ? const Center(
                                        child: Text('Файлов пока нет'),
                                      )
                                    : ListView(
                                        children: <Widget>[
                                          for (final name in files)
                                            ListTile(
                                              dense: true,
                                              leading: const Icon(
                                                Icons
                                                    .insert_drive_file_outlined,
                                              ),
                                              title: Text(name),
                                            ),
                                        ],
                                      ),
                              ),
                              actions: <Widget>[
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.of(listContext).pop(),
                                  child: const Text('Закрыть'),
                                ),
                              ],
                            ),
                          );
                        },
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('Показать принятые файлы'),
                      ),
                    ],
                  ),
                ),
              ),
              actions: <Widget>[
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Закрыть'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _refreshQuietHours() async {
    final db = ref.read(appServicesProvider).db;
    final enabled =
        (await db.getKv(KvKeys.quietHoursEnabled, defaultValue: 'false')) ==
        'true';
    final start =
        await db.getKv(KvKeys.quietHoursStart, defaultValue: '22:00') ??
        '22:00';
    final end =
        await db.getKv(KvKeys.quietHoursEnd, defaultValue: '07:00') ?? '07:00';
    final daysMask =
        int.tryParse(
          await db.getKv(KvKeys.syncDaysMask, defaultValue: '127') ?? '127',
        ) ??
        127;
    final chargingOnly =
        (await db.getKv(KvKeys.syncOnlyWhileCharging, defaultValue: 'false')) ==
        'true';
    if (!mounted) {
      return;
    }
    setState(() {
      _quietEnabled = enabled;
      _quietStart = start;
      _quietEnd = end;
      _syncDaysMask = daysMask;
      _syncOnlyWhileCharging = chargingOnly;
    });
  }

  Future<void> _toggleSyncDay(int weekday) async {
    final bit = 1 << (weekday - 1);
    final next = _syncDaysMask ^ bit;
    await ref.read(appServicesProvider).db.setKv(KvKeys.syncDaysMask, '$next');
    if (mounted) {
      setState(() => _syncDaysMask = next);
    }
  }

  Future<void> _setSyncOnlyWhileCharging(bool value) async {
    await ref
        .read(appServicesProvider)
        .db
        .setKv(KvKeys.syncOnlyWhileCharging, value ? 'true' : 'false');
    if (mounted) {
      setState(() => _syncOnlyWhileCharging = value);
    }
  }

  Future<void> _applySyncProfile(String profile) async {
    final services = ref.read(appServicesProvider);
    AppSettingsCompanion patch;
    bool chargingOnly = false;
    switch (profile) {
      case 'economy':
        patch = const AppSettingsCompanion(
          batteryThreshold: Value(40),
          syncVideoOnlyWhileCharging: Value(true),
          bandwidthLimitMbPerSec: Value(2),
        );
        chargingOnly = true;
      case 'max':
        patch = const AppSettingsCompanion(
          batteryThreshold: Value(10),
          syncVideoOnlyWhileCharging: Value(false),
          bandwidthLimitMbPerSec: Value(0),
        );
      default:
        patch = const AppSettingsCompanion(
          batteryThreshold: Value(20),
          syncVideoOnlyWhileCharging: Value(false),
          bandwidthLimitMbPerSec: Value(0),
        );
    }
    await services.db.updateSettings(patch);
    await services.db.setKv(
      KvKeys.syncOnlyWhileCharging,
      chargingOnly ? 'true' : 'false',
    );
    await services.engine.reloadSettings();
    await _refreshQuietHours();
    _snack(
      profile == 'economy'
          ? 'Профиль «Экономия»: зарядка для автосинка и видео, лимит 2 МБ/с.'
          : profile == 'max'
          ? 'Профиль «Максимум»: минимальные ограничения, полная скорость.'
          : 'Профиль «Баланс»: стандартные ограничения LAN Sync.',
    );
  }

  String _weekdayLabel(int weekday) {
    switch (weekday) {
      case DateTime.monday:
        return 'Пн';
      case DateTime.tuesday:
        return 'Вт';
      case DateTime.wednesday:
        return 'Ср';
      case DateTime.thursday:
        return 'Чт';
      case DateTime.friday:
        return 'Пт';
      case DateTime.saturday:
        return 'Сб';
      default:
        return 'Вс';
    }
  }

  TimeOfDay _parseTimeOfDay(String raw, {required TimeOfDay fallback}) {
    final parts = raw.split(':');
    if (parts.length == 2) {
      final hour = int.tryParse(parts[0]);
      final minute = int.tryParse(parts[1]);
      if (hour != null &&
          minute != null &&
          hour >= 0 &&
          hour < 24 &&
          minute >= 0 &&
          minute < 60) {
        return TimeOfDay(hour: hour, minute: minute);
      }
    }
    return fallback;
  }

  String _formatTimeOfDay(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

  Future<void> _setQuietEnabled(bool enabled) async {
    await ref
        .read(appServicesProvider)
        .db
        .setKv(KvKeys.quietHoursEnabled, enabled ? 'true' : 'false');
    if (mounted) {
      setState(() => _quietEnabled = enabled);
    }
  }

  Future<void> _pickQuietTime({required bool isStart}) async {
    final db = ref.read(appServicesProvider).db;
    final initial = _parseTimeOfDay(
      isStart ? _quietStart : _quietEnd,
      fallback: isStart
          ? const TimeOfDay(hour: 22, minute: 0)
          : const TimeOfDay(hour: 7, minute: 0),
    );
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) {
      return;
    }
    final formatted = _formatTimeOfDay(picked);
    await db.setKv(
      isStart ? KvKeys.quietHoursStart : KvKeys.quietHoursEnd,
      formatted,
    );
    if (mounted) {
      setState(() {
        if (isStart) {
          _quietStart = formatted;
        } else {
          _quietEnd = formatted;
        }
      });
    }
  }

  Future<void> _refreshAutofill() async {
    final services = ref.read(appServicesProvider);
    final enabled = await services.vault.isAutofillEnabled();
    final granted = await NativeBridge.isAutofillServiceEnabled();
    if (!mounted) {
      return;
    }
    setState(() {
      _autofillEnabled = enabled;
      _autofillPermission = granted;
    });
  }

  Future<void> _refreshConflictPolicy() async {
    final db = ref.read(appServicesProvider).db;
    final policy =
        await db.getKv(KvKeys.conflictPolicy, defaultValue: 'keepBoth') ??
        'keepBoth';
    final maxSize =
        await db.getKv(KvKeys.maxReceiveFileSizeMb, defaultValue: '0') ?? '0';
    if (!mounted) {
      return;
    }
    if (!_maxFileSizeController.selection.isValid ||
        _maxFileSizeController.text.isEmpty) {
      _maxFileSizeController.text = maxSize;
    }
    setState(() {
      _conflictPolicy =
          const <String>{
            'keepBoth',
            'preferLocal',
            'preferRemote',
          }.contains(policy)
          ? policy
          : 'keepBoth';
    });
  }

  Future<void> _saveMaxFileSize() async {
    final parsed = int.tryParse(_maxFileSizeController.text.trim()) ?? -1;
    if (parsed < 0 || parsed > 1024 * 1024) {
      _snack('Введите целое число МБ (0 — без лимита)');
      return;
    }
    await ref
        .read(appServicesProvider)
        .db
        .setKv(KvKeys.maxReceiveFileSizeMb, '$parsed');
    _maxFileSizeController.text = '$parsed';
    _snack(
      parsed == 0
          ? 'Лимит размера принимаемого файла отключён.'
          : 'Лимит размера принимаемого файла: $parsed МБ.',
    );
  }

  Future<void> _exportSettingsBackup() async {
    if (_settingsBusy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    setState(() => _settingsBusy = true);
    try {
      final service = SettingsBackupService(db: services.db);
      final content = await service.exportJson(deviceName: services.deviceName);
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Сохранить резервную копию настроек LAN Sync',
        fileName: 'lan_sync_settings_backup.json',
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: 'application/json',
      );
      if (uri != null) {
        _snack('Настройки экспортированы: $uri');
      }
    } catch (error) {
      await _showMessage('Ошибка экспорта настроек', '$error');
    } finally {
      if (mounted) {
        setState(() => _settingsBusy = false);
      }
    }
  }

  Future<void> _importSettingsBackup() async {
    if (_settingsBusy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл резервной копии настроек (.json)',
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
      );
      if (file == null || !mounted) {
        return;
      }
      final bytes = await file.readAsBytes();
      final content = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Восстановить настройки из файла?'),
          content: const Text(
            'Текущие параметры лимитов, правила категорий, Ignore-список, доверенные Wi-Fi сети и настройки '
            'оформления/уведомлений/чата будут заменены данными из файла. Пароли, контакты и ключи Vault не затрагиваются.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Восстановить'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() => _settingsBusy = true);
      final service = SettingsBackupService(db: services.db);
      final sections = await service.importJson(content);
      await services.engine.reloadSettings();
      await _refreshAll();
      _snack('Настройки восстановлены из файла (разделов: $sections).');
    } on SettingsBackupException catch (error) {
      await _showMessage('Не удалось восстановить настройки', error.message);
    } catch (error) {
      await _showMessage('Не удалось восстановить настройки', '$error');
    } finally {
      if (mounted) {
        setState(() => _settingsBusy = false);
      }
    }
  }

  Future<void> _setConflictPolicy(String value) async {
    await ref.read(appServicesProvider).db.setKv(KvKeys.conflictPolicy, value);
    if (mounted) {
      setState(() => _conflictPolicy = value);
    }
  }

  Future<void> _setAutofillEnabled(bool value) async {
    final services = ref.read(appServicesProvider);
    if (value) {
      final ok = await requireReauth(
        context,
        ref,
        reason: 'Подтвердите личность, чтобы включить автозаполнение паролей в других приложениях',
      );
      if (!ok || !mounted) {
        return;
      }
    }
    await services.vault.setAutofillEnabled(value);
    final granted = await NativeBridge.isAutofillServiceEnabled();
    if (!mounted) {
      return;
    }
    setState(() {
      _autofillEnabled = value;
      _autofillPermission = granted;
    });
    if (value && !granted) {
      await NativeBridge.openAutofillSettings();
    }
  }

  Future<void> _connectToP2pOwner(WifiDirectConnection connection) async {
    final ip = connection.groupOwnerAddress;
    if (ip == null || ip.trim().isEmpty) {
      _snack('IP владельца группы ещё не определён.');
      return;
    }
    final services = ref.read(appServicesProvider);
    services.discovery.addManualEndpoint(
      ip: ip,
      port: LanSyncPort.defaultPort,
      name: 'Wi-Fi Direct',
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _ipController.text = ip;
      _portController.text = '${LanSyncPort.defaultPort}';
      _p2pStatus =
          'IP владельца группы $ip добавлен как ручная точка подключения. На владельце группы создайте QR/6-значный код, затем введите код и нажмите «Сопрячь по 6-значному коду».';
    });
    _snack('IP владельца группы $ip подставлен в поле подключения.');
  }

  Future<void> _refreshAppearance() async {
    final db = ref.read(appServicesProvider).db;
    final language =
        await db.getKv(KvKeys.appLanguage, defaultValue: AppLanguage.system) ??
        AppLanguage.system;
    final themeMode =
        await db.getKv(KvKeys.appThemeMode, defaultValue: 'system') ?? 'system';
    final accent =
        await db.getKv(KvKeys.appAccent, defaultValue: 'teal') ?? 'teal';
    if (!mounted) {
      return;
    }
    setState(() {
      _language = AppLanguage.values.contains(language)
          ? language
          : AppLanguage.system;
      _themeMode = const <String>{'system', 'light', 'dark'}.contains(themeMode)
          ? themeMode
          : 'system';
      _accent = lanSyncAccentColors.containsKey(accent) ? accent : 'teal';
    });
  }

  Future<void> _setLanguage(String value) async {
    final db = ref.read(appServicesProvider).db;
    await db.setKv(KvKeys.appLanguage, value);
    if (mounted) {
      setState(() => _language = value);
    }
  }

  Future<void> _setThemeMode(String value) async {
    final db = ref.read(appServicesProvider).db;
    await db.setKv(KvKeys.appThemeMode, value);
    if (mounted) {
      setState(() => _themeMode = value);
    }
  }

  Future<void> _setAccent(String value) async {
    final db = ref.read(appServicesProvider).db;
    await db.setKv(KvKeys.appAccent, value);
    if (mounted) {
      setState(() => _accent = value);
    }
  }

  Future<void> _setMirroringEnabled(AppServices services, bool value) async {
    await services.notificationMirror.setMirroringEnabled(value);
    if (mounted) {
      setState(() {
        _mirrorEnabled = value;
      });
    }
  }

  Future<void> _setMirrorImportantOnly(AppServices services, bool value) async {
    await services.notificationMirror.setImportantOnlyEnabled(value);
    if (mounted) {
      setState(() => _mirrorImportantOnly = value);
    }
  }

  Future<void> _refreshNotificationMirror() async {
    final services = ref.read(appServicesProvider);
    final enabled = await services.notificationMirror.isMirroringEnabled();
    final granted = await services.notificationMirror
        .isListenerPermissionGranted();
    final importantOnly = await services.notificationMirror
        .isImportantOnlyEnabled();
    final ignores = (await services.notificationMirror.ignoredPatterns()).join(
      ', ',
    );
    if (!mounted) {
      return;
    }
    if (!_notificationIgnoreController.selection.isValid ||
        _notificationIgnoreController.text.isEmpty) {
      _notificationIgnoreController.text = ignores;
    }
    setState(() {
      _mirrorEnabled = enabled;
      _mirrorPermission = granted;
      _mirrorImportantOnly = importantOnly;
    });
  }

  Future<void> _saveNotificationIgnores() async {
    await ref
        .read(appServicesProvider)
        .notificationMirror
        .setIgnoredPatterns(_notificationIgnoreController.text);
    final normalized =
        (await ref
                .read(appServicesProvider)
                .notificationMirror
                .ignoredPatterns())
            .join(', ');
    _notificationIgnoreController.text = normalized;
    _snack(
      normalized.isEmpty
          ? 'Фильтр уведомлений очищен — зеркалируются все приложения.'
          : 'Фильтр сохранён: игнорируются $normalized.',
    );
  }

  Future<void> _refreshWifiDirect() async {
    final services = ref.read(appServicesProvider);
    if (!services.wifiDirect.isSupported) {
      return;
    }
    final info = await services.wifiDirect.connectionInfo();
    if (!mounted) {
      return;
    }
    setState(() {
      _p2pConnection = info;
    });
  }

  Future<void> _discoverWifiDirect() async {
    if (_p2pBusy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    setState(() {
      _p2pBusy = true;
      _p2pSearched = true;
      _p2pStatus = 'Запрос разрешений и поиск устройств Wi-Fi Direct…';
    });
    try {
      final granted = await services.wifiDirect.requestPermissions();
      if (!granted) {
        if (mounted) {
          setState(() {
            _p2pStatus = 'Подтвердите запрос разрешений «Устройства рядом» и «Местоположение», затем снова нажмите «Найти устройства».';
          });
        }
        return;
      }
      final peers = await services.wifiDirect.discover(timeoutSeconds: 6);
      final info = await services.wifiDirect.connectionInfo();
      if (!mounted) {
        return;
      }
      setState(() {
        _p2pPeers = peers;
        _p2pConnection = info;
        _p2pStatus = peers.isEmpty
            ? 'Устройства Wi-Fi Direct не найдены. Убедитесь, что на втором устройстве включён Wi-Fi.'
            : 'Найдено устройств: ${peers.length}.';
      });
    } on WifiDirectException catch (error) {
      if (mounted) {
        setState(() => _p2pStatus = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _p2pStatus = 'Ошибка Wi-Fi Direct: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _p2pBusy = false);
      }
    }
  }

  Future<void> _connectWifiDirect(WifiDirectPeer peer) async {
    if (_p2pBusy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    setState(() {
      _p2pBusy = true;
      _p2pStatus = 'Подключение к ${peer.name} (${peer.address})…';
    });
    try {
      await services.wifiDirect.connect(peer.address);
      await Future<void>.delayed(const Duration(seconds: 3));
      await _refreshWifiDirect();
      if (!mounted) {
        return;
      }
      setState(() {
        _p2pStatus = _p2pConnection.connected
            ? 'P2P-соединение установлено. IP владельца группы: ${_p2pConnection.groupOwnerAddress ?? 'уточняется'}.'
            : 'Запрос на подключение отправлен. Подтвердите подключение на втором устройстве.';
      });
    } on WifiDirectException catch (error) {
      if (mounted) {
        setState(() => _p2pStatus = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _p2pStatus = 'Ошибка подключения: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _p2pBusy = false);
      }
    }
  }

  Future<void> _disconnectWifiDirect() async {
    final services = ref.read(appServicesProvider);
    final ownerIp = _p2pConnection.groupOwnerAddress;
    try {
      await services.wifiDirect.disconnect();
      if (ownerIp != null && ownerIp.isNotEmpty) {
        services.discovery.removeManualEndpoint(
          ownerIp,
          LanSyncPort.defaultPort,
        );
      }
      await _refreshWifiDirect();
      if (mounted) {
        setState(() => _p2pStatus = 'P2P-соединение разорвано.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _p2pStatus = 'Ошибка отключения: $error');
      }
    }
  }

  void _syncDevice(PairedDevice device) {
    final services = ref.read(appServicesProvider);
    try {
      final deviceId = CryptoService.deviceIdFromPublicKey(
        base64Decode(device.publicKey),
      );
      unawaited(services.engine.syncNow(peerId: deviceId));
      _snack('Синхронизация с ${device.name} запущена.');
    } catch (error) {
      _snack('Не удалось запустить синхронизацию: $error');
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

  Future<void> _showMessage(String title, String message) async {
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Сопряжение
  // ---------------------------------------------------------------------------

  Future<void> _createOffer() async {
    if (_pairingBusy) {
      return;
    }
    setState(() {
      _pairingBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final offer = await services.pairing.createOffer();
      if (!mounted) {
        return;
      }
      _offerTimer?.cancel();
      _offerTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          return;
        }
        final current = _offer;
        if (current == null || current.isExpiredAt(DateTime.now())) {
          _offerTimer?.cancel();
          setState(() {
            _offer = null;
          });
        } else {
          setState(() {});
        }
      });
      if (mounted) {
        setState(() {
          _offer = offer;
        });
      }
    } catch (error) {
      await _showMessage('Не удалось создать QR-код', '$error');
    } finally {
      if (mounted) {
        setState(() {
          _pairingBusy = false;
        });
      }
    }
  }

  Future<void> _scanQrAndPair() async {
    if (_pairingBusy) {
      return;
    }
    final raw = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const _QrScannerDialog(),
    );
    if (raw == null || raw.isEmpty || !mounted) {
      return;
    }
    setState(() {
      _pairingBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final result = await services.pairing.pairWithQr(raw);
      _snack(
        'Сопряжено с ${result.name} (${result.ip}:${result.port}). Ключи сохранены (TOFU).',
      );
    } on PairingException catch (error) {
      await _showMessage('Ошибка сопряжения', error.message);
    } catch (error) {
      await _showMessage('Ошибка сопряжения', '$error');
    } finally {
      if (mounted) {
        setState(() {
          _pairingBusy = false;
        });
      }
    }
  }

  Future<void> _pairWithCode() async {
    if (_pairingBusy) {
      return;
    }
    final host = _ipController.text.trim();
    final port =
        int.tryParse(_portController.text.trim()) ?? LanSyncPort.defaultPort;
    final code = _codeController.text.trim();
    if (host.isEmpty) {
      _snack('Введите IP-адрес ПК');
      return;
    }
    if (code.length != 6) {
      _snack('Введите 6-значный код с экрана ПК');
      return;
    }
    setState(() {
      _pairingBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final result = await services.pairing.pairWithCode(
        host: host,
        port: port,
        code: code,
      );
      _codeController.clear();
      _snack('Сопряжено с ${result.name} (${result.ip}:${result.port}).');
    } on PairingException catch (error) {
      await _showMessage('Ошибка сопряжения по коду', error.message);
    } catch (error) {
      await _showMessage('Ошибка сопряжения по коду', '$error');
    } finally {
      if (mounted) {
        setState(() {
          _pairingBusy = false;
        });
      }
    }
  }

  Future<void> _connectManual() async {
    final host = _ipController.text.trim();
    final port =
        int.tryParse(_portController.text.trim()) ?? LanSyncPort.defaultPort;
    if (host.isEmpty) {
      _snack('Введите IP-адрес устройства');
      return;
    }
    final services = ref.read(appServicesProvider);
    services.discovery.addManualEndpoint(ip: host, port: port, name: host);
    _snack(
      'Запущено подключение к $host:$port. Статус отображается на дашборде.',
    );
    unawaited(services.engine.syncNow(manualHost: host, manualPort: port));
  }

  Future<void> _revokeDevice(PairedDevice device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Отозвать доступ устройства?'),
        content: Text(
          'Устройство «${device.name}» будет удалено из списка сопряжённых. '
          'Повторное подключение потребует нового QR-сопряжения.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Отозвать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final services = ref.read(appServicesProvider);
    await services.db.deletePairedDevice(device.id);
    try {
      final publicKey = base64Decode(device.publicKey);
      final deviceId = CryptoService.deviceIdFromPublicKey(publicKey);
      await services.server.disconnectDevice(deviceId);
    } catch (_) {
      // Ключ мог быть повреждён — запись всё равно удалена.
    }
    try {
      await services.db.addLog(
        category: 'system',
        fileName: device.name,
        direction: 'local',
        status: SyncLogStatus.success.name,
        message: 'Доступ устройства «${device.name}» отозван.',
      );
    } catch (_) {}
    _snack('Доступ устройства «${device.name}» отозван.');
  }

  // ---------------------------------------------------------------------------
  // Доверенные сети, диагностика, Recovery Key
  // ---------------------------------------------------------------------------

  Future<void> _refreshNetwork() async {
    final services = ref.read(appServicesProvider);
    final status = await services.discovery.getTrustedNetworkStatus();
    final trustedOnlyRaw = await services.db.getKv(
      KvKeys.trustedOnlyMode,
      defaultValue: 'false',
    );
    if (mounted) {
      setState(() {
        _networkStatus = status;
        _trustedOnly = trustedOnlyRaw == 'true';
      });
    }
  }

  Future<void> _setTrustedOnly(bool value) async {
    final services = ref.read(appServicesProvider);
    await services.db.setKv(KvKeys.trustedOnlyMode, value ? 'true' : 'false');
    await _refreshNetwork();
  }

  Future<void> _addCurrentNetwork() async {
    final status = await ref
        .read(appServicesProvider)
        .discovery
        .getTrustedNetworkStatus();
    final ssid = status.ssid;
    if (!status.wifiConnected || ssid == null || ssid.isEmpty) {
      _snack(
        'Не удалось определить SSID текущей Wi-Fi сети. Проверьте подключение и разрешение «Местоположение».',
      );
      return;
    }
    final services = ref.read(appServicesProvider);
    await services.db.addTrustedNetwork(ssid: ssid, bssid: status.bssid ?? '');
    await _refreshNetwork();
    _snack('Сеть «$ssid» добавлена в доверенные.');
  }

  Future<void> _runDiagnostics() async {
    if (_diagnosticsBusy) {
      return;
    }
    setState(() {
      _diagnosticsBusy = true;
    });
    try {
      final services = ref.read(appServicesProvider);
      final report = await services.diagnostics.runDiagnostics();
      if (mounted) {
        setState(() {
          _report = report;
        });
      }
    } catch (error) {
      _snack('Ошибка диагностики: $error');
    } finally {
      if (mounted) {
        setState(() {
          _diagnosticsBusy = false;
        });
      }
    }
  }

  Future<void> _refreshVaultStatus() async {
    final services = ref.read(appServicesProvider);
    final initialized = await services.vault.isInitialized();
    final confirmed = await services.vault.isRecoveryKeyConfirmed();
    final hasKey = await services.vault.hasRecoveryKey();
    if (mounted) {
      setState(() {
        _vaultInitialized = initialized;
        _recoveryConfirmed = confirmed;
        _hasRecoveryKey = hasKey;
        _vaultStatusLoaded = true;
      });
    }
  }

  Future<void> _refreshAutoStart() async {
    final services = ref.read(appServicesProvider);
    if (!services.isWindows) {
      return;
    }
    final enabled = await services.trayService.refreshAutoStartState();
    if (mounted) {
      setState(() {
        _autoStart = enabled;
      });
    }
  }

  Future<void> _regenerateRecoveryKey() async {
    final services = ref.read(appServicesProvider);
    if (!await services.vault.isInitialized()) {
      _snack(
        'Сначала создайте хранилище паролей в разделе «Пароли и контакты».',
      );
      return;
    }
    if (!mounted) {
      return;
    }
    if (_hasRecoveryKey) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Создать новый ключ восстановления?'),
          content: const Text(
            'Старая фраза Recovery Key перестанет действовать. Новый ключ нужно будет сохранить и подтвердить.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Создать новый ключ'),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        return;
      }
    }
    try {
      final key = await services.vault.regenerateRecoveryKey();
      await _showRecoveryKeyDialog(key);
    } on VaultException catch (error) {
      await _showMessage('Ошибка ключа восстановления', error.message);
    } catch (error) {
      await _showMessage('Ошибка ключа восстановления', '$error');
    }
  }

  Future<void> _showRecoveryKeyDialog(RecoveryKey key) async {
    final services = ref.read(appServicesProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.key_rounded),
        title: const Text('Ключ восстановления Vault'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Сохраните 25 слов в надёжном месте (бумага или менеджер паролей). '
                'Ключ нужен для расшифровки хранилища паролей при утрате устройства или переустановке ОС.',
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  key.printableKey,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SelectableText(
                'Фраза одной строкой: ${key.phrase}',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text(
                'Отпечаток: ${key.verifier.substring(0, 16)}…',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: <Widget>[
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.check_rounded),
            label: const Text('Я сохранил(а) ключ'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await services.vault.confirmRecoveryKeySaved();
      await _refreshVaultStatus();
      _snack('Ключ восстановления подтверждён.');
    }
  }

  Future<void> _unlockWithPhrase() async {
    final phrase = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const _RecoveryPhraseDialog(),
    );
    if (phrase == null || phrase.trim().isEmpty) {
      return;
    }
    try {
      final services = ref.read(appServicesProvider);
      await services.vault.unlockWithRecoveryKey(phrase);
      await _refreshVaultStatus();
      _snack('Доступ к хранилищу паролей восстановлен по Recovery Key.');
    } on VaultException catch (error) {
      await _showMessage('Не удалось восстановить доступ', error.message);
    } catch (error) {
      await _showMessage('Не удалось восстановить доступ', '$error');
    }
  }

  Future<void> _changePin() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => const _ChangePinDialog(),
    );
    if (changed == true) {
      _snack('PIN-код изменён.');
    }
  }

  Future<void> _setLockTimeout(int? minutes) async {
    if (minutes == null) {
      return;
    }
    await ref.read(appServicesProvider).auth.setLockTimeoutMinutes(minutes);
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final pairedDevices =
        ref.watch(pairedDevicesProvider).asData?.value ??
        const <PairedDevice>[];
    final trustedNetworks =
        ref.watch(trustedNetworksProvider).asData?.value ??
        const <TrustedNetwork>[];
    final authState =
        ref.watch(authStateProvider).asData?.value ?? services.auth.state;
    final offer = _offer;
    ref.listen<SettingsFocusRequest?>(settingsFocusProvider, (previous, next) {
      if (next == null) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollToSection(next.section);
        }
      });
    });

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        _anchor('appearance', _buildAppearanceSection(theme)),
        KeyedSubtree(
          key: _sectionKey('pairing'),
          child: const _SectionHeader(
            icon: Icons.qr_code_2_rounded,
            title: 'Сопряжение устройств',
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Весь трафик в локальной сети строго зашифрован (E2EE: X25519 + Ed25519 + AES-256-GCM). '
                  'Сопряжение по QR или 6-значному коду подтверждает владение ключами взаимной подписью (challenge-response) и сохраняет отпечаток ключа (TOFU).',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                if (services.isWindows) ...<Widget>[
                  Text(
                    'Сопряжение с Android (ПК создаёт QR-код)',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (offer == null || offer.isExpiredAt(DateTime.now()))
                    FilledButton.icon(
                      onPressed: _pairingBusy ? null : _createOffer,
                      icon: const Icon(Icons.qr_code_2_rounded),
                      label: Text(
                        _pairingBusy
                            ? 'Создание…'
                            : 'Создать QR-код и 6-значный код',
                      ),
                    )
                  else
                    Wrap(
                      spacing: 20,
                      runSpacing: 16,
                      crossAxisAlignment: WrapCrossAlignment.start,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: QrImageView(
                            data: offer.qrData,
                            version: QrVersions.auto,
                            size: 220,
                            backgroundColor: Colors.white,
                          ),
                        ),
                        SizedBox(
                          width: 250,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Резервный 6-значный код',
                                style: theme.textTheme.bodySmall,
                              ),
                              SelectableText(
                                offer.code,
                                style: theme.textTheme.displaySmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 6,
                                  color: scheme.primary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SelectableText(
                                'IP: ${offer.ip}\nПорт: ${offer.port}\nУстройство: ${offer.name}',
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Действует ещё ${offer.remainingAt(DateTime.now()).inSeconds} с (всего 2 минуты).',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.error,
                                ),
                              ),
                              const SizedBox(height: 10),
                              OutlinedButton.icon(
                                onPressed: _pairingBusy ? null : _createOffer,
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Обновить QR'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 8),
                ],
                if (services.isAndroid) ...<Widget>[
                  Text(
                    'Сопряжение с ПК (сканирование QR на ПК)',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _pairingBusy ? null : _scanQrAndPair,
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: Text(
                          _pairingBusy
                              ? 'Сопряжение…'
                              : 'Сканировать QR-код на ПК',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pairingBusy ? null : _pairWithCode,
                        icon: const Icon(Icons.password_rounded),
                        label: const Text('Сопрячь по 6-значному коду'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Для входа по коду укажите IP и порт ПК (из QR на экране ПК) и 6-значный код. Поля IP/порта — ниже.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  'Подключение по IP вручную',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SizedBox(
                      width: 200,
                      child: TextField(
                        controller: _ipController,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(
                          labelText: context.tr('IP-адрес ПК/телефона'),
                          hintText: '192.168.1.10',
                          prefixIcon: Icon(Icons.lan_outlined),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 130,
                      child: TextField(
                        controller: _portController,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: context.tr('Порт'),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: TextField(
                        controller: _codeController,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        decoration: InputDecoration(
                          labelText: context.tr('6-значный код'),
                          counterText: '',
                        ),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _connectManual,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Подключить ПК по IP вручную'),
                    ),
                  ],
                ),
                const Divider(),
                Text(
                  'Сопряжённые устройства (${pairedDevices.length})',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (pairedDevices.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Список пуст. Сопрягите устройства по QR-коду или 6-значному коду.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (final device in pairedDevices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      child: Icon(
                        device.platform == DevicePlatform.android.name
                            ? Icons.phone_android_rounded
                            : Icons.computer_rounded,
                      ),
                    ),
                    title: Text(device.name),
                    subtitle: Text(
                      '${DevicePlatformX.parse(device.platform).label} · '
                      '${device.lastIp.isEmpty ? 'IP ещё не известен' : '${device.lastIp}:${device.port}'}\n'
                      'Ключ Ed25519: ${_shortKey(device.publicKey)} · сопряжено ${formatDateTime(device.pairedAt)}',
                    ),
                    isThreeLine: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        IconButton(
                          tooltip: context.tr('Синхронизировать с устройством'),
                          icon: const Icon(Icons.sync_rounded),
                          onPressed: () => _syncDevice(device),
                        ),
                        IconButton(
                          tooltip: context.tr('Отозвать доступ'),
                          icon: Icon(
                            Icons.link_off_rounded,
                            color: scheme.error,
                          ),
                          onPressed: () => _revokeDevice(device),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        KeyedSubtree(
          key: _sectionKey('trustedNetworks'),
          child: const _SectionHeader(
            icon: Icons.wifi_lock_rounded,
            title: 'Доверенные Wi-Fi сети',
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _networkStatus?.message ?? 'Проверка текущей Wi-Fi сети… (SSID/BSSID требуют разрешения «Местоположение» на Android)',
                  style: theme.textTheme.bodyMedium,
                ),
                if (_networkStatus != null && _networkStatus!.wifiConnected)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'SSID: ${_networkStatus!.ssid ?? 'не определён'} · BSSID: ${(_networkStatus!.bssid ?? '').isEmpty ? '—' : _networkStatus!.bssid} · IP: ${_networkStatus!.ip ?? '—'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: <Widget>[
                    OutlinedButton.icon(
                      onPressed: _refreshNetwork,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Обновить'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _addCurrentNetwork,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Добавить текущую сеть в доверенные'),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Автосинхронизация только в доверенных сетях',
                  ),
                  subtitle: const Text(
                    'Защищает от запуска автосинхронизации в публичных Wi-Fi сетях (проверка SSID/BSSID).',
                  ),
                  value: _trustedOnly,
                  onChanged: _setTrustedOnly,
                ),
                if (trustedNetworks.isEmpty)
                  Text(
                    'Доверенные сети не добавлены.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                for (final network in trustedNetworks)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.wifi_rounded),
                    title: Text(network.ssid),
                    subtitle: Text(
                      network.bssid.isEmpty
                          ? 'BSSID не указан'
                          : network.bssid.toUpperCase(),
                    ),
                    trailing: IconButton(
                      tooltip: context.tr('Удалить из доверенных'),
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: () =>
                          services.db.removeTrustedNetwork(network.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
        KeyedSubtree(
          key: _sectionKey('securityLock'),
          child: const _SectionHeader(
            icon: Icons.fingerprint_rounded,
            title: 'Биометрия, PIN и автоблокировка',
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Вход по биометрии'),
                  subtitle: Text(
                    authState.biometricAvailable
                        ? 'Доступно: Android BiometricPrompt / Windows Hello. Резервный вход — всегда PIN-код.'
                        : 'Биометрический датчик не найден или не настроен. Используется резервный PIN-код.',
                  ),
                  value:
                      authState.biometricEnabled &&
                      authState.biometricAvailable,
                  onChanged: authState.biometricAvailable
                      ? (value) => services.auth.setBiometricsEnabled(value)
                      : null,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 20,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Автоблокировка при возврате из фона',
                          style: theme.textTheme.bodyMedium,
                        ),
                        DropdownButton<int>(
                          value:
                              const <int>{
                                0,
                                1,
                                5,
                              }.contains(authState.lockTimeoutMinutes)
                              ? authState.lockTimeoutMinutes
                              : 1,
                          items: const <DropdownMenuItem<int>>[
                            DropdownMenuItem<int>(
                              value: 0,
                              child: Text('Сразу'),
                            ),
                            DropdownMenuItem<int>(
                              value: 1,
                              child: Text('1 минута'),
                            ),
                            DropdownMenuItem<int>(
                              value: 5,
                              child: Text('5 минут'),
                            ),
                          ],
                          onChanged: _setLockTimeout,
                        ),
                      ],
                    ),
                    OutlinedButton.icon(
                      onPressed: _changePin,
                      icon: const Icon(Icons.pin_outlined),
                      label: const Text('Изменить PIN-код'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Экран блокировки и раздел «Пароли» защищены FLAG_SECURE на Android: скриншоты запрещены, содержимое скрыто в недавних задачах.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        KeyedSubtree(
          key: _sectionKey('recoveryKey'),
          child: const _SectionHeader(
            icon: Icons.key_rounded,
            title: 'Ключ восстановления Vault (Recovery Key)',
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (!_vaultStatusLoaded)
                  const LinearProgressIndicator()
                else ...<Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        _vaultInitialized &&
                                _hasRecoveryKey &&
                                _recoveryConfirmed
                            ? Icons.verified_rounded
                            : Icons.info_outline_rounded,
                        color:
                            _vaultInitialized &&
                                _hasRecoveryKey &&
                                _recoveryConfirmed
                            ? scheme.primary
                            : scheme.tertiary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          !_vaultInitialized
                              ? 'Хранилище паролей ещё не создано. Создайте его в разделе «Пароли и контакты» — Recovery Key будет сгенерирован автоматически.'
                              : !_hasRecoveryKey
                              ? 'Хранилище получено с сопряжённого устройства. Локальный ключ восстановления ещё не создан.'
                              : _recoveryConfirmed
                              ? 'Ключ восстановления создан и подтверждён. Храните 25 слов в надёжном месте.'
                              : 'Ключ восстановления создан, но не подтверждён. Сохраните его и подтвердите.',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Recovery Key — мнемоническая фраза из 25 слов (24 слова энтропии + контрольное слово). '
                    'Она разворачивает мастер-ключ Vault и позволяет восстановить базу паролей из резервного файла .lsyncvault.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _regenerateRecoveryKey,
                        icon: const Icon(Icons.key_rounded),
                        label: Text(
                          !_hasRecoveryKey
                              ? 'Создать ключ восстановления'
                              : 'Перегенерировать ключ',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _unlockWithPhrase,
                        icon: const Icon(Icons.lock_open_rounded),
                        label: const Text('Восстановить доступ по фразе'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        _anchor('notifications', _buildMirrorSection(theme, services)),
        if (services.isAndroid)
          _anchor('autofill', _buildAutofillSection(theme)),
        _anchor('conflict', _buildConflictPolicySection(theme)),
        _anchor('quietHours', _buildQuietHoursSection(theme)),
        _anchor('automation', const AutomationRulesSection()),
        if (services.wifiDirect.isSupported)
          _anchor('wifiDirect', _buildWifiDirectSection(theme)),
        KeyedSubtree(
          key: _sectionKey('diagnostics'),
          child: const _SectionHeader(
            icon: Icons.health_and_safety_outlined,
            title: 'Диагностика, разрешения и автозапуск',
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _diagnosticsBusy ? null : _runDiagnostics,
                      icon: Icon(
                        _diagnosticsBusy
                            ? Icons.hourglass_top_rounded
                            : Icons.network_check_rounded,
                      ),
                      label: Text(
                        _diagnosticsBusy ? 'Проверка…' : 'Диагностика сети',
                      ),
                    ),
                    if (services.isAndroid)
                      OutlinedButton.icon(
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (dialogContext) =>
                              const _PermissionsWizardDialog(),
                        ),
                        icon: const Icon(Icons.app_registration_rounded),
                        label: const Text('Мастер разрешений Android'),
                      ),
                  ],
                ),
                if (services.isWindows) ...<Widget>[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Автозапуск LAN Sync вместе с Windows'),
                    subtitle: const Text(
                      'launch_at_startup: запуск свёрнутым в системный трей.',
                    ),
                    value: _autoStart,
                    onChanged: (value) async {
                      final enabled = await services.trayService
                          .setAutoStartEnabled(value);
                      if (mounted) {
                        setState(() {
                          _autoStart = enabled;
                        });
                      }
                      _snack(
                        enabled
                            ? 'Автозапуск включён.'
                            : 'Автозапуск выключен.',
                      );
                    },
                  ),
                  Text(
                    'Брандмауэр Windows: запустите scripts\\setup_windows_firewall.ps1 от имени администратора — он открывает TCP 48720 и UDP 5353 только для профиля Private. '
                    'Закрытие окна сворачивает приложение в трей (меню: Открыть, Синхронизировать сейчас, Пауза / Возобновить, Выход).',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (services.isAndroid)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      'Фоновая служба dataSync с постоянным уведомлением запускается при старте приложения. Мастер разрешений поможет выдать уведомления, местоположение (SSID), контакты, камеру, доступ к файлам и отключить оптимизацию батареи.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (_report != null) ...<Widget>[
                  const Divider(),
                  _DiagnosticsReportView(report: _report!),
                ],
              ],
            ),
          ),
        ),
        _anchor('webAccess', _buildWebAccessSection(theme)),
        _anchor('relay', const RelayAccessSection()),
        _anchor('reliability', const ReliabilitySection()),
        _anchor('settingsBackup', _buildSettingsBackupSection(theme)),
        _anchor('updates', const UpdateSection()),
        const SizedBox(height: 24),
      ],
    );
  }

  String _shortKey(String publicKey) {
    if (publicKey.length <= 16) {
      return publicKey;
    }
    return '${publicKey.substring(0, 16)}…';
  }
}
