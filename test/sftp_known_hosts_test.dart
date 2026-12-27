import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/sftp_known_hosts.dart';

List<int> _sshString(List<int> bytes) {
  final view = ByteData(4)..setUint32(0, bytes.length, Endian.big);
  return <int>[...view.buffer.asUint8List(), ...bytes];
}

Uint8List _keyBlob(String keyType, List<int> material) {
  return Uint8List.fromList(<int>[
    ..._sshString(utf8.encode(keyType)),
    ..._sshString(material),
  ]);
}

String _fingerprint(List<int> blob) {
  final digest = crypto.sha256.convert(blob).bytes;
  return 'SHA256:${base64.encode(digest).replaceAll('=', '')}';
}

String _line(String hosts, String keyType, Uint8List blob, {String? comment}) {
  final base = '$hosts $keyType ${base64.encode(blob)}';
  return comment == null ? base : '$base $comment';
}

String _hashedHost(
  String hostname, {
  List<int> salt = const <int>[
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
  ],
}) {
  final digest = crypto.Hmac(
    crypto.sha1,
    salt,
  ).convert(utf8.encode(hostname)).bytes;
  return '|1|${base64.encode(salt)}|${base64.encode(digest)}';
}

void main() {
  group('known_hosts: разбор и поиск ключей', () {
    test('обычные записи, комментарии, CRLF/BOM и порт [host]:port', () {
      final blob22 = _keyBlob('ssh-ed25519', List<int>.generate(32, (i) => i));
      final blob2222 = _keyBlob(
        'ssh-rsa',
        List<int>.generate(32, (i) => 200 - i),
      );
      final content =
          '\uFEFF# comment\r\n'
          '${_line('nas.example.com', 'ssh-ed25519', blob22, comment: 'home')}\r\n'
          '${_line('[nas.example.com]:2222', 'ssh-rsa', blob2222)}\r\n'
          '\r\n'
          'broken-line\n';
      final keys22 = findKnownHostsKeys(content, host: 'NAS.example.com');
      expect(keys22, hasLength(1));
      expect(keys22.single.fingerprint, _fingerprint(blob22));
      expect(keys22.single.keyType, 'ssh-ed25519');
      expect(keys22.single.hashed, isFalse);

      final keys2222 = findKnownHostsKeys(
        content,
        host: 'nas.example.com',
        port: 2222,
      );
      expect(keys2222, hasLength(1));
      expect(keys2222.single.fingerprint, _fingerprint(blob2222));
      expect(keys2222.single.keyType, 'ssh-rsa');
      expect(
        findKnownHostsKeys(content, host: 'nas.example.com', port: 2200),
        isEmpty,
      );
      expect(findKnownHostsKeys(content, host: 'other.example.com'), isEmpty);
    });

    test(
      'хешированные записи |1|salt|hash (HMAC-SHA1) для host и [host]:port',
      () {
        final blob = _keyBlob('ssh-ed25519', List<int>.filled(32, 7));
        final content = <String>[
          _line(_hashedHost('nas.example.com'), 'ssh-ed25519', blob),
          _line(_hashedHost('[nas.example.com]:2222'), 'ssh-ed25519', blob),
        ].join('\n');
        final port22 = findKnownHostsKeys(content, host: 'nas.example.com');
        expect(port22, hasLength(1));
        expect(port22.single.fingerprint, _fingerprint(blob));
        expect(port22.single.hashed, isTrue);
        final port2222 = findKnownHostsKeys(
          content,
          host: 'nas.example.com',
          port: 2222,
        );
        expect(port2222, hasLength(1));
        expect(port2222.single.hashed, isTrue);
        expect(
          findKnownHostsKeys(content, host: 'nas.example.com', port: 2223),
          isEmpty,
        );
        expect(findKnownHostsKeys(content, host: 'other.example.com'), isEmpty);
        // Повреждённая хешированная запись не роняет разбор.
        expect(
          findKnownHostsKeys(
            '|1|bad|bad ssh-ed25519 ${base64.encode(blob)}',
            host: 'nas.example.com',
          ),
          isEmpty,
        );
      },
    );

    test('шаблоны *, ? и отрицание ! для домена', () {
      final blob = _keyBlob('ssh-ed25519', List<int>.filled(32, 3));
      final content = [
        _line('*.example.com,!bad.example.com', 'ssh-ed25519', blob),
        _line('host?.local', 'ssh-ed25519', blob),
      ].join('\n');
      expect(
        findKnownHostsKeys(content, host: 'nas.example.com').single.fingerprint,
        _fingerprint(blob),
      );
      expect(findKnownHostsKeys(content, host: 'bad.example.com'), isEmpty);
      expect(
        findKnownHostsKeys(content, host: 'host1.local').single.fingerprint,
        _fingerprint(blob),
      );
      expect(findKnownHostsKeys(content, host: 'host12.local'), isEmpty);
    });

    test('сортировка Ed25519→ECDSA→RSA, дедупликация и служебные строки', () {
      final ed = _keyBlob('ssh-ed25519', List<int>.filled(32, 1));
      final rsa = _keyBlob('ssh-rsa', List<int>.filled(32, 2));
      final ec = _keyBlob('ecdsa-sha2-nistp256', List<int>.filled(32, 3));
      final content = [
        _line('nas.example.com', 'ssh-rsa', rsa),
        _line('nas.example.com', 'ecdsa-sha2-nistp256', ec),
        _line('nas.example.com', 'ssh-ed25519', ed),
        _line('nas.example.com', 'ssh-ed25519', ed),
        '@cert-authority nas.example.com ssh-ed25519 ${base64.encode(ed)}',
        '@revoked nas.example.com ssh-ed25519 ${base64.encode(ec)}',
        'nas.example.com ssh-ed25519 not-base64***',
        'short line',
      ].join('\n');
      final keys = findKnownHostsKeys(content, host: 'nas.example.com');
      expect(keys.map((k) => k.keyType).toList(), <String>[
        'ssh-ed25519',
        'ecdsa-sha2-nistp256',
        'ssh-rsa',
      ]);
      expect(keys.map((k) => k.fingerprint).toSet(), hasLength(3));
      expect(findKnownHostsKeys(content, host: '  '), isEmpty);
      expect(findKnownHostsKeys('', host: 'nas.example.com'), isEmpty);
    });
  });
}
