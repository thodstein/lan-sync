import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/rules/device_sync_overrides.dart';

SyncRule _rule({
  required int id,
  required String category,
  bool enabled = true,
  String direction = 'bidirectional',
}) {
  return SyncRule(
    id: id,
    category: category,
    sourcePath: '',
    targetSubpath: '',
    direction: direction,
    enabled: enabled,
    syncDeletions: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeviceSyncOverrides (хранилище)', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('пустое хранилище и битый JSON возвращают пустую карту', () async {
      expect(await DeviceSyncOverrides.load(db), isEmpty);

      await db.setKv(KvKeys.deviceSyncOverrides, '{broken json');
      expect(await DeviceSyncOverrides.load(db), isEmpty);

      await db.setKv(KvKeys.deviceSyncOverrides, '[1, 2, 3]');
      expect(await DeviceSyncOverrides.load(db), isEmpty);

      await db.setKv(
        KvKeys.deviceSyncOverrides,
        '{"dev-1": "oops", "": {"documents": {"enabled": false}}, '
        '"dev-2": {"photos": {"enabled": "yes"}, "videos": 42}}',
      );
      final loaded = await DeviceSyncOverrides.load(db);
      expect(loaded, isEmpty);
    });

    test('setOverride мержит поля, категории и устройства', () async {
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'documents',
        enabled: false,
      );
      var loaded = await DeviceSyncOverrides.load(db);
      expect(loaded['dev-1']!['documents']!.enabled, isFalse);
      expect(loaded['dev-1']!['documents']!.direction, isNull);

      // Указано только направление — enabled сохраняется из прежней записи.
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'documents',
        direction: 'pcToPhone',
      );
      loaded = await DeviceSyncOverrides.load(db);
      expect(loaded['dev-1']!['documents']!.enabled, isFalse);
      expect(loaded['dev-1']!['documents']!.direction, 'pcToPhone');

      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'photos',
        enabled: true,
        direction: 'phoneToPc',
      );
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-2',
        'videos',
        enabled: false,
      );
      loaded = await DeviceSyncOverrides.load(db);
      expect(loaded.keys.toSet(), <String>{'dev-1', 'dev-2'});
      expect(
        loaded['dev-1']!['photos'],
        const DeviceCategoryOverride(enabled: true, direction: 'phoneToPc'),
      );
      expect(loaded['dev-2']!['videos']!.enabled, isFalse);
      expect(loaded['dev-2']!['videos']!.direction, isNull);

      final raw = await db.getKv(KvKeys.deviceSyncOverrides);
      expect(raw, isNotNull);
      expect(raw, contains('dev-1'));
      expect(raw, contains('pcToPhone'));
      expect(raw, contains('phoneToPc'));
    });

    test('оба null удаляют категорию, пустое устройство и KV-ключ', () async {
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'documents',
        enabled: false,
      );
      await DeviceSyncOverrides.setOverride(db, 'dev-1', 'documents');
      expect(await DeviceSyncOverrides.load(db), isEmpty);
      expect(await db.getKv(KvKeys.deviceSyncOverrides), isNull);

      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'documents',
        enabled: false,
      );
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'photos',
        enabled: true,
      );
      await DeviceSyncOverrides.setOverride(db, 'dev-1', 'documents');
      final loaded = await DeviceSyncOverrides.load(db);
      expect(loaded.keys.toList(), <String>['dev-1']);
      expect(loaded['dev-1']!.keys.toList(), <String>['photos']);
    });

    test('clearOverride, clearDevice и пустые идентификаторы', () async {
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'documents',
        enabled: false,
      );
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-1',
        'photos',
        direction: 'phoneToPc',
      );
      await DeviceSyncOverrides.setOverride(
        db,
        'dev-2',
        'videos',
        enabled: false,
      );

      await DeviceSyncOverrides.clearOverride(db, 'dev-1', 'documents');
      var loaded = await DeviceSyncOverrides.load(db);
      expect(loaded['dev-1']!.containsKey('documents'), isFalse);
      expect(loaded['dev-1']!.containsKey('photos'), isTrue);

      await DeviceSyncOverrides.clearOverride(db, 'dev-1', 'photos');
      loaded = await DeviceSyncOverrides.load(db);
      expect(loaded.containsKey('dev-1'), isFalse);
      expect(loaded.containsKey('dev-2'), isTrue);

      await DeviceSyncOverrides.clearDevice(db, 'dev-2');
      expect(await DeviceSyncOverrides.load(db), isEmpty);
      expect(await db.getKv(KvKeys.deviceSyncOverrides), isNull);

      await DeviceSyncOverrides.setOverride(
        db,
        '   ',
        'documents',
        enabled: true,
      );
      await DeviceSyncOverrides.setOverride(db, 'dev-3', '   ', enabled: true);
      await DeviceSyncOverrides.clearOverride(db, 'missing', 'documents');
      await DeviceSyncOverrides.clearDevice(db, 'missing');
      expect(await DeviceSyncOverrides.load(db), isEmpty);
    });

    test('DeviceCategoryOverride toJson/fromJson и равенство', () async {
      const full = DeviceCategoryOverride(
        enabled: true,
        direction: 'bidirectional',
      );
      expect(DeviceCategoryOverride.fromJson(full.toJson()), full);
      expect(full.toJson().keys.toSet(), <String>{'enabled', 'direction'});

      const onlyEnabled = DeviceCategoryOverride(enabled: false);
      expect(
        DeviceCategoryOverride.fromJson(onlyEnabled.toJson()),
        onlyEnabled,
      );
      expect(onlyEnabled.toJson().containsKey('direction'), isFalse);

      const empty = DeviceCategoryOverride();
      expect(empty.isEmpty, isTrue);
      expect(empty.toJson(), isEmpty);
      expect(
        DeviceCategoryOverride.fromJson(<String, dynamic>{
          'enabled': 'yes',
          'direction': 42,
        }).isEmpty,
        isTrue,
      );
      expect(
        DeviceCategoryOverride.fromJson(<String, dynamic>{
          'direction': '  phoneToPc  ',
        }),
        const DeviceCategoryOverride(direction: 'phoneToPc'),
      );
    });
  });

  group('DeviceSyncOverrides.applyToRules', () {
    test(
      'переопределяет enabled/direction и не мутирует исходные правила',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final original = <SyncRule>[
            _rule(
              id: 1,
              category: 'documents',
              enabled: true,
              direction: 'bidirectional',
            ),
            _rule(
              id: 2,
              category: 'photos',
              enabled: true,
              direction: 'phoneToPc',
            ),
            _rule(
              id: 3,
              category: 'videos',
              enabled: true,
              direction: 'bidirectional',
            ),
          ];
          await DeviceSyncOverrides.setOverride(
            db,
            'dev-1',
            'documents',
            enabled: false,
          );
          await DeviceSyncOverrides.setOverride(
            db,
            'dev-1',
            'photos',
            direction: 'pcToPhone',
          );
          await DeviceSyncOverrides.setOverride(
            db,
            'dev-1',
            'videos',
            enabled: false,
            direction: 'phoneToPc',
          );

          final overrides = await DeviceSyncOverrides.load(db);
          final applied = DeviceSyncOverrides.applyToRules(
            original,
            'dev-1',
            overrides,
          );

          expect(applied.length, 3);
          expect(applied[0].enabled, isFalse);
          expect(applied[0].direction, 'bidirectional');
          expect(applied[1].enabled, isTrue);
          expect(applied[1].direction, 'pcToPhone');
          expect(applied[2].enabled, isFalse);
          expect(applied[2].direction, 'phoneToPc');

          // Исходный список и объекты правил не изменены.
          expect(original[0].enabled, isTrue);
          expect(original[0].direction, 'bidirectional');
          expect(original[1].enabled, isTrue);
          expect(original[1].direction, 'phoneToPc');
          expect(original[2].enabled, isTrue);
          expect(original[2].direction, 'bidirectional');
          expect(original.length, 3);
          expect(identical(applied, original), isFalse);
        } finally {
          await db.close();
        }
      },
    );

    test('неизвестное устройство, null и пустые overrides не меняют правила', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final rules = <SyncRule>[
          _rule(
            id: 1,
            category: 'documents',
            enabled: true,
            direction: 'bidirectional',
          ),
        ];
        await DeviceSyncOverrides.setOverride(
          db,
          'dev-1',
          'documents',
          enabled: false,
        );
        final overrides = await DeviceSyncOverrides.load(db);

        final other = DeviceSyncOverrides.applyToRules(
          rules,
          'dev-2',
          overrides,
        );
        expect(other.single.enabled, isTrue);
        expect(other.single.direction, 'bidirectional');
        expect(identical(other, rules), isFalse);

        final none = DeviceSyncOverrides.applyToRules(rules, 'dev-1', null);
        expect(none.single.enabled, isTrue);

        final empty = DeviceSyncOverrides.applyToRules(
          rules,
          'dev-1',
          const <String, DeviceCategoryOverride>{},
        );
        expect(empty.single.enabled, isTrue);

        // Категория без переопределения остаётся как есть.
        final partial = DeviceSyncOverrides.applyToRules(
          rules,
          'dev-1',
          <String, Map<String, DeviceCategoryOverride>>{
            'dev-1': <String, DeviceCategoryOverride>{
              'photos': const DeviceCategoryOverride(enabled: false),
            },
          },
        );
        expect(partial.single.enabled, isTrue);
        expect(partial.single.direction, 'bidirectional');

        // Плоская карта переопределений одного устройства тоже поддерживается.
        final flat = DeviceSyncOverrides.applyToRules(
          rules,
          'ignored',
          const <String, DeviceCategoryOverride>{
            'documents': DeviceCategoryOverride(enabled: false),
          },
        );
        expect(flat.single.enabled, isFalse);
        expect(rules.single.enabled, isTrue);
      } finally {
        await db.close();
      }
    });

    test('правила из БД: override применяется только в памяти', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.ensureCategoryRule(FileCategory.documents);
        await db.ensureCategoryRule(FileCategory.photos);
        final stored = await db.getRules();
        await DeviceSyncOverrides.setOverride(
          db,
          'dev-9',
          'documents',
          enabled: false,
          direction: 'pcToPhone',
        );
        final applied = DeviceSyncOverrides.applyToRules(
          stored,
          'dev-9',
          await DeviceSyncOverrides.load(db),
        );
        final docApplied = applied.firstWhere(
          (rule) => rule.category == 'documents',
        );
        final photosApplied = applied.firstWhere(
          (rule) => rule.category == 'photos',
        );
        expect(docApplied.enabled, isFalse);
        expect(docApplied.direction, 'pcToPhone');
        expect(photosApplied.enabled, isTrue);

        final fresh = await db.getRules();
        final docStored = fresh.firstWhere(
          (rule) => rule.category == 'documents',
        );
        expect(docStored.enabled, isTrue);
        expect(docStored.direction, 'bidirectional');
        // Исходный список, полученный до применения, тоже не изменён.
        expect(
          stored.firstWhere((rule) => rule.category == 'documents').enabled,
          isTrue,
        );
      } finally {
        await db.close();
      }
    });
  });
}
