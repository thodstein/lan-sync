part of 'devices_security_screen.dart';

class _QrScannerDialog extends StatefulWidget {
  const _QrScannerDialog();

  @override
  State<_QrScannerDialog> createState() => _QrScannerDialogState();
}

class _QrScannerDialogState extends State<_QrScannerDialog> {
  bool _handled = false;

  void _onDetect(BarcodeCapture capture) {
    if (_handled) {
      return;
    }
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw != null && raw.trim().isNotEmpty) {
        _handled = true;
        Navigator.of(context).pop(raw);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Сканирование QR-кода LAN Sync',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Наведите камеру на QR-код, открытый на ПК в разделе «Устройства и безопасность».',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 300,
                height: 330,
                child: MobileScanner(onDetect: _onDetect),
              ),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Отмена'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChangePinDialog extends ConsumerStatefulWidget {
  const _ChangePinDialog();

  @override
  ConsumerState<_ChangePinDialog> createState() => _ChangePinDialogState();
}

class _ChangePinDialogState extends ConsumerState<_ChangePinDialog> {
  final TextEditingController _currentController = TextEditingController();
  final TextEditingController _newController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) {
      return;
    }
    final newPin = _newController.text.trim();
    final confirmPin = _confirmController.text.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(newPin)) {
      setState(() => _message = 'Новый PIN-код должен состоять из 4–8 цифр');
      return;
    }
    if (newPin != confirmPin) {
      setState(() => _message = 'Новый PIN-код и подтверждение не совпадают');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final auth = ref.read(appServicesProvider).auth;
      final result = await auth.changePin(
        currentPin: _currentController.text.trim(),
        newPin: newPin,
      );
      if (!mounted) {
        return;
      }
      if (result.success) {
        Navigator.of(context).pop(true);
      } else {
        setState(
          () => _message = result.message ?? 'Не удалось изменить PIN-код',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _message = 'Ошибка: $error');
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
    return AlertDialog(
      title: const Text('Изменение PIN-кода'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _currentController,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 8,
              decoration: InputDecoration(
                labelText: context.tr('Текущий PIN-код'),
                counterText: '',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _newController,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 8,
              decoration: InputDecoration(
                labelText: context.tr('Новый PIN-код (4–8 цифр)'),
                counterText: '',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _confirmController,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 8,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: context.tr('Повторите новый PIN-код'),
                counterText: '',
              ),
            ),
            if (_message != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(_message!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Сохранение…' : 'Изменить PIN'),
        ),
      ],
    );
  }
}

class _RecoveryPhraseDialog extends StatefulWidget {
  const _RecoveryPhraseDialog();

  @override
  State<_RecoveryPhraseDialog> createState() => _RecoveryPhraseDialogState();
}

class _RecoveryPhraseDialogState extends State<_RecoveryPhraseDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ввод ключа восстановления'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Введите 25 слов ключа Recovery Key через пробел (регистр и знаки препинания не важны).',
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
          child: const Text('Восстановить доступ'),
        ),
      ],
    );
  }
}

class _PermissionsWizardDialog extends ConsumerStatefulWidget {
  const _PermissionsWizardDialog();

  @override
  ConsumerState<_PermissionsWizardDialog> createState() =>
      _PermissionsWizardDialogState();
}

class _PermissionsWizardDialogState
    extends ConsumerState<_PermissionsWizardDialog> {
  Map<String, bool>? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  Future<void> _load() async {
    final services = ref.read(appServicesProvider);
    final status = await services.backgroundService.checkEssentialPermissions();
    if (mounted) {
      setState(() {
        _status = status;
      });
    }
  }

  Future<void> _requestAll() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final services = ref.read(appServicesProvider);
      final status = await services.backgroundService
          .requestEssentialPermissions();
      if (mounted) {
        setState(() {
          _status = status;
        });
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
    return AlertDialog(
      title: const Text('Мастер разрешений Android'),
      content: SizedBox(
        width: 430,
        height: 400,
        child: status == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Выдайте разрешения для автоматической синхронизации, приёма файлов из «Поделиться», доступа к контактам, QR-сканирования и фоновой работы. '
                    'Для MANAGE_EXTERNAL_STORAGE и отключения оптимизации батареи откроются системные экраны подтверждения.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView(
                      children: <Widget>[
                        for (final entry in status.entries)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              entry.value
                                  ? Icons.check_circle_rounded
                                  : Icons.cancel_outlined,
                              color: entry.value
                                  ? scheme.primary
                                  : scheme.error,
                            ),
                            title: Text(entry.key),
                            trailing: Text(
                              entry.value ? 'Разрешено' : 'Не выдано',
                            ),
                          ),
                      ],
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () {
                        ref
                            .read(appServicesProvider)
                            .backgroundService
                            .openAppSettingsPage();
                      },
                      icon: const Icon(Icons.settings_rounded),
                      label: const Text(
                        'Открыть системные настройки приложения',
                      ),
                    ),
                  ),
                ],
              ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _requestAll,
          icon: const Icon(Icons.security_update_good_rounded),
          label: Text(_busy ? 'Запрос…' : 'Запросить разрешения'),
        ),
      ],
    );
  }
}
