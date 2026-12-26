import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/updates/update_manifest.dart';
import 'package:lan_sync/core/updates/update_service.dart';

import '../tool/verify_release.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('список зеркал verify_release совпадает с UpdateService', () {
    expect(
      defaultMirrorPrefixes,
      containsAllInOrder(UpdateService.defaultMirrorPrefixes),
    );
    expect(
      defaultMirrorPrefixes.toSet(),
      UpdateService.defaultMirrorPrefixes.toSet(),
    );
  });

  test('normalizeReleaseTag добавляет префикс v', () {
    expect(normalizeReleaseTag('3.7.0'), 'v3.7.0');
    expect(normalizeReleaseTag('v3.7.0'), 'v3.7.0');
    expect(
      () => normalizeReleaseTag(' '),
      throwsA(isA<ReleaseVerificationException>()),
    );
  });

  test(
    'validateReleaseAssets принимает ровно 8 ожидаемых ассетов и ловит ошибки',
    () {
      final assets = expectedReleaseAssetNames
          .map(
            (name) => ReleaseAsset(
              name: name,
              size: name == updateManifestAssetName ? 100 : 200,
              downloadUrl: 'https://example.test/$name',
            ),
          )
          .toList();
      final byName = validateReleaseAssets(assets);
      expect(byName, hasLength(8));
      expect(
        () => validateReleaseAssets(assets.sublist(1)),
        throwsA(isA<ReleaseVerificationException>()),
      );
      expect(
        () => validateReleaseAssets(<ReleaseAsset>[
          ...assets,
          const ReleaseAsset(
            name: 'extra.bin',
            size: 1,
            downloadUrl: 'https://example.test/extra.bin',
          ),
        ]),
        throwsA(isA<ReleaseVerificationException>()),
      );
      expect(
        () => validateReleaseAssets(<ReleaseAsset>[
          ...assets.where((asset) => asset.name != 'lan-sync-update.json'),
          const ReleaseAsset(
            name: updateManifestAssetName,
            size: 0,
            downloadUrl: 'https://example.test/lan-sync-update.json',
          ),
        ]),
        throwsA(isA<ReleaseVerificationException>()),
      );
    },
  );

  test('полная проверка релиза через loopback API, --dist и зеркало', () async {
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final port = server.port;
      final base = 'http://127.0.0.1:$port';
      final files = <String, Uint8List>{};
      for (var i = 0; i < manifestAssetNames.length; i++) {
        final bytes = Uint8List.fromList(
          List<int>.generate(2048, (index) => (index + i * 7) % 256),
        );
        files[manifestAssetNames.values.elementAt(i)] = bytes;
      }
      final assets = <String, Map<String, dynamic>>{};
      for (final entry in manifestAssetNames.entries) {
        final bytes = files[entry.value]!;
        assets[entry.key] = <String, dynamic>{
          'name': entry.value,
          'sha256': crypto.sha256.convert(bytes).toString(),
          'size': bytes.length,
        };
      }
      final keyPair = await Ed25519().newKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final manifest = <String, dynamic>{
        'version': '9.9.9',
        'build': 99,
        'releasedAt': '2026-12-26T00:00:00Z',
        'notes': 'Test release',
        'assets': assets,
        'keyId': 'test-key',
      };
      final signature = await Ed25519().sign(
        utf8.encode(canonicalUpdateManifestPayload(manifest)),
        keyPair: keyPair,
      );
      manifest['signature'] = base64Encode(signature.bytes);
      final manifestBytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
      );
      files[updateManifestAssetName] = manifestBytes;
      final allNames = expectedReleaseAssetNames;
      final releaseJson = <String, dynamic>{
        'tag_name': 'v9.9.9',
        'draft': false,
        'prerelease': false,
        'assets': [
          for (final name in allNames)
            <String, dynamic>{
              'name': name,
              'size': files[name]!.length,
              'browser_download_url': '$base/download/$name',
              'digest':
                  'sha256:${crypto.sha256.convert(files[name]!).toString()}',
            },
        ],
      };

      server.listen((request) async {
        final rawPath = request.uri.toString();
        final path = request.uri.path;
        if (path == '/repos/test/repo/releases/tags/v9.9.9') {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(releaseJson));
          await request.response.close();
          return;
        }
        String? name;
        if (path.startsWith('/download/')) {
          name = path.substring('/download/'.length);
        } else if (rawPath.contains('/mirror/') &&
            path.contains('/download/')) {
          name = path.substring(
            path.lastIndexOf('/download/') + '/download/'.length,
          );
        }
        final bytes = name == null ? null : files[name];
        if (bytes == null) {
          request.response.statusCode = 404;
          await request.response.close();
          return;
        }
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range != null &&
            bytes.length > 1024 &&
            name != updateManifestAssetName) {
          request.response.statusCode = 206;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-1023/${bytes.length}',
          );
          request.response.add(bytes.sublist(0, 1024));
        } else {
          request.response.statusCode = 200;
          request.response.add(bytes);
        }
        await request.response.close();
      });

      final dist = await Directory.systemTemp.createTemp(
        'lansync_verify_dist_',
      );
      addTearDown(() async {
        if (await dist.exists()) {
          await dist.delete(recursive: true);
        }
      });
      for (final entry in files.entries) {
        await File('${dist.path}${Platform.pathSeparator}${entry.key}')
            .writeAsBytes(entry.value);
      }

      final verifier = ReleaseVerifier(
        tag: '9.9.9',
        repository: 'test/repo',
        distDir: dist,
        publicKeyBase64: base64Encode(publicKey.bytes),
        githubApiBase: Uri.parse(base),
        mirrorPrefixes: <String>['$base/mirror/'],
      );
      final result = await verifier.verify();
      expect(result.tag, 'v9.9.9');
      expect(result.version, '9.9.9');
      expect(result.build, 99);
      expect(result.assetCount, 8);
      expect(result.verifiedFileHashes, hasLength(7));
      expect(
        result.mirror.manifestSha256,
        crypto.sha256.convert(manifestBytes).toString(),
      );
      expect(result.mirror.rangeBytes, 1024);
      expect(result.mirror.rangeAssetName, 'lan-sync-android-universal.apk');

      // Повреждённый локальный файл в --dist отклоняется.
      await File(
        '${dist.path}${Platform.pathSeparator}lan-sync-windows-x64.zip',
      ).writeAsBytes(<int>[1, 2, 3]);
      final bad = ReleaseVerifier(
        tag: 'v9.9.9',
        repository: 'test/repo',
        distDir: dist,
        publicKeyBase64: base64Encode(publicKey.bytes),
        githubApiBase: Uri.parse(base),
        skipMirror: true,
      );
      await expectLater(
        bad.verify(),
        throwsA(isA<ReleaseVerificationException>()),
      );
    } finally {
      await server.close(force: true);
      HttpOverrides.global = overrides;
    }
  });
}
