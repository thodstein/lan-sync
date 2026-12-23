part of 'passwords_contacts_screen.dart';

// ---------------------------------------------------------------------------
// Вкладка «Контакты»: список, синхронизация, импорт/экспорт vCard и форма контакта.
// ---------------------------------------------------------------------------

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
