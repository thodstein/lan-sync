import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';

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
      bool tamperApk = false,
      void Function()? onRequest,
    }) {
      final apkSha = crypto.sha256.convert(apkBytes).toString();
      final winBytes = windowsBytes ?? const <int>[1, 2, 3, 4];
      final winSha = crypto.sha256.convert(winBytes).toString();
      const repo =
          'https://api.github.com/repos/thodstein/lan-sync/releases/latest';
      final manifestUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.updateManifestAssetName}';
      final apkUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.androidAssetName}';
      final winUrl =
          'https://github.com/thodstein/lan-sync/releases/download/v$version/${UpdateService.windowsAssetName}';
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
      http.Response jsonResponse(Map<String, dynamic> body) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }

      return MockClient((request) async {
        onRequest?.call();
        final url = request.url.toString();
        if (url == repo) {
          return jsonResponse(<String, dynamic>{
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
          });
        }
        if (url == manifestUrl) {
          return jsonResponse(manifest);
        }
        if (url == apkUrl) {
          final payload = List<int>.from(apkBytes);
          if (tamperApk) {
            payload[0] = payload[0] ^ 0xFF;
          }
          return http.Response.bytes(payload, 200);
        }
        if (url == winUrl) {
          return http.Response.bytes(winBytes, 200);
        }
        return http.Response('not found', 404);
      });
    }

    UpdateService buildService(
      MockClient client, {
      required bool android,
      Future<bool> Function(String path)? androidSignatureVerifier,
      Future<SignatureState> Function(String path)? windowsSignatureVerifier,
    }) {
      return UpdateService(
        kvStore: kv,
        crypto: cryptoService,
        httpClient: client,
        updatesDirProvider: () async => tempDir,
        isAndroidOverride: android,
        isWindowsOverride: !android,
        clock: () => DateTime.utc(2026, 12, 21, 5),
        exitCallback: (_) {},
        androidSignatureVerifier: androidSignatureVerifier,
        windowsSignatureVerifier: windowsSignatureVerifier,
      );
    }

    test(
      'находит обновление, скачивает APK, проверяет SHA-256 и сохраняет файл',
      () async {
        final apkBytes = List<int>.generate(4096, (i) => i % 251);
        final client = buildClient(
          latestBuild: AppVersion.build + 1,
          version: '9.9.9',
          apkBytes: apkBytes,
        );
        final service = buildService(client, android: true);
        final checked = await service.checkForUpdates();
        expect(checked.phase, UpdatePhase.available, reason: checked.message);
        expect(checked.latest?.version, '9.9.9');
        expect(checked.latest?.build, AppVersion.build + 1);
        expect(checked.asset?.name, UpdateService.androidAssetName);
        expect(checked.asset?.size, apkBytes.length);

        final events = <UpdatePhase>[];
        final sub = service.stateStream.listen(
          (state) => events.add(state.phase),
        );
        final downloaded = await service.downloadLatest();
        await sub.cancel();
        expect(
          downloaded.phase,
          UpdatePhase.readyToInstall,
          reason: downloaded.message,
        );
        expect(downloaded.downloadedPath, isNotNull);
        final file = File(downloaded.downloadedPath!);
        expect(await file.exists(), isTrue);
        expect(await file.readAsBytes(), equals(apkBytes));
        expect(events, contains(UpdatePhase.downloading));
        expect(kv.values['last_update_check_at'], isNotNull);
        await service.dispose();
      },
    );

    test('для Windows выбирает zip-ассет и сообщает об отсутствии более новой версии', () async {
      final client = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: List<int>.filled(128, 7),
      );
      final winService = buildService(client, android: false);
      final winState = await winService.checkForUpdates();
      expect(winState.phase, UpdatePhase.available, reason: winState.message);
      expect(winState.asset?.name, UpdateService.windowsAssetName);
      await winService.dispose();

      final same = buildClient(
        latestBuild: AppVersion.build,
        version: AppVersion.version,
        apkBytes: List<int>.filled(128, 7),
      );
      final upToDateService = buildService(same, android: true);
      final upToDate = await upToDateService.checkForUpdates();
      expect(upToDate.phase, UpdatePhase.upToDate, reason: upToDate.message);
      expect(upToDate.hasUpdate, isFalse);
      await upToDateService.dispose();
    });

    test('отклоняет загрузку с неверной контрольной суммой SHA-256', () async {
      final apkBytes = List<int>.filled(2048, 42);
      final tamperedClient = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: apkBytes,
        tamperApk: true,
      );
      final service = buildService(tamperedClient, android: true);
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      final result = await service.downloadLatest();
      expect(result.phase, UpdatePhase.error, reason: result.message);
      expect(result.message, contains('SHA-256'));
      expect(kv.logs.any((line) => line.contains('не совпадает')), isTrue);
      final leftover = File(
        '${tempDir.path}/${UpdateService.androidAssetName}',
      );
      expect(await leftover.exists(), isFalse);
      await service.dispose();
    });

    test(
      'отклоняет APK с чужой подписью до запуска установщика (v3.0)',
      () async {
        final apkBytes = List<int>.filled(1024, 9);
        final client = buildClient(
          latestBuild: AppVersion.build + 1,
          version: '9.9.9',
          apkBytes: apkBytes,
        );
        String? verifiedPath;
        final service = buildService(
          client,
          android: true,
          androidSignatureVerifier: (path) async {
            verifiedPath = path;
            return false;
          },
        );
        final checked = await service.checkForUpdates();
        expect(checked.phase, UpdatePhase.available, reason: checked.message);
        final downloaded = await service.downloadLatest();
        expect(
          downloaded.phase,
          UpdatePhase.readyToInstall,
          reason: downloaded.message,
        );
        final installed = await service.installDownloaded();
        expect(installed.phase, UpdatePhase.error);
        expect(installed.message, contains('Подпись APK'));
        expect(verifiedPath, downloaded.downloadedPath);
        expect(kv.logs.any((line) => line.contains('Подпись APK')), isTrue);
        await service.dispose();
      },
    );

    test('отклоняет Windows-обновление с недействительной подписью', () async {
      final client = buildClient(
        latestBuild: AppVersion.build + 1,
        version: '9.9.9',
        apkBytes: List<int>.filled(512, 3),
        windowsBytes: List<int>.filled(256, 5),
      );
      final service = buildService(
        client,
        android: false,
        windowsSignatureVerifier: (_) async => SignatureState.invalid,
      );
      final checked = await service.checkForUpdates();
      expect(checked.phase, UpdatePhase.available, reason: checked.message);
      final downloaded = await service.downloadLatest();
      expect(
        downloaded.phase,
        UpdatePhase.readyToInstall,
        reason: downloaded.message,
      );
      final installed = await service.installDownloaded();
      expect(installed.phase, UpdatePhase.error);
      expect(installed.message, contains('Authenticode'));
      expect(kv.logs.any((line) => line.contains('Authenticode')), isTrue);
      await service.dispose();
    });

    test(
      'maybeAutoCheck соблюдает интервал 6 часов и настройку автопроверки',
      () async {
        var now = DateTime.utc(2026, 12, 21, 5);
        var requests = 0;
        final client = buildClient(
          latestBuild: AppVersion.build,
          version: AppVersion.version,
          apkBytes: List<int>.filled(64, 1),
          onRequest: () => requests++,
        );
        final service = UpdateService(
          kvStore: kv,
          crypto: cryptoService,
          httpClient: client,
          updatesDirProvider: () async => tempDir,
          isAndroidOverride: true,
          isWindowsOverride: false,
          clock: () => now,
          exitCallback: (_) {},
        );
        await service.maybeAutoCheck();
        final firstRunRequests = requests;
        expect(firstRunRequests, greaterThan(0));
        expect(
          kv.values['last_update_check_at'],
          '${now.millisecondsSinceEpoch}',
        );

        await service.maybeAutoCheck();
        expect(requests, firstRunRequests);

        now = now.add(const Duration(hours: 7));
        await service.maybeAutoCheck();
        expect(requests, greaterThan(firstRunRequests));

        await service.setAutoCheckEnabled(false);
        expect(await service.isAutoCheckEnabled(), isFalse);
        await service.dispose();
      },
    );
  });
}
