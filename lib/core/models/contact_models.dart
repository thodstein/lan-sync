/// Модель контакта для синхронизации Android ↔ Windows.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import '../database/app_database.dart';

/// Контактная запись (единая для системной адресной книги и локальной БД ПК).
class ContactRecord {
  const ContactRecord({
    required this.id,
    required this.displayName,
    this.firstName,
    this.lastName,
    this.phones = const <String>[],
    this.emails = const <String>[],
    this.company,
    this.notes,
    this.address,
    this.birthday,
    this.website,
    this.groups = const <String>[],
    this.photoBase64,
    required this.updatedAt,
    this.isDeleted = false,
    this.systemId,
  });

  final String id;
  final String displayName;
  final String? firstName;
  final String? lastName;
  final List<String> phones;
  final List<String> emails;
  final String? company;
  final String? notes;
  final String? address;
  final String? birthday;
  final String? website;
  final List<String> groups;
  final String? photoBase64;
  final DateTime updatedAt;
  final bool isDeleted;

  /// Идентификатор контакта в системной адресной книге Android.
  final String? systemId;

  /// Нормализованные телефонные номера (только цифры, последние 10 цифр для сравнения).
  List<String> get normalizedPhones {
    final result = <String>[];
    for (final phone in phones) {
      final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.isEmpty) {
        continue;
      }
      final normalized = digits.length > 10
          ? digits.substring(digits.length - 10)
          : digits;
      if (normalized.length >= 7) {
        result.add(normalized);
      }
    }
    return result;
  }

  List<String> get normalizedEmails => emails
      .map((email) => email.trim().toLowerCase())
      .where((email) => email.contains('@'))
      .toList(growable: false);

  ContactRecord copyWith({
    String? id,
    String? displayName,
    Object? firstName = _unset,
    Object? lastName = _unset,
    List<String>? phones,
    List<String>? emails,
    Object? company = _unset,
    Object? notes = _unset,
    Object? address = _unset,
    Object? birthday = _unset,
    Object? website = _unset,
    List<String>? groups,
    Object? photoBase64 = _unset,
    DateTime? updatedAt,
    bool? isDeleted,
    Object? systemId = _unset,
  }) {
    return ContactRecord(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      firstName: identical(firstName, _unset)
          ? this.firstName
          : firstName as String?,
      lastName: identical(lastName, _unset)
          ? this.lastName
          : lastName as String?,
      phones: phones ?? this.phones,
      emails: emails ?? this.emails,
      company: identical(company, _unset) ? this.company : company as String?,
      notes: identical(notes, _unset) ? this.notes : notes as String?,
      address: identical(address, _unset) ? this.address : address as String?,
      birthday: identical(birthday, _unset)
          ? this.birthday
          : birthday as String?,
      website: identical(website, _unset) ? this.website : website as String?,
      groups: groups ?? this.groups,
      photoBase64: identical(photoBase64, _unset)
          ? this.photoBase64
          : photoBase64 as String?,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      systemId: identical(systemId, _unset)
          ? this.systemId
          : systemId as String?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'displayName': displayName,
    'firstName': firstName,
    'lastName': lastName,
    'phones': phones,
    'emails': emails,
    'company': company,
    'notes': notes,
    'address': address,
    'birthday': birthday,
    'website': website,
    'groups': groups,
    'photoBase64': photoBase64,
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
    'isDeleted': isDeleted,
    'systemId': systemId,
  };

  factory ContactRecord.fromJson(Map<String, dynamic> json) {
    final updatedRaw = json['updatedAt'];
    return ContactRecord(
      id: '${json['id'] ?? ''}',
      displayName: '${json['displayName'] ?? ''}',
      firstName: json['firstName'] as String?,
      lastName: json['lastName'] as String?,
      phones: _stringList(json['phones']),
      emails: _stringList(json['emails']),
      company: json['company'] as String?,
      notes: json['notes'] as String?,
      address: json['address'] as String?,
      birthday: json['birthday'] as String?,
      website: json['website'] as String?,
      groups: _stringList(json['groups']),
      photoBase64: json['photoBase64'] as String?,
      updatedAt: updatedRaw is int
          ? DateTime.fromMillisecondsSinceEpoch(updatedRaw, isUtc: true)
          : DateTime.tryParse('$updatedRaw') ?? DateTime.now().toUtc(),
      isDeleted: json['isDeleted'] == true,
      systemId: json['systemId'] as String?,
    );
  }

  static List<String> _stringList(dynamic raw) {
    if (raw is List) {
      return raw
          .map((item) => '$item')
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  factory ContactRecord.fromRow(ContactRecordRow row) {
    return ContactRecord(
      id: row.id,
      displayName: row.displayName,
      firstName: row.firstName,
      lastName: row.lastName,
      phones: _stringList(
        jsonDecode(row.phonesJson.isEmpty ? '[]' : row.phonesJson),
      ),
      emails: _stringList(
        jsonDecode(row.emailsJson.isEmpty ? '[]' : row.emailsJson),
      ),
      company: row.company,
      notes: row.notes,
      address: row.address,
      birthday: row.birthday,
      website: row.website,
      groups: _stringList(
        jsonDecode(row.groupsJson.isEmpty ? '[]' : row.groupsJson),
      ),
      photoBase64: row.photoBase64,
      updatedAt: row.updatedAt,
      isDeleted: row.isDeleted,
      systemId: row.systemId,
    );
  }

  ContactRecordsCompanion toCompanion() {
    return ContactRecordsCompanion(
      id: Value(id),
      displayName: Value(displayName),
      firstName: Value(firstName),
      lastName: Value(lastName),
      phonesJson: Value(jsonEncode(phones)),
      emailsJson: Value(jsonEncode(emails)),
      company: Value(company),
      notes: Value(notes),
      address: Value(address),
      birthday: Value(birthday),
      website: Value(website),
      groupsJson: Value(jsonEncode(groups)),
      photoBase64: Value(photoBase64),
      updatedAt: Value(updatedAt),
      isDeleted: Value(isDeleted),
      systemId: Value(systemId),
    );
  }

  static const Object _unset = Object();
}

/// Слияние двух списков контактов без дубликатов (побеждает свежий updatedAt).
///
/// Детерминировано: при равном updatedAt выбирается меньший id, поэтому оба
/// устройства приходят к одинаковому результату независимо от порядка входа.
List<ContactRecord> mergeContactRecords(
  Iterable<ContactRecord> first,
  Iterable<ContactRecord> second,
) {
  final byId = <String, ContactRecord>{};

  void put(ContactRecord record) {
    if (record.id.isEmpty) {
      return;
    }
    final existing = byId[record.id];
    byId[record.id] = existing == null
        ? record
        : pickNewerContact(existing, record);
  }

  for (final record in first) {
    put(record);
  }
  for (final record in second) {
    put(record);
  }

  final actives = byId.values.where((record) => !record.isDeleted).toList()
    ..sort(_compareCanonicalContact);
  final canonical = <ContactRecord>[];
  final duplicateTombstones = <String, ContactRecord>{};

  for (final record in actives) {
    var matchIndex = -1;
    for (var i = 0; i < canonical.length; i++) {
      if (_contactsMatch(canonical[i], record)) {
        matchIndex = i;
        break;
      }
    }
    if (matchIndex == -1) {
      canonical.add(record);
      continue;
    }
    final winner = canonical[matchIndex];
    final combinedPhones = <String>{
      ...winner.phones,
      ...record.phones,
    }.toList();
    final combinedEmails = <String>{
      ...winner.emails,
      ...record.emails,
    }.toList();
    canonical[matchIndex] = winner.copyWith(
      phones: combinedPhones,
      emails: combinedEmails,
    );
    // Побеждённый дубликат становится tombstone с меткой времени победителя.
    // Обе стороны вычисляют одинаковый tombstone при слиянии одного и того же
    // набора записей, поэтому «взаимного удаления» дубликатов не возникает.
    duplicateTombstones[record.id] = record.copyWith(
      isDeleted: true,
      updatedAt: winner.updatedAt.toUtc(),
    );
  }

  final resultById = <String, ContactRecord>{};
  for (final record in <ContactRecord>[
    ...canonical,
    ...byId.values.where((record) => record.isDeleted),
    ...duplicateTombstones.values,
  ]) {
    final existing = resultById[record.id];
    resultById[record.id] = existing == null
        ? record
        : pickNewerContact(existing, record);
  }
  final result = resultById.values.toList()
    ..sort(
      (a, b) =>
          a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
    );
  return result;
}

int _compareCanonicalContact(ContactRecord a, ContactRecord b) {
  final byTime = b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc());
  if (byTime != 0) {
    return byTime;
  }
  return a.id.compareTo(b.id);
}

/// Выбирает более свежую запись; при равном updatedAt tombstone побеждает.
ContactRecord pickNewerContact(ContactRecord a, ContactRecord b) {
  final aTime = a.updatedAt.toUtc();
  final bTime = b.updatedAt.toUtc();
  if (aTime.isAfter(bTime)) {
    return a;
  }
  if (bTime.isAfter(aTime)) {
    return b;
  }
  if (a.isDeleted != b.isDeleted) {
    return a.isDeleted ? a : b;
  }
  // Детерминированный выбор при равном updatedAt (не зависит от порядка слияния).
  final aKey =
      '${a.displayName}|${a.firstName ?? ''}|${a.lastName ?? ''}|'
      '${a.phones.join(',')}|${a.emails.join(',')}|${a.company ?? ''}|${a.notes ?? ''}';
  final bKey =
      '${b.displayName}|${b.firstName ?? ''}|${b.lastName ?? ''}|'
      '${b.phones.join(',')}|${b.emails.join(',')}|${b.company ?? ''}|${b.notes ?? ''}';
  final contentCompare = aKey.compareTo(bKey);
  if (contentCompare != 0) {
    return contentCompare < 0 ? a : b;
  }
  // Содержимое одинаковое — сохраняем привязку к системной адресной книге.
  if (a.systemId != null && b.systemId == null) {
    return a;
  }
  if (b.systemId != null && a.systemId == null) {
    return b;
  }
  return a;
}

bool _contactsMatch(ContactRecord a, ContactRecord b) {
  final aPhones = a.normalizedPhones.toSet();
  final bPhones = b.normalizedPhones.toSet();
  if (aPhones.isNotEmpty &&
      bPhones.isNotEmpty &&
      aPhones.intersection(bPhones).isNotEmpty) {
    return true;
  }
  final aEmails = a.normalizedEmails.toSet();
  final bEmails = b.normalizedEmails.toSet();
  if (aEmails.isNotEmpty &&
      bEmails.isNotEmpty &&
      aEmails.intersection(bEmails).isNotEmpty) {
    return true;
  }
  final aName = a.displayName.trim().toLowerCase();
  final bName = b.displayName.trim().toLowerCase();
  if (aName.isNotEmpty &&
      aName == bName &&
      aPhones.isNotEmpty &&
      bPhones.isNotEmpty) {
    return true;
  }
  return false;
}
