/// Встроенная система обновлений LAN Sync (Android APK и Windows portable).
///
/// Источник обновлений — GitHub Releases репозитория [repository]:
///  * `lan-sync-update.json` — манифест (версия, сборка, заметки, SHA-256 ассетов);
///  * `lan-sync-android-universal.apk` — универсальный APK для Android;
///  * `lan-sync-windows-x64.zip` — архив portable-сборки Windows.
///
/// Данные пользователя (БД, ключи, настройки, Vault, контакты) хранятся отдельно
/// от файлов приложения и при обновлении не затрагиваются.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/crypto_service.dart';
import '../database/app_database.dart';
import '../models/enums.dart';
import '../utils/native_bridge.dart';

/// Версия текущей сборки (передаётся через --dart-define при сборке релиза).
class AppVersion {
  AppVersion._();

  static const String version = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '3.0.0',
  );
  static const int build = int.fromEnvironment('APP_BUILD', defaultValue: 20);

  static String get display => 'v$version (сборка $build)';
}

/// Ошибка проверки/загрузки/установки обновления.
class UpdateException implements Exception {
  const UpdateException(this.message);

  final String message;

  @override
  String toString() => 'UpdateException: $message';
}

/// Фаза жизненного цикла обновления.
enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  installing,
  error,
}

/// Ассет обновления (APK или ZIP) из GitHub Release.
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    required this.sha256,
  });

  final String name;
  final String downloadUrl;
  final int size;
  final String sha256;
}

/// Манифест доступного обновления.
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.build,
    required this.notes,
    this.releasedAt,
    this.androidAsset,
    this.windowsAsset,
    this.androidAbiAssets = const <String, UpdateAsset>{},
  });

  final String version;
  final int build;
  final String notes;
  final DateTime? releasedAt;
  final UpdateAsset? androidAsset;
  final UpdateAsset? windowsAsset;

  /// APK-сборки под конкретные ABI (androidArm64, androidArm, androidX64).
  final Map<String, UpdateAsset> androidAbiAssets;

  UpdateAsset? assetFor({required bool android}) {
    if (!android) {
      return windowsAsset;
    }
    if (Platform.isAndroid && androidAbiAssets.isNotEmpty) {
      try {
        final abi = Abi.current();
        String? key;
        if (abi == Abi.androidArm64) {
          key = 'androidArm64';
        } else if (abi == Abi.androidArm) {
          key = 'androidArm';
        } else if (abi == Abi.androidX64) {
          key = 'androidX64';
        }
        if (key != null && androidAbiAssets[key] != null) {
          return androidAbiAssets[key];
        }
      } catch (_) {
        // Не удалось определить ABI — используем универсальный APK.
      }
    }
    return androidAsset;
  }
}

/// Состояние обновления для UI.
class UpdateState {
  const UpdateState({
    this.phase = UpdatePhase.idle,
    this.latest,
    this.asset,
    this.message,
    this.progress = 0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.downloadedPath,
    this.checkedAt,
  });

  final UpdatePhase phase;
  final UpdateInfo? latest;
  final UpdateAsset? asset;
  final String? message;
  final double progress;
  final int receivedBytes;
  final int totalBytes;
  final String? downloadedPath;
  final DateTime? checkedAt;

  bool get isBusy =>
      phase == UpdatePhase.checking ||
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.installing;

  /// Есть ли доступное (или уже скачанное) обновление.
  bool get hasUpdate =>
      latest != null &&
      (phase == UpdatePhase.available ||
          phase == UpdatePhase.downloading ||
          phase == UpdatePhase.readyToInstall ||
          phase == UpdatePhase.installing);

  UpdateState copyWith({
    UpdatePhase? phase,
    Object? latest = _unset,
    Object? asset = _unset,
    Object? message = _unset,
    double? progress,
    int? receivedBytes,
    int? totalBytes,
    Object? downloadedPath = _unset,
    Object? checkedAt = _unset,
  }) {
    return UpdateState(
      phase: phase ?? this.phase,
      latest: identical(latest, _unset) ? this.latest : latest as UpdateInfo?,
      asset: identical(asset, _unset) ? this.asset : asset as UpdateAsset?,
      message: identical(message, _unset) ? this.message : message as String?,
      progress: progress ?? this.progress,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedPath: identical(downloadedPath, _unset)
          ? this.downloadedPath
          : downloadedPath as String?,
      checkedAt: identical(checkedAt, _unset)
          ? this.checkedAt
          : checkedAt as DateTime?,
    );
  }

  static const Object _unset = Object();
}

/// Хранилище настроек и журнала для сервиса обновлений (БД или память в тестах).
abstract class UpdateKvStore {
  Future<String?> get(String key);
  Future<void> set(String key, String value);
  Future<void> log(String status, String message);
}

class _DbUpdateKvStore implements UpdateKvStore {
  _DbUpdateKvStore(this._db);

  final AppDatabase _db;

  @override
  Future<String?> get(String key) => _db.getKv(key);

  @override
  Future<void> set(String key, String value) => _db.setKv(key, value);

  @override
  Future<void> log(String status, String message) async {
    await _db.addLog(
      category: 'system',
      fileName: 'Обновление',
      direction: 'local',
      status: status,
      message: message,
    );
  }
}

/// Оперативное KV-хранилище для unit-тестов сервиса обновлений.
class InMemoryUpdateKvStore implements UpdateKvStore {
  final Map<String, String> values = <String, String>{};
  final List<String> logs = <String>[];

  @override
  Future<String?> get(String key) async => values[key];

  @override
  Future<void> set(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> log(String status, String message) async {
    logs.add('$status: $message');
  }
}

/// Сервис проверки, загрузки и установки обновлений.
class UpdateService {
  UpdateService({
    AppDatabase? db,
    UpdateKvStore? kvStore,
    required CryptoService crypto,
    http.Client? httpClient,
    String repository = 'thodstein/lan-sync',
    Future<Directory> Function()? updatesDirProvider,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
    DateTime Function()? clock,
    void Function(int exitCode)? exitCallback,
    Future<bool> Function(String path)? androidSignatureVerifier,
    Future<SignatureState> Function(String path)? windowsSignatureVerifier,
  }) : assert(db != null || kvStore != null, 'Нужен db или kvStore'),
       _store = kvStore ?? _DbUpdateKvStore(db!),
       _crypto = crypto,
       _http = httpClient ?? http.Client(),
       _repository = repository,
       _updatesDirProvider = updatesDirProvider,
       _isAndroidOverride = isAndroidOverride,
       _isWindowsOverride = isWindowsOverride,
       _clock = clock ?? DateTime.now,
       _exitCallback = exitCallback ?? exit,
       _androidSignatureVerifier =
           androidSignatureVerifier ?? NativeBridge.verifyApkSignature,
       _windowsSignatureVerifier =
           windowsSignatureVerifier ?? NativeBridge.checkWindowsSignature;

  static const String updateManifestAssetName = 'lan-sync-update.json';
  static const String androidAssetName = 'lan-sync-android-universal.apk';
  static const String windowsAssetName = 'lan-sync-windows-x64.zip';
  static const Duration autoCheckInterval = Duration(hours: 6);

  final UpdateKvStore _store;
  final CryptoService _crypto;
  final http.Client _http;
  final String _repository;
  final Future<Directory> Function()? _updatesDirProvider;
  final bool? _isAndroidOverride;
  final bool? _isWindowsOverride;
  final DateTime Function() _clock;
  final void Function(int exitCode) _exitCallback;
  final Future<bool> Function(String path) _androidSignatureVerifier;
  final Future<SignatureState> Function(String path) _windowsSignatureVerifier;

  final StreamController<UpdateState> _stateController =
      StreamController<UpdateState>.broadcast();
  UpdateState _state = const UpdateState();
  bool _checking = false;
  bool _downloading = false;

  Stream<UpdateState> get stateStream => _stateController.stream;
  UpdateState get state => _state;

  bool get isAndroid => _isAndroidOverride ?? Platform.isAndroid;
  bool get isWindows => _isWindowsOverride ?? Platform.isWindows;
  bool get isSupported => isAndroid || isWindows;

  void _emit(UpdateState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  // ---------------------------------------------------------------------------
  // Настройки авто-проверки
  // ---------------------------------------------------------------------------

  /// Включена ли автоматическая проверка обновлений при запуске (по умолчанию да).
  Future<bool> isAutoCheckEnabled() async {
    try {
      final stored = await _store.get(KvKeys.autoCheckUpdates);
      return (stored ?? 'true') != 'false';
    } catch (_) {
      return true;
    }
  }

  /// Включает/выключает автоматическую проверку обновлений.
  Future<void> setAutoCheckEnabled(bool enabled) async {
    try {
      await _store.set(KvKeys.autoCheckUpdates, enabled ? 'true' : 'false');
    } catch (_) {
      // Настройка не критична для работы приложения.
    }
  }

  /// Канал обновлений: `stable` (по умолчанию) или `beta` (пре-релизы).
  Future<String> updateChannel() async {
    try {
      return (await _store.get(KvKeys.updateChannel)) == 'beta'
          ? 'beta'
          : 'stable';
    } catch (_) {
      return 'stable';
    }
  }

  /// Переключает канал обновлений.
  Future<void> setUpdateChannel(String channel) async {
    final normalized = channel == 'beta' ? 'beta' : 'stable';
    await _store.set(KvKeys.updateChannel, normalized);
  }

  /// Запоминает текущую версию при запуске: если она отличается от прошлой,
  /// прошлая версия становится доступной для отката.
  Future<void> recordLaunchVersion() async {
    try {
      final recorded =
          (await _store.get(KvKeys.updateLastInstalledVersion) ?? '').trim();
      if (recorded.isNotEmpty && recorded != AppVersion.version) {
        await _store.set(KvKeys.updatePreviousVersion, recorded);
      }
      await _store.set(KvKeys.updateLastInstalledVersion, AppVersion.version);
    } catch (_) {
      // Не критично.
    }
  }

  /// Предыдущая установленная версия (для отката), если известна.
  Future<String> previousVersion() async {
    try {
      return (await _store.get(KvKeys.updatePreviousVersion) ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  /// Доступен ли откат на предыдущую версию.
  Future<bool> isRollbackAvailable() async {
    final previous = await previousVersion();
    return isSupported && previous.isNotEmpty && previous != AppVersion.version;
  }

  Map<String, String> get _githubHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'LAN-Sync-Updater',
  };

  /// Выбирает релиз GitHub с учётом канала: stable — только стабильные,
  /// beta — включая пре-релизы (первый подходящий из списка).
  Future<Map<String, dynamic>> _fetchReleaseForChannel({String? tag}) async {
    if (tag != null && tag.isNotEmpty) {
      final uri = Uri.parse(
        'https://api.github.com/repos/$_repository/releases/tags/$tag',
      );
      final response = await _http
          .get(uri, headers: _githubHeaders)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 404) {
        throw UpdateException('Релиз $tag не найден на GitHub');
      }
      if (response.statusCode != 200) {
        throw UpdateException('GitHub API вернул код ${response.statusCode}');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        throw const UpdateException('Некорректный ответ GitHub Releases API');
      }
      return Map<String, dynamic>.from(decoded);
    }
    final channel = await updateChannel();
    if (channel == 'beta') {
      final uri = Uri.parse(
        'https://api.github.com/repos/$_repository/releases?per_page=20',
      );
      final response = await _http
          .get(uri, headers: _githubHeaders)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw UpdateException('GitHub API вернул код ${response.statusCode}');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! List) {
        throw const UpdateException('Некорректный ответ GitHub Releases API');
      }
      for (final raw in decoded) {
        if (raw is! Map) {
          continue;
        }
        final release = Map<String, dynamic>.from(raw);
        if (release['draft'] == true) {
          continue;
        }
        final assets = release['assets'];
        if (assets is List &&
            assets.any(
              (asset) =>
                  asset is Map && '${asset['name']}' == updateManifestAssetName,
            )) {
          return release;
        }
      }
      throw const UpdateException(
        'На beta-канале пока нет релизов с обновлениями',
      );
    }
    final uri = Uri.parse(
      'https://api.github.com/repos/$_repository/releases/latest',
    );
    final response = await _http
        .get(uri, headers: _githubHeaders)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) {
      throw const UpdateException('Релизы с обновлениями ещё не опубликованы');
    }
    if (response.statusCode != 200) {
      throw UpdateException('GitHub API вернул код ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      throw const UpdateException('Некорректный ответ GitHub Releases API');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Загружает и разбирает манифест и ассеты конкретного релиза GitHub.
  Future<UpdateInfo> _loadReleaseInfo(Map<String, dynamic> releaseJson) async {
    final assets = <String, Map<String, dynamic>>{};
    final assetsRaw = releaseJson['assets'];
    if (assetsRaw is List) {
      for (final raw in assetsRaw) {
        if (raw is Map) {
          final item = Map<String, dynamic>.from(raw);
          final name = '${item['name'] ?? ''}';
          if (name.isNotEmpty) {
            assets[name] = item;
          }
        }
      }
    }
    final manifestAsset = assets[updateManifestAssetName];
    if (manifestAsset == null) {
      throw const UpdateException(
        'В релизе нет манифеста обновления ($updateManifestAssetName)',
      );
    }
    final manifestUrl = '${manifestAsset['browser_download_url'] ?? ''}';
    if (manifestUrl.isEmpty) {
      throw const UpdateException('Не указан URL манифеста обновления');
    }
    final manifestResponse = await _http
        .get(
          Uri.parse(manifestUrl),
          headers: const <String, String>{
            'Accept': 'application/octet-stream',
            'User-Agent': 'LAN-Sync-Updater',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (manifestResponse.statusCode != 200) {
      throw UpdateException(
        'Не удалось загрузить манифест обновления (код ${manifestResponse.statusCode})',
      );
    }
    final manifestDecoded = jsonDecode(utf8.decode(manifestResponse.bodyBytes));
    if (manifestDecoded is! Map) {
      throw const UpdateException('Некорректный манифест обновления');
    }
    return _parseManifest(Map<String, dynamic>.from(manifestDecoded), assets);
  }

  /// Откат на предыдущую установленную версию: находит её релиз на GitHub,
  /// скачивает манифест и переводит сервис в состояние «доступно обновление»
  /// (далее — обычные downloadLatest/installDownloaded).
  Future<UpdateState> prepareRollback() async {
    if (!isSupported) {
      return _state;
    }
    final previous = await previousVersion();
    if (previous.isEmpty || previous == AppVersion.version) {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Предыдущая версия не найдена — откат недоступен',
      );
      _emit(next);
      return next;
    }
    _emit(
      _state.copyWith(
        phase: UpdatePhase.checking,
        message: 'Поиск релиза v$previous для отката…',
      ),
    );
    try {
      final release = await _fetchReleaseForChannel(tag: 'v$previous');
      final info = await _loadReleaseInfo(release);
      final asset = info.assetFor(android: isAndroid);
      if (asset == null) {
        throw UpdateException(
          'В релизе v${info.version} нет сборки для ${isAndroid ? 'Android' : 'Windows'}',
        );
      }
      final next = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message: 'Доступен откат к v${info.version} (сборка ${info.build})',
        totalBytes: asset.size,
        checkedAt: _clock(),
      );
      _emit(next);
      await _log(
        status: SyncLogStatus.success.name,
        message: 'Подготовлен откат на предыдущую версию v${info.version}.',
      );
      return next;
    } catch (error) {
      final message = error is UpdateException
          ? error.message
          : 'Не удалось подготовить откат: $error';
      final next = _state.copyWith(phase: UpdatePhase.error, message: message);
      _emit(next);
      return next;
    }
  }

  /// Автопроверка при запуске: не чаще раза в [autoCheckInterval] (6 часов).
  Future<void> maybeAutoCheck() async {
    if (_checking || _downloading || !isSupported) {
      return;
    }
    if (!await isAutoCheckEnabled()) {
      return;
    }
    try {
      final lastRaw = await _store.get(KvKeys.lastUpdateCheckAt);
      final lastMs = int.tryParse(lastRaw ?? '');
      final nowMs = _clock().millisecondsSinceEpoch;
      if (lastMs != null &&
          nowMs >= lastMs &&
          nowMs - lastMs < autoCheckInterval.inMilliseconds) {
        return;
      }
    } catch (_) {
      // Если время последней проверки недоступно — проверяем.
    }
    await checkForUpdates();
  }

  // ---------------------------------------------------------------------------
  // Проверка обновлений через GitHub Releases API
  // ---------------------------------------------------------------------------

  /// Запрашивает последний релиз GitHub и сравнивает его сборку с текущей.
  Future<UpdateState> checkForUpdates() async {
    if (_checking) {
      return _state;
    }
    _checking = true;
    final previous = _state;
    _emit(
      previous.copyWith(
        phase: UpdatePhase.checking,
        message: 'Проверка обновлений на GitHub…',
        progress: 0,
        receivedBytes: 0,
        totalBytes: 0,
        downloadedPath: null,
      ),
    );
    try {
      if (!isSupported) {
        throw const UpdateException(
          'Обновления поддерживаются только для Android и Windows',
        );
      }
      final releaseJson = await _fetchReleaseForChannel();
      final info = await _loadReleaseInfo(releaseJson);
      final checkedAt = _clock();
      try {
        await _store.set(
          KvKeys.lastUpdateCheckAt,
          '${checkedAt.millisecondsSinceEpoch}',
        );
      } catch (_) {}

      final isNewer =
          info.build > AppVersion.build ||
          (info.build == 0 && info.version != AppVersion.version);
      if (!isNewer) {
        final next = const UpdateState().copyWith(
          phase: UpdatePhase.upToDate,
          message: 'Установлена последняя версия: ${AppVersion.display}',
          checkedAt: checkedAt,
        );
        _emit(next);
        return next;
      }
      final asset = info.assetFor(android: isAndroid);
      if (asset == null) {
        throw UpdateException(
          'В релизе v${info.version} нет сборки для ${isAndroid ? 'Android' : 'Windows'}',
        );
      }
      final next = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message: 'Доступно обновление v${info.version} (сборка ${info.build})',
        totalBytes: asset.size,
        checkedAt: checkedAt,
      );
      _emit(next);
      return next;
    } on TimeoutException {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Истекло время ожидания ответа GitHub. Проверьте подключение к интернету.',
        checkedAt: _clock(),
      );
      _emit(next);
      return next;
    } catch (error) {
      final message = error is UpdateException
          ? error.message
          : 'Не удалось проверить обновления: $error';
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: message,
        checkedAt: _clock(),
      );
      _emit(next);
      return next;
    } finally {
      _checking = false;
    }
  }

  UpdateInfo _parseManifest(
    Map<String, dynamic> manifest,
    Map<String, Map<String, dynamic>> releaseAssets,
  ) {
    final version = '${manifest['version'] ?? ''}'.trim();
    if (version.isEmpty) {
      throw const UpdateException('Манифест обновления не содержит версии');
    }
    final build = (manifest['build'] as num?)?.toInt() ?? 0;
    final notes = '${manifest['notes'] ?? ''}'.trim();
    DateTime? releasedAt;
    final releasedRaw = manifest['releasedAt'];
    if (releasedRaw is String) {
      releasedAt = DateTime.tryParse(releasedRaw);
    }
    UpdateAsset? parseAsset(String platformKey) {
      final assetsRaw = manifest['assets'];
      if (assetsRaw is! Map) {
        return null;
      }
      final itemRaw = assetsRaw[platformKey];
      if (itemRaw is! Map) {
        return null;
      }
      final item = Map<String, dynamic>.from(itemRaw);
      final name = '${item['name'] ?? ''}';
      final sha256 = '${item['sha256'] ?? ''}'.trim().toLowerCase();
      if (name.isEmpty) {
        return null;
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
        // Манифест без корректной контрольной суммы SHA-256 небезопасен:
        // такой ассет игнорируется и не может быть установлен.
        return null;
      }
      final releaseAsset = releaseAssets[name];
      if (releaseAsset == null) {
        return null;
      }
      final url = '${releaseAsset['browser_download_url'] ?? ''}';
      if (url.isEmpty) {
        return null;
      }
      final size = (releaseAsset['size'] as num?)?.toInt() ?? 0;
      return UpdateAsset(
        name: name,
        downloadUrl: url,
        size: size,
        sha256: sha256,
      );
    }

    final abiAssets = <String, UpdateAsset>{};
    for (final key in const <String>[
      'androidArm64',
      'androidArm',
      'androidX64',
    ]) {
      final parsed = parseAsset(key);
      if (parsed != null) {
        abiAssets[key] = parsed;
      }
    }
    return UpdateInfo(
      version: version,
      build: build,
      notes: notes,
      releasedAt: releasedAt,
      androidAsset: parseAsset('android'),
      windowsAsset: parseAsset('windows'),
      androidAbiAssets: abiAssets,
    );
  }

  // ---------------------------------------------------------------------------
  // Загрузка обновления с прогрессом и проверкой SHA-256
  // ---------------------------------------------------------------------------

  Future<Directory> _updatesDirectory() async {
    if (_updatesDirProvider != null) {
      return _updatesDirProvider();
    }
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'updates'));
  }

  /// Скачивает доступное обновление в `.../updates/`, проверяет SHA-256.
  Future<UpdateState> downloadLatest() async {
    if (_downloading || _state.phase != UpdatePhase.available) {
      return _state;
    }
    final info = _state.latest;
    final asset = _state.asset;
    if (info == null || asset == null) {
      return _state;
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(asset.sha256)) {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'В манифесте обновления отсутствует корректная контрольная сумма SHA-256',
      );
      _emit(next);
      return next;
    }
    _downloading = true;
    try {
      final dir = await _updatesDirectory();
      await dir.create(recursive: true);
      final fallbackName = isAndroid ? androidAssetName : windowsAssetName;
      final fileName = asset.name.isNotEmpty ? asset.name : fallbackName;
      final target = File(p.join(dir.path, fileName));
      final partFile = File('${target.path}.part');
      var existingLength = 0;
      if (await partFile.exists()) {
        final length = await partFile.length();
        if (length > 0 && (asset.size <= 0 || length < asset.size)) {
          existingLength = length;
        } else {
          await partFile.delete();
        }
      }
      _emit(
        _state.copyWith(
          phase: UpdatePhase.downloading,
          progress: asset.size > 0 ? existingLength / asset.size : 0,
          receivedBytes: existingLength,
          totalBytes: asset.size,
          message: existingLength > 0
              ? 'Докачка обновления v${info.version} с ${(existingLength / (1024 * 1024)).toStringAsFixed(1)} МБ…'
              : 'Загрузка обновления v${info.version}…',
          downloadedPath: null,
        ),
      );
      final request = http.Request('GET', Uri.parse(asset.downloadUrl));
      request.headers['User-Agent'] = 'LAN-Sync-Updater';
      request.headers['Accept'] = 'application/octet-stream';
      if (existingLength > 0) {
        request.headers['Range'] = 'bytes=$existingLength-';
      }
      final response = await _http
          .send(request)
          .timeout(const Duration(seconds: 30));
      final isPartial = existingLength > 0 && response.statusCode == 206;
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw UpdateException(
          'Сервер обновлений вернул код ${response.statusCode}',
        );
      }
      // Если сервер не поддержал Range и вернул 200 — поток содержит файл
      // целиком, поэтому .part перезаписывается с нуля.
      final resumedFrom = isPartial ? existingLength : 0;
      final totalBytes = isPartial
          ? (asset.size > 0
                ? asset.size
                : (response.contentLength != null && response.contentLength! > 0
                      ? resumedFrom + response.contentLength!
                      : 0))
          : ((response.contentLength != null && response.contentLength! > 0)
                ? response.contentLength!
                : asset.size);
      final sink = partFile.openWrite(
        mode: isPartial ? FileMode.append : FileMode.write,
      );
      var received = resumedFrom;
      final stopwatch = Stopwatch()..start();
      var lastEmitMs = -1000;
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 60),
        )) {
          sink.add(chunk);
          received += chunk.length;
          final elapsedMs = stopwatch.elapsedMilliseconds;
          if (elapsedMs - lastEmitMs >= 150 ||
              (totalBytes > 0 && received >= totalBytes)) {
            lastEmitMs = elapsedMs;
            final fraction = totalBytes > 0
                ? (received / totalBytes).clamp(0.0, 1.0).toDouble()
                : 0.0;
            final percentText = totalBytes > 0
                ? '${(fraction * 100).round()}%'
                : '${(received / 1024).round()} КБ';
            _emit(
              _state.copyWith(
                phase: UpdatePhase.downloading,
                progress: fraction,
                receivedBytes: received,
                totalBytes: totalBytes,
                message: 'Загрузка обновления v${info.version}… $percentText',
              ),
            );
          }
        }
        await sink.flush();
        await sink.close();
      } catch (_) {
        try {
          await sink.close();
        } catch (_) {}
        rethrow;
      }

      final downloadedSize = await partFile.exists()
          ? await partFile.length()
          : -1;
      if (asset.size > 0 && downloadedSize != asset.size) {
        try {
          await partFile.delete();
        } catch (_) {}
        throw UpdateException(
          'Размер загруженного обновления ($downloadedSize байт) не совпадает с манифестом (${asset.size} байт)',
        );
      }
      if (asset.sha256.isNotEmpty) {
        final actualSha = await _crypto.sha256File(partFile.path);
        if (actualSha.toLowerCase() != asset.sha256.toLowerCase()) {
          try {
            await partFile.delete();
          } catch (_) {}
          throw const UpdateException(
            'Контрольная сумма загруженного обновления не совпадает (SHA-256)',
          );
        }
      }
      if (await target.exists()) {
        await target.delete();
      }
      await partFile.rename(target.path);
      final size = await target.length();
      final next = _state.copyWith(
        phase: UpdatePhase.readyToInstall,
        downloadedPath: target.path,
        progress: 1,
        receivedBytes: size,
        totalBytes: size,
        message:
            'Обновление v${info.version} загружено и проверено (SHA-256). Готово к установке — данные и настройки сохранятся.',
      );
      _emit(next);
      await _log(
        status: SyncLogStatus.success.name,
        message:
            'Загружено обновление v${info.version} (сборка ${info.build}, $size байт): ${target.path}',
      );
      return next;
    } on TimeoutException {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Истекло время ожидания загрузки обновления',
      );
      _emit(next);
      await _log(
        status: SyncLogStatus.error.name,
        message: 'Тайм-аут загрузки обновления',
      );
      return next;
    } catch (error) {
      final message = error is UpdateException
          ? error.message
          : 'Не удалось загрузить обновление: $error';
      final next = _state.copyWith(phase: UpdatePhase.error, message: message);
      _emit(next);
      await _log(status: SyncLogStatus.error.name, message: message);
      return next;
    } finally {
      _downloading = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Установка обновления
  // ---------------------------------------------------------------------------

  /// Запускает установку скачанного обновления.
  ///
  /// Android: открывает системный установщик APK (данные сохраняются).
  /// Windows: запускает PowerShell-скрипт, который дождётся выхода приложения,
  /// заменит файлы в папке установки и перезапустит `lan_sync.exe`.
  Future<UpdateState> installDownloaded({
    Future<void> Function()? beforeExit,
  }) async {
    final path = _state.downloadedPath;
    final info = _state.latest;
    if (path == null ||
        info == null ||
        _state.phase != UpdatePhase.readyToInstall) {
      return _state;
    }
    final file = File(path);
    if (!await file.exists()) {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Файл обновления не найден. Скачайте обновление заново.',
      );
      _emit(next);
      return next;
    }
    try {
      // Дополнительная проверка подлинности помимо SHA-256 из манифеста:
      // APK должен быть подписан тем же сертификатом, что и установленное
      // приложение; файл Windows не должен иметь недействительную подпись.
      if (isAndroid) {
        bool signatureOk = false;
        try {
          signatureOk = await _androidSignatureVerifier(path);
        } catch (_) {
          signatureOk = false;
        }
        if (!signatureOk) {
          const message =
              'Подпись APK не совпадает с установленным LAN Sync. Обновление отклонено.';
          final next = _state.copyWith(
            phase: UpdatePhase.error,
            message: message,
          );
          _emit(next);
          await _log(status: SyncLogStatus.error.name, message: message);
          return next;
        }
      } else if (isWindows) {
        SignatureState signature = SignatureState.unavailable;
        try {
          signature = await _windowsSignatureVerifier(path);
        } catch (_) {
          signature = SignatureState.unavailable;
        }
        if (signature == SignatureState.invalid) {
          const message =
              'Authenticode-подпись файла обновления недействительна. Обновление отклонено.';
          final next = _state.copyWith(
            phase: UpdatePhase.error,
            message: message,
          );
          _emit(next);
          await _log(status: SyncLogStatus.error.name, message: message);
          return next;
        }
      }
      _emit(
        _state.copyWith(
          phase: UpdatePhase.installing,
          message: 'Запуск установки обновления…',
        ),
      );
      if (isAndroid) {
        final status = await NativeBridge.installApk(path);
        if (status == 'started') {
          final next = _state.copyWith(
            phase: UpdatePhase.readyToInstall,
            message: 'Открыт системный установщик Android. Подтвердите обновление — все данные и настройки сохранятся.',
          );
          _emit(next);
          await _log(
            status: SyncLogStatus.success.name,
            message:
                'Запущена установка обновления v${info.version} через системный установщик Android.',
          );
          return next;
        }
        if (status == 'permission_required') {
          final next = _state.copyWith(
            phase: UpdatePhase.readyToInstall,
            message: 'Разрешите LAN Sync устанавливать обновления (Настройки → Установка неизвестных приложений) и нажмите «Установить» ещё раз. Разрешение запрашивается один раз.',
          );
          _emit(next);
          return next;
        }
        throw UpdateException('Системный установщик не запущен ($status)');
      }
      if (isWindows) {
        final exePath = Platform.resolvedExecutable;
        final installDir = File(exePath).parent.path;
        final exeName = p.basename(exePath);
        final dir = await _updatesDirectory();
        await dir.create(recursive: true);
        final scriptPath = p.join(dir.path, 'apply_update_$pid.ps1');
        final logPath = p.join(dir.path, 'update_apply.log');
        await File(scriptPath)
            .writeAsString(_windowsUpdaterScript, flush: true);
        await Process.start('powershell.exe', <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          scriptPath,
          '-ProcessId',
          '$pid',
          '-ZipPath',
          path,
          '-InstallDir',
          installDir,
          '-ExeName',
          exeName,
          '-LogPath',
          logPath,
        ], mode: ProcessStartMode.detached);
        await _log(
          status: SyncLogStatus.success.name,
          message:
              'Запущено обновление Windows v${info.version}: приложение закроется, файлы будут заменены и перезапущены.',
        );
        if (beforeExit != null) {
          await beforeExit();
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
        _exitCallback(0);
        return _state;
      }
      throw const UpdateException(
        'Установка обновлений поддерживается только на Android и Windows',
      );
    } catch (error) {
      final message = error is UpdateException
          ? error.message
          : 'Не удалось установить обновление: $error';
      final next = _state.copyWith(phase: UpdatePhase.error, message: message);
      _emit(next);
      await _log(status: SyncLogStatus.error.name, message: message);
      return next;
    }
  }

  Future<void> _log({required String status, required String message}) async {
    try {
      await _store.log(status, message);
    } catch (_) {
      // Журнал не должен ломать обновление.
    }
  }

  Future<void> dispose() async {
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }

  /// PowerShell-скрипт самообновления Windows (ASCII, пути передаются аргументами).
  static const String _windowsUpdaterScript = r'''
param(
  [Parameter(Mandatory=$true)][int]$ProcessId,
  [Parameter(Mandatory=$true)][string]$ZipPath,
  [Parameter(Mandatory=$true)][string]$InstallDir,
  [Parameter(Mandatory=$true)][string]$ExeName,
  [Parameter(Mandatory=$true)][string]$LogPath
)
$ErrorActionPreference = 'Stop'
$log = @()
function Write-Log([string]$m) { $script:log += ((Get-Date).ToString('s') + ' ' + $m) }
try {
  Write-Log "Waiting for process $ProcessId to exit"
  try { Wait-Process -Id $ProcessId -Timeout 60 -ErrorAction SilentlyContinue } catch {}
  Start-Sleep -Milliseconds 600
  $stage = Join-Path (Split-Path -Parent $LogPath) 'stage'
  if (Test-Path $stage) { Remove-Item -Path $stage -Recurse -Force }
  Write-Log "Extracting $ZipPath"
  Expand-Archive -Path $ZipPath -DestinationPath $stage -Force
  $source = $stage
  $children = @(Get-ChildItem -Path $stage -Force)
  if ($children.Count -eq 1 -and $children[0].PSIsContainer) { $source = $children[0].FullName }
  $robocopy = Join-Path $env:SystemRoot 'System32\robocopy.exe'
  Write-Log "Copying $source -> $InstallDir"
  & $robocopy $source $InstallDir /E /R:10 /W:1 /NFL /NDL /NP /NJH /NJS /NC /NS | Out-Null
  $code = $LASTEXITCODE
  Write-Log "robocopy exit code $code"
  if ($code -ge 8) { throw "robocopy failed with exit code $code" }
  Remove-Item -Path $stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -Path $ZipPath -Force -ErrorAction SilentlyContinue
  Write-Log "OK"
} catch {
  Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
  try {
    $exePath = Join-Path $InstallDir $ExeName
    if (Test-Path $exePath) {
      Write-Log "Starting $exePath"
      Start-Process -FilePath $exePath -WorkingDirectory $InstallDir
    }
  } catch {
    Write-Log ("ERROR starting app: " + $_.Exception.Message)
  }
  try { Set-Content -Path $LogPath -Value $log -Encoding UTF8 } catch {}
  try { Remove-Item -Path $PSCommandPath -Force -ErrorAction SilentlyContinue } catch {}
}
''';
}
