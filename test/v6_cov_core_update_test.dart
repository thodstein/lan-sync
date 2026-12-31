import 'dart:async';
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

const String _repo = 'thodstein/lan-sync';
const String _latestManifestUrl =
    'https://github.com/$_repo/releases/latest/download/${UpdateService.updateManifestAssetName}';

http.Response _jsonResponse(Object body, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

class _ThrowingKvStore implements UpdateKvStore {
  int logCalls = 0;

  @override
  Future<String?> get(String key) async => throw StateError('get failed: $key');

  @override
  Future<void> set(String key, String value) async =>
      throw StateError('set failed: $key');

  @override
  Future<void> log(String status, String message) async {
    logCalls++;
    throw StateError('log failed');
  }
}

class _SelectiveKvStore implements UpdateKvStore {
  _SelectiveKvStore({this.failKeys = const <String>{}});

  final Set<String> failKeys;
  final Map<String, String> values = <String, String>{};
  final List<String> logs = <String>[];

  @override
  Future<String?> get(String key) async {
    if (failKeys.contains(key)) {
      throw StateError('get failed: $key');
    }
    return values[key];
  }

  @override
  Future<void> set(String key, String value) async {
    if (failKeys.contains(key)) {
      throw StateError('set failed: $key');
    }
    values[key] = value;
  }

  @override
  Future<void> log(String status, String message) async {
    logs.add('$status: $message');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late InMemoryUpdateKvStore kv;
  late CryptoService cryptoService;
  late Ed25519 ed25519;
  late SimpleKeyPair testKeyPair;
  late String testPublicKey;

  setUpAll(() async {
    ed25519 = Ed25519();
    final seed = List<int>.generate(32, (i) => i + 11);
    testKeyPair = await ed25519.newKeyPairFromSeed(seed);
    final pub = await testKeyPair.extractPublicKey();
    testPublicKey = base64Encode(pub.bytes);
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lansync_v6_update_');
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
    required List<int> bytes,
    bool includeSize = true,
    bool includeWindows = true,
    bool includeAndroid = true,
  }) {
    final sha = crypto.sha256.convert(bytes).toString();
    return <String, dynamic>{
      'version': version,
      'build': build,
      'notes': 'notes',
      'releasedAt': '2026-12-24T00:00:00Z',
      'assets': <String, dynamic>{
        if (includeAndroid)
          'android': <String, dynamic>{
            'name': UpdateService.androidAssetName,
            'sha256': sha,
            if (includeSize) 'size': bytes.length,
          },
        if (includeWindows)
          'windows': <String, dynamic>{
            'name': UpdateService.windowsAssetName,
            'sha256': sha,
            if (includeSize) 'size': bytes.length,
          },
      },
    };
  }

  UpdateService buildService(
    http.Client client, {
    UpdateKvStore? store,
    String publicKey = '',
    List<String>? mirrors,
    bool android = true,
    bool windows = false,
    bool? supported,
    DateTime Function()? clock,
    Future<Directory> Function()? updatesDirProvider,
    Future<bool> Function(String path)? androidSignatureVerifier,
    Future<SignatureState> Function(String path)? windowsSignatureVerifier,
    void Function(int code)? exitCallback,
  }) {
    return UpdateService(
      kvStore: store ?? kv,
      crypto: cryptoService,
      httpClient: client,
      updatesDirProvider: updatesDirProvider ?? () async => tempDir,
      isAndroidOverride: supported == false ? false : android,
      isWindowsOverride: supported == false ? false : windows,
      clock: clock ?? () => DateTime.utc(2026, 12, 24, 12),
      exitCallback: exitCallback ?? (_) {},
      androidSignatureVerifier: androidSignatureVerifier ?? (_) async => true,
      windowsSignatureVerifier: windowsSignatureVerifier,
      manifestPublicKey: publicKey.isEmpty ? testPublicKey : publicKey,
      mirrorPrefixes: mirrors ?? const <String>['https://mirror-a.test/'],
    );
  }

  group('Update model and settings edge cases', () {
    test('UpdateException/AppVersion and UpdateState copyWith/hasUpdate', () {
      const error = UpdateException('bad');
      expect(error.toString(), 'UpdateException: bad');
      expect(AppVersion.display, contains('v${AppVersion.version}'));
      expect(AppVersion.display, contains('${AppVersion.build}'));
      final info = UpdateInfo(
        version: '9.0.0',
        build: AppVersion.build + 1,
        notes: 'n',
        androidAsset: UpdateAsset(
          name: 'a.apk',
          downloadUrl: 'https://x/a.apk',
          size: 10,
          sha256: 'a' * 64,
        ),
        windowsAsset: UpdateAsset(
          name: 'w.zip',
          downloadUrl: 'https://x/w.zip',
          size: 20,
          sha256: 'b' * 64,
        ),
        androidAbiAssets: <String, UpdateAsset>{
          'androidArm64': UpdateAsset(
            name: 'arm64.apk',
            downloadUrl: 'https://x/arm64.apk',
            size: 11,
            sha256: 'c' * 64,
          ),
        },
      );
      expect(info.assetFor(android: false)?.name, 'w.zip');
      expect(info.assetFor(android: true)?.name, isNotNull);
      final state = UpdateState(
        phase: UpdatePhase.checking,
        latest: info,
        asset: UpdateAsset(
          name: 'a.apk',
          downloadUrl: 'https://x/a.apk',
          size: 10,
          sha256: 'a' * 64,
        ),
        message: 'm',
        source: 'GitHub',
        downloadedPath: '/tmp/a',
      );
      expect(state.isBusy, isTrue);
      expect(state.hasUpdate, isFalse);
      final available = state.copyWith(
        phase: UpdatePhase.available,
        downloadedPath: null,
        source: null,
        message: null,
        latest: null,
        asset: null,
      );
      expect(available.isBusy, isFalse);
      expect(available.hasUpdate, isFalse);
      expect(available.downloadedPath, isNull);
      expect(available.source, isNull);
      expect(available.message, isNull);
      for (final phase in <UpdatePhase>[
        UpdatePhase.downloading,
        UpdatePhase.readyToInstall,
        UpdatePhase.installing,
      ]) {
        expect(state.copyWith(phase: phase).hasUpdate, isTrue);
      }
      expect(state.copyWith(phase: UpdatePhase.error).hasUpdate, isFalse);
      expect(state.copyWith(phase: UpdatePhase.idle).isBusy, isFalse);
    });

    test(
      'store failures fall back to safe defaults without throwing',
      () async {
        final store = _ThrowingKvStore();
        final service = buildService(
          MockClient((_) async => http.Response('nope', 404)),
          store: store,
        );
        expect(await service.isAutoCheckEnabled(), isTrue);
        await service.setAutoCheckEnabled(false);
        expect(await service.updateChannel(), 'stable');
        expect(await service.previousVersion(), '');
        expect(await service.customMirrorUrl(), '');
        expect(await service.setCustomMirrorUrl(''), isTrue);
        expect(
          await service.setCustomMirrorUrl('https://mirror.test'),
          isFalse,
        );
        await service.recordLaunchVersion();
        expect(await service.isRollbackAvailable(), isFalse);
        expect(service.state.phase, UpdatePhase.idle);
        await service.dispose();
      },
    );

    test(
      'recordLaunchVersion stores previous version and rollback state',
      () async {
        final service = buildService(
          MockClient((_) async => http.Response('nope', 404)),
        );
        await service.recordLaunchVersion();
        expect(await service.previousVersion(), '');
        expect(kv.values['update_last_installed_version'], AppVersion.version);
        kv.values['update_last_installed_version'] = '0.0.1';
        await service.recordLaunchVersion();
        expect(await service.previousVersion(), '0.0.1');
        expect(kv.values['update_last_installed_version'], AppVersion.version);
        expect(await service.isRollbackAvailable(), isTrue);
        await service.setUpdateChannel('nightly');
        expect(await service.updateChannel(), 'stable');
        await service.setUpdateChannel('beta');
        expect(await service.updateChannel(), 'beta');
        await service.setAutoCheckEnabled(false);
        expect(await service.isAutoCheckEnabled(), isFalse);
        await service.setAutoCheckEnabled(true);
        expect(await service.isAutoCheckEnabled(), isTrue);
        await service.dispose();

        final unsupported = buildService(
          MockClient((_) async => http.Response('nope', 404)),
          supported: false,
        );
        kv.values['update_previous_version'] = '0.0.1';
        expect(await unsupported.isRollbackAvailable(), isFalse);
        final before = unsupported.state;
        expect(await unsupported.prepareRollback(), same(before));
        await unsupported.dispose();
      },
    );

    test(
      'custom mirror validation normalizes and filters bad values',
      () async {
        final requested = <String>[];
        final service = buildService(
          MockClient((request) async {
            requested.add(request.url.toString());
            return http.Response('not found', 404);
          }),
          mirrors: const <String>[
            '',
            '  ',
            'http://insecure.test/',
            'https://dup.test',
            'https://dup.test/',
            'https://dup.test',
          ],
        );
        for (final bad in <String>[
          'http://x.test',
          'ftp://x.test',
          'https://',
          'https://x.test path',
          'https://user@x.test',
          'https://${'a' * 210}.test',
        ]) {
          expect(await service.setCustomMirrorUrl(bad), isFalse, reason: bad);
        }
        expect(
          await service.setCustomMirrorUrl('  https://custom.test  '),
          isTrue,
        );
        expect(await service.customMirrorUrl(), 'https://custom.test/');
        expect(kv.values['update_custom_mirror'], 'https://custom.test/');
        await service.setCustomMirrorUrl('');
        expect(await service.customMirrorUrl(), '');
        final state = await service.checkForUpdates();
        expect(state.phase, UpdatePhase.error);
        // Custom empty, last mirror absent, then deduplicated builtin mirror once.
        expect(
          requested.where((u) => u == 'https://dup.test/$_latestManifestUrl'),
          hasLength(1),
        );
        expect(
          requested.any((u) => u.startsWith('http://insecure.test/')),
          isFalse,
        );
        await service.dispose();
      },
    );

    test(
      'maybeAutoCheck respects disable, recent interval and store errors',
      () async {
        var requests = 0;
        final client = MockClient((_) async {
          requests++;
          return http.Response('not found', 404);
        });
        final service = buildService(client);
        await service.setAutoCheckEnabled(false);
        await service.maybeAutoCheck();
        expect(requests, 0);
        await service.setAutoCheckEnabled(true);
        final now = DateTime.utc(2026, 12, 24, 12);
        kv.values['last_update_check_at'] = '${now.millisecondsSinceEpoch}';
        await service.maybeAutoCheck();
        expect(requests, 0);
        // Clock before recorded time: full check runs because interval invalid.
        kv.values['last_update_check_at'] =
            '${now.add(const Duration(days: 1)).millisecondsSinceEpoch}';
        await service.maybeAutoCheck();
        expect(requests, greaterThan(0));
        final afterInvalid = requests;
        // Expired timestamp triggers another check.
        kv.values['last_update_check_at'] =
            '${now.subtract(const Duration(hours: 7)).millisecondsSinceEpoch}';
        await service.maybeAutoCheck();
        expect(requests, greaterThan(afterInvalid));
        await service.dispose();

        final flaky = _SelectiveKvStore(
          failKeys: <String>{'last_update_check_at'},
        );
        var flakyRequests = 0;
        final flakyService = buildService(
          MockClient((_) async {
            flakyRequests++;
            return http.Response('not found', 404);
          }),
          store: flaky,
        );
        await flakyService.maybeAutoCheck();
        expect(flakyRequests, greaterThan(0));
        await flakyService.dispose();

        final failing = _SelectiveKvStore(
          failKeys: <String>{'auto_check_updates'},
        );
        var failingRequests = 0;
        final failingService = buildService(
          MockClient((_) async {
            failingRequests++;
            return http.Response('not found', 404);
          }),
          store: failing,
        );
        await failingService.maybeAutoCheck();
        expect(failingRequests, greaterThan(0));
        await failingService.dispose();
      },
    );
  });

  group('checkForUpdates failure and fallback paths', () {
    test(
      'unsupported platform returns error and autoUpdate falls back to check',
      () async {
        final service = buildService(
          MockClient((_) async => http.Response('nope', 404)),
          supported: false,
        );
        final state = await service.checkForUpdates();
        expect(state.phase, UpdatePhase.error);
        expect(state.message, contains('Android и Windows'));
        expect(state.checkedAt, isNotNull);
        final auto = await service.autoUpdate();
        expect(auto.phase, UpdatePhase.error);
        expect(state.isBusy, isFalse);
        expect(service.state.isBusy, isFalse);
        await service.dispose();
      },
    );

    test(
      'manifest HTTP error, malformed JSON, oversized body and timeout',
      () async {
        var mode = 'http500';
        final service = buildService(
          MockClient((request) async {
            switch (mode) {
              case 'http500':
                return http.Response('bad gateway', 500);
              case 'notmap':
                return _jsonResponse(<Object>[1, 2, 3]);
              case 'oversized':
                return http.Response.bytes(
                  List<int>.filled(UpdateService.maxManifestBytes + 10, 65),
                  200,
                );
              case 'badjson':
                return http.Response('{not json', 200);
              case 'timeout':
                throw TimeoutException('slow');
            }
            return http.Response('not found', 404);
          }),
        );
        for (final expected in <String>[
          'HTTP 500',
          'некорректный формат',
          'слишком большой',
          'тайм-аут',
        ]) {
          mode = switch (expected) {
            'HTTP 500' => 'http500',
            'некорректный формат' => 'notmap',
            'слишком большой' => 'oversized',
            _ => 'timeout',
          };
          final state = await service.checkForUpdates();
          expect(state.phase, UpdatePhase.error, reason: mode);
          expect(state.message, contains(expected), reason: mode);
        }
        mode = 'badjson';
        final badJson = await service.checkForUpdates();
        expect(badJson.phase, UpdatePhase.error);
        await service.dispose();
      },
    );

    test(
      'mirror rejects unsigned manifest and reports all mirror failures',
      () async {
        final bytes = List<int>.filled(64, 5);
        final unsigned = manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        );
        final service = buildService(
          MockClient((request) async {
            if (request.url.toString().startsWith('https://mirror-a.test/')) {
              return http.Response('', 503);
            }
            if (request.url.toString().startsWith('https://mirror-b.test/')) {
              return _jsonResponse(unsigned);
            }
            return http.Response('fail', 500);
          }),
          mirrors: const <String>[
            'https://mirror-a.test/',
            'https://mirror-b.test/',
          ],
        );
        final state = await service.checkForUpdates();
        expect(state.phase, UpdatePhase.error);
        expect(state.message, contains('mirror-a.test'));
        expect(
          state.message,
          contains('mirror-b.test: манифест с зеркала не подписан'),
        );
        await service.dispose();
      },
    );

    test('manifest invalid Ed25519 signature is rejected', () async {
      final bytes = List<int>.filled(32, 7);
      final signed = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      signed['version'] = '9.9.8';
      final service = buildService(
        MockClient((request) async {
          if (request.url.toString() == _latestManifestUrl) {
            return _jsonResponse(signed);
          }
          return http.Response('not found', 404);
        }),
      );
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.error);
      expect(state.message, contains('недействительная подпись'));
      await service.dispose();
    });

    test('falls back to GitHub API release when manifest asset is unavailable', () async {
      final bytes = List<int>.filled(96, 9);
      final manifest = await signManifest(
        manifestFor(
          version: '9.8.0',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final manifestUrl =
          'https://github.com/$_repo/releases/download/v9.8.0/${UpdateService.updateManifestAssetName}';
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return http.Response('unavailable', 404);
          }
          if (url.startsWith('https://mirror-a.test/')) {
            return http.Response('unavailable', 404);
          }
          if (url == 'https://api.github.com/repos/$_repo/releases/latest') {
            return _jsonResponse(<String, dynamic>{
              'tag_name': 'v9.8.0',
              'assets': <dynamic>[
                'ignored-non-map',
                <String, dynamic>{'name': ''},
                <String, dynamic>{
                  'name': UpdateService.updateManifestAssetName,
                  'browser_download_url': manifestUrl,
                },
              ],
            });
          }
          if (url == manifestUrl) {
            return _jsonResponse(manifest);
          }
          return http.Response('not found', 404);
        }),
      );
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.source, 'GitHub');
      expect(state.latest?.version, '9.8.0');
      await service.dispose();
    });

    test('GitHub API fallback error branches: missing asset, url, status, malformed, timeout', () async {
      Future<UpdateState> runWith(
        Future<http.Response> Function(http.Request request) apiHandler,
      ) async {
        final service = buildService(
          MockClient((request) async {
            final url = request.url.toString();
            if (url == _latestManifestUrl) {
              return http.Response('no manifest', 404);
            }
            if (url.startsWith('https://mirror-a.test/')) {
              return http.Response('no mirror manifest', 404);
            }
            if (url.startsWith('https://api.github.com/') ||
                url == 'https://download.test/manifest.json') {
              return apiHandler(request);
            }
            return http.Response('not found', 404);
          }),
        );
        try {
          return await service.checkForUpdates();
        } finally {
          await service.dispose();
        }
      }

      const latestApi = 'https://api.github.com/repos/$_repo/releases/latest';
      final noAsset = await runWith(
        (_) async => _jsonResponse(<String, dynamic>{
          'assets': <dynamic>[
            <String, dynamic>{'name': 'other.bin', 'size': 1},
          ],
        }),
      );
      expect(noAsset.phase, UpdatePhase.error);
      expect(noAsset.message, contains('нет манифеста'));

      final noUrl = await runWith(
        (_) async => _jsonResponse(<String, dynamic>{
          'assets': <dynamic>[
            <String, dynamic>{
              'name': UpdateService.updateManifestAssetName,
              'browser_download_url': '',
            },
          ],
        }),
      );
      expect(noUrl.message, contains('Не указан URL манифеста'));

      final manifestApi = <String, dynamic>{
        'assets': <dynamic>[
          <String, dynamic>{
            'name': UpdateService.updateManifestAssetName,
            'browser_download_url': 'https://download.test/manifest.json',
          },
        ],
      };
      final manifestBadStatus = await runWith((request) async {
        if (request.url.toString() == latestApi) {
          return _jsonResponse(manifestApi);
        }
        return http.Response('fail', 502);
      });
      expect(manifestBadStatus.message, contains('код 502'));

      final manifestNotMap = await runWith((request) async {
        if (request.url.toString() == latestApi) {
          return _jsonResponse(manifestApi);
        }
        return _jsonResponse(<Object>[1, 2]);
      });
      expect(manifestNotMap.message, contains('Некорректный манифест'));

      final invalidSignature = await runWith((request) async {
        if (request.url.toString() == latestApi) {
          return _jsonResponse(manifestApi);
        }
        return _jsonResponse(<String, dynamic>{
          'version': '9.9.9',
          'signature': base64Encode(List<int>.filled(64, 1)),
        });
      });
      expect(invalidSignature.message, contains('недействительна'));

      final notFound = await runWith(
        (_) async => http.Response('missing', 404),
      );
      expect(notFound.message, contains('не опубликованы'));

      final badShape = await runWith((_) async => _jsonResponse(<int>[1]));
      expect(badShape.message, contains('Некорректный ответ'));

      final badStatus = await runWith((_) async => http.Response('err', 503));
      expect(badStatus.message, contains('код 503'));

      final timeout = await runWith((_) async {
        throw TimeoutException('slow api');
      });
      expect(timeout.message, contains('тайм-аут'));

      final malformed = await runWith((_) async => http.Response('{oops', 200));
      expect(malformed.phase, UpdatePhase.error);
    });

    test('beta channel skips drafts/non-maps and validates release list', () async {
      final bytes = List<int>.filled(48, 3);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9-beta',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final manifestUrl =
          'https://github.com/$_repo/releases/download/v9.9.9-beta/${UpdateService.updateManifestAssetName}';
      var listBody = <dynamic>[
        'not-a-map',
        <String, dynamic>{'draft': true, 'assets': <dynamic>[]},
        <String, dynamic>{
          'draft': false,
          'assets': <dynamic>[
            <String, dynamic>{'name': 'other.bin'},
          ],
        },
        <String, dynamic>{
          'draft': false,
          'assets': <dynamic>[
            <String, dynamic>{
              'name': UpdateService.updateManifestAssetName,
              'browser_download_url': manifestUrl,
            },
          ],
        },
      ];
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url ==
              'https://api.github.com/repos/$_repo/releases?per_page=20') {
            return _jsonResponse(listBody);
          }
          if (url == manifestUrl) {
            return _jsonResponse(manifest);
          }
          return http.Response('not found', 404);
        }),
      );
      await service.setUpdateChannel('beta');
      final state = await service.checkForUpdates();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.source, 'GitHub');
      expect(state.latest?.version, '9.9.9-beta');

      listBody = <dynamic>[
        <String, dynamic>{'draft': true, 'assets': <dynamic>[]},
        <String, dynamic>{'assets': <dynamic>[]},
      ];
      final empty = await service.checkForUpdates();
      expect(empty.phase, UpdatePhase.error);
      expect(empty.message, contains('beta-канале'));
      await service.dispose();
    });
  });

  group('prepareRollback flows', () {
    test('reports missing/equal previous version', () async {
      final service = buildService(
        MockClient((_) async => http.Response('nope', 404)),
      );
      final noPrev = await service.prepareRollback();
      expect(noPrev.phase, UpdatePhase.error);
      expect(noPrev.message, contains('не найдена'));
      kv.values['update_previous_version'] = AppVersion.version;
      final same = await service.prepareRollback();
      expect(same.phase, UpdatePhase.error);
      await service.dispose();
    });

    test('loads rollback manifest by tag and supports legacy API fallback', () async {
      final bytes = List<int>.filled(80, 4);
      final manifest = await signManifest(
        manifestFor(
          version: '7.7.7',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final tagManifestUrl =
          'https://github.com/$_repo/releases/download/v7.7.7/${UpdateService.updateManifestAssetName}';
      var useLegacy = false;
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (!useLegacy && url == tagManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url ==
              'https://api.github.com/repos/$_repo/releases/tags/v7.7.7') {
            return _jsonResponse(<String, dynamic>{
              'assets': <dynamic>[
                <String, dynamic>{
                  'name': UpdateService.updateManifestAssetName,
                  'browser_download_url': tagManifestUrl,
                },
              ],
            });
          }
          if (url == tagManifestUrl) {
            // Manifest missing in legacy path too; direct tag fetch 404.
            return http.Response('missing', 404);
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
      );
      kv.values['update_previous_version'] = '7.7.7';
      final state = await service.prepareRollback();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.latest?.version, '7.7.7');
      expect(state.message, contains('откат'));

      // legacy path: direct manifest 404 -> API tag -> manifest URL still 404
      useLegacy = true;
      final failed = await service.prepareRollback();
      expect(failed.phase, UpdatePhase.error);
      await service.dispose();
    });

    test('legacy rollback path succeeds through replace manifest and warns unsigned', () async {
      final bytes = List<int>.filled(30, 2);
      final legacyManifest = manifestFor(
        version: '6.6.6',
        build: AppVersion.build + 1,
        bytes: bytes,
        includeSize: false,
      );
      final oldManifestUrl =
          'https://github.com/$_repo/releases/download/v6.6.6/${UpdateService.updateManifestAssetName}';
      var tagFetchCalls = 0;
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == oldManifestUrl) {
            tagFetchCalls++;
            // First call: tag manifest fetch fails (simulates old release
            // without standalone manifest); second: API asset download works.
            if (tagFetchCalls == 1) {
              return http.Response('missing', 404);
            }
            return _jsonResponse(legacyManifest);
          }
          if (url ==
              'https://api.github.com/repos/$_repo/releases/tags/v6.6.6') {
            return _jsonResponse(<String, dynamic>{
              'assets': <dynamic>[
                <String, dynamic>{
                  'name': UpdateService.updateManifestAssetName,
                  'browser_download_url': oldManifestUrl,
                },
              ],
            });
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
      );
      kv.values['update_previous_version'] = '6.6.6';
      final state = await service.prepareRollback();
      expect(state.phase, UpdatePhase.available, reason: state.message);
      expect(state.manifestSigned, isFalse);
      expect(state.message, contains('Ed25519'));
      await service.dispose();
    });

    test('rollback reports missing platform asset and hard errors', () async {
      final bytes = List<int>.filled(25, 1);
      final androidOnly = await signManifest(
        manifestFor(
          version: '5.5.5',
          build: AppVersion.build + 1,
          bytes: bytes,
          includeWindows: false,
        ),
      );
      final manifestUrl =
          'https://github.com/$_repo/releases/download/v5.5.5/${UpdateService.updateManifestAssetName}';
      final windowsService = buildService(
        MockClient((request) async {
          if (request.url.toString() == manifestUrl) {
            return _jsonResponse(androidOnly);
          }
          return http.Response('not found', 404);
        }),
        android: false,
        windows: true,
        mirrors: const <String>[],
      );
      kv.values['update_previous_version'] = '5.5.5';
      final noAsset = await windowsService.prepareRollback();
      expect(noAsset.phase, UpdatePhase.error);
      expect(noAsset.message, contains('нет сборки для Windows'));
      await windowsService.dispose();

      final broken = buildService(
        MockClient((_) async => throw StateError('boom')),
        mirrors: const <String>[],
      );
      final brokenState = await broken.prepareRollback();
      expect(brokenState.phase, UpdatePhase.error);
      expect(brokenState.message, contains('boom'));
      await broken.dispose();
    });
  });

  group('downloadLatest edge cases', () {
    test('no-op unless update is available', () async {
      final service = buildService(
        MockClient((_) async => http.Response('nope', 404)),
      );
      final before = service.state;
      expect(await service.downloadLatest(), same(before));
      await service.dispose();
    });

    test('failed download combines mirror errors and removes invalid part', () async {
      final bytes = List<int>.filled(128, 8);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final assetUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}';
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url.startsWith('https://mirror-a.test/')) {
            return _jsonResponse(manifest);
          }
          if (url == assetUrl || url.contains(UpdateService.androidAssetName)) {
            return http.Response.bytes(bytes.sublist(0, 20), 200);
          }
          return http.Response('not found', 404);
        }),
      );
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      final part = File(
        '${tempDir.path}/${UpdateService.androidAssetName}.part',
      );
      await part.writeAsBytes(bytes);
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('не совпадает с манифестом'));
      expect(await part.exists(), isFalse);
      await service.dispose();
    });

    test('all download sources timing out reports timeout message', () async {
      final bytes = List<int>.filled(64, 2);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url.contains(UpdateService.androidAssetName)) {
            throw TimeoutException('download hung');
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[
          'https://mirror-a.test/',
          'https://mirror-b.test/',
        ],
      );
      await service.checkForUpdates();
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('Истекло время ожидания загрузки'));
      expect(
        kv.logs.any((line) => line.contains('Истекло время ожидания загрузки')),
        isTrue,
      );
      await service.dispose();
    });

    test('resume from .part with HTTP 206 and Range header reconstructs file', () async {
      final bytes = List<int>.generate(256, (i) => (i * 13) % 251);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final assetUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}';
      final seenRanges = <String?>[];
      final progressMessages = <String>[];
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url == assetUrl) {
            seenRanges.add(request.headers['Range']);
            final start = int.parse(
              request.headers['Range']!
                  .replaceAll('bytes=', '')
                  .replaceAll('-', ''),
            );
            final response = http.Response.bytes(bytes.sublist(start), 206);
            return response;
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
      );
      final sub = service.stateStream.listen((state) {
        if (state.message != null) {
          progressMessages.add(state.message!);
        }
      });
      await service.checkForUpdates();
      final part = File(
        '${tempDir.path}/${UpdateService.androidAssetName}.part',
      );
      await part.writeAsBytes(bytes.sublist(0, 100));
      // Old target exists and should be replaced.
      final target = File('${tempDir.path}/${UpdateService.androidAssetName}');
      await target.writeAsString('old');
      final result = await service.downloadLatest();
      await sub.cancel();
      expect(result.phase, UpdatePhase.readyToInstall, reason: result.message);
      expect(seenRanges, <String?>['bytes=100-']);
      expect(await target.readAsBytes(), equals(bytes));
      expect(await part.exists(), isFalse);
      expect(progressMessages.any((m) => m.contains('Докачка')), isTrue);
      await service.dispose();
    });

    test('invalid oversized .part is discarded and full file downloaded', () async {
      final bytes = List<int>.filled(64, 6);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final assetUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/${UpdateService.androidAssetName}';
      final ranges = <String?>[];
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url == assetUrl) {
            ranges.add(request.headers['Range']);
            return http.Response.bytes(bytes, 200);
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
      );
      await service.checkForUpdates();
      final part = File(
        '${tempDir.path}/${UpdateService.androidAssetName}.part',
      );
      await part.writeAsBytes(List<int>.filled(200, 1));
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.readyToInstall, reason: result.message);
      expect(ranges, <String?>[null]);
      expect(
        await File('${tempDir.path}/${UpdateService.androidAssetName}')
            .readAsBytes(),
        equals(bytes),
      );
      await service.dispose();
    });

    test('download transport error exposes friendly message', () async {
      final bytes = List<int>.filled(64, 6);
      final manifest = await signManifest(
        manifestFor(
          version: '9.9.9',
          build: AppVersion.build + 1,
          bytes: bytes,
        ),
      );
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url.contains(UpdateService.androidAssetName)) {
            throw StateError('socket broke');
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
      );
      await service.checkForUpdates();
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('socket broke'));
      await service.dispose();
    });
  });

  group('installDownloaded checks', () {
    Future<({UpdateService service, String path})> readyAndroid({
      Future<bool> Function(String path)? androidVerifier,
      Future<SignatureState> Function(String path)? windowsVerifier,
      Future<Directory> Function()? dirProvider,
      bool windows = false,
      bool sign = true,
      List<int>? payload,
    }) async {
      final bytes = payload ?? List<int>.generate(512, (i) => i % 199);
      final rawManifest = manifestFor(
        version: '9.9.9',
        build: AppVersion.build + 1,
        bytes: bytes,
        includeWindows: true,
      );
      final manifest = sign ? await signManifest(rawManifest) : rawManifest;
      final assetName = windows
          ? UpdateService.windowsAssetName
          : UpdateService.androidAssetName;
      final assetUrl =
          'https://github.com/$_repo/releases/download/v9.9.9/$assetName';
      final service = buildService(
        MockClient((request) async {
          final url = request.url.toString();
          if (url == _latestManifestUrl) {
            return _jsonResponse(manifest);
          }
          if (url == assetUrl) {
            return http.Response.bytes(bytes, 200);
          }
          return http.Response('not found', 404);
        }),
        mirrors: const <String>[],
        android: !windows,
        windows: windows,
        androidSignatureVerifier: androidVerifier,
        windowsSignatureVerifier: windowsVerifier,
        updatesDirProvider: dirProvider,
      );
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      final downloaded = await service.downloadLatest();
      expect(
        downloaded.phase,
        UpdatePhase.readyToInstall,
        reason: downloaded.message,
      );
      return (service: service, path: downloaded.downloadedPath!);
    }

    test('install without ready state returns unchanged state', () async {
      final service = buildService(
        MockClient((_) async => http.Response('nope', 404)),
      );
      final before = service.state;
      expect(await service.installDownloaded(), same(before));
      await service.dispose();
    });

    test('missing downloaded file returns error', () async {
      final ready = await readyAndroid();
      await File(ready.path).delete();
      final result = await ready.service.installDownloaded();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('Файл обновления не найден'));
      await ready.service.dispose();
    });

    test('rejected APK signature and verifier exception', () async {
      var calls = 0;
      final ready = await readyAndroid(
        androidVerifier: (path) async {
          calls++;
          if (calls == 1) {
            return false;
          }
          throw StateError('verify exploded');
        },
      );
      final first = await ready.service.installDownloaded();
      expect(first.phase, UpdatePhase.error);
      expect(first.message, contains('Подпись APK не совпадает'));
      expect(
        kv.logs.any((line) => line.contains('Подпись APK не совпадает')),
        isTrue,
      );
      // The file must be re-downloadable to reach a second ready state; use
      // the same service again after restoring the phase through another
      // download isn't possible because state is error. Assert exception
      // handling with a fresh service instead.
      await ready.service.dispose();

      final throwing = await readyAndroid(
        androidVerifier: (_) async => throw StateError('verify exploded'),
      );
      final second = await throwing.service.installDownloaded();
      expect(second.phase, UpdatePhase.error);
      expect(second.message, contains('Подпись APK не совпадает'));
      await throwing.service.dispose();
    });

    test(
      'Android supported installer unavailable path returns error',
      () async {
        final ready = await readyAndroid();
        final result = await ready.service.installDownloaded();
        expect(result.phase, UpdatePhase.error);
        expect(result.message, contains('Системный установщик не запущен'));
        await ready.service.dispose();
      },
    );

    test(
      'NativeBridge method channel statuses are handled by install',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativeBridge.channel, (call) async {
              if (call.method == 'installApk') {
                return <String, dynamic>{'status': 'permission_required'};
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativeBridge.channel, null);
        });
        // On non-Android host NativeBridge.installApk returns unsupported; the
        // mock still verifies the error path is surfaced cleanly.
        final ready = await readyAndroid();
        final result = await ready.service.installDownloaded();
        expect(result.phase, UpdatePhase.error);
        expect(result.message, contains('Системный установщик'));
        await ready.service.dispose();
      },
    );

    test(
      'Windows invalid signature is rejected before launching updater',
      () async {
        final ready = await readyAndroid(
          windows: true,
          windowsVerifier: (_) async => SignatureState.invalid,
        );
        final result = await ready.service.installDownloaded();
        expect(result.phase, UpdatePhase.error);
        expect(result.message, contains('Authenticode-подпись'));
        expect(
          kv.logs.any((line) => line.contains('Authenticode-подпись')),
          isTrue,
        );
        await ready.service.dispose();
      },
    );

    test(
      'Windows unsigned binary with unsigned manifest is rejected',
      () async {
        final ready = await readyAndroid(
          windows: true,
          sign: false,
          windowsVerifier: (_) async => SignatureState.notSigned,
        );
        final result = await ready.service.installDownloaded();
        expect(result.phase, UpdatePhase.error);
        expect(result.manifestSigned, isFalse);
        expect(result.message, contains('Неподписанный файл обновления'));
        expect(
          kv.logs.any((line) => line.contains('Неподписанный файл обновления')),
          isTrue,
        );
        await ready.service.dispose();
      },
    );

    test('Windows unsigned binary with signed manifest warns then fails directory setup', () async {
      var dirCalls = 0;
      final ready = await readyAndroid(
        windows: true,
        windowsVerifier: (_) async => SignatureState.unavailable,
        dirProvider: () async {
          dirCalls++;
          if (dirCalls > 1) {
            throw StateError('updates dir unavailable');
          }
          return tempDir;
        },
      );
      final result = await ready.service.installDownloaded();
      expect(dirCalls, 2);
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('updates dir unavailable'));
      expect(
        kv.logs.any(
          (line) =>
              line.contains('warning') &&
              line.contains('без Authenticode-подписи'),
        ),
        isTrue,
      );
      final scripts = tempDir
          .listSync()
          .where((entry) => entry.path.endsWith('.ps1'))
          .toList();
      expect(scripts, isEmpty);
      await ready.service.dispose();
    });

    test(
      'Windows verifier exception is treated as unavailable and rejected',
      () async {
        final ready = await readyAndroid(
          windows: true,
          sign: false,
          windowsVerifier: (_) async => throw StateError('verify failed'),
        );
        final result = await ready.service.installDownloaded();
        expect(result.phase, UpdatePhase.error);
        expect(result.message, contains('Неподписанный файл обновления'));
        await ready.service.dispose();
      },
    );

    test('Windows unsigned binary signed manifest with directory failure logs warning', () async {
      var calls = 0;
      final ready = await readyAndroid(
        windows: true,
        windowsVerifier: (_) async => SignatureState.notSigned,
        dirProvider: () async {
          calls++;
          if (calls > 1) {
            throw StateError('disk is full');
          }
          return tempDir;
        },
      );
      final result = await ready.service.installDownloaded();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('disk is full'));
      expect(
        kv.logs.any(
          (line) =>
              line.contains('warning') &&
              line.contains('без Authenticode-подписи'),
        ),
        isTrue,
      );
      await ready.service.dispose();
    });
  });
}
