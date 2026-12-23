import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/background_tasks.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/transfer_tuning.dart';

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > timeout) {
      fail('Условие не выполнено за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Производительность v3.0: адаптивный чанк и пул', () {
    test('adaptiveChunkSize учитывает скорость, границы и размер файла', () {
      expect(
        adaptiveChunkSize(totalBytes: 10 * 1024 * 1024, speedBytesPerSec: 0),
        256 * 1024,
      );
      expect(
        adaptiveChunkSize(
          totalBytes: 10 * 1024 * 1024,
          speedBytesPerSec: 1024 * 1024,
        ),
        512 * 1024,
      );
      expect(
        adaptiveChunkSize(
          totalBytes: 10 * 1024 * 1024,
          speedBytesPerSec: 100 * 1024 * 1024,
        ),
        4 * 1024 * 1024,
      );
      expect(
        adaptiveChunkSize(totalBytes: 10 * 1024 * 1024, speedBytesPerSec: 1024),
        64 * 1024,
      );
      expect(adaptiveChunkSize(totalBytes: 1024, speedBytesPerSec: 1024), 1024);
      // Некорректные границы нормализуются.
      expect(
        adaptiveChunkSize(
          totalBytes: 10 * 1024 * 1024,
          speedBytesPerSec: 1024 * 1024,
          minChunk: 1024 * 1024,
          maxChunk: 1024,
        ),
        1024 * 1024,
      );
    });

    test('adaptiveTransferChunkSize ограничен протокольными границами', () {
      expect(
        adaptiveTransferChunkSize(fileSize: 1024, speedBytesPerSec: 0),
        minTransferChunkSize,
      );
      expect(
        adaptiveTransferChunkSize(
          fileSize: 100 * 1024 * 1024,
          speedBytesPerSec: 1024 * 1024,
        ),
        512 * 1024,
      );
      expect(
        adaptiveTransferChunkSize(
          fileSize: 100 * 1024 * 1024,
          speedBytesPerSec: 100 * 1024 * 1024,
        ),
        maxTransferChunkSize,
      );
      expect(
        adaptiveTransferChunkSize(
          fileSize: 10 * 1024 * 1024,
          speedBytesPerSec: 10,
        ),
        minTransferChunkSize,
      );
    });

    test('zero-copy разбор кадра чанка разделяет буфер без копирования', () {
      final frame = LanSyncProtocol.encodeChunkFrame(
        <String, dynamic>{
          'transferId': 't-1',
          'index': 0,
          'offset': 0,
          'length': 4,
        },
        <int>[1, 2, 3, 4],
      );
      final decoded = LanSyncProtocol.decodeChunkFrame(frame);
      expect(decoded, isNotNull);
      expect(decoded!.header['transferId'], 't-1');
      expect(decoded.data, <int>[1, 2, 3, 4]);
      // Представление (view) разделяет память с исходным буфером кадра.
      frame[frame.length - 1] = 9;
      expect(decoded.data.last, 9);
    });

    test(
      'BackgroundWorkerPool ограничивает параллелизм и закрывается',
      () async {
        final pool = BackgroundWorkerPool(concurrency: 2, maxQueue: 8);
        Future<int> slow(int value) => pool.run(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return value;
        });
        final futures = <Future<int>>[slow(1), slow(2), slow(3)];
        await _waitFor(() => pool.waitingTasks >= 1);
        expect(pool.activeTasks, 2);
        expect(pool.waitingTasks, 1);
        final results = await Future.wait(futures);
        expect(results, <int>[1, 2, 3]);
        expect(pool.activeTasks, 0);
        expect(pool.waitingTasks, 0);
        await pool.close();
        await expectLater(pool.run(() async => 4), throwsA(isA<StateError>()));
      },
    );

    test('BackgroundWorkerPool переполнение очереди отклоняется', () async {
      final pool = BackgroundWorkerPool(concurrency: 1, maxQueue: 1);
      Future<int> slow(int value) => pool.run(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return value;
      });
      final first = slow(1);
      final second = slow(2);
      await _waitFor(() => pool.waitingTasks >= 1);
      await expectLater(pool.run(() async => 3), throwsA(isA<StateError>()));
      expect(await first, 1);
      expect(await second, 2);
      await pool.close();
    });
  });

  group('Производительность v3.0: бенчмарки (санити-пороги)', () {
    test('хеширование и gzip 2 МБ в фоновых изолятах', () async {
      final temp = await Directory.systemTemp.createTemp('lansync_bench_');
      try {
        final random = Random(1234);
        final bytes = Uint8List.fromList(
          List<int>.generate(2 * 1024 * 1024, (i) => i % 64),
        );
        final file = File('${temp.path}/bench.bin');
        await file.writeAsBytes(bytes, flush: true);

        final watch = Stopwatch()..start();
        final sha = await sha256FileInBackground(file.path);
        expect(sha, crypto.sha256.convert(bytes).toString());
        final plainText = Uint8List.fromList(
          utf8.encode(
            List<String>.generate(
              40000,
              (i) => 'line $i LAN Sync benchmark',
            ).join('\n'),
          ),
        );
        final compressed = await compressChunkInBackground(plainText);
        expect(compressed.compressed, isTrue);
        final restored = await decompressChunkInBackground(compressed.data);
        expect(restored.length, plainText.length);
        watch.stop();
        // Печатаем метрики в лог CI (без жёстких требований к скорости).
        // ignore: avoid_print
        print(
          'BENCH hash+gzip ${plainText.length ~/ 1024} KB: '
          '${watch.elapsedMilliseconds} ms',
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
        // Шум для проверки, что Random используется (иначе анализатор ругается).
        expect(random.nextInt(2), anyOf(0, 1));
      } finally {
        await temp.delete(recursive: true);
      }
    });

    test('индексированные запросы Drift на 2000 записях', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        for (var i = 0; i < 2000; i++) {
          await db.upsertIndexEntry(
            relativePath: 'documents/2026/12/file_$i.txt',
            absolutePath: '/tmp/file_$i.txt',
            category: i.isEven ? 'documents' : 'photos',
            size: i,
            modifiedAt: DateTime.utc(2026, 12, 24, 6, i % 60),
            sha256: 'hash_$i',
            syncState: i % 10 == 0 ? 'pending' : 'synced',
          );
        }
        final watch = Stopwatch()..start();
        final rows = await db.getAllIndexEntries();
        final pending = rows.where((r) => r.syncState == 'pending').length;
        final docs = rows.where((r) => r.category == 'documents').length;
        watch.stop();
        expect(rows.length, 2000);
        expect(pending, 200);
        expect(docs, 1000);
        // ignore: avoid_print
        print('BENCH index 2000 rows scan: ${watch.elapsedMilliseconds} ms');
        expect(watch.elapsed, lessThan(const Duration(seconds: 10)));

        final indexes =
            (await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type='index' "
                      "AND name LIKE 'idx_%'",
                    )
                    .get())
                .map((row) => '${row.data['name']}')
                .toSet();
        expect(indexes, contains('idx_file_index_rel_cat'));
        expect(indexes, contains('idx_file_index_state'));
      } finally {
        await db.close();
      }
    });
  });
}
