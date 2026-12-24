/// Экран блокировки: автозапуск биометрии, резервный PIN, первый запуск — создание PIN.
library;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../providers.dart';
import '../widgets/expressive.dart';

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  bool _biometricPrompted = false;
  String? _localError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final auth = ref.read(appServicesProvider).auth;
      // Экран блокировки всегда защищён FLAG_SECURE (Android).
      auth.addSecureReason('lock');
      _maybePromptBiometrics();
    });
  }

  @override
  void dispose() {
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _maybePromptBiometrics() async {
    if (_biometricPrompted) {
      return;
    }
    final auth = ref.read(appServicesProvider).auth;
    final state = auth.state;
    if (!state.pinSet ||
        !state.biometricAvailable ||
        !state.biometricEnabled ||
        !auth.isLocked) {
      return;
    }
    _biometricPrompted = true;
    await auth.authenticateWithBiometrics();
  }

  Future<void> _submitPin() async {
    if (_busy) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _localError = null;
    });
    try {
      final auth = ref.read(appServicesProvider).auth;
      final result = await auth.submitPin(_pinController.text);
      if (!result.success) {
        _pinController.clear();
        if (mounted) {
          setState(() {
            _localError = result.message ?? 'Неверный PIN-код';
          });
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _localError = 'Ошибка проверки PIN: $error';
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

  Future<void> _createPinAndEnter() async {
    if (_busy) {
      return;
    }
    final pin = _pinController.text.trim();
    final confirm = _confirmController.text.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      setState(() {
        _localError = 'PIN-код должен состоять из 4–8 цифр';
      });
      return;
    }
    if (pin != confirm) {
      setState(() {
        _localError = 'PIN-коды не совпадают';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _localError = null;
    });
    try {
      final auth = ref.read(appServicesProvider).auth;
      await auth.setPin(pin);
      auth.unlock();
    } catch (error) {
      if (mounted) {
        setState(() {
          _localError = 'Не удалось сохранить PIN: $error';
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final asyncState = ref.watch(authStateProvider);
    final auth = ref.read(appServicesProvider).auth;
    final state = asyncState.asData?.value ?? auth.state;
    final message = _localError ?? state.message;
    final lockSeconds = state.lockoutRemaining.inSeconds;

    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              Color.alphaBlend(
                scheme.primary.withValues(alpha: 0.10),
                scheme.surface,
              ),
              scheme.surface,
              Color.alphaBlend(
                scheme.tertiary.withValues(alpha: 0.09),
                scheme.surface,
              ),
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: ExpressiveSurface(
                  padding: const EdgeInsets.all(28),
                  radius: 28,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Align(
                        alignment: Alignment.center,
                        child: LanSyncBrandMark(
                          size: 76,
                          icon: state.pinSet
                              ? Icons.lock_outline_rounded
                              : Icons.shield_outlined,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'LAN Sync',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Локальная синхронизация под защитой',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (!state.pinSet) ...<Widget>[
                        Text(
                          'Первый запуск. Создайте резервный PIN-код из 4–8 цифр — он понадобится для входа, если биометрия недоступна или не сработала. PIN хранится только как Argon2id-хеш.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _pinController,
                          obscureText: _obscure,
                          keyboardType: TextInputType.number,
                          maxLength: 8,
                          inputFormatters: <TextInputFormatter>[
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: InputDecoration(
                            labelText: context.tr('Новый PIN-код'),
                            prefixIcon: const Icon(Icons.pin_outlined),
                            counterText: '',
                            suffixIcon: IconButton(
                              tooltip: _obscure ? 'Показать' : 'Скрыть',
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _confirmController,
                          obscureText: _obscure,
                          keyboardType: TextInputType.number,
                          maxLength: 8,
                          inputFormatters: <TextInputFormatter>[
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          onSubmitted: (_) => _createPinAndEnter(),
                          decoration: InputDecoration(
                            labelText: context.tr('Повторите PIN-код'),
                            prefixIcon: Icon(Icons.verified_user_outlined),
                            counterText: '',
                          ),
                        ),
                        if (_localError != null) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            _localError!,
                            style: TextStyle(color: scheme.error),
                          ),
                        ],
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _busy ? null : _createPinAndEnter,
                          icon: const Icon(Icons.check_rounded),
                          label: Text(
                            _busy ? 'Сохранение…' : 'Создать PIN и войти',
                          ),
                        ),
                      ] else ...<Widget>[
                        TextField(
                          controller: _pinController,
                          autofocus: true,
                          obscureText: _obscure,
                          keyboardType: TextInputType.number,
                          maxLength: 8,
                          inputFormatters: <TextInputFormatter>[
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          onSubmitted: (_) => _submitPin(),
                          decoration: InputDecoration(
                            labelText: context.tr('PIN-код'),
                            prefixIcon: const Icon(Icons.pin_outlined),
                            counterText: '',
                            suffixIcon: IconButton(
                              tooltip: _obscure ? 'Показать' : 'Скрыть',
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                          ),
                        ),
                        if (message != null) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(message, style: TextStyle(color: scheme.error)),
                        ],
                        if (lockSeconds > 0) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            'Повторная попытка доступна через $lockSeconds с.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _busy ? null : _submitPin,
                          icon: const Icon(Icons.login_rounded),
                          label: Text(_busy ? 'Проверка…' : 'Войти'),
                        ),
                        if (state.biometricAvailable &&
                            state.biometricEnabled) ...<Widget>[
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: (_busy || state.authenticating)
                                ? null
                                : () => auth.authenticateWithBiometrics(),
                            icon: const Icon(Icons.fingerprint_rounded),
                            label: Text(
                              state.authenticating
                                  ? 'Ожидание биометрии…'
                                  : 'Войти по биометрии',
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Text(
                          state.biometricAvailable
                              ? 'Биометрия: Android BiometricPrompt / Windows Hello. Резервный вход — PIN-код.'
                              : 'Биометрический датчик не найден или не настроен — используйте PIN-код.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
