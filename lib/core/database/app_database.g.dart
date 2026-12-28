// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $PairedDevicesTable extends PairedDevices
    with TableInfo<$PairedDevicesTable, PairedDevice> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PairedDevicesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _platformMeta = const VerificationMeta(
    'platform',
  );
  @override
  late final GeneratedColumn<String> platform = GeneratedColumn<String>(
    'platform',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _publicKeyMeta = const VerificationMeta(
    'publicKey',
  );
  @override
  late final GeneratedColumn<String> publicKey = GeneratedColumn<String>(
    'public_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastIpMeta = const VerificationMeta('lastIp');
  @override
  late final GeneratedColumn<String> lastIp = GeneratedColumn<String>(
    'last_ip',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _portMeta = const VerificationMeta('port');
  @override
  late final GeneratedColumn<int> port = GeneratedColumn<int>(
    'port',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(48720),
  );
  static const VerificationMeta _pairedAtMeta = const VerificationMeta(
    'pairedAt',
  );
  @override
  late final GeneratedColumn<DateTime> pairedAt = GeneratedColumn<DateTime>(
    'paired_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastSyncAtMeta = const VerificationMeta(
    'lastSyncAt',
  );
  @override
  late final GeneratedColumn<DateTime> lastSyncAt = GeneratedColumn<DateTime>(
    'last_sync_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _x25519PublicKeyMeta = const VerificationMeta(
    'x25519PublicKey',
  );
  @override
  late final GeneratedColumn<String> x25519PublicKey = GeneratedColumn<String>(
    'x25519_public_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _roleMeta = const VerificationMeta('role');
  @override
  late final GeneratedColumn<String> role = GeneratedColumn<String>(
    'role',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('trusted'),
  );
  static const VerificationMeta _groupLabelMeta = const VerificationMeta(
    'groupLabel',
  );
  @override
  late final GeneratedColumn<String> groupLabel = GeneratedColumn<String>(
    'group_label',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _keyIdMeta = const VerificationMeta('keyId');
  @override
  late final GeneratedColumn<String> keyId = GeneratedColumn<String>(
    'key_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _networkPolicyMeta = const VerificationMeta(
    'networkPolicy',
  );
  @override
  late final GeneratedColumn<String> networkPolicy = GeneratedColumn<String>(
    'network_policy',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('auto'),
  );
  static const VerificationMeta _revokedAtMeta = const VerificationMeta(
    'revokedAt',
  );
  @override
  late final GeneratedColumn<DateTime> revokedAt = GeneratedColumn<DateTime>(
    'revoked_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastSeenAtMeta = const VerificationMeta(
    'lastSeenAt',
  );
  @override
  late final GeneratedColumn<DateTime> lastSeenAt = GeneratedColumn<DateTime>(
    'last_seen_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastRouteMeta = const VerificationMeta(
    'lastRoute',
  );
  @override
  late final GeneratedColumn<String> lastRoute = GeneratedColumn<String>(
    'last_route',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    platform,
    publicKey,
    lastIp,
    port,
    pairedAt,
    lastSyncAt,
    x25519PublicKey,
    role,
    groupLabel,
    keyId,
    networkPolicy,
    revokedAt,
    lastSeenAt,
    lastRoute,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'paired_devices';
  @override
  VerificationContext validateIntegrity(
    Insertable<PairedDevice> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('platform')) {
      context.handle(
        _platformMeta,
        platform.isAcceptableOrUnknown(data['platform']!, _platformMeta),
      );
    } else if (isInserting) {
      context.missing(_platformMeta);
    }
    if (data.containsKey('public_key')) {
      context.handle(
        _publicKeyMeta,
        publicKey.isAcceptableOrUnknown(data['public_key']!, _publicKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_publicKeyMeta);
    }
    if (data.containsKey('last_ip')) {
      context.handle(
        _lastIpMeta,
        lastIp.isAcceptableOrUnknown(data['last_ip']!, _lastIpMeta),
      );
    }
    if (data.containsKey('port')) {
      context.handle(
        _portMeta,
        port.isAcceptableOrUnknown(data['port']!, _portMeta),
      );
    }
    if (data.containsKey('paired_at')) {
      context.handle(
        _pairedAtMeta,
        pairedAt.isAcceptableOrUnknown(data['paired_at']!, _pairedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_pairedAtMeta);
    }
    if (data.containsKey('last_sync_at')) {
      context.handle(
        _lastSyncAtMeta,
        lastSyncAt.isAcceptableOrUnknown(
          data['last_sync_at']!,
          _lastSyncAtMeta,
        ),
      );
    }
    if (data.containsKey('x25519_public_key')) {
      context.handle(
        _x25519PublicKeyMeta,
        x25519PublicKey.isAcceptableOrUnknown(
          data['x25519_public_key']!,
          _x25519PublicKeyMeta,
        ),
      );
    }
    if (data.containsKey('role')) {
      context.handle(
        _roleMeta,
        role.isAcceptableOrUnknown(data['role']!, _roleMeta),
      );
    }
    if (data.containsKey('group_label')) {
      context.handle(
        _groupLabelMeta,
        groupLabel.isAcceptableOrUnknown(data['group_label']!, _groupLabelMeta),
      );
    }
    if (data.containsKey('key_id')) {
      context.handle(
        _keyIdMeta,
        keyId.isAcceptableOrUnknown(data['key_id']!, _keyIdMeta),
      );
    }
    if (data.containsKey('network_policy')) {
      context.handle(
        _networkPolicyMeta,
        networkPolicy.isAcceptableOrUnknown(
          data['network_policy']!,
          _networkPolicyMeta,
        ),
      );
    }
    if (data.containsKey('revoked_at')) {
      context.handle(
        _revokedAtMeta,
        revokedAt.isAcceptableOrUnknown(data['revoked_at']!, _revokedAtMeta),
      );
    }
    if (data.containsKey('last_seen_at')) {
      context.handle(
        _lastSeenAtMeta,
        lastSeenAt.isAcceptableOrUnknown(
          data['last_seen_at']!,
          _lastSeenAtMeta,
        ),
      );
    }
    if (data.containsKey('last_route')) {
      context.handle(
        _lastRouteMeta,
        lastRoute.isAcceptableOrUnknown(data['last_route']!, _lastRouteMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  PairedDevice map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PairedDevice(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      platform: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}platform'],
      )!,
      publicKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}public_key'],
      )!,
      lastIp: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_ip'],
      )!,
      port: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}port'],
      )!,
      pairedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}paired_at'],
      )!,
      lastSyncAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}last_sync_at'],
      ),
      x25519PublicKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}x25519_public_key'],
      )!,
      role: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}role'],
      )!,
      groupLabel: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_label'],
      )!,
      keyId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key_id'],
      )!,
      networkPolicy: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}network_policy'],
      )!,
      revokedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}revoked_at'],
      ),
      lastSeenAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}last_seen_at'],
      ),
      lastRoute: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_route'],
      )!,
    );
  }

  @override
  $PairedDevicesTable createAlias(String alias) {
    return $PairedDevicesTable(attachedDatabase, alias);
  }
}

class PairedDevice extends DataClass implements Insertable<PairedDevice> {
  final int id;
  final String name;
  final String platform;
  final String publicKey;
  final String lastIp;
  final int port;
  final DateTime pairedAt;

  /// Время последней успешной синхронизации с устройством.
  final DateTime? lastSyncAt;

  /// Публичный ключ X25519 устройства (из QR/подтверждения сопряжения).
  final String x25519PublicKey;

  /// Роль устройства в сети: owner / trusted / guest.
  final String role;

  /// Пользовательская группа/метка устройства.
  final String groupLabel;

  /// Идентификатор/отпечаток ключа E2EE (для аудита и отзыва).
  final String keyId;

  /// Политика сети: auto / lanOnly / cloudOnly / wifiOnly / mobileAllowed.
  final String networkPolicy;

  /// Время отзыва доступа (null — устройство активно).
  final DateTime? revokedAt;

  /// Время последней активности/присутствия устройства.
  final DateTime? lastSeenAt;

  /// Последний известный маршрут связи: lan / cloud / offline.
  final String lastRoute;
  const PairedDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.lastIp,
    required this.port,
    required this.pairedAt,
    this.lastSyncAt,
    required this.x25519PublicKey,
    required this.role,
    required this.groupLabel,
    required this.keyId,
    required this.networkPolicy,
    this.revokedAt,
    this.lastSeenAt,
    required this.lastRoute,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['name'] = Variable<String>(name);
    map['platform'] = Variable<String>(platform);
    map['public_key'] = Variable<String>(publicKey);
    map['last_ip'] = Variable<String>(lastIp);
    map['port'] = Variable<int>(port);
    map['paired_at'] = Variable<DateTime>(pairedAt);
    if (!nullToAbsent || lastSyncAt != null) {
      map['last_sync_at'] = Variable<DateTime>(lastSyncAt);
    }
    map['x25519_public_key'] = Variable<String>(x25519PublicKey);
    map['role'] = Variable<String>(role);
    map['group_label'] = Variable<String>(groupLabel);
    map['key_id'] = Variable<String>(keyId);
    map['network_policy'] = Variable<String>(networkPolicy);
    if (!nullToAbsent || revokedAt != null) {
      map['revoked_at'] = Variable<DateTime>(revokedAt);
    }
    if (!nullToAbsent || lastSeenAt != null) {
      map['last_seen_at'] = Variable<DateTime>(lastSeenAt);
    }
    map['last_route'] = Variable<String>(lastRoute);
    return map;
  }

  PairedDevicesCompanion toCompanion(bool nullToAbsent) {
    return PairedDevicesCompanion(
      id: Value(id),
      name: Value(name),
      platform: Value(platform),
      publicKey: Value(publicKey),
      lastIp: Value(lastIp),
      port: Value(port),
      pairedAt: Value(pairedAt),
      lastSyncAt: lastSyncAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastSyncAt),
      x25519PublicKey: Value(x25519PublicKey),
      role: Value(role),
      groupLabel: Value(groupLabel),
      keyId: Value(keyId),
      networkPolicy: Value(networkPolicy),
      revokedAt: revokedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(revokedAt),
      lastSeenAt: lastSeenAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastSeenAt),
      lastRoute: Value(lastRoute),
    );
  }

  factory PairedDevice.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PairedDevice(
      id: serializer.fromJson<int>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      platform: serializer.fromJson<String>(json['platform']),
      publicKey: serializer.fromJson<String>(json['publicKey']),
      lastIp: serializer.fromJson<String>(json['lastIp']),
      port: serializer.fromJson<int>(json['port']),
      pairedAt: serializer.fromJson<DateTime>(json['pairedAt']),
      lastSyncAt: serializer.fromJson<DateTime?>(json['lastSyncAt']),
      x25519PublicKey: serializer.fromJson<String>(json['x25519PublicKey']),
      role: serializer.fromJson<String>(json['role']),
      groupLabel: serializer.fromJson<String>(json['groupLabel']),
      keyId: serializer.fromJson<String>(json['keyId']),
      networkPolicy: serializer.fromJson<String>(json['networkPolicy']),
      revokedAt: serializer.fromJson<DateTime?>(json['revokedAt']),
      lastSeenAt: serializer.fromJson<DateTime?>(json['lastSeenAt']),
      lastRoute: serializer.fromJson<String>(json['lastRoute']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'name': serializer.toJson<String>(name),
      'platform': serializer.toJson<String>(platform),
      'publicKey': serializer.toJson<String>(publicKey),
      'lastIp': serializer.toJson<String>(lastIp),
      'port': serializer.toJson<int>(port),
      'pairedAt': serializer.toJson<DateTime>(pairedAt),
      'lastSyncAt': serializer.toJson<DateTime?>(lastSyncAt),
      'x25519PublicKey': serializer.toJson<String>(x25519PublicKey),
      'role': serializer.toJson<String>(role),
      'groupLabel': serializer.toJson<String>(groupLabel),
      'keyId': serializer.toJson<String>(keyId),
      'networkPolicy': serializer.toJson<String>(networkPolicy),
      'revokedAt': serializer.toJson<DateTime?>(revokedAt),
      'lastSeenAt': serializer.toJson<DateTime?>(lastSeenAt),
      'lastRoute': serializer.toJson<String>(lastRoute),
    };
  }

  PairedDevice copyWith({
    int? id,
    String? name,
    String? platform,
    String? publicKey,
    String? lastIp,
    int? port,
    DateTime? pairedAt,
    Value<DateTime?> lastSyncAt = const Value.absent(),
    String? x25519PublicKey,
    String? role,
    String? groupLabel,
    String? keyId,
    String? networkPolicy,
    Value<DateTime?> revokedAt = const Value.absent(),
    Value<DateTime?> lastSeenAt = const Value.absent(),
    String? lastRoute,
  }) => PairedDevice(
    id: id ?? this.id,
    name: name ?? this.name,
    platform: platform ?? this.platform,
    publicKey: publicKey ?? this.publicKey,
    lastIp: lastIp ?? this.lastIp,
    port: port ?? this.port,
    pairedAt: pairedAt ?? this.pairedAt,
    lastSyncAt: lastSyncAt.present ? lastSyncAt.value : this.lastSyncAt,
    x25519PublicKey: x25519PublicKey ?? this.x25519PublicKey,
    role: role ?? this.role,
    groupLabel: groupLabel ?? this.groupLabel,
    keyId: keyId ?? this.keyId,
    networkPolicy: networkPolicy ?? this.networkPolicy,
    revokedAt: revokedAt.present ? revokedAt.value : this.revokedAt,
    lastSeenAt: lastSeenAt.present ? lastSeenAt.value : this.lastSeenAt,
    lastRoute: lastRoute ?? this.lastRoute,
  );
  PairedDevice copyWithCompanion(PairedDevicesCompanion data) {
    return PairedDevice(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      platform: data.platform.present ? data.platform.value : this.platform,
      publicKey: data.publicKey.present ? data.publicKey.value : this.publicKey,
      lastIp: data.lastIp.present ? data.lastIp.value : this.lastIp,
      port: data.port.present ? data.port.value : this.port,
      pairedAt: data.pairedAt.present ? data.pairedAt.value : this.pairedAt,
      lastSyncAt: data.lastSyncAt.present
          ? data.lastSyncAt.value
          : this.lastSyncAt,
      x25519PublicKey: data.x25519PublicKey.present
          ? data.x25519PublicKey.value
          : this.x25519PublicKey,
      role: data.role.present ? data.role.value : this.role,
      groupLabel: data.groupLabel.present
          ? data.groupLabel.value
          : this.groupLabel,
      keyId: data.keyId.present ? data.keyId.value : this.keyId,
      networkPolicy: data.networkPolicy.present
          ? data.networkPolicy.value
          : this.networkPolicy,
      revokedAt: data.revokedAt.present ? data.revokedAt.value : this.revokedAt,
      lastSeenAt: data.lastSeenAt.present
          ? data.lastSeenAt.value
          : this.lastSeenAt,
      lastRoute: data.lastRoute.present ? data.lastRoute.value : this.lastRoute,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PairedDevice(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('platform: $platform, ')
          ..write('publicKey: $publicKey, ')
          ..write('lastIp: $lastIp, ')
          ..write('port: $port, ')
          ..write('pairedAt: $pairedAt, ')
          ..write('lastSyncAt: $lastSyncAt, ')
          ..write('x25519PublicKey: $x25519PublicKey, ')
          ..write('role: $role, ')
          ..write('groupLabel: $groupLabel, ')
          ..write('keyId: $keyId, ')
          ..write('networkPolicy: $networkPolicy, ')
          ..write('revokedAt: $revokedAt, ')
          ..write('lastSeenAt: $lastSeenAt, ')
          ..write('lastRoute: $lastRoute')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    platform,
    publicKey,
    lastIp,
    port,
    pairedAt,
    lastSyncAt,
    x25519PublicKey,
    role,
    groupLabel,
    keyId,
    networkPolicy,
    revokedAt,
    lastSeenAt,
    lastRoute,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PairedDevice &&
          other.id == this.id &&
          other.name == this.name &&
          other.platform == this.platform &&
          other.publicKey == this.publicKey &&
          other.lastIp == this.lastIp &&
          other.port == this.port &&
          other.pairedAt == this.pairedAt &&
          other.lastSyncAt == this.lastSyncAt &&
          other.x25519PublicKey == this.x25519PublicKey &&
          other.role == this.role &&
          other.groupLabel == this.groupLabel &&
          other.keyId == this.keyId &&
          other.networkPolicy == this.networkPolicy &&
          other.revokedAt == this.revokedAt &&
          other.lastSeenAt == this.lastSeenAt &&
          other.lastRoute == this.lastRoute);
}

class PairedDevicesCompanion extends UpdateCompanion<PairedDevice> {
  final Value<int> id;
  final Value<String> name;
  final Value<String> platform;
  final Value<String> publicKey;
  final Value<String> lastIp;
  final Value<int> port;
  final Value<DateTime> pairedAt;
  final Value<DateTime?> lastSyncAt;
  final Value<String> x25519PublicKey;
  final Value<String> role;
  final Value<String> groupLabel;
  final Value<String> keyId;
  final Value<String> networkPolicy;
  final Value<DateTime?> revokedAt;
  final Value<DateTime?> lastSeenAt;
  final Value<String> lastRoute;
  const PairedDevicesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.platform = const Value.absent(),
    this.publicKey = const Value.absent(),
    this.lastIp = const Value.absent(),
    this.port = const Value.absent(),
    this.pairedAt = const Value.absent(),
    this.lastSyncAt = const Value.absent(),
    this.x25519PublicKey = const Value.absent(),
    this.role = const Value.absent(),
    this.groupLabel = const Value.absent(),
    this.keyId = const Value.absent(),
    this.networkPolicy = const Value.absent(),
    this.revokedAt = const Value.absent(),
    this.lastSeenAt = const Value.absent(),
    this.lastRoute = const Value.absent(),
  });
  PairedDevicesCompanion.insert({
    this.id = const Value.absent(),
    required String name,
    required String platform,
    required String publicKey,
    this.lastIp = const Value.absent(),
    this.port = const Value.absent(),
    required DateTime pairedAt,
    this.lastSyncAt = const Value.absent(),
    this.x25519PublicKey = const Value.absent(),
    this.role = const Value.absent(),
    this.groupLabel = const Value.absent(),
    this.keyId = const Value.absent(),
    this.networkPolicy = const Value.absent(),
    this.revokedAt = const Value.absent(),
    this.lastSeenAt = const Value.absent(),
    this.lastRoute = const Value.absent(),
  }) : name = Value(name),
       platform = Value(platform),
       publicKey = Value(publicKey),
       pairedAt = Value(pairedAt);
  static Insertable<PairedDevice> custom({
    Expression<int>? id,
    Expression<String>? name,
    Expression<String>? platform,
    Expression<String>? publicKey,
    Expression<String>? lastIp,
    Expression<int>? port,
    Expression<DateTime>? pairedAt,
    Expression<DateTime>? lastSyncAt,
    Expression<String>? x25519PublicKey,
    Expression<String>? role,
    Expression<String>? groupLabel,
    Expression<String>? keyId,
    Expression<String>? networkPolicy,
    Expression<DateTime>? revokedAt,
    Expression<DateTime>? lastSeenAt,
    Expression<String>? lastRoute,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (platform != null) 'platform': platform,
      if (publicKey != null) 'public_key': publicKey,
      if (lastIp != null) 'last_ip': lastIp,
      if (port != null) 'port': port,
      if (pairedAt != null) 'paired_at': pairedAt,
      if (lastSyncAt != null) 'last_sync_at': lastSyncAt,
      if (x25519PublicKey != null) 'x25519_public_key': x25519PublicKey,
      if (role != null) 'role': role,
      if (groupLabel != null) 'group_label': groupLabel,
      if (keyId != null) 'key_id': keyId,
      if (networkPolicy != null) 'network_policy': networkPolicy,
      if (revokedAt != null) 'revoked_at': revokedAt,
      if (lastSeenAt != null) 'last_seen_at': lastSeenAt,
      if (lastRoute != null) 'last_route': lastRoute,
    });
  }

  PairedDevicesCompanion copyWith({
    Value<int>? id,
    Value<String>? name,
    Value<String>? platform,
    Value<String>? publicKey,
    Value<String>? lastIp,
    Value<int>? port,
    Value<DateTime>? pairedAt,
    Value<DateTime?>? lastSyncAt,
    Value<String>? x25519PublicKey,
    Value<String>? role,
    Value<String>? groupLabel,
    Value<String>? keyId,
    Value<String>? networkPolicy,
    Value<DateTime?>? revokedAt,
    Value<DateTime?>? lastSeenAt,
    Value<String>? lastRoute,
  }) {
    return PairedDevicesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      publicKey: publicKey ?? this.publicKey,
      lastIp: lastIp ?? this.lastIp,
      port: port ?? this.port,
      pairedAt: pairedAt ?? this.pairedAt,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      x25519PublicKey: x25519PublicKey ?? this.x25519PublicKey,
      role: role ?? this.role,
      groupLabel: groupLabel ?? this.groupLabel,
      keyId: keyId ?? this.keyId,
      networkPolicy: networkPolicy ?? this.networkPolicy,
      revokedAt: revokedAt ?? this.revokedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      lastRoute: lastRoute ?? this.lastRoute,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (platform.present) {
      map['platform'] = Variable<String>(platform.value);
    }
    if (publicKey.present) {
      map['public_key'] = Variable<String>(publicKey.value);
    }
    if (lastIp.present) {
      map['last_ip'] = Variable<String>(lastIp.value);
    }
    if (port.present) {
      map['port'] = Variable<int>(port.value);
    }
    if (pairedAt.present) {
      map['paired_at'] = Variable<DateTime>(pairedAt.value);
    }
    if (lastSyncAt.present) {
      map['last_sync_at'] = Variable<DateTime>(lastSyncAt.value);
    }
    if (x25519PublicKey.present) {
      map['x25519_public_key'] = Variable<String>(x25519PublicKey.value);
    }
    if (role.present) {
      map['role'] = Variable<String>(role.value);
    }
    if (groupLabel.present) {
      map['group_label'] = Variable<String>(groupLabel.value);
    }
    if (keyId.present) {
      map['key_id'] = Variable<String>(keyId.value);
    }
    if (networkPolicy.present) {
      map['network_policy'] = Variable<String>(networkPolicy.value);
    }
    if (revokedAt.present) {
      map['revoked_at'] = Variable<DateTime>(revokedAt.value);
    }
    if (lastSeenAt.present) {
      map['last_seen_at'] = Variable<DateTime>(lastSeenAt.value);
    }
    if (lastRoute.present) {
      map['last_route'] = Variable<String>(lastRoute.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PairedDevicesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('platform: $platform, ')
          ..write('publicKey: $publicKey, ')
          ..write('lastIp: $lastIp, ')
          ..write('port: $port, ')
          ..write('pairedAt: $pairedAt, ')
          ..write('lastSyncAt: $lastSyncAt, ')
          ..write('x25519PublicKey: $x25519PublicKey, ')
          ..write('role: $role, ')
          ..write('groupLabel: $groupLabel, ')
          ..write('keyId: $keyId, ')
          ..write('networkPolicy: $networkPolicy, ')
          ..write('revokedAt: $revokedAt, ')
          ..write('lastSeenAt: $lastSeenAt, ')
          ..write('lastRoute: $lastRoute')
          ..write(')'))
        .toString();
  }
}

class $SyncRulesTable extends SyncRules
    with TableInfo<$SyncRulesTable, SyncRule> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SyncRulesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourcePathMeta = const VerificationMeta(
    'sourcePath',
  );
  @override
  late final GeneratedColumn<String> sourcePath = GeneratedColumn<String>(
    'source_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _targetSubpathMeta = const VerificationMeta(
    'targetSubpath',
  );
  @override
  late final GeneratedColumn<String> targetSubpath = GeneratedColumn<String>(
    'target_subpath',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _directionMeta = const VerificationMeta(
    'direction',
  );
  @override
  late final GeneratedColumn<String> direction = GeneratedColumn<String>(
    'direction',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('bidirectional'),
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _syncDeletionsMeta = const VerificationMeta(
    'syncDeletions',
  );
  @override
  late final GeneratedColumn<bool> syncDeletions = GeneratedColumn<bool>(
    'sync_deletions',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("sync_deletions" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    category,
    sourcePath,
    targetSubpath,
    direction,
    enabled,
    syncDeletions,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'sync_rules';
  @override
  VerificationContext validateIntegrity(
    Insertable<SyncRule> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    } else if (isInserting) {
      context.missing(_categoryMeta);
    }
    if (data.containsKey('source_path')) {
      context.handle(
        _sourcePathMeta,
        sourcePath.isAcceptableOrUnknown(data['source_path']!, _sourcePathMeta),
      );
    }
    if (data.containsKey('target_subpath')) {
      context.handle(
        _targetSubpathMeta,
        targetSubpath.isAcceptableOrUnknown(
          data['target_subpath']!,
          _targetSubpathMeta,
        ),
      );
    }
    if (data.containsKey('direction')) {
      context.handle(
        _directionMeta,
        direction.isAcceptableOrUnknown(data['direction']!, _directionMeta),
      );
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    if (data.containsKey('sync_deletions')) {
      context.handle(
        _syncDeletionsMeta,
        syncDeletions.isAcceptableOrUnknown(
          data['sync_deletions']!,
          _syncDeletionsMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  SyncRule map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SyncRule(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      sourcePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_path'],
      )!,
      targetSubpath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_subpath'],
      )!,
      direction: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}direction'],
      )!,
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
      syncDeletions: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}sync_deletions'],
      )!,
    );
  }

  @override
  $SyncRulesTable createAlias(String alias) {
    return $SyncRulesTable(attachedDatabase, alias);
  }
}

class SyncRule extends DataClass implements Insertable<SyncRule> {
  final int id;
  final String category;
  final String sourcePath;
  final String targetSubpath;
  final String direction;
  final bool enabled;
  final bool syncDeletions;
  const SyncRule({
    required this.id,
    required this.category,
    required this.sourcePath,
    required this.targetSubpath,
    required this.direction,
    required this.enabled,
    required this.syncDeletions,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['category'] = Variable<String>(category);
    map['source_path'] = Variable<String>(sourcePath);
    map['target_subpath'] = Variable<String>(targetSubpath);
    map['direction'] = Variable<String>(direction);
    map['enabled'] = Variable<bool>(enabled);
    map['sync_deletions'] = Variable<bool>(syncDeletions);
    return map;
  }

  SyncRulesCompanion toCompanion(bool nullToAbsent) {
    return SyncRulesCompanion(
      id: Value(id),
      category: Value(category),
      sourcePath: Value(sourcePath),
      targetSubpath: Value(targetSubpath),
      direction: Value(direction),
      enabled: Value(enabled),
      syncDeletions: Value(syncDeletions),
    );
  }

  factory SyncRule.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SyncRule(
      id: serializer.fromJson<int>(json['id']),
      category: serializer.fromJson<String>(json['category']),
      sourcePath: serializer.fromJson<String>(json['sourcePath']),
      targetSubpath: serializer.fromJson<String>(json['targetSubpath']),
      direction: serializer.fromJson<String>(json['direction']),
      enabled: serializer.fromJson<bool>(json['enabled']),
      syncDeletions: serializer.fromJson<bool>(json['syncDeletions']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'category': serializer.toJson<String>(category),
      'sourcePath': serializer.toJson<String>(sourcePath),
      'targetSubpath': serializer.toJson<String>(targetSubpath),
      'direction': serializer.toJson<String>(direction),
      'enabled': serializer.toJson<bool>(enabled),
      'syncDeletions': serializer.toJson<bool>(syncDeletions),
    };
  }

  SyncRule copyWith({
    int? id,
    String? category,
    String? sourcePath,
    String? targetSubpath,
    String? direction,
    bool? enabled,
    bool? syncDeletions,
  }) => SyncRule(
    id: id ?? this.id,
    category: category ?? this.category,
    sourcePath: sourcePath ?? this.sourcePath,
    targetSubpath: targetSubpath ?? this.targetSubpath,
    direction: direction ?? this.direction,
    enabled: enabled ?? this.enabled,
    syncDeletions: syncDeletions ?? this.syncDeletions,
  );
  SyncRule copyWithCompanion(SyncRulesCompanion data) {
    return SyncRule(
      id: data.id.present ? data.id.value : this.id,
      category: data.category.present ? data.category.value : this.category,
      sourcePath: data.sourcePath.present
          ? data.sourcePath.value
          : this.sourcePath,
      targetSubpath: data.targetSubpath.present
          ? data.targetSubpath.value
          : this.targetSubpath,
      direction: data.direction.present ? data.direction.value : this.direction,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
      syncDeletions: data.syncDeletions.present
          ? data.syncDeletions.value
          : this.syncDeletions,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SyncRule(')
          ..write('id: $id, ')
          ..write('category: $category, ')
          ..write('sourcePath: $sourcePath, ')
          ..write('targetSubpath: $targetSubpath, ')
          ..write('direction: $direction, ')
          ..write('enabled: $enabled, ')
          ..write('syncDeletions: $syncDeletions')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    category,
    sourcePath,
    targetSubpath,
    direction,
    enabled,
    syncDeletions,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncRule &&
          other.id == this.id &&
          other.category == this.category &&
          other.sourcePath == this.sourcePath &&
          other.targetSubpath == this.targetSubpath &&
          other.direction == this.direction &&
          other.enabled == this.enabled &&
          other.syncDeletions == this.syncDeletions);
}

class SyncRulesCompanion extends UpdateCompanion<SyncRule> {
  final Value<int> id;
  final Value<String> category;
  final Value<String> sourcePath;
  final Value<String> targetSubpath;
  final Value<String> direction;
  final Value<bool> enabled;
  final Value<bool> syncDeletions;
  const SyncRulesCompanion({
    this.id = const Value.absent(),
    this.category = const Value.absent(),
    this.sourcePath = const Value.absent(),
    this.targetSubpath = const Value.absent(),
    this.direction = const Value.absent(),
    this.enabled = const Value.absent(),
    this.syncDeletions = const Value.absent(),
  });
  SyncRulesCompanion.insert({
    this.id = const Value.absent(),
    required String category,
    this.sourcePath = const Value.absent(),
    this.targetSubpath = const Value.absent(),
    this.direction = const Value.absent(),
    this.enabled = const Value.absent(),
    this.syncDeletions = const Value.absent(),
  }) : category = Value(category);
  static Insertable<SyncRule> custom({
    Expression<int>? id,
    Expression<String>? category,
    Expression<String>? sourcePath,
    Expression<String>? targetSubpath,
    Expression<String>? direction,
    Expression<bool>? enabled,
    Expression<bool>? syncDeletions,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (category != null) 'category': category,
      if (sourcePath != null) 'source_path': sourcePath,
      if (targetSubpath != null) 'target_subpath': targetSubpath,
      if (direction != null) 'direction': direction,
      if (enabled != null) 'enabled': enabled,
      if (syncDeletions != null) 'sync_deletions': syncDeletions,
    });
  }

  SyncRulesCompanion copyWith({
    Value<int>? id,
    Value<String>? category,
    Value<String>? sourcePath,
    Value<String>? targetSubpath,
    Value<String>? direction,
    Value<bool>? enabled,
    Value<bool>? syncDeletions,
  }) {
    return SyncRulesCompanion(
      id: id ?? this.id,
      category: category ?? this.category,
      sourcePath: sourcePath ?? this.sourcePath,
      targetSubpath: targetSubpath ?? this.targetSubpath,
      direction: direction ?? this.direction,
      enabled: enabled ?? this.enabled,
      syncDeletions: syncDeletions ?? this.syncDeletions,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (sourcePath.present) {
      map['source_path'] = Variable<String>(sourcePath.value);
    }
    if (targetSubpath.present) {
      map['target_subpath'] = Variable<String>(targetSubpath.value);
    }
    if (direction.present) {
      map['direction'] = Variable<String>(direction.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    if (syncDeletions.present) {
      map['sync_deletions'] = Variable<bool>(syncDeletions.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SyncRulesCompanion(')
          ..write('id: $id, ')
          ..write('category: $category, ')
          ..write('sourcePath: $sourcePath, ')
          ..write('targetSubpath: $targetSubpath, ')
          ..write('direction: $direction, ')
          ..write('enabled: $enabled, ')
          ..write('syncDeletions: $syncDeletions')
          ..write(')'))
        .toString();
  }
}

class $FileIndexTable extends FileIndex
    with TableInfo<$FileIndexTable, FileIndexEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $FileIndexTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _relativePathMeta = const VerificationMeta(
    'relativePath',
  );
  @override
  late final GeneratedColumn<String> relativePath = GeneratedColumn<String>(
    'relative_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _absolutePathMeta = const VerificationMeta(
    'absolutePath',
  );
  @override
  late final GeneratedColumn<String> absolutePath = GeneratedColumn<String>(
    'absolute_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sizeMeta = const VerificationMeta('size');
  @override
  late final GeneratedColumn<int> size = GeneratedColumn<int>(
    'size',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _modifiedAtMeta = const VerificationMeta(
    'modifiedAt',
  );
  @override
  late final GeneratedColumn<DateTime> modifiedAt = GeneratedColumn<DateTime>(
    'modified_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sha256Meta = const VerificationMeta('sha256');
  @override
  late final GeneratedColumn<String> sha256 = GeneratedColumn<String>(
    'sha256',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _syncStateMeta = const VerificationMeta(
    'syncState',
  );
  @override
  late final GeneratedColumn<String> syncState = GeneratedColumn<String>(
    'sync_state',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('pending'),
  );
  static const VerificationMeta _lastSyncedAtMeta = const VerificationMeta(
    'lastSyncedAt',
  );
  @override
  late final GeneratedColumn<DateTime> lastSyncedAt = GeneratedColumn<DateTime>(
    'last_synced_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _originalRelativePathMeta =
      const VerificationMeta('originalRelativePath');
  @override
  late final GeneratedColumn<String> originalRelativePath =
      GeneratedColumn<String>(
        'original_relative_path',
        aliasedName,
        true,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
      );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    relativePath,
    absolutePath,
    category,
    size,
    modifiedAt,
    sha256,
    syncState,
    lastSyncedAt,
    originalRelativePath,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'file_index';
  @override
  VerificationContext validateIntegrity(
    Insertable<FileIndexEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('relative_path')) {
      context.handle(
        _relativePathMeta,
        relativePath.isAcceptableOrUnknown(
          data['relative_path']!,
          _relativePathMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_relativePathMeta);
    }
    if (data.containsKey('absolute_path')) {
      context.handle(
        _absolutePathMeta,
        absolutePath.isAcceptableOrUnknown(
          data['absolute_path']!,
          _absolutePathMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_absolutePathMeta);
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    } else if (isInserting) {
      context.missing(_categoryMeta);
    }
    if (data.containsKey('size')) {
      context.handle(
        _sizeMeta,
        size.isAcceptableOrUnknown(data['size']!, _sizeMeta),
      );
    }
    if (data.containsKey('modified_at')) {
      context.handle(
        _modifiedAtMeta,
        modifiedAt.isAcceptableOrUnknown(data['modified_at']!, _modifiedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_modifiedAtMeta);
    }
    if (data.containsKey('sha256')) {
      context.handle(
        _sha256Meta,
        sha256.isAcceptableOrUnknown(data['sha256']!, _sha256Meta),
      );
    }
    if (data.containsKey('sync_state')) {
      context.handle(
        _syncStateMeta,
        syncState.isAcceptableOrUnknown(data['sync_state']!, _syncStateMeta),
      );
    }
    if (data.containsKey('last_synced_at')) {
      context.handle(
        _lastSyncedAtMeta,
        lastSyncedAt.isAcceptableOrUnknown(
          data['last_synced_at']!,
          _lastSyncedAtMeta,
        ),
      );
    }
    if (data.containsKey('original_relative_path')) {
      context.handle(
        _originalRelativePathMeta,
        originalRelativePath.isAcceptableOrUnknown(
          data['original_relative_path']!,
          _originalRelativePathMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  FileIndexEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return FileIndexEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      relativePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}relative_path'],
      )!,
      absolutePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}absolute_path'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      size: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}size'],
      )!,
      modifiedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}modified_at'],
      )!,
      sha256: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sha256'],
      )!,
      syncState: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sync_state'],
      )!,
      lastSyncedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}last_synced_at'],
      ),
      originalRelativePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}original_relative_path'],
      ),
    );
  }

  @override
  $FileIndexTable createAlias(String alias) {
    return $FileIndexTable(attachedDatabase, alias);
  }
}

class FileIndexEntry extends DataClass implements Insertable<FileIndexEntry> {
  final int id;
  final String relativePath;
  final String absolutePath;
  final String category;
  final int size;
  final DateTime modifiedAt;
  final String sha256;
  final String syncState;
  final DateTime? lastSyncedAt;

  /// Исходный относительный путь до санитайзинга/раскладки по датам.
  final String? originalRelativePath;
  const FileIndexEntry({
    required this.id,
    required this.relativePath,
    required this.absolutePath,
    required this.category,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
    required this.syncState,
    this.lastSyncedAt,
    this.originalRelativePath,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['relative_path'] = Variable<String>(relativePath);
    map['absolute_path'] = Variable<String>(absolutePath);
    map['category'] = Variable<String>(category);
    map['size'] = Variable<int>(size);
    map['modified_at'] = Variable<DateTime>(modifiedAt);
    map['sha256'] = Variable<String>(sha256);
    map['sync_state'] = Variable<String>(syncState);
    if (!nullToAbsent || lastSyncedAt != null) {
      map['last_synced_at'] = Variable<DateTime>(lastSyncedAt);
    }
    if (!nullToAbsent || originalRelativePath != null) {
      map['original_relative_path'] = Variable<String>(originalRelativePath);
    }
    return map;
  }

  FileIndexCompanion toCompanion(bool nullToAbsent) {
    return FileIndexCompanion(
      id: Value(id),
      relativePath: Value(relativePath),
      absolutePath: Value(absolutePath),
      category: Value(category),
      size: Value(size),
      modifiedAt: Value(modifiedAt),
      sha256: Value(sha256),
      syncState: Value(syncState),
      lastSyncedAt: lastSyncedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastSyncedAt),
      originalRelativePath: originalRelativePath == null && nullToAbsent
          ? const Value.absent()
          : Value(originalRelativePath),
    );
  }

  factory FileIndexEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return FileIndexEntry(
      id: serializer.fromJson<int>(json['id']),
      relativePath: serializer.fromJson<String>(json['relativePath']),
      absolutePath: serializer.fromJson<String>(json['absolutePath']),
      category: serializer.fromJson<String>(json['category']),
      size: serializer.fromJson<int>(json['size']),
      modifiedAt: serializer.fromJson<DateTime>(json['modifiedAt']),
      sha256: serializer.fromJson<String>(json['sha256']),
      syncState: serializer.fromJson<String>(json['syncState']),
      lastSyncedAt: serializer.fromJson<DateTime?>(json['lastSyncedAt']),
      originalRelativePath: serializer.fromJson<String?>(
        json['originalRelativePath'],
      ),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'relativePath': serializer.toJson<String>(relativePath),
      'absolutePath': serializer.toJson<String>(absolutePath),
      'category': serializer.toJson<String>(category),
      'size': serializer.toJson<int>(size),
      'modifiedAt': serializer.toJson<DateTime>(modifiedAt),
      'sha256': serializer.toJson<String>(sha256),
      'syncState': serializer.toJson<String>(syncState),
      'lastSyncedAt': serializer.toJson<DateTime?>(lastSyncedAt),
      'originalRelativePath': serializer.toJson<String?>(originalRelativePath),
    };
  }

  FileIndexEntry copyWith({
    int? id,
    String? relativePath,
    String? absolutePath,
    String? category,
    int? size,
    DateTime? modifiedAt,
    String? sha256,
    String? syncState,
    Value<DateTime?> lastSyncedAt = const Value.absent(),
    Value<String?> originalRelativePath = const Value.absent(),
  }) => FileIndexEntry(
    id: id ?? this.id,
    relativePath: relativePath ?? this.relativePath,
    absolutePath: absolutePath ?? this.absolutePath,
    category: category ?? this.category,
    size: size ?? this.size,
    modifiedAt: modifiedAt ?? this.modifiedAt,
    sha256: sha256 ?? this.sha256,
    syncState: syncState ?? this.syncState,
    lastSyncedAt: lastSyncedAt.present ? lastSyncedAt.value : this.lastSyncedAt,
    originalRelativePath: originalRelativePath.present
        ? originalRelativePath.value
        : this.originalRelativePath,
  );
  FileIndexEntry copyWithCompanion(FileIndexCompanion data) {
    return FileIndexEntry(
      id: data.id.present ? data.id.value : this.id,
      relativePath: data.relativePath.present
          ? data.relativePath.value
          : this.relativePath,
      absolutePath: data.absolutePath.present
          ? data.absolutePath.value
          : this.absolutePath,
      category: data.category.present ? data.category.value : this.category,
      size: data.size.present ? data.size.value : this.size,
      modifiedAt: data.modifiedAt.present
          ? data.modifiedAt.value
          : this.modifiedAt,
      sha256: data.sha256.present ? data.sha256.value : this.sha256,
      syncState: data.syncState.present ? data.syncState.value : this.syncState,
      lastSyncedAt: data.lastSyncedAt.present
          ? data.lastSyncedAt.value
          : this.lastSyncedAt,
      originalRelativePath: data.originalRelativePath.present
          ? data.originalRelativePath.value
          : this.originalRelativePath,
    );
  }

  @override
  String toString() {
    return (StringBuffer('FileIndexEntry(')
          ..write('id: $id, ')
          ..write('relativePath: $relativePath, ')
          ..write('absolutePath: $absolutePath, ')
          ..write('category: $category, ')
          ..write('size: $size, ')
          ..write('modifiedAt: $modifiedAt, ')
          ..write('sha256: $sha256, ')
          ..write('syncState: $syncState, ')
          ..write('lastSyncedAt: $lastSyncedAt, ')
          ..write('originalRelativePath: $originalRelativePath')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    relativePath,
    absolutePath,
    category,
    size,
    modifiedAt,
    sha256,
    syncState,
    lastSyncedAt,
    originalRelativePath,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is FileIndexEntry &&
          other.id == this.id &&
          other.relativePath == this.relativePath &&
          other.absolutePath == this.absolutePath &&
          other.category == this.category &&
          other.size == this.size &&
          other.modifiedAt == this.modifiedAt &&
          other.sha256 == this.sha256 &&
          other.syncState == this.syncState &&
          other.lastSyncedAt == this.lastSyncedAt &&
          other.originalRelativePath == this.originalRelativePath);
}

class FileIndexCompanion extends UpdateCompanion<FileIndexEntry> {
  final Value<int> id;
  final Value<String> relativePath;
  final Value<String> absolutePath;
  final Value<String> category;
  final Value<int> size;
  final Value<DateTime> modifiedAt;
  final Value<String> sha256;
  final Value<String> syncState;
  final Value<DateTime?> lastSyncedAt;
  final Value<String?> originalRelativePath;
  const FileIndexCompanion({
    this.id = const Value.absent(),
    this.relativePath = const Value.absent(),
    this.absolutePath = const Value.absent(),
    this.category = const Value.absent(),
    this.size = const Value.absent(),
    this.modifiedAt = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.syncState = const Value.absent(),
    this.lastSyncedAt = const Value.absent(),
    this.originalRelativePath = const Value.absent(),
  });
  FileIndexCompanion.insert({
    this.id = const Value.absent(),
    required String relativePath,
    required String absolutePath,
    required String category,
    this.size = const Value.absent(),
    required DateTime modifiedAt,
    this.sha256 = const Value.absent(),
    this.syncState = const Value.absent(),
    this.lastSyncedAt = const Value.absent(),
    this.originalRelativePath = const Value.absent(),
  }) : relativePath = Value(relativePath),
       absolutePath = Value(absolutePath),
       category = Value(category),
       modifiedAt = Value(modifiedAt);
  static Insertable<FileIndexEntry> custom({
    Expression<int>? id,
    Expression<String>? relativePath,
    Expression<String>? absolutePath,
    Expression<String>? category,
    Expression<int>? size,
    Expression<DateTime>? modifiedAt,
    Expression<String>? sha256,
    Expression<String>? syncState,
    Expression<DateTime>? lastSyncedAt,
    Expression<String>? originalRelativePath,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (relativePath != null) 'relative_path': relativePath,
      if (absolutePath != null) 'absolute_path': absolutePath,
      if (category != null) 'category': category,
      if (size != null) 'size': size,
      if (modifiedAt != null) 'modified_at': modifiedAt,
      if (sha256 != null) 'sha256': sha256,
      if (syncState != null) 'sync_state': syncState,
      if (lastSyncedAt != null) 'last_synced_at': lastSyncedAt,
      if (originalRelativePath != null)
        'original_relative_path': originalRelativePath,
    });
  }

  FileIndexCompanion copyWith({
    Value<int>? id,
    Value<String>? relativePath,
    Value<String>? absolutePath,
    Value<String>? category,
    Value<int>? size,
    Value<DateTime>? modifiedAt,
    Value<String>? sha256,
    Value<String>? syncState,
    Value<DateTime?>? lastSyncedAt,
    Value<String?>? originalRelativePath,
  }) {
    return FileIndexCompanion(
      id: id ?? this.id,
      relativePath: relativePath ?? this.relativePath,
      absolutePath: absolutePath ?? this.absolutePath,
      category: category ?? this.category,
      size: size ?? this.size,
      modifiedAt: modifiedAt ?? this.modifiedAt,
      sha256: sha256 ?? this.sha256,
      syncState: syncState ?? this.syncState,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      originalRelativePath: originalRelativePath ?? this.originalRelativePath,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (relativePath.present) {
      map['relative_path'] = Variable<String>(relativePath.value);
    }
    if (absolutePath.present) {
      map['absolute_path'] = Variable<String>(absolutePath.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (size.present) {
      map['size'] = Variable<int>(size.value);
    }
    if (modifiedAt.present) {
      map['modified_at'] = Variable<DateTime>(modifiedAt.value);
    }
    if (sha256.present) {
      map['sha256'] = Variable<String>(sha256.value);
    }
    if (syncState.present) {
      map['sync_state'] = Variable<String>(syncState.value);
    }
    if (lastSyncedAt.present) {
      map['last_synced_at'] = Variable<DateTime>(lastSyncedAt.value);
    }
    if (originalRelativePath.present) {
      map['original_relative_path'] = Variable<String>(
        originalRelativePath.value,
      );
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('FileIndexCompanion(')
          ..write('id: $id, ')
          ..write('relativePath: $relativePath, ')
          ..write('absolutePath: $absolutePath, ')
          ..write('category: $category, ')
          ..write('size: $size, ')
          ..write('modifiedAt: $modifiedAt, ')
          ..write('sha256: $sha256, ')
          ..write('syncState: $syncState, ')
          ..write('lastSyncedAt: $lastSyncedAt, ')
          ..write('originalRelativePath: $originalRelativePath')
          ..write(')'))
        .toString();
  }
}

class $SyncLogsTable extends SyncLogs
    with TableInfo<$SyncLogsTable, SyncLogEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SyncLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _timestampMeta = const VerificationMeta(
    'timestamp',
  );
  @override
  late final GeneratedColumn<DateTime> timestamp = GeneratedColumn<DateTime>(
    'timestamp',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _fileNameMeta = const VerificationMeta(
    'fileName',
  );
  @override
  late final GeneratedColumn<String> fileName = GeneratedColumn<String>(
    'file_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _directionMeta = const VerificationMeta(
    'direction',
  );
  @override
  late final GeneratedColumn<String> direction = GeneratedColumn<String>(
    'direction',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _messageMeta = const VerificationMeta(
    'message',
  );
  @override
  late final GeneratedColumn<String> message = GeneratedColumn<String>(
    'message',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    timestamp,
    category,
    fileName,
    direction,
    status,
    message,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'sync_logs';
  @override
  VerificationContext validateIntegrity(
    Insertable<SyncLogEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('timestamp')) {
      context.handle(
        _timestampMeta,
        timestamp.isAcceptableOrUnknown(data['timestamp']!, _timestampMeta),
      );
    } else if (isInserting) {
      context.missing(_timestampMeta);
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    } else if (isInserting) {
      context.missing(_categoryMeta);
    }
    if (data.containsKey('file_name')) {
      context.handle(
        _fileNameMeta,
        fileName.isAcceptableOrUnknown(data['file_name']!, _fileNameMeta),
      );
    } else if (isInserting) {
      context.missing(_fileNameMeta);
    }
    if (data.containsKey('direction')) {
      context.handle(
        _directionMeta,
        direction.isAcceptableOrUnknown(data['direction']!, _directionMeta),
      );
    } else if (isInserting) {
      context.missing(_directionMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    } else if (isInserting) {
      context.missing(_statusMeta);
    }
    if (data.containsKey('message')) {
      context.handle(
        _messageMeta,
        message.isAcceptableOrUnknown(data['message']!, _messageMeta),
      );
    } else if (isInserting) {
      context.missing(_messageMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  SyncLogEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SyncLogEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      timestamp: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}timestamp'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      fileName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}file_name'],
      )!,
      direction: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}direction'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      message: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}message'],
      )!,
    );
  }

  @override
  $SyncLogsTable createAlias(String alias) {
    return $SyncLogsTable(attachedDatabase, alias);
  }
}

class SyncLogEntry extends DataClass implements Insertable<SyncLogEntry> {
  final int id;
  final DateTime timestamp;
  final String category;
  final String fileName;
  final String direction;
  final String status;
  final String message;
  const SyncLogEntry({
    required this.id,
    required this.timestamp,
    required this.category,
    required this.fileName,
    required this.direction,
    required this.status,
    required this.message,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['timestamp'] = Variable<DateTime>(timestamp);
    map['category'] = Variable<String>(category);
    map['file_name'] = Variable<String>(fileName);
    map['direction'] = Variable<String>(direction);
    map['status'] = Variable<String>(status);
    map['message'] = Variable<String>(message);
    return map;
  }

  SyncLogsCompanion toCompanion(bool nullToAbsent) {
    return SyncLogsCompanion(
      id: Value(id),
      timestamp: Value(timestamp),
      category: Value(category),
      fileName: Value(fileName),
      direction: Value(direction),
      status: Value(status),
      message: Value(message),
    );
  }

  factory SyncLogEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SyncLogEntry(
      id: serializer.fromJson<int>(json['id']),
      timestamp: serializer.fromJson<DateTime>(json['timestamp']),
      category: serializer.fromJson<String>(json['category']),
      fileName: serializer.fromJson<String>(json['fileName']),
      direction: serializer.fromJson<String>(json['direction']),
      status: serializer.fromJson<String>(json['status']),
      message: serializer.fromJson<String>(json['message']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'timestamp': serializer.toJson<DateTime>(timestamp),
      'category': serializer.toJson<String>(category),
      'fileName': serializer.toJson<String>(fileName),
      'direction': serializer.toJson<String>(direction),
      'status': serializer.toJson<String>(status),
      'message': serializer.toJson<String>(message),
    };
  }

  SyncLogEntry copyWith({
    int? id,
    DateTime? timestamp,
    String? category,
    String? fileName,
    String? direction,
    String? status,
    String? message,
  }) => SyncLogEntry(
    id: id ?? this.id,
    timestamp: timestamp ?? this.timestamp,
    category: category ?? this.category,
    fileName: fileName ?? this.fileName,
    direction: direction ?? this.direction,
    status: status ?? this.status,
    message: message ?? this.message,
  );
  SyncLogEntry copyWithCompanion(SyncLogsCompanion data) {
    return SyncLogEntry(
      id: data.id.present ? data.id.value : this.id,
      timestamp: data.timestamp.present ? data.timestamp.value : this.timestamp,
      category: data.category.present ? data.category.value : this.category,
      fileName: data.fileName.present ? data.fileName.value : this.fileName,
      direction: data.direction.present ? data.direction.value : this.direction,
      status: data.status.present ? data.status.value : this.status,
      message: data.message.present ? data.message.value : this.message,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SyncLogEntry(')
          ..write('id: $id, ')
          ..write('timestamp: $timestamp, ')
          ..write('category: $category, ')
          ..write('fileName: $fileName, ')
          ..write('direction: $direction, ')
          ..write('status: $status, ')
          ..write('message: $message')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    timestamp,
    category,
    fileName,
    direction,
    status,
    message,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncLogEntry &&
          other.id == this.id &&
          other.timestamp == this.timestamp &&
          other.category == this.category &&
          other.fileName == this.fileName &&
          other.direction == this.direction &&
          other.status == this.status &&
          other.message == this.message);
}

class SyncLogsCompanion extends UpdateCompanion<SyncLogEntry> {
  final Value<int> id;
  final Value<DateTime> timestamp;
  final Value<String> category;
  final Value<String> fileName;
  final Value<String> direction;
  final Value<String> status;
  final Value<String> message;
  const SyncLogsCompanion({
    this.id = const Value.absent(),
    this.timestamp = const Value.absent(),
    this.category = const Value.absent(),
    this.fileName = const Value.absent(),
    this.direction = const Value.absent(),
    this.status = const Value.absent(),
    this.message = const Value.absent(),
  });
  SyncLogsCompanion.insert({
    this.id = const Value.absent(),
    required DateTime timestamp,
    required String category,
    required String fileName,
    required String direction,
    required String status,
    required String message,
  }) : timestamp = Value(timestamp),
       category = Value(category),
       fileName = Value(fileName),
       direction = Value(direction),
       status = Value(status),
       message = Value(message);
  static Insertable<SyncLogEntry> custom({
    Expression<int>? id,
    Expression<DateTime>? timestamp,
    Expression<String>? category,
    Expression<String>? fileName,
    Expression<String>? direction,
    Expression<String>? status,
    Expression<String>? message,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (timestamp != null) 'timestamp': timestamp,
      if (category != null) 'category': category,
      if (fileName != null) 'file_name': fileName,
      if (direction != null) 'direction': direction,
      if (status != null) 'status': status,
      if (message != null) 'message': message,
    });
  }

  SyncLogsCompanion copyWith({
    Value<int>? id,
    Value<DateTime>? timestamp,
    Value<String>? category,
    Value<String>? fileName,
    Value<String>? direction,
    Value<String>? status,
    Value<String>? message,
  }) {
    return SyncLogsCompanion(
      id: id ?? this.id,
      timestamp: timestamp ?? this.timestamp,
      category: category ?? this.category,
      fileName: fileName ?? this.fileName,
      direction: direction ?? this.direction,
      status: status ?? this.status,
      message: message ?? this.message,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (timestamp.present) {
      map['timestamp'] = Variable<DateTime>(timestamp.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (fileName.present) {
      map['file_name'] = Variable<String>(fileName.value);
    }
    if (direction.present) {
      map['direction'] = Variable<String>(direction.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (message.present) {
      map['message'] = Variable<String>(message.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SyncLogsCompanion(')
          ..write('id: $id, ')
          ..write('timestamp: $timestamp, ')
          ..write('category: $category, ')
          ..write('fileName: $fileName, ')
          ..write('direction: $direction, ')
          ..write('status: $status, ')
          ..write('message: $message')
          ..write(')'))
        .toString();
  }
}

class $PasswordEntriesTable extends PasswordEntries
    with TableInfo<$PasswordEntriesTable, PasswordEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PasswordEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _usernameMeta = const VerificationMeta(
    'username',
  );
  @override
  late final GeneratedColumn<String> username = GeneratedColumn<String>(
    'username',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _encryptedPasswordMeta = const VerificationMeta(
    'encryptedPassword',
  );
  @override
  late final GeneratedColumn<String> encryptedPassword =
      GeneratedColumn<String>(
        'encrypted_password',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const Constant(''),
      );
  static const VerificationMeta _urlMeta = const VerificationMeta('url');
  @override
  late final GeneratedColumn<String> url = GeneratedColumn<String>(
    'url',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _notesMeta = const VerificationMeta('notes');
  @override
  late final GeneratedColumn<String> notes = GeneratedColumn<String>(
    'notes',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _tagsMeta = const VerificationMeta('tags');
  @override
  late final GeneratedColumn<String> tags = GeneratedColumn<String>(
    'tags',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _isFavoriteMeta = const VerificationMeta(
    'isFavorite',
  );
  @override
  late final GeneratedColumn<bool> isFavorite = GeneratedColumn<bool>(
    'is_favorite',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_favorite" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isDeletedMeta = const VerificationMeta(
    'isDeleted',
  );
  @override
  late final GeneratedColumn<bool> isDeleted = GeneratedColumn<bool>(
    'is_deleted',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_deleted" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    username,
    encryptedPassword,
    url,
    notes,
    category,
    tags,
    isFavorite,
    updatedAt,
    isDeleted,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'password_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<PasswordEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('username')) {
      context.handle(
        _usernameMeta,
        username.isAcceptableOrUnknown(data['username']!, _usernameMeta),
      );
    }
    if (data.containsKey('encrypted_password')) {
      context.handle(
        _encryptedPasswordMeta,
        encryptedPassword.isAcceptableOrUnknown(
          data['encrypted_password']!,
          _encryptedPasswordMeta,
        ),
      );
    }
    if (data.containsKey('url')) {
      context.handle(
        _urlMeta,
        url.isAcceptableOrUnknown(data['url']!, _urlMeta),
      );
    }
    if (data.containsKey('notes')) {
      context.handle(
        _notesMeta,
        notes.isAcceptableOrUnknown(data['notes']!, _notesMeta),
      );
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    }
    if (data.containsKey('tags')) {
      context.handle(
        _tagsMeta,
        tags.isAcceptableOrUnknown(data['tags']!, _tagsMeta),
      );
    }
    if (data.containsKey('is_favorite')) {
      context.handle(
        _isFavoriteMeta,
        isFavorite.isAcceptableOrUnknown(data['is_favorite']!, _isFavoriteMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('is_deleted')) {
      context.handle(
        _isDeletedMeta,
        isDeleted.isAcceptableOrUnknown(data['is_deleted']!, _isDeletedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  PasswordEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PasswordEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      username: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}username'],
      )!,
      encryptedPassword: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_password'],
      )!,
      url: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}url'],
      )!,
      notes: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}notes'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      tags: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}tags'],
      )!,
      isFavorite: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_favorite'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      isDeleted: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_deleted'],
      )!,
    );
  }

  @override
  $PasswordEntriesTable createAlias(String alias) {
    return $PasswordEntriesTable(attachedDatabase, alias);
  }
}

class PasswordEntry extends DataClass implements Insertable<PasswordEntry> {
  final String id;
  final String title;
  final String username;
  final String encryptedPassword;
  final String url;
  final String notes;
  final String category;
  final String tags;
  final bool isFavorite;
  final DateTime updatedAt;
  final bool isDeleted;
  const PasswordEntry({
    required this.id,
    required this.title,
    required this.username,
    required this.encryptedPassword,
    required this.url,
    required this.notes,
    required this.category,
    required this.tags,
    required this.isFavorite,
    required this.updatedAt,
    required this.isDeleted,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['username'] = Variable<String>(username);
    map['encrypted_password'] = Variable<String>(encryptedPassword);
    map['url'] = Variable<String>(url);
    map['notes'] = Variable<String>(notes);
    map['category'] = Variable<String>(category);
    map['tags'] = Variable<String>(tags);
    map['is_favorite'] = Variable<bool>(isFavorite);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['is_deleted'] = Variable<bool>(isDeleted);
    return map;
  }

  PasswordEntriesCompanion toCompanion(bool nullToAbsent) {
    return PasswordEntriesCompanion(
      id: Value(id),
      title: Value(title),
      username: Value(username),
      encryptedPassword: Value(encryptedPassword),
      url: Value(url),
      notes: Value(notes),
      category: Value(category),
      tags: Value(tags),
      isFavorite: Value(isFavorite),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
    );
  }

  factory PasswordEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PasswordEntry(
      id: serializer.fromJson<String>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      username: serializer.fromJson<String>(json['username']),
      encryptedPassword: serializer.fromJson<String>(json['encryptedPassword']),
      url: serializer.fromJson<String>(json['url']),
      notes: serializer.fromJson<String>(json['notes']),
      category: serializer.fromJson<String>(json['category']),
      tags: serializer.fromJson<String>(json['tags']),
      isFavorite: serializer.fromJson<bool>(json['isFavorite']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      isDeleted: serializer.fromJson<bool>(json['isDeleted']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'title': serializer.toJson<String>(title),
      'username': serializer.toJson<String>(username),
      'encryptedPassword': serializer.toJson<String>(encryptedPassword),
      'url': serializer.toJson<String>(url),
      'notes': serializer.toJson<String>(notes),
      'category': serializer.toJson<String>(category),
      'tags': serializer.toJson<String>(tags),
      'isFavorite': serializer.toJson<bool>(isFavorite),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'isDeleted': serializer.toJson<bool>(isDeleted),
    };
  }

  PasswordEntry copyWith({
    String? id,
    String? title,
    String? username,
    String? encryptedPassword,
    String? url,
    String? notes,
    String? category,
    String? tags,
    bool? isFavorite,
    DateTime? updatedAt,
    bool? isDeleted,
  }) => PasswordEntry(
    id: id ?? this.id,
    title: title ?? this.title,
    username: username ?? this.username,
    encryptedPassword: encryptedPassword ?? this.encryptedPassword,
    url: url ?? this.url,
    notes: notes ?? this.notes,
    category: category ?? this.category,
    tags: tags ?? this.tags,
    isFavorite: isFavorite ?? this.isFavorite,
    updatedAt: updatedAt ?? this.updatedAt,
    isDeleted: isDeleted ?? this.isDeleted,
  );
  PasswordEntry copyWithCompanion(PasswordEntriesCompanion data) {
    return PasswordEntry(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      username: data.username.present ? data.username.value : this.username,
      encryptedPassword: data.encryptedPassword.present
          ? data.encryptedPassword.value
          : this.encryptedPassword,
      url: data.url.present ? data.url.value : this.url,
      notes: data.notes.present ? data.notes.value : this.notes,
      category: data.category.present ? data.category.value : this.category,
      tags: data.tags.present ? data.tags.value : this.tags,
      isFavorite: data.isFavorite.present
          ? data.isFavorite.value
          : this.isFavorite,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      isDeleted: data.isDeleted.present ? data.isDeleted.value : this.isDeleted,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PasswordEntry(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('username: $username, ')
          ..write('encryptedPassword: $encryptedPassword, ')
          ..write('url: $url, ')
          ..write('notes: $notes, ')
          ..write('category: $category, ')
          ..write('tags: $tags, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    username,
    encryptedPassword,
    url,
    notes,
    category,
    tags,
    isFavorite,
    updatedAt,
    isDeleted,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PasswordEntry &&
          other.id == this.id &&
          other.title == this.title &&
          other.username == this.username &&
          other.encryptedPassword == this.encryptedPassword &&
          other.url == this.url &&
          other.notes == this.notes &&
          other.category == this.category &&
          other.tags == this.tags &&
          other.isFavorite == this.isFavorite &&
          other.updatedAt == this.updatedAt &&
          other.isDeleted == this.isDeleted);
}

class PasswordEntriesCompanion extends UpdateCompanion<PasswordEntry> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> username;
  final Value<String> encryptedPassword;
  final Value<String> url;
  final Value<String> notes;
  final Value<String> category;
  final Value<String> tags;
  final Value<bool> isFavorite;
  final Value<DateTime> updatedAt;
  final Value<bool> isDeleted;
  final Value<int> rowid;
  const PasswordEntriesCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.username = const Value.absent(),
    this.encryptedPassword = const Value.absent(),
    this.url = const Value.absent(),
    this.notes = const Value.absent(),
    this.category = const Value.absent(),
    this.tags = const Value.absent(),
    this.isFavorite = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PasswordEntriesCompanion.insert({
    required String id,
    this.title = const Value.absent(),
    this.username = const Value.absent(),
    this.encryptedPassword = const Value.absent(),
    this.url = const Value.absent(),
    this.notes = const Value.absent(),
    this.category = const Value.absent(),
    this.tags = const Value.absent(),
    this.isFavorite = const Value.absent(),
    required DateTime updatedAt,
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       updatedAt = Value(updatedAt);
  static Insertable<PasswordEntry> custom({
    Expression<String>? id,
    Expression<String>? title,
    Expression<String>? username,
    Expression<String>? encryptedPassword,
    Expression<String>? url,
    Expression<String>? notes,
    Expression<String>? category,
    Expression<String>? tags,
    Expression<bool>? isFavorite,
    Expression<DateTime>? updatedAt,
    Expression<bool>? isDeleted,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (username != null) 'username': username,
      if (encryptedPassword != null) 'encrypted_password': encryptedPassword,
      if (url != null) 'url': url,
      if (notes != null) 'notes': notes,
      if (category != null) 'category': category,
      if (tags != null) 'tags': tags,
      if (isFavorite != null) 'is_favorite': isFavorite,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (isDeleted != null) 'is_deleted': isDeleted,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PasswordEntriesCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? username,
    Value<String>? encryptedPassword,
    Value<String>? url,
    Value<String>? notes,
    Value<String>? category,
    Value<String>? tags,
    Value<bool>? isFavorite,
    Value<DateTime>? updatedAt,
    Value<bool>? isDeleted,
    Value<int>? rowid,
  }) {
    return PasswordEntriesCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      username: username ?? this.username,
      encryptedPassword: encryptedPassword ?? this.encryptedPassword,
      url: url ?? this.url,
      notes: notes ?? this.notes,
      category: category ?? this.category,
      tags: tags ?? this.tags,
      isFavorite: isFavorite ?? this.isFavorite,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (username.present) {
      map['username'] = Variable<String>(username.value);
    }
    if (encryptedPassword.present) {
      map['encrypted_password'] = Variable<String>(encryptedPassword.value);
    }
    if (url.present) {
      map['url'] = Variable<String>(url.value);
    }
    if (notes.present) {
      map['notes'] = Variable<String>(notes.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (tags.present) {
      map['tags'] = Variable<String>(tags.value);
    }
    if (isFavorite.present) {
      map['is_favorite'] = Variable<bool>(isFavorite.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (isDeleted.present) {
      map['is_deleted'] = Variable<bool>(isDeleted.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PasswordEntriesCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('username: $username, ')
          ..write('encryptedPassword: $encryptedPassword, ')
          ..write('url: $url, ')
          ..write('notes: $notes, ')
          ..write('category: $category, ')
          ..write('tags: $tags, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $TrustedNetworksTable extends TrustedNetworks
    with TableInfo<$TrustedNetworksTable, TrustedNetwork> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TrustedNetworksTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _ssidMeta = const VerificationMeta('ssid');
  @override
  late final GeneratedColumn<String> ssid = GeneratedColumn<String>(
    'ssid',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _bssidMeta = const VerificationMeta('bssid');
  @override
  late final GeneratedColumn<String> bssid = GeneratedColumn<String>(
    'bssid',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [id, ssid, bssid];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'trusted_networks';
  @override
  VerificationContext validateIntegrity(
    Insertable<TrustedNetwork> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('ssid')) {
      context.handle(
        _ssidMeta,
        ssid.isAcceptableOrUnknown(data['ssid']!, _ssidMeta),
      );
    } else if (isInserting) {
      context.missing(_ssidMeta);
    }
    if (data.containsKey('bssid')) {
      context.handle(
        _bssidMeta,
        bssid.isAcceptableOrUnknown(data['bssid']!, _bssidMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  TrustedNetwork map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TrustedNetwork(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      ssid: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}ssid'],
      )!,
      bssid: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}bssid'],
      )!,
    );
  }

  @override
  $TrustedNetworksTable createAlias(String alias) {
    return $TrustedNetworksTable(attachedDatabase, alias);
  }
}

class TrustedNetwork extends DataClass implements Insertable<TrustedNetwork> {
  final int id;
  final String ssid;
  final String bssid;
  const TrustedNetwork({
    required this.id,
    required this.ssid,
    required this.bssid,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['ssid'] = Variable<String>(ssid);
    map['bssid'] = Variable<String>(bssid);
    return map;
  }

  TrustedNetworksCompanion toCompanion(bool nullToAbsent) {
    return TrustedNetworksCompanion(
      id: Value(id),
      ssid: Value(ssid),
      bssid: Value(bssid),
    );
  }

  factory TrustedNetwork.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TrustedNetwork(
      id: serializer.fromJson<int>(json['id']),
      ssid: serializer.fromJson<String>(json['ssid']),
      bssid: serializer.fromJson<String>(json['bssid']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'ssid': serializer.toJson<String>(ssid),
      'bssid': serializer.toJson<String>(bssid),
    };
  }

  TrustedNetwork copyWith({int? id, String? ssid, String? bssid}) =>
      TrustedNetwork(
        id: id ?? this.id,
        ssid: ssid ?? this.ssid,
        bssid: bssid ?? this.bssid,
      );
  TrustedNetwork copyWithCompanion(TrustedNetworksCompanion data) {
    return TrustedNetwork(
      id: data.id.present ? data.id.value : this.id,
      ssid: data.ssid.present ? data.ssid.value : this.ssid,
      bssid: data.bssid.present ? data.bssid.value : this.bssid,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TrustedNetwork(')
          ..write('id: $id, ')
          ..write('ssid: $ssid, ')
          ..write('bssid: $bssid')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, ssid, bssid);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TrustedNetwork &&
          other.id == this.id &&
          other.ssid == this.ssid &&
          other.bssid == this.bssid);
}

class TrustedNetworksCompanion extends UpdateCompanion<TrustedNetwork> {
  final Value<int> id;
  final Value<String> ssid;
  final Value<String> bssid;
  const TrustedNetworksCompanion({
    this.id = const Value.absent(),
    this.ssid = const Value.absent(),
    this.bssid = const Value.absent(),
  });
  TrustedNetworksCompanion.insert({
    this.id = const Value.absent(),
    required String ssid,
    this.bssid = const Value.absent(),
  }) : ssid = Value(ssid);
  static Insertable<TrustedNetwork> custom({
    Expression<int>? id,
    Expression<String>? ssid,
    Expression<String>? bssid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (ssid != null) 'ssid': ssid,
      if (bssid != null) 'bssid': bssid,
    });
  }

  TrustedNetworksCompanion copyWith({
    Value<int>? id,
    Value<String>? ssid,
    Value<String>? bssid,
  }) {
    return TrustedNetworksCompanion(
      id: id ?? this.id,
      ssid: ssid ?? this.ssid,
      bssid: bssid ?? this.bssid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (ssid.present) {
      map['ssid'] = Variable<String>(ssid.value);
    }
    if (bssid.present) {
      map['bssid'] = Variable<String>(bssid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('TrustedNetworksCompanion(')
          ..write('id: $id, ')
          ..write('ssid: $ssid, ')
          ..write('bssid: $bssid')
          ..write(')'))
        .toString();
  }
}

class $AppSettingsTable extends AppSettings
    with TableInfo<$AppSettingsTable, AppSetting> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AppSettingsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _batteryThresholdMeta = const VerificationMeta(
    'batteryThreshold',
  );
  @override
  late final GeneratedColumn<int> batteryThreshold = GeneratedColumn<int>(
    'battery_threshold',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(20),
  );
  static const VerificationMeta _syncVideoOnlyWhileChargingMeta =
      const VerificationMeta('syncVideoOnlyWhileCharging');
  @override
  late final GeneratedColumn<bool> syncVideoOnlyWhileCharging =
      GeneratedColumn<bool>(
        'sync_video_only_while_charging',
        aliasedName,
        false,
        type: DriftSqlType.bool,
        requiredDuringInsert: false,
        defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("sync_video_only_while_charging" IN (0, 1))',
        ),
        defaultValue: const Constant(false),
      );
  static const VerificationMeta _diskSpaceThresholdMbMeta =
      const VerificationMeta('diskSpaceThresholdMb');
  @override
  late final GeneratedColumn<int> diskSpaceThresholdMb = GeneratedColumn<int>(
    'disk_space_threshold_mb',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(2048),
  );
  static const VerificationMeta _bandwidthLimitMbPerSecMeta =
      const VerificationMeta('bandwidthLimitMbPerSec');
  @override
  late final GeneratedColumn<int> bandwidthLimitMbPerSec = GeneratedColumn<int>(
    'bandwidth_limit_mb_per_sec',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _trashRetentionDaysMeta =
      const VerificationMeta('trashRetentionDays');
  @override
  late final GeneratedColumn<int> trashRetentionDays = GeneratedColumn<int>(
    'trash_retention_days',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(14),
  );
  static const VerificationMeta _clipboardAutoClearSecondsMeta =
      const VerificationMeta('clipboardAutoClearSeconds');
  @override
  late final GeneratedColumn<int> clipboardAutoClearSeconds =
      GeneratedColumn<int>(
        'clipboard_auto_clear_seconds',
        aliasedName,
        false,
        type: DriftSqlType.int,
        requiredDuringInsert: false,
        defaultValue: const Constant(30),
      );
  static const VerificationMeta _parallelTransfersMeta = const VerificationMeta(
    'parallelTransfers',
  );
  @override
  late final GeneratedColumn<int> parallelTransfers = GeneratedColumn<int>(
    'parallel_transfers',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(2),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    batteryThreshold,
    syncVideoOnlyWhileCharging,
    diskSpaceThresholdMb,
    bandwidthLimitMbPerSec,
    trashRetentionDays,
    clipboardAutoClearSeconds,
    parallelTransfers,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'app_settings';
  @override
  VerificationContext validateIntegrity(
    Insertable<AppSetting> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('battery_threshold')) {
      context.handle(
        _batteryThresholdMeta,
        batteryThreshold.isAcceptableOrUnknown(
          data['battery_threshold']!,
          _batteryThresholdMeta,
        ),
      );
    }
    if (data.containsKey('sync_video_only_while_charging')) {
      context.handle(
        _syncVideoOnlyWhileChargingMeta,
        syncVideoOnlyWhileCharging.isAcceptableOrUnknown(
          data['sync_video_only_while_charging']!,
          _syncVideoOnlyWhileChargingMeta,
        ),
      );
    }
    if (data.containsKey('disk_space_threshold_mb')) {
      context.handle(
        _diskSpaceThresholdMbMeta,
        diskSpaceThresholdMb.isAcceptableOrUnknown(
          data['disk_space_threshold_mb']!,
          _diskSpaceThresholdMbMeta,
        ),
      );
    }
    if (data.containsKey('bandwidth_limit_mb_per_sec')) {
      context.handle(
        _bandwidthLimitMbPerSecMeta,
        bandwidthLimitMbPerSec.isAcceptableOrUnknown(
          data['bandwidth_limit_mb_per_sec']!,
          _bandwidthLimitMbPerSecMeta,
        ),
      );
    }
    if (data.containsKey('trash_retention_days')) {
      context.handle(
        _trashRetentionDaysMeta,
        trashRetentionDays.isAcceptableOrUnknown(
          data['trash_retention_days']!,
          _trashRetentionDaysMeta,
        ),
      );
    }
    if (data.containsKey('clipboard_auto_clear_seconds')) {
      context.handle(
        _clipboardAutoClearSecondsMeta,
        clipboardAutoClearSeconds.isAcceptableOrUnknown(
          data['clipboard_auto_clear_seconds']!,
          _clipboardAutoClearSecondsMeta,
        ),
      );
    }
    if (data.containsKey('parallel_transfers')) {
      context.handle(
        _parallelTransfersMeta,
        parallelTransfers.isAcceptableOrUnknown(
          data['parallel_transfers']!,
          _parallelTransfersMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  AppSetting map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AppSetting(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      batteryThreshold: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}battery_threshold'],
      )!,
      syncVideoOnlyWhileCharging: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}sync_video_only_while_charging'],
      )!,
      diskSpaceThresholdMb: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}disk_space_threshold_mb'],
      )!,
      bandwidthLimitMbPerSec: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bandwidth_limit_mb_per_sec'],
      )!,
      trashRetentionDays: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}trash_retention_days'],
      )!,
      clipboardAutoClearSeconds: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}clipboard_auto_clear_seconds'],
      )!,
      parallelTransfers: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}parallel_transfers'],
      )!,
    );
  }

  @override
  $AppSettingsTable createAlias(String alias) {
    return $AppSettingsTable(attachedDatabase, alias);
  }
}

class AppSetting extends DataClass implements Insertable<AppSetting> {
  final int id;
  final int batteryThreshold;
  final bool syncVideoOnlyWhileCharging;
  final int diskSpaceThresholdMb;
  final int bandwidthLimitMbPerSec;
  final int trashRetentionDays;
  final int clipboardAutoClearSeconds;
  final int parallelTransfers;
  const AppSetting({
    required this.id,
    required this.batteryThreshold,
    required this.syncVideoOnlyWhileCharging,
    required this.diskSpaceThresholdMb,
    required this.bandwidthLimitMbPerSec,
    required this.trashRetentionDays,
    required this.clipboardAutoClearSeconds,
    required this.parallelTransfers,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['battery_threshold'] = Variable<int>(batteryThreshold);
    map['sync_video_only_while_charging'] = Variable<bool>(
      syncVideoOnlyWhileCharging,
    );
    map['disk_space_threshold_mb'] = Variable<int>(diskSpaceThresholdMb);
    map['bandwidth_limit_mb_per_sec'] = Variable<int>(bandwidthLimitMbPerSec);
    map['trash_retention_days'] = Variable<int>(trashRetentionDays);
    map['clipboard_auto_clear_seconds'] = Variable<int>(
      clipboardAutoClearSeconds,
    );
    map['parallel_transfers'] = Variable<int>(parallelTransfers);
    return map;
  }

  AppSettingsCompanion toCompanion(bool nullToAbsent) {
    return AppSettingsCompanion(
      id: Value(id),
      batteryThreshold: Value(batteryThreshold),
      syncVideoOnlyWhileCharging: Value(syncVideoOnlyWhileCharging),
      diskSpaceThresholdMb: Value(diskSpaceThresholdMb),
      bandwidthLimitMbPerSec: Value(bandwidthLimitMbPerSec),
      trashRetentionDays: Value(trashRetentionDays),
      clipboardAutoClearSeconds: Value(clipboardAutoClearSeconds),
      parallelTransfers: Value(parallelTransfers),
    );
  }

  factory AppSetting.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AppSetting(
      id: serializer.fromJson<int>(json['id']),
      batteryThreshold: serializer.fromJson<int>(json['batteryThreshold']),
      syncVideoOnlyWhileCharging: serializer.fromJson<bool>(
        json['syncVideoOnlyWhileCharging'],
      ),
      diskSpaceThresholdMb: serializer.fromJson<int>(
        json['diskSpaceThresholdMb'],
      ),
      bandwidthLimitMbPerSec: serializer.fromJson<int>(
        json['bandwidthLimitMbPerSec'],
      ),
      trashRetentionDays: serializer.fromJson<int>(json['trashRetentionDays']),
      clipboardAutoClearSeconds: serializer.fromJson<int>(
        json['clipboardAutoClearSeconds'],
      ),
      parallelTransfers: serializer.fromJson<int>(json['parallelTransfers']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'batteryThreshold': serializer.toJson<int>(batteryThreshold),
      'syncVideoOnlyWhileCharging': serializer.toJson<bool>(
        syncVideoOnlyWhileCharging,
      ),
      'diskSpaceThresholdMb': serializer.toJson<int>(diskSpaceThresholdMb),
      'bandwidthLimitMbPerSec': serializer.toJson<int>(bandwidthLimitMbPerSec),
      'trashRetentionDays': serializer.toJson<int>(trashRetentionDays),
      'clipboardAutoClearSeconds': serializer.toJson<int>(
        clipboardAutoClearSeconds,
      ),
      'parallelTransfers': serializer.toJson<int>(parallelTransfers),
    };
  }

  AppSetting copyWith({
    int? id,
    int? batteryThreshold,
    bool? syncVideoOnlyWhileCharging,
    int? diskSpaceThresholdMb,
    int? bandwidthLimitMbPerSec,
    int? trashRetentionDays,
    int? clipboardAutoClearSeconds,
    int? parallelTransfers,
  }) => AppSetting(
    id: id ?? this.id,
    batteryThreshold: batteryThreshold ?? this.batteryThreshold,
    syncVideoOnlyWhileCharging:
        syncVideoOnlyWhileCharging ?? this.syncVideoOnlyWhileCharging,
    diskSpaceThresholdMb: diskSpaceThresholdMb ?? this.diskSpaceThresholdMb,
    bandwidthLimitMbPerSec:
        bandwidthLimitMbPerSec ?? this.bandwidthLimitMbPerSec,
    trashRetentionDays: trashRetentionDays ?? this.trashRetentionDays,
    clipboardAutoClearSeconds:
        clipboardAutoClearSeconds ?? this.clipboardAutoClearSeconds,
    parallelTransfers: parallelTransfers ?? this.parallelTransfers,
  );
  AppSetting copyWithCompanion(AppSettingsCompanion data) {
    return AppSetting(
      id: data.id.present ? data.id.value : this.id,
      batteryThreshold: data.batteryThreshold.present
          ? data.batteryThreshold.value
          : this.batteryThreshold,
      syncVideoOnlyWhileCharging: data.syncVideoOnlyWhileCharging.present
          ? data.syncVideoOnlyWhileCharging.value
          : this.syncVideoOnlyWhileCharging,
      diskSpaceThresholdMb: data.diskSpaceThresholdMb.present
          ? data.diskSpaceThresholdMb.value
          : this.diskSpaceThresholdMb,
      bandwidthLimitMbPerSec: data.bandwidthLimitMbPerSec.present
          ? data.bandwidthLimitMbPerSec.value
          : this.bandwidthLimitMbPerSec,
      trashRetentionDays: data.trashRetentionDays.present
          ? data.trashRetentionDays.value
          : this.trashRetentionDays,
      clipboardAutoClearSeconds: data.clipboardAutoClearSeconds.present
          ? data.clipboardAutoClearSeconds.value
          : this.clipboardAutoClearSeconds,
      parallelTransfers: data.parallelTransfers.present
          ? data.parallelTransfers.value
          : this.parallelTransfers,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AppSetting(')
          ..write('id: $id, ')
          ..write('batteryThreshold: $batteryThreshold, ')
          ..write('syncVideoOnlyWhileCharging: $syncVideoOnlyWhileCharging, ')
          ..write('diskSpaceThresholdMb: $diskSpaceThresholdMb, ')
          ..write('bandwidthLimitMbPerSec: $bandwidthLimitMbPerSec, ')
          ..write('trashRetentionDays: $trashRetentionDays, ')
          ..write('clipboardAutoClearSeconds: $clipboardAutoClearSeconds, ')
          ..write('parallelTransfers: $parallelTransfers')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    batteryThreshold,
    syncVideoOnlyWhileCharging,
    diskSpaceThresholdMb,
    bandwidthLimitMbPerSec,
    trashRetentionDays,
    clipboardAutoClearSeconds,
    parallelTransfers,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AppSetting &&
          other.id == this.id &&
          other.batteryThreshold == this.batteryThreshold &&
          other.syncVideoOnlyWhileCharging == this.syncVideoOnlyWhileCharging &&
          other.diskSpaceThresholdMb == this.diskSpaceThresholdMb &&
          other.bandwidthLimitMbPerSec == this.bandwidthLimitMbPerSec &&
          other.trashRetentionDays == this.trashRetentionDays &&
          other.clipboardAutoClearSeconds == this.clipboardAutoClearSeconds &&
          other.parallelTransfers == this.parallelTransfers);
}

class AppSettingsCompanion extends UpdateCompanion<AppSetting> {
  final Value<int> id;
  final Value<int> batteryThreshold;
  final Value<bool> syncVideoOnlyWhileCharging;
  final Value<int> diskSpaceThresholdMb;
  final Value<int> bandwidthLimitMbPerSec;
  final Value<int> trashRetentionDays;
  final Value<int> clipboardAutoClearSeconds;
  final Value<int> parallelTransfers;
  const AppSettingsCompanion({
    this.id = const Value.absent(),
    this.batteryThreshold = const Value.absent(),
    this.syncVideoOnlyWhileCharging = const Value.absent(),
    this.diskSpaceThresholdMb = const Value.absent(),
    this.bandwidthLimitMbPerSec = const Value.absent(),
    this.trashRetentionDays = const Value.absent(),
    this.clipboardAutoClearSeconds = const Value.absent(),
    this.parallelTransfers = const Value.absent(),
  });
  AppSettingsCompanion.insert({
    this.id = const Value.absent(),
    this.batteryThreshold = const Value.absent(),
    this.syncVideoOnlyWhileCharging = const Value.absent(),
    this.diskSpaceThresholdMb = const Value.absent(),
    this.bandwidthLimitMbPerSec = const Value.absent(),
    this.trashRetentionDays = const Value.absent(),
    this.clipboardAutoClearSeconds = const Value.absent(),
    this.parallelTransfers = const Value.absent(),
  });
  static Insertable<AppSetting> custom({
    Expression<int>? id,
    Expression<int>? batteryThreshold,
    Expression<bool>? syncVideoOnlyWhileCharging,
    Expression<int>? diskSpaceThresholdMb,
    Expression<int>? bandwidthLimitMbPerSec,
    Expression<int>? trashRetentionDays,
    Expression<int>? clipboardAutoClearSeconds,
    Expression<int>? parallelTransfers,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (batteryThreshold != null) 'battery_threshold': batteryThreshold,
      if (syncVideoOnlyWhileCharging != null)
        'sync_video_only_while_charging': syncVideoOnlyWhileCharging,
      if (diskSpaceThresholdMb != null)
        'disk_space_threshold_mb': diskSpaceThresholdMb,
      if (bandwidthLimitMbPerSec != null)
        'bandwidth_limit_mb_per_sec': bandwidthLimitMbPerSec,
      if (trashRetentionDays != null)
        'trash_retention_days': trashRetentionDays,
      if (clipboardAutoClearSeconds != null)
        'clipboard_auto_clear_seconds': clipboardAutoClearSeconds,
      if (parallelTransfers != null) 'parallel_transfers': parallelTransfers,
    });
  }

  AppSettingsCompanion copyWith({
    Value<int>? id,
    Value<int>? batteryThreshold,
    Value<bool>? syncVideoOnlyWhileCharging,
    Value<int>? diskSpaceThresholdMb,
    Value<int>? bandwidthLimitMbPerSec,
    Value<int>? trashRetentionDays,
    Value<int>? clipboardAutoClearSeconds,
    Value<int>? parallelTransfers,
  }) {
    return AppSettingsCompanion(
      id: id ?? this.id,
      batteryThreshold: batteryThreshold ?? this.batteryThreshold,
      syncVideoOnlyWhileCharging:
          syncVideoOnlyWhileCharging ?? this.syncVideoOnlyWhileCharging,
      diskSpaceThresholdMb: diskSpaceThresholdMb ?? this.diskSpaceThresholdMb,
      bandwidthLimitMbPerSec:
          bandwidthLimitMbPerSec ?? this.bandwidthLimitMbPerSec,
      trashRetentionDays: trashRetentionDays ?? this.trashRetentionDays,
      clipboardAutoClearSeconds:
          clipboardAutoClearSeconds ?? this.clipboardAutoClearSeconds,
      parallelTransfers: parallelTransfers ?? this.parallelTransfers,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (batteryThreshold.present) {
      map['battery_threshold'] = Variable<int>(batteryThreshold.value);
    }
    if (syncVideoOnlyWhileCharging.present) {
      map['sync_video_only_while_charging'] = Variable<bool>(
        syncVideoOnlyWhileCharging.value,
      );
    }
    if (diskSpaceThresholdMb.present) {
      map['disk_space_threshold_mb'] = Variable<int>(
        diskSpaceThresholdMb.value,
      );
    }
    if (bandwidthLimitMbPerSec.present) {
      map['bandwidth_limit_mb_per_sec'] = Variable<int>(
        bandwidthLimitMbPerSec.value,
      );
    }
    if (trashRetentionDays.present) {
      map['trash_retention_days'] = Variable<int>(trashRetentionDays.value);
    }
    if (clipboardAutoClearSeconds.present) {
      map['clipboard_auto_clear_seconds'] = Variable<int>(
        clipboardAutoClearSeconds.value,
      );
    }
    if (parallelTransfers.present) {
      map['parallel_transfers'] = Variable<int>(parallelTransfers.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AppSettingsCompanion(')
          ..write('id: $id, ')
          ..write('batteryThreshold: $batteryThreshold, ')
          ..write('syncVideoOnlyWhileCharging: $syncVideoOnlyWhileCharging, ')
          ..write('diskSpaceThresholdMb: $diskSpaceThresholdMb, ')
          ..write('bandwidthLimitMbPerSec: $bandwidthLimitMbPerSec, ')
          ..write('trashRetentionDays: $trashRetentionDays, ')
          ..write('clipboardAutoClearSeconds: $clipboardAutoClearSeconds, ')
          ..write('parallelTransfers: $parallelTransfers')
          ..write(')'))
        .toString();
  }
}

class $IgnorePatternsTable extends IgnorePatterns
    with TableInfo<$IgnorePatternsTable, IgnorePatternRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $IgnorePatternsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _patternMeta = const VerificationMeta(
    'pattern',
  );
  @override
  late final GeneratedColumn<String> pattern = GeneratedColumn<String>(
    'pattern',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _isDefaultMeta = const VerificationMeta(
    'isDefault',
  );
  @override
  late final GeneratedColumn<bool> isDefault = GeneratedColumn<bool>(
    'is_default',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_default" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  @override
  List<GeneratedColumn> get $columns => [id, pattern, isDefault, enabled];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ignore_patterns';
  @override
  VerificationContext validateIntegrity(
    Insertable<IgnorePatternRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('pattern')) {
      context.handle(
        _patternMeta,
        pattern.isAcceptableOrUnknown(data['pattern']!, _patternMeta),
      );
    } else if (isInserting) {
      context.missing(_patternMeta);
    }
    if (data.containsKey('is_default')) {
      context.handle(
        _isDefaultMeta,
        isDefault.isAcceptableOrUnknown(data['is_default']!, _isDefaultMeta),
      );
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  IgnorePatternRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return IgnorePatternRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      pattern: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}pattern'],
      )!,
      isDefault: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_default'],
      )!,
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
    );
  }

  @override
  $IgnorePatternsTable createAlias(String alias) {
    return $IgnorePatternsTable(attachedDatabase, alias);
  }
}

class IgnorePatternRow extends DataClass
    implements Insertable<IgnorePatternRow> {
  final int id;
  final String pattern;
  final bool isDefault;
  final bool enabled;
  const IgnorePatternRow({
    required this.id,
    required this.pattern,
    required this.isDefault,
    required this.enabled,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['pattern'] = Variable<String>(pattern);
    map['is_default'] = Variable<bool>(isDefault);
    map['enabled'] = Variable<bool>(enabled);
    return map;
  }

  IgnorePatternsCompanion toCompanion(bool nullToAbsent) {
    return IgnorePatternsCompanion(
      id: Value(id),
      pattern: Value(pattern),
      isDefault: Value(isDefault),
      enabled: Value(enabled),
    );
  }

  factory IgnorePatternRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return IgnorePatternRow(
      id: serializer.fromJson<int>(json['id']),
      pattern: serializer.fromJson<String>(json['pattern']),
      isDefault: serializer.fromJson<bool>(json['isDefault']),
      enabled: serializer.fromJson<bool>(json['enabled']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'pattern': serializer.toJson<String>(pattern),
      'isDefault': serializer.toJson<bool>(isDefault),
      'enabled': serializer.toJson<bool>(enabled),
    };
  }

  IgnorePatternRow copyWith({
    int? id,
    String? pattern,
    bool? isDefault,
    bool? enabled,
  }) => IgnorePatternRow(
    id: id ?? this.id,
    pattern: pattern ?? this.pattern,
    isDefault: isDefault ?? this.isDefault,
    enabled: enabled ?? this.enabled,
  );
  IgnorePatternRow copyWithCompanion(IgnorePatternsCompanion data) {
    return IgnorePatternRow(
      id: data.id.present ? data.id.value : this.id,
      pattern: data.pattern.present ? data.pattern.value : this.pattern,
      isDefault: data.isDefault.present ? data.isDefault.value : this.isDefault,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
    );
  }

  @override
  String toString() {
    return (StringBuffer('IgnorePatternRow(')
          ..write('id: $id, ')
          ..write('pattern: $pattern, ')
          ..write('isDefault: $isDefault, ')
          ..write('enabled: $enabled')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, pattern, isDefault, enabled);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is IgnorePatternRow &&
          other.id == this.id &&
          other.pattern == this.pattern &&
          other.isDefault == this.isDefault &&
          other.enabled == this.enabled);
}

class IgnorePatternsCompanion extends UpdateCompanion<IgnorePatternRow> {
  final Value<int> id;
  final Value<String> pattern;
  final Value<bool> isDefault;
  final Value<bool> enabled;
  const IgnorePatternsCompanion({
    this.id = const Value.absent(),
    this.pattern = const Value.absent(),
    this.isDefault = const Value.absent(),
    this.enabled = const Value.absent(),
  });
  IgnorePatternsCompanion.insert({
    this.id = const Value.absent(),
    required String pattern,
    this.isDefault = const Value.absent(),
    this.enabled = const Value.absent(),
  }) : pattern = Value(pattern);
  static Insertable<IgnorePatternRow> custom({
    Expression<int>? id,
    Expression<String>? pattern,
    Expression<bool>? isDefault,
    Expression<bool>? enabled,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (pattern != null) 'pattern': pattern,
      if (isDefault != null) 'is_default': isDefault,
      if (enabled != null) 'enabled': enabled,
    });
  }

  IgnorePatternsCompanion copyWith({
    Value<int>? id,
    Value<String>? pattern,
    Value<bool>? isDefault,
    Value<bool>? enabled,
  }) {
    return IgnorePatternsCompanion(
      id: id ?? this.id,
      pattern: pattern ?? this.pattern,
      isDefault: isDefault ?? this.isDefault,
      enabled: enabled ?? this.enabled,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (pattern.present) {
      map['pattern'] = Variable<String>(pattern.value);
    }
    if (isDefault.present) {
      map['is_default'] = Variable<bool>(isDefault.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('IgnorePatternsCompanion(')
          ..write('id: $id, ')
          ..write('pattern: $pattern, ')
          ..write('isDefault: $isDefault, ')
          ..write('enabled: $enabled')
          ..write(')'))
        .toString();
  }
}

class $ContactRecordsTable extends ContactRecords
    with TableInfo<$ContactRecordsTable, ContactRecordRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ContactRecordsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _displayNameMeta = const VerificationMeta(
    'displayName',
  );
  @override
  late final GeneratedColumn<String> displayName = GeneratedColumn<String>(
    'display_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _firstNameMeta = const VerificationMeta(
    'firstName',
  );
  @override
  late final GeneratedColumn<String> firstName = GeneratedColumn<String>(
    'first_name',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastNameMeta = const VerificationMeta(
    'lastName',
  );
  @override
  late final GeneratedColumn<String> lastName = GeneratedColumn<String>(
    'last_name',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _phonesJsonMeta = const VerificationMeta(
    'phonesJson',
  );
  @override
  late final GeneratedColumn<String> phonesJson = GeneratedColumn<String>(
    'phones_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _emailsJsonMeta = const VerificationMeta(
    'emailsJson',
  );
  @override
  late final GeneratedColumn<String> emailsJson = GeneratedColumn<String>(
    'emails_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _companyMeta = const VerificationMeta(
    'company',
  );
  @override
  late final GeneratedColumn<String> company = GeneratedColumn<String>(
    'company',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _notesMeta = const VerificationMeta('notes');
  @override
  late final GeneratedColumn<String> notes = GeneratedColumn<String>(
    'notes',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _addressMeta = const VerificationMeta(
    'address',
  );
  @override
  late final GeneratedColumn<String> address = GeneratedColumn<String>(
    'address',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _birthdayMeta = const VerificationMeta(
    'birthday',
  );
  @override
  late final GeneratedColumn<String> birthday = GeneratedColumn<String>(
    'birthday',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _websiteMeta = const VerificationMeta(
    'website',
  );
  @override
  late final GeneratedColumn<String> website = GeneratedColumn<String>(
    'website',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _groupsJsonMeta = const VerificationMeta(
    'groupsJson',
  );
  @override
  late final GeneratedColumn<String> groupsJson = GeneratedColumn<String>(
    'groups_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _photoBase64Meta = const VerificationMeta(
    'photoBase64',
  );
  @override
  late final GeneratedColumn<String> photoBase64 = GeneratedColumn<String>(
    'photo_base64',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isDeletedMeta = const VerificationMeta(
    'isDeleted',
  );
  @override
  late final GeneratedColumn<bool> isDeleted = GeneratedColumn<bool>(
    'is_deleted',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_deleted" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _systemIdMeta = const VerificationMeta(
    'systemId',
  );
  @override
  late final GeneratedColumn<String> systemId = GeneratedColumn<String>(
    'system_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    displayName,
    firstName,
    lastName,
    phonesJson,
    emailsJson,
    company,
    notes,
    address,
    birthday,
    website,
    groupsJson,
    photoBase64,
    updatedAt,
    isDeleted,
    systemId,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'contact_records';
  @override
  VerificationContext validateIntegrity(
    Insertable<ContactRecordRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('display_name')) {
      context.handle(
        _displayNameMeta,
        displayName.isAcceptableOrUnknown(
          data['display_name']!,
          _displayNameMeta,
        ),
      );
    }
    if (data.containsKey('first_name')) {
      context.handle(
        _firstNameMeta,
        firstName.isAcceptableOrUnknown(data['first_name']!, _firstNameMeta),
      );
    }
    if (data.containsKey('last_name')) {
      context.handle(
        _lastNameMeta,
        lastName.isAcceptableOrUnknown(data['last_name']!, _lastNameMeta),
      );
    }
    if (data.containsKey('phones_json')) {
      context.handle(
        _phonesJsonMeta,
        phonesJson.isAcceptableOrUnknown(data['phones_json']!, _phonesJsonMeta),
      );
    }
    if (data.containsKey('emails_json')) {
      context.handle(
        _emailsJsonMeta,
        emailsJson.isAcceptableOrUnknown(data['emails_json']!, _emailsJsonMeta),
      );
    }
    if (data.containsKey('company')) {
      context.handle(
        _companyMeta,
        company.isAcceptableOrUnknown(data['company']!, _companyMeta),
      );
    }
    if (data.containsKey('notes')) {
      context.handle(
        _notesMeta,
        notes.isAcceptableOrUnknown(data['notes']!, _notesMeta),
      );
    }
    if (data.containsKey('address')) {
      context.handle(
        _addressMeta,
        address.isAcceptableOrUnknown(data['address']!, _addressMeta),
      );
    }
    if (data.containsKey('birthday')) {
      context.handle(
        _birthdayMeta,
        birthday.isAcceptableOrUnknown(data['birthday']!, _birthdayMeta),
      );
    }
    if (data.containsKey('website')) {
      context.handle(
        _websiteMeta,
        website.isAcceptableOrUnknown(data['website']!, _websiteMeta),
      );
    }
    if (data.containsKey('groups_json')) {
      context.handle(
        _groupsJsonMeta,
        groupsJson.isAcceptableOrUnknown(data['groups_json']!, _groupsJsonMeta),
      );
    }
    if (data.containsKey('photo_base64')) {
      context.handle(
        _photoBase64Meta,
        photoBase64.isAcceptableOrUnknown(
          data['photo_base64']!,
          _photoBase64Meta,
        ),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('is_deleted')) {
      context.handle(
        _isDeletedMeta,
        isDeleted.isAcceptableOrUnknown(data['is_deleted']!, _isDeletedMeta),
      );
    }
    if (data.containsKey('system_id')) {
      context.handle(
        _systemIdMeta,
        systemId.isAcceptableOrUnknown(data['system_id']!, _systemIdMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ContactRecordRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ContactRecordRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      displayName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}display_name'],
      )!,
      firstName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}first_name'],
      ),
      lastName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_name'],
      ),
      phonesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}phones_json'],
      )!,
      emailsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}emails_json'],
      )!,
      company: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}company'],
      ),
      notes: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}notes'],
      ),
      address: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}address'],
      ),
      birthday: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}birthday'],
      ),
      website: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}website'],
      ),
      groupsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}groups_json'],
      )!,
      photoBase64: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}photo_base64'],
      ),
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      isDeleted: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_deleted'],
      )!,
      systemId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}system_id'],
      ),
    );
  }

  @override
  $ContactRecordsTable createAlias(String alias) {
    return $ContactRecordsTable(attachedDatabase, alias);
  }
}

class ContactRecordRow extends DataClass
    implements Insertable<ContactRecordRow> {
  final String id;
  final String displayName;
  final String? firstName;
  final String? lastName;
  final String phonesJson;
  final String emailsJson;
  final String? company;
  final String? notes;
  final String? address;
  final String? birthday;
  final String? website;
  final String groupsJson;
  final String? photoBase64;
  final DateTime updatedAt;
  final bool isDeleted;
  final String? systemId;
  const ContactRecordRow({
    required this.id,
    required this.displayName,
    this.firstName,
    this.lastName,
    required this.phonesJson,
    required this.emailsJson,
    this.company,
    this.notes,
    this.address,
    this.birthday,
    this.website,
    required this.groupsJson,
    this.photoBase64,
    required this.updatedAt,
    required this.isDeleted,
    this.systemId,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['display_name'] = Variable<String>(displayName);
    if (!nullToAbsent || firstName != null) {
      map['first_name'] = Variable<String>(firstName);
    }
    if (!nullToAbsent || lastName != null) {
      map['last_name'] = Variable<String>(lastName);
    }
    map['phones_json'] = Variable<String>(phonesJson);
    map['emails_json'] = Variable<String>(emailsJson);
    if (!nullToAbsent || company != null) {
      map['company'] = Variable<String>(company);
    }
    if (!nullToAbsent || notes != null) {
      map['notes'] = Variable<String>(notes);
    }
    if (!nullToAbsent || address != null) {
      map['address'] = Variable<String>(address);
    }
    if (!nullToAbsent || birthday != null) {
      map['birthday'] = Variable<String>(birthday);
    }
    if (!nullToAbsent || website != null) {
      map['website'] = Variable<String>(website);
    }
    map['groups_json'] = Variable<String>(groupsJson);
    if (!nullToAbsent || photoBase64 != null) {
      map['photo_base64'] = Variable<String>(photoBase64);
    }
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['is_deleted'] = Variable<bool>(isDeleted);
    if (!nullToAbsent || systemId != null) {
      map['system_id'] = Variable<String>(systemId);
    }
    return map;
  }

  ContactRecordsCompanion toCompanion(bool nullToAbsent) {
    return ContactRecordsCompanion(
      id: Value(id),
      displayName: Value(displayName),
      firstName: firstName == null && nullToAbsent
          ? const Value.absent()
          : Value(firstName),
      lastName: lastName == null && nullToAbsent
          ? const Value.absent()
          : Value(lastName),
      phonesJson: Value(phonesJson),
      emailsJson: Value(emailsJson),
      company: company == null && nullToAbsent
          ? const Value.absent()
          : Value(company),
      notes: notes == null && nullToAbsent
          ? const Value.absent()
          : Value(notes),
      address: address == null && nullToAbsent
          ? const Value.absent()
          : Value(address),
      birthday: birthday == null && nullToAbsent
          ? const Value.absent()
          : Value(birthday),
      website: website == null && nullToAbsent
          ? const Value.absent()
          : Value(website),
      groupsJson: Value(groupsJson),
      photoBase64: photoBase64 == null && nullToAbsent
          ? const Value.absent()
          : Value(photoBase64),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
      systemId: systemId == null && nullToAbsent
          ? const Value.absent()
          : Value(systemId),
    );
  }

  factory ContactRecordRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ContactRecordRow(
      id: serializer.fromJson<String>(json['id']),
      displayName: serializer.fromJson<String>(json['displayName']),
      firstName: serializer.fromJson<String?>(json['firstName']),
      lastName: serializer.fromJson<String?>(json['lastName']),
      phonesJson: serializer.fromJson<String>(json['phonesJson']),
      emailsJson: serializer.fromJson<String>(json['emailsJson']),
      company: serializer.fromJson<String?>(json['company']),
      notes: serializer.fromJson<String?>(json['notes']),
      address: serializer.fromJson<String?>(json['address']),
      birthday: serializer.fromJson<String?>(json['birthday']),
      website: serializer.fromJson<String?>(json['website']),
      groupsJson: serializer.fromJson<String>(json['groupsJson']),
      photoBase64: serializer.fromJson<String?>(json['photoBase64']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      isDeleted: serializer.fromJson<bool>(json['isDeleted']),
      systemId: serializer.fromJson<String?>(json['systemId']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'displayName': serializer.toJson<String>(displayName),
      'firstName': serializer.toJson<String?>(firstName),
      'lastName': serializer.toJson<String?>(lastName),
      'phonesJson': serializer.toJson<String>(phonesJson),
      'emailsJson': serializer.toJson<String>(emailsJson),
      'company': serializer.toJson<String?>(company),
      'notes': serializer.toJson<String?>(notes),
      'address': serializer.toJson<String?>(address),
      'birthday': serializer.toJson<String?>(birthday),
      'website': serializer.toJson<String?>(website),
      'groupsJson': serializer.toJson<String>(groupsJson),
      'photoBase64': serializer.toJson<String?>(photoBase64),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'isDeleted': serializer.toJson<bool>(isDeleted),
      'systemId': serializer.toJson<String?>(systemId),
    };
  }

  ContactRecordRow copyWith({
    String? id,
    String? displayName,
    Value<String?> firstName = const Value.absent(),
    Value<String?> lastName = const Value.absent(),
    String? phonesJson,
    String? emailsJson,
    Value<String?> company = const Value.absent(),
    Value<String?> notes = const Value.absent(),
    Value<String?> address = const Value.absent(),
    Value<String?> birthday = const Value.absent(),
    Value<String?> website = const Value.absent(),
    String? groupsJson,
    Value<String?> photoBase64 = const Value.absent(),
    DateTime? updatedAt,
    bool? isDeleted,
    Value<String?> systemId = const Value.absent(),
  }) => ContactRecordRow(
    id: id ?? this.id,
    displayName: displayName ?? this.displayName,
    firstName: firstName.present ? firstName.value : this.firstName,
    lastName: lastName.present ? lastName.value : this.lastName,
    phonesJson: phonesJson ?? this.phonesJson,
    emailsJson: emailsJson ?? this.emailsJson,
    company: company.present ? company.value : this.company,
    notes: notes.present ? notes.value : this.notes,
    address: address.present ? address.value : this.address,
    birthday: birthday.present ? birthday.value : this.birthday,
    website: website.present ? website.value : this.website,
    groupsJson: groupsJson ?? this.groupsJson,
    photoBase64: photoBase64.present ? photoBase64.value : this.photoBase64,
    updatedAt: updatedAt ?? this.updatedAt,
    isDeleted: isDeleted ?? this.isDeleted,
    systemId: systemId.present ? systemId.value : this.systemId,
  );
  ContactRecordRow copyWithCompanion(ContactRecordsCompanion data) {
    return ContactRecordRow(
      id: data.id.present ? data.id.value : this.id,
      displayName: data.displayName.present
          ? data.displayName.value
          : this.displayName,
      firstName: data.firstName.present ? data.firstName.value : this.firstName,
      lastName: data.lastName.present ? data.lastName.value : this.lastName,
      phonesJson: data.phonesJson.present
          ? data.phonesJson.value
          : this.phonesJson,
      emailsJson: data.emailsJson.present
          ? data.emailsJson.value
          : this.emailsJson,
      company: data.company.present ? data.company.value : this.company,
      notes: data.notes.present ? data.notes.value : this.notes,
      address: data.address.present ? data.address.value : this.address,
      birthday: data.birthday.present ? data.birthday.value : this.birthday,
      website: data.website.present ? data.website.value : this.website,
      groupsJson: data.groupsJson.present
          ? data.groupsJson.value
          : this.groupsJson,
      photoBase64: data.photoBase64.present
          ? data.photoBase64.value
          : this.photoBase64,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      isDeleted: data.isDeleted.present ? data.isDeleted.value : this.isDeleted,
      systemId: data.systemId.present ? data.systemId.value : this.systemId,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ContactRecordRow(')
          ..write('id: $id, ')
          ..write('displayName: $displayName, ')
          ..write('firstName: $firstName, ')
          ..write('lastName: $lastName, ')
          ..write('phonesJson: $phonesJson, ')
          ..write('emailsJson: $emailsJson, ')
          ..write('company: $company, ')
          ..write('notes: $notes, ')
          ..write('address: $address, ')
          ..write('birthday: $birthday, ')
          ..write('website: $website, ')
          ..write('groupsJson: $groupsJson, ')
          ..write('photoBase64: $photoBase64, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('systemId: $systemId')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    displayName,
    firstName,
    lastName,
    phonesJson,
    emailsJson,
    company,
    notes,
    address,
    birthday,
    website,
    groupsJson,
    photoBase64,
    updatedAt,
    isDeleted,
    systemId,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ContactRecordRow &&
          other.id == this.id &&
          other.displayName == this.displayName &&
          other.firstName == this.firstName &&
          other.lastName == this.lastName &&
          other.phonesJson == this.phonesJson &&
          other.emailsJson == this.emailsJson &&
          other.company == this.company &&
          other.notes == this.notes &&
          other.address == this.address &&
          other.birthday == this.birthday &&
          other.website == this.website &&
          other.groupsJson == this.groupsJson &&
          other.photoBase64 == this.photoBase64 &&
          other.updatedAt == this.updatedAt &&
          other.isDeleted == this.isDeleted &&
          other.systemId == this.systemId);
}

class ContactRecordsCompanion extends UpdateCompanion<ContactRecordRow> {
  final Value<String> id;
  final Value<String> displayName;
  final Value<String?> firstName;
  final Value<String?> lastName;
  final Value<String> phonesJson;
  final Value<String> emailsJson;
  final Value<String?> company;
  final Value<String?> notes;
  final Value<String?> address;
  final Value<String?> birthday;
  final Value<String?> website;
  final Value<String> groupsJson;
  final Value<String?> photoBase64;
  final Value<DateTime> updatedAt;
  final Value<bool> isDeleted;
  final Value<String?> systemId;
  final Value<int> rowid;
  const ContactRecordsCompanion({
    this.id = const Value.absent(),
    this.displayName = const Value.absent(),
    this.firstName = const Value.absent(),
    this.lastName = const Value.absent(),
    this.phonesJson = const Value.absent(),
    this.emailsJson = const Value.absent(),
    this.company = const Value.absent(),
    this.notes = const Value.absent(),
    this.address = const Value.absent(),
    this.birthday = const Value.absent(),
    this.website = const Value.absent(),
    this.groupsJson = const Value.absent(),
    this.photoBase64 = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.isDeleted = const Value.absent(),
    this.systemId = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ContactRecordsCompanion.insert({
    required String id,
    this.displayName = const Value.absent(),
    this.firstName = const Value.absent(),
    this.lastName = const Value.absent(),
    this.phonesJson = const Value.absent(),
    this.emailsJson = const Value.absent(),
    this.company = const Value.absent(),
    this.notes = const Value.absent(),
    this.address = const Value.absent(),
    this.birthday = const Value.absent(),
    this.website = const Value.absent(),
    this.groupsJson = const Value.absent(),
    this.photoBase64 = const Value.absent(),
    required DateTime updatedAt,
    this.isDeleted = const Value.absent(),
    this.systemId = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       updatedAt = Value(updatedAt);
  static Insertable<ContactRecordRow> custom({
    Expression<String>? id,
    Expression<String>? displayName,
    Expression<String>? firstName,
    Expression<String>? lastName,
    Expression<String>? phonesJson,
    Expression<String>? emailsJson,
    Expression<String>? company,
    Expression<String>? notes,
    Expression<String>? address,
    Expression<String>? birthday,
    Expression<String>? website,
    Expression<String>? groupsJson,
    Expression<String>? photoBase64,
    Expression<DateTime>? updatedAt,
    Expression<bool>? isDeleted,
    Expression<String>? systemId,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (displayName != null) 'display_name': displayName,
      if (firstName != null) 'first_name': firstName,
      if (lastName != null) 'last_name': lastName,
      if (phonesJson != null) 'phones_json': phonesJson,
      if (emailsJson != null) 'emails_json': emailsJson,
      if (company != null) 'company': company,
      if (notes != null) 'notes': notes,
      if (address != null) 'address': address,
      if (birthday != null) 'birthday': birthday,
      if (website != null) 'website': website,
      if (groupsJson != null) 'groups_json': groupsJson,
      if (photoBase64 != null) 'photo_base64': photoBase64,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (isDeleted != null) 'is_deleted': isDeleted,
      if (systemId != null) 'system_id': systemId,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ContactRecordsCompanion copyWith({
    Value<String>? id,
    Value<String>? displayName,
    Value<String?>? firstName,
    Value<String?>? lastName,
    Value<String>? phonesJson,
    Value<String>? emailsJson,
    Value<String?>? company,
    Value<String?>? notes,
    Value<String?>? address,
    Value<String?>? birthday,
    Value<String?>? website,
    Value<String>? groupsJson,
    Value<String?>? photoBase64,
    Value<DateTime>? updatedAt,
    Value<bool>? isDeleted,
    Value<String?>? systemId,
    Value<int>? rowid,
  }) {
    return ContactRecordsCompanion(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      firstName: firstName ?? this.firstName,
      lastName: lastName ?? this.lastName,
      phonesJson: phonesJson ?? this.phonesJson,
      emailsJson: emailsJson ?? this.emailsJson,
      company: company ?? this.company,
      notes: notes ?? this.notes,
      address: address ?? this.address,
      birthday: birthday ?? this.birthday,
      website: website ?? this.website,
      groupsJson: groupsJson ?? this.groupsJson,
      photoBase64: photoBase64 ?? this.photoBase64,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      systemId: systemId ?? this.systemId,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (displayName.present) {
      map['display_name'] = Variable<String>(displayName.value);
    }
    if (firstName.present) {
      map['first_name'] = Variable<String>(firstName.value);
    }
    if (lastName.present) {
      map['last_name'] = Variable<String>(lastName.value);
    }
    if (phonesJson.present) {
      map['phones_json'] = Variable<String>(phonesJson.value);
    }
    if (emailsJson.present) {
      map['emails_json'] = Variable<String>(emailsJson.value);
    }
    if (company.present) {
      map['company'] = Variable<String>(company.value);
    }
    if (notes.present) {
      map['notes'] = Variable<String>(notes.value);
    }
    if (address.present) {
      map['address'] = Variable<String>(address.value);
    }
    if (birthday.present) {
      map['birthday'] = Variable<String>(birthday.value);
    }
    if (website.present) {
      map['website'] = Variable<String>(website.value);
    }
    if (groupsJson.present) {
      map['groups_json'] = Variable<String>(groupsJson.value);
    }
    if (photoBase64.present) {
      map['photo_base64'] = Variable<String>(photoBase64.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (isDeleted.present) {
      map['is_deleted'] = Variable<bool>(isDeleted.value);
    }
    if (systemId.present) {
      map['system_id'] = Variable<String>(systemId.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ContactRecordsCompanion(')
          ..write('id: $id, ')
          ..write('displayName: $displayName, ')
          ..write('firstName: $firstName, ')
          ..write('lastName: $lastName, ')
          ..write('phonesJson: $phonesJson, ')
          ..write('emailsJson: $emailsJson, ')
          ..write('company: $company, ')
          ..write('notes: $notes, ')
          ..write('address: $address, ')
          ..write('birthday: $birthday, ')
          ..write('website: $website, ')
          ..write('groupsJson: $groupsJson, ')
          ..write('photoBase64: $photoBase64, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('systemId: $systemId, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $KeyValueStoreTable extends KeyValueStore
    with TableInfo<$KeyValueStoreTable, KeyValueEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $KeyValueStoreTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
    'value',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [key, value];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'key_value_store';
  @override
  VerificationContext validateIntegrity(
    Insertable<KeyValueEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
        _valueMeta,
        value.isAcceptableOrUnknown(data['value']!, _valueMeta),
      );
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  KeyValueEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return KeyValueEntry(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      value: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value'],
      )!,
    );
  }

  @override
  $KeyValueStoreTable createAlias(String alias) {
    return $KeyValueStoreTable(attachedDatabase, alias);
  }
}

class KeyValueEntry extends DataClass implements Insertable<KeyValueEntry> {
  final String key;
  final String value;
  const KeyValueEntry({required this.key, required this.value});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value'] = Variable<String>(value);
    return map;
  }

  KeyValueStoreCompanion toCompanion(bool nullToAbsent) {
    return KeyValueStoreCompanion(key: Value(key), value: Value(value));
  }

  factory KeyValueEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return KeyValueEntry(
      key: serializer.fromJson<String>(json['key']),
      value: serializer.fromJson<String>(json['value']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'value': serializer.toJson<String>(value),
    };
  }

  KeyValueEntry copyWith({String? key, String? value}) =>
      KeyValueEntry(key: key ?? this.key, value: value ?? this.value);
  KeyValueEntry copyWithCompanion(KeyValueStoreCompanion data) {
    return KeyValueEntry(
      key: data.key.present ? data.key.value : this.key,
      value: data.value.present ? data.value.value : this.value,
    );
  }

  @override
  String toString() {
    return (StringBuffer('KeyValueEntry(')
          ..write('key: $key, ')
          ..write('value: $value')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, value);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is KeyValueEntry &&
          other.key == this.key &&
          other.value == this.value);
}

class KeyValueStoreCompanion extends UpdateCompanion<KeyValueEntry> {
  final Value<String> key;
  final Value<String> value;
  final Value<int> rowid;
  const KeyValueStoreCompanion({
    this.key = const Value.absent(),
    this.value = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  KeyValueStoreCompanion.insert({
    required String key,
    required String value,
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       value = Value(value);
  static Insertable<KeyValueEntry> custom({
    Expression<String>? key,
    Expression<String>? value,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (value != null) 'value': value,
      if (rowid != null) 'rowid': rowid,
    });
  }

  KeyValueStoreCompanion copyWith({
    Value<String>? key,
    Value<String>? value,
    Value<int>? rowid,
  }) {
    return KeyValueStoreCompanion(
      key: key ?? this.key,
      value: value ?? this.value,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('KeyValueStoreCompanion(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PasswordHistoriesTable extends PasswordHistories
    with TableInfo<$PasswordHistoriesTable, PasswordHistoryEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PasswordHistoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _entryIdMeta = const VerificationMeta(
    'entryId',
  );
  @override
  late final GeneratedColumn<String> entryId = GeneratedColumn<String>(
    'entry_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _encryptedPasswordMeta = const VerificationMeta(
    'encryptedPassword',
  );
  @override
  late final GeneratedColumn<String> encryptedPassword =
      GeneratedColumn<String>(
        'encrypted_password',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: true,
      );
  static const VerificationMeta _changedAtMeta = const VerificationMeta(
    'changedAt',
  );
  @override
  late final GeneratedColumn<DateTime> changedAt = GeneratedColumn<DateTime>(
    'changed_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    entryId,
    encryptedPassword,
    changedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'password_histories';
  @override
  VerificationContext validateIntegrity(
    Insertable<PasswordHistoryEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('entry_id')) {
      context.handle(
        _entryIdMeta,
        entryId.isAcceptableOrUnknown(data['entry_id']!, _entryIdMeta),
      );
    } else if (isInserting) {
      context.missing(_entryIdMeta);
    }
    if (data.containsKey('encrypted_password')) {
      context.handle(
        _encryptedPasswordMeta,
        encryptedPassword.isAcceptableOrUnknown(
          data['encrypted_password']!,
          _encryptedPasswordMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_encryptedPasswordMeta);
    }
    if (data.containsKey('changed_at')) {
      context.handle(
        _changedAtMeta,
        changedAt.isAcceptableOrUnknown(data['changed_at']!, _changedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_changedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  PasswordHistoryEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PasswordHistoryEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      entryId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entry_id'],
      )!,
      encryptedPassword: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_password'],
      )!,
      changedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}changed_at'],
      )!,
    );
  }

  @override
  $PasswordHistoriesTable createAlias(String alias) {
    return $PasswordHistoriesTable(attachedDatabase, alias);
  }
}

class PasswordHistoryEntry extends DataClass
    implements Insertable<PasswordHistoryEntry> {
  final int id;
  final String entryId;
  final String encryptedPassword;
  final DateTime changedAt;
  const PasswordHistoryEntry({
    required this.id,
    required this.entryId,
    required this.encryptedPassword,
    required this.changedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['entry_id'] = Variable<String>(entryId);
    map['encrypted_password'] = Variable<String>(encryptedPassword);
    map['changed_at'] = Variable<DateTime>(changedAt);
    return map;
  }

  PasswordHistoriesCompanion toCompanion(bool nullToAbsent) {
    return PasswordHistoriesCompanion(
      id: Value(id),
      entryId: Value(entryId),
      encryptedPassword: Value(encryptedPassword),
      changedAt: Value(changedAt),
    );
  }

  factory PasswordHistoryEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PasswordHistoryEntry(
      id: serializer.fromJson<int>(json['id']),
      entryId: serializer.fromJson<String>(json['entryId']),
      encryptedPassword: serializer.fromJson<String>(json['encryptedPassword']),
      changedAt: serializer.fromJson<DateTime>(json['changedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'entryId': serializer.toJson<String>(entryId),
      'encryptedPassword': serializer.toJson<String>(encryptedPassword),
      'changedAt': serializer.toJson<DateTime>(changedAt),
    };
  }

  PasswordHistoryEntry copyWith({
    int? id,
    String? entryId,
    String? encryptedPassword,
    DateTime? changedAt,
  }) => PasswordHistoryEntry(
    id: id ?? this.id,
    entryId: entryId ?? this.entryId,
    encryptedPassword: encryptedPassword ?? this.encryptedPassword,
    changedAt: changedAt ?? this.changedAt,
  );
  PasswordHistoryEntry copyWithCompanion(PasswordHistoriesCompanion data) {
    return PasswordHistoryEntry(
      id: data.id.present ? data.id.value : this.id,
      entryId: data.entryId.present ? data.entryId.value : this.entryId,
      encryptedPassword: data.encryptedPassword.present
          ? data.encryptedPassword.value
          : this.encryptedPassword,
      changedAt: data.changedAt.present ? data.changedAt.value : this.changedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PasswordHistoryEntry(')
          ..write('id: $id, ')
          ..write('entryId: $entryId, ')
          ..write('encryptedPassword: $encryptedPassword, ')
          ..write('changedAt: $changedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, entryId, encryptedPassword, changedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PasswordHistoryEntry &&
          other.id == this.id &&
          other.entryId == this.entryId &&
          other.encryptedPassword == this.encryptedPassword &&
          other.changedAt == this.changedAt);
}

class PasswordHistoriesCompanion extends UpdateCompanion<PasswordHistoryEntry> {
  final Value<int> id;
  final Value<String> entryId;
  final Value<String> encryptedPassword;
  final Value<DateTime> changedAt;
  const PasswordHistoriesCompanion({
    this.id = const Value.absent(),
    this.entryId = const Value.absent(),
    this.encryptedPassword = const Value.absent(),
    this.changedAt = const Value.absent(),
  });
  PasswordHistoriesCompanion.insert({
    this.id = const Value.absent(),
    required String entryId,
    required String encryptedPassword,
    required DateTime changedAt,
  }) : entryId = Value(entryId),
       encryptedPassword = Value(encryptedPassword),
       changedAt = Value(changedAt);
  static Insertable<PasswordHistoryEntry> custom({
    Expression<int>? id,
    Expression<String>? entryId,
    Expression<String>? encryptedPassword,
    Expression<DateTime>? changedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (entryId != null) 'entry_id': entryId,
      if (encryptedPassword != null) 'encrypted_password': encryptedPassword,
      if (changedAt != null) 'changed_at': changedAt,
    });
  }

  PasswordHistoriesCompanion copyWith({
    Value<int>? id,
    Value<String>? entryId,
    Value<String>? encryptedPassword,
    Value<DateTime>? changedAt,
  }) {
    return PasswordHistoriesCompanion(
      id: id ?? this.id,
      entryId: entryId ?? this.entryId,
      encryptedPassword: encryptedPassword ?? this.encryptedPassword,
      changedAt: changedAt ?? this.changedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (entryId.present) {
      map['entry_id'] = Variable<String>(entryId.value);
    }
    if (encryptedPassword.present) {
      map['encrypted_password'] = Variable<String>(encryptedPassword.value);
    }
    if (changedAt.present) {
      map['changed_at'] = Variable<DateTime>(changedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PasswordHistoriesCompanion(')
          ..write('id: $id, ')
          ..write('entryId: $entryId, ')
          ..write('encryptedPassword: $encryptedPassword, ')
          ..write('changedAt: $changedAt')
          ..write(')'))
        .toString();
  }
}

class $ChatMessagesTable extends ChatMessages
    with TableInfo<$ChatMessagesTable, ChatMessageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChatMessagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _peerIdMeta = const VerificationMeta('peerId');
  @override
  late final GeneratedColumn<String> peerId = GeneratedColumn<String>(
    'peer_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _senderNameMeta = const VerificationMeta(
    'senderName',
  );
  @override
  late final GeneratedColumn<String> senderName = GeneratedColumn<String>(
    'sender_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
    'body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _outgoingMeta = const VerificationMeta(
    'outgoing',
  );
  @override
  late final GeneratedColumn<bool> outgoing = GeneratedColumn<bool>(
    'outgoing',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("outgoing" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('sent'),
  );
  static const VerificationMeta _attachmentNameMeta = const VerificationMeta(
    'attachmentName',
  );
  @override
  late final GeneratedColumn<String> attachmentName = GeneratedColumn<String>(
    'attachment_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _attachmentPathMeta = const VerificationMeta(
    'attachmentPath',
  );
  @override
  late final GeneratedColumn<String> attachmentPath = GeneratedColumn<String>(
    'attachment_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _attachmentSizeMeta = const VerificationMeta(
    'attachmentSize',
  );
  @override
  late final GeneratedColumn<int> attachmentSize = GeneratedColumn<int>(
    'attachment_size',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _sentAtMeta = const VerificationMeta('sentAt');
  @override
  late final GeneratedColumn<DateTime> sentAt = GeneratedColumn<DateTime>(
    'sent_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _replyToIdMeta = const VerificationMeta(
    'replyToId',
  );
  @override
  late final GeneratedColumn<String> replyToId = GeneratedColumn<String>(
    'reply_to_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _replyPreviewMeta = const VerificationMeta(
    'replyPreview',
  );
  @override
  late final GeneratedColumn<String> replyPreview = GeneratedColumn<String>(
    'reply_preview',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _reactionMeta = const VerificationMeta(
    'reaction',
  );
  @override
  late final GeneratedColumn<String> reaction = GeneratedColumn<String>(
    'reaction',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('text'),
  );
  static const VerificationMeta _voiceDurationMsMeta = const VerificationMeta(
    'voiceDurationMs',
  );
  @override
  late final GeneratedColumn<int> voiceDurationMs = GeneratedColumn<int>(
    'voice_duration_ms',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _groupIdMeta = const VerificationMeta(
    'groupId',
  );
  @override
  late final GeneratedColumn<String> groupId = GeneratedColumn<String>(
    'group_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _editedAtMeta = const VerificationMeta(
    'editedAt',
  );
  @override
  late final GeneratedColumn<DateTime> editedAt = GeneratedColumn<DateTime>(
    'edited_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _isPinnedMeta = const VerificationMeta(
    'isPinned',
  );
  @override
  late final GeneratedColumn<bool> isPinned = GeneratedColumn<bool>(
    'is_pinned',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_pinned" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _pinnedAtMeta = const VerificationMeta(
    'pinnedAt',
  );
  @override
  late final GeneratedColumn<DateTime> pinnedAt = GeneratedColumn<DateTime>(
    'pinned_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _threadRootIdMeta = const VerificationMeta(
    'threadRootId',
  );
  @override
  late final GeneratedColumn<String> threadRootId = GeneratedColumn<String>(
    'thread_root_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<DateTime> deletedAt = GeneratedColumn<DateTime>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _deletedByMeta = const VerificationMeta(
    'deletedBy',
  );
  @override
  late final GeneratedColumn<String> deletedBy = GeneratedColumn<String>(
    'deleted_by',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _waveformJsonMeta = const VerificationMeta(
    'waveformJson',
  );
  @override
  late final GeneratedColumn<String> waveformJson = GeneratedColumn<String>(
    'waveform_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _mediaMimeMeta = const VerificationMeta(
    'mediaMime',
  );
  @override
  late final GeneratedColumn<String> mediaMime = GeneratedColumn<String>(
    'media_mime',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    peerId,
    senderName,
    body,
    outgoing,
    status,
    attachmentName,
    attachmentPath,
    attachmentSize,
    sentAt,
    replyToId,
    replyPreview,
    reaction,
    kind,
    voiceDurationMs,
    groupId,
    editedAt,
    isPinned,
    pinnedAt,
    threadRootId,
    deletedAt,
    deletedBy,
    waveformJson,
    mediaMime,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'chat_messages';
  @override
  VerificationContext validateIntegrity(
    Insertable<ChatMessageRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('peer_id')) {
      context.handle(
        _peerIdMeta,
        peerId.isAcceptableOrUnknown(data['peer_id']!, _peerIdMeta),
      );
    }
    if (data.containsKey('sender_name')) {
      context.handle(
        _senderNameMeta,
        senderName.isAcceptableOrUnknown(data['sender_name']!, _senderNameMeta),
      );
    }
    if (data.containsKey('body')) {
      context.handle(
        _bodyMeta,
        body.isAcceptableOrUnknown(data['body']!, _bodyMeta),
      );
    } else if (isInserting) {
      context.missing(_bodyMeta);
    }
    if (data.containsKey('outgoing')) {
      context.handle(
        _outgoingMeta,
        outgoing.isAcceptableOrUnknown(data['outgoing']!, _outgoingMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('attachment_name')) {
      context.handle(
        _attachmentNameMeta,
        attachmentName.isAcceptableOrUnknown(
          data['attachment_name']!,
          _attachmentNameMeta,
        ),
      );
    }
    if (data.containsKey('attachment_path')) {
      context.handle(
        _attachmentPathMeta,
        attachmentPath.isAcceptableOrUnknown(
          data['attachment_path']!,
          _attachmentPathMeta,
        ),
      );
    }
    if (data.containsKey('attachment_size')) {
      context.handle(
        _attachmentSizeMeta,
        attachmentSize.isAcceptableOrUnknown(
          data['attachment_size']!,
          _attachmentSizeMeta,
        ),
      );
    }
    if (data.containsKey('sent_at')) {
      context.handle(
        _sentAtMeta,
        sentAt.isAcceptableOrUnknown(data['sent_at']!, _sentAtMeta),
      );
    } else if (isInserting) {
      context.missing(_sentAtMeta);
    }
    if (data.containsKey('reply_to_id')) {
      context.handle(
        _replyToIdMeta,
        replyToId.isAcceptableOrUnknown(data['reply_to_id']!, _replyToIdMeta),
      );
    }
    if (data.containsKey('reply_preview')) {
      context.handle(
        _replyPreviewMeta,
        replyPreview.isAcceptableOrUnknown(
          data['reply_preview']!,
          _replyPreviewMeta,
        ),
      );
    }
    if (data.containsKey('reaction')) {
      context.handle(
        _reactionMeta,
        reaction.isAcceptableOrUnknown(data['reaction']!, _reactionMeta),
      );
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    }
    if (data.containsKey('voice_duration_ms')) {
      context.handle(
        _voiceDurationMsMeta,
        voiceDurationMs.isAcceptableOrUnknown(
          data['voice_duration_ms']!,
          _voiceDurationMsMeta,
        ),
      );
    }
    if (data.containsKey('group_id')) {
      context.handle(
        _groupIdMeta,
        groupId.isAcceptableOrUnknown(data['group_id']!, _groupIdMeta),
      );
    }
    if (data.containsKey('edited_at')) {
      context.handle(
        _editedAtMeta,
        editedAt.isAcceptableOrUnknown(data['edited_at']!, _editedAtMeta),
      );
    }
    if (data.containsKey('is_pinned')) {
      context.handle(
        _isPinnedMeta,
        isPinned.isAcceptableOrUnknown(data['is_pinned']!, _isPinnedMeta),
      );
    }
    if (data.containsKey('pinned_at')) {
      context.handle(
        _pinnedAtMeta,
        pinnedAt.isAcceptableOrUnknown(data['pinned_at']!, _pinnedAtMeta),
      );
    }
    if (data.containsKey('thread_root_id')) {
      context.handle(
        _threadRootIdMeta,
        threadRootId.isAcceptableOrUnknown(
          data['thread_root_id']!,
          _threadRootIdMeta,
        ),
      );
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    if (data.containsKey('deleted_by')) {
      context.handle(
        _deletedByMeta,
        deletedBy.isAcceptableOrUnknown(data['deleted_by']!, _deletedByMeta),
      );
    }
    if (data.containsKey('waveform_json')) {
      context.handle(
        _waveformJsonMeta,
        waveformJson.isAcceptableOrUnknown(
          data['waveform_json']!,
          _waveformJsonMeta,
        ),
      );
    }
    if (data.containsKey('media_mime')) {
      context.handle(
        _mediaMimeMeta,
        mediaMime.isAcceptableOrUnknown(data['media_mime']!, _mediaMimeMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ChatMessageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChatMessageRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      peerId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}peer_id'],
      )!,
      senderName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sender_name'],
      )!,
      body: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}body'],
      )!,
      outgoing: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}outgoing'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      attachmentName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}attachment_name'],
      )!,
      attachmentPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}attachment_path'],
      )!,
      attachmentSize: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}attachment_size'],
      )!,
      sentAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}sent_at'],
      )!,
      replyToId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reply_to_id'],
      )!,
      replyPreview: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reply_preview'],
      )!,
      reaction: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reaction'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      voiceDurationMs: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}voice_duration_ms'],
      )!,
      groupId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_id'],
      )!,
      editedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}edited_at'],
      ),
      isPinned: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_pinned'],
      )!,
      pinnedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}pinned_at'],
      ),
      threadRootId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}thread_root_id'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}deleted_at'],
      ),
      deletedBy: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_by'],
      )!,
      waveformJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}waveform_json'],
      )!,
      mediaMime: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}media_mime'],
      )!,
    );
  }

  @override
  $ChatMessagesTable createAlias(String alias) {
    return $ChatMessagesTable(attachedDatabase, alias);
  }
}

class ChatMessageRow extends DataClass implements Insertable<ChatMessageRow> {
  final String id;
  final String peerId;
  final String senderName;
  final String body;
  final bool outgoing;
  final String status;
  final String attachmentName;
  final String attachmentPath;
  final int attachmentSize;
  final DateTime sentAt;

  /// Ответ на сообщение (id цитируемого сообщения) и его краткий предпросмотр.
  final String replyToId;
  final String replyPreview;

  /// Реакция-эмодзи на сообщение (одна на сообщение в LAN-чате).
  final String reaction;

  /// Тип сообщения: text / voice / file.
  final String kind;

  /// Длительность голосового сообщения в миллисекундах.
  final int voiceDurationMs;

  /// Идентификатор группового чата (пусто — личный диалог).
  final String groupId;

  /// Время редактирования сообщения (null — не редактировалось).
  final DateTime? editedAt;

  /// Локальный флаг закрепления сообщения (не синхронизируется между
  /// устройствами; пины живут только на этом устройстве).
  final bool isPinned;

  /// Время закрепления сообщения (UTC); null — сообщение не закреплено.
  final DateTime? pinnedAt;

  /// Корень ветки/треда (id первого сообщения ветки; пусто — обычное сообщение).
  final String threadRootId;

  /// Время мягкого удаления сообщения (null — не удалено).
  final DateTime? deletedAt;

  /// Кто удалил сообщение (локальное имя/идентификатор).
  final String deletedBy;

  /// Волна голосового сообщения (JSON-массив нормализованных амплитуд 0..1).
  final String waveformJson;

  /// MIME-тип медиавложения (видео/аудио/изображение).
  final String mediaMime;
  const ChatMessageRow({
    required this.id,
    required this.peerId,
    required this.senderName,
    required this.body,
    required this.outgoing,
    required this.status,
    required this.attachmentName,
    required this.attachmentPath,
    required this.attachmentSize,
    required this.sentAt,
    required this.replyToId,
    required this.replyPreview,
    required this.reaction,
    required this.kind,
    required this.voiceDurationMs,
    required this.groupId,
    this.editedAt,
    required this.isPinned,
    this.pinnedAt,
    required this.threadRootId,
    this.deletedAt,
    required this.deletedBy,
    required this.waveformJson,
    required this.mediaMime,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['peer_id'] = Variable<String>(peerId);
    map['sender_name'] = Variable<String>(senderName);
    map['body'] = Variable<String>(body);
    map['outgoing'] = Variable<bool>(outgoing);
    map['status'] = Variable<String>(status);
    map['attachment_name'] = Variable<String>(attachmentName);
    map['attachment_path'] = Variable<String>(attachmentPath);
    map['attachment_size'] = Variable<int>(attachmentSize);
    map['sent_at'] = Variable<DateTime>(sentAt);
    map['reply_to_id'] = Variable<String>(replyToId);
    map['reply_preview'] = Variable<String>(replyPreview);
    map['reaction'] = Variable<String>(reaction);
    map['kind'] = Variable<String>(kind);
    map['voice_duration_ms'] = Variable<int>(voiceDurationMs);
    map['group_id'] = Variable<String>(groupId);
    if (!nullToAbsent || editedAt != null) {
      map['edited_at'] = Variable<DateTime>(editedAt);
    }
    map['is_pinned'] = Variable<bool>(isPinned);
    if (!nullToAbsent || pinnedAt != null) {
      map['pinned_at'] = Variable<DateTime>(pinnedAt);
    }
    map['thread_root_id'] = Variable<String>(threadRootId);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<DateTime>(deletedAt);
    }
    map['deleted_by'] = Variable<String>(deletedBy);
    map['waveform_json'] = Variable<String>(waveformJson);
    map['media_mime'] = Variable<String>(mediaMime);
    return map;
  }

  ChatMessagesCompanion toCompanion(bool nullToAbsent) {
    return ChatMessagesCompanion(
      id: Value(id),
      peerId: Value(peerId),
      senderName: Value(senderName),
      body: Value(body),
      outgoing: Value(outgoing),
      status: Value(status),
      attachmentName: Value(attachmentName),
      attachmentPath: Value(attachmentPath),
      attachmentSize: Value(attachmentSize),
      sentAt: Value(sentAt),
      replyToId: Value(replyToId),
      replyPreview: Value(replyPreview),
      reaction: Value(reaction),
      kind: Value(kind),
      voiceDurationMs: Value(voiceDurationMs),
      groupId: Value(groupId),
      editedAt: editedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(editedAt),
      isPinned: Value(isPinned),
      pinnedAt: pinnedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(pinnedAt),
      threadRootId: Value(threadRootId),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
      deletedBy: Value(deletedBy),
      waveformJson: Value(waveformJson),
      mediaMime: Value(mediaMime),
    );
  }

  factory ChatMessageRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChatMessageRow(
      id: serializer.fromJson<String>(json['id']),
      peerId: serializer.fromJson<String>(json['peerId']),
      senderName: serializer.fromJson<String>(json['senderName']),
      body: serializer.fromJson<String>(json['body']),
      outgoing: serializer.fromJson<bool>(json['outgoing']),
      status: serializer.fromJson<String>(json['status']),
      attachmentName: serializer.fromJson<String>(json['attachmentName']),
      attachmentPath: serializer.fromJson<String>(json['attachmentPath']),
      attachmentSize: serializer.fromJson<int>(json['attachmentSize']),
      sentAt: serializer.fromJson<DateTime>(json['sentAt']),
      replyToId: serializer.fromJson<String>(json['replyToId']),
      replyPreview: serializer.fromJson<String>(json['replyPreview']),
      reaction: serializer.fromJson<String>(json['reaction']),
      kind: serializer.fromJson<String>(json['kind']),
      voiceDurationMs: serializer.fromJson<int>(json['voiceDurationMs']),
      groupId: serializer.fromJson<String>(json['groupId']),
      editedAt: serializer.fromJson<DateTime?>(json['editedAt']),
      isPinned: serializer.fromJson<bool>(json['isPinned']),
      pinnedAt: serializer.fromJson<DateTime?>(json['pinnedAt']),
      threadRootId: serializer.fromJson<String>(json['threadRootId']),
      deletedAt: serializer.fromJson<DateTime?>(json['deletedAt']),
      deletedBy: serializer.fromJson<String>(json['deletedBy']),
      waveformJson: serializer.fromJson<String>(json['waveformJson']),
      mediaMime: serializer.fromJson<String>(json['mediaMime']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'peerId': serializer.toJson<String>(peerId),
      'senderName': serializer.toJson<String>(senderName),
      'body': serializer.toJson<String>(body),
      'outgoing': serializer.toJson<bool>(outgoing),
      'status': serializer.toJson<String>(status),
      'attachmentName': serializer.toJson<String>(attachmentName),
      'attachmentPath': serializer.toJson<String>(attachmentPath),
      'attachmentSize': serializer.toJson<int>(attachmentSize),
      'sentAt': serializer.toJson<DateTime>(sentAt),
      'replyToId': serializer.toJson<String>(replyToId),
      'replyPreview': serializer.toJson<String>(replyPreview),
      'reaction': serializer.toJson<String>(reaction),
      'kind': serializer.toJson<String>(kind),
      'voiceDurationMs': serializer.toJson<int>(voiceDurationMs),
      'groupId': serializer.toJson<String>(groupId),
      'editedAt': serializer.toJson<DateTime?>(editedAt),
      'isPinned': serializer.toJson<bool>(isPinned),
      'pinnedAt': serializer.toJson<DateTime?>(pinnedAt),
      'threadRootId': serializer.toJson<String>(threadRootId),
      'deletedAt': serializer.toJson<DateTime?>(deletedAt),
      'deletedBy': serializer.toJson<String>(deletedBy),
      'waveformJson': serializer.toJson<String>(waveformJson),
      'mediaMime': serializer.toJson<String>(mediaMime),
    };
  }

  ChatMessageRow copyWith({
    String? id,
    String? peerId,
    String? senderName,
    String? body,
    bool? outgoing,
    String? status,
    String? attachmentName,
    String? attachmentPath,
    int? attachmentSize,
    DateTime? sentAt,
    String? replyToId,
    String? replyPreview,
    String? reaction,
    String? kind,
    int? voiceDurationMs,
    String? groupId,
    Value<DateTime?> editedAt = const Value.absent(),
    bool? isPinned,
    Value<DateTime?> pinnedAt = const Value.absent(),
    String? threadRootId,
    Value<DateTime?> deletedAt = const Value.absent(),
    String? deletedBy,
    String? waveformJson,
    String? mediaMime,
  }) => ChatMessageRow(
    id: id ?? this.id,
    peerId: peerId ?? this.peerId,
    senderName: senderName ?? this.senderName,
    body: body ?? this.body,
    outgoing: outgoing ?? this.outgoing,
    status: status ?? this.status,
    attachmentName: attachmentName ?? this.attachmentName,
    attachmentPath: attachmentPath ?? this.attachmentPath,
    attachmentSize: attachmentSize ?? this.attachmentSize,
    sentAt: sentAt ?? this.sentAt,
    replyToId: replyToId ?? this.replyToId,
    replyPreview: replyPreview ?? this.replyPreview,
    reaction: reaction ?? this.reaction,
    kind: kind ?? this.kind,
    voiceDurationMs: voiceDurationMs ?? this.voiceDurationMs,
    groupId: groupId ?? this.groupId,
    editedAt: editedAt.present ? editedAt.value : this.editedAt,
    isPinned: isPinned ?? this.isPinned,
    pinnedAt: pinnedAt.present ? pinnedAt.value : this.pinnedAt,
    threadRootId: threadRootId ?? this.threadRootId,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
    deletedBy: deletedBy ?? this.deletedBy,
    waveformJson: waveformJson ?? this.waveformJson,
    mediaMime: mediaMime ?? this.mediaMime,
  );
  ChatMessageRow copyWithCompanion(ChatMessagesCompanion data) {
    return ChatMessageRow(
      id: data.id.present ? data.id.value : this.id,
      peerId: data.peerId.present ? data.peerId.value : this.peerId,
      senderName: data.senderName.present
          ? data.senderName.value
          : this.senderName,
      body: data.body.present ? data.body.value : this.body,
      outgoing: data.outgoing.present ? data.outgoing.value : this.outgoing,
      status: data.status.present ? data.status.value : this.status,
      attachmentName: data.attachmentName.present
          ? data.attachmentName.value
          : this.attachmentName,
      attachmentPath: data.attachmentPath.present
          ? data.attachmentPath.value
          : this.attachmentPath,
      attachmentSize: data.attachmentSize.present
          ? data.attachmentSize.value
          : this.attachmentSize,
      sentAt: data.sentAt.present ? data.sentAt.value : this.sentAt,
      replyToId: data.replyToId.present ? data.replyToId.value : this.replyToId,
      replyPreview: data.replyPreview.present
          ? data.replyPreview.value
          : this.replyPreview,
      reaction: data.reaction.present ? data.reaction.value : this.reaction,
      kind: data.kind.present ? data.kind.value : this.kind,
      voiceDurationMs: data.voiceDurationMs.present
          ? data.voiceDurationMs.value
          : this.voiceDurationMs,
      groupId: data.groupId.present ? data.groupId.value : this.groupId,
      editedAt: data.editedAt.present ? data.editedAt.value : this.editedAt,
      isPinned: data.isPinned.present ? data.isPinned.value : this.isPinned,
      pinnedAt: data.pinnedAt.present ? data.pinnedAt.value : this.pinnedAt,
      threadRootId: data.threadRootId.present
          ? data.threadRootId.value
          : this.threadRootId,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
      deletedBy: data.deletedBy.present ? data.deletedBy.value : this.deletedBy,
      waveformJson: data.waveformJson.present
          ? data.waveformJson.value
          : this.waveformJson,
      mediaMime: data.mediaMime.present ? data.mediaMime.value : this.mediaMime,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChatMessageRow(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('senderName: $senderName, ')
          ..write('body: $body, ')
          ..write('outgoing: $outgoing, ')
          ..write('status: $status, ')
          ..write('attachmentName: $attachmentName, ')
          ..write('attachmentPath: $attachmentPath, ')
          ..write('attachmentSize: $attachmentSize, ')
          ..write('sentAt: $sentAt, ')
          ..write('replyToId: $replyToId, ')
          ..write('replyPreview: $replyPreview, ')
          ..write('reaction: $reaction, ')
          ..write('kind: $kind, ')
          ..write('voiceDurationMs: $voiceDurationMs, ')
          ..write('groupId: $groupId, ')
          ..write('editedAt: $editedAt, ')
          ..write('isPinned: $isPinned, ')
          ..write('pinnedAt: $pinnedAt, ')
          ..write('threadRootId: $threadRootId, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('deletedBy: $deletedBy, ')
          ..write('waveformJson: $waveformJson, ')
          ..write('mediaMime: $mediaMime')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    peerId,
    senderName,
    body,
    outgoing,
    status,
    attachmentName,
    attachmentPath,
    attachmentSize,
    sentAt,
    replyToId,
    replyPreview,
    reaction,
    kind,
    voiceDurationMs,
    groupId,
    editedAt,
    isPinned,
    pinnedAt,
    threadRootId,
    deletedAt,
    deletedBy,
    waveformJson,
    mediaMime,
  ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChatMessageRow &&
          other.id == this.id &&
          other.peerId == this.peerId &&
          other.senderName == this.senderName &&
          other.body == this.body &&
          other.outgoing == this.outgoing &&
          other.status == this.status &&
          other.attachmentName == this.attachmentName &&
          other.attachmentPath == this.attachmentPath &&
          other.attachmentSize == this.attachmentSize &&
          other.sentAt == this.sentAt &&
          other.replyToId == this.replyToId &&
          other.replyPreview == this.replyPreview &&
          other.reaction == this.reaction &&
          other.kind == this.kind &&
          other.voiceDurationMs == this.voiceDurationMs &&
          other.groupId == this.groupId &&
          other.editedAt == this.editedAt &&
          other.isPinned == this.isPinned &&
          other.pinnedAt == this.pinnedAt &&
          other.threadRootId == this.threadRootId &&
          other.deletedAt == this.deletedAt &&
          other.deletedBy == this.deletedBy &&
          other.waveformJson == this.waveformJson &&
          other.mediaMime == this.mediaMime);
}

class ChatMessagesCompanion extends UpdateCompanion<ChatMessageRow> {
  final Value<String> id;
  final Value<String> peerId;
  final Value<String> senderName;
  final Value<String> body;
  final Value<bool> outgoing;
  final Value<String> status;
  final Value<String> attachmentName;
  final Value<String> attachmentPath;
  final Value<int> attachmentSize;
  final Value<DateTime> sentAt;
  final Value<String> replyToId;
  final Value<String> replyPreview;
  final Value<String> reaction;
  final Value<String> kind;
  final Value<int> voiceDurationMs;
  final Value<String> groupId;
  final Value<DateTime?> editedAt;
  final Value<bool> isPinned;
  final Value<DateTime?> pinnedAt;
  final Value<String> threadRootId;
  final Value<DateTime?> deletedAt;
  final Value<String> deletedBy;
  final Value<String> waveformJson;
  final Value<String> mediaMime;
  final Value<int> rowid;
  const ChatMessagesCompanion({
    this.id = const Value.absent(),
    this.peerId = const Value.absent(),
    this.senderName = const Value.absent(),
    this.body = const Value.absent(),
    this.outgoing = const Value.absent(),
    this.status = const Value.absent(),
    this.attachmentName = const Value.absent(),
    this.attachmentPath = const Value.absent(),
    this.attachmentSize = const Value.absent(),
    this.sentAt = const Value.absent(),
    this.replyToId = const Value.absent(),
    this.replyPreview = const Value.absent(),
    this.reaction = const Value.absent(),
    this.kind = const Value.absent(),
    this.voiceDurationMs = const Value.absent(),
    this.groupId = const Value.absent(),
    this.editedAt = const Value.absent(),
    this.isPinned = const Value.absent(),
    this.pinnedAt = const Value.absent(),
    this.threadRootId = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.deletedBy = const Value.absent(),
    this.waveformJson = const Value.absent(),
    this.mediaMime = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChatMessagesCompanion.insert({
    required String id,
    this.peerId = const Value.absent(),
    this.senderName = const Value.absent(),
    required String body,
    this.outgoing = const Value.absent(),
    this.status = const Value.absent(),
    this.attachmentName = const Value.absent(),
    this.attachmentPath = const Value.absent(),
    this.attachmentSize = const Value.absent(),
    required DateTime sentAt,
    this.replyToId = const Value.absent(),
    this.replyPreview = const Value.absent(),
    this.reaction = const Value.absent(),
    this.kind = const Value.absent(),
    this.voiceDurationMs = const Value.absent(),
    this.groupId = const Value.absent(),
    this.editedAt = const Value.absent(),
    this.isPinned = const Value.absent(),
    this.pinnedAt = const Value.absent(),
    this.threadRootId = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.deletedBy = const Value.absent(),
    this.waveformJson = const Value.absent(),
    this.mediaMime = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       body = Value(body),
       sentAt = Value(sentAt);
  static Insertable<ChatMessageRow> custom({
    Expression<String>? id,
    Expression<String>? peerId,
    Expression<String>? senderName,
    Expression<String>? body,
    Expression<bool>? outgoing,
    Expression<String>? status,
    Expression<String>? attachmentName,
    Expression<String>? attachmentPath,
    Expression<int>? attachmentSize,
    Expression<DateTime>? sentAt,
    Expression<String>? replyToId,
    Expression<String>? replyPreview,
    Expression<String>? reaction,
    Expression<String>? kind,
    Expression<int>? voiceDurationMs,
    Expression<String>? groupId,
    Expression<DateTime>? editedAt,
    Expression<bool>? isPinned,
    Expression<DateTime>? pinnedAt,
    Expression<String>? threadRootId,
    Expression<DateTime>? deletedAt,
    Expression<String>? deletedBy,
    Expression<String>? waveformJson,
    Expression<String>? mediaMime,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (peerId != null) 'peer_id': peerId,
      if (senderName != null) 'sender_name': senderName,
      if (body != null) 'body': body,
      if (outgoing != null) 'outgoing': outgoing,
      if (status != null) 'status': status,
      if (attachmentName != null) 'attachment_name': attachmentName,
      if (attachmentPath != null) 'attachment_path': attachmentPath,
      if (attachmentSize != null) 'attachment_size': attachmentSize,
      if (sentAt != null) 'sent_at': sentAt,
      if (replyToId != null) 'reply_to_id': replyToId,
      if (replyPreview != null) 'reply_preview': replyPreview,
      if (reaction != null) 'reaction': reaction,
      if (kind != null) 'kind': kind,
      if (voiceDurationMs != null) 'voice_duration_ms': voiceDurationMs,
      if (groupId != null) 'group_id': groupId,
      if (editedAt != null) 'edited_at': editedAt,
      if (isPinned != null) 'is_pinned': isPinned,
      if (pinnedAt != null) 'pinned_at': pinnedAt,
      if (threadRootId != null) 'thread_root_id': threadRootId,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (deletedBy != null) 'deleted_by': deletedBy,
      if (waveformJson != null) 'waveform_json': waveformJson,
      if (mediaMime != null) 'media_mime': mediaMime,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChatMessagesCompanion copyWith({
    Value<String>? id,
    Value<String>? peerId,
    Value<String>? senderName,
    Value<String>? body,
    Value<bool>? outgoing,
    Value<String>? status,
    Value<String>? attachmentName,
    Value<String>? attachmentPath,
    Value<int>? attachmentSize,
    Value<DateTime>? sentAt,
    Value<String>? replyToId,
    Value<String>? replyPreview,
    Value<String>? reaction,
    Value<String>? kind,
    Value<int>? voiceDurationMs,
    Value<String>? groupId,
    Value<DateTime?>? editedAt,
    Value<bool>? isPinned,
    Value<DateTime?>? pinnedAt,
    Value<String>? threadRootId,
    Value<DateTime?>? deletedAt,
    Value<String>? deletedBy,
    Value<String>? waveformJson,
    Value<String>? mediaMime,
    Value<int>? rowid,
  }) {
    return ChatMessagesCompanion(
      id: id ?? this.id,
      peerId: peerId ?? this.peerId,
      senderName: senderName ?? this.senderName,
      body: body ?? this.body,
      outgoing: outgoing ?? this.outgoing,
      status: status ?? this.status,
      attachmentName: attachmentName ?? this.attachmentName,
      attachmentPath: attachmentPath ?? this.attachmentPath,
      attachmentSize: attachmentSize ?? this.attachmentSize,
      sentAt: sentAt ?? this.sentAt,
      replyToId: replyToId ?? this.replyToId,
      replyPreview: replyPreview ?? this.replyPreview,
      reaction: reaction ?? this.reaction,
      kind: kind ?? this.kind,
      voiceDurationMs: voiceDurationMs ?? this.voiceDurationMs,
      groupId: groupId ?? this.groupId,
      editedAt: editedAt ?? this.editedAt,
      isPinned: isPinned ?? this.isPinned,
      pinnedAt: pinnedAt ?? this.pinnedAt,
      threadRootId: threadRootId ?? this.threadRootId,
      deletedAt: deletedAt ?? this.deletedAt,
      deletedBy: deletedBy ?? this.deletedBy,
      waveformJson: waveformJson ?? this.waveformJson,
      mediaMime: mediaMime ?? this.mediaMime,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (peerId.present) {
      map['peer_id'] = Variable<String>(peerId.value);
    }
    if (senderName.present) {
      map['sender_name'] = Variable<String>(senderName.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (outgoing.present) {
      map['outgoing'] = Variable<bool>(outgoing.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (attachmentName.present) {
      map['attachment_name'] = Variable<String>(attachmentName.value);
    }
    if (attachmentPath.present) {
      map['attachment_path'] = Variable<String>(attachmentPath.value);
    }
    if (attachmentSize.present) {
      map['attachment_size'] = Variable<int>(attachmentSize.value);
    }
    if (sentAt.present) {
      map['sent_at'] = Variable<DateTime>(sentAt.value);
    }
    if (replyToId.present) {
      map['reply_to_id'] = Variable<String>(replyToId.value);
    }
    if (replyPreview.present) {
      map['reply_preview'] = Variable<String>(replyPreview.value);
    }
    if (reaction.present) {
      map['reaction'] = Variable<String>(reaction.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (voiceDurationMs.present) {
      map['voice_duration_ms'] = Variable<int>(voiceDurationMs.value);
    }
    if (groupId.present) {
      map['group_id'] = Variable<String>(groupId.value);
    }
    if (editedAt.present) {
      map['edited_at'] = Variable<DateTime>(editedAt.value);
    }
    if (isPinned.present) {
      map['is_pinned'] = Variable<bool>(isPinned.value);
    }
    if (pinnedAt.present) {
      map['pinned_at'] = Variable<DateTime>(pinnedAt.value);
    }
    if (threadRootId.present) {
      map['thread_root_id'] = Variable<String>(threadRootId.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<DateTime>(deletedAt.value);
    }
    if (deletedBy.present) {
      map['deleted_by'] = Variable<String>(deletedBy.value);
    }
    if (waveformJson.present) {
      map['waveform_json'] = Variable<String>(waveformJson.value);
    }
    if (mediaMime.present) {
      map['media_mime'] = Variable<String>(mediaMime.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChatMessagesCompanion(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('senderName: $senderName, ')
          ..write('body: $body, ')
          ..write('outgoing: $outgoing, ')
          ..write('status: $status, ')
          ..write('attachmentName: $attachmentName, ')
          ..write('attachmentPath: $attachmentPath, ')
          ..write('attachmentSize: $attachmentSize, ')
          ..write('sentAt: $sentAt, ')
          ..write('replyToId: $replyToId, ')
          ..write('replyPreview: $replyPreview, ')
          ..write('reaction: $reaction, ')
          ..write('kind: $kind, ')
          ..write('voiceDurationMs: $voiceDurationMs, ')
          ..write('groupId: $groupId, ')
          ..write('editedAt: $editedAt, ')
          ..write('isPinned: $isPinned, ')
          ..write('pinnedAt: $pinnedAt, ')
          ..write('threadRootId: $threadRootId, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('deletedBy: $deletedBy, ')
          ..write('waveformJson: $waveformJson, ')
          ..write('mediaMime: $mediaMime, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ChatThreadPinsTable extends ChatThreadPins
    with TableInfo<$ChatThreadPinsTable, ChatThreadPinRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChatThreadPinsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _threadKeyMeta = const VerificationMeta(
    'threadKey',
  );
  @override
  late final GeneratedColumn<String> threadKey = GeneratedColumn<String>(
    'thread_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _pinnedAtMeta = const VerificationMeta(
    'pinnedAt',
  );
  @override
  late final GeneratedColumn<DateTime> pinnedAt = GeneratedColumn<DateTime>(
    'pinned_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [threadKey, pinnedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'chat_thread_pins';
  @override
  VerificationContext validateIntegrity(
    Insertable<ChatThreadPinRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('thread_key')) {
      context.handle(
        _threadKeyMeta,
        threadKey.isAcceptableOrUnknown(data['thread_key']!, _threadKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_threadKeyMeta);
    }
    if (data.containsKey('pinned_at')) {
      context.handle(
        _pinnedAtMeta,
        pinnedAt.isAcceptableOrUnknown(data['pinned_at']!, _pinnedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_pinnedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {threadKey};
  @override
  ChatThreadPinRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChatThreadPinRow(
      threadKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}thread_key'],
      )!,
      pinnedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}pinned_at'],
      )!,
    );
  }

  @override
  $ChatThreadPinsTable createAlias(String alias) {
    return $ChatThreadPinsTable(attachedDatabase, alias);
  }
}

class ChatThreadPinRow extends DataClass
    implements Insertable<ChatThreadPinRow> {
  final String threadKey;
  final DateTime pinnedAt;
  const ChatThreadPinRow({required this.threadKey, required this.pinnedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['thread_key'] = Variable<String>(threadKey);
    map['pinned_at'] = Variable<DateTime>(pinnedAt);
    return map;
  }

  ChatThreadPinsCompanion toCompanion(bool nullToAbsent) {
    return ChatThreadPinsCompanion(
      threadKey: Value(threadKey),
      pinnedAt: Value(pinnedAt),
    );
  }

  factory ChatThreadPinRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChatThreadPinRow(
      threadKey: serializer.fromJson<String>(json['threadKey']),
      pinnedAt: serializer.fromJson<DateTime>(json['pinnedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'threadKey': serializer.toJson<String>(threadKey),
      'pinnedAt': serializer.toJson<DateTime>(pinnedAt),
    };
  }

  ChatThreadPinRow copyWith({String? threadKey, DateTime? pinnedAt}) =>
      ChatThreadPinRow(
        threadKey: threadKey ?? this.threadKey,
        pinnedAt: pinnedAt ?? this.pinnedAt,
      );
  ChatThreadPinRow copyWithCompanion(ChatThreadPinsCompanion data) {
    return ChatThreadPinRow(
      threadKey: data.threadKey.present ? data.threadKey.value : this.threadKey,
      pinnedAt: data.pinnedAt.present ? data.pinnedAt.value : this.pinnedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChatThreadPinRow(')
          ..write('threadKey: $threadKey, ')
          ..write('pinnedAt: $pinnedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(threadKey, pinnedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChatThreadPinRow &&
          other.threadKey == this.threadKey &&
          other.pinnedAt == this.pinnedAt);
}

class ChatThreadPinsCompanion extends UpdateCompanion<ChatThreadPinRow> {
  final Value<String> threadKey;
  final Value<DateTime> pinnedAt;
  final Value<int> rowid;
  const ChatThreadPinsCompanion({
    this.threadKey = const Value.absent(),
    this.pinnedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChatThreadPinsCompanion.insert({
    required String threadKey,
    required DateTime pinnedAt,
    this.rowid = const Value.absent(),
  }) : threadKey = Value(threadKey),
       pinnedAt = Value(pinnedAt);
  static Insertable<ChatThreadPinRow> custom({
    Expression<String>? threadKey,
    Expression<DateTime>? pinnedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (threadKey != null) 'thread_key': threadKey,
      if (pinnedAt != null) 'pinned_at': pinnedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChatThreadPinsCompanion copyWith({
    Value<String>? threadKey,
    Value<DateTime>? pinnedAt,
    Value<int>? rowid,
  }) {
    return ChatThreadPinsCompanion(
      threadKey: threadKey ?? this.threadKey,
      pinnedAt: pinnedAt ?? this.pinnedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (threadKey.present) {
      map['thread_key'] = Variable<String>(threadKey.value);
    }
    if (pinnedAt.present) {
      map['pinned_at'] = Variable<DateTime>(pinnedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChatThreadPinsCompanion(')
          ..write('threadKey: $threadKey, ')
          ..write('pinnedAt: $pinnedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $TotpEntriesTable extends TotpEntries
    with TableInfo<$TotpEntriesTable, TotpEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TotpEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _issuerMeta = const VerificationMeta('issuer');
  @override
  late final GeneratedColumn<String> issuer = GeneratedColumn<String>(
    'issuer',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _accountMeta = const VerificationMeta(
    'account',
  );
  @override
  late final GeneratedColumn<String> account = GeneratedColumn<String>(
    'account',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _encryptedSecretMeta = const VerificationMeta(
    'encryptedSecret',
  );
  @override
  late final GeneratedColumn<String> encryptedSecret = GeneratedColumn<String>(
    'encrypted_secret',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _algorithmMeta = const VerificationMeta(
    'algorithm',
  );
  @override
  late final GeneratedColumn<String> algorithm = GeneratedColumn<String>(
    'algorithm',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('SHA1'),
  );
  static const VerificationMeta _digitsMeta = const VerificationMeta('digits');
  @override
  late final GeneratedColumn<int> digits = GeneratedColumn<int>(
    'digits',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(6),
  );
  static const VerificationMeta _periodMeta = const VerificationMeta('period');
  @override
  late final GeneratedColumn<int> period = GeneratedColumn<int>(
    'period',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(30),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isDeletedMeta = const VerificationMeta(
    'isDeleted',
  );
  @override
  late final GeneratedColumn<bool> isDeleted = GeneratedColumn<bool>(
    'is_deleted',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_deleted" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    issuer,
    account,
    encryptedSecret,
    algorithm,
    digits,
    period,
    createdAt,
    updatedAt,
    isDeleted,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'totp_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<TotpEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('issuer')) {
      context.handle(
        _issuerMeta,
        issuer.isAcceptableOrUnknown(data['issuer']!, _issuerMeta),
      );
    }
    if (data.containsKey('account')) {
      context.handle(
        _accountMeta,
        account.isAcceptableOrUnknown(data['account']!, _accountMeta),
      );
    }
    if (data.containsKey('encrypted_secret')) {
      context.handle(
        _encryptedSecretMeta,
        encryptedSecret.isAcceptableOrUnknown(
          data['encrypted_secret']!,
          _encryptedSecretMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_encryptedSecretMeta);
    }
    if (data.containsKey('algorithm')) {
      context.handle(
        _algorithmMeta,
        algorithm.isAcceptableOrUnknown(data['algorithm']!, _algorithmMeta),
      );
    }
    if (data.containsKey('digits')) {
      context.handle(
        _digitsMeta,
        digits.isAcceptableOrUnknown(data['digits']!, _digitsMeta),
      );
    }
    if (data.containsKey('period')) {
      context.handle(
        _periodMeta,
        period.isAcceptableOrUnknown(data['period']!, _periodMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('is_deleted')) {
      context.handle(
        _isDeletedMeta,
        isDeleted.isAcceptableOrUnknown(data['is_deleted']!, _isDeletedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  TotpEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TotpEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      issuer: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}issuer'],
      )!,
      account: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}account'],
      )!,
      encryptedSecret: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_secret'],
      )!,
      algorithm: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}algorithm'],
      )!,
      digits: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}digits'],
      )!,
      period: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}period'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      isDeleted: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_deleted'],
      )!,
    );
  }

  @override
  $TotpEntriesTable createAlias(String alias) {
    return $TotpEntriesTable(attachedDatabase, alias);
  }
}

class TotpEntry extends DataClass implements Insertable<TotpEntry> {
  final String id;
  final String issuer;
  final String account;
  final String encryptedSecret;
  final String algorithm;
  final int digits;
  final int period;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;
  const TotpEntry({
    required this.id,
    required this.issuer,
    required this.account,
    required this.encryptedSecret,
    required this.algorithm,
    required this.digits,
    required this.period,
    required this.createdAt,
    required this.updatedAt,
    required this.isDeleted,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['issuer'] = Variable<String>(issuer);
    map['account'] = Variable<String>(account);
    map['encrypted_secret'] = Variable<String>(encryptedSecret);
    map['algorithm'] = Variable<String>(algorithm);
    map['digits'] = Variable<int>(digits);
    map['period'] = Variable<int>(period);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['is_deleted'] = Variable<bool>(isDeleted);
    return map;
  }

  TotpEntriesCompanion toCompanion(bool nullToAbsent) {
    return TotpEntriesCompanion(
      id: Value(id),
      issuer: Value(issuer),
      account: Value(account),
      encryptedSecret: Value(encryptedSecret),
      algorithm: Value(algorithm),
      digits: Value(digits),
      period: Value(period),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
    );
  }

  factory TotpEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TotpEntry(
      id: serializer.fromJson<String>(json['id']),
      issuer: serializer.fromJson<String>(json['issuer']),
      account: serializer.fromJson<String>(json['account']),
      encryptedSecret: serializer.fromJson<String>(json['encryptedSecret']),
      algorithm: serializer.fromJson<String>(json['algorithm']),
      digits: serializer.fromJson<int>(json['digits']),
      period: serializer.fromJson<int>(json['period']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      isDeleted: serializer.fromJson<bool>(json['isDeleted']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'issuer': serializer.toJson<String>(issuer),
      'account': serializer.toJson<String>(account),
      'encryptedSecret': serializer.toJson<String>(encryptedSecret),
      'algorithm': serializer.toJson<String>(algorithm),
      'digits': serializer.toJson<int>(digits),
      'period': serializer.toJson<int>(period),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'isDeleted': serializer.toJson<bool>(isDeleted),
    };
  }

  TotpEntry copyWith({
    String? id,
    String? issuer,
    String? account,
    String? encryptedSecret,
    String? algorithm,
    int? digits,
    int? period,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) => TotpEntry(
    id: id ?? this.id,
    issuer: issuer ?? this.issuer,
    account: account ?? this.account,
    encryptedSecret: encryptedSecret ?? this.encryptedSecret,
    algorithm: algorithm ?? this.algorithm,
    digits: digits ?? this.digits,
    period: period ?? this.period,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    isDeleted: isDeleted ?? this.isDeleted,
  );
  TotpEntry copyWithCompanion(TotpEntriesCompanion data) {
    return TotpEntry(
      id: data.id.present ? data.id.value : this.id,
      issuer: data.issuer.present ? data.issuer.value : this.issuer,
      account: data.account.present ? data.account.value : this.account,
      encryptedSecret: data.encryptedSecret.present
          ? data.encryptedSecret.value
          : this.encryptedSecret,
      algorithm: data.algorithm.present ? data.algorithm.value : this.algorithm,
      digits: data.digits.present ? data.digits.value : this.digits,
      period: data.period.present ? data.period.value : this.period,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      isDeleted: data.isDeleted.present ? data.isDeleted.value : this.isDeleted,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TotpEntry(')
          ..write('id: $id, ')
          ..write('issuer: $issuer, ')
          ..write('account: $account, ')
          ..write('encryptedSecret: $encryptedSecret, ')
          ..write('algorithm: $algorithm, ')
          ..write('digits: $digits, ')
          ..write('period: $period, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    issuer,
    account,
    encryptedSecret,
    algorithm,
    digits,
    period,
    createdAt,
    updatedAt,
    isDeleted,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TotpEntry &&
          other.id == this.id &&
          other.issuer == this.issuer &&
          other.account == this.account &&
          other.encryptedSecret == this.encryptedSecret &&
          other.algorithm == this.algorithm &&
          other.digits == this.digits &&
          other.period == this.period &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.isDeleted == this.isDeleted);
}

class TotpEntriesCompanion extends UpdateCompanion<TotpEntry> {
  final Value<String> id;
  final Value<String> issuer;
  final Value<String> account;
  final Value<String> encryptedSecret;
  final Value<String> algorithm;
  final Value<int> digits;
  final Value<int> period;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<bool> isDeleted;
  final Value<int> rowid;
  const TotpEntriesCompanion({
    this.id = const Value.absent(),
    this.issuer = const Value.absent(),
    this.account = const Value.absent(),
    this.encryptedSecret = const Value.absent(),
    this.algorithm = const Value.absent(),
    this.digits = const Value.absent(),
    this.period = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  TotpEntriesCompanion.insert({
    required String id,
    this.issuer = const Value.absent(),
    this.account = const Value.absent(),
    required String encryptedSecret,
    this.algorithm = const Value.absent(),
    this.digits = const Value.absent(),
    this.period = const Value.absent(),
    required DateTime createdAt,
    required DateTime updatedAt,
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       encryptedSecret = Value(encryptedSecret),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<TotpEntry> custom({
    Expression<String>? id,
    Expression<String>? issuer,
    Expression<String>? account,
    Expression<String>? encryptedSecret,
    Expression<String>? algorithm,
    Expression<int>? digits,
    Expression<int>? period,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<bool>? isDeleted,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (issuer != null) 'issuer': issuer,
      if (account != null) 'account': account,
      if (encryptedSecret != null) 'encrypted_secret': encryptedSecret,
      if (algorithm != null) 'algorithm': algorithm,
      if (digits != null) 'digits': digits,
      if (period != null) 'period': period,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (isDeleted != null) 'is_deleted': isDeleted,
      if (rowid != null) 'rowid': rowid,
    });
  }

  TotpEntriesCompanion copyWith({
    Value<String>? id,
    Value<String>? issuer,
    Value<String>? account,
    Value<String>? encryptedSecret,
    Value<String>? algorithm,
    Value<int>? digits,
    Value<int>? period,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<bool>? isDeleted,
    Value<int>? rowid,
  }) {
    return TotpEntriesCompanion(
      id: id ?? this.id,
      issuer: issuer ?? this.issuer,
      account: account ?? this.account,
      encryptedSecret: encryptedSecret ?? this.encryptedSecret,
      algorithm: algorithm ?? this.algorithm,
      digits: digits ?? this.digits,
      period: period ?? this.period,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (issuer.present) {
      map['issuer'] = Variable<String>(issuer.value);
    }
    if (account.present) {
      map['account'] = Variable<String>(account.value);
    }
    if (encryptedSecret.present) {
      map['encrypted_secret'] = Variable<String>(encryptedSecret.value);
    }
    if (algorithm.present) {
      map['algorithm'] = Variable<String>(algorithm.value);
    }
    if (digits.present) {
      map['digits'] = Variable<int>(digits.value);
    }
    if (period.present) {
      map['period'] = Variable<int>(period.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (isDeleted.present) {
      map['is_deleted'] = Variable<bool>(isDeleted.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('TotpEntriesCompanion(')
          ..write('id: $id, ')
          ..write('issuer: $issuer, ')
          ..write('account: $account, ')
          ..write('encryptedSecret: $encryptedSecret, ')
          ..write('algorithm: $algorithm, ')
          ..write('digits: $digits, ')
          ..write('period: $period, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PasskeyEntriesTable extends PasskeyEntries
    with TableInfo<$PasskeyEntriesTable, PasskeyEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PasskeyEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _rpIdMeta = const VerificationMeta('rpId');
  @override
  late final GeneratedColumn<String> rpId = GeneratedColumn<String>(
    'rp_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _rpNameMeta = const VerificationMeta('rpName');
  @override
  late final GeneratedColumn<String> rpName = GeneratedColumn<String>(
    'rp_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _usernameMeta = const VerificationMeta(
    'username',
  );
  @override
  late final GeneratedColumn<String> username = GeneratedColumn<String>(
    'username',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _userIdMeta = const VerificationMeta('userId');
  @override
  late final GeneratedColumn<String> userId = GeneratedColumn<String>(
    'user_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _credentialIdMeta = const VerificationMeta(
    'credentialId',
  );
  @override
  late final GeneratedColumn<String> credentialId = GeneratedColumn<String>(
    'credential_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _publicKeyMeta = const VerificationMeta(
    'publicKey',
  );
  @override
  late final GeneratedColumn<String> publicKey = GeneratedColumn<String>(
    'public_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _encryptedPrivateKeyMeta =
      const VerificationMeta('encryptedPrivateKey');
  @override
  late final GeneratedColumn<String> encryptedPrivateKey =
      GeneratedColumn<String>(
        'encrypted_private_key',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: true,
      );
  static const VerificationMeta _algorithmMeta = const VerificationMeta(
    'algorithm',
  );
  @override
  late final GeneratedColumn<String> algorithm = GeneratedColumn<String>(
    'algorithm',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('ES256'),
  );
  static const VerificationMeta _signCountMeta = const VerificationMeta(
    'signCount',
  );
  @override
  late final GeneratedColumn<int> signCount = GeneratedColumn<int>(
    'sign_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isDeletedMeta = const VerificationMeta(
    'isDeleted',
  );
  @override
  late final GeneratedColumn<bool> isDeleted = GeneratedColumn<bool>(
    'is_deleted',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_deleted" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    rpId,
    rpName,
    username,
    userId,
    credentialId,
    publicKey,
    encryptedPrivateKey,
    algorithm,
    signCount,
    createdAt,
    updatedAt,
    isDeleted,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'passkey_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<PasskeyEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('rp_id')) {
      context.handle(
        _rpIdMeta,
        rpId.isAcceptableOrUnknown(data['rp_id']!, _rpIdMeta),
      );
    } else if (isInserting) {
      context.missing(_rpIdMeta);
    }
    if (data.containsKey('rp_name')) {
      context.handle(
        _rpNameMeta,
        rpName.isAcceptableOrUnknown(data['rp_name']!, _rpNameMeta),
      );
    }
    if (data.containsKey('username')) {
      context.handle(
        _usernameMeta,
        username.isAcceptableOrUnknown(data['username']!, _usernameMeta),
      );
    }
    if (data.containsKey('user_id')) {
      context.handle(
        _userIdMeta,
        userId.isAcceptableOrUnknown(data['user_id']!, _userIdMeta),
      );
    }
    if (data.containsKey('credential_id')) {
      context.handle(
        _credentialIdMeta,
        credentialId.isAcceptableOrUnknown(
          data['credential_id']!,
          _credentialIdMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_credentialIdMeta);
    }
    if (data.containsKey('public_key')) {
      context.handle(
        _publicKeyMeta,
        publicKey.isAcceptableOrUnknown(data['public_key']!, _publicKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_publicKeyMeta);
    }
    if (data.containsKey('encrypted_private_key')) {
      context.handle(
        _encryptedPrivateKeyMeta,
        encryptedPrivateKey.isAcceptableOrUnknown(
          data['encrypted_private_key']!,
          _encryptedPrivateKeyMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_encryptedPrivateKeyMeta);
    }
    if (data.containsKey('algorithm')) {
      context.handle(
        _algorithmMeta,
        algorithm.isAcceptableOrUnknown(data['algorithm']!, _algorithmMeta),
      );
    }
    if (data.containsKey('sign_count')) {
      context.handle(
        _signCountMeta,
        signCount.isAcceptableOrUnknown(data['sign_count']!, _signCountMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('is_deleted')) {
      context.handle(
        _isDeletedMeta,
        isDeleted.isAcceptableOrUnknown(data['is_deleted']!, _isDeletedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  PasskeyEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PasskeyEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      rpId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}rp_id'],
      )!,
      rpName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}rp_name'],
      )!,
      username: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}username'],
      )!,
      userId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}user_id'],
      )!,
      credentialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}credential_id'],
      )!,
      publicKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}public_key'],
      )!,
      encryptedPrivateKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_private_key'],
      )!,
      algorithm: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}algorithm'],
      )!,
      signCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sign_count'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      isDeleted: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_deleted'],
      )!,
    );
  }

  @override
  $PasskeyEntriesTable createAlias(String alias) {
    return $PasskeyEntriesTable(attachedDatabase, alias);
  }
}

class PasskeyEntry extends DataClass implements Insertable<PasskeyEntry> {
  final String id;
  final String rpId;
  final String rpName;
  final String username;
  final String userId;
  final String credentialId;
  final String publicKey;
  final String encryptedPrivateKey;
  final String algorithm;
  final int signCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;
  const PasskeyEntry({
    required this.id,
    required this.rpId,
    required this.rpName,
    required this.username,
    required this.userId,
    required this.credentialId,
    required this.publicKey,
    required this.encryptedPrivateKey,
    required this.algorithm,
    required this.signCount,
    required this.createdAt,
    required this.updatedAt,
    required this.isDeleted,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['rp_id'] = Variable<String>(rpId);
    map['rp_name'] = Variable<String>(rpName);
    map['username'] = Variable<String>(username);
    map['user_id'] = Variable<String>(userId);
    map['credential_id'] = Variable<String>(credentialId);
    map['public_key'] = Variable<String>(publicKey);
    map['encrypted_private_key'] = Variable<String>(encryptedPrivateKey);
    map['algorithm'] = Variable<String>(algorithm);
    map['sign_count'] = Variable<int>(signCount);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['is_deleted'] = Variable<bool>(isDeleted);
    return map;
  }

  PasskeyEntriesCompanion toCompanion(bool nullToAbsent) {
    return PasskeyEntriesCompanion(
      id: Value(id),
      rpId: Value(rpId),
      rpName: Value(rpName),
      username: Value(username),
      userId: Value(userId),
      credentialId: Value(credentialId),
      publicKey: Value(publicKey),
      encryptedPrivateKey: Value(encryptedPrivateKey),
      algorithm: Value(algorithm),
      signCount: Value(signCount),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
    );
  }

  factory PasskeyEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PasskeyEntry(
      id: serializer.fromJson<String>(json['id']),
      rpId: serializer.fromJson<String>(json['rpId']),
      rpName: serializer.fromJson<String>(json['rpName']),
      username: serializer.fromJson<String>(json['username']),
      userId: serializer.fromJson<String>(json['userId']),
      credentialId: serializer.fromJson<String>(json['credentialId']),
      publicKey: serializer.fromJson<String>(json['publicKey']),
      encryptedPrivateKey: serializer.fromJson<String>(
        json['encryptedPrivateKey'],
      ),
      algorithm: serializer.fromJson<String>(json['algorithm']),
      signCount: serializer.fromJson<int>(json['signCount']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      isDeleted: serializer.fromJson<bool>(json['isDeleted']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'rpId': serializer.toJson<String>(rpId),
      'rpName': serializer.toJson<String>(rpName),
      'username': serializer.toJson<String>(username),
      'userId': serializer.toJson<String>(userId),
      'credentialId': serializer.toJson<String>(credentialId),
      'publicKey': serializer.toJson<String>(publicKey),
      'encryptedPrivateKey': serializer.toJson<String>(encryptedPrivateKey),
      'algorithm': serializer.toJson<String>(algorithm),
      'signCount': serializer.toJson<int>(signCount),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'isDeleted': serializer.toJson<bool>(isDeleted),
    };
  }

  PasskeyEntry copyWith({
    String? id,
    String? rpId,
    String? rpName,
    String? username,
    String? userId,
    String? credentialId,
    String? publicKey,
    String? encryptedPrivateKey,
    String? algorithm,
    int? signCount,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) => PasskeyEntry(
    id: id ?? this.id,
    rpId: rpId ?? this.rpId,
    rpName: rpName ?? this.rpName,
    username: username ?? this.username,
    userId: userId ?? this.userId,
    credentialId: credentialId ?? this.credentialId,
    publicKey: publicKey ?? this.publicKey,
    encryptedPrivateKey: encryptedPrivateKey ?? this.encryptedPrivateKey,
    algorithm: algorithm ?? this.algorithm,
    signCount: signCount ?? this.signCount,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    isDeleted: isDeleted ?? this.isDeleted,
  );
  PasskeyEntry copyWithCompanion(PasskeyEntriesCompanion data) {
    return PasskeyEntry(
      id: data.id.present ? data.id.value : this.id,
      rpId: data.rpId.present ? data.rpId.value : this.rpId,
      rpName: data.rpName.present ? data.rpName.value : this.rpName,
      username: data.username.present ? data.username.value : this.username,
      userId: data.userId.present ? data.userId.value : this.userId,
      credentialId: data.credentialId.present
          ? data.credentialId.value
          : this.credentialId,
      publicKey: data.publicKey.present ? data.publicKey.value : this.publicKey,
      encryptedPrivateKey: data.encryptedPrivateKey.present
          ? data.encryptedPrivateKey.value
          : this.encryptedPrivateKey,
      algorithm: data.algorithm.present ? data.algorithm.value : this.algorithm,
      signCount: data.signCount.present ? data.signCount.value : this.signCount,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      isDeleted: data.isDeleted.present ? data.isDeleted.value : this.isDeleted,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PasskeyEntry(')
          ..write('id: $id, ')
          ..write('rpId: $rpId, ')
          ..write('rpName: $rpName, ')
          ..write('username: $username, ')
          ..write('userId: $userId, ')
          ..write('credentialId: $credentialId, ')
          ..write('publicKey: $publicKey, ')
          ..write('encryptedPrivateKey: $encryptedPrivateKey, ')
          ..write('algorithm: $algorithm, ')
          ..write('signCount: $signCount, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    rpId,
    rpName,
    username,
    userId,
    credentialId,
    publicKey,
    encryptedPrivateKey,
    algorithm,
    signCount,
    createdAt,
    updatedAt,
    isDeleted,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PasskeyEntry &&
          other.id == this.id &&
          other.rpId == this.rpId &&
          other.rpName == this.rpName &&
          other.username == this.username &&
          other.userId == this.userId &&
          other.credentialId == this.credentialId &&
          other.publicKey == this.publicKey &&
          other.encryptedPrivateKey == this.encryptedPrivateKey &&
          other.algorithm == this.algorithm &&
          other.signCount == this.signCount &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.isDeleted == this.isDeleted);
}

class PasskeyEntriesCompanion extends UpdateCompanion<PasskeyEntry> {
  final Value<String> id;
  final Value<String> rpId;
  final Value<String> rpName;
  final Value<String> username;
  final Value<String> userId;
  final Value<String> credentialId;
  final Value<String> publicKey;
  final Value<String> encryptedPrivateKey;
  final Value<String> algorithm;
  final Value<int> signCount;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<bool> isDeleted;
  final Value<int> rowid;
  const PasskeyEntriesCompanion({
    this.id = const Value.absent(),
    this.rpId = const Value.absent(),
    this.rpName = const Value.absent(),
    this.username = const Value.absent(),
    this.userId = const Value.absent(),
    this.credentialId = const Value.absent(),
    this.publicKey = const Value.absent(),
    this.encryptedPrivateKey = const Value.absent(),
    this.algorithm = const Value.absent(),
    this.signCount = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PasskeyEntriesCompanion.insert({
    required String id,
    required String rpId,
    this.rpName = const Value.absent(),
    this.username = const Value.absent(),
    this.userId = const Value.absent(),
    required String credentialId,
    required String publicKey,
    required String encryptedPrivateKey,
    this.algorithm = const Value.absent(),
    this.signCount = const Value.absent(),
    required DateTime createdAt,
    required DateTime updatedAt,
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       rpId = Value(rpId),
       credentialId = Value(credentialId),
       publicKey = Value(publicKey),
       encryptedPrivateKey = Value(encryptedPrivateKey),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<PasskeyEntry> custom({
    Expression<String>? id,
    Expression<String>? rpId,
    Expression<String>? rpName,
    Expression<String>? username,
    Expression<String>? userId,
    Expression<String>? credentialId,
    Expression<String>? publicKey,
    Expression<String>? encryptedPrivateKey,
    Expression<String>? algorithm,
    Expression<int>? signCount,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<bool>? isDeleted,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (rpId != null) 'rp_id': rpId,
      if (rpName != null) 'rp_name': rpName,
      if (username != null) 'username': username,
      if (userId != null) 'user_id': userId,
      if (credentialId != null) 'credential_id': credentialId,
      if (publicKey != null) 'public_key': publicKey,
      if (encryptedPrivateKey != null)
        'encrypted_private_key': encryptedPrivateKey,
      if (algorithm != null) 'algorithm': algorithm,
      if (signCount != null) 'sign_count': signCount,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (isDeleted != null) 'is_deleted': isDeleted,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PasskeyEntriesCompanion copyWith({
    Value<String>? id,
    Value<String>? rpId,
    Value<String>? rpName,
    Value<String>? username,
    Value<String>? userId,
    Value<String>? credentialId,
    Value<String>? publicKey,
    Value<String>? encryptedPrivateKey,
    Value<String>? algorithm,
    Value<int>? signCount,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<bool>? isDeleted,
    Value<int>? rowid,
  }) {
    return PasskeyEntriesCompanion(
      id: id ?? this.id,
      rpId: rpId ?? this.rpId,
      rpName: rpName ?? this.rpName,
      username: username ?? this.username,
      userId: userId ?? this.userId,
      credentialId: credentialId ?? this.credentialId,
      publicKey: publicKey ?? this.publicKey,
      encryptedPrivateKey: encryptedPrivateKey ?? this.encryptedPrivateKey,
      algorithm: algorithm ?? this.algorithm,
      signCount: signCount ?? this.signCount,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (rpId.present) {
      map['rp_id'] = Variable<String>(rpId.value);
    }
    if (rpName.present) {
      map['rp_name'] = Variable<String>(rpName.value);
    }
    if (username.present) {
      map['username'] = Variable<String>(username.value);
    }
    if (userId.present) {
      map['user_id'] = Variable<String>(userId.value);
    }
    if (credentialId.present) {
      map['credential_id'] = Variable<String>(credentialId.value);
    }
    if (publicKey.present) {
      map['public_key'] = Variable<String>(publicKey.value);
    }
    if (encryptedPrivateKey.present) {
      map['encrypted_private_key'] = Variable<String>(
        encryptedPrivateKey.value,
      );
    }
    if (algorithm.present) {
      map['algorithm'] = Variable<String>(algorithm.value);
    }
    if (signCount.present) {
      map['sign_count'] = Variable<int>(signCount.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (isDeleted.present) {
      map['is_deleted'] = Variable<bool>(isDeleted.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PasskeyEntriesCompanion(')
          ..write('id: $id, ')
          ..write('rpId: $rpId, ')
          ..write('rpName: $rpName, ')
          ..write('username: $username, ')
          ..write('userId: $userId, ')
          ..write('credentialId: $credentialId, ')
          ..write('publicKey: $publicKey, ')
          ..write('encryptedPrivateKey: $encryptedPrivateKey, ')
          ..write('algorithm: $algorithm, ')
          ..write('signCount: $signCount, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $VaultNotesTable extends VaultNotes
    with TableInfo<$VaultNotesTable, VaultNote> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $VaultNotesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _encryptedContentMeta = const VerificationMeta(
    'encryptedContent',
  );
  @override
  late final GeneratedColumn<String> encryptedContent = GeneratedColumn<String>(
    'encrypted_content',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isFavoriteMeta = const VerificationMeta(
    'isFavorite',
  );
  @override
  late final GeneratedColumn<bool> isFavorite = GeneratedColumn<bool>(
    'is_favorite',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_favorite" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isDeletedMeta = const VerificationMeta(
    'isDeleted',
  );
  @override
  late final GeneratedColumn<bool> isDeleted = GeneratedColumn<bool>(
    'is_deleted',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_deleted" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    encryptedContent,
    isFavorite,
    createdAt,
    updatedAt,
    isDeleted,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'vault_notes';
  @override
  VerificationContext validateIntegrity(
    Insertable<VaultNote> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('encrypted_content')) {
      context.handle(
        _encryptedContentMeta,
        encryptedContent.isAcceptableOrUnknown(
          data['encrypted_content']!,
          _encryptedContentMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_encryptedContentMeta);
    }
    if (data.containsKey('is_favorite')) {
      context.handle(
        _isFavoriteMeta,
        isFavorite.isAcceptableOrUnknown(data['is_favorite']!, _isFavoriteMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('is_deleted')) {
      context.handle(
        _isDeletedMeta,
        isDeleted.isAcceptableOrUnknown(data['is_deleted']!, _isDeletedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  VaultNote map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return VaultNote(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      encryptedContent: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_content'],
      )!,
      isFavorite: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_favorite'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      isDeleted: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_deleted'],
      )!,
    );
  }

  @override
  $VaultNotesTable createAlias(String alias) {
    return $VaultNotesTable(attachedDatabase, alias);
  }
}

class VaultNote extends DataClass implements Insertable<VaultNote> {
  final String id;
  final String title;
  final String encryptedContent;
  final bool isFavorite;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;
  const VaultNote({
    required this.id,
    required this.title,
    required this.encryptedContent,
    required this.isFavorite,
    required this.createdAt,
    required this.updatedAt,
    required this.isDeleted,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['encrypted_content'] = Variable<String>(encryptedContent);
    map['is_favorite'] = Variable<bool>(isFavorite);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['is_deleted'] = Variable<bool>(isDeleted);
    return map;
  }

  VaultNotesCompanion toCompanion(bool nullToAbsent) {
    return VaultNotesCompanion(
      id: Value(id),
      title: Value(title),
      encryptedContent: Value(encryptedContent),
      isFavorite: Value(isFavorite),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
    );
  }

  factory VaultNote.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return VaultNote(
      id: serializer.fromJson<String>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      encryptedContent: serializer.fromJson<String>(json['encryptedContent']),
      isFavorite: serializer.fromJson<bool>(json['isFavorite']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      isDeleted: serializer.fromJson<bool>(json['isDeleted']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'title': serializer.toJson<String>(title),
      'encryptedContent': serializer.toJson<String>(encryptedContent),
      'isFavorite': serializer.toJson<bool>(isFavorite),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'isDeleted': serializer.toJson<bool>(isDeleted),
    };
  }

  VaultNote copyWith({
    String? id,
    String? title,
    String? encryptedContent,
    bool? isFavorite,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) => VaultNote(
    id: id ?? this.id,
    title: title ?? this.title,
    encryptedContent: encryptedContent ?? this.encryptedContent,
    isFavorite: isFavorite ?? this.isFavorite,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    isDeleted: isDeleted ?? this.isDeleted,
  );
  VaultNote copyWithCompanion(VaultNotesCompanion data) {
    return VaultNote(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      encryptedContent: data.encryptedContent.present
          ? data.encryptedContent.value
          : this.encryptedContent,
      isFavorite: data.isFavorite.present
          ? data.isFavorite.value
          : this.isFavorite,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      isDeleted: data.isDeleted.present ? data.isDeleted.value : this.isDeleted,
    );
  }

  @override
  String toString() {
    return (StringBuffer('VaultNote(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('encryptedContent: $encryptedContent, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    encryptedContent,
    isFavorite,
    createdAt,
    updatedAt,
    isDeleted,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VaultNote &&
          other.id == this.id &&
          other.title == this.title &&
          other.encryptedContent == this.encryptedContent &&
          other.isFavorite == this.isFavorite &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.isDeleted == this.isDeleted);
}

class VaultNotesCompanion extends UpdateCompanion<VaultNote> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> encryptedContent;
  final Value<bool> isFavorite;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<bool> isDeleted;
  final Value<int> rowid;
  const VaultNotesCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.encryptedContent = const Value.absent(),
    this.isFavorite = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  VaultNotesCompanion.insert({
    required String id,
    this.title = const Value.absent(),
    required String encryptedContent,
    this.isFavorite = const Value.absent(),
    required DateTime createdAt,
    required DateTime updatedAt,
    this.isDeleted = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       encryptedContent = Value(encryptedContent),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<VaultNote> custom({
    Expression<String>? id,
    Expression<String>? title,
    Expression<String>? encryptedContent,
    Expression<bool>? isFavorite,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<bool>? isDeleted,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (encryptedContent != null) 'encrypted_content': encryptedContent,
      if (isFavorite != null) 'is_favorite': isFavorite,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (isDeleted != null) 'is_deleted': isDeleted,
      if (rowid != null) 'rowid': rowid,
    });
  }

  VaultNotesCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? encryptedContent,
    Value<bool>? isFavorite,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<bool>? isDeleted,
    Value<int>? rowid,
  }) {
    return VaultNotesCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      encryptedContent: encryptedContent ?? this.encryptedContent,
      isFavorite: isFavorite ?? this.isFavorite,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (encryptedContent.present) {
      map['encrypted_content'] = Variable<String>(encryptedContent.value);
    }
    if (isFavorite.present) {
      map['is_favorite'] = Variable<bool>(isFavorite.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (isDeleted.present) {
      map['is_deleted'] = Variable<bool>(isDeleted.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('VaultNotesCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('encryptedContent: $encryptedContent, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('isDeleted: $isDeleted, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $VaultNoteAttachmentsTable extends VaultNoteAttachments
    with TableInfo<$VaultNoteAttachmentsTable, VaultNoteAttachment> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $VaultNoteAttachmentsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _noteIdMeta = const VerificationMeta('noteId');
  @override
  late final GeneratedColumn<String> noteId = GeneratedColumn<String>(
    'note_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mimeTypeMeta = const VerificationMeta(
    'mimeType',
  );
  @override
  late final GeneratedColumn<String> mimeType = GeneratedColumn<String>(
    'mime_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('application/octet-stream'),
  );
  static const VerificationMeta _sizeMeta = const VerificationMeta('size');
  @override
  late final GeneratedColumn<int> size = GeneratedColumn<int>(
    'size',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _encryptedDataMeta = const VerificationMeta(
    'encryptedData',
  );
  @override
  late final GeneratedColumn<String> encryptedData = GeneratedColumn<String>(
    'encrypted_data',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    noteId,
    name,
    mimeType,
    size,
    encryptedData,
    createdAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'vault_note_attachments';
  @override
  VerificationContext validateIntegrity(
    Insertable<VaultNoteAttachment> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('note_id')) {
      context.handle(
        _noteIdMeta,
        noteId.isAcceptableOrUnknown(data['note_id']!, _noteIdMeta),
      );
    } else if (isInserting) {
      context.missing(_noteIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('mime_type')) {
      context.handle(
        _mimeTypeMeta,
        mimeType.isAcceptableOrUnknown(data['mime_type']!, _mimeTypeMeta),
      );
    }
    if (data.containsKey('size')) {
      context.handle(
        _sizeMeta,
        size.isAcceptableOrUnknown(data['size']!, _sizeMeta),
      );
    }
    if (data.containsKey('encrypted_data')) {
      context.handle(
        _encryptedDataMeta,
        encryptedData.isAcceptableOrUnknown(
          data['encrypted_data']!,
          _encryptedDataMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_encryptedDataMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  VaultNoteAttachment map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return VaultNoteAttachment(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      noteId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}note_id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      mimeType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mime_type'],
      )!,
      size: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}size'],
      )!,
      encryptedData: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}encrypted_data'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $VaultNoteAttachmentsTable createAlias(String alias) {
    return $VaultNoteAttachmentsTable(attachedDatabase, alias);
  }
}

class VaultNoteAttachment extends DataClass
    implements Insertable<VaultNoteAttachment> {
  final String id;
  final String noteId;
  final String name;
  final String mimeType;
  final int size;
  final String encryptedData;
  final DateTime createdAt;
  const VaultNoteAttachment({
    required this.id,
    required this.noteId,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.encryptedData,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['note_id'] = Variable<String>(noteId);
    map['name'] = Variable<String>(name);
    map['mime_type'] = Variable<String>(mimeType);
    map['size'] = Variable<int>(size);
    map['encrypted_data'] = Variable<String>(encryptedData);
    map['created_at'] = Variable<DateTime>(createdAt);
    return map;
  }

  VaultNoteAttachmentsCompanion toCompanion(bool nullToAbsent) {
    return VaultNoteAttachmentsCompanion(
      id: Value(id),
      noteId: Value(noteId),
      name: Value(name),
      mimeType: Value(mimeType),
      size: Value(size),
      encryptedData: Value(encryptedData),
      createdAt: Value(createdAt),
    );
  }

  factory VaultNoteAttachment.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return VaultNoteAttachment(
      id: serializer.fromJson<String>(json['id']),
      noteId: serializer.fromJson<String>(json['noteId']),
      name: serializer.fromJson<String>(json['name']),
      mimeType: serializer.fromJson<String>(json['mimeType']),
      size: serializer.fromJson<int>(json['size']),
      encryptedData: serializer.fromJson<String>(json['encryptedData']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'noteId': serializer.toJson<String>(noteId),
      'name': serializer.toJson<String>(name),
      'mimeType': serializer.toJson<String>(mimeType),
      'size': serializer.toJson<int>(size),
      'encryptedData': serializer.toJson<String>(encryptedData),
      'createdAt': serializer.toJson<DateTime>(createdAt),
    };
  }

  VaultNoteAttachment copyWith({
    String? id,
    String? noteId,
    String? name,
    String? mimeType,
    int? size,
    String? encryptedData,
    DateTime? createdAt,
  }) => VaultNoteAttachment(
    id: id ?? this.id,
    noteId: noteId ?? this.noteId,
    name: name ?? this.name,
    mimeType: mimeType ?? this.mimeType,
    size: size ?? this.size,
    encryptedData: encryptedData ?? this.encryptedData,
    createdAt: createdAt ?? this.createdAt,
  );
  VaultNoteAttachment copyWithCompanion(VaultNoteAttachmentsCompanion data) {
    return VaultNoteAttachment(
      id: data.id.present ? data.id.value : this.id,
      noteId: data.noteId.present ? data.noteId.value : this.noteId,
      name: data.name.present ? data.name.value : this.name,
      mimeType: data.mimeType.present ? data.mimeType.value : this.mimeType,
      size: data.size.present ? data.size.value : this.size,
      encryptedData: data.encryptedData.present
          ? data.encryptedData.value
          : this.encryptedData,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('VaultNoteAttachment(')
          ..write('id: $id, ')
          ..write('noteId: $noteId, ')
          ..write('name: $name, ')
          ..write('mimeType: $mimeType, ')
          ..write('size: $size, ')
          ..write('encryptedData: $encryptedData, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, noteId, name, mimeType, size, encryptedData, createdAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VaultNoteAttachment &&
          other.id == this.id &&
          other.noteId == this.noteId &&
          other.name == this.name &&
          other.mimeType == this.mimeType &&
          other.size == this.size &&
          other.encryptedData == this.encryptedData &&
          other.createdAt == this.createdAt);
}

class VaultNoteAttachmentsCompanion
    extends UpdateCompanion<VaultNoteAttachment> {
  final Value<String> id;
  final Value<String> noteId;
  final Value<String> name;
  final Value<String> mimeType;
  final Value<int> size;
  final Value<String> encryptedData;
  final Value<DateTime> createdAt;
  final Value<int> rowid;
  const VaultNoteAttachmentsCompanion({
    this.id = const Value.absent(),
    this.noteId = const Value.absent(),
    this.name = const Value.absent(),
    this.mimeType = const Value.absent(),
    this.size = const Value.absent(),
    this.encryptedData = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  VaultNoteAttachmentsCompanion.insert({
    required String id,
    required String noteId,
    required String name,
    this.mimeType = const Value.absent(),
    this.size = const Value.absent(),
    required String encryptedData,
    required DateTime createdAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       noteId = Value(noteId),
       name = Value(name),
       encryptedData = Value(encryptedData),
       createdAt = Value(createdAt);
  static Insertable<VaultNoteAttachment> custom({
    Expression<String>? id,
    Expression<String>? noteId,
    Expression<String>? name,
    Expression<String>? mimeType,
    Expression<int>? size,
    Expression<String>? encryptedData,
    Expression<DateTime>? createdAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (noteId != null) 'note_id': noteId,
      if (name != null) 'name': name,
      if (mimeType != null) 'mime_type': mimeType,
      if (size != null) 'size': size,
      if (encryptedData != null) 'encrypted_data': encryptedData,
      if (createdAt != null) 'created_at': createdAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  VaultNoteAttachmentsCompanion copyWith({
    Value<String>? id,
    Value<String>? noteId,
    Value<String>? name,
    Value<String>? mimeType,
    Value<int>? size,
    Value<String>? encryptedData,
    Value<DateTime>? createdAt,
    Value<int>? rowid,
  }) {
    return VaultNoteAttachmentsCompanion(
      id: id ?? this.id,
      noteId: noteId ?? this.noteId,
      name: name ?? this.name,
      mimeType: mimeType ?? this.mimeType,
      size: size ?? this.size,
      encryptedData: encryptedData ?? this.encryptedData,
      createdAt: createdAt ?? this.createdAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (noteId.present) {
      map['note_id'] = Variable<String>(noteId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (mimeType.present) {
      map['mime_type'] = Variable<String>(mimeType.value);
    }
    if (size.present) {
      map['size'] = Variable<int>(size.value);
    }
    if (encryptedData.present) {
      map['encrypted_data'] = Variable<String>(encryptedData.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('VaultNoteAttachmentsCompanion(')
          ..write('id: $id, ')
          ..write('noteId: $noteId, ')
          ..write('name: $name, ')
          ..write('mimeType: $mimeType, ')
          ..write('size: $size, ')
          ..write('encryptedData: $encryptedData, ')
          ..write('createdAt: $createdAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $RemoteQueueEntriesTable extends RemoteQueueEntries
    with TableInfo<$RemoteQueueEntriesTable, RemoteQueueEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $RemoteQueueEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _peerIdMeta = const VerificationMeta('peerId');
  @override
  late final GeneratedColumn<String> peerId = GeneratedColumn<String>(
    'peer_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _typeMeta = const VerificationMeta('type');
  @override
  late final GeneratedColumn<String> type = GeneratedColumn<String>(
    'type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _payloadJsonMeta = const VerificationMeta(
    'payloadJson',
  );
  @override
  late final GeneratedColumn<String> payloadJson = GeneratedColumn<String>(
    'payload_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('{}'),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('pending'),
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    peerId,
    type,
    payloadJson,
    createdAt,
    status,
    error,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'remote_queue_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<RemoteQueueEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('peer_id')) {
      context.handle(
        _peerIdMeta,
        peerId.isAcceptableOrUnknown(data['peer_id']!, _peerIdMeta),
      );
    }
    if (data.containsKey('type')) {
      context.handle(
        _typeMeta,
        type.isAcceptableOrUnknown(data['type']!, _typeMeta),
      );
    } else if (isInserting) {
      context.missing(_typeMeta);
    }
    if (data.containsKey('payload_json')) {
      context.handle(
        _payloadJsonMeta,
        payloadJson.isAcceptableOrUnknown(
          data['payload_json']!,
          _payloadJsonMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  RemoteQueueEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return RemoteQueueEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      peerId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}peer_id'],
      )!,
      type: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}type'],
      )!,
      payloadJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}payload_json'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      )!,
    );
  }

  @override
  $RemoteQueueEntriesTable createAlias(String alias) {
    return $RemoteQueueEntriesTable(attachedDatabase, alias);
  }
}

class RemoteQueueEntry extends DataClass
    implements Insertable<RemoteQueueEntry> {
  final int id;
  final String peerId;
  final String type;
  final String payloadJson;
  final DateTime createdAt;
  final String status;
  final String error;
  const RemoteQueueEntry({
    required this.id,
    required this.peerId,
    required this.type,
    required this.payloadJson,
    required this.createdAt,
    required this.status,
    required this.error,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['peer_id'] = Variable<String>(peerId);
    map['type'] = Variable<String>(type);
    map['payload_json'] = Variable<String>(payloadJson);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['status'] = Variable<String>(status);
    map['error'] = Variable<String>(error);
    return map;
  }

  RemoteQueueEntriesCompanion toCompanion(bool nullToAbsent) {
    return RemoteQueueEntriesCompanion(
      id: Value(id),
      peerId: Value(peerId),
      type: Value(type),
      payloadJson: Value(payloadJson),
      createdAt: Value(createdAt),
      status: Value(status),
      error: Value(error),
    );
  }

  factory RemoteQueueEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return RemoteQueueEntry(
      id: serializer.fromJson<int>(json['id']),
      peerId: serializer.fromJson<String>(json['peerId']),
      type: serializer.fromJson<String>(json['type']),
      payloadJson: serializer.fromJson<String>(json['payloadJson']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      status: serializer.fromJson<String>(json['status']),
      error: serializer.fromJson<String>(json['error']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'peerId': serializer.toJson<String>(peerId),
      'type': serializer.toJson<String>(type),
      'payloadJson': serializer.toJson<String>(payloadJson),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'status': serializer.toJson<String>(status),
      'error': serializer.toJson<String>(error),
    };
  }

  RemoteQueueEntry copyWith({
    int? id,
    String? peerId,
    String? type,
    String? payloadJson,
    DateTime? createdAt,
    String? status,
    String? error,
  }) => RemoteQueueEntry(
    id: id ?? this.id,
    peerId: peerId ?? this.peerId,
    type: type ?? this.type,
    payloadJson: payloadJson ?? this.payloadJson,
    createdAt: createdAt ?? this.createdAt,
    status: status ?? this.status,
    error: error ?? this.error,
  );
  RemoteQueueEntry copyWithCompanion(RemoteQueueEntriesCompanion data) {
    return RemoteQueueEntry(
      id: data.id.present ? data.id.value : this.id,
      peerId: data.peerId.present ? data.peerId.value : this.peerId,
      type: data.type.present ? data.type.value : this.type,
      payloadJson: data.payloadJson.present
          ? data.payloadJson.value
          : this.payloadJson,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      status: data.status.present ? data.status.value : this.status,
      error: data.error.present ? data.error.value : this.error,
    );
  }

  @override
  String toString() {
    return (StringBuffer('RemoteQueueEntry(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('type: $type, ')
          ..write('payloadJson: $payloadJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('status: $status, ')
          ..write('error: $error')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, peerId, type, payloadJson, createdAt, status, error);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RemoteQueueEntry &&
          other.id == this.id &&
          other.peerId == this.peerId &&
          other.type == this.type &&
          other.payloadJson == this.payloadJson &&
          other.createdAt == this.createdAt &&
          other.status == this.status &&
          other.error == this.error);
}

class RemoteQueueEntriesCompanion extends UpdateCompanion<RemoteQueueEntry> {
  final Value<int> id;
  final Value<String> peerId;
  final Value<String> type;
  final Value<String> payloadJson;
  final Value<DateTime> createdAt;
  final Value<String> status;
  final Value<String> error;
  const RemoteQueueEntriesCompanion({
    this.id = const Value.absent(),
    this.peerId = const Value.absent(),
    this.type = const Value.absent(),
    this.payloadJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
  });
  RemoteQueueEntriesCompanion.insert({
    this.id = const Value.absent(),
    this.peerId = const Value.absent(),
    required String type,
    this.payloadJson = const Value.absent(),
    required DateTime createdAt,
    this.status = const Value.absent(),
    this.error = const Value.absent(),
  }) : type = Value(type),
       createdAt = Value(createdAt);
  static Insertable<RemoteQueueEntry> custom({
    Expression<int>? id,
    Expression<String>? peerId,
    Expression<String>? type,
    Expression<String>? payloadJson,
    Expression<DateTime>? createdAt,
    Expression<String>? status,
    Expression<String>? error,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (peerId != null) 'peer_id': peerId,
      if (type != null) 'type': type,
      if (payloadJson != null) 'payload_json': payloadJson,
      if (createdAt != null) 'created_at': createdAt,
      if (status != null) 'status': status,
      if (error != null) 'error': error,
    });
  }

  RemoteQueueEntriesCompanion copyWith({
    Value<int>? id,
    Value<String>? peerId,
    Value<String>? type,
    Value<String>? payloadJson,
    Value<DateTime>? createdAt,
    Value<String>? status,
    Value<String>? error,
  }) {
    return RemoteQueueEntriesCompanion(
      id: id ?? this.id,
      peerId: peerId ?? this.peerId,
      type: type ?? this.type,
      payloadJson: payloadJson ?? this.payloadJson,
      createdAt: createdAt ?? this.createdAt,
      status: status ?? this.status,
      error: error ?? this.error,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (peerId.present) {
      map['peer_id'] = Variable<String>(peerId.value);
    }
    if (type.present) {
      map['type'] = Variable<String>(type.value);
    }
    if (payloadJson.present) {
      map['payload_json'] = Variable<String>(payloadJson.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('RemoteQueueEntriesCompanion(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('type: $type, ')
          ..write('payloadJson: $payloadJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('status: $status, ')
          ..write('error: $error')
          ..write(')'))
        .toString();
  }
}

class $NotificationEntriesTable extends NotificationEntries
    with TableInfo<$NotificationEntriesTable, NotificationEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $NotificationEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deviceNameMeta = const VerificationMeta(
    'deviceName',
  );
  @override
  late final GeneratedColumn<String> deviceName = GeneratedColumn<String>(
    'device_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _packageNameMeta = const VerificationMeta(
    'packageName',
  );
  @override
  late final GeneratedColumn<String> packageName = GeneratedColumn<String>(
    'package_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _appNameMeta = const VerificationMeta(
    'appName',
  );
  @override
  late final GeneratedColumn<String> appName = GeneratedColumn<String>(
    'app_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
    'body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _postedAtMeta = const VerificationMeta(
    'postedAt',
  );
  @override
  late final GeneratedColumn<DateTime> postedAt = GeneratedColumn<DateTime>(
    'posted_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _canReplyMeta = const VerificationMeta(
    'canReply',
  );
  @override
  late final GeneratedColumn<bool> canReply = GeneratedColumn<bool>(
    'can_reply',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("can_reply" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _replyKeyMeta = const VerificationMeta(
    'replyKey',
  );
  @override
  late final GeneratedColumn<String> replyKey = GeneratedColumn<String>(
    'reply_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    deviceName,
    packageName,
    appName,
    title,
    body,
    postedAt,
    canReply,
    replyKey,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'notification_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<NotificationEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('device_name')) {
      context.handle(
        _deviceNameMeta,
        deviceName.isAcceptableOrUnknown(data['device_name']!, _deviceNameMeta),
      );
    }
    if (data.containsKey('package_name')) {
      context.handle(
        _packageNameMeta,
        packageName.isAcceptableOrUnknown(
          data['package_name']!,
          _packageNameMeta,
        ),
      );
    }
    if (data.containsKey('app_name')) {
      context.handle(
        _appNameMeta,
        appName.isAcceptableOrUnknown(data['app_name']!, _appNameMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('body')) {
      context.handle(
        _bodyMeta,
        body.isAcceptableOrUnknown(data['body']!, _bodyMeta),
      );
    }
    if (data.containsKey('posted_at')) {
      context.handle(
        _postedAtMeta,
        postedAt.isAcceptableOrUnknown(data['posted_at']!, _postedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_postedAtMeta);
    }
    if (data.containsKey('can_reply')) {
      context.handle(
        _canReplyMeta,
        canReply.isAcceptableOrUnknown(data['can_reply']!, _canReplyMeta),
      );
    }
    if (data.containsKey('reply_key')) {
      context.handle(
        _replyKeyMeta,
        replyKey.isAcceptableOrUnknown(data['reply_key']!, _replyKeyMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  NotificationEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return NotificationEntry(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      deviceName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}device_name'],
      )!,
      packageName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}package_name'],
      )!,
      appName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}app_name'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      body: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}body'],
      )!,
      postedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}posted_at'],
      )!,
      canReply: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}can_reply'],
      )!,
      replyKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reply_key'],
      )!,
    );
  }

  @override
  $NotificationEntriesTable createAlias(String alias) {
    return $NotificationEntriesTable(attachedDatabase, alias);
  }
}

class NotificationEntry extends DataClass
    implements Insertable<NotificationEntry> {
  final String id;
  final String deviceName;
  final String packageName;
  final String appName;
  final String title;
  final String body;
  final DateTime postedAt;
  final bool canReply;
  final String replyKey;
  const NotificationEntry({
    required this.id,
    required this.deviceName,
    required this.packageName,
    required this.appName,
    required this.title,
    required this.body,
    required this.postedAt,
    required this.canReply,
    required this.replyKey,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['device_name'] = Variable<String>(deviceName);
    map['package_name'] = Variable<String>(packageName);
    map['app_name'] = Variable<String>(appName);
    map['title'] = Variable<String>(title);
    map['body'] = Variable<String>(body);
    map['posted_at'] = Variable<DateTime>(postedAt);
    map['can_reply'] = Variable<bool>(canReply);
    map['reply_key'] = Variable<String>(replyKey);
    return map;
  }

  NotificationEntriesCompanion toCompanion(bool nullToAbsent) {
    return NotificationEntriesCompanion(
      id: Value(id),
      deviceName: Value(deviceName),
      packageName: Value(packageName),
      appName: Value(appName),
      title: Value(title),
      body: Value(body),
      postedAt: Value(postedAt),
      canReply: Value(canReply),
      replyKey: Value(replyKey),
    );
  }

  factory NotificationEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return NotificationEntry(
      id: serializer.fromJson<String>(json['id']),
      deviceName: serializer.fromJson<String>(json['deviceName']),
      packageName: serializer.fromJson<String>(json['packageName']),
      appName: serializer.fromJson<String>(json['appName']),
      title: serializer.fromJson<String>(json['title']),
      body: serializer.fromJson<String>(json['body']),
      postedAt: serializer.fromJson<DateTime>(json['postedAt']),
      canReply: serializer.fromJson<bool>(json['canReply']),
      replyKey: serializer.fromJson<String>(json['replyKey']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'deviceName': serializer.toJson<String>(deviceName),
      'packageName': serializer.toJson<String>(packageName),
      'appName': serializer.toJson<String>(appName),
      'title': serializer.toJson<String>(title),
      'body': serializer.toJson<String>(body),
      'postedAt': serializer.toJson<DateTime>(postedAt),
      'canReply': serializer.toJson<bool>(canReply),
      'replyKey': serializer.toJson<String>(replyKey),
    };
  }

  NotificationEntry copyWith({
    String? id,
    String? deviceName,
    String? packageName,
    String? appName,
    String? title,
    String? body,
    DateTime? postedAt,
    bool? canReply,
    String? replyKey,
  }) => NotificationEntry(
    id: id ?? this.id,
    deviceName: deviceName ?? this.deviceName,
    packageName: packageName ?? this.packageName,
    appName: appName ?? this.appName,
    title: title ?? this.title,
    body: body ?? this.body,
    postedAt: postedAt ?? this.postedAt,
    canReply: canReply ?? this.canReply,
    replyKey: replyKey ?? this.replyKey,
  );
  NotificationEntry copyWithCompanion(NotificationEntriesCompanion data) {
    return NotificationEntry(
      id: data.id.present ? data.id.value : this.id,
      deviceName: data.deviceName.present
          ? data.deviceName.value
          : this.deviceName,
      packageName: data.packageName.present
          ? data.packageName.value
          : this.packageName,
      appName: data.appName.present ? data.appName.value : this.appName,
      title: data.title.present ? data.title.value : this.title,
      body: data.body.present ? data.body.value : this.body,
      postedAt: data.postedAt.present ? data.postedAt.value : this.postedAt,
      canReply: data.canReply.present ? data.canReply.value : this.canReply,
      replyKey: data.replyKey.present ? data.replyKey.value : this.replyKey,
    );
  }

  @override
  String toString() {
    return (StringBuffer('NotificationEntry(')
          ..write('id: $id, ')
          ..write('deviceName: $deviceName, ')
          ..write('packageName: $packageName, ')
          ..write('appName: $appName, ')
          ..write('title: $title, ')
          ..write('body: $body, ')
          ..write('postedAt: $postedAt, ')
          ..write('canReply: $canReply, ')
          ..write('replyKey: $replyKey')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    deviceName,
    packageName,
    appName,
    title,
    body,
    postedAt,
    canReply,
    replyKey,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NotificationEntry &&
          other.id == this.id &&
          other.deviceName == this.deviceName &&
          other.packageName == this.packageName &&
          other.appName == this.appName &&
          other.title == this.title &&
          other.body == this.body &&
          other.postedAt == this.postedAt &&
          other.canReply == this.canReply &&
          other.replyKey == this.replyKey);
}

class NotificationEntriesCompanion extends UpdateCompanion<NotificationEntry> {
  final Value<String> id;
  final Value<String> deviceName;
  final Value<String> packageName;
  final Value<String> appName;
  final Value<String> title;
  final Value<String> body;
  final Value<DateTime> postedAt;
  final Value<bool> canReply;
  final Value<String> replyKey;
  final Value<int> rowid;
  const NotificationEntriesCompanion({
    this.id = const Value.absent(),
    this.deviceName = const Value.absent(),
    this.packageName = const Value.absent(),
    this.appName = const Value.absent(),
    this.title = const Value.absent(),
    this.body = const Value.absent(),
    this.postedAt = const Value.absent(),
    this.canReply = const Value.absent(),
    this.replyKey = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  NotificationEntriesCompanion.insert({
    required String id,
    this.deviceName = const Value.absent(),
    this.packageName = const Value.absent(),
    this.appName = const Value.absent(),
    this.title = const Value.absent(),
    this.body = const Value.absent(),
    required DateTime postedAt,
    this.canReply = const Value.absent(),
    this.replyKey = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       postedAt = Value(postedAt);
  static Insertable<NotificationEntry> custom({
    Expression<String>? id,
    Expression<String>? deviceName,
    Expression<String>? packageName,
    Expression<String>? appName,
    Expression<String>? title,
    Expression<String>? body,
    Expression<DateTime>? postedAt,
    Expression<bool>? canReply,
    Expression<String>? replyKey,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (deviceName != null) 'device_name': deviceName,
      if (packageName != null) 'package_name': packageName,
      if (appName != null) 'app_name': appName,
      if (title != null) 'title': title,
      if (body != null) 'body': body,
      if (postedAt != null) 'posted_at': postedAt,
      if (canReply != null) 'can_reply': canReply,
      if (replyKey != null) 'reply_key': replyKey,
      if (rowid != null) 'rowid': rowid,
    });
  }

  NotificationEntriesCompanion copyWith({
    Value<String>? id,
    Value<String>? deviceName,
    Value<String>? packageName,
    Value<String>? appName,
    Value<String>? title,
    Value<String>? body,
    Value<DateTime>? postedAt,
    Value<bool>? canReply,
    Value<String>? replyKey,
    Value<int>? rowid,
  }) {
    return NotificationEntriesCompanion(
      id: id ?? this.id,
      deviceName: deviceName ?? this.deviceName,
      packageName: packageName ?? this.packageName,
      appName: appName ?? this.appName,
      title: title ?? this.title,
      body: body ?? this.body,
      postedAt: postedAt ?? this.postedAt,
      canReply: canReply ?? this.canReply,
      replyKey: replyKey ?? this.replyKey,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (deviceName.present) {
      map['device_name'] = Variable<String>(deviceName.value);
    }
    if (packageName.present) {
      map['package_name'] = Variable<String>(packageName.value);
    }
    if (appName.present) {
      map['app_name'] = Variable<String>(appName.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (postedAt.present) {
      map['posted_at'] = Variable<DateTime>(postedAt.value);
    }
    if (canReply.present) {
      map['can_reply'] = Variable<bool>(canReply.value);
    }
    if (replyKey.present) {
      map['reply_key'] = Variable<String>(replyKey.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('NotificationEntriesCompanion(')
          ..write('id: $id, ')
          ..write('deviceName: $deviceName, ')
          ..write('packageName: $packageName, ')
          ..write('appName: $appName, ')
          ..write('title: $title, ')
          ..write('body: $body, ')
          ..write('postedAt: $postedAt, ')
          ..write('canReply: $canReply, ')
          ..write('replyKey: $replyKey, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $TransferHistoryTable extends TransferHistory
    with TableInfo<$TransferHistoryTable, TransferHistoryRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TransferHistoryTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _peerIdMeta = const VerificationMeta('peerId');
  @override
  late final GeneratedColumn<String> peerId = GeneratedColumn<String>(
    'peer_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _peerNameMeta = const VerificationMeta(
    'peerName',
  );
  @override
  late final GeneratedColumn<String> peerName = GeneratedColumn<String>(
    'peer_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _fileNameMeta = const VerificationMeta(
    'fileName',
  );
  @override
  late final GeneratedColumn<String> fileName = GeneratedColumn<String>(
    'file_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('documents'),
  );
  static const VerificationMeta _receivedBytesMeta = const VerificationMeta(
    'receivedBytes',
  );
  @override
  late final GeneratedColumn<int> receivedBytes = GeneratedColumn<int>(
    'received_bytes',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _totalBytesMeta = const VerificationMeta(
    'totalBytes',
  );
  @override
  late final GeneratedColumn<int> totalBytes = GeneratedColumn<int>(
    'total_bytes',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _incomingMeta = const VerificationMeta(
    'incoming',
  );
  @override
  late final GeneratedColumn<bool> incoming = GeneratedColumn<bool>(
    'incoming',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("incoming" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('failed'),
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sha256Meta = const VerificationMeta('sha256');
  @override
  late final GeneratedColumn<String> sha256 = GeneratedColumn<String>(
    'sha256',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _localPathMeta = const VerificationMeta(
    'localPath',
  );
  @override
  late final GeneratedColumn<String> localPath = GeneratedColumn<String>(
    'local_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _remoteRelativePathMeta =
      const VerificationMeta('remoteRelativePath');
  @override
  late final GeneratedColumn<String> remoteRelativePath =
      GeneratedColumn<String>(
        'remote_relative_path',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const Constant(''),
      );
  static const VerificationMeta _routeMeta = const VerificationMeta('route');
  @override
  late final GeneratedColumn<String> route = GeneratedColumn<String>(
    'route',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _startedAtMeta = const VerificationMeta(
    'startedAt',
  );
  @override
  late final GeneratedColumn<DateTime> startedAt = GeneratedColumn<DateTime>(
    'started_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    peerId,
    peerName,
    fileName,
    category,
    receivedBytes,
    totalBytes,
    incoming,
    status,
    error,
    sha256,
    localPath,
    remoteRelativePath,
    route,
    startedAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'transfer_history';
  @override
  VerificationContext validateIntegrity(
    Insertable<TransferHistoryRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('peer_id')) {
      context.handle(
        _peerIdMeta,
        peerId.isAcceptableOrUnknown(data['peer_id']!, _peerIdMeta),
      );
    }
    if (data.containsKey('peer_name')) {
      context.handle(
        _peerNameMeta,
        peerName.isAcceptableOrUnknown(data['peer_name']!, _peerNameMeta),
      );
    }
    if (data.containsKey('file_name')) {
      context.handle(
        _fileNameMeta,
        fileName.isAcceptableOrUnknown(data['file_name']!, _fileNameMeta),
      );
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    }
    if (data.containsKey('received_bytes')) {
      context.handle(
        _receivedBytesMeta,
        receivedBytes.isAcceptableOrUnknown(
          data['received_bytes']!,
          _receivedBytesMeta,
        ),
      );
    }
    if (data.containsKey('total_bytes')) {
      context.handle(
        _totalBytesMeta,
        totalBytes.isAcceptableOrUnknown(data['total_bytes']!, _totalBytesMeta),
      );
    }
    if (data.containsKey('incoming')) {
      context.handle(
        _incomingMeta,
        incoming.isAcceptableOrUnknown(data['incoming']!, _incomingMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    if (data.containsKey('sha256')) {
      context.handle(
        _sha256Meta,
        sha256.isAcceptableOrUnknown(data['sha256']!, _sha256Meta),
      );
    }
    if (data.containsKey('local_path')) {
      context.handle(
        _localPathMeta,
        localPath.isAcceptableOrUnknown(data['local_path']!, _localPathMeta),
      );
    }
    if (data.containsKey('remote_relative_path')) {
      context.handle(
        _remoteRelativePathMeta,
        remoteRelativePath.isAcceptableOrUnknown(
          data['remote_relative_path']!,
          _remoteRelativePathMeta,
        ),
      );
    }
    if (data.containsKey('route')) {
      context.handle(
        _routeMeta,
        route.isAcceptableOrUnknown(data['route']!, _routeMeta),
      );
    }
    if (data.containsKey('started_at')) {
      context.handle(
        _startedAtMeta,
        startedAt.isAcceptableOrUnknown(data['started_at']!, _startedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_startedAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  TransferHistoryRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TransferHistoryRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      peerId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}peer_id'],
      )!,
      peerName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}peer_name'],
      )!,
      fileName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}file_name'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      receivedBytes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}received_bytes'],
      )!,
      totalBytes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}total_bytes'],
      )!,
      incoming: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}incoming'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      ),
      sha256: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sha256'],
      )!,
      localPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}local_path'],
      )!,
      remoteRelativePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}remote_relative_path'],
      )!,
      route: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}route'],
      )!,
      startedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}started_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $TransferHistoryTable createAlias(String alias) {
    return $TransferHistoryTable(attachedDatabase, alias);
  }
}

class TransferHistoryRow extends DataClass
    implements Insertable<TransferHistoryRow> {
  final String id;
  final String peerId;
  final String peerName;
  final String fileName;
  final String category;
  final int receivedBytes;
  final int totalBytes;
  final bool incoming;
  final String status;
  final String? error;
  final String sha256;
  final String localPath;

  /// Относительный путь файла на удалённом устройстве (для точечного повтора).
  final String remoteRelativePath;

  /// Фактический маршрут передачи: lan / cloud / local.
  final String route;
  final DateTime startedAt;
  final DateTime updatedAt;
  const TransferHistoryRow({
    required this.id,
    required this.peerId,
    required this.peerName,
    required this.fileName,
    required this.category,
    required this.receivedBytes,
    required this.totalBytes,
    required this.incoming,
    required this.status,
    this.error,
    required this.sha256,
    required this.localPath,
    required this.remoteRelativePath,
    required this.route,
    required this.startedAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['peer_id'] = Variable<String>(peerId);
    map['peer_name'] = Variable<String>(peerName);
    map['file_name'] = Variable<String>(fileName);
    map['category'] = Variable<String>(category);
    map['received_bytes'] = Variable<int>(receivedBytes);
    map['total_bytes'] = Variable<int>(totalBytes);
    map['incoming'] = Variable<bool>(incoming);
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || error != null) {
      map['error'] = Variable<String>(error);
    }
    map['sha256'] = Variable<String>(sha256);
    map['local_path'] = Variable<String>(localPath);
    map['remote_relative_path'] = Variable<String>(remoteRelativePath);
    map['route'] = Variable<String>(route);
    map['started_at'] = Variable<DateTime>(startedAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    return map;
  }

  TransferHistoryCompanion toCompanion(bool nullToAbsent) {
    return TransferHistoryCompanion(
      id: Value(id),
      peerId: Value(peerId),
      peerName: Value(peerName),
      fileName: Value(fileName),
      category: Value(category),
      receivedBytes: Value(receivedBytes),
      totalBytes: Value(totalBytes),
      incoming: Value(incoming),
      status: Value(status),
      error: error == null && nullToAbsent
          ? const Value.absent()
          : Value(error),
      sha256: Value(sha256),
      localPath: Value(localPath),
      remoteRelativePath: Value(remoteRelativePath),
      route: Value(route),
      startedAt: Value(startedAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory TransferHistoryRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TransferHistoryRow(
      id: serializer.fromJson<String>(json['id']),
      peerId: serializer.fromJson<String>(json['peerId']),
      peerName: serializer.fromJson<String>(json['peerName']),
      fileName: serializer.fromJson<String>(json['fileName']),
      category: serializer.fromJson<String>(json['category']),
      receivedBytes: serializer.fromJson<int>(json['receivedBytes']),
      totalBytes: serializer.fromJson<int>(json['totalBytes']),
      incoming: serializer.fromJson<bool>(json['incoming']),
      status: serializer.fromJson<String>(json['status']),
      error: serializer.fromJson<String?>(json['error']),
      sha256: serializer.fromJson<String>(json['sha256']),
      localPath: serializer.fromJson<String>(json['localPath']),
      remoteRelativePath: serializer.fromJson<String>(
        json['remoteRelativePath'],
      ),
      route: serializer.fromJson<String>(json['route']),
      startedAt: serializer.fromJson<DateTime>(json['startedAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'peerId': serializer.toJson<String>(peerId),
      'peerName': serializer.toJson<String>(peerName),
      'fileName': serializer.toJson<String>(fileName),
      'category': serializer.toJson<String>(category),
      'receivedBytes': serializer.toJson<int>(receivedBytes),
      'totalBytes': serializer.toJson<int>(totalBytes),
      'incoming': serializer.toJson<bool>(incoming),
      'status': serializer.toJson<String>(status),
      'error': serializer.toJson<String?>(error),
      'sha256': serializer.toJson<String>(sha256),
      'localPath': serializer.toJson<String>(localPath),
      'remoteRelativePath': serializer.toJson<String>(remoteRelativePath),
      'route': serializer.toJson<String>(route),
      'startedAt': serializer.toJson<DateTime>(startedAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
    };
  }

  TransferHistoryRow copyWith({
    String? id,
    String? peerId,
    String? peerName,
    String? fileName,
    String? category,
    int? receivedBytes,
    int? totalBytes,
    bool? incoming,
    String? status,
    Value<String?> error = const Value.absent(),
    String? sha256,
    String? localPath,
    String? remoteRelativePath,
    String? route,
    DateTime? startedAt,
    DateTime? updatedAt,
  }) => TransferHistoryRow(
    id: id ?? this.id,
    peerId: peerId ?? this.peerId,
    peerName: peerName ?? this.peerName,
    fileName: fileName ?? this.fileName,
    category: category ?? this.category,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    incoming: incoming ?? this.incoming,
    status: status ?? this.status,
    error: error.present ? error.value : this.error,
    sha256: sha256 ?? this.sha256,
    localPath: localPath ?? this.localPath,
    remoteRelativePath: remoteRelativePath ?? this.remoteRelativePath,
    route: route ?? this.route,
    startedAt: startedAt ?? this.startedAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  TransferHistoryRow copyWithCompanion(TransferHistoryCompanion data) {
    return TransferHistoryRow(
      id: data.id.present ? data.id.value : this.id,
      peerId: data.peerId.present ? data.peerId.value : this.peerId,
      peerName: data.peerName.present ? data.peerName.value : this.peerName,
      fileName: data.fileName.present ? data.fileName.value : this.fileName,
      category: data.category.present ? data.category.value : this.category,
      receivedBytes: data.receivedBytes.present
          ? data.receivedBytes.value
          : this.receivedBytes,
      totalBytes: data.totalBytes.present
          ? data.totalBytes.value
          : this.totalBytes,
      incoming: data.incoming.present ? data.incoming.value : this.incoming,
      status: data.status.present ? data.status.value : this.status,
      error: data.error.present ? data.error.value : this.error,
      sha256: data.sha256.present ? data.sha256.value : this.sha256,
      localPath: data.localPath.present ? data.localPath.value : this.localPath,
      remoteRelativePath: data.remoteRelativePath.present
          ? data.remoteRelativePath.value
          : this.remoteRelativePath,
      route: data.route.present ? data.route.value : this.route,
      startedAt: data.startedAt.present ? data.startedAt.value : this.startedAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TransferHistoryRow(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('peerName: $peerName, ')
          ..write('fileName: $fileName, ')
          ..write('category: $category, ')
          ..write('receivedBytes: $receivedBytes, ')
          ..write('totalBytes: $totalBytes, ')
          ..write('incoming: $incoming, ')
          ..write('status: $status, ')
          ..write('error: $error, ')
          ..write('sha256: $sha256, ')
          ..write('localPath: $localPath, ')
          ..write('remoteRelativePath: $remoteRelativePath, ')
          ..write('route: $route, ')
          ..write('startedAt: $startedAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    peerId,
    peerName,
    fileName,
    category,
    receivedBytes,
    totalBytes,
    incoming,
    status,
    error,
    sha256,
    localPath,
    remoteRelativePath,
    route,
    startedAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TransferHistoryRow &&
          other.id == this.id &&
          other.peerId == this.peerId &&
          other.peerName == this.peerName &&
          other.fileName == this.fileName &&
          other.category == this.category &&
          other.receivedBytes == this.receivedBytes &&
          other.totalBytes == this.totalBytes &&
          other.incoming == this.incoming &&
          other.status == this.status &&
          other.error == this.error &&
          other.sha256 == this.sha256 &&
          other.localPath == this.localPath &&
          other.remoteRelativePath == this.remoteRelativePath &&
          other.route == this.route &&
          other.startedAt == this.startedAt &&
          other.updatedAt == this.updatedAt);
}

class TransferHistoryCompanion extends UpdateCompanion<TransferHistoryRow> {
  final Value<String> id;
  final Value<String> peerId;
  final Value<String> peerName;
  final Value<String> fileName;
  final Value<String> category;
  final Value<int> receivedBytes;
  final Value<int> totalBytes;
  final Value<bool> incoming;
  final Value<String> status;
  final Value<String?> error;
  final Value<String> sha256;
  final Value<String> localPath;
  final Value<String> remoteRelativePath;
  final Value<String> route;
  final Value<DateTime> startedAt;
  final Value<DateTime> updatedAt;
  final Value<int> rowid;
  const TransferHistoryCompanion({
    this.id = const Value.absent(),
    this.peerId = const Value.absent(),
    this.peerName = const Value.absent(),
    this.fileName = const Value.absent(),
    this.category = const Value.absent(),
    this.receivedBytes = const Value.absent(),
    this.totalBytes = const Value.absent(),
    this.incoming = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.localPath = const Value.absent(),
    this.remoteRelativePath = const Value.absent(),
    this.route = const Value.absent(),
    this.startedAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  TransferHistoryCompanion.insert({
    required String id,
    this.peerId = const Value.absent(),
    this.peerName = const Value.absent(),
    this.fileName = const Value.absent(),
    this.category = const Value.absent(),
    this.receivedBytes = const Value.absent(),
    this.totalBytes = const Value.absent(),
    this.incoming = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.localPath = const Value.absent(),
    this.remoteRelativePath = const Value.absent(),
    this.route = const Value.absent(),
    required DateTime startedAt,
    required DateTime updatedAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       startedAt = Value(startedAt),
       updatedAt = Value(updatedAt);
  static Insertable<TransferHistoryRow> custom({
    Expression<String>? id,
    Expression<String>? peerId,
    Expression<String>? peerName,
    Expression<String>? fileName,
    Expression<String>? category,
    Expression<int>? receivedBytes,
    Expression<int>? totalBytes,
    Expression<bool>? incoming,
    Expression<String>? status,
    Expression<String>? error,
    Expression<String>? sha256,
    Expression<String>? localPath,
    Expression<String>? remoteRelativePath,
    Expression<String>? route,
    Expression<DateTime>? startedAt,
    Expression<DateTime>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (peerId != null) 'peer_id': peerId,
      if (peerName != null) 'peer_name': peerName,
      if (fileName != null) 'file_name': fileName,
      if (category != null) 'category': category,
      if (receivedBytes != null) 'received_bytes': receivedBytes,
      if (totalBytes != null) 'total_bytes': totalBytes,
      if (incoming != null) 'incoming': incoming,
      if (status != null) 'status': status,
      if (error != null) 'error': error,
      if (sha256 != null) 'sha256': sha256,
      if (localPath != null) 'local_path': localPath,
      if (remoteRelativePath != null)
        'remote_relative_path': remoteRelativePath,
      if (route != null) 'route': route,
      if (startedAt != null) 'started_at': startedAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  TransferHistoryCompanion copyWith({
    Value<String>? id,
    Value<String>? peerId,
    Value<String>? peerName,
    Value<String>? fileName,
    Value<String>? category,
    Value<int>? receivedBytes,
    Value<int>? totalBytes,
    Value<bool>? incoming,
    Value<String>? status,
    Value<String?>? error,
    Value<String>? sha256,
    Value<String>? localPath,
    Value<String>? remoteRelativePath,
    Value<String>? route,
    Value<DateTime>? startedAt,
    Value<DateTime>? updatedAt,
    Value<int>? rowid,
  }) {
    return TransferHistoryCompanion(
      id: id ?? this.id,
      peerId: peerId ?? this.peerId,
      peerName: peerName ?? this.peerName,
      fileName: fileName ?? this.fileName,
      category: category ?? this.category,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      incoming: incoming ?? this.incoming,
      status: status ?? this.status,
      error: error ?? this.error,
      sha256: sha256 ?? this.sha256,
      localPath: localPath ?? this.localPath,
      remoteRelativePath: remoteRelativePath ?? this.remoteRelativePath,
      route: route ?? this.route,
      startedAt: startedAt ?? this.startedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (peerId.present) {
      map['peer_id'] = Variable<String>(peerId.value);
    }
    if (peerName.present) {
      map['peer_name'] = Variable<String>(peerName.value);
    }
    if (fileName.present) {
      map['file_name'] = Variable<String>(fileName.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (receivedBytes.present) {
      map['received_bytes'] = Variable<int>(receivedBytes.value);
    }
    if (totalBytes.present) {
      map['total_bytes'] = Variable<int>(totalBytes.value);
    }
    if (incoming.present) {
      map['incoming'] = Variable<bool>(incoming.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    if (sha256.present) {
      map['sha256'] = Variable<String>(sha256.value);
    }
    if (localPath.present) {
      map['local_path'] = Variable<String>(localPath.value);
    }
    if (remoteRelativePath.present) {
      map['remote_relative_path'] = Variable<String>(remoteRelativePath.value);
    }
    if (route.present) {
      map['route'] = Variable<String>(route.value);
    }
    if (startedAt.present) {
      map['started_at'] = Variable<DateTime>(startedAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('TransferHistoryCompanion(')
          ..write('id: $id, ')
          ..write('peerId: $peerId, ')
          ..write('peerName: $peerName, ')
          ..write('fileName: $fileName, ')
          ..write('category: $category, ')
          ..write('receivedBytes: $receivedBytes, ')
          ..write('totalBytes: $totalBytes, ')
          ..write('incoming: $incoming, ')
          ..write('status: $status, ')
          ..write('error: $error, ')
          ..write('sha256: $sha256, ')
          ..write('localPath: $localPath, ')
          ..write('remoteRelativePath: $remoteRelativePath, ')
          ..write('route: $route, ')
          ..write('startedAt: $startedAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ChatMessageHistoriesTable extends ChatMessageHistories
    with TableInfo<$ChatMessageHistoriesTable, ChatMessageHistoryRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChatMessageHistoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _messageIdMeta = const VerificationMeta(
    'messageId',
  );
  @override
  late final GeneratedColumn<String> messageId = GeneratedColumn<String>(
    'message_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _actionMeta = const VerificationMeta('action');
  @override
  late final GeneratedColumn<String> action = GeneratedColumn<String>(
    'action',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _previousBodyMeta = const VerificationMeta(
    'previousBody',
  );
  @override
  late final GeneratedColumn<String> previousBody = GeneratedColumn<String>(
    'previous_body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _newBodyMeta = const VerificationMeta(
    'newBody',
  );
  @override
  late final GeneratedColumn<String> newBody = GeneratedColumn<String>(
    'new_body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _timestampMeta = const VerificationMeta(
    'timestamp',
  );
  @override
  late final GeneratedColumn<DateTime> timestamp = GeneratedColumn<DateTime>(
    'timestamp',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _actorNameMeta = const VerificationMeta(
    'actorName',
  );
  @override
  late final GeneratedColumn<String> actorName = GeneratedColumn<String>(
    'actor_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    messageId,
    action,
    previousBody,
    newBody,
    timestamp,
    actorName,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'chat_message_histories';
  @override
  VerificationContext validateIntegrity(
    Insertable<ChatMessageHistoryRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('message_id')) {
      context.handle(
        _messageIdMeta,
        messageId.isAcceptableOrUnknown(data['message_id']!, _messageIdMeta),
      );
    } else if (isInserting) {
      context.missing(_messageIdMeta);
    }
    if (data.containsKey('action')) {
      context.handle(
        _actionMeta,
        action.isAcceptableOrUnknown(data['action']!, _actionMeta),
      );
    } else if (isInserting) {
      context.missing(_actionMeta);
    }
    if (data.containsKey('previous_body')) {
      context.handle(
        _previousBodyMeta,
        previousBody.isAcceptableOrUnknown(
          data['previous_body']!,
          _previousBodyMeta,
        ),
      );
    }
    if (data.containsKey('new_body')) {
      context.handle(
        _newBodyMeta,
        newBody.isAcceptableOrUnknown(data['new_body']!, _newBodyMeta),
      );
    }
    if (data.containsKey('timestamp')) {
      context.handle(
        _timestampMeta,
        timestamp.isAcceptableOrUnknown(data['timestamp']!, _timestampMeta),
      );
    } else if (isInserting) {
      context.missing(_timestampMeta);
    }
    if (data.containsKey('actor_name')) {
      context.handle(
        _actorNameMeta,
        actorName.isAcceptableOrUnknown(data['actor_name']!, _actorNameMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ChatMessageHistoryRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChatMessageHistoryRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      messageId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}message_id'],
      )!,
      action: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}action'],
      )!,
      previousBody: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}previous_body'],
      )!,
      newBody: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}new_body'],
      )!,
      timestamp: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}timestamp'],
      )!,
      actorName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}actor_name'],
      )!,
    );
  }

  @override
  $ChatMessageHistoriesTable createAlias(String alias) {
    return $ChatMessageHistoriesTable(attachedDatabase, alias);
  }
}

class ChatMessageHistoryRow extends DataClass
    implements Insertable<ChatMessageHistoryRow> {
  final int id;
  final String messageId;
  final String action;
  final String previousBody;
  final String newBody;
  final DateTime timestamp;
  final String actorName;
  const ChatMessageHistoryRow({
    required this.id,
    required this.messageId,
    required this.action,
    required this.previousBody,
    required this.newBody,
    required this.timestamp,
    required this.actorName,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['message_id'] = Variable<String>(messageId);
    map['action'] = Variable<String>(action);
    map['previous_body'] = Variable<String>(previousBody);
    map['new_body'] = Variable<String>(newBody);
    map['timestamp'] = Variable<DateTime>(timestamp);
    map['actor_name'] = Variable<String>(actorName);
    return map;
  }

  ChatMessageHistoriesCompanion toCompanion(bool nullToAbsent) {
    return ChatMessageHistoriesCompanion(
      id: Value(id),
      messageId: Value(messageId),
      action: Value(action),
      previousBody: Value(previousBody),
      newBody: Value(newBody),
      timestamp: Value(timestamp),
      actorName: Value(actorName),
    );
  }

  factory ChatMessageHistoryRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChatMessageHistoryRow(
      id: serializer.fromJson<int>(json['id']),
      messageId: serializer.fromJson<String>(json['messageId']),
      action: serializer.fromJson<String>(json['action']),
      previousBody: serializer.fromJson<String>(json['previousBody']),
      newBody: serializer.fromJson<String>(json['newBody']),
      timestamp: serializer.fromJson<DateTime>(json['timestamp']),
      actorName: serializer.fromJson<String>(json['actorName']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'messageId': serializer.toJson<String>(messageId),
      'action': serializer.toJson<String>(action),
      'previousBody': serializer.toJson<String>(previousBody),
      'newBody': serializer.toJson<String>(newBody),
      'timestamp': serializer.toJson<DateTime>(timestamp),
      'actorName': serializer.toJson<String>(actorName),
    };
  }

  ChatMessageHistoryRow copyWith({
    int? id,
    String? messageId,
    String? action,
    String? previousBody,
    String? newBody,
    DateTime? timestamp,
    String? actorName,
  }) => ChatMessageHistoryRow(
    id: id ?? this.id,
    messageId: messageId ?? this.messageId,
    action: action ?? this.action,
    previousBody: previousBody ?? this.previousBody,
    newBody: newBody ?? this.newBody,
    timestamp: timestamp ?? this.timestamp,
    actorName: actorName ?? this.actorName,
  );
  ChatMessageHistoryRow copyWithCompanion(ChatMessageHistoriesCompanion data) {
    return ChatMessageHistoryRow(
      id: data.id.present ? data.id.value : this.id,
      messageId: data.messageId.present ? data.messageId.value : this.messageId,
      action: data.action.present ? data.action.value : this.action,
      previousBody: data.previousBody.present
          ? data.previousBody.value
          : this.previousBody,
      newBody: data.newBody.present ? data.newBody.value : this.newBody,
      timestamp: data.timestamp.present ? data.timestamp.value : this.timestamp,
      actorName: data.actorName.present ? data.actorName.value : this.actorName,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChatMessageHistoryRow(')
          ..write('id: $id, ')
          ..write('messageId: $messageId, ')
          ..write('action: $action, ')
          ..write('previousBody: $previousBody, ')
          ..write('newBody: $newBody, ')
          ..write('timestamp: $timestamp, ')
          ..write('actorName: $actorName')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    messageId,
    action,
    previousBody,
    newBody,
    timestamp,
    actorName,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChatMessageHistoryRow &&
          other.id == this.id &&
          other.messageId == this.messageId &&
          other.action == this.action &&
          other.previousBody == this.previousBody &&
          other.newBody == this.newBody &&
          other.timestamp == this.timestamp &&
          other.actorName == this.actorName);
}

class ChatMessageHistoriesCompanion
    extends UpdateCompanion<ChatMessageHistoryRow> {
  final Value<int> id;
  final Value<String> messageId;
  final Value<String> action;
  final Value<String> previousBody;
  final Value<String> newBody;
  final Value<DateTime> timestamp;
  final Value<String> actorName;
  const ChatMessageHistoriesCompanion({
    this.id = const Value.absent(),
    this.messageId = const Value.absent(),
    this.action = const Value.absent(),
    this.previousBody = const Value.absent(),
    this.newBody = const Value.absent(),
    this.timestamp = const Value.absent(),
    this.actorName = const Value.absent(),
  });
  ChatMessageHistoriesCompanion.insert({
    this.id = const Value.absent(),
    required String messageId,
    required String action,
    this.previousBody = const Value.absent(),
    this.newBody = const Value.absent(),
    required DateTime timestamp,
    this.actorName = const Value.absent(),
  }) : messageId = Value(messageId),
       action = Value(action),
       timestamp = Value(timestamp);
  static Insertable<ChatMessageHistoryRow> custom({
    Expression<int>? id,
    Expression<String>? messageId,
    Expression<String>? action,
    Expression<String>? previousBody,
    Expression<String>? newBody,
    Expression<DateTime>? timestamp,
    Expression<String>? actorName,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (messageId != null) 'message_id': messageId,
      if (action != null) 'action': action,
      if (previousBody != null) 'previous_body': previousBody,
      if (newBody != null) 'new_body': newBody,
      if (timestamp != null) 'timestamp': timestamp,
      if (actorName != null) 'actor_name': actorName,
    });
  }

  ChatMessageHistoriesCompanion copyWith({
    Value<int>? id,
    Value<String>? messageId,
    Value<String>? action,
    Value<String>? previousBody,
    Value<String>? newBody,
    Value<DateTime>? timestamp,
    Value<String>? actorName,
  }) {
    return ChatMessageHistoriesCompanion(
      id: id ?? this.id,
      messageId: messageId ?? this.messageId,
      action: action ?? this.action,
      previousBody: previousBody ?? this.previousBody,
      newBody: newBody ?? this.newBody,
      timestamp: timestamp ?? this.timestamp,
      actorName: actorName ?? this.actorName,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (messageId.present) {
      map['message_id'] = Variable<String>(messageId.value);
    }
    if (action.present) {
      map['action'] = Variable<String>(action.value);
    }
    if (previousBody.present) {
      map['previous_body'] = Variable<String>(previousBody.value);
    }
    if (newBody.present) {
      map['new_body'] = Variable<String>(newBody.value);
    }
    if (timestamp.present) {
      map['timestamp'] = Variable<DateTime>(timestamp.value);
    }
    if (actorName.present) {
      map['actor_name'] = Variable<String>(actorName.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChatMessageHistoriesCompanion(')
          ..write('id: $id, ')
          ..write('messageId: $messageId, ')
          ..write('action: $action, ')
          ..write('previousBody: $previousBody, ')
          ..write('newBody: $newBody, ')
          ..write('timestamp: $timestamp, ')
          ..write('actorName: $actorName')
          ..write(')'))
        .toString();
  }
}

class $ChatGroupKeyEnvelopesTable extends ChatGroupKeyEnvelopes
    with TableInfo<$ChatGroupKeyEnvelopesTable, ChatGroupKeyEnvelopeRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChatGroupKeyEnvelopesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _groupIdMeta = const VerificationMeta(
    'groupId',
  );
  @override
  late final GeneratedColumn<String> groupId = GeneratedColumn<String>(
    'group_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _epochMeta = const VerificationMeta('epoch');
  @override
  late final GeneratedColumn<int> epoch = GeneratedColumn<int>(
    'epoch',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _keyIdMeta = const VerificationMeta('keyId');
  @override
  late final GeneratedColumn<String> keyId = GeneratedColumn<String>(
    'key_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _memberDeviceIdMeta = const VerificationMeta(
    'memberDeviceId',
  );
  @override
  late final GeneratedColumn<String> memberDeviceId = GeneratedColumn<String>(
    'member_device_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _x25519PublicKeyMeta = const VerificationMeta(
    'x25519PublicKey',
  );
  @override
  late final GeneratedColumn<String> x25519PublicKey = GeneratedColumn<String>(
    'x25519_public_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _ephemeralPublicKeyMeta =
      const VerificationMeta('ephemeralPublicKey');
  @override
  late final GeneratedColumn<String> ephemeralPublicKey =
      GeneratedColumn<String>(
        'ephemeral_public_key',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const Constant(''),
      );
  static const VerificationMeta _nonceMeta = const VerificationMeta('nonce');
  @override
  late final GeneratedColumn<String> nonce = GeneratedColumn<String>(
    'nonce',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _ciphertextMeta = const VerificationMeta(
    'ciphertext',
  );
  @override
  late final GeneratedColumn<String> ciphertext = GeneratedColumn<String>(
    'ciphertext',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _signatureMeta = const VerificationMeta(
    'signature',
  );
  @override
  late final GeneratedColumn<String> signature = GeneratedColumn<String>(
    'signature',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    groupId,
    epoch,
    keyId,
    memberDeviceId,
    x25519PublicKey,
    ephemeralPublicKey,
    nonce,
    ciphertext,
    signature,
    createdAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'chat_group_key_envelopes';
  @override
  VerificationContext validateIntegrity(
    Insertable<ChatGroupKeyEnvelopeRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('group_id')) {
      context.handle(
        _groupIdMeta,
        groupId.isAcceptableOrUnknown(data['group_id']!, _groupIdMeta),
      );
    } else if (isInserting) {
      context.missing(_groupIdMeta);
    }
    if (data.containsKey('epoch')) {
      context.handle(
        _epochMeta,
        epoch.isAcceptableOrUnknown(data['epoch']!, _epochMeta),
      );
    } else if (isInserting) {
      context.missing(_epochMeta);
    }
    if (data.containsKey('key_id')) {
      context.handle(
        _keyIdMeta,
        keyId.isAcceptableOrUnknown(data['key_id']!, _keyIdMeta),
      );
    } else if (isInserting) {
      context.missing(_keyIdMeta);
    }
    if (data.containsKey('member_device_id')) {
      context.handle(
        _memberDeviceIdMeta,
        memberDeviceId.isAcceptableOrUnknown(
          data['member_device_id']!,
          _memberDeviceIdMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_memberDeviceIdMeta);
    }
    if (data.containsKey('x25519_public_key')) {
      context.handle(
        _x25519PublicKeyMeta,
        x25519PublicKey.isAcceptableOrUnknown(
          data['x25519_public_key']!,
          _x25519PublicKeyMeta,
        ),
      );
    }
    if (data.containsKey('ephemeral_public_key')) {
      context.handle(
        _ephemeralPublicKeyMeta,
        ephemeralPublicKey.isAcceptableOrUnknown(
          data['ephemeral_public_key']!,
          _ephemeralPublicKeyMeta,
        ),
      );
    }
    if (data.containsKey('nonce')) {
      context.handle(
        _nonceMeta,
        nonce.isAcceptableOrUnknown(data['nonce']!, _nonceMeta),
      );
    }
    if (data.containsKey('ciphertext')) {
      context.handle(
        _ciphertextMeta,
        ciphertext.isAcceptableOrUnknown(data['ciphertext']!, _ciphertextMeta),
      );
    } else if (isInserting) {
      context.missing(_ciphertextMeta);
    }
    if (data.containsKey('signature')) {
      context.handle(
        _signatureMeta,
        signature.isAcceptableOrUnknown(data['signature']!, _signatureMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {groupId, epoch, memberDeviceId};
  @override
  ChatGroupKeyEnvelopeRow map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChatGroupKeyEnvelopeRow(
      groupId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_id'],
      )!,
      epoch: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}epoch'],
      )!,
      keyId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key_id'],
      )!,
      memberDeviceId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}member_device_id'],
      )!,
      x25519PublicKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}x25519_public_key'],
      )!,
      ephemeralPublicKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}ephemeral_public_key'],
      )!,
      nonce: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}nonce'],
      )!,
      ciphertext: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}ciphertext'],
      )!,
      signature: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}signature'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $ChatGroupKeyEnvelopesTable createAlias(String alias) {
    return $ChatGroupKeyEnvelopesTable(attachedDatabase, alias);
  }
}

class ChatGroupKeyEnvelopeRow extends DataClass
    implements Insertable<ChatGroupKeyEnvelopeRow> {
  final String groupId;
  final int epoch;
  final String keyId;
  final String memberDeviceId;
  final String x25519PublicKey;
  final String ephemeralPublicKey;
  final String nonce;
  final String ciphertext;
  final String signature;
  final DateTime createdAt;
  const ChatGroupKeyEnvelopeRow({
    required this.groupId,
    required this.epoch,
    required this.keyId,
    required this.memberDeviceId,
    required this.x25519PublicKey,
    required this.ephemeralPublicKey,
    required this.nonce,
    required this.ciphertext,
    required this.signature,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['group_id'] = Variable<String>(groupId);
    map['epoch'] = Variable<int>(epoch);
    map['key_id'] = Variable<String>(keyId);
    map['member_device_id'] = Variable<String>(memberDeviceId);
    map['x25519_public_key'] = Variable<String>(x25519PublicKey);
    map['ephemeral_public_key'] = Variable<String>(ephemeralPublicKey);
    map['nonce'] = Variable<String>(nonce);
    map['ciphertext'] = Variable<String>(ciphertext);
    map['signature'] = Variable<String>(signature);
    map['created_at'] = Variable<DateTime>(createdAt);
    return map;
  }

  ChatGroupKeyEnvelopesCompanion toCompanion(bool nullToAbsent) {
    return ChatGroupKeyEnvelopesCompanion(
      groupId: Value(groupId),
      epoch: Value(epoch),
      keyId: Value(keyId),
      memberDeviceId: Value(memberDeviceId),
      x25519PublicKey: Value(x25519PublicKey),
      ephemeralPublicKey: Value(ephemeralPublicKey),
      nonce: Value(nonce),
      ciphertext: Value(ciphertext),
      signature: Value(signature),
      createdAt: Value(createdAt),
    );
  }

  factory ChatGroupKeyEnvelopeRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChatGroupKeyEnvelopeRow(
      groupId: serializer.fromJson<String>(json['groupId']),
      epoch: serializer.fromJson<int>(json['epoch']),
      keyId: serializer.fromJson<String>(json['keyId']),
      memberDeviceId: serializer.fromJson<String>(json['memberDeviceId']),
      x25519PublicKey: serializer.fromJson<String>(json['x25519PublicKey']),
      ephemeralPublicKey: serializer.fromJson<String>(
        json['ephemeralPublicKey'],
      ),
      nonce: serializer.fromJson<String>(json['nonce']),
      ciphertext: serializer.fromJson<String>(json['ciphertext']),
      signature: serializer.fromJson<String>(json['signature']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'groupId': serializer.toJson<String>(groupId),
      'epoch': serializer.toJson<int>(epoch),
      'keyId': serializer.toJson<String>(keyId),
      'memberDeviceId': serializer.toJson<String>(memberDeviceId),
      'x25519PublicKey': serializer.toJson<String>(x25519PublicKey),
      'ephemeralPublicKey': serializer.toJson<String>(ephemeralPublicKey),
      'nonce': serializer.toJson<String>(nonce),
      'ciphertext': serializer.toJson<String>(ciphertext),
      'signature': serializer.toJson<String>(signature),
      'createdAt': serializer.toJson<DateTime>(createdAt),
    };
  }

  ChatGroupKeyEnvelopeRow copyWith({
    String? groupId,
    int? epoch,
    String? keyId,
    String? memberDeviceId,
    String? x25519PublicKey,
    String? ephemeralPublicKey,
    String? nonce,
    String? ciphertext,
    String? signature,
    DateTime? createdAt,
  }) => ChatGroupKeyEnvelopeRow(
    groupId: groupId ?? this.groupId,
    epoch: epoch ?? this.epoch,
    keyId: keyId ?? this.keyId,
    memberDeviceId: memberDeviceId ?? this.memberDeviceId,
    x25519PublicKey: x25519PublicKey ?? this.x25519PublicKey,
    ephemeralPublicKey: ephemeralPublicKey ?? this.ephemeralPublicKey,
    nonce: nonce ?? this.nonce,
    ciphertext: ciphertext ?? this.ciphertext,
    signature: signature ?? this.signature,
    createdAt: createdAt ?? this.createdAt,
  );
  ChatGroupKeyEnvelopeRow copyWithCompanion(
    ChatGroupKeyEnvelopesCompanion data,
  ) {
    return ChatGroupKeyEnvelopeRow(
      groupId: data.groupId.present ? data.groupId.value : this.groupId,
      epoch: data.epoch.present ? data.epoch.value : this.epoch,
      keyId: data.keyId.present ? data.keyId.value : this.keyId,
      memberDeviceId: data.memberDeviceId.present
          ? data.memberDeviceId.value
          : this.memberDeviceId,
      x25519PublicKey: data.x25519PublicKey.present
          ? data.x25519PublicKey.value
          : this.x25519PublicKey,
      ephemeralPublicKey: data.ephemeralPublicKey.present
          ? data.ephemeralPublicKey.value
          : this.ephemeralPublicKey,
      nonce: data.nonce.present ? data.nonce.value : this.nonce,
      ciphertext: data.ciphertext.present
          ? data.ciphertext.value
          : this.ciphertext,
      signature: data.signature.present ? data.signature.value : this.signature,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChatGroupKeyEnvelopeRow(')
          ..write('groupId: $groupId, ')
          ..write('epoch: $epoch, ')
          ..write('keyId: $keyId, ')
          ..write('memberDeviceId: $memberDeviceId, ')
          ..write('x25519PublicKey: $x25519PublicKey, ')
          ..write('ephemeralPublicKey: $ephemeralPublicKey, ')
          ..write('nonce: $nonce, ')
          ..write('ciphertext: $ciphertext, ')
          ..write('signature: $signature, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    groupId,
    epoch,
    keyId,
    memberDeviceId,
    x25519PublicKey,
    ephemeralPublicKey,
    nonce,
    ciphertext,
    signature,
    createdAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChatGroupKeyEnvelopeRow &&
          other.groupId == this.groupId &&
          other.epoch == this.epoch &&
          other.keyId == this.keyId &&
          other.memberDeviceId == this.memberDeviceId &&
          other.x25519PublicKey == this.x25519PublicKey &&
          other.ephemeralPublicKey == this.ephemeralPublicKey &&
          other.nonce == this.nonce &&
          other.ciphertext == this.ciphertext &&
          other.signature == this.signature &&
          other.createdAt == this.createdAt);
}

class ChatGroupKeyEnvelopesCompanion
    extends UpdateCompanion<ChatGroupKeyEnvelopeRow> {
  final Value<String> groupId;
  final Value<int> epoch;
  final Value<String> keyId;
  final Value<String> memberDeviceId;
  final Value<String> x25519PublicKey;
  final Value<String> ephemeralPublicKey;
  final Value<String> nonce;
  final Value<String> ciphertext;
  final Value<String> signature;
  final Value<DateTime> createdAt;
  final Value<int> rowid;
  const ChatGroupKeyEnvelopesCompanion({
    this.groupId = const Value.absent(),
    this.epoch = const Value.absent(),
    this.keyId = const Value.absent(),
    this.memberDeviceId = const Value.absent(),
    this.x25519PublicKey = const Value.absent(),
    this.ephemeralPublicKey = const Value.absent(),
    this.nonce = const Value.absent(),
    this.ciphertext = const Value.absent(),
    this.signature = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChatGroupKeyEnvelopesCompanion.insert({
    required String groupId,
    required int epoch,
    required String keyId,
    required String memberDeviceId,
    this.x25519PublicKey = const Value.absent(),
    this.ephemeralPublicKey = const Value.absent(),
    this.nonce = const Value.absent(),
    required String ciphertext,
    this.signature = const Value.absent(),
    required DateTime createdAt,
    this.rowid = const Value.absent(),
  }) : groupId = Value(groupId),
       epoch = Value(epoch),
       keyId = Value(keyId),
       memberDeviceId = Value(memberDeviceId),
       ciphertext = Value(ciphertext),
       createdAt = Value(createdAt);
  static Insertable<ChatGroupKeyEnvelopeRow> custom({
    Expression<String>? groupId,
    Expression<int>? epoch,
    Expression<String>? keyId,
    Expression<String>? memberDeviceId,
    Expression<String>? x25519PublicKey,
    Expression<String>? ephemeralPublicKey,
    Expression<String>? nonce,
    Expression<String>? ciphertext,
    Expression<String>? signature,
    Expression<DateTime>? createdAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (groupId != null) 'group_id': groupId,
      if (epoch != null) 'epoch': epoch,
      if (keyId != null) 'key_id': keyId,
      if (memberDeviceId != null) 'member_device_id': memberDeviceId,
      if (x25519PublicKey != null) 'x25519_public_key': x25519PublicKey,
      if (ephemeralPublicKey != null)
        'ephemeral_public_key': ephemeralPublicKey,
      if (nonce != null) 'nonce': nonce,
      if (ciphertext != null) 'ciphertext': ciphertext,
      if (signature != null) 'signature': signature,
      if (createdAt != null) 'created_at': createdAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChatGroupKeyEnvelopesCompanion copyWith({
    Value<String>? groupId,
    Value<int>? epoch,
    Value<String>? keyId,
    Value<String>? memberDeviceId,
    Value<String>? x25519PublicKey,
    Value<String>? ephemeralPublicKey,
    Value<String>? nonce,
    Value<String>? ciphertext,
    Value<String>? signature,
    Value<DateTime>? createdAt,
    Value<int>? rowid,
  }) {
    return ChatGroupKeyEnvelopesCompanion(
      groupId: groupId ?? this.groupId,
      epoch: epoch ?? this.epoch,
      keyId: keyId ?? this.keyId,
      memberDeviceId: memberDeviceId ?? this.memberDeviceId,
      x25519PublicKey: x25519PublicKey ?? this.x25519PublicKey,
      ephemeralPublicKey: ephemeralPublicKey ?? this.ephemeralPublicKey,
      nonce: nonce ?? this.nonce,
      ciphertext: ciphertext ?? this.ciphertext,
      signature: signature ?? this.signature,
      createdAt: createdAt ?? this.createdAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (groupId.present) {
      map['group_id'] = Variable<String>(groupId.value);
    }
    if (epoch.present) {
      map['epoch'] = Variable<int>(epoch.value);
    }
    if (keyId.present) {
      map['key_id'] = Variable<String>(keyId.value);
    }
    if (memberDeviceId.present) {
      map['member_device_id'] = Variable<String>(memberDeviceId.value);
    }
    if (x25519PublicKey.present) {
      map['x25519_public_key'] = Variable<String>(x25519PublicKey.value);
    }
    if (ephemeralPublicKey.present) {
      map['ephemeral_public_key'] = Variable<String>(ephemeralPublicKey.value);
    }
    if (nonce.present) {
      map['nonce'] = Variable<String>(nonce.value);
    }
    if (ciphertext.present) {
      map['ciphertext'] = Variable<String>(ciphertext.value);
    }
    if (signature.present) {
      map['signature'] = Variable<String>(signature.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChatGroupKeyEnvelopesCompanion(')
          ..write('groupId: $groupId, ')
          ..write('epoch: $epoch, ')
          ..write('keyId: $keyId, ')
          ..write('memberDeviceId: $memberDeviceId, ')
          ..write('x25519PublicKey: $x25519PublicKey, ')
          ..write('ephemeralPublicKey: $ephemeralPublicKey, ')
          ..write('nonce: $nonce, ')
          ..write('ciphertext: $ciphertext, ')
          ..write('signature: $signature, ')
          ..write('createdAt: $createdAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $PairedDevicesTable pairedDevices = $PairedDevicesTable(this);
  late final $SyncRulesTable syncRules = $SyncRulesTable(this);
  late final $FileIndexTable fileIndex = $FileIndexTable(this);
  late final $SyncLogsTable syncLogs = $SyncLogsTable(this);
  late final $PasswordEntriesTable passwordEntries = $PasswordEntriesTable(
    this,
  );
  late final $TrustedNetworksTable trustedNetworks = $TrustedNetworksTable(
    this,
  );
  late final $AppSettingsTable appSettings = $AppSettingsTable(this);
  late final $IgnorePatternsTable ignorePatterns = $IgnorePatternsTable(this);
  late final $ContactRecordsTable contactRecords = $ContactRecordsTable(this);
  late final $KeyValueStoreTable keyValueStore = $KeyValueStoreTable(this);
  late final $PasswordHistoriesTable passwordHistories =
      $PasswordHistoriesTable(this);
  late final $ChatMessagesTable chatMessages = $ChatMessagesTable(this);
  late final $ChatThreadPinsTable chatThreadPins = $ChatThreadPinsTable(this);
  late final $TotpEntriesTable totpEntries = $TotpEntriesTable(this);
  late final $PasskeyEntriesTable passkeyEntries = $PasskeyEntriesTable(this);
  late final $VaultNotesTable vaultNotes = $VaultNotesTable(this);
  late final $VaultNoteAttachmentsTable vaultNoteAttachments =
      $VaultNoteAttachmentsTable(this);
  late final $RemoteQueueEntriesTable remoteQueueEntries =
      $RemoteQueueEntriesTable(this);
  late final $NotificationEntriesTable notificationEntries =
      $NotificationEntriesTable(this);
  late final $TransferHistoryTable transferHistory = $TransferHistoryTable(
    this,
  );
  late final $ChatMessageHistoriesTable chatMessageHistories =
      $ChatMessageHistoriesTable(this);
  late final $ChatGroupKeyEnvelopesTable chatGroupKeyEnvelopes =
      $ChatGroupKeyEnvelopesTable(this);
  late final Index idxFileIndexRelCat = Index(
    'idx_file_index_rel_cat',
    'CREATE INDEX idx_file_index_rel_cat ON file_index (relative_path, category)',
  );
  late final Index idxFileIndexState = Index(
    'idx_file_index_state',
    'CREATE INDEX idx_file_index_state ON file_index (sync_state)',
  );
  late final Index idxSyncLogsTimestamp = Index(
    'idx_sync_logs_timestamp',
    'CREATE INDEX idx_sync_logs_timestamp ON sync_logs (timestamp)',
  );
  late final Index idxChatMessagesPeerSent = Index(
    'idx_chat_messages_peer_sent',
    'CREATE INDEX idx_chat_messages_peer_sent ON chat_messages (peer_id, sent_at)',
  );
  late final Index idxChatMessagesGroupSent = Index(
    'idx_chat_messages_group_sent',
    'CREATE INDEX idx_chat_messages_group_sent ON chat_messages (group_id, sent_at)',
  );
  late final Index idxChatMessagesPinned = Index(
    'idx_chat_messages_pinned',
    'CREATE INDEX idx_chat_messages_pinned ON chat_messages (is_pinned, sent_at)',
  );
  late final Index idxChatMessagesKindSent = Index(
    'idx_chat_messages_kind_sent',
    'CREATE INDEX idx_chat_messages_kind_sent ON chat_messages (kind, sent_at)',
  );
  late final Index idxChatMessagesSentId = Index(
    'idx_chat_messages_sent_id',
    'CREATE INDEX idx_chat_messages_sent_id ON chat_messages (sent_at, id)',
  );
  late final Index idxTransferHistoryUpdated = Index(
    'idx_transfer_history_updated',
    'CREATE INDEX idx_transfer_history_updated ON transfer_history (updated_at)',
  );
  late final Index idxTransferHistoryStatus = Index(
    'idx_transfer_history_status',
    'CREATE INDEX idx_transfer_history_status ON transfer_history (status)',
  );
  late final Index idxChatHistoryMessage = Index(
    'idx_chat_history_message',
    'CREATE INDEX idx_chat_history_message ON chat_message_histories (message_id, timestamp)',
  );
  late final Index idxGroupKeysGroup = Index(
    'idx_group_keys_group',
    'CREATE INDEX idx_group_keys_group ON chat_group_key_envelopes (group_id, epoch)',
  );
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    pairedDevices,
    syncRules,
    fileIndex,
    syncLogs,
    passwordEntries,
    trustedNetworks,
    appSettings,
    ignorePatterns,
    contactRecords,
    keyValueStore,
    passwordHistories,
    chatMessages,
    chatThreadPins,
    totpEntries,
    passkeyEntries,
    vaultNotes,
    vaultNoteAttachments,
    remoteQueueEntries,
    notificationEntries,
    transferHistory,
    chatMessageHistories,
    chatGroupKeyEnvelopes,
    idxFileIndexRelCat,
    idxFileIndexState,
    idxSyncLogsTimestamp,
    idxChatMessagesPeerSent,
    idxChatMessagesGroupSent,
    idxChatMessagesPinned,
    idxChatMessagesKindSent,
    idxChatMessagesSentId,
    idxTransferHistoryUpdated,
    idxTransferHistoryStatus,
    idxChatHistoryMessage,
    idxGroupKeysGroup,
  ];
}

typedef $$PairedDevicesTableCreateCompanionBuilder =
    PairedDevicesCompanion Function({
      Value<int> id,
      required String name,
      required String platform,
      required String publicKey,
      Value<String> lastIp,
      Value<int> port,
      required DateTime pairedAt,
      Value<DateTime?> lastSyncAt,
      Value<String> x25519PublicKey,
      Value<String> role,
      Value<String> groupLabel,
      Value<String> keyId,
      Value<String> networkPolicy,
      Value<DateTime?> revokedAt,
      Value<DateTime?> lastSeenAt,
      Value<String> lastRoute,
    });
typedef $$PairedDevicesTableUpdateCompanionBuilder =
    PairedDevicesCompanion Function({
      Value<int> id,
      Value<String> name,
      Value<String> platform,
      Value<String> publicKey,
      Value<String> lastIp,
      Value<int> port,
      Value<DateTime> pairedAt,
      Value<DateTime?> lastSyncAt,
      Value<String> x25519PublicKey,
      Value<String> role,
      Value<String> groupLabel,
      Value<String> keyId,
      Value<String> networkPolicy,
      Value<DateTime?> revokedAt,
      Value<DateTime?> lastSeenAt,
      Value<String> lastRoute,
    });

class $$PairedDevicesTableFilterComposer
    extends Composer<_$AppDatabase, $PairedDevicesTable> {
  $$PairedDevicesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get platform => $composableBuilder(
    column: $table.platform,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get publicKey => $composableBuilder(
    column: $table.publicKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastIp => $composableBuilder(
    column: $table.lastIp,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get port => $composableBuilder(
    column: $table.port,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get pairedAt => $composableBuilder(
    column: $table.pairedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get lastSyncAt => $composableBuilder(
    column: $table.lastSyncAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get role => $composableBuilder(
    column: $table.role,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get groupLabel => $composableBuilder(
    column: $table.groupLabel,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get keyId => $composableBuilder(
    column: $table.keyId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get networkPolicy => $composableBuilder(
    column: $table.networkPolicy,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get revokedAt => $composableBuilder(
    column: $table.revokedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get lastSeenAt => $composableBuilder(
    column: $table.lastSeenAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastRoute => $composableBuilder(
    column: $table.lastRoute,
    builder: (column) => ColumnFilters(column),
  );
}

class $$PairedDevicesTableOrderingComposer
    extends Composer<_$AppDatabase, $PairedDevicesTable> {
  $$PairedDevicesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get platform => $composableBuilder(
    column: $table.platform,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get publicKey => $composableBuilder(
    column: $table.publicKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastIp => $composableBuilder(
    column: $table.lastIp,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get port => $composableBuilder(
    column: $table.port,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get pairedAt => $composableBuilder(
    column: $table.pairedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get lastSyncAt => $composableBuilder(
    column: $table.lastSyncAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get role => $composableBuilder(
    column: $table.role,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get groupLabel => $composableBuilder(
    column: $table.groupLabel,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get keyId => $composableBuilder(
    column: $table.keyId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get networkPolicy => $composableBuilder(
    column: $table.networkPolicy,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get revokedAt => $composableBuilder(
    column: $table.revokedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get lastSeenAt => $composableBuilder(
    column: $table.lastSeenAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastRoute => $composableBuilder(
    column: $table.lastRoute,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$PairedDevicesTableAnnotationComposer
    extends Composer<_$AppDatabase, $PairedDevicesTable> {
  $$PairedDevicesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get platform =>
      $composableBuilder(column: $table.platform, builder: (column) => column);

  GeneratedColumn<String> get publicKey =>
      $composableBuilder(column: $table.publicKey, builder: (column) => column);

  GeneratedColumn<String> get lastIp =>
      $composableBuilder(column: $table.lastIp, builder: (column) => column);

  GeneratedColumn<int> get port =>
      $composableBuilder(column: $table.port, builder: (column) => column);

  GeneratedColumn<DateTime> get pairedAt =>
      $composableBuilder(column: $table.pairedAt, builder: (column) => column);

  GeneratedColumn<DateTime> get lastSyncAt => $composableBuilder(
    column: $table.lastSyncAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => column,
  );

  GeneratedColumn<String> get role =>
      $composableBuilder(column: $table.role, builder: (column) => column);

  GeneratedColumn<String> get groupLabel => $composableBuilder(
    column: $table.groupLabel,
    builder: (column) => column,
  );

  GeneratedColumn<String> get keyId =>
      $composableBuilder(column: $table.keyId, builder: (column) => column);

  GeneratedColumn<String> get networkPolicy => $composableBuilder(
    column: $table.networkPolicy,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get revokedAt =>
      $composableBuilder(column: $table.revokedAt, builder: (column) => column);

  GeneratedColumn<DateTime> get lastSeenAt => $composableBuilder(
    column: $table.lastSeenAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get lastRoute =>
      $composableBuilder(column: $table.lastRoute, builder: (column) => column);
}

class $$PairedDevicesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $PairedDevicesTable,
          PairedDevice,
          $$PairedDevicesTableFilterComposer,
          $$PairedDevicesTableOrderingComposer,
          $$PairedDevicesTableAnnotationComposer,
          $$PairedDevicesTableCreateCompanionBuilder,
          $$PairedDevicesTableUpdateCompanionBuilder,
          (
            PairedDevice,
            BaseReferences<_$AppDatabase, $PairedDevicesTable, PairedDevice>,
          ),
          PairedDevice,
          PrefetchHooks Function()
        > {
  $$PairedDevicesTableTableManager(_$AppDatabase db, $PairedDevicesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PairedDevicesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PairedDevicesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PairedDevicesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> platform = const Value.absent(),
                Value<String> publicKey = const Value.absent(),
                Value<String> lastIp = const Value.absent(),
                Value<int> port = const Value.absent(),
                Value<DateTime> pairedAt = const Value.absent(),
                Value<DateTime?> lastSyncAt = const Value.absent(),
                Value<String> x25519PublicKey = const Value.absent(),
                Value<String> role = const Value.absent(),
                Value<String> groupLabel = const Value.absent(),
                Value<String> keyId = const Value.absent(),
                Value<String> networkPolicy = const Value.absent(),
                Value<DateTime?> revokedAt = const Value.absent(),
                Value<DateTime?> lastSeenAt = const Value.absent(),
                Value<String> lastRoute = const Value.absent(),
              }) => PairedDevicesCompanion(
                id: id,
                name: name,
                platform: platform,
                publicKey: publicKey,
                lastIp: lastIp,
                port: port,
                pairedAt: pairedAt,
                lastSyncAt: lastSyncAt,
                x25519PublicKey: x25519PublicKey,
                role: role,
                groupLabel: groupLabel,
                keyId: keyId,
                networkPolicy: networkPolicy,
                revokedAt: revokedAt,
                lastSeenAt: lastSeenAt,
                lastRoute: lastRoute,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String name,
                required String platform,
                required String publicKey,
                Value<String> lastIp = const Value.absent(),
                Value<int> port = const Value.absent(),
                required DateTime pairedAt,
                Value<DateTime?> lastSyncAt = const Value.absent(),
                Value<String> x25519PublicKey = const Value.absent(),
                Value<String> role = const Value.absent(),
                Value<String> groupLabel = const Value.absent(),
                Value<String> keyId = const Value.absent(),
                Value<String> networkPolicy = const Value.absent(),
                Value<DateTime?> revokedAt = const Value.absent(),
                Value<DateTime?> lastSeenAt = const Value.absent(),
                Value<String> lastRoute = const Value.absent(),
              }) => PairedDevicesCompanion.insert(
                id: id,
                name: name,
                platform: platform,
                publicKey: publicKey,
                lastIp: lastIp,
                port: port,
                pairedAt: pairedAt,
                lastSyncAt: lastSyncAt,
                x25519PublicKey: x25519PublicKey,
                role: role,
                groupLabel: groupLabel,
                keyId: keyId,
                networkPolicy: networkPolicy,
                revokedAt: revokedAt,
                lastSeenAt: lastSeenAt,
                lastRoute: lastRoute,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$PairedDevicesTable, PairedDevice>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $PairedDevicesTable,
                    PairedDevice
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$PairedDevicesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $PairedDevicesTable,
      PairedDevice,
      $$PairedDevicesTableFilterComposer,
      $$PairedDevicesTableOrderingComposer,
      $$PairedDevicesTableAnnotationComposer,
      $$PairedDevicesTableCreateCompanionBuilder,
      $$PairedDevicesTableUpdateCompanionBuilder,
      (
        PairedDevice,
        BaseReferences<_$AppDatabase, $PairedDevicesTable, PairedDevice>,
      ),
      PairedDevice,
      PrefetchHooks Function()
    >;
typedef $$SyncRulesTableCreateCompanionBuilder = SyncRulesCompanion Function({
  Value<int> id,
  required String category,
  Value<String> sourcePath,
  Value<String> targetSubpath,
  Value<String> direction,
  Value<bool> enabled,
  Value<bool> syncDeletions,
});
typedef $$SyncRulesTableUpdateCompanionBuilder = SyncRulesCompanion Function({
  Value<int> id,
  Value<String> category,
  Value<String> sourcePath,
  Value<String> targetSubpath,
  Value<String> direction,
  Value<bool> enabled,
  Value<bool> syncDeletions,
});

class $$SyncRulesTableFilterComposer
    extends Composer<_$AppDatabase, $SyncRulesTable> {
  $$SyncRulesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get targetSubpath => $composableBuilder(
    column: $table.targetSubpath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get direction => $composableBuilder(
    column: $table.direction,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get syncDeletions => $composableBuilder(
    column: $table.syncDeletions,
    builder: (column) => ColumnFilters(column),
  );
}

class $$SyncRulesTableOrderingComposer
    extends Composer<_$AppDatabase, $SyncRulesTable> {
  $$SyncRulesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get targetSubpath => $composableBuilder(
    column: $table.targetSubpath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get direction => $composableBuilder(
    column: $table.direction,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get syncDeletions => $composableBuilder(
    column: $table.syncDeletions,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$SyncRulesTableAnnotationComposer
    extends Composer<_$AppDatabase, $SyncRulesTable> {
  $$SyncRulesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get targetSubpath => $composableBuilder(
    column: $table.targetSubpath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get direction =>
      $composableBuilder(column: $table.direction, builder: (column) => column);

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);

  GeneratedColumn<bool> get syncDeletions => $composableBuilder(
    column: $table.syncDeletions,
    builder: (column) => column,
  );
}

class $$SyncRulesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $SyncRulesTable,
          SyncRule,
          $$SyncRulesTableFilterComposer,
          $$SyncRulesTableOrderingComposer,
          $$SyncRulesTableAnnotationComposer,
          $$SyncRulesTableCreateCompanionBuilder,
          $$SyncRulesTableUpdateCompanionBuilder,
          (SyncRule, BaseReferences<_$AppDatabase, $SyncRulesTable, SyncRule>),
          SyncRule,
          PrefetchHooks Function()
        > {
  $$SyncRulesTableTableManager(_$AppDatabase db, $SyncRulesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SyncRulesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SyncRulesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SyncRulesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> sourcePath = const Value.absent(),
                Value<String> targetSubpath = const Value.absent(),
                Value<String> direction = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<bool> syncDeletions = const Value.absent(),
              }) => SyncRulesCompanion(
                id: id,
                category: category,
                sourcePath: sourcePath,
                targetSubpath: targetSubpath,
                direction: direction,
                enabled: enabled,
                syncDeletions: syncDeletions,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String category,
                Value<String> sourcePath = const Value.absent(),
                Value<String> targetSubpath = const Value.absent(),
                Value<String> direction = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<bool> syncDeletions = const Value.absent(),
              }) => SyncRulesCompanion.insert(
                id: id,
                category: category,
                sourcePath: sourcePath,
                targetSubpath: targetSubpath,
                direction: direction,
                enabled: enabled,
                syncDeletions: syncDeletions,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$SyncRulesTable, SyncRule>(table),
                  BaseReferences<_$AppDatabase, $SyncRulesTable, SyncRule>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$SyncRulesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $SyncRulesTable,
      SyncRule,
      $$SyncRulesTableFilterComposer,
      $$SyncRulesTableOrderingComposer,
      $$SyncRulesTableAnnotationComposer,
      $$SyncRulesTableCreateCompanionBuilder,
      $$SyncRulesTableUpdateCompanionBuilder,
      (SyncRule, BaseReferences<_$AppDatabase, $SyncRulesTable, SyncRule>),
      SyncRule,
      PrefetchHooks Function()
    >;
typedef $$FileIndexTableCreateCompanionBuilder = FileIndexCompanion Function({
  Value<int> id,
  required String relativePath,
  required String absolutePath,
  required String category,
  Value<int> size,
  required DateTime modifiedAt,
  Value<String> sha256,
  Value<String> syncState,
  Value<DateTime?> lastSyncedAt,
  Value<String?> originalRelativePath,
});
typedef $$FileIndexTableUpdateCompanionBuilder = FileIndexCompanion Function({
  Value<int> id,
  Value<String> relativePath,
  Value<String> absolutePath,
  Value<String> category,
  Value<int> size,
  Value<DateTime> modifiedAt,
  Value<String> sha256,
  Value<String> syncState,
  Value<DateTime?> lastSyncedAt,
  Value<String?> originalRelativePath,
});

class $$FileIndexTableFilterComposer
    extends Composer<_$AppDatabase, $FileIndexTable> {
  $$FileIndexTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get absolutePath => $composableBuilder(
    column: $table.absolutePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get modifiedAt => $composableBuilder(
    column: $table.modifiedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get syncState => $composableBuilder(
    column: $table.syncState,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get lastSyncedAt => $composableBuilder(
    column: $table.lastSyncedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get originalRelativePath => $composableBuilder(
    column: $table.originalRelativePath,
    builder: (column) => ColumnFilters(column),
  );
}

class $$FileIndexTableOrderingComposer
    extends Composer<_$AppDatabase, $FileIndexTable> {
  $$FileIndexTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get absolutePath => $composableBuilder(
    column: $table.absolutePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get modifiedAt => $composableBuilder(
    column: $table.modifiedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get syncState => $composableBuilder(
    column: $table.syncState,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get lastSyncedAt => $composableBuilder(
    column: $table.lastSyncedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get originalRelativePath => $composableBuilder(
    column: $table.originalRelativePath,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$FileIndexTableAnnotationComposer
    extends Composer<_$AppDatabase, $FileIndexTable> {
  $$FileIndexTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get absolutePath => $composableBuilder(
    column: $table.absolutePath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<int> get size =>
      $composableBuilder(column: $table.size, builder: (column) => column);

  GeneratedColumn<DateTime> get modifiedAt => $composableBuilder(
    column: $table.modifiedAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get sha256 =>
      $composableBuilder(column: $table.sha256, builder: (column) => column);

  GeneratedColumn<String> get syncState =>
      $composableBuilder(column: $table.syncState, builder: (column) => column);

  GeneratedColumn<DateTime> get lastSyncedAt => $composableBuilder(
    column: $table.lastSyncedAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get originalRelativePath => $composableBuilder(
    column: $table.originalRelativePath,
    builder: (column) => column,
  );
}

class $$FileIndexTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $FileIndexTable,
          FileIndexEntry,
          $$FileIndexTableFilterComposer,
          $$FileIndexTableOrderingComposer,
          $$FileIndexTableAnnotationComposer,
          $$FileIndexTableCreateCompanionBuilder,
          $$FileIndexTableUpdateCompanionBuilder,
          (
            FileIndexEntry,
            BaseReferences<_$AppDatabase, $FileIndexTable, FileIndexEntry>,
          ),
          FileIndexEntry,
          PrefetchHooks Function()
        > {
  $$FileIndexTableTableManager(_$AppDatabase db, $FileIndexTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$FileIndexTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$FileIndexTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$FileIndexTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> relativePath = const Value.absent(),
                Value<String> absolutePath = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<int> size = const Value.absent(),
                Value<DateTime> modifiedAt = const Value.absent(),
                Value<String> sha256 = const Value.absent(),
                Value<String> syncState = const Value.absent(),
                Value<DateTime?> lastSyncedAt = const Value.absent(),
                Value<String?> originalRelativePath = const Value.absent(),
              }) => FileIndexCompanion(
                id: id,
                relativePath: relativePath,
                absolutePath: absolutePath,
                category: category,
                size: size,
                modifiedAt: modifiedAt,
                sha256: sha256,
                syncState: syncState,
                lastSyncedAt: lastSyncedAt,
                originalRelativePath: originalRelativePath,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String relativePath,
                required String absolutePath,
                required String category,
                Value<int> size = const Value.absent(),
                required DateTime modifiedAt,
                Value<String> sha256 = const Value.absent(),
                Value<String> syncState = const Value.absent(),
                Value<DateTime?> lastSyncedAt = const Value.absent(),
                Value<String?> originalRelativePath = const Value.absent(),
              }) => FileIndexCompanion.insert(
                id: id,
                relativePath: relativePath,
                absolutePath: absolutePath,
                category: category,
                size: size,
                modifiedAt: modifiedAt,
                sha256: sha256,
                syncState: syncState,
                lastSyncedAt: lastSyncedAt,
                originalRelativePath: originalRelativePath,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$FileIndexTable, FileIndexEntry>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $FileIndexTable,
                    FileIndexEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$FileIndexTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $FileIndexTable,
      FileIndexEntry,
      $$FileIndexTableFilterComposer,
      $$FileIndexTableOrderingComposer,
      $$FileIndexTableAnnotationComposer,
      $$FileIndexTableCreateCompanionBuilder,
      $$FileIndexTableUpdateCompanionBuilder,
      (
        FileIndexEntry,
        BaseReferences<_$AppDatabase, $FileIndexTable, FileIndexEntry>,
      ),
      FileIndexEntry,
      PrefetchHooks Function()
    >;
typedef $$SyncLogsTableCreateCompanionBuilder = SyncLogsCompanion Function({
  Value<int> id,
  required DateTime timestamp,
  required String category,
  required String fileName,
  required String direction,
  required String status,
  required String message,
});
typedef $$SyncLogsTableUpdateCompanionBuilder = SyncLogsCompanion Function({
  Value<int> id,
  Value<DateTime> timestamp,
  Value<String> category,
  Value<String> fileName,
  Value<String> direction,
  Value<String> status,
  Value<String> message,
});

class $$SyncLogsTableFilterComposer
    extends Composer<_$AppDatabase, $SyncLogsTable> {
  $$SyncLogsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get timestamp => $composableBuilder(
    column: $table.timestamp,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get fileName => $composableBuilder(
    column: $table.fileName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get direction => $composableBuilder(
    column: $table.direction,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get message => $composableBuilder(
    column: $table.message,
    builder: (column) => ColumnFilters(column),
  );
}

class $$SyncLogsTableOrderingComposer
    extends Composer<_$AppDatabase, $SyncLogsTable> {
  $$SyncLogsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get timestamp => $composableBuilder(
    column: $table.timestamp,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get fileName => $composableBuilder(
    column: $table.fileName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get direction => $composableBuilder(
    column: $table.direction,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get message => $composableBuilder(
    column: $table.message,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$SyncLogsTableAnnotationComposer
    extends Composer<_$AppDatabase, $SyncLogsTable> {
  $$SyncLogsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<DateTime> get timestamp =>
      $composableBuilder(column: $table.timestamp, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<String> get fileName =>
      $composableBuilder(column: $table.fileName, builder: (column) => column);

  GeneratedColumn<String> get direction =>
      $composableBuilder(column: $table.direction, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get message =>
      $composableBuilder(column: $table.message, builder: (column) => column);
}

class $$SyncLogsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $SyncLogsTable,
          SyncLogEntry,
          $$SyncLogsTableFilterComposer,
          $$SyncLogsTableOrderingComposer,
          $$SyncLogsTableAnnotationComposer,
          $$SyncLogsTableCreateCompanionBuilder,
          $$SyncLogsTableUpdateCompanionBuilder,
          (
            SyncLogEntry,
            BaseReferences<_$AppDatabase, $SyncLogsTable, SyncLogEntry>,
          ),
          SyncLogEntry,
          PrefetchHooks Function()
        > {
  $$SyncLogsTableTableManager(_$AppDatabase db, $SyncLogsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SyncLogsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SyncLogsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SyncLogsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<DateTime> timestamp = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> fileName = const Value.absent(),
                Value<String> direction = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> message = const Value.absent(),
              }) => SyncLogsCompanion(
                id: id,
                timestamp: timestamp,
                category: category,
                fileName: fileName,
                direction: direction,
                status: status,
                message: message,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required DateTime timestamp,
                required String category,
                required String fileName,
                required String direction,
                required String status,
                required String message,
              }) => SyncLogsCompanion.insert(
                id: id,
                timestamp: timestamp,
                category: category,
                fileName: fileName,
                direction: direction,
                status: status,
                message: message,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$SyncLogsTable, SyncLogEntry>(table),
                  BaseReferences<_$AppDatabase, $SyncLogsTable, SyncLogEntry>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$SyncLogsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $SyncLogsTable,
      SyncLogEntry,
      $$SyncLogsTableFilterComposer,
      $$SyncLogsTableOrderingComposer,
      $$SyncLogsTableAnnotationComposer,
      $$SyncLogsTableCreateCompanionBuilder,
      $$SyncLogsTableUpdateCompanionBuilder,
      (
        SyncLogEntry,
        BaseReferences<_$AppDatabase, $SyncLogsTable, SyncLogEntry>,
      ),
      SyncLogEntry,
      PrefetchHooks Function()
    >;
typedef $$PasswordEntriesTableCreateCompanionBuilder =
    PasswordEntriesCompanion Function({
      required String id,
      Value<String> title,
      Value<String> username,
      Value<String> encryptedPassword,
      Value<String> url,
      Value<String> notes,
      Value<String> category,
      Value<String> tags,
      Value<bool> isFavorite,
      required DateTime updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });
typedef $$PasswordEntriesTableUpdateCompanionBuilder =
    PasswordEntriesCompanion Function({
      Value<String> id,
      Value<String> title,
      Value<String> username,
      Value<String> encryptedPassword,
      Value<String> url,
      Value<String> notes,
      Value<String> category,
      Value<String> tags,
      Value<bool> isFavorite,
      Value<DateTime> updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });

class $$PasswordEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $PasswordEntriesTable> {
  $$PasswordEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get username => $composableBuilder(
    column: $table.username,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get url => $composableBuilder(
    column: $table.url,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get notes => $composableBuilder(
    column: $table.notes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get tags => $composableBuilder(
    column: $table.tags,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnFilters(column),
  );
}

class $$PasswordEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $PasswordEntriesTable> {
  $$PasswordEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get username => $composableBuilder(
    column: $table.username,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get url => $composableBuilder(
    column: $table.url,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get notes => $composableBuilder(
    column: $table.notes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get tags => $composableBuilder(
    column: $table.tags,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$PasswordEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $PasswordEntriesTable> {
  $$PasswordEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get username =>
      $composableBuilder(column: $table.username, builder: (column) => column);

  GeneratedColumn<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => column,
  );

  GeneratedColumn<String> get url =>
      $composableBuilder(column: $table.url, builder: (column) => column);

  GeneratedColumn<String> get notes =>
      $composableBuilder(column: $table.notes, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<String> get tags =>
      $composableBuilder(column: $table.tags, builder: (column) => column);

  GeneratedColumn<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<bool> get isDeleted =>
      $composableBuilder(column: $table.isDeleted, builder: (column) => column);
}

class $$PasswordEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $PasswordEntriesTable,
          PasswordEntry,
          $$PasswordEntriesTableFilterComposer,
          $$PasswordEntriesTableOrderingComposer,
          $$PasswordEntriesTableAnnotationComposer,
          $$PasswordEntriesTableCreateCompanionBuilder,
          $$PasswordEntriesTableUpdateCompanionBuilder,
          (
            PasswordEntry,
            BaseReferences<_$AppDatabase, $PasswordEntriesTable, PasswordEntry>,
          ),
          PasswordEntry,
          PrefetchHooks Function()
        > {
  $$PasswordEntriesTableTableManager(
    _$AppDatabase db,
    $PasswordEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PasswordEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PasswordEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PasswordEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> username = const Value.absent(),
                Value<String> encryptedPassword = const Value.absent(),
                Value<String> url = const Value.absent(),
                Value<String> notes = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> tags = const Value.absent(),
                Value<bool> isFavorite = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => PasswordEntriesCompanion(
                id: id,
                title: title,
                username: username,
                encryptedPassword: encryptedPassword,
                url: url,
                notes: notes,
                category: category,
                tags: tags,
                isFavorite: isFavorite,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> title = const Value.absent(),
                Value<String> username = const Value.absent(),
                Value<String> encryptedPassword = const Value.absent(),
                Value<String> url = const Value.absent(),
                Value<String> notes = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> tags = const Value.absent(),
                Value<bool> isFavorite = const Value.absent(),
                required DateTime updatedAt,
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => PasswordEntriesCompanion.insert(
                id: id,
                title: title,
                username: username,
                encryptedPassword: encryptedPassword,
                url: url,
                notes: notes,
                category: category,
                tags: tags,
                isFavorite: isFavorite,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$PasswordEntriesTable, PasswordEntry>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $PasswordEntriesTable,
                    PasswordEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$PasswordEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $PasswordEntriesTable,
      PasswordEntry,
      $$PasswordEntriesTableFilterComposer,
      $$PasswordEntriesTableOrderingComposer,
      $$PasswordEntriesTableAnnotationComposer,
      $$PasswordEntriesTableCreateCompanionBuilder,
      $$PasswordEntriesTableUpdateCompanionBuilder,
      (
        PasswordEntry,
        BaseReferences<_$AppDatabase, $PasswordEntriesTable, PasswordEntry>,
      ),
      PasswordEntry,
      PrefetchHooks Function()
    >;
typedef $$TrustedNetworksTableCreateCompanionBuilder =
    TrustedNetworksCompanion Function({
      Value<int> id,
      required String ssid,
      Value<String> bssid,
    });
typedef $$TrustedNetworksTableUpdateCompanionBuilder =
    TrustedNetworksCompanion Function({
      Value<int> id,
      Value<String> ssid,
      Value<String> bssid,
    });

class $$TrustedNetworksTableFilterComposer
    extends Composer<_$AppDatabase, $TrustedNetworksTable> {
  $$TrustedNetworksTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get ssid => $composableBuilder(
    column: $table.ssid,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get bssid => $composableBuilder(
    column: $table.bssid,
    builder: (column) => ColumnFilters(column),
  );
}

class $$TrustedNetworksTableOrderingComposer
    extends Composer<_$AppDatabase, $TrustedNetworksTable> {
  $$TrustedNetworksTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get ssid => $composableBuilder(
    column: $table.ssid,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get bssid => $composableBuilder(
    column: $table.bssid,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$TrustedNetworksTableAnnotationComposer
    extends Composer<_$AppDatabase, $TrustedNetworksTable> {
  $$TrustedNetworksTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get ssid =>
      $composableBuilder(column: $table.ssid, builder: (column) => column);

  GeneratedColumn<String> get bssid =>
      $composableBuilder(column: $table.bssid, builder: (column) => column);
}

class $$TrustedNetworksTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $TrustedNetworksTable,
          TrustedNetwork,
          $$TrustedNetworksTableFilterComposer,
          $$TrustedNetworksTableOrderingComposer,
          $$TrustedNetworksTableAnnotationComposer,
          $$TrustedNetworksTableCreateCompanionBuilder,
          $$TrustedNetworksTableUpdateCompanionBuilder,
          (
            TrustedNetwork,
            BaseReferences<
              _$AppDatabase,
              $TrustedNetworksTable,
              TrustedNetwork
            >,
          ),
          TrustedNetwork,
          PrefetchHooks Function()
        > {
  $$TrustedNetworksTableTableManager(
    _$AppDatabase db,
    $TrustedNetworksTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$TrustedNetworksTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$TrustedNetworksTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$TrustedNetworksTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<int> id = const Value.absent(),
            Value<String> ssid = const Value.absent(),
            Value<String> bssid = const Value.absent(),
          }) => TrustedNetworksCompanion(id: id, ssid: ssid, bssid: bssid),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String ssid,
                Value<String> bssid = const Value.absent(),
              }) => TrustedNetworksCompanion.insert(
                id: id,
                ssid: ssid,
                bssid: bssid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$TrustedNetworksTable, TrustedNetwork>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $TrustedNetworksTable,
                    TrustedNetwork
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$TrustedNetworksTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $TrustedNetworksTable,
      TrustedNetwork,
      $$TrustedNetworksTableFilterComposer,
      $$TrustedNetworksTableOrderingComposer,
      $$TrustedNetworksTableAnnotationComposer,
      $$TrustedNetworksTableCreateCompanionBuilder,
      $$TrustedNetworksTableUpdateCompanionBuilder,
      (
        TrustedNetwork,
        BaseReferences<_$AppDatabase, $TrustedNetworksTable, TrustedNetwork>,
      ),
      TrustedNetwork,
      PrefetchHooks Function()
    >;
typedef $$AppSettingsTableCreateCompanionBuilder =
    AppSettingsCompanion Function({
      Value<int> id,
      Value<int> batteryThreshold,
      Value<bool> syncVideoOnlyWhileCharging,
      Value<int> diskSpaceThresholdMb,
      Value<int> bandwidthLimitMbPerSec,
      Value<int> trashRetentionDays,
      Value<int> clipboardAutoClearSeconds,
      Value<int> parallelTransfers,
    });
typedef $$AppSettingsTableUpdateCompanionBuilder =
    AppSettingsCompanion Function({
      Value<int> id,
      Value<int> batteryThreshold,
      Value<bool> syncVideoOnlyWhileCharging,
      Value<int> diskSpaceThresholdMb,
      Value<int> bandwidthLimitMbPerSec,
      Value<int> trashRetentionDays,
      Value<int> clipboardAutoClearSeconds,
      Value<int> parallelTransfers,
    });

class $$AppSettingsTableFilterComposer
    extends Composer<_$AppDatabase, $AppSettingsTable> {
  $$AppSettingsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get batteryThreshold => $composableBuilder(
    column: $table.batteryThreshold,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get syncVideoOnlyWhileCharging => $composableBuilder(
    column: $table.syncVideoOnlyWhileCharging,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get diskSpaceThresholdMb => $composableBuilder(
    column: $table.diskSpaceThresholdMb,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bandwidthLimitMbPerSec => $composableBuilder(
    column: $table.bandwidthLimitMbPerSec,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get trashRetentionDays => $composableBuilder(
    column: $table.trashRetentionDays,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get clipboardAutoClearSeconds => $composableBuilder(
    column: $table.clipboardAutoClearSeconds,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get parallelTransfers => $composableBuilder(
    column: $table.parallelTransfers,
    builder: (column) => ColumnFilters(column),
  );
}

class $$AppSettingsTableOrderingComposer
    extends Composer<_$AppDatabase, $AppSettingsTable> {
  $$AppSettingsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get batteryThreshold => $composableBuilder(
    column: $table.batteryThreshold,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get syncVideoOnlyWhileCharging => $composableBuilder(
    column: $table.syncVideoOnlyWhileCharging,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get diskSpaceThresholdMb => $composableBuilder(
    column: $table.diskSpaceThresholdMb,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bandwidthLimitMbPerSec => $composableBuilder(
    column: $table.bandwidthLimitMbPerSec,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get trashRetentionDays => $composableBuilder(
    column: $table.trashRetentionDays,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get clipboardAutoClearSeconds => $composableBuilder(
    column: $table.clipboardAutoClearSeconds,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get parallelTransfers => $composableBuilder(
    column: $table.parallelTransfers,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$AppSettingsTableAnnotationComposer
    extends Composer<_$AppDatabase, $AppSettingsTable> {
  $$AppSettingsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get batteryThreshold => $composableBuilder(
    column: $table.batteryThreshold,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get syncVideoOnlyWhileCharging => $composableBuilder(
    column: $table.syncVideoOnlyWhileCharging,
    builder: (column) => column,
  );

  GeneratedColumn<int> get diskSpaceThresholdMb => $composableBuilder(
    column: $table.diskSpaceThresholdMb,
    builder: (column) => column,
  );

  GeneratedColumn<int> get bandwidthLimitMbPerSec => $composableBuilder(
    column: $table.bandwidthLimitMbPerSec,
    builder: (column) => column,
  );

  GeneratedColumn<int> get trashRetentionDays => $composableBuilder(
    column: $table.trashRetentionDays,
    builder: (column) => column,
  );

  GeneratedColumn<int> get clipboardAutoClearSeconds => $composableBuilder(
    column: $table.clipboardAutoClearSeconds,
    builder: (column) => column,
  );

  GeneratedColumn<int> get parallelTransfers => $composableBuilder(
    column: $table.parallelTransfers,
    builder: (column) => column,
  );
}

class $$AppSettingsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $AppSettingsTable,
          AppSetting,
          $$AppSettingsTableFilterComposer,
          $$AppSettingsTableOrderingComposer,
          $$AppSettingsTableAnnotationComposer,
          $$AppSettingsTableCreateCompanionBuilder,
          $$AppSettingsTableUpdateCompanionBuilder,
          (
            AppSetting,
            BaseReferences<_$AppDatabase, $AppSettingsTable, AppSetting>,
          ),
          AppSetting,
          PrefetchHooks Function()
        > {
  $$AppSettingsTableTableManager(_$AppDatabase db, $AppSettingsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$AppSettingsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$AppSettingsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$AppSettingsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> batteryThreshold = const Value.absent(),
                Value<bool> syncVideoOnlyWhileCharging = const Value.absent(),
                Value<int> diskSpaceThresholdMb = const Value.absent(),
                Value<int> bandwidthLimitMbPerSec = const Value.absent(),
                Value<int> trashRetentionDays = const Value.absent(),
                Value<int> clipboardAutoClearSeconds = const Value.absent(),
                Value<int> parallelTransfers = const Value.absent(),
              }) => AppSettingsCompanion(
                id: id,
                batteryThreshold: batteryThreshold,
                syncVideoOnlyWhileCharging: syncVideoOnlyWhileCharging,
                diskSpaceThresholdMb: diskSpaceThresholdMb,
                bandwidthLimitMbPerSec: bandwidthLimitMbPerSec,
                trashRetentionDays: trashRetentionDays,
                clipboardAutoClearSeconds: clipboardAutoClearSeconds,
                parallelTransfers: parallelTransfers,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> batteryThreshold = const Value.absent(),
                Value<bool> syncVideoOnlyWhileCharging = const Value.absent(),
                Value<int> diskSpaceThresholdMb = const Value.absent(),
                Value<int> bandwidthLimitMbPerSec = const Value.absent(),
                Value<int> trashRetentionDays = const Value.absent(),
                Value<int> clipboardAutoClearSeconds = const Value.absent(),
                Value<int> parallelTransfers = const Value.absent(),
              }) => AppSettingsCompanion.insert(
                id: id,
                batteryThreshold: batteryThreshold,
                syncVideoOnlyWhileCharging: syncVideoOnlyWhileCharging,
                diskSpaceThresholdMb: diskSpaceThresholdMb,
                bandwidthLimitMbPerSec: bandwidthLimitMbPerSec,
                trashRetentionDays: trashRetentionDays,
                clipboardAutoClearSeconds: clipboardAutoClearSeconds,
                parallelTransfers: parallelTransfers,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$AppSettingsTable, AppSetting>(table),
                  BaseReferences<_$AppDatabase, $AppSettingsTable, AppSetting>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$AppSettingsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $AppSettingsTable,
      AppSetting,
      $$AppSettingsTableFilterComposer,
      $$AppSettingsTableOrderingComposer,
      $$AppSettingsTableAnnotationComposer,
      $$AppSettingsTableCreateCompanionBuilder,
      $$AppSettingsTableUpdateCompanionBuilder,
      (
        AppSetting,
        BaseReferences<_$AppDatabase, $AppSettingsTable, AppSetting>,
      ),
      AppSetting,
      PrefetchHooks Function()
    >;
typedef $$IgnorePatternsTableCreateCompanionBuilder =
    IgnorePatternsCompanion Function({
      Value<int> id,
      required String pattern,
      Value<bool> isDefault,
      Value<bool> enabled,
    });
typedef $$IgnorePatternsTableUpdateCompanionBuilder =
    IgnorePatternsCompanion Function({
      Value<int> id,
      Value<String> pattern,
      Value<bool> isDefault,
      Value<bool> enabled,
    });

class $$IgnorePatternsTableFilterComposer
    extends Composer<_$AppDatabase, $IgnorePatternsTable> {
  $$IgnorePatternsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get pattern => $composableBuilder(
    column: $table.pattern,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDefault => $composableBuilder(
    column: $table.isDefault,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );
}

class $$IgnorePatternsTableOrderingComposer
    extends Composer<_$AppDatabase, $IgnorePatternsTable> {
  $$IgnorePatternsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get pattern => $composableBuilder(
    column: $table.pattern,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDefault => $composableBuilder(
    column: $table.isDefault,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$IgnorePatternsTableAnnotationComposer
    extends Composer<_$AppDatabase, $IgnorePatternsTable> {
  $$IgnorePatternsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get pattern =>
      $composableBuilder(column: $table.pattern, builder: (column) => column);

  GeneratedColumn<bool> get isDefault =>
      $composableBuilder(column: $table.isDefault, builder: (column) => column);

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);
}

class $$IgnorePatternsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $IgnorePatternsTable,
          IgnorePatternRow,
          $$IgnorePatternsTableFilterComposer,
          $$IgnorePatternsTableOrderingComposer,
          $$IgnorePatternsTableAnnotationComposer,
          $$IgnorePatternsTableCreateCompanionBuilder,
          $$IgnorePatternsTableUpdateCompanionBuilder,
          (
            IgnorePatternRow,
            BaseReferences<
              _$AppDatabase,
              $IgnorePatternsTable,
              IgnorePatternRow
            >,
          ),
          IgnorePatternRow,
          PrefetchHooks Function()
        > {
  $$IgnorePatternsTableTableManager(
    _$AppDatabase db,
    $IgnorePatternsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$IgnorePatternsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$IgnorePatternsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$IgnorePatternsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> pattern = const Value.absent(),
                Value<bool> isDefault = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
              }) => IgnorePatternsCompanion(
                id: id,
                pattern: pattern,
                isDefault: isDefault,
                enabled: enabled,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String pattern,
                Value<bool> isDefault = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
              }) => IgnorePatternsCompanion.insert(
                id: id,
                pattern: pattern,
                isDefault: isDefault,
                enabled: enabled,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$IgnorePatternsTable, IgnorePatternRow>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $IgnorePatternsTable,
                    IgnorePatternRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$IgnorePatternsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $IgnorePatternsTable,
      IgnorePatternRow,
      $$IgnorePatternsTableFilterComposer,
      $$IgnorePatternsTableOrderingComposer,
      $$IgnorePatternsTableAnnotationComposer,
      $$IgnorePatternsTableCreateCompanionBuilder,
      $$IgnorePatternsTableUpdateCompanionBuilder,
      (
        IgnorePatternRow,
        BaseReferences<_$AppDatabase, $IgnorePatternsTable, IgnorePatternRow>,
      ),
      IgnorePatternRow,
      PrefetchHooks Function()
    >;
typedef $$ContactRecordsTableCreateCompanionBuilder =
    ContactRecordsCompanion Function({
      required String id,
      Value<String> displayName,
      Value<String?> firstName,
      Value<String?> lastName,
      Value<String> phonesJson,
      Value<String> emailsJson,
      Value<String?> company,
      Value<String?> notes,
      Value<String?> address,
      Value<String?> birthday,
      Value<String?> website,
      Value<String> groupsJson,
      Value<String?> photoBase64,
      required DateTime updatedAt,
      Value<bool> isDeleted,
      Value<String?> systemId,
      Value<int> rowid,
    });
typedef $$ContactRecordsTableUpdateCompanionBuilder =
    ContactRecordsCompanion Function({
      Value<String> id,
      Value<String> displayName,
      Value<String?> firstName,
      Value<String?> lastName,
      Value<String> phonesJson,
      Value<String> emailsJson,
      Value<String?> company,
      Value<String?> notes,
      Value<String?> address,
      Value<String?> birthday,
      Value<String?> website,
      Value<String> groupsJson,
      Value<String?> photoBase64,
      Value<DateTime> updatedAt,
      Value<bool> isDeleted,
      Value<String?> systemId,
      Value<int> rowid,
    });

class $$ContactRecordsTableFilterComposer
    extends Composer<_$AppDatabase, $ContactRecordsTable> {
  $$ContactRecordsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get firstName => $composableBuilder(
    column: $table.firstName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastName => $composableBuilder(
    column: $table.lastName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get phonesJson => $composableBuilder(
    column: $table.phonesJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get emailsJson => $composableBuilder(
    column: $table.emailsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get company => $composableBuilder(
    column: $table.company,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get notes => $composableBuilder(
    column: $table.notes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get address => $composableBuilder(
    column: $table.address,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get birthday => $composableBuilder(
    column: $table.birthday,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get website => $composableBuilder(
    column: $table.website,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get groupsJson => $composableBuilder(
    column: $table.groupsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get photoBase64 => $composableBuilder(
    column: $table.photoBase64,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get systemId => $composableBuilder(
    column: $table.systemId,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ContactRecordsTableOrderingComposer
    extends Composer<_$AppDatabase, $ContactRecordsTable> {
  $$ContactRecordsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get firstName => $composableBuilder(
    column: $table.firstName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastName => $composableBuilder(
    column: $table.lastName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get phonesJson => $composableBuilder(
    column: $table.phonesJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get emailsJson => $composableBuilder(
    column: $table.emailsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get company => $composableBuilder(
    column: $table.company,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get notes => $composableBuilder(
    column: $table.notes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get address => $composableBuilder(
    column: $table.address,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get birthday => $composableBuilder(
    column: $table.birthday,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get website => $composableBuilder(
    column: $table.website,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get groupsJson => $composableBuilder(
    column: $table.groupsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get photoBase64 => $composableBuilder(
    column: $table.photoBase64,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get systemId => $composableBuilder(
    column: $table.systemId,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ContactRecordsTableAnnotationComposer
    extends Composer<_$AppDatabase, $ContactRecordsTable> {
  $$ContactRecordsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get firstName =>
      $composableBuilder(column: $table.firstName, builder: (column) => column);

  GeneratedColumn<String> get lastName =>
      $composableBuilder(column: $table.lastName, builder: (column) => column);

  GeneratedColumn<String> get phonesJson => $composableBuilder(
    column: $table.phonesJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get emailsJson => $composableBuilder(
    column: $table.emailsJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get company =>
      $composableBuilder(column: $table.company, builder: (column) => column);

  GeneratedColumn<String> get notes =>
      $composableBuilder(column: $table.notes, builder: (column) => column);

  GeneratedColumn<String> get address =>
      $composableBuilder(column: $table.address, builder: (column) => column);

  GeneratedColumn<String> get birthday =>
      $composableBuilder(column: $table.birthday, builder: (column) => column);

  GeneratedColumn<String> get website =>
      $composableBuilder(column: $table.website, builder: (column) => column);

  GeneratedColumn<String> get groupsJson => $composableBuilder(
    column: $table.groupsJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get photoBase64 => $composableBuilder(
    column: $table.photoBase64,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<bool> get isDeleted =>
      $composableBuilder(column: $table.isDeleted, builder: (column) => column);

  GeneratedColumn<String> get systemId =>
      $composableBuilder(column: $table.systemId, builder: (column) => column);
}

class $$ContactRecordsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $ContactRecordsTable,
          ContactRecordRow,
          $$ContactRecordsTableFilterComposer,
          $$ContactRecordsTableOrderingComposer,
          $$ContactRecordsTableAnnotationComposer,
          $$ContactRecordsTableCreateCompanionBuilder,
          $$ContactRecordsTableUpdateCompanionBuilder,
          (
            ContactRecordRow,
            BaseReferences<
              _$AppDatabase,
              $ContactRecordsTable,
              ContactRecordRow
            >,
          ),
          ContactRecordRow,
          PrefetchHooks Function()
        > {
  $$ContactRecordsTableTableManager(
    _$AppDatabase db,
    $ContactRecordsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ContactRecordsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ContactRecordsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ContactRecordsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> displayName = const Value.absent(),
                Value<String?> firstName = const Value.absent(),
                Value<String?> lastName = const Value.absent(),
                Value<String> phonesJson = const Value.absent(),
                Value<String> emailsJson = const Value.absent(),
                Value<String?> company = const Value.absent(),
                Value<String?> notes = const Value.absent(),
                Value<String?> address = const Value.absent(),
                Value<String?> birthday = const Value.absent(),
                Value<String?> website = const Value.absent(),
                Value<String> groupsJson = const Value.absent(),
                Value<String?> photoBase64 = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<bool> isDeleted = const Value.absent(),
                Value<String?> systemId = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ContactRecordsCompanion(
                id: id,
                displayName: displayName,
                firstName: firstName,
                lastName: lastName,
                phonesJson: phonesJson,
                emailsJson: emailsJson,
                company: company,
                notes: notes,
                address: address,
                birthday: birthday,
                website: website,
                groupsJson: groupsJson,
                photoBase64: photoBase64,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                systemId: systemId,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> displayName = const Value.absent(),
                Value<String?> firstName = const Value.absent(),
                Value<String?> lastName = const Value.absent(),
                Value<String> phonesJson = const Value.absent(),
                Value<String> emailsJson = const Value.absent(),
                Value<String?> company = const Value.absent(),
                Value<String?> notes = const Value.absent(),
                Value<String?> address = const Value.absent(),
                Value<String?> birthday = const Value.absent(),
                Value<String?> website = const Value.absent(),
                Value<String> groupsJson = const Value.absent(),
                Value<String?> photoBase64 = const Value.absent(),
                required DateTime updatedAt,
                Value<bool> isDeleted = const Value.absent(),
                Value<String?> systemId = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ContactRecordsCompanion.insert(
                id: id,
                displayName: displayName,
                firstName: firstName,
                lastName: lastName,
                phonesJson: phonesJson,
                emailsJson: emailsJson,
                company: company,
                notes: notes,
                address: address,
                birthday: birthday,
                website: website,
                groupsJson: groupsJson,
                photoBase64: photoBase64,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                systemId: systemId,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ContactRecordsTable, ContactRecordRow>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $ContactRecordsTable,
                    ContactRecordRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ContactRecordsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $ContactRecordsTable,
      ContactRecordRow,
      $$ContactRecordsTableFilterComposer,
      $$ContactRecordsTableOrderingComposer,
      $$ContactRecordsTableAnnotationComposer,
      $$ContactRecordsTableCreateCompanionBuilder,
      $$ContactRecordsTableUpdateCompanionBuilder,
      (
        ContactRecordRow,
        BaseReferences<_$AppDatabase, $ContactRecordsTable, ContactRecordRow>,
      ),
      ContactRecordRow,
      PrefetchHooks Function()
    >;
typedef $$KeyValueStoreTableCreateCompanionBuilder =
    KeyValueStoreCompanion Function({
      required String key,
      required String value,
      Value<int> rowid,
    });
typedef $$KeyValueStoreTableUpdateCompanionBuilder =
    KeyValueStoreCompanion Function({
      Value<String> key,
      Value<String> value,
      Value<int> rowid,
    });

class $$KeyValueStoreTableFilterComposer
    extends Composer<_$AppDatabase, $KeyValueStoreTable> {
  $$KeyValueStoreTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnFilters(column),
  );
}

class $$KeyValueStoreTableOrderingComposer
    extends Composer<_$AppDatabase, $KeyValueStoreTable> {
  $$KeyValueStoreTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$KeyValueStoreTableAnnotationComposer
    extends Composer<_$AppDatabase, $KeyValueStoreTable> {
  $$KeyValueStoreTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get value =>
      $composableBuilder(column: $table.value, builder: (column) => column);
}

class $$KeyValueStoreTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $KeyValueStoreTable,
          KeyValueEntry,
          $$KeyValueStoreTableFilterComposer,
          $$KeyValueStoreTableOrderingComposer,
          $$KeyValueStoreTableAnnotationComposer,
          $$KeyValueStoreTableCreateCompanionBuilder,
          $$KeyValueStoreTableUpdateCompanionBuilder,
          (
            KeyValueEntry,
            BaseReferences<_$AppDatabase, $KeyValueStoreTable, KeyValueEntry>,
          ),
          KeyValueEntry,
          PrefetchHooks Function()
        > {
  $$KeyValueStoreTableTableManager(_$AppDatabase db, $KeyValueStoreTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$KeyValueStoreTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$KeyValueStoreTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$KeyValueStoreTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> key = const Value.absent(),
            Value<String> value = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) => KeyValueStoreCompanion(key: key, value: value, rowid: rowid),
          createCompanionCallback:
              ({
                required String key,
                required String value,
                Value<int> rowid = const Value.absent(),
              }) => KeyValueStoreCompanion.insert(
                key: key,
                value: value,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$KeyValueStoreTable, KeyValueEntry>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $KeyValueStoreTable,
                    KeyValueEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$KeyValueStoreTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $KeyValueStoreTable,
      KeyValueEntry,
      $$KeyValueStoreTableFilterComposer,
      $$KeyValueStoreTableOrderingComposer,
      $$KeyValueStoreTableAnnotationComposer,
      $$KeyValueStoreTableCreateCompanionBuilder,
      $$KeyValueStoreTableUpdateCompanionBuilder,
      (
        KeyValueEntry,
        BaseReferences<_$AppDatabase, $KeyValueStoreTable, KeyValueEntry>,
      ),
      KeyValueEntry,
      PrefetchHooks Function()
    >;
typedef $$PasswordHistoriesTableCreateCompanionBuilder =
    PasswordHistoriesCompanion Function({
      Value<int> id,
      required String entryId,
      required String encryptedPassword,
      required DateTime changedAt,
    });
typedef $$PasswordHistoriesTableUpdateCompanionBuilder =
    PasswordHistoriesCompanion Function({
      Value<int> id,
      Value<String> entryId,
      Value<String> encryptedPassword,
      Value<DateTime> changedAt,
    });

class $$PasswordHistoriesTableFilterComposer
    extends Composer<_$AppDatabase, $PasswordHistoriesTable> {
  $$PasswordHistoriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entryId => $composableBuilder(
    column: $table.entryId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get changedAt => $composableBuilder(
    column: $table.changedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$PasswordHistoriesTableOrderingComposer
    extends Composer<_$AppDatabase, $PasswordHistoriesTable> {
  $$PasswordHistoriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entryId => $composableBuilder(
    column: $table.entryId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get changedAt => $composableBuilder(
    column: $table.changedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$PasswordHistoriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $PasswordHistoriesTable> {
  $$PasswordHistoriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get entryId =>
      $composableBuilder(column: $table.entryId, builder: (column) => column);

  GeneratedColumn<String> get encryptedPassword => $composableBuilder(
    column: $table.encryptedPassword,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get changedAt =>
      $composableBuilder(column: $table.changedAt, builder: (column) => column);
}

class $$PasswordHistoriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $PasswordHistoriesTable,
          PasswordHistoryEntry,
          $$PasswordHistoriesTableFilterComposer,
          $$PasswordHistoriesTableOrderingComposer,
          $$PasswordHistoriesTableAnnotationComposer,
          $$PasswordHistoriesTableCreateCompanionBuilder,
          $$PasswordHistoriesTableUpdateCompanionBuilder,
          (
            PasswordHistoryEntry,
            BaseReferences<
              _$AppDatabase,
              $PasswordHistoriesTable,
              PasswordHistoryEntry
            >,
          ),
          PasswordHistoryEntry,
          PrefetchHooks Function()
        > {
  $$PasswordHistoriesTableTableManager(
    _$AppDatabase db,
    $PasswordHistoriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PasswordHistoriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PasswordHistoriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PasswordHistoriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> entryId = const Value.absent(),
                Value<String> encryptedPassword = const Value.absent(),
                Value<DateTime> changedAt = const Value.absent(),
              }) => PasswordHistoriesCompanion(
                id: id,
                entryId: entryId,
                encryptedPassword: encryptedPassword,
                changedAt: changedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String entryId,
                required String encryptedPassword,
                required DateTime changedAt,
              }) => PasswordHistoriesCompanion.insert(
                id: id,
                entryId: entryId,
                encryptedPassword: encryptedPassword,
                changedAt: changedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$PasswordHistoriesTable, PasswordHistoryEntry>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDatabase,
                    $PasswordHistoriesTable,
                    PasswordHistoryEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$PasswordHistoriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $PasswordHistoriesTable,
      PasswordHistoryEntry,
      $$PasswordHistoriesTableFilterComposer,
      $$PasswordHistoriesTableOrderingComposer,
      $$PasswordHistoriesTableAnnotationComposer,
      $$PasswordHistoriesTableCreateCompanionBuilder,
      $$PasswordHistoriesTableUpdateCompanionBuilder,
      (
        PasswordHistoryEntry,
        BaseReferences<
          _$AppDatabase,
          $PasswordHistoriesTable,
          PasswordHistoryEntry
        >,
      ),
      PasswordHistoryEntry,
      PrefetchHooks Function()
    >;
typedef $$ChatMessagesTableCreateCompanionBuilder =
    ChatMessagesCompanion Function({
      required String id,
      Value<String> peerId,
      Value<String> senderName,
      required String body,
      Value<bool> outgoing,
      Value<String> status,
      Value<String> attachmentName,
      Value<String> attachmentPath,
      Value<int> attachmentSize,
      required DateTime sentAt,
      Value<String> replyToId,
      Value<String> replyPreview,
      Value<String> reaction,
      Value<String> kind,
      Value<int> voiceDurationMs,
      Value<String> groupId,
      Value<DateTime?> editedAt,
      Value<bool> isPinned,
      Value<DateTime?> pinnedAt,
      Value<String> threadRootId,
      Value<DateTime?> deletedAt,
      Value<String> deletedBy,
      Value<String> waveformJson,
      Value<String> mediaMime,
      Value<int> rowid,
    });
typedef $$ChatMessagesTableUpdateCompanionBuilder =
    ChatMessagesCompanion Function({
      Value<String> id,
      Value<String> peerId,
      Value<String> senderName,
      Value<String> body,
      Value<bool> outgoing,
      Value<String> status,
      Value<String> attachmentName,
      Value<String> attachmentPath,
      Value<int> attachmentSize,
      Value<DateTime> sentAt,
      Value<String> replyToId,
      Value<String> replyPreview,
      Value<String> reaction,
      Value<String> kind,
      Value<int> voiceDurationMs,
      Value<String> groupId,
      Value<DateTime?> editedAt,
      Value<bool> isPinned,
      Value<DateTime?> pinnedAt,
      Value<String> threadRootId,
      Value<DateTime?> deletedAt,
      Value<String> deletedBy,
      Value<String> waveformJson,
      Value<String> mediaMime,
      Value<int> rowid,
    });

class $$ChatMessagesTableFilterComposer
    extends Composer<_$AppDatabase, $ChatMessagesTable> {
  $$ChatMessagesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get senderName => $composableBuilder(
    column: $table.senderName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get outgoing => $composableBuilder(
    column: $table.outgoing,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get attachmentName => $composableBuilder(
    column: $table.attachmentName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get attachmentPath => $composableBuilder(
    column: $table.attachmentPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get attachmentSize => $composableBuilder(
    column: $table.attachmentSize,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get sentAt => $composableBuilder(
    column: $table.sentAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get replyToId => $composableBuilder(
    column: $table.replyToId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get replyPreview => $composableBuilder(
    column: $table.replyPreview,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get reaction => $composableBuilder(
    column: $table.reaction,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get voiceDurationMs => $composableBuilder(
    column: $table.voiceDurationMs,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get groupId => $composableBuilder(
    column: $table.groupId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get editedAt => $composableBuilder(
    column: $table.editedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isPinned => $composableBuilder(
    column: $table.isPinned,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get pinnedAt => $composableBuilder(
    column: $table.pinnedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get threadRootId => $composableBuilder(
    column: $table.threadRootId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get deletedAt => $composableBuilder(
    column: $table.deletedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get deletedBy => $composableBuilder(
    column: $table.deletedBy,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get waveformJson => $composableBuilder(
    column: $table.waveformJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mediaMime => $composableBuilder(
    column: $table.mediaMime,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ChatMessagesTableOrderingComposer
    extends Composer<_$AppDatabase, $ChatMessagesTable> {
  $$ChatMessagesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get senderName => $composableBuilder(
    column: $table.senderName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get outgoing => $composableBuilder(
    column: $table.outgoing,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get attachmentName => $composableBuilder(
    column: $table.attachmentName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get attachmentPath => $composableBuilder(
    column: $table.attachmentPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get attachmentSize => $composableBuilder(
    column: $table.attachmentSize,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get sentAt => $composableBuilder(
    column: $table.sentAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get replyToId => $composableBuilder(
    column: $table.replyToId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get replyPreview => $composableBuilder(
    column: $table.replyPreview,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get reaction => $composableBuilder(
    column: $table.reaction,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get voiceDurationMs => $composableBuilder(
    column: $table.voiceDurationMs,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get groupId => $composableBuilder(
    column: $table.groupId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get editedAt => $composableBuilder(
    column: $table.editedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isPinned => $composableBuilder(
    column: $table.isPinned,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get pinnedAt => $composableBuilder(
    column: $table.pinnedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get threadRootId => $composableBuilder(
    column: $table.threadRootId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get deletedAt => $composableBuilder(
    column: $table.deletedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get deletedBy => $composableBuilder(
    column: $table.deletedBy,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get waveformJson => $composableBuilder(
    column: $table.waveformJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mediaMime => $composableBuilder(
    column: $table.mediaMime,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ChatMessagesTableAnnotationComposer
    extends Composer<_$AppDatabase, $ChatMessagesTable> {
  $$ChatMessagesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get peerId =>
      $composableBuilder(column: $table.peerId, builder: (column) => column);

  GeneratedColumn<String> get senderName => $composableBuilder(
    column: $table.senderName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<bool> get outgoing =>
      $composableBuilder(column: $table.outgoing, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get attachmentName => $composableBuilder(
    column: $table.attachmentName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get attachmentPath => $composableBuilder(
    column: $table.attachmentPath,
    builder: (column) => column,
  );

  GeneratedColumn<int> get attachmentSize => $composableBuilder(
    column: $table.attachmentSize,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get sentAt =>
      $composableBuilder(column: $table.sentAt, builder: (column) => column);

  GeneratedColumn<String> get replyToId =>
      $composableBuilder(column: $table.replyToId, builder: (column) => column);

  GeneratedColumn<String> get replyPreview => $composableBuilder(
    column: $table.replyPreview,
    builder: (column) => column,
  );

  GeneratedColumn<String> get reaction =>
      $composableBuilder(column: $table.reaction, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<int> get voiceDurationMs => $composableBuilder(
    column: $table.voiceDurationMs,
    builder: (column) => column,
  );

  GeneratedColumn<String> get groupId =>
      $composableBuilder(column: $table.groupId, builder: (column) => column);

  GeneratedColumn<DateTime> get editedAt =>
      $composableBuilder(column: $table.editedAt, builder: (column) => column);

  GeneratedColumn<bool> get isPinned =>
      $composableBuilder(column: $table.isPinned, builder: (column) => column);

  GeneratedColumn<DateTime> get pinnedAt =>
      $composableBuilder(column: $table.pinnedAt, builder: (column) => column);

  GeneratedColumn<String> get threadRootId => $composableBuilder(
    column: $table.threadRootId,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get deletedAt =>
      $composableBuilder(column: $table.deletedAt, builder: (column) => column);

  GeneratedColumn<String> get deletedBy =>
      $composableBuilder(column: $table.deletedBy, builder: (column) => column);

  GeneratedColumn<String> get waveformJson => $composableBuilder(
    column: $table.waveformJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get mediaMime =>
      $composableBuilder(column: $table.mediaMime, builder: (column) => column);
}

class $$ChatMessagesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $ChatMessagesTable,
          ChatMessageRow,
          $$ChatMessagesTableFilterComposer,
          $$ChatMessagesTableOrderingComposer,
          $$ChatMessagesTableAnnotationComposer,
          $$ChatMessagesTableCreateCompanionBuilder,
          $$ChatMessagesTableUpdateCompanionBuilder,
          (
            ChatMessageRow,
            BaseReferences<_$AppDatabase, $ChatMessagesTable, ChatMessageRow>,
          ),
          ChatMessageRow,
          PrefetchHooks Function()
        > {
  $$ChatMessagesTableTableManager(_$AppDatabase db, $ChatMessagesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChatMessagesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChatMessagesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ChatMessagesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> peerId = const Value.absent(),
                Value<String> senderName = const Value.absent(),
                Value<String> body = const Value.absent(),
                Value<bool> outgoing = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> attachmentName = const Value.absent(),
                Value<String> attachmentPath = const Value.absent(),
                Value<int> attachmentSize = const Value.absent(),
                Value<DateTime> sentAt = const Value.absent(),
                Value<String> replyToId = const Value.absent(),
                Value<String> replyPreview = const Value.absent(),
                Value<String> reaction = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<int> voiceDurationMs = const Value.absent(),
                Value<String> groupId = const Value.absent(),
                Value<DateTime?> editedAt = const Value.absent(),
                Value<bool> isPinned = const Value.absent(),
                Value<DateTime?> pinnedAt = const Value.absent(),
                Value<String> threadRootId = const Value.absent(),
                Value<DateTime?> deletedAt = const Value.absent(),
                Value<String> deletedBy = const Value.absent(),
                Value<String> waveformJson = const Value.absent(),
                Value<String> mediaMime = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ChatMessagesCompanion(
                id: id,
                peerId: peerId,
                senderName: senderName,
                body: body,
                outgoing: outgoing,
                status: status,
                attachmentName: attachmentName,
                attachmentPath: attachmentPath,
                attachmentSize: attachmentSize,
                sentAt: sentAt,
                replyToId: replyToId,
                replyPreview: replyPreview,
                reaction: reaction,
                kind: kind,
                voiceDurationMs: voiceDurationMs,
                groupId: groupId,
                editedAt: editedAt,
                isPinned: isPinned,
                pinnedAt: pinnedAt,
                threadRootId: threadRootId,
                deletedAt: deletedAt,
                deletedBy: deletedBy,
                waveformJson: waveformJson,
                mediaMime: mediaMime,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> peerId = const Value.absent(),
                Value<String> senderName = const Value.absent(),
                required String body,
                Value<bool> outgoing = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> attachmentName = const Value.absent(),
                Value<String> attachmentPath = const Value.absent(),
                Value<int> attachmentSize = const Value.absent(),
                required DateTime sentAt,
                Value<String> replyToId = const Value.absent(),
                Value<String> replyPreview = const Value.absent(),
                Value<String> reaction = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<int> voiceDurationMs = const Value.absent(),
                Value<String> groupId = const Value.absent(),
                Value<DateTime?> editedAt = const Value.absent(),
                Value<bool> isPinned = const Value.absent(),
                Value<DateTime?> pinnedAt = const Value.absent(),
                Value<String> threadRootId = const Value.absent(),
                Value<DateTime?> deletedAt = const Value.absent(),
                Value<String> deletedBy = const Value.absent(),
                Value<String> waveformJson = const Value.absent(),
                Value<String> mediaMime = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ChatMessagesCompanion.insert(
                id: id,
                peerId: peerId,
                senderName: senderName,
                body: body,
                outgoing: outgoing,
                status: status,
                attachmentName: attachmentName,
                attachmentPath: attachmentPath,
                attachmentSize: attachmentSize,
                sentAt: sentAt,
                replyToId: replyToId,
                replyPreview: replyPreview,
                reaction: reaction,
                kind: kind,
                voiceDurationMs: voiceDurationMs,
                groupId: groupId,
                editedAt: editedAt,
                isPinned: isPinned,
                pinnedAt: pinnedAt,
                threadRootId: threadRootId,
                deletedAt: deletedAt,
                deletedBy: deletedBy,
                waveformJson: waveformJson,
                mediaMime: mediaMime,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ChatMessagesTable, ChatMessageRow>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $ChatMessagesTable,
                    ChatMessageRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ChatMessagesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $ChatMessagesTable,
      ChatMessageRow,
      $$ChatMessagesTableFilterComposer,
      $$ChatMessagesTableOrderingComposer,
      $$ChatMessagesTableAnnotationComposer,
      $$ChatMessagesTableCreateCompanionBuilder,
      $$ChatMessagesTableUpdateCompanionBuilder,
      (
        ChatMessageRow,
        BaseReferences<_$AppDatabase, $ChatMessagesTable, ChatMessageRow>,
      ),
      ChatMessageRow,
      PrefetchHooks Function()
    >;
typedef $$ChatThreadPinsTableCreateCompanionBuilder =
    ChatThreadPinsCompanion Function({
      required String threadKey,
      required DateTime pinnedAt,
      Value<int> rowid,
    });
typedef $$ChatThreadPinsTableUpdateCompanionBuilder =
    ChatThreadPinsCompanion Function({
      Value<String> threadKey,
      Value<DateTime> pinnedAt,
      Value<int> rowid,
    });

class $$ChatThreadPinsTableFilterComposer
    extends Composer<_$AppDatabase, $ChatThreadPinsTable> {
  $$ChatThreadPinsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get threadKey => $composableBuilder(
    column: $table.threadKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get pinnedAt => $composableBuilder(
    column: $table.pinnedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ChatThreadPinsTableOrderingComposer
    extends Composer<_$AppDatabase, $ChatThreadPinsTable> {
  $$ChatThreadPinsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get threadKey => $composableBuilder(
    column: $table.threadKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get pinnedAt => $composableBuilder(
    column: $table.pinnedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ChatThreadPinsTableAnnotationComposer
    extends Composer<_$AppDatabase, $ChatThreadPinsTable> {
  $$ChatThreadPinsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get threadKey =>
      $composableBuilder(column: $table.threadKey, builder: (column) => column);

  GeneratedColumn<DateTime> get pinnedAt =>
      $composableBuilder(column: $table.pinnedAt, builder: (column) => column);
}

class $$ChatThreadPinsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $ChatThreadPinsTable,
          ChatThreadPinRow,
          $$ChatThreadPinsTableFilterComposer,
          $$ChatThreadPinsTableOrderingComposer,
          $$ChatThreadPinsTableAnnotationComposer,
          $$ChatThreadPinsTableCreateCompanionBuilder,
          $$ChatThreadPinsTableUpdateCompanionBuilder,
          (
            ChatThreadPinRow,
            BaseReferences<
              _$AppDatabase,
              $ChatThreadPinsTable,
              ChatThreadPinRow
            >,
          ),
          ChatThreadPinRow,
          PrefetchHooks Function()
        > {
  $$ChatThreadPinsTableTableManager(
    _$AppDatabase db,
    $ChatThreadPinsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChatThreadPinsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChatThreadPinsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ChatThreadPinsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> threadKey = const Value.absent(),
                Value<DateTime> pinnedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ChatThreadPinsCompanion(
                threadKey: threadKey,
                pinnedAt: pinnedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String threadKey,
                required DateTime pinnedAt,
                Value<int> rowid = const Value.absent(),
              }) => ChatThreadPinsCompanion.insert(
                threadKey: threadKey,
                pinnedAt: pinnedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ChatThreadPinsTable, ChatThreadPinRow>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $ChatThreadPinsTable,
                    ChatThreadPinRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ChatThreadPinsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $ChatThreadPinsTable,
      ChatThreadPinRow,
      $$ChatThreadPinsTableFilterComposer,
      $$ChatThreadPinsTableOrderingComposer,
      $$ChatThreadPinsTableAnnotationComposer,
      $$ChatThreadPinsTableCreateCompanionBuilder,
      $$ChatThreadPinsTableUpdateCompanionBuilder,
      (
        ChatThreadPinRow,
        BaseReferences<_$AppDatabase, $ChatThreadPinsTable, ChatThreadPinRow>,
      ),
      ChatThreadPinRow,
      PrefetchHooks Function()
    >;
typedef $$TotpEntriesTableCreateCompanionBuilder =
    TotpEntriesCompanion Function({
      required String id,
      Value<String> issuer,
      Value<String> account,
      required String encryptedSecret,
      Value<String> algorithm,
      Value<int> digits,
      Value<int> period,
      required DateTime createdAt,
      required DateTime updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });
typedef $$TotpEntriesTableUpdateCompanionBuilder =
    TotpEntriesCompanion Function({
      Value<String> id,
      Value<String> issuer,
      Value<String> account,
      Value<String> encryptedSecret,
      Value<String> algorithm,
      Value<int> digits,
      Value<int> period,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });

class $$TotpEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $TotpEntriesTable> {
  $$TotpEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get issuer => $composableBuilder(
    column: $table.issuer,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get account => $composableBuilder(
    column: $table.account,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedSecret => $composableBuilder(
    column: $table.encryptedSecret,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get algorithm => $composableBuilder(
    column: $table.algorithm,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get digits => $composableBuilder(
    column: $table.digits,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get period => $composableBuilder(
    column: $table.period,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnFilters(column),
  );
}

class $$TotpEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $TotpEntriesTable> {
  $$TotpEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get issuer => $composableBuilder(
    column: $table.issuer,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get account => $composableBuilder(
    column: $table.account,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedSecret => $composableBuilder(
    column: $table.encryptedSecret,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get algorithm => $composableBuilder(
    column: $table.algorithm,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get digits => $composableBuilder(
    column: $table.digits,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get period => $composableBuilder(
    column: $table.period,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$TotpEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $TotpEntriesTable> {
  $$TotpEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get issuer =>
      $composableBuilder(column: $table.issuer, builder: (column) => column);

  GeneratedColumn<String> get account =>
      $composableBuilder(column: $table.account, builder: (column) => column);

  GeneratedColumn<String> get encryptedSecret => $composableBuilder(
    column: $table.encryptedSecret,
    builder: (column) => column,
  );

  GeneratedColumn<String> get algorithm =>
      $composableBuilder(column: $table.algorithm, builder: (column) => column);

  GeneratedColumn<int> get digits =>
      $composableBuilder(column: $table.digits, builder: (column) => column);

  GeneratedColumn<int> get period =>
      $composableBuilder(column: $table.period, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<bool> get isDeleted =>
      $composableBuilder(column: $table.isDeleted, builder: (column) => column);
}

class $$TotpEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $TotpEntriesTable,
          TotpEntry,
          $$TotpEntriesTableFilterComposer,
          $$TotpEntriesTableOrderingComposer,
          $$TotpEntriesTableAnnotationComposer,
          $$TotpEntriesTableCreateCompanionBuilder,
          $$TotpEntriesTableUpdateCompanionBuilder,
          (
            TotpEntry,
            BaseReferences<_$AppDatabase, $TotpEntriesTable, TotpEntry>,
          ),
          TotpEntry,
          PrefetchHooks Function()
        > {
  $$TotpEntriesTableTableManager(_$AppDatabase db, $TotpEntriesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$TotpEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$TotpEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$TotpEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> issuer = const Value.absent(),
                Value<String> account = const Value.absent(),
                Value<String> encryptedSecret = const Value.absent(),
                Value<String> algorithm = const Value.absent(),
                Value<int> digits = const Value.absent(),
                Value<int> period = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => TotpEntriesCompanion(
                id: id,
                issuer: issuer,
                account: account,
                encryptedSecret: encryptedSecret,
                algorithm: algorithm,
                digits: digits,
                period: period,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> issuer = const Value.absent(),
                Value<String> account = const Value.absent(),
                required String encryptedSecret,
                Value<String> algorithm = const Value.absent(),
                Value<int> digits = const Value.absent(),
                Value<int> period = const Value.absent(),
                required DateTime createdAt,
                required DateTime updatedAt,
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => TotpEntriesCompanion.insert(
                id: id,
                issuer: issuer,
                account: account,
                encryptedSecret: encryptedSecret,
                algorithm: algorithm,
                digits: digits,
                period: period,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$TotpEntriesTable, TotpEntry>(table),
                  BaseReferences<_$AppDatabase, $TotpEntriesTable, TotpEntry>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$TotpEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $TotpEntriesTable,
      TotpEntry,
      $$TotpEntriesTableFilterComposer,
      $$TotpEntriesTableOrderingComposer,
      $$TotpEntriesTableAnnotationComposer,
      $$TotpEntriesTableCreateCompanionBuilder,
      $$TotpEntriesTableUpdateCompanionBuilder,
      (TotpEntry, BaseReferences<_$AppDatabase, $TotpEntriesTable, TotpEntry>),
      TotpEntry,
      PrefetchHooks Function()
    >;
typedef $$PasskeyEntriesTableCreateCompanionBuilder =
    PasskeyEntriesCompanion Function({
      required String id,
      required String rpId,
      Value<String> rpName,
      Value<String> username,
      Value<String> userId,
      required String credentialId,
      required String publicKey,
      required String encryptedPrivateKey,
      Value<String> algorithm,
      Value<int> signCount,
      required DateTime createdAt,
      required DateTime updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });
typedef $$PasskeyEntriesTableUpdateCompanionBuilder =
    PasskeyEntriesCompanion Function({
      Value<String> id,
      Value<String> rpId,
      Value<String> rpName,
      Value<String> username,
      Value<String> userId,
      Value<String> credentialId,
      Value<String> publicKey,
      Value<String> encryptedPrivateKey,
      Value<String> algorithm,
      Value<int> signCount,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<bool> isDeleted,
      Value<int> rowid,
    });

class $$PasskeyEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $PasskeyEntriesTable> {
  $$PasskeyEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get rpId => $composableBuilder(
    column: $table.rpId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get rpName => $composableBuilder(
    column: $table.rpName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get username => $composableBuilder(
    column: $table.username,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get userId => $composableBuilder(
    column: $table.userId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get credentialId => $composableBuilder(
    column: $table.credentialId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get publicKey => $composableBuilder(
    column: $table.publicKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedPrivateKey => $composableBuilder(
    column: $table.encryptedPrivateKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get algorithm => $composableBuilder(
    column: $table.algorithm,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get signCount => $composableBuilder(
    column: $table.signCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnFilters(column),
  );
}

class $$PasskeyEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $PasskeyEntriesTable> {
  $$PasskeyEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get rpId => $composableBuilder(
    column: $table.rpId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get rpName => $composableBuilder(
    column: $table.rpName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get username => $composableBuilder(
    column: $table.username,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get userId => $composableBuilder(
    column: $table.userId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get credentialId => $composableBuilder(
    column: $table.credentialId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get publicKey => $composableBuilder(
    column: $table.publicKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedPrivateKey => $composableBuilder(
    column: $table.encryptedPrivateKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get algorithm => $composableBuilder(
    column: $table.algorithm,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get signCount => $composableBuilder(
    column: $table.signCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$PasskeyEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $PasskeyEntriesTable> {
  $$PasskeyEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get rpId =>
      $composableBuilder(column: $table.rpId, builder: (column) => column);

  GeneratedColumn<String> get rpName =>
      $composableBuilder(column: $table.rpName, builder: (column) => column);

  GeneratedColumn<String> get username =>
      $composableBuilder(column: $table.username, builder: (column) => column);

  GeneratedColumn<String> get userId =>
      $composableBuilder(column: $table.userId, builder: (column) => column);

  GeneratedColumn<String> get credentialId => $composableBuilder(
    column: $table.credentialId,
    builder: (column) => column,
  );

  GeneratedColumn<String> get publicKey =>
      $composableBuilder(column: $table.publicKey, builder: (column) => column);

  GeneratedColumn<String> get encryptedPrivateKey => $composableBuilder(
    column: $table.encryptedPrivateKey,
    builder: (column) => column,
  );

  GeneratedColumn<String> get algorithm =>
      $composableBuilder(column: $table.algorithm, builder: (column) => column);

  GeneratedColumn<int> get signCount =>
      $composableBuilder(column: $table.signCount, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<bool> get isDeleted =>
      $composableBuilder(column: $table.isDeleted, builder: (column) => column);
}

class $$PasskeyEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $PasskeyEntriesTable,
          PasskeyEntry,
          $$PasskeyEntriesTableFilterComposer,
          $$PasskeyEntriesTableOrderingComposer,
          $$PasskeyEntriesTableAnnotationComposer,
          $$PasskeyEntriesTableCreateCompanionBuilder,
          $$PasskeyEntriesTableUpdateCompanionBuilder,
          (
            PasskeyEntry,
            BaseReferences<_$AppDatabase, $PasskeyEntriesTable, PasskeyEntry>,
          ),
          PasskeyEntry,
          PrefetchHooks Function()
        > {
  $$PasskeyEntriesTableTableManager(
    _$AppDatabase db,
    $PasskeyEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PasskeyEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PasskeyEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PasskeyEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> rpId = const Value.absent(),
                Value<String> rpName = const Value.absent(),
                Value<String> username = const Value.absent(),
                Value<String> userId = const Value.absent(),
                Value<String> credentialId = const Value.absent(),
                Value<String> publicKey = const Value.absent(),
                Value<String> encryptedPrivateKey = const Value.absent(),
                Value<String> algorithm = const Value.absent(),
                Value<int> signCount = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => PasskeyEntriesCompanion(
                id: id,
                rpId: rpId,
                rpName: rpName,
                username: username,
                userId: userId,
                credentialId: credentialId,
                publicKey: publicKey,
                encryptedPrivateKey: encryptedPrivateKey,
                algorithm: algorithm,
                signCount: signCount,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String rpId,
                Value<String> rpName = const Value.absent(),
                Value<String> username = const Value.absent(),
                Value<String> userId = const Value.absent(),
                required String credentialId,
                required String publicKey,
                required String encryptedPrivateKey,
                Value<String> algorithm = const Value.absent(),
                Value<int> signCount = const Value.absent(),
                required DateTime createdAt,
                required DateTime updatedAt,
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => PasskeyEntriesCompanion.insert(
                id: id,
                rpId: rpId,
                rpName: rpName,
                username: username,
                userId: userId,
                credentialId: credentialId,
                publicKey: publicKey,
                encryptedPrivateKey: encryptedPrivateKey,
                algorithm: algorithm,
                signCount: signCount,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$PasskeyEntriesTable, PasskeyEntry>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $PasskeyEntriesTable,
                    PasskeyEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$PasskeyEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $PasskeyEntriesTable,
      PasskeyEntry,
      $$PasskeyEntriesTableFilterComposer,
      $$PasskeyEntriesTableOrderingComposer,
      $$PasskeyEntriesTableAnnotationComposer,
      $$PasskeyEntriesTableCreateCompanionBuilder,
      $$PasskeyEntriesTableUpdateCompanionBuilder,
      (
        PasskeyEntry,
        BaseReferences<_$AppDatabase, $PasskeyEntriesTable, PasskeyEntry>,
      ),
      PasskeyEntry,
      PrefetchHooks Function()
    >;
typedef $$VaultNotesTableCreateCompanionBuilder = VaultNotesCompanion Function({
  required String id,
  Value<String> title,
  required String encryptedContent,
  Value<bool> isFavorite,
  required DateTime createdAt,
  required DateTime updatedAt,
  Value<bool> isDeleted,
  Value<int> rowid,
});
typedef $$VaultNotesTableUpdateCompanionBuilder = VaultNotesCompanion Function({
  Value<String> id,
  Value<String> title,
  Value<String> encryptedContent,
  Value<bool> isFavorite,
  Value<DateTime> createdAt,
  Value<DateTime> updatedAt,
  Value<bool> isDeleted,
  Value<int> rowid,
});

class $$VaultNotesTableFilterComposer
    extends Composer<_$AppDatabase, $VaultNotesTable> {
  $$VaultNotesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedContent => $composableBuilder(
    column: $table.encryptedContent,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnFilters(column),
  );
}

class $$VaultNotesTableOrderingComposer
    extends Composer<_$AppDatabase, $VaultNotesTable> {
  $$VaultNotesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedContent => $composableBuilder(
    column: $table.encryptedContent,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isDeleted => $composableBuilder(
    column: $table.isDeleted,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$VaultNotesTableAnnotationComposer
    extends Composer<_$AppDatabase, $VaultNotesTable> {
  $$VaultNotesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get encryptedContent => $composableBuilder(
    column: $table.encryptedContent,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<bool> get isDeleted =>
      $composableBuilder(column: $table.isDeleted, builder: (column) => column);
}

class $$VaultNotesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $VaultNotesTable,
          VaultNote,
          $$VaultNotesTableFilterComposer,
          $$VaultNotesTableOrderingComposer,
          $$VaultNotesTableAnnotationComposer,
          $$VaultNotesTableCreateCompanionBuilder,
          $$VaultNotesTableUpdateCompanionBuilder,
          (
            VaultNote,
            BaseReferences<_$AppDatabase, $VaultNotesTable, VaultNote>,
          ),
          VaultNote,
          PrefetchHooks Function()
        > {
  $$VaultNotesTableTableManager(_$AppDatabase db, $VaultNotesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$VaultNotesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$VaultNotesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$VaultNotesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> encryptedContent = const Value.absent(),
                Value<bool> isFavorite = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => VaultNotesCompanion(
                id: id,
                title: title,
                encryptedContent: encryptedContent,
                isFavorite: isFavorite,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> title = const Value.absent(),
                required String encryptedContent,
                Value<bool> isFavorite = const Value.absent(),
                required DateTime createdAt,
                required DateTime updatedAt,
                Value<bool> isDeleted = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => VaultNotesCompanion.insert(
                id: id,
                title: title,
                encryptedContent: encryptedContent,
                isFavorite: isFavorite,
                createdAt: createdAt,
                updatedAt: updatedAt,
                isDeleted: isDeleted,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$VaultNotesTable, VaultNote>(table),
                  BaseReferences<_$AppDatabase, $VaultNotesTable, VaultNote>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$VaultNotesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $VaultNotesTable,
      VaultNote,
      $$VaultNotesTableFilterComposer,
      $$VaultNotesTableOrderingComposer,
      $$VaultNotesTableAnnotationComposer,
      $$VaultNotesTableCreateCompanionBuilder,
      $$VaultNotesTableUpdateCompanionBuilder,
      (VaultNote, BaseReferences<_$AppDatabase, $VaultNotesTable, VaultNote>),
      VaultNote,
      PrefetchHooks Function()
    >;
typedef $$VaultNoteAttachmentsTableCreateCompanionBuilder =
    VaultNoteAttachmentsCompanion Function({
      required String id,
      required String noteId,
      required String name,
      Value<String> mimeType,
      Value<int> size,
      required String encryptedData,
      required DateTime createdAt,
      Value<int> rowid,
    });
typedef $$VaultNoteAttachmentsTableUpdateCompanionBuilder =
    VaultNoteAttachmentsCompanion Function({
      Value<String> id,
      Value<String> noteId,
      Value<String> name,
      Value<String> mimeType,
      Value<int> size,
      Value<String> encryptedData,
      Value<DateTime> createdAt,
      Value<int> rowid,
    });

class $$VaultNoteAttachmentsTableFilterComposer
    extends Composer<_$AppDatabase, $VaultNoteAttachmentsTable> {
  $$VaultNoteAttachmentsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mimeType => $composableBuilder(
    column: $table.mimeType,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get encryptedData => $composableBuilder(
    column: $table.encryptedData,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$VaultNoteAttachmentsTableOrderingComposer
    extends Composer<_$AppDatabase, $VaultNoteAttachmentsTable> {
  $$VaultNoteAttachmentsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mimeType => $composableBuilder(
    column: $table.mimeType,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get encryptedData => $composableBuilder(
    column: $table.encryptedData,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$VaultNoteAttachmentsTableAnnotationComposer
    extends Composer<_$AppDatabase, $VaultNoteAttachmentsTable> {
  $$VaultNoteAttachmentsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get noteId =>
      $composableBuilder(column: $table.noteId, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get mimeType =>
      $composableBuilder(column: $table.mimeType, builder: (column) => column);

  GeneratedColumn<int> get size =>
      $composableBuilder(column: $table.size, builder: (column) => column);

  GeneratedColumn<String> get encryptedData => $composableBuilder(
    column: $table.encryptedData,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);
}

class $$VaultNoteAttachmentsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $VaultNoteAttachmentsTable,
          VaultNoteAttachment,
          $$VaultNoteAttachmentsTableFilterComposer,
          $$VaultNoteAttachmentsTableOrderingComposer,
          $$VaultNoteAttachmentsTableAnnotationComposer,
          $$VaultNoteAttachmentsTableCreateCompanionBuilder,
          $$VaultNoteAttachmentsTableUpdateCompanionBuilder,
          (
            VaultNoteAttachment,
            BaseReferences<
              _$AppDatabase,
              $VaultNoteAttachmentsTable,
              VaultNoteAttachment
            >,
          ),
          VaultNoteAttachment,
          PrefetchHooks Function()
        > {
  $$VaultNoteAttachmentsTableTableManager(
    _$AppDatabase db,
    $VaultNoteAttachmentsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$VaultNoteAttachmentsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$VaultNoteAttachmentsTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$VaultNoteAttachmentsTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> noteId = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> mimeType = const Value.absent(),
                Value<int> size = const Value.absent(),
                Value<String> encryptedData = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => VaultNoteAttachmentsCompanion(
                id: id,
                noteId: noteId,
                name: name,
                mimeType: mimeType,
                size: size,
                encryptedData: encryptedData,
                createdAt: createdAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String noteId,
                required String name,
                Value<String> mimeType = const Value.absent(),
                Value<int> size = const Value.absent(),
                required String encryptedData,
                required DateTime createdAt,
                Value<int> rowid = const Value.absent(),
              }) => VaultNoteAttachmentsCompanion.insert(
                id: id,
                noteId: noteId,
                name: name,
                mimeType: mimeType,
                size: size,
                encryptedData: encryptedData,
                createdAt: createdAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$VaultNoteAttachmentsTable, VaultNoteAttachment>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDatabase,
                    $VaultNoteAttachmentsTable,
                    VaultNoteAttachment
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$VaultNoteAttachmentsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $VaultNoteAttachmentsTable,
      VaultNoteAttachment,
      $$VaultNoteAttachmentsTableFilterComposer,
      $$VaultNoteAttachmentsTableOrderingComposer,
      $$VaultNoteAttachmentsTableAnnotationComposer,
      $$VaultNoteAttachmentsTableCreateCompanionBuilder,
      $$VaultNoteAttachmentsTableUpdateCompanionBuilder,
      (
        VaultNoteAttachment,
        BaseReferences<
          _$AppDatabase,
          $VaultNoteAttachmentsTable,
          VaultNoteAttachment
        >,
      ),
      VaultNoteAttachment,
      PrefetchHooks Function()
    >;
typedef $$RemoteQueueEntriesTableCreateCompanionBuilder =
    RemoteQueueEntriesCompanion Function({
      Value<int> id,
      Value<String> peerId,
      required String type,
      Value<String> payloadJson,
      required DateTime createdAt,
      Value<String> status,
      Value<String> error,
    });
typedef $$RemoteQueueEntriesTableUpdateCompanionBuilder =
    RemoteQueueEntriesCompanion Function({
      Value<int> id,
      Value<String> peerId,
      Value<String> type,
      Value<String> payloadJson,
      Value<DateTime> createdAt,
      Value<String> status,
      Value<String> error,
    });

class $$RemoteQueueEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $RemoteQueueEntriesTable> {
  $$RemoteQueueEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get type => $composableBuilder(
    column: $table.type,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get payloadJson => $composableBuilder(
    column: $table.payloadJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );
}

class $$RemoteQueueEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $RemoteQueueEntriesTable> {
  $$RemoteQueueEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get type => $composableBuilder(
    column: $table.type,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get payloadJson => $composableBuilder(
    column: $table.payloadJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$RemoteQueueEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $RemoteQueueEntriesTable> {
  $$RemoteQueueEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get peerId =>
      $composableBuilder(column: $table.peerId, builder: (column) => column);

  GeneratedColumn<String> get type =>
      $composableBuilder(column: $table.type, builder: (column) => column);

  GeneratedColumn<String> get payloadJson => $composableBuilder(
    column: $table.payloadJson,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);
}

class $$RemoteQueueEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $RemoteQueueEntriesTable,
          RemoteQueueEntry,
          $$RemoteQueueEntriesTableFilterComposer,
          $$RemoteQueueEntriesTableOrderingComposer,
          $$RemoteQueueEntriesTableAnnotationComposer,
          $$RemoteQueueEntriesTableCreateCompanionBuilder,
          $$RemoteQueueEntriesTableUpdateCompanionBuilder,
          (
            RemoteQueueEntry,
            BaseReferences<
              _$AppDatabase,
              $RemoteQueueEntriesTable,
              RemoteQueueEntry
            >,
          ),
          RemoteQueueEntry,
          PrefetchHooks Function()
        > {
  $$RemoteQueueEntriesTableTableManager(
    _$AppDatabase db,
    $RemoteQueueEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$RemoteQueueEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$RemoteQueueEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$RemoteQueueEntriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> peerId = const Value.absent(),
                Value<String> type = const Value.absent(),
                Value<String> payloadJson = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> error = const Value.absent(),
              }) => RemoteQueueEntriesCompanion(
                id: id,
                peerId: peerId,
                type: type,
                payloadJson: payloadJson,
                createdAt: createdAt,
                status: status,
                error: error,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> peerId = const Value.absent(),
                required String type,
                Value<String> payloadJson = const Value.absent(),
                required DateTime createdAt,
                Value<String> status = const Value.absent(),
                Value<String> error = const Value.absent(),
              }) => RemoteQueueEntriesCompanion.insert(
                id: id,
                peerId: peerId,
                type: type,
                payloadJson: payloadJson,
                createdAt: createdAt,
                status: status,
                error: error,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$RemoteQueueEntriesTable, RemoteQueueEntry>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDatabase,
                    $RemoteQueueEntriesTable,
                    RemoteQueueEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$RemoteQueueEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $RemoteQueueEntriesTable,
      RemoteQueueEntry,
      $$RemoteQueueEntriesTableFilterComposer,
      $$RemoteQueueEntriesTableOrderingComposer,
      $$RemoteQueueEntriesTableAnnotationComposer,
      $$RemoteQueueEntriesTableCreateCompanionBuilder,
      $$RemoteQueueEntriesTableUpdateCompanionBuilder,
      (
        RemoteQueueEntry,
        BaseReferences<
          _$AppDatabase,
          $RemoteQueueEntriesTable,
          RemoteQueueEntry
        >,
      ),
      RemoteQueueEntry,
      PrefetchHooks Function()
    >;
typedef $$NotificationEntriesTableCreateCompanionBuilder =
    NotificationEntriesCompanion Function({
      required String id,
      Value<String> deviceName,
      Value<String> packageName,
      Value<String> appName,
      Value<String> title,
      Value<String> body,
      required DateTime postedAt,
      Value<bool> canReply,
      Value<String> replyKey,
      Value<int> rowid,
    });
typedef $$NotificationEntriesTableUpdateCompanionBuilder =
    NotificationEntriesCompanion Function({
      Value<String> id,
      Value<String> deviceName,
      Value<String> packageName,
      Value<String> appName,
      Value<String> title,
      Value<String> body,
      Value<DateTime> postedAt,
      Value<bool> canReply,
      Value<String> replyKey,
      Value<int> rowid,
    });

class $$NotificationEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $NotificationEntriesTable> {
  $$NotificationEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get deviceName => $composableBuilder(
    column: $table.deviceName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get packageName => $composableBuilder(
    column: $table.packageName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get appName => $composableBuilder(
    column: $table.appName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get postedAt => $composableBuilder(
    column: $table.postedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get canReply => $composableBuilder(
    column: $table.canReply,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get replyKey => $composableBuilder(
    column: $table.replyKey,
    builder: (column) => ColumnFilters(column),
  );
}

class $$NotificationEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $NotificationEntriesTable> {
  $$NotificationEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get deviceName => $composableBuilder(
    column: $table.deviceName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get packageName => $composableBuilder(
    column: $table.packageName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get appName => $composableBuilder(
    column: $table.appName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get postedAt => $composableBuilder(
    column: $table.postedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get canReply => $composableBuilder(
    column: $table.canReply,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get replyKey => $composableBuilder(
    column: $table.replyKey,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$NotificationEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $NotificationEntriesTable> {
  $$NotificationEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get deviceName => $composableBuilder(
    column: $table.deviceName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get packageName => $composableBuilder(
    column: $table.packageName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get appName =>
      $composableBuilder(column: $table.appName, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<DateTime> get postedAt =>
      $composableBuilder(column: $table.postedAt, builder: (column) => column);

  GeneratedColumn<bool> get canReply =>
      $composableBuilder(column: $table.canReply, builder: (column) => column);

  GeneratedColumn<String> get replyKey =>
      $composableBuilder(column: $table.replyKey, builder: (column) => column);
}

class $$NotificationEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $NotificationEntriesTable,
          NotificationEntry,
          $$NotificationEntriesTableFilterComposer,
          $$NotificationEntriesTableOrderingComposer,
          $$NotificationEntriesTableAnnotationComposer,
          $$NotificationEntriesTableCreateCompanionBuilder,
          $$NotificationEntriesTableUpdateCompanionBuilder,
          (
            NotificationEntry,
            BaseReferences<
              _$AppDatabase,
              $NotificationEntriesTable,
              NotificationEntry
            >,
          ),
          NotificationEntry,
          PrefetchHooks Function()
        > {
  $$NotificationEntriesTableTableManager(
    _$AppDatabase db,
    $NotificationEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$NotificationEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$NotificationEntriesTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$NotificationEntriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> deviceName = const Value.absent(),
                Value<String> packageName = const Value.absent(),
                Value<String> appName = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> body = const Value.absent(),
                Value<DateTime> postedAt = const Value.absent(),
                Value<bool> canReply = const Value.absent(),
                Value<String> replyKey = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => NotificationEntriesCompanion(
                id: id,
                deviceName: deviceName,
                packageName: packageName,
                appName: appName,
                title: title,
                body: body,
                postedAt: postedAt,
                canReply: canReply,
                replyKey: replyKey,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> deviceName = const Value.absent(),
                Value<String> packageName = const Value.absent(),
                Value<String> appName = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> body = const Value.absent(),
                required DateTime postedAt,
                Value<bool> canReply = const Value.absent(),
                Value<String> replyKey = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => NotificationEntriesCompanion.insert(
                id: id,
                deviceName: deviceName,
                packageName: packageName,
                appName: appName,
                title: title,
                body: body,
                postedAt: postedAt,
                canReply: canReply,
                replyKey: replyKey,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$NotificationEntriesTable, NotificationEntry>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDatabase,
                    $NotificationEntriesTable,
                    NotificationEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$NotificationEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $NotificationEntriesTable,
      NotificationEntry,
      $$NotificationEntriesTableFilterComposer,
      $$NotificationEntriesTableOrderingComposer,
      $$NotificationEntriesTableAnnotationComposer,
      $$NotificationEntriesTableCreateCompanionBuilder,
      $$NotificationEntriesTableUpdateCompanionBuilder,
      (
        NotificationEntry,
        BaseReferences<
          _$AppDatabase,
          $NotificationEntriesTable,
          NotificationEntry
        >,
      ),
      NotificationEntry,
      PrefetchHooks Function()
    >;
typedef $$TransferHistoryTableCreateCompanionBuilder =
    TransferHistoryCompanion Function({
      required String id,
      Value<String> peerId,
      Value<String> peerName,
      Value<String> fileName,
      Value<String> category,
      Value<int> receivedBytes,
      Value<int> totalBytes,
      Value<bool> incoming,
      Value<String> status,
      Value<String?> error,
      Value<String> sha256,
      Value<String> localPath,
      Value<String> remoteRelativePath,
      Value<String> route,
      required DateTime startedAt,
      required DateTime updatedAt,
      Value<int> rowid,
    });
typedef $$TransferHistoryTableUpdateCompanionBuilder =
    TransferHistoryCompanion Function({
      Value<String> id,
      Value<String> peerId,
      Value<String> peerName,
      Value<String> fileName,
      Value<String> category,
      Value<int> receivedBytes,
      Value<int> totalBytes,
      Value<bool> incoming,
      Value<String> status,
      Value<String?> error,
      Value<String> sha256,
      Value<String> localPath,
      Value<String> remoteRelativePath,
      Value<String> route,
      Value<DateTime> startedAt,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });

class $$TransferHistoryTableFilterComposer
    extends Composer<_$AppDatabase, $TransferHistoryTable> {
  $$TransferHistoryTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get peerName => $composableBuilder(
    column: $table.peerName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get fileName => $composableBuilder(
    column: $table.fileName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get receivedBytes => $composableBuilder(
    column: $table.receivedBytes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get incoming => $composableBuilder(
    column: $table.incoming,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get remoteRelativePath => $composableBuilder(
    column: $table.remoteRelativePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get route => $composableBuilder(
    column: $table.route,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$TransferHistoryTableOrderingComposer
    extends Composer<_$AppDatabase, $TransferHistoryTable> {
  $$TransferHistoryTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get peerId => $composableBuilder(
    column: $table.peerId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get peerName => $composableBuilder(
    column: $table.peerName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get fileName => $composableBuilder(
    column: $table.fileName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get receivedBytes => $composableBuilder(
    column: $table.receivedBytes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get incoming => $composableBuilder(
    column: $table.incoming,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get remoteRelativePath => $composableBuilder(
    column: $table.remoteRelativePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get route => $composableBuilder(
    column: $table.route,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$TransferHistoryTableAnnotationComposer
    extends Composer<_$AppDatabase, $TransferHistoryTable> {
  $$TransferHistoryTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get peerId =>
      $composableBuilder(column: $table.peerId, builder: (column) => column);

  GeneratedColumn<String> get peerName =>
      $composableBuilder(column: $table.peerName, builder: (column) => column);

  GeneratedColumn<String> get fileName =>
      $composableBuilder(column: $table.fileName, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<int> get receivedBytes => $composableBuilder(
    column: $table.receivedBytes,
    builder: (column) => column,
  );

  GeneratedColumn<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get incoming =>
      $composableBuilder(column: $table.incoming, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);

  GeneratedColumn<String> get sha256 =>
      $composableBuilder(column: $table.sha256, builder: (column) => column);

  GeneratedColumn<String> get localPath =>
      $composableBuilder(column: $table.localPath, builder: (column) => column);

  GeneratedColumn<String> get remoteRelativePath => $composableBuilder(
    column: $table.remoteRelativePath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get route =>
      $composableBuilder(column: $table.route, builder: (column) => column);

  GeneratedColumn<DateTime> get startedAt =>
      $composableBuilder(column: $table.startedAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$TransferHistoryTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $TransferHistoryTable,
          TransferHistoryRow,
          $$TransferHistoryTableFilterComposer,
          $$TransferHistoryTableOrderingComposer,
          $$TransferHistoryTableAnnotationComposer,
          $$TransferHistoryTableCreateCompanionBuilder,
          $$TransferHistoryTableUpdateCompanionBuilder,
          (
            TransferHistoryRow,
            BaseReferences<
              _$AppDatabase,
              $TransferHistoryTable,
              TransferHistoryRow
            >,
          ),
          TransferHistoryRow,
          PrefetchHooks Function()
        > {
  $$TransferHistoryTableTableManager(
    _$AppDatabase db,
    $TransferHistoryTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$TransferHistoryTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$TransferHistoryTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$TransferHistoryTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> peerId = const Value.absent(),
                Value<String> peerName = const Value.absent(),
                Value<String> fileName = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<int> receivedBytes = const Value.absent(),
                Value<int> totalBytes = const Value.absent(),
                Value<bool> incoming = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<String> sha256 = const Value.absent(),
                Value<String> localPath = const Value.absent(),
                Value<String> remoteRelativePath = const Value.absent(),
                Value<String> route = const Value.absent(),
                Value<DateTime> startedAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => TransferHistoryCompanion(
                id: id,
                peerId: peerId,
                peerName: peerName,
                fileName: fileName,
                category: category,
                receivedBytes: receivedBytes,
                totalBytes: totalBytes,
                incoming: incoming,
                status: status,
                error: error,
                sha256: sha256,
                localPath: localPath,
                remoteRelativePath: remoteRelativePath,
                route: route,
                startedAt: startedAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> peerId = const Value.absent(),
                Value<String> peerName = const Value.absent(),
                Value<String> fileName = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<int> receivedBytes = const Value.absent(),
                Value<int> totalBytes = const Value.absent(),
                Value<bool> incoming = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<String> sha256 = const Value.absent(),
                Value<String> localPath = const Value.absent(),
                Value<String> remoteRelativePath = const Value.absent(),
                Value<String> route = const Value.absent(),
                required DateTime startedAt,
                required DateTime updatedAt,
                Value<int> rowid = const Value.absent(),
              }) => TransferHistoryCompanion.insert(
                id: id,
                peerId: peerId,
                peerName: peerName,
                fileName: fileName,
                category: category,
                receivedBytes: receivedBytes,
                totalBytes: totalBytes,
                incoming: incoming,
                status: status,
                error: error,
                sha256: sha256,
                localPath: localPath,
                remoteRelativePath: remoteRelativePath,
                route: route,
                startedAt: startedAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$TransferHistoryTable, TransferHistoryRow>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $TransferHistoryTable,
                    TransferHistoryRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$TransferHistoryTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $TransferHistoryTable,
      TransferHistoryRow,
      $$TransferHistoryTableFilterComposer,
      $$TransferHistoryTableOrderingComposer,
      $$TransferHistoryTableAnnotationComposer,
      $$TransferHistoryTableCreateCompanionBuilder,
      $$TransferHistoryTableUpdateCompanionBuilder,
      (
        TransferHistoryRow,
        BaseReferences<
          _$AppDatabase,
          $TransferHistoryTable,
          TransferHistoryRow
        >,
      ),
      TransferHistoryRow,
      PrefetchHooks Function()
    >;
typedef $$ChatMessageHistoriesTableCreateCompanionBuilder =
    ChatMessageHistoriesCompanion Function({
      Value<int> id,
      required String messageId,
      required String action,
      Value<String> previousBody,
      Value<String> newBody,
      required DateTime timestamp,
      Value<String> actorName,
    });
typedef $$ChatMessageHistoriesTableUpdateCompanionBuilder =
    ChatMessageHistoriesCompanion Function({
      Value<int> id,
      Value<String> messageId,
      Value<String> action,
      Value<String> previousBody,
      Value<String> newBody,
      Value<DateTime> timestamp,
      Value<String> actorName,
    });

class $$ChatMessageHistoriesTableFilterComposer
    extends Composer<_$AppDatabase, $ChatMessageHistoriesTable> {
  $$ChatMessageHistoriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get messageId => $composableBuilder(
    column: $table.messageId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get action => $composableBuilder(
    column: $table.action,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get previousBody => $composableBuilder(
    column: $table.previousBody,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get newBody => $composableBuilder(
    column: $table.newBody,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get timestamp => $composableBuilder(
    column: $table.timestamp,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get actorName => $composableBuilder(
    column: $table.actorName,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ChatMessageHistoriesTableOrderingComposer
    extends Composer<_$AppDatabase, $ChatMessageHistoriesTable> {
  $$ChatMessageHistoriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get messageId => $composableBuilder(
    column: $table.messageId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get action => $composableBuilder(
    column: $table.action,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get previousBody => $composableBuilder(
    column: $table.previousBody,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get newBody => $composableBuilder(
    column: $table.newBody,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get timestamp => $composableBuilder(
    column: $table.timestamp,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get actorName => $composableBuilder(
    column: $table.actorName,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ChatMessageHistoriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $ChatMessageHistoriesTable> {
  $$ChatMessageHistoriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get messageId =>
      $composableBuilder(column: $table.messageId, builder: (column) => column);

  GeneratedColumn<String> get action =>
      $composableBuilder(column: $table.action, builder: (column) => column);

  GeneratedColumn<String> get previousBody => $composableBuilder(
    column: $table.previousBody,
    builder: (column) => column,
  );

  GeneratedColumn<String> get newBody =>
      $composableBuilder(column: $table.newBody, builder: (column) => column);

  GeneratedColumn<DateTime> get timestamp =>
      $composableBuilder(column: $table.timestamp, builder: (column) => column);

  GeneratedColumn<String> get actorName =>
      $composableBuilder(column: $table.actorName, builder: (column) => column);
}

class $$ChatMessageHistoriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $ChatMessageHistoriesTable,
          ChatMessageHistoryRow,
          $$ChatMessageHistoriesTableFilterComposer,
          $$ChatMessageHistoriesTableOrderingComposer,
          $$ChatMessageHistoriesTableAnnotationComposer,
          $$ChatMessageHistoriesTableCreateCompanionBuilder,
          $$ChatMessageHistoriesTableUpdateCompanionBuilder,
          (
            ChatMessageHistoryRow,
            BaseReferences<
              _$AppDatabase,
              $ChatMessageHistoriesTable,
              ChatMessageHistoryRow
            >,
          ),
          ChatMessageHistoryRow,
          PrefetchHooks Function()
        > {
  $$ChatMessageHistoriesTableTableManager(
    _$AppDatabase db,
    $ChatMessageHistoriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChatMessageHistoriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChatMessageHistoriesTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$ChatMessageHistoriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> messageId = const Value.absent(),
                Value<String> action = const Value.absent(),
                Value<String> previousBody = const Value.absent(),
                Value<String> newBody = const Value.absent(),
                Value<DateTime> timestamp = const Value.absent(),
                Value<String> actorName = const Value.absent(),
              }) => ChatMessageHistoriesCompanion(
                id: id,
                messageId: messageId,
                action: action,
                previousBody: previousBody,
                newBody: newBody,
                timestamp: timestamp,
                actorName: actorName,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String messageId,
                required String action,
                Value<String> previousBody = const Value.absent(),
                Value<String> newBody = const Value.absent(),
                required DateTime timestamp,
                Value<String> actorName = const Value.absent(),
              }) => ChatMessageHistoriesCompanion.insert(
                id: id,
                messageId: messageId,
                action: action,
                previousBody: previousBody,
                newBody: newBody,
                timestamp: timestamp,
                actorName: actorName,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<
                    $ChatMessageHistoriesTable,
                    ChatMessageHistoryRow
                  >(table),
                  BaseReferences<
                    _$AppDatabase,
                    $ChatMessageHistoriesTable,
                    ChatMessageHistoryRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ChatMessageHistoriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $ChatMessageHistoriesTable,
      ChatMessageHistoryRow,
      $$ChatMessageHistoriesTableFilterComposer,
      $$ChatMessageHistoriesTableOrderingComposer,
      $$ChatMessageHistoriesTableAnnotationComposer,
      $$ChatMessageHistoriesTableCreateCompanionBuilder,
      $$ChatMessageHistoriesTableUpdateCompanionBuilder,
      (
        ChatMessageHistoryRow,
        BaseReferences<
          _$AppDatabase,
          $ChatMessageHistoriesTable,
          ChatMessageHistoryRow
        >,
      ),
      ChatMessageHistoryRow,
      PrefetchHooks Function()
    >;
typedef $$ChatGroupKeyEnvelopesTableCreateCompanionBuilder =
    ChatGroupKeyEnvelopesCompanion Function({
      required String groupId,
      required int epoch,
      required String keyId,
      required String memberDeviceId,
      Value<String> x25519PublicKey,
      Value<String> ephemeralPublicKey,
      Value<String> nonce,
      required String ciphertext,
      Value<String> signature,
      required DateTime createdAt,
      Value<int> rowid,
    });
typedef $$ChatGroupKeyEnvelopesTableUpdateCompanionBuilder =
    ChatGroupKeyEnvelopesCompanion Function({
      Value<String> groupId,
      Value<int> epoch,
      Value<String> keyId,
      Value<String> memberDeviceId,
      Value<String> x25519PublicKey,
      Value<String> ephemeralPublicKey,
      Value<String> nonce,
      Value<String> ciphertext,
      Value<String> signature,
      Value<DateTime> createdAt,
      Value<int> rowid,
    });

class $$ChatGroupKeyEnvelopesTableFilterComposer
    extends Composer<_$AppDatabase, $ChatGroupKeyEnvelopesTable> {
  $$ChatGroupKeyEnvelopesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get groupId => $composableBuilder(
    column: $table.groupId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get epoch => $composableBuilder(
    column: $table.epoch,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get keyId => $composableBuilder(
    column: $table.keyId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get memberDeviceId => $composableBuilder(
    column: $table.memberDeviceId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get ephemeralPublicKey => $composableBuilder(
    column: $table.ephemeralPublicKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get nonce => $composableBuilder(
    column: $table.nonce,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get ciphertext => $composableBuilder(
    column: $table.ciphertext,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get signature => $composableBuilder(
    column: $table.signature,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ChatGroupKeyEnvelopesTableOrderingComposer
    extends Composer<_$AppDatabase, $ChatGroupKeyEnvelopesTable> {
  $$ChatGroupKeyEnvelopesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get groupId => $composableBuilder(
    column: $table.groupId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get epoch => $composableBuilder(
    column: $table.epoch,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get keyId => $composableBuilder(
    column: $table.keyId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get memberDeviceId => $composableBuilder(
    column: $table.memberDeviceId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get ephemeralPublicKey => $composableBuilder(
    column: $table.ephemeralPublicKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get nonce => $composableBuilder(
    column: $table.nonce,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get ciphertext => $composableBuilder(
    column: $table.ciphertext,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get signature => $composableBuilder(
    column: $table.signature,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ChatGroupKeyEnvelopesTableAnnotationComposer
    extends Composer<_$AppDatabase, $ChatGroupKeyEnvelopesTable> {
  $$ChatGroupKeyEnvelopesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get groupId =>
      $composableBuilder(column: $table.groupId, builder: (column) => column);

  GeneratedColumn<int> get epoch =>
      $composableBuilder(column: $table.epoch, builder: (column) => column);

  GeneratedColumn<String> get keyId =>
      $composableBuilder(column: $table.keyId, builder: (column) => column);

  GeneratedColumn<String> get memberDeviceId => $composableBuilder(
    column: $table.memberDeviceId,
    builder: (column) => column,
  );

  GeneratedColumn<String> get x25519PublicKey => $composableBuilder(
    column: $table.x25519PublicKey,
    builder: (column) => column,
  );

  GeneratedColumn<String> get ephemeralPublicKey => $composableBuilder(
    column: $table.ephemeralPublicKey,
    builder: (column) => column,
  );

  GeneratedColumn<String> get nonce =>
      $composableBuilder(column: $table.nonce, builder: (column) => column);

  GeneratedColumn<String> get ciphertext => $composableBuilder(
    column: $table.ciphertext,
    builder: (column) => column,
  );

  GeneratedColumn<String> get signature =>
      $composableBuilder(column: $table.signature, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);
}

class $$ChatGroupKeyEnvelopesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $ChatGroupKeyEnvelopesTable,
          ChatGroupKeyEnvelopeRow,
          $$ChatGroupKeyEnvelopesTableFilterComposer,
          $$ChatGroupKeyEnvelopesTableOrderingComposer,
          $$ChatGroupKeyEnvelopesTableAnnotationComposer,
          $$ChatGroupKeyEnvelopesTableCreateCompanionBuilder,
          $$ChatGroupKeyEnvelopesTableUpdateCompanionBuilder,
          (
            ChatGroupKeyEnvelopeRow,
            BaseReferences<
              _$AppDatabase,
              $ChatGroupKeyEnvelopesTable,
              ChatGroupKeyEnvelopeRow
            >,
          ),
          ChatGroupKeyEnvelopeRow,
          PrefetchHooks Function()
        > {
  $$ChatGroupKeyEnvelopesTableTableManager(
    _$AppDatabase db,
    $ChatGroupKeyEnvelopesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChatGroupKeyEnvelopesTableFilterComposer(
                $db: db,
                $table: table,
              ),
          createOrderingComposer: () =>
              $$ChatGroupKeyEnvelopesTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$ChatGroupKeyEnvelopesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> groupId = const Value.absent(),
                Value<int> epoch = const Value.absent(),
                Value<String> keyId = const Value.absent(),
                Value<String> memberDeviceId = const Value.absent(),
                Value<String> x25519PublicKey = const Value.absent(),
                Value<String> ephemeralPublicKey = const Value.absent(),
                Value<String> nonce = const Value.absent(),
                Value<String> ciphertext = const Value.absent(),
                Value<String> signature = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ChatGroupKeyEnvelopesCompanion(
                groupId: groupId,
                epoch: epoch,
                keyId: keyId,
                memberDeviceId: memberDeviceId,
                x25519PublicKey: x25519PublicKey,
                ephemeralPublicKey: ephemeralPublicKey,
                nonce: nonce,
                ciphertext: ciphertext,
                signature: signature,
                createdAt: createdAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String groupId,
                required int epoch,
                required String keyId,
                required String memberDeviceId,
                Value<String> x25519PublicKey = const Value.absent(),
                Value<String> ephemeralPublicKey = const Value.absent(),
                Value<String> nonce = const Value.absent(),
                required String ciphertext,
                Value<String> signature = const Value.absent(),
                required DateTime createdAt,
                Value<int> rowid = const Value.absent(),
              }) => ChatGroupKeyEnvelopesCompanion.insert(
                groupId: groupId,
                epoch: epoch,
                keyId: keyId,
                memberDeviceId: memberDeviceId,
                x25519PublicKey: x25519PublicKey,
                ephemeralPublicKey: ephemeralPublicKey,
                nonce: nonce,
                ciphertext: ciphertext,
                signature: signature,
                createdAt: createdAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<
                    $ChatGroupKeyEnvelopesTable,
                    ChatGroupKeyEnvelopeRow
                  >(table),
                  BaseReferences<
                    _$AppDatabase,
                    $ChatGroupKeyEnvelopesTable,
                    ChatGroupKeyEnvelopeRow
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ChatGroupKeyEnvelopesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $ChatGroupKeyEnvelopesTable,
      ChatGroupKeyEnvelopeRow,
      $$ChatGroupKeyEnvelopesTableFilterComposer,
      $$ChatGroupKeyEnvelopesTableOrderingComposer,
      $$ChatGroupKeyEnvelopesTableAnnotationComposer,
      $$ChatGroupKeyEnvelopesTableCreateCompanionBuilder,
      $$ChatGroupKeyEnvelopesTableUpdateCompanionBuilder,
      (
        ChatGroupKeyEnvelopeRow,
        BaseReferences<
          _$AppDatabase,
          $ChatGroupKeyEnvelopesTable,
          ChatGroupKeyEnvelopeRow
        >,
      ),
      ChatGroupKeyEnvelopeRow,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$PairedDevicesTableTableManager get pairedDevices =>
      $$PairedDevicesTableTableManager(_db, _db.pairedDevices);
  $$SyncRulesTableTableManager get syncRules =>
      $$SyncRulesTableTableManager(_db, _db.syncRules);
  $$FileIndexTableTableManager get fileIndex =>
      $$FileIndexTableTableManager(_db, _db.fileIndex);
  $$SyncLogsTableTableManager get syncLogs =>
      $$SyncLogsTableTableManager(_db, _db.syncLogs);
  $$PasswordEntriesTableTableManager get passwordEntries =>
      $$PasswordEntriesTableTableManager(_db, _db.passwordEntries);
  $$TrustedNetworksTableTableManager get trustedNetworks =>
      $$TrustedNetworksTableTableManager(_db, _db.trustedNetworks);
  $$AppSettingsTableTableManager get appSettings =>
      $$AppSettingsTableTableManager(_db, _db.appSettings);
  $$IgnorePatternsTableTableManager get ignorePatterns =>
      $$IgnorePatternsTableTableManager(_db, _db.ignorePatterns);
  $$ContactRecordsTableTableManager get contactRecords =>
      $$ContactRecordsTableTableManager(_db, _db.contactRecords);
  $$KeyValueStoreTableTableManager get keyValueStore =>
      $$KeyValueStoreTableTableManager(_db, _db.keyValueStore);
  $$PasswordHistoriesTableTableManager get passwordHistories =>
      $$PasswordHistoriesTableTableManager(_db, _db.passwordHistories);
  $$ChatMessagesTableTableManager get chatMessages =>
      $$ChatMessagesTableTableManager(_db, _db.chatMessages);
  $$ChatThreadPinsTableTableManager get chatThreadPins =>
      $$ChatThreadPinsTableTableManager(_db, _db.chatThreadPins);
  $$TotpEntriesTableTableManager get totpEntries =>
      $$TotpEntriesTableTableManager(_db, _db.totpEntries);
  $$PasskeyEntriesTableTableManager get passkeyEntries =>
      $$PasskeyEntriesTableTableManager(_db, _db.passkeyEntries);
  $$VaultNotesTableTableManager get vaultNotes =>
      $$VaultNotesTableTableManager(_db, _db.vaultNotes);
  $$VaultNoteAttachmentsTableTableManager get vaultNoteAttachments =>
      $$VaultNoteAttachmentsTableTableManager(_db, _db.vaultNoteAttachments);
  $$RemoteQueueEntriesTableTableManager get remoteQueueEntries =>
      $$RemoteQueueEntriesTableTableManager(_db, _db.remoteQueueEntries);
  $$NotificationEntriesTableTableManager get notificationEntries =>
      $$NotificationEntriesTableTableManager(_db, _db.notificationEntries);
  $$TransferHistoryTableTableManager get transferHistory =>
      $$TransferHistoryTableTableManager(_db, _db.transferHistory);
  $$ChatMessageHistoriesTableTableManager get chatMessageHistories =>
      $$ChatMessageHistoriesTableTableManager(_db, _db.chatMessageHistories);
  $$ChatGroupKeyEnvelopesTableTableManager get chatGroupKeyEnvelopes =>
      $$ChatGroupKeyEnvelopesTableTableManager(_db, _db.chatGroupKeyEnvelopes);
}
