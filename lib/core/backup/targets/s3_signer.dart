/// Подпись AWS Signature Version 4 (S3) на `crypto`: канонический запрос,
/// строка подписи, ключ подписи и заголовок Authorization.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Учётные данные AWS/S3.
class AwsCredentials {
  const AwsCredentials({
    required this.accessKeyId,
    required this.secretAccessKey,
    this.sessionToken,
  });

  final String accessKeyId;
  final String secretAccessKey;
  final String? sessionToken;
}

/// Результат подписи запроса SigV4.
class S3SigningResult {
  const S3SigningResult({
    required this.canonicalRequest,
    required this.stringToSign,
    required this.signature,
    required this.authorizationHeader,
    required this.headers,
    required this.canonicalUri,
    required this.canonicalQueryString,
    required this.signedHeaders,
    required this.payloadHash,
    required this.credentialScope,
    required this.amzDate,
  });

  final String canonicalRequest;
  final String stringToSign;
  final String signature;
  final String authorizationHeader;

  /// Итоговые заголовки запроса (включая host, x-amz-date,
  /// x-amz-content-sha256 и опционально x-amz-security-token).
  final Map<String, String> headers;
  final String canonicalUri;
  final String canonicalQueryString;
  final String signedHeaders;
  final String payloadHash;
  final String credentialScope;
  final String amzDate;
}

class S3Signer {
  const S3Signer({required this.region, this.service = 's3'});

  final String region;
  final String service;

  static const String algorithm = 'AWS4-HMAC-SHA256';
  static const String emptyPayloadHash =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

  /// RFC3986 percent-encoding по правилам AWS: кодируются все байты, кроме
  /// `A-Z a-z 0-9 - . _ ~`; пробел — `%20`, hex в верхнем регистре.
  static String uriEncode(String input, {bool encodeSlash = true}) {
    final buffer = StringBuffer();
    for (final byte in utf8.encode(input)) {
      final unreserved =
          (byte >= 0x41 && byte <= 0x5A) ||
          (byte >= 0x61 && byte <= 0x7A) ||
          (byte >= 0x30 && byte <= 0x39) ||
          byte == 0x2D || // -
          byte == 0x2E || // .
          byte == 0x5F || // _
          byte == 0x7E; // ~
      if (unreserved) {
        buffer.writeCharCode(byte);
      } else if (byte == 0x2F && !encodeSlash) {
        buffer.writeCharCode(byte);
      } else {
        buffer.write(
          '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}',
        );
      }
    }
    return buffer.toString();
  }

  /// Канонический URI из декодированных сегментов пути (слэши не кодируются).
  static String canonicalUriFromSegments(List<String> decodedSegments) {
    final segments = decodedSegments
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      return '/';
    }
    return '/${segments.map((segment) => uriEncode(segment)).join('/')}';
  }

  /// Каноническая строка запроса: параметры кодируются и сортируются по
  /// закодированному имени, затем по значению.
  static String canonicalQueryString(Map<String, String> query) {
    if (query.isEmpty) {
      return '';
    }
    final encoded =
        query.entries
            .map(
              (entry) => MapEntry<String, String>(
                uriEncode(entry.key),
                uriEncode(entry.value),
              ),
            )
            .toList(growable: false)
          ..sort((a, b) {
            final byKey = a.key.compareTo(b.key);
            if (byKey != 0) {
              return byKey;
            }
            return a.value.compareTo(b.value);
          });
    return encoded.map((entry) => '${entry.key}=${entry.value}').join('&');
  }

  static String sha256Hex(List<int> data) => sha256.convert(data).toString();

  static List<int> hmacSha256(List<int> key, List<int> data) =>
      Hmac(sha256, key).convert(data).bytes;

  static String formatAmzDate(DateTime nowUtc) {
    final utc = nowUtc.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }

  static List<int> deriveSigningKey({
    required String secretAccessKey,
    required String dateStamp,
    required String region,
    String service = 's3',
  }) {
    final kDate = hmacSha256(
      utf8.encode('AWS4$secretAccessKey'),
      utf8.encode(dateStamp),
    );
    final kRegion = hmacSha256(kDate, utf8.encode(region));
    final kService = hmacSha256(kRegion, utf8.encode(service));
    return hmacSha256(kService, utf8.encode('aws4_request'));
  }

  /// Подписывает запрос и возвращает заголовок Authorization и заголовки.
  ///
  /// [headers] — дополнительные подписываемые заголовки (например, `range`,
  /// `content-type`, `x-amz-meta-sha256`); `host`, `x-amz-date`,
  /// `x-amz-content-sha256` и `x-amz-security-token` добавляются автоматически.
  S3SigningResult sign({
    required String method,
    required String host,
    required String canonicalUri,
    Map<String, String> query = const <String, String>{},
    Map<String, String> headers = const <String, String>{},
    List<int> payload = const <int>[],
    required AwsCredentials credentials,
    required DateTime nowUtc,
  }) {
    final amzDate = formatAmzDate(nowUtc);
    final dateStamp = amzDate.substring(0, 8);
    final payloadHash = sha256Hex(payload);

    final merged = <String, String>{};
    headers.forEach((name, value) {
      final lower = name.trim().toLowerCase();
      if (lower.isEmpty || lower == 'authorization' || lower == 'host') {
        return;
      }
      merged[lower] = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    });
    merged['host'] = host.trim();
    merged['x-amz-date'] = amzDate;
    merged['x-amz-content-sha256'] = payloadHash;
    final sessionToken = credentials.sessionToken?.trim() ?? '';
    if (sessionToken.isNotEmpty) {
      merged['x-amz-security-token'] = sessionToken;
    }

    final names = merged.keys.toList(growable: false)..sort();
    final canonicalHeaders = StringBuffer();
    for (final name in names) {
      canonicalHeaders.write('$name:${merged[name]}\n');
    }
    final signedHeaders = names.join(';');
    final canonicalQuery = canonicalQueryString(query);
    final canonicalRequest =
        '$method\n$canonicalUri\n$canonicalQuery\n'
        '$canonicalHeaders\n$signedHeaders\n$payloadHash';

    final credentialScope = '$dateStamp/$region/$service/aws4_request';
    final stringToSign =
        '$algorithm\n$amzDate\n$credentialScope\n'
        '${sha256Hex(utf8.encode(canonicalRequest))}';

    final signingKey = deriveSigningKey(
      secretAccessKey: credentials.secretAccessKey,
      dateStamp: dateStamp,
      region: region,
      service: service,
    );
    final signature = hmacSha256(
      signingKey,
      utf8.encode(stringToSign),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

    final authorization =
        '$algorithm Credential=${credentials.accessKeyId}/$credentialScope,'
        'SignedHeaders=$signedHeaders,Signature=$signature';

    final resultHeaders = <String, String>{
      for (final name in names) name: merged[name]!,
    };
    return S3SigningResult(
      canonicalRequest: canonicalRequest,
      stringToSign: stringToSign,
      signature: signature,
      authorizationHeader: authorization,
      headers: resultHeaders,
      canonicalUri: canonicalUri,
      canonicalQueryString: canonicalQuery,
      signedHeaders: signedHeaders,
      payloadHash: payloadHash,
      credentialScope: credentialScope,
      amzDate: amzDate,
    );
  }
}
