/// CI-сканер строк интерфейса.
///
/// Проверяет:
/// - литеральные аргументы `Text(...)` и `context.tr(...)`;
/// - интерполированные шаблоны (`'... $value ...'`, `'${expr}'`) —
///   с подстановкой `0` вместо выражений;
/// - строковые литералы полей `title/label/content/message/...` в
///   `lib/ui` (включая списки шаблонов и подписи, которые передаются в
///   `context.tr(переменная)` динамически).
/// Все найденные русские строки должны переводиться на en/de/es без
/// кириллицы.
library;

import 'dart:io';

import 'package:lan_sync/l10n/l10n.dart';

final RegExp _cyrillic = RegExp('[\u0400-\u04FF]');
const String _placeholder = '\u0001';

class L10nIssue {
  L10nIssue(this.file, this.line, this.text, this.language, this.translation);

  final String file;
  final int line;
  final String text;
  final String language;
  final String translation;
}

class L10nScanResult {
  const L10nScanResult({
    required this.issues,
    required this.checkedStatic,
    required this.checkedDynamic,
    required this.checkedFields,
    required this.dynamicCallSites,
  });

  final List<L10nIssue> issues;
  final int checkedStatic;
  final int checkedDynamic;
  final int checkedFields;
  final int dynamicCallSites;

  int get uniqueIssueCount => issues
      .map(
        (issue) =>
            '${issue.file}:${issue.line}:${issue.text}:${issue.language}',
      )
      .toSet()
      .length;
}

/// Сканирует `lib/ui` (или [rootDir] в тестах) и возвращает найденные
/// непереведённые строки и статистику.
L10nScanResult scanL10n({Directory? rootDir}) {
  final issues = <L10nIssue>[];
  var checkedStatic = 0;
  var checkedDynamic = 0;
  var checkedFields = 0;
  var dynamicCallSites = 0;
  final root = rootDir ?? Directory('lib/ui');
  if (!root.existsSync()) {
    throw StateError('Каталог для l10n_scan не найден: ${root.path}');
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
        _checkTranslation(call, rel, issues);
      }
      for (final call in _findFieldLiterals(source, lineOffset, lineIndex)) {
        checkedFields++;
        _checkTranslation(call, rel, issues);
      }
      dynamicCallSites += _countDynamicTrCalls(source, lineOffset, lineIndex);
    }
  }
  return L10nScanResult(
    issues: issues,
    checkedStatic: checkedStatic,
    checkedDynamic: checkedDynamic,
    checkedFields: checkedFields,
    dynamicCallSites: dynamicCallSites,
  );
}

void main() {
  final root = Directory('lib/ui');
  if (!root.existsSync()) {
    stderr.writeln('l10n_scan: каталог lib/ui не найден');
    exit(2);
  }
  final result = scanL10n(rootDir: root);
  final issues = result.issues;
  if (issues.isEmpty) {
    stdout.writeln(
      'l10n_scan: проверено ${result.checkedStatic} статических строк, '
      '${result.checkedDynamic} динамических шаблонов Text/context.tr и '
      '${result.checkedFields} полей/шаблонов (динамических вызовов '
      'context.tr: ${result.dynamicCallSites}) — все переведены на en/de/es.',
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
    '(строк: ${result.checkedStatic}, динамических: '
    '${result.checkedDynamic}, полей/шаблонов: ${result.checkedFields}, '
    'динамических вызовов: ${result.dynamicCallSites}).',
  );
  exit(1);
}

void _checkTranslation(_Call call, String rel, List<L10nIssue> issues) {
  final probe = call.text.replaceAll(_placeholder, '0');
  for (final language in const <String>['en', 'de', 'es']) {
    final translated = translateRu(probe, languageCode: language);
    if (_cyrillic.hasMatch(translated)) {
      issues.add(
        L10nIssue(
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

int _countDynamicTrCalls(String source, int lineStart, int lineIndex) {
  final lineEnd = source.indexOf('\n', lineStart);
  final end = lineEnd < 0 ? source.length : lineEnd;
  final windowEnd = end + 400 > source.length ? source.length : end + 400;
  final pattern = RegExp(r'(?<![A-Za-z0-9_.])context\.tr\(');
  var count = 0;
  for (final match in pattern.allMatches(
    source.substring(lineStart, windowEnd),
  )) {
    final absoluteStart = lineStart + match.start;
    if (absoluteStart > end) {
      continue;
    }
    if (_parseStringLiteralCall(source, absoluteStart, lineIndex) == null) {
      count++;
    }
  }
  return count;
}

final RegExp _fieldPattern = RegExp(
  r'(?<![A-Za-z0-9_])(?:title|label|content|message|subtitle|description|'
  r'tooltip|hint|hintText|labelText|name|placeholder)\s*:\s*',
);

List<_Call> _findFieldLiterals(String source, int lineStart, int lineIndex) {
  final result = <_Call>[];
  final lineEnd = source.indexOf('\n', lineStart);
  final end = lineEnd < 0 ? source.length : lineEnd;
  final lineText = source.substring(lineStart, end);
  for (final match in _fieldPattern.allMatches(lineText)) {
    final afterColon = lineStart + match.end;
    final parsed = _parseLiteralSequenceAt(source, afterColon, lineIndex);
    if (parsed != null) {
      result.add(_Call(lineIndex, parsed.text, parsed.interpolated));
    }
  }
  return result;
}

_Call? _parseStringLiteralCall(String source, int start, int lineIndex) {
  final open = source.indexOf('(', start);
  if (open < 0) {
    return null;
  }
  final parsed = _parseLiteralSequenceAt(source, open + 1, lineIndex);
  if (parsed == null) {
    return null;
  }
  var i = parsed.endOffset;
  while (i < source.length && _isWs(source.codeUnitAt(i))) {
    i++;
  }
  if (i >= source.length || (source[i] != ',' && source[i] != ')')) {
    return null;
  }
  return _Call(lineIndex, parsed.text, parsed.interpolated);
}

class _LiteralSequence {
  _LiteralSequence(this.text, this.interpolated, this.endOffset);

  final String text;
  final bool interpolated;
  final int endOffset;
}

_LiteralSequence? _parseLiteralSequenceAt(
  String source,
  int start,
  int lineIndex,
) {
  var i = start;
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
  return _LiteralSequence(joined, hasInterpolation, i);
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
