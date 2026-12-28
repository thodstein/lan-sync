/// Аудит безопасности и надёжности LAN Sync: оценка состояния шифрования,
/// блокировки, Vault, резервных копий, сети и обновлений с рекомендациями.
library;

import '../../vault/passwords/password_vault_service.dart';
import '../../core/auth/auth_service.dart';
import '../../core/database/app_database.dart';
import '../../core/database/db_encryption.dart';

/// Уровень важности пункта аудита.
enum AuditSeverity { ok, info, warning, critical }

/// Один пункт отчёта аудита.
class AuditItem {
  const AuditItem({
    required this.id,
    required this.title,
    required this.details,
    required this.severity,
    this.recommendation,
  });

  final String id;
  final String title;
  final String details;
  final AuditSeverity severity;
  final String? recommendation;
}

/// Итоговый отчёт аудита безопасности.
class SecurityAuditReport {
  const SecurityAuditReport({
    required this.generatedAt,
    required this.items,
    required this.score,
  });

  final DateTime generatedAt;
  final List<AuditItem> items;
  final int score;

  int get criticalCount =>
      items.where((item) => item.severity == AuditSeverity.critical).length;

  int get warningCount =>
      items.where((item) => item.severity == AuditSeverity.warning).length;

  bool get isHealthy => criticalCount == 0 && warningCount == 0;

  String get grade {
    if (score >= 90) {
      return 'Отлично';
    }
    if (score >= 75) {
      return 'Хорошо';
    }
    if (score >= 50) {
      return 'Требует внимания';
    }
    return 'Высокий риск';
  }
}

/// Факты о состоянии системы, собранные из сервисов (удобно тестировать).
class AuditFacts {
  const AuditFacts({
    required this.dbEncrypted,
    this.dbCipher,
    required this.pinSet,
    required this.biometricsEnabled,
    required this.lockTimeoutMinutes,
    required this.vaultInitialized,
    required this.recoveryConfirmed,
    required this.weakPasswords,
    required this.reusedPasswords,
    required this.breachedPasswords,
    required this.pairedDevices,
    required this.trustedOnlyNetwork,
    required this.webAccessEnabled,
    required this.relayEnabled,
    required this.autoUpdateEnabled,
    required this.betaChannel,
    this.lastBackupAt,
    this.lastBreachCheckAt,
  });

  final bool dbEncrypted;
  final String? dbCipher;
  final bool pinSet;
  final bool biometricsEnabled;
  final int lockTimeoutMinutes;
  final bool vaultInitialized;
  final bool recoveryConfirmed;
  final int weakPasswords;
  final int reusedPasswords;
  final int breachedPasswords;
  final int pairedDevices;
  final bool trustedOnlyNetwork;
  final bool webAccessEnabled;
  final bool relayEnabled;
  final bool autoUpdateEnabled;
  final bool betaChannel;
  final DateTime? lastBackupAt;
  final DateTime? lastBreachCheckAt;
}

/// Чистая функция построения отчёта (покрывается unit-тестами).
SecurityAuditReport buildSecurityAuditReport({
  required AuditFacts facts,
  required DateTime now,
}) {
  final items = <AuditItem>[];

  // 1. Шифрование базы данных.
  if (facts.dbEncrypted) {
    items.add(
      AuditItem(
        id: 'db_encryption',
        title: 'Шифрование базы данных',
        details:
            'База данных зашифрована через SQLCipher'
            '${facts.dbCipher == null || facts.dbCipher!.isEmpty ? '' : ' ${facts.dbCipher}'}.',
        severity: AuditSeverity.ok,
      ),
    );
  } else {
    items.add(
      const AuditItem(
        id: 'db_encryption',
        title: 'Шифрование базы данных',
        details: 'Локальная база данных не зашифрована (SQLCipher недоступен или ключ не подготовлен).',
        severity: AuditSeverity.warning,
        recommendation: 'Установите сборку с поддержкой SQLCipher и убедитесь, что хранилище ключей ОС доступно.',
      ),
    );
  }

  // 2. Блокировка приложения.
  if (facts.pinSet) {
    items.add(
      AuditItem(
        id: 'app_lock',
        title: 'Блокировка приложения',
        details: facts.biometricsEnabled
            ? 'PIN установлен, биометрия включена, автоблокировка через ${facts.lockTimeoutMinutes} мин.'
            : 'PIN установлен, биометрия выключена, автоблокировка через ${facts.lockTimeoutMinutes} мин.',
        severity: facts.lockTimeoutMinutes <= 15
            ? AuditSeverity.ok
            : AuditSeverity.warning,
        recommendation: facts.lockTimeoutMinutes <= 15
            ? null
            : 'Уменьшите таймаут автоблокировки до 5–10 минут.',
      ),
    );
  } else {
    items.add(
      const AuditItem(
        id: 'app_lock',
        title: 'Блокировка приложения',
        details: 'PIN не установлен — приложение не запрашивает подтверждение личности.',
        severity: AuditSeverity.warning,
        recommendation: 'Установите PIN в разделе «Устройства и безопасность».',
      ),
    );
  }

  // 3. Vault.
  if (!facts.vaultInitialized) {
    items.add(
      const AuditItem(
        id: 'vault',
        title: 'Хранилище паролей (Vault)',
        details: 'Vault ещё не создан или не используется на этом устройстве.',
        severity: AuditSeverity.info,
      ),
    );
  } else {
    items.add(
      AuditItem(
        id: 'vault_recovery',
        title: 'Ключ восстановления Vault',
        details: facts.recoveryConfirmed
            ? 'Recovery Key создан и подтверждён.'
            : 'Recovery Key не подтверждён — при потере устройства доступ к паролям будет невозможен.',
        severity: facts.recoveryConfirmed
            ? AuditSeverity.ok
            : AuditSeverity.warning,
        recommendation: facts.recoveryConfirmed
            ? null
            : 'Сохраните 25 слов Recovery Key в надёжном месте.',
      ),
    );
    final weakOrReused = facts.weakPasswords + facts.reusedPasswords;
    items.add(
      AuditItem(
        id: 'vault_passwords',
        title: 'Качество паролей Vault',
        details: weakOrReused == 0
            ? 'Слабых и повторно используемых паролей не обнаружено.'
            : 'Слабых паролей: ${facts.weakPasswords}, повторно используемых: ${facts.reusedPasswords}.',
        severity: weakOrReused == 0
            ? AuditSeverity.ok
            : (weakOrReused > 5
                  ? AuditSeverity.critical
                  : AuditSeverity.warning),
        recommendation: weakOrReused == 0
            ? null
            : 'Замените слабые и повторяющиеся пароли через генератор Vault.',
      ),
    );
    if (facts.breachedPasswords > 0) {
      items.add(
        AuditItem(
          id: 'vault_breach',
          title: 'Утечки паролей (HIBP)',
          details: 'В утечках найдено паролей: ${facts.breachedPasswords}.',
          severity: AuditSeverity.critical,
          recommendation: 'Срочно смените скомпрометированные пароли.',
        ),
      );
    } else if (facts.lastBreachCheckAt == null) {
      items.add(
        const AuditItem(
          id: 'vault_breach',
          title: 'Утечки паролей (HIBP)',
          details: 'Проверка утечек ещё не выполнялась.',
          severity: AuditSeverity.info,
          recommendation: 'Включите фоновый мониторинг утечек в разделе Vault.',
        ),
      );
    } else {
      final age = now.difference(facts.lastBreachCheckAt!);
      items.add(
        AuditItem(
          id: 'vault_breach',
          title: 'Утечки паролей (HIBP)',
          details:
              'Последняя проверка: ${age.inDays} дн. назад, утечек не найдено.',
          severity: age.inDays <= 14 ? AuditSeverity.ok : AuditSeverity.warning,
          recommendation: age.inDays <= 14
              ? null
              : 'Запустите проверку утечек ещё раз.',
        ),
      );
    }
  }

  // 4. Резервные копии 3-2-1.
  if (facts.lastBackupAt == null) {
    items.add(
      const AuditItem(
        id: 'backup_321',
        title: 'Резервные копии 3-2-1',
        details: 'Резервные копии ещё не создавались.',
        severity: AuditSeverity.warning,
        recommendation: 'Настройте резервное копирование в разделе «Резервные копии 3-2-1».',
      ),
    );
  } else {
    final ageDays = now.difference(facts.lastBackupAt!).inDays;
    items.add(
      AuditItem(
        id: 'backup_321',
        title: 'Резервные копии 3-2-1',
        details:
            'Последняя резервная копия создана ${ageDays <= 0 ? 'сегодня' : '$ageDays дн. назад'}.',
        severity: ageDays <= 7 ? AuditSeverity.ok : AuditSeverity.warning,
        recommendation: ageDays <= 7
            ? null
            : 'Создайте свежую резервную копию и проверьте второе хранилище.',
      ),
    );
  }

  // 5. Сеть и удалённый доступ.
  if (facts.trustedOnlyNetwork) {
    items.add(
      const AuditItem(
        id: 'network',
        title: 'Сеть',
        details: 'Синхронизация разрешена только в доверенных Wi-Fi сетях.',
        severity: AuditSeverity.ok,
      ),
    );
  } else {
    items.add(
      const AuditItem(
        id: 'network',
        title: 'Сеть',
        details: 'Режим «только доверенные сети» выключен.',
        severity: AuditSeverity.info,
        recommendation: 'Включите доверенные сети в настройках для защиты от синхронизации в публичных Wi-Fi.',
      ),
    );
  }
  if (facts.webAccessEnabled) {
    items.add(
      const AuditItem(
        id: 'web_access',
        title: 'Веб-доступ',
        details: 'Веб-кабинет включён и защищён токеном в ссылке.',
        severity: AuditSeverity.info,
        recommendation: 'Отключайте веб-доступ, когда он не нужен, и периодически обновляйте токен.',
      ),
    );
  }
  if (facts.relayEnabled) {
    items.add(
      const AuditItem(
        id: 'relay',
        title: 'Удалённый доступ через relay',
        details: 'Включён relay-туннель (трафик защищён E2EE, relay видит только шифрованные кадры).',
        severity: AuditSeverity.info,
        recommendation: 'Используйте собственный relay с TLS (wss://).',
      ),
    );
  }

  // 6. Обновления.
  items.add(
    AuditItem(
      id: 'updates',
      title: 'Обновления',
      details: facts.autoUpdateEnabled
          ? (facts.betaChannel
                ? 'Автопроверка обновлений включена, канал: beta (пре-релизы).'
                : 'Автопроверка обновлений включена, канал: stable.')
          : 'Автоматическая проверка обновлений выключена.',
      severity: facts.autoUpdateEnabled
          ? AuditSeverity.ok
          : AuditSeverity.warning,
      recommendation: facts.autoUpdateEnabled ? null : 'Включите автопроверку обновлений для своевременного получения исправлений безопасности.',
    ),
  );

  if (facts.pairedDevices == 0) {
    items.add(
      const AuditItem(
        id: 'pairing',
        title: 'Сопряжённые устройства',
        details: 'Нет ни одного сопряжённого устройства.',
        severity: AuditSeverity.info,
      ),
    );
  } else {
    items.add(
      AuditItem(
        id: 'pairing',
        title: 'Сопряжённые устройства',
        details: 'Сопряжено устройств: ${facts.pairedDevices}.',
        severity: AuditSeverity.ok,
      ),
    );
  }

  var score = 100;
  for (final item in items) {
    switch (item.severity) {
      case AuditSeverity.critical:
        score -= 25;
      case AuditSeverity.warning:
        score -= 10;
      case AuditSeverity.info:
      case AuditSeverity.ok:
        break;
    }
  }
  if (score < 0) {
    score = 0;
  }
  return SecurityAuditReport(generatedAt: now, items: items, score: score);
}

/// Сервис аудита: собирает факты из БД и сервисов и вызывает чистый построитель.
class SecurityAuditService {
  SecurityAuditService({
    required AppDatabase db,
    required PasswordVaultService vault,
    required AuthService auth,
    DbEncryptionStatus? encryptionStatus,
    DateTime Function()? clock,
  }) : _db = db,
       _vault = vault,
       _auth = auth,
       _encryptionStatus = encryptionStatus,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final PasswordVaultService _vault;
  final AuthService _auth;
  final DbEncryptionStatus? _encryptionStatus;
  final DateTime Function() _clock;

  Future<SecurityAuditReport> run() async {
    final now = _clock().toUtc();
    final truthy = (String? value) => value == 'true' || value == '1';
    final paired = await _db.getPairedDevices();
    final vaultInit = await _vault.isInitialized();
    var weak = 0;
    var reused = 0;
    var breached = 0;
    var recoveryConfirmed = false;
    DateTime? lastBreach;
    if (vaultInit) {
      try {
        final health = await _vault.analyzeHealth();
        weak = health.weakEntries;
        reused = health.reusedGroups;
      } catch (_) {}
      try {
        recoveryConfirmed = await _vault.isRecoveryKeyConfirmed();
      } catch (_) {}
      try {
        final findings = await _vault.lastBreachFindings();
        breached = findings.length;
        lastBreach = await _vault.lastBreachCheckAt();
      } catch (_) {}
    }
    DateTime? lastBackup;
    final backupRaw = await _db.getKv(KvKeys.backupLastAt);
    final backupMs = int.tryParse(backupRaw ?? '');
    if (backupMs != null) {
      lastBackup = DateTime.fromMillisecondsSinceEpoch(backupMs, isUtc: true);
    }
    final facts = AuditFacts(
      dbEncrypted: _encryptionStatus?.encrypted ?? false,
      dbCipher: _encryptionStatus?.cipher,
      pinSet: _auth.isPinSet,
      biometricsEnabled: _auth.biometricEnabled,
      lockTimeoutMinutes: _auth.lockTimeoutMinutes,
      vaultInitialized: vaultInit,
      recoveryConfirmed: recoveryConfirmed,
      weakPasswords: weak,
      reusedPasswords: reused,
      breachedPasswords: breached,
      pairedDevices: paired.length,
      trustedOnlyNetwork: truthy(await _db.getKv(KvKeys.trustedOnlyMode)),
      webAccessEnabled: truthy(await _db.getKv(KvKeys.webAccessEnabled)),
      relayEnabled: truthy(await _db.getKv(KvKeys.relayEnabled)),
      autoUpdateEnabled:
          (await _db.getKv(KvKeys.autoCheckUpdates, defaultValue: 'true')) !=
          'false',
      betaChannel: (await _db.getKv(KvKeys.updateChannel)) == 'beta',
      lastBackupAt: lastBackup,
      lastBreachCheckAt: lastBreach,
    );
    final report = buildSecurityAuditReport(facts: facts, now: now);
    try {
      await _db.setKv(
        KvKeys.securityAuditLastAt,
        '${now.millisecondsSinceEpoch}',
      );
    } catch (_) {}
    return report;
  }
}
