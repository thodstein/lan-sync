import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/updates/update_service.dart';

void main() {
  group('UpdateService', () {
    late Directory tempDir;
    late InMemoryUpdateKvStore kv;
    late CryptoService cryptoService;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_update_test_');
      kv = InMemoryUpdateKvStore();
      cryptoService = CryptoService(secretStore: InMemorySecretStore());
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    MockClient buildClient({
      required int latestBuild,
      required String version,
      required List<int> apkBytes,
      List<int>? windowsBytes,
    }) {
      final apkSha = crypto.sha256.convert(apkBytes).toString();
      final winBytes = windowsBytes ?? const <int>[1, 2, 3, 4];
      final winSha = crypto.sha256.convert(winBytes).toString();
      const repo = 'https://api.github.com/repos/thodstein/lan-sync/releases/latest';
      final manifestUrl = 'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.updateManifestAssetName}';
      final apkUrl = 'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.androidAssetName}';
      final winUrl = 'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.windowsAssetName}';
      final manifest = <String, dynamic>{
        'version': version,
        'build': latestBuild,
        'notes': 'Автообновление без переустановки',
        'releasedAt': '2026-12-21T00:00:00Z',
        'assets': <String, dynamic>{
          'android': <String, String>{
            'name': UpdateService.androidAssetName,
            'sha256': apkSha,
          },
          'windows': <String, String>{
            'name': UpdateService.windowsAssetName,
            'sha256': winSha,
          },
        },
      };
      return MockClient((request) async {
        final url = request.url.toString();
        if (url == repo) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'tag_name': 'v$version',
              'name': 'LAN Sync v$version',
              'assets': <Map<String, dynamic>>[
                <String, dynamic>{
                  'name': UpdateService.updateManifestAssetName,
                  'browser_download_url': manifestUrl,
                  'size': 512,
                },
                <String, dynamic>{
                  'name': UpdateService.androidAssetName,
                  'browser_download_url': apkUrl,
                  'size': apkBytes.length,
                },
                <String, dynamic>{
                  'name': UpdateService.windowsAssetName,
                  'browser_download_url': winUrl,
                  'size': winBytes.length,
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        if (url == manifestUrl) {
          return http.Response(jsonEncode(manifest), 200);
        }
        if (url == apkUrl) {
          return http.Response.bytes(apkBytes, 200);
        }
        if (url == winUrl) {
          return http.Response.bytes(winBytes, 200);
        }
        return http.Response('not found', 404);
      });
    }

    UpdateService buildService(MockClient client, {required bool android}) {
      return UpdateService(
        kvStore: kv,
        crypto: cryptoService,
        httpClient: client,
        updatesDirProvider: () async => tempDir,
        isAndroidOverride: android,
        isWindowsOverride: !android,
        clock: () => DateTime.utc(2026, 12, 21, 5),
        exitCallback: (_) {},
      );
    }

    test('находит обновление, скачивает APK, проверяет SHA-256 и сохраняет файл', () async {
      final apkBytes = List<int>.generate(4096, (i) => i % 251);
      final client = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: apkBytes,
      );
      final service = buildService(client, android: true);
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available);
      expect(checked.latest?.version, '9.9.9');
      expect(checked.latest?.build, AppVersion.build + 1);
      expect(checked.asset?.name, UpdateService.androidAssetName);
      expect(checked.asset?.size, apkBytes.length);

      final events = <UpdatePhase>[];
      final sub = service.stateStream.listen((state) => events.add(state.phase));
      final downloaded = await service.downloadLatest();
      await sub.cancel();
      expect(downloaded.phase, UpdatePhase.readyToInstall);
      expect(downloaded.downloadedPath, isNotNull);
      final file = File(downloaded.downloadedPath!);
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), equals(apkBytes));
      expect(events, contains(UpdatePhase.downloading));
      expect(kv.values['last_update_check_at'], isNotNull);
      await service.dispose();
    });

    test('для Windows выбирает zip-ассет и сообщает об отсутствии более новой версии', () async {
      final androids = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: List<int>.filled(128, 7),
      );
      final winService = buildService(androids, android: false);
      final winState = await winService.checkForUpdates();
      expect(winState.phase, UpdatePhase.available);
      expect(winState.asset?.name, UpdateService.windowsAssetName);
      await winService.dispose();

      final same = buildClient(
        latestBuild: AppVersion.build,
        version: AppVersion.version,
        apkBytes: List<int>.filled(128, 7),
      );
      final upToDateService = buildService(same, android: true);
      final upToDate = await upToDateService.checkForUpdates();
      expect(upToDate.phase, UpdatePhase.upToDate);
      expect(upToDate.hasUpdate, isFalse);
      await upToDateService.dispose();
    });

    test('отклоняет загрузку с неверной контрольной суммой SHA-256', () async {
      final apkBytes = List<int>.filled(2048, 42);
      final goodClient = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: apkBytes,
      );
      final tamperedClient = MockClient((request) async {
        final response = await goodClient.send(request);
        final bytes = await response.stream.toBytes();
        if (request.url.path.endsWith('.apk')) {
          bytes[0] = bytes[0] ^ 0xFF;
        }
        return http.Response.bytes(bytes, response.statusCode, headers: response.headers);
      });
      final service = buildService(tamperedClient, android: true);
      await service.checkForUpdates();
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error);
      expect(result.message, contains('SHA-256'));
      expect(kv.logs.any((line) => line.contains('не совпадает')), isTrue);
      final leftover = File('${tempDir.path}/${UpdateService.androidAssetName}');
      expect(await leftover.exists(), isFalse);
      await service.dispose();
    });

    test('maybeAutoCheck соблюдает интервал 6 часов и настройку автопроверки', () async {
      var now = DateTime.utc(2026, 12, 21, 5);
      final apkBytes = List<int>.filled(64, 1);
      int requests = 0;
      final base = buildClient(
        latestBuild: AppVersion.build,
        version: AppVersion.version,
        apkBytes: apkBytes,
      );
      final counting = MockClient((request) async {
        requests++;
        return base.send(request).then((response) async {
          return http.Response.bytes(await response.stream.toBytes(), response.statusCode, headers: response.headers);
        });
      });
      final service = UpdateService(
        kvStore: kv,
        crypto: cryptoService,
        httpClient: counting,
        updatesDirProvider: () async => tempDir,
        isAndroidOverride: true,
        isWindowsOverride: false,
        clock: () => now,
        exitCallback: (_) {},
      );
      await service.maybeAutoCheck();
      final firstRunRequests = requests;
      expect(firstRunRequests, greaterThan(0));
      expect(kv.values['last_update_check_at'], '${now.millisecondsSinceEpoch}');

      await service.maybeAutoCheck();
      expect(requests, firstRunRequests);

      now = now.add(const Duration(hours: 7));
      await service.maybeAutoCheck();
      expect(requests, greaterThan(firstRunRequests));

      await service.setAutoCheckEnabled(false);
      expect(await service.isAutoCheckEnabled(), isFalse);
      await service.dispose();
    });
  });
}
