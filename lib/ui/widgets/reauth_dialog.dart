/// Диалог повторной проверки личности (биометрия / PIN) перед «Паролями» и экспортом.
library;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/auth/auth_service.dart';
import '../providers.dart';

/// Показывает диалог повторной аутентификации. Возвращает true при успехе.
Future<bool> requireReauth(
  BuildContext context,
  WidgetRef ref, {
  required String reason,
}) async {
  final auth = ref.read(appServicesProvider).auth;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _ReauthDialog(auth: auth, reason: reason),
  );
  return result == true;
}

class _ReauthDialog extends StatefulWidget {
  const _ReauthDialog({required this.auth, required this.reason});

  final AuthService auth;
  final String reason;

  @override
  State<_ReauthDialog> createState() => _ReauthDialogState();
}

class _ReauthDialogState extends State<_ReauthDialog> {
  final TextEditingController _pinController = TextEditingController();
  String? _message;
  bool _busy = false;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _biometric() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final ok = await widget.auth.authenticateWithBiometrics(
        reason: widget.reason,
      );
      if (!mounted) {
        return;
      }
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _message = 'Биометрия не подтверждена. Введите PIN-код.';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _submitPin() async {
    if (_busy) {
      return;
    }
    final pin = _pinController.text.trim();
    if (pin.isEmpty) {
      setState(() => _message = 'Введите PIN-код');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.auth.verifyPinOnly(pin);
      if (!mounted) {
        return;
      }
      if (result.success) {
        Navigator.of(context).pop(true);
      } else {
        _pinController.clear();
        setState(() {
          _message = result.message ?? 'Неверный PIN-код';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = widget.auth;
    final theme = Theme.of(context);
    final canUseBiometrics = auth.biometricAvailable && auth.biometricEnabled;
    return AlertDialog(
      icon: const Icon(Icons.verified_user_outlined),
      title: const Text('Подтвердите личность'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(widget.reason, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 16),
            if (canUseBiometrics) ...<Widget>[
              OutlinedButton.icon(
                onPressed: _busy ? null : _biometric,
                icon: const Icon(Icons.fingerprint_rounded),
                label: const Text('Подтвердить биометрией'),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      'или PIN-код',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _pinController,
              obscureText: true,
              autofocus: !canUseBiometrics,
              keyboardType: TextInputType.number,
              maxLength: 8,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
              ],
              onSubmitted: (_) => _submitPin(),
              decoration: InputDecoration(
                labelText: context.tr('PIN-код'),
                prefixIcon: Icon(Icons.pin_outlined),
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
          onPressed: _busy ? null : _submitPin,
          child: Text(_busy ? 'Проверка…' : 'Подтвердить PIN'),
        ),
      ],
    );
  }
}
