/// Абстракция защищённого хранилища ключей и секретов.
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Интерфейс хранилища «ключ — значение» для секретов.
///
/// В продакшене используется [SecureSecretStore] поверх flutter_secure_storage
/// (Android Keystore / Windows Credential Manager). В тестах —
/// [InMemorySecretStore].
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
  Future<void> delete(String key);
}

/// Реализация поверх flutter_secure_storage.
///
/// Ключи содержат только латинские буквы, цифры, точку и дефис, чтобы
/// корректно работать с Windows Credential Manager.
class SecureSecretStore implements SecretStore {
  SecureSecretStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(),
              wOptions: WindowsOptions(),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      await delete(key);
      return;
    }
    await _storage.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // Если ключа нет или плагин недоступен — удаление считаем выполненным.
    }
  }
}

/// Оперативное хранилище для unit-тестов и сценариев восстановления.
class InMemorySecretStore implements SecretStore {
  InMemorySecretStore([Map<String, String>? initial])
      : _values = <String, String>{...?initial};

  final Map<String, String> _values;

  Map<String, String> get snapshot => Map<String, String>.unmodifiable(_values);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
