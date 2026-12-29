/// Локальная база данных LAN Sync (Drift / SQLite).
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/crypto_service.dart';
import '../crypto/secret_store.dart';
import '../models/enums.dart';
import 'db_encryption.dart';

part 'app_database.g.dart';

/// Результат открытия базы данных вместе со статусом SQLCipher.
class AppDatabaseOpenResult {
  const AppDatabaseOpenResult({required this.db, required this.encryption});

  final AppDatabase db;
  final DbEncryptionStatus encryption;
}

/// Сопряжённые устройства (TOFU: публичный ключ Ed25519 хранится после QR-сопряжения).
@DataClassName('PairedDevice')
class PairedDevices extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get platform => text()();
  TextColumn get publicKey => text()();
  TextColumn get lastIp => text().withDefault(const Constant(''))();
  IntColumn get port => integer().withDefault(const Constant(48720))();
  DateTimeColumn get pairedAt => dateTime()();

  /// Время последней успешной синхронизации с устройством.
  DateTimeColumn get lastSyncAt => dateTime().nullable()();

  /// Публичный ключ X25519 устройства (из QR/подтверждения сопряжения).
  TextColumn get x25519PublicKey => text().withDefault(const Constant(''))();

  /// Роль устройства в сети: owner / trusted / guest.
  TextColumn get role => text().withDefault(const Constant('trusted'))();

  /// Пользовательская группа/метка устройства.
  TextColumn get groupLabel => text().withDefault(const Constant(''))();

  /// Идентификатор/отпечаток ключа E2EE (для аудита и отзыва).
  TextColumn get keyId => text().withDefault(const Constant(''))();

  /// Политика сети: auto / lanOnly / cloudOnly / wifiOnly / mobileAllowed.
  TextColumn get networkPolicy => text().withDefault(const Constant('auto'))();

  /// Время отзыва доступа (null — устройство активно).
  DateTimeColumn get revokedAt => dateTime().nullable()();

  /// Время последней активности/присутствия устройства.
  DateTimeColumn get lastSeenAt => dateTime().nullable()();

  /// Последний известный маршрут связи: lan / cloud / offline.
  TextColumn get lastRoute => text().withDefault(const Constant(''))();
}

/// История передач центра передач (Drift, schema v8).
@DataClassName('TransferHistoryRow')
@TableIndex(name: 'idx_transfer_history_updated', columns: {#updatedAt})
@TableIndex(name: 'idx_transfer_history_status', columns: {#status})
class TransferHistory extends Table {
  TextColumn get id => text()();
  TextColumn get peerId => text().withDefault(const Constant(''))();
  TextColumn get peerName => text().withDefault(const Constant(''))();
  TextColumn get fileName => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant('documents'))();
  IntColumn get receivedBytes => integer().withDefault(const Constant(0))();
  IntColumn get totalBytes => integer().withDefault(const Constant(0))();
  BoolColumn get incoming => boolean().withDefault(const Constant(false))();
  TextColumn get status => text().withDefault(const Constant('failed'))();
  TextColumn get error => text().nullable()();
  TextColumn get sha256 => text().withDefault(const Constant(''))();
  TextColumn get localPath => text().withDefault(const Constant(''))();

  /// Относительный путь файла на удалённом устройстве (для точечного повтора).
  TextColumn get remoteRelativePath => text().withDefault(const Constant(''))();

  /// Фактический маршрут передачи: lan / cloud / local.
  TextColumn get route => text().withDefault(const Constant(''))();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Правила синхронизации по категориям и папкам.
@DataClassName('SyncRule')
class SyncRules extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get category => text()();
  TextColumn get sourcePath => text().withDefault(const Constant(''))();
  TextColumn get targetSubpath => text().withDefault(const Constant(''))();
  TextColumn get direction =>
      text().withDefault(const Constant('bidirectional'))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get syncDeletions =>
      boolean().withDefault(const Constant(false))();
}

/// Индекс локальных файлов.
@DataClassName('FileIndexEntry')
@TableIndex(name: 'idx_file_index_rel_cat', columns: {#relativePath, #category})
@TableIndex(name: 'idx_file_index_state', columns: {#syncState})
class FileIndex extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get relativePath => text()();
  TextColumn get absolutePath => text()();
  TextColumn get category => text()();
  IntColumn get size => integer().withDefault(const Constant(0))();
  DateTimeColumn get modifiedAt => dateTime()();
  TextColumn get sha256 => text().withDefault(const Constant(''))();
  TextColumn get syncState => text().withDefault(const Constant('pending'))();
  DateTimeColumn get lastSyncedAt => dateTime().nullable()();

  /// Исходный относительный путь до санитайзинга/раскладки по датам.
  TextColumn get originalRelativePath => text().nullable()();
}

/// Журнал операций.
@DataClassName('SyncLogEntry')
@TableIndex(name: 'idx_sync_logs_timestamp', columns: {#timestamp})
class SyncLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get timestamp => dateTime()();
  TextColumn get category => text()();
  TextColumn get fileName => text()();
  TextColumn get direction => text()();
  TextColumn get status => text()();
  TextColumn get message => text()();
}

/// Записи встроенного хранилища паролей (пароль шифруется AES-256-GCM).
@DataClassName('PasswordEntry')
class PasswordEntries extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get username => text().withDefault(const Constant(''))();
  TextColumn get encryptedPassword => text().withDefault(const Constant(''))();
  TextColumn get url => text().withDefault(const Constant(''))();
  TextColumn get notes => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  TextColumn get tags => text().withDefault(const Constant(''))();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// История изменений паролей (старые пароли шифруются мастер-ключом Vault).
@DataClassName('PasswordHistoryEntry')
class PasswordHistories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get entryId => text()();
  TextColumn get encryptedPassword => text()();
  DateTimeColumn get changedAt => dateTime()();
}

/// Сообщения LAN-чата между сопряжёнными устройствами.
@DataClassName('ChatMessageRow')
@TableIndex(name: 'idx_chat_messages_peer_sent', columns: {#peerId, #sentAt})
@TableIndex(name: 'idx_chat_messages_group_sent', columns: {#groupId, #sentAt})
@TableIndex(name: 'idx_chat_messages_pinned', columns: {#isPinned, #sentAt})
@TableIndex(name: 'idx_chat_messages_kind_sent', columns: {#kind, #sentAt})
@TableIndex(name: 'idx_chat_messages_sent_id', columns: {#sentAt, #id})
class ChatMessages extends Table {
  TextColumn get id => text()();
  TextColumn get peerId => text().withDefault(const Constant(''))();
  TextColumn get senderName => text().withDefault(const Constant(''))();
  TextColumn get body => text()();
  BoolColumn get outgoing => boolean().withDefault(const Constant(false))();
  TextColumn get status => text().withDefault(const Constant('sent'))();
  TextColumn get attachmentName => text().withDefault(const Constant(''))();
  TextColumn get attachmentPath => text().withDefault(const Constant(''))();
  IntColumn get attachmentSize => integer().withDefault(const Constant(0))();
  DateTimeColumn get sentAt => dateTime()();

  /// Ответ на сообщение (id цитируемого сообщения) и его краткий предпросмотр.
  TextColumn get replyToId => text().withDefault(const Constant(''))();
  TextColumn get replyPreview => text().withDefault(const Constant(''))();

  /// Реакция-эмодзи на сообщение (одна на сообщение в LAN-чате).
  TextColumn get reaction => text().withDefault(const Constant(''))();

  /// Тип сообщения: text / voice / file.
  TextColumn get kind => text().withDefault(const Constant('text'))();

  /// Длительность голосового сообщения в миллисекундах.
  IntColumn get voiceDurationMs => integer().withDefault(const Constant(0))();

  /// Идентификатор группового чата (пусто — личный диалог).
  TextColumn get groupId => text().withDefault(const Constant(''))();

  /// Время редактирования сообщения (null — не редактировалось).
  DateTimeColumn get editedAt => dateTime().nullable()();

  /// Локальный флаг закрепления сообщения (не синхронизируется между
  /// устройствами; пины живут только на этом устройстве).
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();

  /// Время закрепления сообщения (UTC); null — сообщение не закреплено.
  DateTimeColumn get pinnedAt => dateTime().nullable()();

  /// Корень ветки/треда (id первого сообщения ветки; пусто — обычное сообщение).
  TextColumn get threadRootId => text().withDefault(const Constant(''))();

  /// Время мягкого удаления сообщения (null — не удалено).
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// Кто удалил сообщение (локальное имя/идентификатор).
  TextColumn get deletedBy => text().withDefault(const Constant(''))();

  /// Волна голосового сообщения (JSON-массив нормализованных амплитуд 0..1).
  TextColumn get waveformJson => text().withDefault(const Constant('[]'))();

  /// MIME-тип медиавложения (видео/аудио/изображение).
  TextColumn get mediaMime => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {id};
}

/// История редактирования и удаления сообщений LAN-чата (Chat 3.0).
@DataClassName('ChatMessageHistoryRow')
@TableIndex(name: 'idx_chat_history_message', columns: {#messageId, #timestamp})
class ChatMessageHistories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get messageId => text()();
  TextColumn get action => text()();
  TextColumn get previousBody => text().withDefault(const Constant(''))();
  TextColumn get newBody => text().withDefault(const Constant(''))();
  DateTimeColumn get timestamp => dateTime()();
  TextColumn get actorName => text().withDefault(const Constant(''))();
}

/// Обёрнутые ключи групповых чатов (шифрованные X25519+AES-GCM на каждого
/// участника; открытый групповой ключ в БД не хранится).
@DataClassName('ChatGroupKeyEnvelopeRow')
@TableIndex(name: 'idx_group_keys_group', columns: {#groupId, #epoch})
class ChatGroupKeyEnvelopes extends Table {
  TextColumn get groupId => text()();
  IntColumn get epoch => integer()();
  TextColumn get keyId => text()();
  TextColumn get memberDeviceId => text()();
  TextColumn get x25519PublicKey => text().withDefault(const Constant(''))();
  TextColumn get ephemeralPublicKey => text().withDefault(const Constant(''))();
  TextColumn get nonce => text().withDefault(const Constant(''))();
  TextColumn get ciphertext => text()();
  TextColumn get signature => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {groupId, epoch, memberDeviceId};
}

/// Локально закреплённые беседы (группы и личные чаты). Пины не
/// синхронизируются между устройствами и не пересылаются по RPC.
///
/// Формат [threadKey] (см. [ChatThreadKey]):
///  * `group:<groupId>` — групповой чат;
///  * `direct:<peerId>` — личный чат с конкретным сопряжённым устройством;
///  * `direct:` — общая лента личных сообщений (все собеседники).
@DataClassName('ChatThreadPinRow')
class ChatThreadPins extends Table {
  TextColumn get threadKey => text()();
  DateTimeColumn get pinnedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {threadKey};
}

/// Формат ключей закреплённых бесед в таблице [ChatThreadPins].
class ChatThreadKey {
  /// Общая лента личных сообщений (без привязки к конкретному устройству).
  static const String directAll = 'direct:';

  /// Ключ группового чата `group:<groupId>`.
  static String group(String groupId) => 'group:${groupId.trim()}';

  /// Ключ личного чата `direct:<peerId>`; пустой [peerId] — общая лента.
  static String direct([String peerId = '']) => 'direct:${peerId.trim()}';

  /// Ключ беседы по группе или личному собеседнику.
  static String forConversation({String groupId = '', String peerId = ''}) {
    final normalized = groupId.trim();
    if (normalized.isNotEmpty) {
      return group(normalized);
    }
    return direct(peerId);
  }
}

/// Курсор keyset-пагинации сообщений: пара `(sentAt, id)` последнего
/// загруженного сообщения (для более старых страниц — самого старого).
class ChatMessageCursor {
  const ChatMessageCursor({required this.sentAt, required this.id});

  final DateTime sentAt;
  final String id;
}

/// Страница истории сообщений (по возрастанию времени: старые → новые).
class ChatMessagePage {
  const ChatMessagePage({
    required this.messages,
    required this.hasMore,
    required this.totalCount,
    this.nextCursor,
  });

  /// Сообщения страницы в порядке возрастания `(sentAt, id)`.
  final List<ChatMessageRow> messages;

  /// Есть ли ещё более старые сообщения до начала страницы.
  final bool hasMore;

  /// Всего сообщений в беседе (с учётом фильтров, без учёта курсора/лимита).
  final int totalCount;

  /// Курсор для загрузки следующей (более старой) страницы.
  final ChatMessageCursor? nextCursor;
}

/// Результат поиска/выборки вложений: сообщения по убыванию `(sentAt, id)`.
class ChatMessageListResult {
  const ChatMessageListResult({
    required this.messages,
    required this.hasMore,
    required this.totalCount,
    this.nextCursor,
  });

  /// Найденные сообщения в порядке убывания `(sentAt, id)` (новые сверху).
  final List<ChatMessageRow> messages;

  /// Есть ли ещё более старые результаты после этой страницы.
  final bool hasMore;

  /// Всего совпадений (без учёта курсора/лимита).
  final int totalCount;

  /// Курсор для загрузки следующей страницы результатов.
  final ChatMessageCursor? nextCursor;
}

/// Медиатека LAN Sync v2.0: локальный Offline-First индекс ассетов с
/// BLAKE3-идентификацией, уровнями хранения (pinned/hot/cold) и флагами
/// синхронизации с ПК и Telegram. Координаты хранятся только в SQLCipher-БД.
@DataClassName('MediaAsset')
class MediaAssets extends Table {
  TextColumn get id => text()();
  TextColumn get blake3 => text().unique()();
  TextColumn get relativePath => text().withDefault(const Constant(''))();
  TextColumn get mimeType => text().withDefault(const Constant(''))();
  IntColumn get sizeBytes => integer().withDefault(const Constant(0))();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get modifiedAtMs => integer().withDefault(const Constant(0))();
  TextColumn get metadataJson => text().withDefault(const Constant('{}'))();
  RealColumn get latitude => real().nullable()();
  RealColumn get longitude => real().nullable()();
  IntColumn get tierLevel => integer().withDefault(const Constant(2))();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  BoolColumn get syncedLocalPc =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get syncedVerified =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get syncedTg => boolean().withDefault(const Constant(false))();
  BoolColumn get isTrashed => boolean().withDefault(const Constant(false))();
  TextColumn get privacyOverride => text().nullable()();
  TextColumn get previewPath => text().nullable()();
  IntColumn get lastAccessedAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Векторы CLIP/SigLIP в int8-квантовании (128/192 байта = 512/768 dim).
/// Хранятся в SQLCipher-БД; VectorIndex может зеркалировать их в sqlite-vec.
@DataClassName('VecClipEmbedding')
class VecClipEmbeddings extends Table {
  TextColumn get assetId =>
      text().references(MediaAssets, #id, onDelete: KeyAction.cascade)();
  IntColumn get dimensions => integer()();
  TextColumn get modelId => text().withDefault(const Constant('siglip'))();
  BlobColumn get vectorInt8 => blob()();
  RealColumn get scale => real().withDefault(const Constant(1))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {assetId};
}

/// Кластеры лиц (ArcFace-эмбеддинги, cosine-кластеризация).
@DataClassName('FaceCluster')
class FaceClusters extends Table {
  TextColumn get id => text()();
  TextColumn get label => text().nullable()();
  BlobColumn get centroid => blob().nullable()();
  IntColumn get memberCount => integer().withDefault(const Constant(0))();
  TextColumn get representativeAssetId => text().nullable()();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Детекции лиц: bbox, score и ArcFace-эмбеддинг (L2-нормализованный float32).
@DataClassName('FaceDetection')
class FaceDetections extends Table {
  TextColumn get id => text()();
  TextColumn get assetId =>
      text().references(MediaAssets, #id, onDelete: KeyAction.cascade)();
  TextColumn get clusterId => text().nullable().references(
    FaceClusters,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get bboxJson => text().withDefault(const Constant('{}'))();
  RealColumn get score => real().withDefault(const Constant(0))();
  BlobColumn get embedding => blob()();
  BoolColumn get eyesOpen => boolean().nullable()();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Провайдеры гибридного AI-роутера (облако, локальные модели, Telegram-боты).
/// Секретные ключи хранятся только в SecretStore; здесь — ссылка-идентификатор.
@DataClassName('AiProvider')
class AiProviders extends Table {
  TextColumn get id => text()();
  TextColumn get kind => text()();
  TextColumn get name => text()();
  TextColumn get endpoint => text().nullable()();
  TextColumn get botUsername => text().nullable()();
  TextColumn get modelId => text().nullable()();
  TextColumn get encryptedApiKeyRef => text().nullable()();
  BoolColumn get supportsVision =>
      boolean().withDefault(const Constant(false))();
  TextColumn get privacyLevel =>
      text().withDefault(const Constant('SANITIZED_CLOUD'))();
  IntColumn get priority => integer().withDefault(const Constant(100))();
  IntColumn get rateLimitPerMinute =>
      integer().withDefault(const Constant(15))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  TextColumn get lastStatus => text().nullable()();
  IntColumn get lastLatencyMs => integer().nullable()();
  TextColumn get lastError => text().nullable()();
  IntColumn get lastCheckedAtMs => integer().nullable()();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// AI-аннотации ассета: подпись, OCR, категория (DocRadar/SnapVault), JSON.
@DataClassName('AiAssetAnnotation')
class AiAssetAnnotations extends Table {
  TextColumn get id => text()();
  TextColumn get assetId =>
      text().references(MediaAssets, #id, onDelete: KeyAction.cascade)();
  TextColumn get captionRu => text().withDefault(const Constant(''))();
  TextColumn get extractedText => text().withDefault(const Constant(''))();
  TextColumn get detectedCategory => text().nullable()();
  TextColumn get structuredJson => text().withDefault(const Constant('{}'))();
  RealColumn get qualityScore => real().nullable()();
  TextColumn get providerId => text().nullable()();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Сессии чата AI-помощника галереи.
@DataClassName('AiChatSession')
class AiChatSessions extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get providerId => text().nullable()();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Сообщения AI-чата (стриминг сохраняется по завершении/чанками).
@DataClassName('AiChatMessage')
class AiChatMessages extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId =>
      text().references(AiChatSessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get role => text()();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get providerId => text().nullable()();
  IntColumn get latencyMs => integer().nullable()();
  IntColumn get tokens => integer().nullable()();
  TextColumn get assetIdsJson => text().withDefault(const Constant('[]'))();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Расписания автономного питания ПК (Windows Session 0 / OmniCore PowerHost).
@DataClassName('PowerSchedule')
class PowerSchedules extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get cronExpression => text().nullable()();
  IntColumn get intervalMinutes => integer().nullable()();
  IntColumn get oneTimeAtMs => integer().nullable()();
  IntColumn get activeDurationMinutes =>
      integer().withDefault(const Constant(30))();
  TextColumn get policy =>
      text().withDefault(const Constant('SMART_SYNC_WITH_CAP'))();
  TextColumn get targetState =>
      text().withDefault(const Constant('hibernate'))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();
  IntColumn get lastTriggeredAtMs => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Очередь E2EE Telegram-моста (чанки, топики, статусы, retry/ошибки).
@DataClassName('SyncQueueTgRow')
class SyncQueueTg extends Table {
  TextColumn get id => text()();
  TextColumn get assetId => text().nullable()();
  IntColumn get chunkIndex => integer().withDefault(const Constant(0))();
  IntColumn get totalChunks => integer().withDefault(const Constant(1))();
  TextColumn get topic => text().withDefault(const Constant('#inbox_media'))();
  TextColumn get direction => text().withDefault(const Constant('upload'))();
  TextColumn get status => text().withDefault(const Constant('PENDING'))();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get payloadBlake3 => text().nullable()();
  IntColumn get byteSize => integer().withDefault(const Constant(0))();
  IntColumn get createdAtMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer().withDefault(const Constant(0))();
  IntColumn get completedAtMs => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Аудит Privacy Gate и внешних AI/Telegram-действий: без секретов,
/// промптов, координат и расшифрованных персональных данных.
@DataClassName('PrivacyAuditEntry')
class PrivacyAuditEntries extends Table {
  TextColumn get id => text()();
  IntColumn get timestampMs => integer()();
  TextColumn get action => text()();
  TextColumn get providerId => text().nullable()();
  TextColumn get decision => text()();
  TextColumn get reason => text().withDefault(const Constant(''))();
  TextColumn get redactedSummary => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Записи passkeys (WebAuthn-совместимые ключи; приватный ключ шифруется Vault).
@DataClassName('PasskeyEntry')
class PasskeyEntries extends Table {
  TextColumn get id => text()();
  TextColumn get rpId => text()();
  TextColumn get rpName => text().withDefault(const Constant(''))();
  TextColumn get username => text().withDefault(const Constant(''))();
  TextColumn get userId => text().withDefault(const Constant(''))();
  TextColumn get credentialId => text()();
  TextColumn get publicKey => text()();
  TextColumn get encryptedPrivateKey => text()();
  TextColumn get algorithm => text().withDefault(const Constant('ES256'))();
  IntColumn get signCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Защищённые заметки Vault (содержимое шифруется мастер-ключом).
@DataClassName('VaultNote')
class VaultNotes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get encryptedContent => text()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Зашифрованные вложения защищённых заметок Vault.
@DataClassName('VaultNoteAttachment')
class VaultNoteAttachments extends Table {
  TextColumn get id => text()();
  TextColumn get noteId => text()();
  TextColumn get name => text()();
  TextColumn get mimeType =>
      text().withDefault(const Constant('application/octet-stream'))();
  IntColumn get size => integer().withDefault(const Constant(0))();
  TextColumn get encryptedData => text()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Очередь отложенных операций удалённого проводника (офлайн-режим).
@DataClassName('RemoteQueueEntry')
class RemoteQueueEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get peerId => text().withDefault(const Constant(''))();
  TextColumn get type => text()();
  TextColumn get payloadJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get error => text().withDefault(const Constant(''))();
}

/// История зеркалированных уведомлений (с поддержкой ответа с ПК).
@DataClassName('NotificationEntry')
class NotificationEntries extends Table {
  TextColumn get id => text()();
  TextColumn get deviceName => text().withDefault(const Constant(''))();
  TextColumn get packageName => text().withDefault(const Constant(''))();
  TextColumn get appName => text().withDefault(const Constant(''))();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get body => text().withDefault(const Constant(''))();
  DateTimeColumn get postedAt => dateTime()();
  BoolColumn get canReply => boolean().withDefault(const Constant(false))();
  TextColumn get replyKey => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Доверенные Wi-Fi сети.
@DataClassName('TrustedNetwork')
class TrustedNetworks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get ssid => text()();
  TextColumn get bssid => text().withDefault(const Constant(''))();
}

/// Настройки приложения (одна строка с id = 1).
@DataClassName('AppSetting')
class AppSettings extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  IntColumn get batteryThreshold => integer().withDefault(const Constant(20))();
  BoolColumn get syncVideoOnlyWhileCharging =>
      boolean().withDefault(const Constant(false))();
  IntColumn get diskSpaceThresholdMb =>
      integer().withDefault(const Constant(2048))();
  IntColumn get bandwidthLimitMbPerSec =>
      integer().withDefault(const Constant(0))();
  IntColumn get trashRetentionDays =>
      integer().withDefault(const Constant(14))();
  IntColumn get clipboardAutoClearSeconds =>
      integer().withDefault(const Constant(30))();
  IntColumn get parallelTransfers => integer().withDefault(const Constant(2))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Шаблоны игнорирования файлов и папок.
@DataClassName('IgnorePatternRow')
class IgnorePatterns extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get pattern => text().unique()();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
}

/// Контактные записи (локальная БД на ПК и кэш на Android).
@DataClassName('ContactRecordRow')
class ContactRecords extends Table {
  TextColumn get id => text()();
  TextColumn get displayName => text().withDefault(const Constant(''))();
  TextColumn get firstName => text().nullable()();
  TextColumn get lastName => text().nullable()();
  TextColumn get phonesJson => text().withDefault(const Constant('[]'))();
  TextColumn get emailsJson => text().withDefault(const Constant('[]'))();
  TextColumn get company => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get address => text().nullable()();
  TextColumn get birthday => text().nullable()();
  TextColumn get website => text().nullable()();
  TextColumn get groupsJson => text().withDefault(const Constant('[]'))();
  TextColumn get photoBase64 => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();
  TextColumn get systemId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Записи TOTP-аутентификатора (секрет шифруется мастер-ключом Vault).
@DataClassName('TotpEntry')
class TotpEntries extends Table {
  TextColumn get id => text()();
  TextColumn get issuer => text().withDefault(const Constant(''))();
  TextColumn get account => text().withDefault(const Constant(''))();
  TextColumn get encryptedSecret => text()();
  TextColumn get algorithm => text().withDefault(const Constant('SHA1'))();
  IntColumn get digits => integer().withDefault(const Constant(6))();
  IntColumn get period => integer().withDefault(const Constant(30))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Произвольные пары «ключ — значение» (режим сканирования, корневая папка и т.п.).
@DataClassName('KeyValueEntry')
class KeyValueStore extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// Ключи KeyValueStore, используемые приложением.
class KvKeys {
  static const String scanMode = 'scan_mode';
  static const String enabledCategories = 'enabled_categories';
  static const String rootFolderPath = 'root_folder_path';
  static const String layoutByDate = 'layout_by_date';
  static const String trustedOnlyMode = 'trusted_networks_only';
  static const String lockTimeoutMinutes = 'lock_timeout_minutes';
  static const String biometricsEnabled = 'biometrics_enabled';
  static const String clipboardAutoReceive = 'clipboard_auto_receive';

  /// Автоотправка локального буфера при копировании (opt-in, локально).
  static const String clipboardAutoSend = 'clipboard_auto_send';
  static const String clipboardAutoSendPaused = 'clipboard_auto_send_paused';

  /// Clipboard 2.0: opt-in приём/отправка изображений и файлов.
  static const String clipboardAutoReceiveFiles =
      'clipboard_auto_receive_files';
  static const String clipboardAutoSendFiles = 'clipboard_auto_send_files';

  /// Сохранённые шаблоны LAN Clipboard (JSON-список). Локальный ключ:
  /// содержимое не переносится с резервной копией настроек и не логируется.
  static const String clipboardSnippets = 'clipboard_snippets';
  static const String vaultUpdatedAt = 'vault_updated_at';
  static const String vaultRecoveryConfirmed = 'vault_recovery_confirmed';
  static const String androidAutoStart = 'android_auto_start';
  static const String lastSyncAt = 'last_sync_at';
  static const String autoCheckUpdates = 'auto_check_updates';
  static const String lastUpdateCheckAt = 'last_update_check_at';

  /// Последнее успешное зеркало обновлений (URL-префикс, локально).
  static const String updateLastMirror = 'update_last_mirror';

  /// Пользовательское HTTPS-зеркало обновлений (пусто — авто).
  static const String updateCustomMirror = 'update_custom_mirror';
  static const String vaultBackupUpdatedAt = 'vault_backup_updated_at';
  static const String onboardingSeen = 'onboarding_seen';
  static const String appLanguage = 'app_language';
  static const String appThemeMode = 'app_theme_mode';
  static const String appAccent = 'app_accent';
  static const String notificationMirroring = 'notification_mirroring';
  static const String chatUnread = 'chat_unread';
  static const String autofillEnabled = 'autofill_enabled';
  static const String conflictPolicy = 'conflict_policy';
  static const String quietHoursEnabled = 'quiet_hours_enabled';
  static const String quietHoursStart = 'quiet_hours_start';
  static const String quietHoursEnd = 'quiet_hours_end';
  static const String notificationIgnores = 'notification_ignores';
  static const String notificationImportantOnly = 'notification_important_only';
  static const String maxReceiveFileSizeMb = 'max_receive_file_size_mb';
  static const String syncDaysMask = 'sync_days_mask';
  static const String syncOnlyWhileCharging = 'sync_only_while_charging';
  static const String updateChannel = 'update_channel';
  static const String webAccessEnabled = 'web_access_enabled';
  static const String webAccessToken = 'web_access_token';
  static const String webAccessPort = 'web_access_port';
  static const String automationRules = 'automation_rules';
  static const String relayEnabled = 'relay_enabled';
  static const String relayUrl = 'relay_url';
  static const String vaultBridgeEnabled = 'vault_bridge_enabled';
  static const String vaultBridgeToken = 'vault_bridge_token';
  static const String breachMonitorEnabled = 'breach_monitor_enabled';
  static const String breachLastCheckAt = 'breach_last_check_at';
  static const String breachLastFindings = 'breach_last_findings';
  static const String chatPresence = 'chat_presence';
  static const String transportProfile = 'transport_profile';
  static const String compressionEnabled = 'compression_enabled';
  static const String crashReportingEnabled = 'crash_reporting_enabled';
  static const String backupSecondaryDir = 'backup_secondary_dir';
  static const String backupTertiaryDir = 'backup_tertiary_dir';
  static const String backupRetentionCount = 'backup_retention_count';
  static const String backupLastAt = 'backup_last_at';
  static const String selfHealLastAt = 'self_heal_last_at';
  static const String remoteQueueAuto = 'remote_queue_auto';
  static const String updatePreviousVersion = 'update_previous_version';
  static const String updatePreviousAssetUrl = 'update_previous_asset_url';
  static const String updatePreviousAssetName = 'update_previous_asset_name';
  static const String updateLastInstalledVersion =
      'update_last_installed_version';
  static const String dbEncryptionEnabled = 'db_encryption_enabled';
  static const String securityAuditLastAt = 'security_audit_last_at';
  static const String chatGroups = 'chat_groups';

  /// Per-device переопределения категорий (JSON: deviceId → category → override).
  static const String deviceSyncOverrides = 'device_sync_overrides';

  /// Кэш статусов сопряжённых устройств (JSON).
  static const String deviceStatusCache = 'device_status_cache';

  /// Расписание резервного копирования 3-2-1.
  static const String backupScheduleEnabled = 'backup_schedule_enabled';
  static const String backupScheduleDaysMask = 'backup_schedule_days_mask';
  static const String backupScheduleMinuteOfDay =
      'backup_schedule_minute_of_day';
  static const String backupScheduleLastRunAt = 'backup_schedule_last_run_at';
  static const String backupReminderEnabled = 'backup_reminder_enabled';
  static const String backupReminderLastAt = 'backup_reminder_last_at';

  /// Внешние цели бэкапа 3-2-1 (WebDAV/S3): конфигурация без секретов,
  /// кэш статусов и очередь повторной отправки. Секреты — только в SecretStore.
  static const String backupTargets = 'backup_targets_v1';
  static const String backupTargetStatus = 'backup_targets_status_v1';
  static const String backupOutbox = 'backup_outbox_v1';

  /// Активные ссылки для безопасного скачивания файлов (JSON-список).
  /// Не является переносимым параметром (содержит одноразовые токены).
  static const String shareLinks = 'share_links';

  /// Фото-бэкап Android → ПК: переносимый JSON-конфиг и локальное состояние.
  static const String photoBackupConfig = 'photo_backup_config';
  static const String photoBackupState = 'photo_backup_state';

  /// Rules Engine 3.0: история срабатываний и явно разрешённые
  /// пути внешних скриптов (не переносятся между устройствами).
  static const String automationHistory = 'automation_history';
  static const String automationApprovedScripts = 'automation_approved_scripts';

  /// Rules Engine 3.0: разрешённые origin для webhook (локальная политика).
  static const String automationWebhookAllowlist =
      'automation_webhook_allowlist_v1';

  /// Сохранённые профили генератора паролей/парольных фраз Vault.
  static const String vaultGeneratorProfiles = 'vault_generator_profiles';

  /// Журнал голосовых звонков LAN-чата (JSON-список).
  static const String callHistory = 'call_history';

  /// HTTPS (TLS) для веб-кабинета: флаг, сертификат и закрытый ключ.
  static const String webAccessTlsEnabled = 'web_access_tls_enabled';
  static const String webTlsCertPem = 'web_tls_cert_pem';
  static const String webTlsKeyPem = 'web_tls_key_pem';

  /// Windows: протокол lansync:// и Jump List настроены (локально).
  static const String windowsIntegrationConfigured =
      'windows_integration_configured';

  /// Облако в одно нажатие (v3.10.0): тумблер, явное согласие на мобильные
  /// данные, лимиты трафика, kill switch, квитанции и состояние подключений.
  static const String cloudEnabled = 'cloud_enabled';
  static const String cloudConsentAccepted = 'cloud_consent_accepted';
  static const String cloudMobileDataAllowed = 'cloud_mobile_data_allowed';
  static const String cloudRoamingAllowed = 'cloud_roaming_allowed';
  static const String cloudWifiOnly = 'cloud_wifi_only';
  static const String cloudMonthlyLimitMb = 'cloud_monthly_limit_mb';
  static const String cloudUsage = 'cloud_usage_v1';
  static const String cloudReceipts = 'cloud_receipts_v1';
  static const String cloudKillSwitch = 'cloud_kill_switch';
  static const String cloudLastError = 'cloud_last_error';
  static const String cloudLastConnectedAt = 'cloud_last_connected_at';

  /// Мультиустройство/маршрутизация передач: сохранённые политики и очередь.
  static const String transferRouterQueue = 'transfer_router_queue_v1';
  static const String devicePresenceCache = 'device_presence_cache_v1';

  /// Инкрементальные резервные копии: манифест цепочки и ключи шифрования
  /// цепочки (обёрнутые ключом парольной фразы, не переносятся в настройках).
  static const String backupChainManifest = 'backup_chain_manifest_v1';
  static const String backupChainKey = 'backup_chain_key_v1';

  /// Медиа-галерея: локальный индекс/кэш миниатюр (не переносится).
  static const String mediaGalleryCache = 'media_gallery_cache_v1';

  /// Оформление v4.0: вариант иконок и анимации интерфейса.
  static const String appIconVariant = 'app_icon_variant';
  static const String appMotionEnabled = 'app_motion_enabled';

  /// Версия пройденного онбординга 2.0 и выбранные в мастере параметры.
  static const String onboardingVersion = 'onboarding_version';
  static const String onboardingProfile = 'onboarding_profile';

  /// Правила: ревизии/откат изменений и подпись версии (локальная история).
  static const String automationRuleRevisions = 'automation_rule_revisions_v1';

  /// Автозаполнитель Vault: политика привязки к origin и онбординг расширения.
  static const String vaultAutofillOnboarding = 'vault_autofill_onboarding_v1';
  static const String vaultAutofillOriginPolicy =
      'vault_autofill_origin_policy_v1';

  /// LAN Sync v2.0: Offline-First кэш, питание, Telegram-мост, AI и ПРО.
  /// Секреты (ключи API, Telegram-сессия, BIP-39, парольные фразы) сюда не
  /// пишутся — только несекретная конфигурация в SecretStore/Keystore.
  static const String v2OfflineCacheEnabled = 'v2_offline_cache_enabled';
  static const String v2OfflineQuotaGb = 'v2_offline_quota_gb';
  static const String v2OfflineCacheUsedBytes = 'v2_offline_cache_used_bytes';
  static const String v2PowerSetupDone = 'v2_power_setup_done';
  static const String v2PowerProfiles = 'v2_power_profiles_v1';
  static const String v2PowerActiveProfile = 'v2_power_active_profile';
  static const String v2PowerServiceInstalled = 'v2_power_service_installed';
  static const String v2TelegramConsent = 'v2_telegram_consent';
  static const String v2TelegramConfig = 'v2_telegram_config_v1';
  static const String v2TelegramLastSpool = 'v2_telegram_last_spool_v1';
  static const String v2TelegramDailyBytes = 'v2_telegram_daily_bytes_v1';
  static const String v2AiActiveProviderId = 'v2_ai_active_provider_id';
  static const String v2AiRoutingMode = 'v2_ai_routing_mode';
  static const String v2PrivacyGateConfig = 'v2_privacy_gate_config_v1';
  static const String v2PrivacyConsentCloud = 'v2_privacy_consent_cloud';
  static const String v2PrivacyConsentTelegram = 'v2_privacy_consent_telegram';
  static const String v2VoiceAssistantConfig = 'v2_voice_assistant_config_v1';
  static const String v2ScreenPrivacyRules = 'v2_screen_privacy_rules_v1';
  static const String v2ProModulesConfig = 'v2_pro_modules_config_v1';
  static const String v2SmartCleanupConfig = 'v2_smart_cleanup_config_v1';
  static const String v2HotFolders = 'v2_hot_folders_v1';
  static const String v2OemBackgroundConfig = 'v2_oem_background_config_v1';
  static const String v2LauncherIconStyle = 'v2_launcher_icon_style';
  static const String v2LocalModelCatalog = 'v2_local_model_catalog_v1';
  static const String v2SyncIndexSnapshotAt = 'v2_sync_index_snapshot_at';
}

/// Список шаблонов по умолчанию.
const List<String> defaultIgnorePatterns = <String>[
  '*.tmp',
  '*.crdownload',
  '*.part',
  '*.partial',
  'Thumbs.db',
  'desktop.ini',
  '.DS_Store',
  '.nomedia',
  '**/.thumbnails',
  '**/.thumbnails/**',
  '**/.cache/**',
  '**/Android/data/**',
  '**/Android/obb/**',
  '**/.lansync_trash/**',
  '**/.trash/**',
  '**/*_thumb.*',
  '**/*.thumb',
  '**/thumb_*',
];

@DriftDatabase(
  tables: <Type>[
    PairedDevices,
    SyncRules,
    FileIndex,
    SyncLogs,
    PasswordEntries,
    TrustedNetworks,
    AppSettings,
    IgnorePatterns,
    ContactRecords,
    KeyValueStore,
    PasswordHistories,
    ChatMessages,
    ChatThreadPins,
    TotpEntries,
    PasskeyEntries,
    VaultNotes,
    VaultNoteAttachments,
    RemoteQueueEntries,
    NotificationEntries,
    TransferHistory,
    ChatMessageHistories,
    ChatGroupKeyEnvelopes,
    MediaAssets,
    VecClipEmbeddings,
    FaceClusters,
    FaceDetections,
    AiProviders,
    AiAssetAnnotations,
    AiChatSessions,
    AiChatMessages,
    PowerSchedules,
    SyncQueueTg,
    PrivacyAuditEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Открывает (или создаёт) файл БД в каталоге поддержки приложения.
  /// При доступности SQLCipher база шифруется ключом из защищённого хранилища.
  static Future<AppDatabase> open() async {
    final result = await openWithEncryption();
    return result.db;
  }

  /// Открывает БД и возвращает статус шифрования (SQLCipher).
  static Future<AppDatabaseOpenResult> openWithEncryption({
    SecretStore? secretStore,
  }) async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'lan_sync.sqlite'));
    final store = secretStore ?? SecureSecretStore();
    DbEncryptionStatus status;
    Uint8List? key;
    try {
      final candidateKey = await DbEncryptionManager.loadOrCreateKey(store);
      status = await DbEncryptionManager.prepare(
        dbPath: file.path,
        key: candidateKey,
      );
      if (status.encrypted) {
        key = candidateKey;
      }
    } catch (error) {
      status = DbEncryptionStatus(
        encrypted: false,
        warning: 'Ошибка подготовки шифрования БД: $error',
      );
    }
    final activeKey = key;
    final database = AppDatabase(
      NativeDatabase.createInBackground(
        file,
        setup: activeKey == null
            ? null
            : (raw) {
                raw.execute(DbEncryptionManager.pragmaKeySql(activeKey));
              },
      ),
    );
    return AppDatabaseOpenResult(db: database, encryption: status);
  }

  @override
  int get schemaVersion => 12;

  /// Индексы v12 для медиатеки, лиц, AI-аннотаций, очереди Telegram и питания.
  Future<void> _createV2Indexes() async {
    const statements = <String>[
      'CREATE INDEX IF NOT EXISTS idx_media_assets_tier '
          'ON media_assets (tier_level, last_accessed_at_ms)',
      'CREATE INDEX IF NOT EXISTS idx_media_assets_created '
          'ON media_assets (created_at_ms, id)',
      'CREATE INDEX IF NOT EXISTS idx_media_assets_pinned_trash '
          'ON media_assets (is_pinned, is_trashed)',
      'CREATE INDEX IF NOT EXISTS idx_media_assets_sync '
          'ON media_assets (synced_local_pc, synced_verified, synced_tg)',
      'CREATE INDEX IF NOT EXISTS idx_face_detections_asset '
          'ON face_detections (asset_id)',
      'CREATE INDEX IF NOT EXISTS idx_face_detections_cluster '
          'ON face_detections (cluster_id)',
      'CREATE INDEX IF NOT EXISTS idx_ai_annotations_asset '
          'ON ai_asset_annotations (asset_id)',
      'CREATE INDEX IF NOT EXISTS idx_ai_annotations_category '
          'ON ai_asset_annotations (detected_category)',
      'CREATE INDEX IF NOT EXISTS idx_ai_providers_priority '
          'ON ai_providers (enabled, priority)',
      'CREATE INDEX IF NOT EXISTS idx_ai_chat_messages_session '
          'ON ai_chat_messages (session_id, created_at_ms)',
      'CREATE INDEX IF NOT EXISTS idx_power_schedules_enabled '
          'ON power_schedules (enabled)',
      'CREATE INDEX IF NOT EXISTS idx_sync_queue_tg_status '
          'ON sync_queue_tg (status, topic, created_at_ms)',
      'CREATE INDEX IF NOT EXISTS idx_sync_queue_tg_asset '
          'ON sync_queue_tg (asset_id)',
      'CREATE INDEX IF NOT EXISTS idx_privacy_audit_time '
          'ON privacy_audit_entries (timestamp_ms)',
    ];
    for (final statement in statements) {
      await customStatement(statement);
    }
  }

  /// Максимальное число закреплённых сообщений в одной беседе.
  static const int maxChatPinnedMessages = 50;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (m) async {
        await m.createAll();
        await _createV2Indexes();
      },
      onUpgrade: (m, from, to) async {
        Future<void> ensureTable(
          String name,
          TableInfo<Table, Object?> table,
        ) async {
          final rows = await customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name = ?",
            variables: <Variable<Object>>[Variable.withString(name)],
          ).get();
          if (rows.isEmpty) {
            await m.createTable(table);
          }
        }

        if (from < 2) {
          await m.createTable(totpEntries);
          await m.createTable(passwordHistories);
          await m.createTable(chatMessages);
          await m.addColumn(passwordEntries, passwordEntries.category);
          await m.addColumn(passwordEntries, passwordEntries.tags);
          await m.addColumn(passwordEntries, passwordEntries.isFavorite);
        }
        if (from < 3) {
          // Таблица totpEntries создана в v2 без новых колонок — добавляем их
          // только при обновлении с уже существующей версии 2.
          if (from >= 2) {
            await m.addColumn(totpEntries, totpEntries.algorithm);
            await m.addColumn(totpEntries, totpEntries.digits);
            await m.addColumn(totpEntries, totpEntries.period);
          }
          await m.addColumn(contactRecords, contactRecords.address);
          await m.addColumn(contactRecords, contactRecords.birthday);
          await m.addColumn(contactRecords, contactRecords.website);
          await m.addColumn(contactRecords, contactRecords.groupsJson);
        }
        if (from < 4) {
          // chatMessages создана в v2 уже с актуальной схемой; колонки нужны
          // только при обновлении с версий 2/3.
          if (from >= 2) {
            await m.addColumn(chatMessages, chatMessages.status);
            await m.addColumn(chatMessages, chatMessages.attachmentName);
            await m.addColumn(chatMessages, chatMessages.attachmentPath);
            await m.addColumn(chatMessages, chatMessages.attachmentSize);
          }
          await m.addColumn(contactRecords, contactRecords.photoBase64);
        }
        if (from < 5) {
          await m.createTable(passkeyEntries);
          await m.createTable(vaultNotes);
          await m.createTable(vaultNoteAttachments);
          await m.createTable(remoteQueueEntries);
          await m.createTable(notificationEntries);
          await m.addColumn(appSettings, appSettings.parallelTransfers);
          // chatMessages с v2 создана с актуальной схемой — новые колонки
          // добавляем только при обновлении с уже существующих версий 2–4.
          if (from >= 2) {
            await m.addColumn(chatMessages, chatMessages.replyToId);
            await m.addColumn(chatMessages, chatMessages.replyPreview);
            await m.addColumn(chatMessages, chatMessages.reaction);
            await m.addColumn(chatMessages, chatMessages.kind);
            await m.addColumn(chatMessages, chatMessages.voiceDurationMs);
            await m.addColumn(chatMessages, chatMessages.groupId);
          }
        }
        if (from < 6) {
          // chatMessages в v2 создана с актуальной схемой — колонку добавляем
          // только при обновлении с уже существующих версий 2–5.
          if (from >= 2) {
            await m.addColumn(chatMessages, chatMessages.editedAt);
          }
        }
        if (from < 7) {
          await m.createTable(transferHistory);
          await m.addColumn(pairedDevices, pairedDevices.lastSyncAt);
        }
        if (from < 8) {
          // transferHistory создана в v7 уже с актуальной схемой — колонку
          // добавляем только при обновлении с уже существующей версии 7.
          if (from >= 7) {
            await m.addColumn(
              transferHistory,
              transferHistory.remoteRelativePath,
            );
          }
        }
        if (from < 9) {
          // v9: индексы для ускорения частых запросов (поиск в индексе
          // файлов, чат по беседе, журнал, история передач). На случай
          // неполной старой схемы сначала гарантируем наличие таблиц.
          await ensureTable('chat_messages', chatMessages);
          await ensureTable('file_index', fileIndex);
          await ensureTable('sync_logs', syncLogs);
          await ensureTable('transfer_history', transferHistory);
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_file_index_rel_cat '
            'ON file_index (relative_path, category)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_file_index_state '
            'ON file_index (sync_state)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_peer_sent '
            'ON chat_messages (peer_id, sent_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_group_sent '
            'ON chat_messages (group_id, sent_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_sync_logs_timestamp '
            'ON sync_logs (timestamp)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_transfer_history_updated '
            'ON transfer_history (updated_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_transfer_history_status '
            'ON transfer_history (status)',
          );
        }
        if (from < 10) {
          // v10: локальные закреплённые сообщения и беседы, индексы для
          // пагинации/поиска/вложений. chat_messages создана в v2 с актуальной
          // схемой, поэтому колонки добавляем только при обновлении с v2–v9.
          await ensureTable('chat_messages', chatMessages);
          // Проверяем фактическое наличие колонок: на неполной старой схеме
          // таблица могла быть создана выше уже с актуальными колонками.
          final chatColumns = await customSelect(
            'PRAGMA table_info("chat_messages")',
          ).get();
          final existingChatColumns = chatColumns
              .map((row) => '${row.data['name']}')
              .toSet();
          if (!existingChatColumns.contains('is_pinned')) {
            await m.addColumn(chatMessages, chatMessages.isPinned);
          }
          if (!existingChatColumns.contains('pinned_at')) {
            await m.addColumn(chatMessages, chatMessages.pinnedAt);
          }
          await ensureTable('chat_thread_pins', chatThreadPins);
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_pinned '
            'ON chat_messages (is_pinned, sent_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_kind_sent '
            'ON chat_messages (kind, sent_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_sent_id '
            'ON chat_messages (sent_at, id)',
          );
          // Гарантируем индексы v9 и на неполной старой схеме v9.
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_peer_sent '
            'ON chat_messages (peer_id, sent_at)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_messages_group_sent '
            'ON chat_messages (group_id, sent_at)',
          );
        }
        if (from < 11) {
          // v11: мультиустройство (роли/политики сети/ключи), Chat 3.0
          // (ветки/история/волна/медиа), групповые ключи и маршрут передач.
          Future<void> ensureColumn(
            String table,
            String column,
            TableInfo<Table, Object?> info,
            GeneratedColumn<Object> tableColumn,
          ) async {
            final rows = await customSelect('PRAGMA table_info("$table")')
                .get();
            final existing = rows.map((row) => '${row.data['name']}').toSet();
            if (!existing.contains(column)) {
              await m.addColumn(info, tableColumn);
            }
          }

          await ensureTable('paired_devices', pairedDevices);
          await ensureTable('chat_messages', chatMessages);
          await ensureTable('transfer_history', transferHistory);
          await ensureColumn(
            'paired_devices',
            'x25519_public_key',
            pairedDevices,
            pairedDevices.x25519PublicKey,
          );
          await ensureColumn(
            'paired_devices',
            'role',
            pairedDevices,
            pairedDevices.role,
          );
          await ensureColumn(
            'paired_devices',
            'group_label',
            pairedDevices,
            pairedDevices.groupLabel,
          );
          await ensureColumn(
            'paired_devices',
            'key_id',
            pairedDevices,
            pairedDevices.keyId,
          );
          await ensureColumn(
            'paired_devices',
            'network_policy',
            pairedDevices,
            pairedDevices.networkPolicy,
          );
          await ensureColumn(
            'paired_devices',
            'revoked_at',
            pairedDevices,
            pairedDevices.revokedAt,
          );
          await ensureColumn(
            'paired_devices',
            'last_seen_at',
            pairedDevices,
            pairedDevices.lastSeenAt,
          );
          await ensureColumn(
            'paired_devices',
            'last_route',
            pairedDevices,
            pairedDevices.lastRoute,
          );
          await ensureColumn(
            'chat_messages',
            'thread_root_id',
            chatMessages,
            chatMessages.threadRootId,
          );
          await ensureColumn(
            'chat_messages',
            'deleted_at',
            chatMessages,
            chatMessages.deletedAt,
          );
          await ensureColumn(
            'chat_messages',
            'deleted_by',
            chatMessages,
            chatMessages.deletedBy,
          );
          await ensureColumn(
            'chat_messages',
            'waveform_json',
            chatMessages,
            chatMessages.waveformJson,
          );
          await ensureColumn(
            'chat_messages',
            'media_mime',
            chatMessages,
            chatMessages.mediaMime,
          );
          await ensureColumn(
            'transfer_history',
            'route',
            transferHistory,
            transferHistory.route,
          );
          await ensureTable('chat_message_histories', chatMessageHistories);
          await ensureTable('chat_group_key_envelopes', chatGroupKeyEnvelopes);
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_chat_history_message '
            'ON chat_message_histories (message_id, timestamp)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_group_keys_group '
            'ON chat_group_key_envelopes (group_id, epoch)',
          );
        }
        if (from < 12) {
          // v12: LAN Sync v2.0 — медиатека Offline-First, int8-векторы,
          // лица, AI-провайдеры/аннотации/чат, расписания питания, очередь
          // Telegram-моста и аудит Privacy Gate. Все операции идемпотентны.
          await ensureTable('media_assets', mediaAssets);
          await ensureTable('vec_clip_embeddings', vecClipEmbeddings);
          await ensureTable('face_clusters', faceClusters);
          await ensureTable('face_detections', faceDetections);
          await ensureTable('ai_providers', aiProviders);
          await ensureTable('ai_asset_annotations', aiAssetAnnotations);
          await ensureTable('ai_chat_sessions', aiChatSessions);
          await ensureTable('ai_chat_messages', aiChatMessages);
          await ensureTable('power_schedules', powerSchedules);
          await ensureTable('sync_queue_tg', syncQueueTg);
          await ensureTable('privacy_audit_entries', privacyAuditEntries);
          await _createV2Indexes();
        }
      },
      beforeOpen: (details) async {
        await customStatement('PRAGMA foreign_keys = ON');
        await _seedDefaults();
      },
    );
  }

  /// Начальные настройки, правила категорий и Ignore-список.
  Future<void> _seedDefaults() async {
    final settingsCount = await (select(appSettings)..limit(1)).get();
    if (settingsCount.isEmpty) {
      await into(appSettings).insert(const AppSettingsCompanion());
    }
    final rulesCount = await (select(syncRules)..limit(1)).get();
    if (rulesCount.isEmpty) {
      const seededCategories = <FileCategory>[
        FileCategory.photos,
        FileCategory.screenshots,
        FileCategory.videos,
        FileCategory.documents,
        FileCategory.contacts,
        FileCategory.passwords,
      ];
      for (final category in seededCategories) {
        await into(syncRules).insert(
          SyncRulesCompanion.insert(
            category: category.name,
            direction: Value(SyncDirection.bidirectional.name),
            enabled: const Value(true),
            syncDeletions: const Value(false),
            sourcePath: const Value(''),
            targetSubpath: const Value(''),
          ),
        );
      }
    }
    for (final pattern in defaultIgnorePatterns) {
      await into(ignorePatterns).insert(
        IgnorePatternsCompanion.insert(
          pattern: pattern,
          isDefault: const Value(true),
          enabled: const Value(true),
        ),
        mode: InsertMode.insertOrIgnore,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // AppSettings
  // ---------------------------------------------------------------------------

  Future<AppSetting> getSettings() async {
    final existing = await (select(
      appSettings,
    )..where((t) => t.id.equals(1))).getSingleOrNull();
    if (existing != null) {
      return existing;
    }
    await into(appSettings)
        .insert(const AppSettingsCompanion(), mode: InsertMode.insertOrIgnore);
    return (select(appSettings)..where((t) => t.id.equals(1))).getSingle();
  }

  Stream<AppSetting> watchSettings() {
    return (select(appSettings)..where((t) => t.id.equals(1))).watchSingle();
  }

  Future<AppSetting> updateSettings(AppSettingsCompanion patch) async {
    await getSettings();
    await (update(appSettings)..where((t) => t.id.equals(1))).write(patch);
    return getSettings();
  }

  // ---------------------------------------------------------------------------
  // PairedDevices
  // ---------------------------------------------------------------------------

  Future<List<PairedDevice>> getPairedDevices() {
    return (select(pairedDevices)
          ..orderBy(<OrderClauseGenerator<$PairedDevicesTable>>[
            (t) =>
                OrderingTerm(expression: t.pairedAt, mode: OrderingMode.desc),
          ]))
        .get();
  }

  Stream<List<PairedDevice>> watchPairedDevices() {
    return (select(pairedDevices)
          ..orderBy(<OrderClauseGenerator<$PairedDevicesTable>>[
            (t) =>
                OrderingTerm(expression: t.pairedAt, mode: OrderingMode.desc),
          ]))
        .watch();
  }

  Future<PairedDevice?> getPairedDeviceByPublicKey(String publicKey) {
    return (select(
      pairedDevices,
    )..where((t) => t.publicKey.equals(publicKey))).getSingleOrNull();
  }

  Future<PairedDevice> upsertPairedDevice({
    required String name,
    required String platform,
    required String publicKey,
    String x25519PublicKey = '',
    String lastIp = '',
    int port = 48720,
    DateTime? pairedAt,
    String role = 'trusted',
    String groupLabel = '',
  }) async {
    final existing = await getPairedDeviceByPublicKey(publicKey);
    if (existing != null) {
      final existingX = existing.x25519PublicKey.trim();
      await (update(
        pairedDevices,
      )..where((t) => t.id.equals(existing.id))).write(
        PairedDevicesCompanion(
          name: Value(name),
          platform: Value(platform),
          lastIp: Value(lastIp.isEmpty ? existing.lastIp : lastIp),
          port: Value(port),
          pairedAt: Value(pairedAt ?? existing.pairedAt),
          x25519PublicKey: Value(
            x25519PublicKey.trim().isEmpty ? existingX : x25519PublicKey.trim(),
          ),
          role: Value(existing.role.isEmpty ? role : existing.role),
          groupLabel: Value(
            groupLabel.isEmpty && existing.groupLabel.isNotEmpty
                ? existing.groupLabel
                : groupLabel,
          ),
          keyId: Value(
            existing.keyId.isEmpty
                ? CryptoService.deviceIdFromPublicKey(base64Decode(publicKey))
                : existing.keyId,
          ),
          revokedAt: const Value(null),
        ),
      );
      return (select(
        pairedDevices,
      )..where((t) => t.id.equals(existing.id))).getSingle();
    }
    var keyId = '';
    try {
      keyId = CryptoService.deviceIdFromPublicKey(base64Decode(publicKey));
    } catch (_) {
      keyId = '';
    }
    final id = await into(pairedDevices).insert(
      PairedDevicesCompanion.insert(
        name: name,
        platform: platform,
        publicKey: publicKey,
        x25519PublicKey: Value(x25519PublicKey.trim()),
        keyId: Value(keyId),
        role: Value(role.isEmpty ? 'trusted' : role),
        groupLabel: Value(groupLabel.trim()),
        lastIp: Value(lastIp),
        port: Value(port),
        pairedAt: pairedAt ?? DateTime.now(),
      ),
    );
    return (select(pairedDevices)..where((t) => t.id.equals(id))).getSingle();
  }

  /// Обновляет роль, метку группы и сетевую политику устройства.
  Future<void> updatePairedDevicePolicy({
    required int id,
    String? role,
    String? groupLabel,
    String? networkPolicy,
    String? lastRoute,
    DateTime? lastSeenAt,
  }) async {
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(
        role: role == null ? const Value.absent() : Value(role),
        groupLabel: groupLabel == null
            ? const Value.absent()
            : Value(groupLabel.trim()),
        networkPolicy: networkPolicy == null
            ? const Value.absent()
            : Value(networkPolicy),
        lastRoute: lastRoute == null ? const Value.absent() : Value(lastRoute),
        lastSeenAt: lastSeenAt == null
            ? const Value.absent()
            : Value(lastSeenAt),
      ),
    );
  }

  Future<void> updatePairedDeviceAddress({
    required int id,
    required String ip,
    int? port,
  }) async {
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(
        lastIp: Value(ip),
        port: port == null ? const Value.absent() : Value(port),
      ),
    );
  }

  Future<void> deletePairedDevice(int id) {
    return (delete(pairedDevices)..where((t) => t.id.equals(id))).go();
  }

  /// Переименовывает сопряжённое устройство. Пустое имя игнорируется.
  Future<void> renamePairedDevice(int id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return;
    }
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(name: Value(trimmed)),
    );
  }

  /// Сохраняет время последней успешной синхронизации с устройством.
  Future<void> setPairedDeviceLastSync(int id, DateTime lastSyncAt) async {
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(lastSyncAt: Value(lastSyncAt)),
    );
  }

  // ---------------------------------------------------------------------------
  // TransferHistory (история центра передач)
  // ---------------------------------------------------------------------------

  Future<void> upsertTransferHistory(TransferHistoryCompanion entry) async {
    await into(transferHistory).insertOnConflictUpdate(entry);
  }

  Future<List<TransferHistoryRow>> getTransferHistory({int limit = 300}) {
    return (select(transferHistory)
          ..orderBy(<OrderClauseGenerator<$TransferHistoryTable>>[
            (t) =>
                OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ])
          ..limit(limit))
        .get();
  }

  /// Оставляет в истории только [keep] самых новых записей.
  Future<void> pruneTransferHistory({int keep = 300}) async {
    if (keep <= 0) {
      await clearTransferHistory();
      return;
    }
    final rows =
        await (select(transferHistory)
              ..orderBy(<OrderClauseGenerator<$TransferHistoryTable>>[
                (t) => OrderingTerm(
                  expression: t.updatedAt,
                  mode: OrderingMode.desc,
                ),
                (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
              ]))
            .get();
    if (rows.length <= keep) {
      return;
    }
    final ids = rows.skip(keep).map((row) => row.id).toList(growable: false);
    await (delete(transferHistory)..where((t) => t.id.isIn(ids))).go();
  }

  Future<void> clearTransferHistory() => delete(transferHistory).go();

  /// Удаляет все завершённые/ошибочные/отменённые записи (кроме active).
  Future<int> clearFinishedTransferHistory() {
    return (delete(
      transferHistory,
    )..where((t) => t.status.equals('active').not())).go();
  }

  // ---------------------------------------------------------------------------
  // SyncRules
  // ---------------------------------------------------------------------------

  Future<List<SyncRule>> getRules() {
    return (select(syncRules)..orderBy(<OrderClauseGenerator<$SyncRulesTable>>[
          (t) => OrderingTerm(expression: t.id),
        ]))
        .get();
  }

  Stream<List<SyncRule>> watchRules() {
    return (select(syncRules)..orderBy(<OrderClauseGenerator<$SyncRulesTable>>[
          (t) => OrderingTerm(expression: t.id),
        ]))
        .watch();
  }

  Future<SyncRule?> getRuleForCategory(FileCategory category) {
    return (select(syncRules)
          ..where((t) => t.category.equals(category.name))
          ..orderBy(<OrderClauseGenerator<$SyncRulesTable>>[
            (t) => OrderingTerm(expression: t.id),
          ])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<SyncRule> ensureCategoryRule(FileCategory category) async {
    final existing = await getRuleForCategory(category);
    if (existing != null) {
      return existing;
    }
    final id = await into(syncRules).insert(
      SyncRulesCompanion.insert(
        category: category.name,
        direction: Value(SyncDirection.bidirectional.name),
        enabled: const Value(true),
        syncDeletions: const Value(false),
        sourcePath: const Value(''),
        targetSubpath: const Value(''),
      ),
    );
    return (select(syncRules)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> setCategoryRule(
    FileCategory category, {
    String? direction,
    bool? enabled,
    bool? syncDeletions,
    String? sourcePath,
    String? targetSubpath,
  }) async {
    final rule = await ensureCategoryRule(category);
    await updateRule(
      rule.id,
      SyncRulesCompanion(
        direction: direction == null ? const Value.absent() : Value(direction),
        enabled: enabled == null ? const Value.absent() : Value(enabled),
        syncDeletions: syncDeletions == null
            ? const Value.absent()
            : Value(syncDeletions),
        sourcePath: sourcePath == null
            ? const Value.absent()
            : Value(sourcePath),
        targetSubpath: targetSubpath == null
            ? const Value.absent()
            : Value(targetSubpath),
      ),
    );
  }

  Future<int> insertRule(SyncRulesCompanion companion) {
    return into(syncRules).insert(companion);
  }

  /// Добавляет правило категории/папки без использования Companion в UI.
  Future<int> addRule({
    required FileCategory category,
    String sourcePath = '',
    String targetSubpath = '',
    String direction = 'bidirectional',
    bool enabled = true,
    bool syncDeletions = false,
  }) {
    return into(syncRules).insert(
      SyncRulesCompanion.insert(
        category: category.name,
        sourcePath: Value(sourcePath),
        targetSubpath: Value(targetSubpath),
        direction: Value(direction),
        enabled: Value(enabled),
        syncDeletions: Value(syncDeletions),
      ),
    );
  }

  Future<void> updateRule(int id, SyncRulesCompanion patch) async {
    await (update(syncRules)..where((t) => t.id.equals(id))).write(patch);
  }

  Future<void> deleteRule(int id) {
    return (delete(syncRules)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearRules() => delete(syncRules).go();

  // ---------------------------------------------------------------------------
  // FileIndex
  // ---------------------------------------------------------------------------

  Future<List<FileIndexEntry>> getAllIndexEntries() {
    return (select(fileIndex)..orderBy(<OrderClauseGenerator<$FileIndexTable>>[
          (t) => OrderingTerm(expression: t.relativePath),
        ]))
        .get();
  }

  Stream<List<FileIndexEntry>> watchIndexEntries() {
    return (select(fileIndex)..orderBy(<OrderClauseGenerator<$FileIndexTable>>[
          (t) => OrderingTerm(expression: t.relativePath),
        ]))
        .watch();
  }

  Future<List<FileIndexEntry>> getIndexEntriesByCategory(String category) {
    return (select(fileIndex)..where((t) => t.category.equals(category))).get();
  }

  Future<FileIndexEntry?> findIndexEntry(String relativePath, String category) {
    return (select(fileIndex)
          ..where(
            (t) =>
                t.relativePath.equals(relativePath) &
                t.category.equals(category),
          )
          ..limit(1))
        .getSingleOrNull();
  }

  Future<List<FileIndexEntry>> findIndexEntriesBySha(String sha256) {
    return (select(fileIndex)..where((t) => t.sha256.equals(sha256))).get();
  }

  Future<FileIndexEntry?> findActiveBySha(
    String sha256, {
    String? category,
  }) async {
    final query = select(fileIndex)
      ..where(
        (t) =>
            t.sha256.equals(sha256) &
            t.syncState.equals(SyncFileState.deleted.name).not(),
      )
      ..limit(1);
    if (category != null) {
      query.where((t) => t.category.equals(category));
    }
    return query.getSingleOrNull();
  }

  Future<FileIndexEntry> upsertIndexEntry({
    required String relativePath,
    required String absolutePath,
    required String category,
    required int size,
    required DateTime modifiedAt,
    required String sha256,
    String syncState = 'pending',
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    String? originalRelativePath,
  }) async {
    final existing = await findIndexEntry(relativePath, category);
    if (existing != null) {
      final resolvedSyncedAt = clearLastSyncedAt
          ? null
          : (lastSyncedAt ?? existing.lastSyncedAt);
      await (update(fileIndex)..where((t) => t.id.equals(existing.id))).write(
        FileIndexCompanion(
          absolutePath: Value(absolutePath),
          size: Value(size),
          modifiedAt: Value(modifiedAt),
          sha256: Value(sha256),
          syncState: Value(syncState),
          lastSyncedAt: Value(resolvedSyncedAt),
          originalRelativePath: originalRelativePath == null
              ? const Value.absent()
              : Value(originalRelativePath),
        ),
      );
      return (select(
        fileIndex,
      )..where((t) => t.id.equals(existing.id))).getSingle();
    }
    final id = await into(fileIndex).insert(
      FileIndexCompanion.insert(
        relativePath: relativePath,
        absolutePath: absolutePath,
        category: category,
        modifiedAt: modifiedAt,
        size: Value(size),
        sha256: Value(sha256),
        syncState: Value(syncState),
        lastSyncedAt: Value(lastSyncedAt),
        originalRelativePath: Value(originalRelativePath),
      ),
    );
    return (select(fileIndex)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> markIndexSynced(int id, {DateTime? syncedAt}) async {
    await (update(fileIndex)..where((t) => t.id.equals(id))).write(
      FileIndexCompanion(
        syncState: Value(SyncFileState.synced.name),
        lastSyncedAt: Value(syncedAt ?? DateTime.now()),
      ),
    );
  }

  /// Переименовывает/перемещает запись индекса (смена relativePath/absolutePath).
  Future<void> renameIndexEntry(
    int id, {
    required String relativePath,
    required String absolutePath,
    String? category,
  }) async {
    await (update(fileIndex)..where((t) => t.id.equals(id))).write(
      FileIndexCompanion(
        relativePath: Value(relativePath),
        absolutePath: Value(absolutePath),
        category: category == null ? const Value.absent() : Value(category),
        syncState: const Value('pending'),
      ),
    );
  }

  Future<void> markIndexDeleted(int id) async {
    await (update(fileIndex)..where((t) => t.id.equals(id))).write(
      const FileIndexCompanion(syncState: Value('deleted')),
    );
  }

  Future<void> setIndexState(int id, SyncFileState state) async {
    await (update(fileIndex)..where((t) => t.id.equals(id))).write(
      FileIndexCompanion(syncState: Value(state.name)),
    );
  }

  Future<void> deleteIndexEntry(int id) {
    return (delete(fileIndex)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearIndex() => delete(fileIndex).go();

  // ---------------------------------------------------------------------------
  // SyncLogs
  // ---------------------------------------------------------------------------

  Future<void> addLog({
    required String category,
    required String fileName,
    required String direction,
    required String status,
    required String message,
    DateTime? timestamp,
  }) async {
    await into(syncLogs).insert(
      SyncLogsCompanion.insert(
        timestamp: timestamp ?? DateTime.now(),
        category: category,
        fileName: fileName,
        direction: direction,
        status: status,
        message: message,
      ),
    );
  }

  Future<List<SyncLogEntry>> getLogs({int limit = 500}) {
    return (select(syncLogs)
          ..orderBy(<OrderClauseGenerator<$SyncLogsTable>>[
            (t) =>
                OrderingTerm(expression: t.timestamp, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ])
          ..limit(limit))
        .get();
  }

  Stream<List<SyncLogEntry>> watchLogs({int limit = 400}) {
    return (select(syncLogs)
          ..orderBy(<OrderClauseGenerator<$SyncLogsTable>>[
            (t) =>
                OrderingTerm(expression: t.timestamp, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ])
          ..limit(limit))
        .watch();
  }

  Future<void> clearLogs() => delete(syncLogs).go();

  // ---------------------------------------------------------------------------
  // PasswordEntries
  // ---------------------------------------------------------------------------

  Future<List<PasswordEntry>> getPasswordEntries({
    bool includeDeleted = false,
  }) {
    final query = select(passwordEntries)
      ..orderBy(<OrderClauseGenerator<$PasswordEntriesTable>>[
        (t) => OrderingTerm(expression: t.title),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.isDeleted.equals(false));
    }
    return query.get();
  }

  Stream<List<PasswordEntry>> watchPasswordEntries({
    bool includeDeleted = false,
  }) {
    final query = select(passwordEntries)
      ..orderBy(<OrderClauseGenerator<$PasswordEntriesTable>>[
        (t) => OrderingTerm(expression: t.title),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.isDeleted.equals(false));
    }
    return query.watch();
  }

  Future<PasswordEntry?> getPasswordEntry(String id) {
    return (select(
      passwordEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<void> upsertPasswordEntry(PasswordEntriesCompanion companion) async {
    await into(passwordEntries).insertOnConflictUpdate(companion);
  }

  Future<void> upsertPasswordEntries(
    Iterable<PasswordEntriesCompanion> entries,
  ) async {
    await batch((batch) {
      batch.insertAllOnConflictUpdate(passwordEntries, entries.toList());
    });
  }

  Future<void> deletePasswordEntryHard(String id) {
    return (delete(passwordEntries)..where((t) => t.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------------
  // PasswordHistories
  // ---------------------------------------------------------------------------

  Future<List<PasswordHistoryEntry>> getPasswordHistory(String entryId) {
    return (select(passwordHistories)
          ..where((t) => t.entryId.equals(entryId))
          ..orderBy(<OrderClauseGenerator<$PasswordHistoriesTable>>[
            (t) =>
                OrderingTerm(expression: t.changedAt, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ]))
        .get();
  }

  Future<int> insertPasswordHistory({
    required String entryId,
    required String encryptedPassword,
    required DateTime changedAt,
  }) {
    return into(passwordHistories).insert(
      PasswordHistoriesCompanion.insert(
        entryId: entryId,
        encryptedPassword: encryptedPassword,
        changedAt: changedAt,
      ),
    );
  }

  Future<void> deletePasswordHistory(String entryId) {
    return (delete(
      passwordHistories,
    )..where((t) => t.entryId.equals(entryId))).go();
  }

  Future<void> clearPasswordHistories() => delete(passwordHistories).go();

  Future<List<PasswordHistoryEntry>> getAllPasswordHistories() =>
      select(passwordHistories).get();

  Future<void> trimPasswordHistory(String entryId, {int keep = 20}) async {
    final rows = await getPasswordHistory(entryId);
    if (rows.length <= keep) {
      return;
    }
    for (final row in rows.skip(keep)) {
      await (delete(passwordHistories)..where((t) => t.id.equals(row.id))).go();
    }
  }

  // ---------------------------------------------------------------------------
  // ChatMessages
  // ---------------------------------------------------------------------------

  Future<List<ChatMessageRow>> getChatMessages({
    String? peerId,
    int limit = 300,
  }) async {
    final query = select(chatMessages);
    if (peerId != null && peerId.isNotEmpty) {
      query.where((t) => t.peerId.equals(peerId));
    }
    final rows = await query.get();
    rows.sort((a, b) {
      final byTime = a.sentAt.compareTo(b.sentAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    if (rows.length > limit) {
      return rows.sublist(rows.length - limit);
    }
    return rows;
  }

  Stream<List<ChatMessageRow>> watchChatMessages({
    String? peerId,
    int limit = 300,
  }) {
    final query = select(chatMessages);
    if (peerId != null && peerId.isNotEmpty) {
      query.where((t) => t.peerId.equals(peerId));
    }
    return query.watch().map((rows) {
      final sorted = List<ChatMessageRow>.of(rows)
        ..sort((a, b) {
          final byTime = a.sentAt.compareTo(b.sentAt);
          return byTime != 0 ? byTime : a.id.compareTo(b.id);
        });
      if (sorted.length > limit) {
        return sorted.sublist(sorted.length - limit);
      }
      return sorted;
    });
  }

  Future<void> upsertChatMessage(ChatMessagesCompanion companion) async {
    await into(chatMessages).insertOnConflictUpdate(companion);
  }

  Future<ChatMessageRow?> getChatMessage(String id) {
    return (select(
      chatMessages,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<void> setChatMessageStatus(String id, String status) async {
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(status: Value(status)),
    );
  }

  Future<void> setChatAttachmentPath(String id, String path) async {
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(attachmentPath: Value(path)),
    );
  }

  /// Обновляет текст сообщения и время его редактирования (не затрагивая
  /// остальные поля записи).
  Future<void> setChatMessageEdited(
    String id,
    String body,
    DateTime editedAt,
  ) async {
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(body: Value(body), editedAt: Value(editedAt)),
    );
  }

  Future<void> deleteChatMessage(String id) async {
    await (delete(chatMessages)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearChatMessages({String? peerId}) async {
    if (peerId == null || peerId.isEmpty) {
      await delete(chatMessages).go();
      // Сообщений не осталось — закреплённые беседы больше не актуальны.
      await delete(chatThreadPins).go();
      return;
    }
    await (delete(chatMessages)..where((t) => t.peerId.equals(peerId))).go();
    await (delete(
      chatThreadPins,
    )..where((t) => t.threadKey.equals(ChatThreadKey.direct(peerId)))).go();
  }

  // ---------------------------------------------------------------------------
  // ChatMessages: keyset-пагинация, поиск, вложения, закрепления
  // ---------------------------------------------------------------------------

  /// Экранирует спецсимволы `LIKE` (`%`, `_`, `\`) для поиска с `ESCAPE '\'`.
  static String escapeChatLike(String value) {
    return value
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  static final RegExp _chatCyrillicPattern = RegExp('[\u0400-\u04FF]');

  static const List<(String, String)> _cyrillicLowerMap = <(String, String)>[
    ('А', 'а'),
    ('Б', 'б'),
    ('В', 'в'),
    ('Г', 'г'),
    ('Д', 'д'),
    ('Е', 'е'),
    ('Ё', 'ё'),
    ('Ж', 'ж'),
    ('З', 'з'),
    ('И', 'и'),
    ('Й', 'й'),
    ('К', 'к'),
    ('Л', 'л'),
    ('М', 'м'),
    ('Н', 'н'),
    ('О', 'о'),
    ('П', 'п'),
    ('Р', 'р'),
    ('С', 'с'),
    ('Т', 'т'),
    ('У', 'у'),
    ('Ф', 'ф'),
    ('Х', 'х'),
    ('Ц', 'ц'),
    ('Ч', 'ч'),
    ('Ш', 'ш'),
    ('Щ', 'щ'),
    ('Ъ', 'ъ'),
    ('Ы', 'ы'),
    ('Ь', 'ь'),
    ('Э', 'э'),
    ('Ю', 'ю'),
    ('Я', 'я'),
    ('І', 'і'),
    ('Ї', 'ї'),
    ('Є', 'є'),
    ('Ґ', 'ґ'),
  ];

  /// Приводит колонку к нижнему регистру в SQL: встроенный `lower()` в SQLite
  /// понижает только ASCII, поэтому кириллица дополнительно обрабатывается
  /// цепочкой `replace()` (без ICU и без изменения схемы БД).
  static String _caseInsensitiveChatColumn(String column) {
    var expression = 'lower($column)';
    for (final entry in _cyrillicLowerMap) {
      expression = "replace($expression, '${entry.$1}', '${entry.$2}')";
    }
    return expression;
  }

  static const List<String> _chatImageExtensions = <String>[
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.heic',
    '.heif',
    '.tif',
    '.tiff',
  ];

  static const List<String> _chatVideoExtensions = <String>[
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.m4v',
    '.3gp',
    '.wmv',
    '.flv',
    '.mpg',
    '.mpeg',
  ];

  static String _extensionSql(String column, List<String> extensions) {
    return extensions
        .map((extension) => "lower($column) LIKE '%$extension'")
        .join(' OR ');
  }

  void _addChatConversationWhere(
    List<String> where,
    List<Variable<Object>> vars, {
    String? peerId,
    String? groupId,
    bool personalOnly = false,
  }) {
    final group = groupId?.trim() ?? '';
    if (group.isNotEmpty) {
      where.add('group_id = ?');
      vars.add(Variable<String>(group));
    } else if (personalOnly) {
      where.add("group_id = ''");
    }
    final peer = peerId?.trim() ?? '';
    if (peer.isNotEmpty) {
      where.add('peer_id = ?');
      vars.add(Variable<String>(peer));
    }
  }

  void _addChatKindWhere(
    List<String> where,
    List<Variable<Object>> vars,
    String? kind,
  ) {
    final value = kind?.trim().toLowerCase() ?? '';
    switch (value) {
      case '':
        return;
      case 'text':
        where.add("kind = 'text' AND attachment_name = ''");
      case 'file':
        where.add("attachment_name <> '' AND kind <> 'voice'");
      case 'voice':
        where.add("kind = 'voice'");
      case 'system':
        where.add("kind = 'system'");
      default:
        where.add('kind = ?');
        vars.add(Variable<String>(value));
    }
  }

  Future<int> _countChatWhere(
    String whereSql,
    List<Variable<Object>> vars,
  ) async {
    final rows = await customSelect(
      'SELECT COUNT(*) AS c FROM chat_messages '
      '${whereSql.isEmpty ? '' : 'WHERE $whereSql'}',
      variables: vars,
    ).get();
    return (rows.single.data['c'] as num?)?.toInt() ?? 0;
  }

  List<ChatMessageRow> _mapChatRows(List<QueryRow> rows) {
    return rows
        .map((row) => chatMessages.map(row.data))
        .toList(growable: false);
  }

  /// Keyset-пагинация истории беседы (страница по возрастанию времени).
  ///
  /// [groupId] — групповой чат; [personalOnly] — только личные сообщения
  /// (`group_id = ''`); [peerId] — дополнительный фильтр по устройству.
  /// [before] задаёт курсор `(sentAt, id)` самого старого сообщения уже
  /// загруженной страницы — возвращаются сообщения строго старше него.
  /// [pinnedOnly]/[kind] позволяют фильтровать выборку.
  Future<ChatMessagePage> getChatMessagesPage({
    String? peerId,
    String? groupId,
    bool personalOnly = false,
    bool pinnedOnly = false,
    String? kind,
    int limit = 50,
    ChatMessageCursor? before,
  }) async {
    final pageLimit = limit.clamp(1, 500);
    final where = <String>[];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    if (pinnedOnly) {
      where.add('is_pinned = 1');
    }
    _addChatKindWhere(where, vars, kind);
    final totalCount = await _countChatWhere(where.join(' AND '), vars);
    final pageWhere = List<String>.of(where);
    final pageVars = List<Variable<Object>>.of(vars);
    if (before != null) {
      pageWhere.add('(sent_at < ? OR (sent_at = ? AND id < ?))');
      pageVars
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<String>(before.id));
    }
    pageVars.add(Variable<int>(pageLimit + 1));
    final sql =
        'SELECT * FROM chat_messages'
        '${pageWhere.isEmpty ? '' : ' WHERE ${pageWhere.join(' AND ')}'}'
        ' ORDER BY sent_at DESC, id DESC LIMIT ?';
    final rows = await customSelect(sql, variables: pageVars).get();
    final fetched = _mapChatRows(rows);
    final hasMore = fetched.length > pageLimit;
    final pageDesc = hasMore ? fetched.sublist(0, pageLimit) : fetched;
    final ascending = pageDesc.reversed.toList(growable: false);
    return ChatMessagePage(
      messages: ascending,
      hasMore: hasMore,
      totalCount: totalCount,
      nextCursor: hasMore && ascending.isNotEmpty
          ? ChatMessageCursor(
              sentAt: ascending.first.sentAt,
              id: ascending.first.id,
            )
          : null,
    );
  }

  /// Полнотекстовый поиск по истории чата (SQL `LIKE ... ESCAPE '\'`).
  ///
  /// Ищет по `body`, `attachment_name` и `sender_name`. Поддерживает фильтры:
  /// беседа ([groupId]/[personalOnly]/[peerId]), [kind], точное имя отправителя
  /// [senderName], направление [outgoing], диапазон дат `[from, to]` (включительно),
  /// только закреплённые [pinnedOnly] и только с вложениями
  /// [withAttachmentsOnly]. Сортировка — `sent_at DESC, id DESC`.
  Future<ChatMessageListResult> searchChatMessages({
    String query = '',
    String? peerId,
    String? groupId,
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
  }) async {
    final pageLimit = limit.clamp(1, 500);
    final where = <String>[];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    _addChatKindWhere(where, vars, kind);
    final trimmedQuery = query.trim();
    if (trimmedQuery.isNotEmpty) {
      final pattern = '%${escapeChatLike(trimmedQuery.toLowerCase())}%';
      final hasCyrillic = _chatCyrillicPattern.hasMatch(trimmedQuery);
      final bodyExpr = hasCyrillic
          ? _caseInsensitiveChatColumn('body')
          : 'body';
      final attachmentExpr = hasCyrillic
          ? _caseInsensitiveChatColumn('attachment_name')
          : 'attachment_name';
      final senderExpr = hasCyrillic
          ? _caseInsensitiveChatColumn('sender_name')
          : 'sender_name';
      where.add(
        "($bodyExpr LIKE ? ESCAPE '\\' OR $attachmentExpr LIKE ? ESCAPE '\\' "
        "OR $senderExpr LIKE ? ESCAPE '\\')",
      );
      vars
        ..add(Variable<String>(pattern))
        ..add(Variable<String>(pattern))
        ..add(Variable<String>(pattern));
    }
    final sender = senderName?.trim() ?? '';
    if (sender.isNotEmpty) {
      where.add('sender_name = ?');
      vars.add(Variable<String>(sender));
    }
    if (outgoing != null) {
      where.add('outgoing = ?');
      vars.add(Variable<int>(outgoing ? 1 : 0));
    }
    if (from != null) {
      where.add('sent_at >= ?');
      vars.add(Variable<DateTime>(from));
    }
    if (to != null) {
      where.add('sent_at <= ?');
      vars.add(Variable<DateTime>(to));
    }
    if (pinnedOnly) {
      where.add('is_pinned = 1');
    }
    if (withAttachmentsOnly) {
      where.add("attachment_name <> ''");
    }
    final totalCount = await _countChatWhere(where.join(' AND '), vars);
    final pageWhere = List<String>.of(where);
    final pageVars = List<Variable<Object>>.of(vars);
    if (before != null) {
      pageWhere.add('(sent_at < ? OR (sent_at = ? AND id < ?))');
      pageVars
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<String>(before.id));
    }
    pageVars.add(Variable<int>(pageLimit + 1));
    final sql =
        'SELECT * FROM chat_messages'
        '${pageWhere.isEmpty ? '' : ' WHERE ${pageWhere.join(' AND ')}'}'
        ' ORDER BY sent_at DESC, id DESC LIMIT ?';
    final rows = await customSelect(sql, variables: pageVars).get();
    final fetched = _mapChatRows(rows);
    final hasMore = fetched.length > pageLimit;
    final page = hasMore ? fetched.sublist(0, pageLimit) : fetched;
    return ChatMessageListResult(
      messages: page,
      hasMore: hasMore,
      totalCount: totalCount,
      nextCursor: hasMore && page.isNotEmpty
          ? ChatMessageCursor(sentAt: page.last.sentAt, id: page.last.id)
          : null,
    );
  }

  /// Вложения беседы (все сообщения с непустым `attachment_name`), новые сверху.
  ///
  /// [kind]: пусто/`all` — все вложения; `image`/`video` — по расширению;
  /// `file` — документы и прочие файлы (кроме изображений, видео и голосовых);
  /// `voice` — голосовые сообщения. Поддерживает keyset-курсор [before].
  Future<ChatMessageListResult> getChatAttachments({
    String? peerId,
    String? groupId,
    bool personalOnly = false,
    String? kind,
    int limit = 50,
    ChatMessageCursor? before,
  }) async {
    final pageLimit = limit.clamp(1, 500);
    final where = <String>[];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    final filter = kind?.trim().toLowerCase() ?? '';
    final imageSql = _extensionSql('attachment_name', _chatImageExtensions);
    final videoSql = _extensionSql('attachment_name', _chatVideoExtensions);
    switch (filter) {
      case '':
      case 'all':
        where.add("attachment_name <> ''");
      case 'image':
        where.add("attachment_name <> '' AND kind <> 'voice' AND ($imageSql)");
      case 'video':
        where.add("attachment_name <> '' AND kind <> 'voice' AND ($videoSql)");
      case 'file':
        where.add(
          "attachment_name <> '' AND kind <> 'voice' "
          "AND NOT ($imageSql) AND NOT ($videoSql)",
        );
      case 'voice':
        where.add("kind = 'voice' AND attachment_name <> ''");
      default:
        where.add("attachment_name <> '' AND kind = ?");
        vars.add(Variable<String>(filter));
    }
    final whereSql = where.join(' AND ');
    final totalCount = await _countChatWhere(whereSql, vars);
    final pageWhere = List<String>.of(where);
    final pageVars = List<Variable<Object>>.of(vars);
    if (before != null) {
      pageWhere.add('(sent_at < ? OR (sent_at = ? AND id < ?))');
      pageVars
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<DateTime>(before.sentAt))
        ..add(Variable<String>(before.id));
    }
    pageVars.add(Variable<int>(pageLimit + 1));
    final rows = await customSelect(
      'SELECT * FROM chat_messages WHERE ${pageWhere.join(' AND ')} '
      'ORDER BY sent_at DESC, id DESC LIMIT ?',
      variables: pageVars,
    ).get();
    final fetched = _mapChatRows(rows);
    final hasMore = fetched.length > pageLimit;
    final page = hasMore ? fetched.sublist(0, pageLimit) : fetched;
    return ChatMessageListResult(
      messages: page,
      hasMore: hasMore,
      totalCount: totalCount,
      nextCursor: hasMore && page.isNotEmpty
          ? ChatMessageCursor(sentAt: page.last.sentAt, id: page.last.id)
          : null,
    );
  }

  /// Количество сообщений по фильтрам (без пагинации).
  Future<int> countChatMessages({
    String? peerId,
    String? groupId,
    bool personalOnly = false,
    bool pinnedOnly = false,
    String? kind,
    bool withAttachmentsOnly = false,
  }) async {
    final where = <String>[];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    if (pinnedOnly) {
      where.add('is_pinned = 1');
    }
    if (withAttachmentsOnly) {
      where.add("attachment_name <> ''");
    }
    _addChatKindWhere(where, vars, kind);
    return _countChatWhere(where.join(' AND '), vars);
  }

  /// Уникальные имена отправителей в беседе (для фильтра поиска).
  Future<List<String>> getChatMessageSenders({
    String? peerId,
    String? groupId,
    bool personalOnly = false,
  }) async {
    final where = <String>["sender_name <> ''"];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    final rows = await customSelect(
      'SELECT DISTINCT sender_name FROM chat_messages '
      'WHERE ${where.join(' AND ')} '
      'ORDER BY sender_name COLLATE NOCASE ASC',
      variables: vars,
    ).get();
    return rows
        .map((row) => '${row.data['sender_name'] ?? ''}')
        .where((name) => name.isNotEmpty)
        .toList(growable: false);
  }

  /// Все сообщения беседы без ограничения (для экспорта). Сортировка по
  /// возрастанию `(sentAt, id)`.
  Future<List<ChatMessageRow>> getAllChatMessagesForConversation({
    String groupId = '',
    String? peerId,
  }) async {
    final query = select(chatMessages)
      ..orderBy(<OrderClauseGenerator<$ChatMessagesTable>>[
        (t) => OrderingTerm(expression: t.sentAt),
        (t) => OrderingTerm(expression: t.id),
      ]);
    final group = groupId.trim();
    if (group.isNotEmpty) {
      query.where((t) => t.groupId.equals(group));
    } else {
      query.where((t) => t.groupId.equals(''));
      final peer = peerId?.trim() ?? '';
      if (peer.isNotEmpty) {
        query.where((t) => t.peerId.equals(peer));
      }
    }
    return query.get();
  }

  /// Закреплённые сообщения беседы (сначала недавно закреплённые).
  Future<List<ChatMessageRow>> getPinnedChatMessages({
    String? peerId,
    String? groupId,
    bool personalOnly = false,
    int limit = AppDatabase.maxChatPinnedMessages,
  }) async {
    final pageLimit = limit.clamp(1, 500);
    final where = <String>['is_pinned = 1'];
    final vars = <Variable<Object>>[];
    _addChatConversationWhere(
      where,
      vars,
      peerId: peerId,
      groupId: groupId,
      personalOnly: personalOnly,
    );
    final rows = await customSelect(
      'SELECT * FROM chat_messages WHERE ${where.join(' AND ')} '
      'ORDER BY pinned_at DESC, sent_at DESC, id DESC LIMIT ?',
      variables: <Variable<Object>>[...vars, Variable<int>(pageLimit)],
    ).get();
    return _mapChatRows(rows);
  }

  /// Закрепляет или открепляет сообщение (локально). Возвращает `false`, если
  /// сообщение не найдено или достигнут лимит [maxChatPinnedMessages] на беседу.
  Future<bool> setChatMessagePinned(
    String id,
    bool pinned, {
    DateTime? pinnedAt,
  }) async {
    final message = await getChatMessage(id);
    if (message == null) {
      return false;
    }
    if (!pinned) {
      await (update(chatMessages)..where((t) => t.id.equals(id))).write(
        const ChatMessagesCompanion(
          isPinned: Value(false),
          pinnedAt: Value<DateTime?>(null),
        ),
      );
      return true;
    }
    if (message.isPinned) {
      return true;
    }
    final pinnedCount = await countChatMessages(
      groupId: message.groupId.isEmpty ? null : message.groupId,
      personalOnly: message.groupId.isEmpty,
      pinnedOnly: true,
    );
    if (pinnedCount >= maxChatPinnedMessages) {
      return false;
    }
    final now = (pinnedAt ?? DateTime.now()).toUtc();
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(
        isPinned: const Value(true),
        pinnedAt: Value<DateTime?>(now),
      ),
    );
    return true;
  }

  // ---------------------------------------------------------------------------
  // ChatThreadPins: локально закреплённые беседы
  // ---------------------------------------------------------------------------

  /// Все закреплённые беседы (недавно закреплённые сверху).
  Future<List<ChatThreadPinRow>> getChatThreadPins() {
    return (select(chatThreadPins)
          ..orderBy(<OrderClauseGenerator<$ChatThreadPinsTable>>[
            (t) =>
                OrderingTerm(expression: t.pinnedAt, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.threadKey),
          ]))
        .get();
  }

  Future<bool> isChatThreadPinned(String threadKey) async {
    final key = threadKey.trim();
    if (key.isEmpty) {
      return false;
    }
    final row = await (select(
      chatThreadPins,
    )..where((t) => t.threadKey.equals(key))).getSingleOrNull();
    return row != null;
  }

  /// Закрепляет/открепляет беседу ([threadKey] — см. [ChatThreadKey]).
  Future<void> setChatThreadPinned(
    String threadKey,
    bool pinned, {
    DateTime? pinnedAt,
  }) async {
    final key = threadKey.trim();
    if (key.isEmpty) {
      return;
    }
    if (!pinned) {
      await (delete(
        chatThreadPins,
      )..where((t) => t.threadKey.equals(key))).go();
      return;
    }
    final existing = await (select(
      chatThreadPins,
    )..where((t) => t.threadKey.equals(key))).getSingleOrNull();
    if (existing != null) {
      return;
    }
    await into(chatThreadPins).insert(
      ChatThreadPinsCompanion.insert(
        threadKey: key,
        pinnedAt: (pinnedAt ?? DateTime.now()).toUtc(),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TrustedNetworks
  // ---------------------------------------------------------------------------

  Future<List<TrustedNetwork>> getTrustedNetworks() =>
      select(trustedNetworks).get();

  Stream<List<TrustedNetwork>> watchTrustedNetworks() =>
      select(trustedNetworks).watch();

  Future<TrustedNetwork> addTrustedNetwork({
    required String ssid,
    String bssid = '',
  }) async {
    final normalizedBssid = bssid.toLowerCase();
    final existing =
        await (select(trustedNetworks)..where(
              (t) => t.ssid.equals(ssid) & t.bssid.equals(normalizedBssid),
            ))
            .getSingleOrNull();
    if (existing != null) {
      return existing;
    }
    final id = await into(trustedNetworks).insert(
      TrustedNetworksCompanion.insert(
        ssid: ssid,
        bssid: Value(normalizedBssid),
      ),
    );
    return (select(trustedNetworks)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> removeTrustedNetwork(int id) {
    return (delete(trustedNetworks)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearTrustedNetworks() => delete(trustedNetworks).go();

  Future<bool> isTrustedNetwork({
    required String ssid,
    required String bssid,
  }) async {
    final networks = await getTrustedNetworks();
    final normalizedBssid = bssid.toLowerCase();
    for (final network in networks) {
      final ssidMatches = network.ssid == ssid;
      final bssidMatches =
          network.bssid.isEmpty ||
          normalizedBssid.isEmpty ||
          network.bssid == normalizedBssid;
      if (ssidMatches && bssidMatches) {
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // IgnorePatterns
  // ---------------------------------------------------------------------------

  Future<List<IgnorePatternRow>> getIgnorePatterns() {
    return (select(ignorePatterns)
          ..orderBy(<OrderClauseGenerator<$IgnorePatternsTable>>[
            (t) =>
                OrderingTerm(expression: t.isDefault, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id),
          ]))
        .get();
  }

  Stream<List<IgnorePatternRow>> watchIgnorePatterns() {
    return (select(ignorePatterns)
          ..orderBy(<OrderClauseGenerator<$IgnorePatternsTable>>[
            (t) =>
                OrderingTerm(expression: t.isDefault, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id),
          ]))
        .watch();
  }

  Future<void> addIgnorePattern(
    String pattern, {
    bool isDefault = false,
  }) async {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final existing =
        await (select(ignorePatterns)
              ..where((t) => t.pattern.lower().equals(trimmed.toLowerCase())))
            .getSingleOrNull();
    if (existing != null) {
      await (update(ignorePatterns)..where((t) => t.id.equals(existing.id)))
          .write(const IgnorePatternsCompanion(enabled: Value(true)));
      return;
    }
    await into(ignorePatterns).insert(
      IgnorePatternsCompanion.insert(
        pattern: trimmed,
        isDefault: Value(isDefault),
        enabled: const Value(true),
      ),
    );
  }

  Future<void> setIgnorePatternEnabled(int id, bool enabled) async {
    await (update(ignorePatterns)..where((t) => t.id.equals(id))).write(
      IgnorePatternsCompanion(enabled: Value(enabled)),
    );
  }

  Future<void> deleteIgnorePattern(int id) {
    return (delete(ignorePatterns)..where((t) => t.id.equals(id))).go();
  }

  Future<void> insertIgnorePattern({
    required String pattern,
    bool isDefault = false,
    bool enabled = true,
  }) async {
    await into(ignorePatterns).insert(
      IgnorePatternsCompanion.insert(
        pattern: pattern.trim(),
        isDefault: Value(isDefault),
        enabled: Value(enabled),
      ),
      mode: InsertMode.insertOrIgnore,
    );
  }

  Future<void> clearIgnorePatterns() => delete(ignorePatterns).go();

  // ---------------------------------------------------------------------------
  // ContactRecords
  // ---------------------------------------------------------------------------

  Future<List<ContactRecordRow>> getContactRecords({
    bool includeDeleted = false,
  }) {
    final query = select(contactRecords)
      ..orderBy(<OrderClauseGenerator<$ContactRecordsTable>>[
        (t) => OrderingTerm(expression: t.displayName),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.isDeleted.equals(false));
    }
    return query.get();
  }

  Future<void> upsertContactRecord(ContactRecordsCompanion companion) async {
    await into(contactRecords).insertOnConflictUpdate(companion);
  }

  Future<void> upsertContactRecords(
    Iterable<ContactRecordsCompanion> records,
  ) async {
    await batch((batch) {
      batch.insertAllOnConflictUpdate(contactRecords, records.toList());
    });
  }

  Future<void> deleteContactRecordHard(String id) {
    return (delete(contactRecords)..where((t) => t.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------------
  // TotpEntries
  // ---------------------------------------------------------------------------

  Future<List<TotpEntry>> getTotpEntries() async {
    final rows = await select(totpEntries).get();
    rows.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return rows;
  }

  Future<void> upsertTotpEntry(TotpEntriesCompanion companion) async {
    await into(totpEntries).insertOnConflictUpdate(companion);
  }

  Future<void> deleteTotpEntry(String id) {
    return (delete(totpEntries)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearTotpEntries() => delete(totpEntries).go();

  // ---------------------------------------------------------------------------
  // KeyValueStore
  // ---------------------------------------------------------------------------

  Future<String?> getKv(String key, {String? defaultValue}) async {
    final row = await (select(
      keyValueStore,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value ?? defaultValue;
  }

  Stream<String?> watchKv(String key) {
    return (select(keyValueStore)..where((t) => t.key.equals(key)))
        .watchSingleOrNull()
        .map((row) => row?.value);
  }

  Future<void> setKv(String key, String value) async {
    await into(keyValueStore).insertOnConflictUpdate(
      KeyValueStoreCompanion.insert(key: key, value: value),
    );
  }

  Future<void> removeKv(String key) {
    return (delete(keyValueStore)..where((t) => t.key.equals(key))).go();
  }

  // ---------------------------------------------------------------------------
  // ChatMessages: реакции, групповые чаты
  // ---------------------------------------------------------------------------

  Future<void> setChatReaction(String id, String reaction) async {
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(reaction: Value(reaction)),
    );
  }

  Future<List<ChatMessageRow>> getChatMessagesForGroup(String groupId) async {
    final query = select(chatMessages)..where((t) => t.groupId.equals(groupId));
    final rows = await query.get();
    rows.sort((a, b) {
      final byTime = a.sentAt.compareTo(b.sentAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return rows;
  }

  /// Удаляет сообщения группы во всех направлениях и локальный пин группы.
  Future<void> deleteGroupChatMessages(String groupId) async {
    final group = groupId.trim();
    if (group.isEmpty) {
      return;
    }
    await (delete(chatMessages)..where((t) => t.groupId.equals(group))).go();
    await (delete(
      chatThreadPins,
    )..where((t) => t.threadKey.equals(ChatThreadKey.group(group)))).go();
  }

  // ---------------------------------------------------------------------------
  // PasskeyEntries
  // ---------------------------------------------------------------------------

  Future<List<PasskeyEntry>> getPasskeyEntries({bool includeDeleted = false}) {
    final query = select(passkeyEntries)
      ..orderBy(<OrderClauseGenerator<$PasskeyEntriesTable>>[
        (t) => OrderingTerm(expression: t.rpId),
        (t) => OrderingTerm(expression: t.username),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.isDeleted.equals(false));
    }
    return query.get();
  }

  Future<PasskeyEntry?> getPasskeyEntry(String id) {
    return (select(
      passkeyEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<void> upsertPasskeyEntry(PasskeyEntriesCompanion companion) async {
    await into(passkeyEntries).insertOnConflictUpdate(companion);
  }

  Future<void> deletePasskeyEntryHard(String id) {
    return (delete(passkeyEntries)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearPasskeyEntries() => delete(passkeyEntries).go();

  // ---------------------------------------------------------------------------
  // VaultNotes + вложения
  // ---------------------------------------------------------------------------

  Future<List<VaultNote>> getVaultNotes({bool includeDeleted = false}) {
    final query = select(vaultNotes)
      ..orderBy(<OrderClauseGenerator<$VaultNotesTable>>[
        (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.isDeleted.equals(false));
    }
    return query.get();
  }

  Future<VaultNote?> getVaultNote(String id) {
    return (select(
      vaultNotes,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<void> upsertVaultNote(VaultNotesCompanion companion) async {
    await into(vaultNotes).insertOnConflictUpdate(companion);
  }

  Future<void> deleteVaultNoteHard(String id) async {
    await (delete(
      vaultNoteAttachments,
    )..where((t) => t.noteId.equals(id))).go();
    await (delete(vaultNotes)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearVaultNotes() async {
    await delete(vaultNoteAttachments).go();
    await delete(vaultNotes).go();
  }

  Future<List<VaultNoteAttachment>> getVaultNoteAttachments(String noteId) {
    return (select(vaultNoteAttachments)
          ..where((t) => t.noteId.equals(noteId))
          ..orderBy(<OrderClauseGenerator<$VaultNoteAttachmentsTable>>[
            (t) => OrderingTerm(expression: t.createdAt),
          ]))
        .get();
  }

  Future<List<VaultNoteAttachment>> getAllVaultNoteAttachments() =>
      select(vaultNoteAttachments).get();

  Future<void> upsertVaultNoteAttachment(
    VaultNoteAttachmentsCompanion companion,
  ) async {
    await into(vaultNoteAttachments).insertOnConflictUpdate(companion);
  }

  Future<void> deleteVaultNoteAttachment(String id) {
    return (delete(vaultNoteAttachments)..where((t) => t.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------------
  // RemoteQueueEntries (офлайн-очередь удалённого проводника)
  // ---------------------------------------------------------------------------

  Future<int> insertRemoteQueueEntry({
    required String peerId,
    required String type,
    required String payloadJson,
    DateTime? createdAt,
  }) {
    return into(remoteQueueEntries).insert(
      RemoteQueueEntriesCompanion.insert(
        peerId: Value(peerId),
        type: type,
        payloadJson: Value(payloadJson),
        createdAt: createdAt ?? DateTime.now(),
      ),
    );
  }

  Future<List<RemoteQueueEntry>> getRemoteQueueEntries({
    String? status,
    String? peerId,
  }) {
    final query = select(remoteQueueEntries)
      ..orderBy(<OrderClauseGenerator<$RemoteQueueEntriesTable>>[
        (t) => OrderingTerm(expression: t.id),
      ]);
    if (status != null && status.isNotEmpty) {
      query.where((t) => t.status.equals(status));
    }
    if (peerId != null && peerId.isNotEmpty) {
      query.where((t) => t.peerId.equals(peerId));
    }
    return query.get();
  }

  Future<void> updateRemoteQueueEntry(
    int id, {
    String? status,
    String? error,
  }) async {
    await (update(remoteQueueEntries)..where((t) => t.id.equals(id))).write(
      RemoteQueueEntriesCompanion(
        status: status == null ? const Value.absent() : Value(status),
        error: error == null ? const Value.absent() : Value(error),
      ),
    );
  }

  Future<void> deleteRemoteQueueEntry(int id) {
    return (delete(remoteQueueEntries)..where((t) => t.id.equals(id))).go();
  }

  /// Очищает очередь операций; при непустом [peerId] — только этого устройства.
  Future<void> clearRemoteQueueEntries({String? peerId}) async {
    if (peerId == null || peerId.isEmpty) {
      await delete(remoteQueueEntries).go();
      return;
    }
    await (delete(
      remoteQueueEntries,
    )..where((t) => t.peerId.equals(peerId))).go();
  }

  /// Возвращает все невыполненные операции очереди в статус `pending`
  /// (для кнопки «Повторить»/«Выполнить сейчас»). При непустом [peerId] —
  /// только операции этого устройства.
  Future<int> resetFailedRemoteQueueEntries({String? peerId}) async {
    final query = select(remoteQueueEntries)
      ..where((t) => t.status.equals('failed'));
    if (peerId != null && peerId.isNotEmpty) {
      query.where((t) => t.peerId.equals(peerId));
    }
    final failed = await query.get();
    for (final row in failed) {
      await (update(
        remoteQueueEntries,
      )..where((t) => t.id.equals(row.id))).write(
        const RemoteQueueEntriesCompanion(
          status: Value('pending'),
          error: Value(''),
        ),
      );
    }
    return failed.length;
  }

  // ---------------------------------------------------------------------------
  // NotificationEntries (история уведомлений с ответом)
  // ---------------------------------------------------------------------------

  Future<void> upsertNotificationEntry(
    NotificationEntriesCompanion companion,
  ) async {
    await into(notificationEntries).insertOnConflictUpdate(companion);
  }

  Future<List<NotificationEntry>> getNotificationEntries({
    int limit = 200,
  }) async {
    final rows =
        await (select(
              notificationEntries,
            )..orderBy(<OrderClauseGenerator<$NotificationEntriesTable>>[
              (t) =>
                  OrderingTerm(expression: t.postedAt, mode: OrderingMode.desc),
            ]))
            .get();
    if (rows.length > limit) {
      return rows.sublist(0, limit);
    }
    return rows;
  }

  Stream<List<NotificationEntry>> watchNotificationEntries({int limit = 200}) {
    return (select(notificationEntries)
          ..orderBy(<OrderClauseGenerator<$NotificationEntriesTable>>[
            (t) =>
                OrderingTerm(expression: t.postedAt, mode: OrderingMode.desc),
          ])
          ..limit(limit))
        .watch();
  }

  Future<void> deleteNotificationEntry(String id) {
    return (delete(notificationEntries)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearNotificationEntries() => delete(notificationEntries).go();

  /// Оставляет в истории не более [keep] последних уведомлений.
  Future<int> pruneNotificationEntries({int keep = 300}) async {
    final rows = await getNotificationEntries(limit: 2000);
    if (rows.length <= keep) {
      return 0;
    }
    var removed = 0;
    for (final row in rows.skip(keep)) {
      await (delete(
        notificationEntries,
      )..where((t) => t.id.equals(row.id))).go();
      removed++;
    }
    return removed;
  }

  // ---------------------------------------------------------------------------
  // Мультиустройство: отзыв и ключи устройств
  // ---------------------------------------------------------------------------

  /// Отзывает (или восстанавливает при null) доступ сопряжённого устройства.
  Future<void> setPairedDeviceRevoked(int id, DateTime? revokedAt) async {
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(
        revokedAt: Value(revokedAt),
        lastRoute: revokedAt == null ? const Value('') : const Value('offline'),
      ),
    );
  }

  /// Обновляет присутствие/маршрут устройства, не меняя остальные поля.
  Future<void> touchPairedDevicePresence({
    required int id,
    required String route,
    DateTime? seenAt,
  }) async {
    await (update(pairedDevices)..where((t) => t.id.equals(id))).write(
      PairedDevicesCompanion(
        lastRoute: Value(route),
        lastSeenAt: Value(seenAt ?? DateTime.now().toUtc()),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Chat 3.0: история изменений и групповые ключи
  // ---------------------------------------------------------------------------

  Future<void> addChatMessageHistory(
    ChatMessageHistoriesCompanion entry,
  ) async {
    await into(chatMessageHistories).insert(entry);
  }

  Future<List<ChatMessageHistoryRow>> getChatMessageHistory(String messageId) {
    return (select(chatMessageHistories)
          ..where((t) => t.messageId.equals(messageId))
          ..orderBy(<OrderClauseGenerator<$ChatMessageHistoriesTable>>[
            (t) => OrderingTerm(expression: t.timestamp),
            (t) => OrderingTerm(expression: t.id),
          ]))
        .get();
  }

  Future<void> upsertChatGroupKeyEnvelope(
    ChatGroupKeyEnvelopesCompanion envelope,
  ) async {
    await into(chatGroupKeyEnvelopes).insertOnConflictUpdate(envelope);
  }

  Future<List<ChatGroupKeyEnvelopeRow>> getChatGroupKeyEnvelopes(
    String groupId, {
    int? epoch,
  }) {
    final query = select(chatGroupKeyEnvelopes)
      ..where((t) => t.groupId.equals(groupId));
    if (epoch != null) {
      query.where((t) => t.epoch.equals(epoch));
    }
    query.orderBy(<OrderClauseGenerator<$ChatGroupKeyEnvelopesTable>>[
      (t) => OrderingTerm(expression: t.epoch, mode: OrderingMode.desc),
      (t) => OrderingTerm(expression: t.memberDeviceId),
    ]);
    return query.get();
  }

  Future<int> nextChatGroupKeyEpoch(String groupId) async {
    final rows = await getChatGroupKeyEnvelopes(groupId);
    var maxEpoch = 0;
    for (final row in rows) {
      if (row.epoch > maxEpoch) {
        maxEpoch = row.epoch;
      }
    }
    return maxEpoch + 1;
  }

  Future<void> deleteChatGroupKeyEnvelopes(String groupId) {
    return (delete(
      chatGroupKeyEnvelopes,
    )..where((t) => t.groupId.equals(groupId))).go();
  }

  /// Мягко удаляет сообщение (Chat 3.0), сохраняя запись для истории.
  Future<void> softDeleteChatMessage(
    String id, {
    required DateTime deletedAt,
    required String deletedBy,
  }) async {
    await (update(chatMessages)..where((t) => t.id.equals(id))).write(
      ChatMessagesCompanion(
        deletedAt: Value(deletedAt),
        deletedBy: Value(deletedBy),
      ),
    );
  }
}
