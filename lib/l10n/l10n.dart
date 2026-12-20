/// Локализация интерфейса LAN Sync (русский / английский).
///
/// Перевод выполняется по исходной русской строке: статические строки
/// переводятся через словарь [translationsRuToEn], динамические — через
/// точечные замены частых фраз. При отсутствии перевода возвращается исходный
/// русский текст (безопасный fallback).
library;

import 'translations_en.dart';

/// Доступные языки интерфейса.
class AppLanguage {
  AppLanguage._();

  static const String system = 'system';
  static const String russian = 'ru';
  static const String english = 'en';

  static const List<String> values = <String>[system, russian, english];

  static String label(String value) {
    switch (value) {
      case english:
        return 'English';
      case russian:
        return 'Русский';
      default:
        return 'Системный / System';
    }
  }
}

/// Возвращает перевод строки [source] для языка [languageCode].
String translateRu(String source, {required String languageCode}) {
  if (languageCode != 'en' || source.isEmpty) {
    return source;
  }
  final exact = translationsRuToEn[source];
  if (exact != null) {
    return exact;
  }
  var result = source;
  for (final entry in dynamicTranslationsRuToEn.entries) {
    if (result.contains(entry.key)) {
      result = result.replaceAll(entry.key, entry.value);
    }
  }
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
  return result;
}
