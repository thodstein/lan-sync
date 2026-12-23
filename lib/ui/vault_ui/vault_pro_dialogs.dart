// Vault Pro: мастер проверки Recovery Key и сканер QR-кода записи.
part of 'passwords_contacts_screen.dart';

class _VaultShareQrScanDialog extends StatefulWidget {
  const _VaultShareQrScanDialog();

  @override
  State<_VaultShareQrScanDialog> createState() =>
      _VaultShareQrScanDialogState();
}

class _VaultShareQrScanDialogState extends State<_VaultShareQrScanDialog> {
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
      title: const Text('Сканировать QR-код записи Vault'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Наведите камеру на QR-код, созданный в LAN Sync',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 300,
                height: 320,
                child: Builder(
                  builder: (context) {
                    try {
                      return MobileScanner(
                        onDetect: _onDetect,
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

/// Мастер проверки Recovery Key (без изменения Vault).
class _RecoveryKeyWizardDialog extends ConsumerStatefulWidget {
  const _RecoveryKeyWizardDialog({required this.recoveryConfirmed});

  final bool recoveryConfirmed;

  @override
  ConsumerState<_RecoveryKeyWizardDialog> createState() =>
      _RecoveryKeyWizardDialogState();
}

class _RecoveryKeyWizardDialogState
    extends ConsumerState<_RecoveryKeyWizardDialog> {
  final TextEditingController _phraseController = TextEditingController();
  int _step = 0;
  bool _busy = false;
  bool _confirmed = false;
  RecoveryPhraseCheckResult? _result;

  @override
  void initState() {
    super.initState();
    _confirmed = widget.recoveryConfirmed;
  }

  @override
  void dispose() {
    _phraseController.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(appServicesProvider)
          .vault
          .checkRecoveryPhrase(_phraseController.text);
      if (!mounted) {
        return;
      }
      setState(() {
        _result = result;
        _step = 2;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _result = RecoveryPhraseCheckResult(
            valid: false,
            wordCount: 0,
            checksumValid: false,
            message: 'Не удалось проверить фразу: $error',
          );
          _step = 2;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirmSaved() async {
    try {
      await ref.read(appServicesProvider).vault.confirmRecoveryKeySaved();
      if (mounted) {
        setState(() => _confirmed = true);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Не удалось подтвердить ключ: $error')),
          );
      }
    }
  }

  String _wordCountHint() {
    final count = _phraseController.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .length;
    return 'Слов: $count из 25';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final width = (MediaQuery.sizeOf(context).width - 48)
        .clamp(300.0, 520.0)
        .toDouble();
    final result = _result;
    final Widget content;
    if (_step == 0) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Проверка поможет убедиться, что сохранённая фраза Recovery Key '
            'подходит к этому хранилищу. Фраза проверяется локально и не '
            'покидает устройство.',
          ),
          const SizedBox(height: 10),
          const Text(
            'Понадобится 25 слов из 24 слов энтропии и контрольного слова. '
            'Если фраза утеряна, восстановить доступ к Vault будет невозможно.',
          ),
          const SizedBox(height: 10),
          Text(
            'Шаг 1 из 3 · Введение',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    } else if (_step == 1) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Введите 25 слов Recovery Key через пробел. Регистр и лишние '
            'знаки не важны.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _phraseController,
            autofocus: true,
            minLines: 4,
            maxLines: 7,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.multiline,
            style: const TextStyle(fontFamily: 'monospace'),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.tr('Фраза Recovery Key'),
              hintText: 'word1 word2 … word25',
              prefixIcon: const Icon(Icons.key_rounded),
              helperText: _wordCountHint(),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Шаг 2 из 3 · Ввод фразы',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    } else {
      final valid = result?.valid ?? false;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Icon(
            valid ? Icons.verified_user_rounded : Icons.gpp_bad_rounded,
            size: 48,
            color: valid ? scheme.primary : scheme.error,
          ),
          const SizedBox(height: 10),
          Text(
            valid ? 'Recovery Key подтверждён' : 'Фраза не прошла проверку',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            valid
                ? 'Фраза подходит к этому хранилищу. Храните её в надёжном '
                      'месте отдельно от резервных копий.'
                : (result?.message ?? 'Неверная фраза Recovery Key'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: valid ? scheme.onSurfaceVariant : scheme.error,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Шаг 3 из 3 · Результат',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    return AlertDialog(
      icon: const Icon(Icons.fact_check_outlined),
      title: const Text('Проверить Recovery Key'),
      content: SizedBox(
        width: width,
        child: SingleChildScrollView(child: content),
      ),
      actions: <Widget>[
        if (_step == 0) ...<Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              setState(() => _step = 1);
            },
            child: const Text('Начать'),
          ),
        ] else if (_step == 1) ...<Widget>[
          TextButton(
            onPressed: _busy ? null : () => setState(() => _step = 0),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: _busy ? null : _check,
            child: Text(_busy ? 'Проверка…' : 'Проверить'),
          ),
        ] else ...<Widget>[
          if (!(result?.valid ?? false)) ...<Widget>[
            TextButton(
              onPressed: () {
                setState(() {
                  _step = 1;
                  _result = null;
                });
              },
              child: const Text('Повторить'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Закрыть'),
            ),
          ] else ...<Widget>[
            if (!_confirmed) ...<Widget>[
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Закрыть'),
              ),
              FilledButton(
                onPressed: () async {
                  await _confirmSaved();
                  if (context.mounted) {
                    Navigator.of(context).pop(true);
                  }
                },
                child: const Text('Подтвердить сохранение'),
              ),
            ] else
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Готово'),
              ),
          ],
        ],
      ],
    );
  }
}
