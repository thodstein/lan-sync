import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart' as enums;
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/core/rules/rule_automation_service.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';

class _Clock {
  _Clock(this.now);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

Future<ChatMessageRow> _insertChat(
  AppDatabase db, {
  required String id,
  bool outgoing = false,
  String kind = 'text',
  String body = 'hello',
  String senderName = 'Phone',
  String peerId = 'peer-1',
  String groupId = '',
  String attachmentName = '',
}) async {
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: id,
      body: body,
      sentAt: DateTime.utc(2026, 12, 24, 6),
      peerId: Value(peerId),
      senderName: Value(senderName),
      outgoing: Value(outgoing),
      kind: Value(kind),
      groupId: Value(groupId),
      attachmentName: Value(attachmentName),
    ),
  );
  return (await db.getChatMessage(id))!;
}

AutomationRule _rule(
  String id,
  AutomationRuleType type,
  AutomationRuleAction action, {
  String name = 'Правило',
  bool enabled = true,
  String cron = '',
  String message = '',
  String devicePattern = '',
  String platform = '',
  String scriptPath = '',
  String scriptArgs = '',
  int cooldown = 0,
  String chatKind = '',
  String ssidPattern = '',
  String pattern = '',
}) {
  return AutomationRule(
    id: id,
    name: name,
    type: type,
    action: action,
    enabled: enabled,
    cronExpression: cron,
    message: message,
    devicePattern: devicePattern,
    platform: platform,
    scriptPath: scriptPath,
    scriptArgs: scriptArgs,
    cooldownSeconds: cooldown,
    chatEventKind: chatKind,
    ssidPattern: ssidPattern,
    pattern: pattern,
  );
}

void main() {
  group('Rules Engine 3.0: модели и cron', () {
    test('обратная совместимость JSON, copyWith и шаблоны', () {
      final old = AutomationRule.fromJson(<String, dynamic>{
        'id': 'old-1',
        'name': 'Старое',
        'type': 'schedule',
        'action': 'pause',
        'daysMask': 5,
        'startMinute': 60,
        'endMinute': 120,
      });
      expect(old.type, AutomationRuleType.schedule);
      expect(old.action, AutomationRuleAction.pause);
      expect(old.cronExpression, '');
      expect(old.cooldownSeconds, 0);
      expect(old.chatEventKind, '');

      final unknown = AutomationRule.fromJson(<String, dynamic>{
        'id': 'u',
        'type': 'nonsense',
        'action': 'nonsense',
      });
      expect(unknown.type, AutomationRuleType.schedule);
      expect(unknown.action, AutomationRuleAction.pause);

      final rich = _rule(
        'r1',
        AutomationRuleType.cron,
        AutomationRuleAction.sendChat,
        cron: '*/15 9-17 * * 1-5',
        message: 'Привет',
        cooldown: 30,
        chatKind: 'group',
      );
      final roundTrip = AutomationRule.fromJson(rich.toJson());
      expect(roundTrip.type, AutomationRuleType.cron);
      expect(roundTrip.action, AutomationRuleAction.sendChat);
      expect(roundTrip.cronExpression, '*/15 9-17 * * 1-5');
      expect(roundTrip.message, 'Привет');
      expect(roundTrip.cooldownSeconds, 30);
      expect(roundTrip.chatEventKind, 'group');
      final copied = rich.copyWith(name: 'Новое', enabled: false);
      expect(copied.name, 'Новое');
      expect(copied.enabled, isFalse);
      expect(copied.cronExpression, rich.cronExpression);

      final templates = RulesEngine(db: AppDatabase(NativeDatabase.memory()))
          .templates();
      expect(templates.any((r) => r.type == AutomationRuleType.cron), isTrue);
      expect(
        templates.any((r) => r.type == AutomationRuleType.deviceConnected),
        isTrue,
      );
      expect(
        templates.where((r) => r.type == AutomationRuleType.chatEvent),
        isNotEmpty,
      );
      expect(templates.map((r) => r.id).toSet().length, templates.length);
    });

    test(
      'старые правила автосинхронизации/фильтров работают как раньше',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final engine = RulesEngine(db: db);
          final night = AutomationRule.fromJson(
            engine.templates().firstWhere((r) => r.id == 'tpl-night').toJson(),
          );
          final decision = engine.evaluateAutoSyncRules(
            <AutomationRule>[night],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 23 * 60 + 30,
              ssid: 'Home',
              trustedNetwork: true,
            ),
          );
          expect(decision.allowed, isFalse);
          await engine.saveRules(<AutomationRule>[
            _rule(
              'n1',
              AutomationRuleType.deviceConnected,
              AutomationRuleAction.pause,
            ),
            _rule(
              'f1',
              AutomationRuleType.filter,
              AutomationRuleAction.skip,
              pattern: '*.tmp',
            ),
          ]);
          final loaded = await engine.loadRules();
          expect(
            engine
                .evaluateAutoSyncFromDb(
                  const SyncRuleContext(
                    weekday: 1,
                    minuteOfDay: 600,
                    ssid: 'Home',
                    trustedNetwork: true,
                  ),
                  rules: loaded,
                )
                .then((d) => d.allowed),
            completion(isTrue),
          );
          expect(
            engine.shouldSkipFile(
              loaded,
              const FileRuleContext(
                peerName: 'Phone',
                peerPlatform: 'android',
                relativePath: 'documents/a.tmp',
              ),
            ),
            isTrue,
          );
          expect(
            engine.allowsPeer(
              loaded,
              const FileRuleContext(peerName: 'Phone', peerPlatform: 'android'),
            ),
            isTrue,
          );
        } finally {
          await db.close();
        }
      },
    );

    test('CronExpression: разбор, шаги, списки, воскресенье, ошибки', () {
      final every = CronExpression.parse('* * * * *');
      expect(every.matches(DateTime(2026, 12, 24, 6, 17)), isTrue);
      expect(every.matches(DateTime(2026, 12, 24, 6, 0)), isTrue);

      final work = CronExpression.parse('*/15 9-17 * * 1-5');
      expect(work.matches(DateTime(2026, 12, 24, 9, 0)), isTrue);
      expect(work.matches(DateTime(2026, 12, 24, 17, 45)), isTrue);
      expect(work.matches(DateTime(2026, 12, 24, 17, 30)), isTrue);
      expect(work.matches(DateTime(2026, 12, 24, 17, 31)), isFalse);
      expect(work.matches(DateTime(2026, 12, 24, 8, 45)), isFalse);
      // 2026-12-27 — воскресенье.
      expect(work.matches(DateTime(2026, 12, 27, 10, 0)), isFalse);
      // 2026-12-28 — понедельник.
      expect(work.matches(DateTime(2026, 12, 28, 10, 0)), isTrue);

      final sunday = CronExpression.parse('0 3 * * 0');
      expect(sunday.matches(DateTime(2026, 12, 27, 3, 0)), isTrue);
      expect(sunday.matches(DateTime(2026, 12, 28, 3, 0)), isFalse);
      final sunday7 = CronExpression.parse('0 3 * * 7');
      expect(sunday7.matches(DateTime(2026, 12, 27, 3, 0)), isTrue);

      final list = CronExpression.parse('5,10,20-22 1,2 1,15 1,6 *');
      expect(list.matches(DateTime(2026, 1, 15, 2, 21)), isTrue);
      expect(list.matches(DateTime(2026, 1, 15, 2, 21, 0)), isTrue);
      expect(list.matches(DateTime(2026, 1, 14, 2, 21)), isFalse);

      expect(CronExpression.validate('0 9 * * *'), isNull);
      for (final bad in <String>[
        '',
        '0 9 * *',
        '0 9 * * * *',
        '60 9 * * *',
        '0 24 * * *',
        '0 9 0 * *',
        '0 9 * 13 *',
        '0 9 * * 8',
        '*/0 9 * * *',
        'abc 9 * * *',
      ]) {
        expect(CronExpression.validate(bad), isNotNull, reason: bad);
      }
    });
  });

  group('Rules Engine 3.0: триггеры и действия', () {
    late AppDatabase db;
    late _Clock clock;
    late RulesEngine engine;
    final notifications = <({String title, String body})>[];
    final findCalls = <({String? peerId, String? peerName, String? pattern})>[];
    final chatCalls = <({String text, String? peerId, String? pattern})>[];
    final clipboardCalls = <String>[];
    var syncCalls = 0;
    var cleanupCalls = 0;
    var notifyResult = true;
    var findResult = true;
    Object? cleanupError;
    final scriptCalls = <RuleScriptInvocation>[];
    RuleScriptResult scriptResult = const RuleScriptResult(
      ok: true,
      exitCode: 0,
    );

    Future<RuleAutomationService> build({
      bool isWindows = true,
      Future<bool> Function({
        required String title,
        required String body,
        int id,
      })?
      notify,
      bool withCallbacks = true,
    }) async {
      return RuleAutomationService(
        db: db,
        clock: clock.call,
        notify:
            notify ??
            (withCallbacks
                ? ({
                    required String title,
                    required String body,
                    int id = 0,
                  }) async {
                    notifications.add((title: title, body: body));
                    return notifyResult;
                  }
                : null),
        findDevice: withCallbacks
            ? ({
                String? peerId,
                String? peerName,
                String? devicePattern,
              }) async {
                findCalls.add((
                  peerId: peerId,
                  peerName: peerName,
                  pattern: devicePattern,
                ));
                return findResult;
              }
            : null,
        syncNow: withCallbacks
            ? () async {
                syncCalls++;
              }
            : null,
        sendChat: withCallbacks
            ? (String text, {String? peerId, String? devicePattern}) async {
                chatCalls.add((
                  text: text,
                  peerId: peerId,
                  pattern: devicePattern,
                ));
              }
            : null,
        sendClipboard: withCallbacks
            ? (String text) async {
                clipboardCalls.add(text);
              }
            : null,
        cleanup: withCallbacks
            ? () async {
                cleanupCalls++;
                if (cleanupError != null) {
                  throw cleanupError!;
                }
                return 'Очищено файлов: 2';
              }
            : null,
        isWindowsProvider: () => isWindows,
        scriptRunner: (invocation) async {
          scriptCalls.add(invocation);
          return scriptResult;
        },
      );
    }

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      clock = _Clock(DateTime.utc(2026, 12, 24, 6));
      engine = RulesEngine(db: db, clock: clock.call);
      notifications.clear();
      findCalls.clear();
      chatCalls.clear();
      clipboardCalls.clear();
      syncCalls = 0;
      cleanupCalls = 0;
      notifyResult = true;
      findResult = true;
      cleanupError = null;
      scriptCalls.clear();
      scriptResult = const RuleScriptResult(ok: true, exitCode: 0);
    });

    tearDown(() async {
      await db.close();
    });

    test('deviceConnected: подключение, фильтры, pollConnections', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          'd1',
          AutomationRuleType.deviceConnected,
          AutomationRuleAction.notify,
          name: 'Телефон подключён',
          devicePattern: 'Pixel*',
          platform: 'android',
          message: 'Pixel на связи',
        ),
      ]);
      final service = await build();
      try {
        await service.handleNetworkChanged('Home'); // не влияет
        final ids = <String>{'peer-1'};
        final poll = RuleAutomationService(
          db: db,
          clock: clock.call,
          notify: service.notify,
          connectionIdsProvider: () async => ids,
        );
        await poll.pollConnections();
        expect(notifications, isEmpty);
        ids.add('peer-2');
        await poll.pollConnections();
        expect(notifications, isEmpty); // нет имени/платформы → не совпало
        service.handleDeviceConnected(
          'peer-3',
          peerName: 'Pixel 8',
          platform: 'android',
        );
        await service.waitForEvents();
        expect(notifications.length, 1);
        expect(notifications.single.title, 'Телефон подключён');
        expect(notifications.single.body, 'Pixel на связи');
        service.handleDeviceConnected(
          'peer-4',
          peerName: 'Desktop',
          platform: 'windows',
        );
        await service.waitForEvents();
        expect(notifications.length, 1);
        await poll.dispose();
      } finally {
        await service.dispose();
      }
    });

    test(
      'networkChanged: первый опрос без события, смена SSID и шаблон',
      () async {
        await engine.saveRules(<AutomationRule>[
          _rule(
            'n1',
            AutomationRuleType.networkChanged,
            AutomationRuleAction.notify,
            name: 'Смена сети',
            ssidPattern: 'Office*',
          ),
        ]);
        final service = await build();
        try {
          final ssids = <String?>['Home'];
          final poll = RuleAutomationService(
            db: db,
            clock: clock.call,
            notify: service.notify,
            ssidProvider: () async => ssids.single,
          );
          await poll.pollNetwork();
          expect(notifications, isEmpty);
          ssids[0] = 'Office-5G';
          await poll.pollNetwork();
          await poll.waitForEvents();
          expect(notifications.length, 1);
          expect(notifications.single.body, contains('Office-5G'));
          // Повтор того же SSID — не событие.
          await poll.pollNetwork();
          await poll.waitForEvents();
          expect(notifications.length, 1);
          // Другой SSID не подходит под шаблон.
          ssids[0] = 'Cafe';
          await poll.pollNetwork();
          await poll.waitForEvents();
          expect(notifications.length, 1);
          // Явный вызов.
          await service.handleNetworkChanged('Office-2');
          expect(notifications.length, 2);
          await service.handleNetworkChanged('');
          expect(notifications.length, 2);
          await poll.dispose();
        } finally {
          await service.dispose();
        }
      },
    );

    test('syncCompleted: прямой вызов и поток состояний движка', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          's1',
          AutomationRuleType.syncCompleted,
          AutomationRuleAction.notify,
          message: 'Готово',
        ),
      ]);
      final states = StreamController<SyncEngineSnapshot>.broadcast();
      final service = RuleAutomationService(
        db: db,
        clock: clock.call,
        notify:
            ({required String title, required String body, int id = 0}) async {
              notifications.add((title: title, body: body));
              return true;
            },
        engineStates: states.stream,
        cronTickInterval: const Duration(hours: 1),
        connectionPollInterval: const Duration(hours: 1),
        networkPollInterval: const Duration(hours: 1),
      );
      try {
        service.start();
        states.add(const SyncEngineSnapshot(phase: enums.EnginePhase.idle));
        await service.waitForEvents();
        expect(notifications, isEmpty);
        states.add(const SyncEngineSnapshot(phase: enums.EnginePhase.syncing));
        states.add(const SyncEngineSnapshot(phase: enums.EnginePhase.idle));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await service.waitForEvents();
        expect(notifications.length, 1);
        await service.handleSyncCompleted();
        expect(notifications.length, 2);
      } finally {
        await service.dispose();
        await states.close();
      }
    });

    test('chatEvent: фильтры kind/group/outgoing и sendChat из тела', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          'c1',
          AutomationRuleType.chatEvent,
          AutomationRuleAction.notify,
          name: 'Любое сообщение',
          message: 'Новое сообщение',
        ),
        _rule(
          'c2',
          AutomationRuleType.chatEvent,
          AutomationRuleAction.notify,
          name: 'Только вложения',
          chatKind: 'attachment',
          message: 'Пришло вложение',
        ),
        _rule(
          'c3',
          AutomationRuleType.chatEvent,
          AutomationRuleAction.notify,
          name: 'Только группы',
          chatKind: 'group',
          message: 'Сообщение в группе',
        ),
        _rule(
          'c4',
          AutomationRuleType.chatEvent,
          AutomationRuleAction.sendChat,
          name: 'Переслать текст',
        ),
      ]);
      final service = await build();
      try {
        final text = await _insertChat(
          db,
          id: 'm1',
          body: 'Привет',
          senderName: 'Pixel',
        );
        await service.handleChatEvent(text);
        expect(notifications.length, 1);
        expect(chatCalls.length, 1);
        expect(chatCalls.single.text, 'Привет');
        expect(chatCalls.single.peerId, 'peer-1');
        expect(chatCalls.single.pattern, 'Pixel');

        final outgoing = await _insertChat(
          db,
          id: 'm2',
          body: 'Исходящее',
          outgoing: true,
        );
        await service.handleChatEvent(outgoing);
        expect(notifications.length, 1);

        final file = await _insertChat(
          db,
          id: 'm3',
          kind: 'file',
          body: '',
          attachmentName: 'doc.pdf',
        );
        await service.handleChatEvent(file);
        expect(notifications.length, 3);
        expect(notifications.map((n) => n.title), contains('Только вложения'));

        final group = await _insertChat(
          db,
          id: 'm4',
          body: 'Всем привет',
          groupId: 'g1',
        );
        await service.handleChatEvent(group);
        expect(notifications.length, 5);
        expect(notifications.map((n) => n.title), contains('Только группы'));
        expect(
          notifications.where((n) => n.title == 'Только группы').length,
          1,
        );
      } finally {
        await service.dispose();
      }
    });

    test('cron: срабатывание в минуту, без дублей, следующий слот', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          'cr1',
          AutomationRuleType.cron,
          AutomationRuleAction.notify,
          cron: '0 9 * * *',
          message: 'Доброе утро',
        ),
        _rule(
          'cr2',
          AutomationRuleType.cron,
          AutomationRuleAction.notify,
          enabled: false,
          cron: '* * * * *',
        ),
        _rule(
          'cr3',
          AutomationRuleType.cron,
          AutomationRuleAction.notify,
          cron: 'invalid',
        ),
      ]);
      final service = await build();
      try {
        await service.evaluateCron(DateTime(2026, 12, 24, 9));
        expect(notifications.length, 1);
        expect(notifications.single.body, 'Доброе утро');
        // Повтор в ту же минуту не дублирует.
        await service.evaluateCron(DateTime(2026, 12, 24, 9, 0, 30));
        expect(notifications.length, 1);
        // Другая минута — не совпадает.
        await service.evaluateCron(DateTime(2026, 12, 24, 9, 1));
        expect(notifications.length, 1);
        // Следующий день — снова срабатывает.
        await service.evaluateCron(DateTime(2026, 12, 25, 9, 0));
        expect(notifications.length, 2);
      } finally {
        await service.dispose();
      }
    });

    test(
      'действия notify/findDevice/syncNow/sendChat/sendClipboard/cleanup',
      () async {
        await engine.saveRules(<AutomationRule>[
          _rule(
            'a1',
            AutomationRuleType.deviceConnected,
            AutomationRuleAction.findDevice,
            name: 'Найти',
            devicePattern: 'Pixel*',
          ),
          _rule(
            'a2',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.syncNow,
            name: 'Синк',
          ),
          _rule(
            'a3',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.sendClipboard,
            name: 'Буфер',
            message: 'Текст в буфер',
          ),
          _rule(
            'a4',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.cleanup,
            name: 'Очистка',
          ),
          _rule(
            'a5',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.notify,
            name: 'Пустое уведомление',
          ),
        ]);
        final service = await build();
        try {
          service.handleDeviceConnected(
            'peer-7',
            peerName: 'Pixel 8',
            platform: 'android',
          );
          await service.waitForEvents();
          expect(findCalls.length, 1);
          expect(findCalls.single.peerId, 'peer-7');
          expect(findCalls.single.pattern, 'Pixel*');

          await service.handleSyncCompleted();
          expect(syncCalls, 1);
          expect(cleanupCalls, 1);
          expect(clipboardCalls, ['Текст в буфер']);
          expect(notifications.length, 1);
          expect(notifications.single.body, 'Синхронизация завершена');

          final history = await service.loadHistory();
          expect(
            history.any((h) => h.action == 'findDevice' && h.status == 'ok'),
            isTrue,
          );
          expect(
            history.any((h) => h.action == 'syncNow' && h.status == 'ok'),
            isTrue,
          );
          expect(
            history.any(
              (h) => h.action == 'cleanup' && h.message.contains('2'),
            ),
            isTrue,
          );
        } finally {
          await service.dispose();
        }
      },
    );

    test(
      'ошибка действия пишется в историю, остальные правила продолжают',
      () async {
        notifyResult = false;
        cleanupError = StateError('disk');
        await engine.saveRules(<AutomationRule>[
          _rule(
            'e1',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.notify,
            name: 'Плохое уведомление',
            message: 'x',
          ),
          _rule(
            'e2',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.cleanup,
            name: 'Плохая очистка',
          ),
          _rule(
            'e3',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.syncNow,
            name: 'Хороший синк',
          ),
        ]);
        final service = await build();
        try {
          await service.handleSyncCompleted();
          expect(syncCalls, 1);
          final history = await service.loadHistory();
          expect(
            history
                .where((h) => h.status == 'error')
                .map((h) => h.ruleId)
                .toSet(),
            containsAll(<String>{'e1', 'e2'}),
          );
          expect(
            history.any((h) => h.ruleId == 'e3' && h.status == 'ok'),
            isTrue,
          );
        } finally {
          await service.dispose();
        }
      },
    );

    test('отсутствие обработчика → skipped/error в истории', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          'sk1',
          AutomationRuleType.syncCompleted,
          AutomationRuleAction.notify,
        ),
      ]);
      final service = await build(withCallbacks: false);
      try {
        await service.handleSyncCompleted();
        final history = await service.loadHistory();
        expect(history.single.status, 'skipped');
        expect(history.single.ruleId, 'sk1');
      } finally {
        await service.dispose();
      }
    });

    test(
      'runScript: только Windows, явное разрешение, аргументы без shell',
      () async {
        final script = 'C:\\Scripts\\morning.ps1';
        await engine.saveRules(<AutomationRule>[
          _rule(
            'sc1',
            AutomationRuleType.cron,
            AutomationRuleAction.runScript,
            cron: '* * * * *',
            scriptPath: script,
            scriptArgs: '"--flag value" simple',
          ),
        ]);
        final linux = await build(isWindows: false);
        try {
          await linux.evaluateCron(DateTime(2026, 12, 24, 6));
          expect(scriptCalls, isEmpty);
          final history = await linux.loadHistory();
          expect(history.single.status, 'error');
          expect(history.single.message, contains('Windows'));
        } finally {
          await linux.dispose();
        }

        clock.advance(const Duration(minutes: 1));
        final windows = await build(isWindows: true);
        try {
          // Без явного разрешения скрипт не запускается.
          await windows.evaluateCron(DateTime(2026, 12, 24, 6, 1));
          expect(scriptCalls, isEmpty);
          expect((await windows.loadHistory()).first.status, 'error');

          // Разрешение нормализуется и сохраняется.
          await engine.approveScript(script);
          expect(await engine.isScriptApproved(script), isTrue);
          expect((await engine.loadApprovedScripts()).length, 1);
          clock.advance(const Duration(minutes: 1));
          await windows.evaluateCron(DateTime(2026, 12, 24, 6, 2));
          expect(scriptCalls.length, 1);
          expect(scriptCalls.single.ruleId, 'sc1');
          expect(scriptCalls.single.args, <String>['--flag value', 'simple']);
          expect((await windows.loadHistory()).first.status, 'ok');

          // Ошибка выполнения скрипта → error в истории.
          scriptResult = const RuleScriptResult(
            ok: false,
            exitCode: 2,
            error: 'boom',
          );
          clock.advance(const Duration(minutes: 1));
          await windows.evaluateCron(DateTime(2026, 12, 24, 6, 3));
          expect(scriptCalls.length, 2);
          final entry = (await windows.loadHistory()).first;
          expect(entry.status, 'error');
          expect(entry.message, contains('код 2'));

          // Отзыв разрешения блокирует запуск.
          await engine.revokeScript(script);
          expect(await engine.isScriptApproved(script), isFalse);
          clock.advance(const Duration(minutes: 1));
          await windows.evaluateCron(DateTime(2026, 12, 24, 6, 4));
          expect(scriptCalls.length, 2);
        } finally {
          await windows.dispose();
        }
      },
    );

    test('cooldown пропускает повторное срабатывание до истечения', () async {
      await engine.saveRules(<AutomationRule>[
        _rule(
          'cd1',
          AutomationRuleType.networkChanged,
          AutomationRuleAction.notify,
          message: 'cooldown',
          cooldown: 60,
        ),
      ]);
      final service = await build();
      try {
        await service.handleNetworkChanged('A');
        expect(notifications.length, 1);
        clock.advance(const Duration(seconds: 30));
        await service.handleNetworkChanged('B');
        expect(notifications.length, 1);
        clock.advance(const Duration(seconds: 31));
        await service.handleNetworkChanged('C');
        expect(notifications.length, 2);
      } finally {
        await service.dispose();
      }
    });

    test('история: лимит 100, новые первыми, битый JSON, очистка', () async {
      final service = await build();
      try {
        for (var i = 0; i < 105; i++) {
          await engine.recordHistory(
            RuleHistoryEntry(
              id: 'h$i',
              ruleId: 'r',
              ruleName: 'R',
              trigger: 'manual',
              action: 'notify',
              status: 'ok',
              message: 'm$i',
              at: i,
            ),
          );
        }
        final history = await service.loadHistory();
        expect(history.length, RulesEngine.maxHistoryEntries);
        expect(history.first.id, 'h104');
        expect(history.any((e) => e.id == 'h0'), isFalse);

        await service.clearHistory();
        expect(await service.loadHistory(), isEmpty);
        await db.setKv(KvKeys.automationHistory, '{broken');
        expect(await service.loadHistory(), isEmpty);
      } finally {
        await service.dispose();
      }
    });
  });
}
