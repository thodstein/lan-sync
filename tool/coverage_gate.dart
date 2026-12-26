// CI-гейт покрытия: общий исходный код (без сгенерированных *.g.dart) и
// бизнес-логика (без lib/ui и *.g.dart) не ниже порога.
// ignore_for_file: avoid_print
import 'dart:io';

import 'coverage_summary.dart';

void main(List<String> args) {
  var path = 'coverage/lcov.info';
  var minimum = 60.0;
  double? minimumOverall;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--min' && i + 1 < args.length) {
      minimum = double.tryParse(args[++i]) ?? minimum;
    } else if (args[i].startsWith('--min=')) {
      minimum = double.tryParse(args[i].substring(6)) ?? minimum;
    } else if (args[i] == '--min-overall' && i + 1 < args.length) {
      minimumOverall = double.tryParse(args[++i]);
    } else if (args[i].startsWith('--min-overall=')) {
      minimumOverall = double.tryParse(args[i].substring(14));
    } else if (!args[i].startsWith('--')) {
      path = args[i];
    }
  }
  final overallMin = minimumOverall ?? minimum;
  final source = loadCoverage(path, excludeGenerated: true);
  final stats = loadCoverage(path, businessOnly: true);
  if (source == null || stats == null) {
    exitCode = 2;
    return;
  }
  print(source.format(prefix: 'Coverage gate (исходный код без *.g.dart)'));
  print(stats.format(prefix: 'Coverage gate (бизнес-логика)'));
  var failed = false;
  if (source.linePercent < overallMin) {
    stderr.writeln(
      'Общее покрытие исходного кода ${source.linePercent.toStringAsFixed(1)}% '
      'ниже порога ${overallMin.toStringAsFixed(1)}%.',
    );
    failed = true;
  }
  if (stats.linePercent < minimum) {
    stderr.writeln(
      'Покрытие бизнес-логики ${stats.linePercent.toStringAsFixed(1)}% '
      'ниже порога ${minimum.toStringAsFixed(1)}%.',
    );
    failed = true;
  }
  if (failed) {
    exitCode = 1;
    return;
  }
  print(
    'Пороги покрытия пройдены: общий исходный код '
    '${source.linePercent.toStringAsFixed(1)}% >= ${overallMin.toStringAsFixed(1)}%, '
    'бизнес-логика ${stats.linePercent.toStringAsFixed(1)}% >= '
    '${minimum.toStringAsFixed(1)}%.',
  );
}
