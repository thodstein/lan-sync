/// CI-сканер статических строк интерфейса.
///
/// Проверяет, что все статические русские литералы, переданные напрямую в
/// `Text(...)` и `context.tr(...)`, переводятся на en/de/es (без кириллицы в
/// результате). Динамические строки с интерполяцией и вызовы с выражениями
/// пропускаются — они проверяются тестами словарей и покрываются динамическими
/// шаблонами.
library;

import 'dart:io';

import 'package:lan_sync/l10n/l10n.dart';

final RegExp _cyrillic = RegExp('[\u0400-\u04FF]');

class _Issue {
  _Issue(this.file, this.line, this.text, this.language, this.translation);

  final String file;
  final int line;
  final String text;
  final String language;
  final String translation;
}

void main() {
  final issues = <_Issue>[];
  var checked = 0;
  final root = Directory('lib/ui');
  if (!root.existsSync()) {
    stderr.writeln('l10n_scan: каталог lib/ui не найден');
    exit(2);
  }
  final files =
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final source = file.readAsStringSync();
    final rel = file.path.replaceAll('\\', '/');
    var offset = 0;
    for (final line in source.split('\n')) {
      final lineOffset = offset;
      offset += line.length + 1;
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('//')) {
        continue;
      }
      for (final call in _findCalls(source, lineOffset)) {
        checked++;
        final text = call.text;
        for (final language in const <String>['en', 'de', 'es']) {
          final translated = translateRu(text, languageCode: language);
          if (_cyrillic.hasMatch(translated)) {
            issues.add(_Issue(rel, call.line, text, language, translated));
          }
        }
      }
    }
  }
  if (issues.isEmpty) {
    stdout.writeln(
      'l10n_scan: проверено $checked статических строк Text/context.tr — '
      'все переведены на en/de/es.',
    );
    return;
  }
  for (final issue in issues) {
    stderr.writeln(
      'l10n_scan: ${issue.file}:${issue.line} [${issue.language}] '
      '"${issue.text}" -> "${issue.translation}"',
    );
  }
  stderr.writeln(
    'l10n_scan: найдено ${issues.length} непереведённых строк '
    '(проверено $checked).',
  );
  exit(1);
}

class _Call {
  _Call(this.line, this.text);

  final int line;
  final String text;
}

List<_Call> _findCalls(String source, int lineStart) {
  final result = <_Call>[];
  // Ограничиваем поиск строками, начинающимися на lineStart, но вызов может
  // занимать несколько строк — ищем по всему source и фильтруем по смещению.
  final lineEnd = source.indexOf('\n', lineStart);
  final end = lineEnd < 0 ? source.length : lineEnd;
  // Проверяем только вызовы, начинающиеся на этой строке.
  final pattern = RegExp(
    r'(?<![A-Za-z0-9_.])(?:const\s+)?Text\(|context\.tr\(',
  );
  for (final match in pattern.allMatches(
    source.substring(
      lineStart,
      end + 200 > source.length ? source.length : end + 200,
    ),
  )) {
    final absoluteStart = lineStart + match.start;
    if (absoluteStart < lineStart || absoluteStart > end) {
      continue;
    }
    final parsed = _parseStringLiteralCall(source, absoluteStart, lineStart);
    if (parsed != null) {
      result.add(parsed);
    }
  }
  return result;
}

_Call? _parseStringLiteralCall(String source, int start, int lineStart) {
  final open = source.indexOf('(', start);
  if (open < 0) {
    return null;
  }
  var i = open + 1;
  final literals = <String>[];
  var hasInterpolation = false;
  while (i < source.length) {
    while (i < source.length && _isWs(source.codeUnitAt(i))) {
      i++;
    }
    if (i >= source.length) {
      return null;
    }
    var raw = false;
    if (source.codeUnitAt(i) == 0x72 /* r */ &&
        i + 1 < source.length &&
        source[i + 1] == "'") {
      raw = true;
      i++;
    }
    if (source[i] != "'") {
      break;
    }
    i++;
    final buffer = StringBuffer();
    var closed = false;
    while (i < source.length) {
      final ch = source[i];
      if (ch == "'") {
        i++;
        closed = true;
        break;
      }
      if (ch == '\\' && !raw && i + 1 < source.length) {
        final next = source[i + 1];
        if (next == 'n') {
          buffer.write('\n');
        } else if (next == 't') {
          buffer.write('\t');
        } else {
          buffer.write(next);
        }
        i += 2;
        continue;
      }
      if (ch == r'$' && !raw) {
        hasInterpolation = true;
      }
      if (ch == '\n') {
        return null;
      }
      buffer.write(ch);
      i++;
    }
    if (!closed) {
      return null;
    }
    literals.add(buffer.toString());
  }
  if (literals.isEmpty || hasInterpolation) {
    return null;
  }
  final joined = literals.join();
  if (!_cyrillic.hasMatch(joined)) {
    return null;
  }
  // Убеждаемся, что после литералов идёт конец аргумента (запятая или скобка).
  while (i < source.length && _isWs(source.codeUnitAt(i))) {
    i++;
  }
  if (i >= source.length || (source[i] != ',' && source[i] != ')')) {
    return null;
  }
  final line = '\n'.allMatches(source.substring(0, start)).length + 1;
  return _Call(line, joined);
}

bool _isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
