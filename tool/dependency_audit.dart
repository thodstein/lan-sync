// Аудит зависимостей по pubspec.yaml/pubspec.lock для CI (без сети).
// ignore_for_file: avoid_print
import 'dart:io';

import 'lockfile.dart';

final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

void main(List<String> args) {
  final options = parseCliArgs(args);
  final lockPath = options['lock'] ?? 'pubspec.lock';
  final pubspecPath = options['pubspec'] ?? 'pubspec.yaml';
  final lockFile = File(lockPath);
  final pubspecFile = File(pubspecPath);
  if (!lockFile.existsSync() || !pubspecFile.existsSync()) {
    stderr.writeln('Не найдены $pubspecPath или $lockPath');
    exitCode = 2;
    return;
  }
  final packages = parseLockfile(lockFile.readAsStringSync());
  final pubspec = pubspecFile.readAsStringSync();
  final issues = <String>[];
  final seen = <String>{};
  var hosted = 0;
  var sdk = 0;
  var directMain = 0;
  var directDev = 0;

  if (RegExp(
    r'^\s*dependency_overrides\s*:',
    multiLine: true,
  ).hasMatch(pubspec)) {
    issues.add(
      'pubspec.yaml содержит dependency_overrides — запрещено политикой',
    );
  }
  // Локальные path-пакеты разрешены только в каталоге packages/<name>
  // (OmniCore Module SDK); git-зависимости и произвольные path запрещены.
  final localPackages = <String>{};
  final localPackagePaths = <String>[];
  for (final match in RegExp(
    r'^    path:\s*(packages/[A-Za-z0-9_]+)\s*$',
    multiLine: true,
  ).allMatches(pubspec)) {
    localPackagePaths.add(match.group(1)!);
  }
  final allPathValues = RegExp(
    r'^    path:\s*(\S.*)$',
    multiLine: true,
  ).allMatches(pubspec).map((m) => m.group(1)!.trim()).toList();
  if (RegExp(r'^\s+git:\s*$', multiLine: true).hasMatch(pubspec) ||
      allPathValues.length != localPackagePaths.length) {
    issues.add(
      'pubspec.yaml содержит git/path-зависимости вне packages/ — запрещено политикой',
    );
  }
  for (final localPath in localPackagePaths) {
    if (localPath.contains('..') || localPath.contains('\\')) {
      issues.add('недопустимый локальный path-пакет: $localPath');
      continue;
    }
    final localPubspec = File('$localPath/pubspec.yaml');
    if (!localPubspec.existsSync()) {
      issues.add('локальный пакет $localPath не найден');
      continue;
    }
    final localName = RegExp(
      r'^\s*name:\s*([A-Za-z0-9_]+)\s*$',
      multiLine: true,
    ).firstMatch(localPubspec.readAsStringSync())?.group(1);
    if (localName == null) {
      issues.add('локальный пакет $localPath без name');
      continue;
    }
    localPackages.add(localName);
    final localPubspecText = localPubspec.readAsStringSync();
    if (RegExp(
      r'^\s+(?:git|path):\s*|dependency_overrides\s*:',
      multiLine: true,
    ).hasMatch(localPubspecText)) {
      issues.add('локальный пакет $localName содержит запрещённые зависимости');
    }
  }

  var localPathCount = 0;
  for (final pkg in packages) {
    if (!seen.add(pkg.name)) {
      issues.add('дубликат пакета в lockfile: ${pkg.name}');
    }
    if (pkg.name.trim().isEmpty || pkg.version.trim().isEmpty) {
      issues.add('пакет без имени/версии в lockfile: "${pkg.name}"');
    }
    if (pkg.dependency == 'direct main') {
      directMain++;
    } else if (pkg.dependency == 'direct dev') {
      directDev++;
    }
    if (pkg.isHosted) {
      hosted++;
      if (pkg.url != 'https://pub.dev') {
        issues.add(
          '${pkg.name}: нестандартный hosted URL "${pkg.url}" (ожидается https://pub.dev)',
        );
      }
      if (!_sha256Hex.hasMatch(pkg.sha256)) {
        issues.add('${pkg.name}: отсутствует/некорректен SHA-256 в lockfile');
      }
      if (!RegExp(r'^[0-9A-Za-z.+_-]+$').hasMatch(pkg.version)) {
        issues.add('${pkg.name}: подозрительная версия "${pkg.version}"');
      }
    } else if (pkg.isSdk) {
      sdk++;
    } else if (pkg.source == 'path' && localPackages.contains(pkg.name)) {
      localPathCount++;
    } else {
      issues.add(
        '${pkg.name}: недопустимый источник "${pkg.source}" (разрешены hosted pub.dev, sdk и packages/*)',
      );
    }
  }

  if (packages.isEmpty) {
    issues.add('lockfile не содержит пакетов');
  }

  print(
    'Dependency audit: всего ${packages.length} '
    '(hosted=$hosted, sdk=$sdk, local_path=$localPathCount, '
    'direct main=$directMain, direct dev=$directDev)',
  );
  if (issues.isEmpty) {
    print('Dependency audit: OK — нарушений политики не найдено.');
    return;
  }
  for (final issue in issues) {
    stderr.writeln('ERROR: $issue');
  }
  stderr.writeln('Dependency audit: найдено нарушений: ${issues.length}');
  exitCode = 1;
}
