/// Координатор автосинхронизации: запускает syncNow при доверенной сети и найденном ПК.
library;

import 'dart:async';

import '../../core/database/app_database.dart';
import '../../network/discovery/discovery_service.dart';
import '../../network/transport/peer_lookup.dart';
import '../engine/sync_engine.dart';
import '../scanner/file_scanner.dart';

/// Периодически проверяет условия и запускает автосинхронизацию.
class AutoSyncCoordinator {
  AutoSyncCoordinator({
    required AppDatabase db,
    required SyncEngine engine,
    required DiscoveryService discovery,
    this.interval = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _db = db,
       _engine = engine,
       _discovery = discovery,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final SyncEngine _engine;
  final DiscoveryService _discovery;
  final Duration interval;
  final DateTime Function() _clock;

  Timer? _timer;
  StreamSubscription<ScanResult>? _watchSubscription;
  bool _ticking = false;
  bool _started = false;
  Timer? _initialTimer;
  DateTime? _lastTickAt;
  DateTime? _lastAutoSyncAt;
  String? _lastSkipReason;
  int _consecutiveFailures = 0;

  DateTime? get lastTickAt => _lastTickAt;
  DateTime? get lastAutoSyncAt => _lastAutoSyncAt;
  String? get lastSkipReason => _lastSkipReason;
  int get consecutiveFailures => _consecutiveFailures;
  bool get isRunning => _started;

  /// Запускает периодический таймер (и первый тик через 5 секунд).
  void start() {
    if (_started) {
      return;
    }
    _started = true;
    _timer = Timer.periodic(interval, (_) {
      unawaited(tick());
    });
    // Мгновенная реакция на изменения файлов: Directory.watch + дебаунс в сканере.
    try {
      _watchSubscription = _engine.scanner.watch().listen(
        (result) {
          if (_started && result.changed > 0) {
            unawaited(tick());
          }
        },
        onError: (Object _) {
          // Наблюдение недоступно на некоторых ФС — остаётся периодический таймер.
        },
      );
    } catch (_) {
      _watchSubscription = null;
    }
    _initialTimer?.cancel();
    _initialTimer = Timer(const Duration(seconds: 5), () {
      if (_started) {
        unawaited(tick());
      }
    });
  }

  /// Останавливает таймер и наблюдатель файловой системы.
  void stop() {
    _started = false;
    _timer?.cancel();
    _timer = null;
    _initialTimer?.cancel();
    _initialTimer = null;
    unawaited(_watchSubscription?.cancel());
    _watchSubscription = null;
  }

  /// Один проход проверки условий и запуска синхронизации.
  Future<bool> tick() async {
    if (_ticking || !_started) {
      return false;
    }
    _ticking = true;
    _lastTickAt = _clock();
    try {
      if (_engine.isSyncing) {
        _lastSkipReason = 'Синхронизация уже выполняется';
        return false;
      }
      if (_engine.isPaused) {
        _lastSkipReason = 'Синхронизация на паузе';
        return false;
      }
      final network = await _discovery.getTrustedNetworkStatus();
      if (!network.allowed) {
        _lastSkipReason = network.message;
        return false;
      }
      final paired = await listPairedPeers(_db);
      if (paired.isEmpty) {
        _lastSkipReason = 'Нет сопряжённых устройств';
        return false;
      }
      // Условие «обнаружен сопряжённый ПК/телефон»: активное соединение,
      // mDNS-обнаружение или известный последний IP (fallback).
      final hasActiveConnection = _engine.activeConnection != null;
      final hasMdnsPeer = _discovery.mdnsPeers.any((peer) => peer.paired);
      final hasKnownAddress = _discovery.peers.any(
        (peer) => peer.paired && peer.ip.isNotEmpty,
      );
      final hasPairedLastIp = paired.any((peer) => peer.lastIp.isNotEmpty);
      if (!hasActiveConnection &&
          !hasMdnsPeer &&
          !hasKnownAddress &&
          !hasPairedLastIp) {
        _lastSkipReason =
            'Сопряжённое устройство ещё не обнаружено в локальной сети';
        return false;
      }
      _lastSkipReason = null;
      _lastAutoSyncAt = _clock();
      await _engine.syncAllPeers(auto: true);
      _consecutiveFailures = 0;
      return true;
    } catch (error) {
      _consecutiveFailures++;
      _lastSkipReason = 'Ошибка автосинхронизации: $error';
      return false;
    } finally {
      _ticking = false;
    }
  }
}
