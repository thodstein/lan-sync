/// Маршрутизатор адресных передач «кому × что × по какой сети».
///
/// Поддерживает матрицу получателей (одного или нескольких), выбор маршрута
/// LAN/облако/офлайн по сетевой политике устройства и запроса, резервный
/// переход LAN→cloud, офлайн-очередь в KV (без секретов, с лимитом записей),
/// независимые очереди и ограничители скорости на каждого получателя,
/// паузу/возобновление/отмену/повтор, а также фактический маршрут и причину
/// выбора в отчёте. Сетевые отправки инъектируются колбэками.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../../core/database/app_database.dart';
import 'device_registry_service.dart';

/// Тип передаваемого содержимого.
enum TransferPayloadType {
  files,
  folders,
  clipboard,
  text,
  link,
  chat,
  photoBackup,
  contact,
  vaultItem,
}

/// Предпочтительная сеть/политика маршрутизации передачи.
enum NetworkPreference { auto, lanOnly, cloudOnly, wifiOnly, mobileAllowed }

/// Фактический маршрут передачи.
enum TransferRoute { lan, cloud, offline }

/// Статус задания маршрутизатора.
enum TransferJobStatus { queued, running, paused, completed, failed, cancelled }

/// Тип текущей сети устройства.
enum TransferNetworkType { wifi, mobile, roaming, offline, unknown }

/// Информация о текущей сети для выбора маршрута.
class TransferNetworkInfo {
  const TransferNetworkInfo(this.type);

  final TransferNetworkType type;

  bool get isOnline => type != TransferNetworkType.offline;
  bool get isRoaming => type == TransferNetworkType.roaming;
  bool get isMobileLike =>
      type == TransferNetworkType.mobile || type == TransferNetworkType.roaming;
  bool get isWifi => type == TransferNetworkType.wifi;
}

/// Описание передаваемого содержимого (без секретов в открытом виде для логов).
class RoutedTransferPayload {
  const RoutedTransferPayload({
    required this.type,
    this.data = const <String, dynamic>{},
  });

  final TransferPayloadType type;
  final Map<String, dynamic> data;

  /// Заявленный размер в байтах (если есть в данных).
  int? get declaredSizeBytes {
    for (final key in const <String>[
      'size',
      'sizeBytes',
      'totalBytes',
      'bytes',
    ]) {
      final raw = data[key];
      if (raw is num && raw >= 0) {
        return raw.toInt();
      }
      if (raw is String) {
        final parsed = int.tryParse(raw.trim());
        if (parsed != null && parsed >= 0) {
          return parsed;
        }
      }
    }
    return null;
  }

  /// JSON-представление; при [redactSecrets] секретные поля скрываются.
  Map<String, dynamic> toJson({bool redactSecrets = false}) {
    final encodedData = redactSecrets
        ? sanitizeTransferPayloadData(data)
        : Map<String, dynamic>.from(data);
    return <String, dynamic>{'type': type.name, 'data': encodedData};
  }

  static RoutedTransferPayload? fromJson(Map<String, dynamic> json) {
    final typeName = '${json['type'] ?? ''}';
    TransferPayloadType? type;
    for (final candidate in TransferPayloadType.values) {
      if (candidate.name == typeName) {
        type = candidate;
        break;
      }
    }
    if (type == null) {
      return null;
    }
    final rawData = json['data'];
    final data = rawData is Map
        ? Map<String, dynamic>.from(rawData)
        : <String, dynamic>{};
    return RoutedTransferPayload(type: type, data: data);
  }
}

final RegExp _secretKeyPattern = RegExp(
  r'(password|passcode|passwd|secret|token|private[_-]?key|recovery|mnemonic|authorization|cookie|api[_-]?key|session)',
  caseSensitive: false,
);

/// Рекурсивно заменяет значения секретных ключей на `[скрыто]`.
Map<String, dynamic> sanitizeTransferPayloadData(Map<String, dynamic> data) {
  Object? sanitize(dynamic value, int depth) {
    if (depth > 8) {
      return '[обрезано]';
    }
    if (value is Map) {
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = '${entry.key}';
        if (_secretKeyPattern.hasMatch(key)) {
          result[key] = '[скрыто]';
        } else {
          result[key] = sanitize(entry.value, depth + 1);
        }
      }
      return result;
    }
    if (value is List) {
      return value.map((item) => sanitize(item, depth + 1)).toList();
    }
    return value;
  }

  return Map<String, dynamic>.from(sanitize(data, 0) as Map);
}

/// Прогресс отправки одного задания.
class TransferProgress {
  const TransferProgress({required this.bytesSent, required this.totalBytes});

  final int bytesSent;
  final int totalBytes;

  double get fraction {
    if (totalBytes <= 0) {
      return 0;
    }
    return (bytesSent / totalBytes).clamp(0.0, 1.0).toDouble();
  }
}

/// Результат инъектированной отправки по маршруту.
class TransferSendResult {
  const TransferSendResult({
    this.bytesSent = 0,
    this.totalBytes = 0,
    this.messageId,
  });

  final int bytesSent;
  final int totalBytes;
  final String? messageId;
}

/// Колбэк отправки по LAN/облаку.
typedef TransferSendCallback = Future<TransferSendResult> Function(
  String peerId,
  RoutedTransferPayload payload,
  TransferProgressCallback onProgress,
);

/// Колбэк прогресса; возвращает Future, чтобы маршрутизатор мог применить
/// ограничитель скорости и паузу до продолжения отправки.
typedef TransferProgressCallback = Future<void> Function(
  TransferProgress progress,
);

/// Проверка доступности LAN/облака для получателя.
typedef TransferAvailabilityCallback = Future<bool> Function(String peerId);

/// Провайдер текущей сети.
typedef TransferNetworkInfoProvider = Future<TransferNetworkInfo> Function();

/// Провайдер согласия/настройки (мобильные данные, роуминг, kill switch).
typedef TransferConsentProvider = Future<bool> Function();

/// Запрос на адресную передачу.
class RoutedTransferRequest {
  const RoutedTransferRequest({
    this.id,
    required this.recipients,
    required this.payload,
    this.networkPreference,
    this.speedLimitBytesPerSecond,
    this.speedLimitByPeer = const <String, int>{},
    this.maxAttempts = 3,
  });

  final String? id;
  final List<String> recipients;
  final RoutedTransferPayload payload;

  /// Переопределение политики устройства; `null` — политика из реестра.
  final NetworkPreference? networkPreference;

  /// Общий лимит скорости (байт/с) для получателей без индивидуального лимита.
  final int? speedLimitBytesPerSecond;

  /// Индивидуальные лимиты скорости по deviceId (байт/с).
  final Map<String, int> speedLimitByPeer;

  /// Максимум попыток отправки на одном маршруте.
  final int maxAttempts;
}

/// Решение о маршруте с причиной выбора.
class RouteDecision {
  const RouteDecision({
    required this.route,
    required this.reason,
    required this.preference,
    this.networkType,
    this.retryable = true,
  });

  final TransferRoute route;
  final String reason;
  final NetworkPreference preference;
  final TransferNetworkType? networkType;
  final bool retryable;

  bool get isDeliverable => route != TransferRoute.offline;

  RouteDecision copyWith({
    TransferRoute? route,
    String? reason,
    NetworkPreference? preference,
    TransferNetworkType? networkType,
    bool? retryable,
  }) {
    return RouteDecision(
      route: route ?? this.route,
      reason: reason ?? this.reason,
      preference: preference ?? this.preference,
      networkType: networkType ?? this.networkType,
      retryable: retryable ?? this.retryable,
    );
  }
}

/// Задание маршрутизатора для одного получателя.
class RoutedTransferJob {
  const RoutedTransferJob({
    required this.id,
    required this.requestId,
    required this.peerId,
    required this.payload,
    required this.preferenceOverride,
    required this.preference,
    required this.speedLimitBytesPerSecond,
    required this.maxAttempts,
    required this.status,
    required this.route,
    required this.progress,
    required this.bytesSent,
    required this.totalBytes,
    required this.attempts,
    required this.createdAt,
    required this.updatedAt,
    this.decision,
    this.error,
    this.startedAt,
    this.completedAt,
  });

  final String id;
  final String requestId;
  final String peerId;
  final RoutedTransferPayload payload;
  final NetworkPreference? preferenceOverride;
  final NetworkPreference preference;
  final int speedLimitBytesPerSecond;
  final int maxAttempts;
  final TransferJobStatus status;
  final TransferRoute route;
  final RouteDecision? decision;
  final double progress;
  final int bytesSent;
  final int totalBytes;
  final int attempts;
  final String? error;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? startedAt;
  final DateTime? completedAt;

  bool get isTerminal =>
      status == TransferJobStatus.completed ||
      status == TransferJobStatus.failed ||
      status == TransferJobStatus.cancelled;

  RoutedTransferJob copyWith({
    TransferJobStatus? status,
    TransferRoute? route,
    Object? decision = _unset,
    double? progress,
    int? bytesSent,
    int? totalBytes,
    int? attempts,
    Object? error = _unset,
    DateTime? updatedAt,
    Object? startedAt = _unset,
    Object? completedAt = _unset,
    NetworkPreference? preference,
    int? speedLimitBytesPerSecond,
  }) {
    return RoutedTransferJob(
      id: id,
      requestId: requestId,
      peerId: peerId,
      payload: payload,
      preferenceOverride: preferenceOverride,
      preference: preference ?? this.preference,
      speedLimitBytesPerSecond:
          speedLimitBytesPerSecond ?? this.speedLimitBytesPerSecond,
      maxAttempts: maxAttempts,
      status: status ?? this.status,
      route: route ?? this.route,
      decision: identical(decision, _unset)
          ? this.decision
          : decision as RouteDecision?,
      progress: progress ?? this.progress,
      bytesSent: bytesSent ?? this.bytesSent,
      totalBytes: totalBytes ?? this.totalBytes,
      attempts: attempts ?? this.attempts,
      error: identical(error, _unset) ? this.error : error as String?,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      startedAt: identical(startedAt, _unset)
          ? this.startedAt
          : startedAt as DateTime?,
      completedAt: identical(completedAt, _unset)
          ? this.completedAt
          : completedAt as DateTime?,
    );
  }
}

/// Квитанция/итог по одному получателю с фактическим маршрутом и причиной.
class RoutedTransferReceipt {
  const RoutedTransferReceipt({
    required this.jobId,
    required this.requestId,
    required this.peerId,
    required this.payloadType,
    required this.route,
    required this.reason,
    required this.preference,
    required this.status,
    required this.bytesSent,
    required this.totalBytes,
    required this.attempts,
    required this.createdAt,
    this.error,
    this.startedAt,
    this.completedAt,
    this.speedLimitBytesPerSecond = 0,
  });

  final String jobId;
  final String requestId;
  final String peerId;
  final TransferPayloadType payloadType;
  final TransferRoute route;
  final String reason;
  final NetworkPreference preference;
  final TransferJobStatus status;
  final int bytesSent;
  final int totalBytes;
  final int attempts;
  final String? error;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final int speedLimitBytesPerSecond;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'jobId': jobId,
    'requestId': requestId,
    'peerId': peerId,
    'payloadType': payloadType.name,
    'route': route.name,
    'reason': reason,
    'preference': preference.name,
    'status': status.name,
    'bytesSent': bytesSent,
    'totalBytes': totalBytes,
    'attempts': attempts,
    'error': error,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'startedAt': startedAt?.toUtc().toIso8601String(),
    'completedAt': completedAt?.toUtc().toIso8601String(),
    'speedLimitBytesPerSecond': speedLimitBytesPerSecond,
  };
}

/// Отчёт по запросу адресной передачи.
class RoutedTransferReport {
  const RoutedTransferReport({required this.requestId, required this.receipts});

  final String requestId;
  final List<RoutedTransferReceipt> receipts;

  int get completedCount => receipts
      .where((receipt) => receipt.status == TransferJobStatus.completed)
      .length;
  int get failedCount => receipts
      .where((receipt) => receipt.status == TransferJobStatus.failed)
      .length;
  int get queuedCount => receipts
      .where((receipt) => receipt.status == TransferJobStatus.queued)
      .length;
  bool get allCompleted =>
      receipts.isNotEmpty && completedCount == receipts.length;
}

/// Ошибка маршрутизатора.
class TransferRouterException implements Exception {
  const TransferRouterException(this.message);

  final String message;

  @override
  String toString() => 'TransferRouterException: $message';
}

const Object _unset = Object();

class _JobCancelled implements Exception {
  const _JobCancelled();
}

class _RouterTokenBucket {
  _RouterTokenBucket({
    required this.bytesPerSecond,
    required this.clock,
    required this.sleep,
  }) : _capacity = bytesPerSecond.toDouble(),
       _tokens = bytesPerSecond.toDouble(),
       _last = clock();

  /// Предохранитель от бесконечного цикла при «замороженных» часах или
  /// sleep, который не сдвигает время: даже при лимите 1 байт/с и порции
  /// 1 КиБ требуется ~1000 итераций, запас 10 000 покрывает реалистичные
  /// передачи и ограничивает патологические случаи.
  static const int _maxConsumeIterations = 10000;

  final int bytesPerSecond;
  final DateTime Function() clock;
  final Future<void> Function(Duration) sleep;
  final double _capacity;
  double _tokens;
  DateTime _last;

  Future<void> consume(int bytes) async {
    if (bytes <= 0 || bytesPerSecond <= 0) {
      return;
    }
    var remaining = bytes.toDouble();
    var iterations = 0;
    while (remaining > 0) {
      if (iterations >= _maxConsumeIterations) {
        // Часы/ожидание не дают прогресса: не блокируем передачу навсегда,
        // корректно выходим из ограничителя (лимит считается исчерпанным).
        _tokens = 0;
        return;
      }
      iterations++;
      final now = clock();
      var elapsedMicros = now.difference(_last).inMicroseconds;
      if (elapsedMicros < 0) {
        // Часы ушли назад (или виртуальное время уже впереди) — не откатываем
        // _last, иначе замороженные часы никогда не накопят токены.
        elapsedMicros = 0;
      } else if (elapsedMicros > 0) {
        _last = now;
        _tokens = math.min(
          _capacity,
          _tokens + elapsedMicros * bytesPerSecond / 1000000.0,
        );
      }
      final take = math.min(remaining, _capacity);
      if (_tokens >= take) {
        _tokens -= take;
        remaining -= take;
        continue;
      }
      final missing = take - _tokens;
      final waitMicros = math.max(
        1,
        (missing * 1000000.0 / bytesPerSecond).ceil(),
      );
      final wait = Duration(microseconds: waitMicros);
      await sleep(wait);
      // Если sleep не сдвинул часы (или сдвинул меньше ожидаемого),
      // засчитываем оставшуюся часть паузы виртуально, чтобы гарантировать
      // прогресс при замороженных часах.
      final after = clock();
      final advanced = after.difference(_last).inMicroseconds;
      if (advanced < waitMicros) {
        _last = _last.add(wait);
        final virtualMicros = waitMicros - math.max(0, advanced);
        _tokens = math.min(
          _capacity,
          _tokens + virtualMicros * bytesPerSecond / 1000000.0,
        );
      }
    }
  }
}

class _LimiterEntry {
  const _LimiterEntry({required this.bytesPerSecond, required this.bucket});

  final int bytesPerSecond;
  final _RouterTokenBucket bucket;
}

/// Сервис маршрутизации адресных передач.
class TransferRouterService {
  TransferRouterService({
    required AppDatabase db,
    required DeviceRegistryService registry,
    required TransferSendCallback sendViaLan,
    required TransferSendCallback sendViaCloud,
    required TransferAvailabilityCallback isLanAvailable,
    required TransferAvailabilityCallback isCloudConnected,
    required TransferAvailabilityCallback ensureCloudConnection,
    required TransferNetworkInfoProvider currentNetworkInfo,
    TransferConsentProvider? mobileDataConsentProvider,
    TransferConsentProvider? roamingAllowedProvider,
    TransferConsentProvider? killSwitchActiveProvider,
    DateTime Function()? clock,
    Future<void> Function(Duration duration)? sleep,
    this.onLog,
    this.maxQueuedJobs = 200,
    this.defaultMaxAttempts = 3,
    this.retryBackoff = const Duration(milliseconds: 200),
  }) : _db = db,
       _registry = registry,
       _sendViaLan = sendViaLan,
       _sendViaCloud = sendViaCloud,
       _isLanAvailable = isLanAvailable,
       _isCloudConnected = isCloudConnected,
       _ensureCloudConnection = ensureCloudConnection,
       _currentNetworkInfo = currentNetworkInfo,
       _mobileDataConsentProvider = mobileDataConsentProvider,
       _roamingAllowedProvider = roamingAllowedProvider,
       _killSwitchActiveProvider = killSwitchActiveProvider,
       _clock = clock ?? DateTime.now,
       _sleep = sleep ?? ((duration) => Future<void>.delayed(duration));

  final AppDatabase _db;
  final DeviceRegistryService _registry;
  final TransferSendCallback _sendViaLan;
  final TransferSendCallback _sendViaCloud;
  final TransferAvailabilityCallback _isLanAvailable;
  final TransferAvailabilityCallback _isCloudConnected;
  final TransferAvailabilityCallback _ensureCloudConnection;
  final TransferNetworkInfoProvider _currentNetworkInfo;
  final TransferConsentProvider? _mobileDataConsentProvider;
  final TransferConsentProvider? _roamingAllowedProvider;
  final TransferConsentProvider? _killSwitchActiveProvider;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;

  /// Обезличенный журнал (без payload, токенов и ключей).
  final void Function(String message)? onLog;

  /// Лимит записей офлайн-очереди в KV.
  final int maxQueuedJobs;

  final int defaultMaxAttempts;
  final Duration retryBackoff;

  final Map<String, RoutedTransferJob> _jobs = <String, RoutedTransferJob>{};
  final Map<String, Completer<void>> _jobSignals = <String, Completer<void>>{};
  final Map<String, Completer<void>> _pauseGates = <String, Completer<void>>{};
  final Map<String, Future<void>> _peerTails = <String, Future<void>>{};
  final Map<String, int> _peerSpeedLimits = <String, int>{};
  final Map<String, _LimiterEntry> _limiters = <String, _LimiterEntry>{};
  final List<String> _logs = <String>[];
  final StreamController<RoutedTransferJob> _updatesController =
      StreamController<RoutedTransferJob>.broadcast();

  Future<void> _persistTail = Future<void>.value();
  bool _initialized = false;
  bool _disposed = false;
  int _counter = 0;

  /// Поток обновлений заданий.
  Stream<RoutedTransferJob> get jobUpdates => _updatesController.stream;

  /// Журнал маршрутизатора без секретов и содержимого payload.
  List<String> get logs => List<String>.unmodifiable(_logs);

  /// Все известные задания.
  List<RoutedTransferJob> get jobs =>
      List<RoutedTransferJob>.unmodifiable(_jobs.values);

  /// Задание по идентификатору.
  RoutedTransferJob? jobById(String jobId) => _jobs[jobId];

  /// Количество заданий в офлайн-очереди (queued/paused).
  int get offlineQueueLength => _jobs.values
      .where(
        (job) =>
            job.route == TransferRoute.offline &&
            (job.status == TransferJobStatus.queued ||
                job.status == TransferJobStatus.paused),
      )
      .length;

  void _log(String message) {
    final entry = '${_clock().toUtc().toIso8601String()} $message';
    _logs.add(entry);
    if (_logs.length > 200) {
      _logs.removeAt(0);
    }
    try {
      onLog?.call(entry);
    } catch (_) {
      // Журналирование не должно ломать маршрутизацию.
    }
  }

  String _newId(String prefix) {
    _counter++;
    return '$prefix-${_clock().toUtc().microsecondsSinceEpoch}-$_counter';
  }

  Future<void> _ensureInitialized() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await _loadQueue();
  }

  /// Загружает офлайн-очередь из KV (вызывается автоматически).
  Future<void> initialize() => _ensureInitialized();

  Future<void> _loadQueue() async {
    try {
      final raw = await _db.getKv(KvKeys.transferRouterQueue);
      if (raw == null || raw.trim().isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      final List<dynamic> rawJobs;
      if (decoded is Map) {
        final list = decoded['jobs'];
        rawJobs = list is List ? list : const <dynamic>[];
      } else if (decoded is List) {
        rawJobs = decoded;
      } else {
        return;
      }
      var loaded = 0;
      for (final item in rawJobs) {
        if (item is! Map || loaded >= maxQueuedJobs) {
          continue;
        }
        final map = Map<String, dynamic>.from(item);
        final job = _jobFromQueueJson(map);
        if (job == null) {
          continue;
        }
        _jobs[job.id] = job;
        _jobSignals[job.id] = Completer<void>();
        loaded++;
      }
    } catch (_) {
      // Повреждённая очередь не должна ронять запуск маршрутизатора.
    }
  }

  RoutedTransferJob? _jobFromQueueJson(Map<String, dynamic> map) {
    try {
      final id = '${map['id'] ?? ''}'.trim();
      final requestId = '${map['requestId'] ?? ''}'.trim();
      final peerId = '${map['peerId'] ?? ''}'.trim();
      if (id.isEmpty || peerId.isEmpty) {
        return null;
      }
      final rawPayload = map['payload'];
      if (rawPayload is! Map) {
        return null;
      }
      final payload = RoutedTransferPayload.fromJson(
        Map<String, dynamic>.from(rawPayload),
      );
      if (payload == null) {
        return null;
      }
      NetworkPreference? override;
      final rawPref = map['preferenceOverride'];
      if (rawPref is String && rawPref.isNotEmpty) {
        for (final value in NetworkPreference.values) {
          if (value.name == rawPref) {
            override = value;
            break;
          }
        }
      }
      final createdAtRaw = map['createdAt'];
      final createdAt = createdAtRaw is String
          ? DateTime.tryParse(createdAtRaw)?.toUtc() ?? _clock().toUtc()
          : _clock().toUtc();
      final statusRaw = '${map['status'] ?? 'queued'}';
      final status = statusRaw == 'paused'
          ? TransferJobStatus.paused
          : TransferJobStatus.queued;
      final reason = '${map['reason'] ?? 'Офлайн-очередь: ожидание сети'}';
      return RoutedTransferJob(
        id: id,
        requestId: requestId.isEmpty ? id : requestId,
        peerId: peerId,
        payload: payload,
        preferenceOverride: override,
        preference: override ?? NetworkPreference.auto,
        speedLimitBytesPerSecond:
            (map['speedLimitBytesPerSecond'] as num?)?.toInt() ?? 0,
        maxAttempts: math.max(
          1,
          (map['maxAttempts'] as num?)?.toInt() ?? defaultMaxAttempts,
        ),
        status: status,
        route: TransferRoute.offline,
        decision: RouteDecision(
          route: TransferRoute.offline,
          reason: reason,
          preference: override ?? NetworkPreference.auto,
          retryable: true,
        ),
        progress: 0,
        bytesSent: 0,
        totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
        attempts: 0,
        createdAt: createdAt,
        updatedAt: createdAt,
      );
    } catch (_) {
      return null;
    }
  }

  String _encodeQueue() {
    final queued =
        _jobs.values
            .where(
              (job) =>
                  job.route == TransferRoute.offline &&
                  (job.status == TransferJobStatus.queued ||
                      job.status == TransferJobStatus.paused),
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final list = <Map<String, dynamic>>[
      for (final job in queued)
        <String, dynamic>{
          'id': job.id,
          'requestId': job.requestId,
          'peerId': job.peerId,
          'payload': job.payload.toJson(redactSecrets: true),
          'preferenceOverride': job.preferenceOverride?.name,
          'speedLimitBytesPerSecond': job.speedLimitBytesPerSecond,
          'maxAttempts': job.maxAttempts,
          'status': job.status.name,
          'reason': job.decision?.reason ?? '',
          'createdAt': job.createdAt.toUtc().toIso8601String(),
          'totalBytes': job.totalBytes,
        },
    ];
    return jsonEncode(<String, dynamic>{'version': 1, 'jobs': list});
  }

  Future<void> _persistQueue() {
    final next = _persistTail.then(
      (_) => _db.setKv(KvKeys.transferRouterQueue, _encodeQueue()),
    );
    _persistTail = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  void _emitJob(RoutedTransferJob job) {
    if (!_disposed && !_updatesController.isClosed) {
      _updatesController.add(job);
    }
  }

  void _completeSignal(String jobId) {
    final signal = _jobSignals[jobId];
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
  }

  void _resetSignal(String jobId) {
    final existing = _jobSignals[jobId];
    if (existing != null && !existing.isCompleted) {
      existing.complete();
    }
    _jobSignals[jobId] = Completer<void>();
  }

  RoutedTransferJob _putJob(
    RoutedTransferJob job, {
    bool completeIfSettled = true,
  }) {
    _jobs[job.id] = job;
    _emitJob(job);
    // Сигнал ожидания завершается только для терминальных статусов;
    // офлайн-очередь явно завершает его после сохранения в KV.
    if (completeIfSettled && job.isTerminal) {
      _completeSignal(job.id);
    }
    return job;
  }

  RoutedTransferReceipt _receiptFor(RoutedTransferJob job) {
    return RoutedTransferReceipt(
      jobId: job.id,
      requestId: job.requestId,
      peerId: job.peerId,
      payloadType: job.payload.type,
      route: job.route,
      reason: job.decision?.reason ?? '',
      preference: job.preference,
      status: job.status,
      bytesSent: job.bytesSent,
      totalBytes: job.totalBytes,
      attempts: job.attempts,
      error: job.error,
      createdAt: job.createdAt,
      startedAt: job.startedAt,
      completedAt: job.completedAt,
      speedLimitBytesPerSecond: job.speedLimitBytesPerSecond,
    );
  }

  /// Квитанция по заданию (актуальное состояние).
  RoutedTransferReceipt? receiptFor(String jobId) {
    final job = _jobs[jobId];
    return job == null ? null : _receiptFor(job);
  }

  /// Устанавливает постоянный лимит скорости для получателя (0 — без лимита).
  void setPeerSpeedLimit(String peerId, int bytesPerSecond) {
    final id = peerId.trim();
    if (id.isEmpty) {
      return;
    }
    final limit = bytesPerSecond < 0 ? 0 : bytesPerSecond;
    if (limit == 0) {
      _peerSpeedLimits.remove(id);
    } else {
      _peerSpeedLimits[id] = limit;
    }
    _limiters.remove(id);
  }

  /// Текущий лимит скорости получателя (байт/с; 0 — без лимита).
  int peerSpeedLimit(String peerId) => _peerSpeedLimits[peerId] ?? 0;

  _RouterTokenBucket _limiterFor(String peerId, int bytesPerSecond) {
    final limit = bytesPerSecond <= 0 ? 0 : bytesPerSecond;
    final existing = _limiters[peerId];
    if (existing != null && existing.bytesPerSecond == limit) {
      return existing.bucket;
    }
    final bucket = _RouterTokenBucket(
      bytesPerSecond: limit,
      clock: _clock,
      sleep: _sleep,
    );
    _limiters[peerId] = _LimiterEntry(bytesPerSecond: limit, bucket: bucket);
    return bucket;
  }

  Future<void> _enqueuePeer(String peerId, Future<void> Function() task) {
    final previous = _peerTails[peerId] ?? Future<void>.value();
    final result = previous.then((_) => task());
    _peerTails[peerId] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Отправляет запрос одному или нескольким получателям.
  ///
  /// Возвращает отчёт с квитанциями по каждому получателю (включая задания,
  /// поставленные в офлайн-очередь или отклонённые по отзыву/kill switch).
  Future<RoutedTransferReport> send(RoutedTransferRequest request) async {
    await _ensureInitialized();
    final recipients = <String>[];
    for (final raw in request.recipients) {
      final id = raw.trim();
      if (id.isNotEmpty && !recipients.contains(id)) {
        recipients.add(id);
      }
    }
    if (recipients.isEmpty) {
      throw const TransferRouterException('Не указан ни один получатель');
    }
    final requestId = request.id?.trim().isNotEmpty == true
        ? request.id!.trim()
        : _newId('req');
    final now = _clock().toUtc();
    final createdJobs = <RoutedTransferJob>[];
    for (final peerId in recipients) {
      final jobId = _newId('job');
      final limit = _resolveSpeedLimit(peerId, request);
      final job = RoutedTransferJob(
        id: jobId,
        requestId: requestId,
        peerId: peerId,
        payload: request.payload,
        preferenceOverride: request.networkPreference,
        preference: request.networkPreference ?? NetworkPreference.auto,
        speedLimitBytesPerSecond: limit,
        maxAttempts: math.max(1, request.maxAttempts),
        status: TransferJobStatus.queued,
        route: TransferRoute.offline,
        progress: 0,
        bytesSent: 0,
        totalBytes: request.payload.declaredSizeBytes ?? 0,
        attempts: 0,
        createdAt: now,
        updatedAt: now,
      );
      _jobs[jobId] = job;
      _jobSignals[jobId] = Completer<void>();
      createdJobs.add(job);
      _emitJob(job);
    }
    final futures = <Future<void>>[];
    for (final job in createdJobs) {
      final signal = _jobSignals[job.id]!;
      unawaited(_startJobSafely(job.id));
      futures.add(signal.future);
    }
    await Future.wait(futures);
    final receipts = <RoutedTransferReceipt>[
      for (final job in createdJobs)
        if (_jobs[job.id] != null) _receiptFor(_jobs[job.id]!),
    ];
    return RoutedTransferReport(requestId: requestId, receipts: receipts);
  }

  int _resolveSpeedLimit(String peerId, RoutedTransferRequest request) {
    final perPeer = request.speedLimitByPeer[peerId];
    if (perPeer != null && perPeer > 0) {
      return perPeer;
    }
    final requestLimit = request.speedLimitBytesPerSecond ?? 0;
    if (requestLimit > 0) {
      return requestLimit;
    }
    return _peerSpeedLimits[peerId] ?? 0;
  }

  NetworkPreference _preferenceFromPolicy(NetworkPolicy policy) {
    switch (policy) {
      case NetworkPolicy.auto:
        return NetworkPreference.auto;
      case NetworkPolicy.lanOnly:
        return NetworkPreference.lanOnly;
      case NetworkPolicy.cloudOnly:
        return NetworkPreference.cloudOnly;
      case NetworkPolicy.wifiOnly:
        return NetworkPreference.wifiOnly;
      case NetworkPolicy.mobileAllowed:
        return NetworkPreference.mobileAllowed;
    }
  }

  Future<NetworkPreference> _resolvePreference(RoutedTransferJob job) async {
    final policy = await _registry.resolveRecipientPolicy(
      job.peerId,
      override: job.preferenceOverride == null
          ? null
          : _policyFromPreference(job.preferenceOverride!),
    );
    return _preferenceFromPolicy(policy);
  }

  NetworkPolicy _policyFromPreference(NetworkPreference preference) {
    switch (preference) {
      case NetworkPreference.auto:
        return NetworkPolicy.auto;
      case NetworkPreference.lanOnly:
        return NetworkPolicy.lanOnly;
      case NetworkPreference.cloudOnly:
        return NetworkPolicy.cloudOnly;
      case NetworkPreference.wifiOnly:
        return NetworkPolicy.wifiOnly;
      case NetworkPreference.mobileAllowed:
        return NetworkPolicy.mobileAllowed;
    }
  }

  Future<bool> _safeBoolProvider(TransferConsentProvider? provider) async {
    if (provider == null) {
      return false;
    }
    try {
      return await provider();
    } catch (_) {
      return false;
    }
  }

  Future<bool> _mobileConsent() async {
    final provider = _mobileDataConsentProvider;
    if (provider != null) {
      return _safeBoolProvider(provider);
    }
    try {
      return (await _db.getKv(
            KvKeys.cloudMobileDataAllowed,
            defaultValue: 'false',
          )) ==
          'true';
    } catch (_) {
      return false;
    }
  }

  Future<bool> _roamingAllowed() async {
    final provider = _roamingAllowedProvider;
    if (provider != null) {
      return _safeBoolProvider(provider);
    }
    try {
      return (await _db.getKv(
            KvKeys.cloudRoamingAllowed,
            defaultValue: 'false',
          )) ==
          'true';
    } catch (_) {
      return false;
    }
  }

  Future<bool> _killSwitchActive() async {
    final provider = _killSwitchActiveProvider;
    if (provider != null) {
      return _safeBoolProvider(provider);
    }
    try {
      return (await _db.getKv(KvKeys.cloudKillSwitch, defaultValue: 'false')) ==
          'true';
    } catch (_) {
      return false;
    }
  }

  Future<bool> _lanAvailable(String peerId) async {
    try {
      return await _isLanAvailable(peerId);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _cloudReachable(String peerId) async {
    try {
      if (await _isCloudConnected(peerId)) {
        return true;
      }
    } catch (_) {
      // Пробуем поднять соединение ниже.
    }
    try {
      return await _ensureCloudConnection(peerId);
    } catch (_) {
      return false;
    }
  }

  Future<TransferNetworkInfo> _readNetwork() async {
    try {
      return await _currentNetworkInfo();
    } catch (_) {
      return const TransferNetworkInfo(TransferNetworkType.unknown);
    }
  }

  /// Проверяет, разрешено ли облако на текущей сети; возвращает причину
  /// отказа или `null`, если облако разрешено.
  Future<({String? reason, bool retryable})> _cloudNetworkBlock(
    TransferNetworkInfo network,
    NetworkPreference preference,
  ) async {
    if (network.type == TransferNetworkType.offline) {
      return (
        reason: 'Сеть недоступна — ожидание подключения',
        retryable: true,
      );
    }
    if (preference == NetworkPreference.wifiOnly && !network.isWifi) {
      return (
        reason: 'Политика wifiOnly: облако запрещено вне Wi-Fi',
        retryable: true,
      );
    }
    if (network.type == TransferNetworkType.roaming) {
      if (!await _roamingAllowed()) {
        return (reason: 'Роуминг запрещён настройкой', retryable: true);
      }
      if (!await _mobileConsent()) {
        return (
          reason: 'Мобильные данные не разрешены согласием',
          retryable: true,
        );
      }
    } else if (network.type == TransferNetworkType.mobile) {
      if (!await _mobileConsent()) {
        return (
          reason: 'Мобильные данные не разрешены согласием',
          retryable: true,
        );
      }
    } else if (network.type == TransferNetworkType.unknown) {
      if (!await _mobileConsent()) {
        return (
          reason: 'Сеть не определена — требуется согласие на мобильные данные',
          retryable: true,
        );
      }
    }
    if (await _killSwitchActive()) {
      return (reason: 'Kill switch облака активен', retryable: false);
    }
    return (reason: null, retryable: true);
  }

  Future<RouteDecision> _decideRoute({
    required String peerId,
    required NetworkPreference preference,
    required TransferNetworkInfo network,
  }) async {
    final lan = await _lanAvailable(peerId);

    Future<RouteDecision> cloudAttempt(
      String successReason,
      String unavailableReason,
    ) async {
      final block = await _cloudNetworkBlock(network, preference);
      if (block.reason != null) {
        return RouteDecision(
          route: TransferRoute.offline,
          reason: block.reason!,
          preference: preference,
          networkType: network.type,
          retryable: block.retryable,
        );
      }
      if (await _cloudReachable(peerId)) {
        return RouteDecision(
          route: TransferRoute.cloud,
          reason: successReason,
          preference: preference,
          networkType: network.type,
        );
      }
      return RouteDecision(
        route: TransferRoute.offline,
        reason: unavailableReason,
        preference: preference,
        networkType: network.type,
        retryable: true,
      );
    }

    switch (preference) {
      case NetworkPreference.lanOnly:
        if (lan) {
          return RouteDecision(
            route: TransferRoute.lan,
            reason: 'LAN доступен (политика lanOnly)',
            preference: preference,
            networkType: network.type,
          );
        }
        return RouteDecision(
          route: TransferRoute.offline,
          reason: 'Политика lanOnly: LAN недоступен, облако запрещено',
          preference: preference,
          networkType: network.type,
          retryable: true,
        );
      case NetworkPreference.cloudOnly:
        return cloudAttempt(
          'Политика cloudOnly: выбран маршрут cloud',
          'Политика cloudOnly: облако недоступно',
        );
      case NetworkPreference.wifiOnly:
        if (network.type == TransferNetworkType.offline) {
          return RouteDecision(
            route: TransferRoute.offline,
            reason: 'Сеть недоступна — ожидание подключения',
            preference: preference,
            networkType: network.type,
            retryable: true,
          );
        }
        if (!network.isWifi) {
          return RouteDecision(
            route: TransferRoute.offline,
            reason:
                'Политика wifiOnly: запрещено вне Wi-Fi (${network.type.name})',
            preference: preference,
            networkType: network.type,
            retryable: true,
          );
        }
        if (lan) {
          return RouteDecision(
            route: TransferRoute.lan,
            reason: 'Wi-Fi и LAN доступен',
            preference: preference,
            networkType: network.type,
          );
        }
        return cloudAttempt(
          'Wi-Fi: LAN недоступен — выбран резервный маршрут cloud',
          'Wi-Fi: облако недоступно',
        );
      case NetworkPreference.mobileAllowed:
        if (lan) {
          return RouteDecision(
            route: TransferRoute.lan,
            reason: 'LAN доступен (mobileAllowed)',
            preference: preference,
            networkType: network.type,
          );
        }
        return cloudAttempt(
          'LAN недоступен — облако разрешено (mobileAllowed)',
          'Мобильная сеть/облако недоступны',
        );
      case NetworkPreference.auto:
        if (lan) {
          return RouteDecision(
            route: TransferRoute.lan,
            reason: 'LAN доступен — выбран маршрут lan',
            preference: preference,
            networkType: network.type,
          );
        }
        final block = await _cloudNetworkBlock(network, preference);
        if (block.reason != null) {
          return RouteDecision(
            route: TransferRoute.offline,
            reason: block.reason!,
            preference: preference,
            networkType: network.type,
            retryable: block.retryable,
          );
        }
        if (await _cloudReachable(peerId)) {
          final suffix = network.isMobileLike
              ? 'облако по мобильной сети с согласия'
              : 'облако (LAN недоступен)';
          return RouteDecision(
            route: TransferRoute.cloud,
            reason: 'Резервный маршрут: $suffix',
            preference: preference,
            networkType: network.type,
          );
        }
        return RouteDecision(
          route: TransferRoute.offline,
          reason: 'LAN и облако недоступны — офлайн-очередь',
          preference: preference,
          networkType: network.type,
          retryable: true,
        );
    }
  }

  Future<void> _startJobSafely(String jobId) async {
    final job = _jobs[jobId];
    if (job == null) {
      _completeSignal(jobId);
      return;
    }
    try {
      await _enqueuePeer(job.peerId, () => _startOrQueueJob(jobId));
    } catch (error) {
      final cur = _jobs[jobId];
      if (cur != null && !cur.isTerminal) {
        await _failJob(
          jobId,
          RouteDecision(
            route: cur.route,
            reason: 'Внутренняя ошибка маршрутизатора',
            preference: cur.preference,
            retryable: false,
          ),
          'Внутренняя ошибка маршрутизатора: $error',
        );
      }
    } finally {
      final cur = _jobs[jobId];
      if (cur == null ||
          cur.isTerminal ||
          cur.status == TransferJobStatus.queued) {
        _completeSignal(jobId);
      }
    }
  }

  Future<void> _startOrQueueJob(String jobId) async {
    final initial = _jobs[jobId];
    if (initial == null ||
        initial.isTerminal ||
        initial.status == TransferJobStatus.paused) {
      return;
    }
    NetworkPreference preference;
    try {
      preference = await _resolvePreference(initial);
    } on DeviceRevokedException catch (error) {
      await _failJob(
        jobId,
        RouteDecision(
          route: TransferRoute.offline,
          reason: 'Устройство отозвано',
          preference: initial.preferenceOverride ?? NetworkPreference.auto,
          retryable: false,
        ),
        error.message,
      );
      return;
    } catch (error) {
      await _failJob(
        jobId,
        RouteDecision(
          route: TransferRoute.offline,
          reason: 'Ошибка реестра устройств',
          preference: initial.preferenceOverride ?? NetworkPreference.auto,
          retryable: false,
        ),
        'Ошибка реестра устройств: $error',
      );
      return;
    }
    final current = _jobs[jobId];
    if (current == null || current.status == TransferJobStatus.cancelled) {
      return;
    }
    final updated = _putJob(
      current.copyWith(preference: preference, updatedAt: _clock().toUtc()),
    );
    final network = await _readNetwork();
    final decision = await _decideRoute(
      peerId: updated.peerId,
      preference: preference,
      network: network,
    );
    final afterDecision = _jobs[jobId];
    if (afterDecision == null ||
        afterDecision.status == TransferJobStatus.cancelled) {
      return;
    }
    if (decision.route == TransferRoute.offline) {
      if (decision.retryable) {
        await _queueOfflineJob(jobId, decision);
      } else {
        await _failJob(jobId, decision, decision.reason);
      }
      return;
    }
    await _executeJob(jobId, decision);
  }

  Future<void> _queueOfflineJob(String jobId, RouteDecision decision) async {
    final job = _jobs[jobId];
    if (job == null || job.status == TransferJobStatus.cancelled) {
      return;
    }
    _putJob(
      job.copyWith(
        status: TransferJobStatus.queued,
        route: TransferRoute.offline,
        decision: decision,
        error: null,
        updatedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job ${job.id} → offline-очередь (${job.peerId}): ${decision.reason}');
    await _enforceQueueLimit(jobId);
    await _persistQueue();
    _completeSignal(jobId);
  }

  Future<void> _enforceQueueLimit(String protectedJobId) async {
    final queued =
        _jobs.values
            .where(
              (job) =>
                  job.route == TransferRoute.offline &&
                  (job.status == TransferJobStatus.queued ||
                      job.status == TransferJobStatus.paused),
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    var excess = queued.length - maxQueuedJobs;
    if (excess <= 0) {
      return;
    }
    for (final job in queued) {
      if (excess <= 0) {
        break;
      }
      if (job.id == protectedJobId) {
        continue;
      }
      final failed = job.copyWith(
        status: TransferJobStatus.failed,
        error: 'Офлайн-очередь переполнена',
        updatedAt: _clock().toUtc(),
        completedAt: _clock().toUtc(),
      );
      _putJob(failed);
      excess--;
      _log('job ${job.id} удалён из офлайн-очереди: переполнение');
    }
  }

  Future<void> _failJob(
    String jobId,
    RouteDecision decision,
    String error,
  ) async {
    final job = _jobs[jobId];
    if (job == null) {
      return;
    }
    _putJob(
      job.copyWith(
        status: TransferJobStatus.failed,
        route: decision.route,
        decision: decision,
        error: error,
        updatedAt: _clock().toUtc(),
        completedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job ${job.id} → failed (${job.peerId}): $error');
    await _persistQueue().catchError((_) {});
    _completeSignal(jobId);
  }

  Future<void> _executeJob(String jobId, RouteDecision decision) async {
    var job = _jobs[jobId];
    if (job == null || job.status == TransferJobStatus.cancelled) {
      return;
    }
    job = _putJob(
      job.copyWith(
        status: TransferJobStatus.running,
        route: decision.route,
        decision: decision,
        error: null,
        startedAt: job.startedAt ?? _clock().toUtc(),
        updatedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log(
      'job ${job.id} → ${decision.route.name} (${job.peerId}): ${decision.reason}',
    );
    final network = await _readNetwork();
    final result = await _sendOnDecision(
      jobId,
      decision,
      network,
      allowFallback: decision.route == TransferRoute.lan,
    );
    if (result) {
      await _persistQueue().catchError((_) {});
      final current = _jobs[jobId];
      if (current == null ||
          current.isTerminal ||
          current.status == TransferJobStatus.queued) {
        _completeSignal(jobId);
      }
    }
  }

  /// Выполняет отправку по выбранному маршруту с повторами.
  ///
  /// Возвращает `true`, если задание завершилось (успех/провал/отмена).
  Future<bool> _sendOnDecision(
    String jobId,
    RouteDecision decision,
    TransferNetworkInfo network, {
    required bool allowFallback,
  }) async {
    final initial = _jobs[jobId];
    if (initial == null || initial.status == TransferJobStatus.cancelled) {
      return true;
    }
    final maxAttempts = math.max(1, initial.maxAttempts);
    final bucket = _limiterFor(
      initial.peerId,
      initial.speedLimitBytesPerSecond,
    );
    String lastError = 'Неизвестная ошибка отправки';
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final before = _jobs[jobId];
      if (before == null || before.status == TransferJobStatus.cancelled) {
        return true;
      }
      final running = _putJob(
        before.copyWith(
          status: TransferJobStatus.running,
          route: decision.route,
          decision: decision,
          attempts: before.attempts + 1,
          updatedAt: _clock().toUtc(),
        ),
        completeIfSettled: false,
      );
      var attemptReportedBytes = 0;
      Future<void> onProgress(TransferProgress progress) async {
        await _waitIfPaused(jobId);
        final cur = _jobs[jobId];
        if (cur == null || cur.status == TransferJobStatus.cancelled) {
          throw const _JobCancelled();
        }
        final delta = progress.bytesSent - attemptReportedBytes;
        if (delta > 0) {
          attemptReportedBytes = progress.bytesSent;
          await bucket.consume(delta);
          await _waitIfPaused(jobId);
          final check = _jobs[jobId];
          if (check == null || check.status == TransferJobStatus.cancelled) {
            throw const _JobCancelled();
          }
        }
        final latest = _jobs[jobId];
        if (latest == null || latest.status == TransferJobStatus.cancelled) {
          throw const _JobCancelled();
        }
        if (latest.status == TransferJobStatus.paused) {
          await _waitIfPaused(jobId);
        }
        final afterPause = _jobs[jobId];
        if (afterPause == null ||
            afterPause.status == TransferJobStatus.cancelled) {
          throw const _JobCancelled();
        }
        final total = progress.totalBytes > 0
            ? progress.totalBytes
            : afterPause.totalBytes;
        final fraction = total > 0
            ? (progress.bytesSent / total).clamp(0.0, 1.0).toDouble()
            : 0.0;
        _putJob(
          afterPause.copyWith(
            bytesSent: progress.bytesSent,
            totalBytes: total,
            progress: fraction,
            updatedAt: _clock().toUtc(),
          ),
          completeIfSettled: false,
        );
      }

      try {
        final sender = decision.route == TransferRoute.lan
            ? _sendViaLan
            : _sendViaCloud;
        final result = await sender(
          running.peerId,
          running.payload,
          onProgress,
        );
        final afterSend = _jobs[jobId];
        if (afterSend == null ||
            afterSend.status == TransferJobStatus.cancelled) {
          return true;
        }
        final extra = result.bytesSent - attemptReportedBytes;
        if (extra > 0) {
          await bucket.consume(extra);
          attemptReportedBytes = result.bytesSent;
        }
        final latest = _jobs[jobId];
        if (latest == null || latest.status == TransferJobStatus.cancelled) {
          return true;
        }
        final bytesSent = result.bytesSent > 0
            ? result.bytesSent
            : attemptReportedBytes > 0
            ? attemptReportedBytes
            : result.totalBytes > 0
            ? result.totalBytes
            : latest.totalBytes;
        final totalBytes = result.totalBytes > 0
            ? result.totalBytes
            : latest.totalBytes > bytesSent
            ? latest.totalBytes
            : bytesSent;
        final completed = _putJob(
          latest.copyWith(
            status: TransferJobStatus.completed,
            route: decision.route,
            decision: decision,
            error: null,
            bytesSent: bytesSent,
            totalBytes: totalBytes,
            progress: 1,
            updatedAt: _clock().toUtc(),
            completedAt: _clock().toUtc(),
          ),
          completeIfSettled: false,
        );
        _log(
          'job ${completed.id} завершён по ${decision.route.name} '
          '(${completed.peerId}), байт: $bytesSent',
        );
        return true;
      } on _JobCancelled {
        final cur = _jobs[jobId];
        if (cur != null && cur.status != TransferJobStatus.cancelled) {
          _markCancelled(jobId);
        }
        return true;
      } catch (error) {
        final cur = _jobs[jobId];
        if (cur == null || cur.status == TransferJobStatus.cancelled) {
          return true;
        }
        lastError = error is TransferRouterException
            ? error.message
            : 'Ошибка отправки: $error';
        if (attempt < maxAttempts) {
          final delay = retryBackoff * attempt;
          _log(
            'job $jobId: повтор $attempt/$maxAttempts через '
            '${delay.inMilliseconds} мс (${error.runtimeType})',
          );
          await _sleep(delay);
          if (_jobs[jobId]?.status == TransferJobStatus.cancelled) {
            return true;
          }
          continue;
        }
      }
    }
    // Все попытки текущего маршрута исчерпаны.
    final current = _jobs[jobId];
    if (current == null || current.status == TransferJobStatus.cancelled) {
      return true;
    }
    if (allowFallback && decision.route == TransferRoute.lan) {
      final preference = current.preference;
      if (preference != NetworkPreference.lanOnly) {
        // Явно проверяем облачный маршрут, не возвращаясь к LAN-приоритету.
        final block = await _cloudNetworkBlock(network, preference);
        if (block.reason == null && await _cloudReachable(current.peerId)) {
          final cloudDecision = RouteDecision(
            route: TransferRoute.cloud,
            reason:
                'LAN недоступен при отправке — резервный маршрут cloud '
                '(LAN оборвался)',
            preference: preference,
            networkType: network.type,
          );
          _putJob(
            current.copyWith(
              route: TransferRoute.cloud,
              decision: cloudDecision,
              error: null,
              updatedAt: _clock().toUtc(),
            ),
            completeIfSettled: false,
          );
          _log(
            'job ${current.id}: резервный переход LAN→cloud '
            '(${current.peerId})',
          );
          return _sendOnDecision(
            jobId,
            cloudDecision,
            network,
            allowFallback: false,
          );
        }
      }
    }
    final failed = current.copyWith(
      status: TransferJobStatus.failed,
      route: decision.route,
      decision: decision,
      error: lastError,
      updatedAt: _clock().toUtc(),
      completedAt: _clock().toUtc(),
    );
    _putJob(failed, completeIfSettled: false);
    _log('job ${current.id} → failed (${current.peerId}): $lastError');
    return true;
  }

  Future<void> _waitIfPaused(String jobId) async {
    while (true) {
      final job = _jobs[jobId];
      if (job == null ||
          job.status == TransferJobStatus.cancelled ||
          job.status == TransferJobStatus.failed ||
          job.status == TransferJobStatus.completed) {
        throw const _JobCancelled();
      }
      if (job.status != TransferJobStatus.paused) {
        return;
      }
      final gate = _pauseGates.putIfAbsent(jobId, () => Completer<void>());
      await gate.future;
    }
  }

  void _markCancelled(String jobId) {
    final job = _jobs[jobId];
    if (job == null) {
      return;
    }
    if (job.status == TransferJobStatus.cancelled) {
      return;
    }
    final cancelled = _putJob(
      job.copyWith(
        status: TransferJobStatus.cancelled,
        error: 'Отменено пользователем',
        updatedAt: _clock().toUtc(),
        completedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job ${cancelled.id} отменён (${cancelled.peerId})');
  }

  /// Ставит задание на паузу.
  Future<void> pauseJob(String jobId) async {
    final job = _jobs[jobId];
    if (job == null || job.isTerminal) {
      return;
    }
    if (job.status == TransferJobStatus.paused) {
      return;
    }
    if (job.status == TransferJobStatus.running) {
      _pauseGates.putIfAbsent(jobId, () => Completer<void>());
    }
    _putJob(
      job.copyWith(
        status: TransferJobStatus.paused,
        updatedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job $jobId поставлен на паузу');
    if (job.route == TransferRoute.offline) {
      await _persistQueue();
    }
  }

  /// Возобновляет задание с паузы.
  Future<void> resumeJob(String jobId) async {
    final job = _jobs[jobId];
    if (job == null || job.status != TransferJobStatus.paused) {
      return;
    }
    final gate = _pauseGates.remove(jobId);
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
    if (job.route == TransferRoute.offline && job.startedAt == null) {
      _putJob(
        job.copyWith(
          status: TransferJobStatus.queued,
          updatedAt: _clock().toUtc(),
        ),
        completeIfSettled: false,
      );
      _log('job $jobId возвращён в офлайн-очередь');
      await _persistQueue();
      return;
    }
    _putJob(
      job.copyWith(
        status: TransferJobStatus.running,
        updatedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job $jobId возобновлён');
  }

  /// Отменяет задание (в очереди, на паузе или в процессе).
  Future<void> cancelJob(String jobId) async {
    final job = _jobs[jobId];
    if (job == null || job.isTerminal) {
      return;
    }
    final gate = _pauseGates.remove(jobId);
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
    _markCancelled(jobId);
    await _persistQueue().catchError((_) {});
    _completeSignal(jobId);
  }

  /// Повторяет задание (failed/cancelled/queued/paused) и возвращает квитанцию.
  Future<RoutedTransferReceipt?> retryJob(String jobId) async {
    await _ensureInitialized();
    final existing = _jobs[jobId];
    if (existing == null) {
      return null;
    }
    if (existing.status == TransferJobStatus.running) {
      return _receiptFor(existing);
    }
    if (existing.status == TransferJobStatus.paused) {
      await resumeJob(jobId);
      if (existing.route != TransferRoute.offline &&
          existing.startedAt != null) {
        return _receiptFor(_jobs[jobId]!);
      }
    }
    final current = _jobs[jobId];
    if (current == null) {
      return null;
    }
    if (current.status == TransferJobStatus.completed) {
      return _receiptFor(current);
    }
    if (current.status == TransferJobStatus.running) {
      return _receiptFor(current);
    }
    final gate = _pauseGates.remove(jobId);
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
    _resetSignal(jobId);
    final reset = _putJob(
      current.copyWith(
        status: TransferJobStatus.queued,
        route: TransferRoute.offline,
        progress: 0,
        bytesSent: 0,
        attempts: 0,
        error: null,
        startedAt: null,
        completedAt: null,
        updatedAt: _clock().toUtc(),
      ),
      completeIfSettled: false,
    );
    _log('job ${reset.id}: повтор (${reset.peerId})');
    final signal = _jobSignals[jobId]!;
    unawaited(_startJobSafely(jobId));
    await signal.future;
    final finished = _jobs[jobId];
    return finished == null ? null : _receiptFor(finished);
  }

  /// Повторяет все задания офлайн-очереди при появлении связи.
  Future<RoutedTransferReport> retryQueued() async {
    await _ensureInitialized();
    final queued =
        _jobs.values
            .where(
              (job) =>
                  job.route == TransferRoute.offline &&
                  job.status == TransferJobStatus.queued,
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (queued.isEmpty) {
      return const RoutedTransferReport(
        requestId: 'retry',
        receipts: <RoutedTransferReceipt>[],
      );
    }
    final futures = <Future<void>>[];
    for (final job in queued) {
      _resetSignal(job.id);
      final signal = _jobSignals[job.id]!;
      unawaited(_startJobSafely(job.id));
      futures.add(signal.future);
    }
    await Future.wait(futures);
    final receipts = <RoutedTransferReceipt>[
      for (final job in queued)
        if (_jobs[job.id] != null) _receiptFor(_jobs[job.id]!),
    ];
    return RoutedTransferReport(requestId: 'retry', receipts: receipts);
  }

  /// Освобождает ресурсы сервиса.
  Future<void> dispose() async {
    _disposed = true;
    for (final gate in _pauseGates.values) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
    _pauseGates.clear();
    for (final signal in _jobSignals.values) {
      if (!signal.isCompleted) {
        signal.complete();
      }
    }
    _jobSignals.clear();
    if (!_updatesController.isClosed) {
      await _updatesController.close();
    }
  }
}
