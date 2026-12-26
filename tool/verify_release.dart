/// Проверка опубликованного GitHub Release LAN Sync.
///
/// Проверяет:
/// - наличие ровно 8 ожидаемых ассетов и их размеры в GitHub Release;
/// - подпись Ed25519 манифеста `lan-sync-update.json` встроенным публичным
///   ключом;
/// - соответствие SHA-256/размеров файлов манифесту (в `--dist` или при
///   `--deep` потоковой загрузкой);
/// - доступность манифеста через зеркала GitHub Releases и докачку по HTTP
///   Range (ожидается 206 и 1024 байта).
///
/// Использование:
///   dart tool/verify_release.dart [tag] [--repo owner/name] [--dist dir]
///       [--deep] [--mirror prefix,...] [--skip-mirror] [--wait seconds]
///       [--help]
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:lan_sync/core/updates/update_manifest.dart';

const String defaultRepository = 'thodstein/lan-sync';
const String updateManifestAssetName = 'lan-sync-update.json';

/// Ожидаемые файлы релиза (8 штук, включая манифест).
const List<String> expectedReleaseAssetNames = <String>[
  'lan-sync-android-universal.apk',
  'lan-sync-android-arm64-v8a.apk',
  'lan-sync-android-armeabi-v7a.apk',
  'lan-sync-android-x86_64.apk',
  'lan-sync-windows-x64.zip',
  'lan-sync-setup-x64.exe',
  'lan-sync-windows-x64.msix',
  updateManifestAssetName,
];

/// Соответствие ключей манифеста и имён файлов ассетов.
const Map<String, String> manifestAssetNames = <String, String>{
  'android': 'lan-sync-android-universal.apk',
  'androidArm64': 'lan-sync-android-arm64-v8a.apk',
  'androidArm': 'lan-sync-android-armeabi-v7a.apk',
  'androidX64': 'lan-sync-android-x86_64.apk',
  'windows': 'lan-sync-windows-x64.zip',
  'windowsInstaller': 'lan-sync-setup-x64.exe',
  'windowsMsix': 'lan-sync-windows-x64.msix',
};

/// Зеркала по умолчанию (в порядке приоритета UpdateService).
const List<String> defaultMirrorPrefixes = <String>[
  'https://gh-proxy.com/',
  'https://xsadwsd.kdns.fr/',
  'https://cdn.gh-proxy.org/',
  'https://tvv.tw/',
  'https://gh-proxy.cc/',
  'https://gh-proxy.org/',
];

class ReleaseVerificationException implements Exception {
  const ReleaseVerificationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Ассет из ответа GitHub Releases API.
class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    required this.downloadUrl,
    this.digest,
  });

  final String name;
  final int size;
  final String downloadUrl;
  final String? digest;

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    final name = '${json['name'] ?? ''}'.trim();
    final size = (json['size'] as num?)?.toInt() ?? -1;
    final url = '${json['browser_download_url'] ?? ''}'.trim();
    final digestRaw = json['digest'];
    final digest = digestRaw is String && digestRaw.trim().isNotEmpty
        ? digestRaw.trim()
        : null;
    return ReleaseAsset(
      name: name,
      size: size,
      downloadUrl: url,
      digest: digest,
    );
  }
}

/// Минимальная модель релиза, полученная из GitHub API.
class ReleaseInfo {
  const ReleaseInfo({
    required this.tagName,
    required this.draft,
    required this.prerelease,
    required this.assets,
  });

  final String tagName;
  final bool draft;
  final bool prerelease;
  final List<ReleaseAsset> assets;

  factory ReleaseInfo.fromJson(Map<String, dynamic> json) {
    final rawAssets = json['assets'];
    final assets = rawAssets is List
        ? rawAssets
              .whereType<Map>()
              .map(
                (item) =>
                    ReleaseAsset.fromJson(Map<String, dynamic>.from(item)),
              )
              .toList(growable: false)
        : const <ReleaseAsset>[];
    return ReleaseInfo(
      tagName: '${json['tag_name'] ?? ''}'.trim(),
      draft: json['draft'] == true,
      prerelease: json['prerelease'] == true,
      assets: assets,
    );
  }
}

class MirrorCheckResult {
  const MirrorCheckResult({
    required this.prefix,
    required this.manifestSha256,
    required this.rangeAssetName,
    required this.rangeBytes,
  });

  final String prefix;
  final String manifestSha256;
  final String rangeAssetName;
  final int rangeBytes;
}

class ReleaseVerificationResult {
  const ReleaseVerificationResult({
    required this.tag,
    required this.version,
    required this.build,
    required this.keyId,
    required this.assetCount,
    required this.verifiedFileHashes,
    required this.mirror,
  });

  final String tag;
  final String version;
  final int build;
  final String keyId;
  final int assetCount;

  /// Файлы, SHA-256 которых проверен по локальным файлам или загрузкой.
  final List<String> verifiedFileHashes;
  final MirrorCheckResult mirror;
}

/// Нормализует тег: `3.7.0` → `v3.7.0`, `v3.7.0` → `v3.7.0`.
String normalizeReleaseTag(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const ReleaseVerificationException('Не указан тег релиза');
  }
  return trimmed.startsWith('v') ? trimmed : 'v$trimmed';
}

/// Проверяет, что список ассетов релиза ровно совпадает с ожидаемым.
Map<String, ReleaseAsset> validateReleaseAssets(List<ReleaseAsset> assets) {
  final byName = <String, ReleaseAsset>{};
  for (final asset in assets) {
    if (asset.name.isEmpty) {
      throw const ReleaseVerificationException('Ассет с пустым именем');
    }
    if (byName.containsKey(asset.name)) {
      throw ReleaseVerificationException('Дублирующийся ассет: ${asset.name}');
    }
    byName[asset.name] = asset;
  }
  final missing = expectedReleaseAssetNames
      .where((name) => !byName.containsKey(name))
      .toList(growable: false);
  final extra = byName.keys
      .where((name) => !expectedReleaseAssetNames.contains(name))
      .toList(growable: false);
  if (missing.isNotEmpty || extra.isNotEmpty) {
    throw ReleaseVerificationException(
      'Состав ассетов не совпадает: отсутствуют [$missing], лишние [$extra]',
    );
  }
  for (final asset in byName.values) {
    if (asset.size <= 0) {
      throw ReleaseVerificationException(
        'Ассет ${asset.name} имеет некорректный размер ${asset.size}',
      );
    }
  }
  return byName;
}

/// Проверяет структуру манифеста и его соответствие ассетам GitHub Release.
/// Возвращает карту `имя файла → sha256`.
Map<String, String> validateManifestAgainstRelease({
  required Map<String, dynamic> manifest,
  required String expectedVersion,
  required Map<String, ReleaseAsset> releaseAssets,
}) {
  if ('${manifest['version'] ?? ''}'.trim() != expectedVersion) {
    throw ReleaseVerificationException(
      'Версия манифеста ${manifest['version']} не совпадает с $expectedVersion',
    );
  }
  final build = manifest['build'];
  if (build is! int || build <= 0) {
    throw ReleaseVerificationException(
      'Некорректная сборка в манифесте: $build',
    );
  }
  final keyId = '${manifest['keyId'] ?? ''}'.trim();
  if (keyId.isEmpty) {
    throw const ReleaseVerificationException(
      'В манифесте отсутствует поле keyId',
    );
  }
  final rawAssets = manifest['assets'];
  if (rawAssets is! Map) {
    throw const ReleaseVerificationException(
      'В манифесте отсутствует объект assets',
    );
  }
  final keys = rawAssets.keys.map((key) => '$key').toList(growable: false);
  final missing = manifestAssetNames.keys
      .where((key) => !keys.contains(key))
      .toList(growable: false);
  final extra = keys
      .where((key) => !manifestAssetNames.containsKey(key))
      .toList(growable: false);
  if (missing.isNotEmpty || extra.isNotEmpty) {
    throw ReleaseVerificationException(
      'Состав assets манифеста не совпадает: отсутствуют [$missing], лишние [$extra]',
    );
  }
  final sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
  final hashes = <String, String>{};
  for (final entry in manifestAssetNames.entries) {
    final rawItem = rawAssets[entry.key];
    if (rawItem is! Map) {
      throw ReleaseVerificationException(
        'Ассет манифеста ${entry.key} не является объектом',
      );
    }
    final item = Map<String, dynamic>.from(rawItem);
    final name = '${item['name'] ?? ''}';
    if (name != entry.value) {
      throw ReleaseVerificationException(
        'Манифест ${entry.key}: имя "$name" вместо "${entry.value}"',
      );
    }
    final sha = '${item['sha256'] ?? ''}'.toLowerCase();
    if (!sha256Pattern.hasMatch(sha)) {
      throw ReleaseVerificationException(
        'Манифест ${entry.key}: некорректный SHA-256 "$sha"',
      );
    }
    final size = item['size'];
    if (size is! int || size <= 0) {
      throw ReleaseVerificationException(
        'Манифест ${entry.key}: некорректный размер $size',
      );
    }
    final releaseAsset = releaseAssets[name];
    if (releaseAsset == null) {
      throw ReleaseVerificationException(
        'Ассет $name из манифеста отсутствует в релизе',
      );
    }
    if (releaseAsset.size != size) {
      throw ReleaseVerificationException(
        'Размер $name в релизе (${releaseAsset.size}) не совпадает с манифестом ($size)',
      );
    }
    final digest = releaseAsset.digest;
    if (digest != null && digest.startsWith('sha256:')) {
      final releaseSha = digest.substring('sha256:'.length).toLowerCase();
      if (releaseSha != sha) {
        throw ReleaseVerificationException(
          'SHA-256 $name в GitHub API не совпадает с манифестом',
        );
      }
    }
    hashes[name] = sha;
  }
  return hashes;
}

String _sha256Hex(List<int> bytes) =>
    crypto.sha256.convert(bytes).toString().toLowerCase();

Future<String> _fileSha256(File file) async {
  final digestSink = _DigestSink();
  final hashSink = crypto.sha256.startChunkedConversion(digestSink);
  await for (final chunk in file.openRead()) {
    hashSink.add(chunk);
  }
  hashSink.close();
  final digest = digestSink.value;
  if (digest == null) {
    throw ReleaseVerificationException(
      'Не удалось вычислить SHA-256 ${file.path}',
    );
  }
  return digest.toString().toLowerCase();
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class _HttpResult {
  const _HttpResult({required this.statusCode, required this.body});

  final int statusCode;
  final Uint8List body;
}

class ReleaseVerifier {
  ReleaseVerifier({
    required String tag,
    this.repository = defaultRepository,
    this.distDir,
    this.deep = false,
    this.skipMirror = false,
    this.waitSeconds = 0,
    List<String>? mirrorPrefixes,
    this.publicKeyBase64,
    Uri? githubApiBase,
    Uri? githubDownloadBase,
    Duration? retryDelay,
  }) : tag = normalizeReleaseTag(tag),
       mirrorPrefixes = mirrorPrefixes ?? defaultMirrorPrefixes,
       githubApiBase = githubApiBase ?? Uri.parse('https://api.github.com'),
       githubDownloadBase =
           githubDownloadBase ?? Uri.parse('https://github.com'),
       retryDelay = retryDelay ?? const Duration(seconds: 3);

  static const int _maxManifestBytes = 1024 * 1024;
  static const int _rangeLength = 1024;
  static const int _maxDownloadBytes = 1024 * 1024 * 1024;

  final String tag;
  final String repository;
  final Directory? distDir;
  final bool deep;
  final bool skipMirror;
  final int waitSeconds;
  final List<String> mirrorPrefixes;
  final String? publicKeyBase64;
  final Uri githubApiBase;
  final Uri githubDownloadBase;
  final Duration retryDelay;

  String get expectedVersion => tag.startsWith('v') ? tag.substring(1) : tag;

  Future<ReleaseVerificationResult> verify() async {
    final release = await _fetchRelease();
    final assetsByName = validateReleaseAssets(release.assets);
    final manifestAsset = assetsByName[updateManifestAssetName]!;
    final manifestBytes = await _downloadBytes(
      Uri.parse(manifestAsset.downloadUrl),
      maxBytes: _maxManifestBytes,
    );
    if (manifestBytes.length != manifestAsset.size) {
      throw ReleaseVerificationException(
        'Размер lan-sync-update.json (${manifestBytes.length}) не совпадает '
        'с метаданными GitHub (${manifestAsset.size})',
      );
    }
    final manifestSha = _sha256Hex(manifestBytes);
    final digest = manifestAsset.digest;
    if (digest != null && digest.startsWith('sha256:')) {
      final releaseSha = digest.substring('sha256:'.length).toLowerCase();
      if (releaseSha != manifestSha) {
        throw const ReleaseVerificationException(
          'SHA-256 lan-sync-update.json не совпадает с метаданными GitHub',
        );
      }
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(manifestBytes, allowMalformed: false));
    } catch (_) {
      throw const ReleaseVerificationException(
        'lan-sync-update.json не является корректным UTF-8 JSON',
      );
    }
    if (decoded is! Map) {
      throw const ReleaseVerificationException(
        'lan-sync-update.json должен быть JSON-объектом',
      );
    }
    final manifest = Map<String, dynamic>.from(decoded);
    final validSignature = await verifyUpdateManifestSignature(
      manifest,
      publicKeyBase64: publicKeyBase64,
    );
    if (!validSignature) {
      throw const ReleaseVerificationException(
        'Ed25519-подпись манифеста недействительна',
      );
    }
    final expectedHashes = validateManifestAgainstRelease(
      manifest: manifest,
      expectedVersion: expectedVersion,
      releaseAssets: assetsByName,
    );

    final verifiedFileHashes = <String>[];
    final localDist = distDir;
    if (localDist != null) {
      for (final entry in expectedHashes.entries) {
        final file = File(
          '${localDist.path}${Platform.pathSeparator}${entry.key}',
        );
        if (!await file.exists()) {
          throw ReleaseVerificationException(
            'В каталоге --dist отсутствует файл ${entry.key}',
          );
        }
        final size = await file.length();
        final manifestSize = _manifestAssetSize(manifest, entry.key);
        if (size != manifestSize) {
          throw ReleaseVerificationException(
            'Размер ${entry.key} в --dist ($size) не совпадает с манифестом ($manifestSize)',
          );
        }
        final sha = await _fileSha256(file);
        if (sha != entry.value) {
          throw ReleaseVerificationException(
            'SHA-256 ${entry.key} в --dist не совпадает с манифестом',
          );
        }
        verifiedFileHashes.add(entry.key);
      }
      final localManifest = File(
        '${localDist.path}${Platform.pathSeparator}$updateManifestAssetName',
      );
      if (await localManifest.exists()) {
        if (_sha256Hex(await localManifest.readAsBytes()) != manifestSha) {
          throw const ReleaseVerificationException(
            'Локальный lan-sync-update.json отличается от опубликованного',
          );
        }
      }
    } else if (deep) {
      for (final entry in expectedHashes.entries) {
        final asset = assetsByName[entry.key]!;
        final sha = await _downloadAndHash(
          Uri.parse(asset.downloadUrl),
          maxBytes: _maxDownloadBytes,
        );
        if (sha != entry.value) {
          throw ReleaseVerificationException(
            'SHA-256 ${entry.key} после загрузки не совпадает с манифестом',
          );
        }
        verifiedFileHashes.add(entry.key);
      }
    }

    final mirror = skipMirror
        ? MirrorCheckResult(
            prefix: 'пропущено',
            manifestSha256: manifestSha,
            rangeAssetName: 'пропущено',
            rangeBytes: 0,
          )
        : await _verifyMirror(
            manifestBytes: manifestBytes,
            manifestSha256: manifestSha,
            assetsByName: assetsByName,
          );

    return ReleaseVerificationResult(
      tag: tag,
      version: '${manifest['version']}',
      build: manifest['build'] as int,
      keyId: '${manifest['keyId']}',
      assetCount: release.assets.length,
      verifiedFileHashes: verifiedFileHashes,
      mirror: mirror,
    );
  }

  int _manifestAssetSize(Map<String, dynamic> manifest, String assetName) {
    final rawAssets = manifest['assets'] as Map;
    for (final entry in manifestAssetNames.entries) {
      if (entry.value == assetName) {
        final item = rawAssets[entry.key] as Map;
        return (item['size'] as num).toInt();
      }
    }
    throw ReleaseVerificationException('Нет размера для $assetName');
  }

  Future<ReleaseInfo> _fetchRelease() async {
    final apiUrl = githubApiBase.resolve(
      '/repos/$repository/releases/tags/$tag',
    );
    final deadline = DateTime.now().add(Duration(seconds: waitSeconds));
    while (true) {
      final response = await _request(
        apiUrl,
        headers: _githubApiHeaders(includeAuth: true),
        maxBytes: 1024 * 1024,
      );
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.body));
        if (decoded is! Map) {
          throw const ReleaseVerificationException(
            'GitHub API вернул не JSON-объект релиза',
          );
        }
        final release = ReleaseInfo.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (release.tagName != tag) {
          throw ReleaseVerificationException(
            'Тег релиза ${release.tagName} не совпадает с $tag',
          );
        }
        if (release.draft) {
          throw const ReleaseVerificationException('Релиз остаётся черновиком');
        }
        if (release.prerelease) {
          throw const ReleaseVerificationException(
            'Релиз помечен как prerelease',
          );
        }
        if (release.assets.length == expectedReleaseAssetNames.length ||
            DateTime.now().isAfter(deadline)) {
          return release;
        }
      } else if (response.statusCode == 404 &&
          DateTime.now().isBefore(deadline)) {
        // Релиз мог ещё не появиться/не все ассеты загружены.
      } else {
        throw ReleaseVerificationException(
          'GitHub API вернул HTTP ${response.statusCode} для $apiUrl'
          '${response.statusCode == 403 || response.statusCode == 429 ? ' (возможен rate limit — задайте GITHUB_TOKEN)' : ''}',
        );
      }
      if (DateTime.now().isAfter(deadline)) {
        throw ReleaseVerificationException(
          'Релиз $tag не найден или не содержит 8 ассетов за $waitSeconds с',
        );
      }
      await Future<void>.delayed(retryDelay);
    }
  }

  Map<String, String> _githubApiHeaders({required bool includeAuth}) {
    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    if (includeAuth) {
      final token =
          Platform.environment['GITHUB_TOKEN'] ??
          Platform.environment['GH_TOKEN'];
      if (token != null && token.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${token.trim()}';
      }
    }
    return headers;
  }

  Future<MirrorCheckResult> _verifyMirror({
    required Uint8List manifestBytes,
    required String manifestSha256,
    required Map<String, ReleaseAsset> assetsByName,
  }) async {
    final manifestUrl = assetsByName[updateManifestAssetName]!.downloadUrl;
    final rangeAsset = assetsByName[manifestAssetNames['android']!]!;
    final errors = <String>[];
    for (final rawPrefix in mirrorPrefixes) {
      final prefix = rawPrefix.endsWith('/') ? rawPrefix : '$rawPrefix/';
      try {
        final mirrorManifest = await _downloadBytes(
          Uri.parse('$prefix$manifestUrl'),
          maxBytes: _maxManifestBytes,
          headers: _githubApiHeaders(includeAuth: false),
        );
        final mirrorSha = _sha256Hex(mirrorManifest);
        if (mirrorSha != manifestSha256) {
          throw const ReleaseVerificationException(
            'манифест с зеркала отличается по SHA-256',
          );
        }
        final rangeResult = await _request(
          Uri.parse('$prefix${rangeAsset.downloadUrl}'),
          headers: <String, String>{
            ..._githubApiHeaders(includeAuth: false),
            'Range': 'bytes=0-${_rangeLength - 1}',
          },
          maxBytes: _rangeLength + 1,
        );
        if (rangeResult.statusCode != 206) {
          throw ReleaseVerificationException(
            'Range-запрос вернул HTTP ${rangeResult.statusCode} вместо 206',
          );
        }
        if (rangeResult.body.length != _rangeLength) {
          throw ReleaseVerificationException(
            'Range-ответ ${rangeResult.body.length} байт вместо $_rangeLength',
          );
        }
        return MirrorCheckResult(
          prefix: prefix,
          manifestSha256: mirrorSha,
          rangeAssetName: rangeAsset.name,
          rangeBytes: rangeResult.body.length,
        );
      } on ReleaseVerificationException catch (error) {
        errors.add('$prefix — ${error.message}');
      } catch (error) {
        errors.add('$prefix — $error');
      }
    }
    throw ReleaseVerificationException(
      'Ни одно зеркало не прошло проверку: ${errors.join('; ')}',
    );
  }

  Future<Uint8List> _downloadBytes(
    Uri uri, {
    required int maxBytes,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final response = await _request(uri, headers: headers, maxBytes: maxBytes);
    if (response.statusCode != 200) {
      throw ReleaseVerificationException(
        'GET $uri вернул HTTP ${response.statusCode}',
      );
    }
    return response.body;
  }

  Future<String> _downloadAndHash(Uri uri, {required int maxBytes}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 25));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'lan-sync-release-verifier/1.0',
      );
      _githubApiHeaders(includeAuth: false).forEach((key, value) {
        request.headers.set(key, value);
      });
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode != 200) {
        throw ReleaseVerificationException(
          'GET $uri вернул HTTP ${response.statusCode}',
        );
      }
      final digestSink = _DigestSink();
      final hashSink = crypto.sha256.startChunkedConversion(digestSink);
      var total = 0;
      await for (final chunk in response.timeout(
        const Duration(seconds: 120),
      )) {
        total += chunk.length;
        if (total > maxBytes) {
          throw ReleaseVerificationException(
            'Загрузка $uri превысила лимит $maxBytes байт',
          );
        }
        hashSink.add(chunk);
      }
      hashSink.close();
      final digest = digestSink.value;
      if (digest == null) {
        throw ReleaseVerificationException('Не удалось получить SHA-256 $uri');
      }
      return digest.toString().toLowerCase();
    } finally {
      client.close(force: true);
    }
  }

  Future<_HttpResult> _request(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    required int maxBytes,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 25));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'lan-sync-release-verifier/1.0',
      );
      headers.forEach((key, value) => request.headers.set(key, value));
      final response = await request.close().timeout(
        const Duration(seconds: 50),
      );
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 60))) {
        total += chunk.length;
        if (total > maxBytes) {
          throw ReleaseVerificationException(
            'Ответ $uri превысил лимит $maxBytes байт',
          );
        }
        builder.add(chunk);
      }
      return _HttpResult(
        statusCode: response.statusCode,
        body: builder.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }
}

Future<void> main(List<String> args) async {
  try {
    exitCode = await _run(args);
  } on ReleaseVerificationException catch (error) {
    stderr.writeln('verify_release: ${error.message}');
    exitCode = 1;
  } catch (error) {
    stderr.writeln('verify_release: ошибка проверки: $error');
    exitCode = 1;
  }
}

Future<int> _run(List<String> args) async {
  String? tag;
  var repository = defaultRepository;
  String? distPath;
  var deep = false;
  var skipMirror = false;
  var waitSeconds = 0;
  var mirrors = defaultMirrorPrefixes;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    String nextValue() {
      if (i + 1 >= args.length) {
        throw ReleaseVerificationException('Для $arg нужно значение');
      }
      return args[++i];
    }

    switch (arg) {
      case '--help':
      case '-h':
        stdout.writeln(
          'Использование: dart tool/verify_release.dart [tag] '
          '[--repo owner/name] [--dist dir] [--deep] '
          '[--mirror prefix,...] [--skip-mirror] [--wait seconds]\n'
          'Без аргумента tag берётся из pubspec.yaml.',
        );
        return 0;
      case '--repo':
        repository = nextValue();
      case '--dist':
        distPath = nextValue();
      case '--deep':
        deep = true;
      case '--skip-mirror':
        skipMirror = true;
      case '--wait':
        waitSeconds = int.tryParse(nextValue()) ?? -1;
        if (waitSeconds < 0) {
          throw const ReleaseVerificationException('--wait должен быть >= 0');
        }
      case '--mirror':
        final raw = nextValue();
        mirrors = raw
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toList(growable: false);
        if (mirrors.isEmpty) {
          throw const ReleaseVerificationException('Пустой список --mirror');
        }
      default:
        if (arg.startsWith('--')) {
          throw ReleaseVerificationException('Неизвестный флаг $arg');
        }
        if (tag != null) {
          throw ReleaseVerificationException('Лишний аргумент $arg');
        }
        tag = arg;
    }
  }
  if (tag == null) {
    final pubspec = File('pubspec.yaml');
    if (!pubspec.existsSync()) {
      throw const ReleaseVerificationException(
        'Не указан тег и не найден pubspec.yaml',
      );
    }
    final match = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());
    if (match == null) {
      throw const ReleaseVerificationException(
        'Не удалось определить версию из pubspec.yaml',
      );
    }
    tag = 'v${match.group(1)}';
  }
  Directory? distDir;
  if (distPath != null) {
    final dir = Directory(distPath);
    if (!dir.existsSync()) {
      throw ReleaseVerificationException(
        'Каталог --dist не найден: ${dir.path}',
      );
    }
    distDir = dir;
  }
  final verifier = ReleaseVerifier(
    tag: tag,
    repository: repository,
    distDir: distDir,
    deep: deep,
    skipMirror: skipMirror,
    waitSeconds: waitSeconds,
    mirrorPrefixes: mirrors,
  );
  final result = await verifier.verify();
  stdout.writeln(
    'verify_release: релиз ${result.tag} — ${result.assetCount} ассетов, '
    'версия ${result.version}, сборка ${result.build}, keyId ${result.keyId}.',
  );
  if (result.verifiedFileHashes.isEmpty) {
    stdout.writeln(
      'verify_release: SHA-256 файлов сверены по метаданным GitHub '
      '(для глубокой проверки укажите --dist или --deep).',
    );
  } else {
    stdout.writeln(
      'verify_release: SHA-256 подтверждён для ${result.verifiedFileHashes.length} '
      'файлов: ${result.verifiedFileHashes.join(', ')}.',
    );
  }
  if (!skipMirror) {
    stdout.writeln(
      'verify_release: зеркало ${result.mirror.prefix} — манифест идентичен '
      '(SHA-256 ${result.mirror.manifestSha256}), Range 206 '
      '(${result.mirror.rangeBytes} байт ${result.mirror.rangeAssetName}).',
    );
  } else {
    stdout.writeln(
      'verify_release: проверка зеркал пропущена (--skip-mirror).',
    );
  }
  stdout.writeln('verify_release: проверка релиза пройдена.');
  return 0;
}
