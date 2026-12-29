/// Прикладные AI-сервисы LAN Sync v2.0:
/// * [AskGalleryService] — «Спроси свою галерею»: SigLIP/CLIP-поиск по
///   `vec_clip_embeddings`, контекст с карточками ассетов и VLM-ответ через
///   [AiRouterEngine] со стримингом и сохранением сессии;
/// * [DocRadarService] / [SnapVaultService] — классификация скриншотов и
///   документов (чек/квитанция/пароль/документ/рецепт/мем/скриншот), OCR,
///   structured JSON, автоочистка временных скриншотов старше 30 дней;
/// * [AutoCuratorService] — «Умная очистка»: дубли (BLAKE3/перцептивный хеш),
///   серии и лучший кадр, размытые/тёмные/скриншоты с таймерами;
/// * [VideoAnalysisService] — анализ видео по I-кадрам через VLM.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/utils/path_sanitizer.dart';
import '../media/vector_index.dart';
import 'ai_router_engine.dart';
import 'privacy_gate.dart';

// ---------------------------------------------------------------------------
// Общие помощники
// ---------------------------------------------------------------------------

DateTime _defaultNow() => DateTime.now();

int _toInt(Object? value, [int fallback = 0]) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

double? _toDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim().replaceAll(',', '.'));
  }
  return null;
}

Map<String, Object?> _decodeMetadata(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <String, Object?>{};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry(key.toString(), value));
    }
  } catch (_) {
    // Повреждённые метаданные игнорируются.
  }
  return const <String, Object?>{};
}

Map<String, Object?> _decodeJsonMap(String? raw) {
  return _decodeMetadata(raw);
}

bool _isWithinRootPath(String root, String candidate) {
  var normalizedRoot = p.normalize(root);
  var normalizedCandidate = p.normalize(candidate);
  if (p.isAbsolute(root) != p.isAbsolute(candidate)) {
    normalizedCandidate = p.normalize(p.join(root, candidate));
  }
  if (p.isAbsolute(root) || root.contains(':')) {
    normalizedRoot = normalizedRoot.toLowerCase();
    normalizedCandidate = normalizedCandidate.toLowerCase();
  }
  if (normalizedCandidate == normalizedRoot) {
    return false;
  }
  final prefix = normalizedRoot.endsWith(p.separator)
      ? normalizedRoot
      : '$normalizedRoot${p.separator}';
  return normalizedCandidate.startsWith(prefix);
}

String? _resolveSafeAssetPath(String? rootDirectory, String relativePath) {
  final root = rootDirectory?.trim() ?? '';
  final relative = relativePath.trim();
  if (root.isEmpty || relative.isEmpty) {
    return null;
  }
  if (!PathSanitizer.isSafeRelativePath(relative)) {
    return null;
  }
  final segments = PathSanitizer.splitRelativeSegments(relative);
  if (segments.isEmpty) {
    return null;
  }
  final candidate = p.normalize(
    p.joinAll(<String>[root, ...segments.map(PathSanitizer.sanitizeFileName)]),
  );
  if (!_isWithinRootPath(root, candidate)) {
    return null;
  }
  return candidate;
}

// ---------------------------------------------------------------------------
// AskGalleryService — «Спроси свою галерею»
// ---------------------------------------------------------------------------

/// Интерфейс векторизации текстового запроса.
abstract class TextEmbedder {
  String get modelId;
  int get dimensions;
  Future<List<double>> embedText(String text);
}

/// Контракт реального SigLIP/CLIP-адаптера (изображения + текст).
abstract class ClipEmbedder implements TextEmbedder {
  Future<List<double>> embedImage(Uint8List imageBytes, {String? mimeType});
}

/// Карточка ассета в контексте ответа VLM.
class GalleryAssetCard {
  const GalleryAssetCard({
    required this.assetId,
    required this.blake3,
    required this.mimeType,
    required this.createdAtMs,
    required this.caption,
    this.relativePath = '',
    this.category,
    this.extractedText = '',
    this.score = 0,
  });

  final String assetId;
  final String blake3;
  final String mimeType;
  final int createdAtMs;
  final String caption;
  final String relativePath;
  final String? category;
  final String extractedText;
  final double score;

  String toPromptLine(int index) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      createdAtMs,
      isUtc: true,
    ).toIso8601String();
    final captionText = caption.trim().isEmpty ? '—' : caption.trim();
    final ocr = extractedText.trim();
    final extra = StringBuffer();
    if (category != null && category!.trim().isNotEmpty) {
      extra.write(' category=${category!.trim()}');
    }
    if (ocr.isNotEmpty) {
      final snippet = ocr.length > 240 ? '${ocr.substring(0, 240)}…' : ocr;
      extra.write(' ocr="$snippet"');
    }
    return '[$index] id=$assetId blake3=$blake3 mime=$mimeType date=$date '
        'score=${score.toStringAsFixed(3)} caption="$captionText"$extra';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'assetId': assetId,
    'blake3': blake3,
    'mimeType': mimeType,
    'createdAtMs': createdAtMs,
    'caption': caption,
    'relativePath': relativePath,
    'category': category,
    'extractedText': extractedText,
    'score': score,
  };
}

/// Найденный ассет (хит поиска).
class AskGalleryHit {
  const AskGalleryHit({
    required this.assetId,
    required this.score,
    required this.card,
    this.annotation,
  });

  final String assetId;
  final double score;
  final GalleryAssetCard card;
  final AiAssetAnnotation? annotation;
}

class GallerySearchOutcome {
  const GallerySearchOutcome({
    required this.hits,
    required this.scannedCount,
    required this.skippedCorrupted,
    this.vectorModelId = '',
  });

  final List<AskGalleryHit> hits;
  final int scannedCount;
  final int skippedCorrupted;
  final String vectorModelId;

  bool get isEmpty => hits.isEmpty;
}

/// Результат вопроса по галерее.
class AskGalleryResult {
  const AskGalleryResult({
    required this.sessionId,
    required this.answer,
    required this.assetIds,
    required this.cards,
    this.assistantMessageId,
    this.providerId,
    this.modelId,
    this.providerLabel = '',
    this.latencyMs = 0,
    this.promptTokens,
    this.completionTokens,
    this.empty = false,
    this.usedFallback = false,
  });

  final String sessionId;
  final String answer;
  final List<String> assetIds;
  final List<GalleryAssetCard> cards;
  final String? assistantMessageId;
  final String? providerId;
  final String? modelId;
  final String providerLabel;
  final int latencyMs;
  final int? promptTokens;
  final int? completionTokens;
  final bool empty;
  final bool usedFallback;
}

/// Событие стриминга ответа по галерее.
class AskGalleryStreamEvent {
  const AskGalleryStreamEvent({
    this.cards = const <GalleryAssetCard>[],
    this.delta = '',
    this.done = false,
    this.result,
    this.cardsReady = false,
  });

  final List<GalleryAssetCard> cards;
  final String delta;
  final bool done;
  final AskGalleryResult? result;
  final bool cardsReady;
}

class AskGalleryException implements Exception {
  const AskGalleryException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'AskGalleryException: $message';
}

/// «Спроси свою галерею»: векторный поиск + VLM-ответ + история сессий.
class AskGalleryService {
  AskGalleryService({
    required this.db,
    required this.router,
    required this.embedder,
    VectorIndexService? vectorIndex,
    DateTime Function()? now,
    this.topK = 8,
    this.threshold = 0.15,
    this.maxContextImages = 3,
    this.maxImageBytes = 8 * 1024 * 1024,
    this.maxHistoryMessages = 8,
    this.vectorModelId,
  }) : _vectorIndex = vectorIndex ?? VectorIndexService(db, clock: now),
       _now = now ?? _defaultNow;

  final AppDatabase db;
  final AiRouterEngine router;
  final TextEmbedder embedder;
  final VectorIndexService _vectorIndex;
  final DateTime Function() _now;
  final int topK;
  final double threshold;
  final int maxContextImages;
  final int maxImageBytes;
  final int maxHistoryMessages;
  final String? vectorModelId;
  int _counter = 0;

  String _nextId(String prefix) {
    final ms = _now().millisecondsSinceEpoch;
    return '${prefix}_${ms}_${_counter++}';
  }

  int _nowMs() => _now().millisecondsSinceEpoch;

  String get _effectiveVectorModelId {
    final override = vectorModelId?.trim() ?? '';
    return override.isNotEmpty ? override : embedder.modelId;
  }

  /// Ищет top-k ассетов по текстовому запросу.
  Future<GallerySearchOutcome> searchGallery(
    String query, {
    int? topKOverride,
    double? thresholdOverride,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const GallerySearchOutcome(
        hits: <AskGalleryHit>[],
        scannedCount: 0,
        skippedCorrupted: 0,
      );
    }
    final queryVector = await embedder.embedText(trimmed);
    final limit = (topKOverride ?? topK).clamp(1, 100);
    final minScore = (thresholdOverride ?? threshold).clamp(-1.0, 1.0);
    final result = await _vectorIndex.search(
      queryVector,
      topK: limit,
      minScore: minScore,
      modelId: _effectiveVectorModelId,
    );
    if (result.hits.isEmpty) {
      return GallerySearchOutcome(
        hits: const <AskGalleryHit>[],
        scannedCount: result.scannedCount,
        skippedCorrupted: result.skippedCorrupted,
        vectorModelId: _effectiveVectorModelId,
      );
    }
    final ids = result.hits.map((hit) => hit.assetId).toList(growable: false);
    final assets = await (db.select(
      db.mediaAssets,
    )..where((t) => t.id.isIn(ids))).get();
    final assetById = <String, MediaAsset>{
      for (final asset in assets) asset.id: asset,
    };
    final annotations = await (db.select(
      db.aiAssetAnnotations,
    )..where((t) => t.assetId.isIn(ids))).get();
    final annotationByAsset = <String, AiAssetAnnotation>{};
    for (final annotation in annotations) {
      final existing = annotationByAsset[annotation.assetId];
      if (existing == null || annotation.updatedAtMs >= existing.updatedAtMs) {
        annotationByAsset[annotation.assetId] = annotation;
      }
    }
    final hits = <AskGalleryHit>[];
    for (final hit in result.hits) {
      final asset = assetById[hit.assetId];
      if (asset == null || asset.isTrashed) {
        continue;
      }
      final annotation = annotationByAsset[hit.assetId];
      final card = GalleryAssetCard(
        assetId: asset.id,
        blake3: asset.blake3,
        mimeType: asset.mimeType,
        createdAtMs: asset.createdAtMs,
        caption: annotation?.captionRu ?? '',
        relativePath: asset.relativePath,
        category: annotation?.detectedCategory,
        extractedText: annotation?.extractedText ?? '',
        score: hit.score,
      );
      hits.add(
        AskGalleryHit(
          assetId: asset.id,
          score: hit.score,
          card: card,
          annotation: annotation,
        ),
      );
    }
    return GallerySearchOutcome(
      hits: List<AskGalleryHit>.unmodifiable(hits),
      scannedCount: result.scannedCount,
      skippedCorrupted: result.skippedCorrupted,
      vectorModelId: _effectiveVectorModelId,
    );
  }

  /// Формирует текстовый контекст для VLM из карточек ассетов.
  String buildGalleryPrompt(String question, List<GalleryAssetCard> cards) {
    final buffer = StringBuffer()
      ..writeln('Вопрос пользователя: ${question.trim()}')
      ..writeln()
      ..writeln('Найденные ассеты галереи (топ-${cards.length}):');
    for (var i = 0; i < cards.length; i++) {
      buffer.writeln(cards[i].toPromptLine(i));
    }
    buffer
      ..writeln()
      ..writeln(
        'Ответь на вопрос пользователя по-русски, опираясь на карточки и '
        'приложенные изображения. Указывай id/номера ассетов, если они '
        'важны. Не выдумывай детали, которых нет в данных.',
      );
    return buffer.toString();
  }

  Future<List<AiChatTurn>> _loadHistory(String sessionId) async {
    final rows =
        await (db.select(db.aiChatMessages)
              ..where((t) => t.sessionId.equals(sessionId))
              ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)]))
            .get();
    final turns = <AiChatTurn>[];
    for (final row in rows) {
      final content = row.content.trim();
      if (content.isEmpty) {
        continue;
      }
      final role = row.role == 'assistant' ? 'assistant' : 'user';
      turns.add(AiChatTurn(role: role, content: content));
    }
    if (turns.length > maxHistoryMessages) {
      return turns.sublist(turns.length - maxHistoryMessages);
    }
    return turns;
  }

  Future<String> _ensureSession(String? sessionId, String title) async {
    final nowMs = _nowMs();
    final existingId = sessionId?.trim() ?? '';
    if (existingId.isNotEmpty) {
      final row = await (db.select(
        db.aiChatSessions,
      )..where((t) => t.id.equals(existingId))).getSingleOrNull();
      if (row != null) {
        await (db.update(db.aiChatSessions)
              ..where((t) => t.id.equals(existingId)))
            .write(AiChatSessionsCompanion(updatedAtMs: Value(nowMs)));
        return existingId;
      }
      await db
          .into(db.aiChatSessions)
          .insert(
            AiChatSessionsCompanion.insert(
              id: existingId,
              title: Value(_truncate(title, 80)),
              createdAtMs: Value(nowMs),
              updatedAtMs: Value(nowMs),
            ),
          );
      return existingId;
    }
    final newId = _nextId('chat');
    await db
        .into(db.aiChatSessions)
        .insert(
          AiChatSessionsCompanion.insert(
            id: newId,
            title: Value(_truncate(title, 80)),
            createdAtMs: Value(nowMs),
            updatedAtMs: Value(nowMs),
          ),
        );
    return newId;
  }

  static String _truncate(String value, int maxLength) {
    final trimmed = value.trim();
    if (trimmed.length <= maxLength) {
      return trimmed;
    }
    return '${trimmed.substring(0, maxLength)}…';
  }

  Future<String> _saveMessage({
    required String sessionId,
    required String role,
    required String content,
    String? providerId,
    int? latencyMs,
    int? tokens,
    List<String> assetIds = const <String>[],
  }) async {
    final id = _nextId('msg');
    await db
        .into(db.aiChatMessages)
        .insert(
          AiChatMessagesCompanion.insert(
            id: id,
            sessionId: sessionId,
            role: role,
            content: Value(content),
            providerId: Value(providerId),
            latencyMs: Value(latencyMs),
            tokens: Value(tokens),
            assetIdsJson: Value(jsonEncode(assetIds)),
            createdAtMs: Value(_nowMs()),
          ),
        );
    return id;
  }

  Future<void> _touchSession(String sessionId, String? providerId) async {
    await (db.update(
      db.aiChatSessions,
    )..where((t) => t.id.equals(sessionId))).write(
      AiChatSessionsCompanion(
        providerId: providerId == null
            ? const Value.absent()
            : Value(providerId),
        updatedAtMs: Value(_nowMs()),
      ),
    );
  }

  Future<List<PrivacyImageInput>> _loadContextImages(
    List<AskGalleryHit> hits,
    String? rootDirectory,
  ) async {
    final images = <PrivacyImageInput>[];
    if (rootDirectory == null || rootDirectory.trim().isEmpty) {
      return images;
    }
    for (final hit in hits) {
      if (images.length >= maxContextImages) {
        break;
      }
      final asset = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals(hit.assetId))).getSingleOrNull();
      if (asset == null) {
        continue;
      }
      if (!asset.mimeType.toLowerCase().startsWith('image/')) {
        continue;
      }
      final resolved = _resolveSafeAssetPath(rootDirectory, asset.relativePath);
      if (resolved == null) {
        continue;
      }
      final file = File(resolved);
      try {
        if (!await file.exists()) {
          continue;
        }
        final length = await file.length();
        if (length <= 0 || length > maxImageBytes) {
          continue;
        }
        final bytes = await file.readAsBytes();
        images.add(
          PrivacyImageInput(
            bytes: bytes,
            mimeType: asset.mimeType.isEmpty ? 'image/jpeg' : asset.mimeType,
            metadata: _decodeMetadata(asset.metadataJson),
            relativePath: asset.relativePath,
            category: hit.annotation?.detectedCategory ?? 'photo',
            fileName: PathSanitizer.fileNameOf(asset.relativePath),
          ),
        );
      } catch (_) {
        // Нечитаемый файл пропускается.
      }
    }
    return images;
  }

  Future<({String? override, String? relativePath, String? category})>
  _privacyContextForHits(List<AskGalleryHit> hits) async {
    final config = await router.privacyGate.loadConfig();
    final ids = hits.map((hit) => hit.assetId).toList(growable: false);
    final assets = await (db.select(
      db.mediaAssets,
    )..where((t) => t.id.isIn(ids))).get();
    final byId = <String, MediaAsset>{
      for (final asset in assets) asset.id: asset,
    };
    final sensitiveDirs = config.sensitiveDirectories
        .map((dir) => dir.trim().toLowerCase())
        .where((dir) => dir.isNotEmpty)
        .toSet();
    final blockedExtensions = config.blockedExtensions
        .map((ext) => ext.trim().toLowerCase().replaceFirst('.', ''))
        .where((ext) => ext.isNotEmpty)
        .toSet();
    final blockedCategories = config.blockedCategories
        .map((c) => c.trim().toLowerCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    final sensitiveCategories = config.sensitiveCategories
        .map((c) => c.trim().toLowerCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    final whitelist = config.whitelistDirectories
        .map(
          (dir) =>
              PathSanitizer.splitRelativeSegments(dir)
                  .map((s) => s.toLowerCase())
                  .toList(growable: false),
        )
        .where((parts) => parts.isNotEmpty)
        .toList(growable: false);
    AiPrivacyLevel? strictestOverride;
    String? selectedPath;
    String? selectedCategory;
    var bestPriority = -1;
    for (final hit in hits) {
      final asset = byId[hit.assetId];
      final parsedOverride = AiPrivacyLevelX.tryParse(asset?.privacyOverride);
      if (parsedOverride != null &&
          (strictestOverride == null ||
              parsedOverride.severity < strictestOverride.severity)) {
        strictestOverride = parsedOverride;
      }
      final relativePath = asset?.relativePath ?? hit.card.relativePath;
      if (relativePath.isNotEmpty) {
        var priority = 0;
        if (!PathSanitizer.isSafeRelativePath(relativePath)) {
          priority = 5;
        } else {
          final segments = PathSanitizer.splitRelativeSegments(relativePath);
          final lowerSegments = segments
              .map((segment) => segment.toLowerCase())
              .toList(growable: false);
          if (lowerSegments.any(sensitiveDirs.contains)) {
            priority = 4;
          }
          final fileName = PathSanitizer.fileNameOf(relativePath);
          final dot = fileName.lastIndexOf('.');
          if (dot > 0 && dot < fileName.length - 1) {
            final extension = fileName.substring(dot + 1).toLowerCase();
            if (blockedExtensions.contains(extension) && priority < 3) {
              priority = 3;
            }
          }
          if (whitelist.isNotEmpty && priority < 2) {
            final allowed = whitelist.any((prefix) {
              if (prefix.length > lowerSegments.length) {
                return false;
              }
              for (var i = 0; i < prefix.length; i++) {
                if (lowerSegments[i] != prefix[i]) {
                  return false;
                }
              }
              return true;
            });
            if (!allowed) {
              priority = 2;
            }
          }
        }
        if (priority > bestPriority) {
          bestPriority = priority;
          selectedPath = relativePath;
        }
      }
      final category =
          (hit.annotation?.detectedCategory ?? hit.card.category ?? '')
              .trim()
              .toLowerCase();
      if (category.isNotEmpty) {
        final categoryPriority = blockedCategories.contains(category)
            ? 4
            : sensitiveCategories.contains(category)
            ? 4
            : 0;
        if (categoryPriority > bestPriority) {
          bestPriority = categoryPriority;
          selectedCategory = category;
        }
      }
    }
    return (
      override: strictestOverride?.wireName,
      relativePath: selectedPath,
      category: selectedCategory,
    );
  }

  /// Задаёт вопрос по галерее (непотоковый ответ).
  Future<AskGalleryResult> ask(
    String question, {
    String? sessionId,
    AiPrivacyLevel? privacyLevel,
    bool explicitUserAction = true,
    int? topKOverride,
    double? thresholdOverride,
    String? rootDirectory,
    AiCancellationToken? token,
    bool saveSession = true,
  }) async {
    final trimmedQuestion = question.trim();
    if (trimmedQuestion.isEmpty) {
      throw ArgumentError.value(
        question,
        'question',
        'Вопрос не должен быть пустым',
      );
    }
    token?.throwIfCancelled();
    final resolvedSessionId = saveSession
        ? await _ensureSession(sessionId, trimmedQuestion)
        : (sessionId?.trim().isNotEmpty == true
              ? sessionId!.trim()
              : _nextId('ephemeral'));
    final history = saveSession
        ? await _loadHistory(resolvedSessionId)
        : const <AiChatTurn>[];
    if (saveSession) {
      await _saveMessage(
        sessionId: resolvedSessionId,
        role: 'user',
        content: trimmedQuestion,
      );
    }
    token?.throwIfCancelled();
    final search = await searchGallery(
      trimmedQuestion,
      topKOverride: topKOverride,
      thresholdOverride: thresholdOverride,
    );
    final cards = search.hits.map((hit) => hit.card).toList(growable: false);
    final assetIds = search.hits
        .map((hit) => hit.assetId)
        .toList(growable: false);
    if (search.hits.isEmpty) {
      const emptyAnswer = 'В галерее не найдено подходящих изображений.';
      String? messageId;
      if (saveSession) {
        messageId = await _saveMessage(
          sessionId: resolvedSessionId,
          role: 'assistant',
          content: emptyAnswer,
          assetIds: const <String>[],
        );
        await _touchSession(resolvedSessionId, null);
      }
      return AskGalleryResult(
        sessionId: resolvedSessionId,
        answer: emptyAnswer,
        assetIds: const <String>[],
        cards: const <GalleryAssetCard>[],
        assistantMessageId: messageId,
        empty: true,
      );
    }
    final images = await _loadContextImages(search.hits, rootDirectory);
    final privacy = await _privacyContextForHits(search.hits);
    final prompt = buildGalleryPrompt(trimmedQuestion, cards);
    final request = AiRequest(
      prompt: prompt,
      system:
          'Ты — AI-помощник локальной медиатеки LAN Sync. Отвечай только по '
          'предоставленным карточкам и изображениям.',
      images: images,
      history: history,
      modality: images.isNotEmpty ? AiModality.image : AiModality.text,
      maxTokens: 768,
      temperature: 0.25,
      stream: false,
      explicitUserAction: explicitUserAction,
      requiredPrivacyLevel: privacyLevel,
      relativePath: privacy.relativePath,
      category: privacy.category,
      privacyOverride: privacy.override,
      rootDirectory: rootDirectory,
      token: token,
    );
    AiResponse response;
    try {
      token?.throwIfCancelled();
      response = await router.generate(request);
    } on AiRequestCancelledException {
      rethrow;
    } catch (error) {
      throw AskGalleryException(
        redactForLogText('$error', maxLength: 240),
        cause: error,
      );
    }
    String? assistantMessageId;
    if (saveSession) {
      assistantMessageId = await _saveMessage(
        sessionId: resolvedSessionId,
        role: 'assistant',
        content: response.text,
        providerId: response.providerId,
        latencyMs: response.latencyMs,
        tokens: (response.promptTokens ?? 0) + (response.completionTokens ?? 0),
        assetIds: assetIds,
      );
      await _touchSession(resolvedSessionId, response.providerId);
    }
    return AskGalleryResult(
      sessionId: resolvedSessionId,
      answer: response.text,
      assetIds: assetIds,
      cards: cards,
      assistantMessageId: assistantMessageId,
      providerId: response.providerId,
      modelId: response.modelId,
      providerLabel: response.providerLabel,
      latencyMs: response.latencyMs,
      promptTokens: response.promptTokens,
      completionTokens: response.completionTokens,
      usedFallback: response.fallbackCount > 0,
    );
  }

  /// Задаёт вопрос по галерее со стримингом ответа.
  Stream<AskGalleryStreamEvent> askStream(
    String question, {
    String? sessionId,
    AiPrivacyLevel? privacyLevel,
    bool explicitUserAction = true,
    int? topKOverride,
    double? thresholdOverride,
    String? rootDirectory,
    AiCancellationToken? token,
    bool saveSession = true,
  }) async* {
    final trimmedQuestion = question.trim();
    if (trimmedQuestion.isEmpty) {
      throw ArgumentError.value(
        question,
        'question',
        'Вопрос не должен быть пустым',
      );
    }
    token?.throwIfCancelled();
    final resolvedSessionId = saveSession
        ? await _ensureSession(sessionId, trimmedQuestion)
        : (sessionId?.trim().isNotEmpty == true
              ? sessionId!.trim()
              : _nextId('ephemeral'));
    final history = saveSession
        ? await _loadHistory(resolvedSessionId)
        : const <AiChatTurn>[];
    if (saveSession) {
      await _saveMessage(
        sessionId: resolvedSessionId,
        role: 'user',
        content: trimmedQuestion,
      );
    }
    token?.throwIfCancelled();
    final search = await searchGallery(
      trimmedQuestion,
      topKOverride: topKOverride,
      thresholdOverride: thresholdOverride,
    );
    final cards = search.hits.map((hit) => hit.card).toList(growable: false);
    final assetIds = search.hits
        .map((hit) => hit.assetId)
        .toList(growable: false);
    yield AskGalleryStreamEvent(cards: cards, cardsReady: true);
    if (search.hits.isEmpty) {
      const emptyAnswer = 'В галерее не найдено подходящих изображений.';
      String? messageId;
      if (saveSession) {
        messageId = await _saveMessage(
          sessionId: resolvedSessionId,
          role: 'assistant',
          content: emptyAnswer,
          assetIds: const <String>[],
        );
        await _touchSession(resolvedSessionId, null);
      }
      yield const AskGalleryStreamEvent(delta: emptyAnswer);
      yield AskGalleryStreamEvent(
        done: true,
        result: AskGalleryResult(
          sessionId: resolvedSessionId,
          answer: emptyAnswer,
          assetIds: const <String>[],
          cards: const <GalleryAssetCard>[],
          assistantMessageId: messageId,
          empty: true,
        ),
      );
      return;
    }
    final images = await _loadContextImages(search.hits, rootDirectory);
    final privacy = await _privacyContextForHits(search.hits);
    final prompt = buildGalleryPrompt(trimmedQuestion, cards);
    final request = AiRequest(
      prompt: prompt,
      system:
          'Ты — AI-помощник локальной медиатеки LAN Sync. Отвечай только по '
          'предоставленным карточкам и изображениям.',
      images: images,
      history: history,
      modality: images.isNotEmpty ? AiModality.image : AiModality.text,
      maxTokens: 768,
      temperature: 0.25,
      stream: true,
      explicitUserAction: explicitUserAction,
      requiredPrivacyLevel: privacyLevel,
      relativePath: privacy.relativePath,
      category: privacy.category,
      privacyOverride: privacy.override,
      rootDirectory: rootDirectory,
      token: token,
    );
    final buffer = StringBuffer();
    String? providerId;
    String? modelId;
    String providerLabel = '';
    int? promptTokens;
    int? completionTokens;
    final stopwatch = Stopwatch()..start();
    try {
      await for (final chunk in router.stream(request)) {
        token?.throwIfCancelled();
        if (chunk.delta.isNotEmpty) {
          buffer.write(chunk.delta);
          yield AskGalleryStreamEvent(delta: chunk.delta);
        }
        if (chunk.done) {
          providerId = chunk.providerId;
          modelId = chunk.modelId;
          providerLabel = chunk.providerLabel;
          promptTokens = chunk.promptTokens;
          completionTokens = chunk.completionTokens;
        }
      }
    } on AiRequestCancelledException {
      rethrow;
    } catch (error) {
      throw AskGalleryException(
        redactForLogText('$error', maxLength: 240),
        cause: error,
      );
    }
    stopwatch.stop();
    final answer = buffer.toString().trim();
    String? assistantMessageId;
    if (saveSession) {
      assistantMessageId = await _saveMessage(
        sessionId: resolvedSessionId,
        role: 'assistant',
        content: answer,
        providerId: providerId,
        latencyMs: stopwatch.elapsedMilliseconds,
        tokens: (promptTokens ?? 0) + (completionTokens ?? 0),
        assetIds: assetIds,
      );
      await _touchSession(resolvedSessionId, providerId);
    }
    yield AskGalleryStreamEvent(
      done: true,
      result: AskGalleryResult(
        sessionId: resolvedSessionId,
        answer: answer,
        assetIds: assetIds,
        cards: cards,
        assistantMessageId: assistantMessageId,
        providerId: providerId,
        modelId: modelId,
        providerLabel: providerLabel,
        latencyMs: stopwatch.elapsedMilliseconds,
        promptTokens: promptTokens,
        completionTokens: completionTokens,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// DocRadar / SnapVault
// ---------------------------------------------------------------------------

/// Класс документа/изображения для DocRadar/SnapVault.
enum DocRadarCategory {
  receipt,
  check,
  password,
  document,
  recipe,
  meme,
  screenshot,
  other,
}

extension DocRadarCategoryX on DocRadarCategory {
  String get wireName => name;

  static DocRadarCategory parse(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final value in DocRadarCategory.values) {
      if (value.name == normalized) {
        return value;
      }
    }
    return DocRadarCategory.other;
  }
}

class OcrResult {
  const OcrResult({required this.text, this.confidence, this.engine});

  final String text;
  final double? confidence;
  final String? engine;
}

/// Контракт OCR (в продакшене — нативный OCR/Rust, в тестах — fake).
abstract class OcrAdapter {
  Future<OcrResult> recognize(
    Uint8List bytes, {
    String? mimeType,
    String? path,
  });
}

class NoopOcrAdapter implements OcrAdapter {
  const NoopOcrAdapter();

  @override
  Future<OcrResult> recognize(
    Uint8List bytes, {
    String? mimeType,
    String? path,
  }) async {
    return const OcrResult(text: '');
  }
}

class DocClassification {
  const DocClassification({
    required this.category,
    required this.captionRu,
    required this.extractedText,
    required this.structuredJson,
    this.providerId,
  });

  final DocRadarCategory category;
  final String captionRu;
  final String extractedText;
  final Map<String, Object?> structuredJson;
  final String? providerId;
}

class DocAnalysisResult {
  const DocAnalysisResult({
    required this.assetId,
    required this.category,
    required this.captionRu,
    required this.extractedText,
    required this.structuredJson,
    this.annotationId,
    this.providerId,
  });

  final String assetId;
  final DocRadarCategory category;
  final String captionRu;
  final String extractedText;
  final Map<String, Object?> structuredJson;
  final String? annotationId;
  final String? providerId;
}

/// DocRadar/SnapVault: классификация, OCR, structured JSON и автоудаление
/// временных скриншотов.
class DocRadarService {
  DocRadarService({
    required this.db,
    this.router,
    this.ocr = const NoopOcrAdapter(),
    DateTime Function()? now,
    this.rootDirectory,
    this.maxReadBytes = 8 * 1024 * 1024,
  }) : _now = now ?? _defaultNow;

  final AppDatabase db;
  final AiRouterEngine? router;
  final OcrAdapter ocr;
  final DateTime Function() _now;
  final String? rootDirectory;
  final int maxReadBytes;
  int _counter = 0;

  int _nowMs() => _now().millisecondsSinceEpoch;

  String _nextId(String prefix) => '${prefix}_${_nowMs()}_${_counter++}';

  /// Классифицирует ассет по MIME/EXIF/пути, OCR и (опционально) AI.
  Future<DocClassification> classifyAsset(
    MediaAsset asset, {
    Uint8List? bytes,
    bool useAi = false,
    String? contentOverride,
  }) async {
    final metadata = _decodeMetadata(asset.metadataJson);
    String extracted = contentOverride?.trim() ?? '';
    if (extracted.isEmpty && bytes == null) {
      final rawText = metadata['ocrText'] ?? metadata['extractedText'];
      if (rawText is String) {
        extracted = rawText;
      }
    }
    final shouldRead =
        bytes == null && extracted.isEmpty && (ocr is! NoopOcrAdapter || useAi);
    Uint8List? imageBytes = bytes;
    if (shouldRead) {
      imageBytes = await _tryReadAssetBytes(asset);
    }
    if (imageBytes != null && imageBytes.isNotEmpty && ocr is! NoopOcrAdapter) {
      try {
        final ocrResult = await ocr.recognize(
          imageBytes,
          mimeType: asset.mimeType,
          path: asset.relativePath,
        );
        if (ocrResult.text.trim().isNotEmpty) {
          extracted = ocrResult.text.trim();
        }
      } catch (_) {
        // Ошибка OCR не должна ронять классификацию по эвристикам.
      }
    }
    var classification = _classifyHeuristics(asset, extracted);
    if (useAi &&
        router != null &&
        imageBytes != null &&
        imageBytes.isNotEmpty) {
      final ai = await _classifyWithAi(asset, imageBytes, extracted);
      if (ai != null) {
        classification = ai;
      }
    }
    return classification;
  }

  Future<Uint8List?> _tryReadAssetBytes(MediaAsset asset) async {
    final root = rootDirectory;
    if (root == null || root.trim().isEmpty) {
      return null;
    }
    final resolved = _resolveSafeAssetPath(root, asset.relativePath);
    if (resolved == null) {
      return null;
    }
    final file = File(resolved);
    try {
      if (!await file.exists()) {
        return null;
      }
      final length = await file.length();
      if (length <= 0 || length > maxReadBytes) {
        return null;
      }
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<DocClassification?> _classifyWithAi(
    MediaAsset asset,
    Uint8List bytes,
    String extracted,
  ) async {
    final router = this.router;
    if (router == null) {
      return null;
    }
    final prompt =
        'Определи класс изображения/документа строго одним словом из списка: '
        'receipt, check, password, document, recipe, meme, screenshot, other.\n'
        'Если в тексте есть сумма/магазин/дата — верни также JSON '
        '{"category":"...","amount":...,"currency":"...","date":"...",'
        '"merchant":"...","service":"...","login":"..."}.\n'
        'OCR-текст: ${extracted.isEmpty ? "—" : extracted}';
    try {
      final response = await router.generate(
        AiRequest(
          prompt: prompt,
          system:
              'Ты классификатор документов LAN Sync. Отвечай кратко, '
              'без лишних пояснений.',
          images: <PrivacyImageInput>[
            PrivacyImageInput(
              bytes: bytes,
              mimeType: asset.mimeType.isEmpty ? 'image/jpeg' : asset.mimeType,
              metadata: _decodeMetadata(asset.metadataJson),
              relativePath: asset.relativePath,
              fileName: PathSanitizer.fileNameOf(asset.relativePath),
            ),
          ],
          modality: AiModality.image,
          maxTokens: 256,
          temperature: 0.0,
          requiredPrivacyLevel: AiPrivacyLevel.sanitizedCloud,
          privacyOverride: asset.privacyOverride,
        ),
      );
      final text = response.text.trim();
      final category = _parseCategoryFromAi(text);
      Map<String, Object?> structured = const <String, Object?>{};
      final jsonMatch = RegExp(r'\{[\s\S]*\}').firstMatch(text);
      if (jsonMatch != null) {
        try {
          final decoded = jsonDecode(jsonMatch.group(0)!);
          if (decoded is Map) {
            structured = decoded.map(
              (key, value) => MapEntry(key.toString(), value),
            );
          }
        } catch (_) {
          // Игнорируем некорректный JSON от модели.
        }
      }
      final resolvedCategory =
          category ?? _classifyHeuristics(asset, extracted).category;
      structured = <String, Object?>{
        ...structured,
        if (category != null) 'category': category.wireName,
      };
      if (resolvedCategory == DocRadarCategory.check ||
          resolvedCategory == DocRadarCategory.receipt) {
        final parsed = extractReceiptFields(extracted);
        structured = <String, Object?>{...parsed, ...structured};
      } else if (resolvedCategory == DocRadarCategory.password) {
        final parsed = extractPasswordFields(extracted);
        structured = <String, Object?>{...parsed, ...structured};
      }
      return DocClassification(
        category: resolvedCategory,
        captionRu: _captionFor(resolvedCategory),
        extractedText: extracted,
        structuredJson: structured,
        providerId: response.providerId,
      );
    } catch (_) {
      return null;
    }
  }

  static DocRadarCategory? _parseCategoryFromAi(String text) {
    final lower = text.toLowerCase();
    for (final category in DocRadarCategory.values) {
      if (RegExp('\\b${category.name}\\b').hasMatch(lower)) {
        return category;
      }
    }
    final ruMap = <String, DocRadarCategory>{
      'квитанц': DocRadarCategory.receipt,
      'чек': DocRadarCategory.check,
      'парол': DocRadarCategory.password,
      'документ': DocRadarCategory.document,
      'паспорт': DocRadarCategory.document,
      'рецепт': DocRadarCategory.recipe,
      'мем': DocRadarCategory.meme,
      'скриншот': DocRadarCategory.screenshot,
    };
    for (final entry in ruMap.entries) {
      if (lower.contains(entry.key)) {
        return entry.value;
      }
    }
    return null;
  }

  DocClassification _classifyHeuristics(MediaAsset asset, String ocrText) {
    final path = asset.relativePath;
    final lowerPath = path.toLowerCase();
    final fileName = PathSanitizer.fileNameOf(path).toLowerCase();
    final mime = asset.mimeType.toLowerCase();
    final metadata = _decodeMetadata(asset.metadataJson);
    final text = ocrText.toLowerCase();
    final metaCategory = metadata['category']?.toString().toLowerCase() ?? '';
    final metaText = (metadata['ocrText'] ?? metadata['text'] ?? '')
        .toString()
        .toLowerCase();
    final combined = '$text\n$metaText'.trim();

    bool pathHas(List<String> needles) =>
        needles.any((needle) => lowerPath.contains(needle));
    bool textHas(List<String> needles) =>
        needles.any((needle) => combined.contains(needle));

    // Пароли: явный путь/метаданные или сочетание «пароль» + «логин».
    if (metaCategory == 'password' ||
        pathHas(<String>['password', 'passwords', 'парол', 'keychain']) ||
        (textHas(<String>['пароль', 'password', 'логин:', 'login:']) &&
            (textHas(<String>['логин', 'login', 'пароль', 'password'])))) {
      return DocClassification(
        category: DocRadarCategory.password,
        captionRu: 'Сохранённые учётные данные',
        extractedText: ocrText,
        structuredJson: extractPasswordFields(ocrText),
        providerId: 'docradar_heuristic',
      );
    }

    // Квитанции/чеки.
    final receiptText = textHas(<String>[
      'квитанц',
      'receipt',
      'платёжное поручение',
      'платежное поручение',
      'оплачено',
    ]);
    final checkText = textHas(<String>[
      'кассовый чек',
      'товарный чек',
      'итого',
      'к оплате',
      'чек №',
      'чек ',
      'кассир',
      'фискальный',
    ]);
    if (metaCategory == 'receipt' ||
        (receiptText && !checkText) ||
        (pathHas(<String>['receipt', 'квитанц']) && !checkText)) {
      return DocClassification(
        category: DocRadarCategory.receipt,
        captionRu: 'Квитанция/платёжный документ',
        extractedText: ocrText,
        structuredJson: extractReceiptFields(ocrText),
        providerId: 'docradar_heuristic',
      );
    }
    if (metaCategory == 'check' ||
        checkText ||
        pathHas(<String>['receipt', 'чек', 'check_', 'checks/'])) {
      return DocClassification(
        category: DocRadarCategory.check,
        captionRu: 'Чек',
        extractedText: ocrText,
        structuredJson: extractReceiptFields(ocrText),
        providerId: 'docradar_heuristic',
      );
    }

    // Рецепты.
    if (metaCategory == 'recipe' ||
        pathHas(<String>['recipe', 'рецепт']) ||
        textHas(<String>['ингредиенты', 'приготовление', 'ingredients'])) {
      return DocClassification(
        category: DocRadarCategory.recipe,
        captionRu: 'Рецепт',
        extractedText: ocrText,
        structuredJson: <String, Object?>{
          if (ocrText.trim().isNotEmpty) 'text': ocrText.trim(),
        },
        providerId: 'docradar_heuristic',
      );
    }

    // Мемы.
    if (metaCategory == 'meme' || pathHas(<String>['meme', 'мем', 'memes'])) {
      return DocClassification(
        category: DocRadarCategory.meme,
        captionRu: 'Мем',
        extractedText: ocrText,
        structuredJson: const <String, Object?>{},
        providerId: 'docradar_heuristic',
      );
    }

    // Документы.
    if (metaCategory == 'document' ||
        pathHas(<String>[
          'документ',
          'document',
          'documents',
          'паспорт',
          'passport',
          'договор',
          'contract',
          'заявлен',
          'invoice',
          'счёт',
          'счет',
        ]) ||
        textHas(<String>[
          'паспорт',
          'договор',
          'заявление',
          'свидетельство',
          'полис',
          'диплом',
        ]) ||
        mime == 'application/pdf') {
      return DocClassification(
        category: DocRadarCategory.document,
        captionRu: 'Документ',
        extractedText: ocrText,
        structuredJson: <String, Object?>{
          if (ocrText.trim().isNotEmpty) 'text': ocrText.trim(),
        },
        providerId: 'docradar_heuristic',
      );
    }

    // Скриншоты.
    if (metaCategory == 'screenshot' ||
        metaCategory == 'screenshots' ||
        pathHas(<String>['screenshot', 'скриншот', 'screen_shot']) ||
        fileName.startsWith('screenshot') ||
        metadata['isScreenshot'] == true) {
      return const DocClassification(
        category: DocRadarCategory.screenshot,
        captionRu: 'Скриншот',
        extractedText: '',
        structuredJson: <String, Object?>{},
        providerId: 'docradar_heuristic',
      );
    }

    if (ocrText.trim().isNotEmpty) {
      return DocClassification(
        category: DocRadarCategory.other,
        captionRu: 'Изображение с текстом',
        extractedText: ocrText,
        structuredJson: <String, Object?>{'text': ocrText.trim()},
        providerId: 'docradar_heuristic',
      );
    }
    return const DocClassification(
      category: DocRadarCategory.other,
      captionRu: '',
      extractedText: '',
      structuredJson: <String, Object?>{},
      providerId: 'docradar_heuristic',
    );
  }

  static String _captionFor(DocRadarCategory category) {
    switch (category) {
      case DocRadarCategory.receipt:
        return 'Квитанция/платёжный документ';
      case DocRadarCategory.check:
        return 'Чек';
      case DocRadarCategory.password:
        return 'Сохранённые учётные данные';
      case DocRadarCategory.document:
        return 'Документ';
      case DocRadarCategory.recipe:
        return 'Рецепт';
      case DocRadarCategory.meme:
        return 'Мем';
      case DocRadarCategory.screenshot:
        return 'Скриншот';
      case DocRadarCategory.other:
        return 'Изображение';
    }
  }

  /// Извлекает поля чека/квитанции: сумма, валюта, дата, магазин.
  static Map<String, Object?> extractReceiptFields(String text) {
    final result = <String, Object?>{};
    final normalized = text.replaceAll('\u00a0', ' ');
    // Сумма.
    final amountRe = RegExp(
      r'(?:итого|сумма|к оплате|total|amount|оплачено)[^\d]{0,24}'
      r'(\d[\d\s]{0,12}(?:[.,]\d{1,2})?)',
      caseSensitive: false,
    );
    var amountMatch = amountRe.firstMatch(normalized);
    amountMatch ??= RegExp(
      r'(\d[\d\s]{0,12}[.,]\d{2})\s*(?:₽|руб\.?|rub|rubles?|\$|€|eur|usd|kzt|тенге)',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (amountMatch != null) {
      final raw = amountMatch.group(1)!.replaceAll(RegExp(r'\s+'), '');
      final value = double.tryParse(raw.replaceAll(',', '.'));
      if (value != null) {
        result['amount'] = value;
      }
    }
    // Валюта.
    final lower = normalized.toLowerCase();
    String currency = 'RUB';
    if (lower.contains('€') ||
        lower.contains('eur') ||
        lower.contains('евро')) {
      currency = 'EUR';
    } else if (lower.contains(r'$') ||
        lower.contains('usd') ||
        lower.contains('доллар')) {
      currency = 'USD';
    } else if (lower.contains('kzt') ||
        lower.contains('тенге') ||
        lower.contains('₸')) {
      currency = 'KZT';
    }
    result['currency'] = currency;
    // Дата.
    final dateMatch = RegExp(r'(\d{1,2})[./](\d{1,2})[./](\d{2,4})')
        .firstMatch(normalized);
    final isoDateMatch = RegExp(r'(\d{4})-(\d{2})-(\d{2})')
        .firstMatch(normalized);
    if (dateMatch != null) {
      final day = dateMatch.group(1)!.padLeft(2, '0');
      final month = dateMatch.group(2)!.padLeft(2, '0');
      var year = dateMatch.group(3)!;
      if (year.length == 2) {
        year = '20$year';
      }
      result['date'] = '$year-$month-$day';
    } else if (isoDateMatch != null) {
      result['date'] = isoDateMatch.group(0)!;
    }
    // Магазин/продавец.
    final merchantRe = RegExp(
      r'(?:магазин|продавец|merchant|store|shop|ооо|ип)\s*[:—\-]?\s*(.+)',
      caseSensitive: false,
    );
    final merchantMatch = merchantRe.firstMatch(normalized);
    if (merchantMatch != null) {
      final raw = merchantMatch.group(1)!.split('\n').first.trim();
      if (raw.isNotEmpty) {
        result['merchant'] = raw.length > 120 ? raw.substring(0, 120) : raw;
      }
    }
    if (!result.containsKey('merchant')) {
      for (final line in normalized.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) {
          continue;
        }
        final lowerLine = trimmed.toLowerCase();
        if (lowerLine.contains('чек') ||
            lowerLine.contains('квитанц') ||
            lowerLine.contains('receipt') ||
            lowerLine.contains('итого') ||
            lowerLine.contains('сумма') ||
            lowerLine.contains('оплате') ||
            lowerLine.contains('дата') ||
            RegExp(r'^[\d\s.,:/\-₽$€]+$').hasMatch(trimmed)) {
          continue;
        }
        result['merchant'] = trimmed.length > 120
            ? trimmed.substring(0, 120)
            : trimmed;
        break;
      }
    }
    return result;
  }

  /// Извлекает сервис и логин (пароль намеренно не сохраняется).
  static Map<String, Object?> extractPasswordFields(String text) {
    final result = <String, Object?>{};
    final serviceMatch = RegExp(
      r'(?:сервис|service|сайт|приложение|app)\s*[:—\-]\s*([^\n]+)',
      caseSensitive: false,
    ).firstMatch(text);
    if (serviceMatch != null) {
      final value = serviceMatch.group(1)!.trim();
      if (value.isNotEmpty) {
        result['service'] = value;
      }
    }
    final loginMatch = RegExp(
      r'(?:логин|login|почта|email|e-mail|username)\s*[:—\-]\s*([^\n]+)',
      caseSensitive: false,
    ).firstMatch(text);
    if (loginMatch != null) {
      final value = loginMatch.group(1)!.trim();
      if (value.isNotEmpty) {
        result['login'] = value;
      }
    }
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (!result.containsKey('service')) {
        result['service'] = trimmed.length > 120
            ? trimmed.substring(0, 120)
            : trimmed;
      }
      break;
    }
    return result;
  }

  /// Анализирует ассет и сохраняет аннотацию в `ai_asset_annotations`.
  Future<DocAnalysisResult> analyzeAsset(
    String assetId, {
    Uint8List? bytes,
    bool useAi = false,
    bool save = true,
  }) async {
    final asset = await (db.select(
      db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).getSingleOrNull();
    if (asset == null) {
      throw StateError('Ассет $assetId не найден в media_assets');
    }
    final classification = await classifyAsset(
      asset,
      bytes: bytes,
      useAi: useAi,
    );
    String? annotationId;
    if (save) {
      annotationId = await saveAnnotation(assetId, classification);
    }
    return DocAnalysisResult(
      assetId: assetId,
      category: classification.category,
      captionRu: classification.captionRu,
      extractedText: classification.extractedText,
      structuredJson: classification.structuredJson,
      annotationId: annotationId,
      providerId: classification.providerId,
    );
  }

  /// Сохраняет/обновляет аннотацию ассета.
  Future<String> saveAnnotation(
    String assetId,
    DocClassification classification,
  ) async {
    final nowMs = _nowMs();
    final existing =
        await (db.select(db.aiAssetAnnotations)
              ..where((t) => t.assetId.equals(assetId))
              ..orderBy([(t) => OrderingTerm.desc(t.updatedAtMs)])
              ..limit(1))
            .getSingleOrNull();
    final id = existing?.id ?? _nextId('ann');
    final companion = AiAssetAnnotationsCompanion(
      id: Value(id),
      assetId: Value(assetId),
      captionRu: Value(classification.captionRu),
      extractedText: Value(classification.extractedText),
      detectedCategory: Value(classification.category.wireName),
      structuredJson: Value(jsonEncode(classification.structuredJson)),
      qualityScore: existing?.qualityScore == null
          ? const Value.absent()
          : Value(existing!.qualityScore),
      providerId: Value(classification.providerId),
      createdAtMs: Value(existing?.createdAtMs ?? nowMs),
      updatedAtMs: Value(nowMs),
    );
    await db.into(db.aiAssetAnnotations).insertOnConflictUpdate(companion);
    return id;
  }
}

/// Кандидат на удаление временного скриншота.
class TemporaryScreenshotCandidate {
  const TemporaryScreenshotCandidate({
    required this.assetId,
    required this.relativePath,
    required this.createdAtMs,
    required this.sizeBytes,
    required this.ageDays,
    required this.category,
  });

  final String assetId;
  final String relativePath;
  final int createdAtMs;
  final int sizeBytes;
  final double ageDays;
  final String category;

  Map<String, Object?> toJson() => <String, Object?>{
    'assetId': assetId,
    'relativePath': relativePath,
    'createdAtMs': createdAtMs,
    'sizeBytes': sizeBytes,
    'ageDays': ageDays,
    'category': category,
  };
}

/// План очистки временных скриншотов SnapVault.
class SnapVaultCleanupPlan {
  const SnapVaultCleanupPlan({
    required this.generatedAtMs,
    required this.maxAge,
    required this.consentGranted,
    required this.items,
  });

  final int generatedAtMs;
  final Duration maxAge;
  final bool consentGranted;
  final List<TemporaryScreenshotCandidate> items;

  bool get executable => consentGranted && items.isNotEmpty;

  int get totalBytes => items.fold<int>(0, (sum, item) => sum + item.sizeBytes);

  List<String> get assetIds =>
      items.map((item) => item.assetId).toList(growable: false);
}

class CleanupExecutionResult {
  const CleanupExecutionResult({
    required this.executed,
    required this.reason,
    this.deletedIds = const <String>[],
    this.failedIds = const <String>[],
    this.skippedIds = const <String>[],
    this.reclaimedBytes = 0,
  });

  final bool executed;
  final String reason;
  final List<String> deletedIds;
  final List<String> failedIds;
  final List<String> skippedIds;
  final int reclaimedBytes;

  bool get hasChanges => deletedIds.isNotEmpty;
}

typedef MediaAssetDeleter = Future<bool> Function(MediaAsset asset);

/// SnapVault: планирование и выполнение автоудаления временных скриншотов
/// старше 30 дней (только при явном согласии, с инъектируемым удалением).
class SnapVaultService {
  SnapVaultService({
    required this.db,
    DateTime Function()? now,
    this.maxItems = 500,
    this.defaultMaxAge = const Duration(days: 30),
  }) : _now = now ?? _defaultNow;

  final AppDatabase db;
  final DateTime Function() _now;
  final int maxItems;
  final Duration defaultMaxAge;

  Future<SnapVaultCleanupPlan> planTemporaryScreenshots({
    bool consentGranted = false,
    Duration? maxAge,
  }) async {
    final retention = maxAge ?? defaultMaxAge;
    final nowMs = _now().millisecondsSinceEpoch;
    final cutoffMs = nowMs - retention.inMilliseconds;
    final assets =
        await (db.select(db.mediaAssets)
              ..where(
                (t) =>
                    t.isTrashed.equals(false) &
                    t.isPinned.equals(false) &
                    t.createdAtMs.isSmallerOrEqualValue(cutoffMs),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)])
              ..limit(maxItems.clamp(1, 5000)))
            .get();
    if (assets.isEmpty) {
      return SnapVaultCleanupPlan(
        generatedAtMs: nowMs,
        maxAge: retention,
        consentGranted: consentGranted,
        items: const <TemporaryScreenshotCandidate>[],
      );
    }
    final annotations = await (db.select(
      db.aiAssetAnnotations,
    )..where((t) => t.assetId.isIn(assets.map((a) => a.id).toList()))).get();
    final annotationByAsset = <String, AiAssetAnnotation>{};
    for (final annotation in annotations) {
      final existing = annotationByAsset[annotation.assetId];
      if (existing == null || annotation.updatedAtMs >= existing.updatedAtMs) {
        annotationByAsset[annotation.assetId] = annotation;
      }
    }
    final items = <TemporaryScreenshotCandidate>[];
    for (final asset in assets) {
      final annotation = annotationByAsset[asset.id];
      final metadata = _decodeMetadata(asset.metadataJson);
      final lowerPath = asset.relativePath.toLowerCase();
      final category = annotation?.detectedCategory?.toLowerCase() ?? '';
      final isScreenshot =
          category == 'screenshot' ||
          lowerPath.contains('screenshot') ||
          lowerPath.contains('скриншот') ||
          lowerPath.contains('screen_shot') ||
          metadata['isScreenshot'] == true ||
          metadata['temporary'] == true ||
          metadata['temp'] == true ||
          lowerPath.contains('/tmp/') ||
          lowerPath.contains('/temp/');
      if (!isScreenshot) {
        continue;
      }
      final ageMs = math.max(0, nowMs - asset.createdAtMs);
      items.add(
        TemporaryScreenshotCandidate(
          assetId: asset.id,
          relativePath: asset.relativePath,
          createdAtMs: asset.createdAtMs,
          sizeBytes: asset.sizeBytes,
          ageDays: ageMs / Duration.millisecondsPerDay,
          category: category.isEmpty ? 'screenshot' : category,
        ),
      );
    }
    return SnapVaultCleanupPlan(
      generatedAtMs: nowMs,
      maxAge: retention,
      consentGranted: consentGranted,
      items: List<TemporaryScreenshotCandidate>.unmodifiable(items),
    );
  }

  Future<CleanupExecutionResult> executePlan(
    SnapVaultCleanupPlan plan, {
    required bool consentGranted,
    required MediaAssetDeleter deleteFile,
    bool markTrashed = true,
  }) async {
    if (!consentGranted || !plan.consentGranted) {
      return const CleanupExecutionResult(
        executed: false,
        reason: 'consent_required',
      );
    }
    if (plan.items.isEmpty) {
      return const CleanupExecutionResult(
        executed: false,
        reason: 'empty_plan',
      );
    }
    final deleted = <String>[];
    final failed = <String>[];
    final skipped = <String>[];
    var reclaimed = 0;
    final nowMs = _now().millisecondsSinceEpoch;
    for (final item in plan.items) {
      final asset = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals(item.assetId))).getSingleOrNull();
      if (asset == null || asset.isTrashed || asset.isPinned) {
        skipped.add(item.assetId);
        continue;
      }
      bool ok = false;
      try {
        ok = await deleteFile(asset);
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        failed.add(item.assetId);
        continue;
      }
      deleted.add(item.assetId);
      reclaimed += item.sizeBytes;
      if (markTrashed) {
        await (db.update(
          db.mediaAssets,
        )..where((t) => t.id.equals(asset.id))).write(
          MediaAssetsCompanion(
            isTrashed: const Value(true),
            updatedAtMs: Value(nowMs),
          ),
        );
      }
    }
    return CleanupExecutionResult(
      executed: true,
      reason: 'ok',
      deletedIds: List<String>.unmodifiable(deleted),
      failedIds: List<String>.unmodifiable(failed),
      skippedIds: List<String>.unmodifiable(skipped),
      reclaimedBytes: reclaimed,
    );
  }

  Future<CleanupExecutionResult> cleanupTemporaryScreenshots({
    required bool consentGranted,
    required MediaAssetDeleter deleteFile,
    Duration? maxAge,
    bool markTrashed = true,
  }) async {
    final plan = await planTemporaryScreenshots(
      consentGranted: consentGranted,
      maxAge: maxAge,
    );
    return executePlan(
      plan,
      consentGranted: consentGranted,
      deleteFile: deleteFile,
      markTrashed: markTrashed,
    );
  }
}

// ---------------------------------------------------------------------------
// AutoCuratorService — «Умная очистка»
// ---------------------------------------------------------------------------

/// Метрики качества изображения (яркость, резкость, dHash).
class ImageQualityMetrics {
  const ImageQualityMetrics({
    required this.width,
    required this.height,
    required this.brightness,
    required this.sharpness,
    required this.perceptualHash,
  });

  final int width;
  final int height;
  final double brightness;
  final double sharpness;
  final String perceptualHash;

  bool isDark({double threshold = 40}) => brightness < threshold;

  bool isBlurry({double threshold = 80}) => sharpness < threshold;
}

/// Анализатор качества: Laplacian variance и dHash (64 бита).
class ImageQualityAnalyzer {
  ImageQualityAnalyzer._();

  static ImageQualityMetrics? analyze(Uint8List bytes) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return null;
      }
      final image = img.bakeOrientation(decoded);
      // dHash 9x8 -> 8x8 = 64 бита.
      final small = img.copyResize(
        image,
        width: 9,
        height: 8,
        interpolation: img.Interpolation.average,
      );
      var hash = BigInt.zero;
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          final left = _luminance(small.getPixel(x, y));
          final right = _luminance(small.getPixel(x + 1, y));
          hash = (hash << 1) | BigInt.from(right > left ? 1 : 0);
        }
      }
      final hashHex = hash.toRadixString(16).padLeft(16, '0');
      // Яркость и резкость по уменьшенной копии (до 256px).
      final maxSide = math.max(image.width, image.height);
      final sample = maxSide > 256
          ? img.copyResize(
              image,
              width: (image.width * 256 / maxSide).round().clamp(1, 256),
              height: (image.height * 256 / maxSide).round().clamp(1, 256),
              interpolation: img.Interpolation.average,
            )
          : image;
      final width = sample.width;
      final height = sample.height;
      final gray = Float64List(width * height);
      var sum = 0.0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final value = _luminance(sample.getPixel(x, y));
          gray[y * width + x] = value;
          sum += value;
        }
      }
      final brightness = gray.isEmpty ? 0.0 : sum / gray.length;
      var lapSum = 0.0;
      var lapCount = 0;
      final lapValues = <double>[];
      for (var y = 1; y < height - 1; y++) {
        for (var x = 1; x < width - 1; x++) {
          final center = gray[y * width + x];
          final lap =
              gray[(y - 1) * width + x] +
              gray[(y + 1) * width + x] +
              gray[y * width + (x - 1)] +
              gray[y * width + (x + 1)] -
              4 * center;
          lapValues.add(lap);
          lapSum += lap;
          lapCount++;
        }
      }
      double sharpness = 0;
      if (lapCount > 0) {
        final mean = lapSum / lapCount;
        var variance = 0.0;
        for (final value in lapValues) {
          final diff = value - mean;
          variance += diff * diff;
        }
        sharpness = variance / lapCount;
      }
      return ImageQualityMetrics(
        width: image.width,
        height: image.height,
        brightness: brightness,
        sharpness: sharpness,
        perceptualHash: hashHex,
      );
    } catch (_) {
      return null;
    }
  }

  static double _luminance(img.Pixel pixel) {
    return 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
  }

  /// Расстояние Хэмминга между двумя hex-хешами (0..64).
  static int hammingDistance(String a, String b) {
    final left = _parseHash(a);
    final right = _parseHash(b);
    if (left == null || right == null) {
      return 64;
    }
    var xor = left ^ right;
    var count = 0;
    while (xor != BigInt.zero) {
      count += (xor & BigInt.one).toInt();
      xor = xor >> 1;
    }
    return count;
  }

  static BigInt? _parseHash(String raw) {
    var value = raw.trim().toLowerCase();
    if (value.isEmpty) {
      return null;
    }
    if (value.startsWith('0x')) {
      value = value.substring(2);
    }
    return BigInt.tryParse(value, radix: 16);
  }
}

/// Конфигурация «Умной очистки» (KV `KvKeys.v2SmartCleanupConfig`).
class SmartCleanupConfig {
  const SmartCleanupConfig({
    this.seriesWindow = const Duration(minutes: 10),
    this.perceptualDistance = 8,
    this.seriesDistance = 16,
    this.blurryDarkRetention = const Duration(days: 7),
    this.screenshotRetention = const Duration(days: 30),
    this.seriesRetention = const Duration(days: 30),
    this.blurThreshold = 80,
    this.darkThreshold = 40,
    this.maxAssets = 2000,
    this.maxActions = 500,
    this.includeSeriesExtras = true,
  });

  final Duration seriesWindow;
  final int perceptualDistance;
  final int seriesDistance;
  final Duration blurryDarkRetention;
  final Duration screenshotRetention;
  final Duration seriesRetention;
  final double blurThreshold;
  final double darkThreshold;
  final int maxAssets;
  final int maxActions;
  final bool includeSeriesExtras;

  SmartCleanupConfig copyWith({
    Duration? seriesWindow,
    int? perceptualDistance,
    int? seriesDistance,
    Duration? blurryDarkRetention,
    Duration? screenshotRetention,
    Duration? seriesRetention,
    double? blurThreshold,
    double? darkThreshold,
    int? maxAssets,
    int? maxActions,
    bool? includeSeriesExtras,
  }) {
    return SmartCleanupConfig(
      seriesWindow: seriesWindow ?? this.seriesWindow,
      perceptualDistance: perceptualDistance ?? this.perceptualDistance,
      seriesDistance: seriesDistance ?? this.seriesDistance,
      blurryDarkRetention: blurryDarkRetention ?? this.blurryDarkRetention,
      screenshotRetention: screenshotRetention ?? this.screenshotRetention,
      seriesRetention: seriesRetention ?? this.seriesRetention,
      blurThreshold: blurThreshold ?? this.blurThreshold,
      darkThreshold: darkThreshold ?? this.darkThreshold,
      maxAssets: maxAssets ?? this.maxAssets,
      maxActions: maxActions ?? this.maxActions,
      includeSeriesExtras: includeSeriesExtras ?? this.includeSeriesExtras,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'seriesWindowMinutes': seriesWindow.inMinutes,
    'perceptualDistance': perceptualDistance,
    'seriesDistance': seriesDistance,
    'blurryDarkRetentionDays': blurryDarkRetention.inDays,
    'screenshotRetentionDays': screenshotRetention.inDays,
    'seriesRetentionDays': seriesRetention.inDays,
    'blurThreshold': blurThreshold,
    'darkThreshold': darkThreshold,
    'maxAssets': maxAssets,
    'maxActions': maxActions,
    'includeSeriesExtras': includeSeriesExtras,
  };

  factory SmartCleanupConfig.fromJson(Map<String, Object?> json) {
    const defaults = SmartCleanupConfig();
    return SmartCleanupConfig(
      seriesWindow: Duration(
        minutes: _toInt(json['seriesWindowMinutes'], 10).clamp(1, 1440),
      ),
      perceptualDistance: _toInt(
        json['perceptualDistance'],
        defaults.perceptualDistance,
      ).clamp(0, 64),
      seriesDistance: _toInt(
        json['seriesDistance'],
        defaults.seriesDistance,
      ).clamp(0, 64),
      blurryDarkRetention: Duration(
        days: _toInt(json['blurryDarkRetentionDays'], 7).clamp(0, 3650),
      ),
      screenshotRetention: Duration(
        days: _toInt(json['screenshotRetentionDays'], 30).clamp(0, 3650),
      ),
      seriesRetention: Duration(
        days: _toInt(json['seriesRetentionDays'], 30).clamp(0, 3650),
      ),
      blurThreshold: _toDouble(json['blurThreshold']) ?? defaults.blurThreshold,
      darkThreshold: _toDouble(json['darkThreshold']) ?? defaults.darkThreshold,
      maxAssets: _toInt(json['maxAssets'], defaults.maxAssets).clamp(1, 10000),
      maxActions: _toInt(
        json['maxActions'],
        defaults.maxActions,
      ).clamp(1, 5000),
      includeSeriesExtras: json['includeSeriesExtras'] != false,
    );
  }
}

/// Запись о дубликатах.
class DuplicateGroup {
  const DuplicateGroup({
    required this.id,
    required this.kind,
    required this.assetIds,
    required this.keepAssetId,
    required this.reason,
  });

  final String id;

  /// `exact` (BLAKE3) или `perceptual` (dHash/метаданные).
  final String kind;
  final List<String> assetIds;
  final String keepAssetId;
  final String reason;

  List<String> get duplicateIds =>
      assetIds.where((id) => id != keepAssetId).toList(growable: false);
}

/// Серия похожих кадров с лучшим кадром.
class PhotoSeries {
  const PhotoSeries({
    required this.id,
    required this.assetIds,
    required this.bestAssetId,
    required this.startMs,
    required this.endMs,
    required this.reason,
  });

  final String id;
  final List<String> assetIds;
  final String bestAssetId;
  final int startMs;
  final int endMs;
  final String reason;
}

/// Предложенное действие «Умной очистки».
class CleanupAction {
  const CleanupAction({
    required this.assetId,
    required this.relativePath,
    required this.reason,
    required this.sizeBytes,
    required this.createdAtMs,
    required this.deleteAfterMs,
    required this.eligibleNow,
    this.keepAssetId,
    this.category,
  });

  final String assetId;
  final String relativePath;
  final String reason;
  final int sizeBytes;
  final int createdAtMs;
  final int deleteAfterMs;
  final bool eligibleNow;
  final String? keepAssetId;
  final String? category;

  Map<String, Object?> toJson() => <String, Object?>{
    'assetId': assetId,
    'relativePath': relativePath,
    'reason': reason,
    'sizeBytes': sizeBytes,
    'createdAtMs': createdAtMs,
    'deleteAfterMs': deleteAfterMs,
    'eligibleNow': eligibleNow,
    'keepAssetId': keepAssetId,
    'category': category,
  };
}

/// Отчёт-план «Умной очистки». Ничего не удаляет автоматически.
class SmartCleanupPlan {
  const SmartCleanupPlan({
    required this.generatedAtMs,
    required this.config,
    required this.duplicateGroups,
    required this.photoSeries,
    required this.actions,
    required this.scannedAssets,
    required this.truncated,
  });

  final int generatedAtMs;
  final SmartCleanupConfig config;
  final List<DuplicateGroup> duplicateGroups;
  final List<PhotoSeries> photoSeries;
  final List<CleanupAction> actions;
  final int scannedAssets;
  final bool truncated;

  bool get requiresConfirmation => true;

  List<CleanupAction> get eligibleActions =>
      actions.where((action) => action.eligibleNow).toList(growable: false);

  int get totalCandidates => actions.length;

  int get totalBytesReclaimable =>
      actions.fold<int>(0, (sum, action) => sum + action.sizeBytes);

  int get eligibleBytesReclaimable =>
      eligibleActions.fold<int>(0, (sum, action) => sum + action.sizeBytes);

  Map<String, Object?> toJson() => <String, Object?>{
    'generatedAtMs': generatedAtMs,
    'config': config.toJson(),
    'scannedAssets': scannedAssets,
    'truncated': truncated,
    'requiresConfirmation': true,
    'duplicateGroups': <Map<String, Object?>>[
      for (final group in duplicateGroups)
        <String, Object?>{
          'id': group.id,
          'kind': group.kind,
          'assetIds': group.assetIds,
          'keepAssetId': group.keepAssetId,
          'reason': group.reason,
        },
    ],
    'photoSeries': <Map<String, Object?>>[
      for (final series in photoSeries)
        <String, Object?>{
          'id': series.id,
          'assetIds': series.assetIds,
          'bestAssetId': series.bestAssetId,
          'startMs': series.startMs,
          'endMs': series.endMs,
          'reason': series.reason,
        },
    ],
    'actions': <Map<String, Object?>>[
      for (final action in actions) action.toJson(),
    ],
    'totalCandidates': totalCandidates,
    'totalBytesReclaimable': totalBytesReclaimable,
    'eligibleBytesReclaimable': eligibleBytesReclaimable,
  };
}

/// Авто-куратор галереи: дубли, серии, лучший кадр, размытые/тёмные и
/// скриншоты с таймерами.
class AutoCuratorService {
  AutoCuratorService({required this.db, DateTime Function()? now})
    : _now = now ?? _defaultNow;

  final AppDatabase db;
  final DateTime Function() _now;
  int _counter = 0;

  int _nowMs() => _now().millisecondsSinceEpoch;

  Future<SmartCleanupConfig> loadConfig() async {
    final raw = await db.getKv(KvKeys.v2SmartCleanupConfig);
    if (raw == null || raw.trim().isEmpty) {
      return const SmartCleanupConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return SmartCleanupConfig.fromJson(
          decoded.map((key, value) => MapEntry(key.toString(), value)),
        );
      }
    } catch (_) {
      // Повреждённый JSON — безопасные значения по умолчанию.
    }
    return const SmartCleanupConfig();
  }

  Future<void> saveConfig(SmartCleanupConfig config) async {
    await db.setKv(KvKeys.v2SmartCleanupConfig, jsonEncode(config.toJson()));
  }

  Future<SmartCleanupPlan> buildPlan({
    SmartCleanupConfig? config,
    String? rootDirectory,
    bool computeHashesFromFiles = true,
  }) async {
    final resolvedConfig = config ?? await loadConfig();
    final nowMs = _nowMs();
    final assets =
        await (db.select(db.mediaAssets)
              ..where((t) => t.isTrashed.equals(false))
              ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)])
              ..limit(resolvedConfig.maxAssets.clamp(1, 10000)))
            .get();
    final ids = assets.map((asset) => asset.id).toList(growable: false);
    final annotations = ids.isEmpty
        ? const <AiAssetAnnotation>[]
        : await (db.select(
            db.aiAssetAnnotations,
          )..where((t) => t.assetId.isIn(ids))).get();
    final annotationByAsset = <String, AiAssetAnnotation>{};
    for (final annotation in annotations) {
      final existing = annotationByAsset[annotation.assetId];
      if (existing == null || annotation.updatedAtMs >= existing.updatedAtMs) {
        annotationByAsset[annotation.assetId] = annotation;
      }
    }
    final faces = ids.isEmpty
        ? const <FaceDetection>[]
        : await (db.select(
            db.faceDetections,
          )..where((t) => t.assetId.isIn(ids))).get();
    final facesByAsset = <String, List<FaceDetection>>{};
    for (final face in faces) {
      facesByAsset.putIfAbsent(face.assetId, () => <FaceDetection>[]).add(face);
    }
    final metaByAsset = <String, Map<String, Object?>>{};
    final hashByAsset = <String, String>{};
    for (final asset in assets) {
      final metadata = _decodeMetadata(asset.metadataJson);
      metaByAsset[asset.id] = metadata;
      final hash = _extractHash(metadata);
      if (hash != null) {
        hashByAsset[asset.id] = hash;
      } else if (computeHashesFromFiles &&
          rootDirectory != null &&
          asset.mimeType.toLowerCase().startsWith('image/') &&
          asset.sizeBytes > 0 &&
          asset.sizeBytes <= 16 * 1024 * 1024) {
        final resolved = _resolveSafeAssetPath(
          rootDirectory,
          asset.relativePath,
        );
        if (resolved != null) {
          try {
            final file = File(resolved);
            if (await file.exists()) {
              final bytes = await file.readAsBytes();
              final hashValue = _dHashOnly(bytes);
              if (hashValue != null) {
                hashByAsset[asset.id] = hashValue;
              }
            }
          } catch (_) {
            // Нечитаемый файл — пропускаем вычисление хеша.
          }
        }
      }
    }
    final scores = <String, double>{
      for (final asset in assets)
        asset.id: _scoreAsset(
          asset,
          annotationByAsset[asset.id],
          facesByAsset[asset.id] ?? const <FaceDetection>[],
          metaByAsset[asset.id] ?? const <String, Object?>{},
        ),
    };

    final duplicateGroups = <DuplicateGroup>[];
    final actions = <CleanupAction>[];
    final actionsByAsset = <String, CleanupAction>{};
    var truncated = false;

    bool addAction(CleanupAction action) {
      if (actionsByAsset.containsKey(action.assetId)) {
        return true;
      }
      if (actions.length >= resolvedConfig.maxActions) {
        truncated = true;
        return false;
      }
      actionsByAsset[action.assetId] = action;
      actions.add(action);
      return true;
    }

    // Точные дубли по BLAKE3.
    final byBlake3 = <String, List<MediaAsset>>{};
    for (final asset in assets) {
      byBlake3.putIfAbsent(asset.blake3, () => <MediaAsset>[]).add(asset);
    }
    for (final entry in byBlake3.entries) {
      if (entry.value.length < 2) {
        continue;
      }
      final groupAssets = entry.value;
      final keeper = _pickBest(groupAssets, scores);
      final group = DuplicateGroup(
        id: 'dup_exact_${_counter++}',
        kind: 'exact',
        assetIds: groupAssets.map((a) => a.id).toList(growable: false),
        keepAssetId: keeper.id,
        reason: 'Одинаковый BLAKE3',
      );
      duplicateGroups.add(group);
      for (final asset in groupAssets) {
        if (asset.id == keeper.id || asset.isPinned) {
          continue;
        }
        addAction(
          CleanupAction(
            assetId: asset.id,
            relativePath: asset.relativePath,
            reason: 'duplicate_exact',
            sizeBytes: asset.sizeBytes,
            createdAtMs: asset.createdAtMs,
            deleteAfterMs: nowMs,
            eligibleNow: true,
            keepAssetId: keeper.id,
            category: annotationByAsset[asset.id]?.detectedCategory,
          ),
        );
      }
    }

    // Перцептивные дубли (dHash / метаданные).
    final perceptualAssets = assets
        .where((asset) => hashByAsset.containsKey(asset.id))
        .toList();
    final clusters = <List<MediaAsset>>[];
    for (final asset in perceptualAssets) {
      final hash = hashByAsset[asset.id]!;
      List<MediaAsset>? match;
      for (final cluster in clusters) {
        final representative = cluster.first;
        final repHash = hashByAsset[representative.id]!;
        if (ImageQualityAnalyzer.hammingDistance(hash, repHash) <=
            resolvedConfig.perceptualDistance) {
          match = cluster;
          break;
        }
      }
      if (match != null) {
        match.add(asset);
      } else {
        clusters.add(<MediaAsset>[asset]);
      }
    }
    for (final cluster in clusters) {
      if (cluster.length < 2) {
        continue;
      }
      // Не дублируем группу, уже покрытую точным BLAKE3.
      final blake3Set = cluster.map((a) => a.blake3).toSet();
      if (blake3Set.length == 1) {
        continue;
      }
      final keeper = _pickBest(cluster, scores);
      final group = DuplicateGroup(
        id: 'dup_perc_${_counter++}',
        kind: 'perceptual',
        assetIds: cluster.map((a) => a.id).toList(growable: false),
        keepAssetId: keeper.id,
        reason: 'Похожий перцептивный хеш',
      );
      duplicateGroups.add(group);
      for (final asset in cluster) {
        if (asset.id == keeper.id || asset.isPinned) {
          continue;
        }
        addAction(
          CleanupAction(
            assetId: asset.id,
            relativePath: asset.relativePath,
            reason: 'duplicate_perceptual',
            sizeBytes: asset.sizeBytes,
            createdAtMs: asset.createdAtMs,
            deleteAfterMs: nowMs,
            eligibleNow: true,
            keepAssetId: keeper.id,
            category: annotationByAsset[asset.id]?.detectedCategory,
          ),
        );
      }
    }

    // Серии: окно по времени + похожесть.
    final imageAssets =
        assets
            .where(
              (asset) =>
                  asset.mimeType.toLowerCase().startsWith('image/') &&
                  annotationByAsset[asset.id]?.detectedCategory != 'screenshot',
            )
            .toList()
          ..sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    final seriesList = <PhotoSeries>[];
    var currentSeries = <MediaAsset>[];
    void closeSeries() {
      if (currentSeries.length < 2) {
        currentSeries = <MediaAsset>[];
        return;
      }
      final keeper = _pickBest(currentSeries, scores);
      final series = PhotoSeries(
        id: 'series_${_counter++}',
        assetIds: currentSeries.map((a) => a.id).toList(growable: false),
        bestAssetId: keeper.id,
        startMs: currentSeries.first.createdAtMs,
        endMs: currentSeries.last.createdAtMs,
        reason:
            'Серия кадров в окне ${resolvedConfig.seriesWindow.inMinutes} мин',
      );
      seriesList.add(series);
      if (resolvedConfig.includeSeriesExtras) {
        for (final asset in currentSeries) {
          if (asset.id == keeper.id || asset.isPinned) {
            continue;
          }
          final deleteAfter =
              asset.createdAtMs + resolvedConfig.seriesRetention.inMilliseconds;
          if (!addAction(
            CleanupAction(
              assetId: asset.id,
              relativePath: asset.relativePath,
              reason: 'series_extra',
              sizeBytes: asset.sizeBytes,
              createdAtMs: asset.createdAtMs,
              deleteAfterMs: deleteAfter,
              eligibleNow: nowMs >= deleteAfter,
              keepAssetId: keeper.id,
              category: annotationByAsset[asset.id]?.detectedCategory,
            ),
          )) {
            break;
          }
        }
      }
      currentSeries = <MediaAsset>[];
    }

    bool similarAssets(MediaAsset a, MediaAsset b) {
      final leftHash = hashByAsset[a.id];
      final rightHash = hashByAsset[b.id];
      if (leftHash != null && rightHash != null) {
        return ImageQualityAnalyzer.hammingDistance(leftHash, rightHash) <=
            resolvedConfig.seriesDistance;
      }
      final leftMeta = metaByAsset[a.id] ?? const <String, Object?>{};
      final rightMeta = metaByAsset[b.id] ?? const <String, Object?>{};
      final lw = _toInt(leftMeta['width']);
      final rw = _toInt(rightMeta['width']);
      final lh = _toInt(leftMeta['height']);
      final rh = _toInt(rightMeta['height']);
      if (lw > 0 && rw > 0 && lh > 0 && rh > 0) {
        return (lw - rw).abs() <= 8 && (lh - rh).abs() <= 8;
      }
      // Нет хешей/размеров — считаем похожими, если кадры рядом по времени.
      return true;
    }

    for (final asset in imageAssets) {
      if (currentSeries.isEmpty) {
        currentSeries = <MediaAsset>[asset];
        continue;
      }
      final first = currentSeries.first;
      final last = currentSeries.last;
      final withinWindow =
          asset.createdAtMs - first.createdAtMs <=
          resolvedConfig.seriesWindow.inMilliseconds;
      if (withinWindow &&
          asset.createdAtMs - last.createdAtMs >= 0 &&
          similarAssets(last, asset)) {
        currentSeries.add(asset);
      } else {
        closeSeries();
        currentSeries = <MediaAsset>[asset];
      }
    }
    closeSeries();

    // Размытые/тёмные с таймером.
    for (final asset in assets) {
      final metadata = metaByAsset[asset.id] ?? const <String, Object?>{};
      final flags = _qualityFlags(
        metadata,
        annotationByAsset[asset.id],
        resolvedConfig,
      );
      if (!flags.isBlurry && !flags.isDark) {
        continue;
      }
      final reasons = <String>[
        if (flags.isBlurry) 'blurry',
        if (flags.isDark) 'dark',
      ];
      final deleteAfter =
          asset.createdAtMs + resolvedConfig.blurryDarkRetention.inMilliseconds;
      if (asset.isPinned) {
        continue;
      }
      addAction(
        CleanupAction(
          assetId: asset.id,
          relativePath: asset.relativePath,
          reason: reasons.join('_'),
          sizeBytes: asset.sizeBytes,
          createdAtMs: asset.createdAtMs,
          deleteAfterMs: deleteAfter,
          eligibleNow: nowMs >= deleteAfter,
          category: annotationByAsset[asset.id]?.detectedCategory,
        ),
      );
    }

    // Скриншоты с таймером (30 дней по умолчанию).
    for (final asset in assets) {
      if (asset.isPinned) {
        continue;
      }
      final annotation = annotationByAsset[asset.id];
      final metadata = metaByAsset[asset.id] ?? const <String, Object?>{};
      final lowerPath = asset.relativePath.toLowerCase();
      final isScreenshot =
          annotation?.detectedCategory == 'screenshot' ||
          lowerPath.contains('screenshot') ||
          lowerPath.contains('скриншот') ||
          lowerPath.contains('screen_shot') ||
          metadata['isScreenshot'] == true;
      if (!isScreenshot) {
        continue;
      }
      final deleteAfter =
          asset.createdAtMs + resolvedConfig.screenshotRetention.inMilliseconds;
      addAction(
        CleanupAction(
          assetId: asset.id,
          relativePath: asset.relativePath,
          reason: 'screenshot_timer',
          sizeBytes: asset.sizeBytes,
          createdAtMs: asset.createdAtMs,
          deleteAfterMs: deleteAfter,
          eligibleNow: nowMs >= deleteAfter,
          category: 'screenshot',
        ),
      );
    }

    return SmartCleanupPlan(
      generatedAtMs: nowMs,
      config: resolvedConfig,
      duplicateGroups: List<DuplicateGroup>.unmodifiable(duplicateGroups),
      photoSeries: List<PhotoSeries>.unmodifiable(seriesList),
      actions: List<CleanupAction>.unmodifiable(actions),
      scannedAssets: assets.length,
      truncated: truncated,
    );
  }

  /// Выполняет план только при явном подтверждении; удаление инъектируется.
  Future<CleanupExecutionResult> executePlan(
    SmartCleanupPlan plan, {
    required bool confirm,
    required MediaAssetDeleter deleteFile,
    bool onlyEligible = true,
    bool markTrashed = true,
  }) async {
    if (!confirm) {
      return const CleanupExecutionResult(
        executed: false,
        reason: 'confirmation_required',
      );
    }
    final selected = onlyEligible
        ? plan.actions.where((action) => action.eligibleNow).toList()
        : plan.actions.toList();
    if (selected.isEmpty) {
      return const CleanupExecutionResult(
        executed: false,
        reason: 'no_eligible_actions',
      );
    }
    final deleted = <String>[];
    final failed = <String>[];
    final skipped = <String>[];
    var reclaimed = 0;
    final nowMs = _nowMs();
    for (final action in selected) {
      final asset = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals(action.assetId))).getSingleOrNull();
      if (asset == null || asset.isTrashed || asset.isPinned) {
        skipped.add(action.assetId);
        continue;
      }
      bool ok = false;
      try {
        ok = await deleteFile(asset);
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        failed.add(action.assetId);
        continue;
      }
      deleted.add(action.assetId);
      reclaimed += action.sizeBytes;
      if (markTrashed) {
        await (db.update(
          db.mediaAssets,
        )..where((t) => t.id.equals(asset.id))).write(
          MediaAssetsCompanion(
            isTrashed: const Value(true),
            updatedAtMs: Value(nowMs),
          ),
        );
      }
    }
    return CleanupExecutionResult(
      executed: true,
      reason: 'ok',
      deletedIds: List<String>.unmodifiable(deleted),
      failedIds: List<String>.unmodifiable(failed),
      skippedIds: List<String>.unmodifiable(skipped),
      reclaimedBytes: reclaimed,
    );
  }

  MediaAsset _pickBest(List<MediaAsset> assets, Map<String, double> scores) {
    final sorted = assets.toList()
      ..sort((a, b) {
        if (a.isPinned != b.isPinned) {
          return a.isPinned ? -1 : 1;
        }
        final byScore = (scores[b.id] ?? 0).compareTo(scores[a.id] ?? 0);
        if (byScore != 0) {
          return byScore;
        }
        return b.createdAtMs.compareTo(a.createdAtMs);
      });
    return sorted.first;
  }

  double _scoreAsset(
    MediaAsset asset,
    AiAssetAnnotation? annotation,
    List<FaceDetection> faces,
    Map<String, Object?> metadata,
  ) {
    var score =
        annotation?.qualityScore ??
        _toDouble(metadata['qualityScore']) ??
        _toDouble(metadata['quality_score']) ??
        0.5;
    final sharpness =
        _toDouble(metadata['sharpness']) ??
        _toDouble(metadata['laplacianVariance']);
    if (sharpness != null) {
      score += (sharpness.clamp(0, 500) / 500) * 0.2;
    }
    final eyesOpenMeta = metadata['eyesOpen'];
    final hasOpenEyes =
        eyesOpenMeta == true || faces.any((face) => face.eyesOpen == true);
    final hasClosedEyes =
        eyesOpenMeta == false || faces.any((face) => face.eyesOpen == false);
    if (hasOpenEyes) {
      score += 0.15;
    }
    if (hasClosedEyes) {
      score -= 0.15;
    }
    if (metadata['blurred'] == true || metadata['isBlurry'] == true) {
      score -= 0.4;
    }
    if (metadata['dark'] == true || metadata['isDark'] == true) {
      score -= 0.3;
    }
    if (asset.isPinned) {
      score += 1.0;
    }
    return score;
  }

  ({bool isBlurry, bool isDark}) _qualityFlags(
    Map<String, Object?> metadata,
    AiAssetAnnotation? annotation,
    SmartCleanupConfig config,
  ) {
    final annotationStructured = _decodeJsonMap(annotation?.structuredJson);
    final blurred =
        metadata['blurred'] == true ||
        metadata['isBlurry'] == true ||
        metadata['is_blurry'] == true ||
        annotationStructured['blurred'] == true ||
        annotationStructured['isBlurry'] == true;
    final dark =
        metadata['dark'] == true ||
        metadata['isDark'] == true ||
        metadata['is_dark'] == true ||
        annotationStructured['dark'] == true ||
        annotationStructured['isDark'] == true;
    final sharpness =
        _toDouble(metadata['sharpness']) ??
        _toDouble(metadata['laplacianVariance']) ??
        _toDouble(annotationStructured['sharpness']);
    final brightness =
        _toDouble(metadata['brightness']) ??
        _toDouble(metadata['avgBrightness']) ??
        _toDouble(annotationStructured['brightness']);
    return (
      isBlurry:
          blurred || (sharpness != null && sharpness < config.blurThreshold),
      isDark: dark || (brightness != null && brightness < config.darkThreshold),
    );
  }

  static String? _extractHash(Map<String, Object?> metadata) {
    final raw =
        metadata['perceptualHash'] ??
        metadata['phash'] ??
        metadata['dHash'] ??
        metadata['dhash'];
    if (raw == null) {
      return null;
    }
    if (raw is int) {
      return raw.toRadixString(16).padLeft(16, '0');
    }
    final value = raw.toString().trim();
    return value.isEmpty ? null : value;
  }

  static String? _dHashOnly(Uint8List bytes) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return null;
      }
      final image = img.bakeOrientation(decoded);
      final small = img.copyResize(
        image,
        width: 9,
        height: 8,
        interpolation: img.Interpolation.average,
      );
      var hash = BigInt.zero;
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          final left = img.getLuminance(small.getPixel(x, y));
          final right = img.getLuminance(small.getPixel(x + 1, y));
          hash = (hash << 1) | BigInt.from(right > left ? 1 : 0);
        }
      }
      return hash.toRadixString(16).padLeft(16, '0');
    } catch (_) {
      return null;
    }
  }
}

// ---------------------------------------------------------------------------
// VideoAnalysisService
// ---------------------------------------------------------------------------

class VideoFrame {
  const VideoFrame({
    required this.timestampMs,
    required this.bytes,
    this.mimeType = 'image/jpeg',
  });

  final int timestampMs;
  final Uint8List bytes;
  final String mimeType;
}

/// Контракт извлечения I-кадров/ключевых кадров видео.
abstract class VideoFrameExtractor {
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  });
}

/// Ошибка анализа видео.
class VideoAnalysisException implements Exception {
  const VideoAnalysisException(this.code, this.message, {this.cause});

  final String code;
  final String message;
  final Object? cause;

  @override
  String toString() => 'VideoAnalysisException($code): $message';
}

/// Извлечение ключевых кадров через ffmpeg CLI (внешний бинарник).
class FfmpegVideoFrameExtractor implements VideoFrameExtractor {
  FfmpegVideoFrameExtractor({
    this.ffmpegPath = 'ffmpeg',
    this.processRunner,
    this.frameScale = 512,
  });

  final String ffmpegPath;
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
    String? workingDirectory,
  )?
  processRunner;
  final int frameScale;

  @override
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  }) async {
    final frames = maxFrames.clamp(1, 16);
    final tempDir = await Directory.systemTemp.createTemp('lansync_video_');
    try {
      final pattern = p.join(tempDir.path, 'frame_%03d.jpg');
      final args = <String>[
        '-hide_banner',
        '-loglevel',
        'error',
        '-skip_frame',
        'nokey',
        '-i',
        filePath,
        if (maxDuration != null) ...<String>['-t', '${maxDuration.inSeconds}'],
        '-vsync',
        '0',
        '-vf',
        "scale='min($frameScale,iw)':-2",
        '-frames:v',
        '$frames',
        '-q:v',
        '4',
        pattern,
      ];
      ProcessResult result;
      if (processRunner != null) {
        result = await processRunner!(ffmpegPath, args, tempDir.path);
      } else {
        result = await Process.run(ffmpegPath, args);
      }
      if (result.exitCode != 0) {
        throw VideoAnalysisException(
          'ffmpeg_failed',
          'ffmpeg завершился с кодом ${result.exitCode}',
        );
      }
      final files = await tempDir
          .list()
          .where((entity) => entity is File && entity.path.endsWith('.jpg'))
          .cast<File>()
          .toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      final framesList = <VideoFrame>[];
      var index = 0;
      for (final file in files) {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) {
          continue;
        }
        framesList.add(
          VideoFrame(
            timestampMs: index * 1000,
            bytes: bytes,
            mimeType: 'image/jpeg',
          ),
        );
        index++;
      }
      return framesList;
    } on VideoAnalysisException {
      rethrow;
    } on ProcessException catch (error) {
      throw VideoAnalysisException(
        'ffmpeg_not_available',
        redactForLogText('ffmpeg недоступен: ${error.message}'),
      );
    } catch (error) {
      throw VideoAnalysisException(
        'frame_extraction_failed',
        redactForLogText('$error', maxLength: 200),
      );
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {
        // Игнорируем ошибку очистки временного каталога.
      }
    }
  }
}

class VideoAnalysisResult {
  const VideoAnalysisResult({
    required this.assetId,
    required this.summary,
    required this.providerId,
    required this.modelId,
    required this.framesUsed,
    required this.timestampsMs,
    required this.latencyMs,
    this.annotationId,
    this.promptTokens,
    this.completionTokens,
    this.providerLabel = '',
  });

  final String assetId;
  final String summary;
  final String providerId;
  final String modelId;
  final int framesUsed;
  final List<int> timestampsMs;
  final int latencyMs;
  final String? annotationId;
  final int? promptTokens;
  final int? completionTokens;
  final String providerLabel;
}

/// Анализ видео: извлечение ключевых кадров → VLM-саммари → аннотация.
class VideoAnalysisService {
  VideoAnalysisService({
    required this.db,
    required this.router,
    required this.frameExtractor,
    DateTime Function()? now,
    this.maxFileSizeBytes = 2 * 1024 * 1024 * 1024,
    this.maxDuration = const Duration(hours: 2),
    this.maxFrames = 6,
    this.maxFrameBytes = 10 * 1024 * 1024,
  }) : _now = now ?? _defaultNow;

  final AppDatabase db;
  final AiRouterEngine router;
  final VideoFrameExtractor frameExtractor;
  final DateTime Function() _now;
  final int maxFileSizeBytes;
  final Duration maxDuration;
  final int maxFrames;
  final int maxFrameBytes;
  int _counter = 0;

  int _nowMs() => _now().millisecondsSinceEpoch;

  Future<VideoAnalysisResult> analyzeAsset(
    String assetId, {
    String? filePath,
    String? rootDirectory,
    AiPrivacyLevel? privacyLevel,
    bool explicitUserAction = false,
    bool saveAnnotation = true,
    int? maxFramesOverride,
    AiCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final asset = await (db.select(
      db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).getSingleOrNull();
    if (asset == null) {
      throw VideoAnalysisException('asset_not_found', 'Видео-ассет не найден');
    }
    if (asset.sizeBytes > maxFileSizeBytes) {
      throw VideoAnalysisException(
        'file_too_large',
        'Размер видео превышает лимит ${maxFileSizeBytes ~/ (1024 * 1024)} МБ',
      );
    }
    final metadata = _decodeMetadata(asset.metadataJson);
    final durationMs = _extractDurationMs(metadata);
    if (durationMs != null && durationMs > maxDuration.inMilliseconds) {
      throw VideoAnalysisException(
        'duration_limit_exceeded',
        'Длительность видео превышает лимит ${maxDuration.inMinutes} мин',
      );
    }
    var resolvedPath = filePath?.trim() ?? '';
    if (resolvedPath.isEmpty) {
      resolvedPath =
          _resolveSafeAssetPath(rootDirectory, asset.relativePath) ?? '';
    }
    if (resolvedPath.isEmpty) {
      throw const VideoAnalysisException(
        'file_not_found',
        'Путь к видеофайлу не указан или небезопасен',
      );
    }
    final file = File(resolvedPath);
    if (!await file.exists()) {
      throw const VideoAnalysisException(
        'file_not_found',
        'Видеофайл не найден',
      );
    }
    final fileLength = await file.length();
    if (fileLength > maxFileSizeBytes) {
      throw VideoAnalysisException(
        'file_too_large',
        'Размер видеофайла превышает лимит',
      );
    }
    final limitFrames = (maxFramesOverride ?? maxFrames).clamp(1, 16);
    List<VideoFrame> frames;
    try {
      frames = await frameExtractor.extractKeyFrames(
        resolvedPath,
        maxFrames: limitFrames,
        maxDuration: maxDuration,
      );
    } on VideoAnalysisException {
      rethrow;
    } catch (error) {
      throw VideoAnalysisException(
        'frame_extraction_failed',
        redactForLogText('$error', maxLength: 200),
        cause: error,
      );
    }
    token?.throwIfCancelled();
    final usableFrames = frames
        .where(
          (frame) =>
              frame.bytes.isNotEmpty && frame.bytes.length <= maxFrameBytes,
        )
        .take(limitFrames)
        .toList(growable: false);
    if (usableFrames.isEmpty) {
      throw const VideoAnalysisException(
        'no_frames_extracted',
        'Не удалось извлечь ключевые кадры видео',
      );
    }
    final timestamps = usableFrames
        .map((frame) => frame.timestampMs)
        .toList(growable: false);
    final fileName = asset.relativePath.trim().isEmpty
        ? assetId
        : PathSanitizer.fileNameOf(asset.relativePath);
    final prompt = StringBuffer()
      ..writeln('Проанализируй видео «$fileName» по ключевым кадрам.')
      ..writeln('Таймкоды кадров (мс): ${timestamps.join(', ')}')
      ..writeln(
        'Дай краткое саммари на русском: что происходит, ключевые объекты, '
        'сцены и возможные действия. Если кадры неинформативны — скажи об '
        'этом честно.',
      );
    final request = AiRequest(
      prompt: prompt.toString(),
      system:
          'Ты — AI-помощник анализа видео LAN Sync. Отвечай по-русски, '
          'кратко и по делу.',
      images: <PrivacyImageInput>[
        for (final frame in usableFrames)
          PrivacyImageInput(
            bytes: frame.bytes,
            mimeType: frame.mimeType,
            metadata: <String, Object?>{'timestampMs': frame.timestampMs},
            relativePath: asset.relativePath,
            category: 'video',
            fileName: fileName,
          ),
      ],
      modality: AiModality.video,
      maxTokens: 768,
      temperature: 0.2,
      stream: false,
      explicitUserAction: explicitUserAction,
      requiredPrivacyLevel: privacyLevel,
      privacyOverride: asset.privacyOverride,
      rootDirectory: rootDirectory,
      token: token,
    );
    AiResponse response;
    try {
      token?.throwIfCancelled();
      response = await router.generate(request);
    } on AiRequestCancelledException {
      rethrow;
    } catch (error) {
      throw VideoAnalysisException(
        'ai_failed',
        redactForLogText('$error', maxLength: 240),
        cause: error,
      );
    }
    final summary = response.text.trim();
    String? annotationId;
    if (saveAnnotation) {
      annotationId = await _saveVideoAnnotation(
        assetId,
        summary: summary,
        providerId: response.providerId,
        frames: usableFrames,
        durationMs: durationMs,
        modelId: response.modelId,
      );
    }
    return VideoAnalysisResult(
      assetId: assetId,
      summary: summary,
      providerId: response.providerId,
      modelId: response.modelId,
      framesUsed: usableFrames.length,
      timestampsMs: timestamps,
      latencyMs: response.latencyMs,
      annotationId: annotationId,
      promptTokens: response.promptTokens,
      completionTokens: response.completionTokens,
      providerLabel: response.providerLabel,
    );
  }

  static int? _extractDurationMs(Map<String, Object?> metadata) {
    final ms =
        metadata['durationMs'] ??
        metadata['duration_ms'] ??
        metadata['duration'];
    if (ms is num) {
      return ms.toInt();
    }
    final seconds = metadata['durationSeconds'] ?? metadata['duration_seconds'];
    if (seconds is num) {
      return (seconds * 1000).round();
    }
    return null;
  }

  Future<String> _saveVideoAnnotation(
    String assetId, {
    required String summary,
    required String providerId,
    required List<VideoFrame> frames,
    required int? durationMs,
    required String modelId,
  }) async {
    final nowMs = _nowMs();
    final existing =
        await (db.select(db.aiAssetAnnotations)
              ..where((t) => t.assetId.equals(assetId))
              ..orderBy([(t) => OrderingTerm.desc(t.updatedAtMs)])
              ..limit(1))
            .getSingleOrNull();
    final id = existing?.id ?? 'ann_video_${nowMs}_${_counter++}';
    final structured = <String, Object?>{
      'summary': summary,
      'frameCount': frames.length,
      'timestampsMs': frames.map((frame) => frame.timestampMs).toList(),
      'durationMs': durationMs,
      'modelId': modelId,
    };
    await db
        .into(db.aiAssetAnnotations)
        .insertOnConflictUpdate(
          AiAssetAnnotationsCompanion(
            id: Value(id),
            assetId: Value(assetId),
            captionRu: Value(
              summary.length > 2000 ? summary.substring(0, 2000) : summary,
            ),
            extractedText: const Value(''),
            detectedCategory: const Value('video'),
            structuredJson: Value(jsonEncode(structured)),
            qualityScore: existing?.qualityScore == null
                ? const Value.absent()
                : Value(existing!.qualityScore),
            providerId: Value(providerId),
            createdAtMs: Value(existing?.createdAtMs ?? nowMs),
            updatedAtMs: Value(nowMs),
          ),
        );
    return id;
  }
}
