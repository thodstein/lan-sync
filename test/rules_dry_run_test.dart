import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/rules/rule_automation_service.dart';
import 'package:lan_sync/core/rules/rule_webhook_client.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';

class _DryRunWebhookTransport implements RuleWebhookTransport {
  int calls = 0;

  @override
  Future<RuleWebhookHttpResponse> send({
    required Uri url,
    required InternetAddress address,
    required String method,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
    required int maxResponseBytes,
  }) async {
    calls++;
    return const RuleWebhookHttpResponse(statusCode: 204);
  }
}

AutomationRule _rule({
  String id = 'r1',
  String name = 'Правило',
  AutomationRuleType type = AutomationRuleType.cron,
  AutomationRuleAction action = AutomationRuleAction.notify,
  bool enabled = true,
  String cronExpression = '30 9 * * *',
  String ssidPattern = '',
  String devicePattern = '',
  String platform = '',
  String message = '',
  String scriptPath = '',
  int cooldownSeconds = 0,
  String chatEventKind = '',
  int startMinute = -1,
  int endMinute = -1,
  int daysMask = 127,
  String category = '',
  String pattern = '',
  int minSizeMb = 0,
  int maxSizeMb = 0,
  bool requireTrusted = false,
  String webhookUrl = '',
  String webhookMethod = 'POST',
}) {
  return AutomationRule(
    id: id,
    name: name,
    type: type,
    action: action,
    enabled: enabled,
    cronExpression: cronExpression,
    ssidPattern: ssidPattern,
    devicePattern: devicePattern,
    platform: platform,
    message: message,
    scriptPath: scriptPath,
    cooldownSeconds: cooldownSeconds,
    chatEventKind: chatEventKind,
    startMinute: startMinute,
    endMinute: endMinute,
    daysMask: daysMask,
    category: category,
    pattern: pattern,
    minSizeMb: minSizeMb,
    maxSizeMb: maxSizeMb,
    requireTrusted: requireTrusted,
    webhookUrl: webhookUrl,
    webhookMethod: webhookMethod,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late DateTime fixedNow;
  var notificationCalls = 0;

  RuleAutomationService makeService({
    bool isWindows = false,
    RuleWebhookClient? webhookClient,
  }) {
    return RuleAutomationService(
      db: db,
      clock: () => fixedNow,
      webhookClient: webhookClient,
      notify:
          ({
            required String title,
            required String body,
            int id = 48721,
          }) async {
            notificationCalls++;
            return true;
          },
      findDevice: ({
        String? peerId,
        String? peerName,
        String? devicePattern,
      }) async => true,
      syncNow: () async {},
      sendChat: (String text, {String? peerId, String? devicePattern}) async {},
      sendClipboard: (String text) async {},
      cleanup: () async => 'ok',
      isWindowsProvider: () => isWindows,
    );
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    fixedNow = DateTime(2026, 12, 26, 9, 30);
    notificationCalls = 0;
  });

  tearDown(() async {
    await db.close();
  });

  test('cron: совпадение, несовпадение и ближайшее срабатывание', () async {
    final service = makeService();
    try {
      final match = await service.dryRunRule(_rule());
      expect(match.valid, isTrue);
      expect(match.wouldTriggerNow, isTrue);
      expect(match.statusLabel, 'Сработает сейчас');
      expect(match.steps.join('\n'), contains('совпадает с cron'));

      final noMatch = await service.dryRunRule(
        _rule(cronExpression: '0 3 * * *'),
      );
      expect(noMatch.valid, isTrue);
      expect(noMatch.wouldTriggerNow, isFalse);
      expect(noMatch.statusLabel, 'Сейчас не сработает');
      expect(
        noMatch.steps.join('\n'),
        contains('Ближайшее срабатывание: 27.12 03:00'),
      );
    } finally {
      await service.dispose();
    }
  });

  test('cron: некорректное выражение и cooldown вне диапазона', () async {
    final service = makeService();
    try {
      final invalid = await service.dryRunRule(
        _rule(cronExpression: '99 99 * *'),
      );
      expect(invalid.valid, isFalse);
      expect(invalid.errors, isNotEmpty);
      expect(invalid.summary, contains('ошибки'));

      final badCooldown = await service.dryRunRule(
        _rule(cooldownSeconds: 5000),
      );
      expect(badCooldown.valid, isFalse);
      expect(badCooldown.errors.join(), contains('3600'));
    } finally {
      await service.dispose();
    }
  });

  test('deviceConnected: текущие подключения, пусто и маска', () async {
    final service = makeService();
    try {
      final matched = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.deviceConnected,
          devicePattern: 'phone-*',
        ),
        connectedPeerIds: <String>{'phone-1', 'pc-2'},
      );
      expect(matched.valid, isTrue);
      expect(matched.wouldTriggerNow, isTrue);
      expect(matched.steps.join(), contains('1 подключённых'));

      final noMatch = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.deviceConnected,
          devicePattern: 'tablet-*',
        ),
        connectedPeerIds: <String>{'phone-1'},
      );
      expect(noMatch.wouldTriggerNow, isFalse);

      final empty = await service.dryRunRule(
        _rule(type: AutomationRuleType.deviceConnected),
        connectedPeerIds: const <String>{},
      );
      expect(empty.wouldTriggerNow, isFalse);

      final platform = await service.dryRunRule(
        _rule(type: AutomationRuleType.deviceConnected, platform: 'android'),
        connectedPeerIds: <String>{'phone-1'},
      );
      expect(platform.valid, isTrue);
      expect(platform.wouldTriggerNow, isNull);
      expect(platform.steps.join(), contains('платформа'));

      final noProvider = await service.dryRunRule(
        _rule(type: AutomationRuleType.deviceConnected),
      );
      expect(noProvider.warnings, isNotEmpty);
      expect(noProvider.wouldTriggerNow, isNull);
    } finally {
      await service.dispose();
    }
  });

  test('networkChanged: текущая сеть и провайдер', () async {
    final service = makeService();
    try {
      final match = await service.dryRunRule(
        _rule(type: AutomationRuleType.networkChanged, ssidPattern: 'Home*'),
        currentSsid: 'HomeWiFi',
      );
      expect(match.valid, isTrue);
      expect(match.wouldTriggerNow, isTrue);

      final noMatch = await service.dryRunRule(
        _rule(type: AutomationRuleType.networkChanged, ssidPattern: 'Office*'),
        currentSsid: 'HomeWiFi',
      );
      expect(noMatch.wouldTriggerNow, isFalse);
      expect(noMatch.steps.join(), contains('не совпадает'));

      final unknown = await service.dryRunRule(
        _rule(type: AutomationRuleType.networkChanged),
      );
      expect(unknown.wouldTriggerNow, isNull);
      expect(unknown.warnings, isNotEmpty);
    } finally {
      await service.dispose();
    }
  });

  test('syncCompleted, chatEvent и выключенное правило', () async {
    final service = makeService();
    try {
      final sync = await service.dryRunRule(
        _rule(type: AutomationRuleType.syncCompleted),
      );
      expect(sync.valid, isTrue);
      expect(sync.wouldTriggerNow, isNull);
      expect(sync.steps.join(), contains('завершении синхронизации'));

      final chat = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.chatEvent,
          message: 'Ответ',
          devicePattern: 'Pixel*',
        ),
      );
      expect(chat.valid, isTrue);
      expect(chat.wouldTriggerNow, isNull);
      expect(chat.steps.join(), contains('Pixel*'));

      final badKind = await service.dryRunRule(
        _rule(type: AutomationRuleType.chatEvent, chatEventKind: 'weird'),
      );
      expect(badKind.valid, isFalse);

      final chatSendNoText = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.chatEvent,
          action: AutomationRuleAction.sendChat,
        ),
      );
      expect(chatSendNoText.valid, isTrue);

      final cronSendChat = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.cron,
          action: AutomationRuleAction.sendChat,
          message: 'Текст',
        ),
      );
      // cron — событийный триггер, действие sendChat для него поддерживается.
      expect(cronSendChat.valid, isTrue);
      expect(cronSendChat.errors, isEmpty);

      final disabled = await service.dryRunRule(_rule(enabled: false));
      expect(disabled.valid, isTrue);
      expect(disabled.wouldTriggerNow, isFalse);
      expect(disabled.steps.join(), contains('выключено'));
    } finally {
      await service.dispose();
    }
  });

  test('валидация legacy-правил и обязательных полей действия', () async {
    final service = makeService();
    try {
      final emptyName = await service.dryRunRule(_rule(name: '  '));
      expect(emptyName.valid, isFalse);

      final legacyWithEventAction = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.notify,
        ),
      );
      expect(legacyWithEventAction.valid, isFalse);

      final eventWithLegacyAction = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.cron,
          action: AutomationRuleAction.pause,
        ),
      );
      expect(eventWithLegacyAction.valid, isFalse);

      final validSchedule = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.pause,
          startMinute: 600,
          endMinute: 1200,
        ),
      );
      expect(validSchedule.valid, isTrue);
      expect(validSchedule.wouldTriggerNow, isNull);

      final badWindow = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.pause,
          startMinute: 600,
        ),
      );
      expect(badWindow.valid, isTrue);
      expect(badWindow.warnings, isNotEmpty);

      final tooHighWindow = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.pause,
          startMinute: 1500,
          endMinute: 1501,
        ),
      );
      expect(tooHighWindow.valid, isFalse);

      final networkEmpty = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.network,
          action: AutomationRuleAction.pause,
        ),
      );
      expect(networkEmpty.valid, isFalse);

      final networkTrusted = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.network,
          action: AutomationRuleAction.pause,
          requireTrusted: true,
        ),
      );
      expect(networkTrusted.valid, isTrue);

      final deviceEmpty = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.device,
          action: AutomationRuleAction.skip,
        ),
      );
      expect(deviceEmpty.valid, isFalse);

      final filterEmpty = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
        ),
      );
      expect(filterEmpty.valid, isFalse);

      final filterBadRange = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          minSizeMb: 10,
          maxSizeMb: 2,
        ),
      );
      expect(filterBadRange.valid, isFalse);

      final filterValid = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          pattern: '*.tmp',
          minSizeMb: 1,
          maxSizeMb: 10,
        ),
      );
      expect(filterValid.valid, isTrue);

      final clipboardEmpty = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.sendClipboard,
        ),
      );
      expect(clipboardEmpty.valid, isFalse);
      expect(clipboardEmpty.errors.join(), contains('буфера обмена'));

      final clipboardOk = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.sendClipboard,
          message: 'готово',
        ),
      );
      expect(clipboardOk.valid, isTrue);
    } finally {
      await service.dispose();
    }
  });

  test('runScript: платформа, пустой путь, разрешение и шаги', () async {
    final linuxService = makeService(isWindows: false);
    try {
      final notWindows = await linuxService.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.runScript,
          scriptPath: r'C:\scripts\backup.ps1',
        ),
      );
      expect(notWindows.valid, isFalse);
      expect(notWindows.errors.join(), contains('Windows'));
    } finally {
      await linuxService.dispose();
    }

    final windowsService = makeService(isWindows: true);
    try {
      final emptyPath = await windowsService.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.runScript,
        ),
      );
      expect(emptyPath.valid, isFalse);

      const scriptPath = r'C:\scripts\backup.ps1';
      final unapproved = await windowsService.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.runScript,
          scriptPath: scriptPath,
        ),
      );
      expect(unapproved.valid, isFalse);
      expect(unapproved.errors.join(), contains('не разрешён'));

      await RulesEngine(db: db).approveScript(scriptPath);
      final approved = await windowsService.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.runScript,
          scriptPath: scriptPath,
        ),
      );
      expect(approved.valid, isTrue);
      expect(approved.steps.join(), contains('Запустить скрипт'));
    } finally {
      await windowsService.dispose();
    }
  });

  test('dry-run не выполняет действие и не пишет историю', () async {
    final service = makeService();
    try {
      final result = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.notify,
          message: 'Проверочное уведомление',
        ),
      );
      expect(result.valid, isTrue);
      expect(notificationCalls, 0);
      final engine = RulesEngine(db: db);
      expect(await engine.loadHistory(), isEmpty);
      expect(result.steps.join(), contains('Проверочное уведомление'));
    } finally {
      await service.dispose();
    }
  });

  test('webhook: dry-run проверяет URL, allowlist, метод и триггер', () async {
    final engine = RulesEngine(db: db);
    await engine.saveWebhookAllowlist(<String>['https://hooks.example.com']);
    final transport = _DryRunWebhookTransport();
    var resolverCalls = 0;
    final client = RuleWebhookClient(
      engine: engine,
      transport: transport,
      resolveHost: (_) async {
        resolverCalls++;
        return <InternetAddress>[InternetAddress('93.184.216.34')];
      },
    );
    final service = makeService(webhookClient: client);
    try {
      final valid = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
          message: 'Готово',
        ),
      );
      expect(valid.valid, isTrue);
      expect(valid.errors, isEmpty);
      expect(
        valid.steps.join('\n'),
        contains('POST https://hooks.example.com/notify'),
      );
      expect(valid.steps.join('\n'), contains('dry-run'));
      expect(transport.calls, 0);
      expect(resolverCalls, 0);
      expect(await engine.loadHistory(), isEmpty);

      final put = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.cron,
          cronExpression: '* * * * *',
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
          webhookMethod: 'PUT',
        ),
      );
      expect(put.valid, isTrue);
      expect(
        put.steps.join('\n'),
        contains('PUT https://hooks.example.com/notify'),
      );
      expect(transport.calls, 0);
      expect(resolverCalls, 0);

      final legacy = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.schedule,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
          startMinute: 600,
          endMinute: 1200,
        ),
      );
      expect(legacy.valid, isFalse);
      expect(legacy.errors, isNotEmpty);

      final httpUrl = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'http://hooks.example.com/notify',
        ),
      );
      expect(httpUrl.valid, isFalse);
      expect(httpUrl.errors.join(), contains('https'));

      final query = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify?token=SECRET',
        ),
      );
      expect(query.valid, isFalse);
      expect(query.errors.join(), contains('query'));
      expect(query.errors.join(), isNot(contains('SECRET')));

      final ip = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://93.184.216.34/notify',
        ),
      );
      expect(ip.valid, isFalse);
      expect(ip.errors.join(), contains('IP'));

      final unlisted = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://evil.example.com/notify',
        ),
      );
      expect(unlisted.valid, isFalse);
      expect(unlisted.errors.join(), contains('разрешённых'));

      final badMethod = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
          webhookMethod: 'DELETE',
        ),
      );
      expect(badMethod.valid, isFalse);
      expect(badMethod.errors.join(), contains('POST или PUT'));

      final explicitAllowlist = await service.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://other.example.com/hook',
        ),
        webhookAllowlist: <String>['https://other.example.com'],
      );
      expect(explicitAllowlist.valid, isTrue);
      expect(
        explicitAllowlist.steps.join('\n'),
        contains('POST https://other.example.com/hook'),
      );
      expect(transport.calls, 0);
      expect(resolverCalls, 0);
      expect(await engine.loadHistory(), isEmpty);
    } finally {
      await service.dispose();
    }

    final noClient = makeService();
    try {
      final result = await noClient.dryRunRule(
        _rule(
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
        ),
      );
      expect(result.valid, isTrue);
      expect(result.warnings.join(), contains('HTTP-клиент webhook'));
    } finally {
      await noClient.dispose();
    }
  });
}
