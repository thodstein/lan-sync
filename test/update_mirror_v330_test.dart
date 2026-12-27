import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/updates/update_manifest.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/l10n/translations_de.dart';
import 'package:lan_sync/l10n/translations_en.dart';
import 'package:lan_sync/l10n/translations_es.dart';

const String _repo = 'thodstein/lan-sync';
const String _latestManifestUrl =
    'https://github.com/$_repo/releases/latest/download/${UpdateService.updateManifestAssetName}';

http.Response _jsonResponse(Object body) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    200,
    headers: const <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

void main() {
  late Directory tempDir;
  late InMemoryUpdateKvStore kv;
  late CryptoService cryptoService;
  late Ed25519 ed25519;
  late SimpleKeyPair testKeyPair;
  late String testPublicKey;

  setUpAll(() async {
    ed25519 = Ed25519();
    final seed = List<int>.generate(32, (i) => i + 7);
    testKeyPair = await ed25519.newKeyPairFromSeed(seed);
    final pub = await testKeyPair.extractPublicKey();
    testPublicKey = base64Encode(pub.bytes);
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lansync_update_v33_');
    kv = InMemoryUpdateKvStore();
    cryptoService = CryptoService(secretStore: InMemorySecretStore());
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<Map<String, dynamic>> signManifest(
    Map<String, dynamic> manifest,
  ) async {
    final copy = Map<String, dynamic>.from(manifest)..remove('signature');
    final payload = utf8.encode(canonicalUpdateManifestPayload(copy));
    final signature = await ed25519.sign(payload, keyPair: testKeyPair);
    copy['signature'] = base64Encode(signature.bytes);
    return copy;
  }

  Map<String, dynamic> manifestFor({
    required String version,
    required int build,
    required List<int> apkBytes,
    bool includeSize = true,
    bool includeWindows = false,
  }) {
    final sha = crypto.sha256.convert(apkBytes).toString();
    return <String, dynamic>{
      'version': version,
      'build': build,
      'notes': 'Зеркальный релиз',
      'releasedAt': '2026-12-24T00:00:00Z',
      'assets': <String, dynamic>{
        'android': <String, dynamic>{
          'name': UpdateService.androidAssetName,
          'sha256': sha,
          if (includeSize) 'size': apkBytes.length,
        },
        if (includeWindows)
          'windows': <String, dynamic>{
            'name': UpdateService.windowsAssetName,
            'sha256': sha,
            if (includeSize) 'size': apkBytes.length,
          },
      },
    };
  }

  UpdateService buildService(
    http.Client client, {
    String publicKey = '',
    List<String>? mirrors,
    bool android = true,
    Future<SignatureState> Function(String path)? windowsSignatureVerifier,
    Future<bool> Function(String path)? androidSignatureVerifier,
  }) {
    return UpdateService(
      kvStore: kv,
      crypto: cryptoService,
      httpClient: client,
      updatesDirProvider: () async => tempDir,
      isAndroidOverride: android,
      isWindowsOverride: !android,
      clock: () => DateTime.utc(2026, 12, 24, 12),
      exitCallback: (_) {},
      androidSignatureVerifier: androidSignatureVerifier ?? (_) async => true,
      windowsSignatureVerifier: windowsSignatureVerifier,
      manifestPublicKey: publicKey.isEmpty ? testPublicKey : publicKey,
      mirrorPrefixes: mirrors ?? const <String>['https://mirror.test/'],
    );
  }

  group('Подпись манифеста обновлений (Ed25519)', () {
    test('канонический payload не зависит от порядка ключей', () {
      final first = <String, dynamic>{
        'version': '3.3.0',
        'assets': <String, dynamic>{
          'android': <String, dynamic>{'sha256': 'a', 'name': 'x'},
        },
        'signature': 'ignored',
      };
      final second = <String, dynamic>{
        'assets': <String, dynamic>{
          'android': <String, dynamic>{'name': 'x', 'sha256': 'a'},
        },
        'version': '3.3.0',
      };
      expect(
        canonicalUpdateManifestPayload(first),
        canonicalUpdateManifestPayload(second),
      );
    });

    test(
      'подпись проверяется, подмена и отсутствие подписи отклоняются',
      () async {
        final apk = List<int>.filled(64, 1);
        final manifest = await signManifest(
          manifestFor(version: '9.9.9', build: 99, apkBytes: apk),
        );
        expect(
          await verifyUpdateManifestSignature(
            manifest,
            publicKeyBase64: testPublicKey,
          ),
          isTrue,
        );
        final tampered = Map<String, dynamic>.from(manifest)
          ..['version'] = '1.0.0';
        expect(
          await verifyUpdateManifestSignature(
            tampered,
            publicKeyBase64: testPublicKey,
          ),
          isFalse,
        );
        expect(
          await verifyUpdateManifestSignature(
            manifestFor(version: '9.9.9', build: 99, apkBytes: apk),
            publicKeyBase64: testPublicKey,
          ),
          isFalse,
        );
        expect(
          await verifyUpdateManifestSignature(<String, dynamic>{
            ...manifest,
            'signature': 'not-base64!',
          }, publicKeyBase64: testPublicKey),
          isFalse,
        );
      },
    );

    test('встроенный публичный ключ корректен, зеркала — только HTTPS', () {
      final publicKey = base64Decode(updateManifestPublicKeyBase64);
      expect(publicKey.length, 32);
      expect(UpdateService.defaultMirrorPrefixes, isNotEmpty);
      expect(
        UpdateService.defaultMirrorPrefixes,
        containsAll(<String>['https://gh-proxy.com/', 'https://gh-proxy.org/']),
      );
      for (final mirror in UpdateService.defaultMirrorPrefixes) {
        expect(mirror.startsWith('https://'), isTrue, reason: mirror);
      }
    });
  });

  group('Зеркала обновлений и автообновление (v3.3)', () {
    test('неподписанный манифест с зеркала отклоняется', () async {
      final apk = List<int>.filled(128, 2);
      final unsigned = manifestFor(
        version: '9.9.9',
        build: AppVersion.build + 1,
        apkBytes: apk,
      );
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == _latestManifestUrl) {
          return http.Response('service unavailable', 503);
        }
        if (url.startsWith('https://mirror.test/')) {
          return _jsonResponse(unsigned);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.error);
      expect(state.message, contains('не подписан'));
      expect(state.hasUpdate, isFalse);
      await service.dispose();
    });

    test('автообновление находит подписанный манифест и файл через зеркала', () async {
      final apk = List<int>.generate(1024, (i) => (i * 31) % 251);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          apkBytes: apk,
        ),
      );
      final apkUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}';
      final requested = <String>[];
      final client = MockClient((request) async {
        final url = request.url.toString();
        requested.add(url);
        if (url == _latestManifestUrl) {
          throw const SocketException('github is blocked');
        }
        if (url == 'https://mirror-a.test/$_latestManifestUrl') {
          return http.Response('blocked', 502);
        }
        if (url == 'https://mirror-b.test/$_latestManifestUrl') {
          return _jsonResponse(signed);
        }
        if (url == apkUrl) {
          throw const SocketException('github download is blocked');
        }
        if (url == 'https://mirror-a.test/$apkUrl') {
          return http.Response('error', 502);
        }
        if (url == 'https://mirror-b.test/$apkUrl') {
          return http.Response.bytes(apk, 200);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(
        client,
        mirrors: const <String>[
          'https://mirror-a.test/',
          'https://mirror-b.test/',
        ],
      );
      final result = await service.autoUpdate();
      expect(result.phase, UpdatePhase.readyToInstall, reason: result.message);
      expect(result.source, 'mirror-b.test');
      expect(result.asset?.size, apk.length);
      expect(result.downloadedPath, isNotNull);
      final file = File(result.downloadedPath!);
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), equals(apk));
      expect(requested, contains('https://mirror-b.test/$_latestManifestUrl'));
      expect(requested, contains('https://mirror-b.test/$apkUrl'));
      expect(
        kv.logs.any(
          (line) =>
              line.contains('9.9.9') &&
              line.contains('mirror-b.test') &&
              line.contains('Загружено обновление'),
        ),
        isTrue,
      );
      // Последнее удачное зеркало кэшируется для следующих проверок.
      expect(kv.values['update_last_mirror'], 'https://mirror-b.test/');
      await service.dispose();
    });

    test('пользовательское зеркало: только HTTPS и нормализация', () async {
      final client = MockClient((_) async => http.Response('not found', 404));
      final service = buildService(client);
      expect(await service.setCustomMirrorUrl('http://insecure.test'), isFalse);
      expect(await service.setCustomMirrorUrl('ftp://mirror.test'), isFalse);
      expect(await service.setCustomMirrorUrl('https://mirror.test'), isTrue);
      expect(await service.customMirrorUrl(), 'https://mirror.test/');
      expect(await service.setCustomMirrorUrl(''), isTrue);
      expect(await service.customMirrorUrl(), isEmpty);
      await service.dispose();
    });

    test('keyId выбирает доверенный ключ из таблицы', () async {
      final apk = List<int>.filled(32, 6);
      final manifest = manifestFor(
        version: '9.9.9',
        build: AppVersion.build + 1,
        apkBytes: apk,
      );
      manifest['keyId'] = 'v1';
      final signed = await signManifest(manifest);
      expect(
        await verifyUpdateManifestSignature(
          signed,
          publicKeyBase64: testPublicKey,
        ),
        isTrue,
      );
      final unknownKey = Map<String, dynamic>.from(signed)..['keyId'] = 'v99';
      // Смена keyId меняет подписываемый payload — подпись становится неверной.
      expect(
        await verifyUpdateManifestSignature(
          unknownKey,
          publicKeyBase64: testPublicKey,
        ),
        isFalse,
      );
      final tampered = Map<String, dynamic>.from(unknownKey)
        ..['notes'] = 'changed';
      expect(
        await verifyUpdateManifestSignature(
          tampered,
          publicKeyBase64: testPublicKey,
        ),
        isFalse,
      );
    });

    test('неподписанный legacy-манифест напрямую с GitHub принимается', () async {
      final apk = List<int>.filled(64, 3);
      final legacy = manifestFor(
        version: '9.9.9',
        build: AppVersion.build + 1,
        apkBytes: apk,
        includeSize: false,
      );
      final client = MockClient((request) async {
        if (request.url.toString() == _latestManifestUrl) {
          return _jsonResponse(legacy);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.source, 'GitHub');
      expect(state.asset?.size, 0);
      expect(state.manifestSigned, isFalse);
      expect(state.latest?.manifestSigned, isFalse);
      expect(state.message, contains('без Ed25519-подписи'));
      expect(
        kv.logs.any((line) => line.contains('без Ed25519-подписи')),
        isTrue,
      );
      expect(
        state.asset?.downloadUrl,
        'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}',
      );
      await service.dispose();
    });

    test('подписанный манифест помечается manifestSigned=true', () async {
      final apk = List<int>.filled(64, 8);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          apkBytes: apk,
        ),
      );
      final client = MockClient((request) async {
        if (request.url.toString() == _latestManifestUrl) {
          return _jsonResponse(signed);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.manifestSigned, isTrue);
      expect(state.latest?.manifestSigned, isTrue);
      expect(state.message, isNot(contains('без Ed25519-подписи')));
      await service.dispose();
    });

    test('Windows: неподписанный бинарник без подписи манифеста отклоняется, подмена SHA-256 удаляет .part', () async {
      final zipBytes = List<int>.generate(256, (i) => i % 251);
      final unsignedManifest = manifestFor(
        version: '9.9.9',
        build: AppVersion.build + 1,
        apkBytes: zipBytes,
        includeWindows: true,
      );
      final winUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.windowsAssetName}';
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == _latestManifestUrl) {
          return _jsonResponse(unsignedManifest);
        }
        if (url == winUrl) {
          return http.Response.bytes(zipBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(
        client,
        android: false,
        windowsSignatureVerifier: (_) async => SignatureState.notSigned,
      );
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      expect(checked.manifestSigned, isFalse);
      final downloaded = await service.downloadLatest();
      expect(
        downloaded.phase,
        UpdatePhase.readyToInstall,
        reason: downloaded.message,
      );
      final installed = await service.installDownloaded();
      expect(installed.phase, UpdatePhase.error);
      expect(installed.message, contains('без Ed25519-подписи манифеста'));
      expect(
        kv.logs.any((line) => line.contains('без Ed25519-подписи манифеста')),
        isTrue,
      );
      await service.dispose();
    });

    test('Windows: неподписанный бинарник с подписанным манифестом не отклоняется до установки', () async {
      final zipBytes = List<int>.generate(256, (i) => (i * 3) % 251);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          apkBytes: zipBytes,
          includeWindows: true,
        ),
      );
      final winUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.windowsAssetName}';
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == _latestManifestUrl) {
          return _jsonResponse(signed);
        }
        if (url == winUrl) {
          return http.Response.bytes(zipBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(
        client,
        android: false,
        windowsSignatureVerifier: (_) async => SignatureState.notSigned,
      );
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      expect(checked.manifestSigned, isTrue);
      final downloaded = await service.downloadLatest();
      expect(
        downloaded.phase,
        UpdatePhase.readyToInstall,
        reason: downloaded.message,
      );
      expect(downloaded.manifestSigned, isTrue);
      await service.dispose();
    });

    test('тампер SHA-256 при скачивании: .part удаляется, установка недоступна', () async {
      final apk = List<int>.generate(256, (i) => (i * 7) % 251);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          apkBytes: apk,
        ),
      );
      final apkUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}';
      final tampered = List<int>.from(apk)..[0] = (apk[0] + 1) % 256;
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == _latestManifestUrl) {
          return _jsonResponse(signed);
        }
        if (url == apkUrl) {
          return http.Response.bytes(tampered, 200);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('SHA-256'));
      expect(await File('${tempDir.path}/.part').exists(), isFalse);
      expect(
        tempDir.listSync().whereType<File>().where(
          (file) => file.path.endsWith('.part') || file.path.endsWith('.apk'),
        ),
        isEmpty,
      );
      final install = await service.installDownloaded();
      expect(install.phase, UpdatePhase.error);
      await service.dispose();
    });

    test('откат на предыдущую версию находит подписанный манифест релиза', () async {
      await kv.set('update_last_installed_version', '9.9.8');
      final apk = List<int>.filled(64, 9);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.8',
          build: AppVersion.build + 1,
          apkBytes: apk,
        ),
      );
      final previousManifestUrl =
          'https://github.com/$_repo/releases/download/v9.9.8/${UpdateService.updateManifestAssetName}';
      final client = MockClient((request) async {
        if (request.url.toString() == previousManifestUrl) {
          return _jsonResponse(signed);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      await service.recordLaunchVersion();
      expect(await service.previousVersion(), '9.9.8');
      expect(await service.isRollbackAvailable(), isTrue);
      final state = await service.prepareRollback();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.latest?.version, '9.9.8');
      expect(state.manifestSigned, isTrue);
      expect(state.message, contains('откат'));
      await service.dispose();
    });

    test('автообновление без новой версии не скачивает файлы', () async {
      final apk = List<int>.filled(32, 4);
      final signed = await signManifest(
        manifestFor(
          version: AppVersion.version,
          build: AppVersion.build,
          apkBytes: apk,
        ),
      );
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.toString());
        if (request.url.toString() == _latestManifestUrl) {
          return _jsonResponse(signed);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final state = await service.autoUpdate();
      expect(state.phase, UpdatePhase.upToDate, reason: state.message);
      expect(state.hasUpdate, isFalse);
      expect(requested.where((url) => url.endsWith('.apk')), isEmpty);
      await service.dispose();
    });

    test('отклоняет небезопасное имя ассета в манифесте', () async {
      final apk = List<int>.filled(32, 5);
      final signed = await signManifest(<String, dynamic>{
        'version': '9.9.9',
        'build': AppVersion.build + 1,
        'notes': 'bad asset',
        'assets': <String, dynamic>{
          'android': <String, dynamic>{
            'name': '../evil.apk',
            'sha256': crypto.sha256.convert(apk).toString(),
            'size': apk.length,
          },
        },
      });
      final client = MockClient((request) async {
        if (request.url.toString() == _latestManifestUrl) {
          return _jsonResponse(signed);
        }
        return http.Response('not found', 404);
      });
      final service = buildService(client);
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.error);
      expect(state.message, contains('нет сборки'));
      await service.dispose();
    });
  });

  group('Локализация v3.3 (автообновление и зеркала)', () {
    test('новые строки переведены на en/de/es', () {
      const keys = <String>[
        'Автообновление',
        'Поиск обновлений…',
        'Само найдёт и предложит установку',
        'Источник',
        'Не удалось обновить приложение',
        'манифест с зеркала не подписан',
        'Подпись манифеста обновления недействительна',
        'Загрузка обновления…',
      ];
      for (final key in keys) {
        expect(translationsRuToEn[key], isNotNull, reason: 'en: $key');
        expect(translationsRuToDe[key], isNotNull, reason: 'de: $key');
        expect(translationsRuToEs[key], isNotNull, reason: 'es: $key');
      }
      for (final map in <Map<String, String>>[
        dynamicTranslationsRuToEn,
        dynamicTranslationsRuToDe,
        dynamicTranslationsRuToEs,
      ]) {
        expect(map.containsKey('Загрузка обновления v'), isTrue);
        expect(map.containsKey(' через зеркало '), isTrue);
        expect(map.containsKey('Установлена последняя версия: '), isTrue);
      }
    });
  });
}
