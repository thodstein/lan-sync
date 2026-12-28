/// Разделы настроек v2.0: удалённый доступ через relay, аудит безопасности,
/// резервные копии 3-2-1, самовосстановление, opt-in отчёты о сбоях и профили
/// скорости передачи.
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backup/backup_service.dart';
import '../../core/database/app_database.dart';
import '../../core/diagnostics/crash_reporting_service.dart';
import '../../core/security/security_audit_service.dart';
import '../../network/relay/relay_tunnel_service.dart';
import '../../network/transport/transfer_tuning.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../dashboard/cloud_mode_dialog.dart';
import 'backup_chain_dialog.dart';
import 'backup_schedule_section.dart';
import 'backup_targets_dialog.dart';

void _showSnack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

// ---------------------------------------------------------------------------
// Удалённый доступ через relay (NAT traversal)
// ---------------------------------------------------------------------------

class RelayAccessSection extends ConsumerStatefulWidget {
  const RelayAccessSection({super.key});

  @override
  ConsumerState<RelayAccessSection> createState() => _RelayAccessSectionState();
}

class _RelayAccessSectionState extends ConsumerState<RelayAccessSection> {
  final TextEditingController _urlController = TextEditingController();
  bool _enabled = false;
  bool _busy = false;
  bool _loaded = false;
  RelayTunnelStatus? _status;
  StreamSubscription<RelayTunnelStatus>? _subscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    final relay = ref.read(appServicesProvider).relay;
    final enabled = await relay.isEnabled();
    final url = await relay.relayUrl();
    _subscription ??= relay.statusStream.listen((status) {
      if (mounted) {
        setState(() => _status = status);
      }
    });
    if (!mounted) {
      return;
    }
    setState(() {
      _enabled = enabled;
      _urlController.text = url;
      _status = relay.status;
      _loaded = true;
    });
  }

  Future<void> _apply({bool? enabled}) async {
    if (_busy) {
      return;
    }
    final targetEnabled = enabled ?? _enabled;
    final url = _urlController.text.trim();
    if (targetEnabled && url.isEmpty) {
      _showSnack(context, 'Укажите URL relay-сервера (ws:// или wss://).');
      return;
    }
    setState(() => _busy = true);
    try {
      final relay = ref.read(appServicesProvider).relay;
      await relay.configure(enabled: targetEnabled, url: url);
      if (mounted) {
        setState(() {
          _enabled = targetEnabled;
          _status = relay.status;
        });
        _showSnack(
          context,
          targetEnabled
              ? 'Relay-туннель включён: устройства установят E2EE-соединение через $url.'
              : 'Relay-туннель выключен.',
        );
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось применить настройки relay: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
          child: Row(
            children: <Widget>[
              Icon(Icons.route_rounded, size: 20, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Удалённый доступ вне LAN (relay / NAT traversal)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: !_loaded
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Устройства устанавливают исходящие WebSocket-соединения к relay-серверу, который сводит их в комнату '
                        'по паре deviceId и прозрачно пересылает кадры. Поверх этого канала поднимается обычное E2EE-соединение '
                        'LAN Sync (X25519 + Ed25519 + AES-256-GCM) — relay не имеет ключей и не видит данные. '
                        'Собственный relay запускается командой: dart run tool/relay_server.dart --port 8787 (в интернете — за TLS, wss://).',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _urlController,
                        decoration: InputDecoration(
                          labelText: context.tr('URL relay-сервера'),
                          hintText: 'wss://relay.example.com/ws или ws://192.168.1.10:8787/ws',
                          prefixIcon: const Icon(Icons.link_rounded),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Включить удалённый доступ через relay',
                        ),
                        subtitle: const Text(
                          'Работает, когда устройства не видят друг друга напрямую (разные сети, мобильный интернет, CGNAT).',
                        ),
                        value: _enabled,
                        onChanged: _busy
                            ? null
                            : (value) => unawaited(_apply(enabled: value)),
                      ),
                      Row(
                        children: <Widget>[
                          Icon(
                            status?.running == true
                                ? Icons.check_circle_rounded
                                : Icons.info_outline_rounded,
                            size: 18,
                            color: status?.running == true
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              status?.running == true
                                  ? 'Туннель запущен · активных соединений: ${status!.activePeers}'
                                        '${status.lastError == null ? '' : ' · последняя ошибка: ${status.lastError}'}'
                                  : 'Туннель выключен',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : () => unawaited(_apply()),
                            icon: const Icon(Icons.save_outlined, size: 18),
                            label: const Text('Сохранить'),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Надёжность и доверие: аудит, бэкапы 3-2-1, самовосстановление, crash-отчёты
// ---------------------------------------------------------------------------

class ReliabilitySection extends ConsumerStatefulWidget {
  const ReliabilitySection({super.key});

  @override
  ConsumerState<ReliabilitySection> createState() => _ReliabilitySectionState();
}

class _ReliabilitySectionState extends ConsumerState<ReliabilitySection> {
  bool _loaded = false;
  bool _busy = false;
  bool _crashEnabled = false;
  TransportProfile _profile = TransportProfile.balanced;
  DateTime? _lastAuditAt;
  DateTime? _lastSelfHealAt;
  DateTime? _lastBackupAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    final services = ref.read(appServicesProvider);
    final profile = parseTransportProfile(
      await services.db.getKv(KvKeys.transportProfile),
    );
    final crash = await services.crashReporting.isEnabled();
    final lastAuditMs = int.tryParse(
      await services.db.getKv(KvKeys.securityAuditLastAt) ?? '',
    );
    final healAt = await services.selfHealing.lastRunAt();
    final backupMs = int.tryParse(
      await services.db.getKv(KvKeys.backupLastAt) ?? '',
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _profile = profile;
      _crashEnabled = crash;
      _lastAuditAt = lastAuditMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastAuditMs, isUtc: true);
      _lastSelfHealAt = healAt;
      _lastBackupAt = backupMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(backupMs, isUtc: true);
      _loaded = true;
    });
  }

  Future<void> _applyProfile(TransportProfile profile) async {
    setState(() => _profile = profile);
    try {
      final services = ref.read(appServicesProvider);
      final settings = settingsForProfile(profile);
      await services.db.updateSettings(
        AppSettingsCompanion(
          parallelTransfers: Value(settings.parallelTransfers),
          bandwidthLimitMbPerSec: Value(settings.bandwidthLimitMbPerSec),
        ),
      );
      await services.db.setKv(KvKeys.transportProfile, profile.name);
      await services.db.setKv(
        KvKeys.compressionEnabled,
        settings.compressionEnabled ? 'true' : 'false',
      );
      await services.engine.reloadSettings();
      if (!mounted) {
        return;
      }
      _showSnack(
        context,
        'Профиль скорости «${profile.label}»: ${profile.description}.',
      );
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось применить профиль скорости: $error');
      }
    }
  }

  Future<void> _runAudit() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final report = await ref.read(appServicesProvider).securityAudit.run();
      if (!mounted) {
        return;
      }
      await _showAuditReport(report);
      await _load();
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось выполнить аудит: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _showAuditReport(SecurityAuditReport report) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Color colorFor(AuditSeverity severity) {
      switch (severity) {
        case AuditSeverity.ok:
          return scheme.primary;
        case AuditSeverity.info:
          return scheme.onSurfaceVariant;
        case AuditSeverity.warning:
          return scheme.tertiary;
        case AuditSeverity.critical:
          return scheme.error;
      }
    }

    IconData iconFor(AuditSeverity severity) {
      switch (severity) {
        case AuditSeverity.ok:
          return Icons.check_circle_rounded;
        case AuditSeverity.info:
          return Icons.info_outline_rounded;
        case AuditSeverity.warning:
          return Icons.warning_amber_rounded;
        case AuditSeverity.critical:
          return Icons.error_rounded;
      }
    }

    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.health_and_safety_rounded),
        title: const Text('Аудит безопасности и надёжности'),
        content: SizedBox(
          width: 640,
          height: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: <Widget>[
                    Text(
                      '${report.score}',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '/ 100',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        'Оценка: ${report.grade} · предупреждений: ${report.warningCount}, критичных: ${report.criticalCount}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.separated(
                  itemCount: report.items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = report.items[index];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        iconFor(item.severity),
                        color: colorFor(item.severity),
                      ),
                      title: Text(item.title),
                      subtitle: Text(
                        item.recommendation == null
                            ? item.details
                            : '${item.details}\nРекомендация: ${item.recommendation}',
                        style: theme.textTheme.bodySmall,
                      ),
                      isThreeLine: item.recommendation != null,
                    );
                  },
                ),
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
  }

  Future<void> _runSelfHeal() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final report = await ref.read(appServicesProvider).selfHealing.run();
      if (!mounted) {
        return;
      }
      _showSnack(
        context,
        report.isHealthy
            ? 'Самовосстановление: проверка целостности пройдена, проблем не найдено.'
            : 'Самовосстановление: проблем ${report.issues.length}, исправлено ${report.repaired}. '
                  '${report.issues.isEmpty ? '' : report.issues.first}',
      );
      await _load();
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Ошибка самовосстановления: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _toggleCrashReports(bool value) async {
    await ref.read(appServicesProvider).crashReporting.setEnabled(value);
    if (mounted) {
      setState(() => _crashEnabled = value);
      _showSnack(
        context,
        value
            ? 'Локальные отчёты о сбоях включены (opt-in): данные никуда не отправляются автоматически.'
            : 'Отчёты о сбоях выключены.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.verified_user_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Надёжность и доверие (шифрование, аудит, бэкапы 3-2-1)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: !_loaded
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            services.dbEncryption.encrypted
                                ? Icons.lock_rounded
                                : Icons.lock_open_rounded,
                            color: services.dbEncryption.encrypted
                                ? scheme.primary
                                : scheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'База данных: ${services.dbEncryption.summary}',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ключ SQLCipher хранится в защищённом хранилище ОС; при обновлении существующая база автоматически перешифровывается. '
                        'Аудит проверяет шифрование, блокировку, Vault, утечки, сеть, бэкапы и обновления.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          FilledButton.tonalIcon(
                            onPressed: _busy ? null : _runAudit,
                            icon: const Icon(Icons.health_and_safety_outlined),
                            label: const Text('Аудит безопасности'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _runSelfHeal,
                            icon: const Icon(Icons.build_circle_outlined),
                            label: const Text('Самовосстановление'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await showDialog<void>(
                                context: context,
                                builder: (_) => const _BackupsDialog(),
                              );
                              await _load();
                            },
                            icon: const Icon(Icons.backup_outlined),
                            label: const Text('Резервные копии 3-2-1'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => unawaited(
                              showDialog<void>(
                                context: context,
                                builder: (_) => const CloudModeDialog(),
                              ),
                            ),
                            icon: const Icon(Icons.cloud_outlined),
                            label: const Text('Облачный режим'),
                          ),
                        ],
                      ),
                      if (_lastAuditAt != null ||
                          _lastSelfHealAt != null ||
                          _lastBackupAt != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            <String>[
                              if (_lastAuditAt != null)
                                'Аудит: ${formatDateTime(_lastAuditAt!.toLocal())}',
                              if (_lastSelfHealAt != null)
                                'Самовосстановление: ${formatDateTime(_lastSelfHealAt!.toLocal())}',
                              if (_lastBackupAt != null)
                                'Бэкап: ${formatDateTime(_lastBackupAt!.toLocal())}',
                            ].join(' · '),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      const Divider(height: 26),
                      Text(
                        'Скорость передачи (дельта-блоки, gzip, параллельные потоки)',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: DropdownButtonFormField<TransportProfile>(
                              initialValue: _profile,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Профиль скорости',
                                prefixIcon: Icon(Icons.speed_rounded),
                              ),
                              items: <DropdownMenuItem<TransportProfile>>[
                                for (final profile in TransportProfile.values)
                                  DropdownMenuItem<TransportProfile>(
                                    value: profile,
                                    child: Text(
                                      '${profile.label} — ${profile.description}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  unawaited(_applyProfile(value));
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 26),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Локальные отчёты о сбоях (opt-in)'),
                        subtitle: const Text(
                          'При включении ошибки Flutter/Dart сохраняются в локальный журнал; отчёт можно скопировать и отправить разработчику вручную.',
                        ),
                        value: _crashEnabled,
                        onChanged: _toggleCrashReports,
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) => const _CrashReportsDialog(),
                          ),
                          icon: const Icon(Icons.bug_report_outlined),
                          label: const Text('Открыть отчёты о сбоях'),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
        const BackupScheduleSection(),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог резервных копий 3-2-1
// ---------------------------------------------------------------------------

class _BackupsDialog extends ConsumerStatefulWidget {
  const _BackupsDialog();

  @override
  ConsumerState<_BackupsDialog> createState() => _BackupsDialogState();
}

class _BackupsDialogState extends ConsumerState<_BackupsDialog> {
  final TextEditingController _secondary = TextEditingController();
  final TextEditingController _tertiary = TextEditingController();
  List<BackupFileInfo> _backups = const <BackupFileInfo>[];
  int _retention = BackupService.defaultRetentionCount;
  bool _busy = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _secondary.dispose();
    _tertiary.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final backup = ref.read(appServicesProvider).backup;
    final secondary = await backup.secondaryDirectoryPath();
    final tertiary = await backup.tertiaryDirectoryPath();
    final retention = await backup.retentionCount();
    final list = await backup.listBackups();
    if (!mounted) {
      return;
    }
    setState(() {
      _secondary.text = secondary;
      _tertiary.text = tertiary;
      _retention = retention;
      _backups = list;
      _loaded = true;
    });
  }

  Future<void> _pickDirectory(TextEditingController controller) async {
    try {
      final directory = await FilePicker.pickDirectory(
        dialogTitle:
            'Выберите папку для резервных копий (второе/внешнее хранилище)',
      );
      if (directory == null) {
        return;
      }
      String path = directory.path;
      if (directory.scheme == 'file') {
        path = directory.toFilePath();
      } else if (path.startsWith('file://')) {
        path = Uri.decodeComponent(directory.path);
      }
      if (mounted) {
        setState(() => controller.text = path);
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось выбрать папку: $error');
      }
    }
  }

  Future<void> _saveConfig() async {
    await ref
        .read(appServicesProvider)
        .backup
        .configure(
          secondaryDir: _secondary.text.trim(),
          tertiaryDir: _tertiary.text.trim(),
          retentionCount: _retention,
        );
    if (mounted) {
      _showSnack(context, 'Настройки резервного копирования сохранены.');
    }
  }

  Future<String?> _askPassphrase({
    required String title,
    required String actionLabel,
  }) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.password_rounded),
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text(
                'Парольная фраза (минимум 8 символов) шифрует резервную копию (PBKDF2-HMAC-SHA256 + AES-256-GCM). '
                'Без неё восстановление невозможно — сохраните её отдельно.',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.tr('Парольная фраза'),
                  prefixIcon: const Icon(Icons.key_rounded),
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
    return result;
  }

  Future<void> _createBackup() async {
    if (_busy) {
      return;
    }
    await _saveConfig();
    final passphrase = await _askPassphrase(
      title: 'Создание резервной копии 3-2-1',
      actionLabel: 'Создать',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(appServicesProvider)
          .backup
          .createBackup(passphrase: passphrase);
      if (!mounted) {
        return;
      }
      final externalUploads = result.externalUploads;
      final externalOk = externalUploads.where((upload) => upload.ok).length;
      final externalFailed = externalUploads.length - externalOk;
      String? firstExternalError;
      for (final upload in externalUploads) {
        if (!upload.ok && upload.error != null && upload.error!.isNotEmpty) {
          firstExternalError = upload.error;
          break;
        }
      }
      final externalSummary = externalUploads.isEmpty
          ? ''
          : ' Внешние хранилища: успешно $externalOk, с ошибками $externalFailed.'
                '${firstExternalError == null ? '' : ' Первая ошибка: $firstExternalError.'}';
      _showSnack(
        context,
        'Резервная копия создана: копий ${result.copyCount}, размер ${formatBytes(result.sizeBytes)}. Файл: ${result.fileName}.$externalSummary',
      );
      await _reload();
    } on BackupException catch (error) {
      if (mounted) {
        _showSnack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Не удалось создать резервную копию: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _restore(BackupFileInfo info) async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restore_rounded),
        title: const Text('Восстановить данные из копии?'),
        content: Text(
          'Текущие настройки, правила, контакты, чат и записи Vault будут заменены содержимым копии ${info.fileName} '
          'от ${formatDateTime(info.createdAt.toLocal())}. После восстановления перезапустите приложение.',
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
    final passphrase = await _askPassphrase(
      title: 'Парольная фраза резервной копии',
      actionLabel: 'Восстановить',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(appServicesProvider)
          .backup
          .restoreBackup(filePath: info.path, passphrase: passphrase);
      if (!mounted) {
        return;
      }
      _showSnack(
        context,
        'Данные восстановлены: таблиц ${result.tablesRestored}, строк ${result.rowsRestored}. Перезапустите LAN Sync, чтобы применить изменения.',
      );
      await _reload();
    } on BackupException catch (error) {
      if (mounted) {
        _showSnack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _showSnack(context, 'Ошибка восстановления: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.backup_outlined),
      title: const Text('Резервные копии 3-2-1'),
      content: SizedBox(
        width: 680,
        height: 560,
        child: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Правило 3-2-1: минимум 3 копии, в 2 разных хранилищах, 1 из них — вне основного устройства. '
                    'Основная копия создаётся в папке данных приложения; укажите вторую папку (другой диск) и внешнюю/облачную папку.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _secondary,
                          decoration: const InputDecoration(
                            labelText:
                                'Второе хранилище (папка на другом диске/USB)',
                            prefixIcon: Icon(Icons.storage_rounded),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Выбрать папку',
                        onPressed: () => unawaited(_pickDirectory(_secondary)),
                        icon: const Icon(Icons.folder_open_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _tertiary,
                          decoration: const InputDecoration(
                            labelText: 'Внешнее хранилище (облачная синхронизация/сетевой диск)',
                            prefixIcon: Icon(Icons.cloud_outlined),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Выбрать папку',
                        onPressed: () => unawaited(_pickDirectory(_tertiary)),
                        icon: const Icon(Icons.folder_open_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      const Text('Хранить копий:'),
                      const SizedBox(width: 10),
                      DropdownButton<int>(
                        value: _retention,
                        items: const <DropdownMenuItem<int>>[
                          DropdownMenuItem<int>(value: 3, child: Text('3')),
                          DropdownMenuItem<int>(value: 5, child: Text('5')),
                          DropdownMenuItem<int>(value: 10, child: Text('10')),
                          DropdownMenuItem<int>(value: 20, child: Text('20')),
                        ],
                        onChanged: (value) =>
                            setState(() => _retention = value ?? 5),
                      ),
                      const Spacer(),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_saveConfig()),
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: const Text('Сохранить настройки'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: _busy ? null : _createBackup,
                        icon: Icon(
                          _busy
                              ? Icons.hourglass_top_rounded
                              : Icons.add_rounded,
                        ),
                        label: const Text('Создать копию'),
                      ),
                    ],
                  ),
                  const Divider(height: 22),
                  Expanded(
                    child: _backups.isEmpty
                        ? Center(
                            child: Text(
                              'Резервных копий пока нет. Нажмите «Создать копию».',
                              style: theme.textTheme.bodyMedium,
                            ),
                          )
                        : ListView.separated(
                            itemCount: _backups.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final info = _backups[index];
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.archive_outlined),
                                title: Text(
                                  info.fileName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${formatDateTime(info.createdAt.toLocal())} · ${formatBytes(info.sizeBytes)} · '
                                  'устройство: ${info.deviceName.isEmpty ? '—' : info.deviceName}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    IconButton(
                                      tooltip: 'Восстановить',
                                      onPressed: _busy
                                          ? null
                                          : () => unawaited(_restore(info)),
                                      icon: const Icon(Icons.restore_rounded),
                                    ),
                                    IconButton(
                                      tooltip: context.tr('Удалить'),
                                      onPressed: _busy
                                          ? null
                                          : () async {
                                              await ref
                                                  .read(appServicesProvider)
                                                  .backup
                                                  .deleteBackup(info.path);
                                              await _reload();
                                            },
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                      ),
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
        TextButton.icon(
          onPressed: _busy
              ? null
              : () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (_) => const BackupChainDialog(),
                  ),
                ),
          icon: const Icon(Icons.account_tree_outlined, size: 18),
          label: const Text('Цепочка и инкременты'),
        ),
        TextButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  await showDialog<void>(
                    context: context,
                    builder: (_) => BackupTargetsManagerDialog(
                      service: ref.read(backupTargetServiceProvider),
                    ),
                  );
                  await _reload();
                },
          icon: const Icon(Icons.cloud_queue_rounded, size: 18),
          label: const Text('Внешние хранилища'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог локальных отчётов о сбоях
// ---------------------------------------------------------------------------

class _CrashReportsDialog extends ConsumerStatefulWidget {
  const _CrashReportsDialog();

  @override
  ConsumerState<_CrashReportsDialog> createState() =>
      _CrashReportsDialogState();
}

class _CrashReportsDialogState extends ConsumerState<_CrashReportsDialog> {
  List<CrashReportFile>? _reports;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final reports = await ref
        .read(appServicesProvider)
        .crashReporting
        .listReports();
    if (!mounted) {
      return;
    }
    setState(() {
      _reports = reports;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reports = _reports;
    return AlertDialog(
      icon: const Icon(Icons.bug_report_outlined),
      title: const Text('Локальные отчёты о сбоях (opt-in)'),
      content: SizedBox(
        width: 620,
        height: 420,
        child: reports == null
            ? const Center(child: CircularProgressIndicator())
            : reports.isEmpty
            ? Center(
                child: Text(
                  'Отчётов пока нет. Они сохраняются только при включённом opt-in.',
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              )
            : ListView.separated(
                itemCount: reports.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final item = reports[index];
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.error_outline_rounded,
                      color: theme.colorScheme.error,
                    ),
                    title: Text(
                      item.message.isEmpty ? item.fileName : item.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${formatDateTime(item.timestamp.toLocal())} · ${formatBytes(item.sizeBytes)}',
                      style: theme.textTheme.bodySmall,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        IconButton(
                          tooltip: 'Копировать отчёт',
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          onPressed: () async {
                            final text = await ref
                                .read(appServicesProvider)
                                .crashReporting
                                .exportReportText(item.path);
                            await Clipboard.setData(ClipboardData(text: text));
                            if (context.mounted) {
                              _showSnack(
                                context,
                                'Текст отчёта скопирован в буфер обмена.',
                              );
                            }
                          },
                        ),
                        IconButton(
                          tooltip: context.tr('Удалить'),
                          icon: const Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                          ),
                          onPressed: () async {
                            await ref
                                .read(appServicesProvider)
                                .crashReporting
                                .deleteReport(item.path);
                            await _reload();
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
      actions: <Widget>[
        if (reports != null && reports.isNotEmpty)
          TextButton(
            onPressed: () async {
              await ref.read(appServicesProvider).crashReporting.clearReports();
              await _reload();
            },
            child: const Text('Очистить все'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
