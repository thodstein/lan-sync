/// Движок дельта-синхронизации LAN Sync.
///
/// Отвечает за обмен манифестами, соблюдение направлений, контроль батареи и
/// свободного места, раскладку файлов на ПК, локальную корзину версий,
/// разрешение конфликтов, дедупликацию по SHA-256 и вызовы syncNow/pause/resume.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/rules/device_sync_overrides.dart';
import '../../core/rules/rules_engine.dart';
import '../../core/utils/device_conditions.dart';
import '../../core/utils/native_bridge.dart';
import '../../core/utils/path_sanitizer.dart';
import '../../network/discovery/discovery_service.dart';
import '../../network/transport/file_transfer.dart';
import '../../network/transport/peer_lookup.dart';
import '../../network/transport/protocol.dart';
import '../../network/transport/rate_limiter.dart';
import '../../network/transport/secure_connection.dart';
import '../../network/transport/transfer_tuning.dart';
import '../../network/transport/transport_client.dart';
import '../../network/transport/transport_server.dart';
import '../../vault/contacts/contacts_sync_service.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../chat/lan_chat_service.dart';
import '../chat/video_call_service.dart';
import '../chat/voice_call_service.dart';
import '../clipboard/lan_clipboard_service.dart';
import '../device/device_control_service.dart';
import '../notifications/notification_mirror_service.dart';
import '../scanner/file_scanner.dart';

part 'sync_engine_rpc.dart';
part 'sync_engine_remote.dart';
part 'sync_engine_trash.dart';
part 'sync_engine_share.dart';

/// Исключение движка синхронизации.
class SyncException implements Exception {
  const SyncException(this.message);

  final String message;

  @override
  String toString() => 'SyncException: $message';
}

class _ConnectionSession {
  const _ConnectionSession({
    required this.connection,
    this.host,
    this.port,
    this.reused = false,
  });

  final SecureConnection connection;
  final String? host;
  final int? port;
  final bool reused;
}

class _PeerConnectResult {
  const _PeerConnectResult({required this.endpoint, this.session, this.error});

  final DiscoveredPeer endpoint;
  final _ConnectionSession? session;
  final Object? error;
}

class _IncomingChatUpload {
  const _IncomingChatUpload({
    required this.future,
    required this.messageId,
    required this.senderName,
    required this.fileName,
    required this.connection,
  });

  final Future<ReceivedFile> future;
  final String messageId;
  final String senderName;
  final String fileName;
  final SecureConnection connection;
}

class _IncomingClipboardUpload {
  const _IncomingClipboardUpload({
    required this.future,
    required this.control,
    required this.kind,
    required this.fileName,
    required this.mime,
    required this.sha256,
    required this.size,
    required this.senderName,
    required this.connection,
    required this.targetPath,
    this.batchId,
    this.batchIndex,
    this.batchTotal,
  });

  final Future<ReceivedFile> future;
  final TransferControl control;
  final String kind;
  final String fileName;
  final String mime;
  final String sha256;
  final int size;
  final String senderName;
  final SecureConnection connection;
  final String targetPath;
  final String? batchId;
  final int? batchIndex;
  final int? batchTotal;
}

class _IncomingUpload {
  const _IncomingUpload({
    required this.future,
    required this.absolutePath,
    required this.indexRelativePath,
    required this.originalRelativePath,
    required this.category,
    required this.sha256,
    required this.size,
    required this.modifiedAt,
    required this.senderName,
    required this.connection,
  });

  final Future<ReceivedFile> future;
  final String absolutePath;
  final String indexRelativePath;
  final String originalRelativePath;
  final FileCategory category;
  final String sha256;
  final int size;
  final DateTime modifiedAt;
  final String senderName;
  final SecureConnection connection;
}

enum _PlanAction { pull, overwrite, conflict, deleteLocal }

class _PlanItem {
  const _PlanItem({
    required this.action,
    required this.entry,
    required this.existingRow,
    required this.targetAbsolutePath,
    required this.indexRelativePath,
    required this.category,
    this.originalRelativePath,
  });

  final _PlanAction action;
  final ManifestEntry entry;
  final FileIndexEntry? existingRow;
  final String targetAbsolutePath;
  final String indexRelativePath;
  final FileCategory category;
  final String? originalRelativePath;
}

class _ReceivePlan {
  const _ReceivePlan({
    required this.items,
    required this.confirmSyncedRowIds,
    required this.totalBytes,
    required this.skippedVideos,
    this.skippedOversized = 0,
    this.skippedByRules = 0,
  });

  final List<_PlanItem> items;
  final List<int> confirmSyncedRowIds;
  final int totalBytes;
  final int skippedVideos;
  final int skippedOversized;
  final int skippedByRules;
}

class _TargetPath {
  const _TargetPath({
    required this.absolutePath,
    required this.indexRelativePath,
  });

  final String absolutePath;
  final String indexRelativePath;
}

class _BatteryGate {
  const _BatteryGate({
    required this.pauseAll,
    required this.allowVideos,
    this.message,
  });

  final bool pauseAll;
  final bool allowVideos;
  final String? message;
}

class _SyncOutcome {
  EnginePhase phase = EnginePhase.idle;
  String? reason;
  int pulled = 0;
  int deleted = 0;
  int conflicts = 0;
  int skippedVideos = 0;
  int skippedOversized = 0;
  int skippedByRules = 0;
  bool cancelled = false;
  final List<String> errors = <String>[];
}

/// Движок синхронизации.
class SyncEngine {
  SyncEngine({
    required AppDatabase db,
    required CryptoService crypto,
    required FileScanner scanner,
    required TransportServer server,
    required TransportClient client,
    required DiscoveryService discovery,
    required String localName,
    required String localPlatform,
    bool? localIsPcOverride,
    PowerInfoProvider? powerInfo,
    DiskSpaceService? diskSpace,
    DateTime Function()? clock,
    Future<Directory?> Function()? downloadsDirProvider,
    this.transferIdleTimeout = const Duration(minutes: 5),
    this.transferWatchdogInterval = const Duration(seconds: 15),
    this.syncCycleIdleTimeout = const Duration(minutes: 15),
  }) : _db = db,
       _crypto = crypto,
       _scanner = scanner,
       _server = server,
       _client = client,
       _discovery = discovery,
       _localName = localName,
       _localPlatform = localPlatform,
       _localIsPc = localIsPcOverride ?? Platform.isWindows,
       _power = powerInfo ?? BatteryPowerInfoProvider(),
       _diskSpace = diskSpace ?? DiskSpaceService(),
       _downloadsDirProvider = downloadsDirProvider,
       _clock = clock ?? DateTime.now;

  /// Тайм-аут отсутствия прогресса активной передачи (watchdog).
  final Duration transferIdleTimeout;

  /// Интервал опроса watchdog (таймер цикла/передач).
  final Duration transferWatchdogInterval;

  /// Тайм-аут отсутствия прогресса всего цикла синхронизации (скан,
  /// подключение, манифест, Vault и т.п.).
  final Duration syncCycleIdleTimeout;

  final AppDatabase _db;
  final CryptoService _crypto;
  final FileScanner _scanner;
  final TransportServer _server;
  final TransportClient _client;
  final DiscoveryService _discovery;
  final String _localName;
  final String _localPlatform;
  final bool _localIsPc;
  final PowerInfoProvider _power;
  final DiskSpaceService _diskSpace;
  final Future<Directory?> Function()? _downloadsDirProvider;
  final DateTime Function() _clock;

  PasswordVaultService? _passwordVault;
  ContactsSyncService? _contactsSync;
  LanClipboardService? _clipboardService;
  LanChatService? _chatService;
  NotificationMirrorService? _notificationMirror;
  DeviceControlService? _deviceControl;
  VoiceCallService? _voiceCallService;
  VideoCallService? _videoCallService;

  final StreamController<SyncEngineSnapshot> _stateController =
      StreamController<SyncEngineSnapshot>.broadcast();
  final StreamController<List<TransferRecord>> _transfersController =
      StreamController<List<TransferRecord>>.broadcast();
  final List<TransferRecord> _transfers = <TransferRecord>[];
  final Map<String, TransferControl> _transferControls =
      <String, TransferControl>{};
  final Map<SecureConnection, Map<String, TransferControl>> _pullControls =
      <SecureConnection, Map<String, TransferControl>>{};
  final Map<TransferControl, DateTime> _controlActivityAt =
      <TransferControl, DateTime>{};
  final Map<String, SecureConnection> _transferConnections =
      <String, SecureConnection>{};
  final Set<TransferControl> _watchdogReportedControls =
      Set<TransferControl>.identity();
  final Map<TransferControl, Timer> _watchdogCloseTimers =
      <TransferControl, Timer>{};
  final Map<String, DateTime> _lastTransferPersistAt = <String, DateTime>{};
  final Map<String, _IncomingUpload> _incomingUploads =
      <String, _IncomingUpload>{};
  final Map<String, _IncomingChatUpload> _incomingChatUploads =
      <String, _IncomingChatUpload>{};
  final Map<String, _IncomingClipboardUpload> _incomingClipboardUploads =
      <String, _IncomingClipboardUpload>{};
  static const int _maxTransferHistory = 150;
  bool _historyLoaded = false;
  bool _cancelRequested = false;
  bool _watchdogAbort = false;
  String? _watchdogAbortReason;
  bool _stalledInCycle = false;
  String? _stallReason;
  bool _cycleWatchdogActive = false;
  DateTime? _lastCycleProgressAt;
  Timer? _watchdogTimer;
  bool _watchdogCheckRunning = false;

  /// Сглаженная оценка скорости транспорта (байт/с) для адаптивного чанка.
  double _measuredSpeedBytesPerSec = 0;
  SyncEngineSnapshot _snapshot = const SyncEngineSnapshot();
  final Set<SecureConnection> _attachedConnections = <SecureConnection>{};
  final Set<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>{};

  StreamSubscription<SecureConnection>? _serverConnectionSubscription;
  bool _initialized = false;
  bool _disposed = false;
  bool _paused = false;
  Completer<void>? _resumeCompleter;
  Completer<void> _pauseAbortCompleter = Completer<void>();
  Future<void>? _activeSync;
  SecureConnection? _lastActiveConnection;

  /// Поток снимков состояния для UI.
  Stream<SyncEngineSnapshot> get stateStream => _stateController.stream;

  /// Текущее состояние движка.
  SyncEngineSnapshot get snapshot => _snapshot;

  /// История и активные передачи центра передач (новые первыми).
  List<TransferRecord> get transfers =>
      List<TransferRecord>.unmodifiable(_transfers.reversed);

  /// Поток обновлений центра передач.
  Stream<List<TransferRecord>> get transfersStream =>
      _transfersController.stream;

  bool get isPaused => _paused;
  bool get isSyncing => _activeSync != null;

  // ---------------------------------------------------------------------------
  // Watchdog и учёт активности передач
  // ---------------------------------------------------------------------------

  /// Регистрирует управляющий control активной передачи во внутренних картах
  /// и запускает/поддерживает таймер watchdog.
  void _registerTransferControl(
    String transferId,
    TransferControl control, {
    SecureConnection? connection,
  }) {
    _transferControls[transferId] = control;
    if (connection != null) {
      _transferConnections[transferId] = connection;
    }
    _controlActivityAt[control] = _clock();
    _syncWatchdogTimer();
  }

  void _unregisterTransferControl(String transferId, TransferControl control) {
    if (identical(_transferControls[transferId], control)) {
      _transferControls.remove(transferId);
    }
    _transferConnections.remove(transferId);
    _controlActivityAt.remove(control);
    _watchdogCloseTimers.remove(control)?.cancel();
    _watchdogReportedControls.remove(control);
    _lastTransferPersistAt.remove(transferId);
    _syncWatchdogTimer();
  }

  void _registerPullControl(
    SecureConnection connection,
    String transferId,
    TransferControl control,
  ) {
    final existing = _pullControls.putIfAbsent(
      connection,
      () => <String, TransferControl>{},
    )[transferId];
    if (existing != null && !identical(existing, control)) {
      existing.cancel(reason: 'Передача перезапущена получателем');
      _controlActivityAt.remove(existing);
      _watchdogCloseTimers.remove(existing)?.cancel();
      _watchdogReportedControls.remove(existing);
    }
    _pullControls.putIfAbsent(
      connection,
      () => <String, TransferControl>{},
    )[transferId] = control;
    _controlActivityAt[control] = _clock();
    _syncWatchdogTimer();
  }

  void _unregisterPullControl(
    SecureConnection connection,
    String transferId,
    TransferControl control,
  ) {
    final perConnection = _pullControls[connection];
    if (perConnection != null &&
        identical(perConnection[transferId], control)) {
      perConnection.remove(transferId);
      if (perConnection.isEmpty) {
        _pullControls.remove(connection);
      }
    }
    _controlActivityAt.remove(control);
    _watchdogCloseTimers.remove(control)?.cancel();
    _watchdogReportedControls.remove(control);
    _syncWatchdogTimer();
  }

  void _cancelPullControlsForConnection(
    SecureConnection connection, {
    String? reason,
    bool timedOut = false,
  }) {
    final perConnection = _pullControls.remove(connection);
    if (perConnection == null) {
      return;
    }
    for (final control in perConnection.values) {
      control.cancel(reason: reason, timedOut: timedOut);
      _controlActivityAt.remove(control);
      _watchdogCloseTimers.remove(control)?.cancel();
      _watchdogReportedControls.remove(control);
    }
    _syncWatchdogTimer();
  }

  Iterable<TransferControl> get _allPullControlValues sync* {
    for (final perConnection in _pullControls.values) {
      yield* perConnection.values;
    }
  }

  void _markControlActivity(TransferControl control) {
    if (_controlActivityAt.containsKey(control)) {
      _controlActivityAt[control] = _clock();
    }
  }

  void _markCycleProgress([DateTime? now]) {
    _lastCycleProgressAt = now ?? _clock();
  }

  void _syncWatchdogTimer() {
    if (_disposed) {
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
      return;
    }
    final hasTransfers =
        _transferControls.isNotEmpty ||
        _pullControls.values.any((map) => map.isNotEmpty);
    final needed = _cycleWatchdogActive || hasTransfers;
    if (!needed || transferWatchdogInterval <= Duration.zero) {
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
      return;
    }
    if (_watchdogTimer != null) {
      return;
    }
    _watchdogTimer = Timer.periodic(transferWatchdogInterval, (_) {
      unawaited(runWatchdogCheck());
    });
  }

  void _beginWatchdogCycle() {
    _watchdogAbort = false;
    _watchdogAbortReason = null;
    _stalledInCycle = false;
    _stallReason = null;
    _cycleWatchdogActive = true;
    _lastCycleProgressAt = _clock();
    _snapshot = _snapshot.copyWith(stalled: false, stallReason: null);
    _syncWatchdogTimer();
  }

  void _endWatchdogCycle() {
    _cycleWatchdogActive = false;
    for (final timer in _watchdogCloseTimers.values.toList(growable: false)) {
      timer.cancel();
    }
    _watchdogCloseTimers.clear();
    _syncWatchdogTimer();
  }

  Future<void> _closeConnectionForWatchdog(
    SecureConnection? connection,
    String reason,
  ) async {
    final targets = <SecureConnection>{?connection, ?_lastActiveConnection};
    for (final target in targets) {
      if (!target.isClosed) {
        try {
          await target.close(reason: reason);
        } catch (_) {
          // Соединение уже закрыто.
        }
      }
    }
  }

  Future<bool> _tripStalledTransfer({
    required TransferControl control,
    required SecureConnection? connection,
    required String? recordId,
    required DateTime now,
  }) async {
    if (control.isCancelled || _watchdogReportedControls.contains(control)) {
      return false;
    }
    final record = recordId == null ? null : _findTransfer(recordId);
    final fileName =
        record?.fileName ?? _snapshot.currentFile ?? 'передача файла';
    final message =
        'Таймаут передачи: нет прогресса ${_formatDuration(transferIdleTimeout)} ($fileName)';
    control.cancel(reason: message, timedOut: true);
    _watchdogReportedControls.add(control);
    _stalledInCycle = true;
    _stallReason = message;
    if (record != null) {
      _updateTransfer(
        record.id,
        (current) => current.copyWith(
          status: TransferRecordStatus.failed,
          paused: false,
          speedBytesPerSecond: 0,
          updatedAt: now,
          error: message,
        ),
      );
    }
    _emit(
      _snapshot.copyWith(
        phase: _cycleWatchdogActive || record != null
            ? EnginePhase.error
            : _snapshot.phase,
        speedBytesPerSecond: 0,
        paused: _paused,
        lastError: message,
        lastProgressAt: _lastCycleProgressAt,
        stalled: true,
        stallReason: message,
      ),
    );
    // Даём worker'у шанс завершиться после отмены control; если передача
    // действительно зависла в RPC/сокете, по истечении grace-интервала
    // закрываем соединение, чтобы разбудить pending request.
    _scheduleWatchdogConnectionClose(control, connection, message);
    final category = record?.category.name ?? 'system';
    final direction = record == null
        ? 'pull'
        : (record.incoming ? 'receive' : 'upload');
    await _log(
      category: category,
      fileName: fileName,
      direction: direction,
      status: SyncLogStatus.error.name,
      message: message,
    );
    return true;
  }

  void _scheduleWatchdogConnectionClose(
    TransferControl control,
    SecureConnection? connection,
    String reason,
  ) {
    _watchdogCloseTimers.remove(control)?.cancel();
    final target = connection ?? _lastActiveConnection;
    if (target == null || target.isClosed) {
      return;
    }
    _watchdogCloseTimers[control] = Timer(
      const Duration(milliseconds: 400),
      () {
        _watchdogCloseTimers.remove(control);
        if (_disposed) {
          return;
        }
        final stillActive =
            _transferControls.values.any((c) => identical(c, control)) ||
            _allPullControlValues.any((c) => identical(c, control));
        if (stillActive) {
          unawaited(_closeConnectionForWatchdog(target, reason));
        }
      },
    );
  }

  /// Фиксирует тайм-аут передачи в записи центра передач и в исходе цикла.
  bool _recordTimedOutTransfer(
    String transferId,
    String fileName,
    TransferControl control,
    _SyncOutcome outcome,
  ) {
    if (!control.isTimedOut) {
      return false;
    }
    final message = control.cancelReason ?? 'Таймаут передачи: нет прогресса';
    _updateTransfer(
      transferId,
      (current) => current.copyWith(
        status: TransferRecordStatus.failed,
        paused: false,
        speedBytesPerSecond: 0,
        updatedAt: _clock(),
        error: message,
      ),
    );
    if (!outcome.errors.any((item) => item.contains(message))) {
      outcome.errors.add(message);
    }
    outcome.phase = EnginePhase.error;
    return true;
  }

  /// Проверяет тайм-ауты watchdog. Возвращает true, если сработал хотя бы один
  /// тайм-аут. [now] позволяет детерминированно проверять в тестах.
  Future<bool> runWatchdogCheck([DateTime? now]) async {
    if (_disposed || _watchdogCheckRunning) {
      return false;
    }
    final checkNow = now ?? _clock();
    if (_paused) {
      // Время паузы не считается простоем.
      _lastCycleProgressAt = checkNow;
      for (final control in _controlActivityAt.keys.toList(growable: false)) {
        _controlActivityAt[control] = checkNow;
      }
      return false;
    }
    _watchdogCheckRunning = true;
    var tripped = false;
    try {
      if (transferIdleTimeout > Duration.zero) {
        final candidates =
            <
              ({
                String? recordId,
                TransferControl control,
                SecureConnection? connection,
              })
            >[];
        for (final entry in _transferControls.entries.toList(growable: false)) {
          candidates.add((
            recordId: entry.key,
            control: entry.value,
            connection:
                _transferConnections[entry.key] ?? _lastActiveConnection,
          ));
        }
        for (final entry in _pullControls.entries.toList(growable: false)) {
          for (final item in entry.value.entries.toList(growable: false)) {
            candidates.add((
              recordId: null,
              control: item.value,
              connection: entry.key,
            ));
          }
        }
        for (final candidate in candidates) {
          final control = candidate.control;
          if (control.isCancelled ||
              _watchdogReportedControls.contains(control)) {
            continue;
          }
          if (control.isPaused) {
            _controlActivityAt[control] = checkNow;
            continue;
          }
          final last = _controlActivityAt[control] ?? checkNow;
          if (checkNow.difference(last) < transferIdleTimeout) {
            continue;
          }
          final didTrip = await _tripStalledTransfer(
            control: control,
            connection: candidate.connection,
            recordId: candidate.recordId,
            now: checkNow,
          );
          if (didTrip) {
            tripped = true;
          }
        }
      }
      final hasPausedTransfer =
          _transferControls.values.any(
            (control) => !control.isCancelled && control.isPaused,
          ) ||
          _allPullControlValues.any(
            (control) => !control.isCancelled && control.isPaused,
          );
      if (hasPausedTransfer) {
        // Пауза отдельной передачи не должна приводить к таймауту цикла.
        _lastCycleProgressAt = checkNow;
      }
      if (!tripped &&
          !hasPausedTransfer &&
          _cycleWatchdogActive &&
          syncCycleIdleTimeout > Duration.zero &&
          !_watchdogAbort) {
        final lastProgress = _lastCycleProgressAt ?? checkNow;
        if (checkNow.difference(lastProgress) >= syncCycleIdleTimeout) {
          final message =
              'Таймаут синхронизации: нет прогресса ${_formatDuration(syncCycleIdleTimeout)}';
          _watchdogAbort = true;
          _watchdogAbortReason = message;
          _stalledInCycle = true;
          _stallReason = message;
          _signalPauseAbort();
          final controls = <TransferControl>[
            ..._transferControls.values,
            ..._allPullControlValues,
          ];
          for (final control in controls) {
            control.cancel(reason: message, timedOut: true);
            _watchdogReportedControls.add(control);
            _controlActivityAt.remove(control);
          }
          _emit(
            _snapshot.copyWith(
              phase: EnginePhase.error,
              speedBytesPerSecond: 0,
              currentFile: null,
              currentCategory: null,
              paused: _paused,
              lastError: message,
              lastProgressAt: _lastCycleProgressAt,
              stalled: true,
              stallReason: message,
            ),
          );
          await _log(
            category: 'system',
            fileName: _snapshot.peerName ?? 'Синхронизация',
            direction: 'local',
            status: SyncLogStatus.error.name,
            message: message,
          );
          await _closeConnectionForWatchdog(_lastActiveConnection, message);
          tripped = true;
        }
      }
      return tripped;
    } finally {
      _watchdogCheckRunning = false;
    }
  }

  void _emitTransfers() {
    if (!_disposed && !_transfersController.isClosed) {
      _transfersController.add(
        List<TransferRecord>.unmodifiable(_transfers.reversed),
      );
    }
  }

  void _upsertTransfer(TransferRecord record, {bool persist = true}) {
    final index = _transfers.indexWhere((item) => item.id == record.id);
    if (index >= 0) {
      _transfers[index] = record;
    } else {
      _transfers.add(record);
      if (_transfers.length > _maxTransferHistory) {
        _transfers.removeRange(0, _transfers.length - _maxTransferHistory);
        unawaited(_pruneTransferHistorySafely());
      }
    }
    _emitTransfers();
    if (persist) {
      _scheduleTransferPersist(record, force: true);
    }
  }

  void _updateTransfer(
    String id,
    TransferRecord Function(TransferRecord) update, {
    bool persist = true,
  }) {
    final index = _transfers.indexWhere((item) => item.id == id);
    if (index < 0) {
      return;
    }
    final record = update(_transfers[index]);
    if (record.status == TransferRecordStatus.active &&
        record.speedBytesPerSecond > 0 &&
        record.speedBytesPerSecond.isFinite) {
      final speed = record.speedBytesPerSecond;
      _measuredSpeedBytesPerSec = _measuredSpeedBytesPerSec <= 0
          ? speed
          : (_measuredSpeedBytesPerSec * 0.8 + speed * 0.2);
    }
    _transfers[index] = record;
    _emitTransfers();
    if (persist) {
      final force =
          record.status != TransferRecordStatus.active || record.paused;
      _scheduleTransferPersist(record, force: force);
    }
  }

  /// Адаптивный размер чанка для приёма файла размера [fileSize]:
  /// при известной скорости транспорта стремится к ~0,5 с на чанк,
  /// ограничиваясь [minTransferChunkSize]..[maxTransferChunkSize].
  int _adaptiveReceiveChunkSize(int fileSize) {
    const fallbackSpeed = 4 * 1024 * 1024.0;
    final speed = _measuredSpeedBytesPerSec > 0
        ? _measuredSpeedBytesPerSec
        : fallbackSpeed;
    return adaptiveTransferChunkSize(
      fileSize: fileSize,
      speedBytesPerSec: speed,
    );
  }

  /// Планирует сохранение записи передачи в историю БД (с троттлингом
  /// частых обновлений прогресса; финальные статусы пишутся сразу).
  void _scheduleTransferPersist(TransferRecord record, {bool force = false}) {
    final now = _clock();
    if (!force) {
      final last = _lastTransferPersistAt[record.id];
      if (last != null &&
          now.difference(last) < const Duration(milliseconds: 500)) {
        return;
      }
    }
    _lastTransferPersistAt[record.id] = now;
    unawaited(_persistTransfer(record));
  }

  Future<void> _persistTransfer(TransferRecord record) async {
    try {
      await _db.upsertTransferHistory(
        TransferHistoryCompanion(
          id: Value(record.id),
          peerId: Value(record.peerId),
          peerName: Value(record.peerName),
          fileName: Value(record.fileName),
          category: Value(record.category.name),
          receivedBytes: Value(record.receivedBytes),
          totalBytes: Value(record.totalBytes),
          incoming: Value(record.incoming),
          status: Value(record.status.name),
          error: Value(record.error),
          sha256: Value(record.sha256),
          localPath: Value(record.localPath),
          remoteRelativePath: Value(record.remoteRelativePath),
          startedAt: Value(record.startedAt),
          updatedAt: Value(record.updatedAt),
        ),
      );
    } catch (_) {
      // Ошибка записи истории не должна прерывать передачу.
    }
  }

  Future<void> _pruneTransferHistorySafely() async {
    try {
      await _db.pruneTransferHistory(keep: _maxTransferHistory);
    } catch (_) {
      // Некритично: история подрежется при следующем запуске.
    }
  }

  /// Загружает историю передач из БД один раз при инициализации движка.
  Future<void> _loadTransferHistory() async {
    if (_historyLoaded) {
      return;
    }
    _historyLoaded = true;
    try {
      final rows = await _db.getTransferHistory(limit: _maxTransferHistory);
      // rows отсортированы от новых к старым; движок хранит старые в начале.
      for (final row in rows.reversed) {
        if (_transfers.any((item) => item.id == row.id)) {
          continue;
        }
        final storedStatus = TransferRecordStatusX.parse(row.status);
        var status = storedStatus;
        var error = row.error;
        if (status == TransferRecordStatus.active) {
          status = TransferRecordStatus.failed;
          error = 'Передача прервана перезапуском приложения';
        }
        final record = TransferRecord(
          id: row.id,
          peerId: row.peerId,
          peerName: row.peerName,
          fileName: row.fileName,
          category: fileCategoryFromWire(row.category),
          receivedBytes: row.receivedBytes,
          totalBytes: row.totalBytes,
          speedBytesPerSecond: 0,
          incoming: row.incoming,
          startedAt: row.startedAt,
          updatedAt: row.updatedAt,
          status: status,
          error: error,
          localPath: row.localPath,
          sha256: row.sha256,
          remoteRelativePath: row.remoteRelativePath,
          paused: false,
        );
        _transfers.add(record);
        if (storedStatus == TransferRecordStatus.active) {
          unawaited(_persistTransfer(record));
        }
      }
      _emitTransfers();
      await _db.pruneTransferHistory(keep: _maxTransferHistory);
    } catch (_) {
      // Ошибка чтения истории не должна блокировать запуск движка.
    }
  }

  TransferRecord? _findTransfer(String id) {
    for (final item in _transfers) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  Future<TransferRecord?> _loadTransferFromDb(String id) async {
    try {
      final rows = await _db.getTransferHistory(limit: _maxTransferHistory);
      for (final row in rows) {
        if (row.id != id) {
          continue;
        }
        return TransferRecord(
          id: row.id,
          peerId: row.peerId,
          peerName: row.peerName,
          fileName: row.fileName,
          category: fileCategoryFromWire(row.category),
          receivedBytes: row.receivedBytes,
          totalBytes: row.totalBytes,
          speedBytesPerSecond: 0,
          incoming: row.incoming,
          startedAt: row.startedAt,
          updatedAt: row.updatedAt,
          status: TransferRecordStatusX.parse(row.status),
          error: row.error,
          localPath: row.localPath,
          sha256: row.sha256,
          remoteRelativePath: row.remoteRelativePath,
          paused: false,
        );
      }
    } catch (_) {
      // Не удалось прочитать историю — запись считается отсутствующей.
    }
    return null;
  }

  /// Ставит конкретную активную передачу на паузу.
  Future<bool> pauseTransfer(String id) async {
    final control = _transferControls[id];
    if (control == null) {
      return false;
    }
    final record = _findTransfer(id);
    if (record == null ||
        record.status != TransferRecordStatus.active ||
        record.paused) {
      return false;
    }
    control.pause();
    _updateTransfer(
      id,
      (current) => current.copyWith(
        paused: true,
        speedBytesPerSecond: 0,
        status: TransferRecordStatus.active,
        updatedAt: _clock(),
      ),
    );
    return true;
  }

  /// Возобновляет приостановленную передачу.
  Future<bool> resumeTransfer(String id) async {
    final control = _transferControls[id];
    if (control == null) {
      return false;
    }
    final record = _findTransfer(id);
    if (record == null || !record.paused) {
      return false;
    }
    control.resume();
    _updateTransfer(
      id,
      (current) => current.copyWith(paused: false, updatedAt: _clock()),
    );
    return true;
  }

  /// Отменяет конкретную передачу (активную или ожидающую в очереди).
  Future<bool> cancelTransfer(String id) async {
    final control = _transferControls[id];
    final record = _findTransfer(id);
    if (control != null) {
      control.cancel();
      _updateTransfer(
        id,
        (current) => current.copyWith(
          status: TransferRecordStatus.cancelled,
          paused: false,
          speedBytesPerSecond: 0,
          error: 'Отменено пользователем',
          updatedAt: _clock(),
        ),
      );
      return true;
    }
    if (record != null && record.status == TransferRecordStatus.active) {
      _updateTransfer(
        id,
        (current) => current.copyWith(
          status: TransferRecordStatus.cancelled,
          paused: false,
          speedBytesPerSecond: 0,
          error: 'Отменено пользователем',
          updatedAt: _clock(),
        ),
      );
      return true;
    }
    return false;
  }

  /// Повторяет неудавшуюся или отменённую передачу. Если известен удалённый
  /// путь и параметры файла — выполняет точечную передачу (скачивание или
  /// загрузку) без полной синхронизации; иначе запускает синхронизацию с тем
  /// же устройством.
  Future<bool> retryTransfer(String id) async {
    var record = _findTransfer(id);
    record ??= await _loadTransferFromDb(id);
    if (record == null) {
      return false;
    }
    if (record.status != TransferRecordStatus.failed &&
        record.status != TransferRecordStatus.cancelled) {
      return false;
    }
    if (record.peerId.isEmpty || _activeSync != null) {
      return false;
    }
    final peerId = record.peerId;
    final remotePath = record.remoteRelativePath.trim();
    if (remotePath.isNotEmpty) {
      if (record.incoming && record.sha256.isNotEmpty) {
        final entry = RemoteFileEntry(
          relativePath: remotePath,
          category: record.category,
          size: record.totalBytes,
          modifiedAt: record.updatedAt,
          sha256: record.sha256,
        );
        unawaited(
          _logRetryFailure(downloadRemoteFile(entry, peerId: peerId), record),
        );
        return true;
      }
      if (!record.incoming && record.localPath.isNotEmpty) {
        var localExists = false;
        try {
          localExists = await File(record.localPath).exists();
        } catch (_) {
          localExists = false;
        }
        if (localExists) {
          unawaited(
            _logRetryFailure(
              uploadFileToRemote(
                localPath: record.localPath,
                peerId: peerId,
                category: record.category,
              ),
              record,
            ),
          );
          return true;
        }
      }
    }
    unawaited(syncNow(peerId: peerId));
    return true;
  }

  /// Логирует ошибку фоновой точечной передачи при повторе, не пробрасывая её.
  Future<void> _logRetryFailure(
    Future<Object?> future,
    TransferRecord record,
  ) async {
    try {
      await future;
    } catch (error) {
      await _log(
        category: record.category.name,
        fileName: record.fileName,
        direction: 'retry',
        status: SyncLogStatus.error.name,
        message: 'Ошибка повтора передачи «${record.fileName}»: $error',
      );
    }
  }

  /// Очищает завершённые/ошибочные/отменённые передачи в памяти и БД.
  Future<int> clearFinishedTransfers() async {
    final before = _transfers.length;
    _transfers.removeWhere(
      (item) => item.status != TransferRecordStatus.active,
    );
    for (final id in _lastTransferPersistAt.keys.toList(growable: false)) {
      if (_findTransfer(id) == null) {
        _lastTransferPersistAt.remove(id);
      }
    }
    final removedFromList = before - _transfers.length;
    _emitTransfers();
    var removedFromDb = 0;
    try {
      removedFromDb = await _db.clearFinishedTransferHistory();
    } catch (_) {}
    return removedFromDb > 0 ? removedFromDb : removedFromList;
  }

  /// Полностью очищает историю передач (память и БД).
  Future<void> clearTransferHistory() async {
    _transfers.clear();
    _lastTransferPersistAt.clear();
    _emitTransfers();
    try {
      await _db.clearTransferHistory();
    } catch (_) {}
  }

  void _markTransferCancelled(String id) {
    _updateTransfer(
      id,
      (current) => current.copyWith(
        status: TransferRecordStatus.cancelled,
        paused: false,
        speedBytesPerSecond: 0,
        updatedAt: _clock(),
        error: 'Отменено пользователем',
      ),
    );
  }

  /// Обновляет запись передачи при отмене/тайм-ауте control. Возвращает true,
  /// если запись уже обработана (тайм-аут => failed, обычная отмена => cancelled).
  bool _handleTransferControlTermination(
    String transferId,
    TransferControl control,
  ) {
    if (control.isTimedOut) {
      final message = control.cancelReason ?? 'Таймаут передачи: нет прогресса';
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          status: TransferRecordStatus.failed,
          paused: false,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: message,
        ),
      );
      return true;
    }
    if (control.isCancelled) {
      _markTransferCancelled(transferId);
      return true;
    }
    return false;
  }

  /// Отменяет текущую синхронизацию (активный файл прерывается, .part
  /// сохраняется для докачки при следующем запуске).
  Future<void> cancelCurrentSync() async {
    _cancelRequested = true;
    _signalPauseAbort();
    for (final control in _transferControls.values) {
      control.cancel();
    }
    for (final perConnection in _pullControls.values) {
      for (final control in perConnection.values) {
        control.cancel(reason: 'Синхронизация отменена пользователем');
      }
    }
    for (final timer in _watchdogCloseTimers.values.toList(growable: false)) {
      timer.cancel();
    }
    _watchdogCloseTimers.clear();
    _stalledInCycle = false;
    _stallReason = null;
    final active = _transfers
        .where((item) => item.status == TransferRecordStatus.active)
        .toList(growable: false);
    for (final record in active) {
      _upsertTransfer(
        record.copyWith(
          status: TransferRecordStatus.cancelled,
          paused: false,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: 'Отменено пользователем',
        ),
      );
    }
    _emit(
      _snapshot.copyWith(
        phase: EnginePhase.idle,
        speedBytesPerSecond: 0,
        currentFile: null,
        currentCategory: null,
        pauseReason: 'Синхронизация отменена пользователем',
        lastError: null,
        paused: _paused,
        stalled: false,
        stallReason: null,
      ),
    );
    final connection = _lastActiveConnection;
    if (connection != null && !connection.isClosed) {
      try {
        await connection.close(reason: 'cancelled');
      } catch (_) {
        // Соединение уже закрыто.
      }
    }
    final runningSync = _activeSync;
    if (runningSync != null && !_disposed) {
      try {
        await runningSync.timeout(const Duration(seconds: 5));
      } catch (_) {
        // Цикл завершится сам после закрытия соединения/отмены control.
      }
      if (identical(_activeSync, runningSync)) {
        _activeSync = null;
      }
    }
  }

  /// Сканер файлов (используется координатором автосинхронизации для watcher).
  FileScanner get scanner => _scanner;

  /// Последнее использованное защищённое соединение (для LAN Clipboard и диагностики).
  SecureConnection? get activeConnection {
    final last = _lastActiveConnection;
    if (last != null && !last.isClosed && last.isHandshakeComplete) {
      return last;
    }
    for (final connection in _attachedConnections) {
      if (!connection.isClosed && connection.isHandshakeComplete) {
        return connection;
      }
    }
    return null;
  }

  /// Список установленных защищённых соединений.
  List<SecureConnection> get activeConnections => _attachedConnections
      .where((c) => !c.isClosed && c.isHandshakeComplete)
      .toList(growable: false);

  /// Подключает сервисы хранилищ и буфера обмена (вызывается после их создания).
  void attachServices({
    PasswordVaultService? passwordVault,
    ContactsSyncService? contactsSync,
    LanClipboardService? clipboardService,
    LanChatService? chatService,
    NotificationMirrorService? notificationMirror,
    DeviceControlService? deviceControl,
    VoiceCallService? voiceCallService,
    VideoCallService? videoCallService,
  }) {
    _passwordVault = passwordVault ?? _passwordVault;
    _contactsSync = contactsSync ?? _contactsSync;
    _clipboardService = clipboardService ?? _clipboardService;
    _chatService = chatService ?? _chatService;
    _notificationMirror = notificationMirror ?? _notificationMirror;
    _deviceControl = deviceControl ?? _deviceControl;
    _voiceCallService = voiceCallService ?? _voiceCallService;
    _videoCallService = videoCallService ?? _videoCallService;
    _chatService?.attachConnectionProvider(_ensureServiceConnection);
    _chatService?.attachPeerConnectionProvider((peerId) async {
      try {
        return await _ensureServiceConnection(peerId: peerId);
      } catch (_) {
        return null;
      }
    });
    _chatService?.attachAttachmentUploader(_uploadChatAttachment);
    _notificationMirror?.attachConnectionProvider(_ensureServiceConnection);
    _deviceControl?.attachConnectionProvider(() => _ensureServiceConnection());
    _deviceControl?.attachPeerConnectionProvider((peerId) async {
      try {
        return await _ensureServiceConnection(peerId: peerId);
      } catch (_) {
        return null;
      }
    });
    final current = activeConnection;
    if (current != null) {
      _bindActiveConnection(current);
    }
  }

  void _bindActiveConnection(SecureConnection connection) {
    _lastActiveConnection = connection;
    _clipboardService?.setActiveConnection(connection);
    _chatService?.setActiveConnection(connection);
    _notificationMirror?.setActiveConnection(connection);
    _deviceControl?.setActiveConnection(connection);
    final chat = _chatService;
    if (chat != null) {
      // При появлении соединения отправляем накопленную очередь чата.
      unawaited(chat.flushPendingMessages());
    }
    unawaited(_autoProcessRemoteQueue(connection.remoteDeviceId));
  }

  /// Возвращает защищённое соединение с сопряжённым устройством (при
  /// необходимости устанавливает его) для LAN-чата, буфера и уведомлений.
  Future<SecureConnection> _ensureServiceConnection({String? peerId}) async {
    final existing = peerId == null || peerId.isEmpty
        ? activeConnection
        : _findConnectionForPeer(peerId);
    if (existing != null) {
      _bindActiveConnection(existing);
      return existing;
    }
    final session = await _obtainConnection(peerId: peerId);
    _bindActiveConnection(session.connection);
    return session.connection;
  }

  /// Публичный доступ к установлению соединения для сервисов (чат/проводник).
  Future<SecureConnection> ensureConnection({String? peerId}) =>
      _ensureServiceConnection(peerId: peerId);

  /// Подключает готовое E2EE-соединение, установленное через relay-туннель
  /// (вне LAN), и инициирует синхронизацию с этим устройством.
  void attachRelayConnection(SecureConnection connection) {
    _attachConnection(connection);
    final peerId = connection.remoteDeviceId;
    if (peerId == null || peerId.isEmpty) {
      return;
    }
    _bindActiveConnection(connection);
    if (_activeSync == null && !_paused) {
      unawaited(syncNow(peerId: peerId));
    }
  }

  /// Подписывается на новые соединения сервера и применяет лимит скорости.
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _serverConnectionSubscription = _server.connections.listen(
      _attachConnection,
    );
    for (final connection in _server.activeConnections) {
      if (connection.isHandshakeComplete && !connection.isClosed) {
        _attachConnection(connection);
      }
    }
    await reloadSettings();
    await _loadTransferHistory();
  }

  /// Перечитывает лимит скорости из настроек и применяет его к транспорту.
  Future<void> reloadSettings() async {
    final settings = await _db.getSettings();
    final limiter = settings.bandwidthLimitMbPerSec <= 0
        ? null
        : TokenBucketBandwidthLimiterAdapter(
            TokenBucketRateLimiter.fromMegabytesPerSecond(
              settings.bandwidthLimitMbPerSec,
            ),
          );
    _server.bandwidthLimiter = limiter;
    _client.bandwidthLimiter = limiter;
    for (final connection in _attachedConnections) {
      connection.bandwidthLimiter = limiter;
    }
  }

  /// Правила синхронизации с учётом per-device переопределений категорий.
  /// При пустом [peerId] возвращаются глобальные правила.
  Future<List<SyncRule>> _rulesForPeer(String? peerId) async {
    final rules = await _db.getRules();
    final deviceId = (peerId ?? '').trim();
    if (deviceId.isEmpty) {
      return rules;
    }
    final overrides = await DeviceSyncOverrides.load(_db);
    if (overrides.isEmpty) {
      return rules;
    }
    return DeviceSyncOverrides.applyToRules(rules, deviceId, overrides);
  }

  void _attachConnection(SecureConnection connection) {
    if (!_attachedConnections.add(connection)) {
      return;
    }
    final remotePeerId = connection.remoteDeviceId ?? connection.peer?.deviceId;
    connection.registerMethodHandler(
      'manifest_request',
      (params) => _handleManifestRequest(params, peerId: remotePeerId),
    );
    connection.registerMethodHandler(
      'file_pull',
      (params) => _handleFilePull(connection, params),
    );
    connection.registerMethodHandler('file_pull_cancel', (params) async {
      final transferId = _paramString(params, 'transferId');
      final control = _pullControls[connection]?[transferId];
      if (control == null) {
        return <String, dynamic>{'ok': true, 'cancelled': false};
      }
      control.cancel(reason: 'Передача отменена получателем');
      return <String, dynamic>{'ok': true, 'cancelled': true};
    });
    connection.registerMethodHandler('vault_snapshot', (params) async {
      final vault = _passwordVault;
      if (vault == null) {
        return <String, dynamic>{'initialized': false};
      }
      final rules = await _rulesForPeer(remotePeerId);
      final canSend = rules.any(
        (rule) =>
            rule.enabled &&
            rule.category == FileCategory.passwords.name &&
            SyncDirectionX.parse(rule.direction)
                .allowsSend(localIsPc: _localIsPc),
      );
      if (!canSend) {
        return <String, dynamic>{'initialized': false, 'blocked': true};
      }
      return vault.handleSnapshotRequest(params);
    });
    connection.registerMethodHandler('vault_apply', (params) async {
      final vault = _passwordVault;
      if (vault == null) {
        return <String, dynamic>{'applied': false};
      }
      final rules = await _rulesForPeer(remotePeerId);
      final canReceive = rules.any(
        (rule) =>
            rule.enabled &&
            rule.category == FileCategory.passwords.name &&
            SyncDirectionX.parse(rule.direction)
                .allowsReceive(localIsPc: _localIsPc),
      );
      if (!canReceive) {
        return <String, dynamic>{
          'applied': false,
          'error': 'Приём Vault запрещён правилами синхронизации',
        };
      }
      return vault.handleApplyRequest(params);
    });
    connection.registerMethodHandler('contacts_snapshot', (params) async {
      final contacts = _contactsSync;
      if (contacts == null) {
        return <String, dynamic>{'records': <Map<String, dynamic>>[]};
      }
      final rules = await _rulesForPeer(remotePeerId);
      final canSend = rules.any(
        (rule) =>
            rule.enabled &&
            rule.category == FileCategory.contacts.name &&
            SyncDirectionX.parse(rule.direction)
                .allowsSend(localIsPc: _localIsPc),
      );
      if (!canSend) {
        return <String, dynamic>{
          'records': <Map<String, dynamic>>[],
          'blocked': true,
        };
      }
      return contacts.handleSnapshotRequest(params);
    });
    connection.registerMethodHandler('contacts_apply', (params) async {
      final contacts = _contactsSync;
      if (contacts == null) {
        return <String, dynamic>{'applied': false};
      }
      final rules = await _rulesForPeer(remotePeerId);
      final canReceive = rules.any(
        (rule) =>
            rule.enabled &&
            rule.category == FileCategory.contacts.name &&
            SyncDirectionX.parse(rule.direction)
                .allowsReceive(localIsPc: _localIsPc),
      );
      if (!canReceive) {
        return <String, dynamic>{
          'applied': false,
          'error': 'Приём контактов запрещён правилами синхронизации',
        };
      }
      return contacts.handleApplyRequest(params);
    });
    connection.registerMethodHandler('clipboard_push', (params) async {
      final clipboard = _clipboardService;
      if (clipboard == null) {
        return <String, dynamic>{'ok': false};
      }
      await clipboard.handleIncomingPush(connection, params);
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler(
      'clipboard_file_begin',
      (params) => _handleClipboardFileBegin(connection, params),
    );
    connection.registerMethodHandler(
      'clipboard_file_finish',
      (params) => _handleClipboardFileFinish(connection, params),
    );
    connection.registerMethodHandler(
      'clipboard_file_abort',
      (params) => _handleClipboardFileAbort(params),
    );
    connection.registerMethodHandler('chat_push', (params) async {
      final chat = _chatService;
      if (chat == null) {
        return <String, dynamic>{'ok': false};
      }
      final message = await chat.handleIncomingPush(connection, params);
      return <String, dynamic>{'ok': true, 'id': message.id};
    });
    connection.registerMethodHandler('chat_delete', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingDelete(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_read', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingRead(params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_react', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingReaction(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_presence', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingPresence(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_edit', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingEdit(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_typing', (params) async {
      _chatService?.handleIncomingTyping(connection, params);
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_group_update', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingGroupUpdate(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_group_leave', (params) async {
      final chat = _chatService;
      if (chat != null) {
        await chat.handleIncomingGroupLeave(connection, params);
      }
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('chat_history_request', (params) async {
      final chat = _chatService;
      if (chat == null) {
        return <String, dynamic>{'id': '', 'entries': const <Object>[]};
      }
      return chat.handleIncomingHistoryRequest(connection, params);
    });
    connection.registerMethodHandler('chat_group_key_envelope', (params) async {
      final chat = _chatService;
      if (chat == null) {
        return <String, dynamic>{'ok': false, 'error': 'unavailable'};
      }
      final info = await chat.handleIncomingGroupKeyEnvelope(
        connection,
        params,
      );
      return <String, dynamic>{
        'ok': true,
        'groupId': info.groupId,
        'epoch': info.epoch,
        'keyId': info.keyId,
      };
    });
    connection.registerMethodHandler('chat_call_invite', (params) async {
      final voice = _voiceCallService;
      if (voice == null) {
        return <String, dynamic>{'ok': false, 'error': 'unavailable'};
      }
      return voice.handleIncomingInvite(connection, params);
    });
    connection.registerMethodHandler('chat_call_accept', (params) async {
      final voice = _voiceCallService;
      if (voice == null) {
        return <String, dynamic>{'ok': false, 'error': 'unavailable'};
      }
      return voice.handleIncomingAccept(connection, params);
    });
    connection.registerMethodHandler('chat_call_reject', (params) async {
      final voice = _voiceCallService;
      if (voice == null) {
        return <String, dynamic>{'ok': false, 'error': 'unavailable'};
      }
      return voice.handleIncomingReject(connection, params);
    });
    connection.registerMethodHandler('chat_call_end', (params) async {
      final voice = _voiceCallService;
      if (voice == null) {
        return <String, dynamic>{'ok': false, 'error': 'unavailable'};
      }
      return voice.handleIncomingEnd(connection, params);
    });
    _videoCallService?.registerHandlers(connection);
    connection.registerMethodHandler('device_status', (params) async {
      final service = _deviceControl;
      if (service == null) {
        return <String, dynamic>{'ok': false};
      }
      return service.handleStatusRequest(params);
    });
    connection.registerMethodHandler('device_find', (params) async {
      final service = _deviceControl;
      if (service == null) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Управление устройством недоступно',
        };
      }
      return service.handleFindRequest(connection, params);
    });
    connection.registerMethodHandler('notification_push', (params) async {
      await _notificationMirror?.handleIncomingPush(connection, params);
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler('notification_reply', (params) async {
      final replyKey = _paramString(params, 'replyKey').trim();
      final text = _paramString(params, 'text').trim();
      if (replyKey.isEmpty || text.isEmpty) {
        return <String, dynamic>{'ok': false, 'error': 'Пустой ответ'};
      }
      final ok = await NativeBridge.replyToNotification(
        replyKey: replyKey,
        text: text,
      );
      return <String, dynamic>{'ok': ok};
    });
    connection.registerMethodHandler(
      'remote_list',
      (params) => _handleRemoteList(params, peerId: remotePeerId),
    );
    connection.registerMethodHandler('remote_mkdir', _handleRemoteMkdir);
    connection.registerMethodHandler('remote_rename', _handleRemoteRename);
    connection.registerMethodHandler('remote_delete', _handleRemoteDelete);
    connection.registerMethodHandler(
      'remote_upload_begin',
      (params) => _handleRemoteUploadBegin(connection, params),
    );
    connection.registerMethodHandler(
      'remote_upload_finish',
      (params) => _handleRemoteUploadFinish(connection, params),
    );
    connection.registerMethodHandler('remote_upload_abort', (params) async {
      final transferId = _paramString(params, 'transferId');
      _incomingUploads.remove(transferId);
      return <String, dynamic>{'ok': true};
    });
    connection.registerMethodHandler(
      'chat_attachment_begin',
      (params) => _handleChatAttachmentBegin(connection, params),
    );
    connection.registerMethodHandler(
      'chat_attachment_finish',
      _handleChatAttachmentFinish,
    );
    connection.registerMethodHandler('chat_attachment_abort', (params) async {
      final transferId = _paramString(params, 'transferId');
      _incomingChatUploads.remove(transferId);
      return <String, dynamic>{'ok': true};
    });
    if (_lastActiveConnection == null || _lastActiveConnection!.isClosed) {
      _bindActiveConnection(connection);
    }
    unawaited(
      connection.done.whenComplete(() {
        _attachedConnections.remove(connection);
        _cancelPullControlsForConnection(
          connection,
          reason: 'Соединение закрыто',
        );
        _incomingUploads.removeWhere(
          (_, upload) => upload.connection == connection,
        );
        _incomingChatUploads.removeWhere(
          (_, upload) => upload.connection == connection,
        );
        final clipboardUploads = <_IncomingClipboardUpload>[];
        _incomingClipboardUploads.removeWhere((_, upload) {
          if (upload.connection == connection) {
            clipboardUploads.add(upload);
            return true;
          }
          return false;
        });
        for (final upload in clipboardUploads) {
          upload.control.cancel(reason: 'Соединение закрыто');
          unawaited(_deleteIncomingClipboardFile(upload.targetPath));
        }
        if (_lastActiveConnection == connection) {
          _lastActiveConnection = null;
          final fallback = activeConnection;
          if (fallback != null) {
            _bindActiveConnection(fallback);
          }
        }
      }),
    );
  }

  void _emit(SyncEngineSnapshot next) {
    if (_cycleWatchdogActive && !_paused) {
      _lastCycleProgressAt = _clock();
    }
    final effective = _lastCycleProgressAt == null
        ? next
        : next.copyWith(lastProgressAt: _lastCycleProgressAt);
    _snapshot = effective;
    if (!_disposed && !_stateController.isClosed) {
      _stateController.add(effective);
    }
  }

  Future<void> _log({
    required String category,
    required String fileName,
    required String direction,
    required String status,
    required String message,
  }) async {
    try {
      await _db.addLog(
        category: category,
        fileName: fileName,
        direction: direction,
        status: status,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать синхронизацию.
    }
  }

  // ---------------------------------------------------------------------------
  // Пауза / возобновление
  // ---------------------------------------------------------------------------

  /// Приостанавливает синхронизацию (действует до завершения текущего файла).
  void pause() {
    if (_paused) {
      return;
    }
    _paused = true;
    _resumeCompleter = Completer<void>();
    _emit(
      _snapshot.copyWith(
        paused: true,
        phase: _snapshot.isBusy ? EnginePhase.paused : _snapshot.phase,
        pauseReason: 'Пауза пользователя',
      ),
    );
  }

  /// Возобновляет синхронизацию.
  void resume() {
    if (!_paused) {
      return;
    }
    _paused = false;
    final completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _emit(
      _snapshot.copyWith(
        paused: false,
        phase: _snapshot.phase == EnginePhase.paused
            ? EnginePhase.syncing
            : _snapshot.phase,
        pauseReason: _snapshot.phase == EnginePhase.paused
            ? null
            : _snapshot.pauseReason,
      ),
    );
  }

  /// Переключает паузу.
  void togglePause() {
    if (_paused) {
      resume();
    } else {
      pause();
    }
  }

  void _resetPauseAbortSignal() {
    if (_pauseAbortCompleter.isCompleted) {
      _pauseAbortCompleter = Completer<void>();
    }
  }

  void _signalPauseAbort() {
    if (!_pauseAbortCompleter.isCompleted) {
      _pauseAbortCompleter.complete();
    }
  }

  Future<void> _waitIfPaused() async {
    while (_paused && !_cancelRequested && !_watchdogAbort && !_disposed) {
      final completer = _resumeCompleter ??= Completer<void>();
      await Future.any<void>(<Future<void>>[
        completer.future,
        _pauseAbortCompleter.future,
      ]);
    }
  }

  // ---------------------------------------------------------------------------
  // Запуск синхронизации
  // ---------------------------------------------------------------------------

  /// Запускает синхронизацию сейчас (вручную, по расписанию или auto).
  Future<void> syncNow({
    String? peerId,
    String? manualHost,
    int? manualPort,
    bool auto = false,
  }) {
    final running = _activeSync;
    if (running != null) {
      return running;
    }
    final future = _syncNowInternal(
      peerId: peerId,
      manualHost: manualHost,
      manualPort: manualPort,
      auto: auto,
    );
    _activeSync = future;
    return future.whenComplete(() {
      _activeSync = null;
    });
  }

  /// Синхронизация со всеми обнаруженными сопряжёнными устройствами за один
  /// проход (multi-device): подключения устанавливаются к каждому устройству,
  /// обмен идёт последовательно с обновлением прогресса по каждому партнёру.
  Future<void> syncAllPeers({bool auto = false}) {
    final running = _activeSync;
    if (running != null) {
      return running;
    }
    final future = _syncAllPeersInternal(auto: auto);
    _activeSync = future;
    return future.whenComplete(() {
      _activeSync = null;
    });
  }

  Future<bool> _prepareSyncCycle({required bool auto}) async {
    _cancelRequested = false;
    _watchdogAbort = false;
    _watchdogAbortReason = null;
    _stalledInCycle = false;
    _stallReason = null;
    _resetPauseAbortSignal();
    if (_paused) {
      _emit(
        _snapshot.copyWith(
          paused: true,
          pauseReason: 'Пауза пользователя',
          stalled: false,
          stallReason: null,
        ),
      );
      return false;
    }
    await reloadSettings();
    if (auto) {
      try {
        final quiet = await _checkQuietHours();
        if (quiet != null) {
          _emit(_snapshot.copyWith(limitNotice: quiet));
          return false;
        }
        final daysMask =
            int.tryParse(
              await _db.getKv(KvKeys.syncDaysMask, defaultValue: '127') ??
                  '127',
            ) ??
            127;
        final weekday = _clock().toLocal().weekday;
        final dayBit = 1 << (weekday - 1);
        if ((daysMask & dayBit) == 0) {
          _emit(
            _snapshot.copyWith(
              limitNotice: 'Автосинхронизация отключена на сегодня по расписанию дней недели',
            ),
          );
          return false;
        }
        final chargingOnly =
            (await _db.getKv(
              KvKeys.syncOnlyWhileCharging,
              defaultValue: 'false',
            )) ==
            'true';
        if (chargingOnly && !await _power.isCharging()) {
          _emit(
            _snapshot.copyWith(
              limitNotice: 'Автосинхронизация выполняется только при подключении к зарядке',
            ),
          );
          return false;
        }
      } catch (_) {
        // Ошибка чтения расписания не блокирует автосинхронизацию.
      }
      try {
        final network = await _discovery.getTrustedNetworkStatus();
        if (!network.allowed) {
          _emit(_snapshot.copyWith(limitNotice: network.message));
          return false;
        }
        int batteryLevel = 100;
        var charging = false;
        try {
          batteryLevel = await _power.batteryLevel();
          charging = await _power.isCharging();
        } catch (_) {
          // Датчики питания недоступны — правило оценивается с безопасными значениями.
        }
        final localNow = _clock().toLocal();
        final rulesEngine = RulesEngine(db: _db, clock: _clock);
        final decision = await rulesEngine.evaluateAutoSyncFromDb(
          SyncRuleContext(
            weekday: localNow.weekday,
            minuteOfDay: localNow.hour * 60 + localNow.minute,
            ssid: network.ssid ?? '',
            trustedNetwork: network.trusted,
            charging: charging,
            batteryLevel: batteryLevel,
          ),
        );
        if (!decision.allowed) {
          _emit(_snapshot.copyWith(limitNotice: decision.reason));
          return false;
        }
      } catch (_) {
        // Если не удалось проверить сеть/правила — автосинхронизация не блокируется.
      }
    }

    // Ранняя проверка заряда батареи: не запускаем сканирование/подключение,
    // если устройство на низком заряде и не подключено к питанию.
    try {
      final preSettings = await _db.getSettings();
      final preGate = await _evaluateBatteryGate(preSettings);
      if (preGate.pauseAll) {
        _emit(
          _snapshot.copyWith(
            phase: EnginePhase.waitingForCharge,
            pauseReason: preGate.message,
            currentFile: null,
            currentCategory: null,
            speedBytesPerSecond: 0,
            paused: _paused,
          ),
        );
        return false;
      }
    } catch (_) {
      // Если настройки/батарея недоступны — продолжаем обычный сценарий.
    }

    _emit(
      _snapshot.copyWith(
        phase: EnginePhase.scanning,
        currentFile: null,
        currentCategory: null,
        speedBytesPerSecond: 0,
        lastError: null,
        paused: _paused,
        pauseReason: _paused ? 'Пауза пользователя' : null,
      ),
    );
    return true;
  }

  Future<void> _syncNowInternal({
    String? peerId,
    String? manualHost,
    int? manualPort,
    required bool auto,
  }) async {
    _beginWatchdogCycle();
    try {
      if (!await _prepareSyncCycle(auto: auto)) {
        return;
      }
      final startedAt = _clock();
      try {
        await _scanner.scan();
        _markCycleProgress();
        if (_localIsPc) {
          await cleanupTrash();
        }
        if (_watchdogAbort) {
          throw SyncException(
            _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса',
          );
        }
        _emit(_snapshot.copyWith(phase: EnginePhase.connecting));
        final session = await _obtainConnection(
          peerId: peerId,
          manualHost: manualHost,
          manualPort: manualPort,
        );
        await _syncWithSession(session, startedAt);
      } catch (error) {
        await _handleSyncError(error, '');
      }
    } finally {
      _endWatchdogCycle();
    }
  }

  Future<void> _syncAllPeersInternal({required bool auto}) async {
    _beginWatchdogCycle();
    try {
      if (!await _prepareSyncCycle(auto: auto)) {
        return;
      }
      final startedAt = _clock();
      try {
        await _scanner.scan();
        _markCycleProgress();
        if (_localIsPc) {
          await cleanupTrash();
        }
        if (_watchdogAbort) {
          throw SyncException(
            _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса',
          );
        }
        _emit(_snapshot.copyWith(phase: EnginePhase.connecting));
        final endpoints = await _discovery.discoverPairedPeers(
          timeout: const Duration(seconds: 4),
        );
        final candidates = <DiscoveredPeer>[];
        final seen = <String>{};
        for (final endpoint in endpoints) {
          if (!(endpoint.paired || endpoint.deviceId.startsWith('manual:'))) {
            continue;
          }
          final key = endpoint.deviceId.isNotEmpty
              ? endpoint.deviceId
              : '${endpoint.ip}:${endpoint.port}';
          if (seen.add(key)) {
            candidates.add(endpoint);
          }
        }
        if (candidates.isEmpty) {
          throw const SyncException(
            'Нет доступных сопряжённых устройств. Сопрягите устройства по QR-коду или добавьте подключение ПК по IP в разделе «Устройства и безопасность».',
          );
        }
        final failures = <String>[];
        var succeeded = 0;
        // Подключения ко всем сопряжённым устройствам устанавливаются параллельно,
        // затем синхронизация выполняется по каждому доступному пиру.
        final attempts = await Future.wait<_PeerConnectResult>(
          candidates.map((endpoint) async {
            final existing =
                endpoint.deviceId.isNotEmpty &&
                    !endpoint.deviceId.startsWith('manual:')
                ? _findConnectionForPeer(endpoint.deviceId)
                : null;
            try {
              final session = existing != null
                  ? _ConnectionSession(
                      connection: existing,
                      host: endpoint.ip,
                      port: endpoint.port,
                      reused: true,
                    )
                  : await _connectEndpoint(endpoint);
              return _PeerConnectResult(endpoint: endpoint, session: session);
            } catch (error) {
              return _PeerConnectResult(endpoint: endpoint, error: error);
            }
          }),
        );
        for (final attempt in attempts) {
          if (_cancelRequested || _watchdogAbort) {
            break;
          }
          final endpoint = attempt.endpoint;
          final session = attempt.session;
          if (session == null) {
            final error = attempt.error;
            final message = error is SyncException ? error.message : '$error';
            failures.add('${endpoint.name}: $message');
            await _log(
              category: 'system',
              fileName: endpoint.name,
              direction: 'local',
              status: SyncLogStatus.error.name,
              message: 'Ошибка подключения к ${endpoint.name}: $message',
            );
            continue;
          }
          try {
            await _syncWithSession(session, startedAt);
            succeeded++;
          } catch (error) {
            final message = error is SyncException ? error.message : '$error';
            failures.add('${endpoint.name}: $message');
            await _log(
              category: 'system',
              fileName: endpoint.name,
              direction: 'local',
              status: SyncLogStatus.error.name,
              message: 'Ошибка синхронизации с ${endpoint.name}: $message',
            );
          }
        }
        if (failures.isNotEmpty && succeeded > 0) {
          _emit(_snapshot.copyWith(lastError: failures.first));
        } else if (failures.isNotEmpty && succeeded == 0) {
          _emit(
            _snapshot.copyWith(
              phase: EnginePhase.error,
              speedBytesPerSecond: 0,
              currentFile: null,
              currentCategory: null,
              paused: _paused,
              lastError: failures.first,
            ),
          );
        }
      } catch (error) {
        await _handleSyncError(error, '');
      }
    } finally {
      _endWatchdogCycle();
    }
  }

  Future<void> _syncWithSession(
    _ConnectionSession session,
    DateTime startedAt,
  ) async {
    final connection = session.connection;
    final peer = connection.peer;
    if (peer == null) {
      throw const SyncException(
        'Соединение установлено без данных об устройстве',
      );
    }
    _bindActiveConnection(connection);
    if (session.host != null) {
      try {
        await _discovery.rememberPeerAddress(
          deviceId: peer.deviceId,
          ip: session.host!,
          port: session.port,
        );
      } catch (_) {
        // Некритично: адрес обновится при следующем обнаружении.
      }
    }
    final limits = await _computeLimitNotice();
    _emit(
      _snapshot.copyWith(
        phase: EnginePhase.syncing,
        peerId: peer.deviceId,
        peerName: peer.name,
        peerIp: session.host,
        peerPlatform: peer.platform,
        currentFile: null,
        currentCategory: null,
        filesTransferred: 0,
        filesTotal: 0,
        filesRemaining: 0,
        bytesTransferred: 0,
        totalBytes: 0,
        speedBytesPerSecond: 0,
        paused: _paused,
        pauseReason: _paused ? 'Пауза пользователя' : null,
        limitNotice: limits,
        lastError: null,
      ),
    );

    final outcome = await _runSync(connection, limits);
    final now = _clock();
    if ((outcome.cancelled || _cancelRequested) && !_watchdogAbort) {
      await _log(
        category: 'system',
        fileName: peer.name,
        direction: _receiveDirectionName(FileCategory.custom),
        status: SyncLogStatus.success.name,
        message: 'Синхронизация отменена пользователем. Незавершённые файлы можно докачать при следующем запуске.',
      );
      _emit(
        _snapshot.copyWith(
          phase: EnginePhase.idle,
          peerId: peer.deviceId,
          peerName: peer.name,
          peerIp: session.host ?? _snapshot.peerIp,
          peerPlatform: peer.platform,
          currentFile: null,
          currentCategory: null,
          speedBytesPerSecond: 0,
          filesRemaining: 0,
          paused: _paused,
          pauseReason: 'Синхронизация отменена пользователем',
          lastError: null,
          lastSyncAt: now,
          stalled: false,
          stallReason: null,
        ),
      );
      return;
    }
    if (_watchdogAbort) {
      final reason =
          _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса';
      if (!outcome.errors.any((item) => item.contains(reason))) {
        outcome.errors.add(reason);
      }
      outcome.phase = EnginePhase.error;
    }
    try {
      await _db.setKv(KvKeys.lastSyncAt, '${now.millisecondsSinceEpoch}');
    } catch (_) {}

    final hasConnectionDrop = connection.isClosed && outcome.errors.isNotEmpty;
    final phase = outcome.phase != EnginePhase.idle
        ? outcome.phase
        : (hasConnectionDrop || _stalledInCycle
              ? EnginePhase.error
              : EnginePhase.idle);
    final summaryParts = <String>[
      'получено файлов: ${outcome.pulled}',
      if (outcome.deleted > 0) 'удалено: ${outcome.deleted}',
      if (outcome.conflicts > 0) 'конфликтов: ${outcome.conflicts}',
      if (outcome.errors.isNotEmpty) 'ошибок: ${outcome.errors.length}',
    ];
    await _log(
      category: 'system',
      fileName: peer.name,
      direction: _receiveDirectionName(FileCategory.custom),
      status: outcome.errors.isEmpty && phase == EnginePhase.idle
          ? SyncLogStatus.success.name
          : SyncLogStatus.error.name,
      message: phase == EnginePhase.waitingForCharge
          ? 'Синхронизация приостановлена: ${outcome.reason ?? 'низкий заряд батареи'}'
          : phase == EnginePhase.lowDisk
          ? 'Синхронизация остановлена: ${outcome.reason ?? 'мало места на диске'}'
          : 'Синхронизация завершена за ${_formatDuration(_clock().difference(startedAt))}: ${summaryParts.join(', ')}${outcome.errors.isEmpty ? '' : '. Первая ошибка: ${outcome.errors.first}'}',
    );

    _emit(
      _snapshot.copyWith(
        phase: phase,
        peerId: peer.deviceId,
        peerName: peer.name,
        peerIp: session.host ?? _snapshot.peerIp,
        peerPlatform: peer.platform,
        currentFile: null,
        currentCategory: null,
        speedBytesPerSecond: 0,
        filesRemaining: 0,
        paused: _paused,
        pauseReason:
            outcome.phase == EnginePhase.waitingForCharge ||
                outcome.phase == EnginePhase.lowDisk
            ? outcome.reason
            : (_paused ? 'Пауза пользователя' : null),
        limitNotice: outcome.skippedVideos > 0
            ? 'Видео синхронизируется только на зарядке'
            : (outcome.skippedOversized > 0
                  ? 'Пропущено крупных файлов: ${outcome.skippedOversized} (лимит размера при приёме)'
                  : (outcome.skippedByRules > 0
                        ? 'Пропущено правилами автоматизации: ${outcome.skippedByRules}'
                        : (outcome.reason ?? limits))),
        lastSyncAt: now,
        lastError: outcome.errors.isEmpty ? null : outcome.errors.first,
        stalled: _stalledInCycle,
        stallReason: _stalledInCycle ? _stallReason : null,
      ),
    );
  }

  Future<void> _handleSyncError(Object error, String fileName) async {
    if (_watchdogAbort) {
      final message =
          _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса';
      await _log(
        category: 'system',
        fileName: fileName.isEmpty
            ? (_snapshot.peerName ?? 'Синхронизация')
            : fileName,
        direction: 'local',
        status: SyncLogStatus.error.name,
        message: message,
      );
      _emit(
        _snapshot.copyWith(
          phase: EnginePhase.error,
          speedBytesPerSecond: 0,
          currentFile: null,
          currentCategory: null,
          paused: _paused,
          lastError: message,
          stalled: true,
          stallReason: message,
        ),
      );
      return;
    }
    if (_cancelRequested) {
      _emit(
        _snapshot.copyWith(
          phase: EnginePhase.idle,
          speedBytesPerSecond: 0,
          currentFile: null,
          currentCategory: null,
          paused: _paused,
          pauseReason: 'Синхронизация отменена пользователем',
          lastError: null,
          stalled: false,
          stallReason: null,
        ),
      );
      return;
    }
    final message = error is SyncException ? error.message : '$error';
    await _log(
      category: 'system',
      fileName: fileName,
      direction: 'local',
      status: SyncLogStatus.error.name,
      message: 'Ошибка синхронизации: $message',
    );
    _emit(
      _snapshot.copyWith(
        phase: EnginePhase.error,
        speedBytesPerSecond: 0,
        currentFile: null,
        currentCategory: null,
        paused: _paused,
        lastError: message,
      ),
    );
  }

  int? _parseMinutes(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length != 2) {
      return null;
    }
    final hours = int.tryParse(parts[0]);
    final minutes = int.tryParse(parts[1]);
    if (hours == null || minutes == null) {
      return null;
    }
    if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) {
      return null;
    }
    return hours * 60 + minutes;
  }

  /// Проверяет «тихие часы»: возвращает текст уведомления, если автосинхронизация
  /// сейчас запрещена расписанием, иначе null.
  Future<String?> _checkQuietHours() async {
    final enabled =
        (await _db.getKv(KvKeys.quietHoursEnabled, defaultValue: 'false')) ==
        'true';
    if (!enabled) {
      return null;
    }
    final startRaw =
        await _db.getKv(KvKeys.quietHoursStart, defaultValue: '22:00') ??
        '22:00';
    final endRaw =
        await _db.getKv(KvKeys.quietHoursEnd, defaultValue: '07:00') ?? '07:00';
    final start = _parseMinutes(startRaw);
    final end = _parseMinutes(endRaw);
    if (start == null || end == null || start == end) {
      return null;
    }
    final now = _clock().toLocal();
    final current = now.hour * 60 + now.minute;
    final inQuiet = start < end
        ? (current >= start && current < end)
        : (current >= start || current < end);
    if (!inQuiet) {
      return null;
    }
    return 'Тихие часы: автосинхронизация отложена до $endRaw (тихий интервал $startRaw–$endRaw).';
  }

  Future<String?> _computeLimitNotice() async {
    final settings = await _db.getSettings();
    if (settings.bandwidthLimitMbPerSec > 0) {
      return 'Ограничение скорости: ${settings.bandwidthLimitMbPerSec} МБ/с';
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Поиск и установка соединения с сопряжённым устройством
  // ---------------------------------------------------------------------------

  Future<_ConnectionSession> _obtainConnection({
    String? peerId,
    String? manualHost,
    int? manualPort,
  }) async {
    if (manualHost != null && manualHost.trim().isNotEmpty) {
      final host = manualHost.trim();
      final port = manualPort ?? LanSyncProtocol.port;
      final connection = await _client.connect(host: host, port: port);
      _attachConnection(connection);
      return _ConnectionSession(connection: connection, host: host, port: port);
    }
    if (peerId != null && peerId.isNotEmpty) {
      final existing = _findConnectionForPeer(peerId);
      if (existing != null) {
        return _ConnectionSession(connection: existing, reused: true);
      }
      final endpoints = await _discovery.collectEndpoints();
      DiscoveredPeer? target;
      for (final endpoint in endpoints) {
        if (endpoint.deviceId == peerId) {
          target = endpoint;
          break;
        }
      }
      if (target == null) {
        final paired = await listPairedPeers(_db);
        for (final peer in paired) {
          if (peer.deviceId == peerId && peer.lastIp.isNotEmpty) {
            target = DiscoveredPeer(
              deviceId: peer.deviceId,
              name: peer.name,
              platform: peer.platform,
              ip: peer.lastIp,
              port: peer.port,
              paired: true,
            );
            break;
          }
        }
      }
      if (target == null) {
        throw const SyncException(
          'Сопряжённое устройство не найдено в сети. Убедитесь, что оба устройства в одной Wi-Fi сети, или подключитесь по IP.',
        );
      }
      return _connectEndpoint(target);
    }

    final active = activeConnection;
    if (active != null) {
      return _ConnectionSession(
        connection: active,
        host: _snapshot.peerIp,
        port: _snapshot.peerIp == null ? null : LanSyncProtocol.port,
        reused: true,
      );
    }

    final endpoints = await _discovery.discoverPairedPeers(
      timeout: const Duration(seconds: 4),
    );
    final candidates = endpoints
        .where(
          (endpoint) =>
              endpoint.paired || endpoint.deviceId.startsWith('manual:'),
        )
        .toList();
    if (candidates.isEmpty) {
      throw const SyncException(
        'Нет доступных сопряжённых устройств. Сопрягите устройства по QR-коду или добавьте подключение ПК по IP в разделе «Устройства и безопасность».',
      );
    }
    Object? lastError;
    for (final endpoint in candidates) {
      try {
        return await _connectEndpoint(endpoint);
      } catch (error) {
        lastError = error;
      }
    }
    throw SyncException(
      'Не удалось подключиться к сопряжённым устройствам. Проверьте Wi-Fi, брандмауэр Windows (TCP ${LanSyncProtocol.port}) и настройки роутера. ($lastError)',
    );
  }

  SecureConnection? _findConnectionForPeer(String peerId) {
    for (final connection in _attachedConnections) {
      if (!connection.isClosed &&
          connection.isHandshakeComplete &&
          connection.remoteDeviceId == peerId) {
        return connection;
      }
    }
    return null;
  }

  Future<_ConnectionSession> _connectEndpoint(DiscoveredPeer endpoint) async {
    final expectedDeviceId = endpoint.deviceId.startsWith('manual:')
        ? null
        : endpoint.deviceId;
    final connection = await _client.connect(
      host: endpoint.ip,
      port: endpoint.port,
      expectedDeviceId: expectedDeviceId,
    );
    _attachConnection(connection);
    final remoteId = connection.remoteDeviceId;
    if (remoteId != null) {
      await _discovery.rememberPeerAddress(
        deviceId: remoteId,
        ip: endpoint.ip,
        port: endpoint.port,
      );
    }
    return _ConnectionSession(
      connection: connection,
      host: endpoint.ip,
      port: endpoint.port,
    );
  }

  // ---------------------------------------------------------------------------
  // Основной проход синхронизации
  // ---------------------------------------------------------------------------

  /// Обновляет время последней успешной синхронизации в PairedDevices.
  Future<void> _markPeerLastSync(SecureConnection connection) async {
    try {
      final deviceId = connection.remoteDeviceId ?? '';
      if (deviceId.isEmpty) {
        return;
      }
      final peer = await lookupPairedPeer(_db, deviceId);
      if (peer != null && peer.dbId != null) {
        await _db.setPairedDeviceLastSync(peer.dbId!, _clock().toUtc());
      }
    } catch (_) {
      // Ошибка обновления времени синхронизации не критична.
    }
  }

  Future<_SyncOutcome> _runSync(
    SecureConnection connection,
    String? limits,
  ) async {
    final outcome = _SyncOutcome();
    if (_watchdogAbort) {
      outcome.phase = EnginePhase.error;
      outcome.errors.add(
        _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса',
      );
      return outcome;
    }
    if (_cancelRequested) {
      outcome.cancelled = true;
      return outcome;
    }
    final peer = connection.peer!;
    final rules = await _rulesForPeer(
      connection.remoteDeviceId ?? peer.deviceId,
    );
    final settings = await _db.getSettings();
    final chunkCompression =
        (await _db.getKv(KvKeys.compressionEnabled, defaultValue: 'true')) !=
        'false';
    final rulesEngine = RulesEngine(db: _db, clock: _clock);
    final automationRules = await rulesEngine.loadRules();
    if (!rulesEngine.allowsPeer(
      automationRules,
      FileRuleContext(peerName: peer.name, peerPlatform: peer.platform),
    )) {
      await _log(
        category: 'system',
        fileName: peer.name,
        direction: _receiveDirectionName(FileCategory.custom),
        status: SyncLogStatus.success.name,
        message:
            'Синхронизация с устройством ${peer.name} отключена правилом автоматизации.',
      );
      outcome.reason =
          'Синхронизация с устройством ${peer.name} отключена правилом автоматизации';
      return outcome;
    }

    final receiveCategories = <FileCategory>{};
    for (final rule in rules) {
      if (!rule.enabled) {
        continue;
      }
      final category = fileCategoryFromWire(rule.category);
      if (!category.isFileCategory) {
        continue;
      }
      final direction = SyncDirectionX.parse(rule.direction);
      if (direction.allowsReceive(localIsPc: _localIsPc)) {
        receiveCategories.add(category);
      }
    }

    var gate = await _evaluateBatteryGate(settings);
    if (gate.pauseAll) {
      outcome.phase = EnginePhase.waitingForCharge;
      outcome.reason = gate.message;
      return outcome;
    }

    var plan = const _ReceivePlan(
      items: <_PlanItem>[],
      confirmSyncedRowIds: <int>[],
      totalBytes: 0,
      skippedVideos: 0,
    );
    if (receiveCategories.isNotEmpty) {
      final response = await connection.request(
        'manifest_request',
        params: <String, dynamic>{
          'categories': receiveCategories
              .map((category) => category.name)
              .toList(growable: false),
        },
        timeout: const Duration(seconds: 30),
      );
      _markCycleProgress();
      final remoteEntries = <ManifestEntry>[];
      final rawEntries = response['entries'];
      if (rawEntries is List) {
        for (final raw in rawEntries) {
          if (raw is Map) {
            try {
              remoteEntries.add(
                ManifestEntry.fromJson(Map<String, dynamic>.from(raw)),
              );
            } catch (_) {
              // Повреждённая запись манифеста пропускается.
            }
          }
        }
      }
      final allowedEntries = <ManifestEntry>[];
      var skippedByRules = 0;
      for (final entry in remoteEntries) {
        final skip = rulesEngine.shouldSkipFile(
          automationRules,
          FileRuleContext(
            peerName: peer.name,
            peerPlatform: peer.platform,
            category: entry.category.name,
            relativePath: entry.relativePath,
            sizeBytes: entry.size,
          ),
        );
        if (skip) {
          skippedByRules++;
        } else {
          allowedEntries.add(entry);
        }
      }
      final builtPlan = await _buildReceivePlan(
        remoteEntries: allowedEntries,
        rules: rules,
        receiveCategories: receiveCategories,
        allowVideos: gate.allowVideos,
        peerName: peer.name,
      );
      plan = _ReceivePlan(
        items: builtPlan.items,
        confirmSyncedRowIds: builtPlan.confirmSyncedRowIds,
        totalBytes: builtPlan.totalBytes,
        skippedVideos: builtPlan.skippedVideos,
        skippedOversized: builtPlan.skippedOversized,
        skippedByRules: skippedByRules,
      );
    }

    final syncedAt = _clock();
    for (final id in plan.confirmSyncedRowIds) {
      try {
        await _db.markIndexSynced(id, syncedAt: syncedAt);
      } catch (_) {}
    }
    outcome.skippedVideos += plan.skippedVideos;
    outcome.skippedOversized += plan.skippedOversized;
    outcome.skippedByRules += plan.skippedByRules;
    if (plan.skippedByRules > 0) {
      await _log(
        category: 'system',
        fileName: peer.name,
        direction: _receiveDirectionName(FileCategory.custom),
        status: SyncLogStatus.success.name,
        message:
            'Пропущено файлов по правилам автоматизации: ${plan.skippedByRules}',
      );
    }

    final totalItems = plan.items.length;
    if (totalItems == 0) {
      if (!_cancelRequested) {
        await _syncVaultServices(connection, rules, outcome);
      }
      if (!_cancelRequested &&
          !outcome.cancelled &&
          outcome.phase == EnginePhase.idle &&
          outcome.errors.isEmpty) {
        await _markPeerLastSync(connection);
      }
      return outcome;
    }

    _emit(
      _snapshot.copyWith(
        phase: EnginePhase.syncing,
        peerId: peer.deviceId,
        peerName: peer.name,
        peerPlatform: peer.platform,
        currentFile: null,
        currentCategory: null,
        filesTransferred: 0,
        filesTotal: totalItems,
        filesRemaining: totalItems,
        bytesTransferred: 0,
        totalBytes: plan.totalBytes,
        speedBytesPerSecond: 0,
        paused: _paused,
        pauseReason: _paused ? 'Пауза пользователя' : null,
        limitNotice: plan.skippedVideos > 0
            ? 'Видео синхронизируется только на зарядке'
            : (plan.skippedOversized > 0
                  ? 'Пропущено крупных файлов: ${plan.skippedOversized} (лимит размера при приёме)'
                  : limits),
        lastError: null,
      ),
    );

    var completedBytes = 0;
    var processed = 0;
    final activeBytes = <int, int>{};
    final thresholdBytes = settings.diskSpaceThresholdMb * 1024 * 1024;
    final maxParallel = settings.parallelTransfers.clamp(1, 4);
    final workerCount = totalItems < 1
        ? 1
        : (maxParallel < totalItems ? maxParallel : totalItems);
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        if (_watchdogAbort) {
          outcome.phase = EnginePhase.error;
          final reason =
              _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса';
          if (!outcome.errors.any((item) => item.contains(reason))) {
            outcome.errors.add(reason);
          }
          break;
        }
        if (_cancelRequested ||
            outcome.phase != EnginePhase.idle ||
            connection.isClosed) {
          if (_cancelRequested) {
            outcome.cancelled = true;
          }
          break;
        }
        final index = nextIndex;
        if (index >= totalItems) {
          break;
        }
        nextIndex++;
        final item = plan.items[index];
        await _waitIfPaused();
        if (_watchdogAbort) {
          outcome.phase = EnginePhase.error;
          final reason =
              _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса';
          if (!outcome.errors.any((item) => item.contains(reason))) {
            outcome.errors.add(reason);
          }
          break;
        }
        if (_cancelRequested) {
          outcome.cancelled = true;
          break;
        }
        _markCycleProgress();
        final itemGate = await _evaluateBatteryGate(settings);
        if (itemGate.pauseAll) {
          outcome.phase = EnginePhase.waitingForCharge;
          outcome.reason = itemGate.message;
          break;
        }
        if (item.category == FileCategory.videos && !itemGate.allowVideos) {
          outcome.skippedVideos++;
          processed++;
          completedBytes += item.entry.size;
          if (completedBytes > plan.totalBytes) {
            completedBytes = plan.totalBytes;
          }
          _emit(
            _snapshot.copyWith(
              filesTransferred: processed,
              filesRemaining: totalItems - processed,
              bytesTransferred: completedBytes,
              speedBytesPerSecond: 0,
            ),
          );
          continue;
        }
        if (item.action != _PlanAction.deleteLocal) {
          final free = await _diskSpace.freeBytes(
            path: p.dirname(item.targetAbsolutePath),
          );
          if (free != null && free < thresholdBytes) {
            outcome.phase = EnginePhase.lowDisk;
            outcome.reason =
                'Недостаточно места на диске: свободно ${_formatBytes(free)}, порог ${settings.diskSpaceThresholdMb} МБ';
            await _log(
              category: item.category.name,
              fileName: item.entry.fileName,
              direction: _receiveDirectionName(item.category),
              status: SyncLogStatus.error.name,
              message: outcome.reason!,
            );
            break;
          }
        }

        if (item.action == _PlanAction.deleteLocal) {
          try {
            final row = item.existingRow!;
            final file = File(_ioPath(row.absolutePath));
            if (await file.exists()) {
              if (_localIsPc) {
                await _moveToTrash(row.absolutePath);
              } else {
                await file.delete();
              }
            }
            await _db.markIndexDeleted(row.id);
            outcome.deleted++;
            await _log(
              category: item.category.name,
              fileName: PathSanitizer.fileNameOf(row.relativePath),
              direction: _receiveDirectionName(item.category),
              status: SyncLogStatus.success.name,
              message: 'Удалён локально по синхронизации удалений',
            );
          } catch (error) {
            outcome.errors.add('${item.entry.fileName}: $error');
            await _log(
              category: item.category.name,
              fileName: item.entry.fileName,
              direction: _receiveDirectionName(item.category),
              status: SyncLogStatus.error.name,
              message: 'Не удалось применить удаление: $error',
            );
          }
        } else {
          final entry = item.entry;
          final category = item.category;
          final ioPath = _ioPath(item.targetAbsolutePath);
          final shortSha = entry.sha256.length >= 8
              ? entry.sha256.substring(0, 8)
              : entry.sha256;
          final transferId = '${_crypto.randomHex(8)}-$index-$shortSha';
          final transferStartedAt = _clock();
          final control = TransferControl(transferId: transferId);
          _registerTransferControl(transferId, control, connection: connection);
          _upsertTransfer(
            TransferRecord(
              id: transferId,
              peerId: connection.remoteDeviceId ?? '',
              peerName: peer.name,
              fileName: entry.fileName,
              category: category,
              receivedBytes: 0,
              totalBytes: entry.size,
              speedBytesPerSecond: 0,
              incoming: true,
              startedAt: transferStartedAt,
              updatedAt: transferStartedAt,
              status: TransferRecordStatus.active,
              localPath: item.targetAbsolutePath,
              sha256: entry.sha256,
              remoteRelativePath: entry.relativePath,
            ),
          );
          try {
            final received = await FileTransferReceiver.receive(
              connection: connection,
              crypto: _crypto,
              transferId: transferId,
              remoteRelativePath: entry.relativePath,
              category: category,
              expectedSha256: entry.sha256,
              expectedSize: entry.size,
              targetAbsolutePath: ioPath,
              chunkSize: _adaptiveReceiveChunkSize(entry.size),
              adaptiveChunk: true,
              allowDelta: true,
              compress: shouldCompressFile(
                entry.relativePath,
                chunkCompression,
              ),
              beforeFinalize: () async {
                if (_localIsPc) {
                  try {
                    await _moveToTrash(item.targetAbsolutePath);
                  } catch (_) {
                    // Если старую версию не удалось перенести в корзину, перезапись всё равно продолжится.
                  }
                }
              },
              onProgress: (receivedBytes, totalBytes, speed) {
                if (control.isCancelled) {
                  return;
                }
                _markControlActivity(control);
                _markCycleProgress();
                _updateTransfer(
                  transferId,
                  (current) => current.copyWith(
                    receivedBytes: receivedBytes,
                    totalBytes: totalBytes,
                    speedBytesPerSecond: speed,
                    updatedAt: _clock(),
                  ),
                );
                activeBytes[index] = receivedBytes;
                var overall =
                    completedBytes +
                    activeBytes.values.fold<int>(
                      0,
                      (sum, value) => sum + value,
                    );
                if (overall > plan.totalBytes) {
                  overall = plan.totalBytes;
                }
                _emit(
                  _snapshot.copyWith(
                    phase: EnginePhase.syncing,
                    currentFile: entry.fileName,
                    currentCategory: category,
                    filesTransferred: processed,
                    filesTotal: totalItems,
                    filesRemaining: totalItems - processed,
                    bytesTransferred: overall,
                    totalBytes: plan.totalBytes,
                    speedBytesPerSecond: speed,
                    paused: _paused,
                  ),
                );
              },
              control: control,
            );
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                receivedBytes: entry.size,
                totalBytes: entry.size,
                speedBytesPerSecond: 0,
                status: TransferRecordStatus.completed,
                updatedAt: _clock(),
                error: null,
                paused: false,
              ),
            );
            try {
              await File(ioPath).setLastModified(entry.modifiedAt.toLocal());
            } catch (_) {}
            await _db.upsertIndexEntry(
              relativePath: item.indexRelativePath,
              absolutePath: item.targetAbsolutePath,
              category: category.name,
              size: entry.size,
              modifiedAt: entry.modifiedAt.toUtc(),
              sha256: entry.sha256,
              syncState: SyncFileState.synced.name,
              lastSyncedAt: _clock(),
              originalRelativePath:
                  item.originalRelativePath ?? entry.relativePath,
            );
            outcome.pulled++;
            final resumedNote = received.resumedFromOffset > 0
                ? ', докачано с ${received.resumedFromOffset} байт'
                : '';
            final deltaNote = received.deltaSkippedBlocks > 0
                ? ', дельта: переиспользовано ${_formatBytes(received.deltaReusedBytes)} (${received.deltaSkippedBlocks} блоков)'
                : '';
            if (item.action == _PlanAction.conflict) {
              outcome.conflicts++;
              await _log(
                category: category.name,
                fileName: entry.fileName,
                direction: _receiveDirectionName(category),
                status: SyncLogStatus.conflict.name,
                message:
                    'Конфликт: локальная версия не перезаписана, копия сохранена как ${PathSanitizer.fileNameOf(item.indexRelativePath)}$resumedNote$deltaNote',
              );
            } else {
              await _log(
                category: category.name,
                fileName: entry.fileName,
                direction: _receiveDirectionName(category),
                status: SyncLogStatus.success.name,
                message:
                    '${item.action == _PlanAction.overwrite ? 'Файл обновлён' : 'Получен файл'} (${_formatBytes(entry.size)})$resumedNote$deltaNote',
              );
            }
          } on FileTransferException catch (error) {
            if (_cancelRequested) {
              _markTransferCancelled(transferId);
              outcome.cancelled = true;
              break;
            }
            if (_recordTimedOutTransfer(
              transferId,
              entry.fileName,
              control,
              outcome,
            )) {
              break;
            }
            if (control.isCancelled) {
              _markTransferCancelled(transferId);
            } else {
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.failed,
                  paused: false,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: error.message,
                ),
              );
              outcome.errors.add('${entry.fileName}: ${error.message}');
              await _log(
                category: category.name,
                fileName: entry.fileName,
                direction: _receiveDirectionName(category),
                status: SyncLogStatus.error.name,
                message: 'Ошибка передачи файла: ${error.message}',
              );
            }
          } on RemoteCallException catch (error) {
            if (_cancelRequested) {
              _markTransferCancelled(transferId);
              outcome.cancelled = true;
              break;
            }
            if (_recordTimedOutTransfer(
              transferId,
              entry.fileName,
              control,
              outcome,
            )) {
              break;
            }
            if (control.isCancelled) {
              _markTransferCancelled(transferId);
            } else {
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.failed,
                  paused: false,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: error.message,
                ),
              );
              outcome.errors.add('${entry.fileName}: ${error.message}');
              await _log(
                category: category.name,
                fileName: entry.fileName,
                direction: _receiveDirectionName(category),
                status: SyncLogStatus.error.name,
                message:
                    'Удалённое устройство не смогло отдать файл: ${error.message}',
              );
            }
          } on FileSystemException catch (error) {
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                status: TransferRecordStatus.failed,
                paused: false,
                speedBytesPerSecond: 0,
                updatedAt: _clock(),
                error: error.message,
              ),
            );
            outcome.errors.add('${entry.fileName}: ${error.message}');
            await _log(
              category: category.name,
              fileName: entry.fileName,
              direction: _receiveDirectionName(category),
              status: SyncLogStatus.error.name,
              message: 'Ошибка файловой системы: ${error.message}',
            );
          } catch (error) {
            if (_cancelRequested) {
              _markTransferCancelled(transferId);
              outcome.cancelled = true;
              break;
            }
            if (_recordTimedOutTransfer(
              transferId,
              entry.fileName,
              control,
              outcome,
            )) {
              break;
            }
            if (control.isCancelled) {
              _markTransferCancelled(transferId);
            } else {
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.failed,
                  paused: false,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: '$error',
                ),
              );
              outcome.errors.add('${entry.fileName}: $error');
              await _log(
                category: category.name,
                fileName: entry.fileName,
                direction: _receiveDirectionName(category),
                status: SyncLogStatus.error.name,
                message: 'Ошибка приёма файла: $error',
              );
              if (connection.isClosed) {
                break;
              }
            }
          } finally {
            _unregisterTransferControl(transferId, control);
          }
        }

        activeBytes.remove(index);
        processed++;
        if (item.action != _PlanAction.deleteLocal) {
          completedBytes += item.entry.size;
          if (completedBytes > plan.totalBytes) {
            completedBytes = plan.totalBytes;
          }
        }
        _emit(
          _snapshot.copyWith(
            filesTransferred: processed,
            filesTotal: totalItems,
            filesRemaining: totalItems - processed,
            bytesTransferred: completedBytes,
            totalBytes: plan.totalBytes,
            speedBytesPerSecond: 0,
            currentFile: null,
            currentCategory: null,
            paused: _paused,
            pauseReason: _paused ? 'Пауза пользователя' : _snapshot.pauseReason,
          ),
        );
      }
    }

    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );

    if (_watchdogAbort) {
      outcome.phase = EnginePhase.error;
      final reason =
          _watchdogAbortReason ?? 'Таймаут синхронизации: нет прогресса';
      if (!outcome.errors.any((item) => item.contains(reason))) {
        outcome.errors.add(reason);
      }
    }
    if (outcome.phase == EnginePhase.idle &&
        !outcome.cancelled &&
        !_cancelRequested &&
        !_watchdogAbort &&
        !_stalledInCycle) {
      await _syncVaultServices(connection, rules, outcome);
    }
    if (outcome.phase == EnginePhase.idle &&
        !outcome.cancelled &&
        !_cancelRequested &&
        !_watchdogAbort &&
        !_stalledInCycle &&
        outcome.errors.isEmpty) {
      await _markPeerLastSync(connection);
    }
    return outcome;
  }

  Future<_BatteryGate> _evaluateBatteryGate(AppSetting settings) async {
    int level;
    bool charging;
    try {
      level = await _power.batteryLevel();
      charging = await _power.isCharging();
    } catch (_) {
      return const _BatteryGate(pauseAll: false, allowVideos: true);
    }
    if (!charging && level < settings.batteryThreshold) {
      return _BatteryGate(
        pauseAll: true,
        allowVideos: false,
        message:
            'Заряд батареи $level% ниже порога ${settings.batteryThreshold}%. Подключите устройство к зарядке, чтобы продолжить синхронизацию.',
      );
    }
    final videoOnlyCharging = settings.syncVideoOnlyWhileCharging && !charging;
    return _BatteryGate(
      pauseAll: false,
      allowVideos: !videoOnlyCharging,
      message: videoOnlyCharging
          ? 'Видео синхронизируется только на зарядке'
          : null,
    );
  }

  Future<void> _syncVaultServices(
    SecureConnection connection,
    List<SyncRule> rules,
    _SyncOutcome outcome,
  ) async {
    for (final category in const <FileCategory>[
      FileCategory.passwords,
      FileCategory.contacts,
    ]) {
      SyncRule? rule;
      for (final candidate in rules) {
        if (candidate.enabled && candidate.category == category.name) {
          rule = candidate;
          break;
        }
      }
      if (rule == null) {
        continue;
      }
      final direction = SyncDirectionX.parse(rule.direction);
      final canSend = direction.allowsSend(localIsPc: _localIsPc);
      final canReceive = direction.allowsReceive(localIsPc: _localIsPc);
      if (!canSend && !canReceive) {
        continue;
      }
      try {
        if (category == FileCategory.passwords) {
          final vault = _passwordVault;
          if (vault == null) {
            continue;
          }
          await vault.syncWithConnection(
            connection,
            canSend: canSend,
            canReceive: canReceive,
          );
        } else {
          final contacts = _contactsSync;
          if (contacts == null) {
            continue;
          }
          await contacts.syncWithConnection(
            connection,
            canSend: canSend,
            canReceive: canReceive,
          );
        }
      } catch (error) {
        outcome.errors.add('${category.label}: $error');
        await _log(
          category: category.name,
          fileName: category.label,
          direction: _receiveDirectionName(category),
          status: SyncLogStatus.error.name,
          message: 'Ошибка синхронизации категории «${category.label}»: $error',
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Планирование приёма и раскладка путей
  // ---------------------------------------------------------------------------

  Future<_ReceivePlan> _buildReceivePlan({
    required List<ManifestEntry> remoteEntries,
    required List<SyncRule> rules,
    required Set<FileCategory> receiveCategories,
    required bool allowVideos,
    required String peerName,
  }) async {
    final conflictPolicy =
        await _db.getKv(KvKeys.conflictPolicy, defaultValue: 'keepBoth') ??
        'keepBoth';
    final maxReceiveSizeMb =
        int.tryParse(
          await _db.getKv(KvKeys.maxReceiveFileSizeMb, defaultValue: '0') ??
              '0',
        ) ??
        0;
    final maxReceiveBytes = maxReceiveSizeMb > 0
        ? maxReceiveSizeMb * 1024 * 1024
        : 0;
    final localRows = await _db.getAllIndexEntries();
    final activeBySha = <String, FileIndexEntry>{};
    final activeByCategoryName = <String, List<FileIndexEntry>>{};
    for (final row in localRows) {
      if (row.syncState == SyncFileState.deleted.name || row.sha256.isEmpty) {
        continue;
      }
      activeBySha.putIfAbsent(row.sha256, () => row);
      final key =
          '${row.category}|${PathSanitizer.fileNameOf(row.relativePath).toLowerCase()}';
      activeByCategoryName.putIfAbsent(key, () => <FileIndexEntry>[]).add(row);
    }

    final items = <_PlanItem>[];
    final confirmSynced = <int>[];
    final handledShas = <String>{};
    var totalBytes = 0;
    var skippedVideos = 0;
    var skippedOversized = 0;

    for (final entry in remoteEntries) {
      final category = entry.category;
      if (!category.isFileCategory || !receiveCategories.contains(category)) {
        continue;
      }
      if (entry.sha256.isEmpty || entry.relativePath.isEmpty) {
        continue;
      }
      final receiveRules = rules
          .where(
            (rule) =>
                rule.enabled &&
                rule.category == category.name &&
                SyncDirectionX.parse(rule.direction)
                    .allowsReceive(localIsPc: _localIsPc),
          )
          .toList();
      if (receiveRules.isEmpty) {
        continue;
      }
      // Для категории может быть несколько правил (произвольные папки):
      // удаления применяем, если они включены хотя бы у одного принимающего
      // правила; целевой путь — по первому правилу с заданной подпапкой назначения.
      final allowDeletions = receiveRules.any(
        (candidate) => candidate.syncDeletions,
      );
      final isBidirectional = receiveRules.any(
        (candidate) =>
            SyncDirectionX.parse(candidate.direction) ==
            SyncDirection.bidirectional,
      );
      final rule = receiveRules.firstWhere(
        (candidate) => candidate.targetSubpath.trim().isNotEmpty,
        orElse: () => receiveRules.first,
      );

      if (entry.deleted) {
        if (!allowDeletions) {
          continue;
        }
        if (!handledShas.add('del|${category.name}|${entry.sha256}')) {
          continue;
        }
        final rows = localRows
            .where(
              (row) =>
                  row.category == category.name &&
                  row.sha256 == entry.sha256 &&
                  row.syncState != SyncFileState.deleted.name,
            )
            .toList();
        for (final row in rows) {
          items.add(
            _PlanItem(
              action: _PlanAction.deleteLocal,
              entry: entry,
              existingRow: row,
              targetAbsolutePath: row.absolutePath,
              indexRelativePath: row.relativePath,
              category: category,
            ),
          );
        }
        continue;
      }

      if (maxReceiveBytes > 0 && entry.size > maxReceiveBytes) {
        skippedOversized++;
        continue;
      }
      if (category == FileCategory.videos && !allowVideos) {
        skippedVideos++;
        continue;
      }
      if (!handledShas.add('${category.name}|${entry.sha256}')) {
        continue;
      }

      // Дедупликация по SHA-256: такой контент уже есть локально.
      final existingBySha = activeBySha[entry.sha256];
      if (existingBySha != null) {
        if (existingBySha.syncState != SyncFileState.synced.name) {
          confirmSynced.add(existingBySha.id);
        }
        continue;
      }

      final key = '${category.name}|${entry.fileName.toLowerCase()}';
      final sameNameRows =
          (activeByCategoryName[key] ?? const <FileIndexEntry>[])
              .where((row) => row.sha256 != entry.sha256)
              .toList();

      FileIndexEntry? overwriteRow;
      FileIndexEntry? conflictRow;
      var localWins = false;
      for (final row in sameNameRows) {
        final last = row.lastSyncedAt;
        if (last == null) {
          if (isBidirectional) {
            conflictRow = row;
          } else {
            overwriteRow = row;
          }
          break;
        }
        final localChanged = row.modifiedAt.toUtc().isAfter(
          last.toUtc().add(const Duration(seconds: 1)),
        );
        final remoteChanged = entry.modifiedAt.toUtc().isAfter(
          last.toUtc().subtract(const Duration(seconds: 1)),
        );
        if (localChanged && remoteChanged) {
          if (isBidirectional) {
            conflictRow = row;
          } else {
            overwriteRow = row;
          }
          break;
        }
        if (localChanged && !remoteChanged) {
          if (isBidirectional) {
            if (conflictPolicy == 'preferRemote') {
              overwriteRow = row;
            } else {
              localWins = true;
            }
          } else {
            overwriteRow = row;
          }
          break;
        }
        if (!localChanged && remoteChanged) {
          overwriteRow = row;
          break;
        }
        // Оба файла не менялись с последней синхронизации, но хеши различны.
        if (isBidirectional) {
          conflictRow = row;
        } else {
          overwriteRow = row;
        }
        break;
      }
      if (localWins) {
        continue;
      }

      if (conflictRow != null) {
        if (conflictPolicy == 'preferLocal') {
          // Политика «оставить локальный»: удалённая версия не применяется.
          continue;
        }
        if (conflictPolicy == 'preferRemote') {
          // Политика «заменить удалённым»: локальная версия уходит в корзину
          // (на ПК) либо перезаписывается (на Android).
          items.add(
            _PlanItem(
              action: _PlanAction.overwrite,
              entry: entry,
              existingRow: conflictRow,
              targetAbsolutePath: conflictRow.absolutePath,
              indexRelativePath: conflictRow.relativePath,
              category: category,
              originalRelativePath: entry.relativePath,
            ),
          );
          totalBytes += entry.size;
          continue;
        }
        final timestamp = _clock().toLocal();
        final conflictName = PathSanitizer.sanitizeFileName(
          PathSanitizer.conflictFileName(
            PathSanitizer.fileNameOf(conflictRow.relativePath),
            peerName.isEmpty ? 'Peer' : peerName,
            timestamp,
          ),
        );
        final absoluteDir = p.dirname(conflictRow.absolutePath);
        final relativeDir = PathSanitizer.directoryOf(conflictRow.relativePath);
        items.add(
          _PlanItem(
            action: _PlanAction.conflict,
            entry: entry,
            existingRow: conflictRow,
            targetAbsolutePath: p.join(absoluteDir, conflictName),
            indexRelativePath: relativeDir.isEmpty
                ? conflictName
                : '$relativeDir/$conflictName',
            category: category,
            originalRelativePath: entry.relativePath,
          ),
        );
        totalBytes += entry.size;
        continue;
      }

      if (overwriteRow != null) {
        items.add(
          _PlanItem(
            action: _PlanAction.overwrite,
            entry: entry,
            existingRow: overwriteRow,
            targetAbsolutePath: overwriteRow.absolutePath,
            indexRelativePath: overwriteRow.relativePath,
            category: category,
            originalRelativePath: entry.relativePath,
          ),
        );
        totalBytes += entry.size;
        continue;
      }

      final target = await _computeTargetPath(
        entry: entry,
        category: category,
        rule: rule,
        timestamp: entry.modifiedAt,
      );
      var absolutePath = target.absolutePath;
      var relativePath = target.indexRelativePath;
      if (await File(_ioPath(absolutePath)).exists()) {
        final indexed = await _db.findIndexEntry(relativePath, category.name);
        if (indexed == null) {
          final altName = PathSanitizer.sanitizeFileName(
            PathSanitizer.conflictFileName(
              PathSanitizer.fileNameOf(absolutePath),
              _localName,
              _clock().toLocal(),
            ),
          );
          absolutePath = p.join(p.dirname(absolutePath), altName);
          final relativeDir = PathSanitizer.directoryOf(relativePath);
          relativePath = relativeDir.isEmpty
              ? altName
              : '$relativeDir/$altName';
        }
      }
      items.add(
        _PlanItem(
          action: _PlanAction.pull,
          entry: entry,
          existingRow: null,
          targetAbsolutePath: absolutePath,
          indexRelativePath: relativePath,
          category: category,
          originalRelativePath: entry.relativePath,
        ),
      );
      totalBytes += entry.size;
    }

    return _ReceivePlan(
      items: items,
      confirmSyncedRowIds: confirmSynced,
      totalBytes: totalBytes,
      skippedVideos: skippedVideos,
      skippedOversized: skippedOversized,
    );
  }

  Future<_TargetPath> _computeTargetPath({
    required ManifestEntry entry,
    required FileCategory category,
    required SyncRule rule,
    required DateTime timestamp,
  }) async {
    final safeName = PathSanitizer.sanitizeFileName(entry.fileName);
    if (_localIsPc) {
      final root = await _scanner.resolveRootFolderPath();
      if (root.isEmpty) {
        throw const SyncException(
          'Не выбрана корневая папка ПК для приёма файлов',
        );
      }
      final subpath = rule.targetSubpath.trim().isNotEmpty
          ? rule.targetSubpath.trim()
          : category.name;
      final layoutByDate =
          (await _db.getKv(KvKeys.layoutByDate, defaultValue: 'true')) !=
          'false';
      final String relativeRaw;
      if (layoutByDate) {
        final month = timestamp.toLocal().month.toString().padLeft(2, '0');
        relativeRaw = '$subpath/${timestamp.toLocal().year}/$month/$safeName';
      } else {
        relativeRaw = '$subpath/$safeName';
      }
      final sanitized = PathSanitizer.sanitizeRelativePath(relativeRaw);
      final absolutePath = p.joinAll(<String>[
        root,
        ...sanitized.sanitizedPath.split('/'),
      ]);
      return _TargetPath(
        absolutePath: absolutePath,
        indexRelativePath: sanitized.sanitizedPath,
      );
    }

    // Android: приём в системные папки LAN Sync или в исходную папку правила.
    final androidBase = await _scanner.resolveAndroidBasePath();
    final sourcePath = rule.sourcePath.trim();
    late final String baseDir;
    if (sourcePath.isNotEmpty) {
      baseDir = sourcePath;
    } else {
      switch (category) {
        case FileCategory.photos:
          baseDir = p.join(androidBase, 'DCIM', 'LAN Sync');
        case FileCategory.screenshots:
          baseDir = p.join(androidBase, 'Pictures', 'LAN Sync', 'Screenshots');
        case FileCategory.videos:
          baseDir = p.join(androidBase, 'Movies', 'LAN Sync');
        case FileCategory.documents:
          baseDir = p.join(androidBase, 'Download', 'LAN Sync');
        case FileCategory.custom:
        case FileCategory.contacts:
        case FileCategory.passwords:
          baseDir = p.join(androidBase, 'Download', 'LAN Sync', 'Custom');
      }
    }
    final subSegments = PathSanitizer.splitRelativeSegments(rule.targetSubpath)
        .map(PathSanitizer.sanitizeFileName)
        .toList();
    final targetDir = subSegments.isEmpty
        ? baseDir
        : p.joinAll(<String>[baseDir, ...subSegments]);
    final absolutePath = p.join(targetDir, safeName);
    String indexRelativePath;
    if (sourcePath.isNotEmpty) {
      indexRelativePath = subSegments.isEmpty
          ? safeName
          : '${subSegments.join('/')}/$safeName';
    } else {
      indexRelativePath = _stripBasePrefix(absolutePath, androidBase);
    }
    return _TargetPath(
      absolutePath: absolutePath,
      indexRelativePath: indexRelativePath,
    );
  }

  String _stripBasePrefix(String absolutePath, String basePath) {
    final normalizedAbsolute = absolutePath.replaceAll('\\', '/');
    final normalizedBase = basePath.replaceAll('\\', '/');
    final prefix = '${normalizedBase.toLowerCase()}/';
    if (normalizedAbsolute.toLowerCase().startsWith(prefix)) {
      return normalizedAbsolute.substring(prefix.length);
    }
    return normalizedAbsolute;
  }

  // ---------------------------------------------------------------------------
  // Клиент удалённого проводника
  // ---------------------------------------------------------------------------

  String _normalizeRemoteFolder(String raw) {
    final segments = PathSanitizer.splitRelativeSegments(raw)
        .map(PathSanitizer.sanitizeFileName)
        .toList(growable: false);
    return segments.join('/');
  }

  /// Запрашивает содержимое папки на сопряжённом устройстве.
  Future<RemoteListing> browseRemoteDirectory({
    String? peerId,
    String folder = '',
    String query = '',
    String? category,
    RemoteSortField? sort,
    RemoteSortOrder? order,
    int offset = 0,
    int limit = 200,
  }) async {
    final effectiveSort = sort ?? RemoteSortField.modified;
    final effectiveOrder =
        order ??
        (effectiveSort == RemoteSortField.size ||
                effectiveSort == RemoteSortField.name
            ? RemoteSortOrder.asc
            : RemoteSortOrder.desc);
    final effectiveOffset = offset < 0 ? 0 : offset;
    final effectiveLimit = limit < 1 ? 1 : (limit > 200 ? 200 : limit);
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_list',
      params: <String, dynamic>{
        'folder': _normalizeRemoteFolder(folder),
        'query': query.trim(),
        'category': category ?? '',
        'sort': effectiveSort.wireName,
        'order': effectiveOrder.wireName,
        'offset': effectiveOffset,
        'limit': effectiveLimit,
      },
      timeout: const Duration(seconds: 20),
    );
    final entries = <RemoteFileEntry>[];
    final rawEntries = response['entries'];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          try {
            final entry = RemoteFileEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (entry.relativePath.isNotEmpty && entry.sha256.isNotEmpty) {
              entries.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    final folders = <RemoteFolderEntry>[];
    final rawFolders = response['folders'];
    if (rawFolders is List) {
      for (final item in rawFolders) {
        if (item is Map) {
          try {
            final folderEntry = RemoteFolderEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (folderEntry.path.isNotEmpty) {
              folders.add(folderEntry);
            }
          } catch (_) {}
        }
      }
    }
    final rawCursor = response['nextCursor'];
    final nextCursor = rawCursor is num
        ? rawCursor.toInt()
        : int.tryParse('${rawCursor ?? ''}');
    final rawHasMore = response['hasMore'];
    final foldersTotal = (response['foldersTotal'] as num?)?.toInt();
    final entriesTotal = (response['entriesTotal'] as num?)?.toInt();
    final responseLimit = (response['limit'] as num?)?.toInt();
    final responseOffset = (response['offset'] as num?)?.toInt();
    return RemoteListing(
      entries: entries,
      folders: folders,
      total:
          (response['total'] as num?)?.toInt() ??
          entries.length + folders.length,
      foldersTotal: foldersTotal ?? folders.length,
      entriesTotal: entriesTotal ?? entries.length,
      offset: responseOffset ?? effectiveOffset,
      limit: responseLimit ?? effectiveLimit,
      hasMore: rawHasMore is bool ? rawHasMore : false,
      nextCursor: nextCursor,
      sort: RemoteSortField.parse(
        '${response['sort'] ?? effectiveSort.wireName}',
      ),
      order: RemoteSortOrder.parse(
        '${response['order'] ?? effectiveOrder.wireName}',
        fallback: effectiveOrder,
      ),
    );
  }

  /// Запрашивает список файлов на сопряжённом устройстве (плоский список).
  Future<List<RemoteFileEntry>> browseRemoteFiles({
    String? peerId,
    String query = '',
    String? category,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_list',
      params: <String, dynamic>{
        'query': query.trim(),
        'category': category ?? '',
      },
      timeout: const Duration(seconds: 20),
    );
    final result = <RemoteFileEntry>[];
    final raw = response['entries'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          try {
            final entry = RemoteFileEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (entry.relativePath.isNotEmpty && entry.sha256.isNotEmpty) {
              result.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }

  /// Создаёт папку на сопряжённом устройстве через удалённый проводник.
  Future<String> createRemoteFolder({
    required String parentFolder,
    required String name,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_mkdir',
      params: <String, dynamic>{'folder': parentFolder, 'name': name},
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException('${response['error'] ?? 'Не удалось создать папку'}');
    }
    return '${response['path'] ?? name}';
  }

  /// Переименовывает файл на сопряжённом устройстве.
  Future<String> renameRemoteEntry({
    required RemoteFileEntry entry,
    required String newName,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_rename',
      params: <String, dynamic>{
        'relativePath': entry.relativePath,
        'newName': newName,
      },
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException(
        '${response['error'] ?? 'Не удалось переименовать файл'}',
      );
    }
    return '${response['relativePath'] ?? entry.relativePath}';
  }

  /// Переименовывает папку на сопряжённом устройстве (диск + индекс).
  Future<String> renameRemoteFolder({
    required String path,
    required String newName,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_rename',
      params: <String, dynamic>{
        'relativePath': path,
        'newName': newName,
        'kind': 'folder',
      },
      timeout: const Duration(seconds: 20),
    );
    if (response['ok'] != true) {
      throw SyncException(
        '${response['error'] ?? 'Не удалось переименовать папку'}',
      );
    }
    return '${response['relativePath'] ?? path}';
  }

  /// Удаляет файл на сопряжённом устройстве (на ПК — в корзину версий).
  Future<void> deleteRemoteEntry(
    RemoteFileEntry entry, {
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_delete',
      params: <String, dynamic>{'relativePath': entry.relativePath},
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException('${response['error'] ?? 'Не удалось удалить файл'}');
    }
  }

  /// Удаляет папку на сопряжённом устройстве. Непустую папку можно удалить
  /// только с явным [recursive] = true (на ПК файлы перемещаются в корзину).
  Future<void> deleteRemoteFolder({
    required String path,
    bool recursive = false,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_delete',
      params: <String, dynamic>{
        'relativePath': path,
        'kind': 'folder',
        'recursive': recursive,
      },
      timeout: const Duration(seconds: 30),
    );
    if (response['ok'] != true) {
      throw SyncException('${response['error'] ?? 'Не удалось удалить папку'}');
    }
  }

  // ---------------------------------------------------------------------------
  // Офлайн-очередь удалённого проводника
  // ---------------------------------------------------------------------------

  bool _processingRemoteQueue = false;

  static const Set<String> _remoteQueueTypes = <String>{
    'upload',
    'download',
    'mkdir',
    'rename',
    'delete',
    'rename_folder',
    'delete_folder',
  };
  static const int _maxRemoteQueuePayloadBytes = 64 * 1024;
  static const int _maxRemoteQueueAttempts = 5;
  static const String _remoteQueueRetryPrefix = '__lansync_retry__:';

  bool _isValidRemoteQueueType(String type) => _remoteQueueTypes.contains(type);

  Object? _canonicalQueueJsonValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => '$key').toList()..sort();
      return <String, dynamic>{
        for (final key in keys) key: _canonicalQueueJsonValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalQueueJsonValue).toList(growable: false);
    }
    return value;
  }

  String _canonicalQueuePayload(Map<String, dynamic> payload) {
    return jsonEncode(_canonicalQueueJsonValue(payload));
  }

  void _validateRemoteQueuePeerId(String peerId) {
    if (peerId.length > 200) {
      throw ArgumentError('Идентификатор устройства в очереди слишком длинный');
    }
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(peerId)) {
      throw ArgumentError('Недопустимые символы в идентификаторе устройства');
    }
  }

  /// Проверяет, включён ли автоматический запуск очереди удалённого проводника
  /// при появлении соединения (`KvKeys.remoteQueueAuto`, по умолчанию включён).
  Future<bool> isRemoteQueueAutoEnabled() async {
    try {
      return (await _db.getKv(KvKeys.remoteQueueAuto, defaultValue: 'true')) !=
          'false';
    } catch (_) {
      return true;
    }
  }

  Future<void> _autoProcessRemoteQueue(String? peerId) async {
    try {
      if (!await isRemoteQueueAutoEnabled()) {
        return;
      }
      await processRemoteQueue(peerId: peerId, ignoreBackoff: true);
    } catch (_) {
      // Автозапуск очереди не должен ломать установление соединения.
    }
  }

  /// Декодирует метаданные ожидающей операции очереди (попытки/backoff),
  /// закодированные в поле `error` без изменения схемы БД.
  RemoteQueueMeta remoteQueueEntryMeta(RemoteQueueEntry row) {
    if (row.status == 'failed') {
      return RemoteQueueMeta(lastError: row.error);
    }
    final raw = row.error;
    if (raw.startsWith(_remoteQueueRetryPrefix)) {
      try {
        final decoded = jsonDecode(
          raw.substring(_remoteQueueRetryPrefix.length),
        );
        if (decoded is Map) {
          final attempts = (decoded['attempts'] as num?)?.toInt() ?? 0;
          final nextRaw = decoded['nextAt'];
          final nextAt = nextRaw is num
              ? DateTime.fromMillisecondsSinceEpoch(
                  nextRaw.toInt(),
                  isUtc: true,
                )
              : null;
          return RemoteQueueMeta(
            attempts: attempts,
            nextAttemptAt: nextAt,
            lastError: '${decoded['error'] ?? ''}',
          );
        }
      } catch (_) {
        // Повреждённые метаданные — показываем исходную строку ошибки.
      }
    }
    return RemoteQueueMeta(lastError: raw);
  }

  Duration _remoteQueueBackoff(int attempts) {
    const base = Duration(seconds: 5);
    const maxDelay = Duration(minutes: 5);
    var delay = base;
    for (var i = 1; i < attempts; i++) {
      delay *= 2;
      if (delay >= maxDelay) {
        return maxDelay;
      }
    }
    return delay;
  }

  Future<void> _deferRemoteQueueRow(
    RemoteQueueEntry row,
    RemoteQueueMeta meta,
    String error, {
    int? attemptsOverride,
  }) async {
    final rawAttempts = attemptsOverride ?? (meta.attempts + 1);
    final attempts = rawAttempts > 999 ? 999 : rawAttempts;
    final nextAt = _clock().toUtc().add(_remoteQueueBackoff(attempts));
    final encoded =
        '$_remoteQueueRetryPrefix${jsonEncode(<String, dynamic>{'attempts': attempts, 'nextAt': nextAt.millisecondsSinceEpoch, 'error': error})}';
    await _db.updateRemoteQueueEntry(row.id, status: 'pending', error: encoded);
  }

  bool _isOfflineRemoteError(Object error) {
    if (error is SocketException || error is LanHandshakeException) {
      return true;
    }
    if (error is SyncException) {
      final message = error.message.toLowerCase();
      return message.contains('нет соединения') ||
          message.contains('нет доступных') ||
          message.contains('не найдено в сети') ||
          message.contains('не удалось подключиться') ||
          message.contains('соединение закрыто');
    }
    return false;
  }

  bool _isTransientRemoteError(Object error) {
    if (error is FileTransferException) {
      final message = error.message.toLowerCase();
      final permanent =
          message.contains('отсутствует') ||
          message.contains('не найден') ||
          message.contains('контрольная сумма') ||
          message.contains('не совпадает') ||
          message.contains('отклонил') ||
          message.contains('не подтвердил') ||
          message.contains('превышает');
      return !permanent;
    }
    return error is TimeoutException ||
        error is SocketException ||
        error is LanHandshakeException ||
        error is RemoteCallException;
  }

  Map<String, dynamic> _decodeRemoteQueuePayload(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Повреждённые данные операции очереди');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<SecureConnection?> _remoteQueueConnection(String? peerId) async {
    final target = (peerId ?? '').trim();
    if (target.isNotEmpty) {
      final existing = _findConnectionForPeer(target);
      if (existing != null &&
          existing.isHandshakeComplete &&
          !existing.isClosed) {
        return existing;
      }
      final active = activeConnection;
      if (active != null && active.remoteDeviceId == target) {
        return active;
      }
      return null;
    }
    return activeConnection;
  }

  Future<int> enqueueRemoteOperation({
    String? peerId,
    required String type,
    required Map<String, dynamic> payload,
  }) async {
    final normalizedType = type.trim();
    if (!_isValidRemoteQueueType(normalizedType)) {
      throw ArgumentError.value(
        type,
        'type',
        'Неизвестный тип операции очереди',
      );
    }
    final normalizedPeer = (peerId ?? '').trim();
    _validateRemoteQueuePeerId(normalizedPeer);
    final canonical = _canonicalQueuePayload(payload);
    if (utf8.encode(canonical).length > _maxRemoteQueuePayloadBytes) {
      throw ArgumentError.value(
        'payload',
        'payload',
        'Операция очереди превышает допустимый размер',
      );
    }
    final existingRows = await _db.getRemoteQueueEntries(
      peerId: normalizedPeer.isEmpty ? null : normalizedPeer,
    );
    for (final row in existingRows) {
      if (row.peerId != normalizedPeer ||
          row.type != normalizedType ||
          row.status == 'done') {
        continue;
      }
      String existingCanonical;
      try {
        final decoded = jsonDecode(row.payloadJson);
        existingCanonical = decoded is Map
            ? _canonicalQueuePayload(Map<String, dynamic>.from(decoded))
            : row.payloadJson;
      } catch (_) {
        existingCanonical = row.payloadJson;
      }
      if (existingCanonical != canonical) {
        continue;
      }
      if (row.status == 'failed') {
        await _db.updateRemoteQueueEntry(row.id, status: 'pending', error: '');
      }
      return row.id;
    }
    return _db.insertRemoteQueueEntry(
      peerId: normalizedPeer,
      type: normalizedType,
      payloadJson: canonical,
      createdAt: _clock(),
    );
  }

  Future<String?> _validateRemoteQueuePayload(
    String type,
    Map<String, dynamic> payload,
  ) async {
    switch (type) {
      case 'upload':
        final localPath = '${payload['localPath'] ?? ''}'.trim();
        if (localPath.isEmpty) {
          return 'Не указан локальный файл для загрузки';
        }
        final folderRaw = '${payload['folder'] ?? ''}'.trim();
        if (folderRaw.isNotEmpty &&
            !PathSanitizer.isSafeRelativePath(folderRaw)) {
          return 'Недопустимый путь целевой папки';
        }
        return null;
      case 'download':
        final entry = RemoteFileEntry.fromJson(payload);
        if (entry.relativePath.trim().isEmpty ||
            !PathSanitizer.isSafeRelativePath(entry.relativePath)) {
          return 'Недопустимый путь файла в операции скачивания';
        }
        return null;
      case 'mkdir':
        if ('${payload['name'] ?? ''}'.trim().isEmpty) {
          return 'Не указано имя папки';
        }
        final folderRaw = '${payload['folder'] ?? ''}'.trim();
        if (folderRaw.isNotEmpty &&
            !PathSanitizer.isSafeRelativePath(folderRaw)) {
          return 'Недопустимый путь папки';
        }
        return null;
      case 'rename':
        final entry = RemoteFileEntry.fromJson(payload);
        if (entry.relativePath.trim().isEmpty ||
            !PathSanitizer.isSafeRelativePath(entry.relativePath)) {
          return 'Недопустимый путь файла';
        }
        if ('${payload['newName'] ?? ''}'.trim().isEmpty) {
          return 'Не указано новое имя';
        }
        return null;
      case 'delete':
        final entry = RemoteFileEntry.fromJson(payload);
        if (entry.relativePath.trim().isEmpty ||
            !PathSanitizer.isSafeRelativePath(entry.relativePath)) {
          return 'Недопустимый путь файла';
        }
        return null;
      case 'rename_folder':
        final path = '${payload['relativePath'] ?? ''}'.trim();
        if (path.isEmpty || !PathSanitizer.isSafeRelativePath(path)) {
          return 'Недопустимый путь папки';
        }
        if ('${payload['newName'] ?? ''}'.trim().isEmpty) {
          return 'Не указано новое имя папки';
        }
        return null;
      case 'delete_folder':
        final path = '${payload['relativePath'] ?? ''}'.trim();
        if (path.isEmpty || !PathSanitizer.isSafeRelativePath(path)) {
          return 'Недопустимый путь папки';
        }
        return null;
    }
    return 'Неизвестный тип операции очереди';
  }

  Future<void> _executeRemoteQueueOperation(
    String type,
    Map<String, dynamic> payload,
    String? targetPeer,
  ) async {
    switch (type) {
      case 'upload':
        final localPath = '${payload['localPath'] ?? ''}'.trim();
        if (!await File(localPath).exists()) {
          throw SyncException('Файл не найден: $localPath');
        }
        final folderValue = payload.containsKey('folder')
            ? '${payload['folder'] ?? ''}'
            : null;
        await uploadFileToRemote(
          localPath: localPath,
          peerId: targetPeer,
          category: _categoryFromName('${payload['category'] ?? ''}'),
          targetFolder: folderValue,
        );
      case 'download':
        final entry = RemoteFileEntry.fromJson(payload);
        final policy = RemoteDownloadConflictPolicy.parse(
          '${payload['policy'] ?? ''}',
        );
        await downloadRemoteFileWithPolicy(
          entry,
          peerId: targetPeer,
          policy: policy,
        );
      case 'mkdir':
        await createRemoteFolder(
          parentFolder: '${payload['folder'] ?? ''}',
          name: '${payload['name'] ?? ''}',
          peerId: targetPeer,
        );
      case 'rename':
        final entry = RemoteFileEntry.fromJson(payload);
        await renameRemoteEntry(
          entry: entry,
          newName: '${payload['newName'] ?? ''}',
          peerId: targetPeer,
        );
      case 'delete':
        final entry = RemoteFileEntry.fromJson(payload);
        await deleteRemoteEntry(entry, peerId: targetPeer);
      case 'rename_folder':
        await renameRemoteFolder(
          path: '${payload['relativePath'] ?? ''}',
          newName: '${payload['newName'] ?? ''}',
          peerId: targetPeer,
        );
      case 'delete_folder':
        await deleteRemoteFolder(
          path: '${payload['relativePath'] ?? ''}',
          recursive: payload['recursive'] == true,
          peerId: targetPeer,
        );
      default:
        throw SyncException('Неизвестный тип операции очереди: $type');
    }
  }

  Future<bool> _processRemoteQueueRow(
    RemoteQueueEntry row, {
    required bool ignoreBackoff,
  }) async {
    final now = _clock();
    final meta = remoteQueueEntryMeta(row);
    final nextAt = meta.nextAttemptAt;
    if (!ignoreBackoff &&
        nextAt != null &&
        nextAt.toUtc().isAfter(now.toUtc())) {
      return false;
    }
    if (!_isValidRemoteQueueType(row.type)) {
      await _db.updateRemoteQueueEntry(
        row.id,
        status: 'failed',
        error: 'Неизвестный тип операции очереди: ${row.type}',
      );
      return false;
    }
    Map<String, dynamic> payload;
    try {
      payload = _decodeRemoteQueuePayload(row.payloadJson);
    } catch (_) {
      await _db.updateRemoteQueueEntry(
        row.id,
        status: 'failed',
        error: 'Повреждённые данные операции очереди',
      );
      return false;
    }
    try {
      final validationError = await _validateRemoteQueuePayload(
        row.type,
        payload,
      );
      if (validationError != null) {
        await _db.updateRemoteQueueEntry(
          row.id,
          status: 'failed',
          error: validationError,
        );
        return false;
      }
      final targetPeer = row.peerId.isEmpty ? null : row.peerId;
      final connection = await _remoteQueueConnection(targetPeer);
      if (connection == null) {
        await _deferRemoteQueueRow(row, meta, 'Нет соединения с устройством');
        return false;
      }
      try {
        await _executeRemoteQueueOperation(row.type, payload, targetPeer);
        await _db.deleteRemoteQueueEntry(row.id);
        return true;
      } catch (error) {
        final stillConnected = await _remoteQueueConnection(targetPeer) != null;
        final offline = !stillConnected || _isOfflineRemoteError(error);
        if (offline) {
          await _deferRemoteQueueRow(row, meta, '$error');
          return false;
        }
        if (_isTransientRemoteError(error)) {
          final nextAttempts = meta.attempts + 1;
          if (nextAttempts >= _maxRemoteQueueAttempts) {
            await _db.updateRemoteQueueEntry(
              row.id,
              status: 'failed',
              error: '$error',
            );
            return false;
          }
          await _deferRemoteQueueRow(
            row,
            meta,
            '$error',
            attemptsOverride: nextAttempts,
          );
          return false;
        }
        await _db.updateRemoteQueueEntry(
          row.id,
          status: 'failed',
          error: '$error',
        );
        return false;
      }
    } catch (error) {
      // Неожиданная ошибка валидации/обработки — операция не должна зависать.
      await _db.updateRemoteQueueEntry(
        row.id,
        status: 'failed',
        error: '$error',
      );
      return false;
    }
  }

  Future<int> processRemoteQueue({
    String? peerId,
    bool includeFailed = false,
    bool ignoreBackoff = false,
  }) async {
    if (_processingRemoteQueue) {
      return 0;
    }
    _processingRemoteQueue = true;
    var done = 0;
    final filterPeer = (peerId ?? '').trim();
    try {
      if (includeFailed) {
        await _db.resetFailedRemoteQueueEntries(
          peerId: filterPeer.isEmpty ? null : filterPeer,
        );
      }
      final rows = await _db.getRemoteQueueEntries(
        status: 'pending',
        peerId: filterPeer.isEmpty ? null : filterPeer,
      );
      final effectiveIgnoreBackoff = ignoreBackoff || includeFailed;
      for (final row in rows) {
        if (await _processRemoteQueueRow(
          row,
          ignoreBackoff: effectiveIgnoreBackoff,
        )) {
          done++;
        }
      }
      if (done > 0) {
        await _log(
          category: FileCategory.custom.name,
          fileName: 'Удалённый проводник',
          direction: 'remote',
          status: SyncLogStatus.success.name,
          message: 'Выполнено операций из офлайн-очереди: $done',
        );
      }
    } finally {
      _processingRemoteQueue = false;
    }
    return done;
  }

  /// Повторяет одну операцию очереди: сбрасывает `failed`/backoff в `pending`
  /// и (при [runNow]) пытается выполнить её немедленно.
  Future<bool> retryRemoteQueueEntry(int id, {bool runNow = true}) async {
    final rows = await _db.getRemoteQueueEntries();
    RemoteQueueEntry? row;
    for (final candidate in rows) {
      if (candidate.id == id) {
        row = candidate;
        break;
      }
    }
    if (row == null) {
      return false;
    }
    await _db.updateRemoteQueueEntry(id, status: 'pending', error: '');
    if (!runNow) {
      return true;
    }
    if (_processingRemoteQueue) {
      return true;
    }
    _processingRemoteQueue = true;
    try {
      final refreshedRows = await _db.getRemoteQueueEntries();
      RemoteQueueEntry? refreshed;
      for (final candidate in refreshedRows) {
        if (candidate.id == id) {
          refreshed = candidate;
          break;
        }
      }
      if (refreshed == null) {
        return true;
      }
      return await _processRemoteQueueRow(refreshed, ignoreBackoff: true);
    } finally {
      _processingRemoteQueue = false;
    }
  }

  FileCategory? _categoryFromName(String name) {
    for (final category in FileCategory.values) {
      if (category.isFileCategory && category.name == name) {
        return category;
      }
    }
    return null;
  }

  /// Количество ожидающих операций офлайн-очереди (при непустом [peerId] —
  /// только для указанного устройства).
  Future<int> pendingRemoteQueueCount({String? peerId}) async {
    final rows = await _db.getRemoteQueueEntries(
      status: 'pending',
      peerId: (peerId ?? '').trim().isEmpty ? null : peerId!.trim(),
    );
    return rows.length;
  }

  /// Очищает офлайн-очередь операций (при непустом [peerId] — только его).
  Future<void> clearRemoteQueue({String? peerId}) async {
    await _db.clearRemoteQueueEntries(
      peerId: (peerId ?? '').trim().isEmpty ? null : peerId!.trim(),
    );
  }

  /// Включено ли сжатие чанков в настройках (по умолчанию включено).
  Future<bool> _chunkCompressionEnabled() async {
    try {
      return (await _db.getKv(
            KvKeys.compressionEnabled,
            defaultValue: 'true',
          )) !=
          'false';
    } catch (_) {
      return true;
    }
  }

  FileCategory _inferCategoryFromPath(String path) {
    final ext = p.extension(path).toLowerCase();
    if (const <String>{
      '.jpg',
      '.jpeg',
      '.png',
      '.gif',
      '.webp',
      '.bmp',
      '.heic',
      '.heif',
    }.contains(ext)) {
      return FileCategory.photos;
    }
    if (const <String>{
      '.mp4',
      '.mov',
      '.mkv',
      '.avi',
      '.webm',
      '.3gp',
      '.m4v',
    }.contains(ext)) {
      return FileCategory.videos;
    }
    return FileCategory.documents;
  }

  /// RPC: принимающая сторона начинает приём файла, отправленного через push.
  Future<Map<String, dynamic>> _handleRemoteUploadBegin(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final sha256 = _paramString(params, 'sha256').trim();
    final fileNameRaw = _paramString(params, 'fileName').trim();
    final size = (params['size'] as num?)?.toInt() ?? -1;
    final category = fileCategoryFromWire(_paramString(params, 'category'));
    if (transferId.isEmpty ||
        sha256.isEmpty ||
        fileNameRaw.isEmpty ||
        size < 0) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректные параметры загрузки',
      };
    }
    if (!category.isFileCategory) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Недопустимая категория файла',
      };
    }
    final senderName = connection.peer?.name ?? 'Сопряжённое устройство';
    final hasFolderParam = params.containsKey('folder');
    final folderRaw = _paramString(params, 'folder');
    String? targetFolder;
    if (hasFolderParam) {
      targetFolder = _safeRemoteFolderOrNull(folderRaw);
      if (targetFolder == null) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Недопустимый путь целевой папки',
        };
      }
    }
    try {
      final safeName = PathSanitizer.sanitizeFileName(fileNameRaw);
      if (safeName.isEmpty || safeName == 'unnamed') {
        return <String, dynamic>{
          'ok': false,
          'error': 'Недопустимое имя файла',
        };
      }
      final rules = await _rulesForPeer(connection.remoteDeviceId);
      SyncRule? rule;
      for (final candidate in rules) {
        if (candidate.category == category.name &&
            candidate.enabled &&
            SyncDirectionX.parse(candidate.direction)
                .allowsReceive(localIsPc: _localIsPc)) {
          rule = candidate;
          break;
        }
      }
      if (rule == null) {
        return <String, dynamic>{
          'ok': false,
          'error':
              'Приём категории «${category.label}» запрещён правилами синхронизации',
        };
      }
      final maxReceiveMb =
          int.tryParse(
            await _db.getKv(KvKeys.maxReceiveFileSizeMb, defaultValue: '0') ??
                '0',
          ) ??
          0;
      if (maxReceiveMb > 0 && size > maxReceiveMb * 1024 * 1024) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Файл превышает лимит размера при приёме ($maxReceiveMb МБ)',
        };
      }
      final rulesEngine = RulesEngine(db: _db, clock: _clock);
      final automationRules = await rulesEngine.loadRules();
      final contextRelativePath =
          targetFolder != null && targetFolder.isNotEmpty
          ? '$targetFolder/$safeName'
          : safeName;
      final ruleContext = FileRuleContext(
        peerName: senderName,
        peerPlatform: connection.peer?.platform ?? '',
        category: category.name,
        relativePath: contextRelativePath,
        sizeBytes: size,
      );
      if (!rulesEngine.allowsPeer(automationRules, ruleContext) ||
          rulesEngine.shouldSkipFile(automationRules, ruleContext)) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Загрузка отклонена правилами автоматизации',
        };
      }
      final now = _clock();
      late String absolutePath;
      late String relativePath;
      if (targetFolder != null && targetFolder.isNotEmpty) {
        final root = await _scanner.resolveRootFolderPath();
        if (root.trim().isEmpty) {
          return <String, dynamic>{
            'ok': false,
            'error': 'Корневая папка не выбрана',
          };
        }
        if (_isProtectedRemoteFolder(targetFolder)) {
          return <String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь целевой папки',
          };
        }
        final parts = <String>[...targetFolder.split('/'), safeName];
        absolutePath = PathSanitizer.joinAbsolute(root, parts);
        if (!_isRemotePathInsideRoot(root, absolutePath)) {
          return <String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь целевой папки',
          };
        }
        relativePath = parts.join('/');
      } else {
        final entry = ManifestEntry(
          relativePath: safeName,
          category: category,
          size: size,
          modifiedAt: now,
          sha256: sha256,
        );
        final target = await _computeTargetPath(
          entry: entry,
          category: category,
          rule: rule,
          timestamp: now,
        );
        absolutePath = target.absolutePath;
        relativePath = target.indexRelativePath;
      }
      if (await File(_ioPath(absolutePath)).exists() ||
          await File('${_ioPath(absolutePath)}.part').exists()) {
        final baseAlt = PathSanitizer.sanitizeFileName(
          PathSanitizer.conflictFileName(
            PathSanitizer.fileNameOf(absolutePath),
            senderName,
            now.toLocal(),
          ),
        );
        var altName = baseAlt;
        var candidateAbsolute = p.join(p.dirname(absolutePath), altName);
        var counter = 1;
        while (await File(_ioPath(candidateAbsolute)).exists() ||
            await File('${_ioPath(candidateAbsolute)}.part').exists()) {
          final dot = baseAlt.lastIndexOf('.');
          final stem = dot > 0 ? baseAlt.substring(0, dot) : baseAlt;
          final extension = dot > 0 ? baseAlt.substring(dot) : '';
          altName = PathSanitizer.sanitizeFileName(
            '${stem}_$counter$extension',
          );
          candidateAbsolute = p.join(p.dirname(absolutePath), altName);
          counter++;
        }
        absolutePath = candidateAbsolute;
        final relativeDir = PathSanitizer.directoryOf(relativePath);
        relativePath = relativeDir.isEmpty ? altName : '$relativeDir/$altName';
      }
      final future = FilePushReceiver.receive(
        connection: connection,
        crypto: _crypto,
        transferId: transferId,
        expectedSha256: sha256,
        expectedSize: size,
        targetAbsolutePath: _ioPath(absolutePath),
      );
      // Ошибка станет известна в remote_upload_finish; подавляем unhandled error.
      unawaited(future.then((_) {}, onError: (Object _) {}));
      _incomingUploads[transferId] = _IncomingUpload(
        future: future,
        absolutePath: absolutePath,
        indexRelativePath: relativePath,
        originalRelativePath: safeName,
        category: category,
        sha256: sha256,
        size: size,
        modifiedAt: now.toUtc(),
        senderName: senderName,
        connection: connection,
      );
      return <String, dynamic>{'ok': true};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  /// RPC: завершение push-загрузки — проверка SHA-256, индексация и ответ.
  Future<Map<String, dynamic>> _handleRemoteUploadFinish(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final upload = _incomingUploads.remove(transferId);
    if (upload == null) {
      return <String, dynamic>{'ok': false, 'error': 'Загрузка не найдена'};
    }
    try {
      final received = await upload.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw const FileTransferException(
          'Не удалось завершить приём загружаемого файла',
        ),
      );
      await _db.upsertIndexEntry(
        relativePath: upload.indexRelativePath,
        absolutePath: upload.absolutePath,
        category: upload.category.name,
        size: upload.size,
        modifiedAt: upload.modifiedAt,
        sha256: upload.sha256,
        syncState: SyncFileState.synced.name,
        lastSyncedAt: _clock(),
        originalRelativePath: upload.originalRelativePath,
      );
      await _log(
        category: upload.category.name,
        fileName: PathSanitizer.fileNameOf(upload.indexRelativePath),
        direction: 'upload',
        status: SyncLogStatus.success.name,
        message:
            'Получен файл от ${upload.senderName} через загрузку на устройство (${_formatBytes(upload.size)}): ${upload.indexRelativePath}',
      );
      return <String, dynamic>{
        'ok': true,
        'relativePath': upload.indexRelativePath,
        'size': received.size,
      };
    } catch (error) {
      await _log(
        category: upload.category.name,
        fileName: upload.originalRelativePath,
        direction: 'upload',
        status: SyncLogStatus.error.name,
        message:
            'Ошибка приёма загружаемого файла от ${upload.senderName}: $error',
      );
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Directory> _chatAttachmentsRoot() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory(p.join(support.path, 'chat_attachments'));
    } catch (_) {
      return Directory(
        p.join(Directory.systemTemp.path, 'lan_sync_chat_attachments'),
      );
    }
  }

  /// RPC: принимающая сторона начинает приём вложения LAN-чата.
  Future<Map<String, dynamic>> _handleChatAttachmentBegin(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final messageId = _paramString(params, 'messageId').trim();
    final fileNameRaw = _paramString(params, 'fileName').trim();
    final sha256 = _paramString(params, 'sha256').trim();
    final size = (params['size'] as num?)?.toInt() ?? -1;
    if (transferId.isEmpty ||
        messageId.isEmpty ||
        fileNameRaw.isEmpty ||
        sha256.isEmpty ||
        size < 0) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректные параметры вложения',
      };
    }
    final senderName = connection.peer?.name ?? 'Сопряжённое устройство';
    if (size > 200 * 1024 * 1024) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Вложение больше 200 МБ отклонено',
      };
    }
    try {
      final rulesEngine = RulesEngine(db: _db, clock: _clock);
      final automationRules = await rulesEngine.loadRules();
      if (!rulesEngine.allowsPeer(
        automationRules,
        FileRuleContext(
          peerName: senderName,
          peerPlatform: connection.peer?.platform ?? '',
        ),
      )) {
        return <String, dynamic>{
          'ok': false,
          'error':
              'Вложения от этого устройства отключены правилом автоматизации',
        };
      }
      final root = await _chatAttachmentsRoot();
      final safeSender = PathSanitizer.sanitizeFileName(senderName);
      final safeMessage = PathSanitizer.sanitizeFileName(messageId);
      final safeName = PathSanitizer.sanitizeFileName(fileNameRaw);
      final dir = Directory(p.join(root.path, safeSender, safeMessage));
      await dir.create(recursive: true);
      final targetPath = p.join(dir.path, safeName);
      final future = FilePushReceiver.receive(
        connection: connection,
        crypto: _crypto,
        transferId: transferId,
        expectedSha256: sha256,
        expectedSize: size,
        targetAbsolutePath: _ioPath(targetPath),
      );
      unawaited(future.then((_) {}, onError: (Object _) {}));
      _incomingChatUploads[transferId] = _IncomingChatUpload(
        future: future,
        messageId: messageId,
        senderName: senderName,
        fileName: safeName,
        connection: connection,
      );
      return <String, dynamic>{'ok': true};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  /// RPC: завершение приёма вложения LAN-чата и привязка пути к сообщению.
  Future<Map<String, dynamic>> _handleChatAttachmentFinish(
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final upload = _incomingChatUploads.remove(transferId);
    if (upload == null) {
      return <String, dynamic>{'ok': false, 'error': 'Вложение не найдено'};
    }
    try {
      final received = await upload.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw const FileTransferException(
          'Не удалось завершить приём вложения чата',
        ),
      );
      final savedPath = PathSanitizer.stripWindowsLongPathPrefix(received.path);
      await _chatService?.setAttachmentPath(upload.messageId, savedPath);
      await _log(
        category: FileCategory.custom.name,
        fileName: upload.fileName,
        direction: 'chat',
        status: SyncLogStatus.success.name,
        message:
            'Получено вложение LAN-чата от ${upload.senderName} (${_formatBytes(received.size)}): $savedPath',
      );
      return <String, dynamic>{'ok': true, 'size': received.size};
    } catch (error) {
      await _log(
        category: FileCategory.custom.name,
        fileName: upload.fileName,
        direction: 'chat',
        status: SyncLogStatus.error.name,
        message:
            'Ошибка приёма вложения LAN-чата от ${upload.senderName}: $error',
      );
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Directory> _clipboardIncomingRoot() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory(p.join(support.path, 'clipboard_incoming'));
    } catch (_) {
      return Directory(
        p.join(Directory.systemTemp.path, 'lan_sync_clipboard_incoming'),
      );
    }
  }

  Future<void> _deleteIncomingClipboardFile(String targetPath) async {
    if (targetPath.trim().isEmpty) {
      return;
    }
    try {
      final file = File(_ioPath(targetPath));
      if (await file.exists()) {
        await file.delete();
      }
      final part = File(_ioPath('$targetPath.part'));
      if (await part.exists()) {
        await part.delete();
      }
      final parent = Directory(p.dirname(targetPath));
      if (await parent.exists()) {
        final empty = await parent.list(followLinks: false).isEmpty;
        if (empty) {
          await parent.delete();
        }
      }
    } catch (_) {
      // Временный файл мог быть уже удалён сервисом.
    }
  }

  /// RPC: принимающая сторона начинает приём изображения/файла LAN Clipboard.
  Future<Map<String, dynamic>> _handleClipboardFileBegin(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final clipboard = _clipboardService;
    if (clipboard == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'LAN Clipboard недоступен',
      };
    }
    final transferId = _paramString(params, 'transferId').trim();
    final kind = _paramString(params, 'kind').trim();
    final fileNameRaw = _paramString(params, 'fileName').trim();
    final mimeRaw = _paramString(params, 'mime').trim();
    final sha256 = _paramString(params, 'sha256').trim().toLowerCase();
    final size = (params['size'] as num?)?.toInt() ?? -1;
    if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(transferId)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректный идентификатор передачи',
      };
    }
    if (kind != 'image' && kind != 'file') {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректный тип файла буфера обмена',
      };
    }
    if (fileNameRaw.isEmpty ||
        fileNameRaw == '.' ||
        fileNameRaw == '..' ||
        fileNameRaw.contains('/') ||
        fileNameRaw.contains('\\') ||
        fileNameRaw.contains('\x00')) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя файла'};
    }
    if (sha256.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректная контрольная сумма файла',
      };
    }
    if (size < 0) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Некорректный размер файла',
      };
    }
    if (kind == 'image' && size > LanClipboardService.maxClipboardImageBytes) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Изображение больше 16 МБ отклонено',
      };
    }
    if (kind == 'file' && size > LanClipboardService.maxClipboardFileBytes) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл больше 100 МБ отклонён',
      };
    }
    if (_incomingClipboardUploads.length >=
        LanClipboardService.maxClipboardFiles) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Слишком много одновременных передач в буфер обмена',
      };
    }
    if (_incomingClipboardUploads.containsKey(transferId)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Передача с таким идентификатором уже существует',
      };
    }
    final autoReceive = await clipboard.isAutoReceiveFilesEnabled();
    if (!autoReceive) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Приём файлов в буфер обмена отключён в настройках',
      };
    }
    final safeName = PathSanitizer.sanitizeFileName(fileNameRaw);
    if (safeName.isEmpty || safeName == '.' || safeName == '..') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя файла'};
    }
    String? batchId;
    int? batchIndex;
    int? batchTotal;
    final batchIdRaw = _paramString(params, 'batchId').trim();
    if (batchIdRaw.isNotEmpty) {
      if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(batchIdRaw)) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Некорректный идентификатор пакета файлов',
        };
      }
      batchIndex = (params['batchIndex'] as num?)?.toInt() ?? 0;
      batchTotal = (params['batchTotal'] as num?)?.toInt() ?? 1;
      if (batchIndex < 0 ||
          batchTotal < 1 ||
          batchTotal > LanClipboardService.maxClipboardFiles ||
          batchIndex >= batchTotal) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Некорректные параметры пакета файлов',
        };
      }
      batchId = batchIdRaw;
    }
    try {
      final mime = mimeRaw.isEmpty
          ? LanClipboardService.mimeForClipboardFileName(safeName, kind: kind)
          : mimeRaw;
      final senderName = connection.peer?.name ?? 'Сопряжённое устройство';
      final safeSender = PathSanitizer.sanitizeFileName(senderName);
      final root = await _clipboardIncomingRoot();
      final dir = Directory(p.join(root.path, safeSender, transferId));
      await dir.create(recursive: true);
      final targetPath = p.join(dir.path, safeName);
      final control = TransferControl(transferId: transferId);
      final future = FilePushReceiver.receive(
        connection: connection,
        crypto: _crypto,
        transferId: transferId,
        expectedSha256: sha256,
        expectedSize: size,
        targetAbsolutePath: _ioPath(targetPath),
        control: control,
      );
      // Ошибка станет известна в clipboard_file_finish; подавляем unhandled.
      unawaited(future.then((_) {}, onError: (Object _) {}));
      _incomingClipboardUploads[transferId] = _IncomingClipboardUpload(
        future: future,
        control: control,
        kind: kind,
        fileName: safeName,
        mime: mime,
        sha256: sha256,
        size: size,
        senderName: senderName,
        connection: connection,
        targetPath: targetPath,
        batchId: batchId,
        batchIndex: batchIndex,
        batchTotal: batchTotal,
      );
      return <String, dynamic>{'ok': true};
    } catch (_) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Не удалось начать приём файла в буфер обмена',
      };
    }
  }

  /// RPC: завершение приёма файла LAN Clipboard и запись в буфер получателя.
  Future<Map<String, dynamic>> _handleClipboardFileFinish(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final upload = _incomingClipboardUploads.remove(transferId);
    if (upload == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Передача файла не найдена',
      };
    }
    final clipboard = _clipboardService;
    if (clipboard == null) {
      await _deleteIncomingClipboardFile(upload.targetPath);
      return <String, dynamic>{
        'ok': false,
        'error': 'LAN Clipboard недоступен',
      };
    }
    try {
      final received = await upload.future.timeout(
        const Duration(minutes: 2),
        onTimeout: () => throw const FileTransferException(
          'Не удалось завершить приём файла в буфер обмена',
        ),
      );
      final savedPath = PathSanitizer.stripWindowsLongPathPrefix(received.path);
      await clipboard.handleIncomingFile(
        connection,
        filePath: savedPath,
        kind: upload.kind,
        fileName: upload.fileName,
        mime: upload.mime,
        size: upload.size,
        sha256: upload.sha256,
        batchId: upload.batchId,
        batchIndex: upload.batchIndex,
        batchTotal: upload.batchTotal,
      );
      return <String, dynamic>{'ok': true, 'size': received.size};
    } on ClipboardException catch (error) {
      await _deleteIncomingClipboardFile(upload.targetPath);
      return <String, dynamic>{'ok': false, 'error': error.message};
    } catch (_) {
      await _deleteIncomingClipboardFile(upload.targetPath);
      await _log(
        category: FileCategory.custom.name,
        fileName: PathSanitizer.sanitizeFileName(upload.fileName),
        direction: 'clipboard',
        status: SyncLogStatus.error.name,
        message: 'Ошибка приёма файла LAN Clipboard от ${upload.senderName}',
      );
      return <String, dynamic>{
        'ok': false,
        'error': 'Не удалось принять файл в буфер обмена',
      };
    }
  }

  /// RPC: отмена приёма файла LAN Clipboard.
  Future<Map<String, dynamic>> _handleClipboardFileAbort(
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId').trim();
    final upload = _incomingClipboardUploads.remove(transferId);
    if (upload != null) {
      upload.control.cancel(reason: 'Передача отменена отправителем');
      await _deleteIncomingClipboardFile(upload.targetPath);
    }
    return <String, dynamic>{'ok': true};
  }

  /// Загружает вложение чата по push-протоколу на удалённое устройство.
  Future<void> _uploadChatAttachment(
    SecureConnection connection,
    String messageId,
    String localPath,
  ) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw const SyncException('Файл вложения чата не найден на диске');
    }
    final size = await file.length();
    final sha256 = await _crypto.sha256File(file.path);
    final fileName = p.basename(localPath);
    final compressFile = shouldCompressFile(
      fileName,
      await _chunkCompressionEnabled(),
    );
    final peerName = connection.peer?.name ?? 'peer';
    final transferId = 'chat-$messageId-${_crypto.randomHex(4)}';
    final startedAt = _clock();
    final control = TransferControl(transferId: transferId);
    _registerTransferControl(transferId, control, connection: connection);
    _upsertTransfer(
      TransferRecord(
        id: transferId,
        peerId: connection.remoteDeviceId ?? '',
        peerName: peerName,
        fileName: fileName,
        category: FileCategory.custom,
        receivedBytes: 0,
        totalBytes: size,
        speedBytesPerSecond: 0,
        incoming: false,
        startedAt: startedAt,
        updatedAt: startedAt,
        status: TransferRecordStatus.active,
        localPath: localPath,
        sha256: sha256,
        remoteRelativePath: fileName,
      ),
    );
    var began = false;
    try {
      final begin = await connection.request(
        'chat_attachment_begin',
        params: <String, dynamic>{
          'transferId': transferId,
          'messageId': messageId,
          'fileName': fileName,
          'size': size,
          'sha256': sha256,
        },
        timeout: const Duration(seconds: 20),
      );
      if (begin['ok'] != true) {
        throw SyncException(
          'Партнёр отклонил вложение чата: ${begin['error'] ?? begin}',
        );
      }
      began = true;
      final stopwatch = Stopwatch()..start();
      await FileTransferSender.sendFile(
        connection: connection,
        transferId: transferId,
        file: file,
        remoteRelativePath: fileName,
        category: FileCategory.custom,
        sha256: sha256,
        size: size,
        chunkSize: _crypto.chunkSize,
        compress: compressFile,
        onProgress: (sentBytes, totalBytes, _) {
          if (control.isCancelled) {
            return;
          }
          _markControlActivity(control);
          final seconds = stopwatch.elapsedMicroseconds / 1000000.0;
          final speed = seconds > 0 ? sentBytes / seconds : 0.0;
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: sentBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
            ),
          );
        },
        control: control,
      );
      final finish = await connection.request(
        'chat_attachment_finish',
        params: <String, dynamic>{'transferId': transferId},
        timeout: const Duration(minutes: 2),
      );
      if (finish['ok'] != true) {
        throw SyncException(
          'Партнёр не подтвердил приём вложения: ${finish['error'] ?? finish}',
        );
      }
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          receivedBytes: size,
          totalBytes: size,
          speedBytesPerSecond: 0,
          status: TransferRecordStatus.completed,
          updatedAt: _clock(),
          error: null,
          paused: false,
        ),
      );
    } catch (error) {
      if (!_handleTransferControlTermination(transferId, control)) {
        _updateTransfer(
          transferId,
          (current) => current.copyWith(
            status: TransferRecordStatus.failed,
            paused: false,
            speedBytesPerSecond: 0,
            updatedAt: _clock(),
            error: '$error',
          ),
        );
      }
      if (began && !connection.isClosed) {
        try {
          await connection.request(
            'chat_attachment_abort',
            params: <String, dynamic>{'transferId': transferId},
            timeout: const Duration(seconds: 5),
          );
        } catch (_) {}
      }
      rethrow;
    } finally {
      _unregisterTransferControl(transferId, control);
    }
  }

  /// Загружает локальный файл на сопряжённое устройство (push по E2EE-каналу)
  /// в целевую папку категории на удалённой стороне. Возвращает относительный
  /// путь файла на удалённом устройстве.
  Future<String> uploadFileToRemote({
    required String localPath,
    String? peerId,
    FileCategory? category,
    String? targetFolder,
    void Function(int sentBytes, int totalBytes, double speed)? onProgress,
  }) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw SyncException('Файл не найден: $localPath');
    }
    final size = await file.length();
    final sha256 = await _crypto.sha256File(file.path);
    final targetCategory = category ?? _inferCategoryFromPath(localPath);
    String? normalizedFolder;
    if (targetFolder != null) {
      final rawFolder = targetFolder.trim();
      if (rawFolder.isNotEmpty &&
          !PathSanitizer.isSafeRelativePath(rawFolder)) {
        throw const SyncException('Недопустимый путь целевой папки');
      }
      normalizedFolder = _safeRemoteFolderOrNull(rawFolder);
      if (normalizedFolder == null) {
        throw const SyncException('Недопустимый путь целевой папки');
      }
    }
    final connection = await _ensureServiceConnection(peerId: peerId);
    final peerName = connection.peer?.name ?? 'peer';
    final fileName = p.basename(localPath);
    final shortSha = sha256.length >= 8 ? sha256.substring(0, 8) : sha256;
    final transferId = 'upload-${_crypto.randomHex(6)}-$shortSha';
    final startedAt = _clock();
    final compressFile = shouldCompressFile(
      fileName,
      await _chunkCompressionEnabled(),
    );
    final control = TransferControl(transferId: transferId);
    _registerTransferControl(transferId, control, connection: connection);
    _upsertTransfer(
      TransferRecord(
        id: transferId,
        peerId: connection.remoteDeviceId ?? '',
        peerName: peerName,
        fileName: fileName,
        category: targetCategory,
        receivedBytes: 0,
        totalBytes: size,
        speedBytesPerSecond: 0,
        incoming: false,
        startedAt: startedAt,
        updatedAt: startedAt,
        status: TransferRecordStatus.active,
        localPath: localPath,
        sha256: sha256,
        remoteRelativePath: fileName,
      ),
    );
    var began = false;
    try {
      final beginParams = <String, dynamic>{
        'transferId': transferId,
        'fileName': fileName,
        'category': targetCategory.name,
        'size': size,
        'sha256': sha256,
      };
      if (normalizedFolder != null) {
        beginParams['folder'] = normalizedFolder;
      }
      final begin = await connection.request(
        'remote_upload_begin',
        params: beginParams,
        timeout: const Duration(seconds: 20),
      );
      if (begin['ok'] != true) {
        throw SyncException(
          'Удалённое устройство отклонило загрузку: ${begin['error'] ?? begin}',
        );
      }
      began = true;
      final stopwatch = Stopwatch()..start();
      await FileTransferSender.sendFile(
        connection: connection,
        transferId: transferId,
        file: file,
        remoteRelativePath: fileName,
        category: targetCategory,
        sha256: sha256,
        size: size,
        chunkSize: _crypto.chunkSize,
        compress: compressFile,
        onProgress: (sentBytes, totalBytes, _) {
          if (control.isCancelled) {
            return;
          }
          _markControlActivity(control);
          final seconds = stopwatch.elapsedMicroseconds / 1000000.0;
          final speed = seconds > 0 ? sentBytes / seconds : 0.0;
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: sentBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
            ),
          );
          onProgress?.call(sentBytes, totalBytes, speed);
        },
        control: control,
      );
      final finish = await connection.request(
        'remote_upload_finish',
        params: <String, dynamic>{'transferId': transferId},
        timeout: const Duration(minutes: 2),
      );
      if (finish['ok'] != true) {
        throw SyncException(
          'Удалённое устройство не подтвердило загрузку: ${finish['error'] ?? finish}',
        );
      }
      final relativePath = '${finish['relativePath'] ?? fileName}';
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          receivedBytes: size,
          totalBytes: size,
          speedBytesPerSecond: 0,
          status: TransferRecordStatus.completed,
          updatedAt: _clock(),
          error: null,
          paused: false,
          remoteRelativePath: relativePath,
        ),
      );
      await _log(
        category: targetCategory.name,
        fileName: fileName,
        direction: 'upload',
        status: SyncLogStatus.success.name,
        message:
            'Файл отправлен на устройство $peerName (${_formatBytes(size)}): $relativePath',
      );
      return relativePath;
    } catch (error) {
      if (!_handleTransferControlTermination(transferId, control)) {
        _updateTransfer(
          transferId,
          (current) => current.copyWith(
            status: TransferRecordStatus.failed,
            paused: false,
            speedBytesPerSecond: 0,
            updatedAt: _clock(),
            error: '$error',
          ),
        );
      }
      if (began && !connection.isClosed) {
        try {
          await connection.request(
            'remote_upload_abort',
            params: <String, dynamic>{'transferId': transferId},
            timeout: const Duration(seconds: 5),
          );
        } catch (_) {}
      }
      rethrow;
    } finally {
      _unregisterTransferControl(transferId, control);
    }
  }

  /// Отменяет активную передачу удалённого проводника по удалённому пути
  /// (скачивание) или локальному пути (загрузка).
  Future<bool> cancelActiveRemoteTransfer({
    String? remoteRelativePath,
    String? localPath,
  }) async {
    final remotePath = (remoteRelativePath ?? '').trim();
    final local = (localPath ?? '').trim();
    for (final record in _transfers) {
      if (record.status != TransferRecordStatus.active) {
        continue;
      }
      final matchesRemote =
          remotePath.isNotEmpty && record.remoteRelativePath == remotePath;
      final matchesLocal =
          local.isNotEmpty &&
          (record.localPath == local ||
              (record.localPath.isNotEmpty &&
                  p.normalize(record.localPath) == p.normalize(local)));
      if (matchesRemote || matchesLocal) {
        return cancelTransfer(record.id);
      }
    }
    return false;
  }

  Future<String> _remotePeerDisplayName(String? peerId) async {
    final target = (peerId ?? '').trim();
    SecureConnection? connection;
    if (target.isEmpty) {
      connection = activeConnection;
    } else {
      connection = _findConnectionForPeer(target);
      final active = activeConnection;
      if (connection == null &&
          active != null &&
          active.remoteDeviceId == target) {
        connection = active;
      }
    }
    if (connection != null) {
      final peer = connection.peer;
      if (peer != null) {
        final peerName = peer.name.trim();
        if (peerName.isNotEmpty) {
          return peerName;
        }
      }
    }
    if (target.isNotEmpty) {
      try {
        final paired = await lookupPairedPeer(_db, target);
        if (paired != null && paired.name.trim().isNotEmpty) {
          return paired.name;
        }
      } catch (_) {}
    }
    return 'peer';
  }

  Future<Directory> _resolveRemoteDownloadBaseDir() async {
    Directory? base;
    try {
      base = await _downloadsDirProvider?.call();
    } catch (_) {
      base = null;
    }
    if (base == null) {
      try {
        base = await getDownloadsDirectory();
      } catch (_) {
        base = null;
      }
    }
    if (base == null && Platform.isAndroid) {
      try {
        base = await getExternalStorageDirectory();
      } catch (_) {
        base = null;
      }
    }
    if (base == null) {
      try {
        base = await getApplicationDocumentsDirectory();
      } catch (_) {
        base = null;
      }
    }
    return base ?? Directory.systemTemp;
  }

  Future<String> _remoteDownloadTargetPath(
    RemoteFileEntry entry,
    String remoteName,
  ) async {
    final safePeer = PathSanitizer.sanitizeFileName(remoteName);
    final safeRelative = PathSanitizer.sanitizeRelativePath(entry.relativePath);
    final base = await _resolveRemoteDownloadBaseDir();
    final dir = Directory(
      p.join(base.path, 'LAN Sync Remote', safePeer, entry.category.name),
    );
    return PathSanitizer.joinAbsolute(
      dir.path,
      PathSanitizer.splitRelativeSegments(safeRelative.sanitizedPath),
    );
  }

  Future<String> _uniqueRemoteConflictPath(
    String targetPath,
    String remoteName,
  ) async {
    final dir = p.dirname(targetPath);
    final originalName = PathSanitizer.sanitizeFileName(p.basename(targetPath));
    final baseAlt = PathSanitizer.sanitizeFileName(
      PathSanitizer.conflictFileName(
        originalName,
        remoteName,
        _clock().toLocal(),
      ),
    );
    var altName = baseAlt;
    var candidate = p.join(dir, altName);
    var counter = 1;
    while (await File(_ioPath(candidate)).exists() ||
        await File('${_ioPath(candidate)}.part').exists()) {
      final dot = baseAlt.lastIndexOf('.');
      final stem = dot > 0 ? baseAlt.substring(0, dot) : baseAlt;
      final extension = dot > 0 ? baseAlt.substring(dot) : '';
      altName = PathSanitizer.sanitizeFileName('${stem}_$counter$extension');
      candidate = p.join(dir, altName);
      counter++;
    }
    return candidate;
  }

  /// Проверяет, существует ли уже локальный файл для [entry], и возвращает
  /// путь + уникальное имя конфликта (для диалога выбора политики в UI).
  Future<RemoteDownloadProbe> probeRemoteDownload(
    RemoteFileEntry entry, {
    String? peerId,
  }) async {
    final remoteName = await _remotePeerDisplayName(peerId);
    final targetPath = await _remoteDownloadTargetPath(entry, remoteName);
    final exists = await File(_ioPath(targetPath)).exists();
    final conflictPath = exists
        ? await _uniqueRemoteConflictPath(targetPath, remoteName)
        : targetPath;
    return RemoteDownloadProbe(
      targetPath: PathSanitizer.stripWindowsLongPathPrefix(targetPath),
      conflictPath: PathSanitizer.stripWindowsLongPathPrefix(conflictPath),
      exists: exists,
    );
  }

  /// Скачивает выбранный файл с сопряжённого устройства в папку
  /// `Загрузки/LAN Sync Remote/<устройство>/<категория>/...` с докачкой и
  /// выбранной политикой разрешения конфликта локального файла.
  Future<RemoteDownloadResult> downloadRemoteFileWithPolicy(
    RemoteFileEntry entry, {
    String? peerId,
    void Function(int receivedBytes, int totalBytes, double speed)? onProgress,
    RemoteDownloadConflictPolicy policy =
        RemoteDownloadConflictPolicy.overwrite,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final remoteName = connection.peer?.name ?? 'peer';
    final requestedPath = await _remoteDownloadTargetPath(entry, remoteName);
    final existingBefore = await File(_ioPath(requestedPath)).exists();
    var targetPath = requestedPath;
    if (existingBefore && policy == RemoteDownloadConflictPolicy.skip) {
      await _log(
        category: entry.category.name,
        fileName: entry.fileName,
        direction: 'download',
        status: SyncLogStatus.success.name,
        message:
            'Файл уже существует — скачивание из удалённого проводника пропущено: $requestedPath',
      );
      return RemoteDownloadResult(
        path: PathSanitizer.stripWindowsLongPathPrefix(requestedPath),
        requestedPath: PathSanitizer.stripWindowsLongPathPrefix(requestedPath),
        skipped: true,
        conflict: true,
      );
    }
    if (existingBefore && policy == RemoteDownloadConflictPolicy.rename) {
      targetPath = await _uniqueRemoteConflictPath(requestedPath, remoteName);
    }
    await Directory(p.dirname(targetPath)).create(recursive: true);
    final shortSha = entry.sha256.length >= 8
        ? entry.sha256.substring(0, 8)
        : entry.sha256;
    final transferId = 'remote-${_crypto.randomHex(6)}-$shortSha';
    final startedAt = _clock();
    final compressFile = shouldCompressFile(
      entry.relativePath,
      await _chunkCompressionEnabled(),
    );
    final control = TransferControl(transferId: transferId);
    _registerTransferControl(transferId, control, connection: connection);
    _upsertTransfer(
      TransferRecord(
        id: transferId,
        peerId: connection.remoteDeviceId ?? '',
        peerName: remoteName,
        fileName: entry.fileName,
        category: entry.category,
        receivedBytes: 0,
        totalBytes: entry.size,
        speedBytesPerSecond: 0,
        incoming: true,
        startedAt: startedAt,
        updatedAt: startedAt,
        status: TransferRecordStatus.active,
        localPath: targetPath,
        sha256: entry.sha256,
        remoteRelativePath: entry.relativePath,
      ),
    );
    try {
      final received = await FileTransferReceiver.receive(
        connection: connection,
        crypto: _crypto,
        transferId: transferId,
        remoteRelativePath: entry.relativePath,
        category: entry.category,
        expectedSha256: entry.sha256,
        expectedSize: entry.size,
        targetAbsolutePath: _ioPath(targetPath),
        chunkSize: _adaptiveReceiveChunkSize(entry.size),
        adaptiveChunk: true,
        compress: compressFile,
        onProgress: (receivedBytes, totalBytes, speed) {
          if (control.isCancelled) {
            return;
          }
          _markControlActivity(control);
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
            ),
          );
          onProgress?.call(receivedBytes, totalBytes, speed);
        },
        control: control,
      );
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          receivedBytes: entry.size,
          totalBytes: entry.size,
          speedBytesPerSecond: 0,
          status: TransferRecordStatus.completed,
          updatedAt: _clock(),
          error: null,
          paused: false,
        ),
      );
      try {
        await File(_ioPath(targetPath))
            .setLastModified(entry.modifiedAt.toLocal());
      } catch (_) {}
      final finalPath = PathSanitizer.stripWindowsLongPathPrefix(received.path);
      await _log(
        category: entry.category.name,
        fileName: entry.fileName,
        direction: 'download',
        status: SyncLogStatus.success.name,
        message:
            'Скачан по требованию из удалённого проводника (${_formatBytes(entry.size)}): $finalPath',
      );
      return RemoteDownloadResult(
        path: finalPath,
        requestedPath: PathSanitizer.stripWindowsLongPathPrefix(requestedPath),
        conflict: existingBefore,
        renamed: targetPath != requestedPath,
      );
    } catch (error) {
      if (!_handleTransferControlTermination(transferId, control)) {
        _updateTransfer(
          transferId,
          (current) => current.copyWith(
            status: TransferRecordStatus.failed,
            paused: false,
            speedBytesPerSecond: 0,
            updatedAt: _clock(),
            error: '$error',
          ),
        );
      }
      rethrow;
    } finally {
      _unregisterTransferControl(transferId, control);
    }
  }

  /// Скачивает выбранный файл с сопряжённого устройства в папку
  /// `Загрузки/LAN Sync Remote/<устройство>/<категория>/...` с докачкой.
  /// Возвращает фактический локальный путь (для skipped — путь существующего
  /// файла). Для получения подробного результата используйте
  /// [downloadRemoteFileWithPolicy].
  Future<String> downloadRemoteFile(
    RemoteFileEntry entry, {
    String? peerId,
    void Function(int receivedBytes, int totalBytes, double speed)? onProgress,
    RemoteDownloadConflictPolicy policy =
        RemoteDownloadConflictPolicy.overwrite,
  }) async {
    final result = await downloadRemoteFileWithPolicy(
      entry,
      peerId: peerId,
      onProgress: onProgress,
      policy: policy,
    );
    return result.path;
  }

  /// Скачивает файл с сопряжённого устройства во временную папку для
  /// предпросмотра в удалённом проводнике (без сохранения в «Загрузки»).
  Future<String> fetchRemoteFileToTemp(
    RemoteFileEntry entry, {
    String? peerId,
    void Function(int receivedBytes, int totalBytes, double speed)? onProgress,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final remoteName = connection.peer?.name ?? 'peer';
    Directory base;
    try {
      base = await getTemporaryDirectory();
    } catch (_) {
      base = Directory.systemTemp;
    }
    final dir = Directory(
      p.join(
        base.path,
        'lan_sync_preview',
        PathSanitizer.sanitizeFileName(remoteName),
      ),
    );
    await dir.create(recursive: true);
    final safeName = PathSanitizer.sanitizeFileName(entry.fileName);
    final prefix = entry.sha256.length >= 8
        ? entry.sha256.substring(0, 8)
        : 'preview';
    final targetPath = p.join(dir.path, '${prefix}_$safeName');
    final transferId = 'preview-${_crypto.randomHex(6)}-$prefix';
    final startedAt = _clock();
    final compressFile = shouldCompressFile(
      entry.relativePath,
      await _chunkCompressionEnabled(),
    );
    final control = TransferControl(transferId: transferId);
    _registerTransferControl(transferId, control, connection: connection);
    _upsertTransfer(
      TransferRecord(
        id: transferId,
        peerId: connection.remoteDeviceId ?? '',
        peerName: remoteName,
        fileName: entry.fileName,
        category: entry.category,
        receivedBytes: 0,
        totalBytes: entry.size,
        speedBytesPerSecond: 0,
        incoming: true,
        startedAt: startedAt,
        updatedAt: startedAt,
        status: TransferRecordStatus.active,
        localPath: targetPath,
        sha256: entry.sha256,
        remoteRelativePath: entry.relativePath,
      ),
    );
    try {
      final received = await FileTransferReceiver.receive(
        connection: connection,
        crypto: _crypto,
        transferId: transferId,
        remoteRelativePath: entry.relativePath,
        category: entry.category,
        expectedSha256: entry.sha256,
        expectedSize: entry.size,
        targetAbsolutePath: _ioPath(targetPath),
        chunkSize: _adaptiveReceiveChunkSize(entry.size),
        adaptiveChunk: true,
        compress: compressFile,
        onProgress: (receivedBytes, totalBytes, speed) {
          if (control.isCancelled) {
            return;
          }
          _markControlActivity(control);
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
            ),
          );
          onProgress?.call(receivedBytes, totalBytes, speed);
        },
        control: control,
      );
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          receivedBytes: entry.size,
          totalBytes: entry.size,
          speedBytesPerSecond: 0,
          status: TransferRecordStatus.completed,
          updatedAt: _clock(),
          error: null,
          paused: false,
        ),
      );
      return PathSanitizer.stripWindowsLongPathPrefix(received.path);
    } catch (error) {
      if (!_handleTransferControlTermination(transferId, control)) {
        _updateTransfer(
          transferId,
          (current) => current.copyWith(
            status: TransferRecordStatus.failed,
            paused: false,
            speedBytesPerSecond: 0,
            updatedAt: _clock(),
            error: '$error',
          ),
        );
      }
      rethrow;
    } finally {
      _unregisterTransferControl(transferId, control);
    }
  }

  // ---------------------------------------------------------------------------
  // Вспомогательные методы
  // ---------------------------------------------------------------------------

  String _receiveDirectionName(FileCategory category) {
    return _localIsPc
        ? SyncDirection.phoneToPc.name
        : SyncDirection.pcToPhone.name;
  }

  String _ioPath(String path) => PathSanitizer.applyWindowsLongPathPrefix(path);

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes Б';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.toStringAsFixed(1)} КБ';
    }
    final mb = kb / 1024;
    if (mb < 1024) {
      return '${mb.toStringAsFixed(1)} МБ';
    }
    final gb = mb / 1024;
    return '${gb.toStringAsFixed(2)} ГБ';
  }

  String _formatDuration(Duration duration) {
    if (duration.inMinutes <= 0) {
      return '${(duration.inMilliseconds / 1000).toStringAsFixed(1)} с';
    }
    return '${duration.inMinutes} мин ${duration.inSeconds % 60} с';
  }

  /// Останавливает слушателей и освобождает поток состояния.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelRequested = true;
    _signalPauseAbort();
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _cycleWatchdogActive = false;
    for (final timer in _watchdogCloseTimers.values.toList(growable: false)) {
      timer.cancel();
    }
    _watchdogCloseTimers.clear();
    for (final control in _transferControls.values) {
      control.cancel();
    }
    _transferControls.clear();
    _transferConnections.clear();
    for (final upload in _incomingClipboardUploads.values) {
      upload.control.cancel(reason: 'Движок остановлен');
      unawaited(_deleteIncomingClipboardFile(upload.targetPath));
    }
    _incomingClipboardUploads.clear();
    for (final perConnection in _pullControls.values) {
      for (final control in perConnection.values) {
        control.cancel(reason: 'Движок остановлен');
      }
    }
    _pullControls.clear();
    _controlActivityAt.clear();
    _watchdogReportedControls.clear();
    _lastTransferPersistAt.clear();
    // Закрываем соединения, чтобы разбудить зависшие RPC и завершить worker'ы.
    final connections = <SecureConnection>{
      ..._attachedConnections,
      ?_lastActiveConnection,
    };
    for (final connection in connections) {
      if (!connection.isClosed) {
        try {
          await connection.close(reason: 'Движок остановлен');
        } catch (_) {}
      }
    }
    _attachedConnections.clear();
    _lastActiveConnection = null;
    final active = _activeSync;
    if (active != null) {
      try {
        await active.timeout(const Duration(seconds: 5));
      } catch (_) {}
      _activeSync = null;
    }
    await _serverConnectionSubscription?.cancel();
    _serverConnectionSubscription = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
    if (!_transfersController.isClosed) {
      await _transfersController.close();
    }
  }
}
