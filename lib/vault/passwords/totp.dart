/// TOTP (RFC 6238): генерация кодов из Base32-секрета.
///
/// Поддерживаются алгоритмы HMAC-SHA1 / HMAC-SHA256 / HMAC-SHA512,
/// 6 или 8 цифр и произвольный период (по умолчанию 30 секунд).
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Ошибка разбора секрета/ссылки TOTP.
class TotpException implements Exception {
  const TotpException(this.message);

  final String message;

  @override
  String toString() => 'TotpException: $message';
}

/// Алгоритм HMAC для TOTP.
enum TotpAlgorithm { sha1, sha256, sha512 }

extension TotpAlgorithmX on TotpAlgorithm {
  /// Имя алгоритма в otpauth:// (верхний регистр: SHA1/SHA256/SHA512).
  String get wireName {
    switch (this) {
      case TotpAlgorithm.sha1:
        return 'SHA1';
      case TotpAlgorithm.sha256:
        return 'SHA256';
      case TotpAlgorithm.sha512:
        return 'SHA512';
    }
  }

  String get label => wireName;

  static TotpAlgorithm parse(
    String? raw, {
    TotpAlgorithm fallback = TotpAlgorithm.sha1,
  }) {
    final normalized = (raw ?? '').trim().toUpperCase().replaceAll('-', '');
    switch (normalized) {
      case 'SHA1':
      case 'SHA-1':
        return TotpAlgorithm.sha1;
      case 'SHA256':
      case 'SHA-256':
        return TotpAlgorithm.sha256;
      case 'SHA512':
      case 'SHA-512':
        return TotpAlgorithm.sha512;
      default:
        return fallback;
    }
  }

  crypto.Hash get _hash {
    switch (this) {
      case TotpAlgorithm.sha1:
        return crypto.sha1;
      case TotpAlgorithm.sha256:
        return crypto.sha256;
      case TotpAlgorithm.sha512:
        return crypto.sha512;
    }
  }
}

/// Текущий код TOTP и оставшееся время.
class TotpCode {
  const TotpCode({
    required this.code,
    required this.remainingSeconds,
    required this.period,
    required this.progress,
  });

  final String code;
  final int remainingSeconds;
  final int period;

  /// Доля периода, которая уже прошла (0.0–1.0).
  final double progress;
}

/// Данные из ссылки `otpauth://totp/...`.
class TotpImportInfo {
  const TotpImportInfo({
    required this.issuer,
    required this.account,
    required this.secret,
    this.algorithm = TotpAlgorithm.sha1,
    this.digits = TotpGenerator.defaultDigits,
    this.period = TotpGenerator.defaultPeriod,
  });

  final String issuer;
  final String account;
  final String secret;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;
}

class TotpGenerator {
  TotpGenerator._();

  static const int defaultPeriod = 30;
  static const int defaultDigits = 6;
  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  /// Допустимые значения количества цифр.
  static const List<int> supportedDigits = <int>[6, 8];

  /// Популярные периоды (секунды) для UI.
  static const List<int> supportedPeriods = <int>[15, 30, 60];

  /// Очищает Base32-секрет от пробелов, дефисов и padding.
  static String normalizeBase32(String input) {
    final cleaned = input.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');
    if (cleaned.isEmpty) {
      throw const TotpException(
        'Секрет TOTP пуст или содержит недопустимые символы (ожидается Base32: A–Z, 2–7)',
      );
    }
    return cleaned;
  }

  /// Декодирует Base32 (RFC 4648) в байты ключа HMAC.
  static Uint8List decodeBase32(String input) {
    final cleaned = normalizeBase32(input);
    var buffer = 0;
    var bits = 0;
    final out = <int>[];
    for (final unit in cleaned.codeUnits) {
      final value = _alphabet.indexOf(String.fromCharCode(unit));
      if (value < 0) {
        throw TotpException(
          'Недопустимый символ Base32: ${String.fromCharCode(unit)}',
        );
      }
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((buffer >> bits) & 0xFF);
      }
    }
    if (out.isEmpty) {
      throw const TotpException('Секрет TOTP слишком короткий');
    }
    return Uint8List.fromList(out);
  }

  /// Кодирует байты в Base32 без padding (для QR/otpauth-ссылок).
  static String encodeBase32(List<int> bytes) {
    final buffer = StringBuffer();
    var value = 0;
    var bits = 0;
    for (final byte in bytes) {
      value = (value << 8) | (byte & 0xFF);
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        buffer.write(_alphabet[(value >> bits) & 0x1F]);
      }
    }
    if (bits > 0) {
      buffer.write(_alphabet[(value << (5 - bits)) & 0x1F]);
    }
    return buffer.toString();
  }

  static int _pow10(int digits) {
    var result = 1;
    for (var i = 0; i < digits; i++) {
      result *= 10;
    }
    return result;
  }

  static void _validateParameters(int digits, int period) {
    if (digits < 6 || digits > 8) {
      throw const TotpException('Количество цифр TOTP должно быть от 6 до 8');
    }
    if (period < 1 || period > 300) {
      throw const TotpException('Период TOTP должен быть от 1 до 300 секунд');
    }
  }

  /// Вычисляет код TOTP для секрета [secretBase32] на момент [now].
  static String generateCode(
    String secretBase32, {
    DateTime? now,
    int digits = defaultDigits,
    int period = defaultPeriod,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
  }) {
    _validateParameters(digits, period);
    final key = decodeBase32(secretBase32);
    final seconds =
        (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final counter = seconds ~/ period;
    final counterBytes = Uint8List(8);
    var value = counter;
    for (var i = 7; i >= 0; i--) {
      counterBytes[i] = value & 0xFF;
      value >>= 8;
    }
    final hmac = crypto.Hmac(algorithm._hash, key).convert(counterBytes).bytes;
    final offset = hmac[hmac.length - 1] & 0x0F;
    final binary =
        ((hmac[offset] & 0x7F) << 24) |
        ((hmac[offset + 1] & 0xFF) << 16) |
        ((hmac[offset + 2] & 0xFF) << 8) |
        (hmac[offset + 3] & 0xFF);
    final otp = binary % _pow10(digits);
    return otp.toString().padLeft(digits, '0');
  }

  /// Текущий код с оставшимся временем и прогрессом периода.
  static TotpCode current(
    String secretBase32, {
    DateTime? now,
    int digits = defaultDigits,
    int period = defaultPeriod,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
  }) {
    final time = (now ?? DateTime.now()).toUtc();
    final seconds = time.millisecondsSinceEpoch ~/ 1000;
    final elapsed = seconds % period;
    return TotpCode(
      code: generateCode(
        secretBase32,
        now: time,
        digits: digits,
        period: period,
        algorithm: algorithm,
      ),
      remainingSeconds: period - elapsed,
      period: period,
      progress: elapsed / period,
    );
  }

  /// Разбирает ссылку `otpauth://totp/Issuer:account?secret=...&issuer=...`.
  static TotpImportInfo parseOtpAuthUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'otpauth') {
      throw const TotpException(
        'Ожидается ссылка вида otpauth://totp/...?secret=...',
      );
    }
    if (uri.host.toLowerCase() != 'totp') {
      throw const TotpException(
        'Поддерживаются только TOTP-ссылки otpauth://totp/...',
      );
    }
    final secretRaw = uri.queryParameters['secret'];
    if (secretRaw == null || secretRaw.isEmpty) {
      throw const TotpException('В ссылке otpauth отсутствует параметр secret');
    }
    final secret = normalizeBase32(secretRaw);
    decodeBase32(secret);
    final params = uri.queryParameters;
    final algorithm = TotpAlgorithmX.parse(params['algorithm']);
    final digitsRaw = int.tryParse(params['digits'] ?? '');
    final digits = digitsRaw == null
        ? defaultDigits
        : (digitsRaw >= 6 && digitsRaw <= 8 ? digitsRaw : defaultDigits);
    final periodRaw = int.tryParse(params['period'] ?? '');
    final period = periodRaw == null
        ? defaultPeriod
        : (periodRaw >= 1 && periodRaw <= 300 ? periodRaw : defaultPeriod);
    final issuerParam = params['issuer']?.trim() ?? '';
    var account = '';
    if (uri.pathSegments.isNotEmpty) {
      final label = Uri.decodeComponent(uri.pathSegments.last);
      final colon = label.indexOf(':');
      if (colon > 0) {
        account = label.substring(colon + 1).trim();
        return TotpImportInfo(
          issuer: issuerParam.isNotEmpty
              ? issuerParam
              : label.substring(0, colon).trim(),
          account: account,
          secret: secret,
          algorithm: algorithm,
          digits: digits,
          period: period,
        );
      }
      account = label.trim();
    }
    return TotpImportInfo(
      issuer: issuerParam,
      account: account,
      secret: secret,
      algorithm: algorithm,
      digits: digits,
      period: period,
    );
  }

  /// Формирует стандартную ссылку `otpauth://totp/...` для QR-экспорта.
  static String buildOtpAuthUri({
    required String issuer,
    required String account,
    required String secret,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
    int digits = defaultDigits,
    int period = defaultPeriod,
  }) {
    final normalizedSecret = normalizeBase32(secret);
    decodeBase32(normalizedSecret);
    final labelIssuer = issuer.trim();
    final labelAccount = account.trim();
    final label = labelIssuer.isEmpty
        ? labelAccount
        : (labelAccount.isEmpty ? labelIssuer : '$labelIssuer:$labelAccount');
    final query = <String, String>{
      'secret': normalizedSecret,
      if (labelIssuer.isNotEmpty) 'issuer': labelIssuer,
      'algorithm': algorithm.wireName,
      'digits': '$digits',
      'period': '$period',
    };
    return Uri(
      scheme: 'otpauth',
      host: 'totp',
      path: '/${Uri.encodeComponent(label.isEmpty ? 'TOTP' : label)}',
      queryParameters: query,
    ).toString();
  }

  /// Код в удобном для чтения виде: `123 456` или `1234 5678`.
  static String formatCode(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    if (code.length == 8) {
      return '${code.substring(0, 4)} ${code.substring(4)}';
    }
    return code;
  }
}
