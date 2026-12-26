part of 'passwords_contacts_screen.dart';

// ---------------------------------------------------------------------------
// Вкладка «Пароли (Vault)»: список записей, поиск, фильтры, история, HIBP и шаринг.
// ---------------------------------------------------------------------------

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

  Future<void> _openRecoveryKeyWizard() async {
    if (_busy) {
      return;
    }
    final ok = await _reauth('Подтвердите личность для проверки Recovery Key');
    if (!ok || !mounted) {
      return;
    }
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _RecoveryKeyWizardDialog(recoveryConfirmed: _recoveryConfirmed),
    );
    if (changed == true && mounted) {
      await _refreshStatus();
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
        dialogTitle:
            'Выберите CSV-файл паролей (Chrome/Edge, 1Password, KeePass)',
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

  Future<void> _importBitwardenJson() async {
    if (!_initialized) {
      _snack(
        'Сначала создайте хранилище паролей или восстановите его из .lsyncvault.',
      );
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность для импорта паролей из Bitwarden JSON',
    );
    if (!ok) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите JSON-файл экспорта Bitwarden',
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
      );
      if (file == null) {
        return;
      }
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      final services = ref.read(appServicesProvider);
      final count = await services.vault.importBitwardenJson(text);
      await _refreshStatus();
      _snack('Импортировано записей из Bitwarden: $count');
    } on VaultException catch (error) {
      await _showMessage('Ошибка импорта Bitwarden', error.message);
    } catch (error) {
      await _showMessage('Ошибка импорта Bitwarden', '$error');
    }
  }

  Future<void> _import1Pux() async {
    if (!_initialized) {
      _snack(
        'Сначала создайте хранилище паролей или восстановите его из .lsyncvault.',
      );
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность для импорта паролей из 1Password .1pux',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл 1Password (.1pux)',
        type: FileType.custom,
        allowedExtensions: const <String>['1pux'],
      );
      if (file == null || !mounted) {
        return;
      }
      setState(() => _busy = true);
      final bytes = await file.readAsBytes();
      final count = await ref.read(appServicesProvider).vault.import1Pux(bytes);
      await _refreshStatus();
      _snack('Импортировано записей из 1Password: $count');
    } on VaultException catch (error) {
      await _showMessage('Ошибка импорта 1Password', error.message);
    } catch (error) {
      await _showMessage('Ошибка импорта 1Password', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _importKdbx() async {
    if (!_initialized) {
      _snack(
        'Сначала создайте хранилище паролей или восстановите его из .lsyncvault.',
      );
      return;
    }
    final ok = await _reauth(
      'Подтвердите личность для импорта паролей из KeePass .kdbx',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл базы KeePass (.kdbx)',
        type: FileType.custom,
        allowedExtensions: const <String>['kdbx'],
      );
      if (file == null || !mounted) {
        return;
      }
      final password = await showDialog<String>(
        context: context,
        builder: (_) => const _KdbxPasswordDialog(),
      );
      if (password == null || password.isEmpty || !mounted) {
        return;
      }
      setState(() => _busy = true);
      final bytes = await file.readAsBytes();
      final count = await ref
          .read(appServicesProvider)
          .vault
          .importKdbx(bytes, password);
      await _refreshStatus();
      _snack('Импортировано записей из KeePass: $count');
    } on VaultException catch (error) {
      await _showMessage('Ошибка импорта KeePass', error.message);
    } catch (error) {
      await _showMessage('Ошибка импорта KeePass', '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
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
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: QrImageView(
                        data: payload,
                        version: QrVersions.auto,
                        size: 200,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  if (payload.length > 2300)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'QR-код плотный — при необходимости используйте копирование кода.',
                        style: Theme.of(dialogContext).textTheme.bodySmall,
                      ),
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
              if (Platform.isAndroid || Platform.isIOS) ...<Widget>[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final raw = await showDialog<String>(
                      context: context,
                      builder: (_) => const _VaultShareQrScanDialog(),
                    );
                    if (raw != null && raw.trim().isNotEmpty) {
                      payloadController.text = raw.trim();
                    }
                  },
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text('Сканировать QR'),
                ),
              ],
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
                    'Поддерживаются импорт/экспорт CSV (Chrome/Edge, 1Password, KeePass — колонки определяются по заголовку), прямой локальный импорт 1Password .1pux и KeePass .kdbx (пароль расшифровывается только в памяти), импорт Bitwarden JSON и слияние записей между устройствами по id и updatedAt.',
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.key_rounded,
                          color: scheme.onTertiaryContainer,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            !_hasRecoveryKey
                                ? 'Хранилище получено с сопряжённого устройства. Создайте локальный ключ восстановления и сохраните его.'
                                : 'Ключ восстановления не подтверждён. Сохраните 25 слов Recovery Key.',
                            style: TextStyle(color: scheme.onTertiaryContainer),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.tonal(
                        onPressed: _busy ? null : _regenerateRecoveryKey,
                        child: Text(
                          !_hasRecoveryKey
                              ? 'Создать ключ'
                              : 'Показать новый ключ',
                        ),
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
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _hasRecoveryKey && !_busy
                  ? () => unawaited(_openRecoveryKeyWizard())
                  : null,
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: const Text('Проверить Recovery Key'),
            ),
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
                      onPressed: _busy ? null : _importBitwardenJson,
                      icon: const Icon(Icons.password_rounded),
                      label: const Text('Импорт Bitwarden JSON'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _import1Pux,
                      icon: const Icon(Icons.key_rounded),
                      label: const Text('Импорт 1Password .1pux'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _importKdbx,
                      icon: const Icon(Icons.lock_open_rounded),
                      label: const Text('Импорт KeePass .kdbx'),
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

class _KdbxPasswordDialog extends StatefulWidget {
  const _KdbxPasswordDialog();

  @override
  State<_KdbxPasswordDialog> createState() => _KdbxPasswordDialogState();
}

class _KdbxPasswordDialogState extends State<_KdbxPasswordDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded),
      title: const Text('Пароль базы KeePass'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Пароль используется только для локальной расшифровки .kdbx в памяти и нигде не сохраняется. Поддерживаются KDBX 3.1/4.x с AES-KDF, Argon2d и Argon2id.',
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _controller,
              autofocus: true,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (value) => Navigator.of(context).pop(value),
              decoration: InputDecoration(
                labelText: context.tr('Пароль от базы KeePass (.kdbx)'),
                prefixIcon: const Icon(Icons.key_rounded),
                suffixIcon: IconButton(
                  tooltip: _obscure
                      ? context.tr('Показать пароль')
                      : context.tr('Скрыть пароль'),
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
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
          child: const Text('Импортировать'),
        ),
      ],
    );
  }
}
