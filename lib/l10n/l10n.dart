/// Локализация интерфейса LAN Sync (русский, английский, немецкий, испанский).
///
/// Перевод выполняется по исходной русской строке: статические строки
/// переводятся через словари, динамические — через точечные замены частых
/// фраз. Для немецкого и испанского при отсутствии перевода используется
/// английский словарь (а при отсутствии и там — исходная строка, безопасный
/// fallback).
library;

import 'translations_de.dart';
import 'translations_en.dart';
import 'translations_es.dart';

/// Фразы для динамических замен (английский), отсортированные от длинных к
/// коротким: так более точные шаблоны применяются раньше коротких подстрок.
final List<MapEntry<String, String>> _dynamicPatterns =
    dynamicTranslationsRuToEn.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));

final List<MapEntry<String, String>> _deDynamicPatterns =
    dynamicTranslationsRuToDe.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));

final List<MapEntry<String, String>> _esDynamicPatterns =
    dynamicTranslationsRuToEs.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));

/// Доступные языки интерфейса.
class AppLanguage {
  AppLanguage._();

  static const String system = 'system';
  static const String russian = 'ru';
  static const String english = 'en';
  static const String german = 'de';
  static const String spanish = 'es';

  static const List<String> values = <String>[
    system,
    russian,
    english,
    german,
    spanish,
  ];

  static String label(String value) {
    switch (value) {
      case english:
        return 'English';
      case german:
        return 'Deutsch';
      case spanish:
        return 'Español';
      case russian:
        return 'Русский';
      default:
        return 'Системный / System';
    }
  }
}

/// Возвращает перевод строки [source] для языка [languageCode].
String translateRu(String source, {required String languageCode}) {
  if (source.isEmpty) {
    return source;
  }
  switch (languageCode.toLowerCase()) {
    case 'en':
      return _translateEnglish(source);
    case 'de':
      return _translateWithDictionary(
        source,
        translationsRuToDe,
        _deDynamicPatterns,
        languageCode: 'de',
      );
    case 'es':
      return _translateWithDictionary(
        source,
        translationsRuToEs,
        _esDynamicPatterns,
        languageCode: 'es',
      );
    default:
      return source;
  }
}

String _translateWithDictionary(
  String source,
  Map<String, String> exact,
  List<MapEntry<String, String>> dynamic, {
  String languageCode = 'en',
}) {
  final hit = exact[source];
  if (hit != null) {
    return hit;
  }
  var result = source;
  for (final entry in dynamic) {
    if (result.contains(entry.key)) {
      result = result.replaceAll(entry.key, entry.value);
    }
  }
  if (result != source) {
    return _normalizeDynamicUnits(result, languageCode);
  }
  // Непереведённые строки берём из полного английского словаря.
  return _translateEnglish(source);
}

/// Нормализует русские единицы/множественные формы в динамических строках
/// de/es, если точный перевод не найден (аналог правил `_translateEnglish`).
String _normalizeDynamicUnits(String result, String languageCode) {
  result = result.replaceAllMapped(
    RegExp(r'(\d+)\s+в\s+(\d+)\s+групп\(ах\)'),
    (m) => languageCode == 'de'
        ? '${m[1]} in ${m[2]} Gruppen'
        : '${m[1]} en ${m[2]} grupos',
  );
  result = result
      .replaceAllMapped(
        RegExp(r'(\d+)\s*ч\s*(\d+)\s*мин'),
        (m) => languageCode == 'de'
            ? '${m[1]} Std. ${m[2]} Min.'
            : '${m[1]} h ${m[2]} min',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*мин\s*(\d+)\s*с'),
        (m) => '${m[1]} min ${m[2]} s',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*мин(?=[\s.,;:)!?]|$)'),
        (m) => languageCode == 'de' ? '${m[1]} Min.' : '${m[1]} min',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*дн\.\s*назад'),
        (m) => languageCode == 'de' ? 'vor ${m[1]} Tagen' : 'hace ${m[1]} días',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*дн\.'),
        (m) => languageCode == 'de' ? '${m[1]} Tage' : '${m[1]} días',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*дней'),
        (m) => languageCode == 'de' ? '${m[1]} Tage' : '${m[1]} días',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*минут'),
        (m) => languageCode == 'de' ? '${m[1]} Min.' : '${m[1]} min',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*секунд'),
        (m) => languageCode == 'de' ? '${m[1]} Sek.' : '${m[1]} s',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*с(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} s',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*раз(?=[\s.,;:)!?]|$)'),
        (m) => languageCode == 'de' ? '${m[1]} Mal' : '${m[1]} veces',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s+файлов(?=[\s.,;:)!?·]|$)'),
        (m) => languageCode == 'de' ? '${m[1]} Dateien' : '${m[1]} archivos',
      );
  const List<List<String>> units = <List<String>>[
    <String>['ТБ', 'TB'],
    <String>['ГБ', 'GB'],
    <String>['МБ/с', 'MB/s'],
    <String>['КБ/с', 'KB/s'],
    <String>['МБ', 'MB'],
    <String>['КБ', 'KB'],
  ];
  for (final unit in units) {
    result = result.replaceAllMapped(
      RegExp('(\\d+(?:[.,]\\d+)?)\\s*${unit[0]}'),
      (m) => '${m[1]} ${unit[1]}',
    );
  }
  result = result
      .replaceAllMapped(
        RegExp(r'(\d+(?:[.,]\d+)?)\s*Б(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} B',
      )
      .replaceAll('«', languageCode == 'de' ? '„' : '«')
      .replaceAll('»', languageCode == 'de' ? '“' : '»');
  return result;
}

String _translateEnglish(String source) {
  final exact = translationsRuToEn[source];
  if (exact != null) {
    return exact;
  }
  var result = source;
  for (final entry in _dynamicPatterns) {
    if (result.contains(entry.key)) {
      result = result.replaceAll(entry.key, entry.value);
    }
  }
  // Единицы измерения и форматы длительности в динамических строках.
  result = result
      .replaceAllMapped(
        RegExp(r'(\d+)\s+в\s+(\d+)\s+групп\(ах\)'),
        (m) => '${m[1]} in ${m[2]} groups',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*ч\s*(\d+)\s*мин'),
        (m) => '${m[1]} h ${m[2]} min',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*мин\s*(\d+)\s*с'),
        (m) => '${m[1]} min ${m[2]} s',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*мин(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} min',
      );
  const List<List<String>> units = <List<String>>[
    <String>['ТБ', 'TB'],
    <String>['ГБ', 'GB'],
    <String>['МБ/с', 'MB/s'],
    <String>['КБ/с', 'KB/s'],
    <String>['МБ', 'MB'],
    <String>['КБ', 'KB'],
  ];
  for (final unit in units) {
    result = result.replaceAllMapped(
      RegExp('(\\d+(?:[.,]\\d+)?)\\s*${unit[0]}'),
      (m) => '${m[1]} ${unit[1]}',
    );
  }
  result = result
      .replaceAllMapped(
        RegExp(r'(\d+(?:[.,]\d+)?)\s*Б(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} B',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*дн\.\s*назад'),
        (m) => '${m[1]} days ago',
      )
      .replaceAllMapped(RegExp(r'(\d+)\s*дн\.'), (m) => '${m[1]} days')
      .replaceAllMapped(RegExp(r'(\d+)\s*дней'), (m) => '${m[1]} days')
      .replaceAllMapped(RegExp(r'(\d+)\s*минут'), (m) => '${m[1]} min')
      .replaceAllMapped(RegExp(r'(\d+)\s*секунд'), (m) => '${m[1]} s')
      .replaceAllMapped(
        RegExp(r'(\d+)\s*с(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} s',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*раз(?=[\s.,;:)!?]|$)'),
        (m) => '${m[1]} times',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s+файлов(?=[\s.,;:)!?·]|$)'),
        (m) => '${m[1]} files',
      );
  // Простые подстановки для динамических строк интерфейса.
  result = result
      .replaceAll('Записей: ', 'Entries: ')
      .replaceAll('Файлы: ', 'Files: ')
      .replaceAll('Осталось: ', 'Remaining: ')
      .replaceAll('Скорость: ', 'Speed: ')
      .replaceAll('Объём: ', 'Size: ')
      .replaceAll('Обновлено: ', 'Updated: ')
      .replaceAll('Последняя: ', 'Last: ')
      .replaceAll('Текущий файл: ', 'Current file: ')
      .replaceAll('Старше ', 'Older than ')
      .replaceAll(' дн.', ' days')
      .replaceAll(' дней', ' days')
      .replaceAll(' конфликтов', ' conflicts')
      .replaceAll(' ошибок', ' errors')
      .replaceAll(' удалено', ' deleted')
      .replaceAll(' получено файлов', ' files received');
  // Книжные кавычки вокруг имён и названий в английском тексте — прямые.
  result = result.replaceAll('«', '"').replaceAll('»', '"');
  return result;
}
