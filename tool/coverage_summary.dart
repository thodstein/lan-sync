// Сводка покрытия по coverage/lcov.info (для CI).
// ignore_for_file: avoid_print
import 'dart:io';

/// Итоги покрытия по выбранному набору файлов.
class CoverageStats {
  const CoverageStats({
    required this.files,
    required this.linesFound,
    required this.linesHit,
    required this.functionsFound,
    required this.functionsHit,
  });

  final int files;
  final int linesFound;
  final int linesHit;
  final int functionsFound;
  final int functionsHit;

  double get linePercent => linesFound > 0 ? linesHit / linesFound * 100 : 0;
  double get functionPercent =>
      functionsFound > 0 ? functionsHit / functionsFound * 100 : 0;

  String format({String prefix = 'Coverage'}) {
    final functions = functionsFound > 0
        ? ', функции $functionsHit/$functionsFound '
              '(${functionPercent.toStringAsFixed(1)}%)'
        : '';
    return '$prefix: $files файлов, строки $linesHit/$linesFound '
        '(${linePercent.toStringAsFixed(1)}%)$functions';
  }
}

bool _isGeneratedFile(String path) =>
    path.replaceAll('\\', '/').endsWith('.g.dart');

bool _isBusinessLogicFile(String path) {
  final normalized = path.replaceAll('\\', '/');
  if (_isGeneratedFile(normalized)) {
    return false;
  }
  if (normalized.startsWith('lib/ui/') || normalized.contains('/lib/ui/')) {
    return false;
  }
  return normalized.startsWith('lib/') || normalized.contains('/lib/');
}

/// Читает lcov.info; при [businessOnly] исключает UI и сгенерированный код,
/// при [excludeGenerated] — только сгенерированные `*.g.dart`.
CoverageStats? loadCoverage(
  String path, {
  bool businessOnly = false,
  bool excludeGenerated = false,
}) {
  final file = File(path);
  if (!file.existsSync()) {
    print('Coverage: файл $path не найден');
    return null;
  }
  var files = 0;
  var linesFound = 0;
  var linesHit = 0;
  var functionsFound = 0;
  var functionsHit = 0;
  String? currentFile;
  var skipCurrent = false;
  for (final raw in file.readAsLinesSync()) {
    final line = raw.trim();
    if (line.startsWith('SF:')) {
      currentFile = line.substring(3);
      skipCurrent =
          (businessOnly && !_isBusinessLogicFile(currentFile)) ||
          (!businessOnly && excludeGenerated && _isGeneratedFile(currentFile));
      if (!skipCurrent) {
        files++;
      }
    } else if (!skipCurrent && line.startsWith('LF:')) {
      linesFound += int.tryParse(line.substring(3)) ?? 0;
    } else if (!skipCurrent && line.startsWith('LH:')) {
      linesHit += int.tryParse(line.substring(3)) ?? 0;
    } else if (!skipCurrent && line.startsWith('FNF:')) {
      functionsFound += int.tryParse(line.substring(4)) ?? 0;
    } else if (!skipCurrent && line.startsWith('FNH:')) {
      functionsHit += int.tryParse(line.substring(4)) ?? 0;
    } else if (line == 'end_of_record') {
      currentFile = null;
      skipCurrent = false;
    }
  }
  return CoverageStats(
    files: files,
    linesFound: linesFound,
    linesHit: linesHit,
    functionsFound: functionsFound,
    functionsHit: functionsHit,
  );
}

void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : 'coverage/lcov.info';
  final overall = loadCoverage(path);
  if (overall == null) {
    return;
  }
  final source = loadCoverage(path, excludeGenerated: true);
  if (source != null) {
    print(
      source.format(
        prefix: 'Coverage (исходный код без сгенерированных *.g.dart)',
      ),
    );
  }
  print(overall.format(prefix: 'Coverage (сырой lcov, включая *.g.dart)'));
  final business = loadCoverage(path, businessOnly: true);
  if (business != null) {
    print(
      business.format(prefix: 'Coverage (бизнес-логика без UI и *.g.dart)'),
    );
  }
}
