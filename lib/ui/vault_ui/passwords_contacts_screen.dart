/// Экран «Пароли и контакты»: Vault (AES-256-GCM), CSV/.lsyncvault и контакты.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n_ui.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/contact_models.dart';
import '../../vault/contacts/contacts_sync_service.dart';
import '../../vault/passwords/password_generator.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../../vault/passwords/totp.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/reauth_dialog.dart';
import 'password_widgets.dart';

import 'vault_extras_tabs.dart';

class PasswordsContactsScreen extends ConsumerStatefulWidget {
  const PasswordsContactsScreen({super.key});

  @override
  ConsumerState<PasswordsContactsScreen> createState() =>
      _PasswordsContactsScreenState();
}

class _PasswordsContactsScreenState
    extends ConsumerState<PasswordsContactsScreen> {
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
      length: 5,
      child: Column(
        children: <Widget>[
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: TabBar(
              isScrollable: true,
              tabs: <Widget>[
                Tab(
                  icon: const Icon(Icons.key_rounded),
                  text: context.tr('Пароли (Vault)'),
                ),
                Tab(
                  icon: const Icon(Icons.vpn_key_rounded),
                  text: context.tr('Passkeys'),
                ),
                Tab(
                  icon: const Icon(Icons.sticky_note_2_outlined),
                  text: context.tr('Заметки'),
                ),
                Tab(
                  icon: const Icon(Icons.password_rounded),
                  text: context.tr('TOTP'),
                ),
                Tab(
                  icon: const Icon(Icons.contacts_rounded),
                  text: context.tr('Контакты'),
                ),
              ],
            ),
          ),
          const Expanded(
            child: TabBarView(
              children: <Widget>[
                _PasswordsTab(),
                PasskeysTab(),
                VaultNotesTab(),
                _TotpTab(),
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
  String? _selectedCategory;
  bool _favoritesOnly = false;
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
      _snack(
        'Хранилище паролей создано (AES-256-GCM). Отпечаток ключа: ${result.fingerprint}',
      );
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
    final ok = await _reauth(
      'Подтвердите личность для экспорта резервной копии .lsyncvault',
    );
    if (!ok) {
      return;
    }
    if (mounted) {
      setState(() => _busy = true);
    }
    try {
      final services = ref.read(appServicesProvider);
      final content = await services.vault.exportVaultFile(
        deviceName: services.deviceName,
      );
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
      _snack(
        'Сначала создайте хранилище паролей или восстановите его из .lsyncvault.',
      );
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
    final ok = await _reauth(
      'Подтвердите личность для восстановления хранилища из .lsyncvault',
    );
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
      // null — отмена, false — заменить, true — объединить с текущим Vault.
      final mergeChoice = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Восстановление из .lsyncvault'),
          content: Text(
            _initialized
                ? 'Выберите способ восстановления:\n\n'
                      '• «Объединить» — локальные записи, TOTP и история объединятся с файлом '
                      '(побеждает более свежая запись; мастер-ключом станет ключ файла).\n'
                      '• «Заменить» — текущие данные Vault на этом устройстве будут заменены данными из файла.'
                : 'Текущие записи Vault на этом устройстве будут заменены данными из файла .lsyncvault. '
                      'Мастер-ключ будет восстановлен по введённой фразе Recovery Key.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Отмена'),
            ),
            if (_initialized) ...<Widget>[
              OutlinedButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Заменить'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Объединить'),
              ),
            ] else
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Восстановить'),
              ),
          ],
        ),
      );
      if (mergeChoice == null || !mounted) {
        return;
      }
      final services = ref.read(appServicesProvider);
      final result = await services.vault.restoreVaultFile(
        content,
        phrase,
        merge: mergeChoice,
      );
      await _refreshStatus();
      _snack(
        '${mergeChoice ? 'Хранилище объединено с .lsyncvault' : 'Хранилище восстановлено из .lsyncvault'}: '
        'активных записей ${result.restoredEntries} '
        '(всего с tombstones: ${result.totalEntries}), TOTP-записей: ${result.totpRestored}.',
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
      // Просмотр/редактирование существующего пароля требует повторного подтверждения.
      final ok = await _reauth(
        'Подтвердите личность, чтобы открыть и изменить пароль',
      );
      if (!ok || !mounted) {
        return;
      }
      try {
        initialPassword = await ref
            .read(appServicesProvider)
            .vault
            .revealPassword(entry.id);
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
      builder: (dialogContext) =>
          _PasswordEditDialog(entry: entry, initialPassword: initialPassword),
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
        category: form.category,
        tags: form.tags,
        isFavorite: form.isFavorite,
      );
      _snack(
        entry == null
            ? 'Пароль сохранён в Vault (AES-256-GCM).'
            : 'Запись обновлена.',
      );
      await _refreshStatus();
    } on VaultException catch (error) {
      await _showMessage('Ошибка сохранения', error.message);
    } catch (error) {
      await _showMessage('Ошибка сохранения', '$error');
    }
  }

  Future<void> _copyPassword(PasswordEntry entry) async {
    final ok = await _reauth('Подтвердите личность для копирования пароля');
    if (!ok || !mounted) {
      return;
    }
    try {
      final seconds = await ref
          .read(appServicesProvider)
          .vault
          .copyPassword(entry.id);
      _snack('Пароль скопирован. Буфер обмена очистится через $seconds с.');
    } on VaultException catch (error) {
      await _showMessage('Не удалось скопировать пароль', error.message);
    } catch (error) {
      _snack('Не удалось скопировать пароль: $error');
    }
  }

  Future<void> _toggleFavorite(PasswordEntry entry) async {
    try {
      await ref
          .read(appServicesProvider)
          .vault
          .setFavorite(entry.id, !entry.isFavorite);
    } on VaultException catch (error) {
      await _showMessage('Не удалось изменить избранное', error.message);
    } catch (error) {
      _snack('Не удалось изменить избранное: $error');
    }
  }

  Future<void> _showHistory(PasswordEntry entry) async {
    final ok = await _reauth(
      'Подтвердите личность для просмотра истории паролей',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      final vault = ref.read(appServicesProvider).vault;
      final history = await vault.revealPasswordHistory(entry.id);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            icon: const Icon(Icons.history_rounded),
            title: Text(
              'История паролей: ${entry.title.isEmpty ? 'Без названия' : entry.title}',
            ),
            content: SizedBox(
              width: 480,
              height: 360,
              child: history.isEmpty
                  ? const Center(
                      child: Text(
                        'Старых паролей пока нет. История появится после первой смены пароля.',
                      ),
                    )
                  : ListView.separated(
                      itemCount: history.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = history[index];
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.password_rounded),
                          title: SelectableText(
                            item.password.isEmpty ? '—' : item.password,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            'Заменён: ${formatDateTime(item.changedAt)}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              IconButton(
                                tooltip: context.tr('Скопировать'),
                                icon: const Icon(Icons.copy_rounded),
                                onPressed: () async {
                                  final seconds = await vault.copySecret(
                                    item.password,
                                  );
                                  if (mounted) {
                                    _snack(
                                      'Старый пароль скопирован. Очистка через $seconds с.',
                                    );
                                  }
                                },
                              ),
                              IconButton(
                                tooltip: context.tr('Восстановить этот пароль'),
                                icon: const Icon(Icons.restore_rounded),
                                onPressed: () async {
                                  try {
                                    await vault.saveEntry(
                                      id: entry.id,
                                      title: entry.title,
                                      username: entry.username,
                                      password: item.password,
                                      url: entry.url,
                                      notes: entry.notes,
                                      category: entry.category,
                                      tags: entry.tags,
                                      isFavorite: entry.isFavorite,
                                    );
                                    if (dialogContext.mounted) {
                                      Navigator.of(dialogContext).pop();
                                    }
                                    _snack(
                                      'Пароль восстановлен из истории. Предыдущий пароль сохранён в истории.',
                                    );
                                  } on VaultException catch (error) {
                                    _snack(error.message);
                                  }
                                },
                              ),
                            ],
                          ),
                        );
                      },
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
    } on VaultException catch (error) {
      await _showMessage('Не удалось загрузить историю', error.message);
    } catch (error) {
      await _showMessage('Не удалось загрузить историю', '$error');
    }
  }

  Future<void> _checkBreaches() async {
    if (!_initialized || _busy) {
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность для проверки паролей по базе утечек HIBP',
    );
    if (!ok || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final found = await ref
          .read(appServicesProvider)
          .vault
          .checkBreachedPasswords();
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          final theme = Theme.of(dialogContext);
          return AlertDialog(
            icon: Icon(
              found.isEmpty
                  ? Icons.verified_user_rounded
                  : Icons.gpp_bad_rounded,
              color: found.isEmpty
                  ? theme.colorScheme.primary
                  : theme.colorScheme.error,
            ),
            title: const Text('Проверка утечек HIBP'),
            content: SizedBox(
              width: 500,
              height: 360,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    found.isEmpty
                        ? 'Паролей, найденных в публичных утечках Have I Been Pwned, не обнаружено.'
                        : 'Найдено паролей в утечках: ${found.length}. Замените их с помощью генератора паролей.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: found.isEmpty ? null : theme.colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: found.isEmpty
                        ? const SizedBox.shrink()
                        : ListView.separated(
                            itemCount: found.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final item = found[index];
                              return ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.warning_amber_rounded,
                                ),
                                title: Text(
                                  item.title.isEmpty
                                      ? 'Без названия'
                                      : item.title,
                                ),
                                subtitle: Text(
                                  item.username.isEmpty ? '—' : item.username,
                                ),
                                trailing: Text(
                                  '${item.count} раз',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.error,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Проверка выполняется по k-anonymity: на сервер HIBP отправляются только первые 5 символов SHA-1-хеша; '
                    'сами пароли не покидают устройство.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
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
          );
        },
      );
    } on VaultException catch (error) {
      await _showMessage('Ошибка проверки утечек', error.message);
    } catch (error) {
      await _showMessage('Ошибка проверки утечек', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String?> _askSharePassphrase({required String title}) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.lock_outline_rounded),
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Введите парольную фразу (минимум 8 символов). Она нужна для расшифровки кода шаринга на другом устройстве; '
                'передайте её отдельно от кода.',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: false,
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
            child: const Text('Продолжить'),
          ),
        ],
      ),
    );
    return result;
  }

  Future<void> _shareEntry(PasswordEntry entry) async {
    final ok = await _reauth(
      'Подтвердите личность для экспорта записи в код шаринга',
    );
    if (!ok || !mounted) {
      return;
    }
    final passphrase = await _askSharePassphrase(
      title:
          'Шаринг записи «${entry.title.isEmpty ? 'Без названия' : entry.title}»',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    try {
      final payload = await ref
          .read(appServicesProvider)
          .vault
          .exportEntryShare(entry.id, passphrase);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(Icons.share_rounded),
          title: const Text('Код шаринга записи Vault'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'Передайте код шаринга получателю, а парольную фразу — отдельным защищённым каналом. '
                    'Код зашифрован AES-256-GCM (ключ из парольной фразы, PBKDF2-HMAC-SHA256).',
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(dialogContext)
                          .colorScheme
                          .surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: SelectableText(
                      payload,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: payload));
                          _snack('Код шаринга скопирован в буфер обмена.');
                        },
                        icon: const Icon(Icons.copy_rounded),
                        label: const Text('Копировать код'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: passphrase),
                          );
                          _snack('Парольная фраза скопирована в буфер обмена.');
                        },
                        icon: const Icon(Icons.key_rounded),
                        label: const Text('Копировать фразу'),
                      ),
                    ],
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
        ),
      );
    } on VaultException catch (error) {
      await _showMessage('Ошибка шаринга', error.message);
    } catch (error) {
      await _showMessage('Ошибка шаринга', '$error');
    }
  }

  Future<void> _importShare() async {
    if (!_initialized) {
      _snack('Сначала создайте хранилище паролей.');
      return;
    }
    if (!await _reauth(
      'Подтвердите личность для импорта записи из кода шаринга',
    )) {
      return;
    }
    if (!mounted) {
      return;
    }
    final payloadController = TextEditingController();
    final phraseController = TextEditingController();
    final data = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.input_rounded),
        title: const Text('Импорт записи из кода шаринга'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: payloadController,
                minLines: 3,
                maxLines: 5,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.tr('Код шаринга'),
                  prefixIcon: const Icon(Icons.qr_code_2_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: phraseController,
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
            onPressed: () => Navigator.of(dialogContext)
                .pop(<String>[payloadController.text, phraseController.text]),
            child: const Text('Импортировать'),
          ),
        ],
      ),
    );
    if (data == null || !mounted) {
      return;
    }
    try {
      final saved = await ref
          .read(appServicesProvider)
          .vault
          .importEntryShare(data[0], data[1]);
      await _refreshStatus();
      _snack('Запись «${saved.title}» импортирована из кода шаринга.');
    } on VaultException catch (error) {
      await _showMessage('Не удалось импортировать запись', error.message);
    } catch (error) {
      await _showMessage('Не удалось импортировать запись', '$error');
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
                        child: Icon(
                          Icons.lock_rounded,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Хранилище паролей LAN Sync (Vault)',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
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
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _busy ? null : _createVault,
                        icon: const Icon(Icons.enhanced_encryption_rounded),
                        label: Text(
                          _busy
                              ? 'Создание…'
                              : 'Создать хранилище и получить Recovery Key',
                        ),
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
                      child: Text(
                        !_hasRecoveryKey
                            ? 'Создать ключ'
                            : 'Показать новый ключ',
                      ),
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
                  .map(
                    (entry) =>
                        '${entry.id}:${entry.updatedAt.millisecondsSinceEpoch}',
                  )
                  .join('|');
              return PasswordHealthCard(
                vault: services.vault,
                signature: signature,
                onOpenEntry: (id) {
                  PasswordEntry? target;
                  for (final entry in entries) {
                    if (entry.id == id) {
                      target = entry;
                      break;
                    }
                  }
                  if (target == null) {
                    _snack('Запись не найдена');
                    return;
                  }
                  unawaited(_openEditor(target));
                },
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
                  labelText: context.tr(
                    'Поиск по названию, логину, URL и заметкам',
                  ),
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.tr('Очистить'),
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
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _checkBreaches,
                      icon: const Icon(Icons.gpp_maybe_outlined),
                      label: const Text('Проверить утечки'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _importShare,
                      icon: const Icon(Icons.input_rounded),
                      label: const Text('Импорт из кода шаринга'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => showDialog<void>(
                              context: context,
                              builder: (_) => const VaultBridgeDialog(),
                            ),
                      icon: const Icon(Icons.extension_rounded),
                      label: const Text('Автозаполнение в браузере'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Копирование пароля кладёт его в буфер обмена с автоочисткой (по умолчанию 30 с). Экспорт и импорт требуют повторного подтверждения личности (биометрия или PIN).',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (_backupInfo != null && _backupInfo!.configured) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.backup_outlined,
                      size: 16,
                      color: _backupInfo!.exists
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _backupInfo!.exists
                            ? 'Авторезервная копия Vault на ПК: ${_backupInfo!.filePath} · обновлена ${formatDateTime(_backupInfo!.updatedAt)}'
                            : 'Авторезервная копия Vault на ПК: ${_backupInfo!.filePath} (будет создана автоматически после сохранения Recovery Key и изменений Vault)',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _backupInfo!.exists
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                          fontWeight: _backupInfo!.exists
                              ? FontWeight.w600
                              : FontWeight.normal,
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
                return Center(
                  child: Text('Ошибка загрузки записей: ${snapshot.error}'),
                );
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
                        Icon(
                          Icons.key_off_rounded,
                          size: 48,
                          color: scheme.onSurfaceVariant,
                        ),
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
              final categories = <String>{
                for (final entry in entries)
                  if (entry.category.trim().isNotEmpty) entry.category.trim(),
                ?_selectedCategory,
              }.toList()..sort();
              final hasFavorites = entries.any((entry) => entry.isFavorite);
              final visible =
                  entries
                      .where(
                        (entry) =>
                            (!_favoritesOnly || entry.isFavorite) &&
                            (_selectedCategory == null ||
                                entry.category.trim() == _selectedCategory),
                      )
                      .toList()
                    ..sort((a, b) {
                      if (a.isFavorite != b.isFavorite) {
                        return a.isFavorite ? -1 : 1;
                      }
                      return a.title.toLowerCase().compareTo(
                        b.title.toLowerCase(),
                      );
                    });
              return Column(
                children: <Widget>[
                  if (categories.isNotEmpty || hasFavorites)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: <Widget>[
                            ChoiceChip(
                              label: const Text('Все'),
                              selected:
                                  _selectedCategory == null && !_favoritesOnly,
                              onSelected: (_) => setState(() {
                                _selectedCategory = null;
                                _favoritesOnly = false;
                              }),
                            ),
                            if (hasFavorites) ...<Widget>[
                              const SizedBox(width: 8),
                              FilterChip(
                                avatar: Icon(
                                  Icons.star_rounded,
                                  size: 18,
                                  color: _favoritesOnly
                                      ? scheme.onSecondaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                                label: const Text('Избранное'),
                                selected: _favoritesOnly,
                                onSelected: (value) => setState(() {
                                  _favoritesOnly = value;
                                }),
                              ),
                            ],
                            for (final category in categories) ...<Widget>[
                              const SizedBox(width: 8),
                              ChoiceChip(
                                label: Text(category),
                                selected: _selectedCategory == category,
                                onSelected: (selected) => setState(() {
                                  _selectedCategory = selected
                                      ? category
                                      : null;
                                }),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  Expanded(
                    child: visible.isEmpty
                        ? Center(
                            child: Text(
                              'Нет записей по выбранному фильтру. Снимите фильтр «Избранное» или выберите категорию «Все».',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: visible.length,
                            itemBuilder: (context, index) {
                              final entry = visible[index];
                              final title = entry.title.isEmpty
                                  ? 'Без названия'
                                  : entry.title;
                              return Card(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  leading: CircleAvatar(
                                    child: Text(_initialOf(title)),
                                  ),
                                  title: Text(title),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      if (entry.username.isNotEmpty)
                                        Text(entry.username),
                                      if (entry.url.isNotEmpty)
                                        Text(
                                          entry.url,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(color: scheme.primary),
                                        ),
                                      if (entry.category.isNotEmpty ||
                                          entry.tags.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 3,
                                          ),
                                          child: Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            children: <Widget>[
                                              if (entry.category.isNotEmpty)
                                                Chip(
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  materialTapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                  label: Text(entry.category),
                                                  labelStyle: theme
                                                      .textTheme
                                                      .labelSmall,
                                                  padding: EdgeInsets.zero,
                                                ),
                                              if (entry.tags.isNotEmpty)
                                                Text(
                                                  '#${entry.tags.replaceAll(', ', ' #')}',
                                                  style: theme
                                                      .textTheme
                                                      .labelSmall
                                                      ?.copyWith(
                                                        color: scheme.primary,
                                                      ),
                                                ),
                                            ],
                                          ),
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
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      IconButton(
                                        tooltip: entry.isFavorite
                                            ? 'Убрать из избранного'
                                            : 'В избранное',
                                        icon: Icon(
                                          entry.isFavorite
                                              ? Icons.star_rounded
                                              : Icons.star_border_rounded,
                                          color: entry.isFavorite
                                              ? Colors.amber.shade700
                                              : scheme.onSurfaceVariant,
                                        ),
                                        onPressed: () => _toggleFavorite(entry),
                                      ),
                                      IconButton(
                                        tooltip: context.tr(
                                          'Скопировать пароль (буфер очистится автоматически)',
                                        ),
                                        icon: const Icon(Icons.copy_rounded),
                                        onPressed: () => _copyPassword(entry),
                                      ),
                                      PopupMenuButton<String>(
                                        tooltip: context.tr('Действия'),
                                        onSelected: (action) {
                                          switch (action) {
                                            case 'edit':
                                              unawaited(_openEditor(entry));
                                            case 'history':
                                              unawaited(_showHistory(entry));
                                            case 'share':
                                              unawaited(_shareEntry(entry));
                                            case 'delete':
                                              unawaited(_deleteEntry(entry));
                                          }
                                        },
                                        itemBuilder: (menuContext) =>
                                            const <PopupMenuEntry<String>>[
                                              PopupMenuItem<String>(
                                                value: 'edit',
                                                child: ListTile(
                                                  dense: true,
                                                  contentPadding:
                                                      EdgeInsets.zero,
                                                  leading: Icon(
                                                    Icons.edit_outlined,
                                                  ),
                                                  title: Text('Изменить'),
                                                ),
                                              ),
                                              PopupMenuItem<String>(
                                                value: 'history',
                                                child: ListTile(
                                                  dense: true,
                                                  contentPadding:
                                                      EdgeInsets.zero,
                                                  leading: Icon(
                                                    Icons.history_rounded,
                                                  ),
                                                  title: Text(
                                                    'История паролей',
                                                  ),
                                                ),
                                              ),
                                              PopupMenuItem<String>(
                                                value: 'share',
                                                child: ListTile(
                                                  dense: true,
                                                  contentPadding:
                                                      EdgeInsets.zero,
                                                  leading: Icon(
                                                    Icons.share_rounded,
                                                  ),
                                                  title: Text(
                                                    'Поделиться записью (код)',
                                                  ),
                                                ),
                                              ),
                                              PopupMenuItem<String>(
                                                value: 'delete',
                                                child: ListTile(
                                                  dense: true,
                                                  contentPadding:
                                                      EdgeInsets.zero,
                                                  leading: Icon(
                                                    Icons
                                                        .delete_outline_rounded,
                                                  ),
                                                  title: Text('Удалить'),
                                                ),
                                              ),
                                            ],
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
            },
          ),
        ),
      ],
    );
  }
}

class _TotpFormData {
  const _TotpFormData({
    required this.issuer,
    required this.account,
    required this.secret,
    required this.algorithm,
    required this.digits,
    required this.period,
  });

  final String issuer;
  final String account;
  final String secret;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;
}

class _TotpEditDialog extends StatefulWidget {
  const _TotpEditDialog({this.item, this.initialSecret = ''});

  final TotpItem? item;
  final String initialSecret;

  @override
  State<_TotpEditDialog> createState() => _TotpEditDialogState();
}

class _TotpEditDialogState extends State<_TotpEditDialog> {
  late final TextEditingController _issuerController;
  late final TextEditingController _accountController;
  late final TextEditingController _secretController;
  bool _obscure = true;
  late TotpAlgorithm _algorithm;
  late int _digits;
  late int _period;
  String? _error;

  @override
  void initState() {
    super.initState();
    _issuerController = TextEditingController(text: widget.item?.issuer ?? '');
    _accountController = TextEditingController(
      text: widget.item?.account ?? '',
    );
    _secretController = TextEditingController(text: widget.initialSecret);
    _algorithm = widget.item?.algorithm ?? TotpAlgorithm.sha1;
    _digits = widget.item?.digits ?? TotpGenerator.defaultDigits;
    _period = widget.item?.period ?? TotpGenerator.defaultPeriod;
  }

  @override
  void dispose() {
    _issuerController.dispose();
    _accountController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  void _submit() {
    final secret = _secretController.text.trim();
    if (secret.isEmpty) {
      setState(
        () => _error = 'Введите Base32-секрет (например, JBSWY3DPEHPK3PXP)',
      );
      return;
    }
    if (_issuerController.text.trim().isEmpty &&
        _accountController.text.trim().isEmpty) {
      setState(() => _error = 'Укажите сервис (issuer) или аккаунт');
      return;
    }
    Navigator.of(context).pop(
      _TotpFormData(
        issuer: _issuerController.text.trim(),
        account: _accountController.text.trim(),
        secret: secret,
        algorithm: _algorithm,
        digits: _digits,
        period: _period,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      icon: const Icon(Icons.password_rounded),
      title: Text(widget.item == null ? 'Добавить TOTP' : 'Изменить TOTP'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _issuerController,
                autofocus: widget.item == null,
                decoration: InputDecoration(
                  labelText: context.tr('Сервис (issuer)'),
                  hintText: context.tr('GitHub, Google, Банк…'),
                  prefixIcon: Icon(Icons.business_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _accountController,
                decoration: InputDecoration(
                  labelText: context.tr('Аккаунт (email / логин)'),
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _secretController,
                obscureText: _obscure,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Секрет (Base32)'),
                  hintText: 'JBSWY3DPEHPK3PXP',
                  prefixIcon: const Icon(Icons.key_rounded),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Показать' : 'Скрыть',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: DropdownButtonFormField<TotpAlgorithm>(
                      initialValue: _algorithm,
                      decoration: InputDecoration(
                        labelText: context.tr('Алгоритм'),
                      ),
                      items: <DropdownMenuItem<TotpAlgorithm>>[
                        for (final algorithm in TotpAlgorithm.values)
                          DropdownMenuItem<TotpAlgorithm>(
                            value: algorithm,
                            child: Text(algorithm.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _algorithm = value);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 110,
                    child: DropdownButtonFormField<int>(
                      initialValue: _digits,
                      decoration: InputDecoration(
                        labelText: context.tr('Цифры'),
                      ),
                      items: <DropdownMenuItem<int>>[
                        for (final digits in TotpGenerator.supportedDigits)
                          DropdownMenuItem<int>(
                            value: digits,
                            child: Text('$digits'),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _digits = value);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 120,
                    child: DropdownButtonFormField<int>(
                      initialValue: _period,
                      decoration: InputDecoration(
                        labelText: context.tr('Период'),
                      ),
                      items: <DropdownMenuItem<int>>[
                        for (final period in <int>{
                          ...TotpGenerator.supportedPeriods,
                          if (!TotpGenerator.supportedPeriods.contains(_period))
                            _period,
                        })
                          DropdownMenuItem<int>(
                            value: period,
                            child: Text('$period с'),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _period = value);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Поддерживается TOTP (RFC 6238): HMAC-SHA1/SHA256/SHA512, 6 или 8 цифр, период 15/30/60 с. '
                'Секрет шифруется AES-256-GCM мастер-ключом Vault и синхронизируется между устройствами.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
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

class _TotpTab extends ConsumerStatefulWidget {
  const _TotpTab();

  @override
  ConsumerState<_TotpTab> createState() => _TotpTabState();
}

class _TotpTabState extends ConsumerState<_TotpTab> {
  Timer? _timer;
  List<TotpItem> _items = const <TotpItem>[];
  bool _loading = true;
  bool _busy = false;
  bool _vaultReady = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _items.isNotEmpty) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final vault = ref.read(appServicesProvider).vault;
      final ready = await vault.isInitialized();
      if (!ready) {
        if (mounted) {
          setState(() {
            _vaultReady = false;
            _items = const <TotpItem>[];
          });
        }
        return;
      }
      final items = await vault.listTotpItems();
      if (mounted) {
        setState(() {
          _vaultReady = true;
          _items = items;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<bool> _reauth(String reason) {
    return requireReauth(context, ref, reason: reason);
  }

  Future<void> _addManual() async {
    if (_busy) {
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность, чтобы добавить TOTP-запись',
    );
    if (!ok || !mounted) {
      return;
    }
    final form = await showDialog<_TotpFormData>(
      context: context,
      builder: (dialogContext) => const _TotpEditDialog(),
    );
    if (form == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(appServicesProvider)
          .vault
          .saveTotpItem(
            issuer: form.issuer,
            account: form.account,
            secret: form.secret,
            algorithm: form.algorithm,
            digits: form.digits,
            period: form.period,
          );
      await _load();
      _snack('TOTP-запись сохранена в Vault (секрет зашифрован AES-256-GCM).');
    } on VaultException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось сохранить TOTP: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _edit(TotpItem item) async {
    if (_busy) {
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность, чтобы изменить TOTP-запись',
    );
    if (!ok || !mounted) {
      return;
    }
    final form = await showDialog<_TotpFormData>(
      context: context,
      builder: (dialogContext) =>
          _TotpEditDialog(item: item, initialSecret: item.secret),
    );
    if (form == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(appServicesProvider)
          .vault
          .saveTotpItem(
            id: item.id,
            issuer: form.issuer,
            account: form.account,
            secret: form.secret,
            algorithm: form.algorithm,
            digits: form.digits,
            period: form.period,
          );
      await _load();
      _snack('TOTP-запись обновлена.');
    } on VaultException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось обновить TOTP: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  bool get _supportsQrScan => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> _importUri() async {
    if (_busy) {
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность, чтобы импортировать TOTP по ссылке',
    );
    if (!ok || !mounted) {
      return;
    }
    final controller = TextEditingController();
    final uri = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Импорт из ссылки otpauth://'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Вставьте ссылку вида otpauth://totp/Сервис:account?secret=BASE32&issuer=Сервис — '
                'сервис, аккаунт и секрет определятся автоматически.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                minLines: 2,
                maxLines: 3,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.tr('Ссылка otpauth://'),
                  prefixIcon: Icon(Icons.link_rounded),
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
            child: const Text('Импортировать'),
          ),
        ],
      ),
    );
    if (uri == null || uri.trim().isEmpty || !mounted) {
      return;
    }
    await _importOtpAuthUri(uri);
  }

  Future<void> _scanQr() async {
    if (_busy) {
      return;
    }
    final raw = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const _QrScanDialog(),
    );
    if (raw == null || !mounted) {
      return;
    }
    final uri = raw.trim();
    if (!uri.toLowerCase().startsWith('otpauth://')) {
      _snack('QR-код не содержит ссылку otpauth://');
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность, чтобы добавить TOTP из QR-кода',
    );
    if (!ok || !mounted) {
      return;
    }
    await _importOtpAuthUri(uri);
  }

  Future<void> _importOtpAuthUri(String uri) async {
    if (_busy || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final item = await ref
          .read(appServicesProvider)
          .vault
          .importOtpAuthUri(uri);
      await _load();
      _snack('TOTP добавлен: ${item.title}');
    } on VaultException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось импортировать TOTP: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(TotpItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Удалить TOTP «${item.title}»?'),
        content: const Text(
          'Запись будет помечена удалённой (tombstone) и удалится на сопряжённых устройствах при следующей синхронизации.',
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
      await ref.read(appServicesProvider).vault.deleteTotpItem(item.id);
      await _load();
      _snack('TOTP-запись удалена.');
    } on VaultException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось удалить TOTP: $error');
    }
  }

  Future<void> _copyCode(TotpItem item) async {
    try {
      final code = TotpGenerator.current(
        item.secret,
        algorithm: item.algorithm,
        digits: item.digits,
        period: item.period,
      ).code;
      final seconds = await ref
          .read(appServicesProvider)
          .vault
          .copySecret(code);
      _snack('Код TOTP скопирован. Буфер обмена очистится через $seconds с.');
    } on TotpException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось скопировать код: $error');
    }
  }

  Future<void> _showTotpQr(TotpItem item) async {
    final ok = await _reauth('Подтвердите личность для показа QR-кода TOTP');
    if (!ok || !mounted) {
      return;
    }
    String uri;
    try {
      uri = TotpGenerator.buildOtpAuthUri(
        issuer: item.issuer,
        account: item.account,
        secret: item.secret,
        algorithm: item.algorithm,
        digits: item.digits,
        period: item.period,
      );
    } on TotpException catch (error) {
      _snack(error.message);
      return;
    }
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.qr_code_2_rounded),
        title: Text('QR-код TOTP: ${item.title}'),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: QrImageView(
                    data: uri,
                    version: QrVersions.auto,
                    size: 260,
                    backgroundColor: Colors.white,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${item.algorithm.label} · ${item.digits} цифр · ${item.period} с. '
                  'Отсканируйте QR в другом TOTP-приложении — секрет будет перенесён.',
                  textAlign: TextAlign.center,
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                SelectableText(
                  uri,
                  style: Theme.of(dialogContext).textTheme.bodySmall
                      ?.copyWith(fontFamily: 'monospace'),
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
      ),
    );
  }

  Widget _buildTotpCard(ThemeData theme, TotpItem item) {
    final scheme = theme.colorScheme;
    TotpCode? code;
    try {
      code = TotpGenerator.current(
        item.secret,
        algorithm: item.algorithm,
        digits: item.digits,
        period: item.period,
      );
    } on TotpException {
      code = null;
    }
    final remaining = code?.remainingSeconds ?? 0;
    final progress = code == null ? 0.0 : (1.0 - code.progress).clamp(0.0, 1.0);
    final expiring = remaining <= 5;
    return Card(
      key: ValueKey<String>(item.id),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  backgroundColor: scheme.primaryContainer,
                  child: Icon(
                    Icons.security_rounded,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${item.account.isEmpty ? '—' : item.account} · ${item.algorithm.label} · ${item.digits} цифр · ${item.period} с',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.tr('Скопировать код'),
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () => _copyCode(item),
                ),
                PopupMenuButton<String>(
                  tooltip: context.tr('Действия'),
                  onSelected: (action) {
                    switch (action) {
                      case 'qr':
                        unawaited(_showTotpQr(item));
                      case 'edit':
                        unawaited(_edit(item));
                      case 'delete':
                        unawaited(_delete(item));
                    }
                  },
                  itemBuilder: (menuContext) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(
                      value: 'qr',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.qr_code_2_rounded),
                        title: Text('Показать QR-код'),
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'edit',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.edit_outlined),
                        title: Text('Изменить'),
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'delete',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.delete_outline_rounded),
                        title: Text('Удалить'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                SelectableText(
                  code == null
                      ? '— — — — — —'
                      : TotpGenerator.formatCode(code.code),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    letterSpacing: 3,
                    color: expiring ? scheme.error : scheme.primary,
                  ),
                ),
                const Spacer(),
                Text(
                  '$remaining с',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: expiring ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                color: expiring ? scheme.error : scheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 48, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                'Не удалось загрузить TOTP-записи: $_error',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_vaultReady) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(
                          Icons.password_rounded,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'TOTP-аутентификатор',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Сначала создайте хранилище паролей во вкладке «Пароли (Vault)» или восстановите его из .lsyncvault — '
                    'затем здесь можно будет добавлять одноразовые коды TOTP (RFC 6238) с шифрованием AES-256-GCM.',
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _load,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Проверить снова'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.password_rounded, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'TOTP-аутентификатор',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Одноразовые коды (RFC 6238: HMAC-SHA1/SHA256/SHA512, 6 или 8 цифр, период 15/30/60 с) обновляются каждую секунду. '
                  'Секреты шифруются мастер-ключом Vault, входят в .lsyncvault и синхронизируются между устройствами; QR-код можно показать в меню записи или отсканировать камерой при добавлении. '
                  'Записи: ${_items.length}.',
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
                      onPressed: _busy ? null : _addManual,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Добавить TOTP'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _importUri,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Импорт из ссылки otpauth://'),
                    ),
                    if (_supportsQrScan)
                      Tooltip(
                        message: context.tr('Сканировать QR'),
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _scanQr,
                          icon: const Icon(Icons.qr_code_scanner_rounded),
                          label: const Text('Сканировать QR'),
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _load,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Обновить'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_items.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: <Widget>[
                  Icon(
                    Icons.key_off_rounded,
                    size: 46,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'TOTP-записей пока нет. Нажмите «Добавить TOTP», импортируйте ссылку otpauth:// или отсканируйте QR-код из сервиса.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          )
        else
          for (final item in _items) _buildTotpCard(theme, item),
        const SizedBox(height: 6),
        Text(
          'Пароли и TOTP защищены AES-256-GCM и мастер-ключом Vault. Копирование кода кладёт его в буфер обмена с автоочисткой.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _QrScanDialog extends StatefulWidget {
  const _QrScanDialog();

  @override
  State<_QrScanDialog> createState() => _QrScanDialogState();
}

class _QrScanDialogState extends State<_QrScanDialog> {
  bool _handled = false;
  String? _error;

  void _onDetect(BarcodeCapture capture) {
    if (_handled || !mounted) {
      return;
    }
    try {
      for (final barcode in capture.barcodes) {
        final raw = barcode.rawValue;
        if (raw != null && raw.trim().isNotEmpty) {
          _handled = true;
          Navigator.of(context).pop(raw);
          return;
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось распознать QR-код: $error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.qr_code_scanner_rounded),
      title: const Text('Сканировать QR-код TOTP'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Наведите камеру на QR-код otpauth://',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 300,
                height: 330,
                child: Builder(
                  builder: (context) {
                    try {
                      return MobileScanner(
                        onDetect: _onDetect,
                        onDetectError: (error, _) {
                          if (mounted) {
                            setState(() => _error = 'Ошибка камеры: $error');
                          }
                        },
                        errorBuilder: (context, error) => Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              'Не удалось открыть камеру. Проверьте разрешение на использование камеры.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.error),
                            ),
                          ),
                        ),
                      );
                    } catch (error) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            'Сканер QR недоступен: $error',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                      );
                    }
                  },
                ),
              ),
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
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
      _snack(
        'Контакты синхронизированы. Статус операций — в журнале и на дашборде.',
      );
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
      _snack(
        count == 0
            ? 'В файле не найдено контактов vCard.'
            : 'Импортировано контактов из .vcf: $count',
      );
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
      final existing =
          record ??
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
        address: form.address.isEmpty ? null : form.address,
        birthday: form.birthday.isEmpty ? null : form.birthday,
        website: form.website.isEmpty ? null : form.website,
        groups: form.groups,
        photoBase64: form.photoBase64,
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
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${_records.length} контактов',
                        style: theme.textTheme.bodySmall,
                      ),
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
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (status != null &&
                      !status.systemContactsSupported) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      'Статус .vcf: ${status.backupExists ? 'contacts_backup.vcf на месте' : 'файл ещё не создан'} · '
                      'обновлён: ${formatDateTime(status.updatedAt)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: status.backupExists
                            ? scheme.primary
                            : scheme.tertiary,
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
                        label: Text(
                          _busy
                              ? 'Синхронизация…'
                              : 'Синхронизировать контакты с ПК',
                        ),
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
                      if (!ref
                          .read(appServicesProvider)
                          .contacts
                          .isSystemContactsSupported)
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _restoreBackupFile,
                          icon: const Icon(
                            Icons.settings_backup_restore_rounded,
                          ),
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
                        Icon(
                          Icons.person_search_outlined,
                          size: 48,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Контактов пока нет',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'На Android нажмите «Синхронизировать контакты с ПК» и выдайте разрешение на чтение/запись контактов. '
                          'На ПК контакты можно добавить вручную или получить с телефона.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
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
                      if ((record.company ?? '').trim().isNotEmpty)
                        record.company!.trim(),
                      if ((record.address ?? '').trim().isNotEmpty)
                        record.address!.trim(),
                      if ((record.birthday ?? '').trim().isNotEmpty)
                        'День рождения: ${record.birthday!.trim()}',
                      if ((record.website ?? '').trim().isNotEmpty)
                        record.website!.trim(),
                      if (record.groups.isNotEmpty)
                        'Группы: ${record.groups.join(', ')}',
                      'Обновлён: ${formatDateTime(record.updatedAt)}',
                    ];
                    final photoBytes = _decodeContactPhoto(record.photoBase64);
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundImage: photoBytes == null
                              ? null
                              : MemoryImage(photoBytes),
                          child: photoBytes == null
                              ? Text(_initials(record.displayName))
                              : null,
                        ),
                        title: Text(
                          record.displayName.isEmpty
                              ? 'Без имени'
                              : record.displayName,
                        ),
                        subtitle: Text(lines.join('\n')),
                        isThreeLine: lines.length >= 2,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: context.tr('Изменить'),
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _openEditor(record),
                            ),
                            IconButton(
                              tooltip: context.tr('Удалить'),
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
    required this.category,
    required this.tags,
    required this.isFavorite,
  });

  final String title;
  final String username;
  final String password;
  final String url;
  final String notes;
  final String category;
  final String tags;
  final bool isFavorite;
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
  late final TextEditingController _categoryController;
  late final TextEditingController _tagsController;
  late final PasswordGenerator _generator;
  PasswordGeneratorOptions _generatorOptions = const PasswordGeneratorOptions();
  bool _showGenerator = false;
  bool _obscure = true;
  bool _favorite = false;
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
    _categoryController = TextEditingController(text: entry?.category ?? '');
    _tagsController = TextEditingController(text: entry?.tags ?? '');
    _favorite = entry?.isFavorite ?? false;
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
    _categoryController.dispose();
    _tagsController.dispose();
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
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                'Энтропия: $entropy бит',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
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
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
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
        category: _categoryController.text.trim(),
        tags: _tagsController.text.trim(),
        isFavorite: _favorite,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        widget.entry == null ? 'Новый пароль' : 'Редактирование пароля',
      ),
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
                decoration: InputDecoration(
                  labelText: context.tr('Название *'),
                  prefixIcon: Icon(Icons.title_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _usernameController,
                decoration: InputDecoration(
                  labelText: context.tr('Логин / email'),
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
                  labelText: context.tr('Пароль'),
                  prefixIcon: const Icon(Icons.password_rounded),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Показать' : 'Скрыть',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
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
                    _showGenerator
                        ? 'Скрыть генератор паролей'
                        : 'Генератор паролей',
                  ),
                ),
              ),
              if (_showGenerator) _buildGeneratorPanel(theme),
              const SizedBox(height: 10),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: context.tr('URL сайта'),
                  prefixIcon: Icon(Icons.link_rounded),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _categoryController,
                      decoration: InputDecoration(
                        labelText: context.tr('Категория'),
                        hintText: context.tr('Работа, Банки, Личное…'),
                        prefixIcon: Icon(Icons.folder_outlined),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _tagsController,
                      decoration: InputDecoration(
                        labelText: context.tr('Теги (через запятую)'),
                        hintText: context.tr('работа, почта'),
                        prefixIcon: Icon(Icons.sell_outlined),
                      ),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Избранное'),
                subtitle: const Text('Закрепить запись вверху списка'),
                secondary: Icon(
                  _favorite ? Icons.star_rounded : Icons.star_border_rounded,
                  color: _favorite ? Colors.amber.shade700 : null,
                ),
                value: _favorite,
                onChanged: (value) => setState(() => _favorite = value),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _notesController,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: context.tr('Заметки'),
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
  State<_VaultRecoveryPhraseDialog> createState() =>
      _VaultRecoveryPhraseDialogState();
}

class _VaultRecoveryPhraseDialogState
    extends State<_VaultRecoveryPhraseDialog> {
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
              decoration: InputDecoration(
                labelText: context.tr('Фраза Recovery Key'),
                hintText: context.tr('слово1 слово2 слово3 …'),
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

Uint8List? _decodeContactPhoto(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }
  try {
    final bytes = base64Decode(raw);
    return bytes.isEmpty ? null : bytes;
  } catch (_) {
    return null;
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
    required this.address,
    required this.birthday,
    required this.website,
    required this.groups,
    required this.photoBase64,
  });

  final String displayName;
  final String firstName;
  final String lastName;
  final List<String> phones;
  final List<String> emails;
  final String company;
  final String notes;
  final String address;
  final String birthday;
  final String website;
  final List<String> groups;
  final String? photoBase64;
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
  late final TextEditingController _addressController;
  late final TextEditingController _birthdayController;
  late final TextEditingController _websiteController;
  late final TextEditingController _groupsController;
  String? _photoBase64;
  String? _error;

  @override
  void initState() {
    super.initState();
    final record = widget.record;
    _nameController = TextEditingController(text: record?.displayName ?? '');
    _firstNameController = TextEditingController(text: record?.firstName ?? '');
    _lastNameController = TextEditingController(text: record?.lastName ?? '');
    _phonesController = TextEditingController(
      text: record?.phones.join(', ') ?? '',
    );
    _emailsController = TextEditingController(
      text: record?.emails.join(', ') ?? '',
    );
    _companyController = TextEditingController(text: record?.company ?? '');
    _notesController = TextEditingController(text: record?.notes ?? '');
    _addressController = TextEditingController(text: record?.address ?? '');
    _birthdayController = TextEditingController(text: record?.birthday ?? '');
    _websiteController = TextEditingController(text: record?.website ?? '');
    _groupsController = TextEditingController(
      text: record?.groups.join(', ') ?? '',
    );
    _photoBase64 = record?.photoBase64;
  }

  Future<void> _pickPhoto() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите фото контакта',
        type: FileType.image,
      );
      if (file == null) {
        return;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        return;
      }
      if (bytes.length > 512 * 1024) {
        if (mounted) {
          setState(() => _error = 'Фото слишком большое (максимум 512 КБ)');
        }
        return;
      }
      if (mounted) {
        setState(() {
          _photoBase64 = base64Encode(bytes);
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось загрузить фото: $error');
      }
    }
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
    _addressController.dispose();
    _birthdayController.dispose();
    _websiteController.dispose();
    _groupsController.dispose();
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
        address: _addressController.text.trim(),
        birthday: _birthdayController.text.trim(),
        website: _websiteController.text.trim(),
        groups: _splitList(_groupsController.text),
        photoBase64: _photoBase64,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        widget.record == null ? 'Новый контакт' : 'Редактирование контакта',
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Builder(
                    builder: (context) {
                      final bytes = _decodeContactPhoto(_photoBase64);
                      return CircleAvatar(
                        radius: 28,
                        backgroundImage: bytes == null
                            ? null
                            : MemoryImage(bytes),
                        child: bytes == null
                            ? const Icon(Icons.person_rounded)
                            : null,
                      );
                    },
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: _pickPhoto,
                          icon: const Icon(Icons.photo_camera_outlined),
                          label: const Text('Выбрать фото'),
                        ),
                        if (_photoBase64 != null && _photoBase64!.isNotEmpty)
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => _photoBase64 = null),
                            icon: const Icon(Icons.delete_outline_rounded),
                            label: const Text('Удалить фото'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _nameController,
                autofocus: widget.record == null,
                decoration: InputDecoration(
                  labelText: context.tr('Отображаемое имя *'),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _firstNameController,
                      decoration: InputDecoration(labelText: context.tr('Имя')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _lastNameController,
                      decoration: InputDecoration(
                        labelText: context.tr('Фамилия'),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _phonesController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: context.tr('Телефоны (через запятую)'),
                  hintText: '+7 900 000-00-00, …',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _emailsController,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(
                  labelText: context.tr('Email (через запятую)'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _companyController,
                decoration: InputDecoration(
                  labelText: context.tr('Организация'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _addressController,
                decoration: InputDecoration(
                  labelText: context.tr('Адрес'),
                  prefixIcon: Icon(Icons.location_on_outlined),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _birthdayController,
                      decoration: InputDecoration(
                        labelText: context.tr('День рождения'),
                        hintText: context.tr('ГГГГ-ММ-ДД'),
                        prefixIcon: Icon(Icons.cake_outlined),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _groupsController,
                      decoration: InputDecoration(
                        labelText: context.tr('Группы (через запятую)'),
                        hintText: context.tr('Семья, Работа'),
                        prefixIcon: Icon(Icons.groups_outlined),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _websiteController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: context.tr('Сайт'),
                  prefixIcon: Icon(Icons.language_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notesController,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(labelText: context.tr('Заметки')),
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
