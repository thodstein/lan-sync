part of 'passwords_contacts_screen.dart';

// ---------------------------------------------------------------------------
// Вкладка TOTP: форма, диалоги редактирования и сканирования QR, список кодов.
// ---------------------------------------------------------------------------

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
