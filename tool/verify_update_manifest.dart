/// Проверяет Ed25519-подпись манифеста обновления встроенным публичным ключом.
///
/// Использование: `dart tool/verify_update_manifest.dart <lan-sync-update.json>`
library;

import 'dart:convert';
import 'dart:io';

import 'package:lan_sync/core/updates/update_manifest.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln(
      'Использование: dart tool/verify_update_manifest.dart <lan-sync-update.json>',
    );
    exitCode = 64;
    return;
  }
  final file = File(args.first);
  if (!await file.exists()) {
    stderr.writeln('Файл манифеста не найден: ${file.path}');
    exitCode = 66;
    return;
  }
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      throw const FormatException('Ожидался JSON-объект');
    }
    final manifest = Map<String, dynamic>.from(decoded);
    final valid = await verifyUpdateManifestSignature(manifest);
    if (!valid) {
      stderr.writeln('Подпись манифеста НЕДЕЙСТВИТЕЛЬНА: ${file.path}');
      exitCode = 1;
      return;
    }
    stdout.writeln(
      'Подпись манифеста верна: версия ${manifest['version'] ?? '?'}, сборка ${manifest['build'] ?? '?'}.',
    );
  } catch (error) {
    stderr.writeln('Ошибка проверки манифеста: $error');
    exitCode = 65;
  }
}
