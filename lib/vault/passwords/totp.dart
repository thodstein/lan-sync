/// TOTP (RFC 6238): генерация 6-значных кодов из Base32-секрета (HMAC-SHA1, период 30 с).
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
  const TotpImportInfo({required this.issuer, required this.account, required this.secret});

  final String issuer;
  final String account;
  final String secret;
}

class TotpGenerator {
  TotpGenerator._();

  static const int defaultPeriod = 30;
  static const int defaultDigits = 6;
  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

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
        throw TotpException('Недопустимый символ Base32: ${String.fromCharCode(unit)}');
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

  static int _pow10(int digits) {
    var result = 1;
    for (var i = 0; i < digits; i++) {
      result *= 10;
    }
    return result;
  }

  /// Вычисляет код TOTP для секрета [secretBase32] на момент [now].
  static String generateCode(
    String secretBase32, {
    DateTime? now,
    int digits = defaultDigits,
    int period = defaultPeriod,
  }) {
    final key = decodeBase32(secretBase32);
    final seconds = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final counter = seconds ~/ period;
    final counterBytes = Uint8List(8);
    var value = counter;
    for (var i = 7; i >= 0; i--) {
      counterBytes[i] = value & 0xFF;
      value >>= 8;
    }
    final hmac = crypto.Hmac(crypto.sha1, key).convert(counterBytes).bytes;
    final offset = hmac[hmac.length - 1] & 0x0F;
    final binary = ((hmac[offset] & 0x7F) << 24) |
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
  }) {
    final time = (now ?? DateTime.now()).toUtc();
    final seconds = time.millisecondsSinceEpoch ~/ 1000;
    final elapsed = seconds % period;
    return TotpCode(
      code: generateCode(secretBase32, now: time, digits: digits, period: period),
      remainingSeconds: period - elapsed,
      period: period,
      progress: elapsed / period,
    );
  }

  /// Разбирает ссылку `otpauth://totp/Issuer:account?secret=...&issuer=...`.
  static TotpImportInfo parseOtpAuthUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'otpauth') {
      throw const TotpException('Ожидается ссылка вида otpauth://totp/...?secret=...');
    }
    if (uri.host.toLowerCase() != 'totp') {
      throw const TotpException('Поддерживаются только TOTP-ссылки otpauth://totp/...');
    }
    final secretRaw = uri.queryParameters['secret'];
    if (secretRaw == null || secretRaw.isEmpty) {
      throw const TotpException('В ссылке otpauth отсутствует параметр secret');
    }
    final secret = normalizeBase32(secretRaw);
    decodeBase32(secret);
    final issuerParam = uri.queryParameters['issuer']?.trim() ?? '';
    var account = '';
    if (uri.pathSegments.isNotEmpty) {
      final label = Uri.decodeComponent(uri.pathSegments.last);
      final colon = label.indexOf(':');
      if (colon > 0) {
        account = label.substring(colon + 1).trim();
        return TotpImportInfo(
          issuer: issuerParam.isNotEmpty ? issuerParam : label.substring(0, colon).trim(),
          account: account,
          secret: secret,
        );
      }
      account = label.trim();
    }
    return TotpImportInfo(issuer: issuerParam, account: account, secret: secret);
  }

  /// Код в удобном для чтения виде: `123 456`.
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
