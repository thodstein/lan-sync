/// Continuity Clipboard: E2EE-синхронизация буфера обмена (Этап 8).
///
/// Поддерживает Win32 AddClipboardFormatListener/arboard и Android
/// ClipboardManager через адаптеры, E2EE-транспорты mDNS/iroh/Telegram,
/// шифрование AES-256-GCM, определение типа (текст/ссылка/таблица/скриншот),
/// фильтр секретов (пароли, карты/Luhn, CVV, OTP, приватные ключи, seed),
/// затирание чувствительного буфера через 30 сек, шифрованную историю
/// последних 200 копирований и защиту от replay.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

import 'pro_common.dart';

class ContinuityClipboardException implements Exception {
  const ContinuityClipboardException(this.message);

  final String message;

  @override
  String toString() => 'ContinuityClipboardException: $message';
}

class ClipboardCipherException implements Exception {
  const ClipboardCipherException(this.message);

  final String message;

  @override
  String toString() => 'ClipboardCipherException: $message';
}

// ---------------------------------------------------------------------------
// Классификация содержимого и фильтр секретов
// ---------------------------------------------------------------------------

enum ClipboardContentType { text, link, table, image }

class ClipboardPayload {
  const ClipboardPayload({
    required this.type,
    this.text = '',
    this.imageBytes,
    this.width = 0,
    this.height = 0,
  });

  factory ClipboardPayload.fromText(String text) {
    final trimmed = text.trim();
    return ClipboardPayload(
      type: ClipboardClassifier.detectTextType(trimmed),
      text: text,
    );
  }

  factory ClipboardPayload.fromImage(
    Uint8List bytes, {
    int width = 0,
    int height = 0,
  }) {
    return ClipboardPayload(
      type: ClipboardContentType.image,
      imageBytes: bytes,
      width: width,
      height: height,
    );
  }

  final ClipboardContentType type;
  final String text;
  final Uint8List? imageBytes;
  final int width;
  final int height;

  bool get isEmpty {
    if (type == ClipboardContentType.image) {
      return imageBytes == null || imageBytes!.isEmpty;
    }
    return text.trim().isEmpty;
  }

  int get byteSize => type == ClipboardContentType.image
      ? (imageBytes?.length ?? 0)
      : utf8.encode(text).length;

  String get contentHash {
    final bytes = type == ClipboardContentType.image
        ? <int>[1, ...?imageBytes]
        : <int>[0, ...utf8.encode(text)];
    return crypto.sha256.convert(bytes).toString();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type.name,
    'text': text,
    if (imageBytes != null) 'image': base64Encode(imageBytes!),
    'width': width,
    'height': height,
  };

  static ClipboardPayload? tryFromJson(Map<String, dynamic> json) {
    final rawType = '${json['type'] ?? 'text'}'.trim();
    var type = ClipboardContentType.values.firstWhere(
      (item) => item.name == rawType,
      orElse: () => ClipboardContentType.text,
    );
    Uint8List? imageBytes;
    final rawImage = json['image'];
    if (rawImage is String && rawImage.isNotEmpty) {
      try {
        imageBytes = base64Decode(rawImage);
      } catch (_) {
        return null;
      }
    }
    final text = '${json['text'] ?? ''}';
    if (type == ClipboardContentType.image &&
        (imageBytes == null || imageBytes.isEmpty)) {
      return null;
    }
    if (type != ClipboardContentType.image) {
      imageBytes = null;
      if (text.trim().isEmpty) {
        return null;
      }
    }
    return ClipboardPayload(
      type: type,
      text: text,
      imageBytes: imageBytes,
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
    );
  }
}

class ClipboardClassifier {
  const ClipboardClassifier._();

  static final RegExp _linkPattern = RegExp(
    r'^(https?://|ftp://|www\.)\S+$',
    caseSensitive: false,
  );

  static ClipboardContentType detectTextType(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return ClipboardContentType.text;
    }
    if (!trimmed.contains('\n') && _linkPattern.hasMatch(trimmed)) {
      return ClipboardContentType.link;
    }
    if (looksLikeTable(trimmed)) {
      return ClipboardContentType.table;
    }
    return ClipboardContentType.text;
  }

  static bool looksLikeTable(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.length < 2) {
      return false;
    }
    if (lines.every((line) => line.contains('\t'))) {
      final columns = lines.map((line) => line.split('\t').length).toSet();
      return columns.length == 1 && columns.first >= 2;
    }
    if (lines.every((line) => line.contains('|'))) {
      final columns = lines.map((line) => line.split('|').length).toSet();
      return columns.length == 1 && columns.first >= 3;
    }
    return false;
  }
}

enum SensitiveKind {
  password,
  bankCard,
  cvv,
  otpCode,
  privateKey,
  seedPhrase,
  token,
}

class SensitiveDetection {
  const SensitiveDetection({
    required this.sensitive,
    this.kind,
    this.reason = '',
  });

  const SensitiveDetection.clean()
    : sensitive = false,
      kind = null,
      reason = '';

  final bool sensitive;
  final SensitiveKind? kind;
  final String reason;
}

/// Детерминированный фильтр секретов в тексте буфера обмена.
class SecretFilter {
  const SecretFilter._();

  static final RegExp _privateKey = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|BEGIN OPENSSH PRIVATE KEY',
  );

  static final RegExp _passwordKeyword = RegExp(
    r'(?:^|[\s,;])(password|passwd|пароль|пароли|passcode|pin|пин)\s*[:=\-]\s*\S+',
    caseSensitive: false,
  );

  static final RegExp _tokenKeyword = RegExp(
    r'(?:^|[\s,;])(token|токен|secret|секрет|api[_\s-]?key)\s*[:=\-]\s*\S+',
    caseSensitive: false,
  );

  static final RegExp _cvv = RegExp(
    r'\b(?:cvv2?|cvc2?|ccv|cid)\s*[:#\-]?\s*\d{3,4}\b',
    caseSensitive: false,
  );

  static final RegExp _otpWithKeyword = RegExp(
    r'(?:код|code|otp|одноразов\w*|смс[\s-]?код|verification code|2fa)\D{0,20}\b\d{4,8}\b',
    caseSensitive: false,
  );

  static final RegExp _standaloneOtp = RegExp(r'^\d{6}$');

  static final RegExp _knownTokenPrefix = RegExp(
    r'\b(?:sk|pk|rk|ghp|gho|github_pat|xox[baprs])[-_][A-Za-z0-9_-]{16,}\b|Bearer\s+[A-Za-z0-9._-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}',
  );

  static final RegExp _seedKeyword = RegExp(
    r'seed\s*phrase|mnemonic|сид[-\s]?фраз|фраза восстановления|recovery phrase|12 слов|24 слова',
    caseSensitive: false,
  );

  static const Set<String> _bip39Sample = <String>{
    'abandon',
    'ability',
    'able',
    'about',
    'above',
    'absent',
    'absorb',
    'abstract',
    'absurd',
    'abuse',
    'access',
    'accident',
    'account',
    'accuse',
    'achieve',
    'acid',
    'acoustic',
    'acquire',
    'across',
    'act',
    'action',
    'actor',
    'actual',
    'adapt',
    'add',
    'address',
    'adjust',
    'admit',
    'adult',
    'advance',
    'advice',
    'affair',
    'afford',
    'afraid',
    'again',
    'agent',
    'agree',
    'ahead',
    'air',
    'airport',
    'album',
    'alert',
    'alien',
    'allow',
    'almost',
    'alone',
    'alpha',
    'already',
    'also',
    'alter',
    'always',
    'among',
    'amount',
    'anchor',
    'ancient',
    'anger',
    'angle',
    'angry',
    'animal',
    'ankle',
    'announce',
    'annual',
    'another',
    'answer',
    'antenna',
    'anxiety',
    'apart',
    'apology',
    'appear',
    'apple',
    'approve',
    'april',
    'area',
    'arena',
    'argue',
    'armor',
    'army',
    'around',
    'arrange',
    'arrest',
    'arrive',
    'arrow',
    'art',
    'artist',
    'artwork',
    'ask',
    'aspect',
    'asset',
    'assist',
    'assume',
    'atom',
    'attack',
    'attend',
    'attitude',
    'attract',
    'auction',
    'audit',
    'august',
    'aunt',
    'author',
    'auto',
    'autumn',
    'average',
    'avoid',
    'awake',
    'aware',
    'away',
    'awesome',
    'awful',
    'axis',
    'bacon',
    'badge',
    'bag',
    'balance',
    'balcony',
    'ball',
    'bamboo',
    'banana',
    'banner',
    'bar',
    'barely',
    'bargain',
    'barrel',
    'base',
    'basic',
    'basket',
    'battle',
    'beach',
    'bean',
    'beauty',
    'because',
    'become',
    'beef',
    'before',
    'begin',
    'behave',
    'behind',
    'believe',
    'below',
    'belt',
    'bench',
    'benefit',
    'best',
    'betray',
    'better',
    'between',
    'beyond',
    'bicycle',
    'bid',
    'bike',
    'bind',
    'biology',
    'bird',
    'birth',
    'bitter',
    'black',
    'blade',
    'blame',
    'blanket',
    'blast',
    'bleak',
    'bless',
    'blind',
    'blood',
    'blossom',
    'blouse',
    'blue',
    'blur',
    'blush',
    'board',
    'boat',
    'body',
    'boil',
    'bomb',
    'bone',
    'bonus',
    'book',
    'boost',
    'border',
    'boring',
    'borrow',
    'boss',
    'bottom',
    'bounce',
    'box',
    'boy',
    'bracket',
    'brain',
    'brand',
    'brass',
    'brave',
    'bread',
    'breeze',
    'brick',
    'bridge',
    'brief',
    'bright',
    'bring',
    'brisk',
    'broccoli',
    'broken',
    'bronze',
    'broom',
    'brother',
    'brown',
    'brush',
    'bubble',
    'buddy',
    'budget',
    'buffalo',
    'build',
    'bulb',
    'bulk',
    'bullet',
    'bundle',
    'bunker',
    'burden',
    'burger',
    'burst',
    'bus',
    'business',
    'busy',
    'butter',
    'buyer',
    'buzz',
    'cabbage',
    'cabin',
    'cable',
    'cactus',
    'cage',
    'cake',
    'call',
    'calm',
    'camera',
    'camp',
    'can',
    'canal',
    'cancel',
    'candy',
    'cannon',
    'canoe',
    'canvas',
    'canyon',
    'capable',
    'capital',
    'captain',
    'car',
    'carbon',
    'card',
    'cargo',
    'carpet',
    'carry',
    'cart',
    'case',
    'cash',
    'casino',
    'castle',
    'casual',
    'cat',
    'catalog',
    'catch',
    'category',
    'cattle',
    'caught',
    'cause',
    'caution',
    'cave',
    'ceiling',
    'celery',
    'cement',
    'census',
    'century',
    'cereal',
    'certain',
    'chair',
    'chalk',
    'champion',
    'change',
    'chaos',
    'chapter',
    'charge',
    'chase',
    'chat',
    'cheap',
    'check',
    'cheese',
    'chef',
    'cherry',
    'chest',
    'chicken',
    'chief',
    'child',
    'chimney',
    'choice',
    'choose',
    'chronic',
    'chuckle',
    'chunk',
    'churn',
    'cigar',
    'cinnamon',
    'circle',
    'citizen',
    'city',
    'civil',
    'claim',
    'clap',
    'clarify',
    'claw',
    'clay',
    'clean',
    'clerk',
    'clever',
    'click',
    'client',
    'cliff',
    'climb',
    'clinic',
    'clip',
    'clock',
    'clog',
    'close',
    'cloth',
    'cloud',
    'clown',
    'club',
    'clump',
    'cluster',
    'clutch',
    'coach',
    'coast',
    'coconut',
    'code',
    'coffee',
    'coil',
    'coin',
    'collect',
    'color',
    'column',
    'combine',
    'come',
    'comfort',
    'comic',
    'common',
    'company',
    'concert',
    'conduct',
    'confirm',
    'congress',
    'connect',
    'consider',
    'control',
    'convince',
    'cook',
    'cool',
    'copper',
    'copy',
    'coral',
    'core',
    'corn',
    'correct',
    'cost',
    'cotton',
    'couch',
    'country',
    'couple',
    'course',
    'cousin',
    'cover',
    'coyote',
    'crack',
    'cradle',
    'craft',
    'cram',
    'crane',
    'crash',
    'crater',
    'crawl',
    'crazy',
    'cream',
    'credit',
    'creek',
    'crew',
    'cricket',
    'crime',
    'crisp',
    'critic',
    'crop',
    'cross',
    'crouch',
    'crowd',
    'crucial',
    'cruel',
    'cruise',
    'crumble',
    'crunch',
    'crush',
    'cry',
    'crystal',
    'cube',
    'culture',
    'cup',
    'cupboard',
    'curious',
    'current',
    'curtain',
    'curve',
    'cushion',
    'custom',
    'cute',
    'cycle',
  };

  static SensitiveDetection inspect(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return const SensitiveDetection.clean();
    }
    if (_privateKey.hasMatch(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.privateKey,
        reason: 'Приватный ключ',
      );
    }
    if (_seedKeyword.hasMatch(trimmed) || _looksLikeSeedPhrase(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.seedPhrase,
        reason: 'Seed-фраза',
      );
    }
    if (_passwordKeyword.hasMatch(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.password,
        reason: 'Пароль',
      );
    }
    if (_tokenKeyword.hasMatch(trimmed) ||
        _knownTokenPrefix.hasMatch(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.token,
        reason: 'Токен/секрет',
      );
    }
    if (_cvv.hasMatch(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.cvv,
        reason: 'CVV',
      );
    }
    if (_otpWithKeyword.hasMatch(trimmed) || _standaloneOtp.hasMatch(trimmed)) {
      return const SensitiveDetection(
        sensitive: true,
        kind: SensitiveKind.otpCode,
        reason: 'Код подтверждения',
      );
    }
    for (final match in RegExp(r'\d(?:[ -]?\d){12,18}').allMatches(trimmed)) {
      final digits = match.group(0)!.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.length >= 13 && digits.length <= 19 && isLuhnValid(digits)) {
        return const SensitiveDetection(
          sensitive: true,
          kind: SensitiveKind.bankCard,
          reason: 'Номер банковской карты',
        );
      }
    }
    return const SensitiveDetection.clean();
  }

  static bool isLuhnValid(String digits) {
    if (digits.isEmpty || !RegExp(r'^\d+$').hasMatch(digits)) {
      return false;
    }
    var sum = 0;
    var doubleIt = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var value = digits.codeUnitAt(i) - 48;
      if (doubleIt) {
        value *= 2;
        if (value > 9) {
          value -= 9;
        }
      }
      sum += value;
      doubleIt = !doubleIt;
    }
    return sum > 0 && sum % 10 == 0;
  }

  static bool _looksLikeSeedPhrase(String text) {
    final words = text
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList(growable: false);
    if (words.length != 12 && words.length != 24) {
      return false;
    }
    var known = 0;
    for (final word in words) {
      if (!RegExp(r'^[a-z]{3,8}$').hasMatch(word)) {
        return false;
      }
      if (_bip39Sample.contains(word)) {
        known++;
      }
    }
    return known >= 2;
  }
}

// ---------------------------------------------------------------------------
// Шифрование
// ---------------------------------------------------------------------------

abstract class ClipboardCipher {
  Future<String> encryptText(String plaintext, {String aad = ''});

  Future<String> decryptText(String envelopeBase64, {String aad = ''});
}

/// AES-256-GCM (nonce 12 байт + ciphertext + MAC 16 байт, base64).
class AesGcmClipboardCipher implements ClipboardCipher {
  AesGcmClipboardCipher(List<int> keyBytes)
    : _keyBytes = List<int>.unmodifiable(keyBytes) {
    if (_keyBytes.length != 32) {
      throw ArgumentError('Ключ AES-256 должен быть длиной 32 байта');
    }
  }

  static const int nonceLength = 12;
  static const int macLength = 16;

  final List<int> _keyBytes;
  final AesGcm _aead = AesGcm.with256bits();

  @override
  Future<String> encryptText(String plaintext, {String aad = ''}) async {
    final box = await _aead.encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKey(_keyBytes),
      nonce: _randomNonce(),
      aad: utf8.encode(aad),
    );
    return base64Encode(box.concatenation());
  }

  @override
  Future<String> decryptText(String envelopeBase64, {String aad = ''}) async {
    try {
      final envelope = base64Decode(envelopeBase64);
      if (envelope.length < nonceLength + macLength) {
        throw const ClipboardCipherException('Слишком короткий конверт');
      }
      final box = SecretBox.fromConcatenation(
        envelope,
        nonceLength: nonceLength,
        macLength: macLength,
      );
      final clear = await _aead.decrypt(
        box,
        secretKey: SecretKey(_keyBytes),
        aad: utf8.encode(aad),
      );
      return utf8.decode(clear);
    } on ClipboardCipherException {
      rethrow;
    } catch (_) {
      throw const ClipboardCipherException(
        'Не удалось расшифровать данные буфера обмена',
      );
    }
  }

  List<int> _randomNonce() {
    final random = math.Random.secure();
    return List<int>.generate(nonceLength, (_) => random.nextInt(256));
  }
}

// ---------------------------------------------------------------------------
// Платформенные адаптеры буфера обмена
// ---------------------------------------------------------------------------

class ClipboardChange {
  const ClipboardChange({
    this.text,
    this.imageBytes,
    this.width = 0,
    this.height = 0,
    this.timestamp,
  });

  final String? text;
  final Uint8List? imageBytes;
  final int width;
  final int height;
  final DateTime? timestamp;

  ClipboardPayload? toPayload() {
    if (imageBytes != null && imageBytes!.isNotEmpty) {
      return ClipboardPayload.fromImage(
        imageBytes!,
        width: width,
        height: height,
      );
    }
    final value = text;
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    return ClipboardPayload.fromText(value);
  }
}

abstract class ContinuityClipboardAdapter {
  String get platformName;

  Stream<ClipboardChange> get changes;

  Future<void> startListening();

  Future<void> stopListening();

  Future<String?> readText();

  Future<Uint8List?> readImage();

  Future<void> writeText(String text);

  Future<void> writeImage(Uint8List bytes);

  Future<void> clear();
}

/// Общая реализация через MethodChannel + EventChannel (Win32/Android).
class MethodChannelContinuityClipboardAdapter
    implements ContinuityClipboardAdapter {
  MethodChannelContinuityClipboardAdapter({
    required this.platformName,
    required String channelName,
    required String eventChannelName,
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel = methodChannel ?? MethodChannel(channelName),
       _eventChannel = eventChannel ?? EventChannel(eventChannelName),
       _eventStream = eventStream;

  @override
  final String platformName;
  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<ClipboardChange> _controller =
      StreamController<ClipboardChange>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  bool _listening = false;

  @override
  Stream<ClipboardChange> get changes => _controller.stream;

  @override
  Future<void> startListening() async {
    if (_listening) {
      return;
    }
    try {
      await _methodChannel.invokeMethod<void>('startListening');
    } on MissingPluginException {
      throw ContinuityClipboardException(
        'Слушатель буфера обмена ($platformName) недоступен',
      );
    } on PlatformException catch (error) {
      throw ContinuityClipboardException(
        'Не удалось запустить слушатель буфера: ${error.message ?? error.code}',
      );
    }
    await _subscription?.cancel();
    final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
    _subscription = stream.listen(
      (event) {
        final change = _parseEvent(event);
        if (change != null && !_controller.isClosed) {
          _controller.add(change);
        }
      },
      onError: (_) {
        // Ошибки потока не должны завершать сервис.
      },
    );
    _listening = true;
  }

  ClipboardChange? _parseEvent(dynamic event) {
    if (event is String) {
      final payload = ClipboardPayload.fromText(event);
      return ClipboardChange(text: payload.text);
    }
    if (event is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(event);
    final text = map['text'];
    final image = map['image'] ?? map['imageBytes'];
    final timestampMs = (map['timestampMs'] as num?)?.toInt();
    final timestamp = timestampMs != null && timestampMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
        : null;
    if (image is Uint8List && image.isNotEmpty) {
      return ClipboardChange(
        imageBytes: image,
        width: (map['width'] as num?)?.toInt() ?? 0,
        height: (map['height'] as num?)?.toInt() ?? 0,
        timestamp: timestamp,
      );
    }
    if (text is String && text.trim().isNotEmpty) {
      return ClipboardChange(text: text, timestamp: timestamp);
    }
    return null;
  }

  @override
  Future<void> stopListening() async {
    _listening = false;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<void>('stopListening');
    } catch (_) {
      // Канал мог быть закрыт.
    }
  }

  @override
  Future<String?> readText() => _invokeRead<String>('readText');

  @override
  Future<Uint8List?> readImage() => _invokeRead<Uint8List>('readImage');

  @override
  Future<void> writeText(String text) =>
      _invokeVoid('writeText', <String, dynamic>{'text': text});

  @override
  Future<void> writeImage(Uint8List bytes) =>
      _invokeVoid('writeImage', <String, dynamic>{'bytes': bytes});

  @override
  Future<void> clear() => _invokeVoid('clear');

  Future<T?> _invokeRead<T>(String method) async {
    try {
      return await _methodChannel.invokeMethod<T>(method);
    } on MissingPluginException {
      throw ContinuityClipboardException(
        'Буфер обмена ($platformName) недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ContinuityClipboardException(
        'Ошибка чтения буфера: ${error.message ?? error.code}',
      );
    }
  }

  Future<void> _invokeVoid(String method, [Map<String, dynamic>? args]) async {
    try {
      await _methodChannel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      throw ContinuityClipboardException(
        'Буфер обмена ($platformName) недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ContinuityClipboardException(
        'Ошибка буфера обмена: ${error.message ?? error.code}',
      );
    }
  }

  Future<void> dispose() async {
    await stopListening();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

/// Windows: Win32 AddClipboardFormatListener / arboard.
class Win32ClipboardAdapter extends MethodChannelContinuityClipboardAdapter {
  Win32ClipboardAdapter({
    super.methodChannel,
    super.eventChannel,
    super.eventStream,
  }) : super(
         platformName: 'win32',
         channelName: 'lan_sync/continuity_clipboard',
         eventChannelName: 'lan_sync/continuity_clipboard/events',
       );
}

/// Android: ClipboardManager + OnPrimaryClipChangedListener.
class AndroidClipboardAdapter extends MethodChannelContinuityClipboardAdapter {
  AndroidClipboardAdapter({
    super.methodChannel,
    super.eventChannel,
    super.eventStream,
  }) : super(
         platformName: 'android',
         channelName: 'lan_sync/android_clipboard',
         eventChannelName: 'lan_sync/android_clipboard/events',
       );
}

// ---------------------------------------------------------------------------
// E2EE-транспорт
// ---------------------------------------------------------------------------

enum ClipboardTransportKind { mdns, iroh, telegram }

class ClipboardEnvelope {
  const ClipboardEnvelope({
    required this.id,
    required this.senderDeviceId,
    required this.seq,
    required this.timestampMs,
    required this.contentType,
    required this.ciphertext,
  });

  final String id;
  final String senderDeviceId;
  final int seq;
  final int timestampMs;
  final String contentType;
  final String ciphertext;

  String aad() => '$id|$senderDeviceId|$seq|$timestampMs';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'senderDeviceId': senderDeviceId,
    'seq': seq,
    'timestampMs': timestampMs,
    'contentType': contentType,
    'ciphertext': ciphertext,
  };

  static ClipboardEnvelope? tryFromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}'.trim();
    final sender = '${json['senderDeviceId'] ?? ''}'.trim();
    final ciphertext = '${json['ciphertext'] ?? ''}'.trim();
    final seq = (json['seq'] as num?)?.toInt();
    final timestampMs = (json['timestampMs'] as num?)?.toInt();
    if (id.isEmpty ||
        sender.isEmpty ||
        ciphertext.isEmpty ||
        seq == null ||
        timestampMs == null) {
      return null;
    }
    return ClipboardEnvelope(
      id: id,
      senderDeviceId: sender,
      seq: seq,
      timestampMs: timestampMs,
      contentType: '${json['contentType'] ?? 'text'}',
      ciphertext: ciphertext,
    );
  }
}

abstract class ClipboardTransport {
  Stream<ClipboardEnvelope> get incoming;

  Future<void> send(ClipboardEnvelope envelope);

  Future<void> dispose();
}

/// Транспорт через mDNS/iroh/Telegram (нативные мосты, только шифртекст).
class ChannelClipboardTransport implements ClipboardTransport {
  ChannelClipboardTransport({
    required this.kind,
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel('lan_sync/continuity_clipboard'),
       _eventChannel =
           eventChannel ??
           EventChannel('lan_sync/continuity_clipboard/incoming_${kind.name}'),
       _eventStream = eventStream;

  final ClipboardTransportKind kind;
  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<ClipboardEnvelope> _controller =
      StreamController<ClipboardEnvelope>.broadcast();
  StreamSubscription<dynamic>? _subscription;

  @override
  Stream<ClipboardEnvelope> get incoming {
    _ensureListening();
    return _controller.stream;
  }

  void _ensureListening() {
    if (_subscription != null) {
      return;
    }
    final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
    _subscription = stream.listen(
      (event) {
        if (event is! Map) {
          return;
        }
        final envelope = ClipboardEnvelope.tryFromJson(
          Map<String, dynamic>.from(event),
        );
        if (envelope != null && !_controller.isClosed) {
          _controller.add(envelope);
        }
      },
      onError: (_) {
        // Ошибки канала игнорируются.
      },
    );
  }

  @override
  Future<void> send(ClipboardEnvelope envelope) async {
    try {
      await _methodChannel.invokeMethod<void>('sendClipboardEnvelope', {
        'transport': kind.name,
        'envelope': envelope.toJson(),
      });
    } on MissingPluginException {
      throw ContinuityClipboardException(
        'Транспорт ${kind.name} недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ContinuityClipboardException(
        'Ошибка отправки через ${kind.name}: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

// ---------------------------------------------------------------------------
// Шифрованная история (последние 200 копирований)
// ---------------------------------------------------------------------------

class ClipboardHistoryEntry {
  const ClipboardHistoryEntry({
    required this.id,
    required this.createdAt,
    required this.direction,
    required this.payload,
  });

  final String id;
  final DateTime createdAt;
  final String direction;
  final ClipboardPayload payload;

  String get contentHash => payload.contentHash;

  String get preview {
    if (payload.type == ClipboardContentType.image) {
      final width = payload.width;
      final height = payload.height;
      return width > 0 && height > 0
          ? '[изображение ${width}x$height]'
          : '[изображение]';
    }
    final singleLine = payload.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= 80) {
      return singleLine;
    }
    return '${singleLine.substring(0, 80)}…';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
    'direction': direction,
    'payload': payload.toJson(),
  };

  static ClipboardHistoryEntry? tryFromJson(Map<String, dynamic> json) {
    try {
      final id = '${json['id'] ?? ''}'.trim();
      final timestamp = (json['createdAt'] as num?)?.toInt() ?? 0;
      final rawPayload = json['payload'];
      if (id.isEmpty || timestamp <= 0 || rawPayload is! Map) {
        return null;
      }
      final payload = ClipboardPayload.tryFromJson(
        Map<String, dynamic>.from(rawPayload),
      );
      if (payload == null) {
        return null;
      }
      return ClipboardHistoryEntry(
        id: id,
        createdAt: DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
        direction: '${json['direction'] ?? 'local'}',
        payload: payload,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Зашифрованная история буфера обмена в KV (без открытого текста).
class ClipboardHistoryStore {
  ClipboardHistoryStore({
    required ProKvStore kvStore,
    required ClipboardCipher cipher,
    this.maxEntries = defaultMaxEntries,
    DateTime Function()? clock,
  }) : _kv = kvStore,
       _cipher = cipher,
       _clock = clock ?? DateTime.now;

  static const int defaultMaxEntries = 200;
  static const String kvKey = 'v2_pro_clipboard_history_v1';

  final ProKvStore _kv;
  final ClipboardCipher _cipher;
  final int maxEntries;
  final DateTime Function() _clock;

  /// Добавляет запись; чувствительные данные не сохраняются.
  /// Возвращает `true`, если запись добавлена/обновлена.
  Future<bool> add(
    ClipboardPayload payload, {
    String direction = 'local',
  }) async {
    if (payload.isEmpty) {
      return false;
    }
    if (payload.type != ClipboardContentType.image) {
      if (SecretFilter.inspect(payload.text).sensitive) {
        return false;
      }
    }
    final entries = await _loadEntries();
    final hash = payload.contentHash;
    entries.removeWhere((entry) => entry.contentHash == hash);
    entries.insert(
      0,
      ClipboardHistoryEntry(
        id: 'clip-${_clock().toUtc().microsecondsSinceEpoch.toRadixString(36)}-${randomHexId(3)}',
        createdAt: _clock().toUtc(),
        direction: direction,
        payload: payload,
      ),
    );
    final limit = maxEntries < 1 ? 1 : maxEntries;
    if (entries.length > limit) {
      entries.removeRange(limit, entries.length);
    }
    await _saveEntries(entries);
    return true;
  }

  Future<List<ClipboardHistoryEntry>> list({int? limit}) async {
    final entries = await _loadEntries();
    final effective = limit ?? maxEntries;
    if (effective < 0 || entries.length <= effective) {
      return entries;
    }
    return entries.sublist(0, effective);
  }

  Future<void> clear() async {
    await _kv.delete(kvKey);
  }

  Future<List<ClipboardHistoryEntry>> _loadEntries() async {
    final raw = await _kv.read(kvKey);
    if (raw == null || raw.trim().isEmpty) {
      return <ClipboardHistoryEntry>[];
    }
    List<dynamic> envelopes;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <ClipboardHistoryEntry>[];
      }
      envelopes = decoded;
    } catch (_) {
      return <ClipboardHistoryEntry>[];
    }
    final entries = <ClipboardHistoryEntry>[];
    for (final item in envelopes) {
      if (item is! String || item.isEmpty) {
        continue;
      }
      try {
        final clear = await _cipher.decryptText(item, aad: 'clipboard-history');
        final decoded = jsonDecode(clear);
        if (decoded is Map) {
          final entry = ClipboardHistoryEntry.tryFromJson(
            Map<String, dynamic>.from(decoded),
          );
          if (entry != null) {
            entries.add(entry);
          }
        }
      } catch (_) {
        // Повреждённая запись истории пропускается.
      }
    }
    return entries;
  }

  Future<void> _saveEntries(List<ClipboardHistoryEntry> entries) async {
    final envelopes = <String>[];
    for (final entry in entries) {
      final encrypted = await _cipher.encryptText(
        jsonEncode(entry.toJson()),
        aad: 'clipboard-history',
      );
      envelopes.add(encrypted);
    }
    await _kv.write(kvKey, jsonEncode(envelopes));
  }
}

// ---------------------------------------------------------------------------
// Сервис
// ---------------------------------------------------------------------------

class ContinuityClipboardConfig {
  const ContinuityClipboardConfig({
    this.maxTextChars = 64 * 1024,
    this.maxImageBytes = 5 * 1024 * 1024,
    this.sensitiveTtl = const Duration(seconds: 30),
    this.maxTimestampSkew = const Duration(seconds: 300),
    this.maxEnvelopeCiphertextChars = 8 * 1024 * 1024,
    this.replayCacheSize = 512,
    this.autoReceive = true,
  });

  final int maxTextChars;
  final int maxImageBytes;
  final Duration sensitiveTtl;
  final Duration maxTimestampSkew;
  final int maxEnvelopeCiphertextChars;
  final int replayCacheSize;
  final bool autoReceive;
}

class ClipboardSyncResult {
  const ClipboardSyncResult({
    required this.ok,
    required this.status,
    this.payload,
    this.envelope,
    this.error,
  });

  final bool ok;
  final String status;
  final ClipboardPayload? payload;
  final ClipboardEnvelope? envelope;
  final String? error;
}

class _PendingSensitiveWipe {
  const _PendingSensitiveWipe({required this.payload, required this.dueAt});

  final ClipboardPayload payload;
  final DateTime dueAt;
}

/// Continuity Clipboard.
class ContinuityClipboardService implements ProModule {
  ContinuityClipboardService({
    required String senderDeviceId,
    required Set<String> authorizedDeviceIds,
    required ClipboardCipher cipher,
    required ClipboardTransport transport,
    required ContinuityClipboardAdapter clipboard,
    required ClipboardHistoryStore history,
    this.config = const ContinuityClipboardConfig(),
    bool useSensitiveTimers = true,
    DateTime Function()? clock,
  }) : _senderDeviceId = senderDeviceId.trim(),
       _authorizedDeviceIds = authorizedDeviceIds
           .map((id) => id.trim())
           .where((id) => id.isNotEmpty)
           .toSet(),
       _cipher = cipher,
       _transport = transport,
       _clipboard = clipboard,
       _history = history,
       _useSensitiveTimers = useSensitiveTimers,
       _clock = clock ?? DateTime.now;

  final String _senderDeviceId;
  final Set<String> _authorizedDeviceIds;
  final ClipboardCipher _cipher;
  final ClipboardTransport _transport;
  final ContinuityClipboardAdapter _clipboard;
  final ClipboardHistoryStore _history;
  final ContinuityClipboardConfig config;
  final bool _useSensitiveTimers;
  final DateTime Function() _clock;

  final List<DateTime> _recentReplayIds = <DateTime>[];
  final Map<String, int> _lastSeqBySender = <String, int>{};
  final Map<String, DateTime> _seenEnvelopeIds = <String, DateTime>{};
  final List<String> _audit = <String>[];
  StreamSubscription<ClipboardChange>? _clipboardSubscription;
  StreamSubscription<ClipboardEnvelope>? _transportSubscription;
  Timer? _wipeTimer;
  _PendingSensitiveWipe? _pendingWipe;
  String? _lastHash;
  String? _lastAppliedHash;
  String? _lastError;
  int _sequence = 0;
  bool _active = false;
  bool _paused = false;
  bool _panicLocked = false;
  bool _listening = false;

  @override
  ProModuleId get moduleId => ProModuleId.continuityClipboard;

  @override
  bool get isRunning => _active;

  bool get isPaused => _paused;

  bool get isPanicLocked => _panicLocked;

  bool get hasPendingSensitiveWipe => _pendingWipe != null;

  DateTime? get pendingSensitiveWipeDueAt => _pendingWipe?.dueAt;

  String? get lastError => _lastError;

  List<String> get auditLog => List<String>.unmodifiable(_audit);

  int get sequenceCounter => _sequence;

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const ContinuityClipboardException(
        'Continuity Clipboard заблокирован Panic Lock',
      );
    }
    if (_active) {
      return;
    }
    if (!_listening) {
      await _clipboard.startListening();
      _listening = true;
      _clipboardSubscription = _clipboard.changes.listen((change) {
        unawaited(handleLocalCopy(change));
      });
    }
    _transportSubscription ??= _transport.incoming.listen((envelope) {
      unawaited(handleIncoming(envelope));
    });
    _active = true;
  }

  @override
  Future<void> stop() async {
    _active = false;
    await _clipboardSubscription?.cancel();
    _clipboardSubscription = null;
    await _transportSubscription?.cancel();
    _transportSubscription = null;
    if (_listening) {
      _listening = false;
      try {
        await _clipboard.stopListening();
      } catch (_) {
        // Адаптер мог быть уже остановлен.
      }
    }
    _wipeTimer?.cancel();
    _wipeTimer = null;
  }

  void setPaused(bool paused) {
    _paused = paused;
    _auditAdd(paused ? 'pause' : 'resume');
  }

  /// Обработка локального копирования (вызывается слушателем буфера).
  Future<ClipboardSyncResult> handleLocalCopy(ClipboardChange change) async {
    if (_panicLocked) {
      return const ClipboardSyncResult(ok: false, status: 'panic_locked');
    }
    if (_paused) {
      return const ClipboardSyncResult(ok: false, status: 'paused');
    }
    final payload = change.toPayload();
    if (payload == null || payload.isEmpty) {
      return const ClipboardSyncResult(ok: true, status: 'empty');
    }
    if (payload.type == ClipboardContentType.image) {
      if ((payload.imageBytes?.length ?? 0) > config.maxImageBytes) {
        return const ClipboardSyncResult(ok: false, status: 'too_large');
      }
    } else {
      if (payload.text.length > config.maxTextChars) {
        return const ClipboardSyncResult(ok: false, status: 'too_large');
      }
      final detection = SecretFilter.inspect(payload.text);
      if (detection.sensitive) {
        await _scheduleSensitiveWipe(payload);
        _auditAdd('sensitive_local:${detection.kind?.name ?? 'unknown'}');
        return ClipboardSyncResult(
          ok: true,
          status: 'sensitive_blocked',
          payload: payload,
          error: detection.reason,
        );
      }
    }
    final hash = payload.contentHash;
    if (hash == _lastHash) {
      return ClipboardSyncResult(
        ok: true,
        status: 'duplicate',
        payload: payload,
      );
    }
    _lastHash = hash;
    await _history.add(payload, direction: 'local');
    final now = _clock().toUtc();
    final seq = ++_sequence;
    final id = 'clip-${now.microsecondsSinceEpoch.toRadixString(36)}-$seq';
    final timestampMs = now.millisecondsSinceEpoch;
    final aad = '$id|$_senderDeviceId|$seq|$timestampMs';
    String ciphertext;
    try {
      ciphertext = await _cipher.encryptText(
        jsonEncode(payload.toJson()),
        aad: aad,
      );
    } catch (error) {
      _lastError = 'encrypt_error';
      return ClipboardSyncResult(
        ok: false,
        status: 'encrypt_error',
        payload: payload,
        error: '$error',
      );
    }
    final envelope = ClipboardEnvelope(
      id: id,
      senderDeviceId: _senderDeviceId,
      seq: seq,
      timestampMs: timestampMs,
      contentType: payload.type.name,
      ciphertext: ciphertext,
    );
    try {
      await _transport.send(envelope);
    } catch (error) {
      _lastError = 'send_error';
      return ClipboardSyncResult(
        ok: false,
        status: 'send_error',
        payload: payload,
        envelope: envelope,
        error: '$error',
      );
    }
    _auditAdd('sent:${payload.type.name}');
    return ClipboardSyncResult(
      ok: true,
      status: 'sent',
      payload: payload,
      envelope: envelope,
    );
  }

  /// Обработка входящего шифрованного конверта.
  Future<ClipboardSyncResult> handleIncoming(ClipboardEnvelope envelope) async {
    if (_panicLocked) {
      return const ClipboardSyncResult(ok: false, status: 'panic_locked');
    }
    if (_paused) {
      return const ClipboardSyncResult(ok: false, status: 'paused');
    }
    if (!_authorizedDeviceIds.contains(envelope.senderDeviceId)) {
      _auditAdd('reject:unauthorized');
      return const ClipboardSyncResult(
        ok: false,
        status: 'rejected:unauthorized',
      );
    }
    if (envelope.id.length > 128 ||
        envelope.ciphertext.length > config.maxEnvelopeCiphertextChars ||
        envelope.seq <= 0) {
      _auditAdd('reject:invalid');
      return const ClipboardSyncResult(ok: false, status: 'rejected:invalid');
    }
    final now = _clock().toUtc();
    final timestamp = DateTime.fromMillisecondsSinceEpoch(
      envelope.timestampMs,
      isUtc: true,
    );
    if (now.difference(timestamp).abs() > config.maxTimestampSkew) {
      _auditAdd('reject:expired');
      return const ClipboardSyncResult(ok: false, status: 'rejected:expired');
    }
    if (_seenEnvelopeIds.containsKey(envelope.id)) {
      _auditAdd('reject:replay');
      return const ClipboardSyncResult(ok: false, status: 'rejected:replay');
    }
    final lastSeq = _lastSeqBySender[envelope.senderDeviceId] ?? 0;
    if (envelope.seq <= lastSeq) {
      _auditAdd('reject:replay_seq');
      return const ClipboardSyncResult(
        ok: false,
        status: 'rejected:replay_seq',
      );
    }
    String clear;
    try {
      clear = await _cipher.decryptText(
        envelope.ciphertext,
        aad: envelope.aad(),
      );
    } catch (_) {
      _lastError = 'decrypt_error';
      _auditAdd('reject:decrypt');
      return const ClipboardSyncResult(ok: false, status: 'rejected:decrypt');
    }
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(clear);
      if (decoded is! Map) {
        return const ClipboardSyncResult(ok: false, status: 'rejected:payload');
      }
      json = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return const ClipboardSyncResult(ok: false, status: 'rejected:payload');
    }
    final payload = ClipboardPayload.tryFromJson(json);
    if (payload == null || payload.isEmpty) {
      return const ClipboardSyncResult(ok: false, status: 'rejected:payload');
    }
    if (payload.type == ClipboardContentType.image) {
      if ((payload.imageBytes?.length ?? 0) > config.maxImageBytes) {
        return const ClipboardSyncResult(ok: false, status: 'too_large');
      }
    } else {
      if (payload.text.length > config.maxTextChars) {
        return const ClipboardSyncResult(ok: false, status: 'too_large');
      }
      final detection = SecretFilter.inspect(payload.text);
      if (detection.sensitive) {
        _auditAdd('reject:sensitive');
        return const ClipboardSyncResult(
          ok: false,
          status: 'rejected:sensitive',
        );
      }
    }
    // Принимаем конверт только после всех проверок (anti-replay).
    _lastSeqBySender[envelope.senderDeviceId] = envelope.seq;
    _seenEnvelopeIds[envelope.id] = now;
    _pruneReplay(now);
    final hash = payload.contentHash;
    if (hash == _lastHash || hash == _lastAppliedHash) {
      return ClipboardSyncResult(
        ok: true,
        status: 'duplicate',
        payload: payload,
      );
    }
    if (config.autoReceive) {
      try {
        if (payload.type == ClipboardContentType.image) {
          await _clipboard.writeImage(payload.imageBytes!);
        } else {
          await _clipboard.writeText(payload.text);
        }
        _lastAppliedHash = hash;
        _lastHash = hash;
      } catch (error) {
        _lastError = 'write_error';
        return ClipboardSyncResult(
          ok: false,
          status: 'write_error',
          payload: payload,
          error: '$error',
        );
      }
    }
    await _history.add(payload, direction: 'incoming');
    _auditAdd('received:${payload.type.name}');
    return ClipboardSyncResult(
      ok: true,
      status: 'received',
      payload: payload,
      envelope: envelope,
    );
  }

  void _pruneReplay(DateTime now) {
    if (_seenEnvelopeIds.length <= config.replayCacheSize) {
      return;
    }
    final entries = _seenEnvelopeIds.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final removeCount = _seenEnvelopeIds.length - config.replayCacheSize;
    for (var i = 0; i < removeCount && i < entries.length; i++) {
      _seenEnvelopeIds.remove(entries[i].key);
    }
    _recentReplayIds.removeWhere(
      (at) => now.difference(at) > config.maxTimestampSkew,
    );
  }

  Future<void> _scheduleSensitiveWipe(ClipboardPayload payload) async {
    final dueAt = _clock().toUtc().add(config.sensitiveTtl);
    _pendingWipe = _PendingSensitiveWipe(payload: payload, dueAt: dueAt);
    _wipeTimer?.cancel();
    if (!_useSensitiveTimers) {
      return;
    }
    _wipeTimer = Timer(config.sensitiveTtl, () {
      unawaited(tick());
    });
  }

  /// Планировщик затирания чувствительного буфера (вызывается таймером/тестом).
  Future<bool> tick({DateTime? now}) async {
    final pending = _pendingWipe;
    if (pending == null) {
      return false;
    }
    final current = (now ?? _clock()).toUtc();
    if (current.isBefore(pending.dueAt)) {
      return false;
    }
    _pendingWipe = null;
    _wipeTimer?.cancel();
    _wipeTimer = null;
    var matches = false;
    try {
      if (pending.payload.type == ClipboardContentType.image) {
        final currentImage = await _clipboard.readImage();
        matches =
            currentImage != null &&
            _bytesEqual(
              currentImage,
              pending.payload.imageBytes ?? const <int>[],
            );
      } else {
        final currentText = await _clipboard.readText();
        matches = currentText == pending.payload.text;
      }
    } catch (_) {
      matches = false;
    }
    if (matches) {
      try {
        await _clipboard.clear();
      } catch (_) {
        // ОС могла запретить доступ к буферу из фона.
      }
    }
    _auditAdd('sensitive_wipe:${matches ? 'cleared' : 'changed'}');
    return matches;
  }

  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    _pendingWipe = null;
    _wipeTimer?.cancel();
    _wipeTimer = null;
    _seenEnvelopeIds.clear();
    _lastSeqBySender.clear();
    _lastHash = null;
    _lastAppliedHash = null;
    await _history.clear();
    try {
      await _clipboard.clear();
    } catch (_) {
      // Буфер мог быть недоступен.
    }
    try {
      await stop();
    } catch (_) {
      // Остановка уже выполнена.
    }
    _auditAdd('panic_lock');
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
    _auditAdd('unlock');
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'paused': _paused,
    'panicLocked': _panicLocked,
    'pendingSensitiveWipe': _pendingWipe != null,
    'sequence': _sequence,
    'auditEntries': _audit.length,
    'lastError': _lastError,
  };

  Future<void> dispose() async {
    await stop();
    await _transport.dispose();
  }

  void _auditAdd(String event) {
    _audit.insert(0, event);
    if (_audit.length > 100) {
      _audit.removeRange(100, _audit.length);
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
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
}
