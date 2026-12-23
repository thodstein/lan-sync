import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/deep_link.dart';
import 'package:lan_sync/core/utils/path_sanitizer.dart';
import 'package:lan_sync/network/pairing/pairing_service.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/quickshare/quick_share_service.dart';
import 'package:path/path.dart' as p;

/// Детерминированный генератор «злых» строк для фаззинга парсеров.
class _FuzzStrings {
  _FuzzStrings(int seed) : _random = Random(seed);

  final Random _random;

  static const List<String> _atoms = <String>[
    '..',
    '.',
    '/',
    '\\',
    '//',
    '\\\\',
    ':',
    'C:',
    'c:\\',
    '\\\\?\\',
    '\\\\server\\share',
    '%',
    '%2e',
    '%2e%2e',
    '%00',
    '\x00',
    '\x01',
    '\x1f',
    '\x7f',
    '\n',
    '\r',
    '\t',
    ' ',
    '   ',
    'CON',
    'NUL',
    'aux.txt',
    'com1',
    'lpt9',
    '<',
    '>',
    '"',
    '|',
    '?',
    '*',
    'lansync://',
    'lansync-share://',
    'http://',
    '{',
    '}',
    '[',
    ']',
    '"',
    "'",
    '🙂',
    'Ж',
    '文件',
    'a',
    'file.txt',
    '.hidden',
    '...',
    'trailing. ',
  ];

  String nextString({int maxParts = 24, int maxLength = 600}) {
    final buffer = StringBuffer();
    final parts = _random.nextInt(maxParts) + 1;
    for (var i = 0; i < parts && buffer.length < maxLength; i++) {
      if (_random.nextInt(6) == 0) {
        buffer.writeCharCode(_random.nextInt(0x10000));
      } else if (_random.nextInt(5) == 0) {
        buffer.write(_random.nextInt(1000000));
      } else {
        buffer.write(_atoms[_random.nextInt(_atoms.length)]);
      }
    }
    var result = buffer.toString();
    if (result.length > maxLength) {
      result = result.substring(0, maxLength);
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final invalidFileChars = RegExp(r'[<>:"/\\|?*\x00-\x1F\x7F]');

  group('Фаззинг PathSanitizer (1000 случайных входов)', () {
    test('sanitizeFileName всегда возвращает безопасное имя', () {
      final fuzz = _FuzzStrings(20261224);
      for (var i = 0; i < 1000; i++) {
        final input = fuzz.nextString();
        final name = PathSanitizer.sanitizeFileName(input);
        expect(name, isNotEmpty, reason: 'пустое имя для "$input"');
        expect(name, isNot('.'), reason: 'точка для "$input"');
        expect(name, isNot('..'), reason: 'две точки для "$input"');
        expect(
          invalidFileChars.hasMatch(name),
          isFalse,
          reason: 'недопустимые символы в "$name" (вход "$input")',
        );
        expect(
          name.endsWith(' ') || name.endsWith('.'),
          isFalse,
          reason: 'хвостовой пробел/точка в "$name"',
        );
        expect(name.length, lessThanOrEqualTo(240));
        final stem = name.contains('.') ? name.split('.').first : name;
        expect(
          const <String>{
            'CON',
            'PRN',
            'AUX',
            'NUL',
            'COM1',
            'LPT1',
          }.contains(stem.toUpperCase()),
          isFalse,
          reason: 'зарезервированное имя "$name"',
        );
      }
    });

    test('sanitizeRelativePath не выводит за пределы корня', () {
      final fuzz = _FuzzStrings(777);
      final root = p.join(Directory.systemTemp.path, 'lansync_fuzz_root');
      for (var i = 0; i < 1000; i++) {
        final input = fuzz.nextString(maxLength: 800);
        final sanitized = PathSanitizer.sanitizeRelativePath(input);
        final path = sanitized.sanitizedPath;
        expect(path, isNotEmpty);
        expect(
          path.length,
          lessThanOrEqualTo(PathSanitizer.defaultMaxRelativeLength),
          reason: 'слишком длинный путь "$path" (вход "$input")',
        );
        expect(
          PathSanitizer.isSafeRelativePath(path),
          isTrue,
          reason: 'небезопасный путь "$path" (вход "$input")',
        );
        final segments = path.split('/');
        for (final segment in segments) {
          expect(segment, isNotEmpty);
          expect(segment, isNot('.'));
          expect(segment, isNot('..'));
          expect(
            invalidFileChars.hasMatch(segment),
            isFalse,
            reason: 'сегмент "$segment" содержит недопустимые символы',
          );
        }
        final joined = PathSanitizer.joinAbsolute(root, segments);
        expect(
          p.isWithin(root, joined) || p.equals(root, joined),
          isTrue,
          reason: 'выход за корень: "$joined" из "$input"',
        );
      }
    });

    test('splitRelativeSegments и isSafeRelativePath устойчивы к мусору', () {
      final fuzz = _FuzzStrings(424242);
      for (var i = 0; i < 600; i++) {
        final input = fuzz.nextString();
        final segments = PathSanitizer.splitRelativeSegments(input);
        expect(segments, isNot(contains('')));
        expect(segments, isNot(contains('.')));
        expect(segments, isNot(contains('..')));
      }
      expect(PathSanitizer.isSafeRelativePath('../secret.txt'), isFalse);
      expect(PathSanitizer.isSafeRelativePath('a/../../secret'), isFalse);
      expect(PathSanitizer.isSafeRelativePath('/etc/passwd'), isFalse);
      expect(PathSanitizer.isSafeRelativePath(r'C:\Windows\win.ini'), isFalse);
      expect(PathSanitizer.isSafeRelativePath(r'\\server\share\x'), isFalse);
      expect(PathSanitizer.isSafeRelativePath(r'a\b\..\c'), isFalse);
      expect(
        PathSanitizer.isSafeRelativePath('documents/2026/file.txt'),
        isTrue,
      );
    });
  });

  group('Фаззинг внешних парсеров (URI/QR/JSON/deep link)', () {
    test('parseDeepLink и parseLaunchAction никогда не бросают', () {
      final fuzz = _FuzzStrings(31337);
      const seeds = <String>[
        'lansync://open/chat',
        'lansync://send?text=hello',
        'lansync://quick-share',
        'lansync-open',
        'lansync:%2f%2fopen',
        'lansync://[::1',
      ];
      for (var i = 0; i < 1200; i++) {
        final input = i < seeds.length
            ? seeds[i]
            : '${_prefixes[i % _prefixes.length]}${fuzz.nextString(maxParts: 10)}';
        final parsed = parseDeepLink(input);
        final legacy = parseLaunchAction(input);
        if (parsed.kind == DeepLinkKind.sendText) {
          expect(parsed.text, isNotNull);
          expect(parsed.text!.length, lessThanOrEqualTo(maxDeepLinkTextLength));
        }
        if (parsed.kind == DeepLinkKind.openTab) {
          expect(deepLinkTabs.contains(parsed.tab), isTrue);
        }
        if (legacy.kind == DeepLinkKind.openTab) {
          expect(deepLinkTabs.contains(legacy.tab), isTrue);
        }
      }
    });

    test(
      'PairingOffer.fromQrPayload отклоняет битые QR как PairingException',
      () {
        final base = <String, dynamic>{
          'v': 1,
          'type': 'lansync-pair',
          'token': 'token-abcdef',
          'code': '123456',
          'ip': '192.168.1.10',
          'port': 48720,
          'deviceId': 'device-12345678',
          'name': 'PC',
          'platform': 'windows',
          'publicKey': base64Encode(List<int>.filled(32, 1)),
          'x25519PublicKey': base64Encode(List<int>.filled(32, 2)),
          'expiresAt': 1798099200000,
        };
        final valid = jsonEncode(base);
        final parsed = PairingOffer.fromQrPayload(valid);
        expect(parsed.code, '123456');
        expect(parsed.port, 48720);

        final random = Random(9911);
        final keys = base.keys.toList(growable: false);
        for (var i = 0; i < 500; i++) {
          final mutated = Map<String, dynamic>.from(base);
          final key = keys[random.nextInt(keys.length)];
          final roll = random.nextInt(6);
          if (roll == 0) {
            mutated[key] = random.nextInt(1 << 32);
          } else if (roll == 1) {
            mutated[key] = null;
          } else if (roll == 2) {
            mutated[key] = List<int>.filled(4, 7);
          } else if (roll == 3) {
            mutated[key] = '${mutated[key]}-☠';
          } else if (roll == 4) {
            mutated.remove(key);
          }
          if (random.nextBool()) {
            mutated['type'] = 'other';
          }
          final payload = jsonEncode(mutated);
          try {
            final offer = PairingOffer.fromQrPayload(payload);
            // Если разбор удался — поля должны быть безопасными.
            expect(int.tryParse(offer.code), isNotNull);
          } on PairingException {
            // Ожидаемая ошибка валидации.
          }
        }
        for (final raw in <String>[
          '',
          'not json',
          '[]',
          'null',
          '{',
          '{"type":"lansync-pair"}',
          'x' * 100000,
        ]) {
          expect(
            () => PairingOffer.fromQrPayload(raw),
            throwsA(isA<PairingException>()),
          );
        }
      },
    );

    test('decodeJsonFrame/decodeChunkFrame не бросают на битых кадрах', () {
      final random = Random(8080);
      for (var i = 0; i < 800; i++) {
        final length = random.nextInt(96);
        final bytes = List<int>.generate(length, (_) => random.nextInt(256));
        if (bytes.isNotEmpty && i % 3 == 0) {
          bytes[0] = LanSyncProtocol.frameJson;
        } else if (bytes.isNotEmpty && i % 3 == 1) {
          bytes[0] = LanSyncProtocol.frameChunk;
        }
        expect(() => LanSyncProtocol.decodeJsonFrame(bytes), returnsNormally);
        expect(() => LanSyncProtocol.decodeChunkFrame(bytes), returnsNormally);
        final decoded = LanSyncProtocol.decodeChunkFrame(bytes);
        if (decoded != null) {
          expect(decoded.header, isA<Map<String, dynamic>>());
        }
      }
      // Валидный JSON-кадр и кадр чанка по-прежнему разбираются.
      final jsonFrame = LanSyncProtocol.encodeJsonFrame(<String, dynamic>{
        'type': 'ping',
        'value': 42,
      });
      expect(LanSyncProtocol.decodeJsonFrame(jsonFrame)?['value'], 42);
      final chunk = LanSyncProtocol.encodeChunkFrame(
        <String, dynamic>{'transferId': 't1', 'length': 3},
        <int>[7, 8, 9],
      );
      final parsedChunk = LanSyncProtocol.decodeChunkFrame(chunk);
      expect(parsedChunk, isNotNull);
      expect(parsedChunk!.header['transferId'], 't1');
      expect(parsedChunk.data, <int>[7, 8, 9]);
    });

    test('parseQrPayload/QuickShare отклоняет мусор как QuickShareException', () {
      final fuzz = _FuzzStrings(5150);
      const valid =
          'lansync-share://v1?host=192.168.1.5&port=48730&sid=abc123&pin=654321';
      final target = parseQrPayload(valid);
      expect(target.port, 48730);
      expect(target.pin, '654321');
      for (var i = 0; i < 800; i++) {
        final raw = i.isEven
            ? 'lansync-share://v1?${fuzz.nextString(maxParts: 12)}'
            : fuzz.nextString();
        try {
          final parsed = parseQrPayload(raw);
          expect(parsed.port, inInclusiveRange(1, 65535));
          expect(RegExp(r'^\d{4,8}$').hasMatch(parsed.pin), isTrue);
        } on QuickShareException {
          // Ожидаемо.
        }
        expect(
          () => parseQuickShareTargetFromInput(raw),
          anyOf(returnsNormally, throwsA(isA<QuickShareException>())),
        );
      }
      for (final raw in <String>[
        'lansync-share://v1?host=x&port=70000&sid=a&pin=1234',
        'lansync-share://v1?host=x&port=0&sid=a&pin=1234',
        'lansync-share://v1?host=x&port=1&sid=a&pin=abc',
        'lansync-share://v2?host=x&port=1&sid=a&pin=1234',
        'lansync-share://v1?host=%ZZ&port=1&sid=a&pin=1234',
      ]) {
        expect(
          () => parseQrPayload(raw),
          throwsA(isA<QuickShareException>()),
          reason: raw,
        );
      }
    });
  });
}

const List<String> _prefixes = <String>[
  'lansync://',
  'lansync:',
  'lansync-share://',
  'lansync-share://v1?',
  'lansync://open/',
  'lansync://open?tab=',
  'lansync://send?text=',
  'LANsync://',
];
