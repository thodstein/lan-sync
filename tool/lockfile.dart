/// Небольшой парсер `pubspec.lock` без внешних зависимостей (для SBOM и
/// аудита зависимостей в CI).
library;

class LockedPackage {
  const LockedPackage({
    required this.name,
    required this.version,
    required this.dependency,
    required this.source,
    required this.url,
    required this.sha256,
  });

  final String name;
  final String version;
  final String dependency;
  final String source;
  final String url;
  final String sha256;

  bool get isHosted => source == 'hosted';
  bool get isSdk => source == 'sdk';

  String get purl => 'pkg:pub/$name@$version';
}

String _unquote(String raw) {
  var value = raw.trim();
  if (value.length >= 2 &&
      ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'")))) {
    value = value.substring(1, value.length - 1);
  }
  return value;
}

/// Разбирает секцию `packages:` из `pubspec.lock`.
List<LockedPackage> parseLockfile(String content) {
  final result = <LockedPackage>[];
  String? currentName;
  Map<String, String>? current;

  void flush() {
    final name = currentName;
    final fields = current;
    currentName = null;
    current = null;
    if (name == null || fields == null) {
      return;
    }
    result.add(
      LockedPackage(
        name: fields['name']?.isNotEmpty == true ? fields['name']! : name,
        version: fields['version'] ?? '',
        dependency: fields['dependency'] ?? 'transitive',
        source: fields['source'] ?? '',
        url: fields['url'] ?? '',
        sha256: fields['sha256'] ?? '',
      ),
    );
  }

  var inPackages = false;
  for (final rawLine in content.split('\n')) {
    final line = rawLine.replaceAll('\r', '');
    if (!inPackages) {
      if (line.trim() == 'packages:') {
        inPackages = true;
      }
      continue;
    }
    if (line.isEmpty || line.startsWith('#') || line.trim().isEmpty) {
      continue;
    }
    if (!line.startsWith(' ')) {
      flush();
      break;
    }
    final packageMatch = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(line);
    if (packageMatch != null) {
      flush();
      currentName = packageMatch.group(1);
      current = <String, String>{};
      continue;
    }
    final fields = current;
    if (fields == null) {
      continue;
    }
    final topField = RegExp(r'^    ([a-z0-9_]+):\s*(.*)$').firstMatch(line);
    if (topField != null) {
      final key = topField.group(1)!;
      final value = _unquote(topField.group(2) ?? '');
      if (key == 'description' && value.isEmpty) {
        continue;
      }
      fields[key] = value;
      continue;
    }
    final nestedField = RegExp(r'^      ([a-z0-9_]+):\s*(.*)$')
        .firstMatch(line);
    if (nestedField != null) {
      fields[nestedField.group(1)!] = _unquote(nestedField.group(2) ?? '');
    }
  }
  flush();
  return result;
}

/// Читает версию из `pubspec.yaml` (`version: X.Y.Z+N`).
String readPubspecVersion(String pubspecContent) {
  for (final raw in pubspecContent.split('\n')) {
    final line = raw.replaceAll('\r', '').trim();
    if (line.startsWith('version:')) {
      return line.substring('version:'.length).trim().replaceAll('"', '');
    }
  }
  return '0.0.0+0';
}

/// Извлекает имя пакета из первой строки `name:` в `pubspec.yaml`.
String readPubspecName(String pubspecContent) {
  for (final raw in pubspecContent.split('\n')) {
    final line = raw.replaceAll('\r', '').trim();
    if (line.startsWith('name:')) {
      return line.substring('name:'.length).trim().replaceAll('"', '');
    }
  }
  return 'lan-sync';
}

Map<String, String> parseCliArgs(List<String> args) {
  final options = <String, String>{};
  for (final arg in args) {
    if (!arg.startsWith('--')) {
      continue;
    }
    final eq = arg.indexOf('=');
    if (eq > 2) {
      options[arg.substring(2, eq)] = arg.substring(eq + 1);
    } else {
      options[arg.substring(2)] = 'true';
    }
  }
  return options;
}
