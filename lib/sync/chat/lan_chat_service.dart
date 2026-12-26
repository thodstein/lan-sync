/// LAN-чат между сопряжёнными устройствами по E2EE-каналу: текст, ответы,
/// реакции, голосовые сообщения, вложения, групповые чаты, статусы присутствия,
/// офлайн-очередь и статусы доставки/прочтения (история в Drift).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../network/transport/protocol.dart';
import '../../network/transport/secure_connection.dart';

/// Ошибка LAN-чата.
class ChatException implements Exception {
  const ChatException(this.message);

  final String message;

  @override
  String toString() => 'ChatException: $message';
}

/// Загрузчик вложения чата на удалённое устройство (реализуется движком).
typedef ChatAttachmentUploader = Future<void> Function(
  SecureConnection connection,
  String messageId,
  String localPath,
);

/// Получение соединения с конкретным сопряжённым устройством (для групп).
typedef ChatPeerConnectionProvider = Future<SecureConnection?> Function(
  String peerId,
);

/// Групповой чат (локальная модель, список участников — deviceId).
class ChatGroup {
  const ChatGroup({
    required this.id,
    required this.name,
    required this.memberIds,
    this.memberNames = const <String, String>{},
    required this.createdAt,
  });

  final String id;
  final String name;
  final List<String> memberIds;
  final Map<String, String> memberNames;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'memberIds': memberIds,
    'memberNames': memberNames,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
  };

  factory ChatGroup.fromJson(Map<String, dynamic> json) {
    final rawIds = json['memberIds'];
    final ids = rawIds is List
        ? rawIds
              .map((item) => '$item')
              .where((item) => item.isNotEmpty)
              .toList()
        : <String>[];
    final rawNames = json['memberNames'];
    final names = <String, String>{};
    if (rawNames is Map) {
      rawNames.forEach((key, value) => names['$key'] = '$value');
    }
    final createdRaw = json['createdAt'];
    return ChatGroup(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? 'Группа'}',
      memberIds: ids,
      memberNames: names,
      createdAt: createdRaw is num
          ? DateTime.fromMillisecondsSinceEpoch(createdRaw.toInt(), isUtc: true)
          : DateTime.now().toUtc(),
    );
  }
}

/// Статус присутствия устройства в чате.
class ChatPresence {
  const ChatPresence({
    required this.status,
    this.text = '',
    required this.updatedAt,
  });

  final String status;
  final String text;
  final DateTime updatedAt;

  String get label {
    switch (status) {
      case 'busy':
        return text.isEmpty ? 'Занят' : 'Занят · $text';
      case 'dnd':
        return text.isEmpty ? 'Не беспокоить' : 'Не беспокоить · $text';
      case 'available':
      default:
        return text.isEmpty ? 'На связи' : text;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'status': status,
    'text': text,
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
  };

  factory ChatPresence.fromJson(Map<String, dynamic> json) {
    final updatedRaw = json['updatedAt'];
    return ChatPresence(
      status: '${json['status'] ?? 'available'}',
      text: '${json['text'] ?? ''}',
      updatedAt: updatedRaw is num
          ? DateTime.fromMillisecondsSinceEpoch(updatedRaw.toInt(), isUtc: true)
          : DateTime.now().toUtc(),
    );
  }
}

/// Событие индикатора набора текста («печатает…»).
class ChatTypingEvent {
  const ChatTypingEvent({
    required this.peerId,
    required this.senderName,
    required this.typing,
    required this.expiresAt,
  });

  /// Идентификатор устройства, от которого пришло событие.
  final String peerId;

  /// Отображаемое имя набирающего участника (может быть пустым).
  final String senderName;

  /// `true` — печатает; `false` — перестал печатать.
  final bool typing;

  /// Момент (UTC), до которого индикатор считается активным.
  final DateTime expiresAt;
}

/// Отправка и приём сообщений и вложений между сопряжёнными устройствами.
class LanChatService {
  LanChatService({
    required AppDatabase db,
    required String localName,
    DateTime Function()? clock,
  }) : _db = db,
       _localName = localName,
       _clock = clock ?? DateTime.now;

  /// Максимальная длина текста сообщения при редактировании (символов).
  static const int maxEditLength = 8000;

  /// Максимальная длина названия группы (символов).
  static const int maxGroupNameLength = 80;

  /// Максимальное число закреплённых сообщений в одной беседе.
  static const int maxPinnedMessages = AppDatabase.maxChatPinnedMessages;

  /// Максимальное число участников группы.
  static const int maxGroupMembers = 50;

  /// Сколько времени после последнего «печатает…» индикатор остаётся активным.
  static const Duration typingTimeout = Duration(seconds: 5);

  /// Минимальный интервал между повторными RPC `chat_typing` (троттлинг).
  static const Duration typingSendInterval = Duration(seconds: 2);

  final AppDatabase _db;
  final String _localName;
  final DateTime Function() _clock;
  final Random _random = Random.secure();

  final StreamController<ChatMessageRow> _eventsController =
      StreamController<ChatMessageRow>.broadcast();
  final StreamController<ChatPresence> _presenceController =
      StreamController<ChatPresence>.broadcast();
  final StreamController<ChatTypingEvent> _typingController =
      StreamController<ChatTypingEvent>.broadcast();
  SecureConnection? _activeConnection;
  Future<SecureConnection> Function()? _connectionProvider;
  ChatPeerConnectionProvider? _peerConnectionProvider;
  ChatAttachmentUploader? _attachmentUploader;
  bool _flushing = false;
  final Map<String, ChatPresence> _remotePresence = <String, ChatPresence>{};
  final Map<String, ChatTypingEvent> _typing = <String, ChatTypingEvent>{};

  /// Троттлинг `chat_typing` по цели: `'direct'` для личного чата и
  /// `'group:<groupId>'` для группового.
  final Map<String, DateTime> _lastTypingSentAt = <String, DateTime>{};
  final Map<String, bool> _lastTypingValue = <String, bool>{};

  /// Поток новых сообщений (исходящих и входящих).
  Stream<ChatMessageRow> get events => _eventsController.stream;

  /// Поток обновлений статуса присутствия.
  Stream<ChatPresence> get presenceEvents => _presenceController.stream;

  /// Поток событий индикатора набора текста от собеседника/участника группы.
  Stream<ChatTypingEvent> get typingEvents => _typingController.stream;

  /// Задаёт активное соединение (вызывается движком синхронизации).
  void setActiveConnection(SecureConnection? connection) {
    if (!identical(_activeConnection, connection)) {
      // При смене/потере соединения сбрасываем индикаторы набора и троттлинг.
      _typing.clear();
      _lastTypingSentAt.clear();
      _lastTypingValue.clear();
    }
    _activeConnection = connection;
    if (connection != null && !connection.isClosed) {
      unawaited(pushPresence(connection));
    }
  }

  /// Задаёт поставщик соединения (ленивое подключение к сопряжённому устройству).
  void attachConnectionProvider(Future<SecureConnection> Function() provider) {
    _connectionProvider = provider;
  }

  /// Задаёт поставщик соединения по deviceId (для групповых чатов).
  void attachPeerConnectionProvider(ChatPeerConnectionProvider provider) {
    _peerConnectionProvider = provider;
  }

  /// Задаёт загрузчик вложений (push-протокол движка).
  void attachAttachmentUploader(ChatAttachmentUploader uploader) {
    _attachmentUploader = uploader;
  }

  bool get hasConnection {
    final connection = _activeConnection;
    return connection != null &&
        !connection.isClosed &&
        connection.isHandshakeComplete;
  }

  String _newId() {
    final timestamp = _clock().toUtc().microsecondsSinceEpoch.toRadixString(16);
    final salt = List<int>.generate(
      8,
      (_) => _random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return 'msg-$timestamp-$salt';
  }

  Future<SecureConnection?> _connectionOrNull() async {
    final current = _activeConnection;
    if (current != null && !current.isClosed && current.isHandshakeComplete) {
      return current;
    }
    final provider = _connectionProvider;
    if (provider == null) {
      return null;
    }
    try {
      final connection = await provider();
      if (connection.isClosed) {
        return null;
      }
      _activeConnection = connection;
      return connection;
    } catch (_) {
      return null;
    }
  }

  Future<List<SecureConnection>> _groupConnections(ChatGroup group) async {
    final provider = _peerConnectionProvider;
    final result = <SecureConnection>[];
    final seen = <String>{};
    for (final memberId in group.memberIds) {
      if (memberId.isEmpty || !seen.add(memberId)) {
        continue;
      }
      SecureConnection? connection;
      final active = _activeConnection;
      if (active != null &&
          !active.isClosed &&
          active.remoteDeviceId == memberId) {
        connection = active;
      } else if (provider != null) {
        try {
          connection = await provider(memberId);
        } catch (_) {
          connection = null;
        }
      }
      if (connection != null && !connection.isClosed) {
        result.add(connection);
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Группы и присутствие
  // ---------------------------------------------------------------------------

  Future<List<ChatGroup>> loadGroups() async {
    final raw = await _db.getKv(KvKeys.chatGroups);
    if (raw == null || raw.trim().isEmpty) {
      return const <ChatGroup>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <ChatGroup>[];
      }
      final groups = <ChatGroup>[];
      for (final item in decoded) {
        if (item is Map) {
          final group = ChatGroup.fromJson(Map<String, dynamic>.from(item));
          if (group.id.isNotEmpty) {
            groups.add(group);
          }
        }
      }
      return groups;
    } catch (_) {
      return const <ChatGroup>[];
    }
  }

  Future<void> _saveGroups(List<ChatGroup> groups) async {
    await _db.setKv(
      KvKeys.chatGroups,
      jsonEncode(groups.map((group) => group.toJson()).toList(growable: false)),
    );
  }

  Future<ChatGroup> createGroup({
    required String name,
    required List<String> memberIds,
    Map<String, String> memberNames = const <String, String>{},
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const ChatException('Введите название группы');
    }
    final uniqueIds = <String>[];
    for (final id in memberIds) {
      if (id.trim().isNotEmpty && !uniqueIds.contains(id)) {
        uniqueIds.add(id);
      }
    }
    if (uniqueIds.isEmpty) {
      throw const ChatException('Выберите хотя бы одно устройство для группы');
    }
    final group = ChatGroup(
      id: 'grp-${_clock().toUtc().microsecondsSinceEpoch}-${_random.nextInt(9999)}',
      name: trimmed,
      memberIds: uniqueIds,
      memberNames: Map<String, String>.of(memberNames),
      createdAt: _clock().toUtc(),
    );
    final groups = List<ChatGroup>.of(await loadGroups())..add(group);
    await _saveGroups(groups);
    return group;
  }

  /// Обновляет название, участников и имена участников группы, сохраняя дату
  /// создания. Изменения названия/состава фиксируются локальными системными
  /// сообщениями (`kind == 'system'`), которые не рассылаются по RPC.
  Future<ChatGroup> updateGroup(
    String groupId, {
    required String name,
    required List<String> memberIds,
    Map<String, String>? memberNames,
  }) async {
    final id = groupId.trim();
    final groups = List<ChatGroup>.of(await loadGroups());
    final index = groups.indexWhere((group) => group.id == id);
    if (id.isEmpty || index < 0) {
      throw const ChatException('Группа не найдена');
    }
    final existing = groups[index];
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const ChatException('Введите название группы');
    }
    if (trimmedName.length > maxGroupNameLength) {
      throw const ChatException('Слишком длинное название группы');
    }
    final uniqueIds = <String>[];
    for (final raw in memberIds) {
      final memberId = raw.trim();
      if (memberId.isNotEmpty && !uniqueIds.contains(memberId)) {
        uniqueIds.add(memberId);
      }
    }
    if (uniqueIds.isEmpty) {
      throw const ChatException('Выберите хотя бы одно устройство для группы');
    }
    if (uniqueIds.length > maxGroupMembers) {
      throw const ChatException('Слишком много участников группы');
    }
    final mergedNames = <String, String>{};
    for (final memberId in uniqueIds) {
      final candidate = memberNames?[memberId]?.trim() ?? '';
      if (candidate.isNotEmpty) {
        mergedNames[memberId] = candidate;
      } else {
        final previous = existing.memberNames[memberId]?.trim() ?? '';
        mergedNames[memberId] = previous.isNotEmpty ? previous : memberId;
      }
    }
    final addedIds = uniqueIds
        .where((memberId) => !existing.memberIds.contains(memberId))
        .toList(growable: false);
    final removedIds = existing.memberIds
        .where((memberId) => !uniqueIds.contains(memberId))
        .toList(growable: false);
    final renamed = existing.name != trimmedName;
    final membersChanged = addedIds.isNotEmpty || removedIds.isNotEmpty;
    final namesChanged = !_sameStringMap(existing.memberNames, mergedNames);
    final updated = ChatGroup(
      id: existing.id,
      name: trimmedName,
      memberIds: uniqueIds,
      memberNames: mergedNames,
      createdAt: existing.createdAt,
    );
    if (!renamed && !membersChanged && !namesChanged) {
      return existing;
    }
    groups[index] = updated;
    await _saveGroups(groups);
    if (renamed || membersChanged) {
      final now = _clock().toUtc();
      final messages = _buildGroupChangeMessages(
        existing: existing,
        updated: updated,
        addedIds: addedIds,
        removedIds: removedIds,
        sentAt: now,
      );
      for (final message in messages) {
        await _persist(message);
        _emitMessage(message);
      }
      if (removedIds.isNotEmpty) {
        _clearTypingForMembers(removedIds);
      }
    }
    // Рассылаем обновление всем участникам прежнего и нового состава.
    await _broadcastGroupUpdate(existing: existing, updated: updated);
    return updated;
  }

  /// Переименовывает группу, сохраняя её участников.
  Future<ChatGroup> renameGroup(String groupId, String name) async {
    final id = groupId.trim();
    final existing = await _groupById(id);
    if (existing == null) {
      throw const ChatException('Группа не найдена');
    }
    return updateGroup(
      existing.id,
      name: name,
      memberIds: existing.memberIds,
      memberNames: existing.memberNames,
    );
  }

  /// Строит системные сообщения об изменении названия/состава группы.
  /// Если название и состав не изменились — возвращает пустой список.
  List<ChatMessageRow> _buildGroupChangeMessages({
    required ChatGroup existing,
    required ChatGroup updated,
    required List<String> addedIds,
    required List<String> removedIds,
    required DateTime sentAt,
  }) {
    final messages = <ChatMessageRow>[];
    if (existing.name != updated.name) {
      messages.add(
        _buildSystemMessage(
          groupId: updated.id,
          body: 'Группа переименована: «${existing.name}» → «${updated.name}»',
          sentAt: sentAt,
        ),
      );
    }
    if (addedIds.isNotEmpty) {
      final addedNames = addedIds
          .map((memberId) {
            final stored = updated.memberNames[memberId]?.trim() ?? '';
            return stored.isNotEmpty ? stored : memberId;
          })
          .join(', ');
      messages.add(
        _buildSystemMessage(
          groupId: updated.id,
          body: 'Добавлен участник: $addedNames',
          sentAt: sentAt,
        ),
      );
    }
    if (removedIds.isNotEmpty) {
      final removedNames = removedIds
          .map((memberId) {
            final stored = existing.memberNames[memberId]?.trim() ?? '';
            return stored.isNotEmpty ? stored : memberId;
          })
          .join(', ');
      messages.add(
        _buildSystemMessage(
          groupId: updated.id,
          body: 'Участник удалён: $removedNames',
          sentAt: sentAt,
        ),
      );
    }
    return messages;
  }

  /// Рассылает `chat_group_update` всем доступным соединениям участников
  /// прежнего и нового состава группы. Ошибки отдельных соединений
  /// игнорируются (например, старый клиент без обработчика).
  Future<void> _broadcastGroupUpdate({
    required ChatGroup existing,
    required ChatGroup updated,
  }) async {
    final unionIds = <String>[];
    for (final memberId in <String>[
      ...existing.memberIds,
      ...updated.memberIds,
    ]) {
      final id = memberId.trim();
      if (id.isNotEmpty && !unionIds.contains(id)) {
        unionIds.add(id);
      }
    }
    if (unionIds.isEmpty) {
      return;
    }
    final combined = ChatGroup(
      id: updated.id,
      name: updated.name,
      memberIds: unionIds,
      memberNames: updated.memberNames,
      createdAt: existing.createdAt,
    );
    final connections = await _groupConnections(combined);
    if (connections.isEmpty) {
      return;
    }
    final params = <String, dynamic>{
      'groupId': updated.id,
      'name': updated.name,
      'memberIds': updated.memberIds,
      'memberNames': updated.memberNames,
    };
    await Future.wait(<Future<void>>[
      for (final connection in connections)
        () async {
          try {
            await connection.request(
              'chat_group_update',
              params: params,
              timeout: const Duration(seconds: 8),
            );
          } catch (_) {
            // Участник офлайн или клиент ещё не умеет chat_group_update.
          }
        }(),
    ]);
  }

  /// Обрабатывает входящий RPC `chat_group_update` от участника группы:
  /// применяет авторитетные название, состав и имена участников, создаёт
  /// локальные системные сообщения и не пересылает RPC дальше.
  Future<void> handleIncomingGroupUpdate(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final groupId = '${params['groupId'] ?? ''}'.trim();
    if (groupId.isEmpty) {
      return;
    }
    final rawName = '${params['name'] ?? ''}'.trim();
    final name = rawName.isEmpty ? 'Группа' : rawName;
    final rawIds = params['memberIds'];
    final memberIds = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        final value = '$item'.trim();
        if (value.isNotEmpty && !memberIds.contains(value)) {
          memberIds.add(value);
          if (memberIds.length >= maxGroupMembers) {
            break;
          }
        }
      }
    }
    // Пустой список участников — некорректное обновление, игнорируем.
    if (memberIds.isEmpty) {
      return;
    }
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    if (remoteId.isNotEmpty && !memberIds.contains(remoteId)) {
      // Отправитель авторитетного списка всегда остаётся участником.
      if (memberIds.length >= maxGroupMembers) {
        memberIds.removeLast();
      }
      memberIds.add(remoteId);
    }
    final rawNames = <String, String>{};
    final rawNamesParam = params['memberNames'];
    if (rawNamesParam is Map) {
      rawNamesParam.forEach((key, value) {
        final id = '$key'.trim();
        final label = '$value'.trim();
        if (id.isNotEmpty && label.isNotEmpty) {
          rawNames[id] = label;
        }
      });
    }
    final remoteName = (connection.peer?.name ?? '').trim();
    final groups = List<ChatGroup>.of(await loadGroups());
    final index = groups.indexWhere((group) => group.id == groupId);
    final existing = index >= 0 ? groups[index] : null;
    final memberNames = <String, String>{};
    for (final memberId in memberIds) {
      final incoming = rawNames[memberId] ?? '';
      final previous = existing?.memberNames[memberId]?.trim() ?? '';
      if (incoming.isNotEmpty) {
        memberNames[memberId] = incoming;
      } else if (previous.isNotEmpty) {
        memberNames[memberId] = previous;
      } else if (memberId == remoteId && remoteName.isNotEmpty) {
        memberNames[memberId] = remoteName;
      } else {
        memberNames[memberId] = memberId;
      }
    }
    final updated = ChatGroup(
      id: groupId,
      name: name,
      memberIds: memberIds,
      memberNames: memberNames,
      createdAt: existing?.createdAt ?? _clock().toUtc(),
    );
    if (existing == null) {
      groups.add(updated);
      await _saveGroups(groups);
      return;
    }
    final addedIds = memberIds
        .where((memberId) => !existing.memberIds.contains(memberId))
        .toList(growable: false);
    final removedIds = existing.memberIds
        .where((memberId) => !memberIds.contains(memberId))
        .toList(growable: false);
    final renamed = existing.name != name;
    final membersChanged = addedIds.isNotEmpty || removedIds.isNotEmpty;
    final namesChanged = !_sameStringMap(existing.memberNames, memberNames);
    if (!renamed && !membersChanged && !namesChanged) {
      return;
    }
    groups[index] = updated;
    await _saveGroups(groups);
    if (removedIds.isNotEmpty) {
      _clearTypingForMembers(removedIds);
    }
    if (!renamed && !membersChanged) {
      return;
    }
    final messages = _buildGroupChangeMessages(
      existing: existing,
      updated: updated,
      addedIds: addedIds,
      removedIds: removedIds,
      sentAt: _clock().toUtc(),
    );
    for (final message in messages) {
      await _persist(message);
      _emitMessage(message);
    }
  }

  /// Обрабатывает входящий RPC `chat_group_leave`: удаляет покинувшего
  /// участника из группы и добавляет системное сообщение. Если участников не
  /// осталось — удаляет группу и её переписку локально.
  Future<void> handleIncomingGroupLeave(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final groupId = '${params['groupId'] ?? ''}'.trim();
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    if (groupId.isEmpty || remoteId.isEmpty) {
      return;
    }
    final groups = List<ChatGroup>.of(await loadGroups());
    final index = groups.indexWhere((group) => group.id == groupId);
    if (index < 0) {
      return;
    }
    final existing = groups[index];
    if (!existing.memberIds.contains(remoteId)) {
      return;
    }
    final storedName = existing.memberNames[remoteId]?.trim() ?? '';
    final peerName = (connection.peer?.name ?? '').trim();
    final displayName = storedName.isNotEmpty
        ? storedName
        : (peerName.isNotEmpty ? peerName : remoteId);
    final remainingIds = existing.memberIds
        .where((memberId) => memberId != remoteId)
        .toList(growable: false);
    _clearTypingForMembers(<String>[remoteId]);
    if (remainingIds.isEmpty) {
      groups.removeAt(index);
      await _saveGroups(groups);
      await _db.deleteGroupChatMessages(existing.id);
      _clearGroupTyping(existing.id, existing);
      return;
    }
    final remainingNames = <String, String>{};
    for (final memberId in remainingIds) {
      final stored = existing.memberNames[memberId]?.trim() ?? '';
      remainingNames[memberId] = stored.isNotEmpty ? stored : memberId;
    }
    groups[index] = ChatGroup(
      id: existing.id,
      name: existing.name,
      memberIds: remainingIds,
      memberNames: remainingNames,
      createdAt: existing.createdAt,
    );
    await _saveGroups(groups);
    final message = _buildSystemMessage(
      groupId: existing.id,
      body: 'Участник покинул группу: $displayName',
      sentAt: _clock().toUtc(),
    );
    await _persist(message);
    _emitMessage(message);
  }

  /// Покидает групповой чат: уведомляет участников (`chat_group_leave`),
  /// удаляет группу из локального хранилища и стирает её сообщения на этом
  /// устройстве (у других участников переписка остаётся).
  Future<void> leaveGroup(String groupId) async {
    final id = groupId.trim();
    if (id.isNotEmpty) {
      final existing = await _groupById(id);
      if (existing != null) {
        final connections = await _groupConnections(existing);
        await Future.wait(<Future<void>>[
          for (final connection in connections)
            () async {
              try {
                await connection.request(
                  'chat_group_leave',
                  params: <String, dynamic>{'groupId': id},
                  timeout: const Duration(seconds: 8),
                );
              } catch (_) {
                // Офлайн-участник или старый клиент не должны мешать выходу.
              }
            }(),
        ]);
      }
    }
    await _removeGroup(id);
  }

  /// Удаляет групповой чат локально (алиас [leaveGroup]).
  Future<void> deleteGroup(String groupId) => _removeGroup(groupId);

  Future<void> _removeGroup(String groupId) async {
    final id = groupId.trim();
    if (id.isEmpty) {
      return;
    }
    final groups = List<ChatGroup>.of(await loadGroups());
    ChatGroup? removed;
    for (final group in groups) {
      if (group.id == id) {
        removed = group;
        break;
      }
    }
    groups.removeWhere((group) => group.id == id);
    await _saveGroups(groups);
    await _db.deleteGroupChatMessages(id);
    _clearGroupTyping(id, removed);
  }

  bool _sameStringMap(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  ChatMessageRow _buildSystemMessage({
    required String groupId,
    required String body,
    required DateTime sentAt,
  }) {
    return ChatMessageRow(
      id: _newId(),
      peerId: '',
      senderName: '',
      body: body,
      outgoing: false,
      status: 'sent',
      attachmentName: '',
      attachmentPath: '',
      attachmentSize: 0,
      sentAt: sentAt,
      replyToId: '',
      replyPreview: '',
      reaction: '',
      kind: 'system',
      voiceDurationMs: 0,
      groupId: groupId,
      isPinned: false,
      pinnedAt: null,
    );
  }

  /// Сбрасывает индикаторы набора текста для указанных участников.
  void _clearTypingForMembers(Iterable<String> memberIds) {
    final now = _clock().toUtc();
    for (final memberId in memberIds) {
      final removed = _typing.remove(memberId);
      if (removed != null && !_typingController.isClosed) {
        _typingController.add(
          ChatTypingEvent(
            peerId: memberId,
            senderName: removed.senderName,
            typing: false,
            expiresAt: now,
          ),
        );
      }
    }
  }

  /// Сбрасывает троттлинг и активные индикаторы набора участников удалённой
  /// группы.
  void _clearGroupTyping(String groupId, ChatGroup? group) {
    final targetKey = 'group:$groupId';
    _lastTypingSentAt.remove(targetKey);
    _lastTypingValue.remove(targetKey);
    if (group == null) {
      return;
    }
    _clearTypingForMembers(group.memberIds);
  }

  Future<ChatPresence> getLocalPresence() async {
    final raw = await _db.getKv(KvKeys.chatPresence);
    if (raw == null || raw.trim().isEmpty) {
      return ChatPresence(status: 'available', updatedAt: _clock().toUtc());
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ChatPresence.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return ChatPresence(status: 'available', updatedAt: _clock().toUtc());
  }

  /// Устанавливает собственный статус и рассылает его активным соединениям.
  Future<ChatPresence> setLocalPresence(String status, String text) async {
    final presence = ChatPresence(
      status: status,
      text: text.trim(),
      updatedAt: _clock().toUtc(),
    );
    await _db.setKv(KvKeys.chatPresence, jsonEncode(presence.toJson()));
    final connections = <SecureConnection>{
      if (_activeConnection != null && !_activeConnection!.isClosed)
        _activeConnection!,
    };
    for (final connection in connections) {
      await pushPresence(connection);
    }
    if (!_presenceController.isClosed) {
      _presenceController.add(presence);
    }
    return presence;
  }

  /// Отправляет локальный статус конкретному соединению.
  Future<void> pushPresence(SecureConnection connection) async {
    if (connection.isClosed || !connection.isHandshakeComplete) {
      return;
    }
    try {
      final presence = await getLocalPresence();
      await connection.request(
        'chat_presence',
        params: <String, dynamic>{
          'status': presence.status,
          'text': presence.text,
          'updatedAt': presence.updatedAt.millisecondsSinceEpoch,
        },
        timeout: const Duration(seconds: 6),
      );
    } catch (_) {
      // Статус присутствия не критичен для связи.
    }
  }

  ChatPresence? remotePresenceFor(String deviceId) => _remotePresence[deviceId];

  /// Обрабатывает входящий RPC `chat_presence`.
  Future<void> handleIncomingPresence(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final presence = ChatPresence.fromJson(params);
    final deviceId = connection.remoteDeviceId ?? '';
    if (deviceId.isEmpty) {
      return;
    }
    _remotePresence[deviceId] = presence;
    if (!_presenceController.isClosed) {
      _presenceController.add(presence);
    }
  }

  // ---------------------------------------------------------------------------
  // Индикатор набора текста («печатает…»)
  // ---------------------------------------------------------------------------

  /// Отправляет событие набора текста (`chat_typing`) с троттлингом по цели:
  /// первое «печатает…» и «перестал печатать» уходят сразу, повторные
  /// «печатает…» — не чаще [typingSendInterval]. Ошибки отправки и отсутствие
  /// соединения не считаются ошибкой. Для группового чата передаётся [groupId]
  /// — событие рассылается всем участникам группы; [peerId] зарезервирован для
  /// адресной отправки.
  Future<void> sendTyping(
    bool typing, {
    String? peerId,
    String? groupId,
  }) async {
    final targetKey = (groupId != null && groupId.trim().isNotEmpty)
        ? 'group:${groupId.trim()}'
        : 'direct';
    final now = _clock().toUtc();
    final lastAt = _lastTypingSentAt[targetKey];
    final lastValue = _lastTypingValue[targetKey];
    if (!typing) {
      // «Не печатает» отправляем только после активного «печатает…»,
      // и всегда сразу (без троттлинга).
      if (lastValue != true) {
        return;
      }
    } else if (lastValue == true &&
        lastAt != null &&
        now.difference(lastAt) < typingSendInterval) {
      // Повторное «печатает…» в пределах интервала не отправляем.
      return;
    }
    final prevValue = _lastTypingValue[targetKey];
    final prevAt = _lastTypingSentAt[targetKey];
    // Резервируем состояние троттлинга заранее, чтобы параллельные вызовы
    // из onChanged не отправили несколько RPC подряд.
    _lastTypingValue[targetKey] = typing;
    _lastTypingSentAt[targetKey] = now;
    if (groupId != null && groupId.trim().isNotEmpty) {
      final group = await _groupById(groupId.trim());
      final connections = group == null
          ? const <SecureConnection>[]
          : await _groupConnections(group);
      if (connections.isEmpty) {
        // Группа не найдена или ни один участник не на связи — возвращаем
        // троттлинг, чтобы первое «печатает…» после подключения ушло сразу.
        _restoreTypingThrottle(targetKey, prevValue, prevAt);
        return;
      }
      await Future.wait(<Future<void>>[
        for (final connection in connections)
          () async {
            try {
              await connection.request(
                'chat_typing',
                params: <String, dynamic>{
                  'typing': typing,
                  'senderName': _localName,
                },
                timeout: const Duration(seconds: 5),
              );
            } catch (_) {
              // Ошибка одного участника не должна ломать рассылку остальным.
            }
          }(),
      ]);
      return;
    }
    final connection = await _connectionOrNull();
    if (connection == null) {
      // Соединения нет — возвращаем состояние троттлинга, чтобы первое
      // «печатает…» после подключения ушло сразу.
      _restoreTypingThrottle(targetKey, prevValue, prevAt);
      return;
    }
    try {
      await connection.request(
        'chat_typing',
        params: <String, dynamic>{'typing': typing, 'senderName': _localName},
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      // Индикатор набора не критичен для доставки сообщений.
    }
  }

  void _restoreTypingThrottle(String key, bool? prevValue, DateTime? prevAt) {
    if (prevValue == null) {
      _lastTypingValue.remove(key);
    } else {
      _lastTypingValue[key] = prevValue;
    }
    if (prevAt == null) {
      _lastTypingSentAt.remove(key);
    } else {
      _lastTypingSentAt[key] = prevAt;
    }
  }

  /// Обрабатывает входящий RPC `chat_typing`.
  void handleIncomingTyping(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) {
    final remoteId = connection.remoteDeviceId ?? '';
    if (remoteId.isEmpty) {
      return;
    }
    final rawTyping = params['typing'];
    final typing = rawTyping == true || '$rawTyping' == 'true';
    final rawName = '${params['senderName'] ?? ''}'.trim();
    final senderName = rawName.isEmpty
        ? (connection.peer?.name ?? '').trim()
        : rawName;
    final now = _clock().toUtc();
    final event = typing
        ? ChatTypingEvent(
            peerId: remoteId,
            senderName: senderName,
            typing: true,
            expiresAt: now.add(typingTimeout),
          )
        : ChatTypingEvent(
            peerId: remoteId,
            senderName: senderName,
            typing: false,
            expiresAt: now,
          );
    if (typing) {
      _typing[remoteId] = event;
    } else {
      _typing.remove(remoteId);
    }
    if (!_typingController.isClosed) {
      _typingController.add(event);
    }
  }

  /// Печатает ли сейчас устройство [peerId] (с учётом истечения тайм-аута).
  bool isPeerTyping(String peerId) {
    final event = _typing[peerId];
    if (event == null || !event.typing) {
      return false;
    }
    final now = _clock().toUtc();
    if (now.isBefore(event.expiresAt)) {
      return true;
    }
    _typing.remove(peerId);
    return false;
  }

  /// Активное состояние «печатает…» для устройства [peerId]. Если событие
  /// истекло или отсутствует — возвращает `null`.
  ChatTypingEvent? typingStateFor(String peerId) {
    final event = _typing[peerId];
    if (event == null) {
      return null;
    }
    final now = _clock().toUtc();
    if (!event.typing || !now.isBefore(event.expiresAt)) {
      _typing.remove(peerId);
      return null;
    }
    return event;
  }

  // ---------------------------------------------------------------------------
  // Отправка сообщений
  // ---------------------------------------------------------------------------

  ChatMessageRow _buildMessage({
    required String id,
    required SecureConnection? connection,
    required String body,
    required DateTime sentAt,
    required String status,
    String attachmentName = '',
    String attachmentPath = '',
    int attachmentSize = 0,
    String replyToId = '',
    String replyPreview = '',
    String reaction = '',
    String kind = 'text',
    int voiceDurationMs = 0,
    String groupId = '',
  }) {
    return ChatMessageRow(
      id: id,
      peerId: connection?.remoteDeviceId ?? '',
      senderName: _localName,
      body: body,
      outgoing: true,
      status: status,
      attachmentName: attachmentName,
      attachmentPath: attachmentPath,
      attachmentSize: attachmentSize,
      sentAt: sentAt,
      replyToId: replyToId,
      replyPreview: replyPreview,
      reaction: reaction,
      kind: kind,
      voiceDurationMs: voiceDurationMs,
      groupId: groupId,
      isPinned: false,
      pinnedAt: null,
    );
  }

  ChatMessagesCompanion _toCompanion(ChatMessageRow message) {
    return ChatMessagesCompanion.insert(
      id: message.id,
      peerId: Value(message.peerId),
      senderName: Value(message.senderName),
      body: message.body,
      outgoing: Value(message.outgoing),
      status: Value(message.status),
      attachmentName: Value(message.attachmentName),
      attachmentPath: Value(message.attachmentPath),
      attachmentSize: Value(message.attachmentSize),
      sentAt: message.sentAt,
      replyToId: Value(message.replyToId),
      replyPreview: Value(message.replyPreview),
      reaction: Value(message.reaction),
      kind: Value(message.kind),
      voiceDurationMs: Value(message.voiceDurationMs),
      groupId: Value(message.groupId),
      isPinned: Value(message.isPinned),
      pinnedAt: Value(message.pinnedAt),
    );
  }

  Future<void> _persist(ChatMessageRow message) async {
    await _db.upsertChatMessage(_toCompanion(message));
  }

  void _emitMessage(ChatMessageRow message) {
    if (!_eventsController.isClosed) {
      _eventsController.add(message);
    }
  }

  Map<String, dynamic> _pushParams({
    required String id,
    required String body,
    required DateTime sentAt,
    String attachmentName = '',
    int attachmentSize = 0,
    String replyToId = '',
    String replyPreview = '',
    String kind = 'text',
    int voiceDurationMs = 0,
    String groupId = '',
    String groupName = '',
    List<String> groupMemberIds = const <String>[],
    Map<String, String> groupMemberNames = const <String, String>{},
  }) {
    return <String, dynamic>{
      'id': id,
      'senderName': _localName,
      'body': body,
      'sentAt': sentAt.millisecondsSinceEpoch,
      if (attachmentName.isNotEmpty) 'attachmentName': attachmentName,
      if (attachmentSize > 0) 'attachmentSize': attachmentSize,
      if (replyToId.isNotEmpty) 'replyToId': replyToId,
      if (replyPreview.isNotEmpty) 'replyPreview': replyPreview,
      if (kind != 'text') 'kind': kind,
      if (voiceDurationMs > 0) 'voiceDurationMs': voiceDurationMs,
      if (groupId.isNotEmpty) 'groupId': groupId,
      if (groupId.isNotEmpty) 'groupName': groupName,
      if (groupId.isNotEmpty) 'groupMemberIds': groupMemberIds,
      if (groupId.isNotEmpty) 'groupMemberNames': groupMemberNames,
    };
  }

  Future<ChatGroup?> _groupById(String groupId) async {
    if (groupId.isEmpty) {
      return null;
    }
    for (final group in await loadGroups()) {
      if (group.id == groupId) {
        return group;
      }
    }
    return null;
  }

  /// Отправляет текстовое сообщение. Если соединения нет или отправка не
  /// удалась, сообщение сохраняется в очереди (`status == 'pending'`) и будет
  /// отправлено автоматически при следующем подключении к партнёру.
  Future<ChatMessageRow> sendMessage(
    String text, {
    String replyToId = '',
    String replyPreview = '',
    String groupId = '',
  }) async {
    final body = text.trim();
    if (body.isEmpty) {
      throw const ChatException('Введите текст сообщения');
    }
    final id = _newId();
    final now = _clock().toUtc();
    if (groupId.isNotEmpty) {
      return _sendGroupText(
        id: id,
        groupId: groupId,
        body: body,
        sentAt: now,
        replyToId: replyToId,
        replyPreview: replyPreview,
      );
    }
    final connection = await _connectionOrNull();
    if (connection != null) {
      try {
        await connection.request(
          'chat_push',
          params: _pushParams(
            id: id,
            body: body,
            sentAt: now,
            replyToId: replyToId,
            replyPreview: replyPreview,
          ),
          timeout: const Duration(seconds: 12),
        );
        final message = _buildMessage(
          id: id,
          connection: connection,
          body: body,
          sentAt: now,
          status: 'sent',
          replyToId: replyToId,
          replyPreview: replyPreview,
        );
        await _persist(message);
        _emitMessage(message);
        await _log(
          fileName: connection.peer?.name ?? 'LAN-чат',
          direction: 'chat',
          message: 'Сообщение отправлено в LAN-чат (${body.length} симв.).',
        );
        return message;
      } on RemoteCallException {
        // Партнёр не принял сообщение — отправим из очереди позже.
      } catch (_) {
        // Обрыв соединения — оставляем сообщение в очереди.
      }
    }
    final pending = _buildMessage(
      id: id,
      connection: connection,
      body: body,
      sentAt: now,
      status: 'pending',
      replyToId: replyToId,
      replyPreview: replyPreview,
    );
    await _persist(pending);
    _emitMessage(pending);
    await _log(
      fileName: connection?.peer?.name ?? 'LAN-чат',
      direction: 'chat',
      message:
          'Сообщение добавлено в очередь отправки LAN-чата (${body.length} симв.).',
    );
    return pending;
  }

  Future<ChatMessageRow> _sendGroupText({
    required String id,
    required String groupId,
    required String body,
    required DateTime sentAt,
    String replyToId = '',
    String replyPreview = '',
  }) async {
    final group = await _groupById(groupId);
    final connections = group == null
        ? const <SecureConnection>[]
        : await _groupConnections(group);
    var delivered = 0;
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_push',
          params: _pushParams(
            id: id,
            body: body,
            sentAt: sentAt,
            replyToId: replyToId,
            replyPreview: replyPreview,
            groupId: groupId,
            groupName: group?.name ?? '',
            groupMemberIds: group?.memberIds ?? const <String>[],
            groupMemberNames: group?.memberNames ?? const <String, String>{},
          ),
          timeout: const Duration(seconds: 12),
        );
        delivered++;
      } catch (_) {
        // Недоступному участнику сообщение уйдёт при следующей отправке очереди.
      }
    }
    final message = _buildMessage(
      id: id,
      connection: delivered > 0 ? connections.first : null,
      body: body,
      sentAt: sentAt,
      status: delivered > 0 ? 'sent' : 'pending',
      replyToId: replyToId,
      replyPreview: replyPreview,
      groupId: groupId,
    );
    await _persist(message);
    _emitMessage(message);
    await _log(
      fileName: group?.name ?? 'Групповой чат',
      direction: 'chat',
      message:
          'Сообщение отправлено участникам группы ($delivered из ${group?.memberIds.length ?? 0}).',
    );
    return message;
  }

  /// Отправляет файл как вложение чата с необязательной подписью.
  Future<ChatMessageRow> sendAttachment(
    String localPath, {
    String caption = '',
    String replyToId = '',
    String replyPreview = '',
    String groupId = '',
    String kind = 'file',
    int voiceDurationMs = 0,
  }) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw ChatException('Файл не найден: $localPath');
    }
    final size = await file.length();
    if (size > 200 * 1024 * 1024) {
      throw const ChatException(
        'Вложение больше 200 МБ — используйте удалённый проводник',
      );
    }
    final fileName = p.basename(localPath);
    final body = caption.trim();
    final id = _newId();
    final now = _clock().toUtc();
    if (groupId.isNotEmpty) {
      return _sendGroupAttachment(
        id: id,
        groupId: groupId,
        localPath: localPath,
        fileName: fileName,
        size: size,
        body: body,
        sentAt: now,
        replyToId: replyToId,
        replyPreview: replyPreview,
        kind: kind,
        voiceDurationMs: voiceDurationMs,
      );
    }
    final connection = await _connectionOrNull();
    if (connection == null) {
      final pending = _buildMessage(
        id: id,
        connection: null,
        body: body,
        sentAt: now,
        status: 'pending',
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
        replyToId: replyToId,
        replyPreview: replyPreview,
        kind: kind,
        voiceDurationMs: voiceDurationMs,
      );
      await _persist(pending);
      _emitMessage(pending);
      return pending;
    }
    var pushed = false;
    try {
      await connection.request(
        'chat_push',
        params: _pushParams(
          id: id,
          body: body,
          sentAt: now,
          attachmentName: fileName,
          attachmentSize: size,
          replyToId: replyToId,
          replyPreview: replyPreview,
          kind: kind,
          voiceDurationMs: voiceDurationMs,
        ),
        timeout: const Duration(seconds: 12),
      );
      pushed = true;
      final uploader = _attachmentUploader;
      if (uploader == null) {
        throw const ChatException('Отправка вложений недоступна');
      }
      await uploader(connection, id, localPath);
      final message = _buildMessage(
        id: id,
        connection: connection,
        body: body,
        sentAt: now,
        status: 'sent',
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
        replyToId: replyToId,
        replyPreview: replyPreview,
        kind: kind,
        voiceDurationMs: voiceDurationMs,
      );
      await _persist(message);
      _emitMessage(message);
      await _log(
        fileName: fileName,
        direction: 'chat',
        message: kind == 'voice'
            ? 'Голосовое сообщение отправлено в LAN-чат ($size байт).'
            : 'Вложение отправлено в LAN-чат ($size байт).',
      );
      return message;
    } catch (error) {
      // Если соединения уже нет — оставляем в очереди, иначе помечаем ошибкой.
      final status = pushed && connection.isClosed
          ? 'pending'
          : (pushed ? 'failed' : 'pending');
      final message = _buildMessage(
        id: id,
        connection: connection,
        body: body,
        sentAt: now,
        status: status,
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
        replyToId: replyToId,
        replyPreview: replyPreview,
        kind: kind,
        voiceDurationMs: voiceDurationMs,
      );
      await _persist(message);
      _emitMessage(message);
      await _log(
        fileName: fileName,
        direction: 'chat',
        message: status == 'pending'
            ? 'Вложение добавлено в очередь LAN-чата.'
            : 'Не удалось отправить вложение LAN-чата: $error',
      );
      return message;
    }
  }

  /// Отправляет голосовое сообщение (аудиофайл + длительность).
  Future<ChatMessageRow> sendVoice(
    String localPath, {
    required int durationMs,
    String groupId = '',
    String replyToId = '',
    String replyPreview = '',
  }) {
    return sendAttachment(
      localPath,
      groupId: groupId,
      kind: 'voice',
      voiceDurationMs: durationMs,
      replyToId: replyToId,
      replyPreview: replyPreview,
    );
  }

  /// Пересылает сообщение [message] в личный чат (`targetGroupId == null`) или
  /// в группу [targetGroupId]. Вложение пересылается, только если локальный
  /// файл ещё доступен; иначе пересылается одна подпись (если она есть).
  /// Ответы и реакции не переносятся.
  Future<ChatMessageRow> forwardMessage(
    ChatMessageRow message, {
    String? targetGroupId,
  }) async {
    final groupId = targetGroupId?.trim() ?? '';
    final body = message.body.trim();
    final hasAttachment = message.attachmentName.isNotEmpty;
    if (body.isEmpty && !hasAttachment) {
      throw const ChatException('Нечего пересылать');
    }
    if (hasAttachment) {
      final path = message.attachmentPath.trim();
      var fileAvailable = false;
      if (path.isNotEmpty) {
        try {
          fileAvailable = await File(path).exists();
        } catch (_) {
          fileAvailable = false;
        }
      }
      if (fileAvailable) {
        return sendAttachment(path, caption: body, groupId: groupId);
      }
      if (body.isNotEmpty) {
        return sendMessage(body, groupId: groupId);
      }
      throw const ChatException('Вложение недоступно для пересылки');
    }
    return sendMessage(body, groupId: groupId);
  }

  /// Строит текстовый экспорт переписки (транскрипт) по возрастанию времени
  /// отправки. Системные сообщения оформляются отдельной строкой, вложения и
  /// голосовые отмечаются в квадратных скобках.
  static String buildChatTranscript(
    List<ChatMessageRow> messages, {
    String title = 'LAN Sync — LAN-чат',
  }) {
    final sorted = List<ChatMessageRow>.of(messages)
      ..sort((a, b) {
        final byTime = a.sentAt.compareTo(b.sentAt);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    final buffer = StringBuffer()
      ..writeln(title)
      ..writeln();
    if (sorted.isEmpty) {
      buffer.writeln('Сообщений нет.');
      return buffer.toString();
    }
    String two(int value) => value.toString().padLeft(2, '0');
    for (final message in sorted) {
      if (message.kind == 'system') {
        buffer.writeln('— ${message.body} —');
        continue;
      }
      final local = message.sentAt.toLocal();
      final stamp =
          '${two(local.day)}.${two(local.month)}.${local.year.toString().padLeft(4, '0')} '
          '${two(local.hour)}:${two(local.minute)}';
      final sender = message.senderName.trim().isNotEmpty
          ? message.senderName.trim()
          : (message.outgoing ? 'Вы' : 'Собеседник');
      final line = StringBuffer('[$stamp] $sender:');
      final body = message.body.trim();
      if (body.isNotEmpty) {
        line.write(' $body');
      }
      if (message.kind == 'voice') {
        final seconds = (message.voiceDurationMs / 1000).round();
        line.write(' [голосовое, $seconds с]');
      } else if (message.attachmentName.isNotEmpty) {
        line.write(
          ' [вложение: ${message.attachmentName}, '
          '${_formatTranscriptSize(message.attachmentSize)}]',
        );
      }
      buffer.writeln(line.toString());
    }
    return buffer.toString();
  }

  static String _formatTranscriptSize(int bytes) {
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
    return '${(mb / 1024).toStringAsFixed(2)} ГБ';
  }

  Future<ChatMessageRow> _sendGroupAttachment({
    required String id,
    required String groupId,
    required String localPath,
    required String fileName,
    required int size,
    required String body,
    required DateTime sentAt,
    String replyToId = '',
    String replyPreview = '',
    String kind = 'file',
    int voiceDurationMs = 0,
  }) async {
    final group = await _groupById(groupId);
    final connections = group == null
        ? const <SecureConnection>[]
        : await _groupConnections(group);
    final uploader = _attachmentUploader;
    var delivered = 0;
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_push',
          params: _pushParams(
            id: id,
            body: body,
            sentAt: sentAt,
            attachmentName: fileName,
            attachmentSize: size,
            replyToId: replyToId,
            replyPreview: replyPreview,
            kind: kind,
            voiceDurationMs: voiceDurationMs,
            groupId: groupId,
            groupName: group?.name ?? '',
            groupMemberIds: group?.memberIds ?? const <String>[],
            groupMemberNames: group?.memberNames ?? const <String, String>{},
          ),
          timeout: const Duration(seconds: 12),
        );
        if (uploader != null) {
          await uploader(connection, id, localPath);
        }
        delivered++;
      } catch (_) {
        // Пропускаем недоступного участника.
      }
    }
    final message = _buildMessage(
      id: id,
      connection: delivered > 0 ? connections.first : null,
      body: body,
      sentAt: sentAt,
      status: delivered > 0 ? 'sent' : 'pending',
      attachmentName: fileName,
      attachmentPath: localPath,
      attachmentSize: size,
      replyToId: replyToId,
      replyPreview: replyPreview,
      kind: kind,
      voiceDurationMs: voiceDurationMs,
      groupId: groupId,
    );
    await _persist(message);
    _emitMessage(message);
    await _log(
      fileName: group?.name ?? 'Групповой чат',
      direction: 'chat',
      message:
          'Вложение отправлено участникам группы ($delivered из ${group?.memberIds.length ?? 0}).',
    );
    return message;
  }

  /// Пытается отправить все сообщения со статусом `pending` при появлении
  /// защищённого соединения.
  Future<void> flushPendingMessages() async {
    if (_flushing) {
      return;
    }
    final rows = await _db.getChatMessages();
    final pending = rows
        .where((message) => message.outgoing && message.status == 'pending')
        .toList(growable: false);
    if (pending.isEmpty) {
      return;
    }
    _flushing = true;
    try {
      final needsDirect = pending.any((message) => message.groupId.isEmpty);
      SecureConnection? connection;
      if (needsDirect) {
        connection = await _connectionOrNull();
      }
      for (final message in pending) {
        if (message.groupId.isNotEmpty) {
          await _flushGroupMessage(message);
          continue;
        }
        final direct = connection;
        if (direct == null || direct.isClosed) {
          continue;
        }
        if (message.attachmentName.isNotEmpty) {
          final localPath = message.attachmentPath;
          if (localPath.isEmpty || !await File(localPath).exists()) {
            await _db.setChatMessageStatus(message.id, 'failed');
            continue;
          }
          try {
            await direct.request(
              'chat_push',
              params: _pushParams(
                id: message.id,
                body: message.body,
                sentAt: message.sentAt,
                attachmentName: message.attachmentName,
                attachmentSize: message.attachmentSize,
                replyToId: message.replyToId,
                replyPreview: message.replyPreview,
                kind: message.kind,
                voiceDurationMs: message.voiceDurationMs,
              ),
              timeout: const Duration(seconds: 12),
            );
            final uploader = _attachmentUploader;
            if (uploader == null) {
              throw const ChatException('Отправка вложений недоступна');
            }
            await uploader(direct, message.id, localPath);
            await _db.setChatMessageStatus(message.id, 'sent');
            await _log(
              fileName: message.attachmentName,
              direction: 'chat',
              message: 'Вложение из очереди отправлено в LAN-чат.',
            );
          } catch (_) {
            await _db.setChatMessageStatus(message.id, 'failed');
          }
        } else {
          try {
            await direct.request(
              'chat_push',
              params: _pushParams(
                id: message.id,
                body: message.body,
                sentAt: message.sentAt,
                replyToId: message.replyToId,
                replyPreview: message.replyPreview,
              ),
              timeout: const Duration(seconds: 12),
            );
            await _db.setChatMessageStatus(message.id, 'sent');
            await _log(
              fileName: direct.peer?.name ?? 'LAN-чат',
              direction: 'chat',
              message: 'Сообщение из очереди отправлено в LAN-чат.',
            );
          } catch (_) {
            if (direct.isClosed) {
              connection = null;
              continue;
            }
            await _db.setChatMessageStatus(message.id, 'failed');
          }
        }
      }
    } finally {
      _flushing = false;
    }
  }

  Future<void> _flushGroupMessage(ChatMessageRow message) async {
    final group = await _groupById(message.groupId);
    if (group == null) {
      return;
    }
    final hasAttachment = message.attachmentName.isNotEmpty;
    final localPath = message.attachmentPath;
    final uploader = _attachmentUploader;
    if (hasAttachment) {
      if (uploader == null ||
          localPath.isEmpty ||
          !await File(localPath).exists()) {
        await _db.setChatMessageStatus(message.id, 'failed');
        return;
      }
    }
    final connections = await _groupConnections(group);
    if (connections.isEmpty) {
      return;
    }
    var delivered = 0;
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_push',
          params: _pushParams(
            id: message.id,
            body: message.body,
            sentAt: message.sentAt,
            attachmentName: message.attachmentName,
            attachmentSize: message.attachmentSize,
            replyToId: message.replyToId,
            replyPreview: message.replyPreview,
            kind: message.kind,
            voiceDurationMs: message.voiceDurationMs,
            groupId: message.groupId,
            groupName: group.name,
            groupMemberIds: group.memberIds,
            groupMemberNames: group.memberNames,
          ),
          timeout: const Duration(seconds: 12),
        );
        if (hasAttachment && uploader != null) {
          await uploader(connection, message.id, localPath);
        }
        delivered++;
      } catch (_) {
        // Участник недоступен — повторим позже.
      }
    }
    await _db.setChatMessageStatus(
      message.id,
      delivered > 0 ? 'sent' : 'pending',
    );
  }

  /// Повторная отправка сообщения со статусом `pending`/`failed`.
  Future<void> retryMessage(String id) async {
    final existing = await _db.getChatMessage(id);
    if (existing == null || !existing.outgoing) {
      return;
    }
    await _db.setChatMessageStatus(id, 'pending');
    await flushPendingMessages();
  }

  // ---------------------------------------------------------------------------
  // Входящие события
  // ---------------------------------------------------------------------------

  /// Обрабатывает входящий `chat_push` от партнёра.
  Future<ChatMessageRow> handleIncomingPush(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final body = '${params['body'] ?? ''}'.trim();
    final attachmentName = '${params['attachmentName'] ?? ''}'.trim();
    final attachmentSize = (params['attachmentSize'] as num?)?.toInt() ?? 0;
    if (body.isEmpty && attachmentName.isEmpty) {
      throw const ChatException('Пустое сообщение LAN-чата');
    }
    final rawId = '${params['id'] ?? ''}'.trim();
    final id = rawId.isEmpty ? _newId() : rawId;
    final sender = '${params['senderName'] ?? ''}'.trim();
    final senderName = sender.isEmpty
        ? (connection.peer?.name ?? 'Сопряжённое устройство')
        : sender;
    final sentRaw = params['sentAt'];
    final sentAt = sentRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(sentRaw.toInt(), isUtc: true)
        : _clock().toUtc();
    final groupId = '${params['groupId'] ?? ''}'.trim();
    final kindRaw = '${params['kind'] ?? ''}'.trim();
    final kind = kindRaw.isEmpty ? 'text' : kindRaw;
    final replyToId = '${params['replyToId'] ?? ''}'.trim();
    final replyPreview = '${params['replyPreview'] ?? ''}'.trim();
    final voiceDurationMs = (params['voiceDurationMs'] as num?)?.toInt() ?? 0;
    if (groupId.isNotEmpty) {
      await _rememberIncomingGroup(
        groupId: groupId,
        params: params,
        senderName: senderName,
        senderId: connection.remoteDeviceId ?? '',
      );
    }
    final existing = await _db.getChatMessage(id);
    final remoteId = connection.remoteDeviceId ?? '';
    if (existing != null) {
      if (existing.outgoing) {
        throw const ChatException(
          'Попытка перезаписать исходящее сообщение LAN-чата',
        );
      }
      if (existing.groupId != groupId) {
        throw const ChatException(
          'Несоответствие группового чата для входящего сообщения',
        );
      }
      if (!await _isRemoteAllowedForMessage(existing, remoteId)) {
        throw const ChatException(
          'Сообщение принадлежит другой беседе или устройству',
        );
      }
    }
    final preservePath =
        existing != null &&
            existing.attachmentName == attachmentName &&
            existing.attachmentPath.isNotEmpty
        ? existing.attachmentPath
        : '';
    final message = ChatMessageRow(
      id: id,
      peerId: connection.remoteDeviceId ?? '',
      senderName: senderName,
      body: body,
      outgoing: false,
      status: 'sent',
      attachmentName: attachmentName,
      attachmentPath: preservePath,
      attachmentSize: attachmentSize,
      sentAt: sentAt,
      replyToId: replyToId,
      replyPreview: replyPreview,
      reaction: existing?.reaction ?? '',
      kind: kind,
      voiceDurationMs: voiceDurationMs,
      groupId: groupId,
      // Локальное закрепление не перезаписывается входящей синхронизацией.
      isPinned: existing?.isPinned ?? false,
      pinnedAt: existing?.pinnedAt,
    );
    await _db.upsertChatMessage(_toCompanion(message));
    _emitMessage(message);
    await _log(
      fileName: senderName,
      direction: 'chat',
      message: attachmentName.isEmpty
          ? 'Получено сообщение LAN-чата (${body.length} симв.).'
          : 'Получено вложение LAN-чата: $attachmentName ($attachmentSize байт).',
    );
    return message;
  }

  Future<void> _rememberIncomingGroup({
    required String groupId,
    required Map<String, dynamic> params,
    required String senderName,
    required String senderId,
  }) async {
    final groups = List<ChatGroup>.of(await loadGroups());
    final index = groups.indexWhere((group) => group.id == groupId);
    if (index >= 0) {
      return;
    }
    final rawIds = params['groupMemberIds'];
    final rawNames = params['groupMemberNames'];
    final memberIds = <String>[];
    final memberNames = <String, String>{};
    if (rawIds is List) {
      for (final item in rawIds) {
        final value = '$item'.trim();
        if (value.isNotEmpty && !memberIds.contains(value)) {
          memberIds.add(value);
        }
      }
    }
    if (rawNames is Map) {
      rawNames.forEach((key, value) => memberNames['$key'] = '$value');
    }
    if (senderId.isNotEmpty && !memberIds.contains(senderId)) {
      memberIds.add(senderId);
    }
    memberNames.putIfAbsent(senderId, () => senderName);
    final groupName = '${params['groupName'] ?? ''}'.trim();
    groups.add(
      ChatGroup(
        id: groupId,
        name: groupName.isEmpty ? 'Группа' : groupName,
        memberIds: memberIds,
        memberNames: memberNames,
        createdAt: _clock().toUtc(),
      ),
    );
    await _saveGroups(groups);
  }

  /// Устанавливает реакцию-эмодзи на сообщение и синхронизирует её с партнёром.
  Future<void> setReaction(String messageId, String emoji) async {
    final message = await _db.getChatMessage(messageId);
    if (message == null) {
      return;
    }
    final normalized = message.reaction == emoji ? '' : emoji;
    await _db.setChatReaction(messageId, normalized);
    final connections = <SecureConnection>[];
    if (message.groupId.isNotEmpty) {
      final group = await _groupById(message.groupId);
      if (group != null) {
        connections.addAll(await _groupConnections(group));
      }
    } else {
      final connection = await _connectionOrNull();
      if (connection != null) {
        connections.add(connection);
      }
    }
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_react',
          params: <String, dynamic>{'id': messageId, 'reaction': normalized},
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {
        // Реакция синхронизируется при следующем обмене, если партнёр офлайн.
      }
    }
    final updated = await _db.getChatMessage(messageId);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  /// Редактирует исходящее текстовое сообщение и синхронизирует правку с
  /// собеседником/участниками группы (`chat_edit`). Если текст не изменился,
  /// возвращает сообщение без отправки RPC.
  Future<ChatMessageRow> editMessage(String id, String newBody) async {
    final body = newBody.trim();
    if (body.isEmpty) {
      throw const ChatException('Текст сообщения не может быть пустым');
    }
    if (body.length > maxEditLength) {
      throw const ChatException('Слишком длинное сообщение');
    }
    final message = await _db.getChatMessage(id);
    if (message == null) {
      throw const ChatException('Сообщение не найдено');
    }
    if (!message.outgoing) {
      throw const ChatException(
        'Редактировать можно только исходящие сообщения',
      );
    }
    if (message.kind != 'text' || message.attachmentName.isNotEmpty) {
      throw const ChatException(
        'Редактировать можно только текстовые сообщения',
      );
    }
    if (message.body == body) {
      return message;
    }
    final now = _clock().toUtc();
    await _db.setChatMessageEdited(id, body, now);
    final updated = await _db.getChatMessage(id);
    final result = updated ?? message;
    _emitMessage(result);
    final connections = <SecureConnection>[];
    if (message.groupId.isNotEmpty) {
      final group = await _groupById(message.groupId);
      if (group != null) {
        connections.addAll(await _groupConnections(group));
      }
    } else {
      final connection = await _connectionOrNull();
      if (connection != null) {
        connections.add(connection);
      }
    }
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_edit',
          params: <String, dynamic>{
            'id': id,
            'body': body,
            'editedAt': now.millisecondsSinceEpoch,
          },
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {
        // Партнёр недоступен — локальная правка уже сохранена.
      }
    }
    return result;
  }

  /// Обрабатывает RPC `chat_edit` (правка входящего сообщения его автором).
  Future<void> handleIncomingEdit(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final id = '${params['id'] ?? ''}'.trim();
    final body = '${params['body'] ?? ''}'.trim();
    if (id.isEmpty || body.isEmpty || body.length > maxEditLength) {
      return;
    }
    final existing = await _db.getChatMessage(id);
    if (existing == null || existing.outgoing) {
      return;
    }
    if (!await _isRemoteAllowedForMessage(
      existing,
      connection.remoteDeviceId ?? '',
    )) {
      return;
    }
    if (existing.kind != 'text' || existing.attachmentName.isNotEmpty) {
      return;
    }
    final rawEditedAt = params['editedAt'];
    var editedAt = rawEditedAt is num && rawEditedAt.toInt() > 0
        ? DateTime.fromMillisecondsSinceEpoch(rawEditedAt.toInt(), isUtc: true)
        : _clock().toUtc();
    if (editedAt.isBefore(existing.sentAt)) {
      editedAt = existing.sentAt;
    }
    await _db.setChatMessageEdited(id, body, editedAt);
    final updated = await _db.getChatMessage(id);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  /// Проверяет, что удалённое устройство [remoteId] вправе изменять/удалять
  /// сообщение [message] (своя беседа или участник группового чата).
  Future<bool> _isRemoteAllowedForMessage(
    ChatMessageRow message,
    String remoteId,
  ) async {
    if (remoteId.isEmpty) {
      return false;
    }
    if (message.peerId == remoteId) {
      return true;
    }
    if (message.groupId.isNotEmpty) {
      final group = await _groupById(message.groupId);
      if (group != null && group.memberIds.contains(remoteId)) {
        return true;
      }
    }
    return false;
  }

  /// Обрабатывает RPC `chat_react`.
  Future<void> handleIncomingReaction(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final id = '${params['id'] ?? ''}'.trim();
    final reaction = '${params['reaction'] ?? ''}'.trim();
    if (id.isEmpty) {
      return;
    }
    final existing = await _db.getChatMessage(id);
    if (existing == null) {
      return;
    }
    if (!await _isRemoteAllowedForMessage(
      existing,
      connection.remoteDeviceId ?? '',
    )) {
      return;
    }
    await _db.setChatReaction(id, reaction);
    final updated = await _db.getChatMessage(id);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  /// Сохраняет путь к принятому вложению чата (вызывается движком после push).
  Future<void> setAttachmentPath(String messageId, String path) async {
    await _db.setChatAttachmentPath(messageId, path);
    final updated = await _db.getChatMessage(messageId);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  /// Удаляет сообщение локально и (если есть соединение) на сопряжённом устройстве.
  Future<void> deleteMessage(String id) async {
    final message = await _db.getChatMessage(id);
    final connections = <SecureConnection>[];
    if (message != null && message.groupId.isNotEmpty) {
      final group = await _groupById(message.groupId);
      if (group != null) {
        connections.addAll(await _groupConnections(group));
      }
    } else {
      final connection = await _connectionOrNull();
      if (connection != null) {
        connections.add(connection);
      }
    }
    for (final connection in connections) {
      try {
        await connection.request(
          'chat_delete',
          params: <String, dynamic>{'id': id},
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {
        // Удалим локально, даже если партнёр сейчас недоступен.
      }
    }
    await _db.deleteChatMessage(id);
  }

  /// Обрабатывает RPC `chat_delete` от партнёра.
  Future<void> handleIncomingDelete(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final id = '${params['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      return;
    }
    final existing = await _db.getChatMessage(id);
    if (existing == null) {
      return;
    }
    if (!await _isRemoteAllowedForMessage(
      existing,
      connection.remoteDeviceId ?? '',
    )) {
      return;
    }
    await _db.deleteChatMessage(id);
  }

  /// Помечает входящие сообщения прочитанными и отправляет квитанцию `chat_read`.
  Future<void> markIncomingRead() async {
    final rows = await _db.getChatMessages();
    final ids = rows
        .where(
          (message) =>
              !message.outgoing &&
              message.kind != 'system' &&
              message.status != 'read',
        )
        .map((message) => message.id)
        .toList(growable: false);
    if (ids.isEmpty) {
      return;
    }
    // Соединение запрашиваем только когда действительно есть непрочитанные:
    // открытие чата без новых сообщений не должно инициировать discovery.
    final connection = await _connectionOrNull();
    if (connection == null) {
      return;
    }
    try {
      await connection.request(
        'chat_read',
        params: <String, dynamic>{'ids': ids},
        timeout: const Duration(seconds: 8),
      );
      for (final id in ids) {
        await _db.setChatMessageStatus(id, 'read');
      }
    } catch (_) {
      // Квитанция отправится при следующем открытии чата/появлении связи.
    }
  }

  /// Обрабатывает RPC `chat_read`: помечает исходящие сообщения прочитанными.
  Future<void> handleIncomingRead(Map<String, dynamic> params) async {
    final raw = params['ids'];
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      final id = '$item';
      final existing = await _db.getChatMessage(id);
      if (existing != null &&
          existing.outgoing &&
          existing.status != 'pending' &&
          existing.status != 'failed' &&
          existing.status != 'read') {
        await _db.setChatMessageStatus(id, 'read');
        final updated = await _db.getChatMessage(id);
        if (updated != null) {
          _emitMessage(updated);
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Chat 2.1: пагинация, поиск по истории, вложения и закрепления
  // ---------------------------------------------------------------------------

  /// Ключ группового чата для [ChatThreadPins]: `group:<groupId>`.
  static String threadKeyForGroup(String groupId) =>
      ChatThreadKey.group(groupId);

  /// Ключ личного чата для [ChatThreadPins]: `direct:<peerId>` (без [peerId] —
  /// общая лента личных сообщений `direct:`).
  static String threadKeyForDirect({String peerId = ''}) =>
      ChatThreadKey.direct(peerId);

  /// Страница истории беседы (keyset-пагинация, старые сообщения — через
  /// [before] = курсор самого старого загруженного сообщения).
  Future<ChatMessagePage> loadMessagesPage({
    String? groupId,
    String? peerId,
    bool personalOnly = false,
    bool pinnedOnly = false,
    String? kind,
    int limit = 50,
    ChatMessageCursor? before,
  }) {
    return _db.getChatMessagesPage(
      groupId: groupId,
      peerId: peerId,
      personalOnly: personalOnly,
      pinnedOnly: pinnedOnly,
      kind: kind,
      limit: limit,
      before: before,
    );
  }

  /// Поиск по всей истории беседы (SQL `LIKE` с экранированием `% _ \`).
  Future<ChatMessageListResult> searchMessages(
    String query, {
    String? groupId,
    String? peerId,
    bool personalOnly = false,
    String? kind,
    String? senderName,
    bool? outgoing,
    DateTime? from,
    DateTime? to,
    bool pinnedOnly = false,
    bool withAttachmentsOnly = false,
    int limit = 50,
    ChatMessageCursor? before,
  }) {
    return _db.searchChatMessages(
      query: query,
      groupId: groupId,
      peerId: peerId,
      personalOnly: personalOnly,
      kind: kind,
      senderName: senderName,
      outgoing: outgoing,
      from: from,
      to: to,
      pinnedOnly: pinnedOnly,
      withAttachmentsOnly: withAttachmentsOnly,
      limit: limit,
      before: before,
    );
  }

  /// Вложения беседы (новые сверху), фильтр [kind]: `all`/`image`/`video`/
  /// `file`/`voice`.
  Future<ChatMessageListResult> loadAttachments({
    String? groupId,
    String? peerId,
    bool personalOnly = false,
    String? kind,
    int limit = 50,
    ChatMessageCursor? before,
  }) {
    return _db.getChatAttachments(
      groupId: groupId,
      peerId: peerId,
      personalOnly: personalOnly,
      kind: kind,
      limit: limit,
      before: before,
    );
  }

  /// Закреплённые сообщения беседы (сначала недавно закреплённые).
  Future<List<ChatMessageRow>> getPinnedMessages({
    String? groupId,
    String? peerId,
    bool personalOnly = false,
    int limit = 50,
  }) {
    return _db.getPinnedChatMessages(
      groupId: groupId,
      peerId: peerId,
      personalOnly: personalOnly,
      limit: limit,
    );
  }

  /// Закрепляет/открепляет сообщение локально (не синхронизируется).
  ///
  /// Бросает [ChatException], если сообщение не найдено или превышен лимит
  /// [maxPinnedMessages] закреплённых сообщений в беседе.
  Future<void> setMessagePinned(String messageId, bool pinned) async {
    final message = await _db.getChatMessage(messageId);
    if (message == null) {
      throw const ChatException('Сообщение не найдено');
    }
    final ok = await _db.setChatMessagePinned(messageId, pinned);
    if (!ok) {
      if (pinned) {
        throw ChatException(
          'Достигнут лимит закреплённых сообщений '
          '(${AppDatabase.maxChatPinnedMessages})',
        );
      }
      throw const ChatException('Не удалось изменить закрепление сообщения');
    }
    final updated = await _db.getChatMessage(messageId);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  String _normalizeThreadKey(String raw) {
    final key = raw.trim();
    if (key.startsWith('group:')) {
      final groupId = key.substring('group:'.length).trim();
      if (groupId.isEmpty) {
        throw const ChatException('Некорректный идентификатор беседы');
      }
      return ChatThreadKey.group(groupId);
    }
    if (key.startsWith('direct:')) {
      final peerId = key.substring('direct:'.length).trim();
      return ChatThreadKey.direct(peerId);
    }
    throw const ChatException('Некорректный идентификатор беседы');
  }

  /// Закрепляет беседу локально ([threadKey] — см. [threadKeyForGroup] /
  /// [threadKeyForDirect]). Пины бесед не синхронизируются.
  Future<void> pinThread(String threadKey) async {
    final key = _normalizeThreadKey(threadKey);
    await _db.setChatThreadPinned(key, true, pinnedAt: _clock().toUtc());
  }

  /// Снимает локальное закрепление беседы.
  Future<void> unpinThread(String threadKey) async {
    final key = threadKey.trim();
    if (key.isEmpty) {
      return;
    }
    await _db.setChatThreadPinned(key, false);
  }

  /// Все локально закреплённые беседы (недавно закреплённые сверху).
  Future<List<ChatThreadPinRow>> loadPinnedThreads() => _db.getChatThreadPins();

  Future<bool> isThreadPinned(String threadKey) =>
      _db.isChatThreadPinned(threadKey.trim());

  /// Все сообщения беседы без ограничения по количеству (для экспорта).
  Future<List<ChatMessageRow>> loadAllConversationMessages({
    String groupId = '',
    String? peerId,
  }) {
    return _db.getAllChatMessagesForConversation(
      groupId: groupId,
      peerId: peerId,
    );
  }

  /// Уникальные отправители беседы (для фильтра поиска).
  Future<List<String>> loadSenders({
    String? groupId,
    String? peerId,
    bool personalOnly = false,
  }) {
    return _db.getChatMessageSenders(
      groupId: groupId,
      peerId: peerId,
      personalOnly: personalOnly,
    );
  }

  /// Очищает историю переписки (всю или с конкретным устройством).
  Future<void> clearHistory({String? peerId}) =>
      _db.clearChatMessages(peerId: peerId);

  Future<void> _log({
    required String fileName,
    required String direction,
    required String message,
  }) async {
    try {
      await _db.addLog(
        category: FileCategory.custom.name,
        fileName: fileName,
        direction: direction,
        status: SyncLogStatus.success.name,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать LAN-чат.
    }
  }

  /// Освобождает потоки событий.
  Future<void> dispose() async {
    _typing.clear();
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
    if (!_presenceController.isClosed) {
      await _presenceController.close();
    }
    if (!_typingController.isClosed) {
      await _typingController.close();
    }
  }
}
