/// UI внешних целей резервного копирования (WebDAV / S3 / SFTP): панель
/// списка, диалог добавления/редактирования, просмотр и восстановление копий.
library;

import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backup/backup_target.dart';
import '../../core/backup/backup_target_service.dart';
import '../../core/backup/backup_service.dart';
import '../../core/backup/sftp_known_hosts.dart';
import '../../core/backup/targets/backup_target_adapter.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Провайдер сервиса внешних целей. Использует уже подключённый к
/// [BackupService] сервис, либо создаёт и подключает его сам (единый экземпляр
/// на контейнер сервисов).
final backupTargetServiceProvider = Provider<BackupTargetService>((ref) {
  final services = ref.watch(appServicesProvider);
  final existing = services.backup.targetUploader;
  if (existing is BackupTargetService) {
    return existing;
  }
  final service = BackupTargetService(
    db: services.db,
    secretStore: services.secretStore,
    backup: services.backup,
  );
  services.backup.attachTargetUploader(service);
  return service;
});

Color _okColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? Colors.green.shade300
    : Colors.green.shade700;

void _showTargetSnack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

String _displayEndpoint(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasScheme) {
    return raw;
  }
  final host = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return '${uri.scheme}://$host$path';
}

String _describeTarget(BackupTargetConfig target) {
  final endpoint = _displayEndpoint(target.endpoint);
  final remotePath = target.remotePath.replaceFirst(RegExp(r'/+$'), '');
  final folder = remotePath.isEmpty ? '' : '/$remotePath';
  switch (target.kind) {
    case BackupTargetKind.webdav:
      final auth = target.authType == BackupTargetAuthType.bearer
          ? 'Bearer'
          : 'Basic';
      return 'WebDAV · $auth · $endpoint$folder';
    case BackupTargetKind.s3:
      return 'S3 · ${target.bucket} · ${target.region} · $endpoint$folder';
    case BackupTargetKind.sftp:
      final uri = Uri.tryParse(target.endpoint);
      final host = uri == null || uri.host.isEmpty
          ? target.endpoint
          : (uri.hasPort ? '${uri.host}:${uri.port}' : uri.host);
      final auth = target.authType == BackupTargetAuthType.privateKey
          ? 'Ключ SSH'
          : 'Пароль';
      return 'SFTP · $auth · ${target.username}@$host$folder';
  }
}

// ---------------------------------------------------------------------------
// Панель внешних хранилищ (используется в настройках и в диалоге резервных копий)
// ---------------------------------------------------------------------------

class BackupTargetsPanel extends StatefulWidget {
  const BackupTargetsPanel({super.key, required this.service, this.onChanged});

  final BackupTargetService service;
  final VoidCallback? onChanged;

  @override
  State<BackupTargetsPanel> createState() => BackupTargetsPanelState();
}

class BackupTargetsPanelState extends State<BackupTargetsPanel> {
  List<BackupTargetConfig> _targets = const <BackupTargetConfig>[];
  Map<String, BackupTargetStatus> _statuses =
      const <String, BackupTargetStatus>{};
  bool _loading = true;
  String? _error;
  final Set<String> _busyTargets = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(reload());
  }

  /// Перечитывает цели и статусы из KV (без сетевых запросов).
  Future<void> reload() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final targets = await widget.service.loadTargets();
      final statuses = await widget.service.targetStatuses();
      if (!mounted) {
        return;
      }
      setState(() {
        _targets = targets;
        _statuses = <String, BackupTargetStatus>{
          for (final status in statuses) status.targetId: status,
        };
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = 'Не удалось загрузить внешние хранилища: $error';
        _loading = false;
      });
    }
  }

  Future<void> _notifyChanged() async {
    await reload();
    widget.onChanged?.call();
  }

  Future<void> _addTarget() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => BackupTargetFormDialog(service: widget.service),
    );
    if (saved == true && mounted) {
      _showTargetSnack(context, 'Внешнее хранилище сохранено.');
      await _notifyChanged();
    }
  }

  Future<void> _editTarget(BackupTargetConfig target) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          BackupTargetFormDialog(service: widget.service, initial: target),
    );
    if (saved == true && mounted) {
      _showTargetSnack(context, 'Изменения сохранены.');
      await _notifyChanged();
    }
  }

  Future<void> _probeTarget(BackupTargetConfig target) async {
    if (_busyTargets.contains(target.id)) {
      return;
    }
    setState(() => _busyTargets.add(target.id));
    try {
      final result = await widget.service.testTarget(target);
      if (!mounted) {
        return;
      }
      _showTargetSnack(context, result.message);
    } catch (error) {
      if (mounted) {
        _showTargetSnack(context, 'Не удалось проверить подключение: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyTargets.remove(target.id));
        await _notifyChanged();
      }
    }
  }

  Future<void> _retryTarget(BackupTargetConfig target) async {
    if (_busyTargets.contains(target.id)) {
      return;
    }
    setState(() => _busyTargets.add(target.id));
    try {
      final results = await widget.service.retryPendingUploads();
      if (!mounted) {
        return;
      }
      if (results.isEmpty) {
        _showTargetSnack(
          context,
          'Очередь отправки пуста или файлы ещё не готовы к повтору.',
        );
      } else {
        final okCount = results.where((result) => result.ok).length;
        final failed = results.length - okCount;
        _showTargetSnack(
          context,
          failed == 0
              ? 'Очередь отправлена: успешно $okCount.'
              : 'Повтор отправки: успешно $okCount, с ошибками $failed.',
        );
      }
    } catch (error) {
      if (mounted) {
        _showTargetSnack(context, 'Не удалось повторить отправку: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyTargets.remove(target.id));
        await _notifyChanged();
      }
    }
  }

  Future<void> _deleteTarget(BackupTargetConfig target) async {
    if (_busyTargets.contains(target.id)) {
      return;
    }
    var deleteRemote = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          icon: const Icon(Icons.delete_outline_rounded),
          title: const Text('Удалить внешнее хранилище?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Цель «${target.name}» будет удалена вместе с сохранёнными секретами и очередью отправки. '
                'Локальные резервные копии останутся на месте.',
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: deleteRemote,
                onChanged: (value) =>
                    setDialogState(() => deleteRemote = value ?? false),
                title: const Text('Удалить резервные копии на сервере'),
                subtitle: const Text(
                  'По умолчанию файлы на сервере сохраняются.',
                ),
              ),
            ],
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
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _busyTargets.add(target.id));
    try {
      await widget.service.deleteTarget(
        target.id,
        deleteRemoteFiles: deleteRemote,
      );
      if (!mounted) {
        return;
      }
      _showTargetSnack(context, 'Внешнее хранилище удалено.');
    } catch (error) {
      if (mounted) {
        _showTargetSnack(
          context,
          'Не удалось удалить внешнее хранилище: $error',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyTargets.remove(target.id));
        await _notifyChanged();
      }
    }
  }

  Future<void> _openRemoteBackups(BackupTargetConfig target) async {
    await showDialog<void>(
      context: context,
      builder: (_) =>
          RemoteBackupsDialog(service: widget.service, target: target),
    );
    if (mounted) {
      await _notifyChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      key: const Key('backup-targets-panel'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.cloud_queue_rounded, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Внешние хранилища (WebDAV / S3 / SFTP)',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Зашифрованные копии .lsyncbackup отправляются во внешние хранилища по HTTPS (или HTTP только с явным разрешением) или по SFTP (SSH). '
          'Секреты хранятся в защищённом хранилище ОС и не попадают в базу или журналы.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        if (_loading && _targets.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null && _targets.isEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => unawaited(reload()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          )
        else if (_targets.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Внешние хранилища не настроены.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Добавьте WebDAV-сервер, S3-совместимое хранилище (MinIO, R2 и др.) или SFTP-сервер, чтобы хранить зашифрованную копию вне устройства.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(_addTarget()),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Добавить хранилище'),
                  ),
                ),
              ],
            ),
          )
        else ...<Widget>[
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          for (final target in _targets)
            _TargetCard(
              target: target,
              status:
                  _statuses[target.id] ??
                  BackupTargetStatus(
                    targetId: target.id,
                    enabled: target.enabled,
                  ),
              busy: _busyTargets.contains(target.id),
              onProbe: () => unawaited(_probeTarget(target)),
              onRetry: () => unawaited(_retryTarget(target)),
              onEdit: () => unawaited(_editTarget(target)),
              onDelete: () => unawaited(_deleteTarget(target)),
              onRemoteBackups: () => unawaited(_openRemoteBackups(target)),
            ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => unawaited(_addTarget()),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Добавить хранилище'),
            ),
          ),
        ],
      ],
    );
  }
}

class _TargetCard extends StatelessWidget {
  const _TargetCard({
    required this.target,
    required this.status,
    required this.busy,
    required this.onProbe,
    required this.onRetry,
    required this.onEdit,
    required this.onDelete,
    required this.onRemoteBackups,
  });

  final BackupTargetConfig target;
  final BackupTargetStatus status;
  final bool busy;
  final VoidCallback onProbe;
  final VoidCallback onRetry;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onRemoteBackups;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final okColor = _okColor(theme);

    final String statusLabel;
    final Color statusColor;
    if (!target.enabled) {
      statusLabel = 'Выключено';
      statusColor = scheme.onSurfaceVariant;
    } else if (status.healthy) {
      statusLabel = 'Исправно';
      statusColor = okColor;
    } else if (status.lastError != null ||
        status.lastProbeAt != null ||
        status.lastAttemptAt != null) {
      statusLabel = 'Ошибка';
      statusColor = scheme.error;
    } else {
      statusLabel = 'Не проверено';
      statusColor = scheme.tertiary;
    }

    final lastError = status.lastError;
    final lastSuccessAt = status.lastSuccessAt;
    final pending = status.pendingUploads;
    return Semantics(
      container: true,
      label: 'Внешнее хранилище ${target.name}: $statusLabel',
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  switch (target.kind) {
                    BackupTargetKind.s3 => Icons.cloud_outlined,
                    BackupTargetKind.sftp => Icons.storage_rounded,
                    BackupTargetKind.webdav => Icons.folder_shared_outlined,
                  },
                  size: 22,
                  color: scheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        target.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _describeTarget(target),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: statusColor.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              statusLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: statusColor,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            'Копий на сервере: ${status.remoteCount}',
                            style: theme.textTheme.labelSmall,
                          ),
                          if (pending > 0)
                            Text(
                              'В очереди: $pending',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.tertiary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                      if (lastSuccessAt != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          'Последняя загрузка: ${formatDateTime(lastSuccessAt.toLocal())}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (lastError != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          lastError,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: busy ? null : onProbe,
                  icon: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fact_check_outlined, size: 18),
                  label: const Text('Проверить'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : onRemoteBackups,
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('Файлы на сервере'),
                ),
                if (pending > 0)
                  OutlinedButton.icon(
                    onPressed: busy ? null : onRetry,
                    icon: const Icon(Icons.replay_rounded, size: 18),
                    label: const Text('Повторить отправку'),
                  ),
                TextButton.icon(
                  onPressed: busy ? null : onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Изменить'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onDelete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Удалить'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог добавления/редактирования внешнего хранилища
// ---------------------------------------------------------------------------

class BackupTargetFormDialog extends StatefulWidget {
  const BackupTargetFormDialog({
    super.key,
    required this.service,
    this.initial,
  });

  final BackupTargetService service;
  final BackupTargetConfig? initial;

  @override
  State<BackupTargetFormDialog> createState() => _BackupTargetFormDialogState();
}

class _BackupTargetFormDialogState extends State<BackupTargetFormDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _endpoint = TextEditingController();
  final TextEditingController _remotePath = TextEditingController();
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _token = TextEditingController();
  final TextEditingController _region = TextEditingController();
  final TextEditingController _bucket = TextEditingController();
  final TextEditingController _accessKeyId = TextEditingController();
  final TextEditingController _secretAccessKey = TextEditingController();
  final TextEditingController _hostKeyFingerprint = TextEditingController();
  final TextEditingController _privateKey = TextEditingController();
  final TextEditingController _privateKeyPassphrase = TextEditingController();

  late String _id;
  BackupTargetKind _kind = BackupTargetKind.webdav;
  BackupTargetAuthType _authType = BackupTargetAuthType.basic;
  bool _enabled = true;
  bool _pathStyle = true;
  bool _allowInsecureHttp = false;
  bool _obscureSecret = true;
  bool _testing = false;
  bool _saving = false;
  String? _error;
  BackupTargetProbeResult? _probeResult;
  final Set<String> _storedSecrets = <String>{};
  String? _rotationApprovedFingerprint;

  bool get _isEditing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _id = initial?.id ?? BackupTargetConfig.generateId();
    if (initial != null) {
      _kind = initial.kind;
      _authType = initial.authType;
      _enabled = initial.enabled;
      _pathStyle = initial.pathStyle;
      _allowInsecureHttp = initial.allowInsecureHttp;
      _name.text = initial.name;
      _endpoint.text = initial.endpoint;
      _remotePath.text = initial.remotePath;
      _username.text = initial.username;
      _region.text = initial.region;
      _bucket.text = initial.bucket;
      _hostKeyFingerprint.text = initial.hostKeyFingerprint;
      if (initial.kind == BackupTargetKind.s3 && initial.region.isEmpty) {
        _region.text = 'us-east-1';
      }
      if (initial.kind == BackupTargetKind.sftp &&
          initial.authType == BackupTargetAuthType.bearer) {
        _authType = BackupTargetAuthType.basic;
      }
      unawaited(_loadStoredSecrets());
    }
  }

  Future<void> _loadStoredSecrets() async {
    final found = <String>{};
    for (final field in BackupTargetSecretFields.all) {
      try {
        if (await widget.service.hasSecret(_id, field)) {
          found.add(field);
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _storedSecrets.addAll(found));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _remotePath.dispose();
    _username.dispose();
    _password.dispose();
    _token.dispose();
    _region.dispose();
    _bucket.dispose();
    _accessKeyId.dispose();
    _secretAccessKey.dispose();
    _hostKeyFingerprint.dispose();
    _privateKey.dispose();
    _privateKeyPassphrase.dispose();
    super.dispose();
  }

  Map<String, String?> _draftSecrets() {
    final map = <String, String?>{};
    switch (_kind) {
      case BackupTargetKind.webdav:
        if (_authType == BackupTargetAuthType.bearer) {
          final token = _token.text.trim();
          if (token.isNotEmpty) {
            map[BackupTargetSecretFields.token] = token;
          }
        } else {
          if (_password.text.isNotEmpty) {
            map[BackupTargetSecretFields.password] = _password.text;
          }
        }
      case BackupTargetKind.s3:
        final accessKey = _accessKeyId.text.trim();
        final secretKey = _secretAccessKey.text.trim();
        if (accessKey.isNotEmpty) {
          map[BackupTargetSecretFields.accessKeyId] = accessKey;
        }
        if (secretKey.isNotEmpty) {
          map[BackupTargetSecretFields.secretAccessKey] = secretKey;
        }
      case BackupTargetKind.sftp:
        if (_authType == BackupTargetAuthType.privateKey) {
          final key = _privateKey.text.trim();
          if (key.isNotEmpty) {
            map[BackupTargetSecretFields.privateKey] = key;
          }
          final passphrase = _privateKeyPassphrase.text;
          if (passphrase.trim().isNotEmpty) {
            map[BackupTargetSecretFields.privateKeyPassphrase] = passphrase;
          }
        } else {
          final password = _password.text;
          if (password.trim().isNotEmpty) {
            map[BackupTargetSecretFields.password] = password;
          }
        }
    }
    return map;
  }

  BackupTargetConfig _buildConfig() {
    final rawPath = _remotePath.text;
    final normalizedPath = normalizeBackupRemotePath(rawPath);
    final useUsername =
        _kind == BackupTargetKind.sftp ||
        (_kind == BackupTargetKind.webdav &&
            _authType == BackupTargetAuthType.basic);
    final useAuthType =
        _kind == BackupTargetKind.webdav || _kind == BackupTargetKind.sftp;
    return BackupTargetConfig(
      id: _id,
      kind: _kind,
      name: _name.text.trim(),
      enabled: _enabled,
      endpoint: _endpoint.text.trim(),
      remotePath: normalizedPath,
      username: useUsername ? _username.text.trim() : '',
      region: _kind == BackupTargetKind.s3 ? _region.text.trim() : '',
      bucket: _kind == BackupTargetKind.s3 ? _bucket.text.trim() : '',
      pathStyle: _pathStyle,
      authType: useAuthType ? _authType : BackupTargetAuthType.basic,
      allowInsecureHttp: _kind == BackupTargetKind.sftp
          ? false
          : _allowInsecureHttp,
      hostKeyFingerprint: _kind == BackupTargetKind.sftp
          ? normalizeBackupHostKeyFingerprint(_hostKeyFingerprint.text)
          : '',
    );
  }

  BackupTargetConfig _validatedConfig() {
    final config = _buildConfig();
    final errors = validateBackupTargetConfig(config);
    if (errors.isNotEmpty) {
      throw BackupTargetException(
        BackupTargetErrorKind.validation,
        message: errors.first,
      );
    }
    return config;
  }

  Future<void> _confirmInsecureHttp(bool value) async {
    if (!value) {
      setState(() => _allowInsecureHttp = false);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Разрешить небезопасное подключение по HTTP?'),
        content: const Text(
          'Логин, пароль, токен и ключи доступа будут передаваться по сети в открытом виде. '
          'Используйте HTTP только для локального сервера или тестов.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Разрешить'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      setState(() => _allowInsecureHttp = true);
    }
  }

  Future<bool> _confirmFingerprintRotationIfNeeded(
    BackupTargetConfig config,
  ) async {
    if (!_isEditing || config.kind != BackupTargetKind.sftp) {
      return true;
    }
    final initial = widget.initial;
    if (initial == null || initial.kind != BackupTargetKind.sftp) {
      return true;
    }
    final oldFingerprint = normalizeBackupHostKeyFingerprint(
      initial.hostKeyFingerprint,
    );
    final newFingerprint = config.hostKeyFingerprint;
    if (oldFingerprint.isEmpty ||
        newFingerprint.isEmpty ||
        oldFingerprint == newFingerprint ||
        _rotationApprovedFingerprint == newFingerprint) {
      return true;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Отпечаток ключа сервера изменился'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Новый отпечаток отличается от сохранённого. Подтвердите замену только если вы проверили ключ на сервере (например, через ssh-keygen -lf или панель управления NAS).',
            ),
            const SizedBox(height: 10),
            const Text('Сохранённый отпечаток:'),
            SelectableText(oldFingerprint),
            const SizedBox(height: 6),
            const Text('Новый отпечаток:'),
            SelectableText(newFingerprint),
          ],
        ),
        actions: <Widget>[
          TextButton(
            key: const Key('known-hosts-rotation-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const Key('known-hosts-rotation-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Подтвердить ротацию'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      _rotationApprovedFingerprint = newFingerprint;
      return true;
    }
    return false;
  }

  Future<void> _importKnownHosts() async {
    final uri = Uri.tryParse(_endpoint.text.trim());
    if (uri == null || uri.host.isEmpty) {
      setState(() {
        _error = 'Сначала укажите корректный адрес SFTP-сервера';
      });
      return;
    }
    final host = uri.host;
    final port = uri.hasPort ? uri.port : 22;
    final selected = await showDialog<String>(
      context: context,
      builder: (_) => _KnownHostsImportDialog(host: host, port: port),
    );
    if (selected == null || !mounted) {
      return;
    }
    final config = _buildConfig();
    final approved = await _confirmFingerprintRotationIfNeeded(
      config.copyWith(hostKeyFingerprint: selected),
    );
    if (!approved || !mounted) {
      return;
    }
    setState(() {
      _hostKeyFingerprint.text = selected;
      _error = null;
      _probeResult = null;
    });
  }

  Future<void> _testConnection() async {
    if (_testing || _saving) {
      return;
    }
    setState(() {
      _error = null;
      _probeResult = null;
    });
    BackupTargetConfig config;
    try {
      config = _validatedConfig();
    } on BackupTargetException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    if (!await _confirmFingerprintRotationIfNeeded(config) || !mounted) {
      return;
    }
    setState(() => _testing = true);
    try {
      final result = await widget.service.testTarget(
        config,
        draftSecrets: _draftSecrets(),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _probeResult = result;
        _testing = false;
      });
    } on BackupTargetException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _testing = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось проверить подключение к внешнему хранилищу';
          _testing = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_saving || _testing) {
      return;
    }
    setState(() {
      _error = null;
      _probeResult = null;
    });
    BackupTargetConfig config;
    try {
      config = _validatedConfig();
    } on BackupTargetException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    if (!await _confirmFingerprintRotationIfNeeded(config) || !mounted) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.service.saveTarget(config, secrets: _draftSecrets());
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } on BackupTargetException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _saving = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось сохранить внешнее хранилище';
          _saving = false;
        });
      }
    }
  }

  Widget _secretHelper(String field) {
    if (!_isEditing || !_storedSecrets.contains(field)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        'Секрет сохранён в защищённом хранилище. Оставьте поле пустым, чтобы не менять его.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _secretField({
    required Key fieldKey,
    required TextEditingController controller,
    required String label,
    required String secretField,
    required IconData icon,
    bool obscure = true,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          key: fieldKey,
          controller: controller,
          enabled: !_saving,
          obscureText: obscure && _obscureSecret,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: context.tr(label),
            prefixIcon: Icon(icon),
            suffixIcon: obscure
                ? IconButton(
                    key: const Key('backup-target-obscure'),
                    tooltip: context.tr(
                      _obscureSecret ? 'Показать секрет' : 'Скрыть секрет',
                    ),
                    onPressed: () =>
                        setState(() => _obscureSecret = !_obscureSecret),
                    icon: Icon(
                      _obscureSecret
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  )
                : null,
          ),
        ),
        _secretHelper(secretField),
      ],
    );
  }

  Widget _privateKeyField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          key: const Key('backup-target-private-key'),
          controller: _privateKey,
          enabled: !_saving,
          minLines: 3,
          maxLines: 6,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: context.tr('Приватный ключ SSH (PEM)'),
            hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
            helperText: context.tr(
              'Форматы OpenSSH, PKCS#1 RSA или SEC1 EC. Ключ хранится в защищённом хранилище.',
            ),
            helperMaxLines: 2,
            alignLabelWithHint: true,
            prefixIcon: const Icon(Icons.vpn_key_outlined),
          ),
        ),
        _secretHelper(BackupTargetSecretFields.privateKey),
      ],
    );
  }

  List<Widget> _buildFields(ThemeData theme) {
    final scheme = theme.colorScheme;
    final widgets = <Widget>[
      DropdownButtonFormField<BackupTargetKind>(
        key: const Key('backup-target-kind'),
        initialValue: _kind,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: context.tr('Тип хранилища'),
          prefixIcon: const Icon(Icons.cloud_outlined),
        ),
        items: const <DropdownMenuItem<BackupTargetKind>>[
          DropdownMenuItem<BackupTargetKind>(
            value: BackupTargetKind.webdav,
            child: Text('WebDAV'),
          ),
          DropdownMenuItem<BackupTargetKind>(
            value: BackupTargetKind.s3,
            child: Text('S3-совместимое хранилище'),
          ),
          DropdownMenuItem<BackupTargetKind>(
            value: BackupTargetKind.sftp,
            child: Text('SFTP (SSH)'),
          ),
        ],
        onChanged: _saving
            ? null
            : (value) {
                if (value == null) {
                  return;
                }
                setState(() {
                  _kind = value;
                  if (value == BackupTargetKind.webdav ||
                      value == BackupTargetKind.sftp) {
                    _authType = BackupTargetAuthType.basic;
                  }
                  _error = null;
                  _probeResult = null;
                });
              },
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('backup-target-name'),
        controller: _name,
        enabled: !_saving,
        decoration: InputDecoration(
          labelText: context.tr('Название'),
          hintText: context.tr('Например, Домашний NAS'),
          prefixIcon: const Icon(Icons.label_outline_rounded),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('backup-target-endpoint'),
        controller: _endpoint,
        enabled: !_saving,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: context.tr(switch (_kind) {
            BackupTargetKind.webdav => 'URL WebDAV-сервера (https://...)',
            BackupTargetKind.s3 => 'Endpoint S3 (https://...)',
            BackupTargetKind.sftp => 'Адрес SFTP-сервера (sftp://...)',
          }),
          hintText: switch (_kind) {
            BackupTargetKind.webdav => 'https://nas.example.com/dav/',
            BackupTargetKind.s3 => 'https://s3.us-east-1.amazonaws.com',
            BackupTargetKind.sftp => 'sftp://nas.example.com:22',
          },
          prefixIcon: const Icon(Icons.link_rounded),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('backup-target-remote-path'),
        controller: _remotePath,
        enabled: !_saving,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: context.tr(switch (_kind) {
            BackupTargetKind.webdav => 'Папка на сервере',
            BackupTargetKind.s3 => 'Префикс (папка) в bucket',
            BackupTargetKind.sftp =>
              'Папка на сервере (от домашней папки пользователя)',
          }),
          hintText: 'lan-sync/backups',
          prefixIcon: const Icon(Icons.folder_outlined),
        ),
      ),
      const SizedBox(height: 10),
    ];

    switch (_kind) {
      case BackupTargetKind.webdav:
        widgets.addAll(<Widget>[
          DropdownButtonFormField<BackupTargetAuthType>(
            key: const Key('backup-target-auth-type'),
            initialValue: _authType,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: context.tr('Авторизация'),
              prefixIcon: const Icon(Icons.lock_outline_rounded),
            ),
            items: const <DropdownMenuItem<BackupTargetAuthType>>[
              DropdownMenuItem<BackupTargetAuthType>(
                value: BackupTargetAuthType.basic,
                child: Text('Basic (логин и пароль)'),
              ),
              DropdownMenuItem<BackupTargetAuthType>(
                value: BackupTargetAuthType.bearer,
                child: Text('Bearer (токен)'),
              ),
            ],
            onChanged: _saving
                ? null
                : (value) {
                    if (value == null) {
                      return;
                    }
                    setState(() {
                      _authType = value;
                      _error = null;
                      _probeResult = null;
                    });
                  },
          ),
          const SizedBox(height: 10),
          if (_authType == BackupTargetAuthType.basic) ...<Widget>[
            TextField(
              key: const Key('backup-target-username'),
              controller: _username,
              enabled: !_saving,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: context.tr('Логин'),
                prefixIcon: const Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 10),
            _secretField(
              fieldKey: const Key('backup-target-password'),
              controller: _password,
              label: 'Пароль',
              secretField: BackupTargetSecretFields.password,
              icon: Icons.key_rounded,
            ),
          ] else ...<Widget>[
            _secretField(
              fieldKey: const Key('backup-target-token'),
              controller: _token,
              label: 'Токен доступа',
              secretField: BackupTargetSecretFields.token,
              icon: Icons.key_rounded,
            ),
          ],
        ]);
      case BackupTargetKind.s3:
        widgets.addAll(<Widget>[
          TextField(
            key: const Key('backup-target-region'),
            controller: _region,
            enabled: !_saving,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: context.tr('Регион'),
              hintText: 'us-east-1',
              prefixIcon: const Icon(Icons.public_rounded),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('backup-target-bucket'),
            controller: _bucket,
            enabled: !_saving,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: context.tr('Bucket'),
              prefixIcon: const Icon(Icons.inventory_2_outlined),
            ),
          ),
          const SizedBox(height: 10),
          _secretField(
            fieldKey: const Key('backup-target-access-key'),
            controller: _accessKeyId,
            label: 'Access Key ID',
            secretField: BackupTargetSecretFields.accessKeyId,
            icon: Icons.vpn_key_outlined,
            obscure: false,
          ),
          const SizedBox(height: 10),
          _secretField(
            fieldKey: const Key('backup-target-secret-key'),
            controller: _secretAccessKey,
            label: 'Secret Access Key',
            secretField: BackupTargetSecretFields.secretAccessKey,
            icon: Icons.key_rounded,
          ),
          SwitchListTile(
            key: const Key('backup-target-path-style'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Path-style адресация (bucket в пути)'),
            subtitle: const Text(
              'Обычно включена для MinIO, Cloudflare R2 и большинства совместимых сервисов.',
            ),
            value: _pathStyle,
            onChanged: _saving
                ? null
                : (value) => setState(() => _pathStyle = value),
          ),
        ]);
      case BackupTargetKind.sftp:
        widgets.addAll(<Widget>[
          DropdownButtonFormField<BackupTargetAuthType>(
            key: const Key('backup-target-sftp-auth-type'),
            initialValue: _authType,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: context.tr('Авторизация'),
              prefixIcon: const Icon(Icons.lock_outline_rounded),
            ),
            items: const <DropdownMenuItem<BackupTargetAuthType>>[
              DropdownMenuItem<BackupTargetAuthType>(
                value: BackupTargetAuthType.basic,
                child: Text('Пароль SSH'),
              ),
              DropdownMenuItem<BackupTargetAuthType>(
                value: BackupTargetAuthType.privateKey,
                child: Text('Приватный ключ SSH'),
              ),
            ],
            onChanged: _saving
                ? null
                : (value) {
                    if (value == null) {
                      return;
                    }
                    setState(() {
                      _authType = value;
                      _error = null;
                      _probeResult = null;
                    });
                  },
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('backup-target-username'),
            controller: _username,
            enabled: !_saving,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: context.tr('Логин SFTP'),
              prefixIcon: const Icon(Icons.person_outline_rounded),
            ),
          ),
          const SizedBox(height: 10),
          if (_authType == BackupTargetAuthType.privateKey) ...<Widget>[
            _privateKeyField(),
            const SizedBox(height: 10),
            _secretField(
              fieldKey: const Key('backup-target-private-key-passphrase'),
              controller: _privateKeyPassphrase,
              label: 'Парольная фраза приватного ключа',
              secretField: BackupTargetSecretFields.privateKeyPassphrase,
              icon: Icons.key_rounded,
            ),
          ] else
            _secretField(
              fieldKey: const Key('backup-target-password'),
              controller: _password,
              label: 'Пароль SSH',
              secretField: BackupTargetSecretFields.password,
              icon: Icons.key_rounded,
            ),
          const SizedBox(height: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                key: const Key('backup-target-host-key-fingerprint'),
                controller: _hostKeyFingerprint,
                enabled: !_saving,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Отпечаток ключа сервера (SHA256:...)'),
                  hintText: 'SHA256:...',
                  helperText: context.tr(
                    'Отпечаток из known_hosts или ssh-keygen -lf. Проверяется при каждом подключении (защита от MITM).',
                  ),
                  helperMaxLines: 2,
                  prefixIcon: const Icon(Icons.verified_user_outlined),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('backup-target-known-hosts-import'),
                  onPressed: _saving
                      ? null
                      : () => unawaited(_importKnownHosts()),
                  icon: const Icon(Icons.fingerprint_rounded, size: 18),
                  label: const Text('Импортировать из known_hosts'),
                ),
              ),
            ],
          ),
        ]);
    }

    widgets.addAll(<Widget>[
      SwitchListTile(
        key: const Key('backup-target-enabled'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Цель включена'),
        subtitle: const Text(
          'Выключенная цель не получает новые копии и не учитывается в правиле 3-2-1.',
        ),
        value: _enabled,
        onChanged: _saving ? null : (value) => setState(() => _enabled = value),
      ),
      if (_kind != BackupTargetKind.sftp) ...<Widget>[
        SwitchListTile(
          key: const Key('backup-target-allow-http'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Разрешить HTTP (небезопасно)'),
          subtitle: const Text(
            'По умолчанию используется только HTTPS. Включайте HTTP лишь для локального сервера или тестов.',
          ),
          value: _allowInsecureHttp,
          onChanged: _saving
              ? null
              : (value) => unawaited(_confirmInsecureHttp(value)),
        ),
        if (_allowInsecureHttp)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: scheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Внимание: данные авторизации будут передаваться по HTTP в незашифрованном виде.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    ]);
    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final okColor = _okColor(theme);
    final probe = _probeResult;
    final error = _error;
    final busy = _saving || _testing;
    return AlertDialog(
      icon: Icon(
        _isEditing ? Icons.cloud_sync_outlined : Icons.cloud_upload_outlined,
      ),
      title: Text(
        _isEditing
            ? 'Изменить внешнее хранилище'
            : 'Добавить внешнее хранилище',
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Резервные копии шифруются на устройстве (PBKDF2 + AES-256-GCM) и отправляются на сервер уже в зашифрованном виде.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              ..._buildFields(theme),
              if (probe != null) ...<Widget>[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      probe.ok
                          ? Icons.check_circle_rounded
                          : Icons.error_outline_rounded,
                      size: 18,
                      color: probe.ok ? okColor : scheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        probe.message,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: probe.ok ? okColor : scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (error != null) ...<Widget>[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        error,
                        key: const Key('backup-target-form-error'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('backup-target-cancel'),
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        OutlinedButton.icon(
          key: const Key('backup-target-test'),
          onPressed: busy ? null : () => unawaited(_testConnection()),
          icon: _testing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.network_check_rounded, size: 18),
          label: Text(_testing ? 'Проверка…' : 'Проверить подключение'),
        ),
        FilledButton.icon(
          key: const Key('backup-target-save'),
          onPressed: busy ? null : () => unawaited(_save()),
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined, size: 18),
          label: Text(_saving ? 'Сохранение…' : 'Сохранить'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог импорта known_hosts
// ---------------------------------------------------------------------------

class _KnownHostsImportDialog extends StatefulWidget {
  const _KnownHostsImportDialog({required this.host, required this.port});

  final String host;
  final int port;

  @override
  State<_KnownHostsImportDialog> createState() =>
      _KnownHostsImportDialogState();
}

class _KnownHostsImportDialogState extends State<_KnownHostsImportDialog> {
  final TextEditingController _content = TextEditingController();
  List<KnownHostsKey> _results = const <KnownHostsKey>[];
  String? _selected;
  String? _error;

  String get _hostLabel =>
      widget.port == 22 ? widget.host : '${widget.host}:${widget.port}';

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: context.tr('Выберите файл known_hosts'),
      );
      if (file == null || !mounted) {
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted) {
        return;
      }
      setState(() {
        _content.text = utf8.decode(bytes, allowMalformed: true);
        _error = null;
        _results = const <KnownHostsKey>[];
        _selected = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось прочитать файл known_hosts';
        });
      }
    }
  }

  void _search() {
    final keys = findKnownHostsKeys(
      _content.text,
      host: widget.host,
      port: widget.port,
    );
    setState(() {
      _results = keys;
      _selected = keys.isEmpty ? null : keys.first.fingerprint;
      _error = keys.isEmpty
          ? 'Ключ для $_hostLabel не найден в known_hosts'
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final error = _error;
    return AlertDialog(
      icon: const Icon(Icons.fingerprint_rounded),
      title: const Text('Импорт отпечатка из known_hosts'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: <Widget>[
                  const Text('Сервер:'),
                  SelectableText(_hostLabel),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Вставьте содержимое known_hosts или выберите файл — будет найден SHA-256-отпечаток ключа сервера.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('known-hosts-content'),
                controller: _content,
                enabled: true,
                minLines: 4,
                maxLines: 8,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Содержимое known_hosts'),
                  hintText: 'nas.example.com ssh-ed25519 AAAA...',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('known-hosts-pick-file'),
                    onPressed: () => unawaited(_pickFile()),
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: const Text('Выбрать файл'),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('known-hosts-search'),
                    onPressed: _search,
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Найти ключ'),
                  ),
                ],
              ),
              if (error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  error,
                  key: const Key('known-hosts-error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              if (_results.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                for (var i = 0; i < _results.length; i++)
                  ListTile(
                    key: Key('known-hosts-option-$i'),
                    contentPadding: EdgeInsets.zero,
                    selected: _selected == _results[i].fingerprint,
                    leading: Icon(
                      _selected == _results[i].fingerprint
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: _selected == _results[i].fingerprint
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    title: Text(
                      _results[i].fingerprint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      _results[i].hashed
                          ? '${_results[i].keyType} · ${context.tr('hashed-запись')}'
                          : _results[i].keyType,
                    ),
                    onTap: () => setState(() {
                      _selected = _results[i].fingerprint;
                    }),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('known-hosts-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const Key('known-hosts-apply'),
          onPressed: _selected == null
              ? null
              : () => Navigator.of(context).pop(_selected),
          child: const Text('Применить'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог файлов на сервере: проверка и восстановление из внешней цели
// ---------------------------------------------------------------------------

class RemoteBackupsDialog extends StatefulWidget {
  const RemoteBackupsDialog({
    super.key,
    required this.service,
    required this.target,
  });

  final BackupTargetService service;
  final BackupTargetConfig target;

  @override
  State<RemoteBackupsDialog> createState() => _RemoteBackupsDialogState();
}

class _RemoteBackupsDialogState extends State<RemoteBackupsDialog> {
  List<RemoteBackupFile> _files = const <RemoteBackupFile>[];
  bool _loading = true;
  String? _error;
  String? _message;
  String? _busyFile;
  bool _restoring = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final files = await widget.service.listRemoteBackups(widget.target.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _files = files;
        _loading = false;
      });
    } on BackupTargetException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _loading = false;
        });
      }
    } on BackupException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось получить список файлов на сервере';
          _loading = false;
        });
      }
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Введите парольную фразу, которой была зашифрована копия. Она не сохраняется и не записывается в журналы.',
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('remote-backup-passphrase'),
                controller: controller,
                autofocus: true,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Парольная фраза'),
                  prefixIcon: const Icon(Icons.key_rounded),
                ),
                onSubmitted: (_) =>
                    Navigator.of(dialogContext).pop(controller.text),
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

  Future<void> _verify(RemoteBackupFile file) async {
    if (_busyFile != null || _restoring) {
      return;
    }
    final passphrase = await _askPassphrase(
      title: 'Проверка резервной копии',
      actionLabel: 'Проверить',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    if (passphrase.isEmpty) {
      setState(() {
        _error = 'Введите парольную фразу от резервной копии.';
        _message = null;
      });
      return;
    }
    setState(() {
      _busyFile = file.name;
      _error = null;
      _message = null;
    });
    try {
      final result = await widget.service.verifyRemoteBackup(
        widget.target.id,
        file.name,
        passphrase,
      );
      if (!mounted) {
        return;
      }
      final tables = result.tableCounts.length;
      setState(() {
        _message =
            'Резервная копия корректна: устройство ${result.deviceName.isEmpty ? '—' : result.deviceName}, '
            'таблиц $tables, строк ${result.totalRows}, записей Vault ${result.vaultSecretsCount}.';
        _busyFile = null;
      });
    } on BackupException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _busyFile = null;
        });
      }
    } on BackupTargetException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _busyFile = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось проверить резервную копию на сервере';
          _busyFile = null;
        });
      }
    }
  }

  Future<void> _restore(RemoteBackupFile file) async {
    if (_busyFile != null || _restoring) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restore_rounded),
        title: const Text('Восстановить данные из внешней копии?'),
        content: Text(
          'Текущие настройки, правила, контакты, чат и записи Vault будут заменены содержимым копии ${file.name} '
          'с внешнего хранилища «${widget.target.name}». После восстановления перезапустите приложение.',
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
    if (passphrase.isEmpty) {
      setState(() {
        _error = 'Введите парольную фразу от резервной копии.';
        _message = null;
      });
      return;
    }
    setState(() {
      _busyFile = file.name;
      _restoring = true;
      _error = null;
      _message = null;
    });
    try {
      final result = await widget.service.restoreRemoteBackup(
        widget.target.id,
        file.name,
        passphrase,
      );
      if (!mounted) {
        return;
      }
      final text =
          'Данные восстановлены: таблиц ${result.tablesRestored}, строк ${result.rowsRestored}. '
          'Перезапустите LAN Sync, чтобы применить изменения.';
      setState(() {
        _message = text;
        _busyFile = null;
        _restoring = false;
      });
      _showTargetSnack(context, text);
    } on BackupException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _busyFile = null;
          _restoring = false;
        });
      }
    } on BackupTargetException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _busyFile = null;
          _restoring = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось восстановить данные из внешней резервной копии';
          _busyFile = null;
          _restoring = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final okColor = _okColor(theme);
    final error = _error;
    final message = _message;
    return AlertDialog(
      icon: const Icon(Icons.cloud_download_outlined),
      title: Text('Файлы на сервере: ${widget.target.name}'),
      content: SizedBox(
        width: 560,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              _describeTarget(widget.target),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        error,
                        key: const Key('remote-backup-error'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(Icons.check_circle_rounded, size: 18, color: okColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        message,
                        key: const Key('remote-backup-message'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: okColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: _loading || _restoring
                      ? null
                      : () => unawaited(_reload()),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Обновить'),
                ),
                const SizedBox(width: 8),
                if (_restoring)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : error != null && _files.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            'Не удалось получить список файлов.',
                            style: theme.textTheme.bodyMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: () => unawaited(_reload()),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Повторить'),
                          ),
                        ],
                      ),
                    )
                  : _files.isEmpty
                  ? Center(
                      child: Text(
                        'На сервере пока нет резервных копий LAN Sync.',
                        style: theme.textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      itemCount: _files.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final file = _files[index];
                        final busy = _busyFile == file.name;
                        final modified = file.modifiedAt;
                        final size = file.size;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                file.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${modified == null ? '—' : formatDateTime(modified.toLocal())} · '
                                '${size == null ? '—' : formatBytes(size)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: <Widget>[
                                  OutlinedButton.icon(
                                    onPressed: _busyFile != null || _restoring
                                        ? null
                                        : () => unawaited(_verify(file)),
                                    icon: const Icon(
                                      Icons.fact_check_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Проверить'),
                                  ),
                                  FilledButton.tonalIcon(
                                    onPressed: _busyFile != null || _restoring
                                        ? null
                                        : () => unawaited(_restore(file)),
                                    icon: const Icon(
                                      Icons.restore_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Восстановить'),
                                  ),
                                  if (busy)
                                    const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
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
          ],
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: _restoring ? null : () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

/// Диалог управления внешними хранилищами (открывается из диалога «Резервные
/// копии 3-2-1»).
class BackupTargetsManagerDialog extends StatelessWidget {
  const BackupTargetsManagerDialog({super.key, required this.service});

  final BackupTargetService service;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.cloud_queue_rounded),
      title: const Text('Внешние хранилища резервных копий'),
      content: SizedBox(
        width: 640,
        height: 480,
        child: SingleChildScrollView(
          child: BackupTargetsPanel(service: service),
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
