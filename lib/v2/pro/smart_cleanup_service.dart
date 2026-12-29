/// «Умная очистка» галереи (v2.0): дубли/серии, размытые/тёмные кадры и
/// скриншоты с таймерами. Независимый сервис: работает через инъектируемые
/// провайдеры метаданных и удаления, не дублирует AutoCurator из lib/v2/ai.
///
/// Удаление выполняется только после явного подтверждения пользователя и в
/// пределах лимитов; сервис формирует кандидатов, оценку освобождаемого места
/// и отчёт.
library;

enum GalleryMediaKind { photo, screenshot, video }

/// Медиа-элемент галереи с метаданными/метриками от инъектируемого провайдера.
class GalleryMediaItem {
  const GalleryMediaItem({
    required this.id,
    required this.path,
    required this.sizeBytes,
    required this.createdAt,
    required this.kind,
    this.width = 0,
    this.height = 0,
    this.contentHash = '',
    this.perceptualHash = '',
    this.blurScore,
    this.brightness,
    this.isFavorite = false,
    this.isProtected = false,
    this.appLabel = '',
  });

  final String id;
  final String path;
  final int sizeBytes;
  final DateTime createdAt;
  final GalleryMediaKind kind;
  final int width;
  final int height;

  /// Точный хеш содержимого (для дублей).
  final String contentHash;

  /// Перцептивный хеш (hex, например average/dHash) для серий.
  final String perceptualHash;

  /// Оценка резкости (Laplacian variance): меньше — более размыто.
  final double? blurScore;

  /// Средняя яркость 0..255.
  final double? brightness;
  final bool isFavorite;
  final bool isProtected;
  final String appLabel;

  bool get protectedMedia => isFavorite || isProtected;

  int get pixelArea => width > 0 && height > 0 ? width * height : 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'path': path,
    'sizeBytes': sizeBytes,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
    'kind': kind.name,
    'width': width,
    'height': height,
    'contentHash': contentHash,
    'perceptualHash': perceptualHash,
    'blurScore': blurScore,
    'brightness': brightness,
    'isFavorite': isFavorite,
    'isProtected': isProtected,
    'appLabel': appLabel,
  };
}

enum CleanupCategory { duplicate, series, blurry, dark, timerScreenshot }

extension CleanupCategoryLabel on CleanupCategory {
  String get titleRu {
    switch (this) {
      case CleanupCategory.duplicate:
        return 'Дубликаты';
      case CleanupCategory.series:
        return 'Серии';
      case CleanupCategory.blurry:
        return 'Размытые';
      case CleanupCategory.dark:
        return 'Тёмные';
      case CleanupCategory.timerScreenshot:
        return 'Скриншоты с таймерами';
    }
  }
}

class SmartCleanupConfig {
  const SmartCleanupConfig({
    this.blurThreshold = 100.0,
    this.darkBrightnessThreshold = 25.0,
    this.seriesMaxGap = const Duration(seconds: 2),
    this.seriesMinCount = 3,
    this.seriesMaxHashDistance = 6,
    this.timerMaxInterval = const Duration(minutes: 2),
    this.timerIntervalTolerance = const Duration(seconds: 2),
    this.timerMinShots = 3,
    this.protectRecent = const Duration(days: 1),
    this.maxCandidates = 200,
    this.maxDeletePerRun = 100,
    this.planTtl = const Duration(minutes: 30),
  });

  final double blurThreshold;
  final double darkBrightnessThreshold;
  final Duration seriesMaxGap;
  final int seriesMinCount;
  final int seriesMaxHashDistance;
  final Duration timerMaxInterval;
  final Duration timerIntervalTolerance;
  final int timerMinShots;
  final Duration protectRecent;
  final int maxCandidates;
  final int maxDeletePerRun;
  final Duration planTtl;
}

class CleanupCandidate {
  const CleanupCandidate({
    required this.item,
    required this.category,
    required this.reasons,
    required this.estimatedBytes,
    this.keepItemId,
    this.keepReason,
  });

  final GalleryMediaItem item;
  final CleanupCategory category;
  final List<CleanupCategory> reasons;
  final int estimatedBytes;
  final String? keepItemId;
  final String? keepReason;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'item': item.toJson(),
    'category': category.name,
    'reasons': reasons.map((reason) => reason.name).toList(growable: false),
    'estimatedBytes': estimatedBytes,
    'keepItemId': keepItemId,
    'keepReason': keepReason,
  };
}

class SmartCleanupGroup {
  const SmartCleanupGroup({
    required this.category,
    required this.keepItemId,
    required this.candidateIds,
    required this.estimatedBytes,
    required this.reason,
  });

  final CleanupCategory category;
  final String? keepItemId;
  final List<String> candidateIds;
  final int estimatedBytes;
  final String reason;
}

class SmartCleanupPlan {
  const SmartCleanupPlan({
    required this.id,
    required this.generatedAt,
    required this.candidates,
    required this.groups,
    required this.estimatedFreedBytes,
    required this.scannedItems,
    required this.protectedSkipped,
    required this.recentSkipped,
    required this.truncatedByLimit,
  });

  final String id;
  final DateTime generatedAt;
  final List<CleanupCandidate> candidates;
  final List<SmartCleanupGroup> groups;
  final int estimatedFreedBytes;
  final int scannedItems;
  final int protectedSkipped;
  final int recentSkipped;
  final bool truncatedByLimit;

  Map<CleanupCategory, int> get candidateCounts {
    final counts = <CleanupCategory, int>{};
    for (final candidate in candidates) {
      counts[candidate.category] = (counts[candidate.category] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'generatedAt': generatedAt.toUtc().millisecondsSinceEpoch,
    'candidates': candidates
        .map((candidate) => candidate.toJson())
        .toList(growable: false),
    'estimatedFreedBytes': estimatedFreedBytes,
    'scannedItems': scannedItems,
    'protectedSkipped': protectedSkipped,
    'recentSkipped': recentSkipped,
    'truncatedByLimit': truncatedByLimit,
  };
}

class SmartCleanupReport {
  const SmartCleanupReport({
    required this.planId,
    required this.completedAt,
    required this.confirmed,
    required this.skippedUnconfirmed,
    required this.skippedExpired,
    required this.deletedCount,
    required this.freedBytes,
    required this.deletedItemIds,
    required this.failedItemIds,
    required this.categoryFreedBytes,
    this.truncatedByRunLimit = false,
  });

  final String planId;
  final DateTime completedAt;
  final bool confirmed;
  final bool skippedUnconfirmed;
  final bool skippedExpired;
  final int deletedCount;
  final int freedBytes;
  final List<String> deletedItemIds;
  final List<String> failedItemIds;
  final Map<CleanupCategory, int> categoryFreedBytes;
  final bool truncatedByRunLimit;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'planId': planId,
    'completedAt': completedAt.toUtc().millisecondsSinceEpoch,
    'confirmed': confirmed,
    'skippedUnconfirmed': skippedUnconfirmed,
    'skippedExpired': skippedExpired,
    'deletedCount': deletedCount,
    'freedBytes': freedBytes,
    'deletedItemIds': deletedItemIds,
    'failedItemIds': failedItemIds,
    'categoryFreedBytes': <String, int>{
      for (final entry in categoryFreedBytes.entries)
        entry.key.name: entry.value,
    },
    'truncatedByRunLimit': truncatedByRunLimit,
  };
}

/// Инъектируемый источник метаданных галереи.
abstract class GalleryMediaSource {
  Future<List<GalleryMediaItem>> listItems();
}

/// Инъектируемое удаление файла (MediaStore/ФС/корзина).
abstract class MediaDeleter {
  Future<bool> delete(GalleryMediaItem item);
}

/// Диалог подтверждения очистки (не авто-подтверждение).
abstract class CleanupConfirmationHandler {
  Future<bool> confirm(SmartCleanupPlan plan);
}

class SmartCleanupException implements Exception {
  const SmartCleanupException(this.message);

  final String message;

  @override
  String toString() => 'SmartCleanupException: $message';
}

/// Сервис «Умной очистки» галереи.
class SmartCleanupService {
  SmartCleanupService({
    required GalleryMediaSource source,
    required MediaDeleter deleter,
    this.config = const SmartCleanupConfig(),
    DateTime Function()? clock,
  }) : _source = source,
       _deleter = deleter,
       _clock = clock ?? DateTime.now;

  final GalleryMediaSource _source;
  final MediaDeleter _deleter;
  final SmartCleanupConfig config;
  final DateTime Function() _clock;

  Future<SmartCleanupPlan> scan() async {
    final items = await _source.listItems();
    final now = _clock().toUtc();
    final candidates = <String, CleanupCandidate>{};
    final groups = <SmartCleanupGroup>[];
    final protectedSkipped = items.where((item) => item.protectedMedia).length;
    final recentCutoff = now.subtract(config.protectRecent);
    var recentSkipped = 0;
    final eligible = <GalleryMediaItem>[];
    for (final item in items) {
      if (item.protectedMedia) {
        continue;
      }
      if (item.sizeBytes <= 0) {
        continue;
      }
      if (config.protectRecent > Duration.zero &&
          item.createdAt.toUtc().isAfter(recentCutoff)) {
        recentSkipped++;
        continue;
      }
      eligible.add(item);
    }

    // 1. Точные дубликаты по contentHash.
    final byHash = <String, List<GalleryMediaItem>>{};
    for (final item in eligible) {
      if (item.contentHash.trim().isEmpty) {
        continue;
      }
      byHash
          .putIfAbsent(item.contentHash, () => <GalleryMediaItem>[])
          .add(item);
    }
    for (final entry in byHash.entries) {
      final bucket = entry.value;
      if (bucket.length < 2) {
        continue;
      }
      final keeper = _pickDuplicateKeeper(bucket);
      var freed = 0;
      final candidateIds = <String>[];
      for (final item in bucket) {
        if (item.id == keeper.id) {
          continue;
        }
        freed += item.sizeBytes;
        candidateIds.add(item.id);
        candidates[item.id] = CleanupCandidate(
          item: item,
          category: CleanupCategory.duplicate,
          reasons: const <CleanupCategory>[CleanupCategory.duplicate],
          estimatedBytes: item.sizeBytes,
          keepItemId: keeper.id,
          keepReason: 'Оставлена лучшая копия',
        );
      }
      groups.add(
        SmartCleanupGroup(
          category: CleanupCategory.duplicate,
          keepItemId: keeper.id,
          candidateIds: List<String>.unmodifiable(candidateIds),
          estimatedBytes: freed,
          reason: 'Точные дубликаты (${bucket.length} шт.)',
        ),
      );
    }

    // 2. Серии (близкие по времени и перцептивному хешу кадры).
    final remainingForSeries =
        eligible
            .where(
              (item) =>
                  !candidates.containsKey(item.id) &&
                  item.perceptualHash.trim().isNotEmpty &&
                  item.kind != GalleryMediaKind.video,
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    var index = 0;
    while (index < remainingForSeries.length) {
      final cluster = <GalleryMediaItem>[remainingForSeries[index]];
      var cursor = index + 1;
      while (cursor < remainingForSeries.length) {
        final previous = cluster.last;
        final next = remainingForSeries[cursor];
        final gap = next.createdAt.difference(previous.createdAt).abs();
        final similar =
            gap <= config.seriesMaxGap &&
            _hammingHex(previous.perceptualHash, next.perceptualHash) <=
                config.seriesMaxHashDistance;
        if (!similar) {
          break;
        }
        cluster.add(next);
        cursor++;
      }
      if (cluster.length >= config.seriesMinCount) {
        final keeper = _pickSeriesKeeper(cluster);
        var freed = 0;
        final candidateIds = <String>[];
        for (final item in cluster) {
          if (item.id == keeper.id) {
            continue;
          }
          freed += item.sizeBytes;
          candidateIds.add(item.id);
          candidates[item.id] = CleanupCandidate(
            item: item,
            category: CleanupCategory.series,
            reasons: const <CleanupCategory>[CleanupCategory.series],
            estimatedBytes: item.sizeBytes,
            keepItemId: keeper.id,
            keepReason: 'Оставлен лучший кадр серии',
          );
        }
        groups.add(
          SmartCleanupGroup(
            category: CleanupCategory.series,
            keepItemId: keeper.id,
            candidateIds: List<String>.unmodifiable(candidateIds),
            estimatedBytes: freed,
            reason: 'Серия из ${cluster.length} похожих кадров',
          ),
        );
        index = cursor;
      } else {
        index++;
      }
    }

    // 3. Размытые и тёмные кадры.
    for (final item in eligible) {
      if (candidates.containsKey(item.id) ||
          item.kind == GalleryMediaKind.video) {
        continue;
      }
      final blurry =
          item.blurScore != null && item.blurScore! < config.blurThreshold;
      final dark =
          item.brightness != null &&
          item.brightness! < config.darkBrightnessThreshold;
      if (!blurry && !dark) {
        continue;
      }
      final reasons = <CleanupCategory>[
        if (blurry) CleanupCategory.blurry,
        if (dark) CleanupCategory.dark,
      ];
      final category = blurry ? CleanupCategory.blurry : CleanupCategory.dark;
      candidates[item.id] = CleanupCandidate(
        item: item,
        category: category,
        reasons: List<CleanupCategory>.unmodifiable(reasons),
        estimatedBytes: item.sizeBytes,
        keepReason: null,
      );
    }

    // 4. Скриншоты с таймерами (периодические серии скриншотов).
    final screenshots =
        eligible
            .where(
              (item) =>
                  !candidates.containsKey(item.id) &&
                  item.kind == GalleryMediaKind.screenshot,
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    index = 0;
    while (index < screenshots.length) {
      final run = <GalleryMediaItem>[screenshots[index]];
      final gaps = <int>[];
      var cursor = index + 1;
      while (cursor < screenshots.length) {
        final gap = screenshots[cursor].createdAt
            .difference(run.last.createdAt)
            .abs();
        if (gap > config.timerMaxInterval || gap <= Duration.zero) {
          break;
        }
        final gapMs = gap.inMilliseconds;
        if (gaps.isNotEmpty) {
          final maxGap = gaps.reduce((a, b) => a > b ? a : b);
          final minGap = gaps.reduce((a, b) => a < b ? a : b);
          final newMax = gapMs > maxGap ? gapMs : maxGap;
          final newMin = gapMs < minGap ? gapMs : minGap;
          if (newMax - newMin > config.timerIntervalTolerance.inMilliseconds) {
            break;
          }
        }
        gaps.add(gapMs);
        run.add(screenshots[cursor]);
        cursor++;
      }
      if (run.length >= config.timerMinShots) {
        final keeper = run.last;
        final candidateIds = <String>[];
        var freed = 0;
        for (final item in run) {
          if (item.id == keeper.id) {
            continue;
          }
          freed += item.sizeBytes;
          candidateIds.add(item.id);
          candidates[item.id] = CleanupCandidate(
            item: item,
            category: CleanupCategory.timerScreenshot,
            reasons: const <CleanupCategory>[CleanupCategory.timerScreenshot],
            estimatedBytes: item.sizeBytes,
            keepItemId: keeper.id,
            keepReason: 'Оставлен последний скриншот серии',
          );
        }
        groups.add(
          SmartCleanupGroup(
            category: CleanupCategory.timerScreenshot,
            keepItemId: keeper.id,
            candidateIds: List<String>.unmodifiable(candidateIds),
            estimatedBytes: freed,
            reason: 'Периодические скриншоты (${run.length} шт.)',
          ),
        );
        index = cursor;
      } else {
        index++;
      }
    }

    var candidateList = candidates.values.toList()
      ..sort((a, b) {
        final byBytes = b.estimatedBytes.compareTo(a.estimatedBytes);
        if (byBytes != 0) {
          return byBytes;
        }
        return a.item.id.compareTo(b.item.id);
      });
    var truncated = false;
    if (candidateList.length > config.maxCandidates) {
      candidateList = candidateList.sublist(0, config.maxCandidates);
      truncated = true;
    }
    final keptIds = candidateList.map((candidate) => candidate.item.id).toSet();
    final finalGroups = <SmartCleanupGroup>[];
    for (final group in groups) {
      final ids = group.candidateIds.where(keptIds.contains).toList();
      if (ids.isEmpty) {
        continue;
      }
      var groupBytes = 0;
      for (final id in ids) {
        groupBytes += candidates[id]?.estimatedBytes ?? 0;
      }
      finalGroups.add(
        SmartCleanupGroup(
          category: group.category,
          keepItemId: group.keepItemId,
          candidateIds: List<String>.unmodifiable(ids),
          estimatedBytes: groupBytes,
          reason: group.reason,
        ),
      );
    }
    var estimatedFreed = 0;
    for (final candidate in candidateList) {
      estimatedFreed += candidate.estimatedBytes;
    }
    return SmartCleanupPlan(
      id: 'cleanup-${now.millisecondsSinceEpoch}',
      generatedAt: now,
      candidates: List<CleanupCandidate>.unmodifiable(candidateList),
      groups: List<SmartCleanupGroup>.unmodifiable(finalGroups),
      estimatedFreedBytes: estimatedFreed,
      scannedItems: items.length,
      protectedSkipped: protectedSkipped,
      recentSkipped: recentSkipped,
      truncatedByLimit: truncated,
    );
  }

  /// Выполняет удаление только при явном подтверждении (`userConfirmed`).
  Future<SmartCleanupReport> execute(
    SmartCleanupPlan plan, {
    required bool userConfirmed,
  }) async {
    final now = _clock().toUtc();
    if (!userConfirmed) {
      return SmartCleanupReport(
        planId: plan.id,
        completedAt: now,
        confirmed: false,
        skippedUnconfirmed: true,
        skippedExpired: false,
        deletedCount: 0,
        freedBytes: 0,
        deletedItemIds: const <String>[],
        failedItemIds: const <String>[],
        categoryFreedBytes: const <CleanupCategory, int>{},
      );
    }
    if (config.planTtl > Duration.zero &&
        now.difference(plan.generatedAt) > config.planTtl) {
      return SmartCleanupReport(
        planId: plan.id,
        completedAt: now,
        confirmed: true,
        skippedUnconfirmed: false,
        skippedExpired: true,
        deletedCount: 0,
        freedBytes: 0,
        deletedItemIds: const <String>[],
        failedItemIds: const <String>[],
        categoryFreedBytes: const <CleanupCategory, int>{},
      );
    }
    final selected = plan.candidates.take(config.maxDeletePerRun).toList();
    final truncatedByRunLimit = plan.candidates.length > selected.length;
    var deletedCount = 0;
    var freedBytes = 0;
    final deletedIds = <String>[];
    final failedIds = <String>[];
    final categoryFreed = <CleanupCategory, int>{};
    for (final candidate in selected) {
      bool ok;
      try {
        ok = await _deleter.delete(candidate.item);
      } catch (_) {
        ok = false;
      }
      if (ok) {
        deletedCount++;
        freedBytes += candidate.item.sizeBytes;
        deletedIds.add(candidate.item.id);
        categoryFreed[candidate.category] =
            (categoryFreed[candidate.category] ?? 0) + candidate.item.sizeBytes;
      } else {
        failedIds.add(candidate.item.id);
      }
    }
    return SmartCleanupReport(
      planId: plan.id,
      completedAt: _clock().toUtc(),
      confirmed: true,
      skippedUnconfirmed: false,
      skippedExpired: false,
      deletedCount: deletedCount,
      freedBytes: freedBytes,
      deletedItemIds: List<String>.unmodifiable(deletedIds),
      failedItemIds: List<String>.unmodifiable(failedIds),
      categoryFreedBytes: Map<CleanupCategory, int>.unmodifiable(categoryFreed),
      truncatedByRunLimit: truncatedByRunLimit,
    );
  }

  /// Показывает план пользователю и удаляет только при подтверждении.
  Future<SmartCleanupReport> confirmAndExecute(
    SmartCleanupPlan plan, {
    CleanupConfirmationHandler? confirmationHandler,
  }) async {
    if (confirmationHandler == null) {
      return execute(plan, userConfirmed: false);
    }
    bool approved;
    try {
      approved = await confirmationHandler.confirm(plan);
    } catch (_) {
      approved = false;
    }
    return execute(plan, userConfirmed: approved);
  }

  static GalleryMediaItem _pickDuplicateKeeper(List<GalleryMediaItem> items) {
    final sorted = List<GalleryMediaItem>.of(items)
      ..sort((a, b) {
        final area = b.pixelArea.compareTo(a.pixelArea);
        if (area != 0) {
          return area;
        }
        final blur = (b.blurScore ?? 0).compareTo(a.blurScore ?? 0);
        if (blur != 0) {
          return blur;
        }
        final size = b.sizeBytes.compareTo(a.sizeBytes);
        if (size != 0) {
          return size;
        }
        final created = a.createdAt.compareTo(b.createdAt);
        if (created != 0) {
          return created;
        }
        return a.id.compareTo(b.id);
      });
    return sorted.first;
  }

  static GalleryMediaItem _pickSeriesKeeper(List<GalleryMediaItem> items) {
    final sorted = List<GalleryMediaItem>.of(items)
      ..sort((a, b) {
        final blur = (b.blurScore ?? 0).compareTo(a.blurScore ?? 0);
        if (blur != 0) {
          return blur;
        }
        final aBrightness = a.brightness == null
            ? 128.0
            : (a.brightness! - 128).abs().toDouble();
        final bBrightness = b.brightness == null
            ? 128.0
            : (b.brightness! - 128).abs().toDouble();
        final brightness = aBrightness.compareTo(bBrightness);
        if (brightness != 0) {
          return brightness;
        }
        final area = b.pixelArea.compareTo(a.pixelArea);
        if (area != 0) {
          return area;
        }
        final id = a.id.compareTo(b.id);
        if (id != 0) {
          return id;
        }
        return a.createdAt.compareTo(b.createdAt);
      });
    return sorted.first;
  }

  static int _hammingHex(String a, String b) {
    if (a.isEmpty || b.isEmpty) {
      return 64;
    }
    final length = a.length < b.length ? a.length : b.length;
    var distance = 0;
    for (var i = 0; i < length; i++) {
      final left = int.tryParse(a[i], radix: 16);
      final right = int.tryParse(b[i], radix: 16);
      if (left == null || right == null) {
        return 64;
      }
      var xor = left ^ right;
      while (xor != 0) {
        xor &= xor - 1;
        distance++;
      }
    }
    return distance + (a.length - length).abs() * 4;
  }
}
