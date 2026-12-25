// CI-гейт покрытия: бизнес-логика (без lib/ui и *.g.dart) не ниже порога.
// ignore_for_file: avoid_print
import 'dart:io';

import 'coverage_summary.dart';

void main(List<String> args) {
  var path = 'coverage/lcov.info';
  var minimum = 60.0;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--min' && i + 1 < args.length) {
      minimum = double.tryParse(args[++i]) ?? minimum;
    } else if (args[i].startsWith('--min=')) {
      minimum = double.tryParse(args[i].substring(6)) ?? minimum;
    } else if (!args[i].startsWith('--')) {
      path = args[i];
    }
  }
  final stats = loadCoverage(path, businessOnly: true);
  if (stats == null) {
    exitCode = 2;
    return;
  }
  print(stats.format(prefix: 'Coverage gate (бизнес-логика)'));
  if (stats.linePercent < minimum) {
    stderr.writeln(
      'Покрытие бизнес-логики ${stats.linePercent.toStringAsFixed(1)}% '
      'ниже порога ${minimum.toStringAsFixed(1)}%.',
    );
    exitCode = 1;
    return;
  }
  print(
    'Порог покрытия ${minimum.toStringAsFixed(1)}% пройден '
    '(${stats.linePercent.toStringAsFixed(1)}%).',
  );
}
