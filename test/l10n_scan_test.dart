import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/l10n_scan.dart';

void main() {
  test(
    'scanL10n проверяет Text, шаблоны, поля и динамические context.tr',
    () async {
      final dir = await Directory.systemTemp.createTemp('l10n_scan_test_');
      try {
        final source = r'''
import 'package:lan_sync/l10n/l10n.dart';

Widget build(BuildContext context, String dynamicLabel, int count) {
  return Column(
    children: <Widget>[
      const Text('Готовые шаблоны'),
      Text('Проверено: $count'),
      Text('Непереведённая строка xyz'),
      Text(context.tr(dynamicLabel)),
      // Text('Комментарий не проверяется'),
    ],
  );
}

const entry = (
  title: 'Сервер',
  content: 'Сеть (SSID):\nПароль:\nТип шифрования: WPA2/WPA3\nГостевая сеть:',
  message: 'Непереведённое поле',
);
''';
        await File('${dir.path}/sample.dart').writeAsString(source);
        final result = scanL10n(rootDir: dir);
        expect(result.checkedStatic, 2);
        expect(result.checkedDynamic, 1);
        expect(result.checkedFields, 3);
        expect(result.dynamicCallSites, 1);
        expect(result.uniqueIssueCount, 6);
        expect(
          result.issues.map((issue) => issue.text).toSet(),
          containsAll(<String>[
            'Непереведённая строка xyz',
            'Непереведённое поле',
          ]),
        );
        expect(result.issues.every((issue) => issue.language != 'ru'), isTrue);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('реальный проект не содержит непереведённых строк интерфейса', () {
    final result = scanL10n(rootDir: Directory('lib/ui'));
    expect(result.issues, isEmpty, reason: result.issues.toString());
    expect(result.checkedStatic, greaterThan(900));
    expect(result.checkedDynamic, greaterThan(100));
    expect(result.checkedFields, greaterThan(300));
  });
}
