/// Локальный импорт паролей из внешних форматов: 1Password `.1pux` и
/// KeePass `.kdbx` (KDBX 3.1 / 4.x).
///
/// Вся расшифровка выполняется локально: пароль/парольная фраза не покидает
/// устройство и не логируется. Поддерживаются:
/// - `.1pux`: ZIP-контейнер с `export.data` (JSON), структура 1Password 8;
/// - `.kdbx`: AES-256-CBC, ChaCha20; KDBX4 — AES-KDF, Argon2d, Argon2id,
///   gzip; KDBX3.1 — AES-KDF; защищённые поля Salsa20/ChaCha20; keyfile
///   KeePass (XML v1/v2, 32 байта, hex, произвольный файл через SHA-256).
/// Двухфакторная (Twofish) не поддерживается — для неё выбрасывается
/// понятная ошибка.
library;

import 'dart:convert';
import 'dart:io' show ZLibDecoder, gzip;
import 'dart:typed_data';

import 'package:archive/archive.dart' show CompressionType, ZipDecoder, ZipFile;
import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart' as pc;
import 'package:xml/xml.dart';

/// Ошибка импорта внешнего хранилища (неверный формат/пароль).
class VaultImportException implements Exception {
  const VaultImportException(this.message);

  final String message;

  @override
  String toString() => 'VaultImportException: $message';
}

/// Одна импортируемая запись (пароль ещё не зашифрован мастер-ключом Vault).
class ExternalVaultItem {
  const ExternalVaultItem({
    required this.title,
    required this.username,
    required this.password,
    required this.url,
    required this.notes,
  });

  final String title;
  final String username;
  final String password;
  final String url;
  final String notes;
}

/// Политика обработки дубликатов при импорте записей во Vault.
///
/// Дубликатом считается запись, у которой нормализованные (trim, нижний
/// регистр, схлопнутые пробелы) название, логин и URL совпадают с
/// существующей неудалённой записью Vault.
enum VaultImportConflictPolicy {
  /// Пропускать записи, совпадающие с уже существующими.
  skipExisting,

  /// Заменять совпадающие записи данными из импортируемого файла.
  replaceExisting,

  /// Добавлять все записи как новые, даже если они совпадают с существующими.
  addAnyway,
}

/// Краткая информация о записи для предпросмотра импорта.
///
/// Намеренно не содержит пароль и текст заметок — только флаги их наличия,
/// чтобы UI предпросмотра не раскрывал секреты.
class VaultImportPreviewItem {
  const VaultImportPreviewItem({
    required this.title,
    required this.username,
    required this.url,
    required this.hasPassword,
    required this.hasNotes,
    required this.isDuplicate,
  });

  final String title;
  final String username;
  final String url;
  final bool hasPassword;
  final bool hasNotes;
  final bool isDuplicate;
}

/// Результат предпросмотра импорта внешнего хранилища.
class VaultImportPreview {
  const VaultImportPreview({
    required this.total,
    required this.newCount,
    required this.duplicateCount,
    required this.items,
  });

  /// Всего записей, пригодных к импорту.
  final int total;

  /// Записей, которых ещё нет в Vault.
  final int newCount;

  /// Записей, совпадающих с существующими неудалёнными записями Vault.
  final int duplicateCount;

  /// Метаданные записей в порядке файла (без паролей и заметок).
  final List<VaultImportPreviewItem> items;

  bool get hasDuplicates => duplicateCount > 0;
}

/// Итог импорта записей во Vault.
class VaultImportResult {
  const VaultImportResult({
    required this.importedNew,
    required this.replaced,
    required this.skipped,
  });

  static const VaultImportResult empty = VaultImportResult(
    importedNew: 0,
    replaced: 0,
    skipped: 0,
  );

  /// Добавлено новых записей.
  final int importedNew;

  /// Заменено существующих записей (политика `replaceExisting`).
  final int replaced;

  /// Пропущено дубликатов (политика `skipExisting`).
  final int skipped;

  /// Сколько записей реально применено (новые + заменённые).
  int get applied => importedNew + replaced;

  /// Всего обработано записей файла (применено + пропущено).
  int get total => applied + skipped;
}

/// Максимальный размер файла keyfile (1 МиБ).
const int maxKdbxKeyfileBytes = 1024 * 1024;

const int _maxImportBytes = 50 * 1024 * 1024;
const int _maxImportItems = 20000;

const List<int> _sig1 = <int>[0x03, 0xD9, 0xA2, 0x9A];
const List<int> _sig2 = <int>[0x67, 0xFB, 0x4B, 0xB5];

const List<int> _aesCipherId = <int>[
  0x31,
  0xC1,
  0xF2,
  0xE6,
  0xBF,
  0x71,
  0x43,
  0x50,
  0xBE,
  0x58,
  0x05,
  0x21,
  0x6A,
  0xFC,
  0x5A,
  0xFF,
];
const List<int> _chachaCipherId = <int>[
  0xD6,
  0x03,
  0x8A,
  0x2B,
  0x8B,
  0x6F,
  0x4C,
  0xB5,
  0xA5,
  0x24,
  0x33,
  0x9A,
  0x31,
  0xDB,
  0xB5,
  0x9A,
];
const List<int> _twofishCipherId = <int>[
  0xAD,
  0x68,
  0xF2,
  0x9F,
  0x57,
  0x6F,
  0x4B,
  0xB9,
  0xA3,
  0x6A,
  0xD4,
  0x7A,
  0xF9,
  0x65,
  0x34,
  0x6C,
];

const List<int> _argon2dId = <int>[
  0xEF,
  0x63,
  0x6D,
  0xDF,
  0x8C,
  0x29,
  0x44,
  0x4B,
  0x91,
  0xF7,
  0xA9,
  0xA4,
  0x03,
  0xE3,
  0x0A,
  0x0C,
];
const List<int> _argon2idId = <int>[
  0x9E,
  0x29,
  0x8B,
  0x19,
  0x56,
  0xDB,
  0x47,
  0x73,
  0xB2,
  0x3D,
  0xFC,
  0x3E,
  0xC6,
  0xF0,
  0xA1,
  0xE6,
];
const List<int> _aesKdfId = <int>[
  0xC9,
  0xD9,
  0xF3,
  0x9A,
  0x62,
  0x8A,
  0x44,
  0x60,
  0xBF,
  0x74,
  0x0D,
  0x08,
  0xC1,
  0x8A,
  0x4F,
  0xEA,
];

/// Разбирает `.1pux` (1Password 8) и возвращает записи входа.
///
/// [maxBytes] ограничивает как размер архива, так и распакованный
/// `export.data` (защита от zip-bomb; по умолчанию 50 МиБ).
List<ExternalVaultItem> parse1Pux(
  Uint8List bytes, {
  int maxBytes = _maxImportBytes,
}) {
  if (maxBytes <= 0) {
    throw const VaultImportException('Некорректный лимит размера .1pux');
  }
  if (bytes.isEmpty || bytes.length > maxBytes) {
    throw const VaultImportException('Файл .1pux пуст или слишком большой');
  }
  final String jsonText;
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final entry = archive.files.firstWhere(
      (file) => file.isFile && file.name.toLowerCase().endsWith('export.data'),
      orElse: () => throw const VaultImportException(
        'В архиве .1pux не найден export.data',
      ),
    );
    if (entry.size > maxBytes) {
      throw const VaultImportException(
        'Файл export.data в .1pux слишком большой (превышен лимит)',
      );
    }
    final raw = entry.rawContent;
    final Uint8List data;
    if (raw is ZipFile) {
      if (raw.compressionMethod == CompressionType.none) {
        data = raw.getRawContent();
      } else if (raw.compressionMethod == CompressionType.deflate) {
        data = _inflateRawBounded(
          raw.getRawContent(),
          maxBytes,
          'Файл export.data в .1pux слишком большой (превышен лимит)',
        );
      } else {
        throw const VaultImportException(
          'Неподдерживаемый метод сжатия export.data в .1pux',
        );
      }
    } else {
      final bytes = entry.readBytes();
      if (bytes == null || bytes.isEmpty) {
        throw const VaultImportException('Файл export.data пуст');
      }
      data = bytes;
    }
    if (data.isEmpty) {
      throw const VaultImportException('Файл export.data пуст');
    }
    if (data.length > maxBytes) {
      throw const VaultImportException(
        'Файл export.data в .1pux слишком большой (превышен лимит)',
      );
    }
    jsonText = utf8.decode(data, allowMalformed: false);
  } on VaultImportException {
    rethrow;
  } catch (_) {
    throw const VaultImportException(
      'Не удалось открыть .1pux (ожидался ZIP-архив 1Password)',
    );
  }
  dynamic decoded;
  try {
    decoded = jsonDecode(jsonText);
  } catch (_) {
    throw const VaultImportException('Некорректный JSON в export.data');
  }
  if (decoded is! Map) {
    throw const VaultImportException('Ожидался JSON-объект 1Password');
  }
  final items = <ExternalVaultItem>[];
  final accounts = decoded['accounts'];
  if (accounts is List) {
    for (final account in accounts) {
      if (account is! Map) {
        continue;
      }
      final vaults = account['vaults'];
      if (vaults is! List) {
        continue;
      }
      for (final vault in vaults) {
        if (vault is! Map) {
          continue;
        }
        final rawItems = vault['items'];
        if (rawItems is! List) {
          continue;
        }
        for (final rawItem in rawItems) {
          if (rawItem is! Map) {
            continue;
          }
          final map = rawItem['item'] is Map
              ? Map<String, dynamic>.from(rawItem['item'] as Map)
              : Map<String, dynamic>.from(rawItem);
          final parsed = _parse1PuxItem(map);
          if (parsed != null) {
            items.add(parsed);
            if (items.length > _maxImportItems) {
              throw const VaultImportException(
                'Слишком много записей в .1pux (лимит 20000)',
              );
            }
          }
        }
      }
    }
  }
  return items;
}

ExternalVaultItem? _parse1PuxItem(Map<String, dynamic> item) {
  final overview = item['overview'] is Map
      ? Map<String, dynamic>.from(item['overview'] as Map)
      : const <String, dynamic>{};
  final details = item['details'] is Map
      ? Map<String, dynamic>.from(item['details'] as Map)
      : const <String, dynamic>{};
  final login = details['login'] is Map
      ? Map<String, dynamic>.from(details['login'] as Map)
      : const <String, dynamic>{};

  var title = '${overview['title'] ?? item['title'] ?? ''}'.trim();
  var username = '${login['username'] ?? ''}'.trim();
  var password = '${login['password'] ?? ''}';
  var totp = '${login['totp'] ?? ''}'.trim();
  var notes = '${details['notesPlain'] ?? item['notesPlain'] ?? ''}'.trim();
  var url = '';

  final urls = overview['urls'] ?? item['urls'] ?? item['url'];
  if (urls is List) {
    for (final raw in urls) {
      if (raw is Map) {
        final candidate = '${raw['url'] ?? ''}'.trim();
        if (candidate.isNotEmpty) {
          url = candidate;
          if ('${raw['label'] ?? ''}'.toLowerCase() == 'website') {
            break;
          }
        }
      } else if (raw is String && raw.trim().isNotEmpty) {
        url = raw.trim();
        break;
      }
    }
  } else if (urls is String && urls.trim().isNotEmpty) {
    url = urls.trim();
  }

  // Поля из секций и плоского списка fields (разные версии экспорта).
  final fields = <Map<String, dynamic>>[];
  void addField(dynamic raw) {
    if (raw is Map) {
      fields.add(Map<String, dynamic>.from(raw));
    }
  }

  final rawFields = item['fields'] ?? details['fields'];
  if (rawFields is List) {
    rawFields.forEach(addField);
  }
  final sections = details['sections'];
  if (sections is List) {
    for (final section in sections) {
      if (section is Map && section['fields'] is List) {
        for (final field in section['fields'] as List) {
          addField(field);
        }
      }
    }
  }
  for (final field in fields) {
    final id = '${field['id'] ?? field['title'] ?? field['name'] ?? ''}'
        .toLowerCase();
    final purpose = '${field['purpose'] ?? ''}'.toUpperCase();
    final value = field['value'];
    final text = value == null ? '' : '$value';
    if (text.isEmpty) {
      continue;
    }
    if (purpose == 'USERNAME' || id == 'username' || id == 'login') {
      if (username.isEmpty) {
        username = text.trim();
      }
    } else if (purpose == 'PASSWORD' ||
        id == 'password' ||
        id == 'credential') {
      if (password.isEmpty) {
        password = text;
      }
    } else if (id == 'totp' ||
        id == 'one-time password' ||
        id == 'otp' ||
        purpose == 'TOTP') {
      if (totp.isEmpty) {
        totp = text.trim();
      }
    } else if (purpose == 'NOTES' || id == 'notesplain' || id == 'notes') {
      if (notes.isEmpty) {
        notes = text.trim();
      }
    } else if (id == 'url' || id == 'website') {
      if (url.isEmpty) {
        url = text.trim();
      }
    }
  }

  final hasCredentials =
      username.isNotEmpty || password.isNotEmpty || totp.isNotEmpty;
  if (!hasCredentials) {
    return null;
  }
  if (totp.isNotEmpty && !notes.contains(totp)) {
    notes = notes.isEmpty ? totp : '$notes\n$totp';
  }
  if (title.isEmpty) {
    title = url.isNotEmpty
        ? url
        : (username.isNotEmpty ? username : 'Без названия');
  }
  return ExternalVaultItem(
    title: title,
    username: username,
    password: password,
    url: url,
    notes: notes,
  );
}

/// Разбирает `.kdbx` (KDBX 3.1/4.x) с паролем и/или keyfile.
///
/// [password] может быть пустым, если передан [keyfile]. [keyfile] — любые
/// байты файла ключа KeePass: XML v1 (`<Version>1.00</Version>`, base64
/// 32 байта), XML v2 (`<Version>2.0</Version>`, hex 32 байта с проверкой
/// атрибута `Hash` = первые 4 байта SHA-256; как совместимость принимается
/// и base64), ровно 32 сырых байта, 64 hex-символа или произвольный файл
/// (хешируется SHA-256). Составной ключ KDBX: SHA-256(SHA-256(password) ||
/// keyfileKey); без keyfile — SHA-256(SHA-256(password)), только keyfile —
/// SHA-256(keyfileKey).
List<ExternalVaultItem> parseKdbx(
  Uint8List bytes,
  String password, {
  Uint8List? keyfile,
}) {
  if (bytes.isEmpty || bytes.length > _maxImportBytes) {
    throw const VaultImportException('Файл .kdbx пуст или слишком большой');
  }
  if (password.isEmpty && keyfile == null) {
    throw const VaultImportException(
      'Введите пароль от базы .kdbx или выберите keyfile',
    );
  }
  try {
    final keyfileKey = keyfile == null ? null : parseKdbxKeyfile(keyfile);
    final composite = _compositeKey(password, keyfileKey);
    final major = _u16(bytes, 10);
    if (major == 4) {
      return _parseKdbx4(bytes, composite);
    }
    if (major == 3) {
      return _parseKdbx3(bytes, composite);
    }
    throw VaultImportException(
      'Неподдерживаемая версия KDBX: $major (поддерживаются 3.x и 4.x)',
    );
  } on VaultImportException {
    rethrow;
  } on FormatException catch (error) {
    throw VaultImportException('Повреждённый файл .kdbx: ${error.message}');
  } catch (_) {
    throw const VaultImportException(
      'Не удалось расшифровать .kdbx: неверный пароль или повреждённый файл',
    );
  }
}

/// Извлекает 32-байтный ключ из файла keyfile KeePass.
///
/// Поддерживаются все форматы, которые понимает KeePass 2.x:
/// - XML v1 (`<KeyFile><Meta><Version>1.00</Version></Meta><Key><Data>` —
///   base64 32 байта);
/// - XML v2 (`<Version>2.0</Version>`, `<Data Hash="XXXXXXXX">` — hex
///   32 байта; `Hash` — первые 4 байта SHA-256 от данных; для нестандартных
///   генераторов допускается base64 в `Data`);
/// - ровно 32 сырых байта — используются как ключ;
/// - ровно 64 hex-символа — декодируются в 32 байта;
/// - любой другой файл — SHA-256 от его содержимого.
///
/// Если XML-данные декодируются не в 32 байта (нестандартный keyfile),
/// ключом становится SHA-256 от декодированных данных.
Uint8List parseKdbxKeyfile(Uint8List bytes) {
  if (bytes.isEmpty) {
    throw const VaultImportException('Файл keyfile пуст');
  }
  if (bytes.length > maxKdbxKeyfileBytes) {
    throw const VaultImportException(
      'Файл keyfile слишком большой (максимум 1 МиБ)',
    );
  }
  final xmlKey = _parseXmlKeyfile(bytes);
  if (xmlKey != null) {
    return xmlKey;
  }
  if (bytes.length == 32) {
    return Uint8List.fromList(bytes);
  }
  if (bytes.length == 64) {
    final decoded = _decodeHex(String.fromCharCodes(bytes));
    if (decoded != null) {
      return decoded;
    }
  }
  return _sha256(bytes);
}

/// Возвращает ключ из XML keyfile или `null`, если файл не является
/// XML-документом с корнем `<KeyFile>` (тогда применяются обычные правила).
Uint8List? _parseXmlKeyfile(Uint8List bytes) {
  String text;
  try {
    text = utf8.decode(bytes, allowMalformed: false);
  } catch (_) {
    return null;
  }
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  if (!text.trimLeft().startsWith('<')) {
    return null;
  }
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } catch (_) {
    return null;
  }
  final root = document.rootElement;
  if (root.name.local != 'KeyFile') {
    return null;
  }
  final version =
      root.getElement('Meta')?.getElement('Version')?.innerText.trim() ?? '';
  final dataElement = root.getElement('Key')?.getElement('Data');
  if (version.isEmpty || dataElement == null) {
    throw const VaultImportException(
      'Повреждён keyfile: отсутствуют Meta/Version или Key/Data',
    );
  }
  final rawData = dataElement.innerText;
  final compact = rawData.replaceAll(RegExp(r'\s+'), '');
  if (compact.isEmpty) {
    throw const VaultImportException('Повреждён keyfile: пустые данные ключа');
  }
  if (version.startsWith('1.0')) {
    final Uint8List decoded;
    try {
      decoded = Uint8List.fromList(base64Decode(compact));
    } catch (_) {
      throw const VaultImportException(
        'Повреждён keyfile: некорректный base64 в XML v1',
      );
    }
    return _keyfileKeyFromDecodedData(decoded);
  }
  if (version.startsWith('2.0')) {
    Uint8List? decoded = _decodeHex(compact);
    if (decoded == null) {
      // Совместимость с нестандартными генераторами, пишущими base64 в v2.
      try {
        decoded = Uint8List.fromList(base64Decode(compact));
      } catch (_) {
        decoded = null;
      }
    }
    if (decoded == null || decoded.isEmpty) {
      throw const VaultImportException(
        'Повреждён keyfile: некорректные данные XML v2',
      );
    }
    final hashAttribute =
        dataElement.getAttribute('Hash') ?? dataElement.getAttribute('hash');
    if (hashAttribute != null && hashAttribute.trim().isNotEmpty) {
      final expected = _decodeHex(hashAttribute.replaceAll(RegExp(r'\s+'), ''));
      if (expected == null || expected.length < 4) {
        throw const VaultImportException(
          'Повреждён keyfile: некорректный атрибут Hash',
        );
      }
      final actual = _sha256(decoded);
      if (!_constantTimeEquals(expected.sublist(0, 4), actual.sublist(0, 4))) {
        throw const VaultImportException(
          'Повреждён keyfile: хеш XML v2 не совпадает (файл изменён)',
        );
      }
    }
    return _keyfileKeyFromDecodedData(decoded);
  }
  throw VaultImportException(
    'Неподдерживаемая версия keyfile: $version (ожидалась 1.00 или 2.0)',
  );
}

Uint8List _keyfileKeyFromDecodedData(Uint8List data) {
  if (data.length == 32) {
    return Uint8List.fromList(data);
  }
  return _sha256(data);
}

Uint8List? _decodeHex(String text) {
  if (text.isEmpty || text.length.isOdd) {
    return null;
  }
  final out = Uint8List(text.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final hi = _hexNibble(text.codeUnitAt(i * 2));
    final lo = _hexNibble(text.codeUnitAt(i * 2 + 1));
    if (hi < 0 || lo < 0) {
      return null;
    }
    out[i] = (hi << 4) | lo;
  }
  return out;
}

int _hexNibble(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) {
    return codeUnit - 0x30;
  }
  if (codeUnit >= 0x41 && codeUnit <= 0x46) {
    return codeUnit - 0x41 + 10;
  }
  if (codeUnit >= 0x61 && codeUnit <= 0x66) {
    return codeUnit - 0x61 + 10;
  }
  return -1;
}

bool _hasSignature(Uint8List bytes) {
  if (bytes.length < 16) {
    return false;
  }
  for (var i = 0; i < 4; i++) {
    if (bytes[i] != _sig1[i] || bytes[i + 4] != _sig2[i]) {
      return false;
    }
  }
  return true;
}

List<ExternalVaultItem> _parseKdbx4(Uint8List bytes, Uint8List composite) {
  if (!_hasSignature(bytes)) {
    throw const VaultImportException('Файл не является базой KeePass (.kdbx)');
  }
  var offset = 12;
  final fields = <int, Uint8List>{};
  var headerEnd = -1;
  while (offset + 5 <= bytes.length) {
    final id = bytes[offset];
    final size = _u32(bytes, offset + 1);
    offset += 5;
    if (size < 0 || offset + size > bytes.length) {
      throw const FormatException('Некорректный заголовок KDBX4');
    }
    final data = Uint8List.sublistView(bytes, offset, offset + size);
    offset += size;
    fields[id] = data;
    if (id == 0) {
      headerEnd = offset;
      break;
    }
  }
  if (headerEnd < 0 || headerEnd + 64 > bytes.length) {
    throw const FormatException('Заголовок KDBX4 не завершён');
  }
  final headerBytes = Uint8List.sublistView(bytes, 0, headerEnd);
  final storedSha = Uint8List.sublistView(bytes, headerEnd, headerEnd + 32);
  if (!_constantTimeEquals(_sha256(headerBytes), storedSha)) {
    throw const VaultImportException('Повреждён заголовок .kdbx (SHA-256)');
  }
  final storedHeaderHmac = Uint8List.sublistView(
    bytes,
    headerEnd + 32,
    headerEnd + 64,
  );
  final cipherId = fields[2];
  final compression = fields[3];
  final masterSeed = fields[4];
  final encryptionIv = fields[7];
  final kdfRaw = fields[11];
  if (cipherId == null ||
      compression == null ||
      masterSeed == null ||
      encryptionIv == null ||
      kdfRaw == null ||
      masterSeed.length != 32) {
    throw const FormatException('В заголовке KDBX4 отсутствуют поля');
  }
  final cipher = _cipherKind(cipherId);
  final compressed = _u32(compression, 0) != 0;
  final kdf = _parseVariantDictionary(kdfRaw);
  final transformed = _deriveKdbx4Key(kdf, composite);
  final masterKey = _sha256(<int>[...masterSeed, ...transformed]);

  // Проверяем HMAC заголовка (защита от подмены и проверка пароля).
  final hmacBase = _sha512(<int>[...masterSeed, ...transformed, 0x01]);
  final headerHmacKey = _sha512(<int>[
    ...List<int>.filled(8, 0xFF),
    ...hmacBase,
  ]);
  final expectedHeaderHmac = _hmacSha256(headerHmacKey, headerBytes);
  if (!_constantTimeEquals(expectedHeaderHmac, storedHeaderHmac)) {
    throw const VaultImportException('Неверный пароль или повреждённый .kdbx');
  }

  // Блочный поток: [HMAC 32][size u32][data], пока size != 0.
  final payloadParts = <int>[];
  var payloadOffset = headerEnd + 64;
  var blockIndex = 0;
  while (true) {
    if (payloadOffset + 36 > bytes.length) {
      throw const FormatException('Поток блоков KDBX4 обрезан');
    }
    final storedHmac = Uint8List.sublistView(
      bytes,
      payloadOffset,
      payloadOffset + 32,
    );
    final blockSize = _u32(bytes, payloadOffset + 32);
    payloadOffset += 36;
    if (blockSize < 0 || payloadOffset + blockSize > bytes.length) {
      throw const FormatException('Некорректный размер блока KDBX4');
    }
    final blockData = Uint8List.sublistView(
      bytes,
      payloadOffset,
      payloadOffset + blockSize,
    );
    payloadOffset += blockSize;
    final blockKey = _sha512(<int>[..._u64Bytes(blockIndex), ...hmacBase]);
    final message = <int>[
      ..._u64Bytes(blockIndex),
      ..._u32Bytes(blockSize),
      ...blockData,
    ];
    final expected = _hmacSha256(blockKey, message);
    if (!_constantTimeEquals(expected, storedHmac)) {
      throw const VaultImportException(
        'Повреждён блок данных .kdbx (HMAC не совпадает)',
      );
    }
    if (blockSize == 0) {
      break;
    }
    payloadParts.addAll(blockData);
    blockIndex++;
    if (payloadParts.length > _maxImportBytes) {
      throw const VaultImportException(
        'Распакованные данные .kdbx слишком велики',
      );
    }
  }
  final encryptedPayload = Uint8List.fromList(payloadParts);
  final decrypted = switch (cipher) {
    _KdbxCipher.aes => _aesCbcDecrypt(
      masterKey,
      encryptionIv,
      encryptedPayload,
    ),
    _KdbxCipher.chacha20 => _chacha20Decrypt(
      masterKey,
      encryptionIv,
      encryptedPayload,
    ),
    _KdbxCipher.twofish => throw const VaultImportException(
      'Шифр Twofish пока не поддерживается; пересохраните .kdbx с AES-256 или ChaCha20',
    ),
  };
  final uncompressed = compressed ? _gunzip(decrypted) : decrypted;

  // Внутренний заголовок KDBX4: [type u8][size u32][data] до type=0.
  var innerOffset = 0;
  int? streamId;
  Uint8List? streamKey;
  while (innerOffset + 5 <= uncompressed.length) {
    final type = uncompressed[innerOffset];
    final size = _u32(uncompressed, innerOffset + 1);
    innerOffset += 5;
    if (size < 0 || innerOffset + size > uncompressed.length) {
      throw const FormatException('Некорректный внутренний заголовок KDBX4');
    }
    final data = Uint8List.sublistView(
      uncompressed,
      innerOffset,
      innerOffset + size,
    );
    innerOffset += size;
    if (type == 0) {
      break;
    }
    if (type == 1 && size >= 4) {
      streamId = _u32(data, 0);
    } else if (type == 2) {
      streamKey = Uint8List.fromList(data);
    }
  }
  if (innerOffset >= uncompressed.length) {
    throw const FormatException('В KDBX4 отсутствует XML');
  }
  final xmlBytes = Uint8List.sublistView(uncompressed, innerOffset);
  return _parseKdbxXml(xmlBytes, streamId ?? 0, streamKey);
}

List<ExternalVaultItem> _parseKdbx3(Uint8List bytes, Uint8List composite) {
  if (!_hasSignature(bytes)) {
    throw const VaultImportException('Файл не является базой KeePass (.kdbx)');
  }
  var offset = 12;
  final fields = <int, Uint8List>{};
  while (offset + 3 <= bytes.length) {
    final id = bytes[offset];
    final size = _u16(bytes, offset + 1);
    offset += 3;
    if (offset + size > bytes.length) {
      throw const FormatException('Некорректный заголовок KDBX3');
    }
    final data = Uint8List.sublistView(bytes, offset, offset + size);
    offset += size;
    fields[id] = data;
    if (id == 0) {
      break;
    }
  }
  if (offset >= bytes.length) {
    throw const FormatException('Заголовок KDBX3 не завершён');
  }
  final cipherId = fields[2];
  final compression = fields[3];
  final masterSeed = fields[4];
  final transformSeed = fields[5];
  final transformRoundsRaw = fields[6];
  final encryptionIv = fields[7];
  final streamKey = fields[8];
  final startBytes = fields[9];
  final streamIdRaw = fields[10];
  if (cipherId == null ||
      compression == null ||
      masterSeed == null ||
      transformSeed == null ||
      transformRoundsRaw == null ||
      encryptionIv == null ||
      streamKey == null ||
      startBytes == null ||
      streamIdRaw == null) {
    throw const FormatException('В заголовке KDBX3 отсутствуют поля');
  }
  final cipher = _cipherKind(cipherId);
  if (cipher != _KdbxCipher.aes) {
    throw const VaultImportException(
      'KDBX 3.x поддерживается только с шифром AES-256',
    );
  }
  final rounds = _readU64(transformRoundsRaw, 0);
  if (rounds <= 0 || rounds > 50000000) {
    throw const VaultImportException('Некорректное число раундов KDF в .kdbx');
  }
  final transformed = _aesKdf(composite, transformSeed, rounds);
  final masterKey = _sha256(<int>[...masterSeed, ...transformed]);
  final encryptedPayload = Uint8List.sublistView(bytes, offset);
  final plain = _aesCbcDecrypt(masterKey, encryptionIv, encryptedPayload);
  if (plain.length < 32) {
    throw const VaultImportException('Неверный пароль или повреждённый .kdbx');
  }
  for (var i = 0; i < 32; i++) {
    if (plain[i] != startBytes[i]) {
      throw const VaultImportException(
        'Неверный пароль или повреждённый .kdbx',
      );
    }
  }
  // Хешированные блоки KDBX3.
  final parts = <int>[];
  var blockOffset = 32;
  var expectedIndex = 0;
  while (true) {
    if (blockOffset + 40 > plain.length) {
      throw const FormatException('Поток блоков KDBX3 обрезан');
    }
    final index = _u32(plain, blockOffset);
    final storedHash = Uint8List.sublistView(
      plain,
      blockOffset + 4,
      blockOffset + 36,
    );
    final size = _u32(plain, blockOffset + 36);
    blockOffset += 40;
    if (size < 0 || blockOffset + size > plain.length) {
      throw const FormatException('Некорректный размер блока KDBX3');
    }
    final data = Uint8List.sublistView(plain, blockOffset, blockOffset + size);
    blockOffset += size;
    if (index != expectedIndex) {
      throw const FormatException('Нарушен порядок блоков KDBX3');
    }
    if (size == 0) {
      break;
    }
    if (!_constantTimeEquals(_sha256(data), storedHash)) {
      throw const VaultImportException('Повреждён блок данных .kdbx (SHA-256)');
    }
    parts.addAll(data);
    expectedIndex++;
    if (parts.length > _maxImportBytes) {
      throw const VaultImportException(
        'Распакованные данные .kdbx слишком велики',
      );
    }
  }
  final compressed = _u32(compression, 0) != 0;
  final xmlBytes = Uint8List.fromList(compressed ? _gunzip(parts) : parts);
  return _parseKdbxXml(xmlBytes, _u32(streamIdRaw, 0), streamKey);
}

/// Разбирает VariantDictionary KDF-параметров KDBX4.
Map<String, Object> _parseVariantDictionary(Uint8List raw) {
  if (raw.length < 3) {
    throw const FormatException('Слишком короткие KDF-параметры');
  }
  final version = _u16(raw, 0);
  if (version != 0x0100) {
    throw const FormatException('Неподдерживаемая версия VariantDictionary');
  }
  var offset = 2;
  final out = <String, Object>{};
  while (offset < raw.length) {
    final type = raw[offset];
    offset++;
    if (type == 0) {
      break;
    }
    if (offset + 4 > raw.length) {
      throw const FormatException('Обрезанный KDF-параметр');
    }
    final keyLen = _u32(raw, offset);
    offset += 4;
    if (keyLen < 0 || offset + keyLen > raw.length) {
      throw const FormatException('Некорректная длина имени KDF-параметра');
    }
    final key = utf8.decode(
      Uint8List.sublistView(raw, offset, offset + keyLen),
      allowMalformed: false,
    );
    offset += keyLen;
    if (offset + 4 > raw.length) {
      throw const FormatException('Обрезанный KDF-параметр');
    }
    final valueLen = _u32(raw, offset);
    offset += 4;
    if (valueLen < 0 || offset + valueLen > raw.length) {
      throw const FormatException('Некорректная длина KDF-параметра');
    }
    final value = Uint8List.sublistView(raw, offset, offset + valueLen);
    offset += valueLen;
    final Object parsed = switch (type) {
      0x04 => _u32(value, 0),
      0x05 => _readU64(value, 0),
      0x08 => value.isNotEmpty && value[0] != 0,
      0x0C => _i32(value, 0),
      0x0D => _i64(value, 0),
      0x42 => value,
      0x18 => utf8.decode(value, allowMalformed: true),
      _ => value,
    };
    out[key] = parsed;
  }
  return out;
}

Uint8List _deriveKdbx4Key(Map<String, Object> kdf, Uint8List composite) {
  final uuidRaw = kdf[r'$UUID'];
  if (uuidRaw is! Uint8List) {
    throw const FormatException(r'В KDF-параметрах отсутствует $UUID');
  }
  final salt = kdf['S'];
  if (salt is! Uint8List) {
    throw const FormatException('В KDF-параметрах отсутствует соль');
  }
  if (_bytesEqual(uuidRaw, _aesKdfId)) {
    final rounds = kdf['R'];
    if (rounds is! int || rounds <= 0 || rounds > 50000000) {
      throw const VaultImportException('Некорректное число раундов AES-KDF');
    }
    return _aesKdf(composite, salt, rounds);
  }
  if (_bytesEqual(uuidRaw, _argon2dId) || _bytesEqual(uuidRaw, _argon2idId)) {
    final iterations = kdf['I'];
    final memoryBytes = kdf['M'];
    final parallelism = kdf['P'];
    final versionRaw = kdf['V'];
    if (iterations is! int ||
        memoryBytes is! int ||
        parallelism is! int ||
        versionRaw is! int ||
        iterations <= 0 ||
        memoryBytes < 8192 ||
        parallelism < 1 ||
        parallelism > 16) {
      throw const VaultImportException('Некорректные параметры Argon2 в .kdbx');
    }
    final type = _bytesEqual(uuidRaw, _argon2idId)
        ? pc.Argon2Parameters.ARGON2_id
        : pc.Argon2Parameters.ARGON2_d;
    final version = versionRaw == 0x10
        ? pc.Argon2Parameters.ARGON2_VERSION_10
        : pc.Argon2Parameters.ARGON2_VERSION_13;
    final params = pc.Argon2Parameters(
      type,
      salt,
      desiredKeyLength: 32,
      iterations: iterations,
      memory: (memoryBytes / 1024).ceil(),
      lanes: parallelism,
      version: version,
    );
    final generator = pc.Argon2BytesGenerator()..init(params);
    final out = Uint8List(32);
    generator.deriveKey(composite, 0, out, 0);
    return out;
  }
  throw const VaultImportException(
    'Неподдерживаемый алгоритм KDF в .kdbx (поддерживаются AES-KDF, Argon2d, Argon2id)',
  );
}

enum _KdbxCipher { aes, chacha20, twofish }

_KdbxCipher _cipherKind(Uint8List id) {
  if (_bytesEqual(id, _aesCipherId)) {
    return _KdbxCipher.aes;
  }
  if (_bytesEqual(id, _chachaCipherId)) {
    return _KdbxCipher.chacha20;
  }
  if (_bytesEqual(id, _twofishCipherId)) {
    return _KdbxCipher.twofish;
  }
  throw const VaultImportException('Неизвестный шифр в .kdbx');
}

/// Составной ключ KDBX (KeePass composite key).
///
/// Компонента пароля — SHA-256(password) (UTF-8); компонента keyfile —
/// 32-байтный ключ, извлечённый из файла. Итог — SHA-256 от конкатенации
/// компонент. Пустой пароль при наличии keyfile означает keyfile-only базу
/// (компонента пароля отсутствует), поэтому без keyfile результат совпадает
/// с прежним SHA-256(SHA-256(password)).
Uint8List _compositeKey(String password, [Uint8List? keyfileKey]) {
  final passwordHash = password.isEmpty && keyfileKey != null
      ? null
      : _sha256(utf8.encode(password));
  if (keyfileKey == null) {
    return _sha256(passwordHash!);
  }
  return _sha256(<int>[...?passwordHash, ...keyfileKey]);
}

Uint8List _aesKdf(Uint8List composite, Uint8List seed, int rounds) {
  if (seed.length != 32) {
    throw const FormatException('Некорректная соль AES-KDF');
  }
  final engine = pc.AESEngine()..init(true, pc.KeyParameter(seed));
  final first = Uint8List(16);
  final second = Uint8List(16);
  for (var round = 0; round < rounds; round++) {
    engine.processBlock(composite, 0, first, 0);
    engine.processBlock(composite, 16, second, 0);
    composite.setRange(0, 16, first);
    composite.setRange(16, 32, second);
  }
  return _sha256(composite);
}

Uint8List _aesCbcDecrypt(Uint8List key, Uint8List iv, Uint8List data) {
  if (iv.length != 16) {
    throw const FormatException('Некорректный IV AES');
  }
  if (data.isEmpty || data.length % 16 != 0) {
    throw const FormatException('Некорректный размер шифротекста AES');
  }
  final engine = pc.AESEngine()..init(false, pc.KeyParameter(key));
  final out = Uint8List(data.length);
  final decryptedBlock = Uint8List(16);
  var previous = iv;
  for (var offset = 0; offset < data.length; offset += 16) {
    engine.processBlock(data, offset, decryptedBlock, 0);
    for (var i = 0; i < 16; i++) {
      out[offset + i] = decryptedBlock[i] ^ previous[i];
    }
    previous = Uint8List.sublistView(data, offset, offset + 16);
  }
  final pad = out.last;
  if (pad < 1 || pad > 16 || pad > out.length) {
    throw const VaultImportException('Неверный пароль или повреждённый .kdbx');
  }
  for (var i = out.length - pad; i < out.length; i++) {
    if (out[i] != pad) {
      throw const VaultImportException(
        'Неверный пароль или повреждённый .kdbx',
      );
    }
  }
  return Uint8List.sublistView(out, 0, out.length - pad);
}

Uint8List _chacha20Decrypt(Uint8List key, Uint8List iv, Uint8List data) {
  final out = Uint8List(data.length);
  final pc.StreamCipher engine;
  if (iv.length == 12) {
    engine = pc.ChaCha7539Engine();
  } else if (iv.length == 8) {
    engine = pc.ChaCha20Engine();
  } else {
    throw const FormatException('Некорректный nonce ChaCha20');
  }
  engine.init(
    false,
    pc.ParametersWithIV<pc.KeyParameter>(pc.KeyParameter(key), iv),
  );
  engine.processBytes(data, 0, data.length, out, 0);
  return out;
}

Uint8List _gunzip(List<int> data) {
  try {
    final sink = _BoundedBytesSink(
      _maxImportBytes,
      'Распакованные данные .kdbx слишком велики',
    );
    final decoder = gzip.decoder.startChunkedConversion(sink);
    for (var offset = 0; offset < data.length; offset += 65536) {
      final end = offset + 65536 > data.length ? data.length : offset + 65536;
      decoder.add(data.sublist(offset, end));
    }
    decoder.close();
    return sink.takeBytes();
  } on VaultImportException {
    rethrow;
  } catch (_) {
    throw const VaultImportException('Повреждённые сжатые данные .kdbx');
  }
}

Uint8List _inflateRawBounded(
  List<int> data,
  int maxBytes,
  String limitMessage,
) {
  final sink = _BoundedBytesSink(maxBytes, limitMessage);
  final decoder = ZLibDecoder(raw: true).startChunkedConversion(sink);
  final bytes = data is Uint8List ? data : Uint8List.fromList(data);
  for (var offset = 0; offset < bytes.length; offset += 65536) {
    final end = offset + 65536 > bytes.length ? bytes.length : offset + 65536;
    decoder.add(Uint8List.sublistView(bytes, offset, end));
  }
  decoder.close();
  return sink.takeBytes();
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink(this.maxBytes, this.limitMessage);

  final int maxBytes;
  final String limitMessage;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _total = 0;

  @override
  void add(List<int> data) {
    _total += data.length;
    if (_total > maxBytes) {
      throw VaultImportException(limitMessage);
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

List<ExternalVaultItem> _parseKdbxXml(
  Uint8List xmlBytes,
  int streamId,
  Uint8List? streamKey,
) {
  if (xmlBytes.length > _maxImportBytes) {
    throw const VaultImportException('XML .kdbx слишком большой');
  }
  var xmlText = utf8.decode(xmlBytes, allowMalformed: true);
  if (streamId != 0) {
    if (streamKey == null || streamKey.isEmpty) {
      throw const FormatException('Отсутствует ключ защищённого потока KDBX');
    }
    xmlText = _unprotectXmlValues(xmlText, streamId, streamKey);
  }
  final XmlDocument document;
  try {
    document = XmlDocument.parse(xmlText);
  } catch (_) {
    throw const VaultImportException('Не удалось разобрать XML внутри .kdbx');
  }
  final root = document.rootElement.getElement('Root');
  if (root == null) {
    throw const VaultImportException('В .kdbx отсутствует корневая группа');
  }
  final items = <ExternalVaultItem>[];
  void visitGroup(XmlElement group) {
    for (final child in group.childElements) {
      if (child.name.local == 'Entry') {
        final parsed = _parseKdbxEntry(child);
        if (parsed != null) {
          items.add(parsed);
          if (items.length > _maxImportItems) {
            throw const VaultImportException(
              'Слишком много записей в .kdbx (лимит 20000)',
            );
          }
        }
      } else if (child.name.local == 'Group') {
        visitGroup(child);
      }
    }
  }

  for (final child in root.childElements) {
    if (child.name.local == 'Group') {
      visitGroup(child);
    } else if (child.name.local == 'Entry') {
      final parsed = _parseKdbxEntry(child);
      if (parsed != null) {
        items.add(parsed);
      }
    }
  }
  return items;
}

ExternalVaultItem? _parseKdbxEntry(XmlElement entry) {
  final values = <String, String>{};
  for (final child in entry.childElements) {
    if (child.name.local != 'String') {
      continue;
    }
    final key = child.getElement('Key')?.innerText.trim() ?? '';
    if (key.isEmpty) {
      continue;
    }
    final value = child.getElement('Value')?.innerText ?? '';
    values[key.toLowerCase()] = value;
  }
  var title = (values['title'] ?? '').trim();
  final username = (values['username'] ?? '').trim();
  final password = values['password'] ?? '';
  final url = (values['url'] ?? '').trim();
  var notes = (values['notes'] ?? '').trim();
  final totp = (values['totp'] ?? '').trim();
  if (totp.isNotEmpty && totp.toLowerCase().startsWith('otpauth://')) {
    notes = notes.isEmpty ? totp : '$notes\n$totp';
  }
  if (username.isEmpty &&
      password.isEmpty &&
      url.isEmpty &&
      notes.isEmpty &&
      title.isEmpty) {
    return null;
  }
  if (title.isEmpty) {
    title = url.isNotEmpty
        ? url
        : (username.isNotEmpty ? username : 'Без названия');
  }
  return ExternalVaultItem(
    title: title,
    username: username,
    password: password,
    url: url,
    notes: notes,
  );
}

String _unprotectXmlValues(String xml, int streamId, Uint8List key) {
  if (streamId != 2 && streamId != 3) {
    throw const VaultImportException(
      'Неподдерживаемый защищённый поток KDBX (ожидался Salsa20/ChaCha20)',
    );
  }
  final cipher = _ProtectedStreamCipher(streamId, key);
  final pattern = RegExp(
    r'<Value\b[^>]*\bProtected="True"[^>]*>([^<]*)</Value>',
  );
  return xml.replaceAllMapped(pattern, (match) {
    final encoded = match.group(1)!.trim();
    if (encoded.isEmpty) {
      return '<Value></Value>';
    }
    final encrypted = base64Decode(encoded);
    final clear = cipher.decrypt(encrypted);
    return '<Value>${_xmlEscape(utf8.decode(clear, allowMalformed: true))}</Value>';
  });
}

class _ProtectedStreamCipher {
  _ProtectedStreamCipher(this.streamId, Uint8List streamKey) {
    if (streamId == 2) {
      final key = _sha256(streamKey);
      final nonce = Uint8List.fromList(<int>[
        0xE8,
        0x30,
        0x09,
        0x4B,
        0x97,
        0x20,
        0x5D,
        0x2A,
      ]);
      _engine = pc.Salsa20Engine()
        ..init(
          true,
          pc.ParametersWithIV<pc.KeyParameter>(pc.KeyParameter(key), nonce),
        );
    } else {
      final hash = _sha512(streamKey);
      final key = Uint8List.fromList(hash.sublist(0, 32));
      final nonce = Uint8List.fromList(hash.sublist(32, 44));
      _engine = pc.ChaCha7539Engine()
        ..init(
          true,
          pc.ParametersWithIV<pc.KeyParameter>(pc.KeyParameter(key), nonce),
        );
    }
  }

  final int streamId;
  late final pc.StreamCipher _engine;

  Uint8List decrypt(Uint8List data) {
    final out = Uint8List(data.length);
    _engine.processBytes(data, 0, data.length, out, 0);
    return out;
  }
}

String _xmlEscape(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

Uint8List _sha256(List<int> data) =>
    Uint8List.fromList(crypto.sha256.convert(data).bytes);

Uint8List _sha512(List<int> data) =>
    Uint8List.fromList(crypto.sha512.convert(data).bytes);

Uint8List _hmacSha256(List<int> key, List<int> data) =>
    Uint8List.fromList(crypto.Hmac(crypto.sha256, key).convert(data).bytes);

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

int _u16(Uint8List bytes, int offset) {
  if (offset < 0 || offset + 2 > bytes.length) {
    throw const FormatException('Выход за границы данных (u16)');
  }
  return bytes[offset] | (bytes[offset + 1] << 8);
}

int _u32(Uint8List bytes, int offset) {
  if (offset < 0 || offset + 4 > bytes.length) {
    throw const FormatException('Выход за границы данных (u32)');
  }
  return (bytes[offset] |
          (bytes[offset + 1] << 8) |
          (bytes[offset + 2] << 16) |
          (bytes[offset + 3] << 24)) &
      0xFFFFFFFF;
}

int _i32(Uint8List bytes, int offset) {
  final value = _u32(bytes, offset);
  return value >= 0x80000000 ? value - 0x100000000 : value;
}

int _readU64(Uint8List bytes, int offset) {
  if (offset < 0 || offset + 8 > bytes.length) {
    throw const FormatException('Выход за границы данных (u64)');
  }
  final lo = _u32(bytes, offset);
  final hi = _u32(bytes, offset + 4);
  return lo | (hi << 32);
}

int _i64(Uint8List bytes, int offset) {
  final lo = _u32(bytes, offset);
  final hi = _i32(bytes, offset + 4);
  return lo | (hi << 32);
}

List<int> _u32Bytes(int value) => <int>[
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

List<int> _u64Bytes(int value) => <int>[
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
  (value >> 32) & 0xFF,
  (value >> 40) & 0xFF,
  (value >> 48) & 0xFF,
  (value >> 56) & 0xFF,
];
