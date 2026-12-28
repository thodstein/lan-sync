/// Opt-in отчётность о сбоях: локальный журнал ошибок Flutter/Dart с
/// экспортом в буфер обмена. Без согласия пользователя ничего не собирается
/// и никуда не отправляется.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';

class CrashReportFile {
  const CrashReportFile({
    required this.path,
    required this.fileName,
    required this.timestamp,
    required this.message,
    required this.sizeBytes,
  });

  final String path;
  final String fileName;
  final DateTime timestamp;
  final String message;
  final int sizeBytes;
}

class CrashReportingService {
  CrashReportingService({
    required AppDatabase db,
    String appVersion = '2.0.0',
    Future<Directory> Function()? reportsDirProvider,
    DateTime Function()? clock,
  }) : _db = db,
       _appVersion = appVersion,
       _reportsDirProvider = reportsDirProvider,
       _clock = clock ?? DateTime.now;

  static const int maxReports = 20;

  final AppDatabase _db;
  final String _appVersion;
  final Future<Directory> Function()? _reportsDirProvider;
  final DateTime Function() _clock;
  bool _initialized = false;
  FlutterExceptionHandler? _previousOnError;
  ErrorCallback? _previousPlatformOnError;

  Future<bool> isEnabled() async =>
      (await _db.getKv(KvKeys.crashReportingEnabled, defaultValue: 'false')) ==
      'true';

  Future<void> setEnabled(bool enabled) async {
    await _db.setKv(KvKeys.crashReportingEnabled, enabled ? 'true' : 'false');
  }

  Future<Directory> reportsDirectory() async {
    if (_reportsDirProvider != null) {
      final dir = await _reportsDirProvider();
      await dir.create(recursive: true);
      return dir;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'crash_reports'));
    await dir.create(recursive: true);
    return dir;
  }

  /// Устанавливает перехватчики ошибок (вызывать один раз при старте).
  void initialize() {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      _previousOnError?.call(details);
      unawaited(
        capture(
          details.exception,
          details.stack ?? StackTrace.current,
          context: details.library ?? 'flutter',
        ),
      );
    };
    _previousPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(capture(error, stack, context: 'platform'));
      final previous = _previousPlatformOnError;
      if (previous != null) {
        return previous(error, stack);
      }
      return false;
    };
  }

  /// Сохраняет отчёт о сбое, если пользователь включил opt-in.
  Future<String?> capture(
    Object error,
    StackTrace stack, {
    String context = 'app',
  }) async {
    try {
      if (!await isEnabled()) {
        return null;
      }
      final now = _clock().toUtc();
      final dir = await reportsDirectory();
      final stamp = now.millisecondsSinceEpoch;
      final payload = <String, dynamic>{
        'timestamp': stamp,
        'appVersion': _appVersion,
        'platform': Platform.operatingSystem,
        'context': context,
        'error': '$error',
        'stack': stack.toString(),
      };
      final file = File(p.join(dir.path, 'crash-$stamp.json'));
      await file.writeAsString(jsonEncode(payload), flush: true);
      await _prune(dir);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> _prune(Directory dir) async {
    try {
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.json')) {
          files.add(entity);
        }
      }
      if (files.length <= maxReports) {
        return;
      }
      files.sort((a, b) => b.path.compareTo(a.path));
      for (var i = maxReports; i < files.length; i++) {
        try {
          await files[i].delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<List<CrashReportFile>> listReports() async {
    final dir = await reportsDirectory();
    final reports = <CrashReportFile>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.json')) {
          continue;
        }
        try {
          final raw = await entity.readAsString();
          final decoded = jsonDecode(raw);
          final map = decoded is Map
              ? Map<String, dynamic>.from(decoded)
              : <String, dynamic>{};
          final stamp = (map['timestamp'] as num?)?.toInt() ?? 0;
          final size = await entity.length();
          reports.add(
            CrashReportFile(
              path: entity.path,
              fileName: p.basename(entity.path),
              timestamp: DateTime.fromMillisecondsSinceEpoch(
                stamp,
                isUtc: true,
              ),
              message: '${map['error'] ?? ''}'.split('\n').first,
              sizeBytes: size,
            ),
          );
        } catch (_) {}
      }
    } catch (_) {}
    reports.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return reports;
  }

  /// Готовит текстовый отчёт для отправки в issue/буфер обмена.
  Future<String> exportReportText(String path) async {
    final raw = await File(path).readAsString();
    Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(raw);
      map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      return raw;
    }
    return <String>[
      '# LAN Sync crash report',
      'App version: ${map['appVersion'] ?? _appVersion}',
      'Platform: ${map['platform'] ?? Platform.operatingSystem}',
      'Context: ${map['context'] ?? ''}',
      'Timestamp (UTC): ${map['timestamp'] ?? ''}',
      '',
      '## Error',
      '${map['error'] ?? ''}',
      '',
      '## Stack trace',
      '${map['stack'] ?? ''}',
    ].join('\n');
  }

  Future<void> deleteReport(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> clearReports() async {
    try {
      final dir = await reportsDirectory();
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }
}
