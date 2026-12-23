// Сводка покрытия по coverage/lcov.info (для CI).
// ignore_for_file: avoid_print
import 'dart:io';

void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : 'coverage/lcov.info';
  final file = File(path);
  if (!file.existsSync()) {
    print('Coverage: файл $path не найден');
    return;
  }
  var linesFound = 0;
  var linesHit = 0;
  var functionsFound = 0;
  var functionsHit = 0;
  var files = 0;
  for (final raw in file.readAsLinesSync()) {
    final line = raw.trim();
    if (line.startsWith('SF:')) {
      files++;
    } else if (line.startsWith('LF:')) {
      linesFound += int.tryParse(line.substring(3)) ?? 0;
    } else if (line.startsWith('LH:')) {
      linesHit += int.tryParse(line.substring(3)) ?? 0;
    } else if (line.startsWith('FNF:')) {
      functionsFound += int.tryParse(line.substring(4)) ?? 0;
    } else if (line.startsWith('FNH:')) {
      functionsHit += int.tryParse(line.substring(4)) ?? 0;
    }
  }
  final linePercent = linesFound > 0 ? linesHit / linesFound * 100 : 0.0;
  final funcPercent = functionsFound > 0
      ? functionsHit / functionsFound * 100
      : 0.0;
  print(
    'Coverage: $files файлов, строки $linesHit/$linesFound '
    '(${linePercent.toStringAsFixed(1)}%), функции $functionsHit/$functionsFound '
    '(${funcPercent.toStringAsFixed(1)}%)',
  );
}
