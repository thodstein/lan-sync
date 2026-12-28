import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/rules/rule_automation_service.dart';
import 'package:lan_sync/core/rules/rule_revision_store.dart';
import 'package:lan_sync/core/rules/rule_webhook_client.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/utils/device_conditions.dart';

class _Clock {
  _Clock(this.now);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

class _FakePower implements PowerInfoProvider {
  _FakePower({this.level = 50, this.charging = false});

  int level;
  bool charging;
  int levelCalls = 0;
  int chargingCalls = 0;

  @override
  Future<int> batteryLevel() async {
    levelCalls++;
    return level;
  }

  @override
  Future<bool> isCharging() async {
    chargingCalls++;
    return charging;
  }
}

class _FakeGeofence implements GeofenceProvider {
  final Map<String, bool> zones = <String, bool>{};
  final List<String> queried = <String>[];

  @override
  Future<bool> isInsideZone(String zoneId) async {
    queried.add(zoneId);
    return zones[zoneId] ?? false;
  }
}

class _RecordingWebhookTransport implements RuleWebhookTransport {
  int calls = 0;
  final List<String> bodies = <String>[];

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
    bodies.add(utf8.decode(body));
    return const RuleWebhookHttpResponse(statusCode: 204);
  }
}

class _EdSigner {
  _EdSigner._(this._pair, this._publicKey, this._ed);

  final SimpleKeyPair _pair;
  final List<int> _publicKey;
  final Ed25519 _ed;

  static Future<_EdSigner> create() async {
    final ed = Ed25519();
    final seed = List<int>.generate(32, (i) => i + 1);
    final pair = await ed.newKeyPairFromSeed(seed);
    final data = await pair.extract();
    return _EdSigner._(pair, List<int>.of(data.publicKey.bytes), ed);
  }

  Future<String> sign(String payload) async {
    final signature = await _ed.sign(utf8.encode(payload), keyPair: _pair);
    return base64Encode(signature.bytes);
  }

  Future<bool> verify(String payload, String signature) async {
    try {
      return await _ed.verify(
        utf8.encode(payload),
        signature: Signature(
          base64Decode(signature),
          publicKey: SimplePublicKey(_publicKey, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }
}

AutomationRule _rule(
  String id, {
  String name = 'Правило',
  AutomationRuleType type = AutomationRuleType.schedule,
  AutomationRuleAction action = AutomationRuleAction.pause,
  bool enabled = true,
  int daysMask = 127,
  int startMinute = -1,
  int endMinute = -1,
  String ssidPattern = '',
  bool requireTrusted = false,
  String devicePattern = '',
  String platform = '',
  String category = '',
  String pattern = '',
  int minSizeMb = 0,
  int maxSizeMb = 0,
  String cron = '',
  String message = '',
  String scriptPath = '',
  String scriptArgs = '',
  int cooldown = 0,
  String chatKind = '',
  String webhookUrl = '',
  String webhookMethod = 'POST',
  RuleCondition? conditionGroup,
  GeofenceTrigger? geofence,
  bool geofenceInside = true,
  bool chargingConnected = true,
  int atMinute = -1,
  String networkType = '',
}) {
  return AutomationRule(
    id: id,
    name: name,
    type: type,
    action: action,
    enabled: enabled,
    daysMask: daysMask,
    startMinute: startMinute,
    endMinute: endMinute,
    ssidPattern: ssidPattern,
    requireTrusted: requireTrusted,
    devicePattern: devicePattern,
    platform: platform,
    category: category,
    pattern: pattern,
    minSizeMb: minSizeMb,
    maxSizeMb: maxSizeMb,
    cronExpression: cron,
    message: message,
    scriptPath: scriptPath,
    scriptArgs: scriptArgs,
    cooldownSeconds: cooldown,
    chatEventKind: chatKind,
    webhookUrl: webhookUrl,
    webhookMethod: webhookMethod,
    conditionGroup: conditionGroup,
    geofence: geofence,
    geofenceInside: geofenceInside,
    chargingConnected: chargingConnected,
    atMinute: atMinute,
    networkType: networkType,
  );
}

RuleCondition _leaf(
  RuleConditionField field,
  RuleConditionOperator operator,
  Object? value,
) {
  return RuleCondition.leaf(field: field, operator: operator, value: value);
}

Future<ChatMessageRow> _insertChat(
  AppDatabase db, {
  required String id,
  String kind = 'text',
  String body = 'Привет',
  String senderName = 'Pixel',
  String peerId = 'peer-1',
  String groupId = '',
  String attachmentName = '',
  bool outgoing = false,
}) async {
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: id,
      body: body,
      sentAt: DateTime.utc(2026, 12, 28, 9),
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Rules Engine 4.0: модели и условия', () {
    test(
      'новые триггеры, обратная совместимость JSON и геозона без координат',
      () {
        final old = AutomationRule.fromJson(<String, dynamic>{
          'id': 'old',
          'name': 'Старое',
          'type': 'schedule',
          'action': 'pause',
          'daysMask': 5,
          'startMinute': 60,
          'endMinute': 120,
          'unknownField': 'ignored',
        });
        expect(old.type, AutomationRuleType.schedule);
        expect(old.action, AutomationRuleAction.pause);
        expect(old.conditionGroup, isNull);
        expect(old.geofence, isNull);
        expect(old.geofenceInside, isTrue);
        expect(old.chargingConnected, isTrue);
        expect(old.atMinute, -1);
        expect(old.networkType, '');

        final unknown = AutomationRule.fromJson(<String, dynamic>{
          'id': 'u',
          'type': 'nonsense',
          'action': 'nonsense',
        });
        expect(unknown.type, AutomationRuleType.schedule);
        expect(unknown.action, AutomationRuleAction.pause);

        final geofence = AutomationRule.fromJson(<String, dynamic>{
          'id': 'geo',
          'name': 'Дом',
          'type': 'geofence',
          'action': 'notify',
          'geofenceInside': false,
          'geofence': <String, dynamic>{
            'zoneId': 'home',
            'zoneLabel': 'Дом',
            'lat': 55.7558,
            'lon': 37.6173,
            'latitude': 55.7558,
            'longitude': 37.6173,
          },
        });
        expect(geofence.type, AutomationRuleType.geofence);
        expect(geofence.isEventTrigger, isTrue);
        expect(
          geofence.geofence,
          const GeofenceTrigger(zoneId: 'home', zoneLabel: 'Дом'),
        );
        expect(geofence.geofenceInside, isFalse);
        final json = geofence.toJson();
        expect(json['geofence'], <String, dynamic>{
          'zoneId': 'home',
          'zoneLabel': 'Дом',
        });
        final encoded = jsonEncode(json).toLowerCase();
        for (final forbidden in <String>[
          'lat',
          'lon',
          'latitude',
          'longitude',
        ]) {
          expect(encoded, isNot(contains('"$forbidden"')));
        }

        final condition = RuleCondition.and(<RuleCondition>[
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gte, 50),
          RuleCondition.or(<RuleCondition>[
            _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
            _leaf(
              RuleConditionField.networkType,
              RuleConditionOperator.eq,
              'wifi',
            ),
          ]),
        ]);
        final full = _rule(
          'full',
          name: 'Полное',
          type: AutomationRuleType.charging,
          action: AutomationRuleAction.notify,
          chargingConnected: false,
          atMinute: 540,
          networkType: 'mobile',
          conditionGroup: condition,
          geofence: const GeofenceTrigger(zoneId: 'office', zoneLabel: 'Офис'),
        );
        final roundTrip = AutomationRule.fromJson(full.toJson());
        expect(roundTrip.chargingConnected, isFalse);
        expect(roundTrip.atMinute, 540);
        expect(roundTrip.networkType, 'mobile');
        expect(
          roundTrip.geofence,
          const GeofenceTrigger(zoneId: 'office', zoneLabel: 'Офис'),
        );
        expect(roundTrip.conditionGroup, isNotNull);
        expect(
          roundTrip.conditionGroup!.evaluate(
            const RuleEvaluationContext(batteryLevel: 60, charging: true),
          ),
          isTrue,
        );
        expect(full.copyWith(clearConditionGroup: true).conditionGroup, isNull);
        expect(full.copyWith(clearGeofence: true).geofence, isNull);

        expect(
          AutomationRule.fromJson(<String, dynamic>{
            'id': 'badcond',
            'type': 'syncCompleted',
            'action': 'notify',
            'conditionGroup': 'broken',
          }).conditionGroup!.evaluate(const RuleEvaluationContext()),
          isFalse,
        );

        final templates = RulesEngine(db: AppDatabase(NativeDatabase.memory()))
            .templates();
        expect(templates.map((r) => r.id).toSet().length, templates.length);
        expect(
          templates.any((r) => r.type == AutomationRuleType.charging),
          isTrue,
        );
        expect(
          templates.any((r) => r.type == AutomationRuleType.timeReached),
          isTrue,
        );
      },
    );

    test('канонический JSON детерминирован', () {
      expect(
        canonicalJsonEncode(<String, dynamic>{
          'b': 1,
          'a': <String, dynamic>{'d': 2, 'c': 3},
        }),
        '{"a":{"c":3,"d":2},"b":1}',
      );
      final rules = <AutomationRule>[
        _rule('r1', name: 'A', action: AutomationRuleAction.notify),
      ];
      final first = canonicalJsonEncode(rules.map((r) => r.toJson()).toList());
      final second = canonicalJsonEncode(
        rules.reversed.map((r) => r.toJson()).toList(),
      );
      expect(first, second);
    });

    test('RuleCondition: все поля и операторы, and/or, три-значная логика', () {
      bool? eval(RuleCondition condition, RuleEvaluationContext context) =>
          condition.evaluate(context);

      // batteryLevel: eq/neq/gt/gte/lt/lte/in
      const battery = RuleEvaluationContext(batteryLevel: 50);
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.eq, 50),
          battery,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.neq, 50),
          battery,
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gt, 49),
          battery,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gte, 50),
          battery,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.lt, 50),
          battery,
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.lte, 50),
          battery,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <int>[10, 50],
          ),
          battery,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gte, 50),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // charging / trustedNetwork / deviceOnline / geofenceInside
      expect(
        eval(
          _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
          const RuleEvaluationContext(charging: true),
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.charging, RuleConditionOperator.neq, true),
          const RuleEvaluationContext(charging: false),
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.trustedNetwork,
            RuleConditionOperator.eq,
            true,
          ),
          const RuleEvaluationContext(
            network: NetworkState.wifi(ssid: 'Home', trusted: true),
          ),
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.deviceOnline,
            RuleConditionOperator.eq,
            true,
          ),
          const RuleEvaluationContext(
            connectedPeerIds: <String>{'p1'},
            peerId: 'p1',
          ),
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.deviceOnline,
            RuleConditionOperator.eq,
            true,
          ),
          const RuleEvaluationContext(
            connectedPeerIds: <String>{},
            peerId: 'p1',
          ),
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.deviceOnline,
            RuleConditionOperator.eq,
            true,
          ),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // networkType: wifi/mobile/roaming/offline/any/in
      const wifi = RuleEvaluationContext(
        network: NetworkState.wifi(ssid: 'Home'),
      );
      const mobile = RuleEvaluationContext(network: NetworkState.mobile());
      const roaming = RuleEvaluationContext(
        network: NetworkState.mobile(roaming: true),
      );
      const offline = RuleEvaluationContext(network: NetworkState.offline());
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'wifi',
          ),
          wifi,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'mobile',
          ),
          mobile,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'roaming',
          ),
          roaming,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'offline',
          ),
          offline,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'any',
          ),
          offline,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.neq,
            'wifi',
          ),
          mobile,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.inList,
            <String>['wifi', 'roaming'],
          ),
          roaming,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'wifi',
          ),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // ssid / peerId: eq/neq/contains/glob/in
      const netCtx = RuleEvaluationContext(
        ssid: 'Office-5G',
        peerId: 'peer-42',
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 'office-5g'),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.neq, 'Home'),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.contains, '5g'),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.glob, 'Office*'),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.inList, <String>[
            'Cafe',
            'Office-5G',
          ]),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 'Home'),
          netCtx,
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.peerId,
            RuleConditionOperator.glob,
            'peer-*',
          ),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.peerId,
            RuleConditionOperator.inList,
            <String>['peer-42'],
          ),
          netCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 'x'),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // timeWindow
      const timeCtx = RuleEvaluationContext(minuteOfDay: 9 * 60 + 30);
      expect(
        eval(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.eq,
            '09:00-17:00',
          ),
          timeCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.neq,
            '09:00-17:00',
          ),
          timeCtx,
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.inList,
            <String>['18:00-20:00', '09:00-10:00'],
          ),
          timeCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.eq,
            '23:00-07:00',
          ),
          const RuleEvaluationContext(minuteOfDay: 30),
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.eq,
            '09:00-17:00',
          ),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // fileCategory / filePattern / fileSize
      const fileCtx = RuleEvaluationContext(
        file: FileRuleContext(
          peerName: 'PC',
          peerPlatform: 'windows',
          category: 'videos',
          relativePath: 'media/Clip.MP4',
          sizeBytes: 2 * 1024 * 1024,
        ),
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.fileCategory,
            RuleConditionOperator.eq,
            'videos',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.fileCategory,
            RuleConditionOperator.inList,
            <String>['photos', 'videos'],
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.fileCategory,
            RuleConditionOperator.contains,
            'vid',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.glob,
            '*.mp4',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.glob,
            'media/*',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.contains,
            'clip',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.eq,
            'Clip.MP4',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.inList,
            <String>['*.tmp', '*.mp4'],
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.fileSize, RuleConditionOperator.gt, 1),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.fileSize, RuleConditionOperator.lte, 2),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.fileSize,
            RuleConditionOperator.inList,
            <int>[1, 2],
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.fileSize, RuleConditionOperator.gt, 5),
          const RuleEvaluationContext(),
        ),
        isNull,
      );

      // chatKind / geofence
      const chatCtx = RuleEvaluationContext(
        chatKinds: <String>{'text', 'group'},
      );
      expect(
        eval(
          _leaf(RuleConditionField.chatKind, RuleConditionOperator.eq, 'group'),
          chatCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.chatKind,
            RuleConditionOperator.neq,
            'voice',
          ),
          chatCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.chatKind,
            RuleConditionOperator.inList,
            <String>['attachment', 'group'],
          ),
          chatCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(RuleConditionField.chatKind, RuleConditionOperator.eq, 'voice'),
          chatCtx,
        ),
        isFalse,
      );
      expect(
        eval(
          _leaf(RuleConditionField.chatKind, RuleConditionOperator.eq, 'any'),
          chatCtx,
        ),
        isTrue,
      );

      const geoCtx = RuleEvaluationContext(
        geofenceZoneId: 'home',
        geofenceInside: true,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.geofenceZone,
            RuleConditionOperator.eq,
            'home',
          ),
          geoCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.geofenceZone,
            RuleConditionOperator.glob,
            'ho*',
          ),
          geoCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.geofenceZone,
            RuleConditionOperator.inList,
            <String>['office', 'home'],
          ),
          geoCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.geofenceInside,
            RuleConditionOperator.eq,
            true,
          ),
          geoCtx,
        ),
        isTrue,
      );
      expect(
        eval(
          _leaf(
            RuleConditionField.geofenceInside,
            RuleConditionOperator.neq,
            true,
          ),
          geoCtx,
        ),
        isFalse,
      );

      // and/or и неизвестные значения.
      final trueCondition = _leaf(
        RuleConditionField.charging,
        RuleConditionOperator.eq,
        true,
      );
      final falseCondition = _leaf(
        RuleConditionField.charging,
        RuleConditionOperator.eq,
        false,
      );
      final unknownCondition = _leaf(
        RuleConditionField.batteryLevel,
        RuleConditionOperator.gt,
        10,
      );
      const chargingCtx = RuleEvaluationContext(charging: true);
      expect(
        RuleCondition.and(<RuleCondition>[trueCondition, trueCondition])
            .evaluate(chargingCtx),
        isTrue,
      );
      expect(
        RuleCondition.and(<RuleCondition>[trueCondition, falseCondition])
            .evaluate(chargingCtx),
        isFalse,
      );
      expect(
        RuleCondition.and(<RuleCondition>[trueCondition, unknownCondition])
            .evaluate(chargingCtx),
        isNull,
      );
      expect(
        RuleCondition.or(<RuleCondition>[falseCondition, unknownCondition])
            .evaluate(chargingCtx),
        isNull,
      );
      expect(
        RuleCondition.or(<RuleCondition>[falseCondition, trueCondition])
            .evaluate(chargingCtx),
        isTrue,
      );
      expect(
        RuleCondition.or(<RuleCondition>[falseCondition, falseCondition])
            .evaluate(chargingCtx),
        isFalse,
      );
      expect(RuleCondition.invalid('битое').evaluate(chargingCtx), isFalse);

      // Трассировка и описание.
      final tree = RuleCondition.and(<RuleCondition>[
        _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gte, 50),
        _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
      ]);
      final steps = tree.trace(
        const RuleEvaluationContext(batteryLevel: 30, charging: true),
      );
      expect(steps, isNotEmpty);
      expect(steps.any((step) => step.satisfied == false), isTrue);
      expect(steps.any((step) => step.satisfied == true), isTrue);
      expect(steps.first.label, contains('И'));
      expect(tree.explain(), contains('Заряд батареи'));
      expect(tree.explain(), contains('≥'));
      expect(RuleCondition.validate(tree), isNull);
    });

    test(
      'RuleCondition: JSON, валидация, лимиты глубины/количества/значений',
      () {
        final condition = RuleCondition.or(<RuleCondition>[
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.inList,
            <String>['wifi', 'mobile'],
          ),
          _leaf(RuleConditionField.ssid, RuleConditionOperator.glob, 'Office*'),
        ]);
        final json = condition.toJson();
        final roundTrip = RuleCondition.fromJson(
          Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map),
        );
        expect(RuleCondition.validate(roundTrip), isNull);
        expect(jsonEncode(roundTrip.toJson()), contains('"operator":"in"'));
        expect(
          roundTrip.evaluate(const RuleEvaluationContext(ssid: 'Office-5G')),
          isTrue,
        );

        String? validateJson(Object? raw) {
          if (raw is! Map) {
            return RuleCondition.validate(RuleCondition.invalid('not map'));
          }
          return RuleCondition.validate(
            RuleCondition.fromJson(Map<String, dynamic>.from(raw)),
          );
        }

        expect(
          validateJson(<String, dynamic>{
            'field': 'unknown',
            'operator': 'eq',
            'value': 1,
          }),
          isNotNull,
        );
        expect(
          validateJson(<String, dynamic>{
            'field': 'batteryLevel',
            'operator': 'nope',
            'value': 1,
          }),
          isNotNull,
        );
        expect(
          validateJson(<String, dynamic>{
            'type': 'group',
            'combinator': 'and',
            'children': <Object>[],
          }),
          isNotNull,
        );
        expect(
          validateJson(<String, dynamic>{
            'type': 'group',
            'combinator': 'xor',
            'children': <Object>[],
          }),
          isNotNull,
        );

        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.contains,
              50,
            ),
          ),
          contains('не поддерживается'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gte,
              150,
            ),
          ),
          contains('диапазона'),
        );
        expect(
          RuleCondition.validate(
            _leaf(RuleConditionField.fileSize, RuleConditionOperator.gt, -1),
          ),
          contains('диапазона'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.networkType,
              RuleConditionOperator.eq,
              'lte',
            ),
          ),
          contains('Недопустимое'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.chatKind,
              RuleConditionOperator.eq,
              'sticker',
            ),
          ),
          contains('Недопустимое'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.timeWindow,
              RuleConditionOperator.eq,
              '25:00-26:00',
            ),
          ),
          contains('ЧЧ:ММ'),
        );
        expect(
          RuleCondition.validate(
            _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, ''),
          ),
          contains('непустая'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.charging,
              RuleConditionOperator.eq,
              'maybe',
            ),
          ),
          contains('да/нет'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.ssid,
              RuleConditionOperator.inList,
              <String>[],
            ),
          ),
          contains('непустой список'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.ssid,
              RuleConditionOperator.inList,
              List<String>.filled(33, 'x'),
            ),
          ),
          contains('32'),
        );
        expect(
          RuleCondition.validate(
            _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 'x' * 300),
          ),
          contains('длинное'),
        );
        expect(
          RuleCondition.validate(
            _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.inList,
              <Object>['abc'],
            ),
          ),
          contains('число'),
        );

        // Глубина > 6.
        RuleCondition deep = _leaf(
          RuleConditionField.charging,
          RuleConditionOperator.eq,
          true,
        );
        for (var i = 0; i < 8; i++) {
          deep = RuleCondition.and(<RuleCondition>[deep]);
        }
        expect(RuleCondition.validate(deep), contains('глубина'));
        expect(
          deep.evaluate(const RuleEvaluationContext(charging: true)),
          isFalse,
        );

        // Глубокий битый JSON не должен ронять загрузку.
        Map<String, dynamic> deepJson = <String, dynamic>{
          'type': 'leaf',
          'field': 'charging',
          'operator': 'eq',
          'value': true,
        };
        for (var i = 0; i < 80; i++) {
          deepJson = <String, dynamic>{
            'type': 'group',
            'combinator': 'and',
            'children': <Object>[deepJson],
          };
        }
        final parsedDeep = RuleCondition.fromJson(deepJson);
        expect(RuleCondition.validate(parsedDeep), isNotNull);
        expect(
          parsedDeep.evaluate(const RuleEvaluationContext(charging: true)),
          isFalse,
        );

        // Количество узлов > 64.
        final many = RuleCondition.and(<RuleCondition>[
          for (var i = 0; i < 32; i++)
            RuleCondition.or(<RuleCondition>[
              _leaf(
                RuleConditionField.charging,
                RuleConditionOperator.eq,
                true,
              ),
              _leaf(RuleConditionField.ssid, RuleConditionOperator.glob, '*'),
            ]),
        ]);
        expect(RuleCondition.validate(many), contains('64'));
        expect(
          many.evaluate(const RuleEvaluationContext(charging: true)),
          isFalse,
        );

        // traced invalid не бросает.
        expect(
          RuleCondition.invalid('x').trace(const RuleEvaluationContext()),
          isNotEmpty,
        );
      },
    );

    test(
      'предусловия conditionGroup в legacy-правилах и событиях чата',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final engine = RulesEngine(db: db);
          final schedule = _rule(
            'night',
            name: 'Ночь',
            type: AutomationRuleType.schedule,
            action: AutomationRuleAction.pause,
            startMinute: 23 * 60,
            endMinute: 7 * 60,
            conditionGroup: _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gt,
              50,
            ),
          );
          expect(
            engine.evaluateAutoSyncRules(
              <AutomationRule>[schedule],
              const SyncRuleContext(
                weekday: DateTime.monday,
                minuteOfDay: 23 * 60 + 30,
                batteryLevel: 30,
              ),
            ).allowed,
            isTrue,
          );
          expect(
            engine.evaluateAutoSyncRules(
              <AutomationRule>[schedule],
              const SyncRuleContext(
                weekday: DateTime.monday,
                minuteOfDay: 23 * 60 + 30,
                batteryLevel: 80,
              ),
            ).allowed,
            isFalse,
          );

          final filterRule = _rule(
            'screen',
            type: AutomationRuleType.filter,
            action: AutomationRuleAction.skip,
            pattern: '*.tmp',
            conditionGroup: _leaf(
              RuleConditionField.fileSize,
              RuleConditionOperator.gt,
              1,
            ),
          );
          expect(
            engine.shouldSkipFile(
              <AutomationRule>[filterRule],
              const FileRuleContext(
                peerName: 'PC',
                peerPlatform: 'windows',
                relativePath: 'a.tmp',
                sizeBytes: 512 * 1024,
              ),
            ),
            isFalse,
          );
          expect(
            engine.shouldSkipFile(
              <AutomationRule>[filterRule],
              const FileRuleContext(
                peerName: 'PC',
                peerPlatform: 'windows',
                relativePath: 'a.tmp',
                sizeBytes: 2 * 1024 * 1024,
              ),
            ),
            isTrue,
          );

          final deviceRule = _rule(
            'phone',
            type: AutomationRuleType.device,
            action: AutomationRuleAction.skip,
            devicePattern: 'Phone*',
            conditionGroup: _leaf(
              RuleConditionField.peerId,
              RuleConditionOperator.glob,
              'Phone*',
            ),
          );
          expect(
            engine.allowsPeer(
              <AutomationRule>[deviceRule],
              const FileRuleContext(
                peerName: 'Phone-1',
                peerPlatform: 'android',
              ),
            ),
            isFalse,
          );
          expect(
            engine.allowsPeer(
              <AutomationRule>[deviceRule],
              const FileRuleContext(
                peerName: 'Tablet',
                peerPlatform: 'android',
              ),
            ),
            isTrue,
          );

          // Предусловие для событийного правила чата.
          await engine.saveRules(<AutomationRule>[
            _rule(
              'chat-attach',
              type: AutomationRuleType.chatEvent,
              action: AutomationRuleAction.notify,
              message: 'Вложение',
              conditionGroup: _leaf(
                RuleConditionField.chatKind,
                RuleConditionOperator.eq,
                'attachment',
              ),
            ),
            _rule(
              'chat-text',
              type: AutomationRuleType.chatEvent,
              action: AutomationRuleAction.notify,
              message: 'Текст',
              conditionGroup: _leaf(
                RuleConditionField.chatKind,
                RuleConditionOperator.eq,
                'text',
              ),
            ),
          ]);
          final notifications = <String>[];
          final service = RuleAutomationService(
            db: db,
            notify:
                ({
                  required String title,
                  required String body,
                  int id = 0,
                }) async {
                  notifications.add(body);
                  return true;
                },
          );
          try {
            final message = await _insertChat(db, id: 'c1');
            await service.handleChatEvent(message);
            expect(notifications, <String>['Текст']);
          } finally {
            await service.dispose();
          }

          // Невалидное предусловие не сохраняется.
          await expectLater(
            engine.saveRules(<AutomationRule>[
              _rule(
                'bad',
                conditionGroup: _leaf(
                  RuleConditionField.batteryLevel,
                  RuleConditionOperator.gte,
                  150,
                ),
              ),
            ]),
            throwsA(isA<RuleValidationException>()),
          );
        } finally {
          await db.close();
        }
      },
    );
  });

  group('Rules Engine 4.0: новые триггеры', () {
    late AppDatabase db;
    late _Clock clock;
    late RulesEngine engine;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      clock = _Clock(DateTime(2026, 12, 28, 8, 0));
      engine = RulesEngine(db: db, clock: clock.call);
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'charging: baseline, подключение/отключение и предусловие батареи',
      () async {
        final power = _FakePower(level: 35, charging: false);
        final notifications = <String>[];
        await engine.saveRules(<AutomationRule>[
          _rule(
            'chg-high',
            type: AutomationRuleType.charging,
            action: AutomationRuleAction.notify,
            message: 'Высокий заряд',
            conditionGroup: _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gte,
              50,
            ),
          ),
          _rule(
            'chg-on',
            type: AutomationRuleType.charging,
            action: AutomationRuleAction.notify,
            message: 'Зарядка подключена',
            conditionGroup: _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gte,
              20,
            ),
          ),
          _rule(
            'chg-off',
            type: AutomationRuleType.charging,
            action: AutomationRuleAction.notify,
            chargingConnected: false,
            message: 'Зарядка отключена',
          ),
        ]);
        final service = RuleAutomationService(
          db: db,
          clock: clock.call,
          powerInfoProvider: power,
          chargingPollInterval: const Duration(hours: 1),
          notify:
              ({
                required String title,
                required String body,
                int id = 0,
              }) async {
                notifications.add(body);
                return true;
              },
        );
        try {
          await service.pollCharging();
          expect(notifications, isEmpty);

          power.charging = true;
          await service.pollCharging();
          expect(notifications, <String>['Зарядка подключена']);

          power.charging = false;
          await service.pollCharging();
          expect(notifications, <String>[
            'Зарядка подключена',
            'Зарядка отключена',
          ]);

          power.level = 70;
          await service.handleChargingChanged(true);
          expect(notifications, contains('Высокий заряд'));

          final dryOk = await service.dryRunRule(
            _rule(
              'dry',
              type: AutomationRuleType.charging,
              action: AutomationRuleAction.notify,
              chargingConnected: true,
              message: 'x',
            ),
            charging: true,
          );
          expect(dryOk.valid, isTrue);
          expect(dryOk.wouldTriggerNow, isTrue);
          final dryNo = await service.dryRunRule(
            _rule(
              'dry2',
              type: AutomationRuleType.charging,
              action: AutomationRuleAction.notify,
              chargingConnected: true,
              message: 'x',
            ),
            charging: false,
          );
          expect(dryNo.wouldTriggerNow, isFalse);
        } finally {
          await service.dispose();
        }
      },
    );

    test('geofence: вход/выход, провайдер и отсутствие координат', () async {
      final geofence = _FakeGeofence();
      geofence.zones['home'] = false;
      final notifications = <String>[];
      await engine.saveRules(<AutomationRule>[
        _rule(
          'geo-enter',
          name: 'Вход',
          type: AutomationRuleType.geofence,
          action: AutomationRuleAction.notify,
          geofence: const GeofenceTrigger(zoneId: 'home', zoneLabel: 'Дом'),
          geofenceInside: true,
          message: 'Вы дома',
          conditionGroup: _leaf(
            RuleConditionField.geofenceInside,
            RuleConditionOperator.eq,
            true,
          ),
        ),
        _rule(
          'geo-exit',
          name: 'Выход',
          type: AutomationRuleType.geofence,
          action: AutomationRuleAction.notify,
          geofence: const GeofenceTrigger(zoneId: 'home', zoneLabel: 'Дом'),
          geofenceInside: false,
          message: 'Вы ушли',
        ),
      ]);
      final service = RuleAutomationService(
        db: db,
        clock: clock.call,
        geofenceProvider: geofence,
        geofencePollInterval: const Duration(hours: 1),
        notify:
            ({required String title, required String body, int id = 0}) async {
              notifications.add(body);
              return true;
            },
      );
      try {
        await service.pollGeofence();
        expect(notifications, isEmpty);
        expect(geofence.queried, contains('home'));

        geofence.zones['home'] = true;
        await service.pollGeofence();
        expect(notifications, <String>['Вы дома']);

        geofence.zones['home'] = false;
        await service.pollGeofence();
        expect(notifications, <String>['Вы дома', 'Вы ушли']);

        final dryInside = await service.dryRunRule(
          _rule(
            'geo-dry',
            type: AutomationRuleType.geofence,
            action: AutomationRuleAction.notify,
            geofence: const GeofenceTrigger(zoneId: 'home', zoneLabel: 'Дом'),
            geofenceInside: true,
            message: 'x',
          ),
          geofenceInside: true,
        );
        expect(dryInside.valid, isTrue);
        expect(dryInside.wouldTriggerNow, isTrue);
        expect(dryInside.steps.join('\n'), contains('Дом'));
        expect(
          dryInside.steps.join('\n').toLowerCase(),
          isNot(contains('lat')),
        );
        expect(
          dryInside.steps.join('\n').toLowerCase(),
          isNot(contains('lon')),
        );

        // В KV правил, истории и ревизиях нет координат.
        final rulesRaw = await db.getKv(KvKeys.automationRules);
        final history = await service.loadHistory();
        final revisions = await engine.listRevisions();
        final haystack = <String>[
          rulesRaw ?? '',
          jsonEncode(history.map((e) => e.toJson()).toList()),
          jsonEncode(revisions.map((r) => r.rulesJson).toList()),
        ].join('\n').toLowerCase();
        for (final forbidden in <String>[
          'lat',
          'lon',
          'latitude',
          'longitude',
        ]) {
          expect(haystack, isNot(contains('"$forbidden"')));
        }
      } finally {
        await service.dispose();
      }
    });

    test(
      'timeReached: наступление времени, дни недели и без дублей в день',
      () async {
        final notifications = <String>[];
        await engine.saveRules(<AutomationRule>[
          _rule(
            'morning',
            type: AutomationRuleType.timeReached,
            action: AutomationRuleAction.notify,
            atMinute: 9 * 60,
            daysMask: 0x1f,
            message: 'Доброе утро',
          ),
          _rule(
            'weekend',
            type: AutomationRuleType.timeReached,
            action: AutomationRuleAction.notify,
            atMinute: 10 * 60,
            daysMask: 0x60,
            message: 'Выходной',
          ),
          _rule(
            'invalid-time',
            type: AutomationRuleType.timeReached,
            action: AutomationRuleAction.notify,
            atMinute: -1,
            message: 'Никогда',
          ),
        ]);
        final service = RuleAutomationService(
          db: db,
          clock: clock.call,
          notify:
              ({
                required String title,
                required String body,
                int id = 0,
              }) async {
                notifications.add(body);
                return true;
              },
        );
        try {
          // 28.12.2026 — понедельник.
          await service.evaluateTimeReached(DateTime(2026, 12, 28, 8, 59));
          expect(notifications, isEmpty);
          await service.evaluateTimeReached(DateTime(2026, 12, 28, 9, 0));
          expect(notifications, <String>['Доброе утро']);
          await service.evaluateTimeReached(DateTime(2026, 12, 28, 9, 0, 30));
          await service.evaluateTimeReached(DateTime(2026, 12, 28, 12, 0));
          expect(notifications, <String>['Доброе утро']);

          // Вторник — новый день, снова срабатывает.
          await service.evaluateTimeReached(DateTime(2026, 12, 29, 9, 0));
          expect(notifications, <String>['Доброе утро', 'Доброе утро']);

          // Суббота: утреннее правило не по дням, выходное ещё не наступило.
          await service.evaluateTimeReached(DateTime(2027, 1, 2, 9, 0));
          expect(notifications.length, 2);
          // Суббота 10:00 — выходное срабатывает.
          await service.evaluateTimeReached(DateTime(2027, 1, 2, 10, 0));
          expect(notifications.length, 3);
          expect(notifications.last, 'Выходной');

          // Понедельник, приложение «проснулось» позже времени — один раз.
          await service.evaluateTimeReached(DateTime(2027, 1, 4, 11, 15));
          expect(notifications.length, 4);
          expect(notifications.last, 'Доброе утро');
          await service.evaluateTimeReached(DateTime(2027, 1, 4, 11, 45));
          expect(notifications.length, 4);

          final dryBefore = await service.dryRunRule(
            _rule(
              'dry-t',
              type: AutomationRuleType.timeReached,
              action: AutomationRuleAction.notify,
              atMinute: 9 * 60,
              message: 'x',
            ),
            nowLocal: DateTime(2026, 12, 28, 8, 0),
          );
          expect(dryBefore.valid, isTrue);
          expect(dryBefore.wouldTriggerNow, isFalse);
          final dryAfter = await service.dryRunRule(
            _rule(
              'dry-t2',
              type: AutomationRuleType.timeReached,
              action: AutomationRuleAction.notify,
              atMinute: 9 * 60,
              message: 'x',
            ),
            nowLocal: DateTime(2026, 12, 28, 9, 0),
          );
          expect(dryAfter.wouldTriggerNow, isTrue);
        } finally {
          await service.dispose();
        }
      },
    );

    test(
      'networkChanged/NetworkState: тип, роуминг, trusted и условия',
      () async {
        var state = const NetworkState.wifi(ssid: 'Home', trusted: true);
        final notifications = <String>[];
        await engine.saveRules(<AutomationRule>[
          _rule(
            'net-mobile',
            type: AutomationRuleType.networkChanged,
            action: AutomationRuleAction.notify,
            networkType: 'mobile',
            message: 'Мобильная',
          ),
          _rule(
            'net-office',
            type: AutomationRuleType.networkChanged,
            action: AutomationRuleAction.notify,
            ssidPattern: 'Office*',
            message: 'Офис',
          ),
          _rule(
            'net-trusted',
            type: AutomationRuleType.networkChanged,
            action: AutomationRuleAction.notify,
            requireTrusted: true,
            message: 'Доверенная',
          ),
          _rule(
            'net-roam',
            type: AutomationRuleType.networkChanged,
            action: AutomationRuleAction.notify,
            message: 'Роуминг',
            conditionGroup: _leaf(
              RuleConditionField.networkType,
              RuleConditionOperator.eq,
              'roaming',
            ),
          ),
        ]);
        final service = RuleAutomationService(
          db: db,
          clock: clock.call,
          networkStateProvider: () async => state,
          networkStatePollInterval: const Duration(hours: 1),
          notify:
              ({
                required String title,
                required String body,
                int id = 0,
              }) async {
                notifications.add(body);
                return true;
              },
        );
        try {
          await service.pollNetworkState();
          expect(notifications, isEmpty);

          state = const NetworkState.mobile();
          await service.pollNetworkState();
          expect(notifications, <String>['Мобильная']);
          await service.pollNetworkState();
          expect(notifications, <String>['Мобильная']);

          state = const NetworkState.mobile(roaming: true);
          await service.pollNetworkState();
          expect(notifications, contains('Роуминг'));
          expect(notifications.where((text) => text == 'Доверенная'), isEmpty);

          state = const NetworkState.wifi(ssid: 'Office-5G', trusted: true);
          await service.pollNetworkState();
          expect(notifications, contains('Офис'));
          expect(notifications, contains('Доверенная'));
          expect(notifications.where((text) => text == 'Мобильная').length, 2);

          final dry = await service.dryRunRule(
            _rule(
              'dry-net',
              type: AutomationRuleType.networkChanged,
              action: AutomationRuleAction.notify,
              networkType: 'mobile',
              message: 'x',
            ),
            networkState: const NetworkState.mobile(),
          );
          expect(dry.valid, isTrue);
          expect(dry.wouldTriggerNow, isTrue);
          final dryTrusted = await service.dryRunRule(
            _rule(
              'dry-trusted',
              type: AutomationRuleType.networkChanged,
              action: AutomationRuleAction.notify,
              requireTrusted: true,
              message: 'x',
            ),
            currentSsid: 'Cafe',
            networkState: const NetworkState.wifi(ssid: 'Cafe'),
          );
          expect(dryTrusted.wouldTriggerNow, isFalse);
        } finally {
          await service.dispose();
        }
      },
    );

    test('start/stop/dispose с провайдерами не оставляют таймеров', () async {
      final power = _FakePower();
      final geofence = _FakeGeofence();
      final service = RuleAutomationService(
        db: db,
        clock: clock.call,
        powerInfoProvider: power,
        geofenceProvider: geofence,
        networkStateProvider: () async => const NetworkState.wifi(ssid: 'Home'),
        cronTickInterval: const Duration(hours: 1),
        connectionPollInterval: const Duration(hours: 1),
        networkPollInterval: const Duration(hours: 1),
        chargingPollInterval: const Duration(hours: 1),
        geofencePollInterval: const Duration(hours: 1),
        networkStatePollInterval: const Duration(hours: 1),
      );
      service.start();
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await service.stop();
      service.start();
      await service.dispose();
      await service.dispose();
      await service.pollCharging();
      expect(power.chargingCalls, 0);
    });
  });

  group('Rules Engine 4.0: dry-run и лимиты', () {
    late AppDatabase db;
    late _Clock clock;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      clock = _Clock(DateTime.utc(2026, 12, 28, 9));
    });

    tearDown(() async {
      await db.close();
    });

    test('dry-run покрывает все действия без побочных эффектов', () async {
      final engine = RulesEngine(db: db, clock: clock.call);
      await engine.saveWebhookAllowlist(<String>['https://hooks.example.com']);
      const scriptPath = r'C:\scripts\backup.ps1';
      await engine.approveScript(scriptPath);

      var notifyCalls = 0;
      var findCalls = 0;
      var syncCalls = 0;
      var chatCalls = 0;
      var clipboardCalls = 0;
      var cleanupCalls = 0;
      var scriptCalls = 0;
      var resolverCalls = 0;
      final transport = _RecordingWebhookTransport();
      final client = RuleWebhookClient(
        engine: engine,
        transport: transport,
        clock: clock.call,
        resolveHost: (_) async {
          resolverCalls++;
          return <InternetAddress>[InternetAddress('93.184.216.34')];
        },
      );
      final service = RuleAutomationService(
        db: db,
        clock: clock.call,
        engine: engine,
        isWindowsProvider: () => true,
        webhookClient: client,
        notify:
            ({required String title, required String body, int id = 0}) async {
              notifyCalls++;
              return true;
            },
        findDevice:
            ({String? peerId, String? peerName, String? devicePattern}) async {
              findCalls++;
              return true;
            },
        syncNow: () async {
          syncCalls++;
        },
        sendChat: (String text, {String? peerId, String? devicePattern}) async {
          chatCalls++;
        },
        sendClipboard: (String text) async {
          clipboardCalls++;
        },
        cleanup: () async {
          cleanupCalls++;
          return 'ok';
        },
        scriptRunner: (RuleScriptInvocation invocation) async {
          scriptCalls++;
          return const RuleScriptResult(ok: true, exitCode: 0);
        },
      );
      try {
        final eventRules = <AutomationRule>[
          _rule(
            'a-notify',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.notify,
            message: 'Готово',
          ),
          _rule(
            'a-find',
            type: AutomationRuleType.deviceConnected,
            action: AutomationRuleAction.findDevice,
            devicePattern: 'Pixel*',
          ),
          _rule(
            'a-sync',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.syncNow,
          ),
          _rule(
            'a-chat',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.sendChat,
            message: 'Привет',
          ),
          _rule(
            'a-clip',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.sendClipboard,
            message: 'Буфер',
          ),
          _rule(
            'a-clean',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.cleanup,
          ),
          _rule(
            'a-script',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.runScript,
            scriptPath: scriptPath,
            scriptArgs: '--flag value',
          ),
          _rule(
            'a-hook',
            type: AutomationRuleType.syncCompleted,
            action: AutomationRuleAction.webhook,
            webhookUrl: 'https://hooks.example.com/notify',
            message: 'Hook',
          ),
        ];
        for (final rule in eventRules) {
          final result = await service.dryRunRule(rule);
          expect(result.valid, isTrue, reason: rule.id);
          expect(
            result.steps.join('\n'),
            contains('План действия:'),
            reason: rule.id,
          );
          expect(
            result.steps.join('\n'),
            contains(rule.action.label),
            reason: rule.id,
          );
        }

        final legacyRules = <AutomationRule>[
          _rule(
            'l-pause',
            type: AutomationRuleType.schedule,
            action: AutomationRuleAction.pause,
            startMinute: 600,
            endMinute: 1200,
          ),
          _rule(
            'l-allow',
            type: AutomationRuleType.network,
            action: AutomationRuleAction.allow,
            ssidPattern: 'Office*',
          ),
          _rule(
            'l-skip',
            type: AutomationRuleType.filter,
            action: AutomationRuleAction.skip,
            pattern: '*.tmp',
          ),
        ];
        for (final rule in legacyRules) {
          final result = await service.dryRunRule(rule);
          expect(result.valid, isTrue, reason: rule.id);
          expect(result.steps.join('\n'), contains('План действия:'));
        }
        // Некорректная комбинация триггера/действия остаётся ошибкой.
        expect(
          (await service.dryRunRule(
            _rule(
              'bad-combo',
              type: AutomationRuleType.syncCompleted,
              action: AutomationRuleAction.skip,
            ),
          )).valid,
          isFalse,
        );
        expect(
          (await service.dryRunRule(
            _rule(
              'bad-combo2',
              type: AutomationRuleType.filter,
              action: AutomationRuleAction.notify,
              pattern: '*.tmp',
            ),
          )).valid,
          isFalse,
        );

        expect(notifyCalls, 0);
        expect(findCalls, 0);
        expect(syncCalls, 0);
        expect(chatCalls, 0);
        expect(clipboardCalls, 0);
        expect(cleanupCalls, 0);
        expect(scriptCalls, 0);
        expect(transport.calls, 0);
        expect(resolverCalls, 0);
        expect(await engine.loadHistory(), isEmpty);
      } finally {
        await service.dispose();
      }
    });

    test('dry-run показывает шаги предусловий conditionGroup', () async {
      final service = RuleAutomationService(db: db, clock: clock.call);
      try {
        final rule = _rule(
          'cond',
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.notify,
          message: 'x',
          conditionGroup: RuleCondition.and(<RuleCondition>[
            _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gte,
              80,
            ),
            _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
          ]),
        );
        final ok = await service.dryRunRule(
          rule,
          batteryLevel: 90,
          charging: true,
        );
        expect(ok.valid, isTrue);
        expect(ok.conditionSteps, hasLength(3));
        expect(
          ok.conditionSteps.every((step) => step.satisfied == true),
          isTrue,
        );
        expect(ok.steps.join('\n'), contains('выполнено'));

        final fail = await service.dryRunRule(
          rule,
          batteryLevel: 40,
          charging: true,
        );
        expect(fail.valid, isTrue);
        expect(fail.wouldTriggerNow, isFalse);
        expect(
          fail.conditionSteps.any((step) => step.satisfied == false),
          isTrue,
        );
        expect(fail.steps.join('\n'), contains('не выполнено'));

        final unknown = await service.dryRunRule(rule);
        expect(unknown.valid, isTrue);
        expect(unknown.warnings.join('\n'), contains('предусловия'));
        expect(
          unknown.conditionSteps.any((step) => step.satisfied == null),
          isTrue,
        );
      } finally {
        await service.dispose();
      }
    });

    test(
      'лимиты: число правил, длина полей, cron, условия, геозона, история',
      () async {
        final engine = RulesEngine(db: db, clock: clock.call);
        final many = <AutomationRule>[
          for (var i = 0; i < 200; i++) _rule('r$i', name: 'Правило $i'),
        ];
        await engine.saveRules(many);
        expect((await engine.loadRules()).length, 200);
        await expectLater(
          engine.addRule(_rule('extra')),
          throwsA(
            isA<RuleValidationException>().having(
              (error) => error.message,
              'message',
              contains('200'),
            ),
          ),
        );

        Future<void> expectInvalid(AutomationRule rule, String containsText) {
          return expectLater(
            engine.saveRules(<AutomationRule>[rule]),
            throwsA(
              isA<RuleValidationException>().having(
                (error) => error.message,
                'message',
                contains(containsText),
              ),
            ),
          );
        }

        await expectInvalid(_rule('long-name', name: 'я' * 201), 'Название');
        await expectInvalid(_rule('long-msg', message: 'я' * 2001), 'Текст');
        await expectInvalid(_rule('long-pattern', pattern: 'a' * 513), 'Маска');
        await expectInvalid(_rule('long-cron', cron: '* ' * 70), 'Cron');
        await expectInvalid(
          _rule(
            'long-url',
            webhookUrl: 'https://hooks.example.com/${'a' * 2049}',
          ),
          'webhook',
        );
        await expectInvalid(
          _rule(
            'bad-cond-save',
            conditionGroup: _leaf(
              RuleConditionField.batteryLevel,
              RuleConditionOperator.gte,
              101,
            ),
          ),
          'условие',
        );
        await expectInvalid(
          _rule(
            'bad-geo',
            type: AutomationRuleType.geofence,
            geofence: const GeofenceTrigger(zoneId: ''),
          ),
          'геозон',
        );
        await expectInvalid(_rule('bad-time', atMinute: 1500), 'Время');
        await expectInvalid(_rule('bad-net', networkType: 'lte'), 'сети');

        expect(CronExpression.validate('* ' * 70), contains('длинное'));
        expect(CronExpression.validate('*/5 0-23 1-31 1-12 0-7'), isNull);

        // Огромный JSON правил отклоняется по размеру.
        final huge = <AutomationRule>[
          for (var i = 0; i < 200; i++)
            _rule('h$i', name: 'Правило', message: 'я' * 2000),
        ];
        await expectLater(
          engine.saveRules(huge),
          throwsA(
            isA<RuleValidationException>().having(
              (error) => error.message,
              'message',
              contains('512 КБ'),
            ),
          ),
        );

        // История: лимит 100 и очистка.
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
        final history = await engine.loadHistory();
        expect(history.length, RulesEngine.maxHistoryEntries);
        expect(history.first.id, 'h104');
        await engine.clearHistory();
        expect(await engine.loadHistory(), isEmpty);
      },
    );

    test('лимит частоты webhook с инъекцией часов и без сети', () async {
      final engine = RulesEngine(db: db, clock: clock.call);
      await engine.saveWebhookAllowlist(<String>['https://hooks.example.com']);
      await engine.saveRules(<AutomationRule>[
        _rule(
          'hook',
          name: 'Hook',
          type: AutomationRuleType.syncCompleted,
          action: AutomationRuleAction.webhook,
          webhookUrl: 'https://hooks.example.com/notify',
          message: 'Готово',
        ),
      ]);
      final transport = _RecordingWebhookTransport();
      final client = RuleWebhookClient(
        engine: engine,
        transport: transport,
        clock: clock.call,
        resolveHost: (_) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
      );
      final service = RuleAutomationService(
        db: db,
        clock: clock.call,
        engine: engine,
        webhookClient: client,
        webhookMaxPerMinute: 2,
        webhookMaxPerHour: 3,
      );
      try {
        await service.handleSyncCompleted();
        await service.handleSyncCompleted();
        expect(transport.calls, 2);
        await service.handleSyncCompleted();
        expect(transport.calls, 2);
        var history = await service.loadHistory();
        expect(history.first.status, 'error');
        expect(history.first.message, contains('лимит частоты webhook'));
        expect(history.first.message, isNot(contains('https://')));
        expect(history.first.message, isNot(contains('token')));

        clock.advance(const Duration(seconds: 61));
        await service.handleSyncCompleted();
        expect(transport.calls, 3);

        clock.advance(const Duration(seconds: 61));
        await service.handleSyncCompleted();
        expect(transport.calls, 3);
        history = await service.loadHistory();
        expect(history.first.status, 'error');

        clock.advance(const Duration(hours: 1));
        await service.handleSyncCompleted();
        expect(transport.calls, 4);
        for (final body in transport.bodies) {
          expect(body, contains('syncCompleted'));
        }
      } finally {
        await service.dispose();
      }
    });
  });

  group('Rules Engine 4.0: ревизии и откат', () {
    late AppDatabase db;
    late _Clock clock;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      clock = _Clock(DateTime.utc(2026, 12, 28, 9));
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'подпись Ed25519, проверка, подмена, откат и лимит 50 ревизий',
      () async {
        final ed = await _EdSigner.create();
        final store = RuleRevisionStore(
          db: db,
          clock: clock.call,
          signer: ed.sign,
          verifier: ed.verify,
        );
        final engine = RulesEngine(
          db: db,
          clock: clock.call,
          revisionStore: store,
        );
        final ruleA = _rule(
          'a',
          name: 'A',
          action: AutomationRuleAction.notify,
        );
        final ruleB = _rule(
          'b',
          name: 'B',
          action: AutomationRuleAction.notify,
        );

        await engine.saveRules(<AutomationRule>[ruleA]);
        var revisions = await engine.listRevisions();
        expect(revisions, hasLength(1));
        final revA = revisions.single;
        expect(revA.signed, isTrue);
        expect(revA.signature, isNotEmpty);
        expect(revA.sha256, hasLength(64));
        expect(revA.ruleCount, 1);
        expect(revA.rollbackOf, isEmpty);
        var verification = await engine.verifyRevision(revA.id);
        expect(verification.exists, isTrue);
        expect(verification.valid, isTrue);
        expect(verification.signed, isTrue);
        expect(verification.hashValid, isTrue);
        expect(verification.signatureValid, isTrue);

        clock.advance(const Duration(seconds: 1));
        await engine.saveRules(<AutomationRule>[ruleB]);
        revisions = await engine.listRevisions();
        expect(revisions, hasLength(2));
        final revB = revisions.first;
        expect(revB.rulesJson, isNot(revA.rulesJson));
        expect(revB.sha256, isNot(revA.sha256));
        expect(revisions.last.id, revA.id);
        expect((await engine.loadRules()).single.name, 'B');

        // Откат к подписанной ревизии A.
        clock.advance(const Duration(seconds: 1));
        final rollback = await engine.rollbackRevision(revA.id);
        expect(rollback.legacyUnsigned, isFalse);
        expect(rollback.rolledBackFrom, revA.id);
        expect(rollback.revision.rollbackOf, revA.id);
        expect(rollback.revision.signed, isTrue);
        expect(rollback.rules.single.name, 'A');
        expect((await engine.loadRules()).single.name, 'A');
        revisions = await engine.listRevisions();
        expect(revisions, hasLength(3));
        expect(revisions.first.rollbackOf, revA.id);
        expect((await engine.verifyRevision(revisions.first.id)).valid, isTrue);

        // Подмена rulesJson — SHA-256 не совпадает.
        Future<void> mutateRevision(
          String id,
          Map<String, dynamic> Function(Map<String, dynamic>) change,
        ) async {
          final raw = await db.getKv(KvKeys.automationRuleRevisions);
          final list = (jsonDecode(raw!) as List)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
          for (final item in list) {
            if (item['id'] == id) {
              change(item);
            }
          }
          await db.setKv(KvKeys.automationRuleRevisions, jsonEncode(list));
        }

        await mutateRevision(revB.id, (item) {
          item['rulesJson'] = '${item['rulesJson']} ';
          return item;
        });
        verification = await engine.verifyRevision(revB.id);
        expect(verification.valid, isFalse);
        expect(verification.hashValid, isFalse);
        await expectLater(
          engine.rollbackRevision(revB.id),
          throwsA(
            isA<RuleRevisionException>().having(
              (error) => error.message,
              'message',
              contains('повреждена'),
            ),
          ),
        );

        // Подмена подписи — SHA-256 верна, подпись недействительна.
        await db.setKv(
          KvKeys.automationRuleRevisions,
          jsonEncode(<Map<String, dynamic>>[
            for (final rev in <RuleRevision>[revB, revA]) rev.toJson(),
          ]),
        );
        await mutateRevision(revB.id, (item) {
          item['signature'] = base64Encode(List<int>.filled(64, 0));
          return item;
        });
        verification = await engine.verifyRevision(revB.id);
        expect(verification.hashValid, isTrue);
        expect(verification.signatureValid, isFalse);
        expect(verification.valid, isFalse);
        await expectLater(
          engine.rollbackRevision(revB.id),
          throwsA(isA<RuleRevisionException>()),
        );
        await mutateRevision(revB.id, (item) {
          item['signed'] = true;
          return item;
        });
        expect((await engine.verifyRevision(revB.id)).valid, isFalse);

        // Битый JSON хранилища.
        await db.setKv(KvKeys.automationRuleRevisions, '{broken');
        expect(await engine.listRevisions(), isEmpty);
        expect((await engine.verifyRevision('none')).exists, isFalse);
        await expectLater(
          engine.rollbackRevision('none'),
          throwsA(isA<RuleRevisionException>()),
        );

        // Лимит 50 ревизий (без подписи — быстрее).
        final capStore = RuleRevisionStore(db: db, clock: clock.call);
        final capEngine = RulesEngine(
          db: db,
          clock: clock.call,
          revisionStore: capStore,
        );
        for (var i = 0; i < 55; i++) {
          clock.advance(const Duration(milliseconds: 1));
          await capEngine.saveRules(<AutomationRule>[
            _rule('cap-$i', name: 'Cap $i'),
          ]);
        }
        final capped = await capEngine.listRevisions();
        expect(capped.length, RuleRevisionStore.defaultMaxRevisions);
        expect(capped.first.ruleCount, 1);
        expect(capped.map((rev) => rev.id).toSet().length, capped.length);
        // Самая старая из оставшихся — cap-5 (cap-0..cap-4 вытеснены).
        expect(capped.last.sha256, isNot(capped.first.sha256));
        final decodedOldest = jsonDecode(capped.last.rulesJson) as List;
        expect((decodedOldest.single as Map)['id'], 'cap-5');
      },
    );

    test(
      'неподписанные ревизии: legacy-откат, запрет после включения подписи',
      () async {
        final engine = RulesEngine(db: db, clock: clock.call);
        final ruleA = _rule(
          'a',
          name: 'A',
          action: AutomationRuleAction.notify,
        );
        final ruleB = _rule(
          'b',
          name: 'B',
          action: AutomationRuleAction.notify,
        );
        await engine.saveRules(<AutomationRule>[ruleA]);
        var revisions = await engine.listRevisions();
        final unsignedRev = revisions.single;
        expect(unsignedRev.signed, isFalse);
        expect(unsignedRev.signature, isEmpty);
        var verification = await engine.verifyRevision(unsignedRev.id);
        expect(verification.exists, isTrue);
        expect(verification.valid, isTrue);
        expect(verification.signed, isFalse);
        expect(verification.hashValid, isTrue);
        expect(verification.message, contains('без подписи'));

        await engine.saveRules(<AutomationRule>[ruleB]);
        clock.advance(const Duration(seconds: 1));
        final legacyRollback = await engine.rollbackRevision(unsignedRev.id);
        expect(legacyRollback.legacyUnsigned, isTrue);
        expect(legacyRollback.warning, isNotEmpty);
        expect(legacyRollback.revision.rollbackOf, unsignedRev.id);
        expect(legacyRollback.revision.signed, isFalse);
        expect((await engine.loadRules()).single.name, 'A');

        // Повреждённая неподписанная ревизия отклоняется.
        final raw = await db.getKv(KvKeys.automationRuleRevisions);
        final list = (jsonDecode(raw!) as List)
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
        final target = list.firstWhere(
          (item) => item['id'] == unsignedRev.id,
          orElse: () => <String, dynamic>{},
        );
        if (target.isNotEmpty) {
          target['rulesJson'] = '${target['rulesJson']} ';
        } else {
          list.add(<String, dynamic>{
            ...unsignedRev.toJson(),
            'rulesJson': '${unsignedRev.rulesJson} ',
          });
        }
        await db.setKv(KvKeys.automationRuleRevisions, jsonEncode(list));
        expect((await engine.verifyRevision(unsignedRev.id)).valid, isFalse);
        await expectLater(
          engine.rollbackRevision(unsignedRev.id),
          throwsA(isA<RuleRevisionException>()),
        );

        // Восстанавливаем валидную неподписанную ревизию и включаем подпись.
        await db.setKv(
          KvKeys.automationRuleRevisions,
          jsonEncode(<Map<String, dynamic>>[unsignedRev.toJson()]),
        );
        final ed = await _EdSigner.create();
        engine.attachRevisionSigner(signer: ed.sign, verifier: ed.verify);
        expect((await engine.verifyRevision(unsignedRev.id)).valid, isTrue);
        await expectLater(
          engine.rollbackRevision(unsignedRev.id),
          throwsA(
            isA<RuleRevisionException>().having(
              (error) => error.message,
              'message',
              contains('Неподписанная'),
            ),
          ),
        );

        clock.advance(const Duration(seconds: 1));
        await engine.saveRules(<AutomationRule>[ruleB]);
        revisions = await engine.listRevisions();
        expect(revisions.first.signed, isTrue);
        expect((await engine.verifyRevision(revisions.first.id)).valid, isTrue);
        final signedRollback = await engine.rollbackRevision(
          revisions.first.id,
        );
        expect(signedRollback.revision.rollbackOf, revisions.first.id);
        expect((await engine.loadRules()).single.name, 'B');
      },
    );

    test('CryptoService Ed25519: подпись, проверка и откат', () async {
      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final store = RuleRevisionStore.crypto(
        db: db,
        crypto: crypto,
        clock: clock.call,
      );
      final engine = RulesEngine(
        db: db,
        clock: clock.call,
        revisionStore: store,
      );
      await engine.saveRules(<AutomationRule>[_rule('c1', name: 'Первое')]);
      final rev1 = (await engine.listRevisions()).single;
      expect(rev1.signed, isTrue);
      expect((await engine.verifyRevision(rev1.id)).valid, isTrue);
      clock.advance(const Duration(seconds: 1));
      await engine.saveRules(<AutomationRule>[_rule('c2', name: 'Второе')]);
      final rollback = await engine.rollbackRevision(rev1.id);
      expect(rollback.legacyUnsigned, isFalse);
      expect(rollback.revision.signed, isTrue);
      expect(rollback.revision.rollbackOf, rev1.id);
      expect((await engine.loadRules()).single.name, 'Первое');
      // Подмена подписи в KV обнаруживается.
      final raw = await db.getKv(KvKeys.automationRuleRevisions);
      final list = (jsonDecode(raw!) as List)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      list.first['signature'] = base64Encode(List<int>.filled(64, 1));
      await db.setKv(KvKeys.automationRuleRevisions, jsonEncode(list));
      final verify = await engine.verifyRevision('${list.first['id']}');
      expect(verify.valid, isFalse);
      expect(verify.signatureValid, isFalse);
    });
  });
}
