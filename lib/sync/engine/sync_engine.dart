/// Движок дельта-синхронизации LAN Sync.
///
/// Отвечает за обмен манифестами, соблюдение направлений, контроль батареи и
/// свободного места, раскладку файлов на ПК, локальную корзину версий,
/// разрешение конфликтов, дедупликацию по SHA-256 и вызовы syncNow/pause/resume.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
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
import '../../network/transport/transport_client.dart';
import '../../network/transport/transport_server.dart';
import '../../vault/contacts/contacts_sync_service.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../chat/lan_chat_service.dart';
import '../clipboard/lan_clipboard_service.dart';
import '../device/device_control_service.dart';
import '../notifications/notification_mirror_service.dart';
import '../scanner/file_scanner.dart';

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
       _clock = clock ?? DateTime.now;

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
  final DateTime Function() _clock;

  PasswordVaultService? _passwordVault;
  ContactsSyncService? _contactsSync;
  LanClipboardService? _clipboardService;
  LanChatService? _chatService;
  NotificationMirrorService? _notificationMirror;
  DeviceControlService? _deviceControl;

  final StreamController<SyncEngineSnapshot> _stateController =
      StreamController<SyncEngineSnapshot>.broadcast();
  final StreamController<List<TransferRecord>> _transfersController =
      StreamController<List<TransferRecord>>.broadcast();
  final List<TransferRecord> _transfers = <TransferRecord>[];
  final Map<String, _IncomingUpload> _incomingUploads =
      <String, _IncomingUpload>{};
  final Map<String, _IncomingChatUpload> _incomingChatUploads =
      <String, _IncomingChatUpload>{};
  static const int _maxTransferHistory = 150;
  bool _cancelRequested = false;
  SyncEngineSnapshot _snapshot = const SyncEngineSnapshot();
  final Set<SecureConnection> _attachedConnections = <SecureConnection>{};
  final Set<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>{};

  StreamSubscription<SecureConnection>? _serverConnectionSubscription;
  bool _initialized = false;
  bool _disposed = false;
  bool _paused = false;
  Completer<void>? _resumeCompleter;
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

  void _emitTransfers() {
    if (!_disposed && !_transfersController.isClosed) {
      _transfersController.add(
        List<TransferRecord>.unmodifiable(_transfers.reversed),
      );
    }
  }

  void _upsertTransfer(TransferRecord record) {
    final index = _transfers.indexWhere((item) => item.id == record.id);
    if (index >= 0) {
      _transfers[index] = record;
    } else {
      _transfers.add(record);
      if (_transfers.length > _maxTransferHistory) {
        _transfers.removeRange(0, _transfers.length - _maxTransferHistory);
      }
    }
    _emitTransfers();
  }

  void _updateTransfer(
    String id,
    TransferRecord Function(TransferRecord) update,
  ) {
    final index = _transfers.indexWhere((item) => item.id == id);
    if (index < 0) {
      return;
    }
    _transfers[index] = update(_transfers[index]);
    _emitTransfers();
  }

  /// Отменяет текущую синхронизацию (активный файл прерывается, .part
  /// сохраняется для докачки при следующем запуске).
  Future<void> cancelCurrentSync() async {
    _cancelRequested = true;
    final active = _transfers
        .where((item) => item.status == TransferRecordStatus.active)
        .toList(growable: false);
    for (final record in active) {
      _upsertTransfer(
        record.copyWith(
          status: TransferRecordStatus.cancelled,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: 'Отменено пользователем',
        ),
      );
    }
    _emit(
      _snapshot.copyWith(
        speedBytesPerSecond: 0,
        currentFile: null,
        currentCategory: null,
        pauseReason: 'Синхронизация отменена пользователем',
        lastError: null,
        paused: _paused,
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
  }) {
    _passwordVault = passwordVault ?? _passwordVault;
    _contactsSync = contactsSync ?? _contactsSync;
    _clipboardService = clipboardService ?? _clipboardService;
    _chatService = chatService ?? _chatService;
    _notificationMirror = notificationMirror ?? _notificationMirror;
    _deviceControl = deviceControl ?? _deviceControl;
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
    unawaited(processRemoteQueue(peerId: connection.remoteDeviceId));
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

  void _attachConnection(SecureConnection connection) {
    if (!_attachedConnections.add(connection)) {
      return;
    }
    connection.registerMethodHandler(
      'manifest_request',
      _handleManifestRequest,
    );
    connection.registerMethodHandler(
      'file_pull',
      (params) => _handleFilePull(connection, params),
    );
    connection.registerMethodHandler('vault_snapshot', (params) async {
      final vault = _passwordVault;
      if (vault == null) {
        return <String, dynamic>{'initialized': false};
      }
      final rules = await _db.getRules();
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
      final rules = await _db.getRules();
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
      final rules = await _db.getRules();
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
      final rules = await _db.getRules();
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
    connection.registerMethodHandler('remote_list', _handleRemoteList);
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
        _incomingUploads.removeWhere(
          (_, upload) => upload.connection == connection,
        );
        _incomingChatUploads.removeWhere(
          (_, upload) => upload.connection == connection,
        );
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
    _snapshot = next;
    if (!_disposed && !_stateController.isClosed) {
      _stateController.add(next);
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

  Future<void> _waitIfPaused() async {
    while (_paused) {
      final completer = _resumeCompleter;
      if (completer != null) {
        await completer.future;
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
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
    if (_paused) {
      _emit(
        _snapshot.copyWith(paused: true, pauseReason: 'Пауза пользователя'),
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
    if (!await _prepareSyncCycle(auto: auto)) {
      return;
    }
    final startedAt = _clock();
    try {
      await _scanner.scan();
      if (_localIsPc) {
        await cleanupTrash();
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
  }

  Future<void> _syncAllPeersInternal({required bool auto}) async {
    if (!await _prepareSyncCycle(auto: auto)) {
      return;
    }
    final startedAt = _clock();
    try {
      await _scanner.scan();
      if (_localIsPc) {
        await cleanupTrash();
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
        if (_cancelRequested) {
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
    if (outcome.cancelled || _cancelRequested) {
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
        ),
      );
      return;
    }
    try {
      await _db.setKv(KvKeys.lastSyncAt, '${now.millisecondsSinceEpoch}');
    } catch (_) {}

    final hasConnectionDrop = connection.isClosed && outcome.errors.isNotEmpty;
    final phase = outcome.phase != EnginePhase.idle
        ? outcome.phase
        : (hasConnectionDrop ? EnginePhase.error : EnginePhase.idle);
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
      ),
    );
  }

  Future<void> _handleSyncError(Object error, String fileName) async {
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

  Future<_SyncOutcome> _runSync(
    SecureConnection connection,
    String? limits,
  ) async {
    final outcome = _SyncOutcome();
    if (_cancelRequested) {
      outcome.cancelled = true;
      return outcome;
    }
    final peer = connection.peer!;
    final rules = await _db.getRules();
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
        if (_cancelRequested) {
          outcome.cancelled = true;
          break;
        }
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
          _upsertTransfer(
            TransferRecord(
              id: transferId,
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
              chunkSize: _crypto.chunkSize,
              allowDelta: true,
              compress: chunkCompression,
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
                _updateTransfer(
                  transferId,
                  (current) => current.copyWith(
                    receivedBytes: receivedBytes,
                    totalBytes: totalBytes,
                    speedBytesPerSecond: speed,
                    updatedAt: _clock(),
                    status: TransferRecordStatus.active,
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
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.cancelled,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: 'Отменено пользователем',
                ),
              );
              outcome.cancelled = true;
              break;
            }
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                status: TransferRecordStatus.failed,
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
          } on RemoteCallException catch (error) {
            if (_cancelRequested) {
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.cancelled,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: 'Отменено пользователем',
                ),
              );
              outcome.cancelled = true;
              break;
            }
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                status: TransferRecordStatus.failed,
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
          } on FileSystemException catch (error) {
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                status: TransferRecordStatus.failed,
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
              _updateTransfer(
                transferId,
                (current) => current.copyWith(
                  status: TransferRecordStatus.cancelled,
                  speedBytesPerSecond: 0,
                  updatedAt: _clock(),
                  error: 'Отменено пользователем',
                ),
              );
              outcome.cancelled = true;
              break;
            }
            _updateTransfer(
              transferId,
              (current) => current.copyWith(
                status: TransferRecordStatus.failed,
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

    if (outcome.phase == EnginePhase.idle &&
        !outcome.cancelled &&
        !_cancelRequested) {
      await _syncVaultServices(connection, rules, outcome);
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
  // RPC-обработчики: манифест и отдача файлов
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _handleManifestRequest(
    Map<String, dynamic> params,
  ) async {
    final requested = <String>{};
    final rawCategories = params['categories'];
    if (rawCategories is List) {
      for (final raw in rawCategories) {
        requested.add('$raw');
      }
    }
    final rules = await _db.getRules();
    final enabledCategories = <String>{
      for (final rule in rules)
        if (rule.enabled) rule.category,
    };
    final rows = await _db.getAllIndexEntries();
    final identity = await _crypto.loadOrCreateIdentity();
    final entries = <Map<String, dynamic>>[];
    final seenDeleted = <String>{};
    for (final row in rows) {
      if (!requested.contains(row.category) ||
          !enabledCategories.contains(row.category)) {
        continue;
      }
      final category = fileCategoryFromWire(row.category);
      if (!category.isFileCategory || row.sha256.isEmpty) {
        continue;
      }
      if (row.syncState == SyncFileState.deleted.name) {
        if (!seenDeleted.add('${row.category}|${row.sha256}')) {
          continue;
        }
        entries.add(
          ManifestEntry(
            relativePath: row.relativePath,
            category: category,
            size: row.size,
            modifiedAt: row.modifiedAt,
            sha256: row.sha256,
            deleted: true,
          ).toJson(),
        );
      } else if (row.syncState != SyncFileState.failed.name) {
        entries.add(
          ManifestEntry(
            relativePath: row.relativePath,
            category: category,
            size: row.size,
            modifiedAt: row.modifiedAt,
            sha256: row.sha256,
          ).toJson(),
        );
      }
    }
    return <String, dynamic>{
      'deviceId': identity.deviceId,
      'deviceName': _localName,
      'devicePlatform': _localPlatform,
      'entries': entries,
      'generatedAt': _clock().toUtc().millisecondsSinceEpoch,
    };
  }

  Future<Map<String, dynamic>> _handleFilePull(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId');
    if (transferId.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не передан transferId'};
    }
    final sha256 = _paramString(params, 'sha256');
    if (sha256.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не передан sha256'};
    }
    final category = fileCategoryFromWire(_paramString(params, 'category'));
    final relativePath = _paramString(params, 'relativePath');
    final offset = (params['offset'] as num?)?.toInt() ?? 0;
    final compress = params['compress'] != false;
    final delta = params['delta'] == true;
    final rawDeltaBlockSize = (params['deltaBlockSize'] as num?)?.toInt();
    final rawDeltaHashes = params['deltaHashes'];
    List<String>? deltaHashes;
    var deltaBlockSize = 256 * 1024;

    FileIndexEntry? row = await _db.findIndexEntry(relativePath, category.name);
    if (row == null ||
        row.sha256 != sha256 ||
        row.syncState == SyncFileState.deleted.name) {
      row =
          await _db.findActiveBySha(sha256, category: category.name) ??
          await _db.findActiveBySha(sha256);
    }
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл отсутствует в индексе отправителя',
      };
    }
    final file = File(_ioPath(row.absolutePath));
    if (!await file.exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден на диске: ${row.relativePath}',
      };
    }
    final actualSize = await file.length();
    if (actualSize != row.size) {
      return <String, dynamic>{
        'ok': false,
        'error':
            'Размер файла изменился после индексации (ожидалось ${row.size}, фактически $actualSize)',
      };
    }
    // Валидация параметров дельты от пира: недопустимый размер блока или
    // завышенный список хешей не должен приводить к OOM/CPU-нагрузке —
    // в таком случае дельта игнорируется и выполняется полная передача.
    if (delta &&
        rawDeltaBlockSize != null &&
        rawDeltaBlockSize >= 64 * 1024 &&
        rawDeltaBlockSize <= 4 * 1024 * 1024 &&
        rawDeltaHashes is List &&
        rawDeltaHashes.length <= 1 << 20) {
      final expectedBlocks = actualSize <= 0
          ? 0
          : (actualSize + rawDeltaBlockSize - 1) ~/ rawDeltaBlockSize;
      if (expectedBlocks > 0 && rawDeltaHashes.length == expectedBlocks) {
        deltaBlockSize = rawDeltaBlockSize;
        deltaHashes = rawDeltaHashes
            .map((item) => '$item')
            .toList(growable: false);
      }
    }
    final result = await FileTransferSender.sendFile(
      connection: connection,
      transferId: transferId,
      file: file,
      remoteRelativePath: row.relativePath,
      category: category,
      sha256: sha256,
      size: row.size,
      startOffset: offset,
      chunkSize: _crypto.chunkSize,
      compress: compress,
      deltaBlockHashes: deltaHashes,
      deltaBlockSize: deltaBlockSize,
    );
    final deltaNote = result['deltaUsed'] == true
        ? ', дельта: переиспользовано ${_formatBytes((result['bytesReused'] as num?)?.toInt() ?? 0)}'
        : '';
    await _log(
      category: row.category,
      fileName: PathSanitizer.fileNameOf(row.relativePath),
      direction: _localIsPc
          ? SyncDirection.pcToPhone.name
          : SyncDirection.phoneToPc.name,
      status: SyncLogStatus.success.name,
      message: 'Отправлен файл (${_formatBytes(row.size)})$deltaNote',
    );
    return result;
  }

  String _paramString(Map<String, dynamic> params, String key) {
    final value = params[key];
    return value is String ? value : (value == null ? '' : '$value');
  }

  // ---------------------------------------------------------------------------
  // Удалённый проводник: список файлов партнёра и скачивание по требованию
  // ---------------------------------------------------------------------------

  String _normalizeRemoteFolder(String raw) {
    final segments = PathSanitizer.splitRelativeSegments(raw)
        .map(PathSanitizer.sanitizeFileName)
        .toList(growable: false);
    return segments.join('/');
  }

  Future<Map<String, dynamic>> _handleRemoteList(
    Map<String, dynamic> params,
  ) async {
    final query = _paramString(params, 'query').trim().toLowerCase();
    final categoryFilter = _paramString(params, 'category').trim();
    final hasFolder = params.containsKey('folder');
    final folder = _normalizeRemoteFolder(_paramString(params, 'folder'));
    final rules = await _db.getRules();
    final enabledCategories = <String>{
      for (final rule in rules)
        if (rule.enabled) rule.category,
    };
    final rows = await _db.getAllIndexEntries();
    final matching = <FileIndexEntry>[];
    for (final row in rows) {
      if (row.syncState == SyncFileState.deleted.name ||
          row.syncState == SyncFileState.failed.name ||
          row.sha256.isEmpty) {
        continue;
      }
      if (!enabledCategories.contains(row.category)) {
        continue;
      }
      if (categoryFilter.isNotEmpty && row.category != categoryFilter) {
        continue;
      }
      if (query.isNotEmpty && !row.relativePath.toLowerCase().contains(query)) {
        continue;
      }
      matching.add(row);
    }
    matching.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));

    // Старый формат (без параметра folder): плоский список всех файлов.
    if (!hasFolder) {
      final limited = matching.length > 1000
          ? matching.sublist(0, 1000)
          : matching;
      return <String, dynamic>{
        'entries': limited.map(_remoteFileJson).toList(growable: false),
        'total': matching.length,
      };
    }

    final folders = <String, ({int count, DateTime modifiedAt})>{};
    final entries = <Map<String, dynamic>>[];
    for (final row in matching) {
      final relative = row.relativePath.replaceAll('\\', '/');
      String remainder;
      if (folder.isEmpty) {
        remainder = relative;
      } else if (relative == folder) {
        continue;
      } else if (relative.startsWith('$folder/')) {
        remainder = relative.substring(folder.length + 1);
      } else {
        continue;
      }
      final slash = remainder.indexOf('/');
      if (slash > 0) {
        final childName = remainder.substring(0, slash);
        final childPath = folder.isEmpty ? childName : '$folder/$childName';
        final existing = folders[childPath];
        folders[childPath] = (
          count: (existing?.count ?? 0) + 1,
          modifiedAt:
              existing == null || row.modifiedAt.isAfter(existing.modifiedAt)
              ? row.modifiedAt
              : existing.modifiedAt,
        );
      } else if (remainder.isNotEmpty) {
        entries.add(_remoteFileJson(row));
      }
    }
    // Физические подпапки (включая только что созданные пустые).
    try {
      final root = await _scanner.resolveRootFolderPath();
      if (root.trim().isNotEmpty) {
        final basePath = folder.isEmpty
            ? root
            : p.joinAll(<String>[root, ...folder.split('/')]);
        final dir = Directory(_ioPath(basePath));
        if (await dir.exists()) {
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is! Directory) {
              continue;
            }
            final name = p.basename(entity.path);
            if (name.isEmpty || name.startsWith('.')) {
              continue;
            }
            final childPath = folder.isEmpty ? name : '$folder/$name';
            folders.putIfAbsent(
              childPath,
              () => (count: 0, modifiedAt: _clock()),
            );
          }
        }
      }
    } catch (_) {
      // Физический каталог недоступен — показываем только индекс.
    }
    final folderList =
        folders.entries
            .map(
              (entry) => <String, dynamic>{
                'path': entry.key,
                'name': entry.key.contains('/')
                    ? entry.key.substring(entry.key.lastIndexOf('/') + 1)
                    : entry.key,
                'count': entry.value.count,
                'modifiedAt': entry.value.modifiedAt
                    .toUtc()
                    .millisecondsSinceEpoch,
              },
            )
            .toList()
          ..sort(
            (a, b) => '${a['name']}'.toLowerCase().compareTo(
              '${b['name']}'.toLowerCase(),
            ),
          );
    if (entries.length > 1000) {
      entries.removeRange(1000, entries.length);
    }
    return <String, dynamic>{
      'folder': folder,
      'folders': folderList,
      'entries': entries,
      'total': folderList.length + entries.length,
    };
  }

  Map<String, dynamic> _remoteFileJson(FileIndexEntry row) {
    return <String, dynamic>{
      'relativePath': row.relativePath,
      'category': row.category,
      'size': row.size,
      'modifiedAt': row.modifiedAt.toUtc().millisecondsSinceEpoch,
      'sha256': row.sha256,
    };
  }

  /// Запрашивает содержимое папки на сопряжённом устройстве.
  Future<RemoteListing> browseRemoteDirectory({
    String? peerId,
    String folder = '',
    String query = '',
    String? category,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_list',
      params: <String, dynamic>{
        'folder': _normalizeRemoteFolder(folder),
        'query': query.trim(),
        'category': category ?? '',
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
    return RemoteListing(
      entries: entries,
      folders: folders,
      total:
          (response['total'] as num?)?.toInt() ??
          entries.length + folders.length,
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

  Future<FileIndexEntry?> _findRemoteRow(String relativePath) async {
    final normalized = relativePath.replaceAll('\\', '/');
    final rows = await _db.getAllIndexEntries();
    for (final row in rows) {
      if (row.syncState != SyncFileState.deleted.name &&
          row.relativePath.replaceAll('\\', '/') == normalized) {
        return row;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _handleRemoteMkdir(
    Map<String, dynamic> params,
  ) async {
    final folder = _normalizeRemoteFolder(_paramString(params, 'folder'));
    final rawName = _paramString(params, 'name').trim();
    if (rawName.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не указано имя папки'};
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == 'unnamed') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    final relativeParts = <String>[
      if (folder.isNotEmpty) ...folder.split('/'),
      safeName,
    ];
    final relativePath = relativeParts.join('/');
    final absolutePath = PathSanitizer.joinAbsolute(root, relativeParts);
    try {
      final dir = Directory(_ioPath(absolutePath));
      if (await dir.exists()) {
        return <String, dynamic>{'ok': false, 'error': 'Папка уже существует'};
      }
      await dir.create(recursive: true);
      await _log(
        category: FileCategory.custom.name,
        fileName: safeName,
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message: 'Создана папка через удалённый проводник: $relativePath',
      );
      return <String, dynamic>{'ok': true, 'path': relativePath};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteRename(
    Map<String, dynamic> params,
  ) async {
    final relativePath = _paramString(
      params,
      'relativePath',
    ).replaceAll('\\', '/');
    final rawName = _paramString(params, 'newName').trim();
    if (relativePath.isEmpty || rawName.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Не указан файл или новое имя',
      };
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == 'unnamed') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя файла'};
    }
    final dirRelative = PathSanitizer.directoryOf(relativePath);
    final newRelative = dirRelative.isEmpty
        ? safeName
        : '$dirRelative/$safeName';
    if (newRelative == relativePath) {
      return <String, dynamic>{'ok': true, 'relativePath': relativePath};
    }
    final duplicate = await _db.findIndexEntry(newRelative, row.category);
    if (duplicate != null && duplicate.id != row.id) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл с таким именем уже существует в индексе',
      };
    }
    final source = File(_ioPath(row.absolutePath));
    if (!await source.exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл отсутствует на диске',
      };
    }
    final newAbsolute = p.join(p.dirname(row.absolutePath), safeName);
    if (await File(_ioPath(newAbsolute)).exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл с таким именем уже существует',
      };
    }
    try {
      await source.rename(_ioPath(newAbsolute));
      await _db.renameIndexEntry(
        row.id,
        relativePath: newRelative,
        absolutePath: newAbsolute,
        category: row.category,
      );
      await _log(
        category: row.category,
        fileName: safeName,
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Файл переименован через удалённый проводник: $relativePath → $newRelative',
      );
      return <String, dynamic>{
        'ok': true,
        'relativePath': newRelative,
        'absolutePath': newAbsolute,
      };
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteDelete(
    Map<String, dynamic> params,
  ) async {
    final relativePath = _paramString(
      params,
      'relativePath',
    ).replaceAll('\\', '/');
    if (relativePath.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не указан файл'};
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
    }
    try {
      final absolute = row.absolutePath;
      final file = File(_ioPath(absolute));
      if (await file.exists()) {
        if (_localIsPc) {
          await _moveToTrash(absolute);
        } else {
          await file.delete();
        }
      }
      await _db.markIndexDeleted(row.id);
      await _log(
        category: row.category,
        fileName: PathSanitizer.fileNameOf(row.relativePath),
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Файл удалён через удалённый проводник: $relativePath${_localIsPc ? ' (перемещён в корзину версий)' : ''}',
      );
      return <String, dynamic>{'ok': true};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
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

  // ---------------------------------------------------------------------------
  // Офлайн-очередь удалённого проводника
  // ---------------------------------------------------------------------------

  bool _processingRemoteQueue = false;

  Future<int> enqueueRemoteOperation({
    String? peerId,
    required String type,
    required Map<String, dynamic> payload,
  }) {
    return _db.insertRemoteQueueEntry(
      peerId: peerId ?? '',
      type: type,
      payloadJson: jsonEncode(payload),
      createdAt: _clock(),
    );
  }

  Future<int> processRemoteQueue({
    String? peerId,
    bool includeFailed = false,
  }) async {
    if (_processingRemoteQueue) {
      return 0;
    }
    _processingRemoteQueue = true;
    var done = 0;
    try {
      if (includeFailed) {
        await _db.resetFailedRemoteQueueEntries();
      }
      final rows = await _db.getRemoteQueueEntries(status: 'pending');
      for (final row in rows) {
        final targetPeer = (peerId != null && peerId.isNotEmpty)
            ? peerId
            : (row.peerId.isEmpty ? null : row.peerId);
        try {
          final payload = Map<String, dynamic>.from(
            jsonDecode(row.payloadJson) as Map,
          );
          switch (row.type) {
            case 'upload':
              await uploadFileToRemote(
                localPath: '${payload['localPath'] ?? ''}',
                peerId: targetPeer,
                category: _categoryFromName('${payload['category'] ?? ''}'),
              );
            case 'download':
              final entry = RemoteFileEntry.fromJson(payload);
              await downloadRemoteFile(entry, peerId: targetPeer);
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
            default:
              throw SyncException(
                'Неизвестный тип операции очереди: ${row.type}',
              );
          }
          await _db.deleteRemoteQueueEntry(row.id);
          done++;
        } catch (error) {
          await _db.updateRemoteQueueEntry(
            row.id,
            status: 'failed',
            error: '$error',
          );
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

  FileCategory? _categoryFromName(String name) {
    for (final category in FileCategory.values) {
      if (category.isFileCategory && category.name == name) {
        return category;
      }
    }
    return null;
  }

  Future<int> pendingRemoteQueueCount() async {
    final rows = await _db.getRemoteQueueEntries(status: 'pending');
    return rows.length;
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
    try {
      final safeName = PathSanitizer.sanitizeFileName(fileNameRaw);
      final rules = await _db.getRules();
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
      final ruleContext = FileRuleContext(
        peerName: senderName,
        peerPlatform: connection.peer?.platform ?? '',
        category: category.name,
        relativePath: safeName,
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
      var absolutePath = target.absolutePath;
      var relativePath = target.indexRelativePath;
      if (await File(_ioPath(absolutePath)).exists() ||
          await File('${_ioPath(absolutePath)}.part').exists()) {
        final altName = PathSanitizer.sanitizeFileName(
          PathSanitizer.conflictFileName(
            PathSanitizer.fileNameOf(absolutePath),
            senderName,
            now.toLocal(),
          ),
        );
        absolutePath = p.join(p.dirname(absolutePath), altName);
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
    final peerName = connection.peer?.name ?? 'peer';
    final transferId = 'chat-$messageId-${_crypto.randomHex(4)}';
    final startedAt = _clock();
    _upsertTransfer(
      TransferRecord(
        id: transferId,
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
        onProgress: (sentBytes, totalBytes, _) {
          final seconds = stopwatch.elapsedMicroseconds / 1000000.0;
          final speed = seconds > 0 ? sentBytes / seconds : 0.0;
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: sentBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
              status: TransferRecordStatus.active,
            ),
          );
        },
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
        ),
      );
    } catch (error) {
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          status: TransferRecordStatus.failed,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: '$error',
        ),
      );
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
    }
  }

  /// Загружает локальный файл на сопряжённое устройство (push по E2EE-каналу)
  /// в целевую папку категории на удалённой стороне. Возвращает относительный
  /// путь файла на удалённом устройстве.
  Future<String> uploadFileToRemote({
    required String localPath,
    String? peerId,
    FileCategory? category,
    void Function(int sentBytes, int totalBytes, double speed)? onProgress,
  }) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw SyncException('Файл не найден: $localPath');
    }
    final size = await file.length();
    final sha256 = await _crypto.sha256File(file.path);
    final targetCategory = category ?? _inferCategoryFromPath(localPath);
    final connection = await _ensureServiceConnection(peerId: peerId);
    final peerName = connection.peer?.name ?? 'peer';
    final fileName = p.basename(localPath);
    final shortSha = sha256.length >= 8 ? sha256.substring(0, 8) : sha256;
    final transferId = 'upload-${_crypto.randomHex(6)}-$shortSha';
    final startedAt = _clock();
    _upsertTransfer(
      TransferRecord(
        id: transferId,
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
      ),
    );
    var began = false;
    try {
      final begin = await connection.request(
        'remote_upload_begin',
        params: <String, dynamic>{
          'transferId': transferId,
          'fileName': fileName,
          'category': targetCategory.name,
          'size': size,
          'sha256': sha256,
        },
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
        onProgress: (sentBytes, totalBytes, _) {
          final seconds = stopwatch.elapsedMicroseconds / 1000000.0;
          final speed = seconds > 0 ? sentBytes / seconds : 0.0;
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: sentBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
              status: TransferRecordStatus.active,
            ),
          );
          onProgress?.call(sentBytes, totalBytes, speed);
        },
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
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          status: TransferRecordStatus.failed,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: '$error',
        ),
      );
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
    }
  }

  /// Скачивает выбранный файл с сопряжённого устройства в папку
  /// `Загрузки/LAN Sync Remote/<устройство>/<категория>/...` с докачкой.
  Future<String> downloadRemoteFile(
    RemoteFileEntry entry, {
    String? peerId,
    void Function(int receivedBytes, int totalBytes, double speed)? onProgress,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final remoteName = connection.peer?.name ?? 'peer';
    final safePeer = PathSanitizer.sanitizeFileName(remoteName);
    final safeRelative = PathSanitizer.sanitizeRelativePath(entry.relativePath);
    Directory? base = await getDownloadsDirectory();
    if (base == null && Platform.isAndroid) {
      base = await getExternalStorageDirectory();
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory(
      p.join(base.path, 'LAN Sync Remote', safePeer, entry.category.name),
    );
    await dir.create(recursive: true);
    final targetPath = PathSanitizer.joinAbsolute(
      dir.path,
      PathSanitizer.splitRelativeSegments(safeRelative.sanitizedPath),
    );
    final shortSha = entry.sha256.length >= 8
        ? entry.sha256.substring(0, 8)
        : entry.sha256;
    final transferId = 'remote-${_crypto.randomHex(6)}-$shortSha';
    final startedAt = _clock();
    _upsertTransfer(
      TransferRecord(
        id: transferId,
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
        chunkSize: _crypto.chunkSize,
        onProgress: (receivedBytes, totalBytes, speed) {
          _updateTransfer(
            transferId,
            (current) => current.copyWith(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              speedBytesPerSecond: speed,
              updatedAt: _clock(),
              status: TransferRecordStatus.active,
            ),
          );
          onProgress?.call(receivedBytes, totalBytes, speed);
        },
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
        ),
      );
      try {
        await File(_ioPath(targetPath))
            .setLastModified(entry.modifiedAt.toLocal());
      } catch (_) {}
      await _log(
        category: entry.category.name,
        fileName: entry.fileName,
        direction: 'download',
        status: SyncLogStatus.success.name,
        message:
            'Скачан по требованию из удалённого проводника (${_formatBytes(entry.size)}): ${received.path}',
      );
      return received.path;
    } catch (error) {
      _updateTransfer(
        transferId,
        (current) => current.copyWith(
          status: TransferRecordStatus.failed,
          speedBytesPerSecond: 0,
          updatedAt: _clock(),
          error: '$error',
        ),
      );
      rethrow;
    }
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
    final received = await FileTransferReceiver.receive(
      connection: connection,
      crypto: _crypto,
      transferId: transferId,
      remoteRelativePath: entry.relativePath,
      category: entry.category,
      expectedSha256: entry.sha256,
      expectedSize: entry.size,
      targetAbsolutePath: _ioPath(targetPath),
      chunkSize: _crypto.chunkSize,
      onProgress: onProgress,
    );
    return PathSanitizer.stripWindowsLongPathPrefix(received.path);
  }

  // ---------------------------------------------------------------------------
  // Проверка наличия файлов на ПК (для безопасной очистки телефона)
  // ---------------------------------------------------------------------------

  /// Запрашивает манифест сопряжённого устройства и возвращает SHA-256
  /// активных файлов (для подтверждения наличия копии перед очисткой).
  Future<Set<String>> fetchRemoteActiveHashes({
    Set<FileCategory> categories = const <FileCategory>{
      FileCategory.photos,
      FileCategory.screenshots,
      FileCategory.videos,
    },
  }) async {
    var connection = activeConnection;
    connection ??= (await _obtainConnection()).connection;
    final response = await connection.request(
      'manifest_request',
      params: <String, dynamic>{
        'categories': categories.map((category) => category.name).toList(),
      },
      timeout: const Duration(seconds: 20),
    );
    final result = <String>{};
    final rawEntries = response['entries'];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is Map) {
          try {
            final entry = ManifestEntry.fromJson(
              Map<String, dynamic>.from(raw),
            );
            if (!entry.deleted && entry.sha256.isNotEmpty) {
              result.add(entry.sha256);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Локальная корзина версий .lansync_trash (ПК)
  // ---------------------------------------------------------------------------

  /// Путь к скрытой корзине версий на ПК.
  Future<String?> trashDirectoryPath() async {
    if (!_localIsPc) {
      return null;
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return null;
    }
    return p.join(root, '.lansync_trash');
  }

  Future<String?> _moveToTrash(String absolutePath) async {
    if (!_localIsPc) {
      return null;
    }
    final source = File(_ioPath(absolutePath));
    if (!await source.exists()) {
      return null;
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return null;
    }
    final trashPath = p.join(root, '.lansync_trash');
    final normalizedTrash = p.normalize(trashPath).toLowerCase();
    final normalizedSource = p.normalize(absolutePath).toLowerCase();
    if (normalizedSource.startsWith(normalizedTrash)) {
      return null;
    }
    final trashDir = Directory(_ioPath(trashPath));
    await trashDir.create(recursive: true);
    // Сохраняем исходный путь относительно корневой папки внутри пакета-каталога
    // .lansync_trash/<timestamp>/<relativePath>, чтобы файл можно было восстановить
    // на прежнее место (см. listTrashItems / restoreTrashItem).
    var relativeFromRoot = p.relative(absolutePath, from: root);
    if (relativeFromRoot.startsWith('..') || p.isAbsolute(relativeFromRoot)) {
      relativeFromRoot = p.basename(absolutePath);
    }
    final safeSegments = PathSanitizer.sanitizeRelativePath(
      relativeFromRoot.replaceAll('\\', '/'),
    ).sanitizedPath.split('/');
    final stamp = _clock().millisecondsSinceEpoch;
    var batchPath = p.join(trashDir.path, '$stamp');
    var counter = 1;
    while (await Directory(batchPath).exists()) {
      batchPath = p.join(trashDir.path, '${stamp}_$counter');
      counter++;
    }
    final target = File(p.joinAll(<String>[batchPath, ...safeSegments]));
    await target.parent.create(recursive: true);
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await source.copy(target.path);
      await source.delete();
    }
    return target.path;
  }

  /// Список файлов в локальной корзине версий .lansync_trash (только ПК).
  Future<List<TrashItem>> listTrashItems({int limit = 300}) async {
    if (!_localIsPc) {
      return const <TrashItem>[];
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return const <TrashItem>[];
    }
    final trashDir = Directory(_ioPath(p.join(root, '.lansync_trash')));
    if (!await trashDir.exists()) {
      return const <TrashItem>[];
    }
    final items = <TrashItem>[];
    try {
      await for (final batchEntity in trashDir.list(followLinks: false)) {
        if (batchEntity is Directory) {
          final batchName = p.basename(
            PathSanitizer.stripWindowsLongPathPrefix(batchEntity.path),
          );
          final stamp = int.tryParse(batchName.split('_').first);
          final DateTime deletedAt;
          if (stamp != null && stamp > 0) {
            deletedAt = DateTime.fromMillisecondsSinceEpoch(stamp);
          } else {
            deletedAt = (await batchEntity.stat()).modified;
          }
          await for (final entity in batchEntity.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is! File) {
              continue;
            }
            try {
              final entityPath = PathSanitizer.stripWindowsLongPathPrefix(
                entity.path,
              );
              final batchPath = PathSanitizer.stripWindowsLongPathPrefix(
                batchEntity.path,
              );
              final relative = p.relative(entityPath, from: batchPath);
              final stat = await entity.stat();
              items.add(
                TrashItem(
                  batchName: batchName,
                  relativePath: relative.replaceAll('\\', '/'),
                  size: stat.size,
                  deletedAt: deletedAt,
                  originalPath: p.join(root, relative),
                ),
              );
            } catch (_) {
              // Отдельный повреждённый элемент корзины пропускаем.
            }
          }
        } else if (batchEntity is File) {
          // Файл старого плоского формата: восстановление в [Корень]/Restored.
          try {
            final stat = await batchEntity.stat();
            final name = p.basename(
              PathSanitizer.stripWindowsLongPathPrefix(batchEntity.path),
            );
            items.add(
              TrashItem(
                batchName: '',
                relativePath: name,
                size: stat.size,
                deletedAt: stat.modified,
                originalPath: p.join(root, 'Restored', name),
                legacy: true,
              ),
            );
          } catch (_) {}
        }
      }
    } catch (_) {
      // Корзина недоступна — возвращаем то, что успели прочитать.
    }
    items.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    if (items.length > limit) {
      return items.sublist(0, limit);
    }
    return items;
  }

  /// Возвращает абсолютный путь к файлу конкретной версии в .lansync_trash
  /// (для предпросмотра в «Машине времени»).
  Future<String> trashItemFilePath(TrashItem item) async {
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      throw const SyncException('Не выбрана корневая папка ПК');
    }
    final trashPath = p.join(root, '.lansync_trash');
    final String path;
    if (item.legacy || item.batchName.isEmpty) {
      path = p.join(trashPath, item.relativePath);
    } else {
      path = p.joinAll(<String>[
        trashPath,
        item.batchName,
        ...item.relativePath.split('/'),
      ]);
    }
    final file = File(_ioPath(path));
    if (!await file.exists()) {
      throw const SyncException('Файл уже отсутствует в корзине');
    }
    return path;
  }

  /// Восстанавливает файл из .lansync_trash на исходное место (или в Restored/
  /// для старого формата). При занятом пути создаётся копия с суффиксом конфликта.
  Future<String> restoreTrashItem(TrashItem item) async {
    if (!_localIsPc) {
      throw const SyncException(
        'Восстановление из корзины доступно только на ПК',
      );
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      throw const SyncException('Не выбрана корневая папка ПК');
    }
    final trashPath = p.join(root, '.lansync_trash');
    final File source;
    final String targetOriginal;
    if (item.legacy || item.batchName.isEmpty) {
      source = File(_ioPath(p.join(trashPath, item.relativePath)));
      targetOriginal = p.join(root, 'Restored', item.relativePath);
    } else {
      final batchDir = p.join(trashPath, item.batchName);
      source = File(
        _ioPath(p.joinAll(<String>[batchDir, ...item.relativePath.split('/')])),
      );
      targetOriginal = p.joinAll(<String>[
        root,
        ...item.relativePath.split('/'),
      ]);
    }
    if (!await source.exists()) {
      throw const SyncException('Файл уже отсутствует в корзине');
    }
    var targetPath = targetOriginal;
    if (await File(_ioPath(targetPath)).exists()) {
      final conflictName = PathSanitizer.sanitizeFileName(
        PathSanitizer.conflictFileName(
          p.basename(targetPath),
          'Restored',
          _clock().toLocal(),
        ),
      );
      targetPath = p.join(p.dirname(targetPath), conflictName);
    }
    final targetFile = File(_ioPath(targetPath));
    await targetFile.parent.create(recursive: true);
    try {
      await source.rename(targetFile.path);
    } on FileSystemException {
      await source.copy(targetFile.path);
      await source.delete();
    }
    if (!item.legacy && item.batchName.isNotEmpty) {
      try {
        final batchDir = Directory(_ioPath(p.join(trashPath, item.batchName)));
        if (await batchDir.exists() && await batchDir.list().isEmpty) {
          await batchDir.delete();
        }
      } catch (_) {
        // Пустой каталог-пакет удалится при следующей очистке корзины.
      }
    }
    await _log(
      category: 'system',
      fileName: PathSanitizer.fileNameOf(targetPath),
      direction: 'local',
      status: SyncLogStatus.success.name,
      message: 'Файл восстановлен из .lansync_trash: $targetPath',
    );
    return targetPath;
  }

  /// Удаляет из .lansync_trash файлы старше срока хранения (14/30 дней).
  Future<int> cleanupTrash() async {
    if (!_localIsPc) {
      return 0;
    }
    final trashPath = await trashDirectoryPath();
    if (trashPath == null) {
      return 0;
    }
    final dir = Directory(_ioPath(trashPath));
    if (!await dir.exists()) {
      return 0;
    }
    final settings = await _db.getSettings();
    final cutoff = _clock().subtract(
      Duration(days: settings.trashRetentionDays),
    );
    var removed = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final stat = await entity.stat();
          if (stat.modified.toUtc().isBefore(cutoff.toUtc())) {
            await entity.delete(recursive: entity is Directory);
            removed++;
          }
        } catch (_) {
          // Отдельные занятые файлы пропускаем до следующего запуска.
        }
      }
    } catch (_) {
      // Корзина недоступна — не мешаем синхронизации.
    }
    return removed;
  }

  // ---------------------------------------------------------------------------
  // «Поделиться» с Android: мгновенная внеочередная отправка
  // ---------------------------------------------------------------------------

  /// Добавляет файлы из Share Intent в индекс и немедленно запускает синхронизацию.
  Future<int> handleSharedFiles(
    List<String> paths, {
    String? senderHint,
  }) async {
    if (paths.isEmpty) {
      return 0;
    }
    final supportDir = await getApplicationSupportDirectory();
    final inbox = Directory(p.join(supportDir.path, 'ShareInbox'));
    await inbox.create(recursive: true);
    var added = 0;
    for (final rawPath in paths) {
      final source = File(rawPath);
      if (!await source.exists()) {
        continue;
      }
      final originalName = PathSanitizer.sanitizeFileName(p.basename(rawPath));
      var classified = CategoryClassifier.classify(rawPath);
      if (!classified.isFileCategory) {
        classified = FileCategory.documents;
      }
      var targetName = originalName;
      var target = File(p.join(inbox.path, targetName));
      var counter = 1;
      while (await target.exists()) {
        targetName = '${counter}_$originalName';
        target = File(p.join(inbox.path, targetName));
        counter++;
      }
      await source.copy(target.path);
      try {
        final sourceStat = await source.stat();
        await target.setLastModified(sourceStat.modified);
      } catch (_) {}
      final stat = await target.stat();
      final sha256 = await _crypto.sha256File(target.path);
      final relativePath = 'ShareInbox/$targetName';
      await _db.upsertIndexEntry(
        relativePath: relativePath,
        absolutePath: target.path,
        category: classified.name,
        size: stat.size,
        modifiedAt: stat.modified.toUtc(),
        sha256: sha256,
        syncState: SyncFileState.pending.name,
        clearLastSyncedAt: true,
        originalRelativePath: rawPath,
      );
      added++;
    }
    if (added > 0) {
      await _log(
        category: 'custom',
        fileName: 'Поделиться',
        direction: 'share',
        status: SyncLogStatus.success.name,
        message:
            'Получено файлов через «Поделиться»: $added. Запуск внеочередной отправки${senderHint == null ? '' : ' ($senderHint)'}.',
      );
      unawaited(syncNow().catchError((Object _) {}));
    }
    return added;
  }

  /// Отправляет текст из Share Intent через LAN Clipboard (с внеочередным подключением).
  Future<void> handleSharedText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final clipboard = _clipboardService;
    if (clipboard == null) {
      throw const SyncException('Сервис LAN Clipboard не инициализирован');
    }
    try {
      await clipboard.sendText(trimmed);
    } catch (_) {
      await syncNow();
      await clipboard.sendText(trimmed);
    }
    await _log(
      category: 'custom',
      fileName: 'Текст',
      direction: 'clipboard',
      status: SyncLogStatus.success.name,
      message: 'Текст из «Поделиться» отправлен на сопряжённое устройство',
    );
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
    _disposed = true;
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
