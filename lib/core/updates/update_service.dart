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
import 'update_manifest.dart';

/// Версия текущей сборки (передаётся через --dart-define при сборке релиза).
class AppVersion {
  AppVersion._();

  static const String version = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '3.10.0',
  );
  static const int build = int.fromEnvironment('APP_BUILD', defaultValue: 31);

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
    this.manifestSigned = true,
  });

  final String version;
  final int build;
  final String notes;
  final DateTime? releasedAt;
  final UpdateAsset? androidAsset;
  final UpdateAsset? windowsAsset;

  /// Подписан ли манифест Ed25519-ключом приложения. Неподписанные
  /// legacy-манифесты допускаются только напрямую с GitHub по HTTPS и
  /// всегда сопровождаются предупреждением пользователю.
  final bool manifestSigned;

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
    this.source,
    this.manifestSigned = true,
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

  /// Источник, из которого получен манифест: `GitHub` или хост зеркала.
  final String? source;

  /// Подписан ли манифест обновления Ed25519-ключом приложения.
  /// Для неподписанного legacy-манифеста UI показывает предупреждение,
  /// а неподписанный Windows-бинарник без подписи манифеста отклоняется.
  final bool manifestSigned;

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
    Object? source = _unset,
    bool? manifestSigned,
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
      source: identical(source, _unset) ? this.source : source as String?,
      manifestSigned: manifestSigned ?? this.manifestSigned,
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

class _ManifestCandidate {
  const _ManifestCandidate({
    required this.url,
    required this.source,
    required this.direct,
    this.mirrorPrefix,
  });

  final String url;
  final String source;
  final bool direct;
  final String? mirrorPrefix;
}

class _ManifestFetch {
  const _ManifestFetch({
    required this.info,
    required this.source,
    required this.signed,
  });

  final UpdateInfo info;
  final String source;
  final bool signed;
}

class _DownloadCandidate {
  const _DownloadCandidate({
    required this.url,
    required this.label,
    this.mirrorPrefix,
  });

  final String url;
  final String label;
  final String? mirrorPrefix;
}

class _UpdateAttemptException implements Exception {
  const _UpdateAttemptException(this.message, {this.deletePart = false});

  final String message;
  final bool deletePart;

  @override
  String toString() => message;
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
    List<String>? mirrorPrefixes,
    String? manifestPublicKey,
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
           windowsSignatureVerifier ?? NativeBridge.checkWindowsSignature,
       _mirrorPrefixes = _normalizeMirrorPrefixes(
         mirrorPrefixes ?? defaultMirrorPrefixes,
       ),
       _manifestPublicKey = manifestPublicKey;

  static const String updateManifestAssetName = 'lan-sync-update.json';
  static const String androidAssetName = 'lan-sync-android-universal.apk';
  static const String windowsAssetName = 'lan-sync-windows-x64.zip';
  static const Duration autoCheckInterval = Duration(hours: 6);

  /// Проверенные зеркала GitHub Releases (URL-префикс + исходный URL).
  /// Используются как резерв, если основной GitHub недоступен; скачиваемый
  /// файл всегда проверяется по SHA-256 и подписи, а манифест — по Ed25519.
  static const List<String> defaultMirrorPrefixes = <String>[
    // Порядок: сначала самые быстрые проверенные зеркала, медленный
    // gh-proxy.org оставлен последним резервом.
    'https://gh-proxy.com/',
    'https://xsadwsd.kdns.fr/',
    'https://cdn.gh-proxy.org/',
    'https://tvv.tw/',
    'https://gh-proxy.cc/',
    'https://gh-proxy.org/',
  ];

  /// Тайм-аут одного запроса манифеста/API к одному источнику.
  static const Duration manifestTimeout = Duration(seconds: 8);

  /// Максимальный размер манифеста обновления (защита от переполнения).
  static const int maxManifestBytes = 512 * 1024;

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
  final List<String> _mirrorPrefixes;
  final String? _manifestPublicKey;

  static List<String> _normalizeMirrorPrefixes(List<String> prefixes) {
    final result = <String>[];
    for (final raw in prefixes) {
      var value = raw.trim();
      if (value.isEmpty) {
        continue;
      }
      if (!value.startsWith('https://')) {
        continue;
      }
      if (!value.endsWith('/')) {
        value = '$value/';
      }
      if (!result.contains(value)) {
        result.add(value);
      }
    }
    return result;
  }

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

  static bool _isHttpsMirror(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > 200) {
      return false;
    }
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        !trimmed.contains(' ') &&
        !trimmed.contains('@');
  }

  static String _normalizeCustomMirror(String value) {
    var trimmed = value.trim();
    if (trimmed.isNotEmpty && !trimmed.endsWith('/')) {
      trimmed = '$trimmed/';
    }
    return trimmed;
  }

  /// Пользовательское HTTPS-зеркало обновлений (пусто — автоматический выбор).
  Future<String> customMirrorUrl() async {
    try {
      final raw = (await _store.get(KvKeys.updateCustomMirror) ?? '').trim();
      final normalized = _normalizeCustomMirror(raw);
      return _isHttpsMirror(normalized) ? normalized : '';
    } catch (_) {
      return '';
    }
  }

  /// Сохраняет пользовательское зеркало (пустая строка сбрасывает).
  /// Возвращает false, если URL не HTTPS или некорректен.
  Future<bool> setCustomMirrorUrl(String raw) async {
    final normalized = _normalizeCustomMirror(raw);
    if (normalized.isEmpty) {
      try {
        await _store.set(KvKeys.updateCustomMirror, '');
      } catch (_) {}
      return true;
    }
    if (!_isHttpsMirror(normalized)) {
      return false;
    }
    try {
      await _store.set(KvKeys.updateCustomMirror, normalized);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Приоритетные зеркала: пользовательское, последнее удачное, встроенные.
  Future<List<String>> _activeMirrorPrefixes() async {
    final result = <String>[];
    final custom = await customMirrorUrl();
    if (custom.isNotEmpty) {
      result.add(custom);
    }
    try {
      final lastRaw = (await _store.get(KvKeys.updateLastMirror) ?? '').trim();
      final last = _normalizeCustomMirror(lastRaw);
      if (_isHttpsMirror(last) && !result.contains(last)) {
        result.add(last);
      }
    } catch (_) {}
    for (final prefix in _mirrorPrefixes) {
      if (!result.contains(prefix)) {
        result.add(prefix);
      }
    }
    return result;
  }

  Future<void> _rememberMirror(String prefix) async {
    if (!_isHttpsMirror(prefix)) {
      return;
    }
    try {
      await _store.set(KvKeys.updateLastMirror, prefix);
    } catch (_) {
      // Кэш зеркала не критичен.
    }
  }

  Map<String, String> get _githubHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'LAN-Sync-Updater',
  };

  List<String> _sourceUrls(String directUrl, List<String> mirrors) {
    return <String>[
      directUrl,
      for (final prefix in mirrors) '$prefix$directUrl',
    ];
  }

  String _sourceLabel(String url, String directUrl) {
    if (url == directUrl) {
      return 'GitHub';
    }
    final prefix = url.substring(0, url.length - directUrl.length);
    final host = Uri.tryParse(prefix)?.host ?? '';
    return host.isEmpty ? 'зеркало' : host;
  }

  Future<T> _firstSuccessful<T>(
    List<Future<T>> futures, {
    required Object Function(List<String> errors) onAllFailed,
  }) {
    if (futures.isEmpty) {
      return Future<T>.error(onAllFailed(const <String>[]));
    }
    final completer = Completer<T>();
    var pending = futures.length;
    final errors = <String>[];
    for (final future in futures) {
      future.then(
        (value) {
          if (!completer.isCompleted) {
            completer.complete(value);
          }
        },
        onError: (Object error, StackTrace stack) {
          errors.add(error is UpdateException ? error.message : '$error');
          pending--;
          if (pending == 0 && !completer.isCompleted) {
            completer.completeError(onAllFailed(errors));
          }
        },
      );
    }
    return completer.future;
  }

  Future<dynamic> _fetchGitHubApiJson({
    required String path,
    required bool expectList,
    required String notFoundMessage,
    bool allowMirrors = true,
  }) async {
    final directUrl = 'https://api.github.com$path';
    Future<dynamic> attempt(String url, String label) async {
      try {
        final response = await _http
            .get(Uri.parse(url), headers: _githubHeaders)
            .timeout(manifestTimeout);
        if (response.statusCode == 404) {
          throw UpdateException(notFoundMessage);
        }
        if (response.statusCode != 200) {
          throw UpdateException('GitHub API вернул код ${response.statusCode}');
        }
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (expectList ? decoded is! List : decoded is! Map) {
          throw const UpdateException('Некорректный ответ GitHub Releases API');
        }
        return decoded;
      } on TimeoutException {
        throw UpdateException('$label: тайм-аут');
      } on UpdateException catch (error) {
        throw UpdateException('$label: ${error.message}');
      } catch (error) {
        throw UpdateException('$label: $error');
      }
    }

    final directFailure = <String>[];
    try {
      return await attempt(directUrl, 'GitHub');
    } on UpdateException catch (error) {
      directFailure.add(error.message);
    }
    final mirrors = allowMirrors
        ? await _activeMirrorPrefixes()
        : const <String>[];
    if (mirrors.isEmpty) {
      throw UpdateException(directFailure.first);
    }
    final mirrorFutures = <Future<dynamic>>[
      for (final prefix in mirrors)
        attempt('$prefix$directUrl', Uri.parse(prefix).host),
    ];
    return _firstSuccessful<dynamic>(
      mirrorFutures,
      onAllFailed: (errors) => UpdateException(
        'Не удалось получить данные GitHub API (${<String>[...directFailure, ...errors].join('; ')})',
      ),
    );
  }

  /// Выбирает релиз GitHub с учётом канала: stable — только стабильные,
  /// beta — включая пре-релизы (первый подходящий из списка). Запросы идут
  /// напрямую на GitHub, а при недоступности — через зеркала.
  Future<Map<String, dynamic>> _fetchReleaseForChannel({
    String? tag,
    bool allowMirrors = true,
  }) async {
    if (tag != null && tag.isNotEmpty) {
      final decoded = await _fetchGitHubApiJson(
        path: '/repos/$_repository/releases/tags/$tag',
        expectList: false,
        notFoundMessage: 'Релиз $tag не найден на GitHub',
        allowMirrors: allowMirrors,
      );
      return Map<String, dynamic>.from(decoded as Map);
    }
    final channel = await updateChannel();
    if (channel == 'beta') {
      final decoded = await _fetchGitHubApiJson(
        path: '/repos/$_repository/releases?per_page=20',
        expectList: true,
        notFoundMessage: 'Релизы с обновлениями ещё не опубликованы',
        allowMirrors: allowMirrors,
      );
      for (final raw in decoded as List) {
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
    final decoded = await _fetchGitHubApiJson(
      path: '/repos/$_repository/releases/latest',
      expectList: false,
      notFoundMessage: 'Релизы с обновлениями ещё не опубликованы',
      allowMirrors: allowMirrors,
    );
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<List<_ManifestCandidate>> _manifestCandidates({String? tag}) async {
    final tail = tag == null
        ? 'releases/latest/download/$updateManifestAssetName'
        : 'releases/download/$tag/$updateManifestAssetName';
    final directUrl = 'https://github.com/$_repository/$tail';
    final mirrors = await _activeMirrorPrefixes();
    return <_ManifestCandidate>[
      _ManifestCandidate(url: directUrl, source: 'GitHub', direct: true),
      for (final url in _sourceUrls(directUrl, mirrors).skip(1))
        _ManifestCandidate(
          url: url,
          source: _sourceLabel(url, directUrl),
          direct: false,
          mirrorPrefix: url.substring(0, url.length - directUrl.length),
        ),
    ];
  }

  /// Загружает манифест обновления с GitHub или с зеркала.
  ///
  /// Сначала запрашивается напрямую GitHub; при ошибке зеркала опрашиваются
  /// параллельно (первый валидный ответ побеждает). Манифест с зеркала обязан
  /// быть подписан Ed25519 ключом, встроенным в приложение; неподписанный
  /// манифест принимается только напрямую с GitHub (совместимость с релизами
  /// до v3.3.0).
  Future<_ManifestFetch> _fetchManifest({String? tag}) async {
    final candidates = await _manifestCandidates(tag: tag);
    final direct = candidates.firstWhere((candidate) => candidate.direct);
    final mirrors = candidates
        .where((candidate) => !candidate.direct)
        .toList(growable: false);

    Future<_ManifestFetch> attempt(_ManifestCandidate candidate) async {
      try {
        final response = await _http
            .get(
              Uri.parse(candidate.url),
              headers: const <String, String>{
                'Accept': 'application/octet-stream',
                'User-Agent': 'LAN-Sync-Updater',
              },
            )
            .timeout(manifestTimeout);
        if (response.statusCode != 200) {
          throw UpdateException('HTTP ${response.statusCode}');
        }
        if (response.bodyBytes.length > maxManifestBytes) {
          throw const UpdateException('манифест слишком большой');
        }
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is! Map) {
          throw const UpdateException('некорректный формат манифеста');
        }
        final manifest = Map<String, dynamic>.from(decoded);
        final rawSignature = manifest['signature'];
        var signed = false;
        if (rawSignature is String && rawSignature.trim().isNotEmpty) {
          final valid = await verifyUpdateManifestSignature(
            manifest,
            publicKeyBase64: _manifestPublicKey,
          );
          if (!valid) {
            throw const UpdateException('недействительная подпись манифеста');
          }
          signed = true;
        } else if (!candidate.direct) {
          throw const UpdateException('манифест с зеркала не подписан');
        }
        final info = _parseManifest(
          manifest,
          const <String, Map<String, dynamic>>{},
          manifestSigned: signed,
        );
        final mirrorPrefix = candidate.mirrorPrefix;
        if (mirrorPrefix != null) {
          await _rememberMirror(mirrorPrefix);
        }
        return _ManifestFetch(
          info: info,
          source: candidate.source,
          signed: signed,
        );
      } on TimeoutException {
        throw UpdateException('${candidate.source}: тайм-аут');
      } on UpdateException catch (error) {
        throw UpdateException('${candidate.source}: ${error.message}');
      } catch (error) {
        throw UpdateException('${candidate.source}: $error');
      }
    }

    final directFailure = <String>[];
    try {
      return await attempt(direct);
    } on UpdateException catch (error) {
      directFailure.add(error.message);
    }
    if (mirrors.isEmpty) {
      throw UpdateException(
        'Не удалось получить манифест обновлений: ${directFailure.join('; ')}',
      );
    }
    final mirrorFutures = <Future<_ManifestFetch>>[
      for (final candidate in mirrors) attempt(candidate),
    ];
    return _firstSuccessful<_ManifestFetch>(
      mirrorFutures,
      onAllFailed: (errors) => UpdateException(
        'Не удалось получить манифест обновлений: ${<String>[...directFailure, ...errors].join('; ')}',
      ),
    );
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
    final manifestMap = Map<String, dynamic>.from(manifestDecoded);
    final rawSignature = manifestMap['signature'];
    var signed = false;
    if (rawSignature is String && rawSignature.trim().isNotEmpty) {
      final valid = await verifyUpdateManifestSignature(
        manifestMap,
        publicKeyBase64: _manifestPublicKey,
      );
      if (!valid) {
        throw const UpdateException(
          'Подпись манифеста обновления недействительна',
        );
      }
      signed = true;
    }
    return _parseManifest(manifestMap, assets, manifestSigned: signed);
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
      UpdateInfo info;
      String? source;
      try {
        final fetched = await _fetchManifest(tag: 'v$previous');
        info = fetched.info;
        source = fetched.source;
      } on UpdateException {
        // Fallback для очень старых релизов без автономного манифеста.
        final release = await _fetchReleaseForChannel(
          tag: 'v$previous',
          allowMirrors: false,
        );
        info = await _loadReleaseInfo(release);
      }
      final asset = info.assetFor(android: isAndroid);
      if (asset == null) {
        throw UpdateException(
          'В релизе v${info.version} нет сборки для ${isAndroid ? 'Android' : 'Windows'}',
        );
      }
      final unsignedSuffix = info.manifestSigned
          ? ''
          : ' Внимание: манифест без Ed25519-подписи — проверяются только HTTPS и SHA-256.';
      final next = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message:
            'Доступен откат к v${info.version} (сборка ${info.build})$unsignedSuffix',
        totalBytes: asset.size,
        checkedAt: _clock(),
        source: source,
        manifestSigned: info.manifestSigned,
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
  // Автообновление: проверка → загрузка (установку подтверждает UI)
  // ---------------------------------------------------------------------------

  /// Полный цикл автообновления: ищет обновление (GitHub + зеркала) и сразу
  /// скачивает его с проверкой SHA-256. Если обновление уже скачано —
  /// возвращает состояние readyToInstall. Установка выполняется после
  /// подтверждения пользователя ([installDownloaded]).
  Future<UpdateState> autoUpdate() async {
    if (_checking || _downloading) {
      return _state;
    }
    if (!isSupported) {
      return checkForUpdates();
    }
    if (_state.phase == UpdatePhase.readyToInstall) {
      return _state;
    }
    if (_state.phase == UpdatePhase.available && _state.asset != null) {
      return downloadLatest();
    }
    final checked = await checkForUpdates();
    if (checked.phase != UpdatePhase.available) {
      return checked;
    }
    return downloadLatest();
  }

  // ---------------------------------------------------------------------------
  // Проверка обновлений через GitHub Releases API
  // ---------------------------------------------------------------------------

  /// Ищет последнее обновление (GitHub + зеркала с проверкой подписи
  /// манифеста) и сравнивает его сборку с текущей.
  Future<UpdateState> checkForUpdates() async {
    if (_checking) {
      return _state;
    }
    _checking = true;
    final previous = _state;
    _emit(
      previous.copyWith(
        phase: UpdatePhase.checking,
        message: 'Проверка обновлений…',
        progress: 0,
        receivedBytes: 0,
        totalBytes: 0,
        downloadedPath: null,
        source: null,
      ),
    );
    try {
      if (!isSupported) {
        throw const UpdateException(
          'Обновления поддерживаются только для Android и Windows',
        );
      }
      UpdateInfo info;
      String source;
      final channel = await updateChannel();
      if (channel == 'beta') {
        final releaseJson = await _fetchReleaseForChannel();
        info = await _loadReleaseInfo(releaseJson);
        source = 'GitHub';
      } else {
        try {
          final fetched = await _fetchManifest();
          info = fetched.info;
          source = fetched.source;
        } on UpdateException catch (manifestError) {
          // Резервный путь: GitHub API, если манифест-ассеты недоступны.
          try {
            final releaseJson = await _fetchReleaseForChannel(
              allowMirrors: false,
            );
            info = await _loadReleaseInfo(releaseJson);
            source = 'GitHub';
          } on UpdateException catch (apiError) {
            throw UpdateException(
              '${manifestError.message}; ${apiError.message}',
            );
          }
        }
      }
      final manifestSigned = info.manifestSigned;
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
          source: source,
          manifestSigned: manifestSigned,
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
      final unsignedSuffix = manifestSigned
          ? ''
          : ' Внимание: манифест без Ed25519-подписи (legacy GitHub) — проверяются только HTTPS и SHA-256.';
      if (!manifestSigned) {
        await _log(
          status: SyncLogStatus.warning.name,
          message:
              'Манифест обновления v${info.version} без Ed25519-подписи; используется legacy-проверка HTTPS и SHA-256.',
        );
      }
      final next = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message:
            'Доступно обновление v${info.version} (сборка ${info.build})$unsignedSuffix',
        totalBytes: asset.size,
        checkedAt: checkedAt,
        source: source,
        manifestSigned: manifestSigned,
      );
      _emit(next);
      return next;
    } on TimeoutException {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Истекло время ожидания проверки обновлений. Проверьте подключение к интернету.',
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
    Map<String, Map<String, dynamic>> releaseAssets, {
    bool manifestSigned = true,
  }) {
    final version = '${manifest['version'] ?? ''}'.trim();
    if (version.isEmpty) {
      throw const UpdateException('Манифест обновления не содержит версии');
    }
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,39}$').hasMatch(version) ||
        version.contains('..')) {
      throw const UpdateException('Некорректная версия в манифесте обновления');
    }
    final build = (manifest['build'] as num?)?.toInt() ?? 0;
    final notes = '${manifest['notes'] ?? ''}'.trim();
    DateTime? releasedAt;
    final releasedRaw = manifest['releasedAt'];
    if (releasedRaw is String) {
      releasedAt = DateTime.tryParse(releasedRaw);
    }
    final assetNamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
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
      final name = '${item['name'] ?? ''}'.trim();
      final sha256 = '${item['sha256'] ?? ''}'.trim().toLowerCase();
      if (name.isEmpty ||
          !assetNamePattern.hasMatch(name) ||
          name.contains('..')) {
        return null;
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
        // Манифест без корректной контрольной суммы SHA-256 небезопасен:
        // такой ассет игнорируется и не может быть установлен.
        return null;
      }
      final releaseAsset = releaseAssets[name];
      var url = '${releaseAsset?['browser_download_url'] ?? ''}'.trim();
      if (url.isEmpty) {
        url =
            'https://github.com/$_repository/releases/download/v$version/$name';
      }
      if (!url.startsWith('https://')) {
        return null;
      }
      final manifestSize = (item['size'] as num?)?.toInt() ?? 0;
      final releaseSize = (releaseAsset?['size'] as num?)?.toInt() ?? 0;
      final size = manifestSize > 0 ? manifestSize : releaseSize;
      return UpdateAsset(
        name: name,
        downloadUrl: url,
        size: size < 0 ? 0 : size,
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
      manifestSigned: manifestSigned,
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

  Future<List<_DownloadCandidate>> _downloadCandidates(
    UpdateAsset asset,
  ) async {
    final directUrl = asset.downloadUrl.trim();
    if (!directUrl.startsWith('https://')) {
      return const <_DownloadCandidate>[];
    }
    final directHost = Uri.tryParse(directUrl)?.host ?? '';
    final list = <_DownloadCandidate>[
      _DownloadCandidate(
        url: directUrl,
        label: directHost == 'github.com' || directHost.endsWith('.github.com')
            ? 'GitHub'
            : (directHost.isEmpty ? 'GitHub' : directHost),
      ),
    ];
    final seen = <String>{directUrl};
    for (final prefix in await _activeMirrorPrefixes()) {
      final url = '$prefix$directUrl';
      if (seen.add(url)) {
        final host = Uri.tryParse(prefix)?.host ?? '';
        list.add(
          _DownloadCandidate(
            url: url,
            label: host.isEmpty ? 'зеркало' : host,
            mirrorPrefix: prefix,
          ),
        );
      }
    }
    return list;
  }

  /// Скачивает доступное обновление в `.../updates/`, проверяет SHA-256.
  ///
  /// При недоступности основного GitHub автоматически пробует проверенные
  /// зеркала; при обрыве скачивание продолжается с `.part` (HTTP Range).
  /// Перед установкой файл всегда проверяется по SHA-256 из манифеста.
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
    final candidates = await _downloadCandidates(asset);
    if (candidates.isEmpty) {
      final next = _state.copyWith(
        phase: UpdatePhase.error,
        message: 'Некорректный адрес загрузки обновления',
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
      final failures = <String>[];
      for (var index = 0; index < candidates.length; index++) {
        final candidate = candidates[index];
        try {
          return await _downloadFromCandidate(
            info: info,
            asset: asset,
            candidate: candidate,
            partFile: partFile,
            target: target,
          );
        } on _UpdateAttemptException catch (error) {
          failures.add('${candidate.label}: ${error.message}');
          if (error.deletePart) {
            try {
              if (await partFile.exists()) {
                await partFile.delete();
              }
            } catch (_) {}
          }
        } on TimeoutException {
          failures.add('${candidate.label}: тайм-аут');
        } catch (error) {
          final message = error is UpdateException
              ? error.message
              : 'Не удалось загрузить обновление: $error';
          failures.add('${candidate.label}: $message');
        }
        if (index + 1 < candidates.length) {
          final nextLabel = candidates[index + 1].label;
          _emit(
            _state.copyWith(
              phase: UpdatePhase.downloading,
              message:
                  'Источник ${candidate.label} недоступен — пробуем зеркало $nextLabel…',
            ),
          );
        }
      }
      final allTimeout =
          failures.isNotEmpty &&
          failures.every((failure) => failure.endsWith(': тайм-аут'));
      final String message;
      if (allTimeout) {
        message = 'Истекло время ожидания загрузки обновления';
      } else if (failures.isEmpty) {
        message = 'Не удалось загрузить обновление: нет доступных источников';
      } else if (failures.length == 1) {
        message = failures.first.substring(failures.first.indexOf(': ') + 2);
      } else {
        final first = failures.first.substring(
          failures.first.indexOf(': ') + 2,
        );
        message = '$first (${failures.skip(1).join('; ')})';
      }
      final next = _state.copyWith(phase: UpdatePhase.error, message: message);
      _emit(next);
      await _log(status: SyncLogStatus.error.name, message: message);
      return next;
    } finally {
      _downloading = false;
    }
  }

  Future<UpdateState> _downloadFromCandidate({
    required UpdateInfo info,
    required UpdateAsset asset,
    required _DownloadCandidate candidate,
    required File partFile,
    required File target,
  }) async {
    var existingLength = 0;
    if (await partFile.exists()) {
      final length = await partFile.length();
      if (length > 0 && (asset.size <= 0 || length < asset.size)) {
        existingLength = length;
      } else {
        await partFile.delete();
      }
    }
    final viaMirror = candidate.label != 'GitHub';
    final sourceSuffix = viaMirror ? ' (${candidate.label})' : '';
    _emit(
      _state.copyWith(
        phase: UpdatePhase.downloading,
        progress: asset.size > 0 ? existingLength / asset.size : 0,
        receivedBytes: existingLength,
        totalBytes: asset.size,
        message: existingLength > 0
            ? 'Докачка обновления v${info.version} — ${(existingLength / (1024 * 1024)).toStringAsFixed(1)} МБ$sourceSuffix…'
            : viaMirror
            ? 'Загрузка обновления v${info.version} через зеркало ${candidate.label}…'
            : 'Загрузка обновления v${info.version}…',
        downloadedPath: null,
      ),
    );
    final request = http.Request('GET', Uri.parse(candidate.url));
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
      throw _UpdateAttemptException(
        'Размер загруженного обновления ($downloadedSize байт) не совпадает с манифестом (${asset.size} байт)',
        deletePart: true,
      );
    }
    if (asset.sha256.isNotEmpty) {
      final actualSha = await _crypto.sha256File(partFile.path);
      if (actualSha.toLowerCase() != asset.sha256.toLowerCase()) {
        throw const _UpdateAttemptException(
          'Контрольная сумма загруженного обновления не совпадает (SHA-256)',
          deletePart: true,
        );
      }
    }
    if (await target.exists()) {
      await target.delete();
    }
    await partFile.rename(target.path);
    final size = await target.length();
    final mirrorSuffix = viaMirror ? ' через зеркало ${candidate.label}' : '';
    final unsignedWarning = info.manifestSigned
        ? ''
        : ' Внимание: манифест без Ed25519-подписи — проверены только HTTPS и SHA-256.';
    final next = _state.copyWith(
      phase: UpdatePhase.readyToInstall,
      downloadedPath: target.path,
      progress: 1,
      receivedBytes: size,
      totalBytes: size,
      message:
          'Обновление v${info.version} загружено и проверено (SHA-256)$mirrorSuffix.$unsignedWarning '
          'Готово к установке — данные и настройки сохранятся.',
    );
    _emit(next);
    final mirrorPrefix = candidate.mirrorPrefix;
    if (mirrorPrefix != null) {
      await _rememberMirror(mirrorPrefix);
    }
    await _log(
      status: SyncLogStatus.success.name,
      message:
          'Загружено обновление v${info.version} (сборка ${info.build}, $size байт): ${target.path} [${candidate.label}]',
    );
    return next;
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
      var windowsBinaryUnsigned = false;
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
        final unsignedBinary =
            signature == SignatureState.notSigned ||
            signature == SignatureState.unavailable;
        if (unsignedBinary) {
          if (!_state.manifestSigned) {
            const message =
                'Неподписанный файл обновления без Ed25519-подписи манифеста отклонён.';
            final next = _state.copyWith(
              phase: UpdatePhase.error,
              message: message,
            );
            _emit(next);
            await _log(status: SyncLogStatus.error.name, message: message);
            return next;
          }
          windowsBinaryUnsigned = true;
          await _log(
            status: SyncLogStatus.warning.name,
            message:
                'Файл обновления Windows без Authenticode-подписи: подтверждены HTTPS, SHA-256 и Ed25519-подпись манифеста (${info.version}).',
          );
        }
      }
      final installMessage = windowsBinaryUnsigned
          ? 'Файл без Authenticode-подписи: подтверждены HTTPS, SHA-256 и Ed25519-подпись манифеста. Запуск установки обновления…'
          : 'Запуск установки обновления…';
      _emit(
        _state.copyWith(phase: UpdatePhase.installing, message: installMessage),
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
