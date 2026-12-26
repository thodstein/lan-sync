/// Секция настроек «Расписание резервного копирования»: автоматическое
/// резервное копирование по дням/времени, парольная фраза в SecretStore,
/// напоминания, проверка резервной копии и статус хранилищ 3-2-1.
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/backup/backup_scheduler_service.dart';
import '../../core/backup/backup_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import 'backup_targets_dialog.dart';

const List<String> _weekdayLabels = <String>[
  'Пн',
  'Вт',
  'Ср',
  'Чт',
  'Пт',
  'Сб',
  'Вс',
];

Color _okColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? Colors.green.shade300
    : Colors.green.shade700;

void _showBackupSnack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

String _formatMinuteOfDay(int minuteOfDay) {
  final clamped = minuteOfDay.clamp(0, 1439);
  final hour = (clamped ~/ 60).toString().padLeft(2, '0');
  final minute = (clamped % 60).toString().padLeft(2, '0');
  return '$hour:$minute';
}

class BackupScheduleSection extends ConsumerStatefulWidget {
  const BackupScheduleSection({super.key});

  @override
  ConsumerState<BackupScheduleSection> createState() =>
      _BackupScheduleSectionState();
}

class _BackupScheduleSectionState extends ConsumerState<BackupScheduleSection> {
  final TextEditingController _passphraseController = TextEditingController();

  BackupScheduleConfig _config = const BackupScheduleConfig();
  bool _loadingConfig = true;
  String? _loadError;
  bool _busy = false;
  bool _hasPassphrase = false;
  bool _obscurePassphrase = true;

  bool _storageLoading = true;
  String? _storageError;
  BackupStorageStatus? _storage;
  final GlobalKey<BackupTargetsPanelState> _targetsPanelKey =
      GlobalKey<BackupTargetsPanelState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
  }

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loadingConfig = true;
        _loadError = null;
      });
    }
    try {
      final services = ref.read(appServicesProvider);
      final config = await services.backupScheduler.loadConfig();
      final hasPassphrase = await services.backupScheduler
          .hasStoredPassphrase();
      if (!mounted) {
        return;
      }
      setState(() {
        _config = config;
        _hasPassphrase = hasPassphrase;
        _loadingConfig = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingConfig = false;
        _loadError =
            'Не удалось загрузить расписание резервного копирования: $error';
      });
    }
    await _refreshStorage();
  }

  Future<void> _refreshStorage({bool reloadTargets = true}) async {
    if (!mounted) {
      return;
    }
    setState(() {
      _storageLoading = true;
      _storageError = null;
    });
    try {
      final services = ref.read(appServicesProvider);
      final status = await services.backup.storageStatus();
      if (!mounted) {
        return;
      }
      setState(() {
        _storage = status;
        _storageLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _storageError = 'Не удалось получить статус хранилищ: $error';
        _storageLoading = false;
      });
    }
    if (reloadTargets && mounted) {
      try {
        await _targetsPanelKey.currentState?.reload();
      } catch (_) {}
    }
  }

  Future<void> _applyConfig(
    BackupScheduleConfig next, {
    String? successMessage,
  }) async {
    if (_busy) {
      return;
    }
    final previous = _config;
    setState(() {
      _busy = true;
      _config = next;
    });
    try {
      final services = ref.read(appServicesProvider);
      await services.backupScheduler.saveConfig(next);
      if (!mounted) {
        return;
      }
      if (successMessage != null) {
        _showBackupSnack(context, successMessage);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _config = previous);
      _showBackupSnack(context, 'Не удалось сохранить расписание: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _toggleDay(int index) async {
    if (_busy || !_config.enabled) {
      return;
    }
    final bit = 1 << index;
    final nextMask = (_config.daysMask ^ bit) & 0x7F;
    if (nextMask == 0) {
      _showBackupSnack(context, 'Выберите хотя бы один день недели.');
      return;
    }
    await _applyConfig(_config.copyWith(daysMask: nextMask));
  }

  Future<void> _pickTime() async {
    if (_busy) {
      return;
    }
    final minute = _config.minuteOfDay.clamp(0, 1439);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
    );
    if (picked == null || !mounted) {
      return;
    }
    final nextMinute = picked.hour * 60 + picked.minute;
    if (nextMinute == _config.minuteOfDay) {
      return;
    }
    await _applyConfig(_config.copyWith(minuteOfDay: nextMinute));
  }

  Future<void> _savePassphrase() async {
    if (_busy) {
      return;
    }
    final value = _passphraseController.text.trim();
    if (value.length < 8) {
      _showBackupSnack(
        context,
        'Парольная фраза должна быть не короче 8 символов.',
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final scheduler = ref.read(appServicesProvider).backupScheduler;
      await scheduler.setStoredPassphrase(value);
      final hasPassphrase = await scheduler.hasStoredPassphrase();
      if (!mounted) {
        return;
      }
      _passphraseController.clear();
      setState(() {
        _hasPassphrase = hasPassphrase;
        _obscurePassphrase = true;
      });
      _showBackupSnack(
        context,
        'Парольная фраза сохранена в защищённом хранилище.',
      );
    } on BackupException catch (error) {
      if (mounted) {
        _showBackupSnack(context, error.message);
      }
    } catch (_) {
      if (mounted) {
        _showBackupSnack(
          context,
          'Не удалось сохранить парольную фразу в защищённом хранилище.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _deletePassphrase() async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.key_off_rounded),
        title: const Text('Удалить сохранённую парольную фразу?'),
        content: const Text(
          'Автоматические резервные копии по расписанию перестанут создаваться, пока вы не сохраните парольную фразу снова. '
          'Уже созданные резервные копии останутся в хранилищах.',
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
    setState(() => _busy = true);
    try {
      final scheduler = ref.read(appServicesProvider).backupScheduler;
      await scheduler.setStoredPassphrase(null);
      final hasPassphrase = await scheduler.hasStoredPassphrase();
      if (!mounted) {
        return;
      }
      setState(() => _hasPassphrase = hasPassphrase);
      _showBackupSnack(
        context,
        'Парольная фраза удалена из защищённого хранилища.',
      );
    } on BackupException catch (error) {
      if (mounted) {
        _showBackupSnack(context, error.message);
      }
    } catch (_) {
      if (mounted) {
        _showBackupSnack(
          context,
          'Не удалось удалить парольную фразу из защищённого хранилища.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _pickAndVerifyBackup() async {
    if (_busy) {
      return;
    }
    String? path;
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл резервной копии .lsyncbackup',
        type: FileType.custom,
        allowedExtensions: const <String>['lsyncbackup'],
      );
      path = picked?.path;
    } catch (error) {
      if (mounted) {
        _showBackupSnack(context, 'Не удалось выбрать файл: $error');
      }
      return;
    }
    if (path == null || path.isEmpty || !mounted) {
      return;
    }
    final filePath = path;
    await showDialog<void>(
      context: context,
      builder: (_) => _VerifyBackupDialog(
        filePath: filePath,
        fileName: p.basename(filePath),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.schedule_send_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Расписание резервного копирования',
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
            child: _buildScheduleCard(theme),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: _buildStorageCard(theme),
          ),
        ),
      ],
    );
  }

  Widget _buildScheduleCard(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_loadingConfig) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: CircularProgressIndicator(),
        ),
      );
    }
    final loadError = _loadError;
    if (loadError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.error_outline_rounded, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(loadError, style: theme.textTheme.bodyMedium),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => unawaited(_load()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Повторить'),
          ),
        ],
      );
    }
    final okColor = _okColor(theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'Автоматическое создание зашифрованной резервной копии 3-2-1 в выбранные дни недели и время. '
          'Парольная фраза хранится в защищённом хранилище ОС (SecretStore), не отображается и не записывается в журналы.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'Автоматическое резервное копирование по расписанию',
          ),
          subtitle: const Text(
            'Копия создаётся, когда приложение запущено и наступил выбранный день и час.',
          ),
          value: _config.enabled,
          onChanged: _busy
              ? null
              : (value) =>
                    unawaited(_applyConfig(_config.copyWith(enabled: value))),
        ),
        const SizedBox(height: 6),
        Text(
          'Дни недели',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (var index = 0; index < _weekdayLabels.length; index++)
              FilterChip(
                label: Text(_weekdayLabels[index]),
                selected: (_config.daysMask & (1 << index)) != 0,
                onSelected: (_config.enabled && !_busy)
                    ? (_) => unawaited(_toggleDay(index))
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 6),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.schedule_rounded),
          title: const Text('Время запуска'),
          subtitle: Text(_formatMinuteOfDay(_config.minuteOfDay)),
          trailing: OutlinedButton.icon(
            onPressed: _busy ? null : () => unawaited(_pickTime()),
            icon: const Icon(Icons.edit_calendar_outlined, size: 18),
            label: const Text('Изменить'),
          ),
          onTap: _busy ? null : () => unawaited(_pickTime()),
        ),
        const Divider(height: 26),
        Row(
          children: <Widget>[
            Icon(
              _hasPassphrase ? Icons.lock_rounded : Icons.lock_open_rounded,
              size: 20,
              color: _hasPassphrase ? okColor : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Парольная фраза для автоматических копий',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Text(
                _hasPassphrase
                    ? 'Фраза сохранена в защищённом хранилище и используется для автоматического создания резервной копии.'
                    : 'Фраза не задана — автоматический бэкап не сможет создать копию. Задайте фразу не короче 8 символов.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _hasPassphrase
                      ? scheme.onSurfaceVariant
                      : scheme.error,
                ),
              ),
            ),
            if (_hasPassphrase) ...<Widget>[
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _busy ? null : () => unawaited(_deletePassphrase()),
                icon: const Icon(Icons.key_off_rounded, size: 18),
                label: const Text('Удалить фразу'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _passphraseController,
          enabled: !_busy,
          obscureText: _obscurePassphrase,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_savePassphrase()),
          decoration: InputDecoration(
            labelText: context.tr('Парольная фраза (минимум 8 символов)'),
            prefixIcon: const Icon(Icons.key_rounded),
            suffixIcon: IconButton(
              tooltip: context.tr(
                _obscurePassphrase ? 'Показать фразу' : 'Скрыть фразу',
              ),
              onPressed: () =>
                  setState(() => _obscurePassphrase = !_obscurePassphrase),
              icon: Icon(
                _obscurePassphrase
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : () => unawaited(_savePassphrase()),
            icon: const Icon(Icons.save_outlined, size: 18),
            label: const Text('Сохранить фразу'),
          ),
        ),
        const Divider(height: 26),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'Напоминать, если резервной копии нет дольше 7 дней',
          ),
          subtitle: const Text(
            'Системное уведомление не чаще раза в день, если резервная копия не создавалась более недели.',
          ),
          value: _config.reminderEnabled,
          onChanged: _busy
              ? null
              : (value) => unawaited(
                  _applyConfig(_config.copyWith(reminderEnabled: value)),
                ),
        ),
        const Divider(height: 26),
        Row(
          children: <Widget>[
            Icon(Icons.fact_check_outlined, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Проверка и восстановление',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Проверка резервной копии расшифрует выбранный файл .lsyncbackup и покажет устройство, дату и состав данных, '
          'ничего не записывая в базу. Восстановление из копии доступно в диалоге «Резервные копии 3-2-1».',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => unawaited(_pickAndVerifyBackup()),
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('Проверить резервную копию'),
        ),
      ],
    );
  }

  Widget _buildStorageCard(ThemeData theme) {
    final scheme = theme.colorScheme;
    final status = _storage;
    final error = _storageError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.storage_rounded, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Хранилища 3-2-1',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _storageLoading
                  ? null
                  : () => unawaited(_refreshStorage()),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Обновить статус'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Правило 3-2-1: три копии, два разных носителя, одна копия — вне основного устройства. '
          'Статус проверяет только чтение и не создаёт папки.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        if (_storageLoading && status == null)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: CircularProgressIndicator(),
            ),
          )
        else if (error != null && status == null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.error_outline_rounded, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(error, style: theme.textTheme.bodyMedium),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => unawaited(_refreshStorage()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          )
        else if (status == null)
          Text(
            'Статус хранилищ пока недоступен.',
            style: theme.textTheme.bodyMedium,
          )
        else ...<Widget>[
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              Chip(
                avatar: Icon(
                  Icons.storage_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
                label: Text('Настроено ${status.configuredCount} из 3'),
              ),
              Chip(
                avatar: Icon(
                  Icons.verified_rounded,
                  size: 18,
                  color: status.healthyCount >= 3
                      ? _okColor(theme)
                      : scheme.tertiary,
                ),
                label: Text('Исправно ${status.healthyCount} из 3'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                status.isComplete
                    ? Icons.check_circle_rounded
                    : Icons.warning_amber_rounded,
                size: 18,
                color: status.isComplete ? _okColor(theme) : scheme.tertiary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  status.isComplete
                      ? 'Правило 3-2-1 выполнено: все три хранилища настроены и содержат резервные копии.'
                      : 'Правило 3-2-1 выполнено не полностью: настройте второе и внешнее хранилища в диалоге «Резервные копии 3-2-1» и создайте копию.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final destination in status.destinations)
            _buildDestinationCard(theme, destination),
          const Divider(height: 26),
          BackupTargetsPanel(
            key: _targetsPanelKey,
            service: ref.read(backupTargetServiceProvider),
            onChanged: () => unawaited(_refreshStorage(reloadTargets: false)),
          ),
        ],
      ],
    );
  }

  Widget _buildDestinationCard(
    ThemeData theme,
    BackupDestinationStatus destination,
  ) {
    final scheme = theme.colorScheme;
    final Color statusColor;
    final IconData statusIcon;
    if (!destination.configured) {
      statusColor = scheme.onSurfaceVariant;
      statusIcon = Icons.remove_circle_outline_rounded;
    } else if (destination.healthy) {
      statusColor = _okColor(theme);
      statusIcon = Icons.check_circle_rounded;
    } else if (destination.exists) {
      statusColor = scheme.tertiary;
      statusIcon = Icons.warning_amber_rounded;
    } else {
      statusColor = scheme.error;
      statusIcon = Icons.error_rounded;
    }
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(statusIcon, size: 22, color: statusColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        destination.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      destination.configured
                          ? (destination.healthy
                                ? 'Исправно'
                                : 'Требует внимания')
                          : 'Не настроено',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                if (destination.path.isEmpty)
                  Text(
                    'Путь не задан',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  )
                else
                  SelectableText(
                    destination.path,
                    maxLines: 2,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: <Widget>[
                    Text(
                      destination.configured ? 'Настроено' : 'Не настроено',
                      style: theme.textTheme.labelSmall,
                    ),
                    Text(
                      destination.exists
                          ? 'Папка доступна'
                          : 'Папка не найдена',
                      style: theme.textTheme.labelSmall,
                    ),
                    Text(
                      'Копий: ${destination.backupCount}',
                      style: theme.textTheme.labelSmall,
                    ),
                    if (destination.configured)
                      Text(
                        'Последняя: ${formatDateTime(destination.latestAt)}',
                        style: theme.textTheme.labelSmall,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VerifyBackupDialog extends ConsumerStatefulWidget {
  const _VerifyBackupDialog({required this.filePath, required this.fileName});

  final String filePath;
  final String fileName;

  @override
  ConsumerState<_VerifyBackupDialog> createState() =>
      _VerifyBackupDialogState();
}

class _VerifyBackupDialogState extends ConsumerState<_VerifyBackupDialog> {
  final TextEditingController _passphraseController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  BackupVerifyResult? _result;

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_busy) {
      return;
    }
    final passphrase = _passphraseController.text;
    if (passphrase.trim().isEmpty) {
      setState(() => _error = 'Введите парольную фразу от резервной копии.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final services = ref.read(appServicesProvider);
      final result = await services.backup.verifyBackup(
        filePath: widget.filePath,
        passphrase: passphrase,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _result = result;
        _busy = false;
      });
    } on BackupException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error.message;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = 'Не удалось проверить резервную копию: $error';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final result = _result;
    final okColor = _okColor(theme);
    return AlertDialog(
      icon: Icon(
        result == null ? Icons.fact_check_outlined : Icons.verified_rounded,
        color: result == null ? scheme.primary : okColor,
      ),
      title: const Text('Проверка резервной копии'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: result == null
              ? _buildPrompt(theme)
              : _buildResult(theme, result, okColor),
        ),
      ),
      actions: result == null
          ? <Widget>[
              TextButton(
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
                child: const Text('Отмена'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : () => unawaited(_verify()),
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded),
                label: Text(_busy ? 'Проверка…' : 'Проверить'),
              ),
            ]
          : <Widget>[
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Закрыть'),
              ),
            ],
    );
  }

  Widget _buildPrompt(ThemeData theme) {
    final scheme = theme.colorScheme;
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          'Файл: ${widget.fileName}',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Введите парольную фразу, которой была зашифрована копия. Данные в базе и сам файл изменяться не будут.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passphraseController,
          enabled: !_busy,
          autofocus: true,
          obscureText: _obscure,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_verify()),
          decoration: InputDecoration(
            labelText: context.tr('Парольная фраза'),
            prefixIcon: const Icon(Icons.key_rounded),
            suffixIcon: IconButton(
              tooltip: context.tr(_obscure ? 'Показать фразу' : 'Скрыть фразу'),
              onPressed: _busy
                  ? null
                  : () => setState(() => _obscure = !_obscure),
              icon: Icon(
                _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        if (error != null) ...<Widget>[
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildResult(
    ThemeData theme,
    BackupVerifyResult result,
    Color okColor,
  ) {
    final scheme = theme.colorScheme;
    final createdAt = result.createdAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.check_circle_rounded, color: okColor, size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Резервная копия корректна и успешно расшифрована',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _VerifyInfoRow(label: 'Файл', value: widget.fileName),
        _VerifyInfoRow(
          label: 'Устройство',
          value: result.deviceName.isEmpty ? '—' : result.deviceName,
        ),
        _VerifyInfoRow(
          label: 'Версия приложения',
          value: result.appVersion.isEmpty ? '—' : result.appVersion,
        ),
        _VerifyInfoRow(
          label: 'Дата создания',
          value: createdAt == null ? '—' : formatDateTime(createdAt),
        ),
        _VerifyInfoRow(
          label: 'Версия формата',
          value: 'v${result.formatVersion}',
        ),
        _VerifyInfoRow(
          label: 'Таблиц / строк',
          value: '${result.tableCounts.length} / ${result.totalRows}',
        ),
        _VerifyInfoRow(
          label: 'Записей Vault',
          value: '${result.vaultSecretsCount}',
        ),
        const SizedBox(height: 8),
        Text(
          'Проверка выполнена только для чтения: база данных и файл резервной копии не изменены.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _VerifyInfoRow extends StatelessWidget {
  const _VerifyInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}
