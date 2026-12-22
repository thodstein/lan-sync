/// Форматирование байтов, длительности и дат для UI.
library;

import 'package:intl/intl.dart';

String formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes Б';
  }
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(1)} КБ';
  }
  final mb = kb / 1024;
  if (mb < 1024) {
    return '${mb.toStringAsFixed(1)} МБ';
  }
  final gb = mb / 1024;
  if (gb < 1024) {
    return '${gb.toStringAsFixed(2)} ГБ';
  }
  return '${(gb / 1024).toStringAsFixed(2)} ТБ';
}

String formatDuration(Duration duration) {
  if (duration.inHours > 0) {
    return '${duration.inHours} ч ${duration.inMinutes % 60} мин';
  }
  if (duration.inMinutes > 0) {
    return '${duration.inMinutes} мин ${duration.inSeconds % 60} с';
  }
  return '${(duration.inMilliseconds / 1000).toStringAsFixed(1)} с';
}

/// Маскирует секрет (токен/ключ) для отображения на экране: оставляет первые
/// и последние 4 символа. Короткие значения скрываются полностью.
String maskSecret(String secret) {
  if (secret.isEmpty) {
    return '';
  }
  if (secret.length <= 10) {
    return '•' * secret.length;
  }
  return '${secret.substring(0, 4)}••••••${secret.substring(secret.length - 4)}';
}

String formatDateTime(DateTime? value) {
  if (value == null) {
    return '—';
  }
  return DateFormat('dd.MM.yyyy HH:mm:ss').format(value.toLocal());
}

String formatTime(DateTime? value) {
  if (value == null) {
    return '—';
  }
  return DateFormat('HH:mm:ss').format(value.toLocal());
}

String formatSpeed(double bytesPerSecond) {
  if (bytesPerSecond <= 0) {
    return '0 МБ/с';
  }
  final mb = bytesPerSecond / (1024 * 1024);
  if (mb >= 0.01) {
    return '${mb.toStringAsFixed(2)} МБ/с';
  }
  final kb = bytesPerSecond / 1024;
  return '${kb.toStringAsFixed(1)} КБ/с';
}
