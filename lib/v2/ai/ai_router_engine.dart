/// Гибридный AI-оркестратор LAN Sync v2.0 (`AiRouterEngine`).
///
/// Поддерживает облачные (Gemini REST SSE, OpenAI-совместимые Groq/Cerebras/
/// OpenRouter/Cloudflare/SambaNova/NVIDIA/OVH/custom), локальные (Ollama,
/// LM Studio, mistral.rs, llama.cpp) и Telegram-бот провайдеры. Каждый
/// исходящий запрос проходит через [PrivacyGate]; ключи API хранятся только
/// в [SecretStore], в БД пишется лишь ссылка `encrypted_api_key_ref`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;

import '../../core/crypto/secret_store.dart';
import '../../core/database/app_database.dart';
import 'privacy_gate.dart';

// ---------------------------------------------------------------------------
// Провайдеры и конфигурация
// ---------------------------------------------------------------------------

/// Тип AI-провайдера.
enum AiProviderKind {
  gemini,
  groq,
  cerebras,
  openRouter,
  cloudflareWorkersAi,
  sambaNova,
  nvidiaNim,
  ovhCloud,
  customOpenAi,
  mistralRs,
  llamaCpp,
  ollama,
  lmStudio,
  telegramBot,
}

extension AiProviderKindX on AiProviderKind {
  /// Строковое имя для БД/JSON.
  String get wireName => name;

  String get displayName {
    switch (this) {
      case AiProviderKind.gemini:
        return 'Google Gemini';
      case AiProviderKind.groq:
        return 'Groq';
      case AiProviderKind.cerebras:
        return 'Cerebras';
      case AiProviderKind.openRouter:
        return 'OpenRouter';
      case AiProviderKind.cloudflareWorkersAi:
        return 'Cloudflare Workers AI';
      case AiProviderKind.sambaNova:
        return 'SambaNova';
      case AiProviderKind.nvidiaNim:
        return 'NVIDIA NIM';
      case AiProviderKind.ovhCloud:
        return 'OVHcloud AI Endpoints';
      case AiProviderKind.customOpenAi:
        return 'Custom OpenAI-Compatible';
      case AiProviderKind.mistralRs:
        return 'mistral.rs (локально)';
      case AiProviderKind.llamaCpp:
        return 'llama.cpp (локально)';
      case AiProviderKind.ollama:
        return 'Ollama (локально)';
      case AiProviderKind.lmStudio:
        return 'LM Studio (локально)';
      case AiProviderKind.telegramBot:
        return 'Telegram-бот';
    }
  }

  String get defaultEndpoint {
    switch (this) {
      case AiProviderKind.gemini:
        return 'https://generativelanguage.googleapis.com/v1beta';
      case AiProviderKind.groq:
        return 'https://api.groq.com/openai/v1';
      case AiProviderKind.cerebras:
        return 'https://api.cerebras.ai/v1';
      case AiProviderKind.openRouter:
        return 'https://openrouter.ai/api/v1';
      case AiProviderKind.cloudflareWorkersAi:
        return 'https://api.cloudflare.com/client/v4/accounts';
      case AiProviderKind.sambaNova:
        return 'https://api.sambanova.ai/v1';
      case AiProviderKind.nvidiaNim:
        return 'https://integrate.api.nvidia.com/v1';
      case AiProviderKind.ovhCloud:
        return 'https://oai.endpoints.kepler.ai.cloud.ovh.net/v1';
      case AiProviderKind.customOpenAi:
        return '';
      case AiProviderKind.mistralRs:
        return 'http://127.0.0.1:1234/v1';
      case AiProviderKind.llamaCpp:
        return 'http://127.0.0.1:8080/v1';
      case AiProviderKind.ollama:
        return 'http://127.0.0.1:11434';
      case AiProviderKind.lmStudio:
        return 'http://127.0.0.1:1234/v1';
      case AiProviderKind.telegramBot:
        return '';
    }
  }

  String get defaultModelId {
    switch (this) {
      case AiProviderKind.gemini:
        return AiModelDefaults.geminiFlash;
      case AiProviderKind.groq:
        return 'llama-3.3-70b-versatile';
      case AiProviderKind.cerebras:
        return 'llama3.1-8b';
      case AiProviderKind.openRouter:
        return 'meta-llama/llama-3.3-70b-instruct:free';
      case AiProviderKind.cloudflareWorkersAi:
        return '@cf/meta/llama-3.1-8b-instruct';
      case AiProviderKind.sambaNova:
        return 'Meta-Llama-3.3-70B-Instruct';
      case AiProviderKind.nvidiaNim:
        return 'meta/llama-3.3-70b-instruct';
      case AiProviderKind.ovhCloud:
        return 'Meta-Llama-3_3-70B-Instruct';
      case AiProviderKind.customOpenAi:
        return 'default';
      case AiProviderKind.mistralRs:
        return 'Qwen/Qwen2.5-VL-7B-Instruct';
      case AiProviderKind.llamaCpp:
        return 'qwen2.5-vl-7b';
      case AiProviderKind.ollama:
        return 'qwen2.5vl:7b';
      case AiProviderKind.lmStudio:
        return 'local-model';
      case AiProviderKind.telegramBot:
        return 'telegram-bot';
    }
  }

  bool get openAiCompatible {
    switch (this) {
      case AiProviderKind.gemini:
      case AiProviderKind.ollama:
      case AiProviderKind.telegramBot:
        return false;
      default:
        return true;
    }
  }

  bool get local {
    switch (this) {
      case AiProviderKind.mistralRs:
      case AiProviderKind.llamaCpp:
      case AiProviderKind.ollama:
      case AiProviderKind.lmStudio:
        return true;
      default:
        return false;
    }
  }

  bool get isTelegram => this == AiProviderKind.telegramBot;

  bool get isCloud => !local && !isTelegram;

  bool get supportsStreaming => this != AiProviderKind.telegramBot;

  bool get requiresApiKey {
    switch (this) {
      case AiProviderKind.gemini:
      case AiProviderKind.groq:
      case AiProviderKind.cerebras:
      case AiProviderKind.openRouter:
      case AiProviderKind.cloudflareWorkersAi:
      case AiProviderKind.sambaNova:
      case AiProviderKind.nvidiaNim:
      case AiProviderKind.ovhCloud:
        return true;
      default:
        return false;
    }
  }

  static AiProviderKind? tryParse(String? raw) {
    if (raw == null) {
      return null;
    }
    final normalized = raw.trim().toLowerCase().replaceAll(
      RegExp(r'[\s_\-./]+'),
      '',
    );
    switch (normalized) {
      case 'gemini':
      case 'google':
      case 'googlegemini':
      case 'googlegeminifree':
        return AiProviderKind.gemini;
      case 'groq':
      case 'groqfree':
        return AiProviderKind.groq;
      case 'cerebras':
      case 'cerebrasfree':
        return AiProviderKind.cerebras;
      case 'openrouter':
        return AiProviderKind.openRouter;
      case 'cloudflare':
      case 'cloudflareworkersai':
      case 'cloudflareai':
      case 'workersai':
        return AiProviderKind.cloudflareWorkersAi;
      case 'sambanova':
        return AiProviderKind.sambaNova;
      case 'nvidia':
      case 'nvidianim':
      case 'nim':
        return AiProviderKind.nvidiaNim;
      case 'ovh':
      case 'ovhcloud':
      case 'ovhai':
      case 'ovhcloudai':
        return AiProviderKind.ovhCloud;
      case 'custom':
      case 'customopenai':
      case 'openai':
      case 'openaicompatible':
      case 'deepseek':
      case 'xai':
      case 'vllm':
        return AiProviderKind.customOpenAi;
      case 'mistralrs':
        return AiProviderKind.mistralRs;
      case 'llamacpp':
        return AiProviderKind.llamaCpp;
      case 'ollama':
        return AiProviderKind.ollama;
      case 'lmstudio':
        return AiProviderKind.lmStudio;
      case 'telegram':
      case 'telegrambot':
      case 'tgbot':
        return AiProviderKind.telegramBot;
      default:
        return null;
    }
  }

  static AiProviderKind parse(
    String? raw, {
    AiProviderKind fallback = AiProviderKind.customOpenAi,
  }) {
    return tryParse(raw) ?? fallback;
  }
}

/// Модели Gemini по умолчанию (Flash / Flash-Lite / Gemma 4).
class AiModelDefaults {
  AiModelDefaults._();

  static const String geminiFlash = 'gemini-2.5-flash';
  static const String geminiFlashLite = 'gemini-2.5-flash-lite';
  static const String gemma4 = 'gemma-4-27b-it';

  static const List<String> geminiModels = <String>[
    geminiFlash,
    geminiFlashLite,
    gemma4,
  ];

  static List<String> modelsFor(AiProviderKind kind) {
    switch (kind) {
      case AiProviderKind.gemini:
        return geminiModels;
      case AiProviderKind.ollama:
      case AiProviderKind.lmStudio:
      case AiProviderKind.mistralRs:
      case AiProviderKind.llamaCpp:
        return const <String>[
          'qwen2.5-vl:7b',
          'qwen3-vl:4b',
          'qwen3:8b',
          'qwen2.5:7b',
          'gemma3:12b',
        ];
      default:
        return <String>[kind.defaultModelId];
    }
  }
}

/// Конфигурация AI-провайдера. Ключ API здесь не хранится — только ссылка
/// [apiKeySecretRef] на запись в [SecretStore].
class AiProviderConfig {
  const AiProviderConfig({
    required this.id,
    required this.kind,
    required this.name,
    this.endpoint,
    this.botUsername,
    this.modelId,
    this.apiKeySecretRef,
    this.supportsVision = false,
    this.privacyLevel = AiPrivacyLevel.sanitizedCloud,
    this.priority = 100,
    this.rateLimitPerMinute = 15,
    this.enabled = true,
    this.timeout = const Duration(seconds: 60),
    this.lastStatus,
    this.lastLatencyMs,
    this.lastError,
    this.lastCheckedAtMs,
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  final String id;
  final AiProviderKind kind;
  final String name;
  final String? endpoint;
  final String? botUsername;
  final String? modelId;
  final String? apiKeySecretRef;
  final bool supportsVision;
  final AiPrivacyLevel privacyLevel;
  final int priority;
  final int rateLimitPerMinute;
  final bool enabled;
  final Duration timeout;
  final String? lastStatus;
  final int? lastLatencyMs;
  final String? lastError;
  final int? lastCheckedAtMs;
  final int createdAtMs;
  final int updatedAtMs;

  String get effectiveEndpoint {
    final configured = endpoint?.trim() ?? '';
    if (configured.isNotEmpty) {
      return configured;
    }
    return kind.defaultEndpoint;
  }

  String get resolvedModelId {
    final configured = modelId?.trim() ?? '';
    return configured.isNotEmpty ? configured : kind.defaultModelId;
  }

  String? get normalizedBotUsername {
    final raw = (botUsername ?? endpoint ?? '').trim();
    if (raw.isEmpty) {
      return null;
    }
    return raw.replaceFirst(RegExp(r'^@'), '');
  }

  bool get hasApiKeyReference =>
      apiKeySecretRef != null && apiKeySecretRef!.trim().isNotEmpty;

  AiProviderConfig copyWith({
    String? id,
    AiProviderKind? kind,
    String? name,
    String? endpoint,
    String? botUsername,
    String? modelId,
    String? apiKeySecretRef,
    bool? supportsVision,
    AiPrivacyLevel? privacyLevel,
    int? priority,
    int? rateLimitPerMinute,
    bool? enabled,
    Duration? timeout,
    String? lastStatus,
    int? lastLatencyMs,
    String? lastError,
    int? lastCheckedAtMs,
    int? createdAtMs,
    int? updatedAtMs,
  }) {
    return AiProviderConfig(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      endpoint: endpoint ?? this.endpoint,
      botUsername: botUsername ?? this.botUsername,
      modelId: modelId ?? this.modelId,
      apiKeySecretRef: apiKeySecretRef ?? this.apiKeySecretRef,
      supportsVision: supportsVision ?? this.supportsVision,
      privacyLevel: privacyLevel ?? this.privacyLevel,
      priority: priority ?? this.priority,
      rateLimitPerMinute: rateLimitPerMinute ?? this.rateLimitPerMinute,
      enabled: enabled ?? this.enabled,
      timeout: timeout ?? this.timeout,
      lastStatus: lastStatus ?? this.lastStatus,
      lastLatencyMs: lastLatencyMs ?? this.lastLatencyMs,
      lastError: lastError ?? this.lastError,
      lastCheckedAtMs: lastCheckedAtMs ?? this.lastCheckedAtMs,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'kind': kind.wireName,
      'name': name,
      'endpoint': endpoint,
      'botUsername': botUsername,
      'modelId': modelId,
      'supportsVision': supportsVision,
      'privacyLevel': privacyLevel.wireName,
      'priority': priority,
      'rateLimitPerMinute': rateLimitPerMinute,
      'enabled': enabled,
      'timeoutMs': timeout.inMilliseconds,
    };
  }

  /// Экспорт без секретов: ссылка на ключ скрыта, значение ключа никогда не
  /// попадает в экспорт.
  Map<String, Object?> toExportJson() {
    return <String, Object?>{
      ...toJson(),
      'apiKeyConfigured': hasApiKeyReference,
      'apiKeyMasked': hasApiKeyReference ? '••••••••' : null,
    };
  }

  factory AiProviderConfig.fromJson(Map<String, Object?> json) {
    final kind = AiProviderKindX.parse(json['kind']?.toString());
    final timeoutMs = json['timeoutMs'];
    return AiProviderConfig(
      id: json['id']?.toString() ?? '',
      kind: kind,
      name: json['name']?.toString() ?? kind.displayName,
      endpoint: json['endpoint']?.toString(),
      botUsername: json['botUsername']?.toString(),
      modelId: json['modelId']?.toString(),
      apiKeySecretRef: null,
      supportsVision: json['supportsVision'] == true,
      privacyLevel: AiPrivacyLevelX.parse(
        json['privacyLevel']?.toString(),
        fallback: AiPrivacyLevel.sanitizedCloud,
      ),
      priority: _asInt(json['priority'], 100),
      rateLimitPerMinute: _asInt(json['rateLimitPerMinute'], 15),
      enabled: json['enabled'] != false,
      timeout: Duration(
        milliseconds: timeoutMs is num
            ? timeoutMs.toInt().clamp(1000, 600000)
            : 60000,
      ),
    );
  }

  factory AiProviderConfig.fromDb(AiProvider row) {
    return AiProviderConfig(
      id: row.id,
      kind: AiProviderKindX.parse(row.kind),
      name: row.name,
      endpoint: row.endpoint,
      botUsername: row.botUsername,
      modelId: row.modelId,
      apiKeySecretRef: row.encryptedApiKeyRef,
      supportsVision: row.supportsVision,
      privacyLevel: AiPrivacyLevelX.parse(
        row.privacyLevel,
        fallback: AiPrivacyLevel.sanitizedCloud,
      ),
      priority: row.priority,
      rateLimitPerMinute: row.rateLimitPerMinute,
      enabled: row.enabled,
      timeout: const Duration(seconds: 60),
      lastStatus: row.lastStatus,
      lastLatencyMs: row.lastLatencyMs,
      lastError: row.lastError,
      lastCheckedAtMs: row.lastCheckedAtMs,
      createdAtMs: row.createdAtMs,
      updatedAtMs: row.updatedAtMs,
    );
  }

  AiProvidersCompanion toDbCompanion({
    required int nowMs,
    int? createdAtMsOverride,
  }) {
    return AiProvidersCompanion(
      id: Value(id),
      kind: Value(kind.wireName),
      name: Value(name),
      endpoint: Value(endpoint),
      botUsername: Value(botUsername),
      modelId: Value(modelId),
      encryptedApiKeyRef: Value(apiKeySecretRef),
      supportsVision: Value(supportsVision),
      privacyLevel: Value(privacyLevel.wireName),
      priority: Value(priority),
      rateLimitPerMinute: Value(rateLimitPerMinute),
      enabled: Value(enabled),
      lastStatus: Value(lastStatus),
      lastLatencyMs: Value(lastLatencyMs),
      lastError: Value(lastError),
      lastCheckedAtMs: Value(lastCheckedAtMs),
      createdAtMs: Value(
        createdAtMsOverride ?? (createdAtMs > 0 ? createdAtMs : nowMs),
      ),
      updatedAtMs: Value(nowMs),
    );
  }

  static int _asInt(Object? value, int fallback) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }
}

// ---------------------------------------------------------------------------
// Запрос/ответ, отмена
// ---------------------------------------------------------------------------

/// Тип модальности запроса.
enum AiModality { text, image, audio, video }

/// Реплика истории чата.
class AiChatTurn {
  const AiChatTurn({required this.role, required this.content});

  final String role;
  final String content;

  Map<String, Object?> toJson() => <String, Object?>{
    'role': role,
    'content': content,
  };
}

/// Входное изображение (алиас на [PrivacyImageInput]).
typedef AiImageInput = PrivacyImageInput;

/// Токен отмены запроса.
class AiCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw const AiRequestCancelledException();
    }
  }
}

class AiRequestCancelledException implements Exception {
  const AiRequestCancelledException();

  @override
  String toString() => 'AiRequestCancelledException';
}

/// Единый запрос к AI-роутеру.
class AiRequest {
  const AiRequest({
    required this.prompt,
    this.system,
    this.images = const <PrivacyImageInput>[],
    this.history = const <AiChatTurn>[],
    this.modality = AiModality.text,
    this.maxTokens = 1024,
    this.temperature = 0.3,
    this.stream = false,
    this.explicitUserAction = false,
    this.requiredPrivacyLevel,
    this.relativePath,
    this.category,
    this.privacyOverride,
    this.rootDirectory,
    this.token,
  });

  final String prompt;
  final String? system;
  final List<PrivacyImageInput> images;
  final List<AiChatTurn> history;
  final AiModality modality;
  final int maxTokens;
  final double temperature;
  final bool stream;
  final bool explicitUserAction;
  final AiPrivacyLevel? requiredPrivacyLevel;
  final String? relativePath;
  final String? category;
  final String? privacyOverride;
  final String? rootDirectory;
  final AiCancellationToken? token;

  AiRequest copyWith({
    String? prompt,
    String? system,
    List<PrivacyImageInput>? images,
    List<AiChatTurn>? history,
    AiModality? modality,
    int? maxTokens,
    double? temperature,
    bool? stream,
    bool? explicitUserAction,
    AiPrivacyLevel? requiredPrivacyLevel,
    String? relativePath,
    String? category,
    String? privacyOverride,
    String? rootDirectory,
    AiCancellationToken? token,
  }) {
    return AiRequest(
      prompt: prompt ?? this.prompt,
      system: system ?? this.system,
      images: images ?? this.images,
      history: history ?? this.history,
      modality: modality ?? this.modality,
      maxTokens: maxTokens ?? this.maxTokens,
      temperature: temperature ?? this.temperature,
      stream: stream ?? this.stream,
      explicitUserAction: explicitUserAction ?? this.explicitUserAction,
      requiredPrivacyLevel: requiredPrivacyLevel ?? this.requiredPrivacyLevel,
      relativePath: relativePath ?? this.relativePath,
      category: category ?? this.category,
      privacyOverride: privacyOverride ?? this.privacyOverride,
      rootDirectory: rootDirectory ?? this.rootDirectory,
      token: token ?? this.token,
    );
  }
}

/// Ответ провайдера до нормализации роутером.
class AiProviderRawResponse {
  const AiProviderRawResponse({
    required this.text,
    required this.modelId,
    required this.latencyMs,
    this.promptTokens,
    this.completionTokens,
  });

  final String text;
  final String modelId;
  final int latencyMs;
  final int? promptTokens;
  final int? completionTokens;
}

/// Финальный ответ роутера.
class AiResponse {
  const AiResponse({
    required this.text,
    required this.providerId,
    required this.modelId,
    required this.latencyMs,
    this.promptTokens,
    this.completionTokens,
    this.chunks = const <String>[],
    this.streamed = false,
    this.attemptedProviders = const <String>[],
    this.fallbackCount = 0,
    this.providerLabel = '',
  });

  final String text;
  final String providerId;
  final String modelId;
  final int latencyMs;
  final int? promptTokens;
  final int? completionTokens;
  final List<String> chunks;
  final bool streamed;
  final List<String> attemptedProviders;
  final int fallbackCount;
  final String providerLabel;
}

/// Чанк потокового ответа роутера.
class AiStreamChunk {
  const AiStreamChunk({
    required this.delta,
    required this.providerId,
    required this.modelId,
    this.done = false,
    this.promptTokens,
    this.completionTokens,
    this.providerLabel = '',
  });

  final String delta;
  final String providerId;
  final String modelId;
  final bool done;
  final int? promptTokens;
  final int? completionTokens;
  final String providerLabel;
}

/// Чанк потокового ответа адаптера.
class AiAdapterChunk {
  const AiAdapterChunk({
    this.delta = '',
    this.done = false,
    this.promptTokens,
    this.completionTokens,
    this.modelId,
  });

  final String delta;
  final bool done;
  final int? promptTokens;
  final int? completionTokens;
  final String? modelId;
}

/// Статус здоровья провайдера.
enum AiHealthStatus { unknown, ok, degraded, down, blocked }

extension AiHealthStatusX on AiHealthStatus {
  String get wireName => name;

  static AiHealthStatus tryParse(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'ok':
      case 'healthy':
      case 'up':
        return AiHealthStatus.ok;
      case 'degraded':
      case 'rate_limited':
      case 'warning':
        return AiHealthStatus.degraded;
      case 'down':
      case 'error':
      case 'unavailable':
        return AiHealthStatus.down;
      case 'blocked':
        return AiHealthStatus.blocked;
      default:
        return AiHealthStatus.unknown;
    }
  }
}

/// Результат проверки здоровья/квоты провайдера.
class AiProviderHealth {
  const AiProviderHealth({
    required this.providerId,
    required this.status,
    this.latencyMs,
    this.message,
    this.checkedAtMs,
    this.models = const <String>[],
  });

  final String providerId;
  final AiHealthStatus status;
  final int? latencyMs;
  final String? message;
  final int? checkedAtMs;
  final List<String> models;

  bool get isHealthy => status == AiHealthStatus.ok;

  Map<String, Object?> toJson() => <String, Object?>{
    'providerId': providerId,
    'status': status.wireName,
    'latencyMs': latencyMs,
    'message': message,
    'checkedAtMs': checkedAtMs,
    'models': models,
  };
}

/// Вид ошибки AI-провайдера.
enum AiProviderErrorKind {
  rateLimited,
  serverError,
  timeout,
  network,
  auth,
  emptyResponse,
  cancelled,
  blockedByPrivacy,
  invalidResponse,
  notConfigured,
  quotaExceeded,
  unknown,
}

class AiProviderException implements Exception {
  const AiProviderException({
    required this.kind,
    required this.message,
    this.providerId,
    this.statusCode,
    this.retryAfter,
  });

  final AiProviderErrorKind kind;
  final String message;
  final String? providerId;
  final int? statusCode;
  final Duration? retryAfter;

  bool get retryable {
    switch (kind) {
      case AiProviderErrorKind.rateLimited:
      case AiProviderErrorKind.serverError:
      case AiProviderErrorKind.timeout:
      case AiProviderErrorKind.network:
      case AiProviderErrorKind.emptyResponse:
      case AiProviderErrorKind.notConfigured:
      case AiProviderErrorKind.quotaExceeded:
        return true;
      default:
        return false;
    }
  }

  @override
  String toString() {
    final buffer = StringBuffer('AiProviderException(${kind.name}');
    if (statusCode != null) {
      buffer.write(', status=$statusCode');
    }
    if (providerId != null) {
      buffer.write(', provider=$providerId');
    }
    buffer.write('): $message');
    return buffer.toString();
  }
}

// ---------------------------------------------------------------------------
// Парсеры SSE и NDJSON
// ---------------------------------------------------------------------------

class SseEvent {
  const SseEvent({this.event, required this.data, this.id, this.retry});

  final String? event;
  final String data;
  final String? id;
  final int? retry;

  @override
  String toString() => 'SseEvent(event=$event, data=$data)';
}

class SseParserException implements Exception {
  const SseParserException(this.message);

  final String message;

  @override
  String toString() => 'SseParserException: $message';
}

/// Потоковый парсер Server-Sent Events.
///
/// Корректно обрабатывает частичные чанки (включая разрезанные UTF-8
/// последовательности), многострочные `data:`, комментарии, `event:`/`id:`/
/// `retry:`, `[DONE]` и ограничения размера строки/события.
class SseParser {
  SseParser({this.maxEventBytes = 1024 * 1024, this.maxEvents = 100000});

  final int maxEventBytes;
  final int maxEvents;

  final List<int> _lineBytes = <int>[];
  final List<String> _dataLines = <String>[];
  String? _eventName;
  String? _lastId;
  int? _retryMs;
  int _pendingDataBytes = 0;
  int _eventCount = 0;
  bool _done = false;

  bool get isDone => _done;
  int get eventCount => _eventCount;

  List<SseEvent> addChunk(List<int> bytes) {
    final events = <SseEvent>[];
    if (bytes.isEmpty) {
      return events;
    }
    for (final byte in bytes) {
      if (byte == 0x0A) {
        final line = _takeLine();
        _processLine(line, events);
      } else {
        _lineBytes.add(byte);
        if (_lineBytes.length > maxEventBytes) {
          throw const SseParserException('SSE line exceeds limit');
        }
      }
    }
    return events;
  }

  List<SseEvent> addString(String chunk) => addChunk(utf8.encode(chunk));

  List<SseEvent> flush() {
    final events = <SseEvent>[];
    if (_lineBytes.isNotEmpty) {
      final line = _takeLine();
      _processLine(line, events);
    }
    _dispatch(events);
    return events;
  }

  String _takeLine() {
    var end = _lineBytes.length;
    if (end > 0 && _lineBytes[end - 1] == 0x0D) {
      end--;
    }
    final bytes = end == _lineBytes.length
        ? List<int>.from(_lineBytes)
        : _lineBytes.sublist(0, end);
    _lineBytes.clear();
    return utf8.decode(bytes, allowMalformed: true);
  }

  void _processLine(String line, List<SseEvent> events) {
    if (_done) {
      return;
    }
    if (line.isEmpty) {
      _dispatch(events);
      return;
    }
    if (line.startsWith(':')) {
      // Комментарий/keepalive.
      return;
    }
    final colon = line.indexOf(':');
    String field;
    String value;
    if (colon < 0) {
      field = line;
      value = '';
    } else {
      field = line.substring(0, colon);
      value = line.substring(colon + 1);
      if (value.startsWith(' ')) {
        value = value.substring(1);
      }
    }
    switch (field) {
      case 'data':
        _pendingDataBytes += value.length;
        if (_pendingDataBytes > maxEventBytes) {
          throw const SseParserException('SSE event data exceeds limit');
        }
        _dataLines.add(value);
        break;
      case 'event':
        _eventName = value;
        break;
      case 'id':
        _lastId = value;
        break;
      case 'retry':
        _retryMs = int.tryParse(value.trim());
        break;
      default:
        break;
    }
  }

  void _dispatch(List<SseEvent> events) {
    if (_dataLines.isEmpty && _eventName == null) {
      _resetEvent();
      return;
    }
    _eventCount++;
    if (_eventCount > maxEvents) {
      throw const SseParserException('SSE event count exceeds limit');
    }
    final data = _dataLines.join('\n');
    final event = SseEvent(
      event: _eventName,
      data: data,
      id: _lastId,
      retry: _retryMs,
    );
    events.add(event);
    if (data.trim() == '[DONE]') {
      _done = true;
    }
    _resetEvent();
  }

  void _resetEvent() {
    _dataLines.clear();
    _eventName = null;
    _retryMs = null;
    _pendingDataBytes = 0;
  }

  /// Потоковый разбор SSE из байтового потока.
  static Stream<SseEvent> parseStream(
    Stream<List<int>> bytes, {
    int maxEventBytes = 1024 * 1024,
    int maxEvents = 100000,
  }) async* {
    final parser = SseParser(
      maxEventBytes: maxEventBytes,
      maxEvents: maxEvents,
    );
    await for (final chunk in bytes) {
      for (final event in parser.addChunk(chunk)) {
        yield event;
        if (parser.isDone) {
          return;
        }
      }
    }
    for (final event in parser.flush()) {
      yield event;
    }
  }
}

class NdjsonParserException implements Exception {
  const NdjsonParserException(this.message);

  final String message;

  @override
  String toString() => 'NdjsonParserException: $message';
}

/// Потоковый парсер NDJSON (по строке на JSON-объект).
class NdjsonParser {
  NdjsonParser({this.maxLineBytes = 1024 * 1024});

  final int maxLineBytes;
  final List<int> _lineBytes = <int>[];

  List<String> addChunk(List<int> bytes) {
    final lines = <String>[];
    for (final byte in bytes) {
      if (byte == 0x0A) {
        final line = _takeLine();
        if (line.isNotEmpty) {
          lines.add(line);
        }
      } else {
        _lineBytes.add(byte);
        if (_lineBytes.length > maxLineBytes) {
          throw const NdjsonParserException('NDJSON line exceeds limit');
        }
      }
    }
    return lines;
  }

  List<String> addString(String chunk) => addChunk(utf8.encode(chunk));

  List<String> flush() {
    final lines = <String>[];
    if (_lineBytes.isNotEmpty) {
      final line = _takeLine();
      if (line.isNotEmpty) {
        lines.add(line);
      }
    }
    return lines;
  }

  String _takeLine() {
    var end = _lineBytes.length;
    if (end > 0 && _lineBytes[end - 1] == 0x0D) {
      end--;
    }
    final bytes = end == _lineBytes.length
        ? List<int>.from(_lineBytes)
        : _lineBytes.sublist(0, end);
    _lineBytes.clear();
    return utf8.decode(bytes, allowMalformed: true).trim();
  }
}

// ---------------------------------------------------------------------------
// Адаптеры провайдеров
// ---------------------------------------------------------------------------

/// Контракт адаптера AI-провайдера.
abstract class AiProviderAdapter {
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  });

  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  });

  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  });
}

/// Сообщение/обновление от Telegram-бота (UpdateNewMessage/UpdateEditMessage).
class TelegramBotMessage {
  const TelegramBotMessage({
    required this.botUsername,
    required this.text,
    this.id = '',
    this.isEdit = false,
    this.isFinal = false,
    this.isService = false,
    this.fromBot = true,
    this.buttons = const <String>[],
    this.timestampMs,
  });

  final String id;
  final String botUsername;
  final String text;
  final bool isEdit;
  final bool isFinal;
  final bool isService;
  final bool fromBot;
  final List<String> buttons;
  final int? timestampMs;
}

/// Транспорт Telegram-бота (в продакшене — MTProto/grammers, в тестах —
/// [InMemoryTelegramBotTransport]).
abstract class TelegramBotTransport {
  Future<void> sendQuery({
    required String botUsername,
    required String text,
    String? requestId,
  });

  Stream<TelegramBotMessage> incomingMessages({
    required String botUsername,
    String? requestId,
  });

  Future<bool> ping({required String botUsername});
}

/// Очистка текста ответа Telegram-бота от служебной разметки и кнопок.
String cleanTelegramBotText(String input) {
  if (input.isEmpty) {
    return '';
  }
  var text = input;
  // Служебные HTML-теги Telegram.
  text = text.replaceAll(RegExp(r'<[^>]{0,200}>'), '');
  text = text
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
  // Markdown-разметка.
  text = text.replaceAll('**', '');
  text = text.replaceAll('__', '');
  text = text.replaceAll('~~', '');
  text = text.replaceAll('`', '');
  // Кнопки/служебные строки.
  final lines = text.split('\n');
  final cleanedLines = <String>[];
  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      cleanedLines.add('');
      continue;
    }
    if (RegExp(r'^\[[^\]]+\]\([^)]+\)$').hasMatch(line)) {
      // Строка-кнопка в markdown-виде.
      continue;
    }
    if (RegExp(r'^InlineKeyboardButton\(.*\)$').hasMatch(line)) {
      continue;
    }
    if (RegExp(r'^(Кнопка|Button)\s*:').hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^(Сообщение изменено|edited message|edited)$',
      caseSensitive: false,
    ).hasMatch(line)) {
      continue;
    }
    cleanedLines.add(line);
  }
  text = cleanedLines.join('\n');
  // Невидимые служебные символы.
  text = text.replaceAll('\u200b', '').replaceAll('\u2060', '');
  text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text.trim();
}

/// In-memory транспорт Telegram-бота для тестов (без MTProto).
class InMemoryTelegramBotTransport implements TelegramBotTransport {
  InMemoryTelegramBotTransport();

  final List<({String botUsername, String text, String? requestId})>
  sentQueries = <({String botUsername, String text, String? requestId})>[];
  final StreamController<TelegramBotMessage> _controller =
      StreamController<TelegramBotMessage>.broadcast();
  bool available = true;

  @override
  Future<void> sendQuery({
    required String botUsername,
    required String text,
    String? requestId,
  }) async {
    sentQueries.add((
      botUsername: botUsername,
      text: text,
      requestId: requestId,
    ));
  }

  @override
  Stream<TelegramBotMessage> incomingMessages({
    required String botUsername,
    String? requestId,
  }) {
    return _controller.stream;
  }

  @override
  Future<bool> ping({required String botUsername}) async => available;

  void push(TelegramBotMessage message) {
    _controller.add(message);
  }

  Future<void> close() async {
    await _controller.close();
  }
}

/// HTTP-адаптер облачных, OpenAI-совместимых, локальных и Telegram-бот
/// провайдеров.
class HttpAiProviderAdapter implements AiProviderAdapter {
  HttpAiProviderAdapter({
    http.Client? client,
    this.telegramTransport,
    DateTime Function()? now,
    this.defaultTimeout = const Duration(seconds: 60),
    this.telegramDebounce = const Duration(milliseconds: 2500),
    this.telegramStopSymbols = const <String>['∎', '⏹', '■'],
  }) : _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  final http.Client _client;
  final TelegramBotTransport? telegramTransport;
  final DateTime Function() _now;
  final Duration defaultTimeout;
  final Duration telegramDebounce;
  final List<String> telegramStopSymbols;
  int _requestCounter = 0;

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    final stopwatch = Stopwatch()..start();
    final buffer = StringBuffer();
    String? modelId;
    int? promptTokens;
    int? completionTokens;
    try {
      await for (final chunk in stream(
        config,
        request.copyWith(stream: true),
        apiKey: apiKey,
      )) {
        if (chunk.delta.isNotEmpty) {
          buffer.write(chunk.delta);
        }
        modelId = chunk.modelId ?? modelId;
        promptTokens = chunk.promptTokens ?? promptTokens;
        completionTokens = chunk.completionTokens ?? completionTokens;
      }
    } on AiProviderException {
      rethrow;
    } catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.unknown,
        message: redactForLogText('$error'),
        providerId: config.id,
      );
    }
    stopwatch.stop();
    final text = buffer.toString().trim();
    if (text.isEmpty) {
      throw AiProviderException(
        kind: AiProviderErrorKind.emptyResponse,
        message: 'Провайдер вернул пустой ответ',
        providerId: config.id,
      );
    }
    return AiProviderRawResponse(
      text: text,
      modelId: modelId ?? config.resolvedModelId,
      latencyMs: stopwatch.elapsedMilliseconds,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) {
    if (config.kind == AiProviderKind.gemini) {
      return _geminiStream(config, request, apiKey);
    }
    if (config.kind == AiProviderKind.ollama) {
      return _ollamaStream(config, request, apiKey);
    }
    if (config.kind == AiProviderKind.telegramBot) {
      return _telegramStream(config, request);
    }
    return _openAiStream(config, request, apiKey);
  }

  // --- Gemini REST SSE ---

  Stream<AiAdapterChunk> _geminiStream(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  ) async* {
    final base = config.effectiveEndpoint;
    if (base.isEmpty) {
      throw AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Не указан endpoint Gemini',
        providerId: config.id,
      );
    }
    final model = config.resolvedModelId;
    final uri = Uri.parse(
      '${_joinUrl(base, '/models/${Uri.encodeComponent(model)}:streamGenerateContent')}'
      '?alt=sse',
    );
    final headers = <String, String>{
      'content-type': 'application/json',
      'accept': 'text/event-stream',
      if (apiKey != null && apiKey.trim().isNotEmpty)
        'x-goog-api-key': apiKey.trim(),
    };
    String? systemText = request.system?.trim();
    final contents = <Map<String, Object?>>[];
    for (final turn in request.history) {
      if (turn.role == 'system') {
        final trimmed = turn.content.trim();
        if (trimmed.isNotEmpty) {
          systemText = systemText == null || systemText.isEmpty
              ? trimmed
              : '$systemText\n$trimmed';
        }
        continue;
      }
      contents.add(<String, Object?>{
        'role': turn.role == 'assistant' ? 'model' : 'user',
        'parts': <Map<String, Object?>>[
          <String, Object?>{'text': turn.content},
        ],
      });
    }
    final parts = <Map<String, Object?>>[];
    if (request.prompt.isNotEmpty) {
      parts.add(<String, Object?>{'text': request.prompt});
    }
    for (final image in request.images) {
      parts.add(<String, Object?>{
        'inline_data': <String, Object?>{
          'mime_type': image.mimeType,
          'data': base64Encode(image.bytes),
        },
      });
    }
    if (parts.isEmpty) {
      parts.add(<String, Object?>{'text': ''});
    }
    contents.add(<String, Object?>{'role': 'user', 'parts': parts});
    final body = <String, Object?>{
      'contents': contents,
      if (systemText != null && systemText.isNotEmpty)
        'systemInstruction': <String, Object?>{
          'parts': <Map<String, Object?>>[
            <String, Object?>{'text': systemText},
          ],
        },
      'generationConfig': <String, Object?>{
        'maxOutputTokens': request.maxTokens,
        'temperature': request.temperature,
      },
    };

    final response = await _postForStream(
      config,
      uri,
      headers: headers,
      body: body,
      apiKey: apiKey,
    );
    var produced = false;
    int? promptTokens;
    int? completionTokens;
    String? returnedModel;
    final parser = SseParser();
    try {
      await for (final chunk in _withTimeout(response.stream, config.timeout)) {
        for (final event in parser.addChunk(chunk)) {
          final trimmed = event.data.trim();
          if (trimmed == '[DONE]') {
            continue;
          }
          if (trimmed.isEmpty) {
            continue;
          }
          final decoded = _decodeJsonObject(trimmed, config.id);
          if (decoded == null) {
            continue;
          }
          final error = decoded['error'];
          if (error is Map) {
            throw _geminiError(config, error);
          }
          final candidates = decoded['candidates'];
          if (candidates is List) {
            for (final candidate in candidates) {
              if (candidate is! Map) {
                continue;
              }
              final content = candidate['content'];
              if (content is Map) {
                final parts = content['parts'];
                if (parts is List) {
                  for (final part in parts) {
                    if (part is Map && part['text'] is String) {
                      final text = part['text'] as String;
                      if (text.isNotEmpty) {
                        produced = true;
                        yield AiAdapterChunk(delta: text);
                      }
                    }
                  }
                }
              }
            }
          }
          final usage = decoded['usageMetadata'];
          if (usage is Map) {
            promptTokens =
                _intOrNull(usage['promptTokenCount']) ?? promptTokens;
            completionTokens =
                _intOrNull(usage['candidatesTokenCount']) ?? completionTokens;
          }
          if (decoded['modelVersion'] is String) {
            returnedModel = decoded['modelVersion'] as String;
          }
        }
      }
      for (final event in parser.flush()) {
        final trimmed = event.data.trim();
        if (trimmed.isEmpty || trimmed == '[DONE]') {
          continue;
        }
        final decoded = _decodeJsonObject(trimmed, config.id);
        if (decoded == null) {
          continue;
        }
        final candidates = decoded['candidates'];
        if (candidates is List) {
          for (final candidate in candidates) {
            if (candidate is! Map) {
              continue;
            }
            final content = candidate['content'];
            if (content is Map) {
              final parts = content['parts'];
              if (parts is List) {
                for (final part in parts) {
                  if (part is Map && part['text'] is String) {
                    final text = part['text'] as String;
                    if (text.isNotEmpty) {
                      produced = true;
                      yield AiAdapterChunk(delta: text);
                    }
                  }
                }
              }
            }
          }
        }
        final usage = decoded['usageMetadata'];
        if (usage is Map) {
          promptTokens = _intOrNull(usage['promptTokenCount']) ?? promptTokens;
          completionTokens =
              _intOrNull(usage['candidatesTokenCount']) ?? completionTokens;
        }
      }
    } on AiProviderException {
      rethrow;
    } on TimeoutException {
      throw AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'Таймаут чтения ответа Gemini',
        providerId: config.id,
      );
    } catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('$error'),
        providerId: config.id,
      );
    }
    if (!produced) {
      throw AiProviderException(
        kind: AiProviderErrorKind.emptyResponse,
        message: 'Gemini вернул пустой ответ',
        providerId: config.id,
      );
    }
    yield AiAdapterChunk(
      done: true,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      modelId: returnedModel ?? model,
    );
  }

  AiProviderException _geminiError(
    AiProviderConfig config,
    Map<Object?, Object?> error,
  ) {
    final code = _intOrNull(error['code']) ?? _intOrNull(error['status']);
    final status = error['status']?.toString().toUpperCase();
    if (code == 429 || status == 'RESOURCE_EXHAUSTED') {
      return AiProviderException(
        kind: AiProviderErrorKind.rateLimited,
        message: 'Gemini: превышена квота/лимит запросов',
        providerId: config.id,
        statusCode: code ?? 429,
      );
    }
    if (code == 401 || code == 403) {
      return AiProviderException(
        kind: AiProviderErrorKind.auth,
        message: 'Gemini: ошибка авторизации API-ключа',
        providerId: config.id,
        statusCode: code,
      );
    }
    return AiProviderException(
      kind: AiProviderErrorKind.serverError,
      message: 'Gemini: ошибка API (${code ?? 'unknown'})',
      providerId: config.id,
      statusCode: code,
    );
  }

  // --- OpenAI-совместимые провайдеры ---

  Stream<AiAdapterChunk> _openAiStream(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  ) async* {
    final base = config.effectiveEndpoint;
    if (base.isEmpty) {
      throw AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Не указан endpoint провайдера',
        providerId: config.id,
      );
    }
    final lowerBase = base.toLowerCase();
    final uri = Uri.parse(
      lowerBase.endsWith('/chat/completions')
          ? base
          : _joinUrl(base, '/chat/completions'),
    );
    final model = config.resolvedModelId;
    final messages = <Map<String, Object?>>[];
    final system = request.system?.trim() ?? '';
    if (system.isNotEmpty) {
      messages.add(<String, Object?>{'role': 'system', 'content': system});
    }
    for (final turn in request.history) {
      final role = switch (turn.role) {
        'assistant' => 'assistant',
        'system' => 'system',
        _ => 'user',
      };
      messages.add(<String, Object?>{'role': role, 'content': turn.content});
    }
    final userContent = <Object?>[];
    if (request.images.isEmpty) {
      messages.add(<String, Object?>{
        'role': 'user',
        'content': request.prompt,
      });
    } else {
      userContent.add(<String, Object?>{
        'type': 'text',
        'text': request.prompt,
      });
      for (final image in request.images) {
        userContent.add(<String, Object?>{
          'type': 'image_url',
          'image_url': <String, Object?>{
            'url': 'data:${image.mimeType};base64,${base64Encode(image.bytes)}',
          },
        });
      }
      messages.add(<String, Object?>{'role': 'user', 'content': userContent});
    }
    final headers = <String, String>{
      'content-type': 'application/json',
      'accept': 'text/event-stream',
      if (apiKey != null && apiKey.trim().isNotEmpty)
        'authorization': 'Bearer ${apiKey.trim()}',
      if (config.kind == AiProviderKind.openRouter) ...<String, String>{
        'http-referer': 'https://lansync.local',
        'x-title': 'LAN Sync',
      },
    };
    final body = <String, Object?>{
      'model': model,
      'messages': messages,
      'max_tokens': request.maxTokens,
      'temperature': request.temperature,
      'stream': true,
    };
    final response = await _postForStream(
      config,
      uri,
      headers: headers,
      body: body,
      apiKey: apiKey,
    );

    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('application/json') &&
        !contentType.contains('event-stream')) {
      final bytes = await _readAllLimited(response.stream, 8 * 1024 * 1024);
      final text = utf8.decode(bytes, allowMalformed: true);
      final decoded = _decodeJsonObject(text, config.id);
      if (decoded == null) {
        throw AiProviderException(
          kind: AiProviderErrorKind.invalidResponse,
          message: 'Некорректный JSON-ответ провайдера',
          providerId: config.id,
        );
      }
      yield* _openAiJsonResponse(config, decoded, model);
      return;
    }

    var produced = false;
    int? promptTokens;
    int? completionTokens;
    String? returnedModel;
    final parser = SseParser();
    try {
      await for (final chunk in _withTimeout(response.stream, config.timeout)) {
        for (final event in parser.addChunk(chunk)) {
          final trimmed = event.data.trim();
          if (trimmed.isEmpty) {
            continue;
          }
          if (trimmed == '[DONE]') {
            continue;
          }
          final decoded = _decodeJsonObject(trimmed, config.id);
          if (decoded == null) {
            continue;
          }
          final error = decoded['error'];
          if (error != null) {
            throw _openAiError(config, error, null);
          }
          if (decoded['model'] is String) {
            returnedModel = decoded['model'] as String;
          }
          final parsed = _extractOpenAiContent(decoded);
          if (parsed.delta.isNotEmpty) {
            produced = true;
            yield AiAdapterChunk(delta: parsed.delta);
          }
          if (parsed.promptTokens != null) {
            promptTokens = parsed.promptTokens;
          }
          if (parsed.completionTokens != null) {
            completionTokens = parsed.completionTokens;
          }
        }
      }
      for (final event in parser.flush()) {
        final trimmed = event.data.trim();
        if (trimmed.isEmpty || trimmed == '[DONE]') {
          continue;
        }
        final decoded = _decodeJsonObject(trimmed, config.id);
        if (decoded == null) {
          continue;
        }
        final parsed = _extractOpenAiContent(decoded);
        if (parsed.delta.isNotEmpty) {
          produced = true;
          yield AiAdapterChunk(delta: parsed.delta);
        }
        if (parsed.promptTokens != null) {
          promptTokens = parsed.promptTokens;
        }
        if (parsed.completionTokens != null) {
          completionTokens = parsed.completionTokens;
        }
      }
    } on AiProviderException {
      rethrow;
    } on TimeoutException {
      throw AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'Таймаут чтения ответа провайдера',
        providerId: config.id,
      );
    } catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('$error'),
        providerId: config.id,
      );
    }
    if (!produced) {
      throw AiProviderException(
        kind: AiProviderErrorKind.emptyResponse,
        message: 'Провайдер вернул пустой ответ',
        providerId: config.id,
      );
    }
    yield AiAdapterChunk(
      done: true,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      modelId: returnedModel ?? model,
    );
  }

  Stream<AiAdapterChunk> _openAiJsonResponse(
    AiProviderConfig config,
    Map<String, Object?> decoded,
    String fallbackModel,
  ) async* {
    final error = decoded['error'];
    if (error != null) {
      throw _openAiError(config, error, null);
    }
    final parsed = _extractOpenAiContent(decoded);
    if (parsed.delta.trim().isEmpty) {
      throw AiProviderException(
        kind: AiProviderErrorKind.emptyResponse,
        message: 'Провайдер вернул пустой ответ',
        providerId: config.id,
      );
    }
    yield AiAdapterChunk(delta: parsed.delta);
    yield AiAdapterChunk(
      done: true,
      promptTokens: parsed.promptTokens,
      completionTokens: parsed.completionTokens,
      modelId: decoded['model'] is String
          ? decoded['model'] as String
          : fallbackModel,
    );
  }

  ({String delta, int? promptTokens, int? completionTokens})
  _extractOpenAiContent(Map<String, Object?> decoded) {
    final buffer = StringBuffer();
    int? promptTokens;
    int? completionTokens;
    final choices = decoded['choices'];
    if (choices is List) {
      for (final choice in choices) {
        if (choice is! Map) {
          continue;
        }
        final delta = choice['delta'];
        if (delta is Map) {
          final content = delta['content'];
          if (content is String && content.isNotEmpty) {
            buffer.write(content);
          }
        }
        final message = choice['message'];
        if (message is Map) {
          final content = message['content'];
          if (content is String && content.isNotEmpty) {
            buffer.write(content);
          }
        }
        final text = choice['text'];
        if (text is String && text.isNotEmpty) {
          buffer.write(text);
        }
      }
    }
    final usage = decoded['usage'];
    if (usage is Map) {
      promptTokens = _intOrNull(usage['prompt_tokens']);
      completionTokens = _intOrNull(usage['completion_tokens']);
    }
    return (
      delta: buffer.toString(),
      promptTokens: promptTokens,
      completionTokens: completionTokens,
    );
  }

  AiProviderException _openAiError(
    AiProviderConfig config,
    Object error,
    int? statusCode,
  ) {
    int? code = statusCode;
    String? message;
    if (error is Map) {
      code ??= _intOrNull(error['code']);
      final err = error['message'] ?? error['error'];
      if (err is Map) {
        code ??= _intOrNull(err['code']);
        message = err['message']?.toString();
      } else if (err != null) {
        message = err.toString();
      }
    } else {
      message = error.toString();
    }
    final safeMessage = message == null
        ? 'Ошибка API провайдера'
        : redactForLogText(message, maxLength: 160);
    if (code == 429) {
      return AiProviderException(
        kind: AiProviderErrorKind.rateLimited,
        message: 'Превышен лимит запросов: $safeMessage',
        providerId: config.id,
        statusCode: 429,
      );
    }
    if (code == 401 || code == 403) {
      return AiProviderException(
        kind: AiProviderErrorKind.auth,
        message: 'Ошибка авторизации провайдера',
        providerId: config.id,
        statusCode: code,
      );
    }
    return AiProviderException(
      kind: code != null && code >= 500
          ? AiProviderErrorKind.serverError
          : AiProviderErrorKind.invalidResponse,
      message: 'Ошибка API провайдера (${code ?? 'unknown'}): $safeMessage',
      providerId: config.id,
      statusCode: code,
    );
  }

  // --- Ollama NDJSON ---

  Stream<AiAdapterChunk> _ollamaStream(
    AiProviderConfig config,
    AiRequest request,
    String? apiKey,
  ) async* {
    final base = config.effectiveEndpoint;
    if (base.isEmpty) {
      throw AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Не указан endpoint Ollama',
        providerId: config.id,
      );
    }
    final uri = Uri.parse(_joinUrl(base, '/api/chat'));
    final model = config.resolvedModelId;
    final messages = <Map<String, Object?>>[];
    final system = request.system?.trim() ?? '';
    if (system.isNotEmpty) {
      messages.add(<String, Object?>{'role': 'system', 'content': system});
    }
    for (final turn in request.history) {
      messages.add(<String, Object?>{
        'role': turn.role == 'assistant' ? 'assistant' : 'user',
        'content': turn.content,
      });
    }
    final userMessage = <String, Object?>{
      'role': 'user',
      'content': request.prompt,
    };
    if (request.images.isNotEmpty) {
      userMessage['images'] = <String>[
        for (final image in request.images) base64Encode(image.bytes),
      ];
    }
    messages.add(userMessage);
    final headers = <String, String>{
      'content-type': 'application/json',
      if (apiKey != null && apiKey.trim().isNotEmpty)
        'authorization': 'Bearer ${apiKey.trim()}',
    };
    final body = <String, Object?>{
      'model': model,
      'messages': messages,
      'stream': true,
      'options': <String, Object?>{
        'temperature': request.temperature,
        'num_predict': request.maxTokens,
      },
    };
    final response = await _postForStream(
      config,
      uri,
      headers: headers,
      body: body,
      apiKey: apiKey,
    );
    final parser = NdjsonParser();
    var produced = false;
    int? promptTokens;
    int? completionTokens;
    try {
      await for (final chunk in _withTimeout(response.stream, config.timeout)) {
        for (final line in parser.addChunk(chunk)) {
          final parsed = _parseOllamaLine(config, line);
          if (parsed == null) {
            continue;
          }
          if (parsed.delta.isNotEmpty) {
            produced = true;
            yield AiAdapterChunk(delta: parsed.delta);
          }
          if (parsed.promptTokens != null) {
            promptTokens = parsed.promptTokens;
          }
          if (parsed.completionTokens != null) {
            completionTokens = parsed.completionTokens;
          }
        }
      }
      for (final line in parser.flush()) {
        final parsed = _parseOllamaLine(config, line);
        if (parsed == null) {
          continue;
        }
        if (parsed.delta.isNotEmpty) {
          produced = true;
          yield AiAdapterChunk(delta: parsed.delta);
        }
        promptTokens = parsed.promptTokens ?? promptTokens;
        completionTokens = parsed.completionTokens ?? completionTokens;
      }
    } on AiProviderException {
      rethrow;
    } on TimeoutException {
      throw AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'Таймаут чтения ответа Ollama',
        providerId: config.id,
      );
    } catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('$error'),
        providerId: config.id,
      );
    }
    if (!produced) {
      throw AiProviderException(
        kind: AiProviderErrorKind.emptyResponse,
        message: 'Ollama вернула пустой ответ',
        providerId: config.id,
      );
    }
    yield AiAdapterChunk(
      done: true,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      modelId: model,
    );
  }

  ({String delta, int? promptTokens, int? completionTokens})? _parseOllamaLine(
    AiProviderConfig config,
    String line,
  ) {
    if (line.trim().isEmpty) {
      return null;
    }
    final decoded = _decodeJsonObject(line, config.id);
    if (decoded == null) {
      return null;
    }
    final error = decoded['error'];
    if (error != null) {
      throw AiProviderException(
        kind: AiProviderErrorKind.serverError,
        message: redactForLogText('Ollama: ${error.toString()}'),
        providerId: config.id,
      );
    }
    final message = decoded['message'];
    var delta = '';
    if (message is Map && message['content'] is String) {
      delta = message['content'] as String;
    }
    final done = decoded['done'] == true;
    final promptTokens = done ? _intOrNull(decoded['prompt_eval_count']) : null;
    final completionTokens = done ? _intOrNull(decoded['eval_count']) : null;
    return (
      delta: delta,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
    );
  }

  // --- Telegram-бот адаптер ---

  Stream<AiAdapterChunk> _telegramStream(
    AiProviderConfig config,
    AiRequest request,
  ) {
    final transport = telegramTransport;
    if (transport == null) {
      return Stream<AiAdapterChunk>.error(
        AiProviderException(
          kind: AiProviderErrorKind.notConfigured,
          message: 'Telegram-транспорт не настроен',
          providerId: config.id,
        ),
      );
    }
    final bot = config.normalizedBotUsername;
    if (bot == null || bot.isEmpty) {
      return Stream<AiAdapterChunk>.error(
        AiProviderException(
          kind: AiProviderErrorKind.notConfigured,
          message: 'Не указан @username Telegram-бота',
          providerId: config.id,
        ),
      );
    }
    final requestId =
        '${config.id}_${_now().microsecondsSinceEpoch}_${_requestCounter++}';
    final controller = StreamController<AiAdapterChunk>();
    final incoming = <String, String>{};
    final orderedIds = <String>[];
    var emittedText = '';
    var finished = false;
    StreamSubscription<TelegramBotMessage>? subscription;
    Timer? debounceTimer;
    Timer? timeoutTimer;
    final timeout = config.timeout > Duration.zero
        ? config.timeout
        : defaultTimeout;

    void cleanup() {
      debounceTimer?.cancel();
      timeoutTimer?.cancel();
      unawaited(subscription?.cancel());
    }

    void finish({Object? error}) {
      if (finished) {
        return;
      }
      finished = true;
      cleanup();
      if (error != null) {
        controller.addError(error);
      } else {
        final fullText = orderedIds
            .map((id) => incoming[id] ?? '')
            .where((text) => text.isNotEmpty)
            .join('\n')
            .trim();
        if (fullText.isEmpty) {
          controller.addError(
            AiProviderException(
              kind: AiProviderErrorKind.emptyResponse,
              message: 'Telegram-бот не вернул текст',
              providerId: config.id,
            ),
          );
        } else {
          final remaining =
              fullText.length > emittedText.length &&
                  fullText.startsWith(emittedText)
              ? fullText.substring(emittedText.length)
              : '';
          if (remaining.isNotEmpty) {
            controller.add(AiAdapterChunk(delta: remaining));
          }
          controller.add(AiAdapterChunk(done: true, modelId: 'telegram-bot'));
        }
      }
      unawaited(controller.close());
    }

    void emitDelta(String fullText) {
      if (fullText.isEmpty) {
        return;
      }
      if (fullText.startsWith(emittedText)) {
        final delta = fullText.substring(emittedText.length);
        if (delta.isNotEmpty) {
          emittedText = fullText;
          controller.add(AiAdapterChunk(delta: delta));
        }
      } else if (!emittedText.startsWith(fullText)) {
        emittedText = fullText;
        controller.add(AiAdapterChunk(delta: fullText));
      }
    }

    void handleMessage(TelegramBotMessage message) {
      if (finished || message.isService || !message.fromBot) {
        return;
      }
      final sender = message.botUsername.replaceFirst(RegExp(r'^@'), '');
      if (sender.isNotEmpty && sender.toLowerCase() != bot.toLowerCase()) {
        return;
      }
      String cleaned = cleanTelegramBotText(message.text);
      if (cleaned.isEmpty) {
        return;
      }
      final id = message.id.isNotEmpty
          ? message.id
          : 'msg_${orderedIds.length}';
      if (!incoming.containsKey(id)) {
        orderedIds.add(id);
      }
      final endsWithStop = telegramStopSymbols.any(cleaned.endsWith);
      for (final symbol in telegramStopSymbols) {
        if (cleaned.endsWith(symbol)) {
          cleaned = cleaned
              .substring(0, cleaned.length - symbol.length)
              .trimRight();
          break;
        }
      }
      incoming[id] = cleaned;
      final fullText = orderedIds
          .map((key) => incoming[key] ?? '')
          .where((text) => text.isNotEmpty)
          .join('\n')
          .trim();
      emitDelta(fullText);
      debounceTimer?.cancel();
      if (message.isFinal || endsWithStop) {
        finish();
        return;
      }
      debounceTimer = Timer(telegramDebounce, finish);
    }

    subscription = transport
        .incomingMessages(botUsername: bot, requestId: requestId)
        .listen(
          handleMessage,
          onError: (Object error, StackTrace stackTrace) {
            finish(
              error: error is AiProviderException
                  ? error
                  : AiProviderException(
                      kind: AiProviderErrorKind.network,
                      message: redactForLogText('$error'),
                      providerId: config.id,
                    ),
            );
          },
          onDone: () {
            if (!finished) {
              finish();
            }
          },
        );

    timeoutTimer = Timer(timeout, () {
      if (finished) {
        return;
      }
      final fullText = orderedIds
          .map((id) => incoming[id] ?? '')
          .where((text) => text.isNotEmpty)
          .join('\n')
          .trim();
      if (fullText.isNotEmpty) {
        finish();
      } else {
        finish(
          error: AiProviderException(
            kind: AiProviderErrorKind.timeout,
            message: 'Таймаут ответа Telegram-бота',
            providerId: config.id,
          ),
        );
      }
    });

    unawaited(
      transport
          .sendQuery(
            botUsername: bot,
            text: request.prompt,
            requestId: requestId,
          )
          .catchError((Object error) {
            finish(
              error: error is AiProviderException
                  ? error
                  : AiProviderException(
                      kind: AiProviderErrorKind.network,
                      message: redactForLogText('$error'),
                      providerId: config.id,
                    ),
            );
          }),
    );

    controller.onCancel = () {
      finished = true;
      cleanup();
    };
    return controller.stream;
  }

  // --- Общие HTTP-помощники ---

  Future<http.StreamedResponse> _postForStream(
    AiProviderConfig config,
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
    String? apiKey,
  }) async {
    final timeout = config.timeout > Duration.zero
        ? config.timeout
        : defaultTimeout;
    final request = http.Request('POST', uri);
    request.headers.addAll(headers);
    request.bodyBytes = utf8.encode(jsonEncode(body));
    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(timeout);
    } on TimeoutException {
      throw AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'Таймаут подключения к провайдеру',
        providerId: config.id,
      );
    } on SocketException catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('Сетевая ошибка: ${error.message}'),
        providerId: config.id,
      );
    } on http.ClientException catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('Сетевая ошибка: ${error.message}'),
        providerId: config.id,
      );
    } catch (error) {
      throw AiProviderException(
        kind: AiProviderErrorKind.network,
        message: redactForLogText('$error'),
        providerId: config.id,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final status = response.statusCode;
      final snippet = await _readSnippet(response.stream);
      final errorBody = _extractErrorFromBody(snippet ?? '');
      throw _httpStatusError(config, status, errorBody, response.headers);
    }
    return response;
  }

  AiProviderException _httpStatusError(
    AiProviderConfig config,
    int status,
    String? bodyMessage,
    Map<String, String> headers,
  ) {
    final safe = bodyMessage == null
        ? ''
        : ': ${redactForLogText(bodyMessage, maxLength: 120)}';
    if (status == 429) {
      final retryAfter = _parseRetryAfter(headers['retry-after']);
      return AiProviderException(
        kind: AiProviderErrorKind.rateLimited,
        message: 'HTTP 429: превышен лимит запросов$safe',
        providerId: config.id,
        statusCode: status,
        retryAfter: retryAfter,
      );
    }
    if (status == 401 || status == 403) {
      return AiProviderException(
        kind: AiProviderErrorKind.auth,
        message: 'HTTP $status: ошибка авторизации$safe',
        providerId: config.id,
        statusCode: status,
      );
    }
    if (status == 408) {
      return AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'HTTP 408: таймаут провайдера',
        providerId: config.id,
        statusCode: status,
      );
    }
    if (status >= 500) {
      return AiProviderException(
        kind: AiProviderErrorKind.serverError,
        message: 'HTTP $status: ошибка сервера$safe',
        providerId: config.id,
        statusCode: status,
      );
    }
    return AiProviderException(
      kind: AiProviderErrorKind.invalidResponse,
      message: 'HTTP $status: ошибка запроса$safe',
      providerId: config.id,
      statusCode: status,
    );
  }

  Duration? _parseRetryAfter(String? value) {
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    final seconds = int.tryParse(value.trim());
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds);
    }
    return null;
  }

  Future<String?> _readSnippet(Stream<List<int>> stream) async {
    try {
      final bytes = await _readAllLimited(stream, 4096);
      return _extractErrorFromBody(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {
      return null;
    }
  }

  String? _extractErrorFromBody(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final decoded = _decodeJsonObject(trimmed, null);
    if (decoded != null) {
      final error = decoded['error'];
      if (error is Map && error['message'] != null) {
        return error['message'].toString();
      }
      if (error is String) {
        return error;
      }
      if (decoded['message'] != null) {
        return decoded['message'].toString();
      }
    }
    return trimmed.length > 160 ? trimmed.substring(0, 160) : trimmed;
  }

  Future<Uint8List> _readAllLimited(
    Stream<List<int>> stream,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (builder.length + chunk.length > maxBytes) {
        throw const FormatException('response_too_large');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Stream<List<int>> _withTimeout(Stream<List<int>> stream, Duration timeout) {
    final effective = timeout > Duration.zero ? timeout : defaultTimeout;
    return stream.timeout(effective);
  }

  Map<String, Object?>? _decodeJsonObject(String text, String? providerId) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry(key.toString(), value));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  int? _intOrNull(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  String _joinUrl(String base, String path) {
    final trimmed = base.trim().replaceAll(RegExp(r'/+$'), '');
    final suffix = path.startsWith('/') ? path : '/$path';
    if (trimmed.isEmpty) {
      return suffix;
    }
    return '$trimmed$suffix';
  }

  @override
  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    final stopwatch = Stopwatch()..start();
    final checkedAtMs = _now().millisecondsSinceEpoch;
    AiProviderHealth result(
      AiHealthStatus status, {
      String? message,
      List<String> models = const <String>[],
    }) {
      stopwatch.stop();
      return AiProviderHealth(
        providerId: config.id,
        status: status,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: message == null ? null : redactForLogText(message),
        checkedAtMs: checkedAtMs,
        models: models,
      );
    }

    if (config.kind == AiProviderKind.telegramBot) {
      final transport = telegramTransport;
      final bot = config.normalizedBotUsername;
      if (transport == null || bot == null || bot.isEmpty) {
        return result(
          AiHealthStatus.down,
          message: 'Telegram-транспорт или @username не настроены',
        );
      }
      try {
        final ok = await transport
            .ping(botUsername: bot)
            .timeout(config.timeout);
        return result(
          ok ? AiHealthStatus.ok : AiHealthStatus.down,
          message: ok ? null : 'Бот недоступен',
        );
      } catch (error) {
        return result(AiHealthStatus.down, message: redactForLogText('$error'));
      }
    }

    final base = config.effectiveEndpoint;
    if (base.isEmpty) {
      return result(AiHealthStatus.down, message: 'Endpoint не настроен');
    }
    if (config.kind.requiresApiKey &&
        (apiKey == null || apiKey.trim().isEmpty)) {
      return result(AiHealthStatus.down, message: 'API-ключ не задан');
    }
    Uri uri;
    final headers = <String, String>{'accept': 'application/json'};
    if (config.kind == AiProviderKind.gemini) {
      uri = Uri.parse(_joinUrl(base, '/models'));
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        headers['x-goog-api-key'] = apiKey.trim();
      }
    } else if (config.kind == AiProviderKind.ollama) {
      uri = Uri.parse(_joinUrl(base, '/api/tags'));
    } else {
      final lower = base.toLowerCase();
      uri = Uri.parse(
        lower.endsWith('/models') ? base : _joinUrl(base, '/models'),
      );
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        headers['authorization'] = 'Bearer ${apiKey.trim()}';
      }
    }
    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(config.timeout);
      if (response.statusCode == 200) {
        final models = _parseModelsList(config.kind, response.body);
        return result(AiHealthStatus.ok, models: models);
      }
      if (response.statusCode == 429) {
        return result(
          AiHealthStatus.degraded,
          message: 'HTTP 429: квота/лимит исчерпан',
        );
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        return result(
          AiHealthStatus.down,
          message: 'HTTP ${response.statusCode}: ошибка авторизации',
        );
      }
      return result(
        AiHealthStatus.down,
        message: 'HTTP ${response.statusCode}',
      );
    } on TimeoutException {
      return result(AiHealthStatus.down, message: 'Таймаут проверки');
    } catch (error) {
      return result(AiHealthStatus.down, message: redactForLogText('$error'));
    }
  }

  List<String> _parseModelsList(AiProviderKind kind, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const <String>[];
      }
      final models = <String>[];
      if (kind == AiProviderKind.ollama) {
        final list = decoded['models'];
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final name = item['name'] ?? item['model'];
              if (name is String && name.trim().isNotEmpty) {
                models.add(name.trim());
              }
            }
          }
        }
      } else if (kind == AiProviderKind.gemini) {
        final list = decoded['models'];
        if (list is List) {
          for (final item in list) {
            if (item is Map && item['name'] is String) {
              final name = (item['name'] as String).replaceFirst(
                RegExp(r'^models/'),
                '',
              );
              if (name.trim().isNotEmpty) {
                models.add(name.trim());
              }
            }
          }
        }
      } else {
        final list = decoded['data'];
        if (list is List) {
          for (final item in list) {
            if (item is Map && item['id'] is String) {
              final id = (item['id'] as String).trim();
              if (id.isNotEmpty) {
                models.add(id);
              }
            }
          }
        }
      }
      return List<String>.unmodifiable(models);
    } catch (_) {
      return const <String>[];
    }
  }
}

// ---------------------------------------------------------------------------
// Статистика роутера
// ---------------------------------------------------------------------------

class AiProviderStats {
  int requests = 0;
  int successes = 0;
  int failures = 0;
  int fallbacks = 0;
  int errors = 0;
  int rateLimited = 0;
  int totalLatencyMs = 0;
  int? lastLatencyMs;
  int? promptTokens;
  int? completionTokens;
  String? lastError;
  DateTime? lastRequestAt;

  double get averageLatencyMs =>
      successes == 0 ? 0 : totalLatencyMs / successes;

  int get totalTokens => (promptTokens ?? 0) + (completionTokens ?? 0);

  Map<String, Object?> toJson() => <String, Object?>{
    'requests': requests,
    'successes': successes,
    'failures': failures,
    'fallbacks': fallbacks,
    'errors': errors,
    'rateLimited': rateLimited,
    'totalLatencyMs': totalLatencyMs,
    'lastLatencyMs': lastLatencyMs,
    'averageLatencyMs': averageLatencyMs,
    'promptTokens': promptTokens,
    'completionTokens': completionTokens,
    'totalTokens': totalTokens,
    'lastError': lastError,
    'lastRequestAt': lastRequestAt?.toIso8601String(),
  };
}

/// Агрегированная статистика роутера по провайдерам.
class AiRouterStats {
  final Map<String, AiProviderStats> _providers = <String, AiProviderStats>{};
  int totalRequests = 0;
  int totalSuccesses = 0;
  int totalFailures = 0;
  int totalFallbacks = 0;
  int totalErrors = 0;

  Map<String, AiProviderStats> get providers =>
      Map<String, AiProviderStats>.unmodifiable(_providers);

  AiProviderStats forProvider(String providerId) =>
      _providers.putIfAbsent(providerId, AiProviderStats.new);

  AiProviderStats provider(String providerId) => forProvider(providerId);

  double get averageLatencyMs {
    var total = 0;
    var count = 0;
    for (final stats in _providers.values) {
      total += stats.totalLatencyMs;
      count += stats.successes;
    }
    return count == 0 ? 0 : total / count;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'totalRequests': totalRequests,
    'totalSuccesses': totalSuccesses,
    'totalFailures': totalFailures,
    'totalFallbacks': totalFallbacks,
    'totalErrors': totalErrors,
    'averageLatencyMs': averageLatencyMs,
    'providers': <String, Object?>{
      for (final entry in _providers.entries) entry.key: entry.value.toJson(),
    },
  };

  void reset() {
    _providers.clear();
    totalRequests = 0;
    totalSuccesses = 0;
    totalFailures = 0;
    totalFallbacks = 0;
    totalErrors = 0;
  }
}

// ---------------------------------------------------------------------------
// Локальные модели: каталог, бюджет VRAM/RAM, обнаружение, докачка
// ---------------------------------------------------------------------------

/// Информация о локальной модели (GGUF Q4_K_M и т.п.).
class LocalModelInfo {
  const LocalModelInfo({
    required this.id,
    required this.displayName,
    required this.family,
    required this.parametersBillions,
    required this.quantization,
    required this.fileSizeBytes,
    required this.vramBytes,
    required this.ramBytes,
    required this.contextLength,
    required this.supportsVision,
    required this.androidFriendly,
    this.defaultKind = AiProviderKind.llamaCpp,
    this.downloadUrl,
    this.description = '',
  });

  final String id;
  final String displayName;
  final String family;
  final double parametersBillions;
  final String quantization;
  final int fileSizeBytes;
  final int vramBytes;
  final int ramBytes;
  final int contextLength;
  final bool supportsVision;
  final bool androidFriendly;
  final AiProviderKind defaultKind;
  final String? downloadUrl;
  final String description;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'displayName': displayName,
    'family': family,
    'parametersBillions': parametersBillions,
    'quantization': quantization,
    'fileSizeBytes': fileSizeBytes,
    'vramBytes': vramBytes,
    'ramBytes': ramBytes,
    'contextLength': contextLength,
    'supportsVision': supportsVision,
    'androidFriendly': androidFriendly,
    'defaultKind': defaultKind.wireName,
    'downloadUrl': downloadUrl,
    'description': description,
  };
}

/// Каталог локальных моделей для ПК (6 ГБ VRAM / 32 ГБ RAM / NVMe) и Android.
class LocalModelCatalog {
  LocalModelCatalog._();

  static const int gib = 1024 * 1024 * 1024;
  static const int mib = 1024 * 1024;

  static const List<LocalModelInfo> models = <LocalModelInfo>[
    LocalModelInfo(
      id: 'qwen2.5-vl-7b-q4_k_m',
      displayName: 'Qwen2.5-VL-7B (Q4_K_M)',
      family: 'Qwen2.5-VL',
      parametersBillions: 7,
      quantization: 'Q4_K_M',
      fileSizeBytes: 5020 * mib,
      vramBytes: 5325 * mib,
      ramBytes: 5520 * mib,
      contextLength: 32768,
      supportsVision: true,
      androidFriendly: false,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Основная VLM для ПК: помещается в 6 ГБ VRAM.',
    ),
    LocalModelInfo(
      id: 'qwen3-vl-4b-q4_k_m',
      displayName: 'Qwen3-VL-4B (Q4_K_M)',
      family: 'Qwen3-VL',
      parametersBillions: 4,
      quantization: 'Q4_K_M',
      fileSizeBytes: 2660 * mib,
      vramBytes: 3160 * mib,
      ramBytes: 3110 * mib,
      contextLength: 32768,
      supportsVision: true,
      androidFriendly: false,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Быстрая VLM для ПК и гибридной выгрузки.',
    ),
    LocalModelInfo(
      id: 'qwen3-8b-q4_k_m',
      displayName: 'Qwen3-8B (Q4_K_M)',
      family: 'Qwen3',
      parametersBillions: 8,
      quantization: 'Q4_K_M',
      fileSizeBytes: 5020 * mib,
      vramBytes: 5630 * mib,
      ramBytes: 5520 * mib,
      contextLength: 32768,
      supportsVision: false,
      androidFriendly: false,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Текстовая модель для чата и рассуждений.',
    ),
    LocalModelInfo(
      id: 'qwen2.5-7b-q4_k_m',
      displayName: 'Qwen2.5-7B (Q4_K_M)',
      family: 'Qwen2.5',
      parametersBillions: 7,
      quantization: 'Q4_K_M',
      fileSizeBytes: 4790 * mib,
      vramBytes: 5325 * mib,
      ramBytes: 5400 * mib,
      contextLength: 32768,
      supportsVision: false,
      androidFriendly: false,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Компактная текстовая модель с русским языком.',
    ),
    LocalModelInfo(
      id: 'gemma-3-12b-q4_k_m',
      displayName: 'Gemma-3-12B (Q4_K_M)',
      family: 'Gemma-3',
      parametersBillions: 12,
      quantization: 'Q4_K_M',
      fileSizeBytes: 7470 * mib,
      vramBytes: 8340 * mib,
      ramBytes: 8390 * mib,
      contextLength: 32768,
      supportsVision: true,
      androidFriendly: false,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Требует выгрузки части слоёв на CPU на 6 ГБ VRAM.',
    ),
    LocalModelInfo(
      id: 'qwen3-1.7b-q4_k_m',
      displayName: 'Qwen3-1.7B (Q4_K_M, Android)',
      family: 'Qwen3',
      parametersBillions: 1.7,
      quantization: 'Q4_K_M',
      fileSizeBytes: 1120 * mib,
      vramBytes: 1380 * mib,
      ramBytes: 1660 * mib,
      contextLength: 16384,
      supportsVision: false,
      androidFriendly: true,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Мобильная текстовая модель для Android ARM64.',
    ),
    LocalModelInfo(
      id: 'gemma-3-4b-q4_k_m',
      displayName: 'Gemma-3-4B (Q4_K_M, Android)',
      family: 'Gemma-3',
      parametersBillions: 4,
      quantization: 'Q4_K_M',
      fileSizeBytes: 2560 * mib,
      vramBytes: 3170 * mib,
      ramBytes: 3270 * mib,
      contextLength: 16384,
      supportsVision: true,
      androidFriendly: true,
      defaultKind: AiProviderKind.llamaCpp,
      description: 'Мобильная VLM для Android ARM64.',
    ),
  ];

  static LocalModelInfo? byId(String id) {
    final normalized = id.trim().toLowerCase();
    for (final model in models) {
      if (model.id.toLowerCase() == normalized ||
          model.displayName.toLowerCase() == normalized) {
        return model;
      }
    }
    return null;
  }

  static List<LocalModelInfo> forPlatform({
    bool android = false,
    bool? visionOnly,
  }) {
    return models
        .where(
          (model) =>
              (android ? model.androidFriendly : !model.androidFriendly) &&
              (visionOnly == null || model.supportsVision == visionOnly),
        )
        .toList(growable: false);
  }
}

/// Бюджет оборудования для локальных моделей.
class HardwareBudget {
  const HardwareBudget({
    required this.vramBytes,
    required this.ramBytes,
    required this.nvmeFreeBytes,
    this.platform = 'windows',
    this.vramOverheadBytes = 384 * LocalModelCatalog.mib,
  });

  const HardwareBudget.windowsTarget({
    int vramBytes = 6 * LocalModelCatalog.gib,
    int ramBytes = 32 * LocalModelCatalog.gib,
    int nvmeFreeBytes = 128 * LocalModelCatalog.gib,
  }) : this(
         vramBytes: vramBytes,
         ramBytes: ramBytes,
         nvmeFreeBytes: nvmeFreeBytes,
         platform: 'windows',
       );

  const HardwareBudget.android({
    int vramBytes = 4 * LocalModelCatalog.gib,
    int ramBytes = 8 * LocalModelCatalog.gib,
    int nvmeFreeBytes = 32 * LocalModelCatalog.gib,
  }) : this(
         vramBytes: vramBytes,
         ramBytes: ramBytes,
         nvmeFreeBytes: nvmeFreeBytes,
         platform: 'android',
       );

  final int vramBytes;
  final int ramBytes;
  final int nvmeFreeBytes;
  final String platform;
  final int vramOverheadBytes;

  int get effectiveVramBytes => math.max(0, vramBytes - vramOverheadBytes);
}

enum LocalModelRunMode { gpu, partialOffload, cpu, impossible }

/// Результат проверки влезания модели в бюджет.
class LocalModelFit {
  const LocalModelFit({
    required this.modelId,
    required this.fits,
    required this.mode,
    required this.reason,
    required this.requiredVramBytes,
    required this.requiredRamBytes,
    required this.recommendedQuantization,
    required this.diskSufficient,
    this.offloadToCpu = false,
    this.recommendationRu = '',
  });

  final String modelId;
  final bool fits;
  final LocalModelRunMode mode;
  final String reason;
  final int requiredVramBytes;
  final int requiredRamBytes;
  final String recommendedQuantization;
  final bool diskSufficient;
  final bool offloadToCpu;
  final String recommendationRu;

  Map<String, Object?> toJson() => <String, Object?>{
    'modelId': modelId,
    'fits': fits,
    'mode': mode.name,
    'reason': reason,
    'requiredVramBytes': requiredVramBytes,
    'requiredRamBytes': requiredRamBytes,
    'recommendedQuantization': recommendedQuantization,
    'diskSufficient': diskSufficient,
    'offloadToCpu': offloadToCpu,
    'recommendationRu': recommendationRu,
  };
}

/// Рекомендация модели под бюджет.
class LocalModelRecommendation {
  const LocalModelRecommendation({required this.model, required this.fit});

  final LocalModelInfo model;
  final LocalModelFit fit;
}

/// Проверка бюджета VRAM/RAM/NVMe, OOM-проверка и рекомендации.
class LocalModelManager {
  const LocalModelManager({List<LocalModelInfo>? catalog}) : _catalog = catalog;

  final List<LocalModelInfo>? _catalog;

  List<LocalModelInfo> get catalog => _catalog ?? LocalModelCatalog.models;

  LocalModelFit checkFit(
    LocalModelInfo model, {
    HardwareBudget budget = const HardwareBudget.windowsTarget(),
    bool allowCpuFallback = true,
  }) {
    final diskSufficient = budget.nvmeFreeBytes >= model.fileSizeBytes;
    final gpuFits = model.vramBytes <= budget.effectiveVramBytes;
    if (!diskSufficient) {
      return LocalModelFit(
        modelId: model.id,
        fits: false,
        mode: LocalModelRunMode.impossible,
        reason: 'insufficient_disk',
        requiredVramBytes: model.vramBytes,
        requiredRamBytes: model.ramBytes,
        recommendedQuantization: _smallerQuantization(model.quantization),
        diskSufficient: false,
        recommendationRu: 'Недостаточно места на NVMe для файла модели.',
      );
    }
    if (gpuFits && model.ramBytes <= budget.ramBytes) {
      return LocalModelFit(
        modelId: model.id,
        fits: true,
        mode: LocalModelRunMode.gpu,
        reason: 'fits_vram',
        requiredVramBytes: model.vramBytes,
        requiredRamBytes: model.ramBytes,
        recommendedQuantization: model.quantization,
        diskSufficient: true,
        recommendationRu: 'Модель полностью помещается в VRAM GPU.',
      );
    }
    final ramFits = model.ramBytes <= budget.ramBytes;
    if (!ramFits) {
      return LocalModelFit(
        modelId: model.id,
        fits: false,
        mode: LocalModelRunMode.impossible,
        reason: 'oom_ram',
        requiredVramBytes: model.vramBytes,
        requiredRamBytes: model.ramBytes,
        recommendedQuantization: _smallerQuantization(model.quantization),
        diskSufficient: true,
        recommendationRu:
            'Недостаточно RAM: выберите меньшее квантование '
            '(${_smallerQuantization(model.quantization)}) или модель меньше.',
      );
    }
    if (!allowCpuFallback) {
      return LocalModelFit(
        modelId: model.id,
        fits: false,
        mode: LocalModelRunMode.impossible,
        reason: 'insufficient_vram',
        requiredVramBytes: model.vramBytes,
        requiredRamBytes: model.ramBytes,
        recommendedQuantization: _smallerQuantization(model.quantization),
        diskSufficient: true,
        recommendationRu:
            'Недостаточно VRAM; разрешите выгрузку на CPU или выберите '
            'квантование меньше.',
      );
    }
    return LocalModelFit(
      modelId: model.id,
      fits: true,
      mode: budget.vramBytes <= 0
          ? LocalModelRunMode.cpu
          : LocalModelRunMode.partialOffload,
      reason: 'vram_overflow_cpu_offload',
      requiredVramBytes: model.vramBytes,
      requiredRamBytes: model.ramBytes,
      recommendedQuantization: _smallerQuantization(model.quantization),
      diskSufficient: true,
      offloadToCpu: true,
      recommendationRu:
          'Недостаточно VRAM: часть слоёв выгружается на CPU '
          '(${_smallerQuantization(model.quantization)} уменьшит объём).',
    );
  }

  /// Явный fallback на CPU при OOM GPU.
  LocalModelFit fallbackToCpu(
    LocalModelInfo model, {
    HardwareBudget budget = const HardwareBudget.windowsTarget(),
  }) {
    final diskSufficient = budget.nvmeFreeBytes >= model.fileSizeBytes;
    final ramFits = model.ramBytes <= budget.ramBytes;
    if (!diskSufficient || !ramFits) {
      return LocalModelFit(
        modelId: model.id,
        fits: false,
        mode: LocalModelRunMode.impossible,
        reason: !diskSufficient ? 'insufficient_disk' : 'oom_ram',
        requiredVramBytes: 0,
        requiredRamBytes: model.ramBytes,
        recommendedQuantization: _smallerQuantization(model.quantization),
        diskSufficient: diskSufficient,
        recommendationRu: 'Даже CPU-fallback не помещается в RAM/диск.',
      );
    }
    return LocalModelFit(
      modelId: model.id,
      fits: true,
      mode: LocalModelRunMode.cpu,
      reason: 'cpu_fallback',
      requiredVramBytes: 0,
      requiredRamBytes: model.ramBytes,
      recommendedQuantization: model.quantization,
      diskSufficient: true,
      offloadToCpu: true,
      recommendationRu: 'Модель запускается на CPU (медленнее, но без OOM).',
    );
  }

  List<LocalModelRecommendation> recommend({
    HardwareBudget budget = const HardwareBudget.windowsTarget(),
    bool visionOnly = false,
    bool? androidOnly,
    int limit = 5,
  }) {
    final platformAndroid = androidOnly ?? budget.platform == 'android';
    final candidates = catalog
        .where(
          (model) =>
              (platformAndroid
                  ? model.androidFriendly
                  : !model.androidFriendly) &&
              (!visionOnly || model.supportsVision),
        )
        .map(
          (model) => LocalModelRecommendation(
            model: model,
            fit: checkFit(model, budget: budget),
          ),
        )
        .where((rec) => rec.fit.fits)
        .toList();
    int rank(LocalModelRunMode mode) {
      switch (mode) {
        case LocalModelRunMode.gpu:
          return 0;
        case LocalModelRunMode.partialOffload:
          return 1;
        case LocalModelRunMode.cpu:
          return 2;
        case LocalModelRunMode.impossible:
          return 3;
      }
    }

    candidates.sort((left, right) {
      final byMode = rank(left.fit.mode).compareTo(rank(right.fit.mode));
      if (byMode != 0) {
        return byMode;
      }
      final byVision = (right.model.supportsVision ? 1 : 0).compareTo(
        left.model.supportsVision ? 1 : 0,
      );
      if (byVision != 0) {
        return byVision;
      }
      return left.model.fileSizeBytes.compareTo(right.model.fileSizeBytes);
    });
    return candidates.take(limit.clamp(1, 50)).toList(growable: false);
  }

  static String _smallerQuantization(String current) {
    switch (current.toUpperCase()) {
      case 'Q8_0':
        return 'Q4_K_M';
      case 'Q4_K_M':
        return 'Q3_K_M';
      case 'Q3_K_M':
        return 'Q2_K';
      default:
        return 'Q3_K_M';
    }
  }
}

/// Найденная модель на локальном сервере (Ollama/LM Studio).
class DiscoveredLocalModel {
  const DiscoveredLocalModel({
    required this.name,
    this.sizeBytes,
    this.modifiedAt,
    this.providerKind,
  });

  final String name;
  final int? sizeBytes;
  final String? modifiedAt;
  final AiProviderKind? providerKind;
}

/// Результат автообнаружения локального сервера.
class DiscoveredLocalServer {
  const DiscoveredLocalServer({
    required this.kind,
    required this.endpoint,
    required this.reachable,
    this.models = const <DiscoveredLocalModel>[],
    this.latencyMs,
    this.error,
  });

  final AiProviderKind kind;
  final String endpoint;
  final bool reachable;
  final List<DiscoveredLocalModel> models;
  final int? latencyMs;
  final String? error;
}

/// Автообнаружение Ollama (`GET /api/tags`) и LM Studio (`GET /v1/models`).
class LocalProviderDiscoveryService {
  LocalProviderDiscoveryService({
    http.Client? client,
    this.ollamaEndpoint = 'http://127.0.0.1:11434',
    this.lmStudioEndpoint = 'http://127.0.0.1:1234/v1',
    this.timeout = const Duration(seconds: 2),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String ollamaEndpoint;
  final String lmStudioEndpoint;
  final Duration timeout;

  Future<DiscoveredLocalServer> discoverOllama({String? endpoint}) async {
    final base = _trimSlash(endpoint ?? ollamaEndpoint);
    final stopwatch = Stopwatch()..start();
    try {
      final response = await _client
          .get(Uri.parse('$base/api/tags'))
          .timeout(timeout);
      stopwatch.stop();
      if (response.statusCode != 200) {
        return DiscoveredLocalServer(
          kind: AiProviderKind.ollama,
          endpoint: base,
          reachable: false,
          latencyMs: stopwatch.elapsedMilliseconds,
          error: 'HTTP ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(response.body);
      final models = <DiscoveredLocalModel>[];
      if (decoded is Map && decoded['models'] is List) {
        for (final raw in decoded['models'] as List) {
          if (raw is! Map) {
            continue;
          }
          final name = (raw['name'] ?? raw['model'])?.toString().trim() ?? '';
          if (name.isEmpty) {
            continue;
          }
          models.add(
            DiscoveredLocalModel(
              name: name,
              sizeBytes: raw['size'] is num
                  ? (raw['size'] as num).toInt()
                  : null,
              modifiedAt: raw['modified_at']?.toString(),
              providerKind: AiProviderKind.ollama,
            ),
          );
        }
      }
      return DiscoveredLocalServer(
        kind: AiProviderKind.ollama,
        endpoint: base,
        reachable: true,
        models: List<DiscoveredLocalModel>.unmodifiable(models),
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } catch (error) {
      stopwatch.stop();
      return DiscoveredLocalServer(
        kind: AiProviderKind.ollama,
        endpoint: base,
        reachable: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        error: redactForLogText('$error', maxLength: 120),
      );
    }
  }

  Future<DiscoveredLocalServer> discoverLmStudio({String? endpoint}) async {
    final base = _trimSlash(endpoint ?? lmStudioEndpoint);
    final stopwatch = Stopwatch()..start();
    try {
      final response = await _client
          .get(Uri.parse('$base/models'))
          .timeout(timeout);
      stopwatch.stop();
      if (response.statusCode != 200) {
        return DiscoveredLocalServer(
          kind: AiProviderKind.lmStudio,
          endpoint: base,
          reachable: false,
          latencyMs: stopwatch.elapsedMilliseconds,
          error: 'HTTP ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(response.body);
      final models = <DiscoveredLocalModel>[];
      if (decoded is Map && decoded['data'] is List) {
        for (final raw in decoded['data'] as List) {
          if (raw is! Map) {
            continue;
          }
          final id = raw['id']?.toString().trim() ?? '';
          if (id.isEmpty) {
            continue;
          }
          models.add(
            DiscoveredLocalModel(
              name: id,
              providerKind: AiProviderKind.lmStudio,
            ),
          );
        }
      }
      return DiscoveredLocalServer(
        kind: AiProviderKind.lmStudio,
        endpoint: base,
        reachable: true,
        models: List<DiscoveredLocalModel>.unmodifiable(models),
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } catch (error) {
      stopwatch.stop();
      return DiscoveredLocalServer(
        kind: AiProviderKind.lmStudio,
        endpoint: base,
        reachable: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        error: redactForLogText('$error', maxLength: 120),
      );
    }
  }

  Future<List<DiscoveredLocalServer>> discoverAll() async {
    final results = await Future.wait<DiscoveredLocalServer>(
      <Future<DiscoveredLocalServer>>[discoverOllama(), discoverLmStudio()],
    );
    return List<DiscoveredLocalServer>.unmodifiable(results);
  }

  static String _trimSlash(String value) {
    return value.trim().replaceAll(RegExp(r'/+$'), '');
  }
}

/// Прогресс скачивания модели.
class ModelDownloadProgress {
  const ModelDownloadProgress({
    required this.modelId,
    required this.filePath,
    required this.receivedBytes,
    this.totalBytes,
    this.done = false,
    this.resumed = false,
  });

  final String modelId;
  final String filePath;
  final int receivedBytes;
  final int? totalBytes;
  final bool done;
  final bool resumed;

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) {
      return null;
    }
    return (receivedBytes / total).clamp(0.0, 1.0).toDouble();
  }

  int? get percent {
    final value = fraction;
    return value == null ? null : (value * 100).round();
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'modelId': modelId,
    'filePath': filePath,
    'receivedBytes': receivedBytes,
    'totalBytes': totalBytes,
    'percent': percent,
    'done': done,
    'resumed': resumed,
  };
}

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'ModelDownloadException($code): $message';
}

/// Контракт загрузчика моделей.
abstract class ModelArtifactDownloader {
  Stream<ModelDownloadProgress> download(
    LocalModelInfo model, {
    required String destinationPath,
    bool resume = true,
    int? maxBytes,
    String? urlOverride,
  });

  void cancel();
}

/// HTTP-загрузчик GGUF-моделей с докачкой (Range), прогрессом и лимитом.
class HttpModelDownloader implements ModelArtifactDownloader {
  HttpModelDownloader({
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
  }

  @override
  Stream<ModelDownloadProgress> download(
    LocalModelInfo model, {
    required String destinationPath,
    bool resume = true,
    int? maxBytes,
    String? urlOverride,
  }) async* {
    _cancelled = false;
    final url = (urlOverride ?? model.downloadUrl ?? '').trim();
    if (url.isEmpty) {
      throw ModelDownloadException(
        'missing_url',
        'Для модели ${model.id} не указан URL загрузки',
      );
    }
    final limit =
        maxBytes ??
        (model.fileSizeBytes > 0
            ? model.fileSizeBytes + 16 * LocalModelCatalog.mib
            : null);
    final target = File(destinationPath);
    final part = File('$destinationPath.part');
    await target.parent.create(recursive: true);
    var existing = 0;
    if (resume && await part.exists()) {
      existing = await part.length();
    }
    final request = http.Request('GET', Uri.parse(url));
    if (existing > 0) {
      request.headers['range'] = 'bytes=$existing-';
    }
    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(timeout);
    } on TimeoutException {
      throw const ModelDownloadException('timeout', 'Таймаут подключения');
    } catch (error) {
      throw ModelDownloadException('network', redactForLogText('$error'));
    }
    if (response.statusCode == 416 && existing > 0) {
      // Частичный файл уже содержит весь объём.
      if (await target.exists()) {
        await target.delete();
      }
      await part.rename(target.path);
      yield ModelDownloadProgress(
        modelId: model.id,
        filePath: destinationPath,
        receivedBytes: existing,
        totalBytes: existing,
        done: true,
        resumed: true,
      );
      return;
    }
    if (response.statusCode != 200 && response.statusCode != 206) {
      throw ModelDownloadException(
        'http_${response.statusCode}',
        'HTTP ${response.statusCode} при загрузке модели',
      );
    }
    var totalBytes = response.contentLength;
    var offset = existing;
    var append = false;
    if (response.statusCode == 206 && existing > 0) {
      append = true;
      offset = existing;
      if (totalBytes != null) {
        totalBytes += existing;
      }
    } else {
      // Сервер проигнорировал Range — начинаем заново.
      offset = 0;
      append = false;
    }
    if (limit != null && totalBytes != null && totalBytes > limit) {
      throw ModelDownloadException(
        'limit_exceeded',
        'Размер модели превышает лимит $limit байт',
      );
    }
    final resumed = append && existing > 0;
    final sink = part.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    var received = offset;
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        if (_cancelled) {
          throw const ModelDownloadException('cancelled', 'Загрузка отменена');
        }
        if (limit != null && received + chunk.length > limit) {
          throw const ModelDownloadException(
            'limit_exceeded',
            'Превышен лимит размера загружаемой модели',
          );
        }
        sink.add(chunk);
        received += chunk.length;
        yield ModelDownloadProgress(
          modelId: model.id,
          filePath: destinationPath,
          receivedBytes: received,
          totalBytes: totalBytes,
          resumed: resumed,
        );
      }
      await sink.flush();
      await sink.close();
    } on ModelDownloadException {
      await sink.close();
      rethrow;
    } on TimeoutException {
      await sink.close();
      throw const ModelDownloadException('timeout', 'Таймаут загрузки');
    } catch (error) {
      await sink.close();
      if (error is ModelDownloadException) {
        rethrow;
      }
      throw ModelDownloadException('network', redactForLogText('$error'));
    }
    if (await target.exists()) {
      await target.delete();
    }
    await part.rename(target.path);
    yield ModelDownloadProgress(
      modelId: model.id,
      filePath: destinationPath,
      receivedBytes: received,
      totalBytes: totalBytes ?? received,
      done: true,
      resumed: resumed,
    );
  }
}

// ---------------------------------------------------------------------------
// AiRouterEngine
// ---------------------------------------------------------------------------

/// Гибридный AI-роутер: Privacy Gate → rate-limit → провайдер → fallback.
class AiRouterEngine {
  AiRouterEngine({
    required this.db,
    required this.secretStore,
    PrivacyGate? privacyGate,
    http.Client? httpClient,
    Map<AiProviderKind, AiProviderAdapter>? adapters,
    Map<String, AiProviderAdapter>? providerAdapters,
    TelegramBotTransport? telegramTransport,
    DateTime Function()? now,
    void Function(String message)? logger,
    Duration defaultTimeout = const Duration(seconds: 60),
    Duration telegramDebounce = const Duration(milliseconds: 2500),
    bool Function()? networkGuard,
  }) : privacyGate = privacyGate ?? PrivacyGate(db: db, now: now),
       _now = now ?? DateTime.now,
       _logger = logger,
       _networkGuard = networkGuard,
       _adapters = Map<AiProviderKind, AiProviderAdapter>.from(
         adapters ?? const <AiProviderKind, AiProviderAdapter>{},
       ),
       _providerAdapters = Map<String, AiProviderAdapter>.from(
         providerAdapters ?? const <String, AiProviderAdapter>{},
       ),
       _defaultAdapter = HttpAiProviderAdapter(
         client: httpClient,
         telegramTransport: telegramTransport,
         now: now,
         defaultTimeout: defaultTimeout,
         telegramDebounce: telegramDebounce,
       ),
       _discovery = LocalProviderDiscoveryService(client: httpClient);

  final AppDatabase db;
  final SecretStore secretStore;
  final PrivacyGate privacyGate;
  final DateTime Function() _now;
  final void Function(String message)? _logger;
  final bool Function()? _networkGuard;
  final Map<AiProviderKind, AiProviderAdapter> _adapters;
  final Map<String, AiProviderAdapter> _providerAdapters;
  final AiProviderAdapter _defaultAdapter;
  final LocalProviderDiscoveryService _discovery;
  final AiRouterStats _stats = AiRouterStats();
  final Map<String, List<DateTime>> _rateWindows = <String, List<DateTime>>{};
  int _idCounter = 0;

  AiRouterStats get stats => _stats;
  LocalModelManager get localModels => const LocalModelManager();

  void resetStats() => _stats.reset();

  void _log(String message) {
    _logger?.call(redactForLogText(message, maxLength: 240));
  }

  AiProviderAdapter _adapterFor(AiProviderConfig config) {
    return _providerAdapters[config.id] ??
        _adapters[config.kind] ??
        _defaultAdapter;
  }

  // --- CRUD провайдеров ---

  Future<List<AiProviderConfig>> listProviders({
    bool enabledOnly = false,
  }) async {
    final query = db.select(db.aiProviders)
      ..orderBy([
        (t) => OrderingTerm.asc(t.priority),
        (t) => OrderingTerm.asc(t.id),
      ]);
    if (enabledOnly) {
      query.where((t) => t.enabled.equals(true));
    }
    final rows = await query.get();
    return rows.map(AiProviderConfig.fromDb).toList(growable: false);
  }

  Future<AiProviderConfig?> getProvider(String id) async {
    final row = await (db.select(
      db.aiProviders,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : AiProviderConfig.fromDb(row);
  }

  Future<List<AiProviderConfig>> getFallbackChain() =>
      listProviders(enabledOnly: true);

  /// Сохраняет провайдера. [apiKey] записывается ТОЛЬКО в [secretStore].
  Future<AiProviderConfig> saveProvider(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    final nowMs = _now().millisecondsSinceEpoch;
    final existing = config.id.isEmpty ? null : await getProvider(config.id);
    var id = config.id.trim();
    if (id.isEmpty) {
      id = 'prov_${nowMs}_${_idCounter++}';
    }
    var name = config.name.trim();
    if (name.isEmpty) {
      name = config.kind.displayName;
    }
    final endpoint = config.endpoint?.trim();
    final botUsername = config.botUsername?.trim();
    final modelId = config.modelId?.trim();
    var secretRef = existing?.apiKeySecretRef ?? config.apiKeySecretRef;
    if (apiKey != null) {
      final trimmed = apiKey.trim();
      if (trimmed.isEmpty) {
        if (secretRef != null && secretRef.isNotEmpty) {
          await secretStore.delete(secretRef);
        }
        secretRef = null;
      } else {
        secretRef ??=
            'ai_key_${id.replaceAll(RegExp(r'[^A-Za-z0-9_.\-]'), '_')}';
        await secretStore.write(secretRef, trimmed);
        if (existing?.apiKeySecretRef != null &&
            existing!.apiKeySecretRef != secretRef) {
          await secretStore.delete(existing.apiKeySecretRef!);
        }
      }
    }
    final saved = AiProviderConfig(
      id: id,
      kind: config.kind,
      name: name,
      endpoint: endpoint == null || endpoint.isEmpty ? null : endpoint,
      botUsername: botUsername == null || botUsername.isEmpty
          ? null
          : botUsername,
      modelId: modelId == null || modelId.isEmpty ? null : modelId,
      apiKeySecretRef: secretRef,
      supportsVision: config.supportsVision,
      privacyLevel: config.privacyLevel,
      priority: config.priority,
      rateLimitPerMinute: math.max(1, config.rateLimitPerMinute),
      enabled: config.enabled,
      timeout: config.timeout,
      lastStatus: config.lastStatus ?? existing?.lastStatus,
      lastLatencyMs: config.lastLatencyMs ?? existing?.lastLatencyMs,
      lastError: config.lastError ?? existing?.lastError,
      lastCheckedAtMs: config.lastCheckedAtMs ?? existing?.lastCheckedAtMs,
      createdAtMs: existing?.createdAtMs ?? nowMs,
      updatedAtMs: nowMs,
    );
    await db
        .into(db.aiProviders)
        .insertOnConflictUpdate(
          saved.toDbCompanion(
            nowMs: nowMs,
            createdAtMsOverride: saved.createdAtMs,
          ),
        );
    _log('provider_saved id=$id kind=${saved.kind.wireName}');
    return saved;
  }

  Future<AiProviderConfig> upsertProvider(
    AiProviderConfig config, {
    String? apiKey,
  }) => saveProvider(config, apiKey: apiKey);

  Future<void> deleteProvider(String id) async {
    final existing = await getProvider(id);
    if (existing != null &&
        existing.apiKeySecretRef != null &&
        existing.apiKeySecretRef!.isNotEmpty) {
      await secretStore.delete(existing.apiKeySecretRef!);
    }
    await (db.delete(db.aiProviders)..where((t) => t.id.equals(id))).go();
    _log('provider_deleted id=$id');
  }

  Future<void> deleteProviderApiKey(String id) async {
    final existing = await getProvider(id);
    if (existing == null) {
      return;
    }
    if (existing.apiKeySecretRef != null &&
        existing.apiKeySecretRef!.isNotEmpty) {
      await secretStore.delete(existing.apiKeySecretRef!);
    }
    await (db.update(db.aiProviders)..where((t) => t.id.equals(id))).write(
      const AiProvidersCompanion(encryptedApiKeyRef: Value<String?>(null)),
    );
  }

  Future<String?> readProviderApiKey(String id) async {
    final existing = await getProvider(id);
    final ref = existing?.apiKeySecretRef;
    if (ref == null || ref.isEmpty) {
      return null;
    }
    return secretStore.read(ref);
  }

  Future<void> reorderProviders(List<String> orderedIds) async {
    final nowMs = _now().millisecondsSinceEpoch;
    var priority = 10;
    for (final id in orderedIds) {
      await (db.update(db.aiProviders)..where((t) => t.id.equals(id))).write(
        AiProvidersCompanion(
          priority: Value(priority),
          updatedAtMs: Value(nowMs),
        ),
      );
      priority += 10;
    }
  }

  Future<String?> activeProviderId() async {
    final value = await db.getKv(KvKeys.v2AiActiveProviderId);
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    return value.trim();
  }

  Future<void> setActiveProvider(String? providerId) async {
    if (providerId == null || providerId.trim().isEmpty) {
      await db.removeKv(KvKeys.v2AiActiveProviderId);
      return;
    }
    await db.setKv(KvKeys.v2AiActiveProviderId, providerId.trim());
  }

  Future<String> routingMode() async {
    final value = await db.getKv(KvKeys.v2AiRoutingMode);
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? 'fallback' : trimmed;
  }

  Future<void> setRoutingMode(String mode) async {
    await db.setKv(KvKeys.v2AiRoutingMode, mode.trim());
  }

  /// Экспорт конфигураций без секретов (ключи замаскированы).
  Future<String> exportProvidersJson() async {
    final providers = await listProviders();
    return jsonEncode(<Map<String, Object?>>[
      for (final provider in providers) provider.toExportJson(),
    ]);
  }

  /// Импорт конфигураций без секретов; ключи нужно ввести заново.
  Future<int> importProvidersJson(String rawJson) async {
    final decoded = jsonDecode(rawJson);
    if (decoded is! List) {
      throw const FormatException('Ожидался JSON-массив провайдеров');
    }
    var imported = 0;
    for (final item in decoded) {
      if (item is! Map) {
        continue;
      }
      final map = item.map((key, value) => MapEntry(key.toString(), value));
      final config = AiProviderConfig.fromJson(map);
      if (config.id.isEmpty) {
        continue;
      }
      await saveProvider(config);
      imported++;
    }
    return imported;
  }

  // --- Privacy Gate + rate-limit + провайдеры ---

  List<AiProviderConfig> _candidates(
    List<AiProviderConfig> all,
    String? preferredProviderId,
  ) {
    final enabled = all.where((p) => p.enabled).toList()
      ..sort((a, b) {
        final byPriority = a.priority.compareTo(b.priority);
        if (byPriority != 0) {
          return byPriority;
        }
        return a.id.compareTo(b.id);
      });
    if (preferredProviderId != null && preferredProviderId.isNotEmpty) {
      final index = enabled.indexWhere((p) => p.id == preferredProviderId);
      if (index > 0) {
        final preferred = enabled.removeAt(index);
        enabled.insert(0, preferred);
      }
    }
    return enabled;
  }

  Future<PrivacyGateDecision> _evaluateGate(
    AiProviderConfig provider,
    AiRequest request,
    String action,
  ) {
    final firstImage = request.images.isEmpty ? null : request.images.first;
    final level = request.requiredPrivacyLevel ?? provider.privacyLevel;
    return privacyGate.evaluate(
      action: action,
      requestedLevel: level,
      providerId: provider.id,
      providerKind: provider.kind.wireName,
      providerIsCloud: provider.kind.isCloud,
      providerIsLocal: provider.kind.local,
      providerIsTelegram: provider.kind.isTelegram,
      prompt: request.prompt,
      history: request.history.map((turn) => turn.content).toList(),
      images: request.images,
      relativePath: request.relativePath ?? firstImage?.relativePath,
      category: request.category ?? firstImage?.category,
      rootDirectory: request.rootDirectory,
      privacyOverride: request.privacyOverride,
      explicitUserAction: request.explicitUserAction,
      networkGuard: _networkGuard,
    );
  }

  AiRequest _applyDecision(AiRequest request, PrivacyGateDecision decision) {
    final history = decision.sanitizedHistory.length == request.history.length
        ? <AiChatTurn>[
            for (var i = 0; i < request.history.length; i++)
              AiChatTurn(
                role: request.history[i].role,
                content: decision.sanitizedHistory[i],
              ),
          ]
        : request.history;
    return request.copyWith(
      prompt: decision.sanitizedPrompt,
      images: decision.sanitizedImages,
      history: history,
    );
  }

  bool _consumeRateSlot(AiProviderConfig provider) {
    final limit = provider.rateLimitPerMinute;
    if (limit <= 0) {
      return true;
    }
    final now = _now();
    final window = _rateWindows.putIfAbsent(provider.id, () => <DateTime>[]);
    window.removeWhere(
      (timestamp) => now.difference(timestamp) >= const Duration(minutes: 1),
    );
    if (window.length >= limit) {
      return false;
    }
    window.add(now);
    return true;
  }

  Future<String?> _resolveApiKey(AiProviderConfig provider) async {
    final ref = provider.apiKeySecretRef;
    if (ref == null || ref.isEmpty) {
      return null;
    }
    return secretStore.read(ref);
  }

  void _recordFailure(
    AiProviderConfig provider,
    AiProviderException error, {
    required bool fallback,
  }) {
    final stats = _stats.forProvider(provider.id);
    stats.requests++;
    stats.failures++;
    stats.errors++;
    if (error.kind == AiProviderErrorKind.rateLimited) {
      stats.rateLimited++;
    }
    if (fallback) {
      stats.fallbacks++;
      _stats.totalFallbacks++;
    }
    stats.lastError = redactForLogText(error.message, maxLength: 200);
    stats.lastRequestAt = _now();
    _stats.totalErrors++;
    _log(
      'provider_error id=${provider.id} kind=${error.kind.name} '
      'status=${error.statusCode ?? '-'} fallback=$fallback',
    );
  }

  void _recordSuccess(
    AiProviderConfig provider, {
    required int latencyMs,
    int? promptTokens,
    int? completionTokens,
  }) {
    final stats = _stats.forProvider(provider.id);
    stats.requests++;
    stats.successes++;
    stats.totalLatencyMs += latencyMs;
    stats.lastLatencyMs = latencyMs;
    if (promptTokens != null) {
      stats.promptTokens = (stats.promptTokens ?? 0) + promptTokens;
    }
    if (completionTokens != null) {
      stats.completionTokens = (stats.completionTokens ?? 0) + completionTokens;
    }
    stats.lastError = null;
    stats.lastRequestAt = _now();
    _stats.totalSuccesses++;
    _log(
      'provider_ok id=${provider.id} latency_ms=$latencyMs '
      'prompt_tokens=${promptTokens ?? '-'} '
      'completion_tokens=${completionTokens ?? '-'}',
    );
  }

  Future<void> _persistHealth(
    String providerId, {
    required AiHealthStatus status,
    int? latencyMs,
    String? error,
    int? checkedAtMs,
  }) async {
    await (db.update(
      db.aiProviders,
    )..where((t) => t.id.equals(providerId))).write(
      AiProvidersCompanion(
        lastStatus: Value(status.wireName),
        lastLatencyMs: Value(latencyMs),
        lastError: Value(
          error == null ? null : redactForLogText(error, maxLength: 200),
        ),
        lastCheckedAtMs: Value(checkedAtMs ?? _now().millisecondsSinceEpoch),
      ),
    );
  }

  AiProviderException _asProviderError(
    AiProviderConfig provider,
    Object error,
  ) {
    if (error is AiProviderException) {
      if (error.providerId == provider.id) {
        return error;
      }
      return AiProviderException(
        kind: error.kind,
        message: error.message,
        providerId: provider.id,
        statusCode: error.statusCode,
        retryAfter: error.retryAfter,
      );
    }
    if (error is TimeoutException) {
      return AiProviderException(
        kind: AiProviderErrorKind.timeout,
        message: 'Таймаут запроса к провайдеру',
        providerId: provider.id,
      );
    }
    return AiProviderException(
      kind: AiProviderErrorKind.unknown,
      message: redactForLogText('$error', maxLength: 200),
      providerId: provider.id,
    );
  }

  /// Непотоковая генерация с fallback-цепочкой.
  Future<AiResponse> generate(
    AiRequest request, {
    String? preferredProviderId,
  }) async {
    request.token?.throwIfCancelled();
    final stopwatch = Stopwatch()..start();
    if (request.stream) {
      final chunks = <String>[];
      String? providerId;
      String? modelId;
      String? providerLabel;
      int? promptTokens;
      int? completionTokens;
      await for (final chunk in stream(
        request,
        preferredProviderId: preferredProviderId,
      )) {
        request.token?.throwIfCancelled();
        if (chunk.delta.isNotEmpty) {
          chunks.add(chunk.delta);
        }
        if (chunk.done) {
          providerId = chunk.providerId;
          modelId = chunk.modelId;
          providerLabel = chunk.providerLabel;
          promptTokens = chunk.promptTokens;
          completionTokens = chunk.completionTokens;
        }
      }
      stopwatch.stop();
      return AiResponse(
        text: chunks.join(),
        providerId: providerId ?? '',
        modelId: modelId ?? '',
        latencyMs: stopwatch.elapsedMilliseconds,
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        chunks: List<String>.unmodifiable(chunks),
        streamed: true,
        providerLabel: providerLabel ?? '',
      );
    }

    _stats.totalRequests++;
    final providers = await listProviders(enabledOnly: true);
    final preferred = preferredProviderId ?? await activeProviderId();
    final candidates = _candidates(providers, preferred);
    if (candidates.isEmpty) {
      _stats.totalFailures++;
      throw const AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Нет включённых AI-провайдеров',
      );
    }
    final attempted = <String>[];
    AiProviderException? lastError;
    var fallbackFailures = 0;
    for (final provider in candidates) {
      request.token?.throwIfCancelled();
      attempted.add(provider.id);
      final adapter = _adapterFor(provider);
      final decision = await _evaluateGate(
        provider,
        request,
        'router.generate',
      );
      if (!decision.allowed) {
        final error = AiProviderException(
          kind: AiProviderErrorKind.blockedByPrivacy,
          message: 'Privacy Gate заблокировал запрос: ${decision.reason}',
          providerId: provider.id,
        );
        lastError = error;
        fallbackFailures++;
        _recordFailure(
          provider,
          error,
          fallback: fallbackFailures < candidates.length,
        );
        continue;
      }
      if (!_consumeRateSlot(provider)) {
        final error = AiProviderException(
          kind: AiProviderErrorKind.rateLimited,
          message: 'Локальный rate-limit провайдера исчерпан',
          providerId: provider.id,
          retryAfter: const Duration(minutes: 1),
        );
        lastError = error;
        fallbackFailures++;
        _recordFailure(
          provider,
          error,
          fallback: fallbackFailures < candidates.length,
        );
        await _persistHealth(
          provider.id,
          status: AiHealthStatus.degraded,
          error: error.message,
        );
        continue;
      }
      String? apiKey;
      if (provider.kind.requiresApiKey) {
        apiKey = await _resolveApiKey(provider);
        if (apiKey == null || apiKey.trim().isEmpty) {
          final error = AiProviderException(
            kind: AiProviderErrorKind.notConfigured,
            message: 'API-ключ провайдера не настроен',
            providerId: provider.id,
          );
          lastError = error;
          fallbackFailures++;
          _recordFailure(
            provider,
            error,
            fallback: fallbackFailures < candidates.length,
          );
          await _persistHealth(
            provider.id,
            status: AiHealthStatus.down,
            error: error.message,
          );
          continue;
        }
      } else {
        apiKey = await _resolveApiKey(provider);
      }
      final sanitizedRequest = _applyDecision(request, decision);
      final attemptWatch = Stopwatch()..start();
      try {
        request.token?.throwIfCancelled();
        final response = await adapter.send(
          provider,
          sanitizedRequest,
          apiKey: apiKey,
        );
        attemptWatch.stop();
        if (response.text.trim().isEmpty) {
          throw AiProviderException(
            kind: AiProviderErrorKind.emptyResponse,
            message: 'Провайдер вернул пустой ответ',
            providerId: provider.id,
          );
        }
        final latency = response.latencyMs > 0
            ? response.latencyMs
            : attemptWatch.elapsedMilliseconds;
        _recordSuccess(
          provider,
          latencyMs: latency,
          promptTokens: response.promptTokens,
          completionTokens: response.completionTokens,
        );
        await _persistHealth(
          provider.id,
          status: AiHealthStatus.ok,
          latencyMs: latency,
          error: null,
        );
        stopwatch.stop();
        return AiResponse(
          text: response.text,
          providerId: provider.id,
          modelId: response.modelId,
          latencyMs: latency,
          promptTokens: response.promptTokens,
          completionTokens: response.completionTokens,
          attemptedProviders: List<String>.unmodifiable(attempted),
          fallbackCount: math.max(0, attempted.length - 1),
          providerLabel: provider.kind.displayName,
        );
      } on AiRequestCancelledException {
        rethrow;
      } catch (error) {
        final mapped = _asProviderError(provider, error);
        lastError = mapped;
        fallbackFailures++;
        final hasNext = fallbackFailures < candidates.length;
        _recordFailure(provider, mapped, fallback: hasNext);
        await _persistHealth(
          provider.id,
          status: mapped.kind == AiProviderErrorKind.rateLimited
              ? AiHealthStatus.degraded
              : AiHealthStatus.down,
          latencyMs: attemptWatch.elapsedMilliseconds,
          error: mapped.message,
        );
      }
    }
    _stats.totalFailures++;
    throw lastError ??
        const AiProviderException(
          kind: AiProviderErrorKind.unknown,
          message: 'Все AI-провайдеры недоступны',
        );
  }

  /// Потоковая генерация с fallback-цепочкой (если ошибка до первых чанков
  /// или посреди потока — запрос уходит следующему провайдеру).
  Stream<AiStreamChunk> stream(
    AiRequest request, {
    String? preferredProviderId,
  }) async* {
    request.token?.throwIfCancelled();
    _stats.totalRequests++;
    final providers = await listProviders(enabledOnly: true);
    final preferred = preferredProviderId ?? await activeProviderId();
    final candidates = _candidates(providers, preferred);
    if (candidates.isEmpty) {
      _stats.totalFailures++;
      throw const AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Нет включённых AI-провайдеров',
      );
    }
    AiProviderException? lastError;
    var failures = 0;
    for (final provider in candidates) {
      request.token?.throwIfCancelled();
      final adapter = _adapterFor(provider);
      final decision = await _evaluateGate(provider, request, 'router.stream');
      if (!decision.allowed) {
        final error = AiProviderException(
          kind: AiProviderErrorKind.blockedByPrivacy,
          message: 'Privacy Gate заблокировал запрос: ${decision.reason}',
          providerId: provider.id,
        );
        lastError = error;
        failures++;
        _recordFailure(provider, error, fallback: failures < candidates.length);
        continue;
      }
      if (!_consumeRateSlot(provider)) {
        final error = AiProviderException(
          kind: AiProviderErrorKind.rateLimited,
          message: 'Локальный rate-limit провайдера исчерпан',
          providerId: provider.id,
          retryAfter: const Duration(minutes: 1),
        );
        lastError = error;
        failures++;
        _recordFailure(provider, error, fallback: failures < candidates.length);
        await _persistHealth(
          provider.id,
          status: AiHealthStatus.degraded,
          error: error.message,
        );
        continue;
      }
      String? apiKey;
      if (provider.kind.requiresApiKey) {
        apiKey = await _resolveApiKey(provider);
        if (apiKey == null || apiKey.trim().isEmpty) {
          final error = AiProviderException(
            kind: AiProviderErrorKind.notConfigured,
            message: 'API-ключ провайдера не настроен',
            providerId: provider.id,
          );
          lastError = error;
          failures++;
          _recordFailure(
            provider,
            error,
            fallback: failures < candidates.length,
          );
          await _persistHealth(
            provider.id,
            status: AiHealthStatus.down,
            error: error.message,
          );
          continue;
        }
      } else {
        apiKey = await _resolveApiKey(provider);
      }
      final sanitizedRequest = _applyDecision(request, decision);
      final attemptWatch = Stopwatch()..start();
      final buffer = StringBuffer();
      int? promptTokens;
      int? completionTokens;
      String? modelId;
      try {
        await for (final chunk in adapter.stream(
          provider,
          sanitizedRequest,
          apiKey: apiKey,
        )) {
          request.token?.throwIfCancelled();
          if (chunk.delta.isNotEmpty) {
            buffer.write(chunk.delta);
            yield AiStreamChunk(
              delta: chunk.delta,
              providerId: provider.id,
              modelId: chunk.modelId ?? provider.resolvedModelId,
              providerLabel: provider.kind.displayName,
            );
          }
          if (chunk.promptTokens != null) {
            promptTokens = chunk.promptTokens;
          }
          if (chunk.completionTokens != null) {
            completionTokens = chunk.completionTokens;
          }
          if (chunk.modelId != null && chunk.modelId!.isNotEmpty) {
            modelId = chunk.modelId;
          }
        }
        attemptWatch.stop();
        final text = buffer.toString().trim();
        if (text.isEmpty) {
          throw AiProviderException(
            kind: AiProviderErrorKind.emptyResponse,
            message: 'Провайдер вернул пустой ответ',
            providerId: provider.id,
          );
        }
        final resolvedModel = modelId ?? provider.resolvedModelId;
        final latency = attemptWatch.elapsedMilliseconds;
        _recordSuccess(
          provider,
          latencyMs: latency,
          promptTokens: promptTokens,
          completionTokens: completionTokens,
        );
        await _persistHealth(
          provider.id,
          status: AiHealthStatus.ok,
          latencyMs: latency,
          error: null,
        );
        yield AiStreamChunk(
          delta: '',
          providerId: provider.id,
          modelId: resolvedModel,
          done: true,
          promptTokens: promptTokens,
          completionTokens: completionTokens,
          providerLabel: provider.kind.displayName,
        );
        return;
      } on AiRequestCancelledException {
        rethrow;
      } catch (error) {
        attemptWatch.stop();
        final mapped = _asProviderError(provider, error);
        lastError = mapped;
        failures++;
        final hasNext = failures < candidates.length;
        _recordFailure(provider, mapped, fallback: hasNext);
        await _persistHealth(
          provider.id,
          status: mapped.kind == AiProviderErrorKind.rateLimited
              ? AiHealthStatus.degraded
              : AiHealthStatus.down,
          latencyMs: attemptWatch.elapsedMilliseconds,
          error: mapped.message,
        );
      }
    }
    _stats.totalFailures++;
    throw lastError ??
        const AiProviderException(
          kind: AiProviderErrorKind.unknown,
          message: 'Все AI-провайдеры недоступны',
        );
  }

  // --- Health / ping / квота ---

  Future<AiProviderHealth> checkProviderHealth(String providerId) async {
    final provider = await getProvider(providerId);
    if (provider == null) {
      throw AiProviderException(
        kind: AiProviderErrorKind.notConfigured,
        message: 'Провайдер не найден',
        providerId: providerId,
      );
    }
    final apiKey = await _resolveApiKey(provider);
    final adapter = _adapterFor(provider);
    AiProviderHealth health;
    final stopwatch = Stopwatch()..start();
    try {
      health = await adapter.checkHealth(provider, apiKey: apiKey);
    } catch (error) {
      final mapped = _asProviderError(provider, error);
      health = AiProviderHealth(
        providerId: provider.id,
        status: AiHealthStatus.down,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: mapped.message,
        checkedAtMs: _now().millisecondsSinceEpoch,
      );
    }
    final errorText = health.status == AiHealthStatus.ok
        ? null
        : (health.message ?? health.status.wireName);
    await _persistHealth(
      provider.id,
      status: health.status,
      latencyMs: health.latencyMs,
      error: errorText,
      checkedAtMs: health.checkedAtMs,
    );
    final stats = _stats.forProvider(provider.id);
    if (health.status != AiHealthStatus.ok) {
      stats.lastError = errorText;
    }
    _log(
      'provider_health id=${provider.id} status=${health.status.wireName} '
      'latency_ms=${health.latencyMs ?? '-'}',
    );
    return health;
  }

  Future<AiProviderHealth> ping(String providerId) =>
      checkProviderHealth(providerId);

  Future<AiProviderHealth> checkQuota(String providerId) =>
      checkProviderHealth(providerId);

  Future<List<DiscoveredLocalServer>> discoverLocalProviders() =>
      _discovery.discoverAll();
}
