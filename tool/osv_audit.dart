// Проверка зависимостей из pubspec.lock по базе уязвимостей OSV (SCA в CI).
//
// Использует публичный OSV API (https://api.osv.dev/v1/querybatch), передавая
// только имена и версии hosted-пакетов pub.dev. Если найдены уязвимости —
// завершается с кодом 1; при сетевой ошибке после ретраев — с кодом 2.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'lockfile.dart';

const String _defaultApi = 'https://api.osv.dev';

class OsvQuery {
  const OsvQuery(this.name, this.version, this.dependency);

  final String name;
  final String version;
  final String dependency;
}

class OsvVulnerability {
  const OsvVulnerability({
    required this.id,
    required this.summary,
    required this.severity,
    required this.aliases,
  });

  final String id;
  final String summary;
  final String severity;
  final List<String> aliases;

  String get displayId {
    if (aliases.isEmpty) {
      return id;
    }
    return '$id (${aliases.join(', ')})';
  }
}

Future<void> main(List<String> args) async {
  final options = parseCliArgs(args);
  final lockPath = options['lock'] ?? 'pubspec.lock';
  final api = (options['api'] ?? _defaultApi).replaceAll(RegExp(r'/+$'), '');
  final timeout = Duration(
    seconds: int.tryParse(options['timeout'] ?? '') ?? 30,
  );
  final lockFile = File(lockPath);
  if (!lockFile.existsSync()) {
    stderr.writeln('OSV audit: не найден $lockPath');
    exitCode = 2;
    return;
  }
  final queries = <OsvQuery>[
    for (final pkg in parseLockfile(lockFile.readAsStringSync()))
      if (pkg.isHosted && pkg.version.isNotEmpty)
        OsvQuery(pkg.name, pkg.version, pkg.dependency),
  ];
  if (queries.isEmpty) {
    stderr.writeln('OSV audit: в lockfile нет hosted-пакетов для проверки');
    exitCode = 2;
    return;
  }

  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'LAN-Sync-OSV-Audit/1.0';
  final findings = <String, Map<String, OsvVulnerability>>{};
  try {
    const batchSize = 200;
    for (var start = 0; start < queries.length; start += batchSize) {
      final batch = queries.sublist(
        start,
        start + batchSize > queries.length ? queries.length : start + batchSize,
      );
      final results = await _queryBatch(client, api, batch, timeout: timeout);
      for (var i = 0; i < batch.length; i++) {
        final raw = i < results.length ? results[i] : null;
        if (raw is! Map) {
          continue;
        }
        final vulns = raw['vulns'];
        if (vulns is! List || vulns.isEmpty) {
          continue;
        }
        final packageKey = '${batch[i].name}@${batch[i].version}';
        final packageFindings = findings.putIfAbsent(
          packageKey,
          () => <String, OsvVulnerability>{},
        );
        for (final item in vulns) {
          if (item is! Map) {
            continue;
          }
          final id = '${item['id'] ?? ''}'.trim();
          if (id.isEmpty) {
            continue;
          }
          if (packageFindings.containsKey(id)) {
            continue;
          }
          packageFindings[id] = OsvVulnerability(
            id: id,
            summary: '${item['summary'] ?? ''}'.trim(),
            severity: _severityOf(item),
            aliases: _aliasesOf(item),
          );
        }
      }
    }
  } on TimeoutException {
    stderr.writeln('OSV audit: тайм-аут запроса к $api');
    exitCode = 2;
    return;
  } on SocketException catch (error) {
    stderr.writeln('OSV audit: сетевая ошибка ($api): ${error.message}');
    exitCode = 2;
    return;
  } on HttpException catch (error) {
    stderr.writeln('OSV audit: ошибка HTTP ($api): ${error.message}');
    exitCode = 2;
    return;
  } finally {
    client.close(force: true);
  }

  final total = findings.values.fold<int>(
    0,
    (sum, vulns) => sum + vulns.length,
  );
  print(
    'OSV audit: проверено ${queries.length} hosted-пакетов через $api, '
    'найдено уязвимостей: $total',
  );
  if (total == 0) {
    print('OSV audit: OK — известных уязвимостей в зависимостях не найдено.');
    return;
  }
  for (final entry in findings.entries) {
    for (final vuln in entry.value.values) {
      final severity = vuln.severity.isEmpty ? '' : ' [${vuln.severity}]';
      stderr.writeln(
        'VULN: ${entry.key}: ${vuln.displayId}$severity ${vuln.summary}',
      );
    }
  }
  stderr.writeln('OSV audit: обнаружено уязвимостей: $total');
  exitCode = 1;
}

String _severityOf(Map<dynamic, dynamic> item) {
  final databaseSpecific = item['database_specific'];
  if (databaseSpecific is Map) {
    final severity = '${databaseSpecific['severity'] ?? ''}'.trim();
    if (severity.isNotEmpty) {
      return severity.toUpperCase();
    }
  }
  final severities = item['severity'];
  if (severities is List) {
    for (final raw in severities) {
      if (raw is Map) {
        final score = '${raw['score'] ?? ''}'.trim();
        if (score.isNotEmpty) {
          return score;
        }
      }
    }
  }
  return '';
}

List<String> _aliasesOf(Map<dynamic, dynamic> item) {
  final raw = item['aliases'];
  if (raw is! List) {
    return const <String>[];
  }
  return <String>[
    for (final alias in raw)
      if ('$alias'.trim().isNotEmpty) '$alias'.trim(),
  ];
}

Future<List<dynamic>> _queryBatch(
  HttpClient client,
  String api,
  List<OsvQuery> batch, {
  required Duration timeout,
}) async {
  final payload = <String, dynamic>{
    'queries': <Map<String, dynamic>>[
      for (final query in batch)
        <String, dynamic>{
          'version': query.version,
          'package': <String, String>{'name': query.name, 'ecosystem': 'Pub'},
        },
    ],
  };
  Object? lastError;
  for (var attempt = 1; attempt <= 3; attempt++) {
    try {
      final request = await client
          .postUrl(Uri.parse('$api/v1/querybatch'))
          .timeout(const Duration(seconds: 15));
      request.headers.contentType = ContentType.json;
      request.headers.set('Accept', 'application/json');
      request.add(utf8.encode(jsonEncode(payload)));
      final response = await request.close().timeout(timeout);
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['results'] is List) {
          return decoded['results'] as List<dynamic>;
        }
        throw const HttpException('некорректный ответ OSV API');
      }
      if (response.statusCode == 429 || response.statusCode >= 500) {
        lastError = HttpException(
          'HTTP ${response.statusCode}: ${body.length > 200 ? body.substring(0, 200) : body}',
        );
      } else {
        throw HttpException(
          'HTTP ${response.statusCode}: ${body.length > 200 ? body.substring(0, 200) : body}',
        );
      }
    } on TimeoutException catch (error) {
      lastError = error;
    } on SocketException catch (error) {
      lastError = error;
    } on HttpException catch (error) {
      if (attempt == 3) {
        rethrow;
      }
      lastError = error;
    }
    if (attempt < 3) {
      await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
    }
  }
  if (lastError is TimeoutException) {
    throw lastError;
  }
  if (lastError is SocketException) {
    throw lastError;
  }
  throw HttpException('$lastError');
}
