/// HTTP-действие `webhook` для Rules Engine 3.0.
///
/// Клиент выполняет один HTTPS-запрос (POST/PUT) с JSON-телом к домену из
/// разрешённого списка origin. Защита от SSRF/DNS rebinding:
///  * URL повторно валидируется вместе с allowlist перед каждой отправкой;
///  * домен не может быть IP-литералом, localhost или `.local`;
///  * все resolved-адреса проверяются на приватные/служебные диапазоны;
///  * TCP/TLS-соединение идёт к уже проверенному IP (без повторного DNS),
///    а сертификат и SNI проверяются для исходного hostname;
///  * редиректы и прокси запрещены, заголовки проходят строгую валидацию;
///  * ответ читается не более [RuleWebhookClient.maxResponseBytes] байт.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'rules_engine.dart';

/// Ответ HTTP-транспорта webhook.
class RuleWebhookHttpResponse {
  const RuleWebhookHttpResponse({
    required this.statusCode,
    this.body = const <int>[],
  });

  final int statusCode;
  final List<int> body;
}

/// Транспорт одного HTTPS-запроса к заранее проверенному IP-адресу.
///
/// Абстракция позволяет тестировать логику клиента без сети; штатная
/// реализация — [HttpClientRuleWebhookTransport].
abstract class RuleWebhookTransport {
  Future<RuleWebhookHttpResponse> send({
    required Uri url,
    required InternetAddress address,
    required String method,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
    required int maxResponseBytes,
  });
}

const Map<String, String> _requiredWebhookHeaders = <String, String>{
  'Content-Type': 'application/json; charset=utf-8',
  'User-Agent': 'LanSync-Rules/1.0',
};

const Set<String> _forbiddenWebhookHeaderNames = <String>{
  'host',
  'cookie',
  'authorization',
  'set-cookie',
  'proxy-authorization',
};

final RegExp _webhookHeaderNamePattern = RegExp(
  r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$",
);
final RegExp _webhookHeaderForbiddenValueChars = RegExp(
  r'[\x00-\x08\x0A-\x1F\x7F\u2028\u2029]',
);

/// Проверяет заголовки HTTP-запроса webhook.
///
/// Запрещает некорректные имена/значения (включая CR/LF и другие
/// управляющие символы), служебные заголовки (`Host`, `Cookie`,
/// `Authorization`, `Set-Cookie`, `Proxy-*`) и переопределение обязательных
/// `Content-Type`/`User-Agent`. Возвращает текст ошибки или `null`.
String? validateRuleWebhookHeaders(Map<String, String> headers) {
  for (final entry in headers.entries) {
    final name = entry.key;
    final value = entry.value;
    if (!_webhookHeaderNamePattern.hasMatch(name)) {
      return 'Некорректное имя HTTP-заголовка';
    }
    if (_webhookHeaderForbiddenValueChars.hasMatch(value)) {
      return 'Некорректное значение HTTP-заголовка';
    }
    final lower = name.toLowerCase();
    if (_forbiddenWebhookHeaderNames.contains(lower) ||
        lower.startsWith('proxy-')) {
      return 'Запрещённый HTTP-заголовок';
    }
    if (lower == 'content-type' &&
        value != _requiredWebhookHeaders['Content-Type']) {
      return 'Заголовок Content-Type нельзя переопределить';
    }
    if (lower == 'user-agent' &&
        value != _requiredWebhookHeaders['User-Agent']) {
      return 'Заголовок User-Agent нельзя переопределить';
    }
  }
  return null;
}

/// Возвращает итоговые заголовки запроса webhook: переданные безопасные
/// заголовки плюс обязательные `Content-Type` и `User-Agent`.
///
/// Бросает [ArgumentError], если заголовки не прошли
/// [validateRuleWebhookHeaders].
Map<String, String> resolveRuleWebhookHeaders(Map<String, String> headers) {
  final error = validateRuleWebhookHeaders(headers);
  if (error != null) {
    throw ArgumentError(error);
  }
  final result = <String, String>{..._requiredWebhookHeaders};
  for (final entry in headers.entries) {
    final lower = entry.key.toLowerCase();
    if (lower == 'content-type' || lower == 'user-agent') {
      // Совпадение с обязательным значением уже проверено выше.
      continue;
    }
    result[entry.key] = entry.value;
  }
  return result;
}

/// Штатный транспорт на `dart:io` [HttpClient] с pinning проверенного IP.
class HttpClientRuleWebhookTransport implements RuleWebhookTransport {
  HttpClientRuleWebhookTransport({
    HttpClient Function()? clientFactory,
    this.maxConnectionsPerHost = 2,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;
  final int maxConnectionsPerHost;

  @override
  Future<RuleWebhookHttpResponse> send({
    required Uri url,
    required InternetAddress address,
    required String method,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
    required int maxResponseBytes,
  }) async {
    final effectiveHeaders = resolveRuleWebhookHeaders(headers);
    final client = _clientFactory();
    try {
      client.findProxy = (_) => 'DIRECT';
      client.badCertificateCallback = (_, _, _) => false;
      client.connectionTimeout = timeout;
      client.idleTimeout = timeout;
      client.maxConnectionsPerHost = maxConnectionsPerHost;
      client.autoUncompress = false;
      client.connectionFactory =
          (Uri uri, String? proxyHost, int? proxyPort) async {
            if (proxyHost != null || proxyPort != null) {
              throw const SocketException(
                'Proxy connections are disabled for rule webhooks',
              );
            }
            final port = url.hasPort ? url.port : 443;
            Socket? raw;
            try {
              // Подключаемся строго к уже проверенному IP, без повторного DNS.
              raw = await Socket.connect(address, port, timeout: timeout);
              // TLS-рукопожатие с SNI и проверкой сертификата по hostname.
              // onBadCertificate не задаём: невалидный сертификат отклоняется.
              final secure = await SecureSocket.secure(
                raw,
                host: url.host,
              ).timeout(timeout);
              return ConnectionTask.fromSocket<Socket>(
                Future<Socket>.value(secure),
                () => secure.destroy(),
              );
            } catch (_) {
              raw?.destroy();
              rethrow;
            }
          };

      final request = await client.openUrl(method, url).timeout(timeout);
      request
        ..followRedirects = false
        ..maxRedirects = 0
        ..persistentConnection = false;
      for (final entry in effectiveHeaders.entries) {
        request.headers.set(entry.key, entry.value);
      }
      request.contentLength = body.length;
      if (body.isNotEmpty) {
        request.add(body);
      }
      final response = await request.close().timeout(timeout);
      final bytes = await readBoundedWebhookResponseBody(
        response,
        maxResponseBytes,
        timeout: timeout,
      );
      return RuleWebhookHttpResponse(
        statusCode: response.statusCode,
        body: bytes,
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Читает из [stream] не более [maxBytes] байт и отменяет подписку, как только
/// лимит достигнут (остаток ответа не читается).
///
/// Если задан [timeout], по его истечении подписка отменяется, таймер
/// освобождается, а future завершается [TimeoutException].
Future<List<int>> readBoundedWebhookResponseBody(
  Stream<List<int>> stream,
  int maxBytes, {
  Duration? timeout,
}) {
  final limit = maxBytes < 0 ? 0 : maxBytes;
  final builder = BytesBuilder(copy: false);
  final completer = Completer<void>();
  StreamSubscription<List<int>>? subscription;
  Timer? timer;
  var finished = false;

  void finish([Object? error, StackTrace? stackTrace]) {
    if (finished) {
      return;
    }
    finished = true;
    timer?.cancel();
    timer = null;
    final sub = subscription;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (completer.isCompleted) {
      return;
    }
    if (error != null) {
      completer.completeError(error, stackTrace ?? StackTrace.current);
    } else {
      completer.complete();
    }
  }

  subscription = stream.listen(
    (chunk) {
      if (finished) {
        return;
      }
      final remaining = limit - builder.length;
      if (remaining <= 0) {
        finish();
        return;
      }
      if (chunk.length <= remaining) {
        builder.add(chunk);
        if (builder.length >= limit) {
          finish();
        }
      } else {
        builder.add(chunk.sublist(0, remaining));
        finish();
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      finish(error, stackTrace);
    },
    onDone: finish,
    cancelOnError: true,
  );
  if (finished) {
    unawaited(subscription.cancel());
  } else if (timeout != null) {
    timer = Timer(timeout, () {
      finish(
        TimeoutException(
          'Превышено время ожидания чтения ответа webhook',
          timeout,
        ),
      );
    });
  }
  return completer.future.then((_) => builder.takeBytes());
}

bool _allZero(List<int> bytes, int start, int end) {
  for (var i = start; i < end; i++) {
    if (bytes[i] != 0) {
      return false;
    }
  }
  return true;
}

bool _isForbiddenIPv4(List<int> bytes) {
  final a = bytes[0];
  final b = bytes[1];
  final c = bytes[2];
  if (a == 0) {
    return true; // 0.0.0.0/8 (включая unspecified)
  }
  if (a == 10) {
    return true; // 10.0.0.0/8
  }
  if (a == 100 && b >= 64 && b <= 127) {
    return true; // 100.64.0.0/10 CGNAT
  }
  if (a == 127) {
    return true; // loopback
  }
  if (a == 169 && b == 254) {
    return true; // link-local
  }
  if (a == 172 && b >= 16 && b <= 31) {
    return true; // 172.16.0.0/12
  }
  if (a == 192 && b == 0 && c == 0) {
    return true; // 192.0.0.0/24 IETF protocol assignments
  }
  if (a == 192 && b == 0 && c == 2) {
    return true; // TEST-NET-1
  }
  if (a == 192 && b == 88 && c == 99) {
    return true; // 6to4 relay anycast
  }
  if (a == 192 && b == 168) {
    return true; // 192.168.0.0/16
  }
  if (a == 198 && (b == 18 || b == 19)) {
    return true; // 198.18.0.0/15 benchmarking
  }
  if (a == 198 && b == 51 && c == 100) {
    return true; // TEST-NET-2
  }
  if (a == 203 && b == 0 && c == 113) {
    return true; // TEST-NET-3
  }
  if (a >= 224) {
    return true; // multicast 224.0.0.0/4 + reserved 240.0.0.0/4
  }
  return false;
}

bool _isForbiddenIPv6(List<int> bytes) {
  // :: (unspecified) и ::1 (loopback).
  if (_allZero(bytes, 0, 16)) {
    return true;
  }
  if (_allZero(bytes, 0, 15) && bytes[15] == 1) {
    return true;
  }
  // IPv4-mapped ::ffff:0:0/96 и IPv4-compatible ::/96 — запрещаем целиком.
  if (_allZero(bytes, 0, 10) &&
      ((bytes[10] == 0xff && bytes[11] == 0xff) ||
          (bytes[10] == 0 && bytes[11] == 0))) {
    return true;
  }
  // IPv4-translated ::ffff:0:0:0/96 (bytes 8–9 = ff ff, 10–11 = 00 00):
  // проверяем встроенный IPv4 по тем же правилам (частные запрещены,
  // публичные встроенные адреса допустимы).
  if (_allZero(bytes, 0, 8) &&
      bytes[8] == 0xff &&
      bytes[9] == 0xff &&
      bytes[10] == 0 &&
      bytes[11] == 0) {
    return _isForbiddenIPv4(bytes.sublist(12));
  }
  // NAT64 64:ff9b::/96 и локальный 64:ff9b:1::/48.
  if (bytes[0] == 0x00 &&
      bytes[1] == 0x64 &&
      bytes[2] == 0xff &&
      bytes[3] == 0x9b) {
    return true;
  }
  // 6to4 2002::/16.
  if (bytes[0] == 0x20 && bytes[1] == 0x02) {
    return true;
  }
  // Teredo 2001:0000::/32.
  if (bytes[0] == 0x20 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x00) {
    return true;
  }
  // Бенчмаркинг 2001:2::/48.
  if (bytes[0] == 0x20 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x02 &&
      bytes[4] == 0x00 &&
      bytes[5] == 0x00) {
    return true;
  }
  // Discard-only 100::/64.
  if (bytes[0] == 0x01 && bytes[1] == 0x00 && _allZero(bytes, 2, 8)) {
    return true;
  }
  // ORCHID 2001:10::/28.
  if (bytes[0] == 0x20 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x00 &&
      (bytes[3] & 0xf0) == 0x10) {
    return true;
  }
  // Документация 2001:db8::/32.
  if (bytes[0] == 0x20 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x0d &&
      bytes[3] == 0xb8) {
    return true;
  }
  // ULA fc00::/7.
  if ((bytes[0] & 0xfe) == 0xfc) {
    return true;
  }
  // Link-local fe80::/10 и устаревший site-local fec0::/10.
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true;
  }
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0) {
    return true;
  }
  // Multicast ff00::/8.
  if (bytes[0] == 0xff) {
    return true;
  }
  return false;
}

/// Возвращает `true`, если IP-адрес приватный, loopback, link-local,
/// multicast, unspecified, CGNAT, ULA, IPv4-mapped/translated/compatible,
/// 6to4/Teredo/NAT64, benchmarking/documentation/ORCHID/discard или иной
/// служебный.
bool isForbiddenWebhookAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return _isForbiddenIPv4(bytes);
  }
  if (bytes.length == 16) {
    return _isForbiddenIPv6(bytes);
  }
  return true;
}

/// Проверяет все resolved-адреса webhook. Любой запрещённый адрес (или пустой
/// список) — ошибка; возвращает `null`, если все адреса допустимы.
String? validateWebhookAddresses(List<InternetAddress> addresses) {
  if (addresses.isEmpty) {
    return 'Домен webhook не вернул IP-адресов';
  }
  for (final address in addresses) {
    if (isForbiddenWebhookAddress(address)) {
      return 'Домен webhook указывает на недопустимый (приватный или служебный) IP-адрес';
    }
  }
  return null;
}

/// Результат отправки webhook.
class RuleWebhookResult {
  const RuleWebhookResult({
    required this.ok,
    this.statusCode,
    this.error,
    this.host = '',
    this.at,
  });

  final bool ok;
  final int? statusCode;

  /// Краткая ошибка на русском (без URL query, тела запроса и ответа).
  final String? error;

  /// Нормализованный host без пути/порта/query (для истории).
  final String host;

  /// Время завершения попытки (UTC) по часам клиента.
  final DateTime? at;

  /// Сообщение для истории срабатываний: «HTTP 204 · host» при успехе или
  /// краткая ошибка (без query/секретов/ответа).
  String get historyMessage {
    final code = statusCode;
    if (ok) {
      return code == null
          ? 'HTTP-запрос выполнен · $host'
          : 'HTTP $code · $host';
    }
    final message = (error ?? '').trim();
    return message.isEmpty ? 'Ошибка HTTP-запроса' : message;
  }
}

typedef RuleWebhookHostResolver = Future<List<InternetAddress>> Function(
  String host,
);

/// Клиент действия `webhook`.
class RuleWebhookClient {
  RuleWebhookClient({
    RulesEngine? engine,
    RuleWebhookTransport? transport,
    HttpClient Function()? clientFactory,
    RuleWebhookHostResolver? resolveHost,
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? clock,
    this.maxResponseBytes = 4096,
    this.maxRequestBytes = 16 * 1024,
  }) : _engine = engine,
       _transport =
           transport ??
           HttpClientRuleWebhookTransport(clientFactory: clientFactory),
       _resolveHost = resolveHost ?? ((host) => InternetAddress.lookup(host)),
       _clock = clock ?? DateTime.now;

  final RulesEngine? _engine;
  final RuleWebhookTransport _transport;
  final RuleWebhookHostResolver _resolveHost;
  final DateTime Function() _clock;

  final Duration timeout;
  final int maxResponseBytes;
  final int maxRequestBytes;

  /// Отправляет webhook для [rule] по событию [trigger] в момент [at].
  ///
  /// [allowlist] можно передать явно; иначе список загружается из KV через
  /// [RulesEngine.loadWebhookAllowlist] (обязателен `engine` в конструкторе).
  /// Сетевые исключения перехватываются и возвращаются как [RuleWebhookResult]
  /// с `ok: false`; метод не бросает исключений наружу.
  Future<RuleWebhookResult> send({
    required AutomationRule rule,
    required String trigger,
    required DateTime at,
    String? eventText,
    List<String>? allowlist,
  }) async {
    final resultAt = _clock().toUtc();
    final rawHost = _extractHost(rule.webhookUrl);
    RuleWebhookResult fail(String message, {int? statusCode}) {
      return RuleWebhookResult(
        ok: false,
        statusCode: statusCode,
        error: message,
        host: rawHost,
        at: resultAt,
      );
    }

    final methodError = validateWebhookMethod(rule.webhookMethod);
    if (methodError != null) {
      return fail(methodError);
    }
    final method = normalizeWebhookMethod(rule.webhookMethod);

    List<String> effectiveAllowlist;
    if (allowlist != null) {
      effectiveAllowlist = allowlist;
    } else {
      final engine = _engine;
      if (engine == null) {
        return fail('Список разрешённых адресов webhook недоступен');
      }
      try {
        effectiveAllowlist = await engine.loadWebhookAllowlist();
      } catch (_) {
        return fail('Не удалось загрузить список разрешённых адресов webhook');
      }
    }

    final validation = validateWebhookUrl(
      rule.webhookUrl,
      allowlist: effectiveAllowlist,
    );
    if (!validation.valid) {
      return fail(validation.error ?? 'Некорректный URL webhook');
    }
    final normalizedUrl = validation.normalizedUrl!;
    final host = validation.host!;
    final url = Uri.parse(normalizedUrl);
    RuleWebhookResult failHost(String message, {int? statusCode}) {
      return RuleWebhookResult(
        ok: false,
        statusCode: statusCode,
        error: message,
        host: host,
        at: resultAt,
      );
    }

    List<InternetAddress> addresses;
    try {
      addresses = await _resolveHost(host).timeout(timeout);
    } on TimeoutException {
      return failHost('Превышено время ожидания проверки домена webhook');
    } catch (_) {
      return failHost('Не удалось разрешить домен webhook');
    }
    final addressError = validateWebhookAddresses(addresses);
    if (addressError != null) {
      return failHost(addressError);
    }
    final address = addresses.firstWhere(
      (item) => item.type == InternetAddressType.IPv4,
      orElse: () => addresses.first,
    );

    final payload = <String, dynamic>{
      'ruleId': _truncateRunes(rule.id, 128),
      'ruleName': _truncateRunes(rule.name, 200),
      'trigger': _truncateRunes(trigger, 64),
      'at': at.toUtc().toIso8601String(),
      'message': _buildMessage(rule, trigger, eventText),
    };
    final List<int> bodyBytes;
    try {
      bodyBytes = utf8.encode(jsonEncode(payload));
    } catch (_) {
      return failHost('Не удалось сформировать тело HTTP-запроса');
    }
    if (bodyBytes.length > maxRequestBytes) {
      return failHost('Размер HTTP-запроса превышает допустимый лимит');
    }
    const headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'User-Agent': 'LanSync-Rules/1.0',
    };

    RuleWebhookHttpResponse response;
    try {
      response = await _transport
          .send(
            url: url,
            address: address,
            method: method,
            headers: headers,
            body: bodyBytes,
            timeout: timeout,
            maxResponseBytes: maxResponseBytes,
          )
          .timeout(timeout);
    } on TimeoutException {
      return failHost('Превышено время ожидания HTTP-запроса');
    } on TlsException {
      return failHost('Ошибка TLS-соединения с сервером webhook');
    } on SocketException {
      return failHost('Не удалось подключиться к серверу webhook');
    } on HttpException {
      return failHost('Ошибка HTTP-протокола при обращении к webhook');
    } catch (_) {
      return failHost('Ошибка HTTP-запроса');
    }

    final code = response.statusCode;
    if (code >= 200 && code < 300) {
      return RuleWebhookResult(
        ok: true,
        statusCode: code,
        host: host,
        at: resultAt,
      );
    }
    if (code >= 300 && code < 400) {
      return failHost(
        'HTTP-перенаправление запрещено (код $code)',
        statusCode: code,
      );
    }
    return failHost('Сервер вернул ошибку HTTP $code', statusCode: code);
  }

  String _extractHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return '';
    }
    return uri.host.toLowerCase();
  }

  String _buildMessage(AutomationRule rule, String trigger, String? eventText) {
    final custom = rule.message.trim();
    if (custom.isNotEmpty) {
      return _truncateRunes(custom, 1000);
    }
    // Для chatEvent не подставляем eventText: содержимое чата/имена вложений
    // могут быть чувствительными. Используется только message правила или
    // стандартный текст события.
    final extra = rule.type == AutomationRuleType.chatEvent
        ? ''
        : (eventText ?? '').trim();
    if (extra.isNotEmpty) {
      return _truncateRunes(extra, 1000);
    }
    final defaultMessage = switch (trigger) {
      'deviceConnected' => 'Подключено новое устройство',
      'networkChanged' => 'Сеть изменилась',
      'syncCompleted' => 'Синхронизация завершена',
      'cron' => 'Сработало cron-расписание',
      'chatEvent' => 'Событие LAN-чата',
      'charging' => 'Изменилось состояние зарядки',
      'geofence' => 'Событие геозоны',
      'timeReached' => 'Наступило заданное время',
      _ => 'Правило автоматизации сработало',
    };
    return _truncateRunes(defaultMessage, 1000);
  }

  String _truncateRunes(String value, int maxRunes) {
    final runes = value.runes;
    if (runes.length <= maxRunes) {
      return value;
    }
    return String.fromCharCodes(runes.take(maxRunes));
  }
}
