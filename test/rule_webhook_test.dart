import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/rules/rule_webhook_client.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/automation_rules_section.dart';

import 'helpers/test_services.dart';

class _SentWebhook {
  const _SentWebhook({
    required this.url,
    required this.address,
    required this.method,
    required this.headers,
    required this.body,
    required this.timeout,
    required this.maxResponseBytes,
  });

  final Uri url;
  final InternetAddress address;
  final String method;
  final Map<String, String> headers;
  final List<int> body;
  final Duration timeout;
  final int maxResponseBytes;

  Map<String, dynamic> get json =>
      jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
}

class _FakeWebhookTransport implements RuleWebhookTransport {
  _FakeWebhookTransport([this.handler]);

  final Future<RuleWebhookHttpResponse> Function(_SentWebhook call)? handler;
  final List<_SentWebhook> sent = <_SentWebhook>[];

  @override
  Future<RuleWebhookHttpResponse> send({
    required Uri url,
    required InternetAddress address,
    required String method,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
    required int maxResponseBytes,
  }) {
    final call = _SentWebhook(
      url: url,
      address: address,
      method: method,
      headers: Map<String, String>.of(headers),
      body: List<int>.of(body),
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
    );
    sent.add(call);
    final current = handler;
    if (current != null) {
      return current(call);
    }
    return Future<RuleWebhookHttpResponse>.value(
      const RuleWebhookHttpResponse(statusCode: 204),
    );
  }
}

class _FlakyAllowlistEngine extends RulesEngine {
  _FlakyAllowlistEngine({
    required super.db,
    required List<String> initialOrigins,
  }) : _origins = List<String>.of(initialOrigins);

  List<String> _origins;
  bool failLoads = true;
  int loadCalls = 0;
  int saveCalls = 0;
  final List<List<String>> savedPayloads = <List<String>>[];

  @override
  Future<List<String>> loadWebhookAllowlist() async {
    loadCalls++;
    if (failLoads) {
      throw StateError('KV unavailable');
    }
    return List<String>.unmodifiable(_origins);
  }

  @override
  Future<void> saveWebhookAllowlist(List<String> origins) async {
    saveCalls++;
    savedPayloads.add(List<String>.of(origins));
    _origins = List<String>.of(origins);
  }
}

class _RecordingHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = '$value';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse implements HttpClientResponse {
  const _FakeHttpClientResponse(this.statusCode, this._body);

  @override
  final int statusCode;
  final List<int> _body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_body).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.response);

  final _FakeHttpClientResponse response;
  final _RecordingHttpHeaders _headers = _RecordingHttpHeaders();
  final List<int> body = <int>[];
  String sentMethod = '';
  Uri sentUrl = Uri();

  _RecordingHttpHeaders get recordedHeaders => _headers;

  @override
  HttpHeaders get headers => _headers;

  @override
  void add(List<int> data) {
    body.addAll(data);
  }

  @override
  Future<HttpClientResponse> close() async => response;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isSetter) {
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.request);

  final _FakeHttpClientRequest request;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    request.sentMethod = method;
    request.sentUrl = url;
    return request;
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isSetter) {
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}

AutomationRule _webhookRule({
  String id = 'r1',
  String name = 'Webhook rule',
  AutomationRuleType type = AutomationRuleType.syncCompleted,
  AutomationRuleAction action = AutomationRuleAction.webhook,
  String webhookUrl = 'https://hooks.example.com/notify',
  String webhookMethod = 'POST',
  String message = '',
}) {
  return AutomationRule(
    id: id,
    name: name,
    type: type,
    action: action,
    webhookUrl: webhookUrl,
    webhookMethod: webhookMethod,
    message: message,
  );
}

Future<List<InternetAddress>> _resolvePublic(String host) async =>
    <InternetAddress>[InternetAddress('93.184.216.34')];

const List<String> _hooksAllowlist = <String>['https://hooks.example.com'];

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('webhook URL и allowlist', () {
    test(
      'validateWebhookUrl: схема, userinfo, query, fragment, порт, IP, длина',
      () {
        WebhookUrlValidation check(String url, {List<String>? allowlist}) {
          return validateWebhookUrl(
            url,
            allowlist: allowlist ?? _hooksAllowlist,
          );
        }

        expect(check('').valid, isFalse);
        expect(check('   ').valid, isFalse);
        expect(check('http://hooks.example.com/x').valid, isFalse);
        expect(check('http://hooks.example.com/x').error, contains('https'));
        expect(check('https://user:pass@hooks.example.com/x').valid, isFalse);
        expect(check('https://@hooks.example.com/x').valid, isFalse);
        expect(check('https://hooks.example.com/x?token=1').valid, isFalse);
        expect(check('https://hooks.example.com/x?').valid, isFalse);
        expect(check('https://hooks.example.com/x#frag').valid, isFalse);
        expect(check('https://hooks.example.com#frag').valid, isFalse);
        expect(check('https://hooks.example.com:8443/x').valid, isFalse);
        expect(check('https://hooks.example.com:443/x').valid, isTrue);
        expect(check('https://hooks.example.com\\@evil.com/x').valid, isFalse);
        expect(check('https://hooks.example.com/a b').valid, isFalse);
        expect(check('https://127.0.0.1/x').valid, isFalse);
        expect(check('https://93.184.216.34/x').valid, isFalse);
        expect(check('https://[::1]/x').valid, isFalse);
        expect(check('https://localhost/x').valid, isFalse);
        expect(check('https://printer.local/x').valid, isFalse);
        expect(check('https://hooks.example.com./x').valid, isFalse);
        expect(check('https://пример.рф/x').valid, isFalse);
        expect(
          check('https://hooks.example.com/${'a' * (maxWebhookUrlLength + 10)}')
              .valid,
          isFalse,
        );
        expect(
          validateWebhookUrl(
            'https://hooks.example.com/x',
            allowlist: const <String>[],
          ).valid,
          isFalse,
        );
        expect(check('https://sub.hooks.example.com/x').valid, isFalse);
        expect(check('https://hooks.example.com.evil.org/x').valid, isFalse);
        expect(check('https://other.example.com/x').valid, isFalse);
        expect(check('https://hooks.example.com:443').valid, isTrue);

        final upper = check('https://HOOKS.Example.COM:443/Path');
        expect(upper.valid, isTrue);
        expect(upper.normalizedUrl, 'https://hooks.example.com/Path');
        expect(upper.origin, 'https://hooks.example.com');
        expect(upper.host, 'hooks.example.com');

        final noPath = check('https://hooks.example.com');
        expect(noPath.valid, isTrue);
        expect(noPath.normalizedUrl, 'https://hooks.example.com/');

        final exact = check(
          'https://other.example.com/x',
          allowlist: const <String>['https://OTHER.example.com:443/'],
        );
        expect(exact.valid, isTrue);
        expect(exact.origin, 'https://other.example.com');
      },
    );

    test('normalizeWebhookOrigin и isWebhookOriginAllowed', () {
      expect(
        RulesEngine.normalizeWebhookOrigin('https://Hooks.Example.com:443/'),
        'https://hooks.example.com',
      );
      expect(
        RulesEngine.normalizeWebhookOrigin(
          Uri.parse('https://hooks.example.com'),
        ),
        'https://hooks.example.com',
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://hooks.example.com/path'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://hooks.example.com?x=1'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://hooks.example.com#x'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://user@hooks.example.com'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('http://hooks.example.com'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://*.example.com'),
        isNull,
      );
      expect(
        RulesEngine.normalizeWebhookOrigin('https://hooks.example.com:8443'),
        isNull,
      );
      expect(RulesEngine.normalizeWebhookOrigin('https://127.0.0.1'), isNull);
      expect(RulesEngine.normalizeWebhookOrigin('https://localhost'), isNull);
      expect(
        RulesEngine.normalizeWebhookOrigin('https://printer.local'),
        isNull,
      );
      expect(RulesEngine.normalizeWebhookOrigin('https://пример.рф'), isNull);
      expect(RulesEngine.normalizeWebhookOrigin(123), isNull);

      expect(
        RulesEngine.isWebhookOriginAllowed(
          'https://hooks.example.com/a/b',
          _hooksAllowlist,
        ),
        isTrue,
      );
      expect(
        RulesEngine.isWebhookOriginAllowed(
          'https://hooks.example.com:443/a',
          const <String>['https://HOOKS.example.com'],
        ),
        isTrue,
      );
      expect(
        RulesEngine.isWebhookOriginAllowed(
          'http://hooks.example.com/a',
          _hooksAllowlist,
        ),
        isFalse,
      );
      expect(
        RulesEngine.isWebhookOriginAllowed(
          'https://hooks.example.com:8443/a',
          _hooksAllowlist,
        ),
        isFalse,
      );
      expect(
        RulesEngine.isWebhookOriginAllowed(
          'https://sub.hooks.example.com/a',
          _hooksAllowlist,
        ),
        isFalse,
      );
      expect(
        RulesEngine.isWebhookOriginAllowed(
          'https://@hooks.example.com/a',
          _hooksAllowlist,
        ),
        isFalse,
      );
    });

    test(
      'allowlist: load/save/normalize/remove, битый JSON, ключ не переносимый',
      () async {
        expect(
          automationWebhookAllowlistKey,
          'automation_webhook_allowlist_v1',
        );
        expect(
          SettingsBackupService.portableKvKeys,
          isNot(contains(automationWebhookAllowlistKey)),
        );
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final engine = RulesEngine(db: db);
          expect(await engine.loadWebhookAllowlist(), isEmpty);
          await engine.saveWebhookAllowlist(<String>[
            'https://Hooks.Example.com:443/',
            'https://hooks.example.com',
            'http://insecure.example.com',
            'https://127.0.0.1',
            'https://other.example.com/path',
          ]);
          expect(await engine.loadWebhookAllowlist(), <String>[
            'https://hooks.example.com',
          ]);
          expect(
            await db.getKv(automationWebhookAllowlistKey),
            '["https://hooks.example.com"]',
          );

          await engine.saveWebhookAllowlist(<String>[
            'https://a.example.com',
            'https://b.example.com',
          ]);
          expect(await engine.loadWebhookAllowlist(), <String>[
            'https://a.example.com',
            'https://b.example.com',
          ]);
          await engine.saveWebhookAllowlist(<String>['https://b.example.com']);
          expect(await engine.loadWebhookAllowlist(), <String>[
            'https://b.example.com',
          ]);
          await engine.saveWebhookAllowlist(<String>[]);
          expect(await engine.loadWebhookAllowlist(), isEmpty);

          await db.setKv(automationWebhookAllowlistKey, '{broken');
          expect(await engine.loadWebhookAllowlist(), isEmpty);
          await db.setKv(automationWebhookAllowlistKey, 'not a json list');
          expect(await engine.loadWebhookAllowlist(), isEmpty);
        } finally {
          await db.close();
        }
      },
    );
  });

  group('webhook SSRF-защита', () {
    test('isForbiddenWebhookAddress / validateWebhookAddresses', () {
      InternetAddress ip(String value) => InternetAddress(value);
      for (final raw in <String>[
        '0.0.0.0',
        '0.1.2.3',
        '10.0.0.1',
        '100.64.0.1',
        '100.127.255.255',
        '127.0.0.1',
        '169.254.1.1',
        '172.16.0.1',
        '172.31.255.255',
        '192.168.1.1',
        '192.0.2.1',
        '198.18.0.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '240.0.0.1',
        '255.255.255.255',
        '::',
        '::1',
        'fc00::1',
        'fd12:3456::1',
        'fe80::1',
        'ff02::1',
        '::ffff:127.0.0.1',
        '::ffff:10.0.0.1',
        '::ffff:192.168.1.1',
        '::ffff:0:7f00:1',
        '::ffff:0:a00:1',
        '2001:2::1',
        '2001:2:0:ffff::1',
        '100::1',
        '2001:10::1',
        '2001:1f:ffff::1',
        '2001:db8::1',
        '64:ff9b::7f00:1',
      ]) {
        expect(isForbiddenWebhookAddress(ip(raw)), isTrue, reason: raw);
      }
      for (final raw in <String>[
        '93.184.216.34',
        '1.1.1.1',
        '8.8.8.8',
        '172.32.0.1',
        '100.128.0.1',
        '2606:4700:4700::1111',
        '2001:4860:4860::8888',
        '::ffff:0:5db8:d822',
      ]) {
        expect(isForbiddenWebhookAddress(ip(raw)), isFalse, reason: raw);
      }
      expect(validateWebhookAddresses(const <InternetAddress>[]), isNotNull);
      expect(
        validateWebhookAddresses(<InternetAddress>[ip('93.184.216.34')]),
        isNull,
      );
      expect(
        validateWebhookAddresses(<InternetAddress>[
          ip('93.184.216.34'),
          ip('10.0.0.1'),
        ]),
        isNotNull,
      );
    });

    test(
      'клиент отклоняет приватные, смешанные адреса и ошибки DNS до сокета',
      () async {
        final transport = _FakeWebhookTransport();
        const allow = _hooksAllowlist;
        final rule = _webhookRule();
        final at = DateTime.utc(2026, 12, 26);

        for (final raw in <String>[
          '127.0.0.1',
          '10.0.0.1',
          '192.168.1.5',
          '169.254.0.1',
          '100.64.1.1',
          '::1',
          'fc00::1',
          'fe80::1',
          '::ffff:0:7f00:1',
          '2001:2::1',
          '100::1',
          '2001:10::1',
        ]) {
          final client = RuleWebhookClient(
            transport: transport,
            resolveHost: (_) async => <InternetAddress>[InternetAddress(raw)],
          );
          final result = await client.send(
            rule: rule,
            trigger: 'syncCompleted',
            at: at,
            allowlist: allow,
          );
          expect(result.ok, isFalse, reason: raw);
          expect(result.error, contains('IP'));
        }

        final mixed = RuleWebhookClient(
          transport: transport,
          resolveHost: (_) async => <InternetAddress>[
            InternetAddress('93.184.216.34'),
            InternetAddress('10.0.0.1'),
          ],
        );
        final mixedResult = await mixed.send(
          rule: rule,
          trigger: 'syncCompleted',
          at: at,
          allowlist: allow,
        );
        expect(mixedResult.ok, isFalse);
        expect(mixedResult.error, contains('IP'));

        final dnsFail = RuleWebhookClient(
          transport: transport,
          resolveHost: (_) async => throw const SocketException('secret dns'),
        );
        final dnsResult = await dnsFail.send(
          rule: rule,
          trigger: 'syncCompleted',
          at: at,
          allowlist: allow,
        );
        expect(dnsResult.ok, isFalse);
        expect(dnsResult.error, contains('разрешить'));
        expect(dnsResult.error, isNot(contains('secret dns')));

        final emptyDns = RuleWebhookClient(
          transport: transport,
          resolveHost: (_) async => const <InternetAddress>[],
        );
        final emptyResult = await emptyDns.send(
          rule: rule,
          trigger: 'syncCompleted',
          at: at,
          allowlist: allow,
        );
        expect(emptyResult.ok, isFalse);
        expect(emptyResult.error, contains('IP-адресов'));

        expect(transport.sent, isEmpty);
      },
    );

    test(
      'клиент: успешный POST/PUT, тело, заголовки, allowlist из KV',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final engine = RulesEngine(db: db);
          await engine.saveWebhookAllowlist(_hooksAllowlist);
          final transport = _FakeWebhookTransport(
            (_) async => const RuleWebhookHttpResponse(statusCode: 204),
          );
          final fixedNow = DateTime.utc(2026, 12, 26, 12, 0, 5);
          final client = RuleWebhookClient(
            engine: engine,
            transport: transport,
            resolveHost: _resolvePublic,
            clock: () => fixedNow,
          );
          final rule = _webhookRule(
            id: 'r-1',
            name: 'Hook',
            message: 'Сообщение правила',
          );
          final at = DateTime.utc(2026, 12, 26, 10, 30);
          final result = await client.send(rule: rule, trigger: 'cron', at: at);
          expect(result.ok, isTrue);
          expect(result.statusCode, 204);
          expect(result.host, 'hooks.example.com');
          expect(result.at, fixedNow);
          expect(result.historyMessage, 'HTTP 204 · hooks.example.com');
          expect(transport.sent, hasLength(1));
          final call = transport.sent.single;
          expect(call.method, 'POST');
          expect(call.url.toString(), 'https://hooks.example.com/notify');
          expect(call.address.address, '93.184.216.34');
          expect(call.headers, <String, String>{
            'Content-Type': 'application/json; charset=utf-8',
            'User-Agent': 'LanSync-Rules/1.0',
          });
          expect(validateRuleWebhookHeaders(call.headers), isNull);
          expect(call.timeout, const Duration(seconds: 10));
          expect(call.maxResponseBytes, 4096);
          final json = call.json;
          expect(json['ruleId'], 'r-1');
          expect(json['ruleName'], 'Hook');
          expect(json['trigger'], 'cron');
          expect(json['at'], '2026-12-26T10:30:00.000Z');
          expect(json['message'], 'Сообщение правила');

          final putResult = await client.send(
            rule: _webhookRule(webhookMethod: 'PUT'),
            trigger: 'syncCompleted',
            at: at,
            eventText: 'x' * 1500,
          );
          expect(putResult.ok, isTrue);
          expect(transport.sent.last.method, 'PUT');
          expect(transport.sent.last.json['message'], 'x' * 1000);

          final defaultResult = await client.send(
            rule: _webhookRule(),
            trigger: 'chatEvent',
            at: at,
          );
          expect(defaultResult.ok, isTrue);
          expect(transport.sent.last.json['message'], 'Событие LAN-чата');

          final longNameResult = await client.send(
            rule: _webhookRule(name: 'n' * 300),
            trigger: 'syncCompleted',
            at: at,
          );
          expect(longNameResult.ok, isTrue);
          expect((transport.sent.last.json['ruleName'] as String).length, 200);

          await engine.saveWebhookAllowlist(<String>[]);
          final countBefore = transport.sent.length;
          final denied = await client.send(rule: rule, trigger: 'cron', at: at);
          expect(denied.ok, isFalse);
          expect(denied.error, contains('разрешённых'));
          expect(transport.sent.length, countBefore);

          final standalone = RuleWebhookClient(
            transport: _FakeWebhookTransport(),
            resolveHost: _resolvePublic,
          );
          final noAllowlist = await standalone.send(
            rule: rule,
            trigger: 'cron',
            at: at,
          );
          expect(noAllowlist.ok, isFalse);
          expect(noAllowlist.error, contains('недоступен'));
          final withAllowlist = await standalone.send(
            rule: rule,
            trigger: 'cron',
            at: at,
            allowlist: _hooksAllowlist,
          );
          expect(withAllowlist.ok, isTrue);
        } finally {
          await db.close();
        }
      },
    );

    test('клиент: статусы, редирект, ошибки и таймаут без утечек', () async {
      const allow = _hooksAllowlist;
      final rule = _webhookRule();
      final at = DateTime.utc(2026, 12, 26);

      final redirectTransport = _FakeWebhookTransport(
        (_) async => const RuleWebhookHttpResponse(statusCode: 302),
      );
      final redirectClient = RuleWebhookClient(
        transport: redirectTransport,
        resolveHost: _resolvePublic,
      );
      final redirect = await redirectClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(redirect.ok, isFalse);
      expect(redirect.statusCode, 302);
      expect(redirect.error, contains('перенаправление'));

      final errorTransport = _FakeWebhookTransport(
        (_) async => RuleWebhookHttpResponse(
          statusCode: 500,
          body: utf8.encode('TOP_SECRET_RESPONSE'),
        ),
      );
      final errorClient = RuleWebhookClient(
        transport: errorTransport,
        resolveHost: _resolvePublic,
      );
      final serverError = await errorClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(serverError.ok, isFalse);
      expect(serverError.statusCode, 500);
      expect(serverError.error, contains('HTTP 500'));
      expect(serverError.error, isNot(contains('TOP_SECRET')));
      expect(serverError.historyMessage, isNot(contains('TOP_SECRET')));

      final timeoutTransport = _FakeWebhookTransport(
        (_) => Completer<RuleWebhookHttpResponse>().future,
      );
      final timeoutClient = RuleWebhookClient(
        transport: timeoutTransport,
        resolveHost: _resolvePublic,
        timeout: const Duration(milliseconds: 30),
      );
      final timedOut = await timeoutClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(timedOut.ok, isFalse);
      expect(timedOut.error, contains('время ожидания'));

      final tlsClient = RuleWebhookClient(
        transport: _FakeWebhookTransport(
          (_) async => throw const HandshakeException('bad cert detail'),
        ),
        resolveHost: _resolvePublic,
      );
      final tls = await tlsClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(tls.ok, isFalse);
      expect(tls.error, contains('TLS'));
      expect(tls.error, isNot(contains('bad cert detail')));

      final socketClient = RuleWebhookClient(
        transport: _FakeWebhookTransport(
          (_) async => throw const SocketException('secret.internal'),
        ),
        resolveHost: _resolvePublic,
      );
      final socket = await socketClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(socket.ok, isFalse);
      expect(socket.error, contains('подключиться'));
      expect(socket.error, isNot(contains('secret.internal')));

      final genericClient = RuleWebhookClient(
        transport: _FakeWebhookTransport(
          (_) async => throw StateError('SECRET_STATE'),
        ),
        resolveHost: _resolvePublic,
      );
      final generic = await genericClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(generic.ok, isFalse);
      expect(generic.error, 'Ошибка HTTP-запроса');
      expect(generic.error, isNot(contains('SECRET_STATE')));

      final slowResolveTransport = _FakeWebhookTransport();
      final slowResolveClient = RuleWebhookClient(
        transport: slowResolveTransport,
        resolveHost: (_) => Completer<List<InternetAddress>>().future,
        timeout: const Duration(milliseconds: 30),
      );
      final resolveTimeout = await slowResolveClient.send(
        rule: rule,
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(resolveTimeout.ok, isFalse);
      expect(resolveTimeout.error, contains('проверки домена'));
      expect(slowResolveTransport.sent, isEmpty);

      final smallTransport = _FakeWebhookTransport();
      final smallClient = RuleWebhookClient(
        transport: smallTransport,
        resolveHost: _resolvePublic,
        maxRequestBytes: 64,
      );
      final tooLarge = await smallClient.send(
        rule: _webhookRule(name: 'x' * 100),
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(tooLarge.ok, isFalse);
      expect(tooLarge.error, contains('лимит'));
      expect(smallTransport.sent, isEmpty);

      final badMethod = await errorClient.send(
        rule: _webhookRule(webhookMethod: 'DELETE'),
        trigger: 'syncCompleted',
        at: at,
        allowlist: allow,
      );
      expect(badMethod.ok, isFalse);
      expect(badMethod.error, contains('POST или PUT'));
    });

    test('readBoundedWebhookResponseBody: лимит и отмена подписки', () async {
      final controller = StreamController<List<int>>();
      var canceled = false;
      controller.onCancel = () {
        canceled = true;
      };
      final future = readBoundedWebhookResponseBody(controller.stream, 4096);
      controller.add(List<int>.filled(3000, 1));
      controller.add(List<int>.filled(3000, 2));
      final bytes = await future;
      await Future<void>.delayed(Duration.zero);
      expect(bytes.length, 4096);
      expect(bytes.first, 1);
      expect(bytes[2999], 1);
      expect(bytes[3000], 2);
      expect(canceled, isTrue);
      await controller.close();

      final small = await readBoundedWebhookResponseBody(
        Stream<List<int>>.fromIterable(<List<int>>[
          <int>[1, 2, 3],
        ]),
        10,
        timeout: const Duration(milliseconds: 100),
      );
      expect(small, <int>[1, 2, 3]);

      final zero = await readBoundedWebhookResponseBody(
        Stream<List<int>>.fromIterable(<List<int>>[
          <int>[1, 2, 3],
        ]),
        0,
      );
      expect(zero, isEmpty);
    });

    test('readBoundedWebhookResponseBody: таймаут отменяет подписку', () async {
      final controller = StreamController<List<int>>();
      var canceled = false;
      controller.onCancel = () {
        canceled = true;
      };
      final future = readBoundedWebhookResponseBody(
        controller.stream,
        4096,
        timeout: const Duration(milliseconds: 30),
      );
      await expectLater(future, throwsA(isA<TimeoutException>()));
      await Future<void>.delayed(Duration.zero);
      expect(canceled, isTrue);
      expect(controller.hasListener, isFalse);
      await controller.close();
    });

    test(
      'HttpClientRuleWebhookTransport: валидация и установка заголовков',
      () async {
        expect(
          validateRuleWebhookHeaders(const <String, String>{
            'Content-Type': 'application/json; charset=utf-8',
            'User-Agent': 'LanSync-Rules/1.0',
            'X-Custom': 'ok',
          }),
          isNull,
        );
        for (final bad in <Map<String, String>>[
          const <String, String>{'Host': 'evil.example.com'},
          const <String, String>{'cookie': 'a=b'},
          const <String, String>{'Authorization': 'Bearer SECRET'},
          const <String, String>{'Set-Cookie': 'a=b'},
          const <String, String>{'Proxy-Authorization': 'Basic SECRET'},
          const <String, String>{'Proxy-Connection': 'keep-alive'},
          const <String, String>{'X-Bad\r\nInjected': '1'},
          const <String, String>{'X-Bad': 'line1\r\nline2'},
          const <String, String>{'User-Agent': 'Other/1.0'},
          const <String, String>{'Content-Type': 'text/plain'},
          const <String, String>{'': 'value'},
        ]) {
          expect(validateRuleWebhookHeaders(bad), isNotNull, reason: '$bad');
          expect(
            () => resolveRuleWebhookHeaders(bad),
            throwsArgumentError,
            reason: '$bad',
          );
        }
        final merged = resolveRuleWebhookHeaders(const <String, String>{
          'content-type': 'application/json; charset=utf-8',
          'X-Custom': 'ok',
        });
        expect(merged, <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
          'User-Agent': 'LanSync-Rules/1.0',
          'X-Custom': 'ok',
        });

        var factoryCalls = 0;
        final rejectingTransport = HttpClientRuleWebhookTransport(
          clientFactory: () {
            factoryCalls++;
            return _FakeHttpClient(
              _FakeHttpClientRequest(
                const _FakeHttpClientResponse(204, <int>[]),
              ),
            );
          },
        );
        await expectLater(
          rejectingTransport.send(
            url: Uri.parse('https://hooks.example.com/notify'),
            address: InternetAddress('93.184.216.34'),
            method: 'POST',
            headers: const <String, String>{'Authorization': 'Bearer SECRET'},
            body: const <int>[],
            timeout: const Duration(seconds: 1),
            maxResponseBytes: 1024,
          ),
          throwsArgumentError,
        );
        expect(factoryCalls, 0);

        final request = _FakeHttpClientRequest(
          const _FakeHttpClientResponse(204, <int>[]),
        );
        final transport = HttpClientRuleWebhookTransport(
          clientFactory: () => _FakeHttpClient(request),
        );
        final response = await transport.send(
          url: Uri.parse('https://hooks.example.com/notify'),
          address: InternetAddress('93.184.216.34'),
          method: 'PUT',
          headers: const <String, String>{
            'Content-Type': 'application/json; charset=utf-8',
            'User-Agent': 'LanSync-Rules/1.0',
            'X-Custom': 'ok',
          },
          body: utf8.encode('{"ok":true}'),
          timeout: const Duration(seconds: 1),
          maxResponseBytes: 1024,
        );
        expect(response.statusCode, 204);
        expect(request.sentMethod, 'PUT');
        expect(request.sentUrl.toString(), 'https://hooks.example.com/notify');
        expect(request.recordedHeaders.values, <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
          'User-Agent': 'LanSync-Rules/1.0',
          'X-Custom': 'ok',
        });
        expect(utf8.decode(request.body), '{"ok":true}');
      },
    );
  });

  group('AutomationRulesSection: webhook UI', () {
    testWidgets(
      'выбор webhook, ошибка allowlist, добавление/удаление origin и сохранение',
      (tester) async {
        final test = await createTestServices(tester, isAndroid: true);
        try {
          await tester.pumpWidget(
            testApp(
              test,
              const Scaffold(
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(12),
                    child: AutomationRulesSection(),
                  ),
                ),
              ),
            ),
          );
          await _flush(tester);
          await _flush(tester);
          expect(tester.takeException(), isNull);

          await tester.tap(find.text('Своё правило'));
          await _flush(tester);
          expect(find.text('Новое правило автоматизации'), findsOneWidget);

          final typeDropdown = find.descendant(
            of: find.byKey(const ValueKey<String>('rule-type-dropdown')),
            matching: find.byType(DropdownButton<AutomationRuleType>),
          );
          expect(typeDropdown, findsOneWidget);
          await tester.tap(typeDropdown);
          await _flush(tester);
          final syncOption = find.text('Завершение синхронизации').last;
          await tester.ensureVisible(syncOption);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(syncOption);
          await _flush(tester);

          final actionDropdown = find.descendant(
            of: find.byKey(const ValueKey<String>('rule-action-dropdown')),
            matching: find.byType(DropdownButton<AutomationRuleAction>),
          );
          expect(actionDropdown, findsOneWidget);
          await tester.tap(actionDropdown);
          await _flush(tester);
          final webhookOption = find.text('HTTP-запрос (webhook)').last;
          await tester.ensureVisible(webhookOption);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(webhookOption);
          await _flush(tester);
          expect(
            find.byKey(const ValueKey<String>('rule-webhook-url')),
            findsOneWidget,
          );

          final urlField = find.byKey(
            const ValueKey<String>('rule-webhook-url'),
          );
          await tester.ensureVisible(urlField);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.enterText(urlField, 'https://hooks.example.com/notify');
          final submit = find.byKey(const ValueKey<String>('rule-submit'));
          await tester.tap(submit);
          await _flush(tester);
          expect(find.text('Новое правило автоматизации'), findsOneWidget);
          expect(
            find.text('URL webhook не входит в список разрешённых адресов'),
            findsOneWidget,
          );

          final allowlistButton = find.byKey(
            const ValueKey<String>('webhook-allowlist-button'),
          );
          await tester.ensureVisible(allowlistButton);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(allowlistButton);
          await _flush(tester);
          expect(find.text('Разрешённые адреса webhook'), findsWidgets);

          final originInput = find.byKey(
            const ValueKey<String>('webhook-allowlist-input'),
          );
          await tester.enterText(originInput, 'https://hooks.example.com');
          await tester.tap(
            find.byKey(const ValueKey<String>('webhook-allowlist-add')),
          );
          await tester.pump(const Duration(milliseconds: 150));
          expect(find.text('https://hooks.example.com'), findsWidgets);

          // Удаление с подтверждением.
          await tester.tap(find.byTooltip('Удалить'));
          await _flush(tester);
          expect(find.text('Удалить адрес из списка?'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'Удалить'));
          await tester.pumpAndSettle();
          expect(
            find.widgetWithText(ListTile, 'https://hooks.example.com'),
            findsNothing,
          );

          // Добавляем снова и сохраняем allowlist.
          await tester.enterText(originInput, 'https://hooks.example.com');
          await tester.tap(
            find.byKey(const ValueKey<String>('webhook-allowlist-add')),
          );
          await tester.pump(const Duration(milliseconds: 150));
          await tester.tap(
            find.byKey(const ValueKey<String>('webhook-allowlist-save')),
          );
          await _flush(tester);
          expect(
            find.byKey(const ValueKey<String>('rule-submit')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const ValueKey<String>('rule-submit')));
          await _flush(tester);
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('Новое правило автоматизации'), findsNothing);

          final loaded = await tester.runAsync(() async {
            final engine = RulesEngine(db: test.services.db);
            return (
              await engine.loadRules(),
              await engine.loadWebhookAllowlist(),
            );
          });
          expect(loaded, isNotNull);
          expect(loaded!.$1, hasLength(1));
          final saved = loaded.$1.single;
          expect(saved.action, AutomationRuleAction.webhook);
          expect(saved.type, AutomationRuleType.syncCompleted);
          expect(saved.webhookUrl, 'https://hooks.example.com/notify');
          expect(saved.webhookMethod, 'POST');
          expect(loaded.$2, <String>['https://hooks.example.com']);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets(
      'ошибка загрузки allowlist блокирует сохранение и не стирает список',
      (tester) async {
        final test = await createTestServices(tester, isAndroid: true);
        try {
          final engine = _FlakyAllowlistEngine(
            db: test.services.db,
            initialOrigins: const <String>['https://hooks.example.com'],
          );
          await tester.pumpWidget(
            testApp(
              test,
              Scaffold(
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: AutomationRulesSection(engine: engine),
                  ),
                ),
              ),
            ),
          );
          await _flush(tester);
          await _flush(tester);
          expect(tester.takeException(), isNull);

          await tester.tap(find.text('Своё правило'));
          await _flush(tester);

          final typeDropdown = find.descendant(
            of: find.byKey(const ValueKey<String>('rule-type-dropdown')),
            matching: find.byType(DropdownButton<AutomationRuleType>),
          );
          await tester.tap(typeDropdown);
          await _flush(tester);
          final syncOption = find.text('Завершение синхронизации').last;
          await tester.ensureVisible(syncOption);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(syncOption);
          await _flush(tester);

          final actionDropdown = find.descendant(
            of: find.byKey(const ValueKey<String>('rule-action-dropdown')),
            matching: find.byType(DropdownButton<AutomationRuleAction>),
          );
          await tester.tap(actionDropdown);
          await _flush(tester);
          final webhookOption = find.text('HTTP-запрос (webhook)').last;
          await tester.ensureVisible(webhookOption);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(webhookOption);
          await _flush(tester);

          expect(engine.failLoads, isTrue);
          expect(
            find.text(
              'Не удалось загрузить список разрешённых адресов webhook',
            ),
            findsWidgets,
          );
          expect(
            find.byKey(const ValueKey<String>('webhook-allowlist-retry')),
            findsOneWidget,
          );

          // При ошибке загрузки диалог allowlist не открывается и KV не
          // перезаписывается пустым списком.
          final allowlistButton = find.byKey(
            const ValueKey<String>('webhook-allowlist-button'),
          );
          await tester.ensureVisible(allowlistButton);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(allowlistButton);
          await _flush(tester);
          expect(
            find.byKey(const ValueKey<String>('webhook-allowlist-save')),
            findsNothing,
          );
          expect(engine.saveCalls, 0);

          final urlField = find.byKey(
            const ValueKey<String>('rule-webhook-url'),
          );
          await tester.ensureVisible(urlField);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.enterText(urlField, 'https://hooks.example.com/notify');
          await tester.tap(find.byKey(const ValueKey<String>('rule-submit')));
          await _flush(tester);
          expect(find.text('Новое правило автоматизации'), findsOneWidget);
          expect(engine.saveCalls, 0);
          expect(await tester.runAsync(engine.loadRules), isEmpty);

          // Повторная загрузка после восстановления KV открывает сохранение.
          engine.failLoads = false;
          final retry = find.byKey(
            const ValueKey<String>('webhook-allowlist-retry'),
          );
          await tester.ensureVisible(retry);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(retry);
          await _flush(tester);
          expect(
            find.text(
              'Не удалось загрузить список разрешённых адресов webhook',
            ),
            findsNothing,
          );
          expect(find.text('https://hooks.example.com'), findsWidgets);
          expect(engine.saveCalls, 0);

          await tester.tap(find.byKey(const ValueKey<String>('rule-submit')));
          await _flush(tester);
          await _flush(tester);
          expect(find.text('Новое правило автоматизации'), findsNothing);
          final savedRules = await tester.runAsync(engine.loadRules);
          expect(savedRules, hasLength(1));
          expect(
            savedRules!.single.webhookUrl,
            'https://hooks.example.com/notify',
          );
          expect(engine.saveCalls, 0);
          expect(engine.savedPayloads, isEmpty);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );
  });
}
