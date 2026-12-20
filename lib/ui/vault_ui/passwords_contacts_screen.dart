/// Экран «Пароли и контакты»: Vault (AES-256-GCM), CSV/.lsyncvault и контакты.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/contact_models.dart';
import '../../vault/contacts/contacts_sync_service.dart';
import '../../vault/passwords/password_generator.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/reauth_dialog.dart';
import 'password_widgets.dart';

class PasswordsContactsScreen extends ConsumerStatefulWidget {
  const PasswordsContactsScreen({super.key});

  @override
  ConsumerState<PasswordsContactsScreen> createState() =>
      _PasswordsContactsScreenState();
}

class _PasswordsContactsScreenState extends ConsumerState<PasswordsContactsScreen> {
  AppServices? _services;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _services = ref.read(appServicesProvider);
      // Раздел «Пароли» защищён FLAG_SECURE, пока открыт на экране.
      _services!.auth.addSecureReason('vault');
    });
  }

  @override
  void dispose() {
    _services?.auth.removeSecureReason('vault');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(
        children: <Widget>[
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: const TabBar(
              tabs: <Widget>[
                Tab(icon: Icon(Icons.key_rounded), text: 'Пароли (Vault)'),
                Tab(icon: Icon(Icons.contacts_rounded), text: 'Контакты'),
              ],
            ),
          ),
          const Expanded(
            child: TabBarView(
              children: <Widget>[
                _PasswordsTab(),
                _ContactsTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PasswordsTab extends ConsumerStatefulWidget {
  const _PasswordsTab();

  @override
  ConsumerState<_PasswordsTab> createState() => _PasswordsTabState();
}

class _PasswordsTabState extends ConsumerState<_PasswordsTab> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _statusLoaded = false;
  bool _initialized = false;
  bool _recoveryConfirmed = false;
  bool _hasRecoveryKey = false;
  bool _busy = false;
  VaultBackupInfo? _backupInfo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshStatus();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    final services = ref.read(appServicesProvider);
    final initialized = await services.vault.isInitialized();
    final confirmed = await services.vault.isRecoveryKeyConfirmed();
    final hasKey = await services.vault.hasRecoveryKey();
    final backupInfo = await services.vault.getAutomaticBackupStatus();
    if (mounted) {
      setState(() {
        _initialized = initialized;
        _recoveryConfirmed = confirmed;
        _hasRecoveryKey = hasKey;
        _backupInfo = backupInfo;
        _statusLoaded = true;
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

  Future<void> _showMessage(String title, String message) async {
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  Future<bool> _reauth(String reason) {
    return requireReauth(context, ref, reason: reason);
  }

  Future<bool> _showRecoveryKeyDialog(RecoveryKey key) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.key_rounded),
        title: const Text('Ключ восстановления Vault (Recovery Key)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Сохраните 25 слов в надёжном месте (бумага или менеджер паролей). '
                'Это единственный способ восстановить пароли при утрате устройства или переустановке ОС.',
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Theme.of(dialogContext).colorScheme.surfaceContainerHighest,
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
                'Одной строкой: ${key.phrase}',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              Text(
                'Отпечаток ключа: ${key.verifier.substring(0, 16)}…',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Позже'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.check_rounded),
            label: const Text('Я сохранил(а) ключ'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final services = ref.read(appServicesProvider);
      await services.vault.confirmRecoveryKeySaved();
      await _refreshStatus();
      _snack('Ключ восстановления подтверждён.');
    }
    return confirmed == true;
  }

  Future<void> _createVault() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final services = ref.read(appServicesProvider);
      final result = await services.vault.createVault();
      if (!mounted) {
        return;
      }
      await _showRecoveryKeyDialog(result.recoveryKey);
      await _refreshStatus();
      _snack('Хранилище паролей создано (AES-256-GCM). Отпечаток ключа: ${result.fingerprint}');
    } on VaultException catch (error) {
      await _showMessage('Ошибка создания хранилища', error.message);
    } catch (error) {
      await _showMessage('Ошибка создания хранилища', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _regenerateRecoveryKey() async {
    if (_busy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    if (!await services.vault.isInitialized()) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    if (!mounted) {
      return;
    }
    if (_hasRecoveryKey) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Создать новый ключ восстановления?'),
          content: const Text(
            'Старая фраза Recovery Key перестанет действовать. Новый ключ нужно сохранить и подтвердить.',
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
      if (ok != true) {
        return;
      }
    }
    setState(() => _busy = true);
    try {
      final key = await services.vault.regenerateRecoveryKey();
      if (!mounted) {
        return;
      }
      await _showRecoveryKeyDialog(key);
      await _refreshStatus();
    } on VaultException catch (error) {
      await _showMessage('Ошибка ключа восстановления', error.message);
    } catch (error) {
      await _showMessage('Ошибка ключа восстановления', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _exportCsv() async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    setState(() => _busy = true);
    try {
      final csv = await ref.read(appServicesProvider).vault.exportCsv();
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Сохранить CSV с паролями (Chrome/Edge)',
        fileName: 'lan_sync_passwords.csv',
        bytes: Uint8List.fromList(utf8.encode(csv)),
        mimeType: 'text/csv',
      );
      if (uri != null) {
        _snack('CSV экспортирован: $uri');
      }
    } on VaultException catch (error) {
      await _showMessage('Ошибка экспорта CSV', error.message);
    } catch (error) {
      await _showMessage('Ошибка экспорта CSV', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _exportCsvWithReauth() async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    final ok = await _reauth('Подтвердите личность для экспорта паролей в CSV');
    if (!ok) {
      return;
    }
    await _exportCsv();
  }

  Future<void> _exportVaultFileWithReauth() async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    final ok = await _reauth('Подтвердите личность для экспорта резервной копии .lsyncvault');
    if (!ok) {
      return;
    }
    if (mounted) {
      setState(() => _busy = true);
    }
    try {
      final services = ref.read(appServicesProvider);
      final content = await services.vault.exportVaultFile(deviceName: services.deviceName);
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Сохранить зашифрованную копию .lsyncvault',
        fileName: 'lan_sync_backup.lsyncvault',
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: 'application/json',
      );
      if (uri != null) {
        _snack('.lsyncvault экспортирован: $uri');
      }
    } on VaultException catch (error) {
      await _showMessage('Ошибка экспорта .lsyncvault', error.message);
    } catch (error) {
      await _showMessage('Ошибка экспорта .lsyncvault', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _importCsv() async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей или восстановите его из .lsyncvault.');
      return;
    }
    final ok = await _reauth('Подтвердите личность для импорта паролей из CSV');
    if (!ok) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите CSV-файл паролей (Chrome/Edge)',
        type: FileType.custom,
        allowedExtensions: const <String>['csv'],
      );
      if (file == null) {
        return;
      }
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      final services = ref.read(appServicesProvider);
      final count = await services.vault.importCsv(text);
      await _refreshStatus();
      _snack('Импортировано записей из CSV: $count');
    } on VaultException catch (error) {
      await _showMessage('Ошибка импорта CSV', error.message);
    } catch (error) {
      await _showMessage('Ошибка импорта CSV', '$error');
    }
  }

  Future<void> _importVaultFile() async {
    final ok = await _reauth('Подтвердите личность для восстановления хранилища из .lsyncvault');
    if (!ok) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл резервной копии .lsyncvault',
        type: FileType.custom,
        allowedExtensions: const <String>['lsyncvault', 'json'],
      );
      if (file == null) {
        return;
      }
      final bytes = await file.readAsBytes();
      final content = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) {
        return;
      }
      final phrase = await showDialog<String>(
        context: context,
        builder: (dialogContext) => const _VaultRecoveryPhraseDialog(),
      );
      if (phrase == null || phrase.trim().isEmpty) {
        return;
      }
      if (!mounted) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Заменить локальное хранилище?'),
          content: const Text(
            'Текущие записи Vault на этом устройстве будут заменены данными из файла .lsyncvault. '
            'Мастер-ключ будет восстановлен по введённой фразе Recovery Key.',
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
      final services = ref.read(appServicesProvider);
      final result = await services.vault.restoreVaultFile(content, phrase);
      await _refreshStatus();
      _snack(
        'Хранилище восстановлено из .lsyncvault: активных записей ${result.restoredEntries} '
        '(всего с tombstones: ${result.totalEntries}).',
      );
    } on VaultException catch (error) {
      await _showMessage('Не удалось восстановить хранилище', error.message);
    } catch (error) {
      await _showMessage('Не удалось восстановить хранилище', '$error');
    }
  }

  Future<void> _openEditor([PasswordEntry? entry]) async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    var initialPassword = '';
    if (entry != null) {
      try {
        initialPassword = await ref.read(appServicesProvider).vault.revealPassword(entry.id);
      } on VaultException catch (error) {
        await _showMessage('Не удалось открыть запись', error.message);
        return;
      }
    }
    if (!mounted) {
      return;
    }
    final form = await showDialog<_PasswordFormData>(
      context: context,
      builder: (dialogContext) => _PasswordEditDialog(
        entry: entry,
        initialPassword: initialPassword,
      ),
    );
    if (form == null || !mounted) {
      return;
    }
    try {
      final vault = ref.read(appServicesProvider).vault;
      await vault.saveEntry(
        id: entry?.id,
        title: form.title,
        username: form.username,
        password: form.password,
        url: form.url,
        notes: form.notes,
      );
      _snack(entry == null ? 'Пароль сохранён в Vault (AES-256-GCM).' : 'Запись обновлена.');
      await _refreshStatus();
    } on VaultException catch (error) {
      await _showMessage('Ошибка сохранения', error.message);
    } catch (error) {
      await _showMessage('Ошибка сохранения', '$error');
    }
  }

  Future<void> _copyPassword(PasswordEntry entry) async {
    try {
      final seconds = await ref.read(appServicesProvider).vault.copyPassword(entry.id);
      _snack('Пароль скопирован. Буфер обмена очистится через $seconds с.');
    } on VaultException catch (error) {
      await _showMessage('Не удалось скопировать пароль', error.message);
    } catch (error) {
      _snack('Не удалось скопировать пароль: $error');
    }
  }

  Future<void> _deleteEntry(PasswordEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить запись?'),
        content: Text(
          'Запись «${entry.title.isEmpty ? 'Без названия' : entry.title}» будет помечена как удалённая (tombstone) '
          'и удалится на сопряжённых устройствах при следующей синхронизации.',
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
    try {
      await ref.read(appServicesProvider).vault.deleteEntry(entry.id);
      await _refreshStatus();
      _snack('Запись удалена.');
    } on VaultException catch (error) {
      await _showMessage('Ошибка удаления', error.message);
    }
  }

  String _initialOf(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '?';
    }
    return trimmed.substring(0, 1).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);

    if (!_statusLoaded) {
      return const Center(child: CircularProgressIndicator());
    }

    if (!_initialized) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      CircleAvatar(
                        radius: 26,
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(Icons.lock_rounded, color: scheme.onPrimaryContainer),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Хранилище паролей LAN Sync (Vault)',
                          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Android не даёт сторонним приложениям доступ к системному менеджеру паролей, поэтому LAN Sync использует собственное локальное хранилище. '
                    'Пароли шифруются AES-256-GCM мастер-ключом, который хранится в защищённом хранилище ОС (Android Keystore / Windows Credential Manager).',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'При создании Vault генерируется ключ восстановления Recovery Key — мнемоническая фраза из 25 слов. '
                    'Он обёртывает мастер-ключ и позволяет восстановить базу из зашифрованного резервного файла .lsyncvault. '
                    'Поддерживаются импорт/экспорт CSV (Chrome/Edge) и слияние записей между устройствами по id и updatedAt.',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _busy ? null : _createVault,
                        icon: const Icon(Icons.enhanced_encryption_rounded),
                        label: Text(_busy ? 'Создание…' : 'Создать хранилище и получить Recovery Key'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _importVaultFile,
                        icon: const Icon(Icons.restore_rounded),
                        label: const Text('Восстановить из .lsyncvault'),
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

    return Column(
      children: <Widget>[
        if (!_recoveryConfirmed || !_hasRecoveryKey)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Card(
              color: scheme.tertiaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.key_rounded, color: scheme.onTertiaryContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        !_hasRecoveryKey
                            ? 'Хранилище получено с сопряжённого устройства. Создайте локальный ключ восстановления и сохраните его.'
                            : 'Ключ восстановления не подтверждён. Сохраните 25 слов Recovery Key.',
                        style: TextStyle(color: scheme.onTertiaryContainer),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: _busy ? null : _regenerateRecoveryKey,
                      child: Text(!_hasRecoveryKey ? 'Создать ключ' : 'Показать новый ключ'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: StreamBuilder<List<PasswordEntry>>(
            stream: services.vault.watchEntries(),
            builder: (context, snapshot) {
              final entries = snapshot.data;
              if (entries == null) {
                return const SizedBox.shrink();
              }
              final signature = entries
                  .map((entry) => '${entry.id}:${entry.updatedAt.millisecondsSinceEpoch}')
                  .join('|');
              return PasswordHealthCard(
                vault: services.vault,
                signature: signature,
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                controller: _searchController,
                onChanged: (value) {
                  setState(() {
                    _query = value;
                  });
                },
                decoration: InputDecoration(
                  labelText: 'Поиск по названию, логину, URL и заметкам',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Очистить',
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _query = '';
                            });
                          },
                        ),
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _openEditor(),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Добавить пароль'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _importCsv,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Импорт CSV'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _exportCsvWithReauth,
                      icon: const Icon(Icons.file_download_outlined),
                      label: const Text('Экспорт CSV'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _importVaultFile,
                      icon: const Icon(Icons.restore_rounded),
                      label: const Text('Импорт .lsyncvault'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _exportVaultFileWithReauth,
                      icon: const Icon(Icons.backup_outlined),
                      label: const Text('Экспорт .lsyncvault'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Копирование пароля кладёт его в буфер обмена с автоочисткой (по умолчанию 30 с). Экспорт и импорт требуют повторного подтверждения личности (биометрия или PIN).',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (_backupInfo != null && _backupInfo!.configured) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.backup_outlined,
                      size: 16,
                      color: _backupInfo!.exists ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _backupInfo!.exists
                            ? 'Авторезервная копия Vault на ПК: ${_backupInfo!.filePath} · обновлена ${formatDateTime(_backupInfo!.updatedAt)}'
                            : 'Авторезервная копия Vault на ПК: ${_backupInfo!.filePath} (будет создана автоматически после сохранения Recovery Key и изменений Vault)',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _backupInfo!.exists ? scheme.primary : scheme.onSurfaceVariant,
                          fontWeight: _backupInfo!.exists ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<List<PasswordEntry>>(
            stream: services.vault.watchEntries(query: _query),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(child: Text('Ошибка загрузки записей: ${snapshot.error}'));
              }
              final entries = snapshot.data;
              if (entries == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (entries.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.key_off_rounded, size: 48, color: scheme.onSurfaceVariant),
                        const SizedBox(height: 10),
                        Text(
                          _query.isEmpty
                              ? 'Записей пока нет. Нажмите «Добавить пароль» или импортируйте CSV.'
                              : 'Ничего не найдено по запросу «$_query».',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final title = entry.title.isEmpty ? 'Без названия' : entry.title;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: CircleAvatar(child: Text(_initialOf(title))),
                      title: Text(title),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (entry.username.isNotEmpty) Text(entry.username),
                          if (entry.url.isNotEmpty)
                            Text(
                              entry.url,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
                            ),
                          if (entry.notes.isNotEmpty)
                            Text(
                              entry.notes,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          Text(
                            'Обновлено: ${formatDateTime(entry.updatedAt)}',
                            style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: 'Скопировать пароль (буфер очистится автоматически)',
                            icon: const Icon(Icons.copy_rounded),
                            onPressed: () => _copyPassword(entry),
                          ),
                          IconButton(
                            tooltip: 'Изменить',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _openEditor(entry),
                          ),
                          IconButton(
                            tooltip: 'Удалить',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => _deleteEntry(entry),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ContactsTab extends ConsumerStatefulWidget {
  const _ContactsTab();

  @override
  ConsumerState<_ContactsTab> createState() => _ContactsTabState();
}

class _ContactsTabState extends ConsumerState<_ContactsTab> {
  List<ContactRecord> _records = const <ContactRecord>[];
  ContactsBackupStatus? _status;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reload();
    });
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _reload() async {
    try {
      final services = ref.read(appServicesProvider);
      final records = await services.contacts.loadRecords();
      final status = await services.contacts.getBackupStatus();
      if (mounted) {
        setState(() {
          _records = records;
          _status = status;
          _loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
        });
        _snack('Не удалось загрузить контакты: $error');
      }
    }
  }

  Future<void> _syncNowContacts() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final services = ref.read(appServicesProvider);
      if (services.contacts.isSystemContactsSupported) {
        try {
          await services.contacts.syncFromSystem();
        } on ContactsSyncException catch (error) {
          _snack(error.message);
        } catch (error) {
          _snack('Ошибка чтения адресной книги Android: $error');
        }
      }
      await services.contacts.exportBackupFiles();
      await services.engine.syncNow();
      await _reload();
      _snack('Контакты синхронизированы. Статус операций — в журнале и на дашборде.');
    } catch (error) {
      _snack('Ошибка синхронизации контактов: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _importVCard() async {
    if (_busy) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл vCard (.vcf)',
        type: FileType.custom,
        allowedExtensions: const <String>['vcf', 'vcard'],
      );
      if (file == null || !mounted) {
        return;
      }
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) {
        return;
      }
      setState(() => _busy = true);
      final services = ref.read(appServicesProvider);
      final count = await services.contacts.importVCardContent(text);
      await services.engine.syncNow();
      await _reload();
      _snack(count == 0
          ? 'В файле не найдено контактов vCard.'
          : 'Импортировано контактов из .vcf: $count');
    } on ContactsSyncException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось импортировать .vcf: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _restoreBackupFile() async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Восстановить контакты из contacts_backup.vcf?'),
        content: const Text(
          'Контакты из файла [КорневаяПапка]/Contacts/contacts_backup.vcf будут добавлены и обновлены '
          'в локальной БД и адресной книге. Существующие контакты с теми же телефонами/email объединятся без дубликатов.',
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
    setState(() => _busy = true);
    try {
      final services = ref.read(appServicesProvider);
      final count = await services.contacts.restoreFromBackupFile();
      await services.engine.syncNow();
      await _reload();
      _snack('Восстановлено контактов из contacts_backup.vcf: $count');
    } on ContactsSyncException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось восстановить контакты: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openEditor([ContactRecord? record]) async {
    final form = await showDialog<_ContactFormData>(
      context: context,
      builder: (dialogContext) => _ContactEditDialog(record: record),
    );
    if (form == null || !mounted) {
      return;
    }
    try {
      final services = ref.read(appServicesProvider);
      final existing = record ??
          ContactRecord(
            id: '',
            displayName: '',
            updatedAt: DateTime.now().toUtc(),
          );
      final saved = ContactRecord(
        id: existing.id.isEmpty
            ? 'pc-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
            : existing.id,
        displayName: form.displayName,
        firstName: form.firstName.isEmpty ? null : form.firstName,
        lastName: form.lastName.isEmpty ? null : form.lastName,
        phones: form.phones,
        emails: form.emails,
        company: form.company.isEmpty ? null : form.company,
        notes: form.notes.isEmpty ? null : form.notes,
        updatedAt: DateTime.now().toUtc(),
        isDeleted: false,
        systemId: existing.systemId,
      );
      await services.contacts.saveContact(saved);
      await _reload();
      _snack(record == null ? 'Контакт добавлен.' : 'Контакт обновлён.');
    } catch (error) {
      _snack('Не удалось сохранить контакт: $error');
    }
  }

  Future<void> _deleteContact(ContactRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить контакт?'),
        content: Text(
          'Контакт «${record.displayName.isEmpty ? 'Без имени' : record.displayName}» будет удалён на этом устройстве '
          'и на сопряжённом устройстве при следующей синхронизации.',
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
      final services = ref.read(appServicesProvider);
      await services.contacts.deleteContact(record.id);
      await _reload();
      _snack('Контакт удалён.');
    } catch (error) {
      _snack('Не удалось удалить контакт: $error');
    }
  }

  String _initials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      return '?';
    }
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return (parts[0].substring(0, 1) + parts[1].substring(0, 1)).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(Icons.contacts_rounded, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Контакты и резервные копии .vcf',
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Text('${_records.length} контактов', style: theme.textTheme.bodySmall),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    status == null
                        ? ''
                        : status.systemContactsSupported
                            ? 'Источник: системная адресная книга Android (flutter_contacts). Чтение/запись через vCard (.vcf) + JSON-метаданные (ID, updatedAt); общий contacts_backup.vcf и отдельные карточки формируются на ПК в [КорневаяПапка]/Contacts.'
                            : 'Windows: контакты хранятся в локальной БД, резервные копии автоматически обновляются в ${status.directoryPath ?? '[КорневаяПапка]/Contacts'} '
                                '(contacts_backup.vcf, отдельные карточки .vcf и contacts_metadata.json). Двустороннее слияние по ID/телефону без дубликатов — побеждает свежий updatedAt.',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  if (status != null && !status.systemContactsSupported) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      'Статус .vcf: ${status.backupExists ? 'contacts_backup.vcf на месте' : 'файл ещё не создан'} · '
                      'обновлён: ${formatDateTime(status.updatedAt)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: status.backupExists ? scheme.primary : scheme.tertiary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _busy ? null : _syncNowContacts,
                        icon: const Icon(Icons.sync_rounded),
                        label: Text(_busy ? 'Синхронизация…' : 'Синхронизировать контакты с ПК'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _openEditor(),
                        icon: const Icon(Icons.person_add_alt_rounded),
                        label: const Text('Добавить контакт'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _importVCard,
                        icon: const Icon(Icons.file_upload_outlined),
                        label: const Text('Импорт .vcf'),
                      ),
                      if (!ref.read(appServicesProvider).contacts.isSystemContactsSupported)
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _restoreBackupFile,
                          icon: const Icon(Icons.settings_backup_restore_rounded),
                          label: const Text('Восстановить из .vcf'),
                        ),
                      OutlinedButton.icon(
                        onPressed: _reload,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Обновить'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _records.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.person_search_outlined, size: 48, color: scheme.onSurfaceVariant),
                        const SizedBox(height: 10),
                        Text('Контактов пока нет', style: theme.textTheme.titleMedium),
                        const SizedBox(height: 4),
                        Text(
                          'На Android нажмите «Синхронизировать контакты с ПК» и выдайте разрешение на чтение/запись контактов. '
                          'На ПК контакты можно добавить вручную или получить с телефона.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: _records.length,
                  itemBuilder: (context, index) {
                    final record = _records[index];
                    final details = <String>[
                      ...record.phones,
                      ...record.emails,
                    ].join(' · ');
                    final lines = <String>[
                      if (details.isNotEmpty) details,
                      if ((record.company ?? '').trim().isNotEmpty) record.company!.trim(),
                      'Обновлён: ${formatDateTime(record.updatedAt)}',
                    ];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(child: Text(_initials(record.displayName))),
                        title: Text(record.displayName.isEmpty ? 'Без имени' : record.displayName),
                        subtitle: Text(lines.join('\n')),
                        isThreeLine: lines.length >= 2,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: 'Изменить',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _openEditor(record),
                            ),
                            IconButton(
                              tooltip: 'Удалить',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => _deleteContact(record),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _PasswordFormData {
  const _PasswordFormData({
    required this.title,
    required this.username,
    required this.password,
    required this.url,
    required this.notes,
  });

  final String title;
  final String username;
  final String password;
  final String url;
  final String notes;
}

class _PasswordEditDialog extends StatefulWidget {
  const _PasswordEditDialog({this.entry, required this.initialPassword});

  final PasswordEntry? entry;
  final String initialPassword;

  @override
  State<_PasswordEditDialog> createState() => _PasswordEditDialogState();
}

class _PasswordEditDialogState extends State<_PasswordEditDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _urlController;
  late final TextEditingController _notesController;
  late final PasswordGenerator _generator;
  PasswordGeneratorOptions _generatorOptions = const PasswordGeneratorOptions();
  bool _showGenerator = false;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    _generator = PasswordGenerator();
    _titleController = TextEditingController(text: entry?.title ?? '');
    _usernameController = TextEditingController(text: entry?.username ?? '');
    _passwordController = TextEditingController(text: widget.initialPassword);
    _urlController = TextEditingController(text: entry?.url ?? '');
    _notesController = TextEditingController(text: entry?.notes ?? '');
    _passwordController.addListener(_onPasswordChanged);
  }

  @override
  void dispose() {
    _passwordController.removeListener(_onPasswordChanged);
    _titleController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _urlController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _onPasswordChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _generatePassword() {
    final password = _generator.generate(_generatorOptions);
    setState(() {
      _passwordController.text = password;
      _obscure = false;
    });
  }

  void _updateGeneratorOptions(PasswordGeneratorOptions next) {
    var normalized = next;
    if (!normalized.includeLowercase &&
        !normalized.includeUppercase &&
        !normalized.includeDigits &&
        !normalized.includeSymbols) {
      // Хотя бы один набор символов должен оставаться включённым.
      normalized = normalized.copyWith(includeLowercase: true);
    }
    setState(() {
      _generatorOptions = normalized;
      _passwordController.text = _generator.generate(normalized);
      _obscure = false;
    });
  }

  Widget _buildGeneratorPanel(ThemeData theme) {
    final scheme = theme.colorScheme;
    final entropy = PasswordGenerator.entropyBits(_generatorOptions).round();
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'Длина пароля: ${_generatorOptions.length}',
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                'Энтропия: $entropy бит',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          Slider(
            value: _generatorOptions.length.toDouble(),
            min: 12,
            max: 64,
            divisions: 52,
            label: '${_generatorOptions.length}',
            onChanged: (value) => _updateGeneratorOptions(
              _generatorOptions.copyWith(length: value.round()),
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              FilterChip(
                label: const Text('A-Z'),
                selected: _generatorOptions.includeUppercase,
                onSelected: (value) => _updateGeneratorOptions(
                  _generatorOptions.copyWith(includeUppercase: value),
                ),
              ),
              FilterChip(
                label: const Text('a-z'),
                selected: _generatorOptions.includeLowercase,
                onSelected: (value) => _updateGeneratorOptions(
                  _generatorOptions.copyWith(includeLowercase: value),
                ),
              ),
              FilterChip(
                label: const Text('0-9'),
                selected: _generatorOptions.includeDigits,
                onSelected: (value) => _updateGeneratorOptions(
                  _generatorOptions.copyWith(includeDigits: value),
                ),
              ),
              FilterChip(
                label: const Text('Символы !@#…'),
                selected: _generatorOptions.includeSymbols,
                onSelected: (value) => _updateGeneratorOptions(
                  _generatorOptions.copyWith(includeSymbols: value),
                ),
              ),
              FilterChip(
                label: const Text('Без похожих (i l 1 L o 0 O)'),
                selected: _generatorOptions.excludeAmbiguous,
                onSelected: (value) => _updateGeneratorOptions(
                  _generatorOptions.copyWith(excludeAmbiguous: value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilledButton.tonalIcon(
                onPressed: _generatePassword,
                icon: const Icon(Icons.casino_outlined),
                label: const Text('Сгенерировать ещё'),
              ),
              Text(
                'Random.secure, гарантированный символ из каждого набора',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _submit() {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Введите название (например, сайт или сервис)');
      return;
    }
    Navigator.of(context).pop(
      _PasswordFormData(
        title: title,
        username: _usernameController.text.trim(),
        password: _passwordController.text,
        url: _urlController.text.trim(),
        notes: _notesController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.entry == null ? 'Новый пароль' : 'Редактирование пароля'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _titleController,
                autofocus: widget.entry == null,
                decoration: const InputDecoration(
                  labelText: 'Название *',
                  prefixIcon: Icon(Icons.title_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _usernameController,
                decoration: const InputDecoration(
                  labelText: 'Логин / email',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _passwordController,
                obscureText: _obscure,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Пароль',
                  prefixIcon: const Icon(Icons.password_rounded),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Показать' : 'Скрыть',
                    icon: Icon(
                      _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              PasswordStrengthView(password: _passwordController.text),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    setState(() {
                      _showGenerator = !_showGenerator;
                    });
                    if (_showGenerator && _passwordController.text.isEmpty) {
                      _generatePassword();
                    }
                  },
                  icon: Icon(
                    _showGenerator
                        ? Icons.expand_less_rounded
                        : Icons.auto_awesome_rounded,
                  ),
                  label: Text(
                    _showGenerator ? 'Скрыть генератор паролей' : 'Генератор паролей',
                  ),
                ),
              ),
              if (_showGenerator) _buildGeneratorPanel(theme),
              const SizedBox(height: 10),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'URL сайта',
                  prefixIcon: Icon(Icons.link_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notesController,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Заметки',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 8),
              Text(
                'Пароль шифруется AES-256-GCM с привязкой к id записи (AAD). Открытый пароль нигде не сохраняется.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined),
          label: const Text('Сохранить'),
        ),
      ],
    );
  }
}

class _VaultRecoveryPhraseDialog extends StatefulWidget {
  const _VaultRecoveryPhraseDialog();

  @override
  State<_VaultRecoveryPhraseDialog> createState() => _VaultRecoveryPhraseDialogState();
}

class _VaultRecoveryPhraseDialogState extends State<_VaultRecoveryPhraseDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ключ восстановления Recovery Key'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Введите 25 слов ключа восстановления, который был показан при создании Vault. '
              'Фраза используется для разворачивания мастер-ключа из файла .lsyncvault.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              minLines: 3,
              maxLines: 5,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Фраза Recovery Key',
                hintText: 'слово1 слово2 слово3 …',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Продолжить'),
        ),
      ],
    );
  }
}

class _ContactFormData {
  const _ContactFormData({
    required this.displayName,
    required this.firstName,
    required this.lastName,
    required this.phones,
    required this.emails,
    required this.company,
    required this.notes,
  });

  final String displayName;
  final String firstName;
  final String lastName;
  final List<String> phones;
  final List<String> emails;
  final String company;
  final String notes;
}

class _ContactEditDialog extends StatefulWidget {
  const _ContactEditDialog({this.record});

  final ContactRecord? record;

  @override
  State<_ContactEditDialog> createState() => _ContactEditDialogState();
}

class _ContactEditDialogState extends State<_ContactEditDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _phonesController;
  late final TextEditingController _emailsController;
  late final TextEditingController _companyController;
  late final TextEditingController _notesController;
  String? _error;

  @override
  void initState() {
    super.initState();
    final record = widget.record;
    _nameController = TextEditingController(text: record?.displayName ?? '');
    _firstNameController = TextEditingController(text: record?.firstName ?? '');
    _lastNameController = TextEditingController(text: record?.lastName ?? '');
    _phonesController = TextEditingController(text: record?.phones.join(', ') ?? '');
    _emailsController = TextEditingController(text: record?.emails.join(', ') ?? '');
    _companyController = TextEditingController(text: record?.company ?? '');
    _notesController = TextEditingController(text: record?.notes ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    _phonesController.dispose();
    _emailsController.dispose();
    _companyController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  List<String> _splitList(String value) {
    return value
        .split(RegExp(r'[,;\n]+'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  void _submit() {
    final displayName = _nameController.text.trim();
    if (displayName.isEmpty) {
      setState(() => _error = 'Введите имя или название контакта');
      return;
    }
    Navigator.of(context).pop(
      _ContactFormData(
        displayName: displayName,
        firstName: _firstNameController.text.trim(),
        lastName: _lastNameController.text.trim(),
        phones: _splitList(_phonesController.text),
        emails: _splitList(_emailsController.text),
        company: _companyController.text.trim(),
        notes: _notesController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.record == null ? 'Новый контакт' : 'Редактирование контакта'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _nameController,
                autofocus: widget.record == null,
                decoration: const InputDecoration(labelText: 'Отображаемое имя *'),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _firstNameController,
                      decoration: const InputDecoration(labelText: 'Имя'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _lastNameController,
                      decoration: const InputDecoration(labelText: 'Фамилия'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _phonesController,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Телефоны (через запятую)',
                  hintText: '+7 900 000-00-00, …',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _emailsController,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email (через запятую)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _companyController,
                decoration: const InputDecoration(labelText: 'Организация'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notesController,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Заметки'),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined),
          label: const Text('Сохранить'),
        ),
      ],
    );
  }
}
