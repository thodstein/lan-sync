/// Векторный индекс медиатеки LAN Sync v2.0 (CLIP/SigLIP, int8) и
/// кластеризация лиц (ArcFace, DBSCAN).
///
/// ## Формат int8-векторов
/// В плане v2.0 упоминаются «int8-эмбеддинги 128/192 байта (512/768-dim)»,
/// однако честное int8-кодирование требует один байт на измерение:
/// 512 измерений → 512 байт, 768 измерений → 768 байт. Размеры 128/192 байта
/// соответствуют 2-битной упаковке (512×2/8 = 128, 768×2/8 = 192), которая не
/// является int8 и несовместима с симметричной квантизацией `scale=maxAbs/127`.
/// Здесь зафиксирована корректная int8-схема: `vector_int8` хранит ровно
/// `dimensions` знаковых байт, а `scale` — шаг квантизации.
///
/// ## sqlite-vec и fallback
/// [SqliteVecSupport] определяет доступность расширения `sqlite-vec`
/// (`SELECT vec_version()`), при необходимости загружает его и создаёт
/// виртуальную таблицу `vec_clip_index`. Если расширение недоступно (типичный
/// случай в тестах и на части сборок), [VectorIndexService] выполняет точный
/// косинусный поиск по BLOB-ам `vec_clip_embeddings` на стороне Dart: это не
/// заглушка, а полноценный O(n) перебор по int8-векторам, дающий те же
/// косинусные оценки. SQLite-vec-путь используется как ускорение, когда он
/// реально доступен; любые ошибки виртуальной таблицы приводят к fallback.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../core/database/app_database.dart';

/// Квантизованный int8-вектор с масштабом.
class QuantizedVector {
  const QuantizedVector({
    required this.dimensions,
    required this.bytes,
    required this.scale,
  });

  /// Число измерений (512 или 768).
  final int dimensions;

  /// Знаковые int8-байты (по одному байту на измерение).
  final Uint8List bytes;

  /// Шаг квантизации (`maxAbs / 127`); 0 для нулевого вектора.
  final double scale;

  /// Декодирует вектор обратно в double.
  List<double> toDoubleVector() =>
      Int8VectorCodec.dequantize(bytes, scale, dimensions: dimensions);
}

/// Ошибка формата/версии при синхронизации векторов.
class VectorSyncException implements Exception {
  const VectorSyncException(this.message);

  final String message;

  @override
  String toString() => 'VectorSyncException: $message';
}

/// Симметричный int8-кодек векторов и операции косинусной близости.
class Int8VectorCodec {
  Int8VectorCodec._();

  /// Поддерживаемые размерности эмбеддингов CLIP/SigLIP.
  static const List<int> supportedDimensions = <int>[512, 768];

  /// Размерность по умолчанию для многоязычной CLIP/SigLIP-модели.
  static const int defaultDimensions = 512;

  /// Проверяет, что размерность поддерживается (512 или 768).
  static bool isSupportedDimensions(int dimensions) =>
      dimensions == 512 || dimensions == 768;

  /// Проверяет размерность и возвращает её же; иначе бросает [ArgumentError].
  static int validateDimensions(int dimensions) {
    if (!isSupportedDimensions(dimensions)) {
      throw ArgumentError.value(
        dimensions,
        'dimensions',
        'Поддерживаются только 512 и 768 измерений',
      );
    }
    return dimensions;
  }

  /// Ожидаемая длина BLOB для [dimensions] (int8: один байт на измерение).
  static int expectedByteLength(int dimensions) {
    validateDimensions(dimensions);
    return dimensions;
  }

  /// L2-нормализация вектора; нулевой вектор возвращается нулевым.
  static List<double> normalize(List<double> vector) {
    if (vector.isEmpty) {
      throw ArgumentError.value(
        vector,
        'vector',
        'Вектор не должен быть пустым',
      );
    }
    _validateFinite(vector);
    var sumSquares = 0.0;
    for (final value in vector) {
      sumSquares += value * value;
    }
    final norm = math.sqrt(sumSquares);
    if (norm <= 1e-12) {
      return List<double>.filled(vector.length, 0.0);
    }
    return <double>[for (final value in vector) value / norm];
  }

  /// Симметричная квантизация double-вектора в int8.
  ///
  /// По умолчанию вектор сначала L2-нормализуется (эмбеддинги CLIP/SigLIP
  /// сравниваются по косинусу). Для нулевого вектора возвращаются нулевые
  /// байты и `scale = 0` без деления на ноль.
  static QuantizedVector quantize(
    List<double> vector, {
    bool normalize = true,
    int? expectedDimensions,
  }) {
    if (vector.isEmpty) {
      throw ArgumentError.value(
        vector,
        'vector',
        'Вектор не должен быть пустым',
      );
    }
    _validateFinite(vector);
    final dimensions = vector.length;
    validateDimensions(dimensions);
    if (expectedDimensions != null && expectedDimensions != dimensions) {
      throw ArgumentError.value(
        expectedDimensions,
        'expectedDimensions',
        'Ожидалось $expectedDimensions измерений, получено $dimensions',
      );
    }
    final source = normalize ? Int8VectorCodec.normalize(vector) : vector;
    var maxAbs = 0.0;
    for (final value in source) {
      final abs = value.abs();
      if (abs > maxAbs) {
        maxAbs = abs;
      }
    }
    if (maxAbs <= 1e-12) {
      return QuantizedVector(
        dimensions: dimensions,
        bytes: Uint8List(dimensions),
        scale: 0.0,
      );
    }
    final scale = maxAbs / 127.0;
    final signed = Int8List(dimensions);
    for (var i = 0; i < dimensions; i++) {
      final quantized = (source[i] / scale).round().clamp(-127, 127);
      signed[i] = quantized;
    }
    final bytes = Uint8List.fromList(
      signed.buffer.asUint8List(signed.offsetInBytes, signed.lengthInBytes),
    );
    return QuantizedVector(dimensions: dimensions, bytes: bytes, scale: scale);
  }

  /// Декодирует int8-байты с масштабом [scale] обратно в double-вектор.
  static List<double> dequantize(
    Uint8List bytes,
    double scale, {
    int? dimensions,
  }) {
    if (!scale.isFinite || scale < 0) {
      throw ArgumentError.value(scale, 'scale', 'scale должен быть >= 0');
    }
    if (dimensions != null) {
      validateDimensions(dimensions);
      if (bytes.length != dimensions) {
        throw ArgumentError.value(
          bytes.length,
          'bytes',
          'Ожидалось $dimensions байт для $dimensions измерений',
        );
      }
    } else if (bytes.isEmpty) {
      throw ArgumentError.value(bytes, 'bytes', 'Пустой BLOB вектора');
    }
    final result = List<double>.filled(bytes.length, 0.0);
    for (var i = 0; i < bytes.length; i++) {
      final raw = bytes[i];
      final signed = raw >= 128 ? raw - 256 : raw;
      result[i] = signed * scale;
    }
    return result;
  }

  /// Косинусная близость двух double-векторов (0 при нулевой норме).
  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.length != b.length) {
      throw ArgumentError(
        'Размеры векторов не совпадают: ${a.length} и ${b.length}',
      );
    }
    if (a.isEmpty) {
      throw ArgumentError('Векторы не должны быть пустыми');
    }
    _validateFinite(a);
    _validateFinite(b);
    var dot = 0.0;
    var normA = 0.0;
    var normB = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    if (normA <= 1e-24 || normB <= 1e-24) {
      return 0.0;
    }
    final value = dot / math.sqrt(normA * normB);
    return value.clamp(-1.0, 1.0).toDouble();
  }

  /// Косинусная близость двух int8-векторов (масштабы сокращаются).
  ///
  /// Возвращает `null`, если длины BLOB не совпадают.
  static double? int8CosineSimilarity(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return null;
    }
    if (a.isEmpty) {
      return null;
    }
    var dot = 0;
    var normA = 0;
    var normB = 0;
    for (var i = 0; i < a.length; i++) {
      final va = a[i] >= 128 ? a[i] - 256 : a[i];
      final vb = b[i] >= 128 ? b[i] - 256 : b[i];
      dot += va * vb;
      normA += va * va;
      normB += vb * vb;
    }
    if (normA == 0 || normB == 0) {
      return 0.0;
    }
    final value = dot / math.sqrt(normA * normB);
    return value.clamp(-1.0, 1.0).toDouble();
  }

  /// Проверяет согласованность сохранённого BLOB/размерности/масштаба.
  static bool isValidStoredVector({
    required int dimensions,
    required Uint8List bytes,
    required double scale,
  }) {
    if (!isSupportedDimensions(dimensions)) {
      return false;
    }
    if (bytes.length != dimensions) {
      return false;
    }
    if (!scale.isFinite || scale < 0) {
      return false;
    }
    if (scale > 1e6) {
      return false;
    }
    return true;
  }

  static void _validateFinite(List<double> values) {
    for (var i = 0; i < values.length; i++) {
      if (!values[i].isFinite) {
        throw ArgumentError.value(
          values[i],
          'vector[$i]',
          'Вектор содержит NaN или бесконечность',
        );
      }
    }
  }
}

/// Доступность и инициализация расширения `sqlite-vec`.
class SqliteVecSupport {
  SqliteVecSupport(
    this._db, {
    this.extensionPath,
    this.extensionLoader,
    this.vectorDimensions = 768,
  }) {
    Int8VectorCodec.validateDimensions(vectorDimensions);
  }

  final AppDatabase _db;

  /// Путь к динамической библиотеке `sqlite-vec` (опционально).
  final String? extensionPath;

  /// Альтернативный загрузчик расширения (например, для тестов/нативных
  /// оболочек); по умолчанию выполняется `SELECT load_extension(?)`.
  final Future<void> Function(String path)? extensionLoader;

  /// Размерность виртуальной таблицы `vec_clip_index` (512 или 768).
  final int vectorDimensions;

  bool _initialized = false;
  bool _extensionAvailable = false;
  bool _virtualTableReady = false;
  String? _vecVersion;

  /// Была ли выполнена инициализация.
  bool get isInitialized => _initialized;

  /// Доступна ли функция `vec_version()` после загрузки расширения.
  bool get isAvailable => _extensionAvailable;

  /// Создана ли виртуальная таблица `vec_clip_index`.
  bool get hasVirtualTable => _virtualTableReady;

  /// Версия `sqlite-vec` (например, `v0.1.6`) или `null`.
  String? get vecVersion => _vecVersion;

  /// Определяет доступность `sqlite-vec`, при необходимости загружает
  /// расширение и создаёт виртуальную таблицу `vec_clip_index`.
  Future<bool> initialize() async {
    if (_initialized) {
      return _virtualTableReady;
    }
    var version = await _queryVecVersion();
    if (version == null) {
      final path = extensionPath?.trim() ?? '';
      if (path.isNotEmpty) {
        try {
          final loader = extensionLoader;
          if (loader != null) {
            await loader(path);
          } else {
            await _db
                .customSelect(
                  'SELECT load_extension(?) AS loaded',
                  variables: <Variable<Object>>[Variable<String>(path)],
                )
                .get();
          }
          version = await _queryVecVersion();
        } catch (_) {
          version = null;
        }
      }
    }
    _vecVersion = version;
    _extensionAvailable = version != null && version.trim().isNotEmpty;
    _virtualTableReady = _extensionAvailable && await _createVirtualTable();
    _initialized = true;
    return _virtualTableReady;
  }

  Future<String?> _queryVecVersion() async {
    try {
      final row = await _db
          .customSelect('SELECT vec_version() AS version')
          .getSingleOrNull();
      final value = row?.data['version'];
      if (value == null) {
        return null;
      }
      final text = '$value'.trim();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _createVirtualTable() async {
    try {
      // vec0 хранит int8-векторы (по байту на измерение) с косинусной метрикой.
      await _db.customStatement(
        'CREATE VIRTUAL TABLE IF NOT EXISTS vec_clip_index USING vec0('
        'asset_id TEXT PRIMARY KEY, model_id TEXT, '
        'embedding int8[$vectorDimensions] distance_metric=cosine)',
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Запись для пакетной индексации вектора.
class VectorRecord {
  const VectorRecord({
    required this.assetId,
    required this.modelId,
    required this.vector,
    this.updatedAtMs,
  });

  final String assetId;
  final String modelId;
  final List<double> vector;
  final int? updatedAtMs;
}

/// Найденный ассет и его косинусная близость к запросу.
class VectorHit {
  const VectorHit({
    required this.assetId,
    required this.score,
    required this.dimensions,
    required this.modelId,
  });

  final String assetId;
  final double score;
  final int dimensions;
  final String modelId;
}

/// Бэкенд, выполнивший поиск.
enum VectorSearchBackend { sqliteVec, exactInt8 }

/// Результат top-k поиска по векторам.
class VectorSearchResult {
  const VectorSearchResult({
    required this.hits,
    required this.scannedCount,
    required this.skippedCorrupted,
    required this.backend,
    required this.corruptedAssetIds,
  });

  final List<VectorHit> hits;
  final int scannedCount;
  final int skippedCorrupted;
  final VectorSearchBackend backend;
  final List<String> corruptedAssetIds;
}

/// Отчёт переиндексации/проверки BLOB-ов.
class VectorReindexReport {
  const VectorReindexReport({
    required this.scanned,
    required this.valid,
    required this.corruptedRemoved,
    required this.mirrored,
  });

  final int scanned;
  final int valid;
  final int corruptedRemoved;
  final int mirrored;
}

/// Запись экспорта int8-вектора для инкрементальной синхронизации.
class VectorSyncEntry {
  const VectorSyncEntry({
    required this.assetId,
    required this.modelId,
    required this.dimensions,
    required this.vectorBase64,
    required this.scale,
    required this.updatedAtMs,
  });

  final String assetId;
  final String modelId;
  final int dimensions;
  final String vectorBase64;
  final double scale;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'assetId': assetId,
    'modelId': modelId,
    'dimensions': dimensions,
    'vectorBase64': vectorBase64,
    'scale': scale,
    'updatedAtMs': updatedAtMs,
  };

  static VectorSyncEntry? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final assetId = raw['assetId'];
    final modelId = raw['modelId'];
    final dimensions = raw['dimensions'];
    final vectorBase64 = raw['vectorBase64'];
    final scale = raw['scale'];
    final updatedAtMs = raw['updatedAtMs'];
    if (assetId is! String ||
        modelId is! String ||
        dimensions is! int ||
        vectorBase64 is! String ||
        scale is! num ||
        updatedAtMs is! int) {
      return null;
    }
    final scaleValue = scale.toDouble();
    if (!scaleValue.isFinite || scaleValue < 0) {
      return null;
    }
    return VectorSyncEntry(
      assetId: assetId,
      modelId: modelId,
      dimensions: dimensions,
      vectorBase64: vectorBase64,
      scale: scaleValue,
      updatedAtMs: updatedAtMs,
    );
  }
}

/// Пакет инкрементальной синхронизации векторов (экспорт/импорт).
class VectorSyncPackage {
  const VectorSyncPackage({
    required this.modelId,
    required this.exportedAtMs,
    required this.vectors,
    this.deletedAssetIds = const <String>[],
    this.schemaVersion = currentSchemaVersion,
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String modelId;
  final int exportedAtMs;
  final List<VectorSyncEntry> vectors;
  final List<String> deletedAssetIds;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'modelId': modelId,
    'exportedAtMs': exportedAtMs,
    'vectors': <Map<String, dynamic>>[
      for (final entry in vectors) entry.toJson(),
    ],
    'deletedAssetIds': deletedAssetIds,
  };

  static VectorSyncPackage fromJson(Map<String, dynamic> json) {
    final schemaVersion = json['schemaVersion'];
    final modelId = json['modelId'];
    final exportedAtMs = json['exportedAtMs'];
    if (schemaVersion is! int || schemaVersion != currentSchemaVersion) {
      throw VectorSyncException(
        'Неподдерживаемая версия пакета векторов: $schemaVersion',
      );
    }
    if (modelId is! String || modelId.trim().isEmpty) {
      throw const VectorSyncException('Не указан modelId пакета');
    }
    if (exportedAtMs is! int || exportedAtMs < 0) {
      throw const VectorSyncException('Некорректное время экспорта');
    }
    final vectorsRaw = json['vectors'];
    if (vectorsRaw is! List) {
      throw const VectorSyncException('Поле vectors должно быть списком');
    }
    final vectors = <VectorSyncEntry>[];
    for (final raw in vectorsRaw) {
      final entry = VectorSyncEntry.fromJson(raw);
      if (entry == null) {
        throw const VectorSyncException('Повреждённая запись вектора в пакете');
      }
      vectors.add(entry);
    }
    final deletedRaw = json['deletedAssetIds'];
    final deleted = <String>[];
    if (deletedRaw is List) {
      for (final raw in deletedRaw) {
        if (raw is String && raw.trim().isNotEmpty) {
          deleted.add(raw.trim());
        }
      }
    } else if (deletedRaw != null) {
      throw const VectorSyncException('deletedAssetIds должен быть списком');
    }
    return VectorSyncPackage(
      schemaVersion: schemaVersion,
      modelId: modelId.trim(),
      exportedAtMs: exportedAtMs,
      vectors: vectors,
      deletedAssetIds: deleted,
    );
  }
}

/// Результат импорта пакета векторов.
class VectorImportResult {
  const VectorImportResult({
    required this.imported,
    required this.deleted,
    required this.skippedCorrupted,
    required this.skippedMissingAssets,
  });

  final int imported;
  final int deleted;
  final int skippedCorrupted;
  final int skippedMissingAssets;
}

/// Сервис хранения, поиска, переиндексации и синхронизации CLIP-векторов.
class VectorIndexService {
  VectorIndexService(
    this._db, {
    SqliteVecSupport? vecSupport,
    DateTime Function()? clock,
  }) : _support = vecSupport ?? SqliteVecSupport(_db),
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final SqliteVecSupport _support;
  final DateTime Function() _clock;
  bool _initialized = false;

  /// Поддержка sqlite-vec (доступность/виртуальная таблица).
  SqliteVecSupport get support => _support;

  /// Инициализирует sqlite-vec (идемпотентно).
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    await _support.initialize();
    _initialized = true;
  }

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  /// Записывает/обновляет вектор одного ассета.
  Future<QuantizedVector> upsertVector({
    required String assetId,
    required String modelId,
    required List<double> vector,
    int? updatedAtMs,
  }) async {
    await _ensureAssetExists(assetId);
    final normalizedModel = modelId.trim();
    if (normalizedModel.isEmpty) {
      throw ArgumentError.value(
        modelId,
        'modelId',
        'modelId не должен быть пустым',
      );
    }
    final quantized = Int8VectorCodec.quantize(vector);
    final timestamp = updatedAtMs ?? _nowMs();
    if (timestamp < 0) {
      throw ArgumentError.value(
        updatedAtMs,
        'updatedAtMs',
        'Время не может быть < 0',
      );
    }
    await _db
        .into(_db.vecClipEmbeddings)
        .insertOnConflictUpdate(
          VecClipEmbeddingsCompanion(
            assetId: Value(assetId),
            dimensions: Value(quantized.dimensions),
            modelId: Value(normalizedModel),
            vectorInt8: Value(quantized.bytes),
            scale: Value(quantized.scale),
            updatedAtMs: Value(timestamp),
          ),
        );
    await _mirrorUpsert(assetId, normalizedModel, quantized);
    return quantized;
  }

  /// Пакетно записывает векторы в одной транзакции Drift.
  Future<int> upsertBatch(List<VectorRecord> records) async {
    if (records.isEmpty) {
      return 0;
    }
    final companions = <VecClipEmbeddingsCompanion>[];
    final mirror = <(String, String, QuantizedVector)>[];
    final now = _nowMs();
    for (final record in records) {
      await _ensureAssetExists(record.assetId);
      final model = record.modelId.trim();
      if (model.isEmpty) {
        throw ArgumentError.value(
          record.modelId,
          'modelId',
          'modelId не должен быть пустым',
        );
      }
      final quantized = Int8VectorCodec.quantize(record.vector);
      final timestamp = record.updatedAtMs ?? now;
      if (timestamp < 0) {
        throw ArgumentError.value(
          record.updatedAtMs,
          'updatedAtMs',
          'Время не может быть < 0',
        );
      }
      companions.add(
        VecClipEmbeddingsCompanion(
          assetId: Value(record.assetId),
          dimensions: Value(quantized.dimensions),
          modelId: Value(model),
          vectorInt8: Value(quantized.bytes),
          scale: Value(quantized.scale),
          updatedAtMs: Value(timestamp),
        ),
      );
      mirror.add((record.assetId, model, quantized));
    }
    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(_db.vecClipEmbeddings, companions);
    });
    await initialize();
    if (_support.hasVirtualTable) {
      for (final item in mirror) {
        await _mirrorUpsert(item.$1, item.$2, item.$3);
      }
    }
    return companions.length;
  }

  /// Удаляет вектор ассета; возвращает `true`, если запись существовала.
  Future<bool> deleteVector(String assetId) async {
    final removed = await (_db.delete(
      _db.vecClipEmbeddings,
    )..where((t) => t.assetId.equals(assetId))).go();
    await _mirrorDelete(assetId);
    return removed > 0;
  }

  /// Удаляет все векторы указанной модели; возвращает число удалённых строк.
  Future<int> deleteByModel(String modelId) async {
    final normalized = modelId.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        modelId,
        'modelId',
        'modelId не должен быть пустым',
      );
    }
    final removed = await (_db.delete(
      _db.vecClipEmbeddings,
    )..where((t) => t.modelId.equals(normalized))).go();
    await initialize();
    if (_support.hasVirtualTable) {
      try {
        await _db.customStatement(
          'DELETE FROM vec_clip_index WHERE model_id = ?',
          <Object?>[normalized],
        );
      } catch (_) {
        // Виртуальная таблица недоступна — данные удалены из основной БД.
      }
    }
    return removed;
  }

  /// Ищет top-k ближайших ассетов с порогом косинуса и фильтрами.
  ///
  /// Фильтры применяются к присоединённой `media_assets`: по умолчанию
  /// корзина (`is_trashed`) исключается; поддерживаются `mimePrefix`,
  /// `tierLevel` и `excludeAssetIds`. Повреждённые BLOB-ы пропускаются и
  /// попадают в [VectorSearchResult.corruptedAssetIds]; при
  /// `repairCorrupted=true` они удаляются из индекса.
  Future<VectorSearchResult> search(
    List<double> query, {
    int topK = 10,
    double minScore = 0.0,
    String? modelId,
    bool includeTrashed = false,
    String? mimePrefix,
    int? tierLevel,
    Set<String>? excludeAssetIds,
    bool repairCorrupted = false,
  }) async {
    if (topK < 1 || topK > 1000) {
      throw ArgumentError.value(
        topK,
        'topK',
        'topK должен быть в диапазоне 1..1000',
      );
    }
    if (!minScore.isFinite || minScore < -1.0 || minScore > 1.0) {
      throw ArgumentError.value(
        minScore,
        'minScore',
        'minScore должен быть в диапазоне -1..1',
      );
    }
    if (tierLevel != null && (tierLevel < 0 || tierLevel > 2)) {
      throw ArgumentError.value(
        tierLevel,
        'tierLevel',
        'tierLevel: 0, 1 или 2',
      );
    }
    final normalizedModel = modelId?.trim();
    final queryVector = Int8VectorCodec.quantize(query);
    await initialize();

    if (_support.hasVirtualTable &&
        queryVector.dimensions == _support.vectorDimensions &&
        normalizedModel != null &&
        normalizedModel.isNotEmpty) {
      final viaVec = await _searchViaVec(
        queryVector: queryVector,
        topK: topK,
        minScore: minScore,
        modelId: normalizedModel,
        includeTrashed: includeTrashed,
        mimePrefix: mimePrefix,
        tierLevel: tierLevel,
        excludeAssetIds: excludeAssetIds,
      );
      if (viaVec != null) {
        return viaVec;
      }
    }

    final queryBuilder = _db.select(_db.vecClipEmbeddings).join(<Join>[
      innerJoin(
        _db.mediaAssets,
        _db.mediaAssets.id.equalsExp(_db.vecClipEmbeddings.assetId),
      ),
    ]);
    var condition = _db.vecClipEmbeddings.dimensions.equals(
      queryVector.dimensions,
    );
    if (!includeTrashed) {
      condition = condition & _db.mediaAssets.isTrashed.equals(false);
    }
    if (normalizedModel != null && normalizedModel.isNotEmpty) {
      condition =
          condition & _db.vecClipEmbeddings.modelId.equals(normalizedModel);
    }
    final prefix = mimePrefix?.trim() ?? '';
    if (prefix.isNotEmpty) {
      condition = condition & _db.mediaAssets.mimeType.like('$prefix%');
    }
    if (tierLevel != null) {
      condition = condition & _db.mediaAssets.tierLevel.equals(tierLevel);
    }
    queryBuilder.where(condition);
    final rows = await queryBuilder.get();

    final hits = <VectorHit>[];
    final corrupted = <String>[];
    var scanned = 0;
    for (final row in rows) {
      final vector = row.readTable(_db.vecClipEmbeddings);
      final asset = row.readTable(_db.mediaAssets);
      if (excludeAssetIds != null && excludeAssetIds.contains(asset.id)) {
        continue;
      }
      scanned++;
      if (!Int8VectorCodec.isValidStoredVector(
            dimensions: vector.dimensions,
            bytes: vector.vectorInt8,
            scale: vector.scale,
          ) ||
          vector.dimensions != queryVector.dimensions) {
        corrupted.add(asset.id);
        continue;
      }
      final score = Int8VectorCodec.int8CosineSimilarity(
        queryVector.bytes,
        vector.vectorInt8,
      );
      if (score == null) {
        corrupted.add(asset.id);
        continue;
      }
      if (score >= minScore) {
        hits.add(
          VectorHit(
            assetId: asset.id,
            score: score,
            dimensions: vector.dimensions,
            modelId: vector.modelId,
          ),
        );
      }
    }
    hits.sort((left, right) {
      final byScore = right.score.compareTo(left.score);
      if (byScore != 0) {
        return byScore;
      }
      return left.assetId.compareTo(right.assetId);
    });
    if (repairCorrupted && corrupted.isNotEmpty) {
      await _deleteCorruptedIds(corrupted);
    }
    final limited = hits.length > topK
        ? hits.sublist(0, topK)
        : List<VectorHit>.unmodifiable(hits);
    return VectorSearchResult(
      hits: limited,
      scannedCount: scanned,
      skippedCorrupted: corrupted.length,
      backend: VectorSearchBackend.exactInt8,
      corruptedAssetIds: List<String>.unmodifiable(corrupted),
    );
  }

  /// Находит ассеты с повреждёнными BLOB-ами (несовпадение длины/масштаба).
  Future<List<String>> findCorrupted({String? modelId}) async {
    final query = _db.select(_db.vecClipEmbeddings);
    final normalized = modelId?.trim() ?? '';
    if (normalized.isNotEmpty) {
      query.where((t) => t.modelId.equals(normalized));
    }
    final rows = await query.get();
    final corrupted = <String>[];
    for (final row in rows) {
      if (!Int8VectorCodec.isValidStoredVector(
        dimensions: row.dimensions,
        bytes: row.vectorInt8,
        scale: row.scale,
      )) {
        corrupted.add(row.assetId);
      }
    }
    return corrupted;
  }

  /// Удаляет повреждённые BLOB-ы; возвращает число удалённых записей.
  Future<int> deleteCorrupted({String? modelId}) async {
    final corrupted = await findCorrupted(modelId: modelId);
    if (corrupted.isEmpty) {
      return 0;
    }
    await _deleteCorruptedIds(corrupted);
    return corrupted.length;
  }

  /// Переиндексация: проверяет все BLOB-ы, удаляет повреждённые и
  /// пересобирает зеркало `vec_clip_index` (если sqlite-vec доступен).
  Future<VectorReindexReport> rebuildIndex({String? modelId}) async {
    await initialize();
    final normalized = modelId?.trim() ?? '';
    final query = _db.select(_db.vecClipEmbeddings);
    if (normalized.isNotEmpty) {
      query.where((t) => t.modelId.equals(normalized));
    }
    final rows = await query.get();
    final corrupted = <String>[];
    final valid = <VecClipEmbedding>[];
    for (final row in rows) {
      if (!Int8VectorCodec.isValidStoredVector(
        dimensions: row.dimensions,
        bytes: row.vectorInt8,
        scale: row.scale,
      )) {
        corrupted.add(row.assetId);
      } else {
        valid.add(row);
      }
    }
    if (corrupted.isNotEmpty) {
      await _deleteCorruptedIds(corrupted);
    }
    var mirrored = 0;
    if (_support.hasVirtualTable) {
      try {
        if (normalized.isEmpty) {
          await _db.customStatement('DELETE FROM vec_clip_index');
        } else {
          await _db.customStatement(
            'DELETE FROM vec_clip_index WHERE model_id = ?',
            <Object?>[normalized],
          );
        }
        for (final row in valid) {
          if (row.dimensions != _support.vectorDimensions) {
            continue;
          }
          try {
            await _mirrorUpsert(
              row.assetId,
              row.modelId,
              QuantizedVector(
                dimensions: row.dimensions,
                bytes: row.vectorInt8,
                scale: row.scale,
              ),
            );
            mirrored++;
          } catch (_) {
            // Ошибка отдельной записи не отменяет переиндексацию остальных.
          }
        }
      } catch (_) {
        // Виртуальная таблица недоступна — переиндексация БД завершена.
      }
    }
    return VectorReindexReport(
      scanned: rows.length,
      valid: valid.length,
      corruptedRemoved: corrupted.length,
      mirrored: mirrored,
    );
  }

  /// Экспортирует векторы, изменённые начиная с [sinceMs] (включительно).
  Future<VectorSyncPackage> exportDelta({
    required int sinceMs,
    String? modelId,
    Iterable<String> deletedAssetIds = const <String>[],
    int? exportedAtMs,
  }) async {
    if (sinceMs < 0) {
      throw ArgumentError.value(
        sinceMs,
        'sinceMs',
        'sinceMs не может быть < 0',
      );
    }
    final normalized = modelId?.trim() ?? '';
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        modelId,
        'modelId',
        'Укажите modelId для экспорта',
      );
    }
    final query = _db.select(_db.vecClipEmbeddings)
      ..where(
        (t) =>
            t.modelId.equals(normalized) &
            t.updatedAtMs.isBiggerOrEqualValue(sinceMs),
      )
      ..orderBy(<OrderClauseGenerator<$VecClipEmbeddingsTable>>[
        (t) => OrderingTerm(expression: t.assetId),
      ]);
    final rows = await query.get();
    final entries = <VectorSyncEntry>[];
    for (final row in rows) {
      if (!Int8VectorCodec.isValidStoredVector(
        dimensions: row.dimensions,
        bytes: row.vectorInt8,
        scale: row.scale,
      )) {
        continue;
      }
      entries.add(
        VectorSyncEntry(
          assetId: row.assetId,
          modelId: row.modelId,
          dimensions: row.dimensions,
          vectorBase64: base64Encode(row.vectorInt8),
          scale: row.scale,
          updatedAtMs: row.updatedAtMs,
        ),
      );
    }
    final deleted = <String>{
      for (final id in deletedAssetIds)
        if (id.trim().isNotEmpty) id.trim(),
    }.toList()..sort();
    return VectorSyncPackage(
      modelId: normalized,
      exportedAtMs: exportedAtMs ?? _nowMs(),
      vectors: List<VectorSyncEntry>.unmodifiable(entries),
      deletedAssetIds: List<String>.unmodifiable(deleted),
    );
  }

  /// Импортирует пакет векторов (валидирует версию/модель/размеры BLOB-ов).
  Future<VectorImportResult> importDelta(
    VectorSyncPackage package, {
    String? expectedModelId,
    int? nowMs,
    bool allowMissingAssets = false,
  }) async {
    if (package.schemaVersion != VectorSyncPackage.currentSchemaVersion) {
      throw VectorSyncException(
        'Неподдерживаемая версия пакета: ${package.schemaVersion}',
      );
    }
    final expected = expectedModelId?.trim();
    if (expected != null &&
        expected.isNotEmpty &&
        expected != package.modelId) {
      throw VectorSyncException(
        'Модель пакета ${package.modelId} не совпадает с ожидаемой $expected',
      );
    }
    final timestamp = nowMs ?? _nowMs();
    if (timestamp < 0) {
      throw ArgumentError.value(nowMs, 'nowMs', 'Время не может быть < 0');
    }
    final existingAssetIds = await _loadExistingAssetIds(<String>{
      for (final entry in package.vectors) entry.assetId,
    });
    final companions = <VecClipEmbeddingsCompanion>[];
    final mirrored = <(String, String, QuantizedVector)>[];
    var skippedCorrupted = 0;
    var skippedMissing = 0;
    for (final entry in package.vectors) {
      final assetId = entry.assetId.trim();
      if (assetId.isEmpty || entry.modelId.trim() != package.modelId) {
        skippedCorrupted++;
        continue;
      }
      if (!Int8VectorCodec.isSupportedDimensions(entry.dimensions)) {
        skippedCorrupted++;
        continue;
      }
      Uint8List bytes;
      try {
        bytes = base64Decode(entry.vectorBase64);
      } catch (_) {
        skippedCorrupted++;
        continue;
      }
      if (bytes.length != entry.dimensions ||
          !Int8VectorCodec.isValidStoredVector(
            dimensions: entry.dimensions,
            bytes: bytes,
            scale: entry.scale,
          )) {
        skippedCorrupted++;
        continue;
      }
      if (!allowMissingAssets && !existingAssetIds.contains(assetId)) {
        skippedMissing++;
        continue;
      }
      companions.add(
        VecClipEmbeddingsCompanion(
          assetId: Value(assetId),
          dimensions: Value(entry.dimensions),
          modelId: Value(package.modelId),
          vectorInt8: Value(bytes),
          scale: Value(entry.scale),
          updatedAtMs: Value(timestamp),
        ),
      );
      mirrored.add((
        assetId,
        package.modelId,
        QuantizedVector(
          dimensions: entry.dimensions,
          bytes: bytes,
          scale: entry.scale,
        ),
      ));
    }
    if (companions.isNotEmpty) {
      await _db.batch((batch) {
        batch.insertAllOnConflictUpdate(_db.vecClipEmbeddings, companions);
      });
    }
    var deleted = 0;
    for (final rawId in package.deletedAssetIds) {
      final id = rawId.trim();
      if (id.isEmpty) {
        continue;
      }
      deleted += await (_db.delete(
        _db.vecClipEmbeddings,
      )..where((t) => t.assetId.equals(id))).go();
      await _mirrorDelete(id);
    }
    await initialize();
    if (_support.hasVirtualTable) {
      for (final item in mirrored) {
        if (item.$3.dimensions != _support.vectorDimensions) {
          continue;
        }
        await _mirrorUpsert(item.$1, item.$2, item.$3);
      }
    }
    return VectorImportResult(
      imported: companions.length,
      deleted: deleted,
      skippedCorrupted: skippedCorrupted,
      skippedMissingAssets: skippedMissing,
    );
  }

  Future<VectorSearchResult?> _searchViaVec({
    required QuantizedVector queryVector,
    required int topK,
    required double minScore,
    required String modelId,
    required bool includeTrashed,
    required String? mimePrefix,
    required int? tierLevel,
    required Set<String>? excludeAssetIds,
  }) async {
    try {
      final candidateK = math.max(topK * 4, 50);
      final clauses = <String>['a.is_trashed = 0'];
      final variables = <Variable<Object>>[
        Variable<Uint8List>(queryVector.bytes),
        Variable<int>(candidateK),
        Variable<String>(modelId),
      ];
      if (includeTrashed) {
        clauses.clear();
      }
      final prefix = mimePrefix?.trim() ?? '';
      if (prefix.isNotEmpty) {
        clauses.add('a.mime_type LIKE ?');
        variables.add(Variable<String>('$prefix%'));
      }
      if (tierLevel != null) {
        clauses.add('a.tier_level = ?');
        variables.add(Variable<int>(tierLevel));
      }
      final filterSql = clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}';
      final sql =
          'SELECT s.asset_id AS asset_id, s.distance AS distance '
          'FROM (SELECT asset_id, distance FROM vec_clip_index '
          'WHERE embedding MATCH ? AND k = ? AND model_id = ?) s '
          'JOIN media_assets a ON a.id = s.asset_id '
          '$filterSql '
          'ORDER BY s.distance LIMIT ?';
      variables.add(Variable<int>(topK));
      final rows = await _db.customSelect(sql, variables: variables).get();
      final hits = <VectorHit>[];
      for (final row in rows) {
        final assetId = row.data['asset_id'];
        final distance = row.data['distance'];
        if (assetId is! String || distance is! num) {
          continue;
        }
        if (excludeAssetIds != null && excludeAssetIds.contains(assetId)) {
          continue;
        }
        final score = (1.0 - distance.toDouble()).clamp(-1.0, 1.0).toDouble();
        if (score >= minScore) {
          hits.add(
            VectorHit(
              assetId: assetId,
              score: score,
              dimensions: queryVector.dimensions,
              modelId: modelId,
            ),
          );
        }
      }
      if (hits.isEmpty) {
        return null;
      }
      hits.sort((left, right) {
        final byScore = right.score.compareTo(left.score);
        return byScore != 0 ? byScore : left.assetId.compareTo(right.assetId);
      });
      return VectorSearchResult(
        hits: hits.length > topK ? hits.sublist(0, topK) : hits,
        scannedCount: rows.length,
        skippedCorrupted: 0,
        backend: VectorSearchBackend.sqliteVec,
        corruptedAssetIds: const <String>[],
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _mirrorUpsert(
    String assetId,
    String modelId,
    QuantizedVector vector,
  ) async {
    if (!_support.hasVirtualTable ||
        vector.dimensions != _support.vectorDimensions) {
      return;
    }
    try {
      await _db.customStatement(
        'DELETE FROM vec_clip_index WHERE asset_id = ?',
        <Object?>[assetId],
      );
      await _db.customStatement(
        'INSERT INTO vec_clip_index(asset_id, model_id, embedding) '
        'VALUES (?, ?, ?)',
        <Object?>[assetId, modelId, vector.bytes],
      );
    } catch (_) {
      // Ошибка зеркала не должна ломать запись в основную БД.
    }
  }

  Future<void> _mirrorDelete(String assetId) async {
    if (!_support.hasVirtualTable) {
      return;
    }
    try {
      await _db.customStatement(
        'DELETE FROM vec_clip_index WHERE asset_id = ?',
        <Object?>[assetId],
      );
    } catch (_) {
      // Игнорируем недоступность виртуальной таблицы.
    }
  }

  Future<void> _deleteCorruptedIds(Iterable<String> assetIds) async {
    final ids = assetIds.toList();
    if (ids.isEmpty) {
      return;
    }
    await (_db.delete(
      _db.vecClipEmbeddings,
    )..where((t) => t.assetId.isIn(ids))).go();
    await initialize();
    for (final id in ids) {
      await _mirrorDelete(id);
    }
  }

  Future<void> _ensureAssetExists(String assetId) async {
    final id = assetId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(
        assetId,
        'assetId',
        'assetId не должен быть пустым',
      );
    }
    final row = await (_db.select(
      _db.mediaAssets,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) {
      throw StateError('Ассет $id не найден в media_assets');
    }
  }

  Future<Set<String>> _loadExistingAssetIds(Set<String> ids) async {
    if (ids.isEmpty) {
      return <String>{};
    }
    final rows = await (_db.select(
      _db.mediaAssets,
    )..where((t) => t.id.isIn(ids))).get();
    return <String>{for (final row in rows) row.id};
  }
}

// ---------------------------------------------------------------------------
// Кластеризация лиц (ArcFace 512 float, DBSCAN cosine 0.62, NMS IoU 0.4)
// ---------------------------------------------------------------------------

/// Прямоугольник лица в пикселях кадра.
class BoundingBox {
  const BoundingBox({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  double get right => x + width;
  double get bottom => y + height;
  double get area => width * height;

  /// Разбирает bbox из JSON: `{x,y,w,h}`, `{x1,y1,x2,y2}`,
  /// `{left,top,right,bottom}` или массива `[x,y,w,h]`.
  static BoundingBox fromJsonString(String source) {
    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } catch (_) {
      throw FormatException('Некорректный JSON bbox', source);
    }
    return fromJsonValue(decoded);
  }

  static BoundingBox fromJsonValue(Object? decoded) {
    double? number(Object? value) {
      if (value is num) {
        return value.toDouble();
      }
      if (value is String) {
        return double.tryParse(value.trim());
      }
      return null;
    }

    double? x;
    double? y;
    double? width;
    double? height;
    if (decoded is List && decoded.length >= 4) {
      x = number(decoded[0]);
      y = number(decoded[1]);
      width = number(decoded[2]);
      height = number(decoded[3]);
    } else if (decoded is Map) {
      final map = Map<String, Object?>.from(decoded);
      if (map.containsKey('x') &&
          map.containsKey('y') &&
          map.containsKey('w') &&
          map.containsKey('h')) {
        x = number(map['x']);
        y = number(map['y']);
        width = number(map['w']);
        height = number(map['h']);
      } else if (map.containsKey('x1') &&
          map.containsKey('y1') &&
          map.containsKey('x2') &&
          map.containsKey('y2')) {
        final x1 = number(map['x1']);
        final y1 = number(map['y1']);
        final x2 = number(map['x2']);
        final y2 = number(map['y2']);
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          x = x1;
          y = y1;
          width = x2 - x1;
          height = y2 - y1;
        }
      } else if (map.containsKey('left') &&
          map.containsKey('top') &&
          map.containsKey('right') &&
          map.containsKey('bottom')) {
        final left = number(map['left']);
        final top = number(map['top']);
        final right = number(map['right']);
        final bottom = number(map['bottom']);
        if (left != null && top != null && right != null && bottom != null) {
          x = left;
          y = top;
          width = right - left;
          height = bottom - top;
        }
      }
    }
    if (x == null ||
        y == null ||
        width == null ||
        height == null ||
        !x.isFinite ||
        !y.isFinite ||
        !width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0) {
      throw const FormatException('bbox должен содержать корректные x/y/w/h');
    }
    return BoundingBox(x: x, y: y, width: width, height: height);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'x': x,
    'y': y,
    'w': width,
    'h': height,
  };

  String toJsonString() => jsonEncode(toJson());

  /// IoU двух прямоугольников (0..1).
  static double iou(BoundingBox a, BoundingBox b) {
    final left = math.max(a.x, b.x);
    final top = math.max(a.y, b.y);
    final right = math.min(a.right, b.right);
    final bottom = math.min(a.bottom, b.bottom);
    final interWidth = right - left;
    final interHeight = bottom - top;
    if (interWidth <= 0 || interHeight <= 0) {
      return 0.0;
    }
    final intersection = interWidth * interHeight;
    final union = a.area + b.area - intersection;
    if (union <= 0) {
      return 0.0;
    }
    return (intersection / union).clamp(0.0, 1.0).toDouble();
  }
}

/// Кандидат-детекция лица до сохранения/кластеризации.
class FaceCandidate {
  const FaceCandidate({
    required this.bbox,
    required this.score,
    required this.embedding,
    this.eyesOpen,
  });

  final BoundingBox bbox;
  final double score;
  final List<double> embedding;
  final bool? eyesOpen;
}

/// Параметры кластеризации и фильтрации лиц.
class FaceClusteringConfig {
  const FaceClusteringConfig({
    this.cosineThreshold = 0.62,
    this.minPts = 2,
    this.minScore = 0.5,
    this.requireEyesOpen = false,
  });

  /// Порог косинусной близости для соседей DBSCAN.
  final double cosineThreshold;

  /// Минимальное число точек в кластере (обычно 2).
  final int minPts;

  /// Минимальный score детекции.
  final double minScore;

  /// Отбрасывать лица с закрытыми глазами (`eyesOpen != true`).
  final bool requireEyesOpen;

  void validate() {
    if (!cosineThreshold.isFinite ||
        cosineThreshold < -1.0 ||
        cosineThreshold > 1.0) {
      throw ArgumentError.value(
        cosineThreshold,
        'cosineThreshold',
        'Порог косинуса должен быть в диапазоне -1..1',
      );
    }
    if (minPts < 1) {
      throw ArgumentError.value(minPts, 'minPts', 'minPts должен быть >= 1');
    }
    if (!minScore.isFinite || minScore < 0 || minScore > 1) {
      throw ArgumentError.value(minScore, 'minScore', 'minScore: 0..1');
    }
  }
}

/// Результат чистой DBSCAN-кластеризации.
class DbscanResult {
  const DbscanResult({
    required this.labels,
    required this.clusterCount,
    required this.noiseCount,
  });

  /// Метка кластера для каждой точки; `-1` — шум.
  final List<int> labels;
  final int clusterCount;
  final int noiseCount;
}

/// Отчёт перекластеризации/инкрементального назначения.
class FaceClusteringReport {
  const FaceClusteringReport({
    required this.clustersCreated,
    required this.clustersUpdated,
    required this.clustersRemoved,
    required this.membersAssigned,
    required this.noiseCount,
    required this.totalClusters,
  });

  final int clustersCreated;
  final int clustersUpdated;
  final int clustersRemoved;
  final int membersAssigned;
  final int noiseCount;
  final int totalClusters;
}

/// Сервис хранения детекций лиц и инкрементальной кластеризации.
class FaceClusteringService {
  FaceClusteringService(this._db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Размерность ArcFace-эмбеддинга (float32).
  static const int embeddingDimensions = 512;

  /// Размер BLOB-эмбеддинга в байтах (512 × float32).
  static const int embeddingByteLength = embeddingDimensions * 4;

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  /// Нормализует ArcFace-эмбеддинг (512 измерений, L2-норма).
  static List<double> normalizeEmbedding(List<double> embedding) {
    if (embedding.length != embeddingDimensions) {
      throw ArgumentError.value(
        embedding.length,
        'embedding',
        'ArcFace-эмбеддинг должен содержать $embeddingDimensions значений',
      );
    }
    for (var i = 0; i < embedding.length; i++) {
      if (!embedding[i].isFinite) {
        throw ArgumentError.value(
          embedding[i],
          'embedding[$i]',
          'Эмбеддинг содержит NaN или бесконечность',
        );
      }
    }
    var sumSquares = 0.0;
    for (final value in embedding) {
      sumSquares += value * value;
    }
    final norm = math.sqrt(sumSquares);
    if (norm <= 1e-12) {
      throw ArgumentError('Нулевой ArcFace-эмбеддинг нельзя нормализовать');
    }
    return <double>[for (final value in embedding) value / norm];
  }

  /// Кодирует 512 float в little-endian float32 BLOB.
  static Uint8List embeddingToBlob(List<double> embedding) {
    if (embedding.length != embeddingDimensions) {
      throw ArgumentError.value(
        embedding.length,
        'embedding',
        'Ожидалось $embeddingDimensions значений',
      );
    }
    final data = ByteData(embeddingByteLength);
    for (var i = 0; i < embeddingDimensions; i++) {
      final value = embedding[i];
      if (!value.isFinite) {
        throw ArgumentError.value(
          value,
          'embedding[$i]',
          'Нечисловое значение',
        );
      }
      data.setFloat32(i * 4, value, Endian.little);
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Декодирует little-endian float32 BLOB в 512 значений.
  static List<double> blobToEmbedding(Uint8List blob) {
    if (blob.length != embeddingByteLength) {
      throw ArgumentError.value(
        blob.length,
        'blob',
        'Ожидалось $embeddingByteLength байт ArcFace-эмбеддинга',
      );
    }
    final data = ByteData.sublistView(blob);
    final result = List<double>.filled(embeddingDimensions, 0.0);
    for (var i = 0; i < embeddingDimensions; i++) {
      result[i] = data.getFloat32(i * 4, Endian.little);
    }
    return result;
  }

  /// Подавляет перекрывающиеся bbox-ы (NMS IoU 0.4 по умолчанию).
  static List<FaceCandidate> nonMaximumSuppression(
    List<FaceCandidate> candidates, {
    double iouThreshold = 0.4,
    double minScore = 0.0,
    bool requireEyesOpen = false,
  }) {
    if (!iouThreshold.isFinite || iouThreshold < 0 || iouThreshold > 1) {
      throw ArgumentError.value(
        iouThreshold,
        'iouThreshold',
        'IoU-порог должен быть в диапазоне 0..1',
      );
    }
    final filtered = <FaceCandidate>[];
    for (final candidate in candidates) {
      if (!candidate.score.isFinite ||
          candidate.score < minScore ||
          candidate.score > 1.0) {
        continue;
      }
      if (requireEyesOpen && candidate.eyesOpen != true) {
        continue;
      }
      filtered.add(candidate);
    }
    filtered.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) {
        return byScore;
      }
      final byX = a.bbox.x.compareTo(b.bbox.x);
      if (byX != 0) {
        return byX;
      }
      return a.bbox.y.compareTo(b.bbox.y);
    });
    final kept = <FaceCandidate>[];
    for (final candidate in filtered) {
      var suppressed = false;
      for (final existing in kept) {
        if (BoundingBox.iou(candidate.bbox, existing.bbox) > iouThreshold) {
          suppressed = true;
          break;
        }
      }
      if (!suppressed) {
        kept.add(candidate);
      }
    }
    return kept;
  }

  /// Чистая DBSCAN-кластеризация по косинусной близости.
  ///
  /// Точки считаются соседями, если `cosine >= cosineThreshold`. Входные
  /// векторы предварительно L2-нормализуются; размерность должна совпадать.
  static DbscanResult dbscanCosine(
    List<List<double>> embeddings, {
    double cosineThreshold = 0.62,
    int minPts = 2,
  }) {
    if (!cosineThreshold.isFinite ||
        cosineThreshold < -1.0 ||
        cosineThreshold > 1.0) {
      throw ArgumentError.value(cosineThreshold, 'cosineThreshold');
    }
    if (minPts < 1) {
      throw ArgumentError.value(minPts, 'minPts', 'minPts должен быть >= 1');
    }
    final count = embeddings.length;
    if (count == 0) {
      return const DbscanResult(
        labels: <int>[],
        clusterCount: 0,
        noiseCount: 0,
      );
    }
    final dimensions = embeddings.first.length;
    if (dimensions == 0) {
      throw ArgumentError('Пустые эмбеддинги недопустимы');
    }
    final normalized = <List<double>>[];
    for (final vector in embeddings) {
      if (vector.length != dimensions) {
        throw ArgumentError('Размерности эмбеддингов не совпадают');
      }
      normalized.add(Int8VectorCodec.normalize(vector));
    }
    final neighbors = List<List<int>>.generate(count, (_) => <int>[]);
    for (var i = 0; i < count; i++) {
      for (var j = 0; j < count; j++) {
        if (i == j) {
          neighbors[i].add(j);
          continue;
        }
        if (Int8VectorCodec.cosineSimilarity(normalized[i], normalized[j]) >=
            cosineThreshold) {
          neighbors[i].add(j);
        }
      }
    }
    final labels = List<int>.filled(count, -2);
    var clusterCount = 0;
    for (var i = 0; i < count; i++) {
      if (labels[i] != -2) {
        continue;
      }
      final currentNeighbors = neighbors[i];
      if (currentNeighbors.length < minPts) {
        labels[i] = -1;
        continue;
      }
      final clusterId = clusterCount++;
      labels[i] = clusterId;
      final seeds = <int>[];
      final queued = <int>{i};
      for (final neighbor in currentNeighbors) {
        if (queued.add(neighbor)) {
          seeds.add(neighbor);
        }
      }
      var index = 0;
      while (index < seeds.length) {
        final point = seeds[index++];
        if (labels[point] == -1) {
          labels[point] = clusterId;
        }
        if (labels[point] != -2) {
          continue;
        }
        labels[point] = clusterId;
        final pointNeighbors = neighbors[point];
        if (pointNeighbors.length >= minPts) {
          for (final candidate in pointNeighbors) {
            if (queued.add(candidate)) {
              seeds.add(candidate);
            }
          }
        }
      }
    }
    var noise = 0;
    for (final label in labels) {
      if (label < 0) {
        noise++;
      }
    }
    return DbscanResult(
      labels: labels,
      clusterCount: clusterCount,
      noiseCount: noise,
    );
  }

  /// Сохраняет одну детекцию лица; возвращает созданную строку.
  Future<FaceDetection> addDetection({
    String? id,
    required String assetId,
    required BoundingBox bbox,
    required double score,
    required List<double> embedding,
    bool? eyesOpen,
    bool normalize = true,
    String? clusterId,
  }) async {
    if (!score.isFinite || score < 0.0 || score > 1.0) {
      throw ArgumentError.value(
        score,
        'score',
        'score должен быть в диапазоне 0..1',
      );
    }
    await _ensureAssetExists(assetId);
    final normalized = normalize ? normalizeEmbedding(embedding) : embedding;
    final blob = embeddingToBlob(normalized);
    final detectionId = (id?.trim().isNotEmpty ?? false)
        ? id!.trim()
        : _generateUuidV4();
    final companion = FaceDetectionsCompanion(
      id: Value(detectionId),
      assetId: Value(assetId),
      clusterId: Value(clusterId),
      bboxJson: Value(bbox.toJsonString()),
      score: Value(score),
      embedding: Value(blob),
      eyesOpen: Value(eyesOpen),
      createdAtMs: Value(_nowMs()),
    );
    await _db.into(_db.faceDetections).insert(companion);
    final row = await (_db.select(
      _db.faceDetections,
    )..where((t) => t.id.equals(detectionId))).getSingle();
    return row;
  }

  /// Применяет NMS/фильтры к кандидатам и сохраняет их для ассета.
  Future<List<FaceDetection>> addDetectionsForAsset(
    String assetId,
    List<FaceCandidate> candidates, {
    FaceClusteringConfig config = const FaceClusteringConfig(),
    bool applyNms = true,
    bool autoCluster = false,
  }) async {
    config.validate();
    await _ensureAssetExists(assetId);
    final prepared = applyNms
        ? nonMaximumSuppression(
            candidates,
            iouThreshold: 0.4,
            minScore: config.minScore,
            requireEyesOpen: config.requireEyesOpen,
          )
        : candidates
              .where(
                (candidate) =>
                    candidate.score.isFinite &&
                    candidate.score >= config.minScore &&
                    candidate.score <= 1.0 &&
                    (!config.requireEyesOpen || candidate.eyesOpen == true),
              )
              .toList();
    final saved = <FaceDetection>[];
    for (final candidate in prepared) {
      final detection = await addDetection(
        assetId: assetId,
        bbox: candidate.bbox,
        score: candidate.score,
        embedding: candidate.embedding,
        eyesOpen: candidate.eyesOpen,
      );
      saved.add(detection);
      if (autoCluster) {
        await clusterDetection(detection.id, config: config);
      }
    }
    return saved;
  }

  /// Инкрементально назначает детекцию к существующему кластеру или создаёт
  /// новый кластер при достижении `minPts` похожих нераспределённых лиц.
  ///
  /// Возвращает id кластера или `null`, если детекция осталась шумом.
  Future<String?> clusterDetection(
    String detectionId, {
    FaceClusteringConfig config = const FaceClusteringConfig(),
  }) async {
    config.validate();
    final detection = await (_db.select(
      _db.faceDetections,
    )..where((t) => t.id.equals(detectionId))).getSingleOrNull();
    if (detection == null) {
      throw StateError('Детекция $detectionId не найдена');
    }
    if (detection.score < config.minScore ||
        (config.requireEyesOpen && detection.eyesOpen != true)) {
      return null;
    }
    final embedding = _normalizedBlobEmbedding(detection.embedding);
    final now = _nowMs();

    final clusters = await _db.select(_db.faceClusters).get();
    FaceCluster? bestCluster;
    var bestScore = -1.0;
    for (final cluster in clusters) {
      final centroidBlob = cluster.centroid;
      if (centroidBlob == null) {
        continue;
      }
      List<double> centroid;
      try {
        centroid = Int8VectorCodec.normalize(blobToEmbedding(centroidBlob));
      } catch (_) {
        continue;
      }
      final score = Int8VectorCodec.cosineSimilarity(embedding, centroid);
      if (score >= config.cosineThreshold && score > bestScore) {
        bestScore = score;
        bestCluster = cluster;
      }
    }
    if (bestCluster != null) {
      final oldCentroid = bestCluster.centroid == null
          ? embedding
          : blobToEmbedding(bestCluster.centroid!);
      final weight = math.max(1, bestCluster.memberCount);
      final updatedCentroid = Int8VectorCodec.normalize(<double>[
        for (var i = 0; i < embeddingDimensions; i++)
          oldCentroid[i] * weight + embedding[i],
      ]);
      await _db
          .into(_db.faceClusters)
          .insertOnConflictUpdate(
            bestCluster
                .toCompanion(true)
                .copyWith(
                  centroid: Value(embeddingToBlob(updatedCentroid)),
                  memberCount: Value(weight + 1),
                  representativeAssetId: Value(
                    bestCluster.representativeAssetId ?? detection.assetId,
                  ),
                  updatedAtMs: Value(now),
                ),
          );
      await (_db.update(_db.faceDetections)
            ..where((t) => t.id.equals(detectionId)))
          .write(FaceDetectionsCompanion(clusterId: Value(bestCluster.id)));
      return bestCluster.id;
    }

    if (detection.clusterId != null) {
      return detection.clusterId;
    }
    final unassigned = await (_db.select(
      _db.faceDetections,
    )..where((t) => t.clusterId.isNull())).get();
    final members = <FaceDetection>[detection];
    for (final other in unassigned) {
      if (other.id == detection.id) {
        continue;
      }
      if (other.score < config.minScore ||
          (config.requireEyesOpen && other.eyesOpen != true)) {
        continue;
      }
      try {
        final otherEmbedding = _normalizedBlobEmbedding(other.embedding);
        if (Int8VectorCodec.cosineSimilarity(embedding, otherEmbedding) >=
            config.cosineThreshold) {
          members.add(other);
        }
      } catch (_) {
        continue;
      }
    }
    if (members.length < config.minPts) {
      return null;
    }
    final clusterId = _generateUuidV4();
    final centroid = _averageEmbedding(
      members.map((row) => _normalizedBlobEmbedding(row.embedding)).toList(),
    );
    final representative = members.reduce((a, b) => b.score > a.score ? b : a);
    await _db.transaction(() async {
      await _db
          .into(_db.faceClusters)
          .insert(
            FaceClustersCompanion.insert(
              id: clusterId,
              centroid: Value(embeddingToBlob(centroid)),
              memberCount: Value(members.length),
              representativeAssetId: Value(representative.assetId),
              createdAtMs: Value(now),
              updatedAtMs: Value(now),
            ),
          );
      for (final member in members) {
        await (_db.update(_db.faceDetections)
              ..where((t) => t.id.equals(member.id)))
            .write(FaceDetectionsCompanion(clusterId: Value(clusterId)));
      }
    });
    return clusterId;
  }

  /// Полная перекластеризация всех детекций (DBSCAN); сохраняет метки старых
  /// кластеров, если новый кластер пересекается с ними по составу.
  Future<FaceClusteringReport> reclusterAll({
    FaceClusteringConfig config = const FaceClusteringConfig(),
  }) async {
    config.validate();
    final now = _nowMs();
    return _db.transaction(() async {
      final oldClusters = await _db.select(_db.faceClusters).get();
      final oldById = <String, FaceCluster>{
        for (final cluster in oldClusters) cluster.id: cluster,
      };
      final detections = await _db.select(_db.faceDetections).get();
      final included = <FaceDetection>[];
      final vectors = <List<double>>[];
      for (final detection in detections) {
        if (detection.score < config.minScore ||
            (config.requireEyesOpen && detection.eyesOpen != true)) {
          continue;
        }
        try {
          final embedding = _normalizedBlobEmbedding(detection.embedding);
          included.add(detection);
          vectors.add(embedding);
        } catch (_) {
          continue;
        }
      }
      final result = dbscanCosine(
        vectors,
        cosineThreshold: config.cosineThreshold,
        minPts: config.minPts,
      );
      await _db
          .update(_db.faceDetections)
          .write(
            const FaceDetectionsCompanion(clusterId: Value<String?>(null)),
          );
      final usedOldIds = <String>{};
      final reusedClusterIds = <String>{};
      var created = 0;
      var updated = 0;
      var assigned = 0;
      for (
        var clusterIndex = 0;
        clusterIndex < result.clusterCount;
        clusterIndex++
      ) {
        final memberIndexes = <int>[];
        for (var i = 0; i < result.labels.length; i++) {
          if (result.labels[i] == clusterIndex) {
            memberIndexes.add(i);
          }
        }
        if (memberIndexes.isEmpty) {
          continue;
        }
        final memberRows = <FaceDetection>[
          for (final index in memberIndexes) included[index],
        ];
        final oldVotes = <String, int>{};
        for (final row in memberRows) {
          final oldId = row.clusterId;
          if (oldId != null &&
              oldById.containsKey(oldId) &&
              !usedOldIds.contains(oldId)) {
            oldVotes[oldId] = (oldVotes[oldId] ?? 0) + 1;
          }
        }
        String? reuseId;
        var bestVotes = 0;
        oldVotes.forEach((oldId, votes) {
          if (votes > bestVotes ||
              (votes == bestVotes &&
                  reuseId != null &&
                  oldId.compareTo(reuseId!) < 0)) {
            bestVotes = votes;
            reuseId = oldId;
          }
        });
        final clusterId = reuseId ?? _generateUuidV4();
        final old = reuseId == null ? null : oldById[reuseId];
        if (old == null) {
          created++;
        } else {
          updated++;
          usedOldIds.add(old.id);
        }
        reusedClusterIds.add(clusterId);
        final centroid = _averageEmbedding(<List<double>>[
          for (final index in memberIndexes) vectors[index],
        ]);
        final representative = memberRows.reduce(
          (a, b) => b.score > a.score ? b : a,
        );
        await _db
            .into(_db.faceClusters)
            .insertOnConflictUpdate(
              FaceClustersCompanion(
                id: Value(clusterId),
                label: old == null
                    ? const Value<String?>(null)
                    : Value<String?>(old.label),
                centroid: Value(embeddingToBlob(centroid)),
                memberCount: Value(memberRows.length),
                representativeAssetId: Value(representative.assetId),
                createdAtMs: Value(old?.createdAtMs ?? now),
                updatedAtMs: Value(now),
              ),
            );
        for (final row in memberRows) {
          await (_db.update(_db.faceDetections)
                ..where((t) => t.id.equals(row.id)))
              .write(FaceDetectionsCompanion(clusterId: Value(clusterId)));
        }
        assigned += memberRows.length;
      }
      var removed = 0;
      for (final old in oldClusters) {
        if (!reusedClusterIds.contains(old.id)) {
          await (_db.delete(
            _db.faceClusters,
          )..where((t) => t.id.equals(old.id))).go();
          removed++;
        }
      }
      final totalClusters = await _db.select(_db.faceClusters).get();
      return FaceClusteringReport(
        clustersCreated: created,
        clustersUpdated: updated,
        clustersRemoved: removed,
        membersAssigned: assigned,
        noiseCount: result.noiseCount,
        totalClusters: totalClusters.length,
      );
    });
  }

  /// Сливает кластер [mergeClusterId] в [keepClusterId].
  Future<FaceCluster> mergeClusters(
    String keepClusterId,
    String mergeClusterId,
  ) async {
    if (keepClusterId == mergeClusterId) {
      throw ArgumentError('Нельзя слить кластер сам с собой');
    }
    final keep = await (_db.select(
      _db.faceClusters,
    )..where((t) => t.id.equals(keepClusterId))).getSingleOrNull();
    if (keep == null) {
      throw StateError('Кластер $keepClusterId не найден');
    }
    final merge = await (_db.select(
      _db.faceClusters,
    )..where((t) => t.id.equals(mergeClusterId))).getSingleOrNull();
    if (merge == null) {
      throw StateError('Кластер $mergeClusterId не найден');
    }
    final detections = await _db.select(_db.faceDetections).get();
    final members = <FaceDetection>[];
    final vectors = <List<double>>[];
    for (final detection in detections) {
      if (detection.clusterId != keepClusterId &&
          detection.clusterId != mergeClusterId) {
        continue;
      }
      members.add(detection);
      try {
        vectors.add(_normalizedBlobEmbedding(detection.embedding));
      } catch (_) {
        // Повреждённый эмбеддинг не участвует в центроиде.
      }
    }
    final Uint8List? centroid;
    if (vectors.isNotEmpty) {
      centroid = embeddingToBlob(_averageEmbedding(vectors));
    } else {
      centroid = keep.centroid ?? merge.centroid;
    }
    final representative = members.isEmpty
        ? (keep.representativeAssetId ?? merge.representativeAssetId)
        : members.reduce((a, b) => b.score > a.score ? b : a).assetId;
    final now = _nowMs();
    await _db.transaction(() async {
      await (_db.update(_db.faceDetections)
            ..where((t) => t.clusterId.equals(mergeClusterId)))
          .write(FaceDetectionsCompanion(clusterId: Value(keepClusterId)));
      await _db
          .into(_db.faceClusters)
          .insertOnConflictUpdate(
            keep
                .toCompanion(true)
                .copyWith(
                  centroid: Value(centroid),
                  memberCount: Value(members.length),
                  representativeAssetId: Value(representative),
                  updatedAtMs: Value(now),
                ),
          );
      await (_db.delete(
        _db.faceClusters,
      )..where((t) => t.id.equals(mergeClusterId))).go();
    });
    return (_db.select(
      _db.faceClusters,
    )..where((t) => t.id.equals(keepClusterId))).getSingle();
  }

  /// Список всех кластеров.
  Future<List<FaceCluster>> listClusters() async {
    final rows = await _db.select(_db.faceClusters).get();
    rows.sort((a, b) {
      final byCount = b.memberCount.compareTo(a.memberCount);
      return byCount != 0 ? byCount : a.id.compareTo(b.id);
    });
    return rows;
  }

  /// Устанавливает/сбрасывает пользовательскую метку кластера.
  Future<void> setClusterLabel(String clusterId, String? label) async {
    final normalized = label?.trim();
    await (_db.update(
      _db.faceClusters,
    )..where((t) => t.id.equals(clusterId))).write(
      FaceClustersCompanion(
        label: Value<String?>(
          normalized == null || normalized.isEmpty ? null : normalized,
        ),
        updatedAtMs: Value(_nowMs()),
      ),
    );
  }

  /// Детекции, привязанные к кластеру.
  Future<List<FaceDetection>> detectionsForCluster(String clusterId) {
    return (_db.select(
      _db.faceDetections,
    )..where((t) => t.clusterId.equals(clusterId))).get();
  }

  List<double> _normalizedBlobEmbedding(Uint8List blob) =>
      normalizeEmbedding(blobToEmbedding(blob));

  List<double> _averageEmbedding(List<List<double>> vectors) {
    if (vectors.isEmpty) {
      throw ArgumentError('Нет векторов для вычисления центроида');
    }
    final sum = List<double>.filled(embeddingDimensions, 0.0);
    for (final vector in vectors) {
      for (var i = 0; i < embeddingDimensions; i++) {
        sum[i] += vector[i];
      }
    }
    return normalizeEmbedding(sum);
  }

  Future<void> _ensureAssetExists(String assetId) async {
    final id = assetId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(
        assetId,
        'assetId',
        'assetId не должен быть пустым',
      );
    }
    final row = await (_db.select(
      _db.mediaAssets,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) {
      throw StateError('Ассет $id не найден в media_assets');
    }
  }
}

String _generateUuidV4() {
  final random = math.Random.secure();
  final bytes = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    bytes[i] = random.nextInt(256);
  }
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  String hex(int start, int end) {
    final buffer = StringBuffer();
    for (var i = start; i < end; i++) {
      buffer.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
