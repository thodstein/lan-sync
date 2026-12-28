import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart' as enums;
import 'package:lan_sync/sync/engine/sync_engine.dart';

import 'helpers/test_services.dart';

const String _retryPrefix = '__lansync_retry__:';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServices harness;
  late SyncEngine engine;
  late AppDatabase db;

  setUp(() async {
    harness = await TestServices.create(isWindows: true);
    engine = harness.services.engine;
    db = harness.services.db;
  });

  tearDown(() async {
    await engine.dispose();
    await harness.dispose();
  });

  test('remoteQueueEntryMeta: failed, backoff и повреждённые метаданные', () {
    final base = DateTime.utc(2026, 12, 29, 12);
    RemoteQueueEntry row({
      String status = 'pending',
      String error = '',
      String payload = '{}',
      String type = 'mkdir',
    }) {
      return RemoteQueueEntry(
        id: 1,
        peerId: '',
        type: type,
        payloadJson: payload,
        createdAt: base,
        status: status,
        error: error,
      );
    }

    final failed = engine.remoteQueueEntryMeta(
      row(status: 'failed', error: 'boom'),
    );
    expect(failed.attempts, 0);
    expect(failed.nextAttemptAt, isNull);
    expect(failed.lastError, 'boom');

    final encoded =
        '$_retryPrefix${jsonEncode(<String, dynamic>{'attempts': 3, 'nextAt': 123456, 'error': 'timeout'})}';
    final meta = engine.remoteQueueEntryMeta(row(error: encoded));
    expect(meta.attempts, 3);
    expect(
      meta.nextAttemptAt,
      DateTime.fromMillisecondsSinceEpoch(123456, isUtc: true),
    );
    expect(meta.lastError, 'timeout');

    final minimal = engine.remoteQueueEntryMeta(
      row(error: '$_retryPrefix{"attempts":1}'),
    );
    expect(minimal.attempts, 1);
    expect(minimal.nextAttemptAt, isNull);
    expect(minimal.lastError, '');

    final invalidJson = engine.remoteQueueEntryMeta(
      row(error: '${_retryPrefix}not-json'),
    );
    expect(invalidJson.lastError, '${_retryPrefix}not-json');
    final wrongShape = engine.remoteQueueEntryMeta(
      row(error: '$_retryPrefix[1,2,3]'),
    );
    expect(wrongShape.lastError, '$_retryPrefix[1,2,3]');
    final plain = engine.remoteQueueEntryMeta(row(error: 'обычная ошибка'));
    expect(plain.lastError, 'обычная ошибка');
  });

  test(
    'enqueueRemoteOperation: валидация, канонизация и дедупликация',
    () async {
      await expectLater(
        engine.enqueueRemoteOperation(type: 'strange', payload: const {}),
        throwsArgumentError,
      );
      await expectLater(
        engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'a' * 201,
          payload: const {'name': 'x'},
        ),
        throwsArgumentError,
      );
      await expectLater(
        engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'bad\u0001peer',
          payload: const {'name': 'x'},
        ),
        throwsArgumentError,
      );
      await expectLater(
        engine.enqueueRemoteOperation(
          type: 'mkdir',
          payload: <String, dynamic>{'name': 'x' * (65 * 1024)},
        ),
        throwsArgumentError,
      );

      final id1 = await engine.enqueueRemoteOperation(
        type: 'mkdir',
        payload: <String, dynamic>{
          'b': 2,
          'a': <String, dynamic>{'y': 1, 'x': 2},
          'list': <dynamic>[2, 1],
          'name': 'Папка',
        },
      );
      // Другой порядок ключей даёт тот же канонический payload.
      final id2 = await engine.enqueueRemoteOperation(
        type: 'mkdir',
        payload: <String, dynamic>{
          'name': 'Папка',
          'list': <dynamic>[2, 1],
          'a': <String, dynamic>{'x': 2, 'y': 1},
          'b': 2,
        },
      );
      expect(id2, id1);
      var rows = await db.getRemoteQueueEntries();
      expect(rows, hasLength(1));
      expect(rows.single.peerId, '');
      expect(rows.single.payloadJson, contains('"a":{"x":2,"y":1}'));

      // Разный payload и статус done не блокируют постановку новой операции.
      final id3 = await engine.enqueueRemoteOperation(
        type: 'mkdir',
        payload: const <String, dynamic>{'name': 'Другая'},
      );
      expect(id3, isNot(id1));
      await db.updateRemoteQueueEntry(id1, status: 'done', error: '');
      final id4 = await engine.enqueueRemoteOperation(
        type: 'mkdir',
        payload: const <String, dynamic>{
          'name': 'Папка',
          'list': [2, 1],
          'b': 2,
          'a': {'x': 2, 'y': 1},
        },
      );
      expect(id4, isNot(id1));

      // Failed-дубликат возвращается в pending с очищенной ошибкой.
      final failedId = await db.insertRemoteQueueEntry(
        peerId: 'peer-1',
        type: 'delete',
        payloadJson: '{"relativePath":"a.txt","sha256":"abc"}',
        createdAt: DateTime.utc(2026, 12, 29),
      );
      await db.updateRemoteQueueEntry(failedId, status: 'failed', error: 'old');
      final dedup = await engine.enqueueRemoteOperation(
        peerId: ' peer-1 ',
        type: 'delete',
        payload: const <String, dynamic>{
          'sha256': 'abc',
          'relativePath': 'a.txt',
        },
      );
      expect(dedup, failedId);
      final updated = (await db.getRemoteQueueEntries()).firstWhere(
        (row) => row.id == failedId,
      );
      expect(updated.status, 'pending');
      expect(updated.error, '');

      // Повреждённый существующий payload не мешает новой операции.
      await db.insertRemoteQueueEntry(
        peerId: '',
        type: 'mkdir',
        payloadJson: '{broken',
        createdAt: DateTime.utc(2026, 12, 29),
      );
      final id5 = await engine.enqueueRemoteOperation(
        type: 'mkdir',
        payload: const <String, dynamic>{'name': 'OK'},
      );
      expect(id5, isPositive);
      rows = await db.getRemoteQueueEntries();
      expect(
        rows.where((row) => row.type == 'mkdir').length,
        greaterThanOrEqualTo(3),
      );

      // Автозапуск очереди: по умолчанию включён, false отключает.
      expect(await engine.isRemoteQueueAutoEnabled(), isTrue);
      await db.setKv(KvKeys.remoteQueueAuto, 'false');
      expect(await engine.isRemoteQueueAutoEnabled(), isFalse);
    },
  );

  test('processRemoteQueue: валидация всех типов и повреждённые строки', () async {
    Future<int> add(String type, String payloadJson) {
      return db.insertRemoteQueueEntry(
        peerId: '',
        type: type,
        payloadJson: payloadJson,
        createdAt: DateTime.utc(2026, 12, 29),
      );
    }

    final invalidCases = <({String type, String payload, String error})>[
      (
        type: 'upload',
        payload: '{}',
        error: 'Не указан локальный файл для загрузки',
      ),
      (
        type: 'upload',
        payload: '{"localPath":"a.txt","folder":"../evil"}',
        error: 'Недопустимый путь целевой папки',
      ),
      (
        type: 'download',
        payload: '{"relativePath":"../evil","sha256":"x"}',
        error: 'Недопустимый путь файла в операции скачивания',
      ),
      (type: 'mkdir', payload: '{}', error: 'Не указано имя папки'),
      (
        type: 'mkdir',
        payload: '{"name":"x","folder":"/abs"}',
        error: 'Недопустимый путь папки',
      ),
      (
        type: 'rename',
        payload: '{"relativePath":"../evil","newName":"y"}',
        error: 'Недопустимый путь файла',
      ),
      (
        type: 'rename',
        payload: '{"relativePath":"a.txt","sha256":"x"}',
        error: 'Не указано новое имя',
      ),
      (
        type: 'delete',
        payload: '{"relativePath":""}',
        error: 'Недопустимый путь файла',
      ),
      (
        type: 'rename_folder',
        payload: '{"relativePath":"../x","newName":"y"}',
        error: 'Недопустимый путь папки',
      ),
      (
        type: 'rename_folder',
        payload: '{"relativePath":"folder"}',
        error: 'Не указано новое имя папки',
      ),
      (
        type: 'delete_folder',
        payload: '{"relativePath":"../x"}',
        error: 'Недопустимый путь папки',
      ),
    ];
    for (final item in invalidCases) {
      final id = await add(item.type, item.payload);
      await engine.processRemoteQueue(ignoreBackoff: true);
      final row = (await db.getRemoteQueueEntries()).firstWhere(
        (candidate) => candidate.id == id,
      );
      expect(row.status, 'failed', reason: '${item.type}: ${item.payload}');
      expect(row.error, item.error, reason: '${item.type}: ${item.payload}');
    }

    final unknownId = await add('strange', '{}');
    final brokenId = await add('mkdir', 'not-json');
    final arrayId = await add('mkdir', '[]');
    final unknownCount = await engine.processRemoteQueue(ignoreBackoff: true);
    expect(unknownCount, 0);
    var rows = await db.getRemoteQueueEntries();
    expect(
      rows.firstWhere((r) => r.id == unknownId).error,
      'Неизвестный тип операции очереди: strange',
    );
    for (final id in <int>[brokenId, arrayId]) {
      final row = rows.firstWhere((r) => r.id == id);
      expect(row.status, 'failed');
      expect(row.error, 'Повреждённые данные операции очереди');
    }

    // Валидные операции без соединения уходят в backoff и не теряются.
    final valid = <({String type, String payload})>[
      (type: 'upload', payload: '{"localPath":"missing.txt","folder":"docs"}'),
      (type: 'download', payload: '{"relativePath":"a.txt","sha256":"x"}'),
      (type: 'mkdir', payload: '{"name":"x","folder":"docs"}'),
      (type: 'rename', payload: '{"relativePath":"a.txt","newName":"b.txt"}'),
      (type: 'delete', payload: '{"relativePath":"a.txt"}'),
      (
        type: 'rename_folder',
        payload: '{"relativePath":"docs","newName":"d2"}',
      ),
      (type: 'delete_folder', payload: '{"relativePath":"docs"}'),
    ];
    final validIds = <int>[];
    for (final item in valid) {
      validIds.add(await add(item.type, item.payload));
    }
    final processed = await engine.processRemoteQueue(ignoreBackoff: true);
    expect(processed, 0);
    final deferred = await db.getRemoteQueueEntries(status: 'pending');
    for (final id in validIds) {
      final row = deferred.firstWhere((candidate) => candidate.id == id);
      expect(row.error, startsWith(_retryPrefix));
      final meta = engine.remoteQueueEntryMeta(row);
      expect(meta.attempts, 1);
      expect(meta.lastError, contains('Нет соединения'));
      expect(meta.nextAttemptAt, isNotNull);
    }

    // Без ignoreBackoff строки в будущем не обрабатываются.
    final skipped = await engine.processRemoteQueue();
    expect(skipped, 0);
    final second = await engine.processRemoteQueue(ignoreBackoff: true);
    expect(second, 0);
    final afterSecond = await db.getRemoteQueueEntries(status: 'pending');
    final sample = afterSecond.firstWhere((r) => r.id == validIds.first);
    expect(engine.remoteQueueEntryMeta(sample).attempts, 2);

    // Достижение максимальной задержки и потолка попыток.
    final maxId = await db.insertRemoteQueueEntry(
      peerId: '',
      type: 'mkdir',
      payloadJson: '{"name":"backoff"}',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await db.updateRemoteQueueEntry(
      maxId,
      error:
          '$_retryPrefix${jsonEncode(<String, dynamic>{'attempts': 7, 'nextAt': 0, 'error': 'old'})}',
    );
    await engine.processRemoteQueue(ignoreBackoff: true);
    final maxRow = (await db.getRemoteQueueEntries()).firstWhere(
      (r) => r.id == maxId,
    );
    final maxMeta = engine.remoteQueueEntryMeta(maxRow);
    expect(maxMeta.attempts, 8);
    final diff = maxMeta.nextAttemptAt!.difference(DateTime.now().toUtc());
    expect(diff.inSeconds, inInclusiveRange(280, 310));

    final capId = await db.insertRemoteQueueEntry(
      peerId: '',
      type: 'mkdir',
      payloadJson: '{"name":"cap"}',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await db.updateRemoteQueueEntry(
      capId,
      error:
          '$_retryPrefix${jsonEncode(<String, dynamic>{'attempts': 999, 'nextAt': 0, 'error': 'old'})}',
    );
    await engine.processRemoteQueue(ignoreBackoff: true);
    final capRow = (await db.getRemoteQueueEntries()).firstWhere(
      (r) => r.id == capId,
    );
    expect(engine.remoteQueueEntryMeta(capRow).attempts, 999);
  });

  test('retry, includeFailed, счётчик, очистка и watchdog', () async {
    final id = await db.insertRemoteQueueEntry(
      peerId: 'peer-1',
      type: 'delete',
      payloadJson: '{"relativePath":"a.txt"}',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await db.updateRemoteQueueEntry(id, status: 'failed', error: 'fail');
    await db.insertRemoteQueueEntry(
      peerId: 'peer-2',
      type: 'mkdir',
      payloadJson: '{"name":"x"}',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    expect(await engine.pendingRemoteQueueCount(), 1);
    expect(await engine.pendingRemoteQueueCount(peerId: 'peer-2'), 1);
    expect(await engine.pendingRemoteQueueCount(peerId: '  '), 1);
    expect(await engine.pendingRemoteQueueCount(peerId: 'none'), 0);

    expect(await engine.retryRemoteQueueEntry(9999), isFalse);
    expect(await engine.retryRemoteQueueEntry(id, runNow: false), isTrue);
    var row = (await db.getRemoteQueueEntries()).firstWhere((r) => r.id == id);
    expect(row.status, 'pending');
    expect(row.error, '');

    // Параллельный вызов: второй возвращает 0, пока первый обрабатывает.
    final results = await Future.wait(<Future<int>>[
      engine.processRemoteQueue(ignoreBackoff: true),
      engine.processRemoteQueue(ignoreBackoff: true),
    ]);
    expect(results, contains(0));

    // includeFailed сбрасывает failed и пытается выполнить (без соединения).
    await db.updateRemoteQueueEntry(id, status: 'failed', error: 'old');
    final done = await engine.processRemoteQueue(
      includeFailed: true,
      peerId: 'peer-1',
    );
    expect(done, 0);
    row = (await db.getRemoteQueueEntries()).firstWhere((r) => r.id == id);
    expect(row.error, startsWith(_retryPrefix));

    // retry runNow обрабатывает строку немедленно.
    final retryNow = await engine.retryRemoteQueueEntry(id);
    expect(retryNow, isFalse);
    row = (await db.getRemoteQueueEntries()).firstWhere((r) => r.id == id);
    expect(engine.remoteQueueEntryMeta(row).attempts, greaterThanOrEqualTo(1));

    await engine.clearRemoteQueue(peerId: 'peer-2');
    final remaining = await db.getRemoteQueueEntries();
    expect(remaining.any((r) => r.peerId == 'peer-2'), isFalse);
    expect(remaining.any((r) => r.peerId == 'peer-1'), isTrue);
    await engine.clearRemoteQueue();
    expect(await db.getRemoteQueueEntries(), isEmpty);

    expect(await engine.clearFinishedTransfers(), 0);
    await engine.clearTransferHistory();
    expect(await engine.runWatchdogCheck(), isFalse);
    engine.pause();
    expect(engine.isPaused, isTrue);
    expect(await engine.runWatchdogCheck(), isFalse);
    engine.resume();
    expect(engine.isPaused, isFalse);
    expect(await engine.runWatchdogCheck(), isFalse);
    await engine.cancelCurrentSync();
    expect(engine.snapshot.phase, enums.EnginePhase.idle);
    expect(engine.snapshot.lastError, isNull);
    expect(await engine.retryTransfer('missing'), isFalse);
  });
}
