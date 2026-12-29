/// Self-Updater: GitHub Releases, Ed25519-подпись манифеста, SHA-256 ассета,
/// атомарная замена Windows-клиента/службы с откатом и Android APK по кнопке
/// (делегирование существующему NativeBridge/UpdateService-контракту).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../core/updates/update_manifest.dart';
import '../../core/utils/native_bridge.dart';
import 'pro_common.dart';

class SelfUpdateException implements Exception {
  const SelfUpdateException(this.message);

  final String message;

  @override
  String toString() => 'SelfUpdateException: $message';
}

enum SelfUpdateChannel { stable, beta }

enum SelfUpdatePlatform { windows, android }

enum SelfUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  installing,
  completed,
  rolledBack,
  error,
}

// ---------------------------------------------------------------------------
// GitHub Releases (reqwest/HTTP контракт)
// ---------------------------------------------------------------------------

class RemoteReleaseAsset {
  const RemoteReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  final String name;
  final String downloadUrl;
  final int size;
}

class RemoteRelease {
  const RemoteRelease({
    required this.tagName,
    required this.prerelease,
    required this.draft,
    required this.assets,
  });

  final String tagName;
  final bool prerelease;
  final bool draft;
  final Map<String, RemoteReleaseAsset> assets;
}

abstract class GitHubReleaseClient {
  Future<RemoteRelease> fetchLatest({
    required String repository,
    required SelfUpdateChannel channel,
  });

  Future<Uint8List> downloadAsset(
    RemoteReleaseAsset asset, {
    required int maxBytes,
  });
}

/// HTTP-клиент GitHub Releases API (аналог reqwest).
class HttpGitHubReleaseClient implements GitHubReleaseClient {
  HttpGitHubReleaseClient({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
    this.manifestAssetName = 'lan-sync-update.json',
    this.apiBase = 'https://api.github.com',
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final Duration timeout;
  final String manifestAssetName;
  final String apiBase;

  Map<String, String> get _headers => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'LAN-Sync-SelfUpdater',
  };

  @override
  Future<RemoteRelease> fetchLatest({
    required String repository,
    required SelfUpdateChannel channel,
  }) async {
    try {
      final uri = channel == SelfUpdateChannel.beta
          ? Uri.parse('$apiBase/repos/$repository/releases?per_page=20')
          : Uri.parse('$apiBase/repos/$repository/releases/latest');
      final response = await _http.get(uri, headers: _headers).timeout(timeout);
      if (response.statusCode == 404) {
        throw const SelfUpdateException('Релизы обновлений не найдены');
      }
      if (response.statusCode != 200) {
        throw SelfUpdateException(
          'GitHub API вернул код ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (channel == SelfUpdateChannel.beta) {
        if (decoded is! List) {
          throw const SelfUpdateException('Некорректный ответ GitHub Releases');
        }
        for (final raw in decoded) {
          if (raw is! Map) {
            continue;
          }
          final release = _parseRelease(Map<String, dynamic>.from(raw));
          if (release.draft) {
            continue;
          }
          if (release.assets.containsKey(manifestAssetName)) {
            return release;
          }
        }
        throw const SelfUpdateException(
          'На beta-канале нет релизов с манифестом обновления',
        );
      }
      if (decoded is! Map) {
        throw const SelfUpdateException('Некорректный ответ GitHub Releases');
      }
      final release = _parseRelease(Map<String, dynamic>.from(decoded));
      if (release.draft || release.prerelease) {
        throw const SelfUpdateException(
          'Стабильный канал не принимает pre-release/draft',
        );
      }
      return release;
    } on SelfUpdateException {
      rethrow;
    } on TimeoutException {
      throw const SelfUpdateException('Тайм-аут GitHub Releases API');
    } catch (error) {
      throw SelfUpdateException('Не удалось получить релиз GitHub: $error');
    }
  }

  RemoteRelease _parseRelease(Map<String, dynamic> json) {
    final assets = <String, RemoteReleaseAsset>{};
    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is! Map) {
          continue;
        }
        final map = Map<String, dynamic>.from(item);
        final name = '${map['name'] ?? ''}'.trim();
        final url = '${map['browser_download_url'] ?? ''}'.trim();
        if (name.isEmpty || !url.startsWith('https://')) {
          continue;
        }
        assets[name] = RemoteReleaseAsset(
          name: name,
          downloadUrl: url,
          size: (map['size'] as num?)?.toInt() ?? 0,
        );
      }
    }
    return RemoteRelease(
      tagName: '${json['tag_name'] ?? ''}',
      prerelease: json['prerelease'] == true,
      draft: json['draft'] == true,
      assets: Map<String, RemoteReleaseAsset>.unmodifiable(assets),
    );
  }

  @override
  Future<Uint8List> downloadAsset(
    RemoteReleaseAsset asset, {
    required int maxBytes,
  }) async {
    final url = asset.downloadUrl.trim();
    if (!url.startsWith('https://')) {
      throw const SelfUpdateException('Некорректный URL ассета обновления');
    }
    try {
      final response = await _http
          .get(Uri.parse(url), headers: _headers)
          .timeout(timeout);
      if (response.statusCode != 200) {
        throw SelfUpdateException(
          'Не удалось скачать ассет (код ${response.statusCode})',
        );
      }
      final bytes = response.bodyBytes;
      if (bytes.length > maxBytes) {
        throw const SelfUpdateException('Ассет обновления превышает лимит');
      }
      return Uint8List.fromList(bytes);
    } on SelfUpdateException {
      rethrow;
    } on TimeoutException {
      throw const SelfUpdateException('Тайм-аут скачивания обновления');
    } catch (error) {
      throw SelfUpdateException('Ошибка скачивания обновления: $error');
    }
  }
}

// ---------------------------------------------------------------------------
// Манифест и проверка Ed25519
// ---------------------------------------------------------------------------

class SelfUpdateAsset {
  const SelfUpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    required this.sha256,
  });

  final String name;
  final String downloadUrl;
  final int size;
  final String sha256;
}

class SelfUpdateManifest {
  const SelfUpdateManifest({
    required this.version,
    required this.build,
    required this.notes,
    required this.channel,
    required this.rolloutPercent,
    required this.keyId,
    required this.signature,
    this.windowsAsset,
    this.androidAsset,
  });

  final String version;
  final int build;
  final String notes;
  final SelfUpdateChannel channel;
  final int rolloutPercent;
  final String keyId;
  final String signature;
  final SelfUpdateAsset? windowsAsset;
  final SelfUpdateAsset? androidAsset;

  SelfUpdateAsset? assetFor(SelfUpdatePlatform platform) =>
      platform == SelfUpdatePlatform.android ? androidAsset : windowsAsset;

  /// Детерминированный бакет staged rollout (0..99).
  static int rolloutBucket(String deviceId, String version, int build) {
    final digest = crypto.sha256.convert(
      utf8.encode('$deviceId|$version|$build'),
    );
    final bytes = digest.bytes;
    final value =
        ((bytes[0] & 0xFF) << 24) |
        ((bytes[1] & 0xFF) << 16) |
        ((bytes[2] & 0xFF) << 8) |
        (bytes[3] & 0xFF);
    return value % 100;
  }

  bool isEligibleForRollout(String deviceId) {
    if (rolloutPercent >= 100) {
      return true;
    }
    if (rolloutPercent <= 0) {
      return false;
    }
    return rolloutBucket(deviceId, version, build) < rolloutPercent;
  }

  static SelfUpdateManifest parse(
    Map<String, dynamic> manifest, {
    required String repository,
    Map<String, RemoteReleaseAsset> releaseAssets =
        const <String, RemoteReleaseAsset>{},
  }) {
    final version = '${manifest['version'] ?? ''}'.trim();
    if (version.isEmpty ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,39}$').hasMatch(version) ||
        version.contains('..')) {
      throw const SelfUpdateException('Некорректная версия в манифесте');
    }
    final build = (manifest['build'] as num?)?.toInt() ?? 0;
    final notes = '${manifest['notes'] ?? ''}'.trim();
    final channel = '${manifest['channel'] ?? 'stable'}'.trim() == 'beta'
        ? SelfUpdateChannel.beta
        : SelfUpdateChannel.stable;
    var rolloutPercent = 100;
    final rawRollout = manifest['rollout'];
    if (rawRollout is Map) {
      final percent = (rawRollout['percent'] as num?)?.toInt();
      if (percent != null) {
        if (percent < 0 || percent > 100) {
          throw const SelfUpdateException('Некорректный процент rollout');
        }
        rolloutPercent = percent;
      }
    } else if (rawRollout is num) {
      final percent = rawRollout.toInt();
      if (percent < 0 || percent > 100) {
        throw const SelfUpdateException('Некорректный процент rollout');
      }
      rolloutPercent = percent;
    }
    final rawSignature = '${manifest['signature'] ?? ''}'.trim();
    if (rawSignature.isEmpty) {
      throw const SelfUpdateException('Манифест обновления не подписан');
    }
    final keyId = '${manifest['keyId'] ?? 'v1'}'.trim();

    SelfUpdateAsset? parseAsset(String key) {
      final rawAssets = manifest['assets'];
      if (rawAssets is! Map) {
        return null;
      }
      final raw = rawAssets[key];
      if (raw is! Map) {
        return null;
      }
      final item = Map<String, dynamic>.from(raw);
      final name = '${item['name'] ?? ''}'.trim();
      if (name.isEmpty ||
          !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$').hasMatch(name) ||
          name.contains('..')) {
        throw SelfUpdateException('Некорректное имя ассета $key');
      }
      final sha256Hex = '${item['sha256'] ?? ''}'.trim().toLowerCase();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256Hex)) {
        throw SelfUpdateException('Некорректный SHA-256 ассета $key');
      }
      var url = '${item['url'] ?? ''}'.trim();
      if (url.isEmpty) {
        url = releaseAssets[name]?.downloadUrl ?? '';
      }
      if (url.isEmpty) {
        url =
            'https://github.com/$repository/releases/download/v$version/$name';
      }
      if (!url.startsWith('https://')) {
        throw SelfUpdateException('Некорректный URL ассета $key');
      }
      final size =
          (item['size'] as num?)?.toInt() ?? releaseAssets[name]?.size ?? 0;
      return SelfUpdateAsset(
        name: name,
        downloadUrl: url,
        size: size < 0 ? 0 : size,
        sha256: sha256Hex,
      );
    }

    return SelfUpdateManifest(
      version: version,
      build: build,
      notes: notes,
      channel: channel,
      rolloutPercent: rolloutPercent,
      keyId: keyId,
      signature: rawSignature,
      windowsAsset: parseAsset('windows'),
      androidAsset: parseAsset('android'),
    );
  }
}

// ---------------------------------------------------------------------------
// Атомарная файловая замена Windows (self_replace контракт) и откат
// ---------------------------------------------------------------------------

abstract class AtomicFs {
  Future<void> createDirectory(String path);

  Future<bool> exists(String path);

  Future<void> writeFile(String path, List<int> bytes);

  Future<List<int>> readFile(String path);

  Future<void> rename(String from, String to);

  Future<void> delete(String path);

  Future<void> deleteRecursive(String path);
}

class IoAtomicFs implements AtomicFs {
  const IoAtomicFs();

  @override
  Future<void> createDirectory(String path) async {
    await Directory(path).create(recursive: true);
  }

  @override
  Future<bool> exists(String path) async {
    return await File(path).exists() || await Directory(path).exists();
  }

  @override
  Future<void> writeFile(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<List<int>> readFile(String path) async {
    return File(path).readAsBytes();
  }

  @override
  Future<void> rename(String from, String to) async {
    final target = File(to);
    await target.parent.create(recursive: true);
    if (await target.exists()) {
      await target.delete();
    }
    await File(from).rename(to);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
      return;
    }
    final dir = Directory(path);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  @override
  Future<void> deleteRecursive(String path) async {
    final dir = Directory(path);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
      return;
    }
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

abstract class UpdateArchiveExtractor {
  Map<String, List<int>> extract(List<int> archiveBytes);
}

/// Безопасная распаковка ZIP (защита от path traversal/zip slip).
class ZipUpdateArchiveExtractor implements UpdateArchiveExtractor {
  const ZipUpdateArchiveExtractor();

  static const int maxEntries = 2000;
  static const int maxTotalBytes = 512 * 1024 * 1024;

  @override
  Map<String, List<int>> extract(List<int> archiveBytes) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(archiveBytes);
    } catch (_) {
      throw const SelfUpdateException('Некорректный ZIP-архив обновления');
    }
    final files = <String, List<int>>{};
    var total = 0;
    for (final file in archive.files) {
      if (!file.isFile) {
        continue;
      }
      final safeName = normalizeUpdateEntryPath(file.name);
      if (safeName == null) {
        throw SelfUpdateException(
          'Небезопасный путь в архиве обновления: ${file.name}',
        );
      }
      if (files.length >= maxEntries) {
        throw const SelfUpdateException('Слишком много файлов в архиве');
      }
      final content = file.content;
      total += content.length;
      if (total > maxTotalBytes) {
        throw const SelfUpdateException('Архив обновления превышает лимит');
      }
      files[safeName] = List<int>.unmodifiable(content);
    }
    if (files.isEmpty) {
      throw const SelfUpdateException('Архив обновления пуст');
    }
    return files;
  }
}

/// Нормализует относительный путь внутри архива; `null` — небезопасный путь.
String? normalizeUpdateEntryPath(String raw) {
  var value = raw.replaceAll('\\', '/').trim();
  while (value.startsWith('./')) {
    value = value.substring(2);
  }
  if (value.isEmpty ||
      value.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(value)) {
    return null;
  }
  final segments = value.split('/');
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      return null;
    }
  }
  return segments.join('/');
}

class SelfReplaceResult {
  const SelfReplaceResult({
    required this.success,
    required this.rolledBack,
    required this.recovered,
    required this.version,
    required this.filesWritten,
    this.error,
  });

  final bool success;
  final bool rolledBack;
  final bool recovered;
  final String version;
  final int filesWritten;
  final String? error;
}

class _ReplaceJournal {
  const _ReplaceJournal({
    required this.stage,
    required this.version,
    required this.installDir,
    required this.backupDir,
    required this.stagingDir,
    required this.files,
    required this.existed,
    required this.updatedAt,
  });

  final String stage;
  final String version;
  final String installDir;
  final String backupDir;
  final String stagingDir;
  final List<String> files;
  final List<String> existed;
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'stage': stage,
    'version': version,
    'installDir': installDir,
    'backupDir': backupDir,
    'stagingDir': stagingDir,
    'files': files,
    'existed': existed,
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
  };

  static _ReplaceJournal? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final map = Map<String, dynamic>.from(decoded);
      List<String> stringList(dynamic value) {
        if (value is! List) {
          return const <String>[];
        }
        return value.map((item) => '$item').toList(growable: false);
      }

      final stage = '${map['stage'] ?? ''}';
      final installDir = '${map['installDir'] ?? ''}';
      if (stage.isEmpty || installDir.isEmpty) {
        return null;
      }
      return _ReplaceJournal(
        stage: stage,
        version: '${map['version'] ?? ''}',
        installDir: installDir,
        backupDir: '${map['backupDir'] ?? ''}',
        stagingDir: '${map['stagingDir'] ?? ''}',
        files: stringList(map['files']),
        existed: stringList(map['existed']),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (map['updatedAt'] as num?)?.toInt() ?? 0,
          isUtc: true,
        ),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Атомарная замена файлов Windows с журналом и откатом (self_replace).
class WindowsAtomicReplacer {
  WindowsAtomicReplacer({
    required AtomicFs fs,
    required ProKvStore kvStore,
    DateTime Function()? clock,
  }) : _fs = fs,
       _kv = kvStore,
       _clock = clock ?? DateTime.now;

  static const String journalKey = 'v2_pro_self_updater_journal_v1';

  final AtomicFs _fs;
  final ProKvStore _kv;
  final DateTime Function() _clock;

  Future<SelfReplaceResult> apply({
    required Map<String, List<int>> files,
    required String installDir,
    required String backupDir,
    required String stagingDir,
    required String version,
  }) async {
    if (files.isEmpty) {
      return SelfReplaceResult(
        success: false,
        rolledBack: false,
        recovered: false,
        version: version,
        filesWritten: 0,
        error: 'Нет файлов для замены',
      );
    }
    final normalizedInstall = _trimDir(installDir);
    final normalizedBackup = _trimDir(backupDir);
    final normalizedStaging = _trimDir(stagingDir);
    if (normalizedInstall.isEmpty ||
        normalizedBackup.isEmpty ||
        normalizedStaging.isEmpty) {
      return SelfReplaceResult(
        success: false,
        rolledBack: false,
        recovered: false,
        version: version,
        filesWritten: 0,
        error: 'Не заданы каталоги установки/резервной копии/подготовки',
      );
    }
    final entries = <String, List<int>>{};
    for (final entry in files.entries) {
      final safe = normalizeUpdateEntryPath(entry.key);
      if (safe == null) {
        return SelfReplaceResult(
          success: false,
          rolledBack: false,
          recovered: false,
          version: version,
          filesWritten: 0,
          error: 'Небезопасный путь файла: ${entry.key}',
        );
      }
      entries[safe] = entry.value;
    }
    final names = entries.keys.toList(growable: false);
    try {
      await _fs.deleteRecursive(normalizedStaging);
      for (final name in names) {
        await _fs.writeFile('$normalizedStaging/$name', entries[name]!);
      }
    } catch (error) {
      await _safeDeleteRecursive(normalizedStaging);
      return SelfReplaceResult(
        success: false,
        rolledBack: false,
        recovered: false,
        version: version,
        filesWritten: 0,
        error: 'Не удалось подготовить файлы: $error',
      );
    }
    final existed = <String>[];
    try {
      await _fs.deleteRecursive(normalizedBackup);
      for (final name in names) {
        final target = '$normalizedInstall/$name';
        if (await _fs.exists(target)) {
          existed.add(name);
          final bytes = await _fs.readFile(target);
          await _fs.writeFile('$normalizedBackup/$name', bytes);
        }
      }
    } catch (error) {
      await _safeDeleteRecursive(normalizedStaging);
      return SelfReplaceResult(
        success: false,
        rolledBack: false,
        recovered: false,
        version: version,
        filesWritten: 0,
        error: 'Не удалось создать резервную копию: $error',
      );
    }
    final journal = _ReplaceJournal(
      stage: 'replacing',
      version: version,
      installDir: normalizedInstall,
      backupDir: normalizedBackup,
      stagingDir: normalizedStaging,
      files: names,
      existed: existed,
      updatedAt: _clock().toUtc(),
    );
    await _saveJournal(journal);
    try {
      for (final name in names) {
        await _fs.rename(
          '$normalizedStaging/$name',
          '$normalizedInstall/$name',
        );
      }
    } catch (error) {
      final rollbackErrors = await _restoreFromJournal(journal);
      await _safeDeleteRecursive(normalizedStaging);
      await _saveJournal(
        _ReplaceJournal(
          stage: 'rolled_back',
          version: journal.version,
          installDir: journal.installDir,
          backupDir: journal.backupDir,
          stagingDir: journal.stagingDir,
          files: journal.files,
          existed: journal.existed,
          updatedAt: _clock().toUtc(),
        ),
      );
      return SelfReplaceResult(
        success: false,
        rolledBack: rollbackErrors.isEmpty,
        recovered: false,
        version: version,
        filesWritten: 0,
        error: rollbackErrors.isEmpty
            ? 'Ошибка замены: $error (выполнен откат)'
            : 'Ошибка замены: $error; ошибки отката: ${rollbackErrors.join('; ')}',
      );
    }
    await _saveJournal(
      _ReplaceJournal(
        stage: 'completed',
        version: journal.version,
        installDir: journal.installDir,
        backupDir: journal.backupDir,
        stagingDir: journal.stagingDir,
        files: journal.files,
        existed: journal.existed,
        updatedAt: _clock().toUtc(),
      ),
    );
    await _safeDeleteRecursive(normalizedStaging);
    return SelfReplaceResult(
      success: true,
      rolledBack: false,
      recovered: false,
      version: version,
      filesWritten: names.length,
    );
  }

  /// Откат последней успешной замены (или прерванной транзакции).
  Future<SelfReplaceResult> rollbackLastUpdate() async {
    final journal = await _loadJournal();
    if (journal == null) {
      return const SelfReplaceResult(
        success: false,
        rolledBack: false,
        recovered: false,
        version: '',
        filesWritten: 0,
        error: 'Нет журнала для отката',
      );
    }
    final errors = await _restoreFromJournal(journal);
    await _safeDeleteRecursive(journal.stagingDir);
    await _saveJournal(
      _ReplaceJournal(
        stage: 'rolled_back',
        version: journal.version,
        installDir: journal.installDir,
        backupDir: journal.backupDir,
        stagingDir: journal.stagingDir,
        files: journal.files,
        existed: journal.existed,
        updatedAt: _clock().toUtc(),
      ),
    );
    return SelfReplaceResult(
      success: errors.isEmpty,
      rolledBack: errors.isEmpty,
      recovered: false,
      version: journal.version,
      filesWritten: errors.isEmpty ? journal.files.length : 0,
      error: errors.isEmpty ? null : errors.join('; '),
    );
  }

  /// Восстановление после аварийного завершения/перезапуска.
  Future<SelfReplaceResult?> recoverIfNeeded() async {
    final journal = await _loadJournal();
    if (journal == null) {
      return null;
    }
    if (journal.stage == 'completed' || journal.stage == 'rolled_back') {
      return null;
    }
    final errors = <String>[];
    if (journal.stage == 'replacing' || journal.stage == 'backing_up') {
      errors.addAll(await _restoreFromJournal(journal));
    }
    await _safeDeleteRecursive(journal.stagingDir);
    await _saveJournal(
      _ReplaceJournal(
        stage: 'rolled_back',
        version: journal.version,
        installDir: journal.installDir,
        backupDir: journal.backupDir,
        stagingDir: journal.stagingDir,
        files: journal.files,
        existed: journal.existed,
        updatedAt: _clock().toUtc(),
      ),
    );
    return SelfReplaceResult(
      success: errors.isEmpty,
      rolledBack: true,
      recovered: true,
      version: journal.version,
      filesWritten: errors.isEmpty ? journal.files.length : 0,
      error: errors.isEmpty ? null : errors.join('; '),
    );
  }

  Future<List<String>> _restoreFromJournal(_ReplaceJournal journal) async {
    final errors = <String>[];
    for (final name in journal.files) {
      final target = '${journal.installDir}/$name';
      try {
        if (journal.existed.contains(name)) {
          final backup = '${journal.backupDir}/$name';
          if (!await _fs.exists(backup)) {
            errors.add('Нет резервной копии $name');
            continue;
          }
          final bytes = await _fs.readFile(backup);
          await _fs.writeFile(target, bytes);
        } else if (await _fs.exists(target)) {
          await _fs.delete(target);
        }
      } catch (error) {
        errors.add('$name: $error');
      }
    }
    return errors;
  }

  Future<void> _saveJournal(_ReplaceJournal journal) async {
    try {
      await _kv.write(journalKey, jsonEncode(journal.toJson()));
    } catch (_) {
      // Журнал не критичен для уже выполненных шагов.
    }
  }

  Future<_ReplaceJournal?> _loadJournal() async {
    try {
      return _ReplaceJournal.tryParse(await _kv.read(journalKey));
    } catch (_) {
      return null;
    }
  }

  Future<void> _safeDeleteRecursive(String path) async {
    try {
      await _fs.deleteRecursive(path);
    } catch (_) {
      // Каталог мог отсутствовать.
    }
  }

  static String _trimDir(String value) {
    var result = value.trim().replaceAll('\\', '/');
    while (result.length > 1 && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}

// ---------------------------------------------------------------------------
// Android APK, файловый писатель, перезапуск
// ---------------------------------------------------------------------------

class AndroidInstallResult {
  const AndroidInstallResult({
    required this.ok,
    required this.status,
    this.message,
  });

  final bool ok;
  final String status;
  final String? message;
}

abstract class AndroidApkInstaller {
  Future<AndroidInstallResult> install(
    String path, {
    required String expectedSha256,
  });
}

/// Делегирует установку существующему контракту NativeBridge/UpdateService
/// (FileProvider + системный установщик APK).
class PlatformAndroidApkInstaller implements AndroidApkInstaller {
  const PlatformAndroidApkInstaller();

  @override
  Future<AndroidInstallResult> install(
    String path, {
    required String expectedSha256,
  }) async {
    final file = File(path);
    if (!await file.exists()) {
      return const AndroidInstallResult(
        ok: false,
        status: 'missing',
        message: 'APK-файл не найден',
      );
    }
    final digest = await crypto.sha256.bind(file.openRead()).first;
    if (digest.toString().toLowerCase() != expectedSha256.toLowerCase()) {
      return const AndroidInstallResult(
        ok: false,
        status: 'sha256_mismatch',
        message: 'SHA-256 APK не совпадает перед установкой',
      );
    }
    final signatureOk = await NativeBridge.verifyApkSignature(path);
    if (!signatureOk) {
      return const AndroidInstallResult(
        ok: false,
        status: 'signature_invalid',
        message: 'APK подписан другим сертификатом',
      );
    }
    final status = await NativeBridge.installApk(path);
    if (status == 'started') {
      return const AndroidInstallResult(
        ok: true,
        status: 'started',
        message: 'Системный установщик APK запущен',
      );
    }
    return AndroidInstallResult(
      ok: false,
      status: status,
      message: 'Установщик APK вернул статус: $status',
    );
  }
}

abstract class StagedFileWriter {
  Future<String> writeTempFile(String name, List<int> bytes);
}

class IoStagedFileWriter implements StagedFileWriter {
  IoStagedFileWriter({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider;

  final Future<Directory> Function()? _directoryProvider;

  @override
  Future<String> writeTempFile(String name, List<int> bytes) async {
    final safeName = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final dir =
        await _directoryProvider?.call() ??
        Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}lan_sync_self_updates',
        );
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$safeName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }
}

abstract class SelfRestartLauncher {
  Future<void> restart();
}

/// Перезапуск приложения после подмены бинарника (нативный self_replace).
class PlatformSelfRestartLauncher implements SelfRestartLauncher {
  PlatformSelfRestartLauncher({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/self_updater');

  final MethodChannel _channel;

  @override
  Future<void> restart() async {
    try {
      await _channel.invokeMethod<void>('restartApplication');
    } on MissingPluginException {
      throw const SelfUpdateException('Перезапуск приложения недоступен');
    } on PlatformException catch (error) {
      throw SelfUpdateException(
        'Не удалось перезапустить приложение: ${error.message ?? error.code}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Сервис
// ---------------------------------------------------------------------------

class SelfUpdaterConfig {
  const SelfUpdaterConfig({
    this.repository = 'thodstein/lan-sync',
    this.channel = SelfUpdateChannel.stable,
    this.platform = SelfUpdatePlatform.windows,
    this.manifestPublicKey,
    this.maxManifestBytes = 512 * 1024,
    this.maxAssetBytes = 256 * 1024 * 1024,
    this.windowsInstallDir = '',
    this.windowsBackupDir = '',
    this.windowsStagingDir = '',
    this.requestTimeout = const Duration(seconds: 20),
  });

  final String repository;
  final SelfUpdateChannel channel;
  final SelfUpdatePlatform platform;
  final String? manifestPublicKey;
  final int maxManifestBytes;
  final int maxAssetBytes;
  final String windowsInstallDir;
  final String windowsBackupDir;
  final String windowsStagingDir;
  final Duration requestTimeout;
}

class SelfUpdaterState {
  const SelfUpdaterState({
    this.phase = SelfUpdatePhase.idle,
    this.manifest,
    this.asset,
    this.message = '',
    this.error,
    this.progress = 0,
    this.downloadedBytes,
    this.updatedAt,
  });

  final SelfUpdatePhase phase;
  final SelfUpdateManifest? manifest;
  final SelfUpdateAsset? asset;
  final String message;
  final String? error;
  final double progress;
  final int? downloadedBytes;
  final DateTime? updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'phase': phase.name,
    'version': manifest?.version,
    'build': manifest?.build,
    'asset': asset?.name,
    'message': message,
    'error': error,
    'progress': progress,
    'downloadedBytes': downloadedBytes,
    'updatedAt': updatedAt?.toUtc().millisecondsSinceEpoch,
  };
}

enum SelfUpdateCheckStatus { available, upToDate, rolloutSkipped, error }

class SelfUpdateCheckResult {
  const SelfUpdateCheckResult({
    required this.status,
    required this.message,
    this.manifest,
    this.asset,
    this.error,
  });

  final SelfUpdateCheckStatus status;
  final String message;
  final SelfUpdateManifest? manifest;
  final SelfUpdateAsset? asset;
  final String? error;

  bool get hasUpdate => status == SelfUpdateCheckStatus.available;
}

class SelfUpdateOperationResult {
  const SelfUpdateOperationResult({
    required this.success,
    required this.phase,
    required this.message,
    this.error,
    this.rolledBack = false,
    this.restarted = false,
    this.recovered = false,
    this.filesWritten = 0,
    this.path,
    this.manifest,
  });

  final bool success;
  final SelfUpdatePhase phase;
  final String message;
  final String? error;
  final bool rolledBack;
  final bool restarted;
  final bool recovered;
  final int filesWritten;
  final String? path;
  final SelfUpdateManifest? manifest;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'success': success,
    'phase': phase.name,
    'message': message,
    'error': error,
    'rolledBack': rolledBack,
    'restarted': restarted,
    'recovered': recovered,
    'filesWritten': filesWritten,
    'path': path,
    'version': manifest?.version,
  };
}

/// Self-Updater (GitHub Releases, Ed25519, SHA-256, атомарная замена, откат).
class SelfUpdaterService implements ProModule {
  SelfUpdaterService({
    required GitHubReleaseClient releaseClient,
    required ProKvStore kvStore,
    required AtomicFs fs,
    AndroidApkInstaller? apkInstaller,
    StagedFileWriter? fileWriter,
    SelfRestartLauncher? restartLauncher,
    UpdateArchiveExtractor? archiveExtractor,
    this.config = const SelfUpdaterConfig(),
    DateTime Function()? clock,
  }) : _releaseClient = releaseClient,
       _kv = kvStore,
       _apkInstaller = apkInstaller ?? const PlatformAndroidApkInstaller(),
       _fileWriter = fileWriter ?? IoStagedFileWriter(),
       _restartLauncher = restartLauncher ?? PlatformSelfRestartLauncher(),
       _extractor = archiveExtractor ?? const ZipUpdateArchiveExtractor(),
       _clock = clock ?? DateTime.now {
    _replacer = WindowsAtomicReplacer(fs: fs, kvStore: kvStore, clock: _clock);
  }

  static const String channelKvKey = 'v2_pro_self_updater_channel_v1';
  static const String manifestAssetName = 'lan-sync-update.json';

  final GitHubReleaseClient _releaseClient;
  final ProKvStore _kv;
  final AndroidApkInstaller _apkInstaller;
  final StagedFileWriter _fileWriter;
  final SelfRestartLauncher _restartLauncher;
  final UpdateArchiveExtractor _extractor;
  final SelfUpdaterConfig config;
  final DateTime Function() _clock;
  late final WindowsAtomicReplacer _replacer;

  final StreamController<SelfUpdaterState> _stateController =
      StreamController<SelfUpdaterState>.broadcast();
  SelfUpdaterState _state = const SelfUpdaterState();
  SelfUpdateManifest? _latestManifest;
  SelfUpdateAsset? _latestAsset;
  List<int>? _downloadedBytes;
  bool _active = false;
  bool _panicLocked = false;
  String? _lastError;

  @override
  ProModuleId get moduleId => ProModuleId.selfUpdater;

  @override
  bool get isRunning => _active;

  bool get isPanicLocked => _panicLocked;

  SelfUpdaterState get state => _state;

  Stream<SelfUpdaterState> get stateStream => _stateController.stream;

  SelfUpdateManifest? get latestManifest => _latestManifest;

  SelfUpdateAsset? get latestAsset => _latestAsset;

  int? get downloadedBytesCount => _downloadedBytes?.length;

  String? get lastError => _lastError;

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const SelfUpdateException('Self-Updater заблокирован Panic Lock');
    }
    _active = true;
  }

  @override
  Future<void> stop() async {
    _active = false;
  }

  Future<SelfUpdateChannel> currentChannel() async {
    try {
      final raw = (await _kv.read(channelKvKey) ?? '').trim();
      if (raw == 'beta') {
        return SelfUpdateChannel.beta;
      }
      if (raw == 'stable') {
        return SelfUpdateChannel.stable;
      }
    } catch (_) {
      // Используем канал из конфигурации.
    }
    return config.channel;
  }

  Future<void> setChannel(SelfUpdateChannel channel) async {
    await _kv.write(
      channelKvKey,
      channel == SelfUpdateChannel.beta ? 'beta' : 'stable',
    );
  }

  void _emit(SelfUpdaterState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void _failPhase(
    String message, {
    SelfUpdatePhase phase = SelfUpdatePhase.error,
  }) {
    _lastError = message;
    _emit(
      SelfUpdaterState(
        phase: phase,
        manifest: _latestManifest,
        asset: _latestAsset,
        message: message,
        error: message,
        updatedAt: _clock().toUtc(),
      ),
    );
  }

  Future<SelfUpdateCheckResult> checkForUpdate({
    required String currentVersion,
    required int currentBuild,
    String? deviceId,
  }) async {
    if (_panicLocked) {
      return const SelfUpdateCheckResult(
        status: SelfUpdateCheckStatus.error,
        message: 'Self-Updater заблокирован Panic Lock',
        error: 'panic_locked',
      );
    }
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.checking,
        message: 'Проверка обновлений GitHub Releases…',
        updatedAt: _clock().toUtc(),
      ),
    );
    try {
      final channel = await currentChannel();
      final release = await _releaseClient
          .fetchLatest(repository: config.repository, channel: channel)
          .timeout(config.requestTimeout);
      if (release.draft) {
        throw const SelfUpdateException('Релиз помечен как черновик');
      }
      if (channel == SelfUpdateChannel.stable && release.prerelease) {
        throw const SelfUpdateException(
          'Стабильный канал не принимает pre-release',
        );
      }
      final manifestAsset = release.assets[manifestAssetName];
      if (manifestAsset == null) {
        throw const SelfUpdateException(
          'В релизе отсутствует $manifestAssetName',
        );
      }
      if (manifestAsset.size > config.maxManifestBytes) {
        throw const SelfUpdateException('Манифест обновления слишком большой');
      }
      final manifestBytes = await _releaseClient
          .downloadAsset(manifestAsset, maxBytes: config.maxManifestBytes)
          .timeout(config.requestTimeout);
      dynamic decodedManifest;
      try {
        decodedManifest = jsonDecode(utf8.decode(manifestBytes));
      } catch (_) {
        throw const SelfUpdateException('Некорректный JSON манифеста');
      }
      if (decodedManifest is! Map) {
        throw const SelfUpdateException(
          'Манифест обновления не является объектом',
        );
      }
      final manifestMap = Map<String, dynamic>.from(decodedManifest);
      final rawSignature = manifestMap['signature'];
      if (rawSignature is! String || rawSignature.trim().isEmpty) {
        throw const SelfUpdateException(
          'Манифест обновления не подписан Ed25519',
        );
      }
      final signatureValid = await verifyUpdateManifestSignature(
        manifestMap,
        publicKeyBase64: config.manifestPublicKey,
      );
      if (!signatureValid) {
        throw const SelfUpdateException(
          'Недействительная Ed25519-подпись манифеста',
        );
      }
      final manifest = SelfUpdateManifest.parse(
        manifestMap,
        repository: config.repository,
        releaseAssets: release.assets,
      );
      if (channel == SelfUpdateChannel.stable &&
          manifest.channel == SelfUpdateChannel.beta) {
        throw const SelfUpdateException(
          'Beta-манифест отклонён на стабильном канале',
        );
      }
      final isNewer =
          manifest.build > currentBuild ||
          (manifest.build == 0 && manifest.version != currentVersion);
      if (!isNewer) {
        final result = SelfUpdateCheckResult(
          status: SelfUpdateCheckStatus.upToDate,
          message: 'Установлена последняя версия v$currentVersion',
          manifest: manifest,
        );
        _emit(
          SelfUpdaterState(
            phase: SelfUpdatePhase.upToDate,
            manifest: manifest,
            message: result.message,
            updatedAt: _clock().toUtc(),
          ),
        );
        return result;
      }
      final effectiveDevice = (deviceId ?? 'local-device').trim();
      if (!manifest.isEligibleForRollout(effectiveDevice)) {
        final result = SelfUpdateCheckResult(
          status: SelfUpdateCheckStatus.rolloutSkipped,
          message:
              'Версия v${manifest.version} пока не входит в staged rollout '
              '(${manifest.rolloutPercent}%)',
          manifest: manifest,
        );
        _emit(
          SelfUpdaterState(
            phase: SelfUpdatePhase.idle,
            manifest: manifest,
            message: result.message,
            updatedAt: _clock().toUtc(),
          ),
        );
        return result;
      }
      final asset = manifest.assetFor(config.platform);
      if (asset == null) {
        throw SelfUpdateException(
          'В релизе нет сборки для ${config.platform.name}',
        );
      }
      _latestManifest = manifest;
      _latestAsset = asset;
      _downloadedBytes = null;
      final message =
          'Доступно обновление v${manifest.version} (сборка ${manifest.build})';
      _emit(
        SelfUpdaterState(
          phase: SelfUpdatePhase.available,
          manifest: manifest,
          asset: asset,
          message: message,
          updatedAt: _clock().toUtc(),
        ),
      );
      return SelfUpdateCheckResult(
        status: SelfUpdateCheckStatus.available,
        message: message,
        manifest: manifest,
        asset: asset,
      );
    } on SelfUpdateException catch (error) {
      _failPhase(error.message);
      return SelfUpdateCheckResult(
        status: SelfUpdateCheckStatus.error,
        message: error.message,
        error: error.message,
      );
    } catch (error) {
      final message = 'Не удалось проверить обновление: $error';
      _failPhase(message);
      return SelfUpdateCheckResult(
        status: SelfUpdateCheckStatus.error,
        message: message,
        error: '$error',
      );
    }
  }

  Future<SelfUpdateOperationResult> downloadAndVerify() async {
    if (_panicLocked) {
      return const SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: 'Self-Updater заблокирован Panic Lock',
        error: 'panic_locked',
      );
    }
    final manifest = _latestManifest;
    final asset = _latestAsset;
    if (manifest == null || asset == null) {
      return const SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: 'Сначала проверьте наличие обновления',
        error: 'no_update',
      );
    }
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.downloading,
        manifest: manifest,
        asset: asset,
        message: 'Скачивание ${asset.name}…',
        progress: 0,
        updatedAt: _clock().toUtc(),
      ),
    );
    try {
      final bytes = await _releaseClient
          .downloadAsset(
            RemoteReleaseAsset(
              name: asset.name,
              downloadUrl: asset.downloadUrl,
              size: asset.size,
            ),
            maxBytes: config.maxAssetBytes,
          )
          .timeout(config.requestTimeout);
      if (bytes.length > config.maxAssetBytes) {
        throw const SelfUpdateException('Ассет превышает лимит размера');
      }
      if (asset.size > 0 && bytes.length != asset.size) {
        throw SelfUpdateException(
          'Размер ${asset.name} не совпадает с манифестом',
        );
      }
      final digest = crypto.sha256.convert(bytes).toString().toLowerCase();
      if (digest != asset.sha256.toLowerCase()) {
        throw const SelfUpdateException('SHA-256 ассета не совпадает');
      }
      _downloadedBytes = bytes;
      final message = 'Файл ${asset.name} проверен (SHA-256)';
      _emit(
        SelfUpdaterState(
          phase: SelfUpdatePhase.readyToInstall,
          manifest: manifest,
          asset: asset,
          message: message,
          progress: 1,
          downloadedBytes: bytes.length,
          updatedAt: _clock().toUtc(),
        ),
      );
      return SelfUpdateOperationResult(
        success: true,
        phase: SelfUpdatePhase.readyToInstall,
        message: message,
        filesWritten: 0,
        manifest: manifest,
      );
    } on SelfUpdateException catch (error) {
      _failPhase(error.message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: error.message,
        error: error.message,
        manifest: manifest,
      );
    } catch (error) {
      final message = 'Ошибка скачивания/проверки обновления: $error';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: '$error',
        manifest: manifest,
      );
    }
  }

  Future<SelfUpdateOperationResult> installDownloaded({
    String? installDir,
    String? backupDir,
    String? stagingDir,
  }) async {
    final manifest = _latestManifest;
    final asset = _latestAsset;
    final bytes = _downloadedBytes;
    if (manifest == null || asset == null || bytes == null) {
      return const SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: 'Обновление не скачано',
        error: 'not_downloaded',
      );
    }
    if (config.platform == SelfUpdatePlatform.android) {
      return installAndroidUpdate(asset: asset, apkBytes: bytes);
    }
    return installWindowsUpdate(
      asset: asset,
      archiveBytes: bytes,
      version: manifest.version,
      installDir: installDir,
      backupDir: backupDir,
      stagingDir: stagingDir,
    );
  }

  Future<SelfUpdateOperationResult> installWindowsUpdate({
    required SelfUpdateAsset asset,
    required List<int> archiveBytes,
    required String version,
    String? installDir,
    String? backupDir,
    String? stagingDir,
  }) async {
    if (_panicLocked) {
      return const SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: 'Self-Updater заблокирован Panic Lock',
        error: 'panic_locked',
      );
    }
    final digest = crypto.sha256.convert(archiveBytes).toString().toLowerCase();
    if (digest != asset.sha256.toLowerCase()) {
      final message = 'SHA-256 архива не совпадает перед заменой';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: message,
      );
    }
    final target = (installDir ?? config.windowsInstallDir).trim();
    if (target.isEmpty) {
      final message = 'Не задан каталог установки Windows';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: message,
      );
    }
    final backup = (backupDir ?? config.windowsBackupDir).trim().isNotEmpty
        ? (backupDir ?? config.windowsBackupDir).trim()
        : '$target.old';
    final staging = (stagingDir ?? config.windowsStagingDir).trim().isNotEmpty
        ? (stagingDir ?? config.windowsStagingDir).trim()
        : '$target.staging';
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.installing,
        manifest: _latestManifest,
        asset: asset,
        message: 'Подготовка атомарной замены v$version…',
        progress: 0.5,
        updatedAt: _clock().toUtc(),
      ),
    );
    Map<String, List<int>> files;
    try {
      files = _extractor.extract(archiveBytes);
    } catch (error) {
      final message = error is SelfUpdateException
          ? error.message
          : 'Не удалось распаковать архив: $error';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: message,
      );
    }
    final result = await _replacer.apply(
      files: files,
      installDir: target,
      backupDir: backup,
      stagingDir: staging,
      version: version,
    );
    if (!result.success) {
      final message = result.error ?? 'Не удалось заменить файлы';
      _lastError = message;
      _emit(
        SelfUpdaterState(
          phase: result.rolledBack
              ? SelfUpdatePhase.rolledBack
              : SelfUpdatePhase.error,
          manifest: _latestManifest,
          asset: asset,
          message: message,
          error: message,
          updatedAt: _clock().toUtc(),
        ),
      );
      return SelfUpdateOperationResult(
        success: false,
        phase: result.rolledBack
            ? SelfUpdatePhase.rolledBack
            : SelfUpdatePhase.error,
        message: message,
        error: message,
        rolledBack: result.rolledBack,
        manifest: _latestManifest,
      );
    }
    var restarted = false;
    String? restartError;
    try {
      await _restartLauncher.restart();
      restarted = true;
    } catch (error) {
      restartError = '$error';
      _lastError = restartError;
    }
    _downloadedBytes = null;
    final message = restartError == null
        ? 'Обновление v$version установлено, приложение перезапускается'
        : 'Файлы v$version заменены, но перезапуск не выполнен: $restartError';
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.completed,
        manifest: _latestManifest,
        asset: asset,
        message: message,
        progress: 1,
        error: restartError,
        updatedAt: _clock().toUtc(),
      ),
    );
    return SelfUpdateOperationResult(
      success: true,
      phase: SelfUpdatePhase.completed,
      message: message,
      error: restartError,
      restarted: restarted,
      filesWritten: result.filesWritten,
      manifest: _latestManifest,
    );
  }

  Future<SelfUpdateOperationResult> installAndroidUpdate({
    required SelfUpdateAsset asset,
    required List<int> apkBytes,
    String? fileName,
  }) async {
    if (_panicLocked) {
      return const SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: 'Self-Updater заблокирован Panic Lock',
        error: 'panic_locked',
      );
    }
    final digest = crypto.sha256.convert(apkBytes).toString().toLowerCase();
    if (digest != asset.sha256.toLowerCase()) {
      final message = 'SHA-256 APK не совпадает';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: message,
      );
    }
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.installing,
        manifest: _latestManifest,
        asset: asset,
        message: 'Передача APK системному установщику…',
        progress: 0.5,
        updatedAt: _clock().toUtc(),
      ),
    );
    try {
      final path = await _fileWriter.writeTempFile(
        fileName ?? asset.name,
        apkBytes,
      );
      final install = await _apkInstaller.install(
        path,
        expectedSha256: asset.sha256,
      );
      if (!install.ok) {
        final message = install.message ?? 'Установщик APK вернул ошибку';
        _failPhase(message);
        return SelfUpdateOperationResult(
          success: false,
          phase: SelfUpdatePhase.error,
          message: message,
          error: install.status,
          path: path,
          manifest: _latestManifest,
        );
      }
      _downloadedBytes = null;
      final message = install.message ?? 'Установка APK запущена';
      _emit(
        SelfUpdaterState(
          phase: SelfUpdatePhase.completed,
          manifest: _latestManifest,
          asset: asset,
          message: message,
          progress: 1,
          updatedAt: _clock().toUtc(),
        ),
      );
      return SelfUpdateOperationResult(
        success: true,
        phase: SelfUpdatePhase.completed,
        message: message,
        path: path,
        manifest: _latestManifest,
      );
    } catch (error) {
      final message = 'Ошибка установки APK: $error';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: '$error',
      );
    }
  }

  /// Одно нажатие: проверка → скачивание → проверка SHA-256 → установка.
  Future<SelfUpdateOperationResult> oneClickUpdate({
    required String currentVersion,
    required int currentBuild,
    String? deviceId,
    String? installDir,
    String? backupDir,
    String? stagingDir,
  }) async {
    final check = await checkForUpdate(
      currentVersion: currentVersion,
      currentBuild: currentBuild,
      deviceId: deviceId,
    );
    if (!check.hasUpdate) {
      return SelfUpdateOperationResult(
        success: false,
        phase: _state.phase,
        message: check.message,
        error: check.error,
        manifest: check.manifest,
      );
    }
    final download = await downloadAndVerify();
    if (!download.success) {
      return download;
    }
    return installDownloaded(
      installDir: installDir,
      backupDir: backupDir,
      stagingDir: stagingDir,
    );
  }

  Future<SelfUpdateOperationResult> rollbackWindows() async {
    final result = await _replacer.rollbackLastUpdate();
    if (!result.success) {
      final message = result.error ?? 'Откат не выполнен';
      _failPhase(message);
      return SelfUpdateOperationResult(
        success: false,
        phase: SelfUpdatePhase.error,
        message: message,
        error: message,
      );
    }
    final message = 'Выполнен откат к предыдущей версии';
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.rolledBack,
        message: message,
        updatedAt: _clock().toUtc(),
      ),
    );
    return SelfUpdateOperationResult(
      success: true,
      phase: SelfUpdatePhase.rolledBack,
      message: message,
      rolledBack: true,
      filesWritten: result.filesWritten,
    );
  }

  Future<SelfUpdateOperationResult?> recoverAfterRestart() async {
    final result = await _replacer.recoverIfNeeded();
    if (result == null) {
      return null;
    }
    final message = result.success
        ? 'Незавершённое обновление откатено после перезапуска'
        : 'Восстановление после перезапуска завершилось с ошибками: ${result.error}';
    _emit(
      SelfUpdaterState(
        phase: result.success
            ? SelfUpdatePhase.rolledBack
            : SelfUpdatePhase.error,
        message: message,
        error: result.error,
        updatedAt: _clock().toUtc(),
      ),
    );
    return SelfUpdateOperationResult(
      success: result.success,
      phase: result.success
          ? SelfUpdatePhase.rolledBack
          : SelfUpdatePhase.error,
      message: message,
      error: result.error,
      rolledBack: result.rolledBack,
      recovered: result.recovered,
      filesWritten: result.filesWritten,
    );
  }

  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    _active = false;
    _downloadedBytes = null;
    _latestAsset = null;
    _latestManifest = null;
    _emit(
      SelfUpdaterState(
        phase: SelfUpdatePhase.idle,
        message: 'Self-Updater заблокирован Panic Lock',
        updatedAt: _clock().toUtc(),
      ),
    );
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'panicLocked': _panicLocked,
    'phase': _state.phase.name,
    'version': _state.manifest?.version,
    'build': _state.manifest?.build,
    'channel': config.channel.name,
    'platform': config.platform.name,
    'downloadedBytes': _downloadedBytes?.length,
    'lastError': _lastError,
  };

  Future<void> dispose() async {
    await stop();
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
