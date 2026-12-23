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
