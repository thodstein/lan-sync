/// Rules Engine 3.0: рантайм событийных правил автоматизации.
///
/// Обрабатывает триггеры `deviceConnected`, `networkChanged`, `syncCompleted`,
/// `cron`, `chatEvent` и выполняет действия `notify`, `findDevice`, `syncNow`,
/// `sendChat`, `sendClipboard`, `cleanup`, `runScript`, `webhook`. Старые правила
/// (`schedule`/`network`/`device`/`filter`) и старые действия
/// (`pause`/`allow`/`skip`) остаются за [RulesEngine] и здесь игнорируются.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../database/app_database.dart';
import '../models/file_models.dart';
import '../utils/device_conditions.dart';
import 'rule_webhook_client.dart';
import 'rules_engine.dart';

/// Провайдер текущего состояния сети для условий/триггеров Rules Engine 4.0.
typedef NetworkStateProvider = Future<NetworkState?> Function();

/// Провайдер локальной проверки геозоны.
///
/// Наружу и в хранилище передаётся только идентификатор безопасной зоны;
/// координаты не покидают устройство и не сохраняются в правилах/истории.
abstract class GeofenceProvider {
  Future<bool> isInsideZone(String zoneId);
}

/// Аргументы вызова внешнего скрипта (без shell-интерполяции).
class RuleScriptInvocation {
  const RuleScriptInvocation({
    required this.ruleId,
    required this.scriptPath,
    required this.args,
  });

  final String ruleId;
  final String scriptPath;
  final List<String> args;
}

/// Результат запуска скрипта.
class RuleScriptResult {
  const RuleScriptResult({
    required this.ok,
    this.exitCode,
    this.output,
    this.error,
  });

  final bool ok;
  final int? exitCode;
  final String? output;
  final String? error;
}

/// Разбирает строку аргументов скрипта в список без запуска оболочки.
///
/// Поддерживаются пробелы/табы/переводы строк как разделители, одинарные и
/// двойные кавычки для группировки (`"--foo bar" baz` → `['--foo bar', 'baz']`),
/// экранирование кавычек/пробела обратным слэшем. Незакрытая кавычка просто
/// продолжает токен до конца строки (без исключения).
List<String> parseScriptArgs(String raw) {
  final args = <String>[];
  final current = StringBuffer();
  var inToken = false;
  String? quote;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else if (ch == '\\' &&
          quote == '"' &&
          i + 1 < raw.length &&
          (raw[i + 1] == '"' || raw[i + 1] == '\\')) {
        i++;
        current.write(raw[i]);
      } else {
        current.write(ch);
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
      inToken = true;
    } else if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
      if (inToken) {
        args.add(current.toString());
        current.clear();
        inToken = false;
      }
    } else if (ch == '\\' &&
        i + 1 < raw.length &&
        (raw[i + 1] == '"' || raw[i + 1] == "'" || raw[i + 1] == ' ')) {
      // Экранирование пробела/кавычки вне кавычек (Windows-пути сохраняются).
      i++;
      current.write(raw[i]);
      inToken = true;
    } else {
      current.write(ch);
      inToken = true;
    }
  }
  if (inToken) {
    args.add(current.toString());
  }
  return args;
}

String _truncateText(String value, int maxLength) {
  if (value.length <= maxLength) {
    return value;
  }
  return value.substring(0, maxLength);
}

class _TriggerEvent {
  const _TriggerEvent({
    this.peerId = '',
    this.peerName = '',
    this.platform = '',
    this.ssid = '',
    this.isChat = false,
    this.chatBody = '',
    this.chatKind = '',
    this.groupId = '',
    this.chatKinds,
    this.charging,
    this.batteryLevel,
    this.network,
    this.geofenceZoneId = '',
    this.geofenceLabel = '',
    this.geofenceInside,
    this.nowLocal,
  });

  final String peerId;
  final String peerName;
  final String platform;
  final String ssid;
  final bool isChat;
  final String chatBody;
  final String chatKind;
  final String groupId;
  final Set<String>? chatKinds;
  final bool? charging;
  final int? batteryLevel;
  final NetworkState? network;
  final String geofenceZoneId;
  final String geofenceLabel;
  final bool? geofenceInside;
  final DateTime? nowLocal;
}

/// Результат dry-run проверки правила: действие не выполняется, история и
/// состояние триггеров не изменяются.
class RuleDryRunResult {
  const RuleDryRunResult({
    required this.valid,
    required this.summary,
    this.wouldTriggerNow,
    this.errors = const <String>[],
    this.warnings = const <String>[],
    this.steps = const <String>[],
    this.conditionSteps = const <RuleConditionStep>[],
  });

  final bool valid;

  /// `true` — условие выполнено сейчас; `false` — нет; `null` — правило
  /// зависит от будущего события или контекста, который недоступен.
  final bool? wouldTriggerNow;
  final String summary;
  final List<String> errors;
  final List<String> warnings;
  final List<String> steps;

  /// Пошаговая трассировка предусловия `conditionGroup` (если задано).
  final List<RuleConditionStep> conditionSteps;

  String get statusLabel {
    if (!valid) {
      return 'Есть ошибки';
    }
    if (wouldTriggerNow == true) {
      return 'Сработает сейчас';
    }
    if (wouldTriggerNow == false) {
      return 'Сейчас не сработает';
    }
    return 'Условия корректны';
  }
}

/// Сервис выполнения событийных правил.
///
/// Конструктор принимает инъекции колбэков и потоков, чтобы сервис был
/// тестируемым без платформы: по умолчанию колбэки отсутствуют (действия
/// записывают `skipped`/`error` в историю), `isWindowsProvider` по умолчанию
/// использует [Platform.isWindows], а `scriptRunner` — безопасный Windows-only
/// запуск процесса без оболочки.
class RuleAutomationService {
  RuleAutomationService({
    required AppDatabase db,
    DateTime Function()? clock,
    RulesEngine? engine,
    this.notify,
    this.findDevice,
    this.syncNow,
    this.sendChat,
    this.sendClipboard,
    this.cleanup,
    bool Function()? isWindowsProvider,
    this.scriptRunner,
    this.webhookClient,
    this.connectionIdsProvider,
    this.ssidProvider,
    this.powerInfoProvider,
    this.networkStateProvider,
    this.geofenceProvider,
    this.chatEvents,
    this.engineStates,
    this.cronTickInterval = const Duration(seconds: 30),
    this.connectionPollInterval = const Duration(seconds: 10),
    this.networkPollInterval = const Duration(seconds: 15),
    this.chargingPollInterval = const Duration(seconds: 20),
    this.geofencePollInterval = const Duration(seconds: 20),
    this.networkStatePollInterval = const Duration(seconds: 15),
    this.webhookMaxPerMinute = 10,
    this.webhookMaxPerHour = 60,
  }) : _db = db,
       _clock = clock ?? DateTime.now,
       _isWindowsProvider = isWindowsProvider ?? _defaultIsWindows {
    _engine = engine ?? RulesEngine(db: _db, clock: _clock);
  }

  static bool _defaultIsWindows() => Platform.isWindows;

  final AppDatabase _db;
  final DateTime Function() _clock;
  final bool Function() _isWindowsProvider;
  late final RulesEngine _engine;

  // Колбэки действий (null — действие недоступно).
  final Future<bool> Function({
    required String title,
    required String body,
    int id,
  })?
  notify;
  final Future<bool> Function({
    String? peerId,
    String? peerName,
    String? devicePattern,
  })?
  findDevice;
  final Future<void> Function()? syncNow;
  final Future<void> Function(
    String text, {
    String? peerId,
    String? devicePattern,
  })?
  sendChat;
  final Future<void> Function(String text)? sendClipboard;
  final Future<String?> Function()? cleanup;

  /// Тестовый/кастомный запуск скрипта. Если задан, существование файла не
  /// проверяется (но разрешение пути и Windows-фильтр проверяются всегда).
  final Future<RuleScriptResult> Function(RuleScriptInvocation invocation)?
  scriptRunner;

  /// Клиент действия `webhook`. Если не задан, правило с действием webhook
  /// записывает ошибку «HTTP-действие не настроено» в историю.
  RuleWebhookClient? webhookClient;

  // Источники событий/опросов.
  final Future<Set<String>> Function()? connectionIdsProvider;
  final Future<String?> Function()? ssidProvider;
  final PowerInfoProvider? powerInfoProvider;
  final NetworkStateProvider? networkStateProvider;
  final GeofenceProvider? geofenceProvider;
  final Stream<ChatMessageRow>? chatEvents;
  final Stream<SyncEngineSnapshot>? engineStates;

  final Duration cronTickInterval;
  final Duration connectionPollInterval;
  final Duration networkPollInterval;
  final Duration chargingPollInterval;
  final Duration geofencePollInterval;
  final Duration networkStatePollInterval;

  /// Глобальный лимит webhook-запросов в минуту (0 или меньше — без лимита).
  final int webhookMaxPerMinute;

  /// Глобальный лимит webhook-запросов в час (0 или меньше — без лимита).
  final int webhookMaxPerHour;

  // Таймеры и подписки.
  bool _started = false;
  bool _disposed = false;
  Timer? _cronTimer;
  Timer? _connectionTimer;
  Timer? _networkTimer;
  Timer? _chargingTimer;
  Timer? _geofenceTimer;
  Timer? _networkStateTimer;
  StreamSubscription<ChatMessageRow>? _chatSubscription;
  StreamSubscription<SyncEngineSnapshot>? _engineSubscription;

  // Состояние триггеров.
  Set<String>? _connectedIds;
  String? _lastSsid;
  bool? _lastCharging;
  final Map<String, ({String zoneId, bool inside})> _lastGeofence =
      <String, ({String zoneId, bool inside})>{};
  String? _lastNetworkSignature;
  bool _engineWasBusy = false;
  final Map<String, String> _lastCronMinute = <String, String>{};
  final Map<String, String> _lastTimeReachedDay = <String, String>{};
  final Map<String, int> _lastFiredAtMs = <String, int>{};
  final List<int> _webhookAttemptsMs = <int>[];
  int _historySequence = 0;

  // Последовательная очередь обработки событий (история без гонок).
  Future<void> _eventQueue = Future<void>.value();

  /// Запускает таймеры cron/опроса и подписки на потоки. Идемпотентно.
  ///
  /// Первый снимок подключений/сети запоминается как базовый и не вызывает
  /// событий. Если поток был закрыт или остановлен через [stop], повторный
  /// [start] создаёт подписки заново (потоки должны быть broadcast).
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    final chat = chatEvents;
    if (chat != null) {
      _chatSubscription = chat.listen((message) {
        unawaited(handleChatEvent(message));
      });
    }
    final states = engineStates;
    if (states != null) {
      _engineSubscription = states.listen(_onEngineSnapshot);
    }
    _cronTimer = Timer.periodic(cronTickInterval, (_) {
      final now = _clock().toLocal();
      unawaited(evaluateCron(now));
      unawaited(evaluateTimeReached(now));
    });
    if (connectionIdsProvider != null) {
      _connectionTimer = Timer.periodic(connectionPollInterval, (_) {
        unawaited(pollConnections());
      });
    }
    if (ssidProvider != null) {
      _networkTimer = Timer.periodic(networkPollInterval, (_) {
        unawaited(pollNetwork());
      });
    }
    if (powerInfoProvider != null) {
      _chargingTimer = Timer.periodic(chargingPollInterval, (_) {
        unawaited(pollCharging());
      });
    }
    if (geofenceProvider != null) {
      _geofenceTimer = Timer.periodic(geofencePollInterval, (_) {
        unawaited(pollGeofence());
      });
    }
    if (networkStateProvider != null) {
      _networkStateTimer = Timer.periodic(networkStatePollInterval, (_) {
        unawaited(pollNetworkState());
      });
    }
  }

  /// Останавливает таймеры и отменяет подписки. Идемпотентно.
  Future<void> stop() async {
    _started = false;
    _cronTimer?.cancel();
    _cronTimer = null;
    _connectionTimer?.cancel();
    _connectionTimer = null;
    _networkTimer?.cancel();
    _networkTimer = null;
    _chargingTimer?.cancel();
    _chargingTimer = null;
    _geofenceTimer?.cancel();
    _geofenceTimer = null;
    _networkStateTimer?.cancel();
    _networkStateTimer = null;
    final chatSub = _chatSubscription;
    _chatSubscription = null;
    if (chatSub != null) {
      await chatSub.cancel();
    }
    final engineSub = _engineSubscription;
    _engineSubscription = null;
    if (engineSub != null) {
      await engineSub.cancel();
    }
  }

  /// Полностью останавливает сервис и дожидается текущих событий. Повторный
  /// вызов безопасен.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await stop();
    await waitForEvents();
  }

  /// Ждёт завершения всех поставленных в очередь событий (для тестов и
  /// корректного завершения приложения).
  Future<void> waitForEvents() async {
    while (true) {
      final current = _eventQueue;
      await current;
      if (identical(current, _eventQueue)) {
        return;
      }
    }
  }

  void _enqueue(Future<void> Function() task) {
    if (_disposed) {
      return;
    }
    _eventQueue = _eventQueue.then((_) async {
      try {
        await task();
      } catch (_) {
        // Ошибка одного правила/события не должна ломать очередь.
      }
    });
  }

  Future<void> _runEnqueued(Future<void> Function() task) {
    if (_disposed) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _eventQueue = _eventQueue.then((_) async {
      try {
        await task();
      } catch (_) {
        // Ошибка одного правила/события не должна ломать очередь.
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    });
    return completer.future;
  }

  // ---------------------------------------------------------------------------
  // Публичные обработчики событий
  // ---------------------------------------------------------------------------

  /// Явное событие подключения устройства. Можно вызывать из основного
  /// приложения при получении соединения; также используется при опросе
  /// [connectionIdsProvider] для новых ID (без имени/платформы).
  void handleDeviceConnected(
    String peerId, {
    String peerName = '',
    String platform = '',
  }) {
    final id = peerId.trim();
    if (id.isEmpty || _disposed) {
      return;
    }
    _connectedIds?.add(id);
    _enqueue(
      () => _evaluateDeviceConnectedRules(
        peerId: id,
        peerName: peerName.trim(),
        platform: platform.trim(),
      ),
    );
  }

  /// Событие отключения устройства: ID забывается, чтобы повторное
  /// подключение снова считалось новым событием.
  void handleDeviceDisconnected(String peerId) {
    final id = peerId.trim();
    if (id.isEmpty) {
      return;
    }
    _connectedIds?.remove(id);
  }

  /// Событие смены сети. Пустой SSID игнорируется; повтор того же SSID —
  /// не событие. Явный вызов с новым непустым SSID всегда считается сменой.
  Future<void> handleNetworkChanged(String? ssid) {
    return _runEnqueued(() => _processExplicitNetworkChanged(ssid));
  }

  /// Событие завершения синхронизации (например, переход `isBusy` true→false).
  Future<void> handleSyncCompleted() {
    return _runEnqueued(_evaluateSyncCompletedRules);
  }

  /// Проверяет правило без выполнения действия и без записи в историю.
  ///
  /// Валидирует обязательные поля и условия, проверяет готовность действия
  /// (разрешение скрипта, заданный текст, обработчики) и по возможности
  /// оценивает, сработало бы правило в текущем контексте. Для источников
  /// контекста можно передать [nowLocal], [currentSsid], [connectedPeerIds]
  /// (иначе используются часы сервиса и провайдеры подключений/сети).
  Future<RuleDryRunResult> dryRunRule(
    AutomationRule rule, {
    DateTime? nowLocal,
    String? currentSsid,
    Set<String>? connectedPeerIds,
    List<String>? webhookAllowlist,
    NetworkState? networkState,
    int? batteryLevel,
    bool? charging,
    String? geofenceZoneId,
    bool? geofenceInside,
  }) async {
    final errors = <String>[];
    final warnings = <String>[];
    final steps = <String>[];
    bool? wouldTriggerNow;
    String? webhookPlan;
    String? actionPlan;
    List<RuleConditionStep> conditionSteps = const <RuleConditionStep>[];

    if (rule.name.trim().isEmpty) {
      errors.add('Не задано название правила');
    }
    final isEvent = rule.isEventTrigger;
    final legacyAction =
        rule.action == AutomationRuleAction.pause ||
        rule.action == AutomationRuleAction.allow ||
        rule.action == AutomationRuleAction.skip;
    if (isEvent && legacyAction) {
      errors.add(
        'Для событийного правила действие «${rule.action.label}» не выполняется — выберите уведомление, синхронизацию, отправку, скрипт или HTTP-запрос',
      );
    }
    if (!isEvent && !legacyAction) {
      errors.add(
        'Для правила типа «${rule.type.label}» поддерживаются только действия «Отложить / запретить», «Разрешить» и «Пропускать»',
      );
    }

    switch (rule.type) {
      case AutomationRuleType.schedule:
        final hasStart = rule.startMinute >= 0;
        final hasEnd = rule.endMinute >= 0;
        if (rule.startMinute > 1439 || rule.endMinute > 1439) {
          errors.add('Окно времени должно быть в пределах 00:00–23:59');
        }
        if (hasStart != hasEnd) {
          warnings.add(
            'Задана только одна граница окна времени — окно не применяется',
          );
        }
      case AutomationRuleType.network:
        if (!rule.requireTrusted &&
            rule.networkType.trim().isEmpty &&
            rule.ssidPattern.trim().isEmpty) {
          errors.add(
            'Укажите маску SSID или включите «Только доверенные сети»',
          );
        }
        if (rule.networkType.trim().isNotEmpty &&
            !const <String>{
              'any',
              'wifi',
              'mobile',
              'roaming',
              'offline',
            }.contains(rule.networkType.trim().toLowerCase())) {
          errors.add('Неизвестный тип сети: «${rule.networkType}»');
        }
      case AutomationRuleType.device:
        if (rule.devicePattern.trim().isEmpty && rule.platform.trim().isEmpty) {
          errors.add('Укажите маску устройства или платформу');
        }
      case AutomationRuleType.filter:
        if (rule.category.trim().isEmpty &&
            rule.pattern.trim().isEmpty &&
            rule.minSizeMb <= 0 &&
            rule.maxSizeMb <= 0) {
          errors.add('Задайте хотя бы одно условие фильтра файлов');
        }
        if (rule.minSizeMb > 0 &&
            rule.maxSizeMb > 0 &&
            rule.minSizeMb > rule.maxSizeMb) {
          errors.add('Минимальный размер больше максимального');
        }
      case AutomationRuleType.cron:
        final cronError = CronExpression.validate(rule.cronExpression);
        if (cronError != null) {
          errors.add('Некорректное cron-выражение: $cronError');
        }
      case AutomationRuleType.chatEvent:
        final kind = rule.chatEventKind.trim().toLowerCase();
        if (!const <String>{
          '',
          'text',
          'attachment',
          'voice',
          'group',
        }.contains(kind)) {
          errors.add('Неизвестный тип события чата: «$kind»');
        }
      case AutomationRuleType.geofence:
        final zone = rule.geofence;
        if (zone == null) {
          errors.add('Для правила геозоны не задана зона');
        } else {
          final zoneError = zone.validate();
          if (zoneError != null) {
            errors.add(zoneError);
          }
        }
      case AutomationRuleType.timeReached:
        if (rule.atMinute < 0 || rule.atMinute > 1439) {
          errors.add('Время срабатывания должно быть в диапазоне 00:00–23:59');
        }
        if ((rule.daysMask & 127) == 0) {
          errors.add('Не выбран ни один день недели');
        }
      case AutomationRuleType.networkChanged:
        if (rule.networkType.trim().isNotEmpty &&
            !const <String>{
              'any',
              'wifi',
              'mobile',
              'roaming',
              'offline',
            }.contains(rule.networkType.trim().toLowerCase())) {
          errors.add('Неизвестный тип сети: «${rule.networkType}»');
        }
      case AutomationRuleType.deviceConnected:
      case AutomationRuleType.syncCompleted:
      case AutomationRuleType.charging:
        break;
    }

    final conditionError = RuleCondition.validate(rule.conditionGroup);
    if (conditionError != null) {
      errors.add('Некорректное условие правила: $conditionError');
    }

    if (rule.cooldownSeconds < 0 || rule.cooldownSeconds > 3600) {
      errors.add('Пауза между срабатываниями должна быть от 0 до 3600 секунд');
    }

    // Готовность действия.
    switch (rule.action) {
      case AutomationRuleAction.notify:
        if (notify == null) {
          warnings.add('Обработчик уведомлений не настроен в этой среде');
        }
        actionPlan = rule.message.trim().isEmpty
            ? 'Будет показано системное уведомление со стандартным текстом события.'
            : 'Будет показано системное уведомление с текстом правила.';
      case AutomationRuleAction.findDevice:
        if (findDevice == null) {
          warnings.add('Обработчик поиска устройства не настроен в этой среде');
        }
        final target = rule.devicePattern.trim();
        actionPlan = target.isEmpty
            ? 'Будет выполнен поиск активного/первого устройства.'
            : 'Будет выполнен поиск устройства по маске «$target».';
      case AutomationRuleAction.syncNow:
        if (syncNow == null) {
          warnings.add('Обработчик синхронизации не настроен в этой среде');
        }
        actionPlan = 'Будет запущена синхронизация со всеми устройствами.';
      case AutomationRuleAction.sendChat:
        if (rule.message.trim().isEmpty &&
            rule.type != AutomationRuleType.chatEvent) {
          errors.add('Укажите текст сообщения для чата');
        }
        if (sendChat == null) {
          warnings.add('Обработчик отправки в чат не настроен в этой среде');
        }
        actionPlan = rule.message.trim().isEmpty
            ? 'Будет отправлен ответ текстом входящего сообщения.'
            : 'Будет отправлено сообщение в LAN-чат.';
      case AutomationRuleAction.sendClipboard:
        if (rule.message.trim().isEmpty) {
          errors.add('Укажите текст для буфера обмена');
        }
        if (sendClipboard == null) {
          warnings.add(
            'Обработчик отправки в буфер обмена не настроен в этой среде',
          );
        }
        actionPlan = 'Текст будет отправлен в LAN-буфер обмена.';
      case AutomationRuleAction.cleanup:
        if (cleanup == null) {
          warnings.add('Обработчик очистки не настроен в этой среде');
        }
        actionPlan =
            'Будет выполнена очистка завершённых передач и временных файлов.';
      case AutomationRuleAction.runScript:
        final path = rule.scriptPath.trim();
        if (path.isEmpty) {
          errors.add('Укажите путь к скрипту');
        } else if (!_isWindowsProvider()) {
          errors.add('Действие «Запустить скрипт» доступно только на Windows');
        } else {
          var approved = false;
          try {
            approved = await _engine.isScriptApproved(path);
          } catch (_) {
            approved = false;
          }
          if (!approved) {
            errors.add(
              'Скрипт не разрешён: $path (разрешите его в редакторе правила)',
            );
          }
          final argsCount = parseScriptArgs(rule.scriptArgs).length;
          actionPlan =
              'Будет запущен скрипт ${p.basename(path)} '
              '(аргументов: $argsCount); при dry-run не выполняется.';
        }
      case AutomationRuleAction.webhook:
        final methodError = validateWebhookMethod(rule.webhookMethod);
        if (methodError != null) {
          errors.add(methodError);
        }
        final method = normalizeWebhookMethod(rule.webhookMethod);
        List<String> allowlist;
        if (webhookAllowlist != null) {
          allowlist = webhookAllowlist;
        } else {
          try {
            allowlist = await _engine.loadWebhookAllowlist();
          } catch (_) {
            allowlist = const <String>[];
            warnings.add(
              'Не удалось загрузить список разрешённых адресов webhook',
            );
          }
        }
        final urlCheck = validateWebhookUrl(
          rule.webhookUrl,
          allowlist: allowlist,
        );
        if (!urlCheck.valid) {
          errors.add(urlCheck.error ?? 'Некорректный URL webhook');
        } else {
          webhookPlan = '$method ${urlCheck.normalizedUrl}';
          actionPlan =
              'Будет отправлен HTTP-запрос без выполнения при dry-run.';
        }
        if (webhookClient == null) {
          warnings.add('HTTP-клиент webhook не настроен в этой среде');
        }
      case AutomationRuleAction.pause:
        actionPlan =
            'Правило отложит автосинхронизацию или применение действия.';
      case AutomationRuleAction.allow:
        actionPlan =
            'Правило разрешит действие и перекроет более ранние запреты.';
      case AutomationRuleAction.skip:
        actionPlan = 'Правило пропустит подходящие файлы или устройства.';
    }

    steps.add('Триггер: ${rule.type.label} · ${rule.conditionLabel}');
    steps.add('Действие: ${rule.action.label}');
    if (actionPlan != null) {
      steps.add('План действия: $actionPlan');
    }
    if (webhookPlan != null) {
      steps.add('HTTP-запрос: $webhookPlan');
      steps.add('Сетевые и DNS-запросы при dry-run не выполняются.');
    }
    if (rule.message.trim().isNotEmpty) {
      final preview = _truncateText(rule.message.trim(), 160);
      steps.add('Текст действия: $preview');
    }
    if (rule.cooldownSeconds > 0) {
      steps.add('Cooldown между срабатываниями: ${rule.cooldownSeconds} с');
    }

    // Контекст для условий и новых триггеров (провайдеры опрашиваются без
    // побочных эффектов; ошибки провайдеров трактуются как «нет данных»).
    final now = nowLocal ?? _clock().toLocal();
    NetworkState? effectiveNetwork = networkState;
    if (effectiveNetwork == null && networkStateProvider != null) {
      effectiveNetwork = await _readNetworkState();
    }
    int? effectiveBattery = batteryLevel;
    bool? effectiveCharging = charging;
    if (effectiveBattery == null || effectiveCharging == null) {
      final power = await _readPower();
      effectiveBattery ??= power.batteryLevel;
      effectiveCharging ??= power.charging;
    }
    String? resolvedSsid = currentSsid;
    if (resolvedSsid == null && ssidProvider != null) {
      try {
        resolvedSsid = await ssidProvider!();
      } catch (_) {
        resolvedSsid = null;
      }
    }
    resolvedSsid ??= effectiveNetwork?.ssid;
    Set<String>? resolvedPeerIds = connectedPeerIds;
    if (resolvedPeerIds == null && connectionIdsProvider != null) {
      try {
        resolvedPeerIds = await connectionIdsProvider!();
      } catch (_) {
        resolvedPeerIds = null;
      }
    }

    // Геозона: только ID/метка, без координат.
    String? targetGeofenceZone = rule.geofence?.zoneId.trim();
    if (targetGeofenceZone == null || targetGeofenceZone.isEmpty) {
      final zones = rule.conditionGroup?.referencedGeofenceZones();
      if (zones != null && zones.isNotEmpty) {
        targetGeofenceZone = zones.first;
      }
    }
    bool? resolvedGeofenceInside = geofenceInside;
    if (geofenceZoneId != null &&
        geofenceZoneId.trim().isNotEmpty &&
        targetGeofenceZone != null &&
        geofenceZoneId.trim() != targetGeofenceZone) {
      resolvedGeofenceInside = null;
    }
    if (resolvedGeofenceInside == null &&
        targetGeofenceZone != null &&
        geofenceProvider != null) {
      try {
        resolvedGeofenceInside = await geofenceProvider!.isInsideZone(
          targetGeofenceZone,
        );
      } catch (_) {
        resolvedGeofenceInside = null;
      }
    }

    RuleEvaluationContext buildConditionContext() {
      return RuleEvaluationContext(
        nowLocal: now,
        batteryLevel: effectiveBattery,
        charging: effectiveCharging,
        network: effectiveNetwork,
        ssid: resolvedSsid,
        trustedNetwork: effectiveNetwork?.trusted,
        connectedPeerIds: resolvedPeerIds,
        geofenceZoneId: targetGeofenceZone,
        geofenceInside: resolvedGeofenceInside,
      );
    }

    if (errors.isEmpty) {
      if (!rule.enabled) {
        wouldTriggerNow = false;
        steps.add('Правило выключено переключателем — срабатывания не будет.');
      } else {
        switch (rule.type) {
          case AutomationRuleType.schedule:
          case AutomationRuleType.network:
          case AutomationRuleType.device:
          case AutomationRuleType.filter:
            wouldTriggerNow = null;
            steps.add(
              'Правило применяется при автосинхронизации или приёме манифеста; '
              'dry-run подтвердил корректность его условий.',
            );
          case AutomationRuleType.deviceConnected:
            final ids = resolvedPeerIds;
            if (ids == null) {
              warnings.add(
                'Нет источника списка подключённых устройств — срабатывание сейчас не оценить',
              );
            } else if (ids.isEmpty) {
              wouldTriggerNow = false;
              steps.add('Сейчас подключённых устройств нет.');
            } else {
              final pattern = rule.devicePattern.trim();
              final matchedIds = pattern.isEmpty
                  ? ids.toList()
                  : ids.where((id) => ruleGlobMatch(pattern, id)).toList();
              if (matchedIds.isEmpty) {
                wouldTriggerNow = false;
                steps.add(
                  'Ни одно из подключённых устройств (${ids.length}) не совпадает с маской «$pattern».',
                );
              } else if (rule.platform.trim().isNotEmpty) {
                wouldTriggerNow = null;
                steps.add(
                  'Сейчас есть подходящие по ID устройства (${matchedIds.length}); платформа проверится в момент подключения.',
                );
              } else {
                wouldTriggerNow = true;
                steps.add(
                  'Условие выполнено для ${matchedIds.length} подключённых устройств; правило сработает при подключении подходящего устройства.',
                );
              }
            }
          case AutomationRuleType.networkChanged:
            final normalized = (resolvedSsid ?? '').trim();
            final network = effectiveNetwork;
            if (normalized.isEmpty && network == null) {
              warnings.add(
                'Нет данных о текущей сети — срабатывание сейчас не оценить',
              );
              wouldTriggerNow = null;
            } else {
              final pattern = rule.ssidPattern.trim();
              var matches = true;
              var unknown = false;
              if (pattern.isNotEmpty &&
                  (normalized.isEmpty || !ruleGlobMatch(pattern, normalized))) {
                matches = false;
              }
              final wantedType = rule.networkType.trim().toLowerCase();
              if (matches && wantedType.isNotEmpty && wantedType != 'any') {
                if (network == null) {
                  unknown = true;
                } else if (!network.matchesType(wantedType)) {
                  matches = false;
                }
              }
              if (matches && rule.requireTrusted) {
                if (network == null) {
                  unknown = true;
                } else if (!network.trusted) {
                  matches = false;
                }
              }
              if (unknown) {
                wouldTriggerNow = null;
                warnings.add(
                  'Нет данных о типе/доверенности сети — срабатывание сейчас не оценить',
                );
                steps.add(
                  'Текущая сеть «$normalized» известна, но состояние сети не передано.',
                );
              } else {
                wouldTriggerNow = matches;
                steps.add(
                  matches
                      ? 'Текущая сеть «$normalized» совпадает с условием.'
                      : 'Текущая сеть «$normalized» не совпадает с маской «$pattern» или типом сети.',
                );
              }
            }
          case AutomationRuleType.syncCompleted:
            wouldTriggerNow = null;
            steps.add(
              'Сработает при следующем завершении синхронизации (событие).',
            );
          case AutomationRuleType.cron:
            final cron = CronExpression.parse(rule.cronExpression);
            final matches = cron.matches(now);
            wouldTriggerNow = matches;
            steps.add(
              matches
                  ? 'Текущее время ${_formatDateTimeShort(now)} совпадает с cron-выражением.'
                  : 'Текущее время ${_formatDateTimeShort(now)} не совпадает с cron-выражением.',
            );
            final next = _nextCronMatch(cron, now, const Duration(days: 7));
            steps.add(
              next == null
                  ? 'В ближайшие 7 дней совпадений по cron не найдено.'
                  : 'Ближайшее срабатывание: ${_formatDateTimeShort(next)}.',
            );
          case AutomationRuleType.chatEvent:
            wouldTriggerNow = null;
            final kind = rule.chatEventKind.trim().toLowerCase();
            final kindText = switch (kind) {
              '' => 'любое входящее сообщение',
              'text' => 'входящее текстовое сообщение',
              'attachment' => 'входящее сообщение с вложением',
              'voice' => 'входящее голосовое сообщение',
              'group' => 'входящее сообщение в группе',
              _ => 'сообщение типа «$kind»',
            };
            final sender = rule.devicePattern.trim();
            steps.add(
              sender.isEmpty
                  ? 'Ожидает: $kindText.'
                  : 'Ожидает: $kindText от отправителя «$sender».',
            );
          case AutomationRuleType.charging:
            if (effectiveCharging == null) {
              warnings.add(
                'Нет данных о состоянии зарядки — срабатывание сейчас не оценить',
              );
              wouldTriggerNow = null;
            } else {
              final matches = effectiveCharging == rule.chargingConnected;
              wouldTriggerNow = matches;
              steps.add(
                effectiveCharging
                    ? 'Зарядка сейчас подключена.'
                    : 'Зарядка сейчас отключена.',
              );
              steps.add(
                matches
                    ? 'Состояние зарядки совпадает с условием правила.'
                    : 'Состояние зарядки не совпадает с условием правила.',
              );
            }
          case AutomationRuleType.geofence:
            final zone = rule.geofence;
            final label = zone?.displayLabel ?? '';
            if (resolvedGeofenceInside == null) {
              warnings.add(
                'Нет данных о геозоне «$label» — срабатывание сейчас не оценить',
              );
              wouldTriggerNow = null;
            } else {
              final matches = resolvedGeofenceInside == rule.geofenceInside;
              wouldTriggerNow = matches;
              steps.add(
                resolvedGeofenceInside
                    ? 'Сейчас устройство внутри зоны «$label».'
                    : 'Сейчас устройство вне зоны «$label».',
              );
              steps.add(
                matches
                    ? 'Положение в геозоне совпадает с условием правила.'
                    : 'Положение в геозоне не совпадает с условием правила.',
              );
            }
          case AutomationRuleType.timeReached:
            final weekday = now.weekday.clamp(1, 7);
            final minuteOfDay = now.hour * 60 + now.minute;
            if ((rule.daysMask & (1 << (weekday - 1))) == 0) {
              wouldTriggerNow = false;
              steps.add('Текущий день недели не выбран в расписании правила.');
            } else if (minuteOfDay < rule.atMinute) {
              wouldTriggerNow = false;
              steps.add(
                'Время ${formatMinuteOfDay(rule.atMinute)} ещё не наступило '
                '(сейчас ${formatMinuteOfDay(minuteOfDay)}).',
              );
            } else {
              wouldTriggerNow = true;
              steps.add(
                'Время ${formatMinuteOfDay(rule.atMinute)} уже достигнуто '
                'сегодня (сейчас ${formatMinuteOfDay(minuteOfDay)}).',
              );
            }
        }
      }
    }

    final condition = rule.conditionGroup;
    if (condition != null && errors.isEmpty) {
      final context = buildConditionContext();
      conditionSteps = condition.trace(context);
      for (final step in conditionSteps) {
        final statusText = step.satisfied == true
            ? 'выполнено'
            : step.satisfied == false
            ? 'не выполнено'
            : 'неизвестно';
        steps.add('Условие ${step.path}: ${step.label} — $statusText');
      }
      final conditionResult = condition.evaluate(context);
      if (conditionResult == false) {
        wouldTriggerNow = false;
        steps.add('Предусловие правила не выполнено — действие не сработает.');
      } else if (conditionResult == null) {
        warnings.add('Недостаточно данных для проверки предусловия правила');
        if (wouldTriggerNow == true) {
          wouldTriggerNow = null;
        }
      } else {
        steps.add('Предусловие правила выполнено.');
      }
    }

    final String summary;
    if (errors.isNotEmpty) {
      summary = 'Правило содержит ошибки — срабатывание невозможно, пока они не исправлены.';
    } else if (wouldTriggerNow == true) {
      summary = 'Условие выполнено сейчас — правило готово к срабатыванию.';
    } else if (wouldTriggerNow == false) {
      summary = 'Сейчас условие не выполнено — правило не сработает.';
    } else {
      summary =
          'Условия корректны; срабатывание зависит от события или контекста.';
    }
    return RuleDryRunResult(
      valid: errors.isEmpty,
      summary: summary,
      wouldTriggerNow: wouldTriggerNow,
      errors: List<String>.unmodifiable(errors),
      warnings: List<String>.unmodifiable(warnings),
      steps: List<String>.unmodifiable(steps),
      conditionSteps: conditionSteps,
    );
  }

  DateTime? _nextCronMatch(
    CronExpression cron,
    DateTime from,
    Duration horizon,
  ) {
    final start = DateTime(
      from.year,
      from.month,
      from.day,
      from.hour,
      from.minute,
    ).add(const Duration(minutes: 1));
    final limit = start.add(horizon);
    var candidate = start;
    while (!candidate.isAfter(limit)) {
      if (cron.matches(candidate)) {
        return candidate;
      }
      candidate = candidate.add(const Duration(minutes: 1));
    }
    return null;
  }

  String _formatDateTimeShort(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(value.day)}.${two(value.month)} '
        '${two(value.hour)}:${two(value.minute)}';
  }

  /// Событие входящего сообщения LAN-чата (исходящие игнорируются).
  Future<void> handleChatEvent(ChatMessageRow message) {
    return _runEnqueued(() => _evaluateChatEvent(message));
  }

  /// Проверка cron-правил на локальную дату [nowLocal].
  ///
  /// Каждое правило срабатывает не более одного раза в одну и ту же минуту;
  /// пропущенные минуты не догоняются. Невалидное cron-выражение молча
  /// пропускается (пользователь видит ошибку в редакторе при сохранении).
  Future<void> evaluateCron(DateTime nowLocal) {
    return _runEnqueued(() => _evaluateCronRules(nowLocal));
  }

  /// Проверка правил `timeReached`: срабатывание при достижении времени
  /// [nowLocal] не более одного раза в календарный день для правила.
  Future<void> evaluateTimeReached(DateTime nowLocal) {
    return _runEnqueued(() => _evaluateTimeReachedRules(nowLocal));
  }

  /// Явное событие изменения состояния зарядки.
  Future<void> handleChargingChanged(bool charging, {int? batteryLevel}) {
    return _runEnqueued(() async {
      _lastCharging = charging;
      await _evaluateChargingRules(charging, batteryLevel: batteryLevel);
    });
  }

  /// Явное событие геозоны (без координат — только ID/метка и факт входа).
  Future<void> handleGeofenceChanged({
    required String zoneId,
    required bool inside,
    String zoneLabel = '',
  }) async {
    final id = zoneId.trim();
    if (id.isEmpty) {
      return;
    }
    await _runEnqueued(() async {
      final rules = await _loadRulesSafe();
      for (final rule in rules) {
        if (!rule.enabled || rule.type != AutomationRuleType.geofence) {
          continue;
        }
        final zone = rule.geofence;
        if (zone == null || zone.zoneId.trim() != id) {
          continue;
        }
        _lastGeofence[rule.id] = (zoneId: id, inside: inside);
        if (inside != rule.geofenceInside) {
          continue;
        }
        final label = zoneLabel.trim().isEmpty
            ? zone.displayLabel
            : zoneLabel.trim();
        await _fireRule(
          rule,
          trigger: AutomationRuleType.geofence.name,
          event: _TriggerEvent(
            geofenceZoneId: id,
            geofenceLabel: label,
            geofenceInside: inside,
            nowLocal: _clock().toLocal(),
          ),
        );
      }
    });
  }

  /// Опрашивает [connectionIdsProvider]: первый снимок — базовый, новые ID
  /// (по сравнению с предыдущим снимком) дают событие подключения.
  Future<void> pollConnections() {
    final provider = connectionIdsProvider;
    if (provider == null) {
      return Future<void>.value();
    }
    return _runEnqueued(() => _pollConnectionsOnce(provider));
  }

  /// Опрашивает [ssidProvider]: первый непустой SSID запоминается без
  /// события; переход на другой непустой SSID даёт событие смены сети.
  /// `null`/пустой SSID игнорируется (не сбрасывает запомненный SSID).
  Future<void> pollNetwork() {
    final provider = ssidProvider;
    if (provider == null) {
      return Future<void>.value();
    }
    return _runEnqueued(() => _pollNetworkOnce(provider));
  }

  /// Опрашивает [networkStateProvider]: первый снимок — базовый; изменение
  /// типа сети/SSID/роуминга/доверенности даёт событие `networkChanged`.
  Future<void> pollNetworkState() {
    final provider = networkStateProvider;
    if (provider == null) {
      return Future<void>.value();
    }
    return _runEnqueued(() => _pollNetworkStateOnce(provider));
  }

  /// Опрашивает [powerInfoProvider]: первый снимок — базовый; переход
  /// «зарядка подключена/отключена» даёт событие `charging`.
  Future<void> pollCharging() {
    final provider = powerInfoProvider;
    if (provider == null) {
      return Future<void>.value();
    }
    return _runEnqueued(() => _pollChargingOnce(provider));
  }

  /// Опрашивает [geofenceProvider] для правил геозон: первый снимок по
  /// правилу — базовый; вход/выход даёт событие `geofence` без координат.
  Future<void> pollGeofence() {
    final provider = geofenceProvider;
    if (provider == null) {
      return Future<void>.value();
    }
    return _runEnqueued(() => _pollGeofenceOnce(provider));
  }

  // ---------------------------------------------------------------------------
  // Обработка триггеров
  // ---------------------------------------------------------------------------

  Future<List<AutomationRule>> _loadRulesSafe() async {
    try {
      return await _engine.loadRules();
    } catch (_) {
      return const <AutomationRule>[];
    }
  }

  Future<void> _pollConnectionsOnce(
    Future<Set<String>> Function() provider,
  ) async {
    Set<String> rawIds;
    try {
      rawIds = await provider();
    } catch (_) {
      return;
    }
    final current = rawIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final previous = _connectedIds;
    if (previous == null) {
      _connectedIds = Set<String>.of(current);
      return;
    }
    final added = current.difference(previous).toList()..sort();
    _connectedIds = Set<String>.of(current);
    for (final id in added) {
      await _evaluateDeviceConnectedRules(
        peerId: id,
        peerName: '',
        platform: '',
      );
    }
  }

  Future<void> _pollNetworkOnce(Future<String?> Function() provider) async {
    String? raw;
    try {
      raw = await provider();
    } catch (_) {
      return;
    }
    final ssid = (raw ?? '').trim();
    if (ssid.isEmpty) {
      return;
    }
    if (_lastSsid == null) {
      _lastSsid = ssid;
      return;
    }
    if (_lastSsid == ssid) {
      return;
    }
    _lastSsid = ssid;
    await _evaluateNetworkChangedRules(
      ssid,
      networkState: await _readNetworkState(),
    );
  }

  Future<void> _processExplicitNetworkChanged(String? rawSsid) async {
    final ssid = (rawSsid ?? '').trim();
    if (ssid.isEmpty || _lastSsid == ssid) {
      return;
    }
    _lastSsid = ssid;
    final state = await _readNetworkState();
    if (state != null) {
      _lastNetworkSignature = state.signature;
    }
    await _evaluateNetworkChangedRules(ssid, networkState: state);
  }

  Future<NetworkState?> _readNetworkState() async {
    final provider = networkStateProvider;
    if (provider == null) {
      return null;
    }
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }

  Future<({int? batteryLevel, bool? charging})> _readPower() async {
    final provider = powerInfoProvider;
    if (provider == null) {
      return (batteryLevel: null, charging: null);
    }
    int? level;
    bool? charging;
    try {
      level = await provider.batteryLevel();
    } catch (_) {
      level = null;
    }
    try {
      charging = await provider.isCharging();
    } catch (_) {
      charging = null;
    }
    return (batteryLevel: level, charging: charging);
  }

  Future<void> _pollChargingOnce(PowerInfoProvider provider) async {
    int? level;
    try {
      level = await provider.batteryLevel();
    } catch (_) {
      level = null;
    }
    final bool charging;
    try {
      charging = await provider.isCharging();
    } catch (_) {
      return;
    }
    final previous = _lastCharging;
    _lastCharging = charging;
    if (previous == null || previous == charging) {
      return;
    }
    await _evaluateChargingRules(charging, batteryLevel: level);
  }

  Future<void> _pollGeofenceOnce(GeofenceProvider provider) async {
    final rules = await _loadRulesSafe();
    final cache = <String, bool?>{};
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.geofence) {
        continue;
      }
      final zone = rule.geofence;
      if (zone == null) {
        continue;
      }
      final zoneId = zone.zoneId.trim();
      if (zoneId.isEmpty) {
        continue;
      }
      if (!cache.containsKey(zoneId)) {
        try {
          cache[zoneId] = await provider.isInsideZone(zoneId);
        } catch (_) {
          cache[zoneId] = null;
        }
      }
      final inside = cache[zoneId];
      if (inside == null) {
        continue;
      }
      final previous = _lastGeofence[rule.id];
      _lastGeofence[rule.id] = (zoneId: zoneId, inside: inside);
      if (previous == null || previous.zoneId != zoneId) {
        continue;
      }
      if (previous.inside == inside) {
        continue;
      }
      if (inside != rule.geofenceInside) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.geofence.name,
        event: _TriggerEvent(
          geofenceZoneId: zoneId,
          geofenceLabel: zone.displayLabel,
          geofenceInside: inside,
          nowLocal: _clock().toLocal(),
        ),
      );
    }
  }

  Future<void> _pollNetworkStateOnce(NetworkStateProvider provider) async {
    NetworkState? state;
    try {
      state = await provider();
    } catch (_) {
      return;
    }
    if (state == null) {
      return;
    }
    final signature = state.signature;
    final previous = _lastNetworkSignature;
    _lastNetworkSignature = signature;
    if (previous == null) {
      final ssid = state.ssid.trim();
      if (ssid.isNotEmpty) {
        _lastSsid = ssid;
      }
      return;
    }
    if (previous == signature) {
      return;
    }
    final ssid = state.ssid.trim();
    if (ssid.isNotEmpty) {
      _lastSsid = ssid;
    }
    await _evaluateNetworkChangedRules(ssid, networkState: state);
  }

  bool _matchesDeviceCondition(
    AutomationRule rule, {
    required String peerId,
    required String peerName,
    required String platform,
  }) {
    final pattern = rule.devicePattern.trim();
    if (pattern.isNotEmpty) {
      final nameMatch = peerName.isNotEmpty && ruleGlobMatch(pattern, peerName);
      final idMatch = peerId.isNotEmpty && ruleGlobMatch(pattern, peerId);
      if (!nameMatch && !idMatch) {
        return false;
      }
    }
    final requiredPlatform = rule.platform.trim();
    if (requiredPlatform.isNotEmpty) {
      if (platform.trim().toLowerCase() != requiredPlatform.toLowerCase()) {
        return false;
      }
    }
    return true;
  }

  bool _matchesChatKind(AutomationRule rule, ChatMessageRow message) {
    final want = rule.chatEventKind.trim().toLowerCase();
    if (want.isEmpty) {
      return true;
    }
    final kind = message.kind.trim().toLowerCase();
    switch (want) {
      case 'text':
        return kind == 'text' || kind.isEmpty;
      case 'attachment':
        return message.attachmentName.trim().isNotEmpty ||
            kind == 'file' ||
            kind == 'attachment';
      case 'voice':
        return kind == 'voice';
      case 'group':
        return message.groupId.trim().isNotEmpty;
      default:
        return false;
    }
  }

  Future<void> _evaluateDeviceConnectedRules({
    required String peerId,
    required String peerName,
    required String platform,
  }) async {
    final rules = await _loadRulesSafe();
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.deviceConnected) {
        continue;
      }
      if (!_matchesDeviceCondition(
        rule,
        peerId: peerId,
        peerName: peerName,
        platform: platform,
      )) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.deviceConnected.name,
        event: _TriggerEvent(
          peerId: peerId,
          peerName: peerName,
          platform: platform,
        ),
      );
    }
  }

  bool _matchesNetworkChangedRule(
    AutomationRule rule,
    String ssid,
    NetworkState? network,
  ) {
    final pattern = rule.ssidPattern.trim();
    if (pattern.isNotEmpty) {
      if (ssid.isEmpty || !ruleGlobMatch(pattern, ssid)) {
        return false;
      }
    }
    final wantedType = rule.networkType.trim().toLowerCase();
    if (wantedType.isNotEmpty && wantedType != 'any') {
      if (network == null || !network.matchesType(wantedType)) {
        return false;
      }
    }
    if (rule.requireTrusted) {
      if (network == null || !network.trusted) {
        return false;
      }
    }
    return true;
  }

  Future<void> _evaluateNetworkChangedRules(
    String ssid, {
    NetworkState? networkState,
  }) async {
    final rules = await _loadRulesSafe();
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.networkChanged) {
        continue;
      }
      if (!_matchesNetworkChangedRule(rule, ssid, networkState)) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.networkChanged.name,
        event: _TriggerEvent(ssid: ssid, network: networkState),
      );
    }
  }

  Future<void> _evaluateChargingRules(
    bool charging, {
    int? batteryLevel,
  }) async {
    final rules = await _loadRulesSafe();
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.charging) {
        continue;
      }
      if (rule.chargingConnected != charging) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.charging.name,
        event: _TriggerEvent(
          charging: charging,
          batteryLevel: batteryLevel,
          nowLocal: _clock().toLocal(),
        ),
      );
    }
  }

  Future<void> _evaluateSyncCompletedRules() async {
    final rules = await _loadRulesSafe();
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.syncCompleted) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.syncCompleted.name,
        event: _TriggerEvent(nowLocal: _clock().toLocal()),
      );
    }
  }

  Future<void> _evaluateCronRules(DateTime nowLocal) async {
    final rules = await _loadRulesSafe();
    final minuteKey =
        '${nowLocal.year}-${nowLocal.month}-${nowLocal.day}-'
        '${nowLocal.hour}-${nowLocal.minute}';
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.cron) {
        continue;
      }
      final CronExpression cron;
      try {
        cron = CronExpression.parse(rule.cronExpression);
      } on FormatException {
        // Невалидное выражение пропускаем без спама в истории.
        continue;
      }
      if (!cron.matches(nowLocal)) {
        continue;
      }
      if (_lastCronMinute[rule.id] == minuteKey) {
        continue;
      }
      _lastCronMinute[rule.id] = minuteKey;
      await _fireRule(
        rule,
        trigger: AutomationRuleType.cron.name,
        event: _TriggerEvent(nowLocal: nowLocal),
      );
    }
  }

  Future<void> _evaluateTimeReachedRules(DateTime nowLocal) async {
    final rules = await _loadRulesSafe();
    final dayKey = '${nowLocal.year}-${nowLocal.month}-${nowLocal.day}';
    final minuteOfDay = nowLocal.hour * 60 + nowLocal.minute;
    final weekday = nowLocal.weekday.clamp(1, 7);
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.timeReached) {
        continue;
      }
      final at = rule.atMinute;
      if (at < 0 || at > 1439) {
        continue;
      }
      if ((rule.daysMask & (1 << (weekday - 1))) == 0) {
        continue;
      }
      if (minuteOfDay < at) {
        continue;
      }
      if (_lastTimeReachedDay[rule.id] == dayKey) {
        continue;
      }
      final fired = await _fireRule(
        rule,
        trigger: AutomationRuleType.timeReached.name,
        event: _TriggerEvent(nowLocal: nowLocal),
      );
      if (fired) {
        _lastTimeReachedDay[rule.id] = dayKey;
      }
    }
  }

  Set<String> _chatKindsFor(ChatMessageRow message) {
    final kinds = <String>{};
    final kind = message.kind.trim().toLowerCase();
    final hasAttachment =
        message.attachmentName.trim().isNotEmpty ||
        kind == 'file' ||
        kind == 'attachment';
    if (hasAttachment) {
      kinds.add('attachment');
    }
    if (kind == 'voice') {
      kinds.add('voice');
    }
    if (message.groupId.trim().isNotEmpty) {
      kinds.add('group');
    }
    if (kind == 'text' || kind.isEmpty) {
      kinds.add('text');
    }
    return kinds;
  }

  Future<void> _evaluateChatEvent(ChatMessageRow message) async {
    if (message.outgoing) {
      return;
    }
    final rules = await _loadRulesSafe();
    final kind = message.kind.trim().toLowerCase();
    final event = _TriggerEvent(
      peerId: message.peerId.trim(),
      peerName: message.senderName.trim(),
      isChat: true,
      chatBody: message.body,
      chatKind: kind,
      groupId: message.groupId.trim(),
      chatKinds: _chatKindsFor(message),
    );
    for (final rule in rules) {
      if (!rule.enabled || rule.type != AutomationRuleType.chatEvent) {
        continue;
      }
      if (!_matchesChatKind(rule, message)) {
        continue;
      }
      // Для чата платформа отправителя неизвестна: если правило явно требует
      // платформу, оно не сможет совпасть (UI для chatEvent платформу не задаёт).
      if (!_matchesDeviceCondition(
        rule,
        peerId: event.peerId,
        peerName: event.peerName,
        platform: '',
      )) {
        continue;
      }
      await _fireRule(
        rule,
        trigger: AutomationRuleType.chatEvent.name,
        event: event,
      );
    }
  }

  Future<RuleEvaluationContext> _buildRuleContext(
    AutomationRule rule,
    _TriggerEvent event,
  ) async {
    final nowLocal = event.nowLocal ?? _clock().toLocal();
    final power = await _readPower();
    final charging = event.charging ?? power.charging;
    final batteryLevel = event.batteryLevel ?? power.batteryLevel;
    NetworkState? network = event.network;
    if (network == null && networkStateProvider != null) {
      network = await _readNetworkState();
    }
    String? ssid;
    final eventSsid = event.ssid.trim();
    if (eventSsid.isNotEmpty) {
      ssid = eventSsid;
    } else if (network != null) {
      ssid = network.ssid;
    } else {
      final lastSsid = _lastSsid?.trim();
      if (lastSsid != null && lastSsid.isNotEmpty) {
        ssid = lastSsid;
      }
    }
    Set<String>? connectedPeerIds;
    final provider = connectionIdsProvider;
    if (provider != null) {
      try {
        connectedPeerIds = await provider();
      } catch (_) {
        connectedPeerIds = null;
      }
    } else if (_connectedIds != null) {
      connectedPeerIds = Set<String>.of(_connectedIds!);
    }
    final peerId = event.peerId.trim();
    bool? deviceOnline;
    if (peerId.isNotEmpty) {
      deviceOnline = true;
    }
    String? geofenceZoneId;
    bool? geofenceInside;
    if (event.geofenceZoneId.trim().isNotEmpty) {
      geofenceZoneId = event.geofenceZoneId.trim();
      geofenceInside = event.geofenceInside;
    } else {
      String? targetZone;
      final ruleZone = rule.geofence?.zoneId.trim() ?? '';
      if (ruleZone.isNotEmpty) {
        targetZone = ruleZone;
      } else {
        final zones = rule.conditionGroup?.referencedGeofenceZones();
        if (zones != null && zones.isNotEmpty) {
          targetZone = zones.first;
        }
      }
      if (targetZone != null) {
        geofenceZoneId = targetZone;
        final geoProvider = geofenceProvider;
        if (geoProvider != null) {
          try {
            geofenceInside = await geoProvider.isInsideZone(targetZone);
          } catch (_) {
            geofenceInside = null;
          }
        }
      }
    }
    return RuleEvaluationContext(
      nowLocal: nowLocal,
      batteryLevel: batteryLevel,
      charging: charging,
      network: network,
      ssid: ssid,
      trustedNetwork: network?.trusted,
      deviceOnline: deviceOnline,
      peerId: peerId.isEmpty ? null : peerId,
      connectedPeerIds: connectedPeerIds,
      chatKinds: event.chatKinds,
      geofenceZoneId: geofenceZoneId,
      geofenceInside: geofenceInside,
    );
  }

  void _onEngineSnapshot(SyncEngineSnapshot snapshot) {
    if (snapshot.isBusy) {
      _engineWasBusy = true;
      return;
    }
    if (_engineWasBusy) {
      _engineWasBusy = false;
      unawaited(handleSyncCompleted());
    }
  }

  // ---------------------------------------------------------------------------
  // Выполнение действий
  // ---------------------------------------------------------------------------

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  Future<bool> _fireRule(
    AutomationRule rule, {
    required String trigger,
    _TriggerEvent event = const _TriggerEvent(),
  }) async {
    if (!rule.enabled) {
      return false;
    }
    // Старые действия (pause/allow/skip) в событийных триггерах не выполняются.
    if (rule.action == AutomationRuleAction.pause ||
        rule.action == AutomationRuleAction.allow ||
        rule.action == AutomationRuleAction.skip) {
      return false;
    }
    final nowMs = _nowMs();
    final cooldown = rule.cooldownSeconds;
    if (cooldown > 0) {
      final last = _lastFiredAtMs[rule.id];
      if (last != null && nowMs - last < cooldown * 1000) {
        // Пропуск по cooldown не пишется в историю (чтобы не спамить).
        return false;
      }
    }
    final condition = rule.conditionGroup;
    if (condition != null) {
      final context = await _buildRuleContext(rule, event);
      final passed = condition.evaluate(context);
      if (passed != true) {
        // Предусловие не выполнено или недостаточно данных — fail-closed.
        return false;
      }
    }
    _lastFiredAtMs[rule.id] = nowMs;
    try {
      await _runAction(rule, trigger, event);
      return true;
    } catch (_) {
      // Не пишем сырой текст исключения в историю: он может содержать URL
      // с query-секретами, пути или иные чувствительные данные.
      final message = rule.action == AutomationRuleAction.webhook
          ? 'Ошибка выполнения HTTP-запроса'
          : 'Ошибка выполнения действия';
      await _recordHistory(rule, trigger, 'error', message);
      return true;
    }
  }

  Future<void> _runAction(
    AutomationRule rule,
    String trigger,
    _TriggerEvent event,
  ) async {
    switch (rule.action) {
      case AutomationRuleAction.notify:
        await _actionNotify(rule, trigger, event);
      case AutomationRuleAction.findDevice:
        await _actionFindDevice(rule, trigger, event);
      case AutomationRuleAction.syncNow:
        await _actionSyncNow(rule, trigger);
      case AutomationRuleAction.sendChat:
        await _actionSendChat(rule, trigger, event);
      case AutomationRuleAction.sendClipboard:
        await _actionSendClipboard(rule, trigger);
      case AutomationRuleAction.cleanup:
        await _actionCleanup(rule, trigger);
      case AutomationRuleAction.runScript:
        await _actionRunScript(rule, trigger);
      case AutomationRuleAction.webhook:
        await _actionWebhook(rule, trigger);
      case AutomationRuleAction.pause:
      case AutomationRuleAction.allow:
      case AutomationRuleAction.skip:
        return;
    }
  }

  Future<void> _actionNotify(
    AutomationRule rule,
    String trigger,
    _TriggerEvent event,
  ) async {
    final callback = notify;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'skipped',
        'Уведомления недоступны: обработчик не настроен',
      );
      return;
    }
    final custom = rule.message.trim();
    final body = custom.isNotEmpty
        ? custom
        : _defaultNotificationBody(rule, event);
    final shown = await callback(
      title: rule.name,
      body: body,
      id: _notificationId(rule.id),
    );
    if (shown) {
      await _recordHistory(rule, trigger, 'ok', body);
    } else {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Не удалось показать уведомление',
      );
    }
  }

  String _defaultNotificationBody(AutomationRule rule, _TriggerEvent event) {
    switch (rule.type) {
      case AutomationRuleType.deviceConnected:
        final name = event.peerName.trim().isNotEmpty
            ? event.peerName.trim()
            : event.peerId.trim();
        return name.isEmpty
            ? 'Подключено новое устройство'
            : 'Подключено устройство: $name';
      case AutomationRuleType.networkChanged:
        return event.ssid.trim().isEmpty
            ? 'Сеть изменилась'
            : 'Сеть изменена: ${event.ssid.trim()}';
      case AutomationRuleType.syncCompleted:
        return 'Синхронизация завершена';
      case AutomationRuleType.cron:
        return 'Сработало расписание ${rule.cronExpression.trim()}';
      case AutomationRuleType.chatEvent:
        final sender = event.peerName.trim();
        return sender.isEmpty
            ? 'Новое сообщение в LAN-чате'
            : 'Новое сообщение от $sender';
      case AutomationRuleType.charging:
        return (event.charging ?? rule.chargingConnected)
            ? 'Зарядка подключена'
            : 'Зарядка отключена';
      case AutomationRuleType.geofence:
        final label = event.geofenceLabel.trim().isNotEmpty
            ? event.geofenceLabel.trim()
            : (rule.geofence?.displayLabel ?? '');
        final inside = event.geofenceInside ?? rule.geofenceInside;
        if (label.isEmpty) {
          return inside ? 'Вход в геозону' : 'Выход из геозоны';
        }
        return inside ? 'Вход в зону «$label»' : 'Выход из зоны «$label»';
      case AutomationRuleType.timeReached:
        final minute = event.nowLocal != null
            ? event.nowLocal!.hour * 60 + event.nowLocal!.minute
            : rule.atMinute;
        return minute >= 0
            ? 'Наступило время ${formatMinuteOfDay(minute)}'
            : 'Сработало правило времени';
      default:
        return 'Правило «${rule.name}» сработало';
    }
  }

  int _notificationId(String ruleId) {
    var hash = 0;
    for (final code in ruleId.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    return 48721 + (hash % 10000);
  }

  Future<void> _actionFindDevice(
    AutomationRule rule,
    String trigger,
    _TriggerEvent event,
  ) async {
    final callback = findDevice;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Поиск устройства недоступен: обработчик не настроен',
      );
      return;
    }
    final peerId = event.peerId.trim().isEmpty ? null : event.peerId.trim();
    final peerName = event.peerName.trim().isEmpty
        ? null
        : event.peerName.trim();
    final pattern = rule.devicePattern.trim().isEmpty
        ? null
        : rule.devicePattern.trim();
    final found = await callback(
      peerId: peerId,
      peerName: peerName,
      devicePattern: pattern,
    );
    if (found) {
      final target = peerName ?? peerId ?? pattern;
      await _recordHistory(
        rule,
        trigger,
        'ok',
        target == null ? 'Устройство найдено' : 'Устройство найдено: $target',
      );
    } else {
      await _recordHistory(rule, trigger, 'error', 'Устройство не найдено');
    }
  }

  Future<void> _actionSyncNow(AutomationRule rule, String trigger) async {
    final callback = syncNow;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Запуск синхронизации недоступен: обработчик не настроен',
      );
      return;
    }
    await callback();
    await _recordHistory(rule, trigger, 'ok', 'Синхронизация запущена');
  }

  Future<void> _actionSendChat(
    AutomationRule rule,
    String trigger,
    _TriggerEvent event,
  ) async {
    final callback = sendChat;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Отправка в чат недоступна: обработчик не настроен',
      );
      return;
    }
    var text = rule.message.trim();
    if (text.isEmpty && event.isChat) {
      text = event.chatBody.trim();
    }
    if (text.isEmpty) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Текст сообщения для чата не задан',
      );
      return;
    }
    final peerId = event.peerId.trim().isEmpty ? null : event.peerId.trim();
    final rulePattern = rule.devicePattern.trim();
    final pattern = rulePattern.isNotEmpty
        ? rulePattern
        : (event.peerName.trim().isNotEmpty ? event.peerName.trim() : null);
    await callback(text, peerId: peerId, devicePattern: pattern);
    await _recordHistory(
      rule,
      trigger,
      'ok',
      'Сообщение отправлено в чат: $text',
    );
  }

  Future<void> _actionSendClipboard(AutomationRule rule, String trigger) async {
    final callback = sendClipboard;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Отправка в буфер обмена недоступна: обработчик не настроен',
      );
      return;
    }
    final text = rule.message.trim();
    if (text.isEmpty) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Текст для буфера обмена не задан',
      );
      return;
    }
    await callback(text);
    await _recordHistory(
      rule,
      trigger,
      'ok',
      'Текст отправлен в буфер обмена: $text',
    );
  }

  Future<void> _actionCleanup(AutomationRule rule, String trigger) async {
    final callback = cleanup;
    if (callback == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Очистка недоступна: обработчик не настроен',
      );
      return;
    }
    final result = await callback();
    final detail = (result ?? '').trim();
    await _recordHistory(
      rule,
      trigger,
      'ok',
      detail.isEmpty ? 'Очистка выполнена' : detail,
    );
  }

  Future<void> _actionRunScript(AutomationRule rule, String trigger) async {
    final path = rule.scriptPath.trim();
    if (path.isEmpty) {
      await _recordHistory(rule, trigger, 'error', 'Путь к скрипту не задан');
      return;
    }
    if (!_isWindowsProvider()) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Скрипт доступен только на Windows',
      );
      return;
    }
    final approved = await _engine.isScriptApproved(path);
    if (!approved) {
      await _recordHistory(rule, trigger, 'error', 'Скрипт не разрешён: $path');
      return;
    }
    final args = parseScriptArgs(rule.scriptArgs);
    final scriptName = p.basename(path);
    final customRunner = scriptRunner;
    RuleScriptResult result;
    if (customRunner != null) {
      result = await customRunner(
        RuleScriptInvocation(
          ruleId: rule.id,
          scriptPath: path,
          args: List<String>.unmodifiable(args),
        ),
      );
    } else {
      result = await _runScriptProcess(path, args);
    }
    final code = result.exitCode;
    if (result.ok) {
      await _recordHistory(
        rule,
        trigger,
        'ok',
        'Скрипт $scriptName выполнен${code == null ? '' : ' (код $code)'}',
      );
    } else {
      final errorText = (result.error ?? '').trim();
      final suffix = errorText.isEmpty ? '' : ': $errorText';
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Скрипт $scriptName завершился с ошибкой'
            '${code == null ? '' : ' (код $code)'}$suffix',
      );
    }
  }

  bool _allowWebhookAttempt(int nowMs) {
    const minuteMs = 60000;
    const hourMs = 3600000;
    _webhookAttemptsMs.removeWhere((at) => nowMs - at >= hourMs);
    final minuteCount = _webhookAttemptsMs
        .where((at) => nowMs - at < minuteMs)
        .length;
    if (webhookMaxPerMinute > 0 && minuteCount >= webhookMaxPerMinute) {
      return false;
    }
    if (webhookMaxPerHour > 0 &&
        _webhookAttemptsMs.length >= webhookMaxPerHour) {
      return false;
    }
    _webhookAttemptsMs.add(nowMs);
    return true;
  }

  Future<void> _actionWebhook(AutomationRule rule, String trigger) async {
    final client = webhookClient;
    if (client == null) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'HTTP-действие не настроено',
      );
      return;
    }
    if (!_allowWebhookAttempt(_nowMs())) {
      await _recordHistory(
        rule,
        trigger,
        'error',
        'Превышен лимит частоты webhook',
      );
      return;
    }
    RuleWebhookResult result;
    try {
      result = await client.send(
        rule: rule,
        trigger: trigger,
        at: _clock(),
        // Содержимое чата/пути/секреты в webhook не передаём: тело берётся
        // из сообщения правила или стандартного текста для события.
      );
    } catch (_) {
      await _recordHistory(rule, trigger, 'error', 'Ошибка HTTP-запроса');
      return;
    }
    if (result.ok) {
      await _recordHistory(rule, trigger, 'ok', result.historyMessage);
    } else {
      await _recordHistory(rule, trigger, 'error', result.historyMessage);
    }
  }

  Future<RuleScriptResult> _runScriptProcess(
    String scriptPath,
    List<String> args,
  ) async {
    final file = File(scriptPath);
    if (!file.existsSync()) {
      return const RuleScriptResult(ok: false, error: 'Файл скрипта не найден');
    }
    final extension = p.extension(scriptPath).toLowerCase();
    final String executable;
    final List<String> processArgs;
    if (extension == '.ps1') {
      executable = 'powershell.exe';
      processArgs = <String>[
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
        ...args,
      ];
    } else if (extension == '.exe' ||
        extension == '.bat' ||
        extension == '.cmd') {
      executable = scriptPath;
      processArgs = <String>[...args];
    } else {
      return RuleScriptResult(
        ok: false,
        error:
            'Неподдерживаемый тип скрипта: '
            '${extension.isEmpty ? 'без расширения' : extension}',
      );
    }
    try {
      final result = await Process.run(
        executable,
        processArgs,
        runInShell: false,
        workingDirectory: p.dirname(scriptPath),
      ).timeout(const Duration(seconds: 60));
      final stdoutText = _truncateText(
        (result.stdout?.toString() ?? '').trim(),
        500,
      );
      final stderrText = _truncateText(
        (result.stderr?.toString() ?? '').trim(),
        500,
      );
      final exitCode = result.exitCode;
      if (exitCode == 0) {
        return RuleScriptResult(
          ok: true,
          exitCode: exitCode,
          output: stdoutText,
          error: stderrText.isEmpty ? null : stderrText,
        );
      }
      return RuleScriptResult(
        ok: false,
        exitCode: exitCode,
        output: stdoutText,
        error: stderrText.isEmpty ? 'Код выхода $exitCode' : stderrText,
      );
    } on TimeoutException {
      return const RuleScriptResult(
        ok: false,
        error: 'Превышено время выполнения скрипта (60 с)',
      );
    } on ProcessException catch (error) {
      return RuleScriptResult(
        ok: false,
        error: _truncateText(
          'Не удалось запустить скрипт: ${error.message}',
          500,
        ),
      );
    } catch (error) {
      return RuleScriptResult(
        ok: false,
        error: _truncateText('Ошибка запуска скрипта: $error', 500),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // История срабатываний
  // ---------------------------------------------------------------------------

  /// Загружает историю срабатываний (новые записи первыми, максимум 100).
  Future<List<RuleHistoryEntry>> loadHistory() => _engine.loadHistory();

  /// Очищает историю срабатываний.
  Future<void> clearHistory() => _engine.clearHistory();

  Future<void> _recordHistory(
    AutomationRule rule,
    String trigger,
    String status,
    String message,
  ) async {
    final nowUtc = _clock().toUtc();
    final normalized = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    final entry = RuleHistoryEntry(
      id: '${rule.id}-${nowUtc.microsecondsSinceEpoch}-${_historySequence++}',
      ruleId: rule.id,
      ruleName: rule.name,
      trigger: trigger,
      action: rule.action.name,
      status: status,
      message: _truncateText(normalized, RulesEngine.maxHistoryMessageLength),
      at: nowUtc.millisecondsSinceEpoch,
    );
    await _engine.recordHistory(entry);
  }
}
