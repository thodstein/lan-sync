// Сканер утечек секретов в исходниках и конфигурации LAN Sync.
// Запуск: dart tool/secret_scan.dart [--root .]
// Не заменяет OSV/dependency_audit и SecretStore, а ловит случайно
// закоммиченные ключи/токены/пароли в коде, нативных файлах и расширении.
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:path/path.dart' as p;

class SecretFinding {
  SecretFinding(this.path, this.line, this.rule);
  final String path;
  final int line;
  final String rule;
  @override
  String toString() => '$path:$line: $rule';
}

final List<(String, RegExp)> _rules = <(String, RegExp)>[
  (
    'PEM private key',
    RegExp(r'-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY-----'),
  ),
  ('AWS access key', RegExp(r'\bAKIA[0-9A-Z]{16}\b')),
  ('Google API key', RegExp(r'\bAIza[0-9A-Za-z_-]{35}\b')),
  (
    'GitHub token',
    RegExp(r'\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{20,})\b'),
  ),
  ('Slack token', RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{10,}\b')),
  ('Stripe secret key', RegExp(r'\bsk_(?:live|test)_[A-Za-z0-9]{16,}\b')),
  ('OpenAI-style secret', RegExp(r'\bsk-[A-Za-z0-9_-]{32,}\b')),
  (
    'hardcoded secret assignment',
    RegExp(
      r'''(?:password|passwd|secret|token|api[_-]?key|private[_-]?key)\s*[:=]\s*['"][A-Za-z0-9+/=_-]{20,}['"]''',
      caseSensitive: false,
    ),
  ),
];

const Set<String> _extensions = <String>{
  '.dart',
  '.kt',
  '.java',
  '.js',
  '.mjs',
  '.ts',
  '.json',
  '.yaml',
  '.yml',
  '.ps1',
  '.sh',
  '.iss',
  '.xml',
  '.gradle',
  '.kts',
  '.cpp',
  '.h',
  '.c',
  '.py',
  '.md',
};

const Set<String> _skipDirs = <String>{
  '.git',
  '.dart_tool',
  'build',
  'node_modules',
  'target',
  '.gradle',
  'coverage',
  'test',
};

const Set<String> _skipFiles = <String>{
  'tool/secret_scan.dart',
  'tool/dependency_audit.dart',
  'tool/osv_audit.dart',
  'lib/core/diagnostics/log_export_service.dart',
  'test/fuzz_security_test.dart',
};

List<SecretFinding> scanDirectory(Directory root) {
  final findings = <SecretFinding>[];
  final rootPath = root.absolute.path;
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) {
      continue;
    }
    final rel = p.relative(entity.path, from: rootPath).replaceAll('\\', '/');
    if (_skipFiles.contains(rel)) {
      continue;
    }
    final segments = rel.split('/');
    if (segments.any(_skipDirs.contains)) {
      continue;
    }
    final dot = rel.lastIndexOf('.');
    final ext = dot < 0 ? '' : rel.substring(dot).toLowerCase();
    if (!_extensions.contains(ext) && ext.isNotEmpty) {
      continue;
    }
    String content;
    try {
      content = entity.readAsStringSync();
    } catch (_) {
      continue;
    }
    final lines = content.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('//') && !line.contains('PRIVATE KEY')) {
        continue;
      }
      for (final (name, pattern) in _rules) {
        if (pattern.hasMatch(lines[i])) {
          // Исключаем явные учебные/документационные плейсхолдеры.
          final lower = lines[i].toLowerCase();
          if (lower.contains('example') ||
              lower.contains('placeholder') ||
              lower.contains('your_') ||
              lower.contains('xxxx')) {
            continue;
          }
          // Заголовок PEM без base64-тела (подсказка в поле ввода) — не секрет.
          if (name == 'PEM private key') {
            final next = i + 1 < lines.length ? lines[i + 1].trim() : '';
            if (!RegExp(r'^[A-Za-z0-9+/=]{16,}').hasMatch(next)) {
              continue;
            }
          }
          findings.add(SecretFinding(rel, i + 1, name));
        }
      }
    }
  }
  return findings;
}

void main(List<String> args) {
  var rootPath = '.';
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--root' && i + 1 < args.length) {
      rootPath = args[++i];
    }
  }
  final root = Directory(rootPath);
  if (!root.existsSync()) {
    stderr.writeln('secret_scan: каталог не найден: $rootPath');
    exit(2);
  }
  final findings = scanDirectory(root);
  if (findings.isEmpty) {
    print('secret_scan: секретов в исходниках не найдено.');
    return;
  }
  for (final finding in findings) {
    stderr.writeln('secret_scan: $finding');
  }
  stderr.writeln(
    'secret_scan: найдено подозрительных мест: ${findings.length}',
  );
  exit(1);
}
