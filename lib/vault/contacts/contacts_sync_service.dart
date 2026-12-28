/// Синхронизация контактов: системная адресная книга Android ↔ БД и .vcf-резервные копии Windows.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/models/contact_models.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';
import '../../network/transport/secure_connection.dart';
import '../../sync/scanner/file_scanner.dart';

/// Ошибка синхронизации контактов.
class ContactsSyncException implements Exception {
  const ContactsSyncException(this.message);

  final String message;

  @override
  String toString() => 'ContactsSyncException: $message';
}

/// Кодировщик/декодер vCard 3.0 с метаданными LAN Sync.
class VCardCodec {
  VCardCodec._();

  static String _escape(String value) {
    return value
        .replaceAll('\\', '\\\\')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n', '\\n')
        .replaceAll(',', '\\,')
        .replaceAll(';', '\\;');
  }

  static String _unescape(String value) {
    final buffer = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final char = value[i];
      if (char == '\\' && i + 1 < value.length) {
        final next = value[i + 1];
        i++;
        switch (next) {
          case 'n':
          case 'N':
            buffer.write('\n');
          case '\\':
            buffer.write('\\');
          case ',':
            buffer.write(',');
          case ';':
            buffer.write(';');
          default:
            buffer.write(next);
        }
      } else {
        buffer.write(char);
      }
    }
    return buffer.toString();
  }

  /// Сериализует один контакт в vCard 3.0.
  static String encode(ContactRecord record) {
    final lines = <String>[
      'BEGIN:VCARD',
      'VERSION:3.0',
      'FN:${_escape(record.displayName)}',
    ];
    final first = record.firstName ?? '';
    final last = record.lastName ?? '';
    if (first.isNotEmpty || last.isNotEmpty) {
      lines.add('N:${_escape(last)};${_escape(first)};;;');
    }
    for (final phone in record.phones) {
      lines.add('TEL;TYPE=CELL:${_escape(phone)}');
    }
    for (final email in record.emails) {
      lines.add('EMAIL;TYPE=INTERNET:${_escape(email)}');
    }
    if (record.company != null && record.company!.isNotEmpty) {
      lines.add('ORG:${_escape(record.company!)}');
    }
    if (record.notes != null && record.notes!.isNotEmpty) {
      lines.add('NOTE:${_escape(record.notes!)}');
    }
    if (record.address != null && record.address!.isNotEmpty) {
      lines.add('ADR;TYPE=HOME:;;${_escape(record.address!)};;;;');
    }
    if (record.birthday != null && record.birthday!.isNotEmpty) {
      lines.add('BDAY:${_escape(record.birthday!)}');
    }
    if (record.website != null && record.website!.isNotEmpty) {
      lines.add('URL:${_escape(record.website!)}');
    }
    if (record.groups.isNotEmpty) {
      lines.add('CATEGORIES:${record.groups.map(_escape).join(',')}');
    }
    if (record.photoBase64 != null && record.photoBase64!.isNotEmpty) {
      lines.add('PHOTO;ENCODING=b:${record.photoBase64}');
    }
    lines.add('X-LANSYNC-ID:${_escape(record.id)}');
    lines.add(
      'X-LANSYNC-UPDATED:${record.updatedAt.toUtc().millisecondsSinceEpoch}',
    );
    lines.add('REV:${record.updatedAt.toUtc().toIso8601String()}');
    lines.add('END:VCARD');
    return '${lines.join('\r\n')}\r\n';
  }

  /// Сериализует все активные контакты в один общий .vcf.
  static String encodeAll(Iterable<ContactRecord> records) {
    final buffer = StringBuffer();
    for (final record in records) {
      if (!record.isDeleted) {
        buffer.write(encode(record));
      }
    }
    return buffer.toString();
  }

  /// Разбирает один или несколько vCard (включая переносы строк с отступом).
  static List<ContactRecord> decodeAll(String content) {
    final unfoldedLines = <String>[];
    final rawLines = content
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    for (final line in rawLines) {
      if ((line.startsWith(' ') || line.startsWith('\t')) &&
          unfoldedLines.isNotEmpty) {
        unfoldedLines[unfoldedLines.length - 1] += line.substring(1);
      } else {
        unfoldedLines.add(line);
      }
    }
    final records = <ContactRecord>[];
    var inCard = false;
    String? displayName;
    String? firstName;
    String? lastName;
    final phones = <String>[];
    final emails = <String>[];
    String? company;
    String? notes;
    String? address;
    String? birthday;
    String? website;
    final groups = <String>[];
    String? photoBase64;
    String? id;
    DateTime? updatedAt;
    final now = DateTime.now().toUtc();

    void reset() {
      inCard = false;
      displayName = null;
      firstName = null;
      lastName = null;
      phones.clear();
      emails.clear();
      company = null;
      notes = null;
      address = null;
      birthday = null;
      website = null;
      groups.clear();
      photoBase64 = null;
      id = null;
      updatedAt = null;
    }

    for (final rawLine in unfoldedLines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      final upper = line.toUpperCase();
      if (upper == 'BEGIN:VCARD') {
        reset();
        inCard = true;
        continue;
      }
      if (upper == 'END:VCARD') {
        if (inCard) {
          final resolvedName = (displayName ?? '').trim().isNotEmpty
              ? displayName!.trim()
              : <String?>[firstName, lastName]
                    .where((part) => part != null && part.trim().isNotEmpty)
                    .join(' ')
                    .trim();
          final finalName = resolvedName.isEmpty ? 'Без имени' : resolvedName;
          final fallbackId = crypto.sha256
              .convert(
                utf8.encode(
                  '$finalName|${phones.join(',')}|${emails.join(',')}',
                ),
              )
              .toString()
              .substring(0, 24);
          records.add(
            ContactRecord(
              id: (id == null || id!.isEmpty) ? 'vcf-$fallbackId' : id!,
              displayName: finalName,
              firstName: firstName,
              lastName: lastName,
              phones: List<String>.from(phones),
              emails: List<String>.from(emails),
              company: company,
              notes: notes,
              address: address,
              birthday: birthday,
              website: website,
              groups: List<String>.from(groups),
              photoBase64: photoBase64,
              updatedAt: updatedAt ?? now,
            ),
          );
        }
        reset();
        continue;
      }
      if (!inCard) {
        continue;
      }
      final colon = line.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      final keyPart = line.substring(0, colon).toUpperCase();
      final value = line.substring(colon + 1);
      final key = keyPart.contains(';')
          ? keyPart.substring(0, keyPart.indexOf(';'))
          : keyPart;
      switch (key) {
        case 'FN':
          displayName = _unescape(value);
        case 'N':
          final parts = value.split(';');
          if (parts.length >= 2) {
            lastName = _unescape(parts[0]);
            firstName = _unescape(parts[1]);
          }
        case 'TEL':
          final phone = _unescape(value).trim();
          if (phone.isNotEmpty) {
            phones.add(phone);
          }
        case 'EMAIL':
          final email = _unescape(value).trim();
          if (email.isNotEmpty) {
            emails.add(email);
          }
        case 'ORG':
          company = _unescape(value);
        case 'NOTE':
          notes = _unescape(value);
        case 'ADR':
          final parts = value.split(';');
          final cleaned = parts
              .map(_unescape)
              .map((part) => part.trim())
              .where((part) => part.isNotEmpty)
              .join(', ');
          if (cleaned.isNotEmpty) {
            address = cleaned;
          }
        case 'BDAY':
          final parsed = _unescape(value).trim();
          if (parsed.isNotEmpty) {
            birthday = parsed;
          }
        case 'URL':
          final parsed = _unescape(value).trim();
          if (parsed.isNotEmpty) {
            website = parsed;
          }
        case 'CATEGORIES':
          for (final rawGroup in value.split(RegExp(r'(?<!\\),'))) {
            final group = _unescape(rawGroup).trim();
            if (group.isNotEmpty && !groups.contains(group)) {
              groups.add(group);
            }
          }
        case 'PHOTO':
          var photo = value.trim();
          if (photo.startsWith('data:')) {
            final comma = photo.indexOf(',');
            if (comma >= 0 && comma + 1 < photo.length) {
              photo = photo.substring(comma + 1);
            }
          }
          photo = photo.replaceAll(RegExp(r'\s+'), '');
          if (photo.isNotEmpty) {
            photoBase64 = photo;
          }
        case 'X-LANSYNC-ID':
          id = _unescape(value).trim();
        case 'X-LANSYNC-UPDATED':
          final ms = int.tryParse(value.trim());
          if (ms != null) {
            updatedAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
          }
        default:
          break;
      }
    }
    return records;
  }
}

/// Абстракция доступа к системной адресной книге (Android).
abstract class SystemContactsGateway {
  bool get isSupported;
  Future<bool> requestPermission();
  Future<List<ContactRecord>> readAll();
  Future<String> create(ContactRecord record);
  Future<void> update(ContactRecord record, String systemId);
  Future<void> delete(String systemId);
}

/// Реализация через flutter_contacts (только Android).
class FlutterContactsGateway implements SystemContactsGateway {
  const FlutterContactsGateway();

  @override
  bool get isSupported => Platform.isAndroid;

  static const Set<ContactProperty> _properties = <ContactProperty>{
    ContactProperty.name,
    ContactProperty.phone,
    ContactProperty.email,
    ContactProperty.organization,
    ContactProperty.note,
    ContactProperty.address,
    ContactProperty.website,
    ContactProperty.event,
    ContactProperty.photoThumbnail,
  };

  @override
  Future<bool> requestPermission() async {
    try {
      final status = await FlutterContacts.permissions.request(
        PermissionType.readWrite,
      );
      return status == PermissionStatus.granted ||
          status == PermissionStatus.limited;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<ContactRecord>> readAll() async {
    final contacts = await FlutterContacts.getAll(properties: _properties);
    final now = DateTime.now().toUtc();
    final records = <ContactRecord>[];
    for (final contact in contacts) {
      final id = contact.id ?? '';
      final composedName = <String?>[contact.name?.first, contact.name?.last]
          .where((part) => part != null && part.trim().isNotEmpty)
          .join(' ')
          .trim();
      final display = (contact.displayName ?? '').trim().isNotEmpty
          ? contact.displayName!.trim()
          : (composedName.isNotEmpty ? composedName : 'Без имени');
      String? address;
      if (contact.addresses.isNotEmpty) {
        final first = contact.addresses.first;
        final formatted = first.formatted?.trim() ?? '';
        if (formatted.isNotEmpty) {
          address = formatted;
        } else {
          final parts =
              <String?>[
                    first.street,
                    first.city,
                    first.state,
                    first.postalCode,
                    first.country,
                  ]
                  .where((part) => part != null && part.trim().isNotEmpty)
                  .map((part) => part!.trim());
          if (parts.isNotEmpty) {
            address = parts.join(', ');
          }
        }
      }
      String? birthday;
      for (final event in contact.events) {
        if (event.label.label == EventLabel.birthday) {
          final month = event.month.toString().padLeft(2, '0');
          final day = event.day.toString().padLeft(2, '0');
          birthday = event.year == null
              ? '$month-$day'
              : '${event.year.toString().padLeft(4, '0')}-$month-$day';
          break;
        }
      }
      final website =
          contact.websites.isNotEmpty &&
              contact.websites.first.url.trim().isNotEmpty
          ? contact.websites.first.url.trim()
          : null;
      String? photoBase64;
      final photoBytes = contact.photo?.thumbnail ?? contact.photo?.fullSize;
      if (photoBytes != null &&
          photoBytes.isNotEmpty &&
          photoBytes.length <= 512 * 1024) {
        photoBase64 = base64Encode(photoBytes);
      }
      records.add(
        ContactRecord(
          id: id.isEmpty
              ? 'sys-${crypto.sha256.convert(utf8.encode('$display|$now')).toString().substring(0, 20)}'
              : id,
          displayName: display,
          firstName: contact.name?.first,
          lastName: contact.name?.last,
          phones: contact.phones
              .map((phone) => phone.number.trim())
              .where((number) => number.isNotEmpty)
              .toList(growable: false),
          emails: contact.emails
              .map((email) => email.address.trim())
              .where((address) => address.isNotEmpty)
              .toList(growable: false),
          company: contact.organizations.isNotEmpty
              ? contact.organizations.first.name
              : null,
          notes: contact.notes.isNotEmpty
              ? contact.notes.map((note) => note.note).join('\n')
              : null,
          address: address,
          birthday: birthday,
          website: website,
          photoBase64: photoBase64,
          updatedAt: now,
          systemId: contact.id,
        ),
      );
    }
    return records;
  }

  Contact _toContact(
    ContactRecord record, {
    String? id,
    ContactMetadata? metadata,
  }) {
    final firstName = (record.firstName ?? '').trim();
    final lastName = (record.lastName ?? '').trim();
    final name = Name(
      first: firstName.isNotEmpty
          ? firstName
          : (lastName.isEmpty ? record.displayName : null),
      last: lastName.isNotEmpty ? lastName : null,
    );
    final company = record.company?.trim();
    final notes = record.notes?.trim();
    final addressText = record.address?.trim();
    final websiteText = record.website?.trim();
    final birthdayText = record.birthday?.trim();
    Photo? contactPhoto;
    final photoText = record.photoBase64?.trim();
    if (photoText != null && photoText.isNotEmpty) {
      try {
        final bytes = base64Decode(photoText);
        if (bytes.isNotEmpty) {
          contactPhoto = Photo(thumbnail: bytes, fullSize: bytes);
        }
      } catch (_) {
        // Повреждённое фото игнорируется.
      }
    }
    final websites = <Website>[];
    if (websiteText != null && websiteText.isNotEmpty) {
      websites.add(Website(url: websiteText));
    }
    final events = <Event>[];
    if (birthdayText != null && birthdayText.isNotEmpty) {
      final parts = birthdayText.split('-');
      int? year;
      int? month;
      int? day;
      if (parts.length == 3) {
        year = int.tryParse(parts[0]);
        month = int.tryParse(parts[1]);
        day = int.tryParse(parts[2]);
      } else if (parts.length == 2) {
        month = int.tryParse(parts[0]);
        day = int.tryParse(parts[1]);
      }
      if (month != null &&
          day != null &&
          month >= 1 &&
          month <= 12 &&
          day >= 1 &&
          day <= 31) {
        events.add(
          Event(
            year: year,
            month: month,
            day: day,
            label: const Label<EventLabel>(EventLabel.birthday),
          ),
        );
      }
    }
    return Contact(
      id: id,
      metadata: metadata,
      photo: contactPhoto,
      name: name,
      phones: record.phones
          .map((number) => Phone(number: number))
          .toList(growable: false),
      emails: record.emails
          .map((address) => Email(address: address))
          .toList(growable: false),
      addresses: addressText != null && addressText.isNotEmpty
          ? <Address>[Address(formatted: addressText)]
          : const <Address>[],
      organizations: company != null && company.isNotEmpty
          ? <Organization>[Organization(name: company)]
          : const <Organization>[],
      websites: websites,
      events: events,
      notes: notes != null && notes.isNotEmpty
          ? <Note>[Note(note: notes)]
          : const <Note>[],
    );
  }

  @override
  Future<String> create(ContactRecord record) {
    return FlutterContacts.create(_toContact(record));
  }

  @override
  Future<void> update(ContactRecord record, String systemId) async {
    final existing = await FlutterContacts.get(
      systemId,
      properties: _properties,
    );
    if (existing == null) {
      await FlutterContacts.create(_toContact(record));
      return;
    }
    await FlutterContacts.update(
      _toContact(record, id: existing.id, metadata: existing.metadata),
    );
  }

  @override
  Future<void> delete(String systemId) {
    return FlutterContacts.delete(systemId);
  }
}

/// Состояние резервных копий контактов (для UI).
class ContactsBackupStatus {
  const ContactsBackupStatus({
    required this.activeContacts,
    required this.systemContactsSupported,
    this.directoryPath,
    this.backupFilePath,
    this.backupExists = false,
    this.updatedAt,
  });

  final int activeContacts;
  final bool systemContactsSupported;
  final String? directoryPath;
  final String? backupFilePath;
  final bool backupExists;
  final DateTime? updatedAt;
}

/// Сервис синхронизации контактов.
class ContactsSyncService {
  ContactsSyncService({
    required AppDatabase db,
    required FileScanner scanner,
    SystemContactsGateway? gateway,
    DateTime Function()? clock,
  }) : _db = db,
       _scanner = scanner,
       _gateway = gateway ?? const FlutterContactsGateway(),
       _clock = clock ?? DateTime.now;

  static const String contactsBackupFileName = 'contacts_backup.vcf';
  static const String contactsMetadataFileName = 'contacts_metadata.json';
  static const String _backupUpdatedKey = 'contacts_backup_updated_at';

  final AppDatabase _db;
  final FileScanner _scanner;
  final SystemContactsGateway _gateway;
  final DateTime Function() _clock;

  bool get isSystemContactsSupported => _gateway.isSupported;

  /// Все контактные записи из локальной БД.
  Future<List<ContactRecord>> loadRecords({bool includeDeleted = false}) async {
    final rows = await _db.getContactRecords(includeDeleted: includeDeleted);
    return rows.map(ContactRecord.fromRow).toList(growable: false);
  }

  Future<void> _saveRecords(Iterable<ContactRecord> records) async {
    final companions = records
        .map((record) => record.toCompanion())
        .toList(growable: false);
    if (companions.isEmpty) {
      return;
    }
    await _db.upsertContactRecords(companions);
  }

  String _newUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  // ---------------------------------------------------------------------------
  // Системная адресная книга Android
  // ---------------------------------------------------------------------------

  /// Читает изменения из адресной книги Android и объединяет их с локальной БД.
  Future<void> syncFromSystem() async {
    if (!_gateway.isSupported) {
      return;
    }
    final granted = await _gateway.requestPermission();
    if (!granted) {
      throw const ContactsSyncException(
        'Нет разрешения на чтение и запись контактов',
      );
    }
    final systemRecords = await _gateway.readAll();
    final localRecords = await loadRecords(includeDeleted: true);
    final activeLocal = localRecords
        .where((record) => !record.isDeleted)
        .toList();
    final now = _clock().toUtc();
    final merged = <ContactRecord>[];
    final matchedLocalIds = <String>{};

    for (final raw in systemRecords) {
      ContactRecord? existing;
      for (final local in activeLocal) {
        if (matchedLocalIds.contains(local.id)) {
          continue;
        }
        if ((raw.systemId != null && local.systemId == raw.systemId) ||
            local.id == raw.id) {
          existing = local;
          break;
        }
      }
      if (existing == null) {
        for (final local in activeLocal) {
          if (matchedLocalIds.contains(local.id)) {
            continue;
          }
          if (_sharesPhoneOrEmail(local, raw)) {
            existing = local;
            break;
          }
        }
      }
      if (existing != null) {
        matchedLocalIds.add(existing.id);
        final normalized = raw.copyWith(
          id: existing.id,
          systemId: raw.systemId ?? existing.systemId,
        );
        if (_sameContent(existing, normalized)) {
          merged.add(existing);
        } else {
          merged.add(normalized.copyWith(updatedAt: now));
        }
      } else {
        final newId = (raw.systemId != null && raw.systemId!.isNotEmpty)
            ? 'sys-${raw.systemId}'
            : _newUuid();
        merged.add(
          raw.copyWith(id: newId, systemId: raw.systemId, updatedAt: now),
        );
      }
    }

    // Контакты, привязанные к системной адресной книге, но исчезнувшие из неё → tombstone.
    for (final local in activeLocal) {
      if (matchedLocalIds.contains(local.id)) {
        continue;
      }
      if (local.systemId != null && local.systemId!.isNotEmpty) {
        final stillInSystem = systemRecords.any(
          (raw) => raw.systemId == local.systemId,
        );
        if (!stillInSystem) {
          merged.add(local.copyWith(isDeleted: true, updatedAt: now));
        }
      } else {
        // Контакт существует только в БД (создан на ПК) — сохраняем.
        merged.add(local);
      }
    }

    for (final local in localRecords.where((record) => record.isDeleted)) {
      if (!merged.any((record) => record.id == local.id)) {
        merged.add(local);
      }
    }
    await _saveRecords(merged);
  }

  /// Записывает изменённые/новые контакты в системную адресную книгу Android.
  Future<void> applyToSystem(List<ContactRecord> records) async {
    if (!_gateway.isSupported || records.isEmpty) {
      return;
    }
    final results = <ContactRecord>[];
    for (final record in records) {
      if (record.isDeleted) {
        final systemId = record.systemId;
        if (systemId != null && systemId.isNotEmpty) {
          try {
            await _gateway.delete(systemId);
          } catch (_) {
            // Контакт уже удалён в системе.
          }
        }
        results.add(record.copyWith(systemId: null));
        continue;
      }
      final systemId = record.systemId;
      if (systemId != null && systemId.isNotEmpty) {
        try {
          await _gateway.update(record, systemId);
          results.add(record);
        } catch (_) {
          try {
            final newId = await _gateway.create(record);
            results.add(record.copyWith(systemId: newId));
          } catch (_) {
            results.add(record);
          }
        }
      } else {
        try {
          final newId = await _gateway.create(record);
          results.add(record.copyWith(systemId: newId));
        } catch (_) {
          results.add(record);
        }
      }
    }
    await _saveRecords(results);
  }

  /// Сохраняет контакт, созданный/изменённый пользователем в UI.
  Future<ContactRecord> saveContact(ContactRecord record) async {
    final saved = record.copyWith(
      updatedAt: _clock().toUtc(),
      isDeleted: false,
    );
    await _saveRecords(<ContactRecord>[saved]);
    if (_gateway.isSupported) {
      await applyToSystem(<ContactRecord>[saved]);
      final refreshed = (await loadRecords())
          .where((item) => item.id == saved.id)
          .toList();
      if (refreshed.isNotEmpty) {
        return refreshed.first;
      }
    } else {
      await exportBackupFiles();
    }
    return saved;
  }

  /// Удаляет контакт (tombstone) и применяет изменение в системе/бэкапе.
  Future<void> deleteContact(String id) async {
    final records = await loadRecords(includeDeleted: true);
    ContactRecord? existing;
    for (final record in records) {
      if (record.id == id) {
        existing = record;
        break;
      }
    }
    if (existing == null) {
      return;
    }
    final tombstone = existing.copyWith(
      isDeleted: true,
      updatedAt: _clock().toUtc(),
    );
    await _saveRecords(<ContactRecord>[tombstone]);
    if (_gateway.isSupported) {
      await applyToSystem(<ContactRecord>[tombstone]);
    } else {
      await exportBackupFiles();
    }
  }

  // ---------------------------------------------------------------------------
  // Импорт и восстановление контактов из vCard (.vcf / contacts_backup.vcf)
  // ---------------------------------------------------------------------------

  /// Импортирует контакты из текста vCard, сливает с локальной БД без дубликатов
  /// и записывает изменения в системную адресную книгу (Android) или бэкап (ПК).
  Future<int> importVCardContent(String vCardContent) async {
    final decoded = VCardCodec.decodeAll(vCardContent);
    if (decoded.isEmpty) {
      return 0;
    }
    final now = _clock().toUtc();
    final incoming = decoded
        .map((record) => record.copyWith(updatedAt: now))
        .toList(growable: false);
    final local = await loadRecords(includeDeleted: true);
    final merged = mergeContactRecords(local, incoming);
    final changed = _diffChanged(before: local, after: merged);
    await _saveRecords(merged);
    if (changed.isNotEmpty) {
      await applyToSystem(changed);
    }
    await exportBackupFiles();
    await _db.setKv(_backupUpdatedKey, '${now.millisecondsSinceEpoch}');
    return decoded.length;
  }

  /// Восстанавливает контакты из [КорневаяПапка]/Contacts/contacts_backup.vcf.
  Future<int> restoreFromBackupFile() async {
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      throw const ContactsSyncException('Не выбрана корневая папка ПК');
    }
    final file = File(p.join(root, 'Contacts', contactsBackupFileName));
    if (!await file.exists()) {
      throw ContactsSyncException(
        'Файл contacts_backup.vcf не найден: ${file.path}',
      );
    }
    final content = await file.readAsString();
    final restored = await importVCardContent(content);
    if (restored > 0) {
      await _log(
        status: SyncLogStatus.success.name,
        message:
            'Контакты восстановлены из contacts_backup.vcf (обработано записей: $restored).',
      );
    }
    return restored;
  }

  Future<void> _log({required String status, required String message}) async {
    try {
      await _db.addLog(
        category: 'contacts',
        fileName: contactsBackupFileName,
        direction: 'local',
        status: status,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать восстановление контактов.
    }
  }

  // ---------------------------------------------------------------------------
  // Резервные копии .vcf на ПК
  // ---------------------------------------------------------------------------

  /// Обновляет [КорневаяПапка]/Contacts/contacts_backup.vcf, отдельные карточки и метаданные.
  Future<void> exportBackupFiles() async {
    if (_gateway.isSupported) {
      return;
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return;
    }
    final dir = Directory(p.join(root, 'Contacts'));
    await dir.create(recursive: true);
    final active = (await loadRecords())
        .where((record) => !record.isDeleted)
        .toList();
    final backupFile = File(p.join(dir.path, contactsBackupFileName));
    await backupFile.writeAsString(VCardCodec.encodeAll(active), flush: true);

    final expectedNames = <String>{};
    final metadata = <Map<String, dynamic>>[];
    for (final record in active) {
      final baseName = PathSanitizer.sanitizeFileName(
        record.displayName.trim().isEmpty
            ? 'contact'
            : record.displayName.trim(),
      );
      final shortHash = crypto.sha256
          .convert(utf8.encode(record.id))
          .toString()
          .substring(0, 10);
      final fileName = '${baseName}_$shortHash.vcf';
      expectedNames.add(fileName.toLowerCase());
      await File(p.join(dir.path, fileName))
          .writeAsString(VCardCodec.encode(record), flush: true);
      metadata.add(<String, dynamic>{
        'id': record.id,
        'updatedAt': record.updatedAt.toUtc().millisecondsSinceEpoch,
        'fileName': fileName,
        'isDeleted': record.isDeleted,
      });
    }
    // Удаляем устаревшие отдельные карточки.
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path).toLowerCase();
          if (name != contactsBackupFileName &&
              name.endsWith('.vcf') &&
              !expectedNames.contains(name)) {
            await entity.delete();
          }
        }
      }
    } catch (_) {
      // Не критично: устаревшая карточка будет перезаписана при следующем экспорте.
    }
    await File(p.join(dir.path, contactsMetadataFileName)).writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'generatedAt': _clock().toUtc().toIso8601String(),
        'contacts': metadata,
      }),
      flush: true,
    );
    await _db.setKv(
      _backupUpdatedKey,
      '${_clock().toUtc().millisecondsSinceEpoch}',
    );
  }

  /// Статус резервных копий для экрана «Пароли и контакты».
  Future<ContactsBackupStatus> getBackupStatus() async {
    final active = (await loadRecords())
        .where((record) => !record.isDeleted)
        .length;
    final root = await _scanner.resolveRootFolderPath();
    String? directoryPath;
    String? backupFilePath;
    var backupExists = false;
    DateTime? updatedAt;
    if (root.isNotEmpty) {
      directoryPath = p.join(root, 'Contacts');
      backupFilePath = p.join(directoryPath, contactsBackupFileName);
      final file = File(backupFilePath);
      backupExists = await file.exists();
      if (backupExists) {
        try {
          updatedAt = (await file.stat()).modified.toUtc();
        } catch (_) {
          updatedAt = null;
        }
      }
    }
    if (updatedAt == null) {
      final raw = await _db.getKv(_backupUpdatedKey);
      final ms = int.tryParse(raw ?? '');
      if (ms != null) {
        updatedAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      }
    }
    return ContactsBackupStatus(
      activeContacts: active,
      systemContactsSupported: _gateway.isSupported,
      directoryPath: directoryPath,
      backupFilePath: backupFilePath,
      backupExists: backupExists,
      updatedAt: updatedAt,
    );
  }

  // ---------------------------------------------------------------------------
  // Межdevice-синхронизация контактов по защищённому соединению
  // ---------------------------------------------------------------------------

  /// RPC: снимок всех контактных записей (включая tombstones).
  Future<Map<String, dynamic>> handleSnapshotRequest(
    Map<String, dynamic> params,
  ) async {
    final records = await loadRecords(includeDeleted: true);
    return <String, dynamic>{
      'records': records
          .map((record) => record.toJson())
          .toList(growable: false),
    };
  }

  /// RPC: применить снимок контактов от партнёра (слияние без дубликатов).
  Future<Map<String, dynamic>> handleApplyRequest(
    Map<String, dynamic> params,
  ) async {
    final incoming = _parseRecords(params['records']);
    final local = await loadRecords(includeDeleted: true);
    final merged = mergeContactRecords(local, incoming);
    final changed = _diffChanged(before: local, after: merged);
    await _saveRecords(merged);
    if (changed.isNotEmpty) {
      await applyToSystem(changed);
    }
    await exportBackupFiles();
    await _db.setKv(
      _backupUpdatedKey,
      '${_clock().toUtc().millisecondsSinceEpoch}',
    );
    return <String, dynamic>{'applied': true, 'count': merged.length};
  }

  /// Обмен контактами с партнёром: слияние по ID/телефону, свежий updatedAt побеждает.
  Future<void> syncWithConnection(
    SecureConnection connection, {
    required bool canSend,
    required bool canReceive,
  }) async {
    if (!canSend && !canReceive) {
      return;
    }
    if (_gateway.isSupported) {
      try {
        await syncFromSystem();
      } catch (_) {
        // Нет разрешения — синхронизируем накопленную локальную БД.
      }
    }
    if (canReceive) {
      final response = await connection.request(
        'contacts_snapshot',
        params: const <String, dynamic>{},
        timeout: const Duration(seconds: 25),
      );
      final incoming = _parseRecords(response['records']);
      final local = await loadRecords(includeDeleted: true);
      final merged = mergeContactRecords(local, incoming);
      final changed = _diffChanged(before: local, after: merged);
      await _saveRecords(merged);
      if (changed.isNotEmpty) {
        await applyToSystem(changed);
      }
    }
    if (canSend) {
      final records = await loadRecords(includeDeleted: true);
      await connection.request(
        'contacts_apply',
        params: <String, dynamic>{
          'records': records
              .map((record) => record.toJson())
              .toList(growable: false),
        },
        timeout: const Duration(seconds: 25),
      );
    }
    await exportBackupFiles();
    await _db.setKv(
      _backupUpdatedKey,
      '${_clock().toUtc().millisecondsSinceEpoch}',
    );
  }

  List<ContactRecord> _parseRecords(dynamic raw) {
    final result = <ContactRecord>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          try {
            result.add(ContactRecord.fromJson(Map<String, dynamic>.from(item)));
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }

  List<ContactRecord> _diffChanged({
    required List<ContactRecord> before,
    required List<ContactRecord> after,
  }) {
    final beforeById = <String, ContactRecord>{
      for (final record in before) record.id: record,
    };
    final changed = <ContactRecord>[];
    for (final record in after) {
      final old = beforeById[record.id];
      if (old == null) {
        if (!record.isDeleted) {
          changed.add(record);
        }
        continue;
      }
      final contentChanged =
          !_sameContent(old, record) || old.isDeleted != record.isDeleted;
      if (contentChanged) {
        changed.add(record);
      }
    }
    return changed;
  }

  bool _sameContent(ContactRecord a, ContactRecord b) {
    if (a.displayName != b.displayName ||
        (a.firstName ?? '') != (b.firstName ?? '') ||
        (a.lastName ?? '') != (b.lastName ?? '') ||
        (a.company ?? '') != (b.company ?? '') ||
        (a.notes ?? '') != (b.notes ?? '') ||
        (a.address ?? '') != (b.address ?? '') ||
        (a.birthday ?? '') != (b.birthday ?? '') ||
        (a.website ?? '') != (b.website ?? '') ||
        (a.photoBase64 ?? '') != (b.photoBase64 ?? '')) {
      return false;
    }
    if (a.phones.length != b.phones.length ||
        a.emails.length != b.emails.length ||
        a.groups.length != b.groups.length) {
      return false;
    }
    for (var i = 0; i < a.groups.length; i++) {
      if (a.groups[i] != b.groups[i]) {
        return false;
      }
    }
    for (var i = 0; i < a.phones.length; i++) {
      if (a.phones[i] != b.phones[i]) {
        return false;
      }
    }
    for (var i = 0; i < a.emails.length; i++) {
      if (a.emails[i] != b.emails[i]) {
        return false;
      }
    }
    return true;
  }

  bool _sharesPhoneOrEmail(ContactRecord a, ContactRecord b) {
    final aPhones = a.normalizedPhones.toSet();
    final bPhones = b.normalizedPhones.toSet();
    if (aPhones.isNotEmpty &&
        bPhones.isNotEmpty &&
        aPhones.intersection(bPhones).isNotEmpty) {
      return true;
    }
    final aEmails = a.normalizedEmails.toSet();
    final bEmails = b.normalizedEmails.toSet();
    return aEmails.isNotEmpty &&
        bEmails.isNotEmpty &&
        aEmails.intersection(bEmails).isNotEmpty;
  }
}
