import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';

class _Adapter implements AiProviderAdapter {
  _Adapter({this.text = 'ok', this.healthError, this.onSend, this.onStream});

  final String text;
  final Object? healthError;
  Future<AiProviderRawResponse> Function(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  )?
  onSend;
  final Stream<AiAdapterChunk> Function(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  )?
  onStream;
  final List<AiRequest> requests = <AiRequest>[];
  final List<String?> keys = <String?>[];

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    requests.add(request);
    keys.add(apiKey);
    if (onSend != null) {
      return onSend!(config, request, apiKey);
    }
    return AiProviderRawResponse(
      text: text,
      modelId: config.resolvedModelId,
      latencyMs: 5,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async* {
    requests.add(request);
    keys.add(apiKey);
    if (onStream != null) {
      yield* onStream!(config, request, apiKey);
      return;
    }
    yield const AiAdapterChunk(delta: 'ok');
    yield const AiAdapterChunk(done: true);
  }

  @override
  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    if (healthError != null) {
      throw healthError!;
    }
    return AiProviderHealth(
      providerId: config.id,
      status: AiHealthStatus.ok,
      latencyMs: 5,
      checkedAtMs: 1,
    );
  }
}

class _FakeBotTransport implements TelegramBotTransport {
  bool available = true;
  bool pingThrows = false;
  Object? sendError;
  StreamController<TelegramBotMessage>? controller;

  @override
  Future<void> sendQuery({
    required String botUsername,
    required String text,
    String? requestId,
  }) async {
    if (sendError != null) {
      throw sendError!;
    }
  }

  @override
  Stream<TelegramBotMessage> incomingMessages({
    required String botUsername,
    String? requestId,
  }) {
    controller = StreamController<TelegramBotMessage>();
    return controller!.stream;
  }

  @override
  Future<bool> ping({required String botUsername}) async {
    if (pingThrows) {
      throw const SocketException('ping failed');
    }
    return available;
  }
}

AiProviderConfig _cfg({
  String id = 'p',
  AiProviderKind kind = AiProviderKind.groq,
  String? endpoint,
  String? modelId,
  String? botUsername,
  String? apiKeySecretRef,
  Duration timeout = const Duration(seconds: 2),
}) {
  return AiProviderConfig(
    id: id,
    kind: kind,
    name: kind.displayName,
    endpoint: endpoint,
    modelId: modelId,
    botUsername: botUsername,
    apiKeySecretRef: apiKeySecretRef,
    timeout: timeout,
  );
}

http.Response _json(Object body, {int status = 200}) => http.Response(
  body is String ? body : jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

http.Response _sse(String body, {int status = 200}) => http.Response.bytes(
  utf8.encode(body),
  status,
  headers: const <String, String>{
    'content-type': 'text/event-stream; charset=utf-8',
  },
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('AiRouter v6: модели, ошибки, парсеры', () {
    test('AiProviderConfig copyWith/toJson/fromJson/export', () {
      const base = AiProviderConfig(
        id: 'p1',
        kind: AiProviderKind.groq,
        name: 'Groq',
        apiKeySecretRef: 'ref-1',
      );
      expect(base.hasApiKeyReference, isTrue);
      expect(base.toExportJson()['apiKeyMasked'], '••••••••');
      expect(base.toJson()['kind'], 'groq');
      expect(base.toJson()['timeoutMs'], 60000);
      const noKey = AiProviderConfig(
        id: 'p2',
        kind: AiProviderKind.ollama,
        name: 'Ollama',
        apiKeySecretRef: '   ',
      );
      expect(noKey.hasApiKeyReference, isFalse);
      expect(noKey.toExportJson()['apiKeyMasked'], isNull);
      expect(noKey.toExportJson()['apiKeyConfigured'], isFalse);

      final copy = base.copyWith(
        id: 'p9',
        kind: AiProviderKind.ollama,
        name: 'Local',
        endpoint: 'http://127.0.0.1:11434',
        botUsername: '@bot',
        modelId: 'qwen',
        apiKeySecretRef: 'ref-9',
        supportsVision: true,
        privacyLevel: AiPrivacyLevel.strictLocal,
        priority: 5,
        rateLimitPerMinute: 3,
        enabled: false,
        timeout: const Duration(seconds: 3),
        lastStatus: 'ok',
        lastLatencyMs: 12,
        lastError: 'none',
        lastCheckedAtMs: 99,
        createdAtMs: 10,
        updatedAtMs: 20,
      );
      expect(copy.id, 'p9');
      expect(copy.kind, AiProviderKind.ollama);
      expect(copy.name, 'Local');
      expect(copy.endpoint, 'http://127.0.0.1:11434');
      expect(copy.botUsername, '@bot');
      expect(copy.modelId, 'qwen');
      expect(copy.apiKeySecretRef, 'ref-9');
      expect(copy.supportsVision, isTrue);
      expect(copy.privacyLevel, AiPrivacyLevel.strictLocal);
      expect(copy.priority, 5);
      expect(copy.rateLimitPerMinute, 3);
      expect(copy.enabled, isFalse);
      expect(copy.timeout, const Duration(seconds: 3));
      expect(copy.lastStatus, 'ok');
      expect(copy.lastLatencyMs, 12);
      expect(copy.lastError, 'none');
      expect(copy.lastCheckedAtMs, 99);
      expect(copy.createdAtMs, 10);
      expect(copy.updatedAtMs, 20);
      expect(copy.effectiveEndpoint, 'http://127.0.0.1:11434');
      expect(copy.resolvedModelId, 'qwen');
      expect(copy.normalizedBotUsername, 'bot');

      final parsed = AiProviderConfig.fromJson(<String, Object?>{
        'id': 'g1',
        'kind': 'google_gemini',
        'endpoint': '  ',
        'supportsVision': true,
        'privacyLevel': 'weird',
        'priority': '7',
        'rateLimitPerMinute': 2.9,
        'enabled': false,
        'timeoutMs': 10,
      });
      expect(parsed.kind, AiProviderKind.gemini);
      expect(parsed.name, 'Google Gemini');
      expect(parsed.priority, 7);
      expect(parsed.rateLimitPerMinute, 2);
      expect(parsed.enabled, isFalse);
      expect(parsed.supportsVision, isTrue);
      expect(parsed.privacyLevel, AiPrivacyLevel.sanitizedCloud);
      expect(parsed.timeout, const Duration(milliseconds: 1000));
      expect(parsed.apiKeySecretRef, isNull);

      final hugeTimeout = AiProviderConfig.fromJson(<String, Object?>{
        'id': 'c1',
        'kind': 'totally-unknown',
        'timeoutMs': 999999999,
        'priority': 'oops',
      });
      expect(hugeTimeout.kind, AiProviderKind.customOpenAi);
      expect(hugeTimeout.name, AiProviderKind.customOpenAi.displayName);
      expect(hugeTimeout.priority, 100);
      expect(hugeTimeout.rateLimitPerMinute, 15);
      expect(hugeTimeout.timeout, const Duration(milliseconds: 600000));

      final defaults = AiProviderConfig.fromJson(const <String, Object?>{});
      expect(defaults.id, isEmpty);
      expect(defaults.timeout, const Duration(seconds: 60));
      expect(defaults.enabled, isTrue);
    });

    test('исключения, здоровье, токен отмены и toString', () {
      for (final kind in <AiProviderErrorKind>[
        AiProviderErrorKind.rateLimited,
        AiProviderErrorKind.serverError,
        AiProviderErrorKind.timeout,
        AiProviderErrorKind.network,
        AiProviderErrorKind.emptyResponse,
        AiProviderErrorKind.notConfigured,
        AiProviderErrorKind.quotaExceeded,
      ]) {
        expect(
          AiProviderException(kind: kind, message: 'm').retryable,
          isTrue,
          reason: kind.name,
        );
      }
      for (final kind in <AiProviderErrorKind>[
        AiProviderErrorKind.auth,
        AiProviderErrorKind.cancelled,
        AiProviderErrorKind.blockedByPrivacy,
        AiProviderErrorKind.invalidResponse,
        AiProviderErrorKind.unknown,
      ]) {
        expect(
          AiProviderException(kind: kind, message: 'm').retryable,
          isFalse,
          reason: kind.name,
        );
      }
      const err = AiProviderException(
        kind: AiProviderErrorKind.rateLimited,
        message: 'slow down',
        providerId: 'p1',
        statusCode: 429,
      );
      expect(err.toString(), contains('status=429'));
      expect(err.toString(), contains('provider=p1'));
      expect(err.toString(), contains('slow down'));

      expect(AiHealthStatusX.tryParse('healthy'), AiHealthStatus.ok);
      expect(AiHealthStatusX.tryParse(' WARNING '), AiHealthStatus.degraded);
      expect(AiHealthStatusX.tryParse('unavailable'), AiHealthStatus.down);
      expect(AiHealthStatusX.tryParse('blocked'), AiHealthStatus.blocked);
      expect(AiHealthStatusX.tryParse('???'), AiHealthStatus.unknown);
      expect(AiHealthStatusX.tryParse(null), AiHealthStatus.unknown);
      expect(AiHealthStatus.ok.wireName, 'ok');

      const health = AiProviderHealth(
        providerId: 'p1',
        status: AiHealthStatus.ok,
        latencyMs: 5,
        models: <String>['m'],
      );
      expect(health.isHealthy, isTrue);
      expect(health.toJson()['status'], 'ok');
      expect(health.toJson()['models'], <String>['m']);
      expect(
        const AiProviderHealth(
          providerId: 'p1',
          status: AiHealthStatus.down,
        ).isHealthy,
        isFalse,
      );

      expect(
        const AiChatTurn(role: 'user', content: 'hi').toJson(),
        <String, Object?>{'role': 'user', 'content': 'hi'},
      );
      final token = AiCancellationToken();
      expect(token.isCancelled, isFalse);
      token.throwIfCancelled();
      token.cancel();
      expect(token.isCancelled, isTrue);
      expect(
        token.throwIfCancelled,
        throwsA(isA<AiRequestCancelledException>()),
      );
      expect(
        const AiRequestCancelledException().toString(),
        'AiRequestCancelledException',
      );
      expect(
        const SseEvent(event: 'e', data: 'd').toString(),
        contains('event=e'),
      );
      expect(const SseParserException('boom').toString(), contains('boom'));
      expect(const NdjsonParserException('line').toString(), contains('line'));
      expect(AiProviderKindX.parse('nope'), AiProviderKind.customOpenAi);
      expect(
        AiProviderKindX.parse(null, fallback: AiProviderKind.ollama),
        AiProviderKind.ollama,
      );
      expect(
        AiModelDefaults.modelsFor(AiProviderKind.groq).single,
        AiProviderKind.groq.defaultModelId,
      );
    });

    test('SseParser: лимиты, flush, комментарии, поля без двоеточия', () {
      final parser = SseParser(maxEventBytes: 22, maxEvents: 10);
      expect(parser.addChunk(const <int>[]), isEmpty);
      expect(parser.addString(': keepalive\n'), isEmpty);
      expect(parser.addString('event: custom\n'), isEmpty);
      expect(parser.addString('id: 42\n'), isEmpty);
      expect(parser.addString('retry: not-a-number\nping\n'), isEmpty);
      final events = parser.addString('data: first\n\ndata: second\n');
      expect(events, hasLength(1));
      expect(events.single.event, 'custom');
      expect(events.single.id, '42');
      expect(events.single.retry, isNull);
      expect(events.single.data, 'first');
      expect(parser.eventCount, 1);
      expect(parser.isDone, isFalse);
      final flushed = parser.flush();
      expect(flushed.single.data, 'second');
      expect(parser.flush(), isEmpty);

      final lineLimited = SseParser(maxEventBytes: 5);
      expect(
        () => lineLimited.addString('data: 123456789\n'),
        throwsA(isA<SseParserException>()),
      );

      final dataLimited = SseParser(maxEventBytes: 20);
      dataLimited.addString('data: 12345678\n');
      dataLimited.addString('data: 12345678\n');
      expect(
        () => dataLimited.addString('data: 12345678\n'),
        throwsA(
          isA<SseParserException>().having(
            (e) => e.message,
            'message',
            contains('event data'),
          ),
        ),
      );

      final countLimited = SseParser(maxEvents: 1);
      expect(
        () => countLimited.addString('data: a\n\ndata: b\n\n'),
        throwsA(
          isA<SseParserException>().having(
            (e) => e.message,
            'message',
            contains('event count'),
          ),
        ),
      );

      final done = SseParser();
      final doneEvents = done.addString('data: [DONE]\n\ndata: ignored\n');
      expect(doneEvents.single.data, '[DONE]');
      expect(done.isDone, isTrue);
      expect(done.addString('data: later\n'), isEmpty);
    });

    test('SseParser.parseStream и NdjsonParser: границы', () async {
      final events = await SseParser.parseStream(
        Stream<List<int>>.fromIterable(<List<int>>[
          utf8.encode('data: один\n'),
          utf8.encode('\ndata: [DONE]\n\n'),
          utf8.encode('data: ignored\n'),
        ]),
      ).toList();
      // Поток останавливается после события, содержащего [DONE].
      expect(events.map((e) => e.data).toList(), <String>['один']);

      final trailing = await SseParser.parseStream(
        Stream<List<int>>.value(utf8.encode('data: tail')),
      ).toList();
      expect(trailing.single.data, 'tail');

      await expectLater(
        SseParser.parseStream(
          Stream<List<int>>.value(utf8.encode('data: a\n\ndata: b\n\n')),
          maxEvents: 1,
        ).toList(),
        throwsA(isA<SseParserException>()),
      );

      final ndjson = NdjsonParser(maxLineBytes: 16);
      expect(ndjson.addChunk(const <int>[]), isEmpty);
      final lines = ndjson.addString('{"a":1}\r\n\n{"b":2}\n');
      expect(lines, <String>['{"a":1}', '{"b":2}']);
      expect(ndjson.addString('{"tail":3}'), isEmpty);
      expect(ndjson.flush(), <String>['{"tail":3}']);
      expect(ndjson.flush(), isEmpty);
      expect(
        () => NdjsonParser(maxLineBytes: 4).addString('12345'),
        throwsA(isA<NdjsonParserException>()),
      );
    });
  });

  group('HttpAiProviderAdapter v6: провайдеры и ошибки', () {
    test('Gemini: system/history/images, usage, [DONE], flush и ошибки API', () async {
      final captured = <Map<String, dynamic>>[];
      final adapter = HttpAiProviderAdapter(
        client: MockClient((request) async {
          expect(request.url.queryParameters['alt'], 'sse');
          expect(request.headers['x-goog-api-key'], 'gem-key');
          captured.add(
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
          );
          return _sse(
            'data: {"candidates":[{"content":{"parts":[{"text":"Привет "},'
            '{"text":123},"bad"]}}]}\n\n'
            'data: not-json\n\n'
            'data: {"candidates":["bad",{"content":{"parts":[{"text":"мир"}]}}],'
            '"usageMetadata":{"promptTokenCount":"7","candidatesTokenCount":3},'
            '"modelVersion":"gemini-test"}\n\n'
            'data: [DONE]\n\n'
            'data: {"candidates":[{"content":{"parts":[{"text":"лишнее"}]}}]}\n\n',
          );
        }),
      );
      final chunks = await adapter
          .stream(
            _cfg(id: 'g', kind: AiProviderKind.gemini, modelId: 'gemini-x'),
            AiRequest(
              prompt: 'Вопрос',
              system: 'Система',
              history: const <AiChatTurn>[
                AiChatTurn(role: 'system', content: 'Доп'),
                AiChatTurn(role: 'system', content: '   '),
                AiChatTurn(role: 'user', content: 'U'),
                AiChatTurn(role: 'assistant', content: 'A'),
              ],
              images: <PrivacyImageInput>[
                PrivacyImageInput(
                  bytes: Uint8List.fromList(<int>[1, 2, 3]),
                  mimeType: 'image/png',
                ),
              ],
            ),
            apiKey: ' gem-key ',
          )
          .toList();
      expect(
        chunks.where((c) => c.delta.isNotEmpty).map((c) => c.delta).toList(),
        <String>['Привет ', 'мир'],
      );
      final done = chunks.last;
      expect(done.done, isTrue);
      expect(done.promptTokens, 7);
      expect(done.completionTokens, 3);
      expect(done.modelId, 'gemini-test');
      final body = captured.single;
      final system = body['systemInstruction'] as Map<String, dynamic>;
      expect(((system['parts'] as List).single as Map)['text'], 'Система\nДоп');
      final contents = body['contents'] as List;
      expect(contents, hasLength(3));
      expect((contents[0] as Map)['role'], 'user');
      expect((contents[1] as Map)['role'], 'model');
      final parts = (contents[2] as Map)['parts'] as List;
      expect((parts[0] as Map)['text'], 'Вопрос');
      expect(
        ((parts[1] as Map)['inline_data'] as Map)['mime_type'],
        'image/png',
      );

      // Пустой prompt и отсутствие изображений дают пустую текстовую часть.
      final emptyPartsAdapter = HttpAiProviderAdapter(
        client: MockClient((request) async {
          final body = jsonDecode(
            utf8.decode(request.bodyBytes),
          ) as Map<String, dynamic>;
          final last = (body['contents'] as List).last as Map;
          expect(((last['parts'] as List).single as Map)['text'], '');
          return _sse(
            'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}\n\n',
          );
        }),
      );
      final ok = await emptyPartsAdapter
          .send(_cfg(kind: AiProviderKind.gemini), const AiRequest(prompt: ''))
          .then((r) => r.text);
      expect(ok, 'ok');

      Future<AiProviderException> geminiError(String payload) async {
        final a = HttpAiProviderAdapter(
          client: MockClient((_) async => _sse('data: $payload\n\n')),
        );
        try {
          await a
              .stream(
                _cfg(kind: AiProviderKind.gemini),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>();
        } on AiProviderException catch (e) {
          return e;
        }
        fail('ожидалась AiProviderException');
      }

      final quota = await geminiError(
        '{"error":{"code":429,"message":"quota"}}',
      );
      expect(quota.kind, AiProviderErrorKind.rateLimited);
      expect(quota.statusCode, 429);
      final exhausted = await geminiError(
        '{"error":{"status":"RESOURCE_EXHAUSTED"}}',
      );
      expect(exhausted.kind, AiProviderErrorKind.rateLimited);
      final auth = await geminiError('{"error":{"code":401}}');
      expect(auth.kind, AiProviderErrorKind.auth);
      final forbidden = await geminiError('{"error":{"code":403}}');
      expect(forbidden.kind, AiProviderErrorKind.auth);
      final server = await geminiError('{"error":{"code":503}}');
      expect(server.kind, AiProviderErrorKind.serverError);
      expect(server.statusCode, 503);
      final noCode = await geminiError('{"error":{"message":"boom"}}');
      expect(noCode.kind, AiProviderErrorKind.serverError);
      expect(noCode.statusCode, isNull);

      final blankAdapter = HttpAiProviderAdapter(
        client: MockClient(
          (_) async => _sse(
            'data: {"candidates":[{"content":{"parts":[{"text":""}]}},'
            '"bad"]}\n\ndata: [DONE]\n\n',
          ),
        ),
      );
      await expectLater(
        blankAdapter
            .stream(
              _cfg(kind: AiProviderKind.gemini),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.emptyResponse,
          ),
        ),
      );
    });

    test(
      'Gemini: flush без пустой строки и таймаут/сетевые ошибки потока',
      () async {
        final flushAdapter = HttpAiProviderAdapter(
          client: MockClient(
            (_) async => _sse(
              'data: {"candidates":[{"content":{"parts":[{"text":"хвост"}]}}]}',
            ),
          ),
        );
        final chunks = await flushAdapter
            .stream(
              _cfg(kind: AiProviderKind.gemini),
              const AiRequest(prompt: 'x'),
            )
            .toList();
        expect(chunks.first.delta, 'хвост');
        expect(chunks.last.done, isTrue);

        final timeoutAdapter = HttpAiProviderAdapter(
          client: MockClient.streaming((request, body) async {
            final controller = StreamController<List<int>>();
            return http.StreamedResponse(
              controller.stream,
              200,
              headers: const <String, String>{
                'content-type': 'text/event-stream',
              },
            );
          }),
        );
        await expectLater(
          timeoutAdapter
              .stream(
                _cfg(
                  kind: AiProviderKind.gemini,
                  timeout: const Duration(milliseconds: 60),
                ),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.timeout,
            ),
          ),
        );

        final errorAdapter = HttpAiProviderAdapter(
          client: MockClient.streaming((request, body) async {
            return http.StreamedResponse(
              Stream<List<int>>.error(StateError('socket reset')),
              200,
              headers: const <String, String>{
                'content-type': 'text/event-stream',
              },
            );
          }),
        );
        await expectLater(
          errorAdapter
              .stream(
                _cfg(kind: AiProviderKind.gemini),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.network,
            ),
          ),
        );
      },
    );

    test('OpenAI: изображения, OpenRouter, JSON-ответ и ошибки', () async {
      final sentBodies = <Map<String, dynamic>>[];
      final headersSeen = <Map<String, String>>[];
      final adapter = HttpAiProviderAdapter(
        client: MockClient((request) async {
          sentBodies.add(
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
          );
          headersSeen.add(Map<String, String>.from(request.headers));
          return _json(<String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': 'json-ответ'},
              },
              'bad',
            ],
            'usage': <String, dynamic>{
              'prompt_tokens': 4,
              'completion_tokens': 2,
            },
            'model': 'json-model',
          });
        }),
      );
      final response = await adapter.send(
        _cfg(
          id: 'or',
          kind: AiProviderKind.openRouter,
          endpoint: 'https://example.test/v1/',
          modelId: 'm',
        ),
        AiRequest(
          prompt: 'опиши',
          system: ' sys ',
          history: const <AiChatTurn>[
            AiChatTurn(role: 'assistant', content: 'A'),
            AiChatTurn(role: 'system', content: 'S'),
          ],
          images: <PrivacyImageInput>[
            PrivacyImageInput(
              bytes: Uint8List.fromList(<int>[9]),
              mimeType: 'image/jpeg',
            ),
          ],
        ),
      );
      expect(response.text, 'json-ответ');
      expect(response.modelId, 'json-model');
      expect(response.promptTokens, 4);
      expect(response.completionTokens, 2);
      expect(headersSeen.single['http-referer'], 'https://lansync.local');
      expect(headersSeen.single['x-title'], 'LAN Sync');
      final body = sentBodies.single;
      final messages = body['messages'] as List;
      expect((messages.first as Map)['role'], 'system');
      expect(((messages.last as Map)['content'] as List).length, 2);

      Future<AiProviderException> jsonError(
        Object payload, {
        int status = 200,
      }) async {
        final a = HttpAiProviderAdapter(
          client: MockClient((_) async => _json(payload, status: status)),
        );
        try {
          await a
              .stream(
                _cfg(kind: AiProviderKind.groq),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>();
        } on AiProviderException catch (e) {
          return e;
        }
        fail('ожидалась AiProviderException');
      }

      final badJson = await jsonError('not-json');
      expect(badJson.kind, AiProviderErrorKind.invalidResponse);
      final rate = await jsonError(<String, dynamic>{
        'error': <String, dynamic>{'code': 429, 'message': 'slow'},
      });
      expect(rate.kind, AiProviderErrorKind.rateLimited);
      final nestedAuth = await jsonError(<String, dynamic>{
        'error': <String, dynamic>{
          'error': <String, dynamic>{'code': 401, 'message': 'denied'},
        },
      });
      expect(nestedAuth.kind, AiProviderErrorKind.auth);
      final plain = await jsonError(<String, dynamic>{'error': 'plain boom'});
      expect(plain.kind, AiProviderErrorKind.invalidResponse);
      expect(plain.message, contains('plain boom'));
      final server = await jsonError(<String, dynamic>{
        'error': <String, dynamic>{'code': 502},
      });
      expect(server.kind, AiProviderErrorKind.serverError);
      expect(server.message, contains('502'));
      final bad = await jsonError(<String, dynamic>{
        'error': <String, dynamic>{'code': 400, 'message': 'bad req'},
      });
      expect(bad.kind, AiProviderErrorKind.invalidResponse);
      final empty = await jsonError(<String, dynamic>{'choices': <dynamic>[]});
      expect(empty.kind, AiProviderErrorKind.emptyResponse);

      final textChoice = HttpAiProviderAdapter(
        client: MockClient(
          (_) async => _json(<String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{'text': 'legacy'},
            ],
          }),
        ),
      );
      expect(
        (await textChoice.send(
          _cfg(kind: AiProviderKind.groq),
          const AiRequest(prompt: 'x'),
        )).text,
        'legacy',
      );
    });

    test('OpenAI SSE: ошибки, flush, empty и timeout/network', () async {
      Future<AiProviderException> sseError(String body) async {
        final a = HttpAiProviderAdapter(
          client: MockClient((_) async => _sse(body)),
        );
        try {
          await a
              .stream(
                _cfg(kind: AiProviderKind.groq),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>();
        } on AiProviderException catch (e) {
          return e;
        }
        fail('ожидалась AiProviderException');
      }

      expect(
        (await sseError('data: {"error":{"code":429,"message":"limit"}}\n\n'))
            .kind,
        AiProviderErrorKind.rateLimited,
      );
      expect(
        (await sseError('data: {"error":{"code":403,"message":"no"}}\n\n'))
            .kind,
        AiProviderErrorKind.auth,
      );
      expect(
        (await sseError('data: {"error":"plain"}\n\n')).kind,
        AiProviderErrorKind.invalidResponse,
      );
      expect(
        (await sseError('data: [DONE]\n\n')).kind,
        AiProviderErrorKind.emptyResponse,
      );

      final flushAdapter = HttpAiProviderAdapter(
        client: MockClient(
          (_) async => _sse(
            'data: {"model":"m2","choices":[{"delta":{"content":"delta"}}],'
            '"usage":{"prompt_tokens":"5","completion_tokens":6}}\n\n'
            'data: bad-json\n\n'
            'data: {"choices":[{"delta":{"content":"flush"}}]}',
          ),
        ),
      );
      final chunks = await flushAdapter
          .stream(_cfg(kind: AiProviderKind.groq), const AiRequest(prompt: 'x'))
          .toList();
      expect(
        chunks.where((c) => c.delta.isNotEmpty).map((c) => c.delta).toList(),
        <String>['delta', 'flush'],
      );
      expect(chunks.last.modelId, 'm2');
      expect(chunks.last.promptTokens, 5);
      expect(chunks.last.completionTokens, 6);

      final timeoutAdapter = HttpAiProviderAdapter(
        client: MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            StreamController<List<int>>().stream,
            200,
            headers: const <String, String>{
              'content-type': 'text/event-stream',
            },
          );
        }),
      );
      await expectLater(
        timeoutAdapter
            .stream(
              _cfg(
                kind: AiProviderKind.groq,
                timeout: const Duration(milliseconds: 60),
              ),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.timeout,
          ),
        ),
      );

      final networkAdapter = HttpAiProviderAdapter(
        client: MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            Stream<List<int>>.error(const SocketException('reset')),
            200,
            headers: const <String, String>{
              'content-type': 'text/event-stream',
            },
          );
        }),
      );
      await expectLater(
        networkAdapter
            .stream(
              _cfg(kind: AiProviderKind.groq),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.network,
          ),
        ),
      );
    });

    test('Ollama NDJSON: images/system/usage/error/flush и таймауты', () async {
      Map<String, dynamic>? bodySent;
      final adapter = HttpAiProviderAdapter(
        client: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer oll-key');
          bodySent = jsonDecode(
            utf8.decode(request.bodyBytes),
          ) as Map<String, dynamic>;
          return http.Response.bytes(
            utf8.encode(
              '\n{"message":{"content":"При"},"done":false}\n'
              'bad-json\n'
              '{"message":{"content":"вет"},"done":false}\n'
              '{"message":{"content":"!"},"done":true,'
              '"prompt_eval_count":"9","eval_count":4}\n',
            ),
            200,
            headers: const <String, String>{
              'content-type': 'application/x-ndjson',
            },
          );
        }),
      );
      final chunks = await adapter
          .stream(
            _cfg(
              id: 'o',
              kind: AiProviderKind.ollama,
              endpoint: 'http://127.0.0.1:1/',
            ),
            AiRequest(
              prompt: 'hi',
              system: 'sys',
              history: const <AiChatTurn>[
                AiChatTurn(role: 'assistant', content: 'a'),
                AiChatTurn(role: 'user', content: 'u'),
              ],
              images: <PrivacyImageInput>[
                PrivacyImageInput(
                  bytes: Uint8List.fromList(<int>[1, 2]),
                  mimeType: 'image/png',
                ),
              ],
            ),
            apiKey: 'oll-key',
          )
          .toList();
      expect(
        chunks.where((c) => c.delta.isNotEmpty).map((c) => c.delta).toList(),
        <String>['При', 'вет', '!'],
      );
      expect(chunks.last.promptTokens, 9);
      expect(chunks.last.completionTokens, 4);
      final messages = bodySent!['messages'] as List;
      expect((messages.first as Map)['role'], 'system');
      expect((messages.last as Map)['images'], isA<List>());

      final flushAdapter = HttpAiProviderAdapter(
        client: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode('{"message":{"content":"хвост"},"done":false}'),
            200,
          ),
        ),
      );
      final flushed = await flushAdapter
          .stream(
            _cfg(kind: AiProviderKind.ollama),
            const AiRequest(prompt: 'x'),
          )
          .toList();
      expect(flushed.first.delta, 'хвост');

      final errAdapter = HttpAiProviderAdapter(
        client: MockClient(
          (_) async => http.Response('{"error":"model not found"}\n', 200),
        ),
      );
      await expectLater(
        errAdapter
            .stream(
              _cfg(kind: AiProviderKind.ollama),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>()
              .having((e) => e.kind, 'kind', AiProviderErrorKind.serverError)
              .having((e) => e.message, 'message', contains('model not found')),
        ),
      );

      final emptyAdapter = HttpAiProviderAdapter(
        client: MockClient((_) async => http.Response('\n', 200)),
      );
      await expectLater(
        emptyAdapter
            .stream(
              _cfg(kind: AiProviderKind.ollama),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.emptyResponse,
          ),
        ),
      );

      final timeoutAdapter = HttpAiProviderAdapter(
        client: MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            StreamController<List<int>>().stream,
            200,
          );
        }),
      );
      await expectLater(
        timeoutAdapter
            .stream(
              _cfg(
                kind: AiProviderKind.ollama,
                timeout: const Duration(milliseconds: 60),
              ),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.timeout,
          ),
        ),
      );

      final networkAdapter = HttpAiProviderAdapter(
        client: MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            Stream<List<int>>.error(StateError('reset')),
            200,
          );
        }),
      );
      await expectLater(
        networkAdapter
            .stream(
              _cfg(kind: AiProviderKind.ollama),
              const AiRequest(prompt: 'x'),
            )
            .drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.network,
          ),
        ),
      );
    });

    test(
      'HTTP-статусы, извлечение ошибок, Retry-After и транспортные исключения',
      () async {
        Future<AiProviderException> statusError(
          int status, {
          String body = '',
          Map<String, String> headers = const <String, String>{},
          AiProviderKind kind = AiProviderKind.groq,
        }) async {
          final a = HttpAiProviderAdapter(
            client: MockClient(
              (_) async => http.Response(
                body,
                status,
                headers: <String, String>{
                  'content-type': 'application/json',
                  ...headers,
                },
              ),
            ),
          );
          try {
            await a
                .stream(_cfg(kind: kind), const AiRequest(prompt: 'x'))
                .drain<void>();
          } on AiProviderException catch (e) {
            return e;
          }
          fail('ожидалась AiProviderException');
        }

        final auth = await statusError(
          401,
          body: '{"error":{"message":"bad key"}}',
        );
        expect(auth.kind, AiProviderErrorKind.auth);
        expect(auth.message, contains('bad key'));
        expect((await statusError(403)).kind, AiProviderErrorKind.auth);
        expect((await statusError(408)).kind, AiProviderErrorKind.timeout);
        final server = await statusError(500, body: '{"error":"crash"}');
        expect(server.kind, AiProviderErrorKind.serverError);
        expect(server.message, contains('crash'));
        final messageField = await statusError(400, body: '{"message":"oops"}');
        expect(messageField.kind, AiProviderErrorKind.invalidResponse);
        expect(messageField.message, contains('oops'));
        final plain = await statusError(422, body: 'plain failure text');
        expect(plain.message, contains('plain failure text'));
        final longPlain = await statusError(418, body: 'x' * 300);
        expect(longPlain.message, contains('x' * 100));
        final emptyBody = await statusError(400);
        expect(emptyBody.message, 'HTTP 400: ошибка запроса');
        final retry = await statusError(
          429,
          body: '{"error":{"message":"slow"}}',
          headers: const <String, String>{'retry-after': '42'},
        );
        expect(retry.kind, AiProviderErrorKind.rateLimited);
        expect(retry.retryAfter, const Duration(seconds: 42));
        final badRetry = await statusError(
          429,
          headers: const <String, String>{'retry-after': 'soon'},
        );
        expect(badRetry.retryAfter, isNull);
        final negRetry = await statusError(
          429,
          headers: const <String, String>{'retry-after': '-5'},
        );
        expect(negRetry.retryAfter, isNull);

        Future<AiProviderException> thrown(Object error) async {
          final a = HttpAiProviderAdapter(
            client: MockClient((_) async => throw error),
          );
          try {
            await a
                .stream(
                  _cfg(kind: AiProviderKind.groq),
                  const AiRequest(prompt: 'x'),
                )
                .drain<void>();
          } on AiProviderException catch (e) {
            return e;
          }
          fail('ожидалась AiProviderException');
        }

        final socket = await thrown(const SocketException('no route'));
        expect(socket.kind, AiProviderErrorKind.network);
        expect(socket.message, contains('Сетевая ошибка'));
        final client = await thrown(http.ClientException('offline'));
        expect(client.kind, AiProviderErrorKind.network);
        expect(client.message, contains('offline'));
        final generic = await thrown(StateError('weird'));
        expect(generic.kind, AiProviderErrorKind.network);

        final timeoutClient = HttpAiProviderAdapter(
          client: MockClient((_) async {
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return _json(<String, dynamic>{'ok': true});
          }),
        );
        await expectLater(
          timeoutClient
              .stream(
                _cfg(
                  kind: AiProviderKind.groq,
                  timeout: const Duration(milliseconds: 40),
                ),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.timeout,
            ),
          ),
        );

        final missingEndpoint = HttpAiProviderAdapter(
          client: MockClient((request) async {
            fail('HTTP не должен вызываться для пустого endpoint');
          }),
        );
        await expectLater(
          missingEndpoint
              .stream(
                _cfg(kind: AiProviderKind.customOpenAi),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.notConfigured,
            ),
          ),
        );
        await expectLater(
          missingEndpoint
              .stream(
                _cfg(kind: AiProviderKind.customOpenAi),
                const AiRequest(prompt: 'x'),
              )
              .drain<void>(),
          throwsA(isA<AiProviderException>()),
        );
      },
    );

    test('checkHealth: все провайдеры, ошибки и Telegram-бот', () async {
      final noTransport = HttpAiProviderAdapter();
      final botCfg = _cfg(kind: AiProviderKind.telegramBot, botUsername: '');
      final downNoBot = await noTransport.checkHealth(botCfg);
      expect(downNoBot.status, AiHealthStatus.down);
      expect(downNoBot.message, contains('Telegram'));

      final botTransport = _FakeBotTransport();
      final botAdapter = HttpAiProviderAdapter(telegramTransport: botTransport);
      final okBot = await botAdapter.checkHealth(
        _cfg(kind: AiProviderKind.telegramBot, botUsername: '@my_bot'),
      );
      expect(okBot.status, AiHealthStatus.ok);
      botTransport.available = false;
      final downBot = await botAdapter.checkHealth(
        _cfg(kind: AiProviderKind.telegramBot, botUsername: 'my_bot'),
      );
      expect(downBot.status, AiHealthStatus.down);
      expect(downBot.message, contains('недоступен'));
      botTransport.pingThrows = true;
      final errBot = await botAdapter.checkHealth(
        _cfg(kind: AiProviderKind.telegramBot, botUsername: 'my_bot'),
      );
      expect(errBot.status, AiHealthStatus.down);
      expect(errBot.message, contains('ping failed'));

      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/models') &&
            request.url.host.contains('googleapis')) {
          return _json(<String, dynamic>{
            'models': <dynamic>[
              <String, dynamic>{'name': 'models/gemini-a'},
              <String, dynamic>{'name': 'models/'},
              123,
            ],
          });
        }
        if (request.url.path == '/api/tags') {
          return _json(<String, dynamic>{
            'models': <dynamic>[
              <String, dynamic>{'name': 'qwen'},
              <String, dynamic>{'model': 'gemma'},
              <String, dynamic>{'name': ' '},
              'bad',
            ],
          });
        }
        if (request.url.path.endsWith('/v1/models')) {
          return _json(<String, dynamic>{
            'data': <dynamic>[
              <String, dynamic>{'id': 'm1'},
              <String, dynamic>{'id': 5},
            ],
          });
        }
        if (request.url.path == '/status429/models') {
          return http.Response('limit', 429);
        }
        if (request.url.path == '/status401/models') {
          return http.Response('auth', 401);
        }
        if (request.url.path == '/status500/models') {
          return http.Response('err', 500);
        }
        if (request.url.path == '/not-json/models') {
          return http.Response('<xml/>', 200);
        }
        if (request.url.path == '/slow/models') {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          return http.Response('{}', 200);
        }
        if (request.url.path == '/throw/models') {
          throw const SocketException('health down');
        }
        return _json(<String, dynamic>{'data': <dynamic>[]});
      });
      final adapter = HttpAiProviderAdapter(client: client);

      final gemini = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.gemini),
        apiKey: 'k',
      );
      expect(gemini.status, AiHealthStatus.ok);
      expect(gemini.models, <String>['gemini-a']);
      expect(requests.last.headers['x-goog-api-key'], 'k');

      final ollama = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.ollama, endpoint: 'http://127.0.0.1:9'),
      );
      expect(ollama.models, <String>['qwen', 'gemma']);

      final openai = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.groq, endpoint: 'http://127.0.0.1:9/v1'),
        apiKey: 'k2',
      );
      expect(openai.models, <String>['m1']);
      expect(requests.last.headers['authorization'], 'Bearer k2');

      final missingKey = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.gemini),
      );
      expect(missingKey.status, AiHealthStatus.down);
      expect(missingKey.message, contains('API-ключ'));

      final noEndpoint = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.customOpenAi),
      );
      expect(noEndpoint.status, AiHealthStatus.down);
      expect(noEndpoint.message, contains('Endpoint'));

      expect(
        (await adapter.checkHealth(
          _cfg(kind: AiProviderKind.groq, endpoint: 'http://h/status429'),
          apiKey: 'k',
        )).status,
        AiHealthStatus.degraded,
      );
      expect(
        (await adapter.checkHealth(
          _cfg(kind: AiProviderKind.groq, endpoint: 'http://h/status401'),
          apiKey: 'k',
        )).status,
        AiHealthStatus.down,
      );
      expect(
        (await adapter.checkHealth(
          _cfg(kind: AiProviderKind.groq, endpoint: 'http://h/status500'),
          apiKey: 'k',
        )).status,
        AiHealthStatus.down,
      );
      final badBody = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.groq, endpoint: 'http://h/not-json'),
        apiKey: 'k',
      );
      expect(badBody.models, isEmpty);
      final timedOut = await adapter.checkHealth(
        _cfg(
          kind: AiProviderKind.groq,
          endpoint: 'http://h/slow',
          timeout: const Duration(milliseconds: 40),
        ),
        apiKey: 'k',
      );
      expect(timedOut.status, AiHealthStatus.down);
      expect(timedOut.message, contains('Таймаут'));
      final thrown = await adapter.checkHealth(
        _cfg(kind: AiProviderKind.groq, endpoint: 'http://h/throw'),
        apiKey: 'k',
      );
      expect(thrown.status, AiHealthStatus.down);
      expect(thrown.message, contains('health down'));
    });

    test(
      'Telegram-бот: ошибки конфигурации, фильтры, таймаут и отмена',
      () async {
        final noTransport = HttpAiProviderAdapter(
          telegramDebounce: const Duration(milliseconds: 10),
        );
        await expectLater(
          noTransport
              .stream(
                _cfg(kind: AiProviderKind.telegramBot, botUsername: 'bot'),
                const AiRequest(prompt: 'q'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.notConfigured,
            ),
          ),
        );
        final noBot = HttpAiProviderAdapter(
          telegramTransport: _FakeBotTransport(),
        );
        await expectLater(
          noBot
              .stream(
                _cfg(kind: AiProviderKind.telegramBot, botUsername: '  '),
                const AiRequest(prompt: 'q'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.notConfigured,
            ),
          ),
        );

        final transport = _FakeBotTransport();
        final adapter = HttpAiProviderAdapter(
          telegramTransport: transport,
          telegramDebounce: const Duration(milliseconds: 20),
        );
        final chunks = <AiAdapterChunk>[];
        final done = Completer<void>();
        final sub = adapter
            .stream(
              _cfg(
                kind: AiProviderKind.telegramBot,
                botUsername: '@bot',
                timeout: const Duration(seconds: 1),
              ),
              const AiRequest(prompt: 'q'),
            )
            .listen(
              (c) {
                chunks.add(c);
                if (c.done && !done.isCompleted) {
                  done.complete();
                }
              },
              onError: (Object error) {
                if (!done.isCompleted) {
                  done.completeError(error);
                }
              },
            );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final c = transport.controller!;
        c.add(
          const TelegramBotMessage(
            botUsername: 'bot',
            id: 'ignored1',
            text: 'service',
            isService: true,
            isFinal: true,
          ),
        );
        c.add(
          const TelegramBotMessage(
            botUsername: 'bot',
            id: 'ignored2',
            text: 'other',
            fromBot: false,
            isFinal: true,
          ),
        );
        c.add(
          const TelegramBotMessage(
            botUsername: 'other_bot',
            id: 'ignored3',
            text: 'foreign',
            isFinal: true,
          ),
        );
        c.add(
          const TelegramBotMessage(
            botUsername: 'bot',
            id: 'ignored4',
            text: '<b></b>',
            isFinal: true,
          ),
        );
        c.add(
          const TelegramBotMessage(
            botUsername: 'bot',
            text: 'Часть ∎',
            isFinal: true,
          ),
        );
        await done.future.timeout(const Duration(seconds: 2));
        await sub.cancel();
        expect(
          chunks.where((x) => x.delta.isNotEmpty).map((x) => x.delta).join(),
          'Часть',
        );
        expect(chunks.last.done, isTrue);
        expect(chunks.last.modelId, 'telegram-bot');

        // Таймаут с частичным текстом завершается успешно.
        final t2 = _FakeBotTransport();
        final a2 = HttpAiProviderAdapter(
          telegramTransport: t2,
          telegramDebounce: const Duration(seconds: 5),
        );
        final f2 = a2.send(
          _cfg(
            kind: AiProviderKind.telegramBot,
            botUsername: 'bot',
            timeout: const Duration(milliseconds: 80),
          ),
          const AiRequest(prompt: 'q'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        t2.controller!.add(
          const TelegramBotMessage(
            botUsername: 'bot',
            id: 'x',
            text: 'частично',
          ),
        );
        final r2 = await f2.timeout(const Duration(seconds: 2));
        expect(r2.text, 'частично');
        await t2.controller!.close();

        // Ошибка sendQuery маппится в network.
        final t3 = _FakeBotTransport()..sendError = StateError('send failed');
        final a3 = HttpAiProviderAdapter(
          telegramTransport: t3,
          telegramDebounce: const Duration(milliseconds: 10),
        );
        await expectLater(
          a3
              .stream(
                _cfg(
                  kind: AiProviderKind.telegramBot,
                  botUsername: 'bot',
                  timeout: const Duration(seconds: 1),
                ),
                const AiRequest(prompt: 'q'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>()
                .having((e) => e.kind, 'kind', AiProviderErrorKind.network)
                .having((e) => e.message, 'message', contains('send failed')),
          ),
        );

        // Ошибка потока обновлений.
        final custom = _ErrorStreamTransport();
        final a4 = HttpAiProviderAdapter(telegramTransport: custom);
        await expectLater(
          a4
              .stream(
                _cfg(
                  kind: AiProviderKind.telegramBot,
                  botUsername: 'bot',
                  timeout: const Duration(seconds: 1),
                ),
                const AiRequest(prompt: 'q'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.network,
            ),
          ),
        );

        // onDone без сообщений -> emptyResponse.
        final closed = _ClosedStreamTransport();
        final a5 = HttpAiProviderAdapter(telegramTransport: closed);
        await expectLater(
          a5
              .stream(
                _cfg(
                  kind: AiProviderKind.telegramBot,
                  botUsername: 'bot',
                  timeout: const Duration(seconds: 1),
                ),
                const AiRequest(prompt: 'q'),
              )
              .drain<void>(),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.emptyResponse,
            ),
          ),
        );
      },
    );
  });

  group('AiRouterEngine v6: CRUD, fallback и health', () {
    late AppDatabase db;
    late InMemorySecretStore secrets;
    late AiRouterEngine router;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      secrets = InMemorySecretStore();
      router = AiRouterEngine(db: db, secretStore: secrets);
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'CRUD: авто-id/имя, очистка и ротация ключей, импорт/экспорт',
      () async {
        final saved = await router.saveProvider(
          const AiProviderConfig(
            id: '  ',
            kind: AiProviderKind.groq,
            name: '   ',
            endpoint: '  ',
            botUsername: ' ',
            modelId: ' ',
          ),
          apiKey: '  sk-first  ',
        );
        expect(saved.id, startsWith('prov_'));
        expect(saved.name, 'Groq');
        expect(saved.endpoint, isNull);
        expect(saved.botUsername, isNull);
        expect(saved.modelId, isNull);
        expect(saved.apiKeySecretRef, isNotNull);
        expect(secrets.snapshot[saved.apiKeySecretRef!], 'sk-first');
        expect(await router.readProviderApiKey(saved.id), 'sk-first');

        final cleared = await router.saveProvider(saved, apiKey: '   ');
        expect(cleared.apiKeySecretRef, isNull);
        expect(secrets.snapshot.containsKey(saved.apiKeySecretRef!), isFalse);
        expect(await router.readProviderApiKey(saved.id), isNull);

        // Существующая ссылка на ключ сохраняется при повторном сохранении.
        final withRef = await router.saveProvider(
          const AiProviderConfig(
            id: 'rot',
            kind: AiProviderKind.gemini,
            name: 'G',
            apiKeySecretRef: 'old-ref',
          ),
          apiKey: 'old-key',
        );
        expect(withRef.apiKeySecretRef, 'old-ref');
        expect(secrets.snapshot['old-ref'], 'old-key');
        final rotated = await router.saveProvider(
          withRef.copyWith(apiKeySecretRef: 'new-ref'),
          apiKey: 'new-key',
        );
        expect(rotated.apiKeySecretRef, 'old-ref');
        expect(secrets.snapshot['old-ref'], 'new-key');
        expect(secrets.snapshot.containsKey('new-ref'), isFalse);
        await router.deleteProviderApiKey('rot');
        expect(await router.readProviderApiKey('rot'), isNull);
        expect(await router.getProvider('rot'), isNotNull);
        await router.deleteProviderApiKey('does-not-exist');
        await router.deleteProvider('does-not-exist');

        final second = await router.saveProvider(
          const AiProviderConfig(
            id: 'disabled',
            kind: AiProviderKind.ollama,
            name: 'O',
            enabled: false,
            rateLimitPerMinute: 0,
          ),
        );
        expect(second.rateLimitPerMinute, 1);
        expect(await router.listProviders(enabledOnly: true), hasLength(2));
        expect(await router.getFallbackChain(), hasLength(2));

        await router.setActiveProvider('rot');
        expect(await router.activeProviderId(), 'rot');
        await router.setActiveProvider('   ');
        expect(await router.activeProviderId(), isNull);
        await router.setActiveProvider(null);
        expect(await router.routingMode(), 'fallback');
        await router.setRoutingMode('');
        expect(await router.routingMode(), 'fallback');

        await expectLater(
          router.importProvidersJson('{"not":"list"}'),
          throwsFormatException,
        );
        final imported = await router.importProvidersJson(
          jsonEncode(<dynamic>[
            'skip',
            <String, dynamic>{'id': '', 'kind': 'groq'},
            <String, dynamic>{
              'id': 'imp-1',
              'kind': 'ollama',
              'name': 'Imported',
              'endpoint': 'http://127.0.0.1:11434',
              'priority': 5,
              'rateLimitPerMinute': 4,
              'enabled': true,
            },
          ]),
        );
        expect(imported, 1);
        final imp = await router.getProvider('imp-1');
        expect(imp, isNotNull);
        expect(imp!.kind, AiProviderKind.ollama);
        expect(imp.apiKeySecretRef, isNull);
        final exported = await router.exportProvidersJson();
        expect(exported, contains('imp-1'));
        expect(exported, isNot(contains('new-key')));
      },
    );

    test('generate: нет провайдеров, отмена, нет ключа, preferred и ошибки адаптера', () async {
      await expectLater(
        router.generate(const AiRequest(prompt: 'x')),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.notConfigured,
          ),
        ),
      );
      await expectLater(
        router.stream(const AiRequest(prompt: 'x')).drain<void>(),
        throwsA(isA<AiProviderException>()),
      );

      final cancelled = AiCancellationToken()..cancel();
      await expectLater(
        router.generate(AiRequest(prompt: 'x', token: cancelled)),
        throwsA(isA<AiRequestCancelledException>()),
      );
      await expectLater(
        router.stream(AiRequest(prompt: 'x', token: cancelled)).drain<void>(),
        throwsA(isA<AiRequestCancelledException>()),
      );

      await router.saveProvider(
        const AiProviderConfig(
          id: 'nokey',
          kind: AiProviderKind.gemini,
          name: 'NoKey',
          priority: 10,
        ),
      );
      await router.privacyGate.setCloudConsent(true);
      await expectLater(
        router.generate(const AiRequest(prompt: 'x')),
        throwsA(
          isA<AiProviderException>()
              .having((e) => e.kind, 'kind', AiProviderErrorKind.notConfigured)
              .having((e) => e.message, 'message', contains('API-ключ')),
        ),
      );
      expect(router.stats.forProvider('nokey').failures, 1);
      final row = await (db.select(
        db.aiProviders,
      )..where((t) => t.id.equals('nokey'))).getSingle();
      expect(row.lastStatus, 'down');
      await expectLater(
        router.stream(const AiRequest(prompt: 'x')).drain<void>(),
        throwsA(isA<AiProviderException>()),
      );

      // Preferred-провайдер поднимается в начало цепочки.
      final pA = _Adapter(text: 'A');
      final pB = _Adapter(text: 'B');
      final engine = AiRouterEngine(
        db: db,
        secretStore: secrets,
        adapters: <AiProviderKind, AiProviderAdapter>{AiProviderKind.groq: pA},
        providerAdapters: <String, AiProviderAdapter>{'pb': pB},
      );
      await engine.privacyGate.setCloudConsent(true);
      await engine.deleteProvider('nokey');
      await engine.saveProvider(
        const AiProviderConfig(
          id: 'pa',
          kind: AiProviderKind.groq,
          name: 'A',
          priority: 10,
        ),
        apiKey: 'k',
      );
      await engine.saveProvider(
        const AiProviderConfig(
          id: 'pb',
          kind: AiProviderKind.cerebras,
          name: 'B',
          priority: 20,
        ),
        apiKey: 'k',
      );
      final pref = await engine.generate(
        const AiRequest(prompt: 'x'),
        preferredProviderId: 'pb',
      );
      expect(pref.providerId, 'pb');
      expect(pref.text, 'B');

      // TimeoutException и произвольная ошибка маппятся в AiProviderException.
      final mixedDb = AppDatabase(NativeDatabase.memory());
      addTearDown(mixedDb.close);
      final timeoutAdapter = _Adapter(
        onSend: (c, r, k) async => throw TimeoutException('slow'),
      );
      final genericAdapter = _Adapter(text: 'G');
      final mixed = AiRouterEngine(
        db: mixedDb,
        secretStore: secrets,
        providerAdapters: <String, AiProviderAdapter>{
          'timeout': timeoutAdapter,
          'generic': genericAdapter,
        },
      );
      await mixed.privacyGate.setCloudConsent(true);
      await mixed.saveProvider(
        const AiProviderConfig(
          id: 'timeout',
          kind: AiProviderKind.groq,
          name: 'T',
          priority: 1,
        ),
        apiKey: 'k',
      );
      await mixed.saveProvider(
        const AiProviderConfig(
          id: 'generic',
          kind: AiProviderKind.groq,
          name: 'G',
          priority: 2,
        ),
        apiKey: 'k',
      );
      final fallback = await mixed.generate(const AiRequest(prompt: 'x'));
      expect(fallback.providerId, 'generic');
      expect(fallback.fallbackCount, 1);
      expect(mixed.stats.forProvider('timeout').lastError, contains('Таймаут'));
      expect(mixed.stats.forProvider('generic').successes, 1);
      expect(mixed.stats.totalFallbacks, 1);
      expect(mixed.stats.averageLatencyMs, greaterThanOrEqualTo(0));

      // Все недоступны: ошибка lastError и totalFailures.
      final onlyDb = AppDatabase(NativeDatabase.memory());
      addTearDown(onlyDb.close);
      final onlyErr = AiRouterEngine(
        db: onlyDb,
        secretStore: secrets,
        providerAdapters: <String, AiProviderAdapter>{
          'timeout': timeoutAdapter,
        },
      );
      await onlyErr.privacyGate.setCloudConsent(true);
      await onlyErr.saveProvider(
        const AiProviderConfig(
          id: 'timeout',
          kind: AiProviderKind.groq,
          name: 'T',
        ),
        apiKey: 'k',
      );
      await expectLater(
        onlyErr.generate(const AiRequest(prompt: 'x')),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.timeout,
          ),
        ),
      );
      expect(onlyErr.stats.totalFailures, 1);
    });

    test('generate/stream: privacy-блок, rate-limit, пустой поток и mid-stream отмена', () async {
      final rejected = _Adapter(
        onStream: (c, r, k) async* {
          yield const AiAdapterChunk(delta: 'first');
          throw StateError('mid-stream');
        },
      );
      final good = _Adapter(
        onStream: (c, r, k) async* {
          yield const AiAdapterChunk(
            delta: 'ok',
            promptTokens: 2,
            completionTokens: 1,
            modelId: 'm-good',
          );
          yield const AiAdapterChunk(done: true);
        },
      );
      final empty = _Adapter(
        onStream: (c, r, k) async* {
          yield const AiAdapterChunk(delta: '   ');
          yield const AiAdapterChunk(done: true);
        },
      );
      final failingBeforeChunk = _Adapter(
        onStream: (c, r, k) async* {
          throw StateError('before-chunk');
        },
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'cloud',
          kind: AiProviderKind.gemini,
          name: 'Cloud',
          priority: 1,
          rateLimitPerMinute: 1,
        ),
        apiKey: 'k',
      );
      final engine = AiRouterEngine(
        db: db,
        secretStore: secrets,
        providerAdapters: <String, AiProviderAdapter>{
          'cloud': rejected,
          'cloud2': failingBeforeChunk,
          'good': good,
          'empty': empty,
        },
      );
      await engine.privacyGate.setCloudConsent(true);
      await engine.saveProvider(
        const AiProviderConfig(
          id: 'cloud2',
          kind: AiProviderKind.groq,
          name: 'Cloud2',
          priority: 2,
        ),
        apiKey: 'k',
      );
      await engine.saveProvider(
        const AiProviderConfig(
          id: 'good',
          kind: AiProviderKind.groq,
          name: 'Good',
          priority: 3,
        ),
        apiKey: 'k',
      );
      await engine.saveProvider(
        const AiProviderConfig(
          id: 'empty',
          kind: AiProviderKind.groq,
          name: 'Empty',
          priority: 4,
        ),
        apiKey: 'k',
      );

      final streamChunks = await engine
          .stream(const AiRequest(prompt: 'x'))
          .toList();
      expect(
        streamChunks
            .where((c) => c.delta.isNotEmpty)
            .map((c) => c.delta)
            .toList(),
        <String>['first', 'ok'],
      );
      expect(streamChunks.last.done, isTrue);
      expect(streamChunks.last.modelId, 'm-good');
      expect(engine.stats.forProvider('cloud').failures, 1);
      expect(engine.stats.forProvider('cloud2').failures, 1);
      expect(engine.stats.forProvider('cloud').lastError, isNotNull);
      expect(engine.stats.forProvider('good').successes, 1);
      expect(engine.stats.totalRequests, 1);

      Future<AiRouterEngine> freshEngine({
        Map<String, AiProviderAdapter> adapters =
            const <String, AiProviderAdapter>{},
        InMemorySecretStore? store,
        DateTime Function()? now,
      }) async {
        final localDb = AppDatabase(NativeDatabase.memory());
        addTearDown(localDb.close);
        final result = AiRouterEngine(
          db: localDb,
          secretStore: store ?? InMemorySecretStore(),
          providerAdapters: adapters,
          now: now,
        );
        await result.privacyGate.setCloudConsent(true);
        return result;
      }

      // Поток без текста завершается emptyResponse.
      final emptyEngine = await freshEngine(adapters: {'e': empty});
      await emptyEngine.saveProvider(
        const AiProviderConfig(id: 'e', kind: AiProviderKind.groq, name: 'E'),
        apiKey: 'k',
      );
      await expectLater(
        emptyEngine.stream(const AiRequest(prompt: 'x')).drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.emptyResponse,
          ),
        ),
      );

      // Отмена токеном посреди потока.
      final cancelToken = AiCancellationToken();
      final slow = _Adapter(
        onStream: (c, r, k) async* {
          yield const AiAdapterChunk(delta: 'one');
          cancelToken.cancel();
          yield const AiAdapterChunk(delta: 'two');
        },
      );
      final cancelEngine = await freshEngine(adapters: {'slow': slow});
      await cancelEngine.saveProvider(
        const AiProviderConfig(
          id: 'slow',
          kind: AiProviderKind.groq,
          name: 'S',
        ),
        apiKey: 'k',
      );
      await expectLater(
        cancelEngine
            .stream(AiRequest(prompt: 'x', token: cancelToken))
            .drain<void>(),
        throwsA(isA<AiRequestCancelledException>()),
      );

      // stream: нет ключа у всех + rate limit исчерпан.
      final noKeyEngine = await freshEngine(store: InMemorySecretStore());
      await noKeyEngine.saveProvider(
        const AiProviderConfig(
          id: 'nokey',
          kind: AiProviderKind.gemini,
          name: 'N',
        ),
      );
      await expectLater(
        noKeyEngine.stream(const AiRequest(prompt: 'x')).drain<void>(),
        throwsA(
          isA<AiProviderException>()
              .having((e) => e.kind, 'kind', AiProviderErrorKind.notConfigured)
              .having((e) => e.message, 'message', contains('API-ключ')),
        ),
      );

      final now = DateTime.utc(2026, 5, 1, 12);
      final limited = _Adapter(text: 'limited');
      final rateEngine = await freshEngine(
        adapters: {'lim': limited},
        now: () => now,
      );
      await rateEngine.saveProvider(
        const AiProviderConfig(
          id: 'lim',
          kind: AiProviderKind.groq,
          name: 'L',
          rateLimitPerMinute: 1,
        ),
        apiKey: 'k',
      );
      final first = await rateEngine
          .stream(const AiRequest(prompt: '1'))
          .toList();
      expect(first.last.done, isTrue);
      await expectLater(
        rateEngine.stream(const AiRequest(prompt: '2')).drain<void>(),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.rateLimited,
          ),
        ),
      );
      expect(rateEngine.stats.forProvider('lim').rateLimited, 1);

      // generate со stream=true и отменой после первого чанка.
      final genToken = AiCancellationToken();
      final genStream = _Adapter(
        onStream: (c, r, k) async* {
          yield const AiAdapterChunk(delta: 'a');
          genToken.cancel();
          yield const AiAdapterChunk(delta: 'b');
        },
      );
      final genEngine = await freshEngine(adapters: {'gs': genStream});
      await genEngine.saveProvider(
        const AiProviderConfig(id: 'gs', kind: AiProviderKind.groq, name: 'GS'),
        apiKey: 'k',
      );
      await expectLater(
        genEngine.generate(
          AiRequest(prompt: 'x', stream: true, token: genToken),
        ),
        throwsA(isA<AiRequestCancelledException>()),
      );
    });

    test('health/статистика/локальные модели: остаточные ветки', () async {
      await expectLater(
        router.checkProviderHealth('missing'),
        throwsA(
          isA<AiProviderException>()
              .having((e) => e.kind, 'kind', AiProviderErrorKind.notConfigured)
              .having((e) => e.providerId, 'providerId', 'missing'),
        ),
      );
      await router.saveProvider(
        const AiProviderConfig(id: 'h', kind: AiProviderKind.groq, name: 'H'),
        apiKey: 'k',
      );
      final throwing = _Adapter(healthError: TimeoutException('slow'));
      final engine = AiRouterEngine(
        db: db,
        secretStore: secrets,
        providerAdapters: <String, AiProviderAdapter>{'h': throwing},
      );
      final health = await engine.ping('h');
      expect(health.status, AiHealthStatus.down);
      expect(health.message, contains('Таймаут'));
      expect(engine.stats.forProvider('h').lastError, contains('Таймаут'));
      final row = await (db.select(
        db.aiProviders,
      )..where((t) => t.id.equals('h'))).getSingle();
      expect(row.lastStatus, 'down');
      expect(row.lastError, contains('Таймаут'));

      final stats = engine.stats;
      final providerStats = stats.forProvider('h');
      providerStats.promptTokens = 3;
      providerStats.completionTokens = 4;
      expect(providerStats.totalTokens, 7);
      expect(providerStats.averageLatencyMs, 0);
      expect(stats.provider('alias'), isA<AiProviderStats>());
      expect(stats.toJson()['providers'], isA<Map>());
      expect(stats.providers, isA<Map<String, AiProviderStats>>());
      expect(
        () => stats.providers['new'] = AiProviderStats(),
        throwsUnsupportedError,
      );
      stats.reset();
      expect(stats.totalRequests, 0);
      expect(stats.providers, isEmpty);
      await engine.saveProvider(
        const AiProviderConfig(id: 'h2', kind: AiProviderKind.groq, name: 'H2'),
        apiKey: 'k',
      );
      await engine.setActiveProvider('h');
      expect(await engine.listProviders(enabledOnly: true), hasLength(2));

      // LocalModelManager и модели.
      const manager = LocalModelManager();
      final gemma = LocalModelCatalog.byId('gemma-3-12b-q4_k_m')!;
      expect(LocalModelCatalog.byId('unknown'), isNull);
      expect(
        LocalModelCatalog.byId(gemma.displayName.toUpperCase()),
        same(gemma),
      );
      expect(
        LocalModelCatalog.forPlatform(visionOnly: true)
            .every((m) => m.supportsVision && !m.androidFriendly),
        isTrue,
      );
      final cpuFallbackBad = manager.fallbackToCpu(
        gemma,
        budget: const HardwareBudget.windowsTarget(
          ramBytes: 4 * LocalModelCatalog.gib,
        ),
      );
      expect(cpuFallbackBad.fits, isFalse);
      expect(cpuFallbackBad.reason, 'oom_ram');
      final diskBad = manager.fallbackToCpu(
        gemma,
        budget: const HardwareBudget.windowsTarget(nvmeFreeBytes: 1),
      );
      expect(diskBad.reason, 'insufficient_disk');
      final noVram = manager.checkFit(
        gemma,
        budget: const HardwareBudget.windowsTarget(vramBytes: 0),
      );
      expect(noVram.mode, LocalModelRunMode.cpu);
      final cpuOnly = manager.checkFit(
        const LocalModelInfo(
          id: 'c',
          displayName: 'C',
          family: 'C',
          parametersBillions: 1,
          quantization: 'Q8_0',
          fileSizeBytes: 10,
          vramBytes: 10,
          ramBytes: 10,
          contextLength: 100,
          supportsVision: false,
          androidFriendly: false,
        ),
        budget: const HardwareBudget(
          vramBytes: 0,
          ramBytes: 1000,
          nvmeFreeBytes: 1000,
        ),
      );
      expect(cpuOnly.mode, LocalModelRunMode.cpu);
      expect(cpuOnly.recommendedQuantization, 'Q4_K_M');
      final custom = const LocalModelManager(
        catalog: <LocalModelInfo>[
          LocalModelInfo(
            id: 'tiny',
            displayName: 'Tiny',
            family: 'T',
            parametersBillions: 1,
            quantization: 'Q3_K_M',
            fileSizeBytes: 10,
            vramBytes: 10,
            ramBytes: 10,
            contextLength: 100,
            supportsVision: false,
            androidFriendly: false,
          ),
        ],
      );
      expect(custom.catalog, hasLength(1));
      final recs = custom.recommend(
        budget: const HardwareBudget(
          vramBytes: 1000,
          ramBytes: 1000,
          nvmeFreeBytes: 1000,
          platform: 'android',
        ),
        androidOnly: false,
        limit: 0,
      );
      expect(recs, hasLength(1));
      expect(gemma.toJson()['quantization'], 'Q4_K_M');
      final fitJson = manager
          .checkFit(gemma, budget: const HardwareBudget.windowsTarget())
          .toJson();
      expect(fitJson['mode'], 'partialOffload');
      expect(
        const HardwareBudget(
          vramBytes: 10,
          ramBytes: 10,
          nvmeFreeBytes: 10,
          vramOverheadBytes: 100,
        ).effectiveVramBytes,
        0,
      );
    });

    test(
      'LocalProviderDiscoveryService краевые ответы и HttpModelDownloader',
      () async {
        final discovery = LocalProviderDiscoveryService(
          client: MockClient((request) async {
            if (request.url.path.contains('api/tags')) {
              return _json(<String, dynamic>{
                'models': <dynamic>[
                  'bad',
                  <String, dynamic>{'name': ''},
                  <String, dynamic>{'model': 'm2', 'size': 'x'},
                ],
              });
            }
            return _json(<String, dynamic>{
              'data': <dynamic>[
                'bad',
                <String, dynamic>{'id': ' '},
                <String, dynamic>{'id': 'ok'},
              ],
            });
          }),
        );
        final ollama = await discovery.discoverOllama();
        expect(ollama.models.single.name, 'm2');
        expect(ollama.models.single.sizeBytes, isNull);
        final lm = await discovery.discoverLmStudio();
        expect(lm.models.single.name, 'ok');
        final invalid = LocalProviderDiscoveryService(
          client: MockClient((_) async => http.Response('not json', 200)),
        );
        final failed = await invalid.discoverAll();
        expect(failed.every((s) => !s.reachable && s.error != null), isTrue);

        final progress = ModelDownloadProgress(
          modelId: 'm',
          filePath: '/p',
          receivedBytes: 5,
          totalBytes: 10,
          done: true,
          resumed: true,
        );
        expect(progress.fraction, 0.5);
        expect(progress.percent, 50);
        expect(progress.toJson()['percent'], 50);
        const unknown = ModelDownloadProgress(
          modelId: 'm',
          filePath: '/p',
          receivedBytes: 5,
          totalBytes: 0,
        );
        expect(unknown.fraction, isNull);
        expect(unknown.percent, isNull);
        expect(
          const ModelDownloadException('code', 'msg').toString(),
          contains('code'),
        );

        final dir = await Directory.systemTemp.createTemp('lansync_v6_dl_');
        addTearDown(() => dir.delete(recursive: true));
        const model = LocalModelInfo(
          id: 'm',
          displayName: 'M',
          family: 'T',
          parametersBillions: 1,
          quantization: 'Q4',
          fileSizeBytes: 8,
          vramBytes: 1,
          ramBytes: 1,
          contextLength: 1024,
          supportsVision: false,
          androidFriendly: false,
          downloadUrl: 'https://example.test/m.gguf',
        );
        final target = '${dir.path}${Platform.pathSeparator}m.gguf';

        // Сеть и таймаут подключения.
        final net = HttpModelDownloader(
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        await expectLater(
          net.download(model, destinationPath: target).drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'network',
            ),
          ),
        );
        final slow = HttpModelDownloader(
          client: MockClient((_) async {
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return http.Response.bytes(<int>[1], 200);
          }),
          timeout: const Duration(milliseconds: 40),
        );
        await expectLater(
          slow.download(model, destinationPath: target).drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'timeout',
            ),
          ),
        );

        // Сервер игнорирует Range: 200 перезаписывает .part.
        final part = File('$target.part');
        await part.writeAsBytes(<int>[9, 9, 9]);
        final ignoreRange = HttpModelDownloader(
          client: MockClient((request) async {
            expect(request.headers['range'], 'bytes=3-');
            return http.Response.bytes(<int>[1, 2, 3, 4], 200);
          }),
        );
        final events = await ignoreRange
            .download(
              model,
              destinationPath: target,
              urlOverride: 'https://x/m',
            )
            .toList();
        expect(events.last.done, isTrue);
        expect(events.last.resumed, isFalse);
        expect(await File(target).readAsBytes(), <int>[1, 2, 3, 4]);

        // 206 с content-length суммирует существующий offset.
        await File(target).delete();
        await part.writeAsBytes(<int>[5, 6]);
        final resume206 = HttpModelDownloader(
          client: MockClient((request) async {
            expect(request.headers['range'], 'bytes=2-');
            return http.Response.bytes(
              <int>[7, 8, 9],
              206,
              headers: const <String, String>{'content-length': '3'},
            );
          }),
        );
        final resumed = await resume206
            .download(model, destinationPath: target)
            .toList();
        expect(resumed.last.resumed, isTrue);
        expect(resumed.last.totalBytes, 5);
        expect(await File(target).readAsBytes(), <int>[5, 6, 7, 8, 9]);

        // Отмена во время чтения потока.
        late final HttpModelDownloader cancelDownloader;
        cancelDownloader = HttpModelDownloader(
          client: MockClient.streaming((request, body) async {
            final controller = StreamController<List<int>>();
            controller.add(<int>[1]);
            Future<void>.delayed(const Duration(milliseconds: 30), () {
              cancelDownloader.cancel();
              controller.add(<int>[2]);
              controller.close();
            });
            return http.StreamedResponse(controller.stream, 200);
          }),
        );
        await expectLater(
          cancelDownloader
              .download(
                model,
                destinationPath: target,
                resume: false,
                urlOverride: 'https://x/m',
              )
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'cancelled',
            ),
          ),
        );
        expect(await File(target).exists(), isTrue);

        // Лимит без content-length превышается уже в потоке.
        final streamingLimit = HttpModelDownloader(
          client: MockClient.streaming((request, body) async {
            return http.StreamedResponse(
              Stream<List<int>>.value(<int>[1, 2, 3, 4]),
              200,
            );
          }),
        );
        await expectLater(
          streamingLimit
              .download(
                model,
                destinationPath: target,
                resume: false,
                maxBytes: 2,
                urlOverride: 'https://x/m',
              )
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'limit_exceeded',
            ),
          ),
        );

        // Таймаут потока при чтении.
        final streamTimeout = HttpModelDownloader(
          client: MockClient.streaming((request, body) async {
            return http.StreamedResponse(
              StreamController<List<int>>().stream,
              200,
            );
          }),
          timeout: const Duration(milliseconds: 40),
        );
        await expectLater(
          streamTimeout
              .download(
                model,
                destinationPath: target,
                resume: false,
                urlOverride: 'https://x/m',
              )
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'timeout',
            ),
          ),
        );

        // Ошибка потока маппится в network.
        final streamError = HttpModelDownloader(
          client: MockClient.streaming((request, body) async {
            return http.StreamedResponse(
              Stream<List<int>>.error(StateError('io')),
              200,
            );
          }),
        );
        await expectLater(
          streamError
              .download(
                model,
                destinationPath: target,
                resume: false,
                urlOverride: 'https://x/m',
              )
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'network',
            ),
          ),
        );

        final noUrl = const LocalModelInfo(
          id: 'n',
          displayName: 'N',
          family: 'T',
          parametersBillions: 1,
          quantization: 'Q4',
          fileSizeBytes: 1,
          vramBytes: 1,
          ramBytes: 1,
          contextLength: 1,
          supportsVision: false,
          androidFriendly: false,
        );
        await expectLater(
          cancelDownloader
              .download(noUrl, destinationPath: target)
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'missing_url',
            ),
          ),
        );
      },
    );
  });
}

class _ErrorStreamTransport implements TelegramBotTransport {
  @override
  Future<void> sendQuery({
    required String botUsername,
    required String text,
    String? requestId,
  }) async {}

  @override
  Stream<TelegramBotMessage> incomingMessages({
    required String botUsername,
    String? requestId,
  }) {
    return Stream<TelegramBotMessage>.error(StateError('stream failed'));
  }

  @override
  Future<bool> ping({required String botUsername}) async => true;
}

class _ClosedStreamTransport implements TelegramBotTransport {
  @override
  Future<void> sendQuery({
    required String botUsername,
    required String text,
    String? requestId,
  }) async {}

  @override
  Stream<TelegramBotMessage> incomingMessages({
    required String botUsername,
    String? requestId,
  }) {
    return const Stream<TelegramBotMessage>.empty();
  }

  @override
  Future<bool> ping({required String botUsername}) async => true;
}
