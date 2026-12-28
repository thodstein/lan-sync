/// Авторизация LAN Sync: биометрия (BiometricPrompt / Windows Hello), резервный PIN,
/// автоблокировка по таймауту и управление FLAG_SECURE.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:local_auth/local_auth.dart';

import '../crypto/crypto_service.dart';
import '../crypto/secret_store.dart';
import '../database/app_database.dart';
import '../utils/native_bridge.dart';

/// Статус блокировки приложения.
enum AuthStatus { locked, unlocked }

/// Состояние авторизации для UI.
class AuthState {
  const AuthState({
    this.status = AuthStatus.locked,
    this.initializing = true,
    this.pinSet = false,
    this.biometricAvailable = false,
    this.biometricEnabled = true,
    this.authenticating = false,
    this.lockTimeoutMinutes = 1,
    this.message,
    this.lockoutRemaining = Duration.zero,
  });

  final AuthStatus status;
  final bool initializing;
  final bool pinSet;
  final bool biometricAvailable;
  final bool biometricEnabled;
  final bool authenticating;
  final int lockTimeoutMinutes;
  final String? message;
  final Duration lockoutRemaining;

  bool get isLocked => status == AuthStatus.locked;

  AuthState copyWith({
    AuthStatus? status,
    bool? initializing,
    bool? pinSet,
    bool? biometricAvailable,
    bool? biometricEnabled,
    bool? authenticating,
    int? lockTimeoutMinutes,
    Object? message = _unset,
    Duration? lockoutRemaining,
  }) {
    return AuthState(
      status: status ?? this.status,
      initializing: initializing ?? this.initializing,
      pinSet: pinSet ?? this.pinSet,
      biometricAvailable: biometricAvailable ?? this.biometricAvailable,
      biometricEnabled: biometricEnabled ?? this.biometricEnabled,
      authenticating: authenticating ?? this.authenticating,
      lockTimeoutMinutes: lockTimeoutMinutes ?? this.lockTimeoutMinutes,
      message: identical(message, _unset) ? this.message : message as String?,
      lockoutRemaining: lockoutRemaining ?? this.lockoutRemaining,
    );
  }

  static const Object _unset = Object();
}

/// Сервис входа и защиты экрана.
class AuthService {
  AuthService({
    required AppDatabase db,
    required CryptoService crypto,
    required SecretStore secretStore,
    LocalAuthentication? localAuth,
    DateTime Function()? clock,
    Future<void> Function(AppLifecycleState state)? lifecycleForwarder,
  }) : _db = db,
       _crypto = crypto,
       _store = secretStore,
       _localAuth = localAuth ?? LocalAuthentication(),
       _clock = clock ?? DateTime.now;

  static const String _pinHashKey = 'auth.pin.hash.v1';
  static const String _biometricsEnabledKey = 'auth.biometrics.enabled.v1';
  static const int _defaultLockTimeoutMinutes = 1;

  final AppDatabase _db;
  final CryptoService _crypto;
  final SecretStore _store;
  final LocalAuthentication _localAuth;
  final DateTime Function() _clock;

  final StreamController<AuthState> _stateController =
      StreamController<AuthState>.broadcast();
  AuthState _state = const AuthState();
  final Set<String> _secureReasons = <String>{};
  DateTime? _backgroundedAt;
  PinHashRecord? _pinRecord;
  bool _initialized = false;

  Stream<AuthState> get stateStream => _stateController.stream;
  AuthState get state => _state;
  bool get isLocked => _state.status == AuthStatus.locked;
  bool get isPinSet => _pinRecord != null;
  bool get biometricAvailable => _state.biometricAvailable;
  bool get biometricEnabled => _state.biometricEnabled;
  int get lockTimeoutMinutes => _state.lockTimeoutMinutes;

  void _emit(AuthState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  /// Загружает настройки, наличие PIN и доступность биометрии.
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _pinRecord = await _readPinRecord();
    final biometricAvailable = await _checkBiometricAvailability();
    final biometricEnabled =
        (await _store.read(_biometricsEnabledKey) ?? 'true') != 'false';
    var timeout = _defaultLockTimeoutMinutes;
    try {
      final raw = await _db.getKv(
        KvKeys.lockTimeoutMinutes,
        defaultValue: '$_defaultLockTimeoutMinutes',
      );
      final parsed = int.tryParse(raw ?? '');
      if (parsed != null && const <int>{0, 1, 5}.contains(parsed)) {
        timeout = parsed;
      }
    } catch (_) {
      timeout = _defaultLockTimeoutMinutes;
    }
    _emit(
      _state.copyWith(
        status: AuthStatus.locked,
        initializing: false,
        pinSet: _pinRecord != null,
        biometricAvailable: biometricAvailable,
        biometricEnabled: biometricEnabled,
        lockTimeoutMinutes: timeout,
      ),
    );
    // Экран блокировки всегда защищён от скриншотов.
    addSecureReason('lock');
  }

  Future<PinHashRecord?> _readPinRecord() async {
    final raw = await _store.read(_pinHashKey);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      return PinHashRecord.decode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _checkBiometricAvailability() async {
    try {
      final supported = await _localAuth.isDeviceSupported();
      if (!supported) {
        return false;
      }
      final canCheck = await _localAuth.canCheckBiometrics;
      if (canCheck) {
        return true;
      }
      final enrolled = await _localAuth.getAvailableBiometrics();
      return enrolled.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // PIN-код
  // ---------------------------------------------------------------------------

  /// Устанавливает новый PIN (4–8 цифр), сохраняя только Argon2id-хеш.
  Future<void> setPin(String pin) async {
    final normalized = pin.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(normalized)) {
      throw const FormatException('PIN-код должен состоять из 4–8 цифр');
    }
    final record = await _crypto.hashPin(normalized);
    _pinRecord = record;
    await _store.write(_pinHashKey, record.encode());
    await _crypto.resetPinAttempts();
    _emit(
      _state.copyWith(
        pinSet: true,
        message: null,
        lockoutRemaining: Duration.zero,
      ),
    );
  }

  /// Меняет PIN после проверки текущего (с учётом блокировки перебора).
  Future<PinAttemptResult> changePin({
    required String currentPin,
    required String newPin,
  }) async {
    final result = await submitPin(currentPin);
    if (!result.success) {
      return result;
    }
    await setPin(newPin);
    return result;
  }

  /// Проверяет PIN с экспоненциальной задержкой; при успехе разблокирует приложение.
  Future<PinAttemptResult> submitPin(String pin) async {
    final record = _pinRecord ?? await _readPinRecord();
    if (record == null) {
      final result = const PinAttemptResult(
        success: false,
        locked: false,
        failedAttempts: 0,
        lockoutRemaining: Duration.zero,
        message: 'PIN-код ещё не задан',
      );
      _emit(_state.copyWith(message: result.message));
      return result;
    }
    final result = await _crypto.verifyPinWithLockout(pin: pin, record: record);
    if (result.success) {
      unlock();
    } else {
      _emit(
        _state.copyWith(
          message: result.message ?? 'Неверный PIN-код',
          lockoutRemaining: result.lockoutRemaining,
        ),
      );
      if (result.locked) {
        _scheduleLockoutRefresh();
      }
    }
    return result;
  }

  /// Проверяет PIN без изменения статуса блокировки (для повторной проверки).
  Future<PinAttemptResult> verifyPinOnly(String pin) async {
    final record = _pinRecord ?? await _readPinRecord();
    if (record == null) {
      return const PinAttemptResult(
        success: false,
        locked: false,
        failedAttempts: 0,
        lockoutRemaining: Duration.zero,
        message: 'PIN-код ещё не задан',
      );
    }
    return _crypto.verifyPinWithLockout(pin: pin, record: record);
  }

  void _scheduleLockoutRefresh() {
    Timer(const Duration(seconds: 1), () async {
      final remaining = await _crypto.pinLockoutRemaining();
      final nextMessage = remaining > Duration.zero
          ? 'Слишком много неверных попыток. Повторите через ${remaining.inSeconds + 1} с.'
          : 'Можно повторить ввод PIN-кода.';
      _emit(_state.copyWith(lockoutRemaining: remaining, message: nextMessage));
      if (remaining > Duration.zero) {
        _scheduleLockoutRefresh();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Биометрия
  // ---------------------------------------------------------------------------

  /// Запускает системный диалог биометрии (BiometricPrompt / Windows Hello).
  Future<bool> authenticateWithBiometrics({
    String reason = 'Подтвердите личность для доступа к LAN Sync',
  }) async {
    if (!_state.biometricAvailable || !_state.biometricEnabled) {
      return false;
    }
    _emit(_state.copyWith(authenticating: true, message: null));
    try {
      final ok = await _localAuth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      if (ok) {
        await _crypto.resetPinAttempts();
        unlock();
        return true;
      }
      _emit(
        _state.copyWith(
          message: 'Биометрия не подтверждена. Используйте PIN-код.',
        ),
      );
      return false;
    } on LocalAuthException catch (_) {
      _emit(
        _state.copyWith(
          message: 'Биометрия недоступна или отменена. Введите PIN-код.',
        ),
      );
      return false;
    } catch (_) {
      _emit(
        _state.copyWith(
          message: 'Не удалось запустить биометрию. Введите PIN-код.',
        ),
      );
      return false;
    } finally {
      _emit(_state.copyWith(authenticating: false));
    }
  }

  /// Повторная биометрическая проверка перед «Паролями» и экспортом данных.
  Future<bool> reauthenticateWithBiometrics({
    String reason =
        'Подтвердите личность для доступа к паролям и экспорту данных',
  }) {
    return authenticateWithBiometrics(reason: reason);
  }

  /// Включает/отключает биометрию (PIN остаётся обязательным резервом).
  Future<void> setBiometricsEnabled(bool enabled) async {
    await _store.write(_biometricsEnabledKey, enabled ? 'true' : 'false');
    _emit(_state.copyWith(biometricEnabled: enabled));
  }

  // ---------------------------------------------------------------------------
  // Блокировка и автоблокировка
  // ---------------------------------------------------------------------------

  /// Разблокирует приложение.
  void unlock() {
    _backgroundedAt = null;
    removeSecureReason('lock');
    _emit(
      _state.copyWith(
        status: AuthStatus.unlocked,
        message: null,
        lockoutRemaining: Duration.zero,
      ),
    );
  }

  /// Блокирует приложение и включает FLAG_SECURE на Android.
  void lock() {
    _backgroundedAt = null;
    addSecureReason('lock');
    _emit(
      _state.copyWith(
        status: AuthStatus.locked,
        message: null,
        authenticating: false,
      ),
    );
  }

  /// Устанавливает таймаут автоблокировки: 0 / 1 / 5 минут.
  Future<void> setLockTimeoutMinutes(int minutes) async {
    if (!const <int>{0, 1, 5}.contains(minutes)) {
      throw ArgumentError.value(
        minutes,
        'minutes',
        'Допустимо 0, 1 или 5 минут',
      );
    }
    await _db.setKv(KvKeys.lockTimeoutMinutes, '$minutes');
    _emit(_state.copyWith(lockTimeoutMinutes: minutes));
  }

  /// Обработка смены жизненного цикла приложения (из AppShell/WidgetsBindingObserver).
  void handleLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _backgroundedAt ??= _clock();
      case AppLifecycleState.inactive:
        _backgroundedAt ??= _clock();
      case AppLifecycleState.resumed:
        _handleResumed();
    }
  }

  void _handleResumed() {
    final backgroundedAt = _backgroundedAt;
    _backgroundedAt = null;
    if (backgroundedAt == null || _state.status != AuthStatus.unlocked) {
      return;
    }
    final elapsed = _clock().difference(backgroundedAt);
    final timeout = Duration(minutes: _state.lockTimeoutMinutes);
    if (timeout == Duration.zero || elapsed >= timeout) {
      lock();
    }
  }

  // ---------------------------------------------------------------------------
  // FLAG_SECURE (Android)
  // ---------------------------------------------------------------------------

  /// Добавляет причину защиты экрана: 'lock' (экран блокировки) или 'vault' (раздел «Пароли»).
  void addSecureReason(String reason) {
    final changed = _secureReasons.add(reason);
    if (changed) {
      _applySecureFlag();
    }
  }

  /// Снимает причину защиты экрана; FLAG_SECURE выключается, когда причин не осталось.
  void removeSecureReason(String reason) {
    final changed = _secureReasons.remove(reason);
    if (changed) {
      _applySecureFlag();
    }
  }

  bool get isSecureFlagActive => _secureReasons.isNotEmpty;

  void _applySecureFlag() {
    final enabled = _secureReasons.isNotEmpty;
    unawaited(NativeBridge.setSecureFlag(enabled));
  }

  Future<void> dispose() async {
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
