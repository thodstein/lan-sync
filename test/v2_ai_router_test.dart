import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/media/exif_sanitizer.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';

class _FakeAdapter implements AiProviderAdapter {
  _FakeAdapter({
    this.text = 'ok',
    this.streamChunks = const <String>[],
    this.error,
    this.promptTokens = 3,
    this.completionTokens = 2,
    this.latencyMs = 5,
  });

  String text;
  List<String> streamChunks;
  Object? error;
  int promptTokens;
  int completionTokens;
  int latencyMs;
  final List<AiRequest> requests = <AiRequest>[];
  final List<String?> seenApiKeys = <String?>[];
  Future<AiProviderRawResponse> Function(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  )?
  onSend;
  Future<AiProviderHealth> Function(AiProviderConfig config, String? apiKey)?
  onHealth;

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    requests.add(request);
    seenApiKeys.add(apiKey);
    if (onSend != null) {
      return onSend!(config, request, apiKey);
    }
    if (error != null) {
      throw error!;
    }
    return AiProviderRawResponse(
      text: text,
      modelId: config.resolvedModelId,
      latencyMs: latencyMs,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async* {
    requests.add(request);
    seenApiKeys.add(apiKey);
    if (error != null) {
      throw error!;
    }
    final chunks = streamChunks.isEmpty ? <String>[text] : streamChunks;
    for (final chunk in chunks) {
      yield AiAdapterChunk(delta: chunk);
    }
    yield const AiAdapterChunk(done: true);
  }

  @override
  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    if (onHealth != null) {
      return onHealth!(config, apiKey);
    }
    return AiProviderHealth(
      providerId: config.id,
      status: AiHealthStatus.ok,
      latencyMs: latencyMs,
      checkedAtMs: 1,
    );
  }
}

AiProviderConfig _provider({
  String id = 'p1',
  AiProviderKind kind = AiProviderKind.gemini,
  String? name,
  int priority = 100,
  int rateLimit = 15,
  bool enabled = true,
  AiPrivacyLevel privacy = AiPrivacyLevel.sanitizedCloud,
  String? endpoint,
  String? modelId,
  String? botUsername,
  Duration timeout = const Duration(seconds: 5),
}) {
  return AiProviderConfig(
    id: id,
    kind: kind,
    name: name ?? kind.displayName,
    priority: priority,
    rateLimitPerMinute: rateLimit,
    enabled: enabled,
    privacyLevel: privacy,
    endpoint: endpoint,
    modelId: modelId,
    botUsername: botUsername,
    timeout: timeout,
  );
}

Uint8List _jpegWithGps(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 255) ~/ width, 120, (y * 255) ~/ height);
    }
  }
  final jpeg = Uint8List.fromList(img.encodeJpg(image, quality: 80));
  final tiff = BytesBuilder()
    ..add(<int>[0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00])
    ..add(<int>[0x25, 0x88])
    ..add(<int>[0x04, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x00, 0x00, 0x00, 0x00]);
  final payload = <int>[0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff.toBytes()];
  final length = payload.length + 2;
  return (BytesBuilder()
        ..add(<int>[
          0xFF,
          0xD8,
          0xFF,
          0xE1,
          (length >> 8) & 0xFF,
          length & 0xFF,
        ])
        ..add(payload)
        ..add(jpeg.sublist(2)))
      .toBytes();
}

http.Response _sseResponse(String body, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    status,
    headers: const <String, String>{
      'content-type': 'text/event-stream; charset=utf-8',
    },
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  group('AiProviderKind метаданные и алиасы', () {
    test('парсинг всех провайдеров и флаги', () {
      expect(AiProviderKindX.tryParse('gemini'), AiProviderKind.gemini);
      expect(AiProviderKindX.tryParse('google_gemini'), AiProviderKind.gemini);
      expect(AiProviderKindX.tryParse('Groq'), AiProviderKind.groq);
      expect(AiProviderKindX.tryParse('cerebras'), AiProviderKind.cerebras);
      expect(
        AiProviderKindX.tryParse('open_router'),
        AiProviderKind.openRouter,
      );
      expect(
        AiProviderKindX.tryParse('cloudflare-workers-ai'),
        AiProviderKind.cloudflareWorkersAi,
      );
      expect(AiProviderKindX.tryParse('SambaNova'), AiProviderKind.sambaNova);
      expect(AiProviderKindX.tryParse('nvidia_nim'), AiProviderKind.nvidiaNim);
      expect(AiProviderKindX.tryParse('ovh'), AiProviderKind.ovhCloud);
      expect(
        AiProviderKindX.tryParse('openai-compatible'),
        AiProviderKind.customOpenAi,
      );
      expect(AiProviderKindX.tryParse('mistral.rs'), AiProviderKind.mistralRs);
      expect(AiProviderKindX.tryParse('llama.cpp'), AiProviderKind.llamaCpp);
      expect(AiProviderKindX.tryParse('ollama'), AiProviderKind.ollama);
      expect(AiProviderKindX.tryParse('lm-studio'), AiProviderKind.lmStudio);
      expect(
        AiProviderKindX.tryParse('telegram_bot'),
        AiProviderKind.telegramBot,
      );
      expect(AiProviderKindX.tryParse('unknown'), isNull);

      expect(AiProviderKind.gemini.openAiCompatible, isFalse);
      expect(AiProviderKind.groq.openAiCompatible, isTrue);
      expect(AiProviderKind.gemini.local, isFalse);
      expect(AiProviderKind.ollama.local, isTrue);
      expect(AiProviderKind.lmStudio.local, isTrue);
      expect(AiProviderKind.ollama.supportsStreaming, isTrue);
      expect(AiProviderKind.telegramBot.supportsStreaming, isFalse);
      expect(
        AiProviderKind.gemini.defaultEndpoint,
        contains('generativelanguage.googleapis.com'),
      );
      expect(AiProviderKind.ollama.defaultEndpoint, contains('11434'));
      expect(AiProviderKind.lmStudio.defaultEndpoint, contains('1234'));
      expect(AiProviderKind.gemini.requiresApiKey, isTrue);
      expect(AiProviderKind.ollama.requiresApiKey, isFalse);
      expect(AiProviderKind.telegramBot.isTelegram, isTrue);
      expect(AiProviderKind.gemini.displayName, contains('Gemini'));
    });

    test('модели Gemini по умолчанию: Flash / Flash-Lite / Gemma 4', () {
      expect(
        AiModelDefaults.geminiModels,
        containsAll(<String>[
          AiModelDefaults.geminiFlash,
          AiModelDefaults.geminiFlashLite,
          AiModelDefaults.gemma4,
        ]),
      );
      expect(AiModelDefaults.modelsFor(AiProviderKind.gemini).length, 3);
      expect(
        AiModelDefaults.modelsFor(AiProviderKind.ollama),
        contains('qwen2.5-vl:7b'),
      );
    });
  });

  group('SseParser / NdjsonParser', () {
    test('SSE: частичные чанки, UTF-8 границы, многострочные data', () {
      final parser = SseParser();
      final bytes = utf8.encode(
        ': comment\r\n'
        'event: message\n'
        'id: 7\n'
        'retry: 1500\n'
        'data: {"text":"Привет"}\n'
        'data: вторая строка\n\n'
        'data: {"done":true}\n\n',
      );
      final events = <SseEvent>[];
      // Режем поток на маленькие куски, включая середину UTF-8 символа.
      const chunkSize = 3;
      for (var i = 0; i < bytes.length; i += chunkSize) {
        final end = (i + chunkSize > bytes.length)
            ? bytes.length
            : i + chunkSize;
        events.addAll(parser.addChunk(bytes.sublist(i, end)));
      }
      expect(events.length, 2);
      expect(events[0].event, 'message');
      expect(events[0].id, '7');
      expect(events[0].retry, 1500);
      expect(events[0].data, '{"text":"Привет"}\nвторая строка');
      expect(events[1].data, '{"done":true}');
      expect(events[1].event, isNull);
    });

    test('SSE: [DONE], flush без пустой строки и лимиты', () {
      final parser = SseParser();
      expect(parser.isDone, isFalse);
      final events = parser.addString('data: final\n\ndata: [DONE]\n\n');
      expect(events.length, 2);
      expect(events[1].data, '[DONE]');
      expect(parser.isDone, isTrue);

      final tail = SseParser();
      final tailEvents = tail.addString('data: хвост');
      expect(tailEvents, isEmpty);
      final flushed = tail.flush();
      expect(flushed.single.data, 'хвост');

      final limited = SseParser(maxEventBytes: 8);
      expect(
        () => limited.addString('data: 123456789012345'),
        throwsA(isA<SseParserException>()),
      );
      final eventLimited = SseParser(maxEvents: 1);
      eventLimited.addString('data: a\n\n');
      expect(
        () => eventLimited.addString('data: b\n\n'),
        throwsA(isA<SseParserException>()),
      );
    });

    test('NDJSON: частичные строки, CRLF, flush и лимит', () {
      final parser = NdjsonParser();
      final lines = <String>[];
      final bytes = utf8.encode('{"a":"Привет"}\r\n{"b":2}\n{"c":');
      for (var i = 0; i < bytes.length; i += 4) {
        final end = (i + 4 > bytes.length) ? bytes.length : i + 4;
        lines.addAll(parser.addChunk(bytes.sublist(i, end)));
      }
      expect(lines, <String>['{"a":"Привет"}', '{"b":2}']);
      expect(parser.flush(), <String>['{"c":']);

      final limited = NdjsonParser(maxLineBytes: 5);
      expect(
        () => limited.addString('{"long":1}'),
        throwsA(isA<NdjsonParserException>()),
      );
    });
  });

  group('HttpAiProviderAdapter (MockClient)', () {
    test('Gemini REST SSE streamGenerateContent?alt=sse', () async {
      var seenKey = '';
      Uri? seenUri;
      String? seenBody;
      final client = MockClient((request) async {
        seenUri = request.url;
        seenKey = request.headers['x-goog-api-key'] ?? '';
        seenBody = request.body;
        return _sseResponse(
          'data: {"candidates":[{"content":{"parts":[{"text":"Привет, "}]}}]}\n\n'
          'data: {"candidates":[{"content":{"parts":[{"text":"мир"}]}}],'
          '"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":2},'
          '"modelVersion":"gemini-2.5-flash"}\n\n'
          'data: [DONE]\n\n',
        );
      });
      final adapter = HttpAiProviderAdapter(client: client);
      final config = _provider(
        kind: AiProviderKind.gemini,
        modelId: 'gemini-2.5-flash',
      );
      final request = AiRequest(
        prompt: 'Скажи привет',
        system: 'Ты ассистент',
        history: const <AiChatTurn>[
          AiChatTurn(role: 'user', content: 'Ранее'),
          AiChatTurn(role: 'assistant', content: 'Ответ'),
        ],
      );
      final chunks = <String>[];
      await for (final chunk in adapter.stream(
        config,
        request,
        apiKey: 'gem-key',
      )) {
        if (chunk.delta.isNotEmpty) {
          chunks.add(chunk.delta);
        }
      }
      expect(chunks, <String>['Привет, ', 'мир']);
      expect(seenKey, 'gem-key');
      expect(
        seenUri!.path,
        contains('/models/gemini-2.5-flash:streamGenerateContent'),
      );
      expect(seenUri!.queryParameters['alt'], 'sse');
      expect(seenUri!.toString(), isNot(contains('gem-key')));
      final decodedBody = jsonDecode(seenBody!) as Map<String, dynamic>;
      expect(decodedBody['contents'], isA<List>());
      expect(decodedBody['systemInstruction'], isNotNull);
      expect(decodedBody['generationConfig']['maxOutputTokens'], 1024);

      final response = await adapter.send(config, request, apiKey: 'gem-key');
      expect(response.text, 'Привет, мир');
      expect(response.promptTokens, 5);
      expect(response.completionTokens, 2);
      expect(response.modelId, 'gemini-2.5-flash');
    });

    test('OpenAI-совместимый Groq SSE с Bearer и stream:true', () async {
      String? auth;
      String? body;
      Uri? uri;
      final client = MockClient((request) async {
        uri = request.url;
        auth = request.headers['authorization'];
        body = request.body;
        return _sseResponse(
          'data: {"choices":[{"delta":{"content":"Hello "}}]}\n\n'
          'data: {"choices":[{"delta":{"content":"Groq"}}],'
          '"usage":{"prompt_tokens":7,"completion_tokens":2}}\n\n'
          'data: [DONE]\n\n',
        );
      });
      final adapter = HttpAiProviderAdapter(client: client);
      final config = _provider(
        kind: AiProviderKind.groq,
        modelId: 'llama-3.3-70b-versatile',
      );
      final response = await adapter.send(
        config,
        const AiRequest(prompt: 'hi'),
        apiKey: 'groq-key',
      );
      expect(response.text, 'Hello Groq');
      expect(response.promptTokens, 7);
      expect(response.completionTokens, 2);
      expect(auth, 'Bearer groq-key');
      expect(
        uri!.toString(),
        'https://api.groq.com/openai/v1/chat/completions',
      );
      final decoded = jsonDecode(body!) as Map<String, dynamic>;
      expect(decoded['stream'], isTrue);
      expect(decoded['model'], 'llama-3.3-70b-versatile');
    });

    test('OpenAI JSON-ответ (не SSE) и LM Studio endpoint', () async {
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'http://127.0.0.1:1234/v1/chat/completions',
        );
        return http.Response.bytes(
          utf8.encode(
            '{"model":"local-qwen","choices":[{"message":{"content":"Привет из LM Studio"}}],'
            '"usage":{"prompt_tokens":4,"completion_tokens":3}}',
          ),
          200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      });
      final adapter = HttpAiProviderAdapter(client: client);
      final response = await adapter.send(
        _provider(
          kind: AiProviderKind.lmStudio,
          endpoint: 'http://127.0.0.1:1234/v1',
          modelId: 'local-qwen',
        ),
        const AiRequest(prompt: 'hi'),
      );
      expect(response.text, 'Привет из LM Studio');
      expect(response.promptTokens, 4);
      expect(response.completionTokens, 3);
    });

    test('Ollama /api/chat NDJSON', () async {
      Uri? uri;
      String? body;
      final client = MockClient((request) async {
        uri = request.url;
        body = request.body;
        return http.Response.bytes(
          utf8.encode(
            '{"message":{"role":"assistant","content":"Привет"},"done":false}\n'
            '{"message":{"role":"assistant","content":", Ollama"},"done":false}\n'
            '{"message":{"role":"assistant","content":""},"done":true,'
            '"prompt_eval_count":4,"eval_count":3}\n',
          ),
          200,
          headers: const <String, String>{
            'content-type': 'application/x-ndjson',
          },
        );
      });
      final adapter = HttpAiProviderAdapter(client: client);
      final response = await adapter.send(
        _provider(
          kind: AiProviderKind.ollama,
          endpoint: 'http://127.0.0.1:11434',
          modelId: 'qwen2.5vl:7b',
        ),
        const AiRequest(prompt: 'привет', maxTokens: 256),
      );
      expect(response.text, 'Привет, Ollama');
      expect(response.promptTokens, 4);
      expect(response.completionTokens, 3);
      expect(uri!.toString(), 'http://127.0.0.1:11434/api/chat');
      final decoded = jsonDecode(body!) as Map<String, dynamic>;
      expect(decoded['stream'], isTrue);
      expect(decoded['options']['num_predict'], 256);
    });

    test('ошибки 429/5xx/пустой ответ/сеть/таймаут', () async {
      final adapter429 = HttpAiProviderAdapter(
        client: MockClient((_) async => http.Response('too many', 429)),
      );
      await expectLater(
        adapter429.send(
          _provider(kind: AiProviderKind.groq),
          const AiRequest(prompt: 'x'),
          apiKey: 'k',
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.rateLimited,
          ),
        ),
      );

      final adapter500 = HttpAiProviderAdapter(
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      await expectLater(
        adapter500.send(
          _provider(kind: AiProviderKind.gemini),
          const AiRequest(prompt: 'x'),
          apiKey: 'k',
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.serverError,
          ),
        ),
      );

      final emptyAdapter = HttpAiProviderAdapter(
        client: MockClient((_) async => _sseResponse('data: [DONE]\n\n')),
      );
      await expectLater(
        emptyAdapter.send(
          _provider(kind: AiProviderKind.groq),
          const AiRequest(prompt: 'x'),
          apiKey: 'k',
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.emptyResponse,
          ),
        ),
      );

      final networkAdapter = HttpAiProviderAdapter(
        client: MockClient((_) async {
          throw http.ClientException('network down');
        }),
      );
      await expectLater(
        networkAdapter.send(
          _provider(kind: AiProviderKind.groq),
          const AiRequest(prompt: 'x'),
          apiKey: 'k',
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.network,
          ),
        ),
      );

      final timeoutAdapter = HttpAiProviderAdapter(
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return _sseResponse('data: [DONE]\n\n');
        }),
      );
      await expectLater(
        timeoutAdapter.send(
          _provider(
            kind: AiProviderKind.groq,
            timeout: const Duration(milliseconds: 10),
          ),
          const AiRequest(prompt: 'x'),
          apiKey: 'k',
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.timeout,
          ),
        ),
      );
    });

    test('checkHealth: Gemini /models, 429 degraded, сеть down', () async {
      String? seenKey;
      final client = MockClient((request) async {
        seenKey = request.headers['x-goog-api-key'];
        if (request.url.path.endsWith('/models')) {
          return http.Response.bytes(
            utf8.encode('{"models":[{"name":"models/gemini-2.5-flash"}]}'),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });
      final adapter = HttpAiProviderAdapter(client: client);
      final health = await adapter.checkHealth(
        _provider(kind: AiProviderKind.gemini),
        apiKey: 'health-key',
      );
      expect(health.status, AiHealthStatus.ok);
      expect(health.models, contains('gemini-2.5-flash'));
      expect(seenKey, 'health-key');

      final degraded = await HttpAiProviderAdapter(
        client: MockClient((_) async => http.Response('quota', 429)),
      ).checkHealth(_provider(kind: AiProviderKind.groq), apiKey: 'k');
      expect(degraded.status, AiHealthStatus.degraded);

      final down = await HttpAiProviderAdapter(
        client: MockClient((_) async {
          throw http.ClientException('offline');
        }),
      ).checkHealth(_provider(kind: AiProviderKind.ollama));
      expect(down.status, AiHealthStatus.down);
    });
  });

  group('Telegram-бот адаптер', () {
    test('очистка разметки и служебных кнопок', () {
      final cleaned = cleanTelegramBotText(
        '<b>Ответ</b>\n[Открыть](https://example.com)\n'
        'InlineKeyboardButton(OK)\nКнопка: Назад\n**готово** __да__',
      );
      expect(cleaned, contains('Ответ'));
      expect(cleaned, contains('готово да'));
      expect(cleaned, isNot(contains('<b>')));
      expect(cleaned, isNot(contains('example.com')));
      expect(cleaned, isNot(contains('InlineKeyboardButton')));
      expect(cleaned, isNot(contains('Кнопка')));
    });

    test('sendQuery, UpdateEditMessage, debounce и стоп-символ', () async {
      final transport = InMemoryTelegramBotTransport();
      final adapter = HttpAiProviderAdapter(
        telegramTransport: transport,
        telegramDebounce: const Duration(milliseconds: 25),
      );
      final config = _provider(
        kind: AiProviderKind.telegramBot,
        botUsername: '@my_ai_bot',
        timeout: const Duration(seconds: 2),
      );
      final future = adapter.send(
        config,
        const AiRequest(prompt: 'вопрос боту'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.sentQueries.length, 1);
      expect(transport.sentQueries.single.botUsername, 'my_ai_bot');
      expect(transport.sentQueries.single.text, 'вопрос боту');

      transport.push(
        const TelegramBotMessage(
          botUsername: '@my_ai_bot',
          id: 'm1',
          text: '<b>Привет</b>',
          buttons: <String>['OK'],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transport.push(
        const TelegramBotMessage(
          botUsername: '@my_ai_bot',
          id: 'm1',
          text: '<b>Привет, мир</b> ∎',
          isEdit: true,
        ),
      );
      final response = await future.timeout(const Duration(seconds: 2));
      expect(response.text, 'Привет, мир');
      await transport.close();
    });

    test('debounce ждёт стабилизации текста и таймаут без ответа', () async {
      final transport = InMemoryTelegramBotTransport();
      final adapter = HttpAiProviderAdapter(
        telegramTransport: transport,
        telegramDebounce: const Duration(milliseconds: 30),
      );
      final config = _provider(
        kind: AiProviderKind.telegramBot,
        botUsername: 'bot',
        timeout: const Duration(seconds: 2),
      );
      final future = adapter.send(config, const AiRequest(prompt: 'q'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transport.push(
        const TelegramBotMessage(
          botUsername: 'bot',
          id: '1',
          text: 'Первая часть',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      transport.push(
        const TelegramBotMessage(
          botUsername: 'bot',
          id: '1',
          text: 'Первая часть и вторая',
          isEdit: true,
        ),
      );
      final response = await future.timeout(const Duration(seconds: 2));
      expect(response.text, 'Первая часть и вторая');

      final timeoutAdapter = HttpAiProviderAdapter(
        telegramTransport: transport,
        telegramDebounce: const Duration(seconds: 5),
      );
      await expectLater(
        timeoutAdapter.send(
          _provider(
            kind: AiProviderKind.telegramBot,
            botUsername: 'bot',
            timeout: const Duration(milliseconds: 40),
          ),
          const AiRequest(prompt: 'q'),
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiProviderErrorKind.timeout,
          ),
        ),
      );
      await transport.close();
    });

    test('стриминг чанков Telegram-бота', () async {
      final transport = InMemoryTelegramBotTransport();
      final adapter = HttpAiProviderAdapter(
        telegramTransport: transport,
        telegramDebounce: const Duration(milliseconds: 30),
      );
      final config = _provider(
        kind: AiProviderKind.telegramBot,
        botUsername: 'bot',
        timeout: const Duration(seconds: 2),
      );
      final deltas = <String>[];
      final done = Completer<void>();
      final sub = adapter
          .stream(config, const AiRequest(prompt: 'q', stream: true))
          .listen(
            (chunk) {
              if (chunk.delta.isNotEmpty) {
                deltas.add(chunk.delta);
              }
              if (chunk.done && !done.isCompleted) {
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
      transport.push(
        const TelegramBotMessage(botUsername: 'bot', id: 'm', text: 'Раз'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transport.push(
        const TelegramBotMessage(
          botUsername: 'bot',
          id: 'm',
          text: 'Раз два ∎',
          isEdit: true,
        ),
      );
      await done.future.timeout(const Duration(seconds: 2));
      await sub.cancel();
      expect(deltas.join(), 'Раз два');
      await transport.close();
    });
  });

  group('AiRouterEngine: CRUD, секреты, fallback, privacy, статистика', () {
    late AppDatabase db;
    late InMemorySecretStore secretStore;
    late AiRouterEngine router;
    final logs = <String>[];

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      secretStore = InMemorySecretStore();
      logs.clear();
      router = AiRouterEngine(
        db: db,
        secretStore: secretStore,
        logger: logs.add,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('ключи API только в SecretStore, экспорт без секретов', () async {
      final saved = await router.saveProvider(
        _provider(id: 'gemini-1', priority: 20),
        apiKey: 'sk-live-secret-key-12345',
      );
      expect(saved.apiKeySecretRef, isNotNull);
      expect(saved.apiKeySecretRef, isNot(contains('sk-live')));
      final row = await (db.select(
        db.aiProviders,
      )..where((t) => t.id.equals('gemini-1'))).getSingle();
      expect(row.encryptedApiKeyRef, saved.apiKeySecretRef);
      expect(row.toString(), isNot(contains('sk-live-secret')));
      expect(
        secretStore.snapshot[saved.apiKeySecretRef!],
        'sk-live-secret-key-12345',
      );
      expect(
        await router.readProviderApiKey('gemini-1'),
        'sk-live-secret-key-12345',
      );

      final exported = await router.exportProvidersJson();
      expect(exported, isNot(contains('sk-live-secret')));
      expect(exported, isNot(contains('encryptedApiKeyRef')));
      expect(exported, contains('apiKeyMasked'));
      expect(exported, contains('apiKeyConfigured'));

      final second = await router.saveProvider(
        _provider(id: 'groq-1', kind: AiProviderKind.groq, priority: 10),
      );
      expect(second.apiKeySecretRef, isNull);
      final ordered = await router.listProviders();
      expect(ordered.map((p) => p.id).toList(), <String>['groq-1', 'gemini-1']);
      final chain = await router.getFallbackChain();
      expect(chain.map((p) => p.id).toList(), <String>['groq-1', 'gemini-1']);

      await router.reorderProviders(<String>['gemini-1', 'groq-1']);
      final reordered = await router.listProviders();
      expect(reordered.map((p) => p.id).toList(), <String>[
        'gemini-1',
        'groq-1',
      ]);
      expect(reordered.first.priority, 10);
      expect(reordered.last.priority, 20);

      await router.setActiveProvider('gemini-1');
      expect(await router.activeProviderId(), 'gemini-1');
      await router.setRoutingMode('fallback');
      expect(await router.routingMode(), 'fallback');

      await router.deleteProvider('gemini-1');
      expect(await router.getProvider('gemini-1'), isNull);
      expect(secretStore.snapshot.containsKey(saved.apiKeySecretRef!), isFalse);
    });

    test(
      'STRICT_LOCAL блокирует облако и уходит на локального провайдера',
      () async {
        final cloudFake = _FakeAdapter(text: 'cloud');
        final localFake = _FakeAdapter(text: 'local', latencyMs: 7);
        await router.saveProvider(
          _provider(id: 'cloud', kind: AiProviderKind.gemini, priority: 10),
          apiKey: 'sk-cloud-secret',
        );
        await router.saveProvider(
          _provider(
            id: 'local',
            kind: AiProviderKind.ollama,
            priority: 20,
            endpoint: 'http://127.0.0.1:11434',
          ),
        );
        final engine = AiRouterEngine(
          db: db,
          secretStore: secretStore,
          adapters: <AiProviderKind, AiProviderAdapter>{
            AiProviderKind.gemini: cloudFake,
            AiProviderKind.ollama: localFake,
          },
          logger: logs.add,
        );
        await engine.privacyGate.setCloudConsent(true);
        final response = await engine.generate(
          const AiRequest(
            prompt: 'секретный промпт',
            requiredPrivacyLevel: AiPrivacyLevel.strictLocal,
          ),
        );
        expect(response.providerId, 'local');
        expect(response.text, 'local');
        expect(cloudFake.requests, isEmpty);
        expect(localFake.requests.length, 1);
        expect(localFake.requests.single.prompt, 'секретный промпт');
        final audit = await engine.privacyGate.recentAudit(limit: 10);
        expect(audit.any((e) => e.decision == 'BLOCKED'), isTrue);
        expect(audit.any((e) => e.decision == 'ALLOWED'), isTrue);
        for (final entry in audit) {
          expect(entry.redactedSummary, isNot(contains('секретный промпт')));
        }
        for (final line in logs) {
          expect(line, isNot(contains('sk-cloud-secret')));
          expect(line, isNot(contains('секретный промпт')));
        }
      },
    );

    test(
      'STRICT_LOCAL только с облачным провайдером — blocked без HTTP',
      () async {
        final cloudFake = _FakeAdapter(text: 'cloud');
        await router.saveProvider(
          _provider(id: 'cloud', kind: AiProviderKind.gemini),
          apiKey: 'sk-cloud-secret',
        );
        final engine = AiRouterEngine(
          db: db,
          secretStore: secretStore,
          adapters: <AiProviderKind, AiProviderAdapter>{
            AiProviderKind.gemini: cloudFake,
          },
        );
        await engine.privacyGate.setCloudConsent(true);
        await expectLater(
          engine.generate(
            const AiRequest(
              prompt: 'hi',
              requiredPrivacyLevel: AiPrivacyLevel.strictLocal,
            ),
          ),
          throwsA(
            isA<AiProviderException>().having(
              (e) => e.kind,
              'kind',
              AiProviderErrorKind.blockedByPrivacy,
            ),
          ),
        );
        expect(cloudFake.requests, isEmpty);
        expect(engine.stats.totalFailures, 1);
      },
    );

    test(
      'SANITIZED_CLOUD передаёт адаптеру очищенный промпт и изображение',
      () async {
        final fake = _FakeAdapter(text: 'sanitized ok');
        await router.saveProvider(
          _provider(id: 'gemini', kind: AiProviderKind.gemini),
          apiKey: 'sk-gemini-secret',
        );
        final engine = AiRouterEngine(
          db: db,
          secretStore: secretStore,
          adapters: <AiProviderKind, AiProviderAdapter>{
            AiProviderKind.gemini: fake,
          },
        );
        await engine.privacyGate.setCloudConsent(true);
        final original = _jpegWithGps(1600, 1200);
        final response = await engine.generate(
          AiRequest(
            prompt: 'Паспорт 4510 123456, телефон +7 999 123-45-67',
            system: 'система',
            history: const <AiChatTurn>[
              AiChatTurn(role: 'user', content: 'email old@example.com'),
              AiChatTurn(role: 'assistant', content: 'ответ'),
            ],
            images: <PrivacyImageInput>[
              PrivacyImageInput(
                bytes: original,
                relativePath: 'Фото/отпуск.jpg',
                category: 'photo',
              ),
            ],
          ),
        );
        expect(response.text, 'sanitized ok');
        final sent = fake.requests.single;
        expect(sent.prompt, contains('[MASKED]'));
        expect(sent.prompt, isNot(contains('4510')));
        expect(sent.prompt, isNot(contains('999')));
        expect(sent.history.first.content, contains('[MASKED]'));
        expect(sent.history.first.content, isNot(contains('old@example.com')));
        expect(sent.images.length, 1);
        expect(
          PrivacyGate.containsMetadataMarkers(sent.images.first.bytes),
          isFalse,
        );
        expect(ExifSanitizer.hasExifGps(sent.images.first.bytes), isFalse);
        final decoded = img.decodeImage(sent.images.first.bytes)!;
        expect(decoded.width, 1024);
        expect(sent.images.first.metadata['sanitized'], isTrue);
      },
    );

    test(
      'fallback при 429/5xx/network/timeout/пустом ответе сохраняет историю',
      () async {
        for (final scenario in <String>[
          'rate429',
          'server500',
          'network',
          'timeout',
          'empty',
        ]) {
          final localDb = AppDatabase(NativeDatabase.memory());
          final localSecrets = InMemorySecretStore();
          final p1 = _FakeAdapter();
          switch (scenario) {
            case 'rate429':
              p1.error = const AiProviderException(
                kind: AiProviderErrorKind.rateLimited,
                message: 'HTTP 429',
                statusCode: 429,
              );
              break;
            case 'server500':
              p1.error = const AiProviderException(
                kind: AiProviderErrorKind.serverError,
                message: 'HTTP 500',
                statusCode: 500,
              );
              break;
            case 'network':
              p1.error = const AiProviderException(
                kind: AiProviderErrorKind.network,
                message: 'network down',
              );
              break;
            case 'timeout':
              p1.error = const AiProviderException(
                kind: AiProviderErrorKind.timeout,
                message: 'timeout',
              );
              break;
            case 'empty':
              p1.text = '   ';
              break;
          }
          final p2 = _FakeAdapter(
            text: 'fallback ok',
            promptTokens: 8,
            completionTokens: 4,
          );
          final engine = AiRouterEngine(
            db: localDb,
            secretStore: localSecrets,
            adapters: <AiProviderKind, AiProviderAdapter>{
              AiProviderKind.gemini: p1,
              AiProviderKind.groq: p2,
            },
            logger: logs.add,
          );
          await engine.privacyGate.setCloudConsent(true);
          await engine.saveProvider(
            _provider(id: 'p1', kind: AiProviderKind.gemini, priority: 10),
            apiKey: 'sk-p1-key',
          );
          await engine.saveProvider(
            _provider(id: 'p2', kind: AiProviderKind.groq, priority: 20),
            apiKey: 'sk-p2-key',
          );
          final response = await engine.generate(
            const AiRequest(
              prompt: 'второй вопрос',
              history: <AiChatTurn>[
                AiChatTurn(role: 'user', content: 'первый вопрос'),
                AiChatTurn(role: 'assistant', content: 'первый ответ'),
              ],
            ),
          );
          expect(response.text, 'fallback ok', reason: scenario);
          expect(response.providerId, 'p2', reason: scenario);
          expect(response.fallbackCount, 1);
          expect(response.attemptedProviders, <String>['p1', 'p2']);
          final received = p2.requests.single;
          expect(received.prompt, 'второй вопрос');
          expect(received.history.length, 2);
          expect(received.history.first.content, 'первый вопрос');
          expect(received.history.last.content, 'первый ответ');

          final p1Stats = engine.stats.forProvider('p1');
          final p2Stats = engine.stats.forProvider('p2');
          expect(p1Stats.failures, 1, reason: scenario);
          expect(p1Stats.lastError, isNotNull);
          expect(p2Stats.successes, 1, reason: scenario);
          expect(p2Stats.promptTokens, 8);
          expect(p2Stats.completionTokens, 4);
          expect(engine.stats.totalRequests, 1);
          expect(engine.stats.totalFallbacks, 1);
          expect(engine.stats.totalSuccesses, 1);
          final row1 = await (localDb.select(
            localDb.aiProviders,
          )..where((t) => t.id.equals('p1'))).getSingle();
          final row2 = await (localDb.select(
            localDb.aiProviders,
          )..where((t) => t.id.equals('p2'))).getSingle();
          expect(row1.lastStatus, scenario == 'rate429' ? 'degraded' : 'down');
          expect(row1.lastError, isNotNull);
          expect(row2.lastStatus, 'ok');
          for (final line in logs) {
            expect(line, isNot(contains('sk-p1-key')));
            expect(line, isNot(contains('sk-p2-key')));
            expect(line, isNot(contains('второй вопрос')));
            expect(line, isNot(contains('первый вопрос')));
          }
          await localDb.close();
        }
      },
    );

    test('все провайдеры недоступны — ошибка и статистика', () async {
      final fake = _FakeAdapter(
        error: const AiProviderException(
          kind: AiProviderErrorKind.rateLimited,
          message: '429',
          statusCode: 429,
        ),
      );
      await router.saveProvider(
        _provider(id: 'only', kind: AiProviderKind.gemini),
        apiKey: 'k',
      );
      final engine = AiRouterEngine(
        db: db,
        secretStore: secretStore,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.gemini: fake,
        },
      );
      await engine.privacyGate.setCloudConsent(true);
      await expectLater(
        engine.generate(const AiRequest(prompt: 'x')),
        throwsA(isA<AiProviderException>()),
      );
      expect(engine.stats.totalFailures, 1);
      expect(engine.stats.forProvider('only').failures, 1);
      expect(engine.stats.forProvider('only').rateLimited, 1);
    });

    test('rate-limit per provider и восстановление окна', () async {
      var now = DateTime.utc(2026, 12, 30, 12);
      final p1 = _FakeAdapter(text: 'p1');
      final p2 = _FakeAdapter(text: 'p2');
      await router.saveProvider(
        _provider(
          id: 'p1',
          kind: AiProviderKind.gemini,
          priority: 10,
          rateLimit: 2,
        ),
        apiKey: 'k1',
      );
      await router.saveProvider(
        _provider(id: 'p2', kind: AiProviderKind.groq, priority: 20),
        apiKey: 'k2',
      );
      final engine = AiRouterEngine(
        db: db,
        secretStore: secretStore,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.gemini: p1,
          AiProviderKind.groq: p2,
        },
        now: () => now,
      );
      await engine.privacyGate.setCloudConsent(true);
      expect(
        (await engine.generate(const AiRequest(prompt: '1'))).providerId,
        'p1',
      );
      expect(
        (await engine.generate(const AiRequest(prompt: '2'))).providerId,
        'p1',
      );
      final third = await engine.generate(const AiRequest(prompt: '3'));
      expect(third.providerId, 'p2');
      expect(p1.requests.length, 2);
      expect(p2.requests.length, 1);
      expect(engine.stats.forProvider('p1').rateLimited, 1);

      now = now.add(const Duration(seconds: 61));
      final fourth = await engine.generate(const AiRequest(prompt: '4'));
      expect(fourth.providerId, 'p1');
      expect(p1.requests.length, 3);
    });

    test('стриминг роутера и fallback до первых чанков', () async {
      final p1 = _FakeAdapter(
        error: const AiProviderException(
          kind: AiProviderErrorKind.network,
          message: 'down',
        ),
      );
      final p2 = _FakeAdapter(streamChunks: const <String>['A', 'B']);
      await router.saveProvider(
        _provider(id: 'p1', kind: AiProviderKind.gemini, priority: 10),
        apiKey: 'k1',
      );
      await router.saveProvider(
        _provider(id: 'p2', kind: AiProviderKind.groq, priority: 20),
        apiKey: 'k2',
      );
      final engine = AiRouterEngine(
        db: db,
        secretStore: secretStore,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.gemini: p1,
          AiProviderKind.groq: p2,
        },
      );
      await engine.privacyGate.setCloudConsent(true);
      final chunks = await engine
          .stream(const AiRequest(prompt: 'stream me', stream: true))
          .toList();
      expect(
        chunks.where((c) => c.delta.isNotEmpty).map((c) => c.delta).toList(),
        <String>['A', 'B'],
      );
      final done = chunks.last;
      expect(done.done, isTrue);
      expect(done.providerId, 'p2');
      expect(done.modelId, 'llama-3.3-70b-versatile');

      final response = await engine.generate(
        const AiRequest(prompt: 'stream me', stream: true),
      );
      expect(response.streamed, isTrue);
      expect(response.text, 'AB');
      expect(response.chunks, <String>['A', 'B']);
      expect(response.providerId, 'p2');
    });

    test('health/ping/checkQuota обновляют БД; квота/ошибки', () async {
      final fake = _FakeAdapter();
      await router.saveProvider(
        _provider(id: 'health', kind: AiProviderKind.groq),
        apiKey: 'sk-health-key',
      );
      final engine = AiRouterEngine(
        db: db,
        secretStore: secretStore,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.groq: fake,
        },
      );
      final health = await engine.ping('health');
      expect(health.status, AiHealthStatus.ok);
      var row = await (db.select(
        db.aiProviders,
      )..where((t) => t.id.equals('health'))).getSingle();
      expect(row.lastStatus, 'ok');
      expect(row.lastLatencyMs, isNotNull);
      expect(row.lastCheckedAtMs, isNotNull);
      expect(row.lastError, isNull);

      fake.onHealth = (config, key) async => AiProviderHealth(
        providerId: config.id,
        status: AiHealthStatus.degraded,
        latencyMs: 20,
        message: 'quota почти исчерпана',
        checkedAtMs: 99,
      );
      final degraded = await engine.checkQuota('health');
      expect(degraded.status, AiHealthStatus.degraded);
      row = await (db.select(
        db.aiProviders,
      )..where((t) => t.id.equals('health'))).getSingle();
      expect(row.lastStatus, 'degraded');
      expect(row.lastError, contains('quota'));

      fake.onHealth = null;
      fake.error = const AiProviderException(
        kind: AiProviderErrorKind.auth,
        message: '401',
        statusCode: 401,
      );
      await expectLater(
        engine.generate(const AiRequest(prompt: 'x')),
        throwsA(isA<AiProviderException>()),
      );
    });
  });

  group('Локальные модели: каталог, VRAM-бюджет, обнаружение, докачка', () {
    test('каталог содержит требуемые модели Q4_K_M', () {
      final names = LocalModelCatalog.models
          .map((m) => m.displayName)
          .toList(growable: false);
      expect(names.any((n) => n.contains('Qwen2.5-VL-7B')), isTrue);
      expect(names.any((n) => n.contains('Qwen3-VL-4B')), isTrue);
      expect(names.any((n) => n.contains('Qwen3-8B')), isTrue);
      expect(names.any((n) => n.contains('Qwen2.5-7B')), isTrue);
      expect(names.any((n) => n.contains('Gemma-3-12B')), isTrue);
      expect(names.any((n) => n.contains('Qwen3-1.7B')), isTrue);
      expect(names.any((n) => n.contains('Gemma-3-4B')), isTrue);
      for (final model in LocalModelCatalog.models) {
        expect(model.quantization, 'Q4_K_M');
      }
      expect(LocalModelCatalog.forPlatform(android: true).length, 2);
      expect(LocalModelCatalog.byId('qwen2.5-vl-7b-q4_k_m'), isNotNull);
    });

    test('VRAM 6 ГБ / RAM 32 ГБ: Qwen2.5-VL-7B помещается, Gemma-3-12B — CPU offload', () {
      const manager = LocalModelManager();
      const budget = HardwareBudget.windowsTarget();
      final qwen = LocalModelCatalog.byId('qwen2.5-vl-7b-q4_k_m')!;
      final qwenFit = manager.checkFit(qwen, budget: budget);
      expect(qwenFit.fits, isTrue);
      expect(qwenFit.mode, LocalModelRunMode.gpu);
      expect(qwenFit.recommendedQuantization, 'Q4_K_M');

      final gemma = LocalModelCatalog.byId('gemma-3-12b-q4_k_m')!;
      final gemmaFit = manager.checkFit(gemma, budget: budget);
      expect(gemmaFit.fits, isTrue);
      expect(gemmaFit.mode, LocalModelRunMode.partialOffload);
      expect(gemmaFit.offloadToCpu, isTrue);
      expect(gemmaFit.recommendedQuantization, 'Q3_K_M');
      expect(gemmaFit.recommendationRu, isNotEmpty);

      final noCpu = manager.checkFit(
        gemma,
        budget: budget,
        allowCpuFallback: false,
      );
      expect(noCpu.fits, isFalse);
      expect(noCpu.reason, 'insufficient_vram');

      final tinyRam = manager.checkFit(
        gemma,
        budget: const HardwareBudget.windowsTarget(
          ramBytes: 4 * LocalModelCatalog.gib,
        ),
      );
      expect(tinyRam.fits, isFalse);
      expect(tinyRam.reason, 'oom_ram');

      final smallDisk = manager.checkFit(
        qwen,
        budget: const HardwareBudget.windowsTarget(
          nvmeFreeBytes: LocalModelCatalog.mib,
        ),
      );
      expect(smallDisk.fits, isFalse);
      expect(smallDisk.reason, 'insufficient_disk');

      final cpu = manager.fallbackToCpu(gemma, budget: budget);
      expect(cpu.fits, isTrue);
      expect(cpu.mode, LocalModelRunMode.cpu);

      final recommended = manager.recommend(budget: budget, visionOnly: true);
      expect(recommended, isNotEmpty);
      expect(recommended.first.model.supportsVision, isTrue);
      expect(recommended.first.fit.mode, LocalModelRunMode.gpu);

      final android = manager.recommend(budget: const HardwareBudget.android());
      expect(android, isNotEmpty);
      expect(android.every((r) => r.model.androidFriendly), isTrue);
    });

    test('автообнаружение Ollama /api/tags и LM Studio /v1/models', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/tags') {
          return http.Response.bytes(
            utf8.encode(
              '{"models":[{"name":"qwen2.5vl:7b","size":1234,'
              '"modified_at":"2026-01-01T00:00:00Z"}]}',
            ),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/v1/models') {
          return http.Response.bytes(
            utf8.encode('{"data":[{"id":"lmstudio-qwen"}]}'),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });
      final discovery = LocalProviderDiscoveryService(client: client);
      final servers = await discovery.discoverAll();
      expect(servers.length, 2);
      final ollama = servers.firstWhere((s) => s.kind == AiProviderKind.ollama);
      expect(ollama.reachable, isTrue);
      expect(ollama.models.single.name, 'qwen2.5vl:7b');
      expect(ollama.models.single.sizeBytes, 1234);
      final lmStudio = servers.firstWhere(
        (s) => s.kind == AiProviderKind.lmStudio,
      );
      expect(lmStudio.reachable, isTrue);
      expect(lmStudio.models.single.name, 'lmstudio-qwen');

      final down = await LocalProviderDiscoveryService(
        client: MockClient((_) async => http.Response('err', 500)),
      ).discoverOllama();
      expect(down.reachable, isFalse);
      expect(down.error, contains('500'));

      final offline = await LocalProviderDiscoveryService(
        client: MockClient((_) async {
          throw http.ClientException('offline');
        }),
      ).discoverLmStudio();
      expect(offline.reachable, isFalse);

      final db = AppDatabase(NativeDatabase.memory());
      try {
        final router = AiRouterEngine(
          db: db,
          secretStore: InMemorySecretStore(),
          httpClient: client,
        );
        final viaRouter = await router.discoverLocalProviders();
        expect(viaRouter.length, 2);
      } finally {
        await db.close();
      }
    });

    test('докачка модели: прогресс, Range resume, лимит размера', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_model_');
      try {
        final model = LocalModelInfo(
          id: 'test-model',
          displayName: 'Test Model',
          family: 'Test',
          parametersBillions: 1,
          quantization: 'Q4_K_M',
          fileSizeBytes: 10,
          vramBytes: 10,
          ramBytes: 10,
          contextLength: 1024,
          supportsVision: false,
          androidFriendly: false,
          defaultKind: AiProviderKind.llamaCpp,
          downloadUrl: 'https://example.test/model.gguf',
        );
        final target = '${tempDir.path}${Platform.pathSeparator}model.gguf';
        final allBytes = <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

        // Обычная загрузка.
        final downloader = HttpModelDownloader(
          client: MockClient((request) async {
            expect(request.headers['range'], isNull);
            return http.Response.bytes(allBytes, 200);
          }),
        );
        final progress = <ModelDownloadProgress>[];
        await for (final item in downloader.download(
          model,
          destinationPath: target,
        )) {
          progress.add(item);
        }
        expect(progress.last.done, isTrue);
        expect(progress.last.receivedBytes, 10);
        expect(progress.last.percent, 100);
        expect(await File(target).readAsBytes(), allBytes);

        // Докачка с Range.
        await File(target).delete();
        final part = File('$target.part');
        await part.writeAsBytes(<int>[1, 2, 3, 4]);
        String? seenRange;
        final resumedDownloader = HttpModelDownloader(
          client: MockClient((request) async {
            seenRange = request.headers['range'];
            return http.Response.bytes(allBytes.sublist(4), 206);
          }),
        );
        final resumedProgress = <ModelDownloadProgress>[];
        await for (final item in resumedDownloader.download(
          model,
          destinationPath: target,
        )) {
          resumedProgress.add(item);
        }
        expect(seenRange, 'bytes=4-');
        expect(resumedProgress.last.resumed, isTrue);
        expect(resumedProgress.last.done, isTrue);
        expect(resumedProgress.last.receivedBytes, 10);
        expect(await File(target).readAsBytes(), allBytes);

        // Лимит размера.
        await File(target).delete();
        final limited = HttpModelDownloader(
          client: MockClient((_) async => http.Response.bytes(allBytes, 200)),
        );
        await expectLater(
          limited
              .download(model, destinationPath: target, maxBytes: 5)
              .drain<void>(),
          throwsA(
            isA<ModelDownloadException>().having(
              (e) => e.code,
              'code',
              'limit_exceeded',
            ),
          ),
        );
        expect(await File(target).exists(), isFalse);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
