/// Самоподписанный TLS-сертификат для HTTPS-режима веб-кабинета LAN Sync.
///
/// Генерирует ключ EC P-256 и X.509-сертификат сроком на 365 дней через
/// `basic_utils`, сохраняет PEM в KeyValueStore и переиспользует его, пока
/// сертификат не устарел, не истёк, ключ читается и набор SAN совпадает с
/// текущими адресами (localhost, 127.0.0.1, имя устройства, LAN IPv4).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart';

/// Результат загрузки/генерации сертификата.
class WebCertificate {
  const WebCertificate({
    required this.certPem,
    required this.keyPem,
    required this.regenerated,
    required this.sans,
    required this.notBefore,
    required this.notAfter,
  });

  /// Срок действия новых сертификатов.
  static const int validDays = 365;

  /// Сертификат старше этого возраста перегенерируется заранее.
  static const int renewalAgeDays = 300;

  final String certPem;
  final String keyPem;

  /// `true`, если сертификат был сгенерирован заново, а не переиспользован.
  final bool regenerated;
  final List<String> sans;
  final DateTime? notBefore;
  final DateTime? notAfter;

  static final Random _random = Random.secure();

  /// Формирует набор SAN: localhost, 127.0.0.1, ASCII-имя устройства и
  /// переданные LAN-адреса. Порядок стабильный (сортировка), дубликаты убраны.
  static List<String> buildSans({
    required String localName,
    Iterable<String> lanAddresses = const <String>[],
    Iterable<String> extraHosts = const <String>[],
  }) {
    final hosts = <String>{};
    void add(String value) {
      final host = _sanitizeHost(value);
      if (host != null) {
        hosts.add(host);
      }
    }

    add('localhost');
    add('127.0.0.1');
    for (final host in extraHosts) {
      add(host);
    }
    add(localName);
    for (final address in lanAddresses) {
      add(address);
    }
    final sorted = hosts.toList(growable: false)..sort();
    return sorted;
  }

  /// Проверяет, можно ли переиспользовать сохранённые PEM.
  ///
  /// Возвращает готовый [WebCertificate] или `null`, если сертификат нужно
  /// перегенерировать (истёк, старше 300 дней, битый ключ/сертификат или
  /// изменился набор SAN).
  static WebCertificate? tryReuse({
    required String? certPem,
    required String? keyPem,
    required List<String> requiredSans,
    DateTime Function()? clock,
  }) {
    if (certPem == null ||
        keyPem == null ||
        certPem.trim().isEmpty ||
        keyPem.trim().isEmpty) {
      return null;
    }
    final parsed = _parseCertificate(certPem);
    if (parsed == null) {
      return null;
    }
    final now = (clock?.call() ?? DateTime.now()).toUtc();
    final notBefore = parsed.notBefore;
    final notAfter = parsed.notAfter;
    if (!notAfter.isAfter(now.add(const Duration(days: 1)))) {
      return null;
    }
    if (notBefore.isAfter(now.add(const Duration(days: 1)))) {
      return null;
    }
    if (now.difference(notBefore) > const Duration(days: renewalAgeDays)) {
      return null;
    }
    final current = parsed.sans
        .map((value) => value.trim().toLowerCase())
        .where((value) => value.isNotEmpty)
        .toSet();
    final desired = requiredSans
        .map((value) => value.trim().toLowerCase())
        .where((value) => value.isNotEmpty)
        .toSet();
    if (current.length != desired.length || !current.containsAll(desired)) {
      return null;
    }
    if (!_isValidKeyPair(certPem, keyPem)) {
      return null;
    }
    return WebCertificate(
      certPem: certPem,
      keyPem: keyPem,
      regenerated: false,
      sans: requiredSans,
      notBefore: notBefore,
      notAfter: notAfter,
    );
  }

  /// Загружает сохранённый сертификат или генерирует новый.
  static Future<WebCertificate> loadOrCreate({
    required String localName,
    Iterable<String> lanAddresses = const <String>[],
    String? existingCertPem,
    String? existingKeyPem,
    DateTime Function()? clock,
  }) async {
    final sans = buildSans(localName: localName, lanAddresses: lanAddresses);
    return tryReuse(
          certPem: existingCertPem,
          keyPem: existingKeyPem,
          requiredSans: sans,
          clock: clock,
        ) ??
        generate(localName: localName, sans: sans, clock: clock);
  }

  /// Генерирует новый самоподписанный сертификат EC P-256 (prime256v1).
  static WebCertificate generate({
    required String localName,
    List<String>? sans,
    DateTime Function()? clock,
  }) {
    final hosts =
        sans ?? buildSans(localName: localName, extraHosts: const <String>[]);
    final now = (clock?.call() ?? DateTime.now()).toUtc();
    // Небольшой запас назад на случай расхождения часов у клиента.
    final notBefore = now.subtract(const Duration(minutes: 5));
    final pair = CryptoUtils.generateEcKeyPair();
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;
    final asciiName = _sanitizeHost(localName) ?? 'lansync';
    final attributes = <String, String>{
      'CN': 'LAN Sync ($asciiName)',
      'O': 'LAN Sync',
    };
    final csr = X509Utils.generateEccCsrPem(
      attributes,
      privateKey,
      publicKey,
      san: hosts,
    );
    // В basic_utils 5.8.2 расширения keyUsage/extKeyUsage формируют
    // невалидный для BoringSSL сертификат, поэтому используем только SAN
    // (как требует задача) и стандартные поля.
    final certPem = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      validDays,
      sans: hosts,
      serialNumber: _nextSerial().toString(),
      notBefore: notBefore,
    );
    final keyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
    // Ранняя проверка: BoringSSL/Dart должны принять сертификат и ключ.
    createSecurityContext(certPem, keyPem);
    return WebCertificate(
      certPem: certPem,
      keyPem: keyPem,
      regenerated: true,
      sans: List<String>.unmodifiable(hosts),
      notBefore: notBefore,
      notAfter: notBefore.add(const Duration(days: validDays)),
    );
  }

  /// Создаёт [SecurityContext] из PEM сертификата и ключа.
  static SecurityContext createSecurityContext(String certPem, String keyPem) {
    return SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certPem))
      ..usePrivateKeyBytes(utf8.encode(keyPem));
  }

  static BigInt _nextSerial() {
    var serial = BigInt.from(DateTime.now().microsecondsSinceEpoch);
    for (var i = 0; i < 4; i++) {
      serial = (serial << 8) | BigInt.from(_random.nextInt(256));
    }
    return serial.abs() + BigInt.one;
  }

  static bool _isValidKeyPair(String certPem, String keyPem) {
    try {
      CryptoUtils.ecPrivateKeyFromPem(keyPem);
      createSecurityContext(certPem, keyPem);
      return true;
    } catch (_) {
      return false;
    }
  }

  static _ParsedCertificate? _parseCertificate(String certPem) {
    try {
      final parsed = X509Utils.x509CertificateFromPem(certPem);
      final tbs = parsed.tbsCertificate;
      if (tbs == null) {
        return null;
      }
      return _ParsedCertificate(
        notBefore: tbs.validity.notBefore.toUtc(),
        notAfter: tbs.validity.notAfter.toUtc(),
        sans: tbs.extensions?.subjectAlternativNames ?? const <String>[],
      );
    } catch (_) {
      return null;
    }
  }

  /// Приводит имя хоста/адрес к ASCII-виду, пригодному для SAN dNSName.
  /// Не-ASCII имя устройства пропускается (возвращается `null`), если не
  /// удаётся получить осмысленный ASCII-вариант.
  static String? _sanitizeHost(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty) {
      return null;
    }
    if (InternetAddress.tryParse(value) != null) {
      return value;
    }
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final isLetter = rune >= 0x61 && rune <= 0x7a;
      final isDigit = rune >= 0x30 && rune <= 0x39;
      if (isLetter || isDigit || rune == 0x2d || rune == 0x2e) {
        buffer.writeCharCode(rune);
      } else if (rune == 0x20 || rune == 0x5f) {
        buffer.write('-');
      }
    }
    var host = buffer
        .toString()
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^[-.]+'), '')
        .replaceAll(RegExp(r'[-.]+$'), '');
    if (host.isEmpty ||
        host.length > 253 ||
        !host.contains(RegExp(r'[a-z0-9]'))) {
      return null;
    }
    return host;
  }
}

class _ParsedCertificate {
  const _ParsedCertificate({
    required this.notBefore,
    required this.notAfter,
    required this.sans,
  });

  final DateTime notBefore;
  final DateTime notAfter;
  final List<String> sans;
}
