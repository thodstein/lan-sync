/// Интерфейс адаптера внешнего хранилища резервных копий, фабрика адаптеров
/// и общие HTTP-хелперы (таймауты, ретраи, лимиты размера ответа).
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../backup_target.dart';
import 's3_target.dart';
import 'sftp_target.dart';
import 'webdav_target.dart';

/// Файл резервной копии, найденный во внешнем хранилище.
class RemoteBackupFile {
  const RemoteBackupFile({
    required this.name,
    this.size,
    this.modifiedAt,
    this.etag,
  });

  final String name;
  final int? size;
  final DateTime? modifiedAt;
  final String? etag;

  @override
  String toString() => 'RemoteBackupFile($name)';
}

/// Результат проверки подключения к внешней цели.
class BackupTargetProbeResult {
  const BackupTargetProbeResult({
    required this.ok,
    required this.message,
    this.statusCode,
    this.kind,
    this.folderExists,
  });

  final bool ok;
  final String message;
  final int? statusCode;
  final BackupTargetErrorKind? kind;

  /// Для WebDAV: существует ли уже папка (false — будет создана при загрузке).
  final bool? folderExists;
}

/// Адаптер одного внешнего хранилища (WebDAV или S3-совместимого).
abstract class BackupTargetAdapter {
  /// Проверка доступности без создания папок.
  Future<BackupTargetProbeResult> probe();

  /// Список только наших резервных копий во внешней папке/префиксе.
  Future<List<RemoteBackupFile>> list();

  /// Загрузка файла; возвращает размер/etag.
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  });

  /// Скачивание файла с ограничением размера.
  Future<Uint8List> download(String fileName);

  /// Удаление файла (идемпотентно, 404 допустим).
  Future<void> delete(String fileName);

  Future<void> dispose();
}

/// Контракт адаптера с потоковой загрузкой и скачиванием файлов.
///
/// Его реализуют адаптеры с потоковым транспортом (SFTP). Адаптеры без этого
/// контракта (WebDAV, S3, fake-адаптеры) не ломаются: для них расширение
/// [BackupTargetAdapterStreaming] предоставляет реализации по умолчанию через
/// [BackupTargetAdapter.upload] и [BackupTargetAdapter.download].
abstract interface class StreamingBackupTargetAdapter
    implements BackupTargetAdapter {
  /// Потоковая загрузка файла без полной буферизации в памяти.
  ///
  /// Поток [bytes] должен содержать ровно [length] байт. [onProgress]
  /// вызывается по мере отправки с количеством уже отправленных и общим
  /// числом байт.
  Future<RemoteBackupFile> uploadStream({
    required String fileName,
    required Stream<List<int>> bytes,
    required int length,
    String? contentType,
    void Function(int sent, int total)? onProgress,
  });

  /// Потоковое скачивание файла в локальный файл [localPath] с прогрессом.
  Future<void> downloadToFile(
    String fileName,
    String localPath, {
    void Function(int received, int total)? onProgress,
  });
}

/// Потоковые методы с реализациями по умолчанию для любого
/// [BackupTargetAdapter].
///
/// Если адаптер реализует [StreamingBackupTargetAdapter] (например,
/// [SftpTarget]), вызов делегируется его потоковой реализации. Иначе поток
/// накапливается и передаётся в существующие [BackupTargetAdapter.upload] /
/// [BackupTargetAdapter.download].
extension BackupTargetAdapterStreaming on BackupTargetAdapter {
  /// Потоковая загрузка файла (по умолчанию через [BackupTargetAdapter.upload]).
  Future<RemoteBackupFile> uploadStream({
    required String fileName,
    required Stream<List<int>> bytes,
    required int length,
    String? contentType,
    void Function(int sent, int total)? onProgress,
  }) async {
    final self = this;
    if (self is StreamingBackupTargetAdapter) {
      return self.uploadStream(
        fileName: fileName,
        bytes: bytes,
        length: length,
        contentType: contentType,
        onProgress: onProgress,
      );
    }
    if (length < 0) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Некорректный размер загружаемого файла',
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in bytes) {
      if (builder.length + chunk.length > length) {
        throw const BackupTargetException(
          BackupTargetErrorKind.protocol,
          message: 'Поток загрузки содержит больше байт, чем заявленный размер файла',
        );
      }
      builder.add(chunk);
      onProgress?.call(builder.length, length);
    }
    if (builder.length != length) {
      throw const BackupTargetException(
        BackupTargetErrorKind.protocol,
        message: 'Поток загрузки завершился раньше заявленного размера файла',
      );
    }
    final data = builder.takeBytes();
    final result = await upload(
      fileName: fileName,
      bytes: data,
      contentType: contentType,
    );
    onProgress?.call(length, length);
    return result;
  }

  /// Потоковое скачивание в локальный файл (по умолчанию через
  /// [BackupTargetAdapter.download]).
  Future<void> downloadToFile(
    String fileName,
    String localPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    final self = this;
    if (self is StreamingBackupTargetAdapter) {
      return self.downloadToFile(fileName, localPath, onProgress: onProgress);
    }
    final data = await download(fileName);
    final file = File(localPath);
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    await file.writeAsBytes(data, flush: true);
    onProgress?.call(data.length, data.length);
  }
}

/// Фабрика адаптеров по конфигурации и секретам.
abstract class BackupTargetAdapterFactory {
  BackupTargetAdapter create(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  );
}

/// Простая фабрика-колбэк (удобна для тестов с fake-адаптерами).
class CallbackBackupTargetAdapterFactory implements BackupTargetAdapterFactory {
  CallbackBackupTargetAdapterFactory(this.builder);

  final BackupTargetAdapter Function(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  )
  builder;

  @override
  BackupTargetAdapter create(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  ) => builder(config, secrets);
}

/// Параметры HTTP-стека адаптеров (инъекция клиента/таймаутов/часов/задержек).
class BackupTargetAdapterOptions {
  const BackupTargetAdapterOptions({
    this.httpClient,
    this.requestTimeout = const Duration(seconds: 20),
    this.responseTimeout = const Duration(seconds: 30),
    this.maxAttempts = 3,
    this.baseRetryDelay = const Duration(milliseconds: 500),
    this.maxRetryDelay = const Duration(seconds: 30),
    this.maxResponseBytes = 4 * 1024 * 1024,
    this.maxDownloadBytes = 512 * 1024 * 1024,
    this.maxUploadBytes = 512 * 1024 * 1024,
    this.clock,
    this.sleep,
    this.userAgent = 'LAN-Sync-Backup/1.0',
    this.sftpSessionFactory,
  });

  /// Внешний HTTP-клиент (если задан — адаптер его не закрывает).
  final http.Client? httpClient;
  final Duration requestTimeout;
  final Duration responseTimeout;
  final int maxAttempts;
  final Duration baseRetryDelay;
  final Duration maxRetryDelay;

  /// Лимит XML/JSON-ответов (4 МиБ).
  final int maxResponseBytes;

  /// Лимит скачиваемого файла резервной копии (512 МиБ).
  final int maxDownloadBytes;

  /// Лимит потоково загружаемого файла резервной копии (512 МиБ).
  final int maxUploadBytes;
  final DateTime Function()? clock;
  final Future<void> Function(Duration)? sleep;
  final String userAgent;

  /// Фабрика SFTP-сессий (инъекция fake-сессии в тестах).
  final SftpSessionFactory? sftpSessionFactory;

  int get effectiveMaxAttempts => maxAttempts < 1 ? 1 : maxAttempts;

  DateTime nowUtc() => (clock ?? DateTime.now)().toUtc();

  Future<void> wait(Duration duration) {
    final custom = sleep;
    if (custom != null) {
      return custom(duration);
    }
    return Future<void>.delayed(duration);
  }
}

/// Фабрика по умолчанию: WebDAV и S3-совместимые хранилища.
class DefaultBackupTargetAdapterFactory implements BackupTargetAdapterFactory {
  DefaultBackupTargetAdapterFactory({
    this.options = const BackupTargetAdapterOptions(),
  });

  final BackupTargetAdapterOptions options;

  @override
  BackupTargetAdapter create(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  ) {
    switch (config.kind) {
      case BackupTargetKind.webdav:
        return WebDavTarget(config: config, secrets: secrets, options: options);
      case BackupTargetKind.s3:
        return S3Target(config: config, secrets: secrets, options: options);
      case BackupTargetKind.sftp:
        return SftpTarget(config: config, secrets: secrets, options: options);
    }
  }
}

/// Проверяет, что имя файла — допустимое имя резервной копии LAN Sync.
void validateRemoteBackupFileName(String fileName) {
  if (!isBackupFileName(fileName)) {
    throw const BackupTargetException(
      BackupTargetErrorKind.validation,
      message: 'Недопустимое имя файла резервной копии',
    );
  }
}

bool _isRetryableStatus(int status) =>
    status == 408 ||
    status == 425 ||
    status == 429 ||
    (status >= 500 && status <= 599);

/// Отправляет HTTP-запрос с ретраями только для сетевых ошибок, 408, 425,
/// 429 и 5xx. 4xx (кроме перечисленных) не повторяются. Запрос строится
/// заново на каждую попытку.
Future<http.StreamedResponse> sendBackupHttpRequest({
  required http.Client client,
  required http.BaseRequest Function() buildRequest,
  required BackupTargetAdapterOptions options,
  int? maxAttemptsOverride,
}) async {
  final attempts = (maxAttemptsOverride ?? options.effectiveMaxAttempts).clamp(
    1,
    10,
  );
  BackupTargetException? lastError;
  for (var attempt = 1; attempt <= attempts; attempt++) {
    http.StreamedResponse response;
    try {
      final request = buildRequest();
      request.followRedirects = false;
      request.maxRedirects = 0;
      request.headers['User-Agent'] = options.userAgent;
      response = await client.send(request).timeout(options.requestTimeout);
    } on BackupTargetException catch (error) {
      lastError = error;
      if (attempt < attempts && _isRetryableError(error)) {
        await options.wait(_computeDelay(options, attempt, null));
        continue;
      }
      rethrow;
    } on TimeoutException {
      lastError = const BackupTargetException(
        BackupTargetErrorKind.timeout,
        message: 'Превышено время ожидания ответа сервера',
      );
      if (attempt < attempts) {
        await options.wait(_computeDelay(options, attempt, null));
        continue;
      }
      throw lastError;
    } catch (_) {
      lastError = const BackupTargetException(
        BackupTargetErrorKind.network,
        message: 'Не удалось подключиться к серверу (сеть недоступна или сервер не отвечает)',
      );
      if (attempt < attempts) {
        await options.wait(_computeDelay(options, attempt, null));
        continue;
      }
      throw lastError;
    }

    final status = response.statusCode;
    if (_isRetryableStatus(status) && attempt < attempts) {
      final delay = _computeDelay(
        options,
        attempt,
        response.headers['retry-after'],
      );
      await discardBackupResponse(response, options.responseTimeout);
      await options.wait(delay);
      continue;
    }
    return response;
  }
  throw lastError ??
      const BackupTargetException(
        BackupTargetErrorKind.network,
        message: 'Не удалось выполнить запрос к серверу',
      );
}

bool _isRetryableError(BackupTargetException error) =>
    error.kind == BackupTargetErrorKind.network ||
    error.kind == BackupTargetErrorKind.timeout;

Duration _computeDelay(
  BackupTargetAdapterOptions options,
  int attempt,
  String? retryAfterHeader,
) {
  final maxDelay = options.maxRetryDelay;
  final header = retryAfterHeader?.trim() ?? '';
  if (header.isNotEmpty) {
    final seconds = int.tryParse(header);
    Duration? parsed;
    if (seconds != null) {
      parsed = Duration(seconds: seconds < 0 ? 0 : seconds);
    } else {
      try {
        final at = HttpDate.parse(header).toUtc();
        final diff = at.difference(options.nowUtc());
        parsed = diff.isNegative ? Duration.zero : diff;
      } catch (_) {
        parsed = null;
      }
    }
    if (parsed != null) {
      return parsed > maxDelay ? maxDelay : parsed;
    }
  }
  final exponent = attempt - 1;
  var millis = options.baseRetryDelay.inMilliseconds;
  for (var i = 0; i < exponent && millis < maxDelay.inMilliseconds; i++) {
    millis *= 2;
  }
  final delay = Duration(milliseconds: millis);
  return delay > maxDelay ? maxDelay : delay;
}

/// Аккуратно закрывает/дочитывает тело ответа, игнорируя ошибки.
Future<void> discardBackupResponse(
  http.StreamedResponse response,
  Duration timeout,
) async {
  try {
    await response.stream.drain<void>().timeout(timeout);
  } catch (_) {
    try {
      await response.stream.listen(null).cancel();
    } catch (_) {}
  }
}

/// Читает тело ответа с ограничением размера и таймаутом на чтение.
Future<Uint8List> readBackupResponseBytes(
  http.StreamedResponse response, {
  required int maxBytes,
  required Duration timeout,
  required String tooLargeMessage,
}) async {
  final contentLength = response.contentLength;
  if (contentLength != null && contentLength > maxBytes) {
    try {
      await response.stream.listen(null).cancel();
    } catch (_) {}
    throw BackupTargetException(
      BackupTargetErrorKind.protocol,
      statusCode: response.statusCode,
      message: tooLargeMessage,
    );
  }
  final builder = BytesBuilder(copy: false);
  try {
    await for (final chunk in response.stream.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        throw BackupTargetException(
          BackupTargetErrorKind.protocol,
          statusCode: response.statusCode,
          message: tooLargeMessage,
        );
      }
      builder.add(chunk);
    }
  } on BackupTargetException {
    rethrow;
  } on TimeoutException {
    throw const BackupTargetException(
      BackupTargetErrorKind.timeout,
      message: 'Превышено время ожидания чтения ответа сервера',
    );
  } catch (_) {
    throw const BackupTargetException(
      BackupTargetErrorKind.network,
      message: 'Не удалось прочитать ответ сервера',
    );
  }
  return builder.takeBytes();
}

/// Читает небольшой фрагмент тела ошибки (до [maxBytes]) для разбора XML.
Future<Uint8List> readBackupErrorSnippet(
  http.StreamedResponse response, {
  int maxBytes = 64 * 1024,
  required Duration timeout,
}) async {
  final builder = BytesBuilder(copy: false);
  try {
    await for (final chunk in response.stream.timeout(timeout)) {
      final remaining = maxBytes - builder.length;
      if (remaining <= 0) {
        break;
      }
      if (chunk.length <= remaining) {
        builder.add(chunk);
      } else {
        builder.add(chunk.sublist(0, remaining));
        break;
      }
    }
  } catch (_) {
    // Частичный фрагмент лучше, чем ничего; ошибка разбора не критична.
  }
  return builder.takeBytes();
}

/// Разбирает HTTP-дату ответа WebDAV (RFC 1123 / ISO-8601).
DateTime? parseBackupHttpDate(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) {
    return null;
  }
  try {
    return HttpDate.parse(value).toUtc();
  } catch (_) {
    final parsed = DateTime.tryParse(value);
    return parsed?.toUtc();
  }
}
