/// Privacy Gate для экранного зрения: чёрный список окон и запрет облака.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'voice_models.dart';

/// Политика обработки экрана (аналог Privacy Gate v2.0).
enum ScreenPrivacyPolicy { fullCloud, sanitizedCloud, strictLocal }

/// Описание активного окна (без содержимого).
class WindowInfo {
  const WindowInfo({
    required this.processName,
    required this.title,
    this.isForeground = true,
    this.passwordFieldFocused = false,
    this.monitorId = '',
  });

  final String processName;
  final String title;
  final bool isForeground;
  final bool passwordFieldFocused;
  final String monitorId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'processName': processName,
    'title': title,
    'isForeground': isForeground,
    'passwordFieldFocused': passwordFieldFocused,
    'monitorId': monitorId,
  };
}

/// Решение Privacy Gate по конкретному окну.
class ScreenPrivacyDecision {
  const ScreenPrivacyDecision({
    required this.policy,
    required this.cloudAllowed,
    required this.localOnly,
    required this.maskContent,
    required this.blackoutRequired,
    required this.matchedRule,
    required this.reason,
  });

  final ScreenPrivacyPolicy policy;
  final bool cloudAllowed;
  final bool localOnly;
  final bool maskContent;
  final bool blackoutRequired;
  final String matchedRule;
  final String reason;

  bool get isSensitive => !cloudAllowed || maskContent || blackoutRequired;
}

/// Запись аудита Privacy Gate (без заголовков окон и содержимого).
class ScreenPrivacyAuditEntry {
  const ScreenPrivacyAuditEntry({
    required this.at,
    required this.processName,
    required this.titleHash,
    required this.policy,
    required this.cloudRequested,
    required this.cloudBlocked,
    required this.action,
    required this.matchedRule,
  });

  final DateTime at;
  final String processName;
  final String titleHash;
  final ScreenPrivacyPolicy policy;
  final bool cloudRequested;
  final bool cloudBlocked;
  final String action;
  final String matchedRule;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'at': at.toUtc().millisecondsSinceEpoch,
    'process': processName,
    'titleHash': titleHash,
    'policy': policy.name,
    'cloudRequested': cloudRequested,
    'cloudBlocked': cloudBlocked,
    'action': action,
    'rule': matchedRule,
  };
}

/// Исключение при попытке отправить чувствительное окно в облако.
class ScreenPrivacyViolation implements Exception {
  const ScreenPrivacyViolation(this.message);

  final String message;

  @override
  String toString() => 'ScreenPrivacyViolation: $message';
}

/// Детерминированный Privacy Gate экрана.
class ScreenPrivacyGate {
  ScreenPrivacyGate({
    DateTime Function()? clock,
    Set<String>? blacklistedProcesses,
    Set<String>? blacklistedTitleKeywords,
    Set<String>? strictLocalProcesses,
    Set<String>? strictLocalTitleKeywords,
    this.maxAuditEntries = 500,
  }) : _clock = clock ?? DateTime.now,
       _blacklistedProcesses = _normalizeSet(
         blacklistedProcesses ?? defaultBlacklistedProcesses,
       ),
       _blacklistedTitleKeywords = _normalizeSet(
         blacklistedTitleKeywords ?? defaultBlacklistedTitleKeywords,
       ),
       _strictLocalProcesses = _normalizeSet(
         strictLocalProcesses ?? defaultStrictLocalProcesses,
       ),
       _strictLocalTitleKeywords = _normalizeSet(
         strictLocalTitleKeywords ?? defaultStrictLocalTitleKeywords,
       );

  /// Менеджеры паролей и банковские приложения: облако запрещено, экран
  /// маскируется чёрным кадром.
  static const Set<String> defaultBlacklistedProcesses = <String>{
    'keepass',
    'bitwarden',
    '1password',
    'lastpass',
    'dashlane',
    'nordpass',
    'enpass',
    'keeper',
    'roboform',
    'sberbank',
    'sber',
    'tinkoff',
    'tbank',
    'alfabank',
    'alfa',
    'vtb',
    'gazprombank',
    'raiffeisen',
    'sovcombank',
    'otkritie',
    'psbank',
    'monobank',
    'privat24',
    'privatbank',
    'kaspi',
    'halyk',
    'homebank',
    'revolut',
    'wise',
    'paypal',
    'banking',
  };

  static const Set<String> defaultBlacklistedTitleKeywords = <String>{
    'keepass',
    'bitwarden',
    '1password',
    'lastpass',
    'пароль',
    'password',
    'сбербанк',
    'тинькофф',
    'tinkoff',
    'банк',
    'bank',
    'paypal',
    'revolut',
  };

  /// STRICT_LOCAL/DocRadar и личные директории: только локальный VLM.
  static const Set<String> defaultStrictLocalProcesses = <String>{
    'docradar',
    'strict_local',
  };

  static const Set<String> defaultStrictLocalTitleKeywords = <String>{
    'docradar',
    'strict_local',
    'strict local',
    'строгий локальный',
    'документы',
    'личное',
    'семья',
  };

  final DateTime Function() _clock;
  final Set<String> _blacklistedProcesses;
  final Set<String> _blacklistedTitleKeywords;
  final Set<String> _strictLocalProcesses;
  final Set<String> _strictLocalTitleKeywords;
  final int maxAuditEntries;
  final List<ScreenPrivacyAuditEntry> _audit = <ScreenPrivacyAuditEntry>[];

  List<ScreenPrivacyAuditEntry> get auditLog =>
      List<ScreenPrivacyAuditEntry>.unmodifiable(_audit);

  void clearAudit() => _audit.clear();

  static Set<String> _normalizeSet(Set<String> source) {
    return source
        .map((item) => item.trim().toLowerCase())
        .where((item) => item.isNotEmpty)
        .toSet();
  }

  /// Проверяет окно и возвращает решение; при [cloudRequested] фиксирует
  /// попытку облачной обработки в аудите.
  ScreenPrivacyDecision evaluate(
    WindowInfo window, {
    bool cloudRequested = false,
    ScreenPrivacyPolicy basePolicy = ScreenPrivacyPolicy.sanitizedCloud,
  }) {
    final process = window.processName.toLowerCase();
    final title = window.title.toLowerCase();
    String? blacklistPattern;
    for (final pattern in _blacklistedProcesses) {
      if (process.contains(pattern)) {
        blacklistPattern = 'process:$pattern';
        break;
      }
    }
    if (blacklistPattern == null) {
      for (final pattern in _blacklistedTitleKeywords) {
        if (title.contains(pattern)) {
          blacklistPattern = 'title:$pattern';
          break;
        }
      }
    }
    if (blacklistPattern != null || window.passwordFieldFocused) {
      final rule = blacklistPattern ?? 'password_field';
      final decision = ScreenPrivacyDecision(
        policy: ScreenPrivacyPolicy.strictLocal,
        cloudAllowed: false,
        localOnly: true,
        maskContent: true,
        blackoutRequired: true,
        matchedRule: rule,
        reason: window.passwordFieldFocused
            ? 'Фокус в поле пароля — экран маскируется'
            : 'Окно в чёрном списке ($rule) — облако запрещено',
      );
      _recordAudit(window, decision, cloudRequested: cloudRequested);
      return decision;
    }

    String? strictLocalRule;
    for (final pattern in _strictLocalProcesses) {
      if (process.contains(pattern)) {
        strictLocalRule = 'process:$pattern';
        break;
      }
    }
    if (strictLocalRule == null) {
      for (final pattern in _strictLocalTitleKeywords) {
        if (title.contains(pattern)) {
          strictLocalRule = 'title:$pattern';
          break;
        }
      }
    }
    if (strictLocalRule != null ||
        basePolicy == ScreenPrivacyPolicy.strictLocal) {
      final rule = strictLocalRule ?? 'policy:strict_local';
      final decision = ScreenPrivacyDecision(
        policy: ScreenPrivacyPolicy.strictLocal,
        cloudAllowed: false,
        localOnly: true,
        maskContent: false,
        blackoutRequired: false,
        matchedRule: rule,
        reason: 'STRICT_LOCAL ($rule) — только локальная обработка',
      );
      _recordAudit(window, decision, cloudRequested: cloudRequested);
      return decision;
    }

    final cloudAllowed = basePolicy != ScreenPrivacyPolicy.strictLocal;
    final decision = ScreenPrivacyDecision(
      policy: basePolicy,
      cloudAllowed: cloudAllowed,
      localOnly: !cloudAllowed,
      maskContent: false,
      blackoutRequired: false,
      matchedRule: 'default',
      reason: cloudAllowed
          ? 'Разрешена облачная обработка (${basePolicy.name})'
          : 'Локальная обработка',
    );
    _recordAudit(window, decision, cloudRequested: cloudRequested);
    return decision;
  }

  void _recordAudit(
    WindowInfo window,
    ScreenPrivacyDecision decision, {
    required bool cloudRequested,
  }) {
    final cloudBlocked = cloudRequested && !decision.cloudAllowed;
    final action = decision.blackoutRequired
        ? 'blackout'
        : (cloudBlocked
              ? 'blocked_cloud'
              : (decision.localOnly ? 'local_only' : 'allowed'));
    final entry = ScreenPrivacyAuditEntry(
      at: _clock(),
      processName: _sanitizeProcessName(window.processName),
      titleHash: _hashTitle(window.title),
      policy: decision.policy,
      cloudRequested: cloudRequested,
      cloudBlocked: cloudBlocked,
      action: action,
      matchedRule: decision.matchedRule,
    );
    _audit.insert(0, entry);
    if (_audit.length > maxAuditEntries) {
      _audit.removeRange(maxAuditEntries, _audit.length);
    }
  }

  /// Проверка перед отправкой в облачный VLM (защита в глубину).
  void assertCloudAllowed(ScreenPrivacyDecision decision) {
    if (!decision.cloudAllowed) {
      throw ScreenPrivacyViolation(
        'Облачная обработка экрана запрещена: ${decision.reason}',
      );
    }
  }

  /// Заменяет содержимое кадра на чёрный экран (без исходных пикселей).
  CapturedFrame redactFrame(
    CapturedFrame frame,
    ScreenPrivacyDecision decision,
  ) {
    if (!decision.maskContent && !decision.blackoutRequired) {
      return frame;
    }
    final pixelBytes = frame.width * frame.height * 4;
    final paddedBytes = pixelBytes < 64 ? 64 : pixelBytes;
    final black = Uint8List(paddedBytes);
    return frame.copyWith(imageBytes: black, mimeType: 'image/rgba');
  }

  static String _sanitizeProcessName(String value) {
    final base = value.trim().toLowerCase();
    if (base.isEmpty) {
      return 'unknown';
    }
    final cleaned = base.replaceAll(RegExp(r'[^a-z0-9._-]'), '');
    return cleaned.length <= 64 ? cleaned : cleaned.substring(0, 64);
  }

  static String _hashTitle(String title) {
    final digest = crypto.sha256.convert(utf8.encode(title));
    return digest.toString().substring(0, 16);
  }
}
