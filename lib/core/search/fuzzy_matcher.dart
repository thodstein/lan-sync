/// Нечёткий поиск (fuzzy subsequence) для глобального поиска и командной
/// палитры LAN Sync.
///
/// Алгоритм:
///  * нормализует регистр, `ё → е` и распространённые диакритические знаки
///    латиницы (длина строки при этом сохраняется, чтобы индексы совпадений
///    указывали на исходные символы);
///  * проверяет точное совпадение, префикс, подстроку (с бонусом за начало
///    слова) и подпоследовательность символов;
///  * награждает совпадения в начале слова и подряд идущие символы,
///    штрафует разрывы, смещение от начала и длину строки.
library;

/// Результат нечёткого сопоставления запроса со строкой.
class FuzzyMatch {
  const FuzzyMatch({
    required this.score,
    required this.matchedIndices,
    this.isExact = false,
    this.isPrefix = false,
    this.isSubstring = false,
    this.isWordStart = false,
  });

  /// Оценка качества совпадения (чем больше, тем лучше; 0 — нет совпадения).
  final double score;

  /// Индексы совпавших символов в нормализованной целевой строке
  /// (в той же системе координат, что и исходная строка).
  final List<int> matchedIndices;

  /// Строка целиком совпала с запросом.
  final bool isExact;

  /// Запрос является префиксом строки.
  final bool isPrefix;

  /// Запрос встречается в строке подряд.
  final bool isSubstring;

  /// Совпадение начинается с начала слова.
  final bool isWordStart;
}

/// Публичный сопоставитель запросов со строками для умного поиска.
class FuzzyMatcher {
  const FuzzyMatcher({this.caseSensitive = false});

  /// Учитывать регистр при сравнении (по умолчанию — нет).
  final bool caseSensitive;

  /// Максимальная длина целевой строки, участвующей в нечётком сравнении:
  /// защищает от квадратичных затрат на огромных текстах.
  static const int maxTargetLength = 512;

  /// Максимальное количество стартовых позиций первого символа, которые
  /// перебираются для подпоследовательности.
  static const int _maxStarts = 32;

  static const String _wordSeparators = ' /\\_.-:,;()[]{}|+@#=&?!\'"';

  static final Set<int> _separatorCodes = _wordSeparators.codeUnits.toSet();

  /// Нормализует строку: нижний регистр (если [lowercase]), `ё → е`,
  /// латинские диакритики → базовые буквы. Длина результата совпадает с
  /// длиной исходной строки (для BMP-символов), поэтому индексы совпадений
  /// можно использовать для подсветки.
  static String normalize(String input, {bool lowercase = true}) {
    if (input.isEmpty) {
      return input;
    }
    final lowered = lowercase ? input.toLowerCase() : input;
    final units = lowered.codeUnits;
    final out = List<int>.of(units);
    for (var i = 0; i < out.length; i++) {
      final mapped = _normalizeCodeUnit(out[i]);
      if (mapped != 0) {
        out[i] = mapped;
      }
    }
    return String.fromCharCodes(out);
  }

  static int _normalizeCodeUnit(int c) {
    // Кириллица: ё/Ё → е.
    if (c == 0x0451 || c == 0x0401) {
      return 0x0435;
    }
    // Латинские буквы с диакритикой (1:1).
    if ((c >= 0x00C0 && c <= 0x00C5) || (c >= 0x00E0 && c <= 0x00E5)) {
      return 0x61; // a
    }
    if (c == 0x00C7 || c == 0x00E7) {
      return 0x63; // c
    }
    if ((c >= 0x00C8 && c <= 0x00CB) || (c >= 0x00E8 && c <= 0x00EB)) {
      return 0x65; // e
    }
    if ((c >= 0x00CC && c <= 0x00CF) || (c >= 0x00EC && c <= 0x00EF)) {
      return 0x69; // i
    }
    if (c == 0x00D1 || c == 0x00F1) {
      return 0x6E; // n
    }
    if ((c >= 0x00D2 && c <= 0x00D6) ||
        c == 0x00D8 ||
        (c >= 0x00F2 && c <= 0x00F6) ||
        c == 0x00F8) {
      return 0x6F; // o
    }
    if ((c >= 0x00D9 && c <= 0x00DC) || (c >= 0x00F9 && c <= 0x00FC)) {
      return 0x75; // u
    }
    if (c == 0x00DD || c == 0x00FD || c == 0x00FF) {
      return 0x79; // y
    }
    if (c == 0x00DF) {
      return 0x73; // ß → s (длина сохраняется)
    }
    if (c == 0x00C6 || c == 0x00E6) {
      return 0x61; // æ → a
    }
    if (c == 0x00D0 || c == 0x00F0) {
      return 0x64; // ð → d
    }
    if (c == 0x00DE || c == 0x00FE) {
      return 0x74; // þ → t
    }
    return 0;
  }

  /// Сопоставляет [query] с [target]. Возвращает `null`, если запрос пустой
  /// или символы запроса не идут в строке в нужном порядке.
  FuzzyMatch? match(String query, String target) {
    final rawQuery = query.trim();
    if (rawQuery.isEmpty || target.isEmpty) {
      return null;
    }
    final needle = _normalizeQuery(rawQuery, lowercase: !caseSensitive);
    if (needle.isEmpty) {
      return null;
    }
    final limit = target.length > maxTargetLength
        ? target.substring(0, maxTargetLength)
        : target;
    final haystack = normalize(limit, lowercase: !caseSensitive);
    if (needle.length > haystack.length) {
      return null;
    }

    if (haystack == needle) {
      return FuzzyMatch(
        score: 1000,
        matchedIndices: List<int>.generate(needle.length, (index) => index),
        isExact: true,
        isPrefix: true,
        isSubstring: true,
        isWordStart: true,
      );
    }

    if (haystack.startsWith(needle)) {
      return FuzzyMatch(
        score: 820 - haystack.length * 0.02,
        matchedIndices: List<int>.generate(needle.length, (index) => index),
        isPrefix: true,
        isSubstring: true,
        isWordStart: true,
      );
    }

    // Подстрока: ищем лучшую позицию (в начале слова почётнее).
    var bestSubstringStart = -1;
    var bestSubstringWordStart = false;
    var searchFrom = 0;
    while (searchFrom <= haystack.length - needle.length) {
      final index = haystack.indexOf(needle, searchFrom);
      if (index < 0) {
        break;
      }
      final wordStart =
          index == 0 || _isSeparator(haystack.codeUnitAt(index - 1));
      if (bestSubstringStart < 0 || (wordStart && !bestSubstringWordStart)) {
        bestSubstringStart = index;
        bestSubstringWordStart = wordStart;
      }
      if (wordStart) {
        break;
      }
      searchFrom = index + 1;
    }
    if (bestSubstringStart >= 0) {
      final indices = List<int>.generate(
        needle.length,
        (index) => bestSubstringStart + index,
      );
      final base = bestSubstringWordStart ? 600.0 : 450.0;
      final penalty = bestSubstringStart * 0.6 + haystack.length * 0.02;
      return FuzzyMatch(
        score: base - penalty,
        matchedIndices: indices,
        isSubstring: true,
        isWordStart: bestSubstringWordStart,
      );
    }

    // Подпоследовательность: быстро отсекаем заведомо несовпадающие строки.
    if (!_isSubsequence(needle, haystack)) {
      return null;
    }

    FuzzyMatch? best;
    var evaluatedStarts = 0;
    final first = needle.codeUnitAt(0);
    for (var start = 0; start < haystack.length; start++) {
      if (haystack.codeUnitAt(start) != first) {
        continue;
      }
      // После символа, который уже не может быть началом слова, всё равно
      // пробуем: подпоследовательность может начинаться где угодно.
      final candidate = _scoreFrom(needle, haystack, start);
      if (candidate != null && (best == null || candidate.score > best.score)) {
        best = candidate;
      }
      evaluatedStarts++;
      if (evaluatedStarts >= _maxStarts) {
        break;
      }
    }
    return best;
  }

  /// Возвращает оценку совпадения или `0`, если совпадения нет.
  double score(String query, String target) {
    return match(query, target)?.score ?? 0;
  }

  /// Есть ли совпадение (включая нечёткую подпоследовательность).
  bool matches(String query, String target) => match(query, target) != null;

  /// Подсвечиваемые индексы совпадения или пустой список.
  List<int> matchedIndices(String query, String target) {
    return match(query, target)?.matchedIndices ?? const <int>[];
  }

  String _normalizeQuery(String raw, {required bool lowercase}) {
    final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    return normalize(collapsed, lowercase: lowercase);
  }

  static bool _isSubsequence(String needle, String haystack) {
    var qi = 0;
    final qLen = needle.length;
    for (var i = 0; i < haystack.length && qi < qLen; i++) {
      if (haystack.codeUnitAt(i) == needle.codeUnitAt(qi)) {
        qi++;
      }
    }
    return qi == qLen;
  }

  static FuzzyMatch? _scoreFrom(String needle, String haystack, int start) {
    final qLen = needle.length;
    final indices = <int>[];
    var qi = 0;
    var prev = -2;
    var score = 0.0;
    for (var i = start; i < haystack.length && qi < qLen; i++) {
      if (haystack.codeUnitAt(i) != needle.codeUnitAt(qi)) {
        continue;
      }
      indices.add(i);
      score += 10;
      if (i == prev + 1) {
        score += 8; // подряд идущие символы
      }
      final atWordStart = i == 0 || _isSeparator(haystack.codeUnitAt(i - 1));
      if (atWordStart) {
        score += 14; // начало слова
      }
      prev = i;
      qi++;
    }
    if (qi < qLen) {
      return null;
    }
    final span = indices.last - indices.first + 1;
    final gaps = span - qLen;
    score -= (gaps * 1.2).clamp(0.0, 24.0);
    score -= (indices.first * 0.5).clamp(0.0, 12.0);
    score -= haystack.length * 0.02;
    // Не даём оценке уйти в ноль/минус: это всё же валидное совпадение.
    if (score < 1) {
      score = 1;
    }
    return FuzzyMatch(
      score: score,
      matchedIndices: indices,
      isWordStart:
          indices.first == 0 ||
          _isSeparator(haystack.codeUnitAt(indices.first - 1)),
    );
  }

  static bool _isSeparator(int codeUnit) {
    return codeUnit <= 0x20 || _separatorCodes.contains(codeUnit);
  }
}
