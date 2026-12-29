import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';

class _FakeGallerySource implements GalleryMediaSource {
  _FakeGallerySource(this.items);

  List<GalleryMediaItem> items;
  int calls = 0;

  @override
  Future<List<GalleryMediaItem>> listItems() async {
    calls++;
    return items;
  }
}

class _FakeDeleter implements MediaDeleter {
  final List<String> deletedIds = <String>[];
  final Set<String> failingIds = <String>{};
  int calls = 0;

  @override
  Future<bool> delete(GalleryMediaItem item) async {
    calls++;
    if (failingIds.contains(item.id)) {
      return false;
    }
    deletedIds.add(item.id);
    return true;
  }
}

class _FakeConfirmation implements CleanupConfirmationHandler {
  _FakeConfirmation(this.approve);

  bool approve;
  final List<SmartCleanupPlan> plans = <SmartCleanupPlan>[];
  Object? error;

  @override
  Future<bool> confirm(SmartCleanupPlan plan) async {
    plans.add(plan);
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return approve;
  }
}

GalleryMediaItem _item(
  String id, {
  required DateTime createdAt,
  int sizeBytes = 1000,
  GalleryMediaKind kind = GalleryMediaKind.photo,
  int width = 1920,
  int height = 1080,
  String contentHash = '',
  String perceptualHash = '',
  double? blurScore,
  double? brightness,
  bool isFavorite = false,
  bool isProtected = false,
  String appLabel = '',
}) {
  return GalleryMediaItem(
    id: id,
    path: '/gallery/$id.jpg',
    sizeBytes: sizeBytes,
    createdAt: createdAt,
    kind: kind,
    width: width,
    height: height,
    contentHash: contentHash,
    perceptualHash: perceptualHash,
    blurScore: blurScore,
    brightness: brightness,
    isFavorite: isFavorite,
    isProtected: isProtected,
    appLabel: appLabel,
  );
}

void main() {
  final now = DateTime.utc(2026, 6, 1, 12);
  final old = now.subtract(const Duration(days: 10));

  List<GalleryMediaItem> buildGallery() {
    final timerStart = now.subtract(const Duration(days: 2));
    final burst = now.subtract(const Duration(days: 5));
    return <GalleryMediaItem>[
      // Дубликаты: лучшая копия dup1 (разрешение), dupFav защищён.
      _item(
        'dup1',
        createdAt: old,
        sizeBytes: 5000,
        width: 4000,
        height: 3000,
        contentHash: 'hash-dup',
        blurScore: 150,
        brightness: 120,
      ),
      _item(
        'dup2',
        createdAt: old,
        sizeBytes: 4000,
        width: 2000,
        height: 1500,
        contentHash: 'hash-dup',
        blurScore: 200,
        brightness: 120,
      ),
      _item(
        'dupFav',
        createdAt: old,
        sizeBytes: 1000,
        width: 1000,
        height: 1000,
        contentHash: 'hash-dup',
        isFavorite: true,
        blurScore: 200,
        brightness: 120,
      ),
      // Серия из 4 похожих кадров: оставляем самый резкий ser1.
      _item(
        'ser1',
        createdAt: burst,
        sizeBytes: 3000,
        perceptualHash: 'ffffffffffffffff',
        blurScore: 200,
        brightness: 120,
      ),
      _item(
        'ser2',
        createdAt: burst.add(const Duration(milliseconds: 400)),
        sizeBytes: 3000,
        perceptualHash: 'fffffffffffffffe',
        blurScore: 80,
        brightness: 120,
      ),
      _item(
        'ser3',
        createdAt: burst.add(const Duration(milliseconds: 900)),
        sizeBytes: 3000,
        perceptualHash: 'fffffffffffffffd',
        blurScore: 150,
        brightness: 120,
      ),
      _item(
        'ser4',
        createdAt: burst.add(const Duration(milliseconds: 1400)),
        sizeBytes: 3000,
        perceptualHash: 'fffffffffffffffc',
        blurScore: 50,
        brightness: 120,
      ),
      // Размытый одиночный кадр.
      _item(
        'blur1',
        createdAt: old,
        sizeBytes: 1500,
        blurScore: 20,
        brightness: 120,
      ),
      // Тёмный одиночный кадр.
      _item(
        'dark1',
        createdAt: old,
        sizeBytes: 1400,
        blurScore: 300,
        brightness: 10,
      ),
      // И размытый, и тёмный.
      _item(
        'blurdark',
        createdAt: old,
        sizeBytes: 1600,
        blurScore: 30,
        brightness: 15,
      ),
      // Периодические скриншоты с таймером (каждые 10 сек).
      _item(
        'shot0',
        createdAt: timerStart,
        sizeBytes: 100,
        kind: GalleryMediaKind.screenshot,
        blurScore: 250,
        brightness: 120,
      ),
      _item(
        'shot1',
        createdAt: timerStart.add(const Duration(seconds: 10)),
        sizeBytes: 200,
        kind: GalleryMediaKind.screenshot,
        blurScore: 250,
        brightness: 120,
      ),
      _item(
        'shot2',
        createdAt: timerStart.add(const Duration(seconds: 20)),
        sizeBytes: 300,
        kind: GalleryMediaKind.screenshot,
        blurScore: 250,
        brightness: 120,
      ),
      _item(
        'shot3',
        createdAt: timerStart.add(const Duration(seconds: 30)),
        sizeBytes: 400,
        kind: GalleryMediaKind.screenshot,
        blurScore: 250,
        brightness: 120,
      ),
      // Защищённые и свежие размытые кадры удалять нельзя.
      _item(
        'favBlur',
        createdAt: old,
        sizeBytes: 1200,
        blurScore: 10,
        brightness: 120,
        isFavorite: true,
      ),
      _item(
        'protBlur',
        createdAt: old,
        sizeBytes: 1200,
        blurScore: 5,
        brightness: 120,
        isProtected: true,
      ),
      _item(
        'recentBlur',
        createdAt: now.subtract(const Duration(hours: 1)),
        sizeBytes: 1200,
        blurScore: 10,
        brightness: 120,
      ),
      _item(
        'good1',
        createdAt: old,
        sizeBytes: 2500,
        blurScore: 300,
        brightness: 128,
      ),
    ];
  }

  group('Smart Cleanup', () {
    test(
      'кандидаты: дубли, серии, размытые, тёмные, таймеры; лимиты и защита',
      () async {
        final items = buildGallery();
        final source = _FakeGallerySource(items);
        final deleter = _FakeDeleter();
        final service = SmartCleanupService(
          source: source,
          deleter: deleter,
          clock: () => now,
        );
        final plan = await service.scan();
        expect(source.calls, 1);
        expect(plan.scannedItems, items.length);
        expect(plan.protectedSkipped, 3);
        expect(plan.recentSkipped, 1);
        final counts = plan.candidateCounts;
        expect(counts[CleanupCategory.duplicate], 1);
        expect(counts[CleanupCategory.series], 3);
        expect(counts[CleanupCategory.blurry], 2);
        expect(counts[CleanupCategory.dark], 1);
        expect(counts[CleanupCategory.timerScreenshot], 3);
        expect(plan.candidates, hasLength(10));

        final ids = plan.candidates
            .map((candidate) => candidate.item.id)
            .toSet();
        expect(ids, isNot(contains('dup1')));
        expect(ids, isNot(contains('dupFav')));
        expect(ids, isNot(contains('ser1')));
        expect(ids, isNot(contains('shot3')));
        expect(ids, isNot(contains('favBlur')));
        expect(ids, isNot(contains('protBlur')));
        expect(ids, isNot(contains('recentBlur')));
        expect(ids, isNot(contains('good1')));

        final duplicate = plan.candidates.firstWhere(
          (candidate) => candidate.item.id == 'dup2',
        );
        expect(duplicate.category, CleanupCategory.duplicate);
        expect(duplicate.keepItemId, 'dup1');
        expect(duplicate.estimatedBytes, 4000);

        for (final id in <String>['ser2', 'ser3', 'ser4']) {
          final candidate = plan.candidates.firstWhere(
            (item) => item.item.id == id,
          );
          expect(candidate.category, CleanupCategory.series);
          expect(candidate.keepItemId, 'ser1');
        }
        final blur = plan.candidates.firstWhere(
          (candidate) => candidate.item.id == 'blur1',
        );
        expect(blur.category, CleanupCategory.blurry);
        expect(blur.reasons, <CleanupCategory>[CleanupCategory.blurry]);
        final blurDark = plan.candidates.firstWhere(
          (candidate) => candidate.item.id == 'blurdark',
        );
        expect(blurDark.category, CleanupCategory.blurry);
        expect(
          blurDark.reasons,
          containsAll(<CleanupCategory>[
            CleanupCategory.blurry,
            CleanupCategory.dark,
          ]),
        );
        final dark = plan.candidates.firstWhere(
          (candidate) => candidate.item.id == 'dark1',
        );
        expect(dark.category, CleanupCategory.dark);
        for (final id in <String>['shot0', 'shot1', 'shot2']) {
          final candidate = plan.candidates.firstWhere(
            (item) => item.item.id == id,
          );
          expect(candidate.category, CleanupCategory.timerScreenshot);
          expect(candidate.keepItemId, 'shot3');
        }

        var expectedFreed = 0;
        for (final candidate in plan.candidates) {
          expectedFreed += candidate.estimatedBytes;
        }
        expect(plan.estimatedFreedBytes, expectedFreed);
        expect(
          plan.estimatedFreedBytes,
          4000 + 9000 + 1500 + 1600 + 1400 + 600,
        );

        final duplicateGroup = plan.groups.firstWhere(
          (group) => group.category == CleanupCategory.duplicate,
        );
        expect(duplicateGroup.keepItemId, 'dup1');
        expect(duplicateGroup.candidateIds, <String>['dup2']);
        expect(duplicateGroup.estimatedBytes, 4000);
        final seriesGroup = plan.groups.firstWhere(
          (group) => group.category == CleanupCategory.series,
        );
        expect(seriesGroup.keepItemId, 'ser1');
        expect(seriesGroup.candidateIds, hasLength(3));
        final timerGroup = plan.groups.firstWhere(
          (group) => group.category == CleanupCategory.timerScreenshot,
        );
        expect(timerGroup.keepItemId, 'shot3');
        expect(timerGroup.candidateIds, <String>['shot0', 'shot1', 'shot2']);
        expect(jsonEncode(plan.toJson()), contains('estimatedFreedBytes'));

        final limited = SmartCleanupService(
          source: _FakeGallerySource(items),
          deleter: _FakeDeleter(),
          config: const SmartCleanupConfig(maxCandidates: 2),
          clock: () => now,
        );
        final limitedPlan = await limited.scan();
        expect(limitedPlan.candidates, hasLength(2));
        expect(limitedPlan.truncatedByLimit, isTrue);
        expect(
          limitedPlan.estimatedFreedBytes,
          limitedPlan.candidates.fold<int>(
            0,
            (sum, candidate) => sum + candidate.estimatedBytes,
          ),
        );
        for (final group in limitedPlan.groups) {
          expect(group.candidateIds, isNotEmpty);
        }
      },
    );

    test('подтверждение, удаление, отчёт и лимит удаления за запуск', () async {
      final items = buildGallery();
      final source = _FakeGallerySource(items);
      final deleter = _FakeDeleter();
      final service = SmartCleanupService(
        source: source,
        deleter: deleter,
        clock: () => now,
      );
      final plan = await service.scan();

      final unconfirmed = await service.execute(plan, userConfirmed: false);
      expect(unconfirmed.confirmed, isFalse);
      expect(unconfirmed.skippedUnconfirmed, isTrue);
      expect(unconfirmed.deletedCount, 0);
      expect(unconfirmed.freedBytes, 0);
      expect(deleter.calls, 0);
      expect(deleter.deletedIds, isEmpty);

      final denied = _FakeConfirmation(false);
      final deniedReport = await service.confirmAndExecute(
        plan,
        confirmationHandler: denied,
      );
      expect(denied.plans, hasLength(1));
      expect(deniedReport.skippedUnconfirmed, isTrue);
      expect(deleter.calls, 0);

      final approved = _FakeConfirmation(true);
      final report = await service.confirmAndExecute(
        plan,
        confirmationHandler: approved,
      );
      expect(report.confirmed, isTrue);
      expect(report.skippedUnconfirmed, isFalse);
      expect(report.deletedCount, plan.candidates.length);
      expect(report.freedBytes, plan.estimatedFreedBytes);
      expect(report.failedItemIds, isEmpty);
      expect(
        deleter.deletedIds.toSet(),
        plan.candidates.map((candidate) => candidate.item.id).toSet(),
      );
      expect(report.categoryFreedBytes[CleanupCategory.duplicate], 4000);
      expect(report.categoryFreedBytes[CleanupCategory.series], 9000);
      expect(report.categoryFreedBytes[CleanupCategory.timerScreenshot], 600);
      expect(jsonEncode(report.toJson()), contains('categoryFreedBytes'));

      final failingDeleter = _FakeDeleter()..failingIds.add('dark1');
      final failingService = SmartCleanupService(
        source: _FakeGallerySource(items),
        deleter: failingDeleter,
        clock: () => now,
      );
      final failed = await failingService.execute(plan, userConfirmed: true);
      expect(failed.deletedCount, plan.candidates.length - 1);
      expect(failed.failedItemIds, <String>['dark1']);
      expect(failed.freedBytes, plan.estimatedFreedBytes - 1400);

      final throwingConfirm = _FakeConfirmation(true)
        ..error = StateError('диалог недоступен');
      final throwService = SmartCleanupService(
        source: _FakeGallerySource(items),
        deleter: _FakeDeleter(),
        clock: () => now,
      );
      final thrown = await throwService.confirmAndExecute(
        plan,
        confirmationHandler: throwingConfirm,
      );
      expect(thrown.skippedUnconfirmed, isTrue);
      expect(thrown.deletedCount, 0);

      final oneDeleter = _FakeDeleter();
      final oneService = SmartCleanupService(
        source: _FakeGallerySource(items),
        deleter: oneDeleter,
        config: const SmartCleanupConfig(maxDeletePerRun: 1),
        clock: () => now,
      );
      final onePlan = await oneService.scan();
      final oneReport = await oneService.confirmAndExecute(
        onePlan,
        confirmationHandler: _FakeConfirmation(true),
      );
      expect(oneReport.truncatedByRunLimit, isTrue);
      expect(oneReport.deletedCount, 1);
      expect(oneDeleter.deletedIds, <String>[onePlan.candidates.first.item.id]);

      var lateNow = now;
      final lateService = SmartCleanupService(
        source: _FakeGallerySource(items),
        deleter: _FakeDeleter(),
        clock: () => lateNow,
      );
      final latePlan = await lateService.scan();
      lateNow = now.add(const Duration(minutes: 31));
      final expired = await lateService.execute(latePlan, userConfirmed: true);
      expect(expired.skippedExpired, isTrue);
      expect(expired.deletedCount, 0);
      expect(expired.freedBytes, 0);
    });

    test(
      'границы: короткие серии и неритмичные скриншоты не трогаются',
      () async {
        final base = now.subtract(const Duration(days: 3));
        final items = <GalleryMediaItem>[
          _item(
            'pair1',
            createdAt: base,
            blurScore: 300,
            brightness: 120,
            perceptualHash: 'ffffffffffffffff',
          ),
          _item(
            'pair2',
            createdAt: base.add(const Duration(milliseconds: 300)),
            blurScore: 300,
            brightness: 120,
            perceptualHash: 'ffffffffffffffff',
          ),
          _item(
            'irr0',
            createdAt: base,
            sizeBytes: 100,
            kind: GalleryMediaKind.screenshot,
            blurScore: 250,
            brightness: 120,
          ),
          _item(
            'irr1',
            createdAt: base.add(const Duration(seconds: 10)),
            sizeBytes: 100,
            kind: GalleryMediaKind.screenshot,
            blurScore: 250,
            brightness: 120,
          ),
          _item(
            'irr2',
            createdAt: base.add(const Duration(seconds: 30)),
            sizeBytes: 100,
            kind: GalleryMediaKind.screenshot,
            blurScore: 250,
            brightness: 120,
          ),
          _item(
            'irr3',
            createdAt: base.add(const Duration(seconds: 70)),
            sizeBytes: 100,
            kind: GalleryMediaKind.screenshot,
            blurScore: 250,
            brightness: 120,
          ),
          // Ровно на пороге — не считается размытым/тёмным.
          _item('threshold', createdAt: base, blurScore: 100, brightness: 25),
        ];
        final service = SmartCleanupService(
          source: _FakeGallerySource(items),
          deleter: _FakeDeleter(),
          clock: () => now,
        );
        final plan = await service.scan();
        expect(plan.candidates, isEmpty);
        expect(plan.estimatedFreedBytes, 0);
        expect(plan.scannedItems, items.length);
      },
    );
  });
}
