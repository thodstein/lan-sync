/// Абстракция системного буфера обмена (для тестируемости и автоочистки).
library;

import 'package:flutter/services.dart';

/// Порт буфера обмена.
abstract class ClipboardPort {
  Future<void> write(String text);
  Future<String?> read();
}

/// Системный буфер обмена Flutter.
class SystemClipboardPort implements ClipboardPort {
  const SystemClipboardPort();

  @override
  Future<void> write(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Future<String?> read() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }
}

/// Оперативный буфер для unit-тестов.
class InMemoryClipboardPort implements ClipboardPort {
  String? _value;

  @override
  Future<void> write(String text) async {
    _value = text;
  }

  @override
  Future<String?> read() async => _value;
}
