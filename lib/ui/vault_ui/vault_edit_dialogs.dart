part of 'passwords_contacts_screen.dart';

// ---------------------------------------------------------------------------
// Диалоги редактирования: запись пароля и ввод фразы восстановления Vault.
// ---------------------------------------------------------------------------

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

class _PasswordEditDialog extends ConsumerStatefulWidget {
  const _PasswordEditDialog({this.entry, required this.initialPassword});

  final PasswordEntry? entry;
  final String initialPassword;

  @override
  ConsumerState<_PasswordEditDialog> createState() =>
      _PasswordEditDialogState();
}

class _PasswordEditDialogState extends ConsumerState<_PasswordEditDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _urlController;
  late final TextEditingController _notesController;
  late final TextEditingController _categoryController;
  late final TextEditingController _tagsController;
  late final PasswordGenerator _generator;
  final PassphraseGenerator _passphraseGenerator = PassphraseGenerator();
  PasswordGeneratorOptions _generatorOptions = const PasswordGeneratorOptions();
  PassphraseOptions _passphraseOptions = const PassphraseOptions();
  bool _passphraseMode = false;
  late final GeneratorProfilesStore _profilesStore;
  List<GeneratorProfile> _profiles = const <GeneratorProfile>[];
  String? _selectedProfileId;
  bool _showGenerator = false;
  bool _obscure = true;
  bool _favorite = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    _generator = PasswordGenerator();
    _profilesStore = GeneratorProfilesStore(
      db: ref.read(appServicesProvider).db,
    );
    unawaited(_loadProfiles());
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

  Future<void> _loadProfiles({String? selectId}) async {
    try {
      final profiles = await _profilesStore.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _profiles = profiles;
        if (selectId != null && profiles.any((p) => p.id == selectId)) {
          _selectedProfileId = selectId;
        } else if (_selectedProfileId != null &&
            !profiles.any((p) => p.id == _selectedProfileId)) {
          _selectedProfileId = null;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _profiles = const <GeneratorProfile>[]);
      }
    }
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _generateCurrent() {
    final value = _passphraseMode
        ? _passphraseGenerator.generate(_passphraseOptions)
        : _generator.generate(_generatorOptions);
    setState(() {
      _passwordController.text = value;
      _obscure = false;
    });
  }

  void _generatePassword() => _generateCurrent();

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
      if (!_passphraseMode) {
        _passwordController.text = _generator.generate(normalized);
        _obscure = false;
      }
    });
  }

  void _updatePassphraseOptions(PassphraseOptions next) {
    setState(() {
      _passphraseOptions = next;
      if (_passphraseMode) {
        _passwordController.text = _passphraseGenerator.generate(next);
        _obscure = false;
      }
    });
  }

  void _applySelectedProfile() {
    final selected = _profiles.where((p) => p.id == _selectedProfileId);
    if (selected.isEmpty) {
      return;
    }
    final profile = selected.first;
    if (profile.kind == GeneratorProfileKind.passphrase) {
      final options = profile.passphraseOptions ?? const PassphraseOptions();
      setState(() {
        _passphraseMode = true;
        _passphraseOptions = options;
        _passwordController.text = _passphraseGenerator.generate(options);
        _obscure = false;
      });
    } else {
      final options =
          profile.passwordOptions ?? const PasswordGeneratorOptions();
      setState(() {
        _passphraseMode = false;
        _generatorOptions = options;
        _passwordController.text = _generator.generate(options);
        _obscure = false;
      });
    }
  }

  Future<void> _saveProfile() async {
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _ProfileNameDialog(
        initialName: _selectedProfileId == null ? '' : 'Профиль',
      ),
    );
    if (name == null || !mounted) {
      return;
    }
    try {
      final profile = await _profilesStore.add(
        name: name,
        kind: _passphraseMode
            ? GeneratorProfileKind.passphrase
            : GeneratorProfileKind.password,
        passwordOptions: _passphraseMode ? null : _generatorOptions,
        passphraseOptions: _passphraseMode ? _passphraseOptions : null,
      );
      await _loadProfiles(selectId: profile.id);
      _showSnack('Профиль «${profile.name}» сохранён.');
    } catch (error) {
      _showSnack('Не удалось сохранить профиль: $error');
    }
  }

  Future<void> _deleteSelectedProfile() async {
    final id = _selectedProfileId;
    if (id == null) {
      return;
    }
    final profile = _profiles.where((p) => p.id == id).firstOrNull;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить профиль генератора?'),
        content: Text(
          'Профиль «${profile?.name ?? id}» будет удалён с этого устройства.',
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
      await _profilesStore.remove(id);
      setState(() => _selectedProfileId = null);
      await _loadProfiles();
      _showSnack('Профиль удалён.');
    } catch (error) {
      _showSnack('Не удалось удалить профиль: $error');
    }
  }

  Widget _buildProfileRow(ThemeData theme, ColorScheme scheme) {
    final selectedValid = _profiles.any((p) => p.id == _selectedProfileId)
        ? _selectedProfileId
        : null;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Профили генератора',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              DropdownButton<String>(
                value: selectedValid,
                isDense: true,
                hint: const Text('Профиль…'),
                items: <DropdownMenuItem<String>>[
                  for (final profile in _profiles)
                    DropdownMenuItem<String>(
                      value: profile.id,
                      child: Text(
                        '${profile.name} '
                        '(${profile.kind == GeneratorProfileKind.passphrase ? 'фраза' : 'пароль'})',
                      ),
                    ),
                ],
                onChanged: (value) =>
                    setState(() => _selectedProfileId = value),
              ),
              FilledButton.tonal(
                onPressed: selectedValid == null ? null : _applySelectedProfile,
                child: const Text('Применить'),
              ),
              OutlinedButton(
                onPressed: _saveProfile,
                child: const Text('Сохранить профиль'),
              ),
              TextButton(
                onPressed: selectedValid == null
                    ? null
                    : _deleteSelectedProfile,
                child: const Text('Удалить профиль'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGeneratorPanel(ThemeData theme) {
    final scheme = theme.colorScheme;
    final entropy = _passphraseMode
        ? PassphraseGenerator.entropyBits(_passphraseOptions).round()
        : PasswordGenerator.entropyBits(_generatorOptions).round();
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
          SegmentedButton<bool>(
            segments: const <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: false,
                label: Text('Пароль'),
                icon: Icon(Icons.password_rounded),
              ),
              ButtonSegment<bool>(
                value: true,
                label: Text('Парольная фраза'),
                icon: Icon(Icons.notes_rounded),
              ),
            ],
            selected: <bool>{_passphraseMode},
            onSelectionChanged: (selection) {
              if (selection.isEmpty) {
                return;
              }
              final next = selection.first;
              setState(() {
                _passphraseMode = next;
                _passwordController.text = next
                    ? _passphraseGenerator.generate(_passphraseOptions)
                    : _generator.generate(_generatorOptions);
                _obscure = false;
              });
            },
          ),
          const SizedBox(height: 8),
          if (_passphraseMode) ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Слов: ${_passphraseOptions.normalizedWordCount}',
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
              value: _passphraseOptions.normalizedWordCount.toDouble(),
              min: PassphraseOptions.minWordCount.toDouble(),
              max: PassphraseOptions.maxWordCount.toDouble(),
              divisions:
                  PassphraseOptions.maxWordCount -
                  PassphraseOptions.minWordCount,
              label: '${_passphraseOptions.normalizedWordCount}',
              onChanged: (value) => _updatePassphraseOptions(
                _passphraseOptions.copyWith(wordCount: value.round()),
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                FilterChip(
                  label: const Text('Заглавные'),
                  selected: _passphraseOptions.capitalize,
                  onSelected: (value) => _updatePassphraseOptions(
                    _passphraseOptions.copyWith(capitalize: value),
                  ),
                ),
                FilterChip(
                  label: const Text('Добавить число'),
                  selected: _passphraseOptions.includeNumber,
                  onSelected: (value) => _updatePassphraseOptions(
                    _passphraseOptions.copyWith(includeNumber: value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final separator in PassphraseOptions.allowedSeparators)
                  ChoiceChip(
                    label: Text(
                      separator == ' '
                          ? 'пробел'
                          : (separator == '-' ? 'дефис' : separator),
                    ),
                    selected:
                        _passphraseOptions.normalizedSeparator == separator,
                    onSelected: (_) => _updatePassphraseOptions(
                      _passphraseOptions.copyWith(separator: separator),
                    ),
                  ),
              ],
            ),
          ] else ...<Widget>[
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
          ],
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
                _passphraseMode
                    ? 'Слова выбираются без повторов; Random.secure'
                    : 'Random.secure, гарантированный символ из каждого набора',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          _buildProfileRow(theme, scheme),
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

class _ProfileNameDialog extends StatefulWidget {
  const _ProfileNameDialog({required this.initialName});

  final String initialName;

  @override
  State<_ProfileNameDialog> createState() => _ProfileNameDialogState();
}

class _ProfileNameDialogState extends State<_ProfileNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.bookmark_add_outlined),
      title: const Text('Сохранить профиль генератора'),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.tr('Название профиля'),
            prefixIcon: const Icon(Icons.label_outline_rounded),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Сохранить'),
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
