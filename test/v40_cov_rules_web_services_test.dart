import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart' as enums;
import 'package:lan_sync/core/rules/rule_automation_service.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/utils/device_conditions.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/chat/group_key_service.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/notifications/notification_mirror_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/vault_bridge_service.dart';
import 'package:network_info_plus/network_info_plus.dart';

RuleCondition _leaf(
  RuleConditionField field,
  RuleConditionOperator operator,
  Object? value,
) {
  return RuleCondition.leaf(field: field, operator: operator, value: value);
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
  String category = '',
  int minSizeMb = 0,
  int maxSizeMb = 0,
  bool requireTrusted = false,
  int daysMask = 127,
  int startMinute = -1,
  int endMinute = -1,
  String webhookUrl = '',
  String webhookMethod = 'POST',
  String networkType = '',
  int atMinute = -1,
  bool chargingConnected = true,
  RuleCondition? conditionGroup,
  GeofenceTrigger? geofence,
  bool geofenceInside = true,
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

class _ThrowingAllowlistEngine extends RulesEngine {
  _ThrowingAllowlistEngine({required super.db});

  @override
  Future<List<String>> loadWebhookAllowlist() async {
    throw StateError('allowlist failed');
  }
}

class _FakePower implements PowerInfoProvider {
  _FakePower(this.level, this.charging);

  final int level;
  final bool charging;

  @override
  Future<int> batteryLevel() async => level;

  @override
  Future<bool> isCharging() async => charging;
}

class _FakeGeofence implements GeofenceProvider {
  _FakeGeofence(this.inside, {this.throws = false});

  final bool inside;
  final bool throws;

  @override
  Future<bool> isInsideZone(String zoneId) async {
    if (throws) {
      throw StateError('geofence failed');
    }
    return inside;
  }
}

Future<ChatMessageRow> _insertChat(
  AppDatabase db, {
  required String id,
  bool outgoing = false,
  String kind = 'text',
  String body = '',
  String senderName = 'Phone',
  String peerId = 'peer-1',
  String groupId = '',
  String attachmentName = '',
}) async {
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: id,
      body: body,
      sentAt: DateTime.utc(2026, 12, 29, 6),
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

class _TestClock {
  _TestClock(this.now);

  DateTime now;
}

class _WebResponse {
  _WebResponse(this.statusCode, this.headers, this.bytes);

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);

  Map<String, dynamic> get json => jsonDecode(text) as Map<String, dynamic>;

  String? header(String name) => headers[name.toLowerCase()];
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<_WebResponse> _webRequest(
  int port,
  String method,
  String path, {
  String? token,
  List<int>? bytes,
  String? cookie,
  Object? jsonBody,
  String? contentType,
  Map<String, String>? headers,
  bool followRedirects = true,
}) async {
  final client = HttpClient();
  try {
    var url = path;
    if (token != null) {
      url = '$url${url.contains('?') ? '&' : '?'}token=$token';
    }
    final uri = Uri.parse('http://127.0.0.1:$port$url');
    final req = await client.openUrl(method, uri);
    req.followRedirects = followRedirects;
    if (cookie != null) {
      req.headers.set(HttpHeaders.cookieHeader, cookie);
    }
    headers?.forEach(req.headers.set);
    if (jsonBody != null) {
      req.headers.contentType = ContentType.json;
      final data = utf8.encode(jsonEncode(jsonBody));
      req.contentLength = data.length;
      req.add(data);
    } else if (bytes != null) {
      if (contentType != null) {
        req.headers.set('content-type', contentType);
      }
      req.contentLength = bytes.length;
      if (bytes.isNotEmpty) {
        req.add(bytes);
      }
    }
    final resp = await req.close();
    final data = await resp.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final responseHeaders = <String, String>{};
    resp.headers.forEach((name, values) {
      responseHeaders[name.toLowerCase()] = values.join(', ');
    });
    return _WebResponse(resp.statusCode, responseHeaders, data);
  } finally {
    client.close(force: true);
  }
}

Future<FileIndexEntry> _addWebIndexedFile(
  AppDatabase db,
  Directory root,
  String relativePath,
  List<int> bytes, {
  String category = 'documents',
}) async {
  final file = File(
    '${root.path}${Platform.pathSeparator}'
    '${relativePath.replaceAll('/', Platform.pathSeparator)}',
  );
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: file.path,
    category: category,
    size: bytes.length,
    modifiedAt: DateTime.utc(2026, 12, 29, 6),
    sha256: crypto.sha256.convert(bytes).toString(),
    syncState: enums.SyncFileState.synced.name,
    lastSyncedAt: DateTime.utc(2026, 12, 29, 6),
    originalRelativePath: relativePath,
  );
}

class _WebTestEnv {
  _WebTestEnv._({
    required this.tempDir,
    required this.root,
    required this.db,
    required this.crypto,
    required this.scanner,
    required this.clock,
    required this.share,
    required this.web,
    required this.token,
  });

  final Directory tempDir;
  final Directory root;
  final AppDatabase db;
  final CryptoService crypto;
  final FileScanner scanner;
  final _TestClock clock;
  final ShareLinkService? share;
  final WebAccessService web;
  final String token;

  int get port => web.boundPort;

  static Future<_WebTestEnv> create({
    bool withShareLinks = true,
    bool withCrypto = false,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_web_cov_');
    final root = Directory('${tempDir.path}/root');
    await root.create(recursive: true);
    final db = AppDatabase(NativeDatabase.memory());
    await db.setKv(KvKeys.rootFolderPath, root.path);
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final scanner = FileScanner(
      db: db,
      crypto: crypto,
      // Чтобы resolveRootFolderPath() возвращал '' при пустом KV в тесте.
      isAndroidOverride: true,
    );
    final clock = _TestClock(DateTime.utc(2026, 12, 29, 12));
    final share = withShareLinks
        ? ShareLinkService(
            db: db,
            crypto: withCrypto ? crypto : null,
            clock: () => clock.now,
          )
        : null;
    final web = WebAccessService(
      db: db,
      scanner: scanner,
      localName: 'PC',
      bindAddress: InternetAddress.loopbackIPv4,
      portOverride: 0,
      downloadsDirProvider: () async => Directory('${tempDir.path}/downloads'),
      clock: () => clock.now,
      shareLinks: share,
    );
    final token = await web.setPersistentEnabled(true);
    return _WebTestEnv._(
      tempDir: tempDir,
      root: root,
      db: db,
      crypto: crypto,
      scanner: scanner,
      clock: clock,
      share: share,
      web: web,
      token: token,
    );
  }

  Future<void> close() async {
    await web.dispose();
    await db.close();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  }
}

class _FakeNetworkInfo implements NetworkInfo {
  String? ssid;
  String? bssid;
  String? ip;

  @override
  Future<String?> getWifiName() async => ssid;

  @override
  Future<String?> getWifiBSSID() async => bssid;

  @override
  Future<String?> getWifiIP() async => ip;

  @override
  Future<String?> getWifiIPv6() async => null;

  @override
  Future<String?> getWifiSubmask() async => null;

  @override
  Future<String?> getWifiGatewayIP() async => null;

  @override
  Future<String?> getWifiBroadcast() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RulesEngine: модели, условия и валидация', () {
    test('canonicalJsonEncode, NetworkState и GeofenceTrigger', () {
      expect(
        canonicalJsonEncode(<String, dynamic>{
          'b': 1,
          'a': [true, null, 2],
        }),
        '{"a":[true,null,2],"b":1}',
      );
      expect(
        canonicalJsonEncode(DateTime.utc(2026, 1, 2)),
        '"2026-01-02 00:00:00.000Z"',
      );

      const wifi = NetworkState.wifi(
        ssid: 'Home',
        trusted: true,
        metered: true,
      );
      expect(wifi.type, 'wifi');
      expect(wifi.matchesType(' WIFI '), isTrue);
      expect(wifi.matchesType('mobile'), isFalse);
      expect(wifi.matchesType('any'), isTrue);
      expect(wifi.matchesType('bogus'), isFalse);
      expect(wifi.signature, contains('home'));

      const mobile = NetworkState.mobile(ssid: 'LTE');
      expect(mobile.type, 'mobile');
      expect(mobile.matchesType('mobile'), isTrue);

      const roaming = NetworkState.mobile(roaming: true);
      expect(roaming.type, 'roaming');
      expect(roaming.matchesType('roaming'), isTrue);

      const offline = NetworkState.offline();
      expect(offline.type, 'offline');
      expect(offline.matchesType('offline'), isTrue);
      expect(offline.matchesType('wifi'), isFalse);

      const other = NetworkState();
      expect(other.type, 'other');
      expect(other.matchesType('offline'), isFalse);

      const geo = GeofenceTrigger(zoneId: ' zone-1 ', zoneLabel: '');
      expect(geo.displayLabel, 'zone-1');
      expect(geo.validate(), isNull);
      expect(const GeofenceTrigger(zoneId: '  ').validate(), isNotNull);
      expect(GeofenceTrigger(zoneId: 'x' * 129).validate(), isNotNull);
      expect(
        GeofenceTrigger(zoneId: 'z', zoneLabel: 'y' * 129).validate(),
        isNotNull,
      );
      final parsed = GeofenceTrigger.fromJson(<String, dynamic>{
        'zoneId': ' z ',
        'lat': 1.5,
        'lon': 2.5,
      });
      expect(parsed.zoneId, 'z');
      expect(parsed.toJson().containsKey('lat'), isFalse);
      expect(parsed, const GeofenceTrigger(zoneId: 'z'));
      expect(
        <GeofenceTrigger>{parsed, const GeofenceTrigger(zoneId: 'z')}.length,
        1,
      );

      expect(RuleConditionField.geofenceZone.label, 'Геозона');
      expect(RuleConditionField.geofenceInside.label, 'Внутри геозоны');
      expect(RuleConditionField.ssid.label, isNotEmpty);
      expect(RuleConditionOperator.glob.label, 'glob');
      expect(RuleConditionOperator.inList.label, 'в списке');
      expect(RuleConditionOperator.glob.jsonName, 'glob');
      expect(RuleConditionOperator.inList.jsonName, 'in');
      expect(
        parseRuleConditionField('geofenceZone'),
        RuleConditionField.geofenceZone,
      );
      expect(parseRuleConditionField('nope'), isNull);
      expect(parseRuleConditionOperator('in'), RuleConditionOperator.inList);
      expect(
        parseRuleConditionOperator('INLIST'),
        RuleConditionOperator.inList,
      );
      expect(parseRuleConditionOperator('nope'), isNull);
    });

    test('RuleCondition: JSON, explain, validate и границы значений', () {
      final fromInvalid = RuleCondition.fromJson(<String, dynamic>{
        'type': 'invalid',
        'error': 'boom',
      });
      expect(fromInvalid.parseError, 'boom');
      expect(
        RuleCondition.fromJson(<String, dynamic>{'type': 'invalid'}).parseError,
        'Некорректное условие',
      );
      // type пустой + combinator без children → группа считается группой.
      final defaultGroup = RuleCondition.fromJson(<String, dynamic>{
        'combinator': 'and',
      });
      expect(defaultGroup.isGroup, isFalse);
      expect(defaultGroup.parseError, contains('пустой'));

      const nullInvalid = RuleCondition.invalid(null);
      expect(nullInvalid.isLeaf, isTrue);
      expect(nullInvalid.explain(), 'Некорректное условие');
      expect(nullInvalid.toJson()['error'], 'Некорректное условие');

      final listLeaf = _leaf(
        RuleConditionField.ssid,
        RuleConditionOperator.inList,
        <String>['Home', 'Office'],
      );
      expect(listLeaf.explain(), contains('[Home, Office]'));
      expect(RuleCondition.fromJson(listLeaf.toJson()).value, <String>[
        'Home',
        'Office',
      ]);

      String? validate(RuleCondition condition) =>
          RuleCondition.validate(condition);

      // timeWindow inList.
      expect(
        validate(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.inList,
            <String>[],
          ),
        ),
        isNotNull,
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.inList,
            '10:00-11:00',
          ),
        ),
        isNotNull,
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.inList,
            <String>['25:00-10:00'],
          ),
        ),
        isNotNull,
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.timeWindow,
            RuleConditionOperator.inList,
            List<String>.generate(33, (_) => '10:00-11:00'),
          ),
        ),
        contains('Слишком много'),
      );

      // Числовые поля.
      expect(
        validate(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <Object?>[],
          ),
        ),
        isNotNull,
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <Object?>['x'],
          ),
        ),
        contains('требуется число'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <Object?>[150],
          ),
        ),
        contains('вне допустимого диапазона'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.gte,
            'abc',
          ),
        ),
        contains('требуется число'),
      );

      // Перечисления.
      expect(
        validate(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.inList,
            <String>[],
          ),
        ),
        contains('непустой список'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.inList,
            <String>['wifi', 'ftp'],
          ),
        ),
        contains('Недопустимое значение'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.networkType,
            RuleConditionOperator.eq,
            'w' * 20,
          ),
        ),
        contains('требуется строка'),
      );

      // Строковые поля и список.
      expect(
        validate(
          _leaf(
            RuleConditionField.ssid,
            RuleConditionOperator.inList,
            <String>[],
          ),
        ),
        contains('непустой список'),
      );
      expect(
        validate(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.inList, <String>[
            'Home',
            '  ',
          ]),
        ),
        contains('Пустое значение'),
      );
      expect(
        validate(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.inList, <String>[
            'x' * 300,
          ]),
        ),
        contains('Слишком длинное'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.geofenceZone,
            RuleConditionOperator.eq,
            'z' * 129,
          ),
        ),
        contains('Слишком длинное'),
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.geofenceZone,
            RuleConditionOperator.eq,
            'z' * 100,
          ),
        ),
        isNull,
      );

      // Числа/булевы как строки и 0/1 как bool.
      expect(
        validate(_leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 123)),
        isNull,
      );
      expect(
        validate(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, true),
        ),
        isNull,
      );
      expect(
        validate(
          _leaf(
            RuleConditionField.ssid,
            RuleConditionOperator.inList,
            <Object?>[1, true],
          ),
        ),
        isNull,
      );
      expect(
        validate(
          _leaf(RuleConditionField.charging, RuleConditionOperator.eq, 1),
        ),
        isNull,
      );
      expect(
        validate(
          _leaf(RuleConditionField.charging, RuleConditionOperator.eq, 0),
        ),
        isNull,
      );
      expect(
        validate(
          _leaf(RuleConditionField.charging, RuleConditionOperator.eq, 2),
        ),
        contains('да/нет'),
      );
    });

    test('RuleCondition: referencedGeofenceZones, trace и лимиты', () {
      final geoCondition = RuleCondition.and(<RuleCondition>[
        _leaf(
          RuleConditionField.geofenceZone,
          RuleConditionOperator.eq,
          ' zone-a ',
        ),
        _leaf(
          RuleConditionField.geofenceZone,
          RuleConditionOperator.glob,
          'zone-*',
        ),
        _leaf(
          RuleConditionField.geofenceZone,
          RuleConditionOperator.inList,
          <Object?>['zone-b', 'zone-?', 42],
        ),
        const RuleCondition.invalid('bad'),
        _leaf(RuleConditionField.ssid, RuleConditionOperator.eq, 'home'),
      ]);
      expect(geoCondition.referencedGeofenceZones(), <String>{
        'zone-a',
        'zone-b',
        '42',
      });

      const ctx = RuleEvaluationContext(charging: true, batteryLevel: 10);
      final orTrue = RuleCondition.or(<RuleCondition>[
        _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
        _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gt, 50),
      ]);
      expect(orTrue.trace(ctx).first.satisfied, isTrue);
      final orNull = RuleCondition.or(<RuleCondition>[
        _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.lt, 5),
        _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gt, 50),
      ]);
      expect(
        orNull.trace(const RuleEvaluationContext()).first.satisfied,
        isNull,
      );
      final nested = RuleCondition.or(<RuleCondition>[
        _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.gte, 50),
        RuleCondition.and(<RuleCondition>[
          _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
          const RuleCondition.invalid('bad leaf'),
        ]),
      ]);
      final nestedSteps = nested.trace(ctx);
      expect(nestedSteps.any((step) => step.path.contains('.')), isTrue);
      expect(nestedSteps.first.satisfied, isFalse);

      final emptyGroup = RuleCondition.group(
        combinator: RuleConditionCombinator.and,
        children: const <RuleCondition>[],
      );
      final emptySteps = emptyGroup.trace(ctx);
      expect(emptySteps.single.satisfied, isFalse);
      expect(emptySteps.single.label, '()');

      RuleCondition deep = _leaf(
        RuleConditionField.charging,
        RuleConditionOperator.eq,
        true,
      );
      for (var i = 0; i < 8; i++) {
        deep = RuleCondition.and(<RuleCondition>[deep]);
      }
      final deepSteps = deep.trace(ctx);
      expect(
        deepSteps.any((step) => step.label.contains('максимальная глубина')),
        isTrue,
      );

      final many = RuleCondition.and(
        List<RuleCondition>.generate(
          65,
          (_) => _leaf(
            RuleConditionField.charging,
            RuleConditionOperator.eq,
            true,
          ),
        ),
      );
      final manySteps = many.trace(ctx);
      expect(
        manySteps.any((step) => step.label.contains('Слишком много условий')),
        isTrue,
      );
      expect(many.evaluate(ctx), isFalse);
    });

    test('RuleCondition.evaluate: дополнительные операторы', () {
      bool? ev(RuleCondition condition, RuleEvaluationContext ctx) =>
          condition.evaluate(ctx);
      const battery = RuleEvaluationContext(batteryLevel: 50);
      expect(
        ev(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <Object?>[40, 50],
          ),
          battery,
        ),
        isTrue,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            <Object?>[40],
          ),
          battery,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.inList,
            'bad',
          ),
          battery,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.batteryLevel,
            RuleConditionOperator.contains,
            5,
          ),
          battery,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(RuleConditionField.batteryLevel, RuleConditionOperator.glob, 5),
          battery,
        ),
        isFalse,
      );

      const textCtx = RuleEvaluationContext(ssid: 'Home');
      expect(
        ev(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.gt, 'a'),
          textCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.gte, 'a'),
          textCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.lt, 'a'),
          textCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(RuleConditionField.ssid, RuleConditionOperator.lte, 'a'),
          textCtx,
        ),
        isFalse,
      );

      const fileCtx = RuleEvaluationContext(
        file: FileRuleContext(
          peerName: 'Phone',
          peerPlatform: 'android',
          relativePath: 'docs/a.txt',
        ),
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.neq,
            'a.txt',
          ),
          fileCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.neq,
            'b.txt',
          ),
          fileCtx,
        ),
        isTrue,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.gt,
            'a.txt',
          ),
          fileCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.gte,
            'a.txt',
          ),
          fileCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.lt,
            'a.txt',
          ),
          fileCtx,
        ),
        isFalse,
      );
      expect(
        ev(
          _leaf(
            RuleConditionField.filePattern,
            RuleConditionOperator.lte,
            'a.txt',
          ),
          fileCtx,
        ),
        isFalse,
      );
    });

    test('AutomationRule: метки, JSON и copyWith', () {
      final rule = _rule(
        'r1',
        AutomationRuleType.schedule,
        AutomationRuleAction.pause,
        ssidPattern: 'Home',
      );
      expect(rule.isSchedule, isTrue);
      expect(rule.isNetwork, isFalse);
      expect(rule.isDevice, isFalse);
      expect(rule.isFilter, isFalse);

      expect(
        _rule(
          'n',
          AutomationRuleType.networkChanged,
          AutomationRuleAction.notify,
          ssidPattern: ' Home* ',
          networkType: 'roaming',
          requireTrusted: true,
        ).conditionLabel,
        allOf(
          contains('SSID: Home*'),
          contains('роуминг'),
          contains('только доверенные сети'),
        ),
      );
      expect(
        _rule(
          'n2',
          AutomationRuleType.networkChanged,
          AutomationRuleAction.notify,
          networkType: 'offline',
        ).conditionLabel,
        contains('офлайн'),
      );
      expect(
        _rule(
          'n3',
          AutomationRuleType.networkChanged,
          AutomationRuleAction.notify,
          networkType: '5g-custom',
        ).conditionLabel,
        contains('5g-custom'),
      );
      expect(
        _rule(
          'n4',
          AutomationRuleType.networkChanged,
          AutomationRuleAction.notify,
          networkType: 'any',
        ).conditionLabel,
        'любая сеть',
      );
      expect(
        _rule(
          'n5',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          ssidPattern: 'Office',
          requireTrusted: true,
        ).conditionLabel,
        allOf(contains('SSID: Office'), contains('только доверенные сети')),
      );
      expect(
        _rule(
          'ch',
          AutomationRuleType.charging,
          AutomationRuleAction.notify,
          chargingConnected: false,
        ).conditionLabel,
        'зарядка отключена',
      );
      expect(
        _rule(
          'g',
          AutomationRuleType.geofence,
          AutomationRuleAction.notify,
          geofence: const GeofenceTrigger(zoneId: 'z', zoneLabel: 'Дом'),
          geofenceInside: false,
        ).conditionLabel,
        'выход из зоны «Дом»',
      );
      expect(
        _rule(
          'g2',
          AutomationRuleType.geofence,
          AutomationRuleAction.notify,
          geofence: const GeofenceTrigger(zoneId: 'z', zoneLabel: 'Дом'),
        ).conditionLabel,
        'вход в зону «Дом»',
      );
      expect(
        _rule(
          'g3',
          AutomationRuleType.geofence,
          AutomationRuleAction.notify,
        ).conditionLabel,
        'геозона не задана',
      );
      expect(
        _rule(
          'chat',
          AutomationRuleType.chatEvent,
          AutomationRuleAction.notify,
          chatKind: 'voice',
          devicePattern: 'Pixel*',
          platform: ' android ',
        ).conditionLabel,
        allOf(
          contains('голосовые сообщения'),
          contains('от: Pixel*'),
          contains('платформа: android'),
        ),
      );
      expect(
        _rule(
          'f',
          AutomationRuleType.filter,
          AutomationRuleAction.skip,
          category: 'videos',
          pattern: '*.mp4',
          minSizeMb: 1,
          maxSizeMb: 5,
        ).conditionLabel,
        allOf(
          contains('категория: videos'),
          contains('маска: *.mp4'),
          contains('от 1 МБ'),
          contains('до 5 МБ'),
        ),
      );
      expect(
        _rule(
          's',
          AutomationRuleType.schedule,
          AutomationRuleAction.pause,
          startMinute: 600,
          endMinute: 1200,
          daysMask: 0x1f,
        ).conditionLabel,
        contains('Пн, Вт, Ср, Чт, Пт'),
      );

      final badCond = AutomationRule.fromJson(<String, dynamic>{
        'id': 'x',
        'conditionGroup': 'oops',
      });
      expect(badCond.conditionGroup?.parseError, isNotNull);
      final geoNull = AutomationRule.fromJson(<String, dynamic>{
        'id': 'x',
        'geofence': 'oops',
      });
      expect(geoNull.geofence, isNull);
      final normalized = AutomationRule.fromJson(<String, dynamic>{
        'id': 'x',
        'networkType': ' Wi-Fi ',
        'atMinute': 100,
        'geofenceInside': false,
        'chargingConnected': false,
      });
      expect(normalized.networkType, 'wi-fi');
      expect(normalized.atMinute, 100);
      expect(normalized.geofenceInside, isFalse);
      expect(normalized.chargingConnected, isFalse);

      final withCond = _rule(
        'c',
        AutomationRuleType.charging,
        AutomationRuleAction.notify,
        conditionGroup: _leaf(
          RuleConditionField.charging,
          RuleConditionOperator.eq,
          true,
        ),
        geofence: const GeofenceTrigger(zoneId: 'z'),
      );
      expect(withCond.conditionLabel, endsWith('· условие'));
      final cleared = withCond.copyWith(
        clearConditionGroup: true,
        clearGeofence: true,
      );
      expect(cleared.conditionGroup, isNull);
      expect(cleared.geofence, isNull);
      expect(withCond.copyWith().conditionGroup, isNotNull);
    });

    test('RuleHistoryEntry, RuleEvaluationContext и исключения', () {
      final entry = RuleHistoryEntry.fromJson(<String, dynamic>{
        'id': '1',
        'ruleId': 'r',
        'ruleName': 'R',
        'trigger': 'cron',
        'action': 'notify',
        'status': 'skipped',
        'message': 'm',
        'at': '1234',
      });
      expect(entry.at, 1234);
      expect(entry.isSkipped, isTrue);
      expect(entry.isOk, isFalse);
      expect(entry.isError, isFalse);
      expect(entry.toJson()['id'], '1');
      expect(entry.atLocal.millisecondsSinceEpoch ~/ 1000, greaterThan(0));

      final bad = RuleHistoryEntry.fromJson(<String, dynamic>{
        'id': '2',
        'status': 'weird',
        'at': true,
      });
      expect(bad.status, 'ok');
      expect(bad.at, 0);

      final numeric = RuleHistoryEntry.fromJson(<String, dynamic>{
        'id': '3',
        'status': 'error',
        'at': 77.9,
      });
      expect(numeric.at, 77);
      expect(numeric.isError, isTrue);

      final now = DateTime(2026, 12, 28, 9, 30);
      final ctx = RuleEvaluationContext(nowLocal: now);
      expect(ctx.effectiveMinuteOfDay, 9 * 60 + 30);
      expect(ctx.effectiveWeekday, DateTime.monday);
      expect(
        const RuleEvaluationContext(
          minuteOfDay: 5,
          weekday: 3,
        ).effectiveMinuteOfDay,
        5,
      );
      expect(const RuleEvaluationContext().effectiveMinuteOfDay, isNull);
      expect(const RuleEvaluationContext().effectiveWeekday, isNull);
      final copied = ctx.copyWith(
        minuteOfDay: 100,
        weekday: 2,
        batteryLevel: 50,
        charging: true,
        network: const NetworkState.wifi(ssid: 'X'),
        ssid: 'X',
        trustedNetwork: true,
        deviceOnline: true,
        peerId: 'p',
        connectedPeerIds: <String>{'p'},
        file: const FileRuleContext(peerName: 'p', peerPlatform: 'w'),
        chatKinds: <String>{'text'},
        geofenceZoneId: 'z',
        geofenceInside: true,
      );
      expect(copied.minuteOfDay, 100);
      expect(copied.weekday, 2);
      expect(copied.ssid, 'X');
      expect(copied.geofenceZoneId, 'z');
      expect(copied.geofenceInside, isTrue);
      expect(copied.connectedPeerIds, <String>{'p'});

      expect(const RuleValidationException('bad').toString(), 'bad');

      final listError = validateAutomationRulesForStorage(<AutomationRule>[
        _rule(
          'bad',
          AutomationRuleType.timeReached,
          AutomationRuleAction.notify,
          name: '   ',
          atMinute: 2000,
        ),
      ]);
      expect(listError, contains('правило #1'));
    });
  });

  group('RulesEngine: cron, хранение и автосинхронизация', () {
    test('CronExpression: ошибки разбора и семантика dom/dow', () {
      for (final bad in <String>[
        '0,,1 * * * *',
        '*/2/3 * * * *',
        '1-2-3 * * * *',
        'a-b * * * *',
        '0-60 * * * *',
        '5-1 * * * *',
        '',
      ]) {
        expect(CronExpression.validate(bad), isNotNull, reason: bad);
      }
      final stepped = CronExpression.parse('5/15 * * * *');
      expect(stepped.minutes, containsAll(<int>[5, 20, 35, 50]));

      final bothRestricted = CronExpression.parse('0 9 1 * 1');
      // Понедельник 28-го: совпадает по дню недели.
      expect(bothRestricted.matches(DateTime(2026, 12, 28, 9)), isTrue);
      // Вторник 1-го: совпадает по дню месяца.
      expect(bothRestricted.matches(DateTime(2026, 12, 1, 9)), isTrue);
      // Среда 2-го: не совпадает ни по одному.
      expect(bothRestricted.matches(DateTime(2026, 12, 2, 9)), isFalse);

      final anyDay = CronExpression.parse('0 9 * * *');
      expect(anyDay.matches(DateTime(2026, 12, 30, 9)), isTrue);
      expect(anyDay.matches(DateTime(2026, 12, 30, 8)), isFalse);
      expect(formatMinuteOfDay(-1), '23:59');
    });

    test('RulesEngine: история, скрипты, allowlist, CRUD', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final engine = RulesEngine(
          db: db,
          clock: () => DateTime.utc(2026, 12, 29),
        );
        expect(engine.revisionStore, isNotNull);
        engine.attachCryptoRevisionSigner(
          CryptoService(secretStore: InMemorySecretStore()),
        );

        // История: >100 записей обрезается, не-список и битые записи безопасны.
        await db.setKv(
          KvKeys.automationHistory,
          jsonEncode(
            List<Map<String, dynamic>>.generate(
              105,
              (i) => <String, dynamic>{'id': 'h$i', 'at': i},
            ),
          ),
        );
        final trimmed = await engine.loadHistory();
        expect(trimmed.length, RulesEngine.maxHistoryEntries);
        expect(trimmed.first.id, 'h0');

        await db.setKv(KvKeys.automationHistory, '{"a":1}');
        expect(await engine.loadHistory(), isEmpty);
        await db.setKv(
          KvKeys.automationHistory,
          jsonEncode(<Object?>[
            'not-map',
            <String, dynamic>{'id': ''},
            <String, dynamic>{'id': 'ok'},
          ]),
        );
        expect((await engine.loadHistory()).single.id, 'ok');

        // Разрешённые скрипты.
        await db.setKv(KvKeys.automationApprovedScripts, '{"a":1}');
        expect(await engine.loadApprovedScripts(), isEmpty);
        await db.setKv(KvKeys.automationApprovedScripts, '{broken');
        expect(await engine.loadApprovedScripts(), isEmpty);
        await db.setKv(
          KvKeys.automationApprovedScripts,
          jsonEncode(<Object?>['', 123, 'a.txt', 'a.txt']),
        );
        final scripts = await engine.loadApprovedScripts();
        expect(scripts.length, 1);
        await engine.approveScript('');
        await engine.approveScript('a.txt');
        await engine.approveScript('a.txt');
        expect((await engine.loadApprovedScripts()).length, 1);
        expect(await engine.isScriptApproved(''), isFalse);
        expect(await engine.isScriptApproved('a.txt'), isTrue);
        await engine.revokeScript('');
        await engine.revokeScript('missing.txt');
        await engine.revokeScript('a.txt');
        expect(await engine.isScriptApproved('a.txt'), isFalse);

        // Allowlist webhook.
        await db.setKv(automationWebhookAllowlistKey, '{"a":1}');
        expect(await engine.loadWebhookAllowlist(), isEmpty);
        await db.setKv(automationWebhookAllowlistKey, '{broken');
        expect(await engine.loadWebhookAllowlist(), isEmpty);
        await db.setKv(
          automationWebhookAllowlistKey,
          jsonEncode(<Object?>[
            123,
            'https://Example.COM/',
            'https://example.com',
          ]),
        );
        expect(await engine.loadWebhookAllowlist(), <String>[
          'https://example.com',
        ]);
        await engine.saveWebhookAllowlist(<String>[
          'bad',
          'https://Example.COM/',
          'https://example.com',
          'http://insecure.example.com',
        ]);
        expect(await engine.loadWebhookAllowlist(), <String>[
          'https://example.com',
        ]);

        // CRUD правил.
        final ruleA = _rule(
          'r-a',
          AutomationRuleType.cron,
          AutomationRuleAction.notify,
          cron: '0 9 * * *',
        );
        final ruleB = _rule(
          'r-b',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          requireTrusted: true,
        );
        await engine.addRule(ruleA);
        await engine.addRule(ruleA.copyWith(name: 'Обновлено'));
        expect((await engine.loadRules()).single.name, 'Обновлено');
        await engine.addRule(ruleB);
        await engine.setRuleEnabled(ruleB.id, false);
        await engine.setRuleEnabled('missing', true);
        final loaded = await engine.loadRules();
        expect(loaded.length, 2);
        expect(loaded.firstWhere((r) => r.id == ruleB.id).enabled, isFalse);
        await engine.removeRule(ruleB.id);
        expect((await engine.loadRules()).single.id, ruleA.id);
        expect(
          engine.newRuleId(AutomationRuleType.cron),
          startsWith('rule-cron-'),
        );
      } finally {
        await db.close();
      }
    });

    test('RulesEngine: сети, allow/pause, файлы и устройства', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final engine = RulesEngine(db: db);

        // Событийные триггеры не влияют на автосинхронизацию.
        final eventRules = <AutomationRule>[
          for (final type in <AutomationRuleType>[
            AutomationRuleType.deviceConnected,
            AutomationRuleType.networkChanged,
            AutomationRuleType.syncCompleted,
            AutomationRuleType.cron,
            AutomationRuleType.chatEvent,
            AutomationRuleType.charging,
            AutomationRuleType.geofence,
            AutomationRuleType.timeReached,
          ])
            _rule('e-${type.name}', type, AutomationRuleAction.pause),
        ];
        expect(
          engine
              .evaluateAutoSyncRules(
                eventRules,
                const SyncRuleContext(weekday: 1, minuteOfDay: 600),
              )
              .allowed,
          isTrue,
        );

        await engine.saveRules(<AutomationRule>[
          _rule(
            'sched',
            AutomationRuleType.schedule,
            AutomationRuleAction.pause,
            daysMask: 1,
            startMinute: 0,
            endMinute: 60,
          ),
        ]);
        final fromDb = await engine.evaluateAutoSyncFromDb(
          const SyncRuleContext(weekday: 1, minuteOfDay: 30),
        );
        expect(fromDb.allowed, isFalse);

        // _networkFromSyncContext: wifi / mobile / roaming + conditionGroup.
        final wifiCondition = _leaf(
          RuleConditionField.networkType,
          RuleConditionOperator.eq,
          'wifi',
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[
              _rule(
                'net-wifi',
                AutomationRuleType.network,
                AutomationRuleAction.pause,
                networkType: 'wifi',
                conditionGroup: wifiCondition,
              ),
            ],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              ssid: 'Home',
              trustedNetwork: true,
              networkType: 'wifi',
            ),
          ).allowed,
          isTrue,
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[
              _rule(
                'net-mobile',
                AutomationRuleType.network,
                AutomationRuleAction.pause,
                networkType: 'mobile',
                conditionGroup: _leaf(
                  RuleConditionField.networkType,
                  RuleConditionOperator.eq,
                  'mobile',
                ),
              ),
            ],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              networkType: 'mobile',
            ),
          ).allowed,
          isTrue,
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[
              _rule(
                'net-roaming',
                AutomationRuleType.network,
                AutomationRuleAction.pause,
                networkType: 'mobile',
                conditionGroup: _leaf(
                  RuleConditionField.networkType,
                  RuleConditionOperator.eq,
                  'mobile',
                ),
              ),
            ],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              networkType: 'roaming',
            ),
          ).allowed,
          isTrue,
        );

        // Несовпадение типа/пустой тип/SSID → блокировка.
        final netWifi = _rule(
          'net',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          networkType: 'wifi',
          ssidPattern: 'Home*',
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[netWifi],
            const SyncRuleContext(weekday: 1, minuteOfDay: 600, ssid: 'Home'),
          ).allowed,
          isFalse,
        );
        final netRoaming = _rule(
          'net-r',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          networkType: 'roaming',
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[netRoaming],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              networkType: 'wifi',
            ),
          ).allowed,
          isFalse,
        );
        final netOffline = _rule(
          'net-o',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          networkType: 'offline',
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[netOffline],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              networkType: 'offline',
            ),
          ).allowed,
          isTrue,
        );
        final netPattern = _rule(
          'net-p',
          AutomationRuleType.network,
          AutomationRuleAction.pause,
          ssidPattern: 'Office*',
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[netPattern],
            const SyncRuleContext(weekday: 1, minuteOfDay: 600, ssid: 'Home'),
          ).allowed,
          isFalse,
        );

        // allow-правила: несовпадения и совпадение.
        const baseCtx = SyncRuleContext(
          weekday: 1,
          minuteOfDay: 600,
          ssid: 'Home',
          trustedNetwork: false,
          networkType: 'wifi',
        );
        expect(
          engine.evaluateAutoSyncRules(<AutomationRule>[
            _rule(
              'allow-trust',
              AutomationRuleType.network,
              AutomationRuleAction.allow,
              requireTrusted: true,
            ),
          ], baseCtx).allowed,
          isTrue,
        );
        expect(
          engine.evaluateAutoSyncRules(<AutomationRule>[
            _rule(
              'allow-ssid',
              AutomationRuleType.network,
              AutomationRuleAction.allow,
              ssidPattern: 'Office*',
            ),
          ], baseCtx).allowed,
          isTrue,
        );
        expect(
          engine.evaluateAutoSyncRules(
            <AutomationRule>[
              _rule(
                'allow-type',
                AutomationRuleType.network,
                AutomationRuleAction.allow,
                networkType: 'mobile',
              ),
            ],
            const SyncRuleContext(
              weekday: 1,
              minuteOfDay: 600,
              ssid: 'Home',
              networkType: 'wifi',
            ),
          ).allowed,
          isTrue,
        );
        expect(
          engine.evaluateAutoSyncRules(<AutomationRule>[
            _rule(
              'allow-empty',
              AutomationRuleType.network,
              AutomationRuleAction.allow,
            ),
          ], baseCtx).allowed,
          isTrue,
        );
        final allowAll = engine.evaluateAutoSyncRules(<AutomationRule>[
          _rule(
            'allow-ok',
            AutomationRuleType.network,
            AutomationRuleAction.allow,
            ssidPattern: 'Home*',
            networkType: 'wifi',
          ),
        ], baseCtx);
        expect(allowAll.allowed, isTrue);
        expect(allowAll.reason, contains('Разрешено правилом'));

        // Устройства: pause запрещает, allow перекрывает последующий skip.
        const deviceCtx = FileRuleContext(
          peerName: 'Pixel 8',
          peerPlatform: 'android',
        );
        expect(
          engine.allowsPeer(<AutomationRule>[
            _rule(
              'd-pause',
              AutomationRuleType.device,
              AutomationRuleAction.pause,
              devicePattern: 'Pixel*',
              platform: 'android',
            ),
          ], deviceCtx),
          isFalse,
        );
        expect(
          engine.allowsPeer(<AutomationRule>[
            _rule(
              'd-allow',
              AutomationRuleType.device,
              AutomationRuleAction.allow,
              devicePattern: 'Pixel*',
            ),
            _rule(
              'd-skip',
              AutomationRuleType.device,
              AutomationRuleAction.skip,
              devicePattern: 'Pixel*',
            ),
          ], deviceCtx),
          isTrue,
        );

        // Файлы: skip/pause/allow и правило без условий.
        const tmpCtx = FileRuleContext(
          peerName: 'Pixel',
          peerPlatform: 'android',
          relativePath: 'docs/a.tmp',
        );
        expect(
          engine.shouldSkipFile(<AutomationRule>[
            _rule(
              'f-skip',
              AutomationRuleType.filter,
              AutomationRuleAction.skip,
              pattern: '*.tmp',
            ),
          ], tmpCtx),
          isTrue,
        );
        expect(
          engine.shouldSkipFile(<AutomationRule>[
            _rule(
              'f-pause',
              AutomationRuleType.filter,
              AutomationRuleAction.pause,
              pattern: '*.tmp',
            ),
          ], tmpCtx),
          isTrue,
        );
        expect(
          engine.shouldSkipFile(<AutomationRule>[
            _rule(
              'f-skip',
              AutomationRuleType.filter,
              AutomationRuleAction.skip,
              pattern: '*.tmp',
            ),
            _rule(
              'f-allow',
              AutomationRuleType.filter,
              AutomationRuleAction.allow,
              pattern: 'a.tmp',
            ),
          ], tmpCtx),
          isFalse,
        );
        expect(
          engine.shouldSkipFile(<AutomationRule>[
            _rule(
              'f-all-max',
              AutomationRuleType.filter,
              AutomationRuleAction.skip,
              maxSizeMb: 1,
            ),
          ], tmpCtx),
          isTrue,
        );
        expect(
          engine.shouldSkipFile(<AutomationRule>[
            _rule(
              'f-empty',
              AutomationRuleType.filter,
              AutomationRuleAction.skip,
            ),
          ], tmpCtx),
          isFalse,
        );
      } finally {
        await db.close();
      }
    });
  });

  group('DeviceRegistryService и GroupKeyService: крайние ветки', () {
    test('DeviceRegistryEntry/Event/Exception helpers', () {
      const entry = DeviceRegistryEntry(
        dbId: 1,
        deviceId: 'd1',
        name: 'Phone',
        platform: 'android',
        publicKey: 'pk',
        role: DeviceRole.trusted,
        groupLabel: 'g',
        keyId: 'k',
        fingerprint: 'f',
        x25519PublicKey: '',
        networkPolicy: NetworkPolicy.auto,
        revoked: false,
        revokedAt: null,
        lastSeenAt: null,
        lastRoute: DeviceRoute.lan,
        online: true,
      );
      expect(entry.isActiveRecipient, isTrue);
      final copy = entry.copyWith(
        name: 'Phone 2',
        platform: 'windows',
        role: DeviceRole.guest,
        groupLabel: 'g2',
        networkPolicy: NetworkPolicy.wifiOnly,
        revoked: true,
        revokedAt: DateTime.utc(2026, 12, 29),
        lastSeenAt: DateTime.utc(2026, 12, 29),
        lastRoute: DeviceRoute.cloud,
        online: false,
      );
      expect(copy.name, 'Phone 2');
      expect(copy.revokedAt, DateTime.utc(2026, 12, 29));
      expect(copy.lastRoute, DeviceRoute.cloud);
      final keep = entry.copyWith(name: 'Keep');
      expect(keep.revokedAt, isNull);
      expect(keep.lastSeenAt, isNull);
      expect(keep.toString(), contains('policy: auto'));

      final event = DeviceRegistryEvent(
        type: DeviceRegistryEventType.updated,
        deviceId: 'd1',
        at: DateTime.utc(2026, 12, 29),
        entry: entry,
      );
      expect(event.toString(), contains('updated'));
      expect(
        const DeviceRegistryException('bad').toString(),
        'DeviceRegistryException: bad',
      );
      expect(DeviceRevokedException('d1').toString(), contains('отозвано'));
    });

    test('DeviceRegistryService: tryDeviceId и кэш присутствия', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final identity = await crypto.loadOrCreateIdentity();
        final registry = DeviceRegistryService(
          db: db,
          clock: () => DateTime.utc(2026, 12, 29),
        );
        expect(DeviceRegistryService.tryDeviceId(''), isNull);
        expect(DeviceRegistryService.tryDeviceId('@@@'), isNull);
        expect(
          DeviceRegistryService.tryDeviceId(base64Encode(<int>[1, 2, 3])),
          isNull,
        );
        expect(
          DeviceRegistryService.tryDeviceId(identity.ed25519PublicKeyBase64),
          identity.deviceId,
        );

        await registry.upsertDevice(
          name: 'Phone',
          platform: 'android',
          publicKey: identity.ed25519PublicKeyBase64,
        );

        // Не-объект в кэше → пустой кэш.
        await db.setKv(KvKeys.devicePresenceCache, '[1,2]');
        expect((await registry.listDevices()).single.online, isFalse);

        // at строкой + route/online из кэша.
        await db.setKv(
          KvKeys.devicePresenceCache,
          jsonEncode(<String, dynamic>{
            identity.deviceId: <String, dynamic>{
              'route': 'cloud',
              'online': true,
              'at': '123456',
            },
            '': <String, dynamic>{'at': 1},
            'bad': 'nope',
          }),
        );
        final cached = (await registry.listDevices()).single;
        expect(cached.online, isTrue);
        expect(cached.lastRoute, DeviceRoute.cloud);

        // Кэш больше 200 записей обрезается по времени.
        final big = <String, dynamic>{};
        for (var i = 0; i < 201; i++) {
          big['peer-$i'] = <String, dynamic>{
            'route': 'lan',
            'online': true,
            'at': i,
          };
        }
        await db.setKv(KvKeys.devicePresenceCache, jsonEncode(big));
        await registry.updatePresence(
          identity.deviceId,
          DeviceRoute.lan,
          online: true,
          at: DateTime.utc(2026, 12, 29),
        );
        final raw = await db.getKv(KvKeys.devicePresenceCache);
        final decoded = jsonDecode(raw!) as Map<String, dynamic>;
        expect(decoded.length, DeviceRegistryService.maxPresenceEntries);
        expect(decoded.containsKey('peer-0'), isFalse);

        await registry.dispose();
      } finally {
        await db.close();
      }
    });

    test('GroupKeyService: toString, toJson, decode и пакеты', () async {
      expect(
        const GroupKeyException('bad').toString(),
        'GroupKeyException: bad',
      );
      final info = GroupKeyInfo(
        groupId: 'g1',
        epoch: 1,
        keyId: 'k1',
        createdAt: null,
        envelopeMemberIds: const <String>['a'],
        missingMemberIds: const <String>[],
      );
      expect(info.isComplete, isTrue);
      expect(info.toJson()['createdAtMs'], isNull);
      final infoWithDate = GroupKeyInfo(
        groupId: 'g1',
        epoch: 2,
        keyId: 'k2',
        createdAt: DateTime.utc(2026, 12, 29),
        envelopeMemberIds: const <String>['a'],
        missingMemberIds: const <String>['b'],
      );
      expect(infoWithDate.isComplete, isFalse);
      expect(infoWithDate.toJson()['createdAtMs'], isA<int>());

      final valid = GroupEncryptedContent(
        epoch: 1,
        keyId: 'k',
        nonce: base64Encode(List<int>.filled(12, 1)),
        ciphertext: base64Encode(List<int>.filled(16, 2)),
      );
      final decoded = GroupEncryptedContent.decode(valid.encode());
      expect(decoded.epoch, 1);
      expect(decoded.keyId, 'k');

      for (final raw in <String>[
        '',
        base64Encode(utf8.encode('[]')),
        base64Encode(utf8.encode('{"v":9,"epoch":1}')),
        base64Encode(utf8.encode('{"epoch":0}')),
        base64Encode(
          utf8.encode('{"epoch":1,"nonce":"!!!","ciphertext":"!!!"}'),
        ),
        base64Encode(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'epoch': 1,
              'nonce': base64Encode(<int>[1, 2, 3]),
              'ciphertext': base64Encode(List<int>.filled(16, 2)),
            }),
          ),
        ),
      ]) {
        expect(
          () => GroupEncryptedContent.decode(raw),
          throwsA(isA<GroupKeyException>()),
          reason: raw,
        );
      }

      final db = AppDatabase(NativeDatabase.memory());
      try {
        final cryptoA = CryptoService(secretStore: InMemorySecretStore());
        await cryptoA.loadOrCreateIdentity();
        final service = GroupKeyService(
          db: db,
          crypto: cryptoA,
          clock: () => DateTime.utc(2026, 12, 29),
        );
        final empty = await service.buildKeyEnvelopesForRpc('g1');
        expect(empty['epoch'], 0);
        expect(empty['envelopes'], isEmpty);

        await expectLater(
          service.handleIncomingGroupKeyEnvelope(<String, dynamic>{
            'groupId': 'g1',
          }),
          throwsA(isA<GroupKeyException>()),
        );
        // Одиночный конверт с memberDeviceId, но неполный → ошибка полей.
        await expectLater(
          service.handleIncomingGroupKeyEnvelope(<String, dynamic>{
            'groupId': 'g1',
            'memberDeviceId': 'dev',
            'epoch': 'not-number',
            'createdAtMs': '2026-12-29T00:00:00Z',
          }),
          throwsA(isA<GroupKeyException>()),
        );
      } finally {
        await db.close();
      }
    });
  });

  group('DiscoveryService: крайние ветки', () {
    test('getters, ручные точки, endpoints и статус сети', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final now = DateTime.utc(2026, 12, 29);
        final fake = _FakeNetworkInfo()
          ..ssid = '"Home"'
          ..bssid = '"AA:BB:CC:DD:EE:FF"'
          ..ip = '192.168.1.10';
        final discovery = DiscoveryService(
          db: db,
          crypto: crypto,
          localName: 'PC',
          localPlatform: 'windows',
          networkInfo: fake,
        );
        expect(discovery.isRunning, isFalse);
        expect(discovery.isDiscovering, isFalse);
        expect(discovery.isBroadcasting, isFalse);
        expect(discovery.isMulticastLockHeld, isFalse);
        expect(discovery.lastBroadcastEventAt, isNull);
        expect(discovery.lastError, isNull);
        expect(discovery.mdnsPeers, isEmpty);
        expect(await discovery.refreshMulticastState(), isFalse);

        final manual = discovery.addManualEndpoint(
          ip: ' 10.0.0.5 ',
          port: 48720,
        );
        expect(manual.ip, '10.0.0.5');
        expect(discovery.peers, hasLength(1));
        discovery.removeManualEndpoint('10.0.0.5', 48720);
        expect(discovery.peers, isEmpty);

        // Два сопряжённых устройства с адресами → сортировка comparator.
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final cryptoC = CryptoService(secretStore: InMemorySecretStore());
        final idB = await cryptoB.loadOrCreateIdentity();
        final idC = await cryptoC.loadOrCreateIdentity();
        await db.upsertPairedDevice(
          name: 'B',
          platform: 'android',
          publicKey: idB.ed25519PublicKeyBase64,
          lastIp: '10.0.0.9',
          port: 48721,
        );
        await db.upsertPairedDevice(
          name: 'C',
          platform: 'android',
          publicKey: idC.ed25519PublicKeyBase64,
          lastIp: '10.0.0.8',
          port: 48722,
        );
        final endpoints = await discovery.collectEndpoints();
        expect(endpoints.length, 2);
        expect(endpoints.every((peer) => peer.paired), isTrue);

        await db.addTrustedNetwork(ssid: 'Home', bssid: 'AA:BB:CC:DD:EE:FF');
        final status = await discovery.getTrustedNetworkStatus();
        expect(status.trusted, isTrue);
        expect(status.message, contains('в списке доверенных'));
        expect(status.message, contains('выключен'));

        // Повторный вызов при running && !discovering.
        final discovery2 = DiscoveryService(
          db: db,
          crypto: crypto,
          localName: 'PC',
          localPlatform: 'windows',
          networkInfo: fake,
        );
        await discovery2.start();
        final found = await discovery2.discoverPairedPeers(
          timeout: const Duration(milliseconds: 60),
        );
        expect(found, isNotEmpty);
        await discovery2.dispose();

        await discovery.dispose();
        expect(now.year, 2026);
      } finally {
        await db.close();
      }
    });
  });

  group('RuleAutomationService: дополнительные ветки', () {
    late AppDatabase db;
    late DateTime now;
    final notifications = <({String title, String body})>[];

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      now = DateTime(2026, 12, 29, 10);
      notifications.clear();
    });

    tearDown(() async {
      await db.close();
    });

    Future<bool> notifyCollect({
      required String title,
      required String body,
      int id = 0,
    }) async {
      notifications.add((title: title, body: body));
      return true;
    }

    test('parseScriptArgs и dry-run: валидация, провайдеры, лимиты', () async {
      expect(parseScriptArgs(r'''a "b \" c" d'''), <String>['a', 'b " c', 'd']);
      expect(parseScriptArgs(r'''a\ b \"c\"'''), <String>['a b', '"c"']);
      expect(parseScriptArgs("'unclosed"), <String>['unclosed']);
      expect(parseScriptArgs('  '), isEmpty);

      final service = RuleAutomationService(
        db: db,
        clock: () => now,
        isWindowsProvider: () => true,
      );
      try {
        final badNetwork = await service.dryRunRule(
          _rule(
            'n',
            AutomationRuleType.network,
            AutomationRuleAction.pause,
            ssidPattern: 'Home*',
            networkType: 'bogus',
          ),
        );
        expect(badNetwork.errors.join(), contains('Неизвестный тип сети'));

        final badNetworkChanged = await service.dryRunRule(
          _rule(
            'nc',
            AutomationRuleType.networkChanged,
            AutomationRuleAction.notify,
            networkType: 'bogus',
          ),
        );
        expect(
          badNetworkChanged.errors.join(),
          contains('Неизвестный тип сети'),
        );

        final geoMissing = await service.dryRunRule(
          _rule(
            'g-missing',
            AutomationRuleType.geofence,
            AutomationRuleAction.notify,
          ),
        );
        expect(geoMissing.errors.join(), contains('не задана зона'));

        final geoBad = await service.dryRunRule(
          _rule(
            'g-bad',
            AutomationRuleType.geofence,
            AutomationRuleAction.notify,
            geofence: const GeofenceTrigger(zoneId: '  '),
          ),
        );
        expect(geoBad.errors.join(), contains('геозоны'));

        final badTime = await service.dryRunRule(
          _rule(
            't1',
            AutomationRuleType.timeReached,
            AutomationRuleAction.notify,
            atMinute: 2000,
            daysMask: 1,
          ),
        );
        expect(badTime.errors.join(), contains('Время срабатывания'));

        final badDays = await service.dryRunRule(
          _rule(
            't2',
            AutomationRuleType.timeReached,
            AutomationRuleAction.notify,
            atMinute: 600,
            daysMask: 0,
          ),
        );
        expect(badDays.errors.join(), contains('ни один день'));

        final badCondition = await service.dryRunRule(
          _rule(
            'cond',
            AutomationRuleType.charging,
            AutomationRuleAction.notify,
            conditionGroup: const RuleCondition.invalid('bad'),
          ),
        );
        expect(badCondition.errors.join(), contains('Некорректное условие'));

        final findRule = await service.dryRunRule(
          _rule(
            'fd',
            AutomationRuleType.deviceConnected,
            AutomationRuleAction.findDevice,
          ),
        );
        expect(findRule.warnings.join(), contains('поиска устройства'));

        final syncRule = await service.dryRunRule(
          _rule(
            'sn',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.syncNow,
          ),
        );
        expect(syncRule.warnings.join(), contains('синхронизации'));

        final chatRule = await service.dryRunRule(
          _rule(
            'sc',
            AutomationRuleType.cron,
            AutomationRuleAction.sendChat,
            cron: '0 9 * * *',
            message: '   ',
          ),
        );
        expect(chatRule.errors.join(), contains('текст сообщения'));
        expect(chatRule.warnings.join(), contains('в чат'));

        final clipRule = await service.dryRunRule(
          _rule(
            'cl',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.sendClipboard,
            message: 'text',
          ),
        );
        expect(clipRule.warnings.join(), contains('буфер'));

        final cleanupRule = await service.dryRunRule(
          _rule(
            'cu',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.cleanup,
          ),
        );
        expect(cleanupRule.warnings.join(), contains('очистки'));

        final truncated = await service.dryRunRule(
          _rule(
            'long',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.notify,
            message: 'x' * 200,
          ),
        );
        expect(
          truncated.steps.any((step) => step == 'Текст действия: ${'x' * 160}'),
          isTrue,
        );

        final noNetService = RuleAutomationService(
          db: db,
          clock: () => now,
          isWindowsProvider: () => true,
        );
        final unknownNet = await noNetService.dryRunRule(
          _rule(
            'nc2',
            AutomationRuleType.networkChanged,
            AutomationRuleAction.notify,
            networkType: 'wifi',
          ),
          currentSsid: 'Home',
        );
        expect(unknownNet.warnings.join(), contains('Нет данных о типе'));
        await noNetService.dispose();

        final throwingService = RuleAutomationService(
          db: db,
          clock: () => now,
          isWindowsProvider: () => true,
          engine: _ThrowingAllowlistEngine(db: db),
        );
        final webhookDry = await throwingService.dryRunRule(
          _rule(
            'wh',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.webhook,
            webhookUrl: 'https://hooks.example.com/hook',
          ),
        );
        expect(
          webhookDry.warnings.join(),
          contains('Не удалось загрузить список'),
        );
        await throwingService.dispose();
      } finally {
        await service.dispose();
      }

      final providerService = RuleAutomationService(
        db: db,
        clock: () => now,
        isWindowsProvider: () => true,
        notify: notifyCollect,
        networkStateProvider: () async =>
            const NetworkState.wifi(ssid: 'Home', trusted: true),
        ssidProvider: () async => 'Office',
        connectionIdsProvider: () async => <String>{'peer-1'},
        powerInfoProvider: _FakePower(77, true),
        geofenceProvider: _FakeGeofence(true),
      );
      try {
        final netDry = await providerService.dryRunRule(
          _rule(
            'nc3',
            AutomationRuleType.networkChanged,
            AutomationRuleAction.notify,
            ssidPattern: 'Office*',
            networkType: 'wifi',
            requireTrusted: true,
          ),
        );
        expect(netDry.wouldTriggerNow, isTrue);

        final deviceDry = await providerService.dryRunRule(
          _rule(
            'dev',
            AutomationRuleType.deviceConnected,
            AutomationRuleAction.notify,
            devicePattern: 'peer-*',
          ),
        );
        expect(deviceDry.wouldTriggerNow, isTrue);

        final geoCondRule = _rule(
          'gc',
          AutomationRuleType.charging,
          AutomationRuleAction.notify,
          conditionGroup: RuleCondition.and(<RuleCondition>[
            _leaf(
              RuleConditionField.geofenceZone,
              RuleConditionOperator.eq,
              'zone-a',
            ),
            _leaf(RuleConditionField.charging, RuleConditionOperator.eq, true),
          ]),
        );
        final geoCondDry = await providerService.dryRunRule(geoCondRule);
        expect(geoCondDry.valid, isTrue);
        expect(geoCondDry.wouldTriggerNow, isTrue);

        final chargingDry = await providerService.dryRunRule(
          _rule(
            'ch',
            AutomationRuleType.charging,
            AutomationRuleAction.notify,
            chargingConnected: true,
          ),
        );
        expect(chargingDry.wouldTriggerNow, isTrue);
      } finally {
        await providerService.dispose();
      }

      final ssidService = RuleAutomationService(
        db: db,
        clock: () => now,
        networkStateProvider: () async => const NetworkState.wifi(ssid: 'Cafe'),
      );
      try {
        final fromNetworkSsid = await ssidService.dryRunRule(
          _rule(
            'nc4',
            AutomationRuleType.networkChanged,
            AutomationRuleAction.notify,
            ssidPattern: 'Cafe*',
          ),
        );
        expect(fromNetworkSsid.wouldTriggerNow, isTrue);
      } finally {
        await ssidService.dispose();
      }

      final geoService = RuleAutomationService(
        db: db,
        clock: () => now,
        geofenceProvider: _FakeGeofence(true, throws: true),
      );
      try {
        final mismatch = await geoService.dryRunRule(
          _rule(
            'g5',
            AutomationRuleType.geofence,
            AutomationRuleAction.notify,
            geofence: const GeofenceTrigger(zoneId: 'zone-a'),
          ),
          geofenceZoneId: 'other-zone',
        );
        expect(mismatch.wouldTriggerNow, isNull);
        expect(mismatch.warnings.join(), contains('геозоне'));

        final throws = await geoService.dryRunRule(
          _rule(
            'g6',
            AutomationRuleType.geofence,
            AutomationRuleAction.notify,
            geofence: const GeofenceTrigger(zoneId: 'zone-a'),
          ),
        );
        expect(throws.wouldTriggerNow, isNull);

        final outside = await geoService.dryRunRule(
          _rule(
            'g7',
            AutomationRuleType.geofence,
            AutomationRuleAction.notify,
            geofence: const GeofenceTrigger(zoneId: 'zone-a'),
            geofenceInside: false,
          ),
          geofenceInside: false,
        );
        expect(outside.wouldTriggerNow, isTrue);
        expect(outside.steps.join(), contains('вне зоны'));
      } finally {
        await geoService.dispose();
      }

      final powerless = RuleAutomationService(
        db: db,
        clock: () => now,
        isWindowsProvider: () => true,
      );
      try {
        final chargingUnknown = await powerless.dryRunRule(
          _rule(
            'ch2',
            AutomationRuleType.charging,
            AutomationRuleAction.notify,
          ),
        );
        expect(chargingUnknown.warnings.join(), contains('зарядки'));

        for (final kind in <String>[
          '',
          'text',
          'attachment',
          'voice',
          'group',
        ]) {
          final chatDry = await powerless.dryRunRule(
            _rule(
              'chat-$kind',
              AutomationRuleType.chatEvent,
              AutomationRuleAction.notify,
              chatKind: kind,
            ),
          );
          expect(chatDry.valid, isTrue, reason: kind);
          expect(chatDry.steps.join(), contains('Ожидает'));
        }

        final dayNotSelected = await powerless.dryRunRule(
          _rule(
            't3',
            AutomationRuleType.timeReached,
            AutomationRuleAction.notify,
            atMinute: 600,
            daysMask: 1,
          ),
          nowLocal: DateTime(2026, 12, 29, 10),
        );
        expect(dayNotSelected.wouldTriggerNow, isFalse);
      } finally {
        await powerless.dispose();
      }
    });

    test(
      'handleGeofenceChanged, handleDeviceDisconnected и poll без провайдеров',
      () async {
        final service = RuleAutomationService(
          db: db,
          clock: () => now,
          notify: notifyCollect,
          geofenceProvider: _FakeGeofence(true, throws: true),
        );
        try {
          await db.setKv(
            KvKeys.automationRules,
            jsonEncode(<Map<String, dynamic>>[
              _rule(
                'g-null',
                AutomationRuleType.geofence,
                AutomationRuleAction.notify,
              ).toJson(),
              _rule(
                'g-empty',
                AutomationRuleType.geofence,
                AutomationRuleAction.notify,
                geofence: const GeofenceTrigger(zoneId: '  '),
              ).toJson(),
              _rule(
                'g-disabled',
                AutomationRuleType.geofence,
                AutomationRuleAction.notify,
                enabled: false,
                geofence: const GeofenceTrigger(zoneId: 'zone-a'),
              ).toJson(),
              _rule(
                'g-in',
                AutomationRuleType.geofence,
                AutomationRuleAction.notify,
                geofence: const GeofenceTrigger(
                  zoneId: 'zone-a',
                  zoneLabel: 'Дом',
                ),
              ).toJson(),
              _rule(
                'g-out',
                AutomationRuleType.geofence,
                AutomationRuleAction.notify,
                geofenceInside: false,
                geofence: const GeofenceTrigger(
                  zoneId: 'zone-a',
                  zoneLabel: 'Дом',
                ),
              ).toJson(),
            ]),
          );

          service.handleDeviceDisconnected('');
          service.handleDeviceDisconnected('peer-1');

          // pollX без провайдеров — безопасные no-op.
          await service.pollConnections();
          await service.pollNetwork();
          await service.pollNetworkState();
          await service.pollCharging();
          await service.pollGeofence();

          // handleGeofenceChanged: пустой id, несовпадение, вход/выход.
          await service.handleGeofenceChanged(zoneId: '  ', inside: true);
          await service.handleGeofenceChanged(zoneId: 'zone-x', inside: true);
          await service.handleGeofenceChanged(
            zoneId: 'zone-a',
            inside: true,
            zoneLabel: 'Офис',
          );
          expect(notifications, hasLength(1));
          expect(notifications.last.body, 'Вход в зону «Офис»');
          await service.handleGeofenceChanged(
            zoneId: 'zone-a',
            inside: false,
            zoneLabel: 'Офис',
          );
          expect(notifications, hasLength(2));
          expect(notifications.last.body, 'Выход из зоны «Офис»');
        } finally {
          await service.dispose();
        }

        // pollGeofence: провайдер бросает → пропуск правила.
        final throwing = RuleAutomationService(
          db: db,
          clock: () => now,
          geofenceProvider: _FakeGeofence(true, throws: true),
        );
        try {
          await throwing.pollGeofence();
        } finally {
          await throwing.dispose();
        }

        // handleNetworkChanged с провайдером состояния и с ошибкой провайдера.
        final networkService = RuleAutomationService(
          db: db,
          clock: () => now,
          networkStateProvider: () async =>
              const NetworkState.wifi(ssid: 'Office'),
        );
        try {
          await networkService.handleNetworkChanged('Office');
        } finally {
          await networkService.dispose();
        }
        final brokenNetworkService = RuleAutomationService(
          db: db,
          clock: () => now,
          networkStateProvider: () async => throw StateError('net failed'),
        );
        try {
          await brokenNetworkService.handleNetworkChanged('Home');
        } finally {
          await brokenNetworkService.dispose();
        }
      },
    );

    test('chatEvent: text/voice, _chatKindsFor и исходящие', () async {
      await db.setKv(
        KvKeys.automationRules,
        jsonEncode(<Map<String, dynamic>>[
          _rule(
            'c-text',
            AutomationRuleType.chatEvent,
            AutomationRuleAction.notify,
            chatKind: 'text',
            message: 'text-rule',
          ).toJson(),
          _rule(
            'c-voice',
            AutomationRuleType.chatEvent,
            AutomationRuleAction.notify,
            chatKind: 'voice',
            message: 'voice-rule',
          ).toJson(),
          _rule(
            'c-cond-voice',
            AutomationRuleType.chatEvent,
            AutomationRuleAction.notify,
            message: 'voice-cond',
            conditionGroup: _leaf(
              RuleConditionField.chatKind,
              RuleConditionOperator.eq,
              'voice',
            ),
          ).toJson(),
        ]),
      );
      final service = RuleAutomationService(
        db: db,
        clock: () => now,
        notify: notifyCollect,
      );
      try {
        final voice = await _insertChat(
          db,
          id: 'm-voice',
          kind: 'voice',
          body: '',
        );
        await service.handleChatEvent(voice);
        expect(
          notifications.map((n) => n.body),
          containsAll(<String>['voice-rule', 'voice-cond']),
        );
        notifications.clear();

        final text = await _insertChat(
          db,
          id: 'm-text',
          kind: 'text',
          body: 'hello',
        );
        await service.handleChatEvent(text);
        expect(notifications.map((n) => n.body), <String>['text-rule']);
        notifications.clear();

        final outgoing = await _insertChat(
          db,
          id: 'm-out',
          kind: 'text',
          outgoing: true,
          body: 'out',
        );
        await service.handleChatEvent(outgoing);
        expect(notifications, isEmpty);
      } finally {
        await service.dispose();
      }
    });

    test('уведомления по умолчанию и контекст условий', () async {
      final service = RuleAutomationService(
        db: db,
        clock: () => now,
        notify: notifyCollect,
        networkStateProvider: () async => const NetworkState.wifi(ssid: 'Home'),
        connectionIdsProvider: () async => <String>{'peer-1'},
      );
      try {
        // _buildRuleContext: сеть из провайдера (syncCompleted + условие).
        await db.setKv(
          KvKeys.automationRules,
          jsonEncode(<Map<String, dynamic>>[
            _rule(
              's-net',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.notify,
              conditionGroup: _leaf(
                RuleConditionField.networkType,
                RuleConditionOperator.eq,
                'wifi',
              ),
            ).toJson(),
            _rule(
              's-online',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.notify,
              message: 'online',
              conditionGroup: _leaf(
                RuleConditionField.deviceOnline,
                RuleConditionOperator.eq,
                true,
              ),
            ).toJson(),
            _rule(
              'd-conn',
              AutomationRuleType.deviceConnected,
              AutomationRuleAction.notify,
            ).toJson(),
            _rule(
              'n-def',
              AutomationRuleType.networkChanged,
              AutomationRuleAction.notify,
            ).toJson(),
            _rule(
              'cron-def',
              AutomationRuleType.cron,
              AutomationRuleAction.notify,
              cron: '0 9 * * *',
            ).toJson(),
            _rule(
              'chat-def',
              AutomationRuleType.chatEvent,
              AutomationRuleAction.notify,
            ).toJson(),
            _rule(
              'ch-in',
              AutomationRuleType.charging,
              AutomationRuleAction.notify,
              chargingConnected: true,
            ).toJson(),
            _rule(
              'ch-out',
              AutomationRuleType.charging,
              AutomationRuleAction.notify,
              chargingConnected: false,
            ).toJson(),
            _rule(
              'time-def',
              AutomationRuleType.timeReached,
              AutomationRuleAction.notify,
              atMinute: 600,
            ).toJson(),
            _rule(
              'geo-in',
              AutomationRuleType.geofence,
              AutomationRuleAction.notify,
              geofence: const GeofenceTrigger(
                zoneId: 'zone-a',
                zoneLabel: 'Дом',
              ),
            ).toJson(),
            _rule(
              'geo-out',
              AutomationRuleType.geofence,
              AutomationRuleAction.notify,
              geofenceInside: false,
              geofence: const GeofenceTrigger(
                zoneId: 'zone-a',
                zoneLabel: 'Дом',
              ),
            ).toJson(),
            _rule(
              'cond-ssid',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.notify,
              message: 'ssid-ok',
              conditionGroup: _leaf(
                RuleConditionField.ssid,
                RuleConditionOperator.eq,
                'Cafe',
              ),
            ).toJson(),
            _rule(
              'cond-geo',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.notify,
              message: 'geo-ok',
              conditionGroup: RuleCondition.and(<RuleCondition>[
                _leaf(
                  RuleConditionField.geofenceZone,
                  RuleConditionOperator.eq,
                  'zone-z',
                ),
                _leaf(
                  RuleConditionField.geofenceInside,
                  RuleConditionOperator.eq,
                  true,
                ),
              ]),
            ).toJson(),
          ]),
        );

        await service.handleSyncCompleted();
        expect(
          notifications.map((n) => n.body),
          contains('Синхронизация завершена'),
        );
        expect(notifications.map((n) => n.body), contains('online'));
        notifications.clear();

        service.handleDeviceConnected('peer-2');
        await service.waitForEvents();
        expect(notifications.single.body, 'Подключено устройство: peer-2');
        notifications.clear();

        service.handleDeviceConnected('peer-3', peerName: 'Pixel');
        await service.waitForEvents();
        expect(notifications.single.body, 'Подключено устройство: Pixel');
        notifications.clear();

        await service.handleNetworkChanged('Office-1');
        expect(notifications.single.body, 'Сеть изменена: Office-1');
        notifications.clear();

        await service.evaluateCron(DateTime(2026, 12, 29, 9));
        expect(notifications.single.body, 'Сработало расписание 0 9 * * *');
        notifications.clear();

        final chat1 = await _insertChat(
          db,
          id: 'n1',
          body: 'hi',
          senderName: 'Pixel',
        );
        await service.handleChatEvent(chat1);
        expect(notifications.single.body, 'Новое сообщение от Pixel');
        notifications.clear();

        final chat2 = await _insertChat(
          db,
          id: 'n2',
          body: 'hi',
          senderName: '',
        );
        await service.handleChatEvent(chat2);
        expect(notifications.single.body, 'Новое сообщение в LAN-чате');
        notifications.clear();

        await service.handleChargingChanged(true);
        expect(notifications.single.body, 'Зарядка подключена');
        notifications.clear();
        await service.handleChargingChanged(false);
        expect(notifications.single.body, 'Зарядка отключена');
        notifications.clear();

        await service.evaluateTimeReached(DateTime(2026, 12, 29, 10, 15));
        expect(notifications.single.body, startsWith('Наступило время'));

        notifications.clear();
        await service.handleGeofenceChanged(
          zoneId: 'zone-a',
          inside: true,
          zoneLabel: 'Офис',
        );
        expect(notifications.single.body, 'Вход в зону «Офис»');
        notifications.clear();
        await service.handleGeofenceChanged(
          zoneId: 'zone-a',
          inside: false,
          zoneLabel: 'Офис',
        );
        expect(notifications.single.body, 'Выход из зоны «Офис»');

        notifications.clear();
        await service.handleNetworkChanged('Cafe');
        notifications.clear();
        await service.handleSyncCompleted();
        expect(notifications.map((n) => n.body), isNot(contains('ssid-ok')));
      } finally {
        await service.dispose();
      }

      // _lastSsid подставляется в контекст условия без networkStateProvider.
      final ssidCtxService = RuleAutomationService(
        db: db,
        clock: () => now,
        notify: notifyCollect,
      );
      try {
        notifications.clear();
        await ssidCtxService.handleNetworkChanged('Cafe');
        notifications.clear();
        await ssidCtxService.handleSyncCompleted();
        expect(notifications.map((n) => n.body), contains('ssid-ok'));
      } finally {
        await ssidCtxService.dispose();
      }

      // geofenceProvider в _buildRuleContext (успех и ошибка).
      final geoOk = RuleAutomationService(
        db: db,
        clock: () => now,
        notify: notifyCollect,
        geofenceProvider: _FakeGeofence(true),
      );
      try {
        notifications.clear();
        await geoOk.handleSyncCompleted();
        expect(notifications.map((n) => n.body), contains('geo-ok'));
      } finally {
        await geoOk.dispose();
      }
      final geoFail = RuleAutomationService(
        db: db,
        clock: () => now,
        notify: notifyCollect,
        geofenceProvider: _FakeGeofence(true, throws: true),
      );
      try {
        notifications.clear();
        await geoFail.handleSyncCompleted();
        expect(notifications.map((n) => n.body), isNot(contains('geo-ok')));
      } finally {
        await geoFail.dispose();
      }
    });

    test('действия без обработчиков и результат findDevice', () async {
      final service = RuleAutomationService(
        db: db,
        clock: () => now,
        isWindowsProvider: () => true,
      );
      try {
        await db.setKv(
          KvKeys.automationRules,
          jsonEncode(<Map<String, dynamic>>[
            _rule(
              'a-find',
              AutomationRuleType.deviceConnected,
              AutomationRuleAction.findDevice,
            ).toJson(),
            _rule(
              'a-sync',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.syncNow,
            ).toJson(),
            _rule(
              'a-chat',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.sendChat,
              message: 'hi',
            ).toJson(),
            _rule(
              'a-clip',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.sendClipboard,
              message: 'x',
            ).toJson(),
            _rule(
              'a-clean',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.cleanup,
            ).toJson(),
            _rule(
              'a-script-empty',
              AutomationRuleType.cron,
              AutomationRuleAction.runScript,
              cron: '* * * * *',
              scriptPath: '   ',
            ).toJson(),
          ]),
        );
        service.handleDeviceConnected('peer-1');
        await service.waitForEvents();
        await service.handleSyncCompleted();
        await service.evaluateCron(DateTime(2026, 12, 29, 10));
        final history = await service.loadHistory();
        final messages = history.map((entry) => entry.message).toList();
        expect(
          messages,
          containsAll(<String>[
            'Поиск устройства недоступен: обработчик не настроен',
            'Запуск синхронизации недоступен: обработчик не настроен',
            'Отправка в чат недоступна: обработчик не настроен',
            'Отправка в буфер обмена недоступна: обработчик не настроен',
            'Очистка недоступна: обработчик не настроен',
            'Путь к скрипту не задан',
          ]),
        );
      } finally {
        await service.dispose();
      }

      await db.removeKv(KvKeys.automationHistory);
      await db.setKv(
        KvKeys.automationRules,
        jsonEncode(<Map<String, dynamic>>[
          _rule(
            'a-find-rule',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.findDevice,
          ).toJson(),
          _rule(
            'a-clip-empty',
            AutomationRuleType.syncCompleted,
            AutomationRuleAction.sendClipboard,
            message: '   ',
          ).toJson(),
        ]),
      );
      var findResult = false;
      final findService = RuleAutomationService(
        db: db,
        clock: () => now,
        findDevice: ({
          String? peerId,
          String? peerName,
          String? devicePattern,
        }) async => findResult,
        sendClipboard: (String text) async {},
        notify: notifyCollect,
      );
      try {
        await findService.handleSyncCompleted();
        // findDevice для syncCompleted с пустым событием → не найдено.
        var history = await findService.loadHistory();
        expect(
          history.any(
            (entry) => entry.action == 'findDevice' && entry.status == 'error',
          ),
          isTrue,
        );
        expect(
          history.any(
            (entry) => entry.message == 'Текст для буфера обмена не задан',
          ),
          isTrue,
        );

        findResult = true;
        await findService.handleSyncCompleted();
        history = await findService.loadHistory();
        expect(
          history.any(
            (entry) =>
                entry.action == 'findDevice' &&
                entry.status == 'ok' &&
                entry.message == 'Устройство найдено',
          ),
          isTrue,
        );
      } finally {
        await findService.dispose();
      }
    });

    test('runScript: _runScriptProcess для разных типов файлов', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_scripts_');
      final engine = RulesEngine(db: db, clock: () => now);
      final service = RuleAutomationService(
        db: db,
        clock: () => now,
        engine: engine,
        isWindowsProvider: () => true,
        notify: notifyCollect,
      );
      try {
        Future<void> runScript(String path, {String args = ''}) async {
          await engine.approveScript(path);
          await engine.saveRules(<AutomationRule>[
            _rule(
              'sc',
              AutomationRuleType.syncCompleted,
              AutomationRuleAction.runScript,
              scriptPath: path,
              scriptArgs: args,
            ),
          ]);
          await service.handleSyncCompleted();
        }

        final missing = '${tempDir.path}\\missing.ps1';
        await runScript(missing);
        var entry = (await service.loadHistory()).first;
        expect(entry.status, 'error');
        expect(entry.message, contains('не найден'));

        final txt = File('${tempDir.path}\\note.txt');
        await txt.writeAsString('hello');
        await runScript(txt.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'error');
        expect(entry.message, contains('Неподдерживаемый тип'));

        final noExt = File('${tempDir.path}\\noext');
        await noExt.writeAsString('hello');
        await runScript(noExt.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'error');
        expect(entry.message, contains('без расширения'));

        final okBat = File('${tempDir.path}\\ok.bat');
        await okBat.writeAsString('@echo off\r\nexit /b 0\r\n');
        await runScript(okBat.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'ok');
        expect(entry.message, contains('(код 0)'));

        final badBat = File('${tempDir.path}\\bad.bat');
        await badBat.writeAsString(
          '@echo off\r\necho boom 1>&2\r\nexit /b 3\r\n',
        );
        await runScript(badBat.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'error');
        expect(entry.message, contains('(код 3)'));
        expect(entry.message, contains('boom'));

        final okPs1 = File('${tempDir.path}\\ok.ps1');
        await okPs1.writeAsString('exit 0\r\n');
        await runScript(okPs1.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'ok', reason: entry.message);

        final fakeExe = File('${tempDir.path}\\fake.exe');
        await fakeExe.writeAsString('not a real executable');
        await runScript(fakeExe.path);
        entry = (await service.loadHistory()).first;
        expect(entry.status, 'error');
        expect(entry.message, contains('fake.exe'));
      } finally {
        await service.dispose();
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });
  });

  group('WebAccessService: дополнительные ветки', () {
    test('web API share-links: валидация, ошибки и revoke', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final env = await _WebTestEnv.create();
      try {
        await _addWebIndexedFile(
          env.db,
          env.root,
          'documents/report.txt',
          utf8.encode('report'),
        );
        expect(env.web.isPersistentEnabledCached, isFalse);

        final list = await _webRequest(
          env.port,
          'GET',
          '/api/share-links?includeInactive=yes',
          token: env.token,
        );
        expect(list.statusCode, 200);
        expect(list.json['ok'], isTrue);

        final wrongMethod = await _webRequest(
          env.port,
          'PUT',
          '/api/share-links',
          token: env.token,
        );
        expect(wrongMethod.statusCode, 405);

        final badJson = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          bytes: utf8.encode('{bad'),
          contentType: 'application/json',
        );
        expect(badJson.statusCode, 400);

        var res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': '../evil.txt',
            'ttlMinutes': 60,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 1,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
            'maxDownloads': -1,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
            'password': 123,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
            'password': 'short',
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
            'sessionTtlMinutes': 'bad',
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
            'sessionTtlMinutes': 999999,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/missing.txt',
            'ttlMinutes': 60,
          },
        );
        expect(res.statusCode, 404);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60.5,
          },
        );
        expect(res.statusCode, 400);

        res = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': '60',
            'maxDownloads': 1.0,
          },
        );
        expect(res.statusCode, 200);
        final created = res.json;
        expect(created['ok'], isTrue);
        expect('${created['url']}', contains('/s/'));
        final linkId = '${created['id']}';

        final emptyDelete = await _webRequest(
          env.port,
          'DELETE',
          '/api/share-links/',
          token: env.token,
        );
        expect(emptyDelete.statusCode, 400);
        final badDelete = await _webRequest(
          env.port,
          'DELETE',
          '/api/share-links/%25',
          token: env.token,
        );
        expect(badDelete.statusCode, 400);
        final missingDelete = await _webRequest(
          env.port,
          'DELETE',
          '/api/share-links/missing',
          token: env.token,
        );
        expect(missingDelete.statusCode, 404);
        final deleted = await _webRequest(
          env.port,
          'DELETE',
          '/api/share-links/$linkId/',
          token: env.token,
        );
        expect(deleted.statusCode, 200);
        expect(deleted.json['ok'], isTrue);

        final revokeAll = await _webRequest(
          env.port,
          'POST',
          '/api/share-links/revoke-all',
          token: env.token,
        );
        expect(revokeAll.statusCode, 200);
      } finally {
        await env.close();
        HttpOverrides.global = previous;
      }
    });

    test('share-ссылки: жизненный цикл, пароль, range и ошибки', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final env = await _WebTestEnv.create(withCrypto: true);
      try {
        await env.crypto.loadOrCreateIdentity();
        await _addWebIndexedFile(
          env.db,
          env.root,
          'documents/report.txt',
          utf8.encode('0123456789abcdef'),
        );
        await _addWebIndexedFile(
          env.db,
          env.root,
          'documents/gone.txt',
          utf8.encode('gone'),
        );

        // Переподключение сервиса ссылок на работающем сервере.
        env.web.setShareLinks(null);
        env.web.setShareLinks(env.share);

        final created = await env.web.createShareLink(
          relativePath: 'documents/report.txt',
          ttl: const Duration(minutes: 10),
        );
        final token = created.link.token;
        final direct = await _webRequest(env.port, 'GET', '/s/$token');
        expect(direct.statusCode, 200);
        expect(direct.text, '0123456789abcdef');
        expect(direct.header('content-disposition'), contains('attachment'));

        final trailing = await _webRequest(env.port, 'GET', '/s/$token/');
        expect(trailing.statusCode, 200);

        final postLink = await _webRequest(
          env.port,
          'POST',
          '/s/$token',
          bytes: <int>[],
        );
        expect(postLink.statusCode, 405);

        final getUnlock = await _webRequest(
          env.port,
          'GET',
          '/s/$token/unlock',
        );
        expect(getUnlock.statusCode, 404);

        final badUnlockToken = await _webRequest(
          env.port,
          'POST',
          '/s/x/unlock',
          bytes: utf8.encode('password=abcdefgh'),
          contentType: 'application/x-www-form-urlencoded',
        );
        expect(badUnlockToken.statusCode, 404);

        final trailingUnlock = await _webRequest(
          env.port,
          'POST',
          '/s/$token/unlock/',
          bytes: utf8.encode('x'),
          contentType: 'text/plain',
        );
        expect(trailingUnlock.statusCode, 415);

        final nonPasswordUnlock = await _webRequest(
          env.port,
          'POST',
          '/s/$token/unlock',
          bytes: utf8.encode('password=abcdefgh'),
          contentType: 'application/x-www-form-urlencoded',
        );
        expect(nonPasswordUnlock.statusCode, 404);

        final badRange = await _webRequest(
          env.port,
          'GET',
          '/s/$token',
          headers: <String, String>{'range': 'bytes=abc'},
        );
        expect(badRange.statusCode, 416);

        final head = await _webRequest(env.port, 'HEAD', '/s/$token');
        expect(head.statusCode, 200);
        expect(head.header('content-length'), '16');

        // Ссылка с паролем: unlock, cookie-сессия и continuation range.
        final pwdCreated = await env.web.createShareLink(
          relativePath: 'documents/report.txt',
          ttl: const Duration(minutes: 10),
          password: 'Sup3r-secret!',
          maxDownloads: 1,
        );
        final pToken = pwdCreated.link.token;
        final unlockPage = await _webRequest(env.port, 'GET', '/s/$pToken');
        expect(unlockPage.statusCode, 200);
        expect(unlockPage.text, contains('nonce'));
        final badNonce = await _webRequest(
          env.port,
          'POST',
          '/s/$pToken/unlock',
          bytes: utf8.encode('nonce=bad&password=wrongpass'),
          contentType: 'application/x-www-form-urlencoded',
        );
        expect(badNonce.statusCode, 403);

        final page2 = await _webRequest(env.port, 'GET', '/s/$pToken');
        final nonce = RegExp(r'name="nonce" value="([^"]+)"')
            .firstMatch(page2.text)!
            .group(1)!;
        final unlocked = await _webRequest(
          env.port,
          'POST',
          '/s/$pToken/unlock',
          bytes: utf8.encode(
            'nonce=$nonce&password=${Uri.encodeQueryComponent('Sup3r-secret!')}',
          ),
          contentType: 'application/x-www-form-urlencoded',
          followRedirects: false,
        );
        expect(unlocked.statusCode, 303);
        final setCookie = unlocked.header('set-cookie') ?? '';
        expect(setCookie, contains('lansync_share='));
        final shareCookie = setCookie.split(';').first.trim();

        final headUnlock = await _webRequest(env.port, 'HEAD', '/s/$pToken');
        expect(headUnlock.statusCode, 200);
        expect(headUnlock.bytes, isEmpty);

        final part1 = await _webRequest(
          env.port,
          'GET',
          '/s/$pToken',
          cookie: shareCookie,
          headers: <String, String>{'range': 'bytes=0-3'},
        );
        expect(part1.statusCode, 206);
        expect(part1.text, '0123');
        final part2 = await _webRequest(
          env.port,
          'GET',
          '/s/$pToken',
          cookie: shareCookie,
          headers: <String, String>{'range': 'bytes=4-7'},
        );
        expect(part2.statusCode, 206);
        expect(part2.text, '4567');

        // Лимит исчерпан: HEAD без cookie показывает страницу разблокировки.
        final headLimited = await _webRequest(env.port, 'HEAD', '/s/$pToken');
        expect(headLimited.statusCode, 200);
        expect(headLimited.bytes, isEmpty);

        // Обычная ссылка с лимитом 1.
        final limitCreated = await env.web.createShareLink(
          relativePath: 'documents/report.txt',
          ttl: const Duration(minutes: 10),
          maxDownloads: 1,
        );
        final limitToken = limitCreated.link.token;
        final first = await _webRequest(env.port, 'GET', '/s/$limitToken');
        expect(first.statusCode, 200);
        final second = await _webRequest(env.port, 'GET', '/s/$limitToken');
        expect(second.statusCode, 410);
        expect(second.text, contains('Лимит скачиваний'));

        // Истёкшая ссылка.
        final expiredCreated = await env.web.createShareLink(
          relativePath: 'documents/report.txt',
          ttl: const Duration(minutes: 10),
        );
        env.clock.now = env.clock.now.add(const Duration(minutes: 20));
        final expired = await _webRequest(
          env.port,
          'GET',
          '/s/${expiredCreated.link.token}',
        );
        expect(expired.statusCode, 410);
        expect(expired.text, contains('истекла'));

        // Отозванная ссылка.
        final revokedCreated = await env.web.createShareLink(
          relativePath: 'documents/report.txt',
          ttl: const Duration(minutes: 10),
        );
        await env.web.revokeShareLink(revokedCreated.link.id);
        final revoked = await _webRequest(
          env.port,
          'GET',
          '/s/${revokedCreated.link.token}',
        );
        expect(revoked.statusCode, 410);
        expect(revoked.text, contains('отозвана'));

        // Файл удалён с диска.
        final goneCreated = await env.web.createShareLink(
          relativePath: 'documents/gone.txt',
          ttl: const Duration(minutes: 10),
        );
        await File('${env.root.path}/documents/gone.txt').delete();
        final gone = await _webRequest(
          env.port,
          'GET',
          '/s/${goneCreated.link.token}',
        );
        expect(gone.statusCode, 404);
        expect(gone.text, contains('Файл недоступен'));

        // Сервис ссылок отключён: 404 и 503.
        env.web.setShareLinks(null);
        final noService = await _webRequest(env.port, 'GET', '/s/$token');
        expect(noService.statusCode, 404);
        final noServiceApi = await _webRequest(
          env.port,
          'GET',
          '/api/share-links',
          token: env.token,
        );
        expect(noServiceApi.statusCode, 200);
        final createNoService = await _webRequest(
          env.port,
          'POST',
          '/api/share-links',
          token: env.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/report.txt',
            'ttlMinutes': 60,
          },
        );
        expect(createNoService.statusCode, 503);
      } finally {
        await env.close();
        HttpOverrides.global = previous;
      }
    });

    test('QR-вход, гости, загрузки и превью', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final env = await _WebTestEnv.create();
      try {
        // QR: trailing slash и cookie.
        final qr = await env.web.createQrLogin(
          ttl: const Duration(seconds: 30),
        );
        final qrToken = Uri.parse(qr.primaryUrl).path.substring('/qr/'.length);
        final qrLogin = await _webRequest(
          env.port,
          'GET',
          '/qr/$qrToken/',
          followRedirects: false,
        );
        expect(qrLogin.statusCode, 303);
        expect(qrLogin.header('set-cookie'), contains('lansync_token='));

        final quotedCookie = await _webRequest(
          env.port,
          'GET',
          '/api/status',
          cookie: 'lansync_token="${env.token}"',
        );
        expect(quotedCookie.statusCode, 200);

        // Истёкший QR.
        final qrExpired = await env.web.createQrLogin(
          ttl: const Duration(seconds: 30),
        );
        final qrExpiredToken = Uri.parse(qrExpired.primaryUrl).path
            .substring('/qr/'.length);
        env.clock.now = env.clock.now.add(const Duration(minutes: 1));
        final expiredQr = await _webRequest(
          env.port,
          'GET',
          '/qr/$qrExpiredToken',
        );
        expect(expiredQr.statusCode, 410);

        // Веб-доступ выключен после создания QR.
        final qrDisabled = await env.web.createQrLogin(
          ttl: const Duration(seconds: 30),
        );
        final qrDisabledToken = Uri.parse(qrDisabled.primaryUrl).path
            .substring('/qr/'.length);
        await env.db.setKv(KvKeys.webAccessEnabled, 'false');
        final disabledQr = await _webRequest(
          env.port,
          'GET',
          '/qr/$qrDisabledToken',
        );
        expect(disabledQr.statusCode, 403);
        await expectLater(env.web.createQrLogin(), throwsA(isA<StateError>()));
        await env.db.setKv(KvKeys.webAccessEnabled, 'true');

        // Вытеснение старых QR-токенов (лимит 64).
        for (var i = 0; i < 65; i++) {
          await env.web.createQrLogin(ttl: const Duration(minutes: 2));
        }

        // Гостевой режим.
        final guest = await env.web.startGuest(ttl: const Duration(minutes: 5));
        final guestHome = await _webRequest(
          env.port,
          'GET',
          '/',
          token: guest.code,
        );
        expect(guestHome.statusCode, 200);
        final guestList = await _webRequest(
          env.port,
          'GET',
          '/api/guest/list',
          token: guest.code,
        );
        expect(guestList.statusCode, 200);
        expect(guestList.json['files'], isEmpty);

        final guestUpload = await _webRequest(
          env.port,
          'POST',
          '/api/guest/upload?name=hello.txt',
          token: guest.code,
          bytes: utf8.encode('hi'),
        );
        expect(guestUpload.statusCode, 200);
        expect(guestUpload.json['ok'], isTrue);
        final guestList2 = await _webRequest(
          env.port,
          'GET',
          '/api/guest/list',
          token: guest.code,
        );
        expect(guestList2.json['files'], contains('hello.txt'));

        final guestUnknown = await _webRequest(
          env.port,
          'GET',
          '/api/guest/unknown',
          token: guest.code,
        );
        expect(guestUnknown.statusCode, 404);

        // Гость истёк по часам.
        final guestExp = await env.web.startGuest(
          ttl: const Duration(minutes: 5),
        );
        env.clock.now = env.clock.now.add(const Duration(minutes: 10));
        final expiredGuest = await _webRequest(
          env.port,
          'GET',
          '/api/guest/list',
          token: guestExp.code,
        );
        expect(expiredGuest.statusCode, 403);

        // Короткий таймер гостя очищает код.
        final guestTimer = await env.web.startGuest(
          ttl: const Duration(milliseconds: 60),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final timerGuest = await _webRequest(
          env.port,
          'GET',
          '/api/guest/list',
          token: guestTimer.code,
        );
        expect(timerGuest.statusCode, 403);

        // Загрузки и превью.
        final upload1 = await _webRequest(
          env.port,
          'POST',
          '/api/upload?name=dup.txt',
          token: env.token,
          bytes: utf8.encode('a'),
        );
        expect(upload1.statusCode, 200);
        final path1 = upload1.json['path'];
        final upload2 = await _webRequest(
          env.port,
          'POST',
          '/api/upload?name=dup.txt',
          token: env.token,
          bytes: utf8.encode('b'),
        );
        expect(upload2.statusCode, 200);
        expect(upload2.json['path'], isNot(path1));

        final noName = await _webRequest(
          env.port,
          'POST',
          '/api/upload',
          token: env.token,
          bytes: <int>[],
        );
        expect(noName.statusCode, 400);

        final badPreview = await _webRequest(
          env.port,
          'GET',
          '/api/preview/abc',
          token: env.token,
        );
        expect(badPreview.statusCode, 404);
        final badDownload = await _webRequest(
          env.port,
          'GET',
          '/api/download/abc',
          token: env.token,
        );
        expect(badDownload.statusCode, 404);
        final missingDownload = await _webRequest(
          env.port,
          'GET',
          '/api/download/999999',
          token: env.token,
        );
        expect(missingDownload.statusCode, 404);

        final indexed = await _addWebIndexedFile(
          env.db,
          env.root,
          'documents/get.txt',
          utf8.encode('down'),
        );
        final download = await _webRequest(
          env.port,
          'GET',
          '/api/download/${indexed.id}',
          token: env.token,
        );
        expect(download.statusCode, 200);
        expect(download.text, 'down');
        expect(download.header('content-disposition'), contains('attachment'));

        final big = await _addWebIndexedFile(
          env.db,
          env.root,
          'documents/big.txt',
          List<int>.filled(WebAccessService.maxPreviewTextBytes + 1, 0x61),
        );
        final bigPreview = await _webRequest(
          env.port,
          'GET',
          '/api/preview/${big.id}',
          token: env.token,
        );
        expect(bigPreview.statusCode, 415);

        await env.db.removeKv(KvKeys.rootFolderPath);
        final noRoot = await _webRequest(
          env.port,
          'POST',
          '/api/upload?name=noroot.txt',
          token: env.token,
          bytes: utf8.encode('x'),
        );
        expect(noRoot.statusCode, 400);
      } finally {
        await env.close();
        HttpOverrides.global = previous;
      }
    });

    test('web: initialize с портом из KV', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final port = await _freePort();
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_web_port_',
      );
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.setKv(KvKeys.webAccessPort, '$port');
        await db.setKv(KvKeys.webAccessEnabled, 'true');
        final scanner = FileScanner(
          db: db,
          crypto: CryptoService(secretStore: InMemorySecretStore()),
        );
        final web = WebAccessService(
          db: db,
          scanner: scanner,
          localName: 'PC',
          bindAddress: InternetAddress.loopbackIPv4,
          downloadsDirProvider: () async =>
              Directory('${tempDir.path}/downloads'),
        );
        await web.initialize();
        expect(web.isRunning, isTrue);
        expect(web.boundPort, port);
        final status = await _webRequest(
          web.boundPort,
          'GET',
          '/api/status',
          token: await web.persistentToken(),
        );
        expect(status.statusCode, 200);
        await web.dispose();
      } finally {
        await db.close();
        HttpOverrides.global = previous;
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });
  });

  group('NotificationMirrorService: входящие push и настройки', () {
    test(
      'displayTitle, настройки и handleIncomingPush через loopback',
      () async {
        final now = DateTime.utc(2026, 12, 29, 12);
        expect(
          MirroredNotification(
            packageName: 'pkg',
            appName: '',
            title: '',
            body: '',
            postedAt: now,
          ).displayTitle,
          'pkg',
        );
        expect(
          MirroredNotification(
            packageName: 'pkg',
            appName: 'App',
            title: '',
            body: '',
            postedAt: now,
          ).displayTitle,
          'App',
        );
        expect(
          MirroredNotification(
            packageName: '',
            appName: '',
            title: 'Title',
            body: '',
            postedAt: now,
          ).displayTitle,
          'Title',
        );
        expect(
          MirroredNotification(
            packageName: 'pkg',
            appName: 'App',
            title: 'Title',
            body: '',
            postedAt: now,
          ).displayTitle,
          'App: Title',
        );

        final dbA = AppDatabase(NativeDatabase.memory());
        final dbB = AppDatabase(NativeDatabase.memory());
        final cryptoA = CryptoService(secretStore: InMemorySecretStore());
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final idA = await cryptoA.loadOrCreateIdentity();
        final idB = await cryptoB.loadOrCreateIdentity();
        final port = await _freePort();
        final server = TransportServer(
          crypto: cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
          onPairChannel: (_) async {},
          port: port,
        );
        final mirror = NotificationMirrorService(db: dbA, clock: () => now);
        final incoming = <MirroredNotification>[];
        final sub = mirror.incoming.listen(incoming.add);
        SecureConnection? clientConn;
        SecureConnection? serverConn;
        try {
          await mirror.setImportantOnlyEnabled(true);
          await mirror.setImportantOnlyEnabled(false);
          await mirror.initialize();
          await mirror.openListenerSettings();
          expect(await mirror.isListenerPermissionGranted(), isFalse);

          await dbA.upsertPairedDevice(
            name: 'Phone',
            platform: 'android',
            publicKey: idB.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
            port: port,
          );
          await dbB.upsertPairedDevice(
            name: 'PC',
            platform: 'windows',
            publicKey: idA.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
            port: port,
          );
          await server.start();
          final serverConnFuture = server.connections.first;
          final client = TransportClient(
            crypto: cryptoA,
            localName: 'PC',
            localPlatform: 'windows',
            lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
          );
          clientConn = await client.connect(
            host: '127.0.0.1',
            port: port,
            expectedDeviceId: idB.deviceId,
          );
          serverConn = await serverConnFuture.timeout(
            const Duration(seconds: 5),
          );

          await mirror.handleIncomingPush(clientConn, <String, dynamic>{
            'packageName': 'com.app',
            'appName': 'App',
          });
          expect(incoming, isEmpty);

          await mirror.handleIncomingPush(clientConn, <String, dynamic>{
            'packageName': 'com.app',
            'appName': 'App',
            'title': 'Hello',
            'body': 'World',
            'postedAt': 1700000000000,
            'canReply': true,
            'replyKey': 'rk-1',
          });
          expect(incoming, hasLength(1));
          expect(incoming.single.displayTitle, 'App: Hello');
          var entries = await dbA.getNotificationEntries();
          expect(entries, hasLength(1));
          expect(entries.single.canReply, isTrue);
          expect(entries.single.replyKey, 'rk-1');

          await mirror.handleIncomingPush(clientConn, <String, dynamic>{
            'packageName': 'com.other',
            'title': 'OnlyTitle',
            'postedAt': 'bad',
          });
          expect(incoming, hasLength(2));
          expect(incoming.last.displayTitle, 'com.other: OnlyTitle');
          entries = await dbA.getNotificationEntries();
          expect(entries, hasLength(2));
          expect(entries.any((entry) => entry.canReply), isTrue);
        } finally {
          await sub.cancel();
          await mirror.dispose();
          try {
            await clientConn?.close();
          } catch (_) {}
          try {
            await serverConn?.close();
          } catch (_) {}
          await server.dispose();
          await dbA.close();
          await dbB.close();
        }
      },
    );
  });

  group('VaultBridgeService: жизненный цикл и ошибки', () {
    test('initialize/setEnabled/regenerate, лимиты и 409/404', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final store = InMemorySecretStore();
        final vault = PasswordVaultService(
          db: db,
          crypto: CryptoService(secretStore: store),
          secretStore: store,
          recoveryIterations: 1000,
        );
        await vault.createVault();
        var now = DateTime.utc(2026, 12, 29, 12);
        final bridge = VaultBridgeService(
          db: db,
          vault: vault,
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          clock: () => now,
          maxFailedAuthPerMinute: 1,
        );
        try {
          expect(bridge.isRunning, isFalse);
          expect(bridge.boundPort, 0);
          final token = await bridge.setEnabled(true);
          expect(bridge.isRunning, isTrue);
          expect(bridge.boundPort, greaterThan(0));
          expect(await bridge.isEnabled(), isTrue);
          final regenerated = await bridge.regenerateToken();
          expect(regenerated, isNot(token));

          final ping = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/ping',
            token: regenerated,
          );
          expect(ping.statusCode, 200);
          expect(ping.json['initialized'], isTrue);

          final entries = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/entries?domain=example.com.',
            token: regenerated,
          );
          expect(entries.statusCode, 200);

          final notFound = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/unknown',
            token: regenerated,
          );
          expect(notFound.statusCode, 404);

          final wrong1 = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/ping',
            token: 'wrong-token-value',
          );
          expect(wrong1.statusCode, 403);
          final wrong2 = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/ping',
            token: 'wrong-token-value',
          );
          expect(wrong2.statusCode, 429);
          now = now.add(const Duration(minutes: 2));
          final wrong3 = await _webRequest(
            bridge.boundPort,
            'GET',
            '/api/ping',
            token: 'wrong-token-value',
          );
          expect(wrong3.statusCode, 403);

          await bridge.setEnabled(false);
          expect(bridge.isRunning, isFalse);
        } finally {
          await bridge.dispose();
        }

        final limited = VaultBridgeService(
          db: db,
          vault: vault,
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          maxRequestsPerMinute: 1,
        );
        try {
          await limited.setEnabled(true);
          final limitedToken = await limited.token();
          final first = await _webRequest(
            limited.boundPort,
            'GET',
            '/api/ping',
            token: limitedToken,
          );
          expect(first.statusCode, 200);
          final second = await _webRequest(
            limited.boundPort,
            'GET',
            '/api/ping',
            token: limitedToken,
          );
          expect(second.statusCode, 429);
        } finally {
          await limited.dispose();
        }

        final initBridge = VaultBridgeService(
          db: db,
          vault: vault,
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
        );
        try {
          await db.setKv(KvKeys.vaultBridgeEnabled, 'true');
          await initBridge.initialize();
          expect(initBridge.isRunning, isTrue);
        } finally {
          await initBridge.dispose();
        }

        final dbEmpty = AppDatabase(NativeDatabase.memory());
        try {
          final storeEmpty = InMemorySecretStore();
          final emptyVault = PasswordVaultService(
            db: dbEmpty,
            crypto: CryptoService(secretStore: storeEmpty),
            secretStore: storeEmpty,
            recoveryIterations: 1000,
          );
          final emptyBridge = VaultBridgeService(
            db: dbEmpty,
            vault: emptyVault,
            bindAddress: InternetAddress.loopbackIPv4,
            portOverride: 0,
          );
          try {
            await emptyBridge.setEnabled(true);
            final emptyToken = await emptyBridge.token();
            final denied = await _webRequest(
              emptyBridge.boundPort,
              'GET',
              '/api/entries?domain=example.com',
              token: emptyToken,
            );
            expect(denied.statusCode, 409);
          } finally {
            await emptyBridge.dispose();
          }
        } finally {
          await dbEmpty.close();
        }
      } finally {
        await db.close();
        HttpOverrides.global = previous;
      }
    });
  });
}
