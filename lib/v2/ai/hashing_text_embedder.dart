/// Локальный детерминированный текстовый эмбеддер (feature hashing) для
/// поиска «Спроси свою галерею» без внешних моделей и сети.
///
/// Это не SigLIP/CLIP-семантика: эмбеддер строит нормализованный вектор из
/// хешей слов/символьных триграмм (512 dim), пригодный для точного int8-поиска
/// по уже проиндексированным ассетам и как офлайн-fallback, пока не подключена
/// ONNX-модель SigLIP/Multilingual-CLIP. Индекс совместим с int8-схемой
/// `vec_clip_embeddings` (modelId отличает пространство эмбеддингов).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'ai_gallery_service.dart';

class HashingTextEmbedder implements TextEmbedder {
  HashingTextEmbedder({this.dimensions = 512}) {
    if (dimensions <= 0 || dimensions > 4096) {
      throw ArgumentError.value(dimensions, 'dimensions');
    }
  }

  @override
  final int dimensions;

  @override
  String get modelId => 'hashing-ngram-v1-$dimensions';

  @override
  Future<List<double>> embedText(String text) async {
    final vector = Float64List(dimensions);
    final normalized = text
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normalized.isEmpty) {
      return List<double>.filled(dimensions, 0);
    }
    // Слова целиком + биграммы/триграммы символов дают устойчивость к
    // опечаткам и русским словоформам без внешней модели.
    final tokens = <String>[
      ...normalized.split(' ').where((token) => token.isNotEmpty),
    ];
    for (final token in tokens) {
      _addFeature(vector, 'w:$token', 1.0);
      if (token.length >= 4) {
        for (var i = 0; i <= token.length - 3; i++) {
          _addFeature(vector, 'c:${token.substring(i, i + 3)}', 0.35);
        }
      }
    }
    for (var i = 0; i < normalized.length; i++) {
      _addFeature(vector, 'n:${normalized[i]}', 0.15);
    }
    var normSquared = 0.0;
    for (final value in vector) {
      normSquared += value * value;
    }
    if (normSquared <= 0) {
      return List<double>.filled(dimensions, 0);
    }
    final norm = math.sqrt(normSquared);
    return List<double>.unmodifiable(<double>[
      for (final value in vector) value / norm,
    ]);
  }

  void _addFeature(Float64List vector, String feature, double weight) {
    final digest = sha256.convert(utf8.encode(feature)).bytes;
    final bucket = ((digest[0] << 8) | digest[1]) % dimensions;
    final sign = (digest[2] & 1) == 0 ? 1.0 : -1.0;
    final magnitude = 0.5 + (digest[3] / 255.0);
    vector[bucket] += sign * weight * magnitude;
  }
}
