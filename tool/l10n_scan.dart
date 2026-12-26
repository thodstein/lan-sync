/// CI-сканер строк интерфейса.
///
/// Проверяет все литеральные аргументы `Text(...)` и `context.tr(...)`:
/// - статические русские строки должны переводиться на en/de/es без кириллицы;
/// - интерполированные шаблоны (`'... $value ...'`, `'${expr}'`) проверяются
///   с подстановкой `0` вместо выражений — русские фрагменты должны
///   покрываться точными или динамическими переводами.
/// Вызовы с переменными/выражениями вместо строк пропускаются.
library;

import 'dart:io';

import 'package:lan_sync/l10n/l10n.dart';

final RegExp _cyrillic = RegExp('[\u0400-\u04FF]');
const String _placeholder = '\u0001';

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
  var checkedStatic = 0;
  var checkedDynamic = 0;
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
    final lines = source.split('\n');
    var offset = 0;
    for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
      final line = lines[lineIndex];
      final lineOffset = offset;
      offset += line.length + 1;
      if (line.trimLeft().startsWith('//')) {
        continue;
      }
      for (final call in _findCalls(source, lineOffset, lineIndex)) {
        if (call.interpolated) {
          checkedDynamic++;
        } else {
          checkedStatic++;
        }
        final probe = call.text.replaceAll(_placeholder, '0');
        for (final language in const <String>['en', 'de', 'es']) {
          final translated = translateRu(probe, languageCode: language);
          if (_cyrillic.hasMatch(translated)) {
            issues.add(
              _Issue(
                rel,
                call.line + 1,
                call.interpolated ? call.text : probe,
                language,
                translated,
              ),
            );
          }
        }
      }
    }
  }
  if (issues.isEmpty) {
    stdout.writeln(
      'l10n_scan: проверено $checkedStatic статических строк и '
      '$checkedDynamic динамических шаблонов Text/context.tr — '
      'все переведены на en/de/es.',
    );
    return;
  }
  final seen = <String>{};
  for (final issue in issues) {
    final key = '${issue.file}:${issue.line}:${issue.text}:${issue.language}';
    if (!seen.add(key)) {
      continue;
    }
    stderr.writeln(
      'l10n_scan: ${issue.file}:${issue.line} [${issue.language}] '
      '"${issue.text}" -> "${issue.translation}"',
    );
  }
  stderr.writeln(
    'l10n_scan: найдено ${seen.length} непереведённых шаблонов '
    '(строк: $checkedStatic, динамических: $checkedDynamic).',
  );
  exit(1);
}

class _Call {
  _Call(this.line, this.text, this.interpolated);

  final int line;
  final String text;
  final bool interpolated;
}

List<_Call> _findCalls(String source, int lineStart, int lineIndex) {
  final result = <_Call>[];
  final lineEnd = source.indexOf('\n', lineStart);
  final end = lineEnd < 0 ? source.length : lineEnd;
  final windowEnd = end + 400 > source.length ? source.length : end + 400;
  final pattern = RegExp(
    r'(?<![A-Za-z0-9_.])(?:const\s+)?Text\(|context\.tr\(',
  );
  for (final match in pattern.allMatches(
    source.substring(lineStart, windowEnd),
  )) {
    final absoluteStart = lineStart + match.start;
    if (absoluteStart > end) {
      continue;
    }
    final parsed = _parseStringLiteralCall(source, absoluteStart, lineIndex);
    if (parsed != null) {
      result.add(parsed);
    }
  }
  return result;
}

_Call? _parseStringLiteralCall(String source, int start, int lineIndex) {
  final open = source.indexOf('(', start);
  if (open < 0) {
    return null;
  }
  var i = open + 1;
  final buffer = StringBuffer();
  var hasInterpolation = false;
  var hadLiteral = false;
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
        (source[i + 1] == "'" || source[i + 1] == '"')) {
      raw = true;
      i++;
    }
    final quote = source[i];
    if (quote != "'" && quote != '"') {
      break;
    }
    hadLiteral = true;
    i++;
    var closed = false;
    while (i < source.length) {
      final ch = source[i];
      if (ch == quote) {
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
        if (i + 1 < source.length && source[i + 1] == '{') {
          i = _skipInterpolation(source, i + 1);
        } else {
          i++;
          while (i < source.length && _isIdent(source.codeUnitAt(i))) {
            i++;
          }
        }
        buffer.write(_placeholder);
        continue;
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
  }
  if (!hadLiteral) {
    return null;
  }
  final joined = buffer.toString();
  if (!_cyrillic.hasMatch(joined)) {
    return null;
  }
  while (i < source.length && _isWs(source.codeUnitAt(i))) {
    i++;
  }
  if (i >= source.length || (source[i] != ',' && source[i] != ')')) {
    return null;
  }
  return _Call(lineIndex, joined, hasInterpolation);
}

/// Пропускает `${...}` начиная с позиции `{`, учитывая вложенные скобки и
/// строковые литералы внутри выражения.
int _skipInterpolation(String source, int braceIndex) {
  var depth = 0;
  var i = braceIndex;
  while (i < source.length) {
    final ch = source[i];
    if (ch == "'" || ch == '"') {
      final quote = ch;
      i++;
      while (i < source.length) {
        if (source[i] == '\\') {
          i += 2;
          continue;
        }
        if (source[i] == quote) {
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) {
        return i + 1;
      }
    }
    i++;
  }
  return source.length;
}

bool _isIdent(int c) =>
    (c >= 0x30 && c <= 0x39) ||
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x61 && c <= 0x7A) ||
    c == 0x5F;

bool _isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
