/// Подписывает `lan-sync-update.json` ключом Ed25519 из переменной окружения
/// `UPDATE_MANIFEST_PRIVATE_KEY` (base64 32-байтного seed, GitHub Actions secret).
///
/// Использование: `dart tool/sign_update_manifest.dart dist/lan-sync-update.json`
///
/// Скрипт проверяет, что ключ соответствует встроенному в приложение
/// публичному ключу, и дописывает поле `signature` (base64 64 байта).
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:lan_sync/core/updates/update_manifest.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln(
      'Использование: dart tool/sign_update_manifest.dart <lan-sync-update.json>',
    );
    exitCode = 64;
    return;
  }
  final rawKey = (Platform.environment['UPDATE_MANIFEST_PRIVATE_KEY'] ?? '')
      .trim();
  if (rawKey.isEmpty) {
    stderr.writeln('Не задана переменная UPDATE_MANIFEST_PRIVATE_KEY');
    exitCode = 2;
    return;
  }
  final List<int> seed;
  try {
    seed = base64Decode(rawKey);
  } catch (_) {
    stderr.writeln('UPDATE_MANIFEST_PRIVATE_KEY не является корректным base64');
    exitCode = 2;
    return;
  }
  if (seed.length != 32) {
    stderr.writeln(
      'UPDATE_MANIFEST_PRIVATE_KEY должен содержать 32 байта seed (получено ${seed.length})',
    );
    exitCode = 2;
    return;
  }
  final file = File(args.first);
  if (!await file.exists()) {
    stderr.writeln('Файл манифеста не найден: ${file.path}');
    exitCode = 66;
    return;
  }
  final Map<String, dynamic> manifest;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      throw const FormatException('Ожидался JSON-объект');
    }
    manifest = Map<String, dynamic>.from(decoded);
  } catch (error) {
    stderr.writeln('Некорректный JSON манифеста: $error');
    exitCode = 65;
    return;
  }
  final ed25519 = Ed25519();
  final keyPair = await ed25519.newKeyPairFromSeed(seed);
  final publicKey = await keyPair.extractPublicKey();
  final publicKeyBase64 = base64Encode(publicKey.bytes);
  if (publicKeyBase64 != updateManifestPublicKeyBase64) {
    stderr.writeln(
      'Публичный ключ из UPDATE_MANIFEST_PRIVATE_KEY не совпадает со встроенным в приложение.',
    );
    exitCode = 1;
    return;
  }
  manifest.remove('signature');
  manifest['keyId'] = updateManifestKeyId;
  final payload = utf8.encode(canonicalUpdateManifestPayload(manifest));
  final signature = await ed25519.sign(payload, keyPair: keyPair);
  manifest['signature'] = base64Encode(signature.bytes);
  await file.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
    flush: true,
  );
  stdout.writeln(
    'Манифест подписан Ed25519 (${file.path}), версия ${manifest['version'] ?? '?'}, сборка ${manifest['build'] ?? '?'}.',
  );
}
