/// Генератор парольных фраз (passphrase) для Vault Pro.
///
/// Встроенный список содержит 256 английских слов ([wordListSize] = 256),
/// поэтому каждое слово даёт 8 бит энтропии. Слова внутри одной фразы не
/// повторяются (равномерный выбор без возвращения). Если включён
/// [PassphraseOptions.includeNumber], в конец фразы добавляется отдельный токен —
/// случайное число 0..99, отделённое тем же разделителем.
library;

import 'dart:math' as math;

/// Параметры генерации парольной фразы.
class PassphraseOptions {
  const PassphraseOptions({
    this.wordCount = 10,
    this.separator = '-',
    this.capitalize = false,
    this.includeNumber = false,
  });

  static const int minWordCount = 4;
  static const int maxWordCount = 16;
  static const List<String> allowedSeparators = <String>['-', ' ', '.', '_'];

  final int wordCount;
  final String separator;
  final bool capitalize;
  final bool includeNumber;

  /// Количество слов с учётом ограничения 4..16.
  int get normalizedWordCount => wordCount.clamp(minWordCount, maxWordCount);

  /// Разделитель; неизвестное значение заменяется на `-`.
  String get normalizedSeparator =>
      allowedSeparators.contains(separator) ? separator : '-';

  PassphraseOptions copyWith({
    int? wordCount,
    String? separator,
    bool? capitalize,
    bool? includeNumber,
  }) {
    return PassphraseOptions(
      wordCount: wordCount ?? this.wordCount,
      separator: separator ?? this.separator,
      capitalize: capitalize ?? this.capitalize,
      includeNumber: includeNumber ?? this.includeNumber,
    );
  }

  /// Терпимый разбор JSON: отсутствующие/битые поля заменяются значениями
  /// по умолчанию, число слов ограничивается диапазоном 4..16.
  factory PassphraseOptions.fromJson(Map<String, dynamic> json) {
    final rawCount = json['wordCount'];
    var count = 10;
    if (rawCount is num) {
      count = rawCount.toInt();
    } else if (rawCount is String) {
      count = int.tryParse(rawCount.trim()) ?? 10;
    }
    final rawSeparator = json['separator'];
    final separator =
        rawSeparator is String && allowedSeparators.contains(rawSeparator)
        ? rawSeparator
        : '-';
    return PassphraseOptions(
      wordCount: count.clamp(minWordCount, maxWordCount),
      separator: separator,
      capitalize: _asBool(json['capitalize']),
      includeNumber: _asBool(json['includeNumber']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'wordCount': normalizedWordCount,
    'separator': normalizedSeparator,
    'capitalize': capitalize,
    'includeNumber': includeNumber,
  };

  @override
  bool operator ==(Object other) {
    return other is PassphraseOptions &&
        other.normalizedWordCount == normalizedWordCount &&
        other.normalizedSeparator == normalizedSeparator &&
        other.capitalize == capitalize &&
        other.includeNumber == includeNumber;
  }

  @override
  int get hashCode => Object.hash(
    normalizedWordCount,
    normalizedSeparator,
    capitalize,
    includeNumber,
  );

  @override
  String toString() =>
      'PassphraseOptions(wordCount: $normalizedWordCount, '
      'separator: ${_separatorForDebug(normalizedSeparator)}, '
      'capitalize: $capitalize, includeNumber: $includeNumber)';
}

bool _asBool(dynamic value) =>
    value == true || value == 'true' || value == 1 || value == '1';

String _separatorForDebug(String value) => value == ' ' ? r'\s' : value;

/// Криптостойкий генератор парольных фраз (`Random.secure` по умолчанию).
class PassphraseGenerator {
  PassphraseGenerator({math.Random? random})
    : _random = random ?? math.Random.secure();

  /// Размер встроенного списка слов (256 → 8 бит на слово).
  static const int wordListSize = 256;

  /// Встроенный список из 256 уникальных английских слов ([a-z]).
  static const List<String> wordList = <String>[
    'apple',
    'anchor',
    'arrow',
    'autumn',
    'beach',
    'bear',
    'bench',
    'berry',
    'birch',
    'blade',
    'blaze',
    'bloom',
    'board',
    'boat',
    'bold',
    'bolt',
    'brook',
    'brush',
    'cabin',
    'cable',
    'camel',
    'candle',
    'candy',
    'cargo',
    'castle',
    'cedar',
    'chain',
    'chalk',
    'charm',
    'cherry',
    'chess',
    'chief',
    'cider',
    'circle',
    'cliff',
    'cloud',
    'clover',
    'coast',
    'cobra',
    'cocoa',
    'comet',
    'coral',
    'cotton',
    'crane',
    'crater',
    'crown',
    'crystal',
    'dance',
    'dawn',
    'deer',
    'delta',
    'desert',
    'diamond',
    'dolphin',
    'donor',
    'dragon',
    'dream',
    'drift',
    'eagle',
    'earth',
    'ember',
    'engine',
    'epoch',
    'essay',
    'falcon',
    'feather',
    'field',
    'flame',
    'flint',
    'flower',
    'flute',
    'forest',
    'fossil',
    'fox',
    'frost',
    'galaxy',
    'garden',
    'glacier',
    'globe',
    'glory',
    'grace',
    'grain',
    'grape',
    'grass',
    'gravel',
    'grove',
    'habit',
    'harbor',
    'harmony',
    'hawk',
    'hazel',
    'heart',
    'heron',
    'hill',
    'honey',
    'horizon',
    'horse',
    'hotel',
    'humble',
    'iceberg',
    'indigo',
    'iris',
    'island',
    'ivory',
    'jade',
    'jaguar',
    'jasmine',
    'jelly',
    'jewel',
    'joker',
    'journey',
    'joy',
    'jungle',
    'keystone',
    'kite',
    'koala',
    'lagoon',
    'lake',
    'lantern',
    'lark',
    'lava',
    'leaf',
    'lemon',
    'lily',
    'linen',
    'lion',
    'lizard',
    'lobby',
    'lotus',
    'lunar',
    'lynx',
    'magnet',
    'mango',
    'maple',
    'marble',
    'meadow',
    'melon',
    'meteor',
    'mint',
    'mirror',
    'mist',
    'monarch',
    'moon',
    'moss',
    'mountain',
    'mouse',
    'myth',
    'nectar',
    'needle',
    'noble',
    'north',
    'novel',
    'nutmeg',
    'oak',
    'oasis',
    'ocean',
    'olive',
    'onyx',
    'opal',
    'orbit',
    'orchid',
    'otter',
    'owl',
    'oyster',
    'panda',
    'panther',
    'paper',
    'parcel',
    'peach',
    'pearl',
    'pebble',
    'pelican',
    'pepper',
    'petal',
    'phoenix',
    'pilot',
    'pine',
    'pixel',
    'planet',
    'plum',
    'pocket',
    'polar',
    'pond',
    'poppy',
    'prism',
    'pulse',
    'pumpkin',
    'quartz',
    'quill',
    'rabbit',
    'radar',
    'raft',
    'rain',
    'raven',
    'reef',
    'ribbon',
    'ridge',
    'river',
    'robin',
    'rocket',
    'rose',
    'ruby',
    'sail',
    'salmon',
    'sand',
    'sapphire',
    'satin',
    'scale',
    'scarlet',
    'shadow',
    'shell',
    'shore',
    'silver',
    'sky',
    'slate',
    'sleep',
    'smoke',
    'snow',
    'solar',
    'song',
    'spark',
    'spice',
    'spring',
    'spruce',
    'square',
    'star',
    'steam',
    'stone',
    'storm',
    'story',
    'stream',
    'sugar',
    'summer',
    'summit',
    'sun',
    'swan',
    'sweet',
    'swift',
    'sword',
    'symbol',
    'tango',
    'temple',
    'thorn',
    'thunder',
    'tiger',
    'timber',
    'toast',
    'topaz',
    'torch',
    'trail',
    'train',
    'tree',
    'tribe',
    'tulip',
    'tundra',
    'turtle',
  ];

  /// Публичный доступ к списку слов (для проверок и UI-подсказок).
  static List<String> get words => wordList;

  final math.Random _random;

  /// Генерирует фразу по параметрам [options].
  ///
  /// Слова выбираются равномерно и без повторов. При [PassphraseOptions.capitalize]
  /// каждое слово пишется с заглавной буквы. При [PassphraseOptions.includeNumber]
  /// в конец добавляется отдельный токен — число 0..99.
  String generate(PassphraseOptions options) {
    final count = options.normalizedWordCount;
    final separator = options.normalizedSeparator;
    final pool = List<String>.of(wordList);
    final tokens = <String>[];
    for (var i = 0; i < count; i++) {
      final index = _random.nextInt(pool.length);
      var word = pool[index];
      pool[index] = pool.last;
      pool.removeLast();
      if (options.capitalize) {
        word = '${word[0].toUpperCase()}${word.substring(1)}';
      }
      tokens.add(word);
    }
    if (options.includeNumber) {
      tokens.add(_random.nextInt(100).toString());
    }
    return tokens.join(separator);
  }

  /// Оценка энтропии фразы в битах:
  /// `wordCount * log2(256) + (includeNumber ? log2(100) : 0)`.
  static double entropyBits(PassphraseOptions options) {
    final bitsPerWord = math.log(wordListSize) / math.ln2;
    final numberBits = options.includeNumber ? math.log(100) / math.ln2 : 0.0;
    return options.normalizedWordCount * bitsPerWord + numberBits;
  }
}
