/// Генератор паролей и оценка их стойкости для встроенного Vault.
library;

import 'dart:math';
import 'dart:math' as math;

/// Параметры генерации пароля.
class PasswordGeneratorOptions {
  const PasswordGeneratorOptions({
    this.length = 20,
    this.includeUppercase = true,
    this.includeLowercase = true,
    this.includeDigits = true,
    this.includeSymbols = true,
    this.excludeAmbiguous = true,
  });

  final int length;
  final bool includeUppercase;
  final bool includeLowercase;
  final bool includeDigits;
  final bool includeSymbols;
  final bool excludeAmbiguous;

  PasswordGeneratorOptions copyWith({
    int? length,
    bool? includeUppercase,
    bool? includeLowercase,
    bool? includeDigits,
    bool? includeSymbols,
    bool? excludeAmbiguous,
  }) {
    return PasswordGeneratorOptions(
      length: length ?? this.length,
      includeUppercase: includeUppercase ?? this.includeUppercase,
      includeLowercase: includeLowercase ?? this.includeLowercase,
      includeDigits: includeDigits ?? this.includeDigits,
      includeSymbols: includeSymbols ?? this.includeSymbols,
      excludeAmbiguous: excludeAmbiguous ?? this.excludeAmbiguous,
    );
  }
}

/// Криптостойкий генератор паролей (Random.secure) с гарантией наличия
/// символа из каждого выбранного набора.
class PasswordGenerator {
  PasswordGenerator({Random? random}) : _random = random ?? Random.secure();

  static const int minLength = 8;
  static const int maxLength = 128;

  static const String lowercase = 'abcdefghijklmnopqrstuvwxyz';
  static const String uppercase = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String digits = '0123456789';
  static const String symbols = r'!@#$%^&*()-_=+[]{};:,.?/';
  static const String ambiguous = 'il1Lo0O';

  final Random _random;

  static String _filter(String pool, bool excludeAmbiguous) {
    if (!excludeAmbiguous) {
      return pool;
    }
    return pool.split('').where((char) => !ambiguous.contains(char)).join();
  }

  /// Генерирует пароль по параметрам [options].
  String generate(PasswordGeneratorOptions options) {
    final length = options.length.clamp(minLength, maxLength);
    final pools = <String>[];
    if (options.includeLowercase) {
      pools.add(_filter(lowercase, options.excludeAmbiguous));
    }
    if (options.includeUppercase) {
      pools.add(_filter(uppercase, options.excludeAmbiguous));
    }
    if (options.includeDigits) {
      pools.add(_filter(digits, options.excludeAmbiguous));
    }
    if (options.includeSymbols) {
      pools.add(_filter(symbols, options.excludeAmbiguous));
    }
    if (pools.isEmpty) {
      // Хотя бы один набор обязателен — иначе откатываемся к строчным буквам.
      pools.add(lowercase);
    }
    final all = pools.join();
    final result = <String>[];
    for (final pool in pools) {
      result.add(pool[_random.nextInt(pool.length)]);
    }
    while (result.length < length) {
      result.add(all[_random.nextInt(all.length)]);
    }
    // Перемешивание Фишера — Йетса.
    for (var i = result.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = result[i];
      result[i] = result[j];
      result[j] = tmp;
    }
    return result.take(length).join();
  }

  /// Оценка энтропии пароля по выбранным наборам символов (в битах).
  static double entropyBits(PasswordGeneratorOptions options) {
    var poolSize = 0;
    if (options.includeLowercase) {
      poolSize += _filter(lowercase, options.excludeAmbiguous).length;
    }
    if (options.includeUppercase) {
      poolSize += _filter(uppercase, options.excludeAmbiguous).length;
    }
    if (options.includeDigits) {
      poolSize += _filter(digits, options.excludeAmbiguous).length;
    }
    if (options.includeSymbols) {
      poolSize += _filter(symbols, options.excludeAmbiguous).length;
    }
    if (poolSize == 0) {
      poolSize = lowercase.length;
    }
    return options.length.clamp(minLength, maxLength) *
        (math.log(poolSize) / math.ln2);
  }
}

/// Итоговая оценка стойкости пароля.
enum PasswordStrength { veryWeak, weak, fair, good, strong }

/// Описание стойкости пароля для UI.
class PasswordStrengthInfo {
  const PasswordStrengthInfo({
    required this.strength,
    required this.label,
    required this.entropyBits,
    required this.advice,
  });

  final PasswordStrength strength;
  final String label;
  final double entropyBits;
  final String advice;

  /// Число заполненных сегментов индикатора (1–5).
  int get score {
    switch (strength) {
      case PasswordStrength.veryWeak:
        return 1;
      case PasswordStrength.weak:
        return 2;
      case PasswordStrength.fair:
        return 3;
      case PasswordStrength.good:
        return 4;
      case PasswordStrength.strong:
        return 5;
    }
  }
}

/// Оценивает стойкость произвольного пароля (длина, классы символов, повторы).
PasswordStrengthInfo evaluatePasswordStrength(String password) {
  if (password.isEmpty) {
    return const PasswordStrengthInfo(
      strength: PasswordStrength.veryWeak,
      label: 'Пустой пароль',
      entropyBits: 0,
      advice: 'Введите пароль или сгенерируйте надёжный.',
    );
  }
  var poolSize = 0;
  final hasLower = RegExp(r'[a-zа-яё]').hasMatch(password);
  final hasUpper = RegExp(r'[A-ZА-ЯЁ]').hasMatch(password);
  final hasDigit = RegExp(r'[0-9]').hasMatch(password);
  final hasSymbol = RegExp(r'[^A-Za-zА-Яа-яЁё0-9]').hasMatch(password);
  if (hasLower) {
    poolSize += 26;
  }
  if (hasUpper) {
    poolSize += 26;
  }
  if (hasDigit) {
    poolSize += 10;
  }
  if (hasSymbol) {
    poolSize += 28;
  }
  if (poolSize == 0) {
    poolSize = 26;
  }
  var entropy = password.length * (math.log(poolSize) / math.ln2);
  // Штрафы за повторы и тривиальные последовательности.
  final unique = password.split('').toSet().length;
  if (unique < password.length && unique / password.length < 0.5) {
    entropy *= 0.65;
  }
  if (RegExp(r'(.)\1{2,}').hasMatch(password) ||
      password.toLowerCase().contains('password') ||
      password.toLowerCase().contains('qwerty') ||
      password.toLowerCase().contains('123456')) {
    entropy *= 0.55;
  }

  final PasswordStrength strength;
  final String label;
  final String advice;
  if (entropy < 28) {
    strength = PasswordStrength.veryWeak;
    label = 'Очень слабый';
    advice = 'Увеличьте длину и добавьте разные типы символов.';
  } else if (entropy < 40) {
    strength = PasswordStrength.weak;
    label = 'Слабый';
    advice = 'Рекомендуем пароль от 16 символов или генератор.';
  } else if (entropy < 60) {
    strength = PasswordStrength.fair;
    label = 'Средний';
    advice = 'Для важных аккаунтов лучше 16+ символов разных классов.';
  } else if (entropy < 80) {
    strength = PasswordStrength.good;
    label = 'Хороший';
    advice = 'Достаточно стойкий пароль для повседневного использования.';
  } else {
    strength = PasswordStrength.strong;
    label = 'Надёжный';
    advice = 'Отличный пароль: высокая энтропия.';
  }
  return PasswordStrengthInfo(
    strength: strength,
    label: label,
    entropyBits: entropy,
    advice: advice,
  );
}
