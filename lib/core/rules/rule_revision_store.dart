/// Подписанные ревизии правил автоматизации (Rules Engine 4.0).
///
/// Каждое сохранение списка правил записывает ревизию в
/// `KvKeys.automationRuleRevisions`: канонический JSON правил, SHA-256 и
/// (опционально) подпись Ed25519. Хранится не более [maxRevisions] ревизий.
/// Откат возможен только к ревизии с корректной контрольной суммой; для
/// подписанной ревизии обязательна проверка подписи, а неподписанную
/// ревизию можно откатить только в legacy-режиме без настроенной подписи.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import '../crypto/crypto_service.dart';
import '../database/app_database.dart';
import 'rules_engine.dart';

/// Подписывает канонический payload ревизии и возвращает подпись
/// (например, base64 Ed25519).
typedef RuleRevisionSigner = Future<String> Function(String payload);

/// Проверяет подпись ревизии по payload.
typedef RuleRevisionVerifier = Future<bool> Function(
  String payload,
  String signature,
);

/// Ошибка ревизии/отката правил (понятный текст на русском).
class RuleRevisionException implements Exception {
  const RuleRevisionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Канонический payload, который подписывается для ревизии.
String ruleRevisionSigningPayload({
  required int at,
  required String rollbackOf,
  required String rulesJson,
}) {
  return 'lansync-rules-rev-v1\n$at\n$rollbackOf\n$rulesJson';
}

/// Одна сохранённая ревизия списка правил.
class RuleRevision {
  const RuleRevision({
    required this.id,
    required this.at,
    required this.rulesJson,
    required this.sha256,
    this.signature = '',
    this.signed = false,
    this.rollbackOf = '',
    this.ruleCount = 0,
  });

  final String id;

  /// Время создания, миллисекунды UTC.
  final int at;

  /// Канонический JSON списка правил.
  final String rulesJson;

  /// SHA-256 (hex) от [rulesJson].
  final String sha256;

  /// Подпись Ed25519 (base64) канонического payload или пустая строка.
  final String signature;

  final bool signed;

  /// ID ревизии-источника при откате (пусто для обычного сохранения).
  final String rollbackOf;

  /// Количество правил в ревизии.
  final int ruleCount;

  DateTime get atLocal =>
      DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).toLocal();

  String get signingPayload => ruleRevisionSigningPayload(
    at: at,
    rollbackOf: rollbackOf,
    rulesJson: rulesJson,
  );

  String get shortSha => sha256.length <= 12 ? sha256 : sha256.substring(0, 12);

  bool get isRollback => rollbackOf.isNotEmpty;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'at': at,
      'rulesJson': rulesJson,
      'sha256': sha256,
      'signature': signature,
      'signed': signed,
      'rollbackOf': rollbackOf,
      'ruleCount': ruleCount,
    };
  }

  factory RuleRevision.fromJson(Map<String, dynamic> json) {
    final rawAt = json['at'];
    var at = 0;
    if (rawAt is num) {
      at = rawAt.toInt();
    } else if (rawAt is String) {
      at = int.tryParse(rawAt) ?? 0;
    }
    return RuleRevision(
      id: '${json['id'] ?? ''}',
      at: at,
      rulesJson: '${json['rulesJson'] ?? ''}',
      sha256: '${json['sha256'] ?? ''}',
      signature: '${json['signature'] ?? ''}',
      signed: json['signed'] == true,
      rollbackOf: '${json['rollbackOf'] ?? ''}',
      ruleCount: (json['ruleCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Результат проверки ревизии.
class RuleRevisionVerification {
  const RuleRevisionVerification({
    required this.exists,
    required this.valid,
    required this.signed,
    required this.hashValid,
    required this.signatureValid,
    this.message = '',
    this.revision,
  });

  final bool exists;
  final bool valid;
  final bool signed;
  final bool hashValid;
  final bool signatureValid;
  final String message;
  final RuleRevision? revision;
}

/// Результат отката к ревизии.
class RuleRollbackResult {
  const RuleRollbackResult({
    required this.revision,
    required this.rules,
    required this.legacyUnsigned,
    required this.rolledBackFrom,
    this.warning = '',
  });

  /// Новая ревизия, созданная после отката (с `rollbackOf`).
  final RuleRevision revision;
  final List<AutomationRule> rules;

  /// `true` — откат неподписанной ревизии в режиме без подписи.
  final bool legacyUnsigned;
  final String rolledBackFrom;
  final String warning;
}

/// Хранилище ревизий правил.
class RuleRevisionStore {
  RuleRevisionStore({
    required AppDatabase db,
    DateTime Function()? clock,
    RuleRevisionSigner? signer,
    RuleRevisionVerifier? verifier,
    this.maxRevisions = defaultMaxRevisions,
  }) : _db = db,
       _clock = clock ?? DateTime.now,
       _signer = signer,
       _verifier = verifier;

  /// Хранилище с подписью/проверкой через ключ устройства [CryptoService].
  factory RuleRevisionStore.crypto({
    required AppDatabase db,
    required CryptoService crypto,
    DateTime Function()? clock,
    int maxRevisions = defaultMaxRevisions,
  }) {
    final store = RuleRevisionStore(
      db: db,
      clock: clock,
      maxRevisions: maxRevisions,
    );
    store.attachCryptoSigner(crypto);
    return store;
  }

  static const int defaultMaxRevisions = 50;

  final AppDatabase _db;
  final DateTime Function() _clock;
  final int maxRevisions;

  RuleRevisionSigner? _signer;
  RuleRevisionVerifier? _verifier;

  /// Настроена ли подпись новых ревизий.
  bool get signingEnabled => _signer != null;

  /// Настроена ли проверка подписи.
  bool get verificationEnabled => _verifier != null;

  /// Подключает функции подписи/проверки без пересоздания хранилища.
  void attachSigner({
    required RuleRevisionSigner signer,
    required RuleRevisionVerifier verifier,
  }) {
    _signer = signer;
    _verifier = verifier;
  }

  /// Подключает подпись/проверку Ed25519 ключом устройства из [CryptoService].
  void attachCryptoSigner(CryptoService crypto) {
    attachSigner(
      signer: (payload) async {
        final signature = await crypto.sign(utf8.encode(payload));
        return base64Encode(signature);
      },
      verifier: (payload, signature) async {
        try {
          final identity = await crypto.identity;
          return await crypto.verifySignature(
            message: utf8.encode(payload),
            signature: base64Decode(signature),
            publicKey: identity.ed25519PublicKey,
          );
        } catch (_) {
          return false;
        }
      },
    );
  }

  /// Загружает ревизии (новые первыми, не более [maxRevisions]).
  Future<List<RuleRevision>> listRevisions() async {
    final raw = await _db.getKv(KvKeys.automationRuleRevisions);
    if (raw == null || raw.trim().isEmpty) {
      return const <RuleRevision>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <RuleRevision>[];
      }
      final revisions = <RuleRevision>[];
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        final revision = RuleRevision.fromJson(Map<String, dynamic>.from(item));
        if (revision.id.isNotEmpty && revision.rulesJson.isNotEmpty) {
          revisions.add(revision);
        }
      }
      if (revisions.length > maxRevisions) {
        revisions.removeRange(maxRevisions, revisions.length);
      }
      return revisions;
    } catch (_) {
      return const <RuleRevision>[];
    }
  }

  /// Сохраняет правила в KV и записывает новую ревизию (с подписью, если
  /// настроен signer). Бросает [RuleValidationException] при нарушении
  /// лимитов и [RuleRevisionException] при ошибке подписи.
  Future<RuleRevision> saveRulesWithRevision(
    List<AutomationRule> rules, {
    String? rollbackOf,
  }) async {
    final error = validateAutomationRulesForStorage(rules);
    if (error != null) {
      throw RuleValidationException(error);
    }
    final rulesJson = canonicalJsonEncode(
      rules.map((rule) => rule.toJson()).toList(growable: false),
    );
    final existing = await listRevisions();
    final at = _clock().toUtc().millisecondsSinceEpoch;
    final baseId = 'rev-$at';
    var id = baseId;
    var suffix = 1;
    while (existing.any((revision) => revision.id == id)) {
      id = '$baseId-${suffix++}';
    }
    final digest = crypto.sha256.convert(utf8.encode(rulesJson)).toString();
    final rollbackFrom = rollbackOf ?? '';
    var signature = '';
    var signed = false;
    final signer = _signer;
    if (signer != null) {
      final payload = ruleRevisionSigningPayload(
        at: at,
        rollbackOf: rollbackFrom,
        rulesJson: rulesJson,
      );
      final rawSignature = (await signer(payload)).trim();
      if (rawSignature.isEmpty) {
        throw const RuleRevisionException('Подпись ревизии не сформирована');
      }
      signature = rawSignature;
      signed = true;
    }
    final revision = RuleRevision(
      id: id,
      at: at,
      rulesJson: rulesJson,
      sha256: digest,
      signature: signature,
      signed: signed,
      rollbackOf: rollbackFrom,
      ruleCount: rules.length,
    );
    await _db.setKv(KvKeys.automationRules, rulesJson);
    final next = <RuleRevision>[revision, ...existing];
    if (next.length > maxRevisions) {
      next.removeRange(maxRevisions, next.length);
    }
    await _db.setKv(
      KvKeys.automationRuleRevisions,
      jsonEncode(next.map((item) => item.toJson()).toList(growable: false)),
    );
    return revision;
  }

  /// Проверяет ревизию по id: SHA-256 и (для подписанной) Ed25519.
  Future<RuleRevisionVerification> verifyRevision(String id) async {
    final revisions = await listRevisions();
    RuleRevision? revision;
    for (final item in revisions) {
      if (item.id == id) {
        revision = item;
        break;
      }
    }
    if (revision == null) {
      return const RuleRevisionVerification(
        exists: false,
        valid: false,
        signed: false,
        hashValid: false,
        signatureValid: false,
        message: 'Ревизия не найдена',
      );
    }
    final actualHash = crypto.sha256
        .convert(utf8.encode(revision.rulesJson))
        .toString();
    final hashValid =
        actualHash == revision.sha256 && revision.sha256.isNotEmpty;
    var signatureValid = true;
    String message;
    if (!revision.signed) {
      message = hashValid
          ? 'Ревизия без подписи (проверена контрольная сумма)'
          : 'Контрольная сумма ревизии не совпадает';
    } else if (!hashValid) {
      signatureValid = false;
      message = 'Контрольная сумма ревизии не совпадает';
    } else if (revision.signature.trim().isEmpty) {
      signatureValid = false;
      message = 'Подпись ревизии отсутствует';
    } else {
      final verifier = _verifier;
      if (verifier == null) {
        signatureValid = false;
        message = 'Нет проверяющего ключа для подписанной ревизии';
      } else {
        try {
          signatureValid = await verifier(
            revision.signingPayload,
            revision.signature,
          );
        } catch (_) {
          signatureValid = false;
        }
        message = signatureValid
            ? 'Подпись и контрольная сумма верны'
            : 'Подпись ревизии недействительна';
      }
    }
    final valid = hashValid && signatureValid;
    return RuleRevisionVerification(
      exists: true,
      valid: valid,
      signed: revision.signed,
      hashValid: hashValid,
      signatureValid: signatureValid,
      message: message,
      revision: revision,
    );
  }

  /// Откатывает правила к ревизии [id], создавая новую ревизию с
  /// `rollbackOf = id`.
  ///
  /// Повреждённая ревизия (несовпадение SHA-256) отклоняется всегда.
  /// Подписанная ревизия требует доступного проверяющего ключа и валидной
  /// подписи. Неподписанную ревизию можно откатить только если подпись в
  /// хранилище не настроена (legacy-режим), с флагом [RuleRollbackResult.legacyUnsigned].
  Future<RuleRollbackResult> rollbackRevision(String id) async {
    final verification = await verifyRevision(id);
    if (!verification.exists) {
      throw const RuleRevisionException('Ревизия не найдена');
    }
    if (!verification.hashValid) {
      throw const RuleRevisionException(
        'Ревизия повреждена: контрольная сумма не совпадает',
      );
    }
    final revision = verification.revision!;
    if (revision.signed && !verification.signatureValid) {
      throw RuleRevisionException('Откат запрещён: ${verification.message}');
    }
    final legacyUnsigned = !revision.signed;
    if (legacyUnsigned && signingEnabled) {
      throw const RuleRevisionException(
        'Неподписанная ревизия не может быть откачена при включённой подписи',
      );
    }
    final List<AutomationRule> restored;
    try {
      final decoded = jsonDecode(revision.rulesJson);
      if (decoded is! List) {
        throw const FormatException('Ожидался список правил');
      }
      restored = <AutomationRule>[];
      for (final item in decoded) {
        if (item is! Map) {
          throw const FormatException('Некорректная запись правила');
        }
        final rule = AutomationRule.fromJson(Map<String, dynamic>.from(item));
        if (rule.id.isEmpty) {
          throw const FormatException('Правило без ID');
        }
        restored.add(rule);
      }
    } catch (_) {
      throw const RuleRevisionException(
        'Не удалось прочитать правила из ревизии',
      );
    }
    final validationError = validateAutomationRulesForStorage(restored);
    if (validationError != null) {
      throw RuleRevisionException(
        'Ревизия содержит некорректные правила: $validationError',
      );
    }
    final nextRevision = await saveRulesWithRevision(restored, rollbackOf: id);
    return RuleRollbackResult(
      revision: nextRevision,
      rules: List<AutomationRule>.unmodifiable(restored),
      legacyUnsigned: legacyUnsigned,
      rolledBackFrom: id,
      warning: legacyUnsigned
          ? 'Откат выполнен без проверки подписи: ревизия не подписана, '
                'подпись не настроена'
          : '',
    );
  }

  /// Очищает историю ревизий (локально).
  Future<void> clearRevisions() async {
    await _db.removeKv(KvKeys.automationRuleRevisions);
  }
}
