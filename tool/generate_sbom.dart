// Генератор SBOM (CycloneDX 1.5 JSON) по pubspec.lock.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'lockfile.dart';

void main(List<String> args) {
  final options = parseCliArgs(args);
  final lockPath = options['lock'] ?? 'pubspec.lock';
  final pubspecPath = options['pubspec'] ?? 'pubspec.yaml';
  final outputPath = options['output'] ?? 'build/lan-sync-sbom.cdx.json';

  final lockFile = File(lockPath);
  if (!lockFile.existsSync()) {
    stderr.writeln('Не найден $lockPath');
    exitCode = 2;
    return;
  }
  final pubspecFile = File(pubspecPath);
  final pubspecContent = pubspecFile.existsSync()
      ? pubspecFile.readAsStringSync()
      : '';
  final packages = parseLockfile(lockFile.readAsStringSync());
  if (packages.isEmpty) {
    stderr.writeln('В $lockPath не найдено ни одного пакета');
    exitCode = 2;
    return;
  }
  final versionRaw = readPubspecVersion(pubspecContent);
  final versionParts = versionRaw.split('+');
  final version = versionParts.first;
  final build = versionParts.length > 1 ? versionParts[1] : '0';
  final appName = readPubspecName(pubspecContent);

  final sorted = List<LockedPackage>.from(packages)
    ..sort((a, b) => a.name.compareTo(b.name));
  final components = <Map<String, dynamic>>[];
  for (final pkg in sorted) {
    final component = <String, dynamic>{
      'type': pkg.isSdk ? 'framework' : 'library',
      'bom-ref': pkg.purl,
      'name': pkg.name,
      'version': pkg.version,
      'purl': pkg.purl,
      'properties': <Map<String, String>>[
        <String, String>{'name': 'lan_sync:source', 'value': pkg.source},
        <String, String>{
          'name': 'lan_sync:dependency',
          'value': pkg.dependency,
        },
        if (pkg.url.isNotEmpty)
          <String, String>{'name': 'lan_sync:repository', 'value': pkg.url},
        if (pkg.sha256.isNotEmpty)
          <String, String>{'name': 'lan_sync:pub_sha256', 'value': pkg.sha256},
      ],
    };
    components.add(component);
  }

  final now = DateTime.now().toUtc().toIso8601String();
  final bom = <String, dynamic>{
    'bomFormat': 'CycloneDX',
    'specVersion': '1.5',
    'version': 1,
    'metadata': <String, dynamic>{
      'timestamp': now,
      'tools': <Map<String, dynamic>>[
        <String, dynamic>{
          'vendor': 'LAN Sync',
          'name': 'generate_sbom.dart',
          'version': '1.0.0',
        },
      ],
      'component': <String, dynamic>{
        'type': 'application',
        'bom-ref': 'pkg:generic/$appName@$version',
        'name': appName,
        'version': version,
        'properties': <Map<String, String>>[
          <String, String>{'name': 'lan_sync:build', 'value': build},
          <String, String>{
            'name': 'lan_sync:pubspec_version',
            'value': versionRaw,
          },
        ],
      },
    },
    'components': components,
  };

  final outputFile = File(outputPath);
  outputFile.parent.createSync(recursive: true);
  outputFile.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(bom)}\n',
  );
  print(
    'SBOM CycloneDX 1.5: $outputPath '
    '(${components.length} компонентов, версия $version+$build)',
  );
}
