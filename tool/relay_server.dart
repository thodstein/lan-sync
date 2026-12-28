/// Автономный relay-сервер LAN Sync для удалённого доступа вне LAN.
///
/// Запуск: `dart run tool/relay_server.dart --port 8787`
/// (в продакшене ставьте за TLS-терминатором и используйте wss://).
///
/// Сервер не хранит и не расшифровывает данные: он лишь сводит два
/// WebSocket-соединения в комнату `sorted(self, peer)` и прозрачно передаёт
/// кадры между ними. Шифрование E2EE (X25519 + Ed25519 + AES-256-GCM)
/// выполняется на устройствах.
///
/// Служебные HTTP-эндпоинты (без раскрытия идентификаторов устройств):
///  * `GET /health` — JSON-сводка состояния для балансировщиков/мониторинга;
///  * `GET /readyz` — readiness-проба (200 ready / 503 draining);
///  * `GET /metrics` — метрики в формате Prometheus.
///
/// Relay 2.0 добавляет: конфигурацию через env/CLI ([RelayConfig]),
/// idle TTL ожидающих комнат, лимиты подключений/комнат на IP и общий лимит,
/// backpressure для медленных потребителей, graceful shutdown и ping-контроль.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// Конфигурация
// ---------------------------------------------------------------------------

/// Конфигурация relay-сервера (значения по умолчанию совместимы с v1).
class RelayConfig {
  const RelayConfig({
    this.host = defaultHost,
    this.port = defaultPort,
    this.maxFrameBytes = defaultMaxFrameBytes,
    this.maxRooms = defaultMaxRooms,
    this.maxEndpointIdLength = defaultMaxEndpointIdLength,
    this.roomIdleTtl = defaultRoomIdleTtl,
    this.sweepInterval = defaultSweepInterval,
    this.maxConnectionsPerIp = defaultMaxConnectionsPerIp,
    this.maxRoomsPerIp = defaultMaxRoomsPerIp,
    this.maxConnectionsTotal = defaultMaxConnectionsTotal,
    this.maxBufferedBytes = defaultMaxBufferedBytes,
    this.shutdownGracePeriod = defaultShutdownGracePeriod,
    this.trustProxyHeaders = false,
    this.pingInterval = defaultPingInterval,
    this.partialFrameTimeout = defaultPartialFrameTimeout,
    this.authPublicKey,
  });

  static const String defaultHost = '0.0.0.0';
  static const int defaultPort = 8787;
  static const int defaultMaxFrameBytes = 16 * 1024 * 1024;
  static const int defaultMaxRooms = 4096;
  static const int defaultMaxEndpointIdLength = 128;
  static const Duration defaultRoomIdleTtl = Duration(minutes: 5);
  static const Duration defaultSweepInterval = Duration(seconds: 30);
  static const int defaultMaxConnectionsPerIp = 64;
  static const int defaultMaxRoomsPerIp = 64;
  static const int defaultMaxConnectionsTotal = 10000;
  static const int defaultMaxBufferedBytes = 4 * 1024 * 1024;
  static const Duration defaultShutdownGracePeriod = Duration(seconds: 5);
  static const bool defaultTrustProxyHeaders = false;
  static const Duration defaultPingInterval = Duration(seconds: 30);
  static const Duration defaultPartialFrameTimeout = Duration(seconds: 30);

  static const int maxAllowedFrameBytes = 256 * 1024 * 1024;
  static const int maxAllowedBufferedBytes = 1024 * 1024 * 1024;
  static const int maxAllowedRooms = 1000000;
  static const int maxAllowedConnections = 1000000;
  static const int maxAllowedEndpointIdLength = 4096;
  static const Duration maxAllowedDuration = Duration(days: 365);

  final String host;
  final int port;
  final int maxFrameBytes;
  final int maxRooms;
  final int maxEndpointIdLength;
  final Duration roomIdleTtl;
  final Duration sweepInterval;
  final int maxConnectionsPerIp;
  final int maxRoomsPerIp;
  final int maxConnectionsTotal;
  final int maxBufferedBytes;
  final Duration shutdownGracePeriod;
  final bool trustProxyHeaders;
  final Duration pingInterval;

  /// Максимальное время на сборку одного частичного WebSocket-кадра.
  final Duration partialFrameTimeout;

  /// Опциональный публичный ключ Ed25519 (base64) для проверки токенов
  /// доступа к `/ws`. Можно указать несколько ключей через запятую.
  final String? authPublicKey;
}

/// Результат чистого разбора конфигурации (env + CLI).
class RelayConfigResult {
  const RelayConfigResult._({this.config, this.error, this.showHelp = false});

  final RelayConfig? config;
  final String? error;
  final bool showHelp;

  bool get hasError => error != null;
}

/// Текст `--help`.
const String relayUsage = '''
LAN Sync relay server

Usage: relay_server [options]

Options:
  --host <addr>                    Listen address (default: 0.0.0.0)
  --port <port>                    Listen port (default: 8787)
  --max-rooms <n>                  Max simultaneously waiting rooms (default: 4096)
  --max-frame-bytes <n>            Max WebSocket message payload in bytes (default: 16777216)
  --max-endpoint-id-length <n>     Max self/peer id length (default: 128)
  --room-idle-ttl <duration>       Waiting room idle timeout (default: 5m)
  --sweep-interval <duration>      Idle room sweep interval (default: 30s)
  --max-connections-per-ip <n>     Max concurrent connections per IP (default: 64)
  --max-per-ip <n>                 Alias for --max-connections-per-ip
  --max-rooms-per-ip <n>           Max waiting rooms per IP (default: 64)
  --max-connections-total <n>      Max concurrent connections total (default: 10000)
  --max-buffered-bytes <n>         Max queued outgoing bytes per peer before slow-consumer close (default: 4194304)
  --shutdown-grace <duration>      Graceful shutdown timeout (default: 5s)
  --ping-interval <duration>       WebSocket ping interval, 0 disables (default: 30s)
  --partial-frame-timeout <dur>    Max time to assemble one partial WS frame (default: 30s)
  --trust-proxy-headers[=bool]     Use X-Forwarded-For for client IP limit accounting (default: false)
  --auth-public-key <base64>       Require signed CloudAccessToken on /ws (Ed25519 pubkey, comma-separated allowed)
  --help                           Show this help and exit

Environment variables (CLI flags take precedence over env):
  RELAY_HOST, RELAY_PORT, RELAY_MAX_ROOMS, RELAY_MAX_FRAME_BYTES,
  RELAY_MAX_ENDPOINT_ID_LENGTH, RELAY_ROOM_IDLE_TTL, RELAY_SWEEP_INTERVAL,
  RELAY_MAX_CONNECTIONS_PER_IP, RELAY_MAX_ROOMS_PER_IP, RELAY_MAX_CONNECTIONS_TOTAL,
  RELAY_MAX_BUFFERED_BYTES, RELAY_SHUTDOWN_GRACE_PERIOD, RELAY_PING_INTERVAL,
  RELAY_PARTIAL_FRAME_TIMEOUT, RELAY_TRUST_PROXY_HEADERS,
  LAN_SYNC_RELAY_AUTH_PUBLIC_KEY

Durations accept plain seconds or suffixes ms/s/m/h (for example: 30s, 5m, 500ms).
The maximum duration is 365 days (8760h).
''';

class _ConfigException implements Exception {
  const _ConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

int _parseIntOption(String name, String raw, {int min = 1, int? max}) {
  final value = int.tryParse(raw.trim());
  if (value == null) {
    throw _ConfigException('$name: expected integer, got "$raw"');
  }
  if (value < min || (max != null && value > max)) {
    final range = max == null ? '>= $min' : '$min..$max';
    throw _ConfigException('$name: value $value out of range ($range)');
  }
  return value;
}

Duration _parseDurationOption(
  String name,
  String raw, {
  bool allowZero = false,
}) {
  final source = raw.trim().toLowerCase();
  final match = RegExp(r'^(\d+(?:\.\d+)?)(ms|s|m|h)?$').firstMatch(source);
  if (match == null) {
    throw _ConfigException('$name: invalid duration "$raw"');
  }
  try {
    final amount = double.tryParse(match.group(1)!);
    if (amount == null || amount.isNaN || amount.isInfinite) {
      throw _ConfigException('$name: duration out of range "$raw"');
    }
    final factor = switch (match.group(2) ?? 's') {
      'ms' => 1.0,
      's' => 1000.0,
      'm' => 60.0 * 1000.0,
      _ => 60.0 * 60.0 * 1000.0,
    };
    final milliseconds = amount * factor;
    if (!milliseconds.isFinite) {
      throw _ConfigException('$name: duration out of range "$raw"');
    }
    if (milliseconds > RelayConfig.maxAllowedDuration.inMilliseconds) {
      throw _ConfigException(
        '$name: duration too large "$raw" (max ${RelayConfig.maxAllowedDuration.inDays}d)',
      );
    }
    final rounded = milliseconds.round();
    if (rounded < 0 || (!allowZero && rounded == 0)) {
      throw _ConfigException(
        '$name: duration must be ${allowZero ? 'non-negative' : 'positive'}',
      );
    }
    return Duration(milliseconds: rounded);
  } on _ConfigException {
    rethrow;
  } on UnsupportedError {
    throw _ConfigException('$name: duration out of range "$raw"');
  } on FormatException {
    throw _ConfigException('$name: invalid duration "$raw"');
  }
}

bool _parseBoolOption(String name, String raw) {
  switch (raw.trim().toLowerCase()) {
    case '1':
    case 'true':
    case 'yes':
    case 'on':
      return true;
    case '0':
    case 'false':
    case 'no':
    case 'off':
      return false;
    default:
      throw _ConfigException('$name: expected boolean, got "$raw"');
  }
}

Uint8List? _tryDecodeAuthPublicKey(String raw) {
  final normalized = raw.trim().replaceAll('-', '+').replaceAll('_', '/');
  if (normalized.isEmpty) {
    return null;
  }
  try {
    final padded = normalized.padRight(
      normalized.length + ((4 - normalized.length % 4) % 4),
      '=',
    );
    final decoded = base64Decode(padded);
    if (decoded.length != 32) {
      return null;
    }
    return Uint8List.fromList(decoded);
  } catch (_) {
    return null;
  }
}

List<Uint8List> _parseAuthPublicKeys(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <Uint8List>[];
  }
  final keys = <Uint8List>[];
  for (final part in raw.split(',')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('authPublicKey: пустой публичный ключ в списке');
    }
    final decoded = _tryDecodeAuthPublicKey(trimmed);
    if (decoded == null) {
      throw ArgumentError(
        'authPublicKey: ожидается base64 Ed25519-ключ (32 байта)',
      );
    }
    keys.add(decoded);
  }
  if (keys.isEmpty) {
    throw ArgumentError('authPublicKey: не задано ни одного ключа');
  }
  return keys;
}

String _validateAuthPublicKeyOption(String name, String raw) {
  final parts = raw
      .split(',')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (parts.isEmpty) {
    throw _ConfigException('$name: key must not be empty');
  }
  for (final part in parts) {
    if (_tryDecodeAuthPublicKey(part) == null) {
      throw _ConfigException(
        '$name: expected base64 Ed25519 public key (32 bytes)',
      );
    }
  }
  return parts.join(',');
}

Uint8List? _tryDecodeRelayBase64Url(String input) {
  try {
    final normalized = input.replaceAll('-', '+').replaceAll('_', '/');
    final padded = normalized.padRight(
      normalized.length + ((4 - normalized.length % 4) % 4),
      '=',
    );
    return Uint8List.fromList(base64Decode(padded));
  } catch (_) {
    return null;
  }
}

bool _relayBytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

// ---------------------------------------------------------------------------
// SHA-512 и проверка Ed25519-подписей (чистый Dart, без внешних пакетов)
// ---------------------------------------------------------------------------

const List<int> _sha512K = <int>[
  0x428a2f98d728ae22,
  0x7137449123ef65cd,
  0xb5c0fbcfec4d3b2f,
  0xe9b5dba58189dbbc,
  0x3956c25bf348b538,
  0x59f111f1b605d019,
  0x923f82a4af194f9b,
  0xab1c5ed5da6d8118,
  0xd807aa98a3030242,
  0x12835b0145706fbe,
  0x243185be4ee4b28c,
  0x550c7dc3d5ffb4e2,
  0x72be5d74f27b896f,
  0x80deb1fe3b1696b1,
  0x9bdc06a725c71235,
  0xc19bf174cf692694,
  0xe49b69c19ef14ad2,
  0xefbe4786384f25e3,
  0x0fc19dc68b8cd5b5,
  0x240ca1cc77ac9c65,
  0x2de92c6f592b0275,
  0x4a7484aa6ea6e483,
  0x5cb0a9dcbd41fbd4,
  0x76f988da831153b5,
  0x983e5152ee66dfab,
  0xa831c66d2db43210,
  0xb00327c898fb213f,
  0xbf597fc7beef0ee4,
  0xc6e00bf33da88fc2,
  0xd5a79147930aa725,
  0x06ca6351e003826f,
  0x142929670a0e6e70,
  0x27b70a8546d22ffc,
  0x2e1b21385c26c926,
  0x4d2c6dfc5ac42aed,
  0x53380d139d95b3df,
  0x650a73548baf63de,
  0x766a0abb3c77b2a8,
  0x81c2c92e47edaee6,
  0x92722c851482353b,
  0xa2bfe8a14cf10364,
  0xa81a664bbc423001,
  0xc24b8b70d0f89791,
  0xc76c51a30654be30,
  0xd192e819d6ef5218,
  0xd69906245565a910,
  0xf40e35855771202a,
  0x106aa07032bbd1b8,
  0x19a4c116b8d2d0c8,
  0x1e376c085141ab53,
  0x2748774cdf8eeb99,
  0x34b0bcb5e19b48a8,
  0x391c0cb3c5c95a63,
  0x4ed8aa4ae3418acb,
  0x5b9cca4f7763e373,
  0x682e6ff3d6b2b8a3,
  0x748f82ee5defb2fc,
  0x78a5636f43172f60,
  0x84c87814a1f0ab72,
  0x8cc702081a6439ec,
  0x90befffa23631e28,
  0xa4506cebde82bde9,
  0xbef9a3f7b2c67915,
  0xc67178f2e372532b,
  0xca273eceea26619c,
  0xd186b8c721c0c207,
  0xeada7dd6cde0eb1e,
  0xf57d4f7fee6ed178,
  0x06f067aa72176fba,
  0x0a637dc5a2c898a6,
  0x113f9804bef90dae,
  0x1b710b35131c471b,
  0x28db77f523047d84,
  0x32caab7b40c72493,
  0x3c9ebe0a15c9bebc,
  0x431d67c49c100d4c,
  0x4cc5d4becb3e42b6,
  0x597f299cfc657e2a,
  0x5fcb6fab3ad6faec,
  0x6c44198c4a475817,
];

int _rotr64(int x, int n) => (x >>> n) | (x << (64 - n));

List<int> _sha512(List<int> data) {
  var h0 = 0x6a09e667f3bcc908;
  var h1 = 0xbb67ae8584caa73b;
  var h2 = 0x3c6ef372fe94f82b;
  var h3 = 0xa54ff53a5f1d36f1;
  var h4 = 0x510e527fade682d1;
  var h5 = 0x9b05688c2b3e6c1f;
  var h6 = 0x1f83d9abfb41bd6b;
  var h7 = 0x5be0cd19137e2179;
  final bitLength = data.length * 8;
  final paddedLength = ((data.length + 17 + 127) ~/ 128) * 128;
  final message = Uint8List(paddedLength);
  message.setRange(0, data.length, data);
  message[data.length] = 0x80;
  var len = bitLength;
  for (var i = 0; i < 8; i++) {
    message[paddedLength - 1 - i] = len & 0xff;
    len ~/= 256;
  }
  final words = List<int>.filled(80, 0);
  for (var chunk = 0; chunk < paddedLength; chunk += 128) {
    for (var i = 0; i < 16; i++) {
      final o = chunk + i * 8;
      words[i] =
          (message[o] << 56) |
          (message[o + 1] << 48) |
          (message[o + 2] << 40) |
          (message[o + 3] << 32) |
          (message[o + 4] << 24) |
          (message[o + 5] << 16) |
          (message[o + 6] << 8) |
          message[o + 7];
    }
    for (var i = 16; i < 80; i++) {
      final x = words[i - 15];
      final y = words[i - 2];
      final s0 = _rotr64(x, 1) ^ _rotr64(x, 8) ^ (x >>> 7);
      final s1 = _rotr64(y, 19) ^ _rotr64(y, 61) ^ (y >>> 6);
      words[i] = words[i - 16] + s0 + words[i - 7] + s1;
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;
    for (var i = 0; i < 80; i++) {
      final s1 = _rotr64(e, 14) ^ _rotr64(e, 18) ^ _rotr64(e, 41);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = h + s1 + ch + _sha512K[i] + words[i];
      final s0 = _rotr64(a, 28) ^ _rotr64(a, 34) ^ _rotr64(a, 39);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = s0 + maj;
      h = g;
      g = f;
      f = e;
      e = d + temp1;
      d = c;
      c = b;
      b = a;
      a = temp1 + temp2;
    }
    h0 += a;
    h1 += b;
    h2 += c;
    h3 += d;
    h4 += e;
    h5 += f;
    h6 += g;
    h7 += h;
  }
  final digest = Uint8List(64);
  final hs = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
  for (var i = 0; i < 8; i++) {
    var v = hs[i];
    for (var j = 7; j >= 0; j--) {
      digest[i * 8 + j] = v & 0xff;
      v = v >>> 8;
    }
  }
  return digest;
}

final BigInt _edP = (BigInt.one << 255) - BigInt.from(19);
final BigInt _edL =
    (BigInt.one << 252) +
    BigInt.parse('27742317777372353535851937790883648493');
final BigInt _edD =
    (BigInt.from(-121665) * BigInt.from(121666).modInverse(_edP)) % _edP;
final BigInt _edSqrtM1 = BigInt.two.modPow((_edP - BigInt.one) >> 2, _edP);

class _EdPoint {
  const _EdPoint(this.x, this.y, this.z, this.t);

  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
}

_EdPoint _edAdd(_EdPoint p1, _EdPoint p2) {
  final mod = _edP;
  final a = ((p1.y - p1.x) * (p2.y - p2.x)) % mod;
  final b = ((p1.y + p1.x) * (p2.y + p2.x)) % mod;
  final c = (p1.t * BigInt.two * _edD * p2.t) % mod;
  final d = (p1.z * BigInt.two * p2.z) % mod;
  final e = (b - a) % mod;
  final f = (d - c) % mod;
  final g = (d + c) % mod;
  final h = (b + a) % mod;
  return _EdPoint((e * f) % mod, (g * h) % mod, (f * g) % mod, (e * h) % mod);
}

_EdPoint _edDouble(_EdPoint p) {
  final mod = _edP;
  final a = (p.x * p.x) % mod;
  final b = (p.y * p.y) % mod;
  final c = (BigInt.two * p.z * p.z) % mod;
  final h = (a + b) % mod;
  final xy = (p.x + p.y) % mod;
  final e = (h - xy * xy) % mod;
  final g = (a - b) % mod;
  final f = (c + g) % mod;
  return _EdPoint((e * f) % mod, (g * h) % mod, (f * g) % mod, (e * h) % mod);
}

_EdPoint _edMul(_EdPoint point, BigInt scalar) {
  var result = _EdPoint(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);
  var addend = point;
  var k = scalar;
  while (k > BigInt.zero) {
    if (k.isOdd) {
      result = _edAdd(result, addend);
    }
    addend = _edDouble(addend);
    k = k >> 1;
  }
  return result;
}

bool _edEqual(_EdPoint p1, _EdPoint p2) {
  final mod = _edP;
  return (p1.x * p2.z - p2.x * p1.z) % mod == BigInt.zero &&
      (p1.y * p2.z - p2.y * p1.z) % mod == BigInt.zero;
}

_EdPoint? _decodeEdPoint(List<int> bytes) {
  if (bytes.length != 32) {
    return null;
  }
  final mod = _edP;
  var y = BigInt.zero;
  for (var i = 31; i >= 0; i--) {
    y = (y << 8) | BigInt.from(bytes[i]);
  }
  final sign = (y >> 255).toInt() & 1;
  y = y & ((BigInt.one << 255) - BigInt.one);
  if (y >= mod) {
    return null;
  }
  final y2 = (y * y) % mod;
  final u = (y2 - BigInt.one) % mod;
  final v = (_edD * y2 + BigInt.one) % mod;
  var x =
      (u *
          v.modPow(BigInt.from(3), mod) *
          (u * v.modPow(BigInt.from(7), mod)).modPow(
            (mod - BigInt.from(5)) >> 3,
            mod,
          )) %
      mod;
  final vx2 = (v * x * x) % mod;
  if (vx2 != u) {
    if (vx2 != (mod - u) % mod) {
      return null;
    }
    x = (x * _edSqrtM1) % mod;
    if ((v * x * x) % mod != u) {
      return null;
    }
  }
  if (x == BigInt.zero && sign == 1) {
    return null;
  }
  if (x.isOdd != (sign == 1)) {
    x = (mod - x) % mod;
  }
  return _EdPoint(x, y, BigInt.one, (x * y) % mod);
}

_EdPoint? _basePointCache;

_EdPoint _basePoint() {
  final cached = _basePointCache;
  if (cached != null) {
    return cached;
  }
  const bytes = <int>[
    0x58,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
    0x66,
  ];
  final point = _decodeEdPoint(bytes);
  if (point == null) {
    throw StateError('Некорректная базовая точка Ed25519');
  }
  _basePointCache = point;
  return point;
}

/// Проверяет Ed25519-подпись (RFC 8032) без внешних зависимостей.
bool verifyEd25519Signature({
  required List<int> message,
  required List<int> signature,
  required List<int> publicKey,
}) {
  if (signature.length != 64 || publicKey.length != 32) {
    return false;
  }
  final aPoint = _decodeEdPoint(publicKey);
  final rPoint = _decodeEdPoint(signature.sublist(0, 32));
  if (aPoint == null || rPoint == null) {
    return false;
  }
  var s = BigInt.zero;
  for (var i = 63; i >= 32; i--) {
    s = (s << 8) | BigInt.from(signature[i]);
  }
  if (s >= _edL) {
    return false;
  }
  final hash = _sha512(<int>[
    ...signature.sublist(0, 32),
    ...publicKey,
    ...message,
  ]);
  var k = BigInt.zero;
  for (var i = 63; i >= 0; i--) {
    k = (k << 8) | BigInt.from(hash[i]);
  }
  k = k % _edL;
  final left = _edMul(_basePoint(), s);
  final right = _edAdd(rPoint, _edMul(aPoint, k));
  return _edEqual(left, right);
}

/// Чистая функция разбора env + CLI. CLI переопределяет env, env — дефолты.
///
/// Ошибки не завершают процесс: возвращается [RelayConfigResult.error];
/// [main] печатает её в stderr и завершается с кодом 2.
RelayConfigResult parseRelayConfig({
  Map<String, String> environment = const <String, String>{},
  List<String> args = const <String>[],
}) {
  if (args.any((arg) => arg == '--help' || arg == '-h')) {
    return const RelayConfigResult._(showHelp: true);
  }

  var host = RelayConfig.defaultHost;
  var port = RelayConfig.defaultPort;
  var maxFrameBytes = RelayConfig.defaultMaxFrameBytes;
  var maxRooms = RelayConfig.defaultMaxRooms;
  var maxEndpointIdLength = RelayConfig.defaultMaxEndpointIdLength;
  var roomIdleTtl = RelayConfig.defaultRoomIdleTtl;
  var sweepInterval = RelayConfig.defaultSweepInterval;
  var maxConnectionsPerIp = RelayConfig.defaultMaxConnectionsPerIp;
  var maxRoomsPerIp = RelayConfig.defaultMaxRoomsPerIp;
  var maxConnectionsTotal = RelayConfig.defaultMaxConnectionsTotal;
  var maxBufferedBytes = RelayConfig.defaultMaxBufferedBytes;
  var shutdownGracePeriod = RelayConfig.defaultShutdownGracePeriod;
  var trustProxyHeaders = RelayConfig.defaultTrustProxyHeaders;
  var pingInterval = RelayConfig.defaultPingInterval;
  var partialFrameTimeout = RelayConfig.defaultPartialFrameTimeout;
  String? authPublicKey;

  try {
    String? envValue(String key) {
      final value = environment[key];
      if (value == null) {
        return null;
      }
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        throw _ConfigException('$key must not be empty');
      }
      return trimmed;
    }

    final envHost = envValue('RELAY_HOST');
    if (envHost != null) {
      host = envHost;
    }
    final envPort = envValue('RELAY_PORT');
    if (envPort != null) {
      port = _parseIntOption('RELAY_PORT', envPort, min: 0, max: 65535);
    }
    final envMaxFrameBytes = envValue('RELAY_MAX_FRAME_BYTES');
    if (envMaxFrameBytes != null) {
      maxFrameBytes = _parseIntOption(
        'RELAY_MAX_FRAME_BYTES',
        envMaxFrameBytes,
        max: RelayConfig.maxAllowedFrameBytes,
      );
    }
    final envMaxRooms = envValue('RELAY_MAX_ROOMS');
    if (envMaxRooms != null) {
      maxRooms = _parseIntOption(
        'RELAY_MAX_ROOMS',
        envMaxRooms,
        max: RelayConfig.maxAllowedRooms,
      );
    }
    final envMaxEndpointIdLength = envValue('RELAY_MAX_ENDPOINT_ID_LENGTH');
    if (envMaxEndpointIdLength != null) {
      maxEndpointIdLength = _parseIntOption(
        'RELAY_MAX_ENDPOINT_ID_LENGTH',
        envMaxEndpointIdLength,
        max: RelayConfig.maxAllowedEndpointIdLength,
      );
    }
    final envRoomIdleTtl = envValue('RELAY_ROOM_IDLE_TTL');
    if (envRoomIdleTtl != null) {
      roomIdleTtl = _parseDurationOption('RELAY_ROOM_IDLE_TTL', envRoomIdleTtl);
    }
    final envSweepInterval = envValue('RELAY_SWEEP_INTERVAL');
    if (envSweepInterval != null) {
      sweepInterval = _parseDurationOption(
        'RELAY_SWEEP_INTERVAL',
        envSweepInterval,
      );
    }
    final envMaxConnectionsPerIp = envValue('RELAY_MAX_CONNECTIONS_PER_IP');
    if (envMaxConnectionsPerIp != null) {
      maxConnectionsPerIp = _parseIntOption(
        'RELAY_MAX_CONNECTIONS_PER_IP',
        envMaxConnectionsPerIp,
        max: RelayConfig.maxAllowedConnections,
      );
    }
    final envMaxRoomsPerIp = envValue('RELAY_MAX_ROOMS_PER_IP');
    if (envMaxRoomsPerIp != null) {
      maxRoomsPerIp = _parseIntOption(
        'RELAY_MAX_ROOMS_PER_IP',
        envMaxRoomsPerIp,
        max: RelayConfig.maxAllowedConnections,
      );
    }
    final envMaxConnectionsTotal = envValue('RELAY_MAX_CONNECTIONS_TOTAL');
    if (envMaxConnectionsTotal != null) {
      maxConnectionsTotal = _parseIntOption(
        'RELAY_MAX_CONNECTIONS_TOTAL',
        envMaxConnectionsTotal,
        max: RelayConfig.maxAllowedConnections,
      );
    }
    final envMaxBufferedBytes = envValue('RELAY_MAX_BUFFERED_BYTES');
    if (envMaxBufferedBytes != null) {
      maxBufferedBytes = _parseIntOption(
        'RELAY_MAX_BUFFERED_BYTES',
        envMaxBufferedBytes,
        max: RelayConfig.maxAllowedBufferedBytes,
      );
    }
    final envShutdownGrace =
        envValue('RELAY_SHUTDOWN_GRACE_PERIOD') ??
        envValue('RELAY_SHUTDOWN_GRACE');
    if (envShutdownGrace != null) {
      shutdownGracePeriod = _parseDurationOption(
        'RELAY_SHUTDOWN_GRACE_PERIOD',
        envShutdownGrace,
        allowZero: true,
      );
    }
    final envPingInterval = envValue('RELAY_PING_INTERVAL');
    if (envPingInterval != null) {
      pingInterval = _parseDurationOption(
        'RELAY_PING_INTERVAL',
        envPingInterval,
        allowZero: true,
      );
    }
    final envPartialFrameTimeout = envValue('RELAY_PARTIAL_FRAME_TIMEOUT');
    if (envPartialFrameTimeout != null) {
      partialFrameTimeout = _parseDurationOption(
        'RELAY_PARTIAL_FRAME_TIMEOUT',
        envPartialFrameTimeout,
      );
    }
    final envTrustProxy = envValue('RELAY_TRUST_PROXY_HEADERS');
    if (envTrustProxy != null) {
      trustProxyHeaders = _parseBoolOption(
        'RELAY_TRUST_PROXY_HEADERS',
        envTrustProxy,
      );
    }
    final envAuthPublicKey =
        envValue('LAN_SYNC_RELAY_AUTH_PUBLIC_KEY') ??
        envValue('RELAY_AUTH_PUBLIC_KEY');
    if (envAuthPublicKey != null) {
      authPublicKey = _validateAuthPublicKeyOption(
        'LAN_SYNC_RELAY_AUTH_PUBLIC_KEY',
        envAuthPublicKey,
      );
    }

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (!arg.startsWith('--')) {
        throw _ConfigException('Unexpected argument: $arg');
      }
      String name = arg;
      String? inlineValue;
      final eq = arg.indexOf('=');
      if (eq >= 0) {
        name = arg.substring(0, eq);
        inlineValue = arg.substring(eq + 1);
      }

      String takeValue() {
        if (inlineValue != null) {
          return inlineValue;
        }
        if (i + 1 >= args.length) {
          throw _ConfigException('Option $name requires a value');
        }
        return args[++i];
      }

      switch (name) {
        case '--host':
          final value = takeValue().trim();
          if (value.isEmpty) {
            throw const _ConfigException('--host must not be empty');
          }
          host = value;
        case '--port':
          port = _parseIntOption('--port', takeValue(), min: 0, max: 65535);
        case '--max-rooms':
          maxRooms = _parseIntOption(
            '--max-rooms',
            takeValue(),
            max: RelayConfig.maxAllowedRooms,
          );
        case '--max-frame-bytes':
          maxFrameBytes = _parseIntOption(
            '--max-frame-bytes',
            takeValue(),
            max: RelayConfig.maxAllowedFrameBytes,
          );
        case '--max-endpoint-id-length':
          maxEndpointIdLength = _parseIntOption(
            '--max-endpoint-id-length',
            takeValue(),
            max: RelayConfig.maxAllowedEndpointIdLength,
          );
        case '--room-idle-ttl':
          roomIdleTtl = _parseDurationOption('--room-idle-ttl', takeValue());
        case '--sweep-interval':
          sweepInterval = _parseDurationOption('--sweep-interval', takeValue());
        case '--max-per-ip':
        case '--max-connections-per-ip':
          maxConnectionsPerIp = _parseIntOption(
            name,
            takeValue(),
            max: RelayConfig.maxAllowedConnections,
          );
        case '--max-rooms-per-ip':
          maxRoomsPerIp = _parseIntOption(
            '--max-rooms-per-ip',
            takeValue(),
            max: RelayConfig.maxAllowedConnections,
          );
        case '--max-connections-total':
          maxConnectionsTotal = _parseIntOption(
            '--max-connections-total',
            takeValue(),
            max: RelayConfig.maxAllowedConnections,
          );
        case '--max-buffered-bytes':
          maxBufferedBytes = _parseIntOption(
            '--max-buffered-bytes',
            takeValue(),
            max: RelayConfig.maxAllowedBufferedBytes,
          );
        case '--shutdown-grace':
        case '--shutdown-grace-period':
          shutdownGracePeriod = _parseDurationOption(
            '--shutdown-grace',
            takeValue(),
            allowZero: true,
          );
        case '--ping-interval':
          pingInterval = _parseDurationOption(
            '--ping-interval',
            takeValue(),
            allowZero: true,
          );
        case '--partial-frame-timeout':
          partialFrameTimeout = _parseDurationOption(
            '--partial-frame-timeout',
            takeValue(),
          );
        case '--trust-proxy-headers':
          trustProxyHeaders = inlineValue == null
              ? true
              : _parseBoolOption('--trust-proxy-headers', inlineValue);
        case '--auth-public-key':
          authPublicKey = _validateAuthPublicKeyOption(
            '--auth-public-key',
            takeValue(),
          );
        default:
          throw _ConfigException('Unknown option: $name');
      }
    }
  } on _ConfigException catch (error) {
    return RelayConfigResult._(error: error.message);
  } on FormatException catch (error) {
    return RelayConfigResult._(error: error.message);
  } on UnsupportedError catch (error) {
    return RelayConfigResult._(error: error.message ?? 'unsupported value');
  }

  return RelayConfigResult._(
    config: RelayConfig(
      host: host,
      port: port,
      maxFrameBytes: maxFrameBytes,
      maxRooms: maxRooms,
      maxEndpointIdLength: maxEndpointIdLength,
      roomIdleTtl: roomIdleTtl,
      sweepInterval: sweepInterval,
      maxConnectionsPerIp: maxConnectionsPerIp,
      maxRoomsPerIp: maxRoomsPerIp,
      maxConnectionsTotal: maxConnectionsTotal,
      maxBufferedBytes: maxBufferedBytes,
      shutdownGracePeriod: shutdownGracePeriod,
      trustProxyHeaders: trustProxyHeaders,
      pingInterval: pingInterval,
      partialFrameTimeout: partialFrameTimeout,
      authPublicKey: authPublicKey,
    ),
  );
}

// ---------------------------------------------------------------------------
// SHA-1 (для Sec-WebSocket-Accept; без внешних зависимостей)
// ---------------------------------------------------------------------------

List<int> _sha1(List<int> input) {
  var h0 = 0x67452301;
  var h1 = 0xEFCDAB89;
  var h2 = 0x98BADCFE;
  var h3 = 0x10325476;
  var h4 = 0xC3D2E1F0;

  final bitLength = input.length * 8;
  final paddedLength = ((input.length + 8) ~/ 64 + 1) * 64;
  final message = Uint8List(paddedLength);
  message.setRange(0, input.length, input);
  message[input.length] = 0x80;
  var len = bitLength;
  for (var i = 0; i < 8; i++) {
    message[paddedLength - 1 - i] = len & 0xFF;
    len = len ~/ 256;
  }

  int rotl(int value, int bits) =>
      ((value << bits) & 0xFFFFFFFF) | (value >>> (32 - bits));

  final words = Uint32List(80);
  for (var chunk = 0; chunk < paddedLength; chunk += 64) {
    for (var i = 0; i < 16; i++) {
      final offset = chunk + i * 4;
      words[i] =
          (message[offset] << 24) |
          (message[offset + 1] << 16) |
          (message[offset + 2] << 8) |
          message[offset + 3];
    }
    for (var i = 16; i < 80; i++) {
      words[i] = rotl(
        words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16],
        1,
      );
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    for (var i = 0; i < 80; i++) {
      int f;
      int k;
      if (i < 20) {
        f = (b & c) | ((~b & 0xFFFFFFFF) & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      final temp = (rotl(a, 5) + f + e + k + words[i]) & 0xFFFFFFFF;
      e = d;
      d = c;
      c = rotl(b, 30);
      b = a;
      a = temp;
    }
    h0 = (h0 + a) & 0xFFFFFFFF;
    h1 = (h1 + b) & 0xFFFFFFFF;
    h2 = (h2 + c) & 0xFFFFFFFF;
    h3 = (h3 + d) & 0xFFFFFFFF;
    h4 = (h4 + e) & 0xFFFFFFFF;
  }

  final digest = Uint8List(20);
  final state = <int>[h0, h1, h2, h3, h4];
  for (var i = 0; i < 5; i++) {
    digest[i * 4] = (state[i] >>> 24) & 0xFF;
    digest[i * 4 + 1] = (state[i] >>> 16) & 0xFF;
    digest[i * 4 + 2] = (state[i] >>> 8) & 0xFF;
    digest[i * 4 + 3] = state[i] & 0xFF;
  }
  return digest;
}

// ---------------------------------------------------------------------------
// WebSocket-соединение с собственным исходящим буфером и backpressure
// ---------------------------------------------------------------------------

const String _webSocketGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

bool _isValidCloseCode(int code) {
  if (code >= 3000 && code <= 4999) {
    return true;
  }
  if (code >= 1000 && code <= 1003) {
    return true;
  }
  if (code >= 1007 && code <= 1014) {
    return true;
  }
  return false;
}

/// Кодирует payload close-кадра: 2 байта кода + UTF-8 reason (не длиннее
/// 123 байт, обрезка строго по границе символа UTF-8).
Uint8List encodeRelayClosePayload(int code, String reason) {
  var reasonBytes = utf8.encode(reason);
  if (reasonBytes.length > 123) {
    var end = 123;
    while (end > 0 && (reasonBytes[end] & 0xC0) == 0x80) {
      end--;
    }
    reasonBytes = reasonBytes.sublist(0, end);
  }
  final payload = Uint8List(2 + reasonBytes.length);
  payload[0] = (code >> 8) & 0xFF;
  payload[1] = code & 0xFF;
  payload.setRange(2, payload.length, reasonBytes);
  return payload;
}

/// Серверный WebSocket поверх detached [Socket].
///
/// Зачем не `dart:io` [WebSocket]: у серверного `dart:io` WebSocket нет
/// `bufferedAmount` и нет сигнала о переполнении TCP-буфера, поэтому
/// backpressure медленного клиента невозможно заметить. Здесь исходящие
/// кадры идут через ограниченную очередь и `Socket.flush()`: пока клиент не
/// читает, flush блокируется, очередь растёт, `bufferedAmount` отражает
/// реальный объём неотданных байт и relay закрывает медленного потребителя.
class _RelaySocket {
  _RelaySocket._(
    this._socket, {
    required int maxMessageBytes,
    required Duration? pingInterval,
    required Duration? partialFrameTimeout,
  }) : _maxMessageBytes = maxMessageBytes,
       _pingInterval = pingInterval,
       _partialFrameTimeout = partialFrameTimeout;

  static const int open = 1;
  static const int closing = 2;
  static const int closed = 3;

  static const Duration _forceCloseTimeout = Duration(seconds: 1);

  final Socket _socket;
  final int _maxMessageBytes;
  final Duration? _pingInterval;
  final Duration? _partialFrameTimeout;

  StreamSubscription<Uint8List>? _subscription;
  void Function(dynamic data)? _onMessage;
  void Function()? _onOversizedMessage;
  void Function()? _onFrameTimeout;
  void Function()? _onActivity;
  void Function(int? code, String? reason)? _onClosed;

  final ListQueue<Uint8List> _outgoing = ListQueue<Uint8List>();
  int _queuedBytes = 0;
  int _inFlightBytes = 0;
  bool _writing = false;
  bool _socketCloseStarted = false;
  bool _closeSent = false;
  bool _closeReceived = false;
  bool _parserAborted = false;
  bool _destroyed = false;
  bool _transportDestroyed = false;
  bool _closedNotified = false;
  int? _closeCode;
  String? _closeReason;
  Completer<void>? _closedCompleter;
  final Completer<void> _destroyedFuture = Completer<void>();
  Timer? _pingTimer;
  Timer? _pongTimer;
  Timer? _forceCloseTimer;
  Timer? _partialFrameTimer;

  // Входящий буфер разбора кадров.
  Uint8List _buffer = Uint8List(0);
  int _start = 0;
  int _end = 0;
  int? _fragmentOpcode;
  int _fragmentBytes = 0;
  BytesBuilder? _fragmentBuilder;

  static Future<_RelaySocket> accept(
    HttpRequest request, {
    required String key,
    required int maxMessageBytes,
    required Duration? pingInterval,
    required Duration? partialFrameTimeout,
  }) async {
    if (key.isEmpty) {
      throw const FormatException('Missing Sec-WebSocket-Key');
    }
    final accept = base64Encode(_sha1(utf8.encode('$key$_webSocketGuid')));
    final response = request.response;
    response.statusCode = HttpStatus.switchingProtocols;
    response.headers.set(HttpHeaders.connectionHeader, 'Upgrade');
    response.headers.set(HttpHeaders.upgradeHeader, 'websocket');
    response.headers.set('Sec-WebSocket-Accept', accept);
    // В 101-ответе не должно быть ни Content-Length, ни Transfer-Encoding.
    response.headers.chunkedTransferEncoding = false;
    response.headers.removeAll(HttpHeaders.contentLengthHeader);
    response.headers.removeAll(HttpHeaders.transferEncodingHeader);
    final socket = await response.detachSocket(writeHeaders: true);
    return _RelaySocket._(
      socket,
      maxMessageBytes: maxMessageBytes,
      pingInterval: pingInterval,
      partialFrameTimeout: partialFrameTimeout,
    );
  }

  int get readyState {
    if (_destroyed) {
      return closed;
    }
    if (_closeSent || _closeReceived) {
      return closing;
    }
    return open;
  }

  /// Байты, поставленные в очередь или ещё не подтверждённые flush'ем.
  int get bufferedAmount => _queuedBytes + _inFlightBytes;

  void start({
    required void Function(dynamic data) onMessage,
    required void Function() onOversizedMessage,
    required void Function(int? code, String? reason) onClosed,
    void Function()? onFrameTimeout,
    void Function()? onActivity,
  }) {
    _onMessage = onMessage;
    _onOversizedMessage = onOversizedMessage;
    _onFrameTimeout = onFrameTimeout;
    _onActivity = onActivity;
    _onClosed = onClosed;
    _subscription = _socket.listen(
      _handleData,
      onError: (Object error, StackTrace stackTrace) {
        _destroyTransport();
      },
      onDone: _finalize,
      cancelOnError: true,
    );
    _resetPingTimer();
  }

  void add(dynamic data) {
    if (_destroyed || _closeSent || _closeReceived) {
      return;
    }
    final Uint8List payload;
    final int opcode;
    if (data is String) {
      payload = Uint8List.fromList(utf8.encode(data));
      opcode = 0x1;
    } else if (data is List<int>) {
      payload = data is Uint8List ? data : Uint8List.fromList(data);
      opcode = 0x2;
    } else {
      throw ArgumentError(
        'Unsupported WebSocket message type: ${data.runtimeType}',
      );
    }
    _enqueueFrame(_encodeFrame(opcode, payload));
  }

  /// Закрывает соединение, отправляя close-кадр с [code]/[reason].
  Future<void> close([int? code = 1000, String? reason = '']) {
    if (_closedCompleter == null) {
      _closedCompleter = Completer<void>();
      if (_destroyed) {
        _completeClosed();
      } else {
        _sendClose(code ?? 1000, reason ?? '');
        _forceCloseTimer ??= Timer(_forceCloseTimeout, _destroyTransport);
      }
    }
    return _closedCompleter!.future;
  }

  /// Немедленно уничтожает транспорт (используется при shutdown/ошибках).
  void destroy() {
    _destroyTransport();
  }

  void _sendClose(int? code, String reason) {
    if (_closeSent || _destroyed) {
      return;
    }
    _closeSent = true;
    _closeCode ??= code;
    _closeReason ??= reason;
    if (_outgoing.isNotEmpty) {
      _outgoing.clear();
      _queuedBytes = 0;
    }
    final payload = code == null
        ? Uint8List(0)
        : encodeRelayClosePayload(code, reason);
    _enqueueFrame(_encodeFrame(0x8, payload));
    _forceCloseTimer ??= Timer(_forceCloseTimeout, _destroyTransport);
  }

  void _enqueueFrame(Uint8List frame) {
    if (_destroyed) {
      return;
    }
    _outgoing.addLast(frame);
    _queuedBytes += frame.length;
    _scheduleWrite();
  }

  void _scheduleWrite() {
    if (_writing || _destroyed) {
      return;
    }
    _writing = true;
    unawaited(_writeLoop());
  }

  Future<void> _writeLoop() async {
    try {
      while (!_destroyed && _outgoing.isNotEmpty) {
        final frame = _outgoing.removeFirst();
        _queuedBytes -= frame.length;
        _inFlightBytes = frame.length;
        _socket.add(frame);
        await Future.any<void>(<Future<void>>[
          _socket.flush(),
          _destroyedFuture.future,
        ]);
        if (_destroyed) {
          break;
        }
        _inFlightBytes = 0;
        if (_closeSent && _outgoing.isEmpty && !_socketCloseStarted) {
          _socketCloseStarted = true;
          unawaited(_closeTransportGracefully());
        }
      }
    } catch (_) {
      _destroyTransport();
    } finally {
      _writing = false;
      _inFlightBytes = 0;
      if (!_destroyed && _outgoing.isNotEmpty) {
        _scheduleWrite();
      }
    }
  }

  Future<void> _closeTransportGracefully() async {
    if (_destroyed) {
      return;
    }
    try {
      await _socket.close();
    } catch (_) {}
  }

  void _protocolError(int code, String reason) {
    if (_parserAborted || _destroyed) {
      return;
    }
    _parserAborted = true;
    _disarmPartialFrameTimer();
    _sendClose(code, reason);
  }

  void _handleData(Uint8List chunk) {
    if (_destroyed || _parserAborted) {
      return;
    }
    if (chunk.isNotEmpty) {
      _onActivity?.call();
    }
    try {
      _append(chunk);
      _parseFrames();
    } catch (_) {
      _protocolError(1002, 'protocol error');
    }
  }

  void _append(Uint8List chunk) {
    if (chunk.isEmpty) {
      return;
    }
    final available = _end - _start;
    final needed = available + chunk.length;
    if (_end + chunk.length > _buffer.length) {
      if (needed > _buffer.length) {
        // Геометрический рост с небольшим запасом (12.5%), чтобы не
        // выделять вдвое больше необходимого под большой кадр.
        final capacity = needed + (needed >> 3);
        final grown = Uint8List(capacity);
        grown.setRange(0, available, _buffer, _start);
        _buffer = grown;
      } else {
        _buffer.setRange(0, available, _buffer, _start);
      }
      _start = 0;
      _end = available;
    }
    _buffer.setRange(_end, _end + chunk.length, chunk);
    _end += chunk.length;
  }

  void _armPartialFrameTimer() {
    if (_partialFrameTimer != null ||
        _partialFrameTimeout == null ||
        _destroyed ||
        _parserAborted) {
      return;
    }
    _partialFrameTimer = Timer(_partialFrameTimeout, () {
      _partialFrameTimer = null;
      if (_destroyed || _parserAborted) {
        return;
      }
      if (_end > _start) {
        _onFrameTimeout?.call();
        _protocolError(1008, 'frame timeout');
      }
    });
  }

  void _disarmPartialFrameTimer() {
    _partialFrameTimer?.cancel();
    _partialFrameTimer = null;
  }

  void _parseFrames() {
    while (!_destroyed && !_parserAborted) {
      final available = _end - _start;
      if (available == 0) {
        _disarmPartialFrameTimer();
        return;
      }
      if (available < 2) {
        _armPartialFrameTimer();
        return;
      }
      final b0 = _buffer[_start];
      final b1 = _buffer[_start + 1];
      final fin = (b0 & 0x80) != 0;
      final rsv = b0 & 0x70;
      final opcode = b0 & 0x0F;
      final masked = (b1 & 0x80) != 0;
      final lenCode = b1 & 0x7F;
      final isControl = opcode >= 0x8;
      var payloadLength = lenCode;
      var headerLength = 2;

      if (rsv != 0) {
        _protocolError(1002, 'reserved bits set');
        return;
      }
      if (!masked) {
        _protocolError(1002, 'client frame must be masked');
        return;
      }
      final knownOpcode =
          opcode == 0x0 ||
          opcode == 0x1 ||
          opcode == 0x2 ||
          opcode == 0x8 ||
          opcode == 0x9 ||
          opcode == 0xA;
      if (!knownOpcode) {
        _protocolError(1002, 'unknown opcode');
        return;
      }
      // RFC 6455: control-кадры обязаны иметь FIN=1 и длина в 7-битном поле.
      if (isControl && (!fin || lenCode >= 126)) {
        _protocolError(1002, 'invalid control frame');
        return;
      }
      if (lenCode == 126) {
        if (available < 4) {
          _armPartialFrameTimer();
          return;
        }
        payloadLength = (_buffer[_start + 2] << 8) | _buffer[_start + 3];
        headerLength = 4;
      } else if (lenCode == 127) {
        if (available < 10) {
          _armPartialFrameTimer();
          return;
        }
        final firstByte = _buffer[_start + 2];
        if ((firstByte & 0x80) != 0) {
          // Старший бит 64-битной длины обязан быть 0; всё, что больше
          // maxFrameBytes, всё равно отклоняется как слишком большой кадр.
          _parserAborted = true;
          _disarmPartialFrameTimer();
          _onOversizedMessage?.call();
          return;
        }
        var longLength = 0;
        for (var i = 0; i < 8; i++) {
          longLength = (longLength << 8) | _buffer[_start + 2 + i];
        }
        if (longLength < 0) {
          _parserAborted = true;
          _disarmPartialFrameTimer();
          _onOversizedMessage?.call();
          return;
        }
        payloadLength = longLength;
        headerLength = 10;
      }
      if (isControl && payloadLength > 125) {
        _protocolError(1002, 'invalid control frame');
        return;
      }

      if (opcode == 0x0 || opcode == 0x1 || opcode == 0x2) {
        if (opcode == 0x0) {
          final base = _fragmentBytes;
          // Проверка без сложения, чтобы не переполнить 64-битный int.
          // Длину валидируем раньше проверки состояния фрагментации, чтобы
          // огромный continuation всегда давал 1009, а не аллокацию/OOM.
          if (payloadLength > _maxMessageBytes ||
              base > _maxMessageBytes - payloadLength) {
            _parserAborted = true;
            _disarmPartialFrameTimer();
            _onOversizedMessage?.call();
            return;
          }
        } else if (payloadLength > _maxMessageBytes) {
          _parserAborted = true;
          _disarmPartialFrameTimer();
          _onOversizedMessage?.call();
          return;
        }
      }

      // Длина уже проверена (<= maxMessageBytes), поэтому сложение безопасно.
      final frameLength = headerLength + 4 + payloadLength;
      if (available < frameLength) {
        _armPartialFrameTimer();
        return;
      }
      final maskOffset = _start + headerLength;
      final mask0 = _buffer[maskOffset];
      final mask1 = _buffer[maskOffset + 1];
      final mask2 = _buffer[maskOffset + 2];
      final mask3 = _buffer[maskOffset + 3];
      final dataOffset = maskOffset + 4;
      final payload = Uint8List(payloadLength);
      for (var i = 0; i < payloadLength; i++) {
        final mask = switch (i & 3) {
          0 => mask0,
          1 => mask1,
          2 => mask2,
          _ => mask3,
        };
        payload[i] = _buffer[dataOffset + i] ^ mask;
      }
      _start += frameLength;
      _disarmPartialFrameTimer();
      if (_start == _end) {
        _start = 0;
        _end = 0;
        if (_buffer.length > 256 * 1024) {
          _buffer = Uint8List(0);
        }
      }
      _handleFrame(fin, opcode, payload);
    }
  }

  void _handleFrame(bool fin, int opcode, Uint8List payload) {
    if (_destroyed) {
      return;
    }
    if (opcode >= 0x8) {
      switch (opcode) {
        case 0x8:
          _handleCloseFrame(payload);
        case 0x9:
          if (!_closeSent && !_closeReceived) {
            _enqueueFrame(_encodeFrame(0xA, payload));
          }
        case 0xA:
          _resetPingTimer();
      }
      return;
    }
    if (_closeSent || _closeReceived) {
      return;
    }
    if (opcode == 0x1 || opcode == 0x2) {
      if (_fragmentOpcode != null) {
        _protocolError(1002, 'unexpected data frame during fragmentation');
        return;
      }
      if (fin) {
        _deliverMessage(opcode, payload);
      } else {
        _fragmentOpcode = opcode;
        _fragmentBytes = payload.length;
        _fragmentBuilder = BytesBuilder(copy: false)..add(payload);
      }
      return;
    }
    if (opcode == 0x0) {
      final fragmentOpcode = _fragmentOpcode;
      final builder = _fragmentBuilder;
      if (fragmentOpcode == null || builder == null) {
        _protocolError(1002, 'unexpected continuation frame');
        return;
      }
      builder.add(payload);
      _fragmentBytes += payload.length;
      if (fin) {
        final complete = builder.takeBytes();
        final op = fragmentOpcode;
        _fragmentOpcode = null;
        _fragmentBytes = 0;
        _fragmentBuilder = null;
        _deliverMessage(op, complete);
      }
    }
  }

  void _deliverMessage(int opcode, Uint8List payload) {
    if (opcode == 0x1) {
      final String text;
      try {
        text = utf8.decode(payload);
      } on FormatException {
        _protocolError(1007, 'invalid utf8');
        return;
      }
      _onMessage?.call(text);
    } else {
      _onMessage?.call(payload);
    }
  }

  void _handleCloseFrame(Uint8List payload) {
    if (_closeReceived) {
      return;
    }
    if (payload.length == 1) {
      _protocolError(1002, 'invalid close frame');
      return;
    }
    int? code;
    String? reason;
    if (payload.length >= 2) {
      code = (payload[0] << 8) | payload[1];
      if (!_isValidCloseCode(code)) {
        _protocolError(1002, 'invalid close code');
        return;
      }
      if (payload.length > 2) {
        try {
          reason = utf8.decode(payload.sublist(2));
        } on FormatException {
          _protocolError(1007, 'invalid utf8');
          return;
        }
      }
    }
    _closeReceived = true;
    _closeCode ??= code;
    _closeReason ??= reason;
    if (!_closeSent) {
      _sendClose(code, reason ?? '');
    }
    _forceCloseTimer ??= Timer(_forceCloseTimeout, _destroyTransport);
  }

  void _resetPingTimer() {
    _pingTimer?.cancel();
    _pongTimer?.cancel();
    final interval = _pingInterval;
    if (interval == null || interval <= Duration.zero || _destroyed) {
      return;
    }
    _pingTimer = Timer(interval, () {
      if (_destroyed || _closeSent || _closeReceived) {
        return;
      }
      _enqueueFrame(_encodeFrame(0x9, Uint8List(0)));
      _pongTimer = Timer(interval, () {
        if (_destroyed || _closeSent || _closeReceived) {
          return;
        }
        _protocolError(1001, 'ping timeout');
        _forceCloseTimer ??= Timer(_forceCloseTimeout, _destroyTransport);
      });
    });
  }

  void _finalize() {
    if (_destroyed) {
      return;
    }
    _destroyed = true;
    _pingTimer?.cancel();
    _pongTimer?.cancel();
    _forceCloseTimer?.cancel();
    _disarmPartialFrameTimer();
    _outgoing.clear();
    _queuedBytes = 0;
    _inFlightBytes = 0;
    _buffer = Uint8List(0);
    _start = 0;
    _end = 0;
    _fragmentBuilder = null;
    if (!_destroyedFuture.isCompleted) {
      _destroyedFuture.complete();
    }
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      try {
        unawaited(subscription.cancel());
      } catch (_) {}
    }
    if (!_transportDestroyed) {
      _transportDestroyed = true;
      try {
        _socket.destroy();
      } catch (_) {}
    }
    _completeClosed();
    if (!_closedNotified) {
      _closedNotified = true;
      final callback = _onClosed;
      callback?.call(_closeCode, _closeReason);
    }
  }

  void _destroyTransport() {
    _finalize();
  }

  void _completeClosed() {
    final completer = _closedCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  static Uint8List _encodeFrame(int opcode, List<int> payload) {
    final length = payload.length;
    final int headerLength;
    if (length < 126) {
      headerLength = 2;
    } else if (length <= 0xFFFF) {
      headerLength = 4;
    } else {
      headerLength = 10;
    }
    final frame = Uint8List(headerLength + length);
    frame[0] = 0x80 | opcode;
    if (length < 126) {
      frame[1] = length;
    } else if (length <= 0xFFFF) {
      frame[1] = 126;
      frame[2] = (length >> 8) & 0xFF;
      frame[3] = length & 0xFF;
    } else {
      frame[1] = 127;
      var value = length;
      for (var i = 9; i >= 2; i--) {
        frame[i] = value & 0xFF;
        value >>= 8;
      }
    }
    frame.setRange(headerLength, headerLength + length, payload);
    return frame;
  }
}

// ---------------------------------------------------------------------------
// Модели соединений и пар
// ---------------------------------------------------------------------------

class _RelayConnection {
  _RelayConnection({
    required this.selfId,
    required this.peerId,
    required this.roomKey,
    required this.remoteIp,
    required this.socket,
  });

  final String selfId;
  final String peerId;
  final String roomKey;
  final String remoteIp;
  final _RelaySocket socket;
  _RelayConnection? partner;
  _RelayPair? pair;
  bool inRoom = false;
  bool closed = false;
  bool oversizedHandled = false;
  DateTime? createdAt;
  DateTime? lastActivityAt;
}

class _RelayPair {
  _RelayPair(this.a, this.b);

  final _RelayConnection a;
  final _RelayConnection b;
}

/// Резервация слотов соединения/комнаты на время WebSocket upgrade.
///
/// Привязана к эпохе сервера: сброс состояния при shutdown увеличивает
/// эпоху, поэтому запоздавший in-flight upgrade не уводит счётчики в минус.
class _PendingUpgrade {
  _PendingUpgrade({
    required this.epoch,
    required this.ip,
    required this.roomSlot,
    required this.newRoomSlot,
  });

  final int epoch;
  final String ip;
  final bool roomSlot;
  final bool newRoomSlot;
  bool released = false;
}

class _UpgradeCheck {
  const _UpgradeCheck.ok(this.key) : error = null;
  const _UpgradeCheck.failed(this.error) : key = null;

  final String? key;
  final String? error;
}

class _RelayAuthFailure {
  const _RelayAuthFailure(this.reason, this.statusCode, this.message);

  final String reason;
  final int statusCode;
  final String message;
}

// ---------------------------------------------------------------------------
// RelayServer
// ---------------------------------------------------------------------------

class RelayServer {
  RelayServer({
    this.host = '0.0.0.0',
    this.port = 8787,
    this.onLog,
    this.maxFrameBytes = 16 * 1024 * 1024,
    this.maxRooms = 4096,
    this.maxEndpointIdLength = 128,
    this.roomIdleTtl = RelayConfig.defaultRoomIdleTtl,
    this.sweepInterval = RelayConfig.defaultSweepInterval,
    this.maxConnectionsPerIp = RelayConfig.defaultMaxConnectionsPerIp,
    this.maxRoomsPerIp = RelayConfig.defaultMaxRoomsPerIp,
    this.maxConnectionsTotal = RelayConfig.defaultMaxConnectionsTotal,
    this.maxBufferedBytes = RelayConfig.defaultMaxBufferedBytes,
    this.shutdownGracePeriod = RelayConfig.defaultShutdownGracePeriod,
    this.trustProxyHeaders = RelayConfig.defaultTrustProxyHeaders,
    this.pingInterval = RelayConfig.defaultPingInterval,
    this.partialFrameTimeout = RelayConfig.defaultPartialFrameTimeout,
    this.authPublicKey,
    DateTime Function()? clock,
  }) : clock = clock ?? _defaultClock {
    _authPublicKeys = _parseAuthPublicKeys(authPublicKey);
    // Проверки в теле конструктора (а не assert): работают и в AOT-сборке.
    if (maxFrameBytes <= 0 ||
        maxFrameBytes > RelayConfig.maxAllowedFrameBytes) {
      throw ArgumentError.value(
        maxFrameBytes,
        'maxFrameBytes',
        'must be in 1..${RelayConfig.maxAllowedFrameBytes}',
      );
    }
    if (maxRooms <= 0 || maxRooms > RelayConfig.maxAllowedRooms) {
      throw ArgumentError.value(
        maxRooms,
        'maxRooms',
        'must be in 1..${RelayConfig.maxAllowedRooms}',
      );
    }
    if (maxEndpointIdLength <= 0 ||
        maxEndpointIdLength > RelayConfig.maxAllowedEndpointIdLength) {
      throw ArgumentError.value(
        maxEndpointIdLength,
        'maxEndpointIdLength',
        'must be in 1..${RelayConfig.maxAllowedEndpointIdLength}',
      );
    }
    if (maxConnectionsPerIp <= 0 ||
        maxConnectionsPerIp > RelayConfig.maxAllowedConnections) {
      throw ArgumentError.value(
        maxConnectionsPerIp,
        'maxConnectionsPerIp',
        'must be in 1..${RelayConfig.maxAllowedConnections}',
      );
    }
    if (maxRoomsPerIp <= 0 ||
        maxRoomsPerIp > RelayConfig.maxAllowedConnections) {
      throw ArgumentError.value(
        maxRoomsPerIp,
        'maxRoomsPerIp',
        'must be in 1..${RelayConfig.maxAllowedConnections}',
      );
    }
    if (maxConnectionsTotal <= 0 ||
        maxConnectionsTotal > RelayConfig.maxAllowedConnections) {
      throw ArgumentError.value(
        maxConnectionsTotal,
        'maxConnectionsTotal',
        'must be in 1..${RelayConfig.maxAllowedConnections}',
      );
    }
    if (maxBufferedBytes <= 0 ||
        maxBufferedBytes > RelayConfig.maxAllowedBufferedBytes) {
      throw ArgumentError.value(
        maxBufferedBytes,
        'maxBufferedBytes',
        'must be in 1..${RelayConfig.maxAllowedBufferedBytes}',
      );
    }
    if (roomIdleTtl <= Duration.zero ||
        roomIdleTtl > RelayConfig.maxAllowedDuration) {
      throw ArgumentError.value(
        roomIdleTtl,
        'roomIdleTtl',
        'must be in 1ms..${RelayConfig.maxAllowedDuration.inDays}d',
      );
    }
    if (sweepInterval <= Duration.zero ||
        sweepInterval > RelayConfig.maxAllowedDuration) {
      throw ArgumentError.value(
        sweepInterval,
        'sweepInterval',
        'must be in 1ms..${RelayConfig.maxAllowedDuration.inDays}d',
      );
    }
    if (shutdownGracePeriod.isNegative ||
        shutdownGracePeriod > RelayConfig.maxAllowedDuration) {
      throw ArgumentError.value(
        shutdownGracePeriod,
        'shutdownGracePeriod',
        'must be in 0..${RelayConfig.maxAllowedDuration.inDays}d',
      );
    }
    if (pingInterval.isNegative ||
        pingInterval > RelayConfig.maxAllowedDuration) {
      throw ArgumentError.value(
        pingInterval,
        'pingInterval',
        'must be in 0..${RelayConfig.maxAllowedDuration.inDays}d',
      );
    }
    if (partialFrameTimeout <= Duration.zero ||
        partialFrameTimeout > RelayConfig.maxAllowedDuration) {
      throw ArgumentError.value(
        partialFrameTimeout,
        'partialFrameTimeout',
        'must be in 1ms..${RelayConfig.maxAllowedDuration.inDays}d',
      );
    }
  }

  factory RelayServer.fromConfig(
    RelayConfig config, {
    void Function(String message)? onLog,
    DateTime Function()? clock,
  }) {
    return RelayServer(
      host: config.host,
      port: config.port,
      onLog: onLog,
      maxFrameBytes: config.maxFrameBytes,
      maxRooms: config.maxRooms,
      maxEndpointIdLength: config.maxEndpointIdLength,
      roomIdleTtl: config.roomIdleTtl,
      sweepInterval: config.sweepInterval,
      maxConnectionsPerIp: config.maxConnectionsPerIp,
      maxRoomsPerIp: config.maxRoomsPerIp,
      maxConnectionsTotal: config.maxConnectionsTotal,
      maxBufferedBytes: config.maxBufferedBytes,
      shutdownGracePeriod: config.shutdownGracePeriod,
      trustProxyHeaders: config.trustProxyHeaders,
      pingInterval: config.pingInterval,
      partialFrameTimeout: config.partialFrameTimeout,
      authPublicKey: config.authPublicKey,
      clock: clock,
    );
  }

  final String host;
  final int port;
  final void Function(String message)? onLog;

  /// Максимальный размер одного кадра (байт), защита от переполнения памяти.
  final int maxFrameBytes;

  /// Максимум одновременно ожидающих комнат (пар).
  final int maxRooms;

  /// Максимальная длина идентификатора устройства в query-параметрах.
  final int maxEndpointIdLength;

  /// TTL бездействия ожидающей комнаты.
  final Duration roomIdleTtl;

  /// Интервал фоновой очистки ожидающих комнат.
  final Duration sweepInterval;

  /// Максимум одновременных подключений с одного IP.
  final int maxConnectionsPerIp;

  /// Максимум одновременно ожидающих комнат с одного IP.
  final int maxRoomsPerIp;

  /// Общий максимум одновременных WebSocket-подключений.
  final int maxConnectionsTotal;

  /// Порог исходящей очереди одного пира (байт) для backpressure.
  final int maxBufferedBytes;

  /// Таймаут graceful shutdown.
  final Duration shutdownGracePeriod;

  /// Доверять ли X-Forwarded-For при определении IP клиента.
  final bool trustProxyHeaders;

  /// Интервал WebSocket ping; Duration.zero отключает ping.
  final Duration pingInterval;

  /// Максимальное время на сборку одного частичного кадра.
  final Duration partialFrameTimeout;

  /// Опциональный список Ed25519-ключей для проверки CloudAccessToken.
  final String? authPublicKey;
  late final List<Uint8List> _authPublicKeys;

  /// Источник времени (инъектируется в тестах).
  final DateTime Function() clock;

  /// Требуется ли токен доступа на `/ws`.
  bool get authRequired => _authPublicKeys.isNotEmpty;

  HttpServer? _server;
  Timer? _sweepTimer;
  final Map<String, List<_RelayConnection>> _rooms =
      <String, List<_RelayConnection>>{};
  final Set<_RelaySocket> _allSockets = <_RelaySocket>{};
  final Map<_RelaySocket, _RelayConnection> _connections =
      <_RelaySocket, _RelayConnection>{};
  final Set<_RelayPair> _pairs = <_RelayPair>{};
  final Map<String, int> _connectionsByIp = <String, int>{};
  final Map<String, int> _roomsByIp = <String, int>{};
  final Map<String, int> _reservedByIp = <String, int>{};
  final Map<String, int> _reservedRoomsByIp = <String, int>{};
  final Map<String, int> _rejected = <String, int>{};
  final Map<String, int> _authFailures = <String, int>{};

  int _reservedConnections = 0;
  int _reservedRooms = 0;
  int _reservationEpoch = 0;
  DateTime? _startedAt;
  bool _draining = false;
  bool _stopping = false;
  Future<void>? _shutdownFuture;
  Completer<void>? _drainCompleter;

  int _connectionsTotal = 0;
  int _framesForwarded = 0;
  int _bytesForwarded = 0;
  int _roomsExpiredTotal = 0;
  int _backpressureClosedTotal = 0;
  int _frameTimeoutsTotal = 0;

  static DateTime _defaultClock() => DateTime.now().toUtc();

  DateTime _now() => clock().toUtc();

  int get boundPort => _server?.port ?? port;
  int get activeRoomCount => _rooms.length;
  int get activeConnections => _connections.length;
  int get activeSockets => _allSockets.length;
  int get activePairs => _pairs.length;
  int get connectionsTotal => _connectionsTotal;
  int get framesForwarded => _framesForwarded;
  int get bytesForwarded => _bytesForwarded;
  int get roomsExpiredTotal => _roomsExpiredTotal;
  int get backpressureClosedTotal => _backpressureClosedTotal;
  int get frameTimeoutsTotal => _frameTimeoutsTotal;
  int get reservedConnections => _reservedConnections;
  int get reservedRooms => _reservedRooms;
  bool get draining => _draining;
  bool get ready => _startedAt != null && !_draining && !_stopping;

  /// Снимок состояния `/health` (используется в диагностике и тестах).
  Map<String, Object> get healthSnapshot => _healthJson();

  int get waitingEndpointCount =>
      _rooms.values.fold<int>(0, (sum, endpoints) => sum + endpoints.length);

  void _log(String message) {
    try {
      onLog?.call(message);
    } catch (_) {}
  }

  static final RegExp _endpointIdPattern = RegExp(r'^[A-Za-z0-9._:-]+$');

  bool _validEndpointId(String value) {
    return value.isNotEmpty &&
        value.length <= maxEndpointIdLength &&
        _endpointIdPattern.hasMatch(value);
  }

  static const Duration httpIdleTimeout = Duration(seconds: 30);

  Future<void> start() async {
    if (_server != null) {
      throw StateError('RelayServer is already started');
    }
    final server = await HttpServer.bind(host, port);
    server.idleTimeout = httpIdleTimeout;
    _server = server;
    _draining = false;
    _stopping = false;
    _shutdownFuture = null;
    _drainCompleter = null;
    _startedAt = _now();
    _sweepTimer?.cancel();
    _sweepTimer = Timer.periodic(sweepInterval, (_) {
      sweepIdleRooms();
    });
    _log('LAN Sync relay: ws://$host:${server.port}/ws');
    server.listen(
      (request) {
        unawaited(_handleRequestGuarded(request));
      },
      onError: (Object error, StackTrace stackTrace) {
        _log('relay: ошибка HTTP-сервера (${error.runtimeType})');
      },
    );
  }

  Future<void> _handleRequestGuarded(HttpRequest request) async {
    try {
      await _handleRequest(request);
    } catch (error) {
      // Не логируем URI/детали запроса: там могут быть идентификаторы устройств.
      _log('relay: ошибка обработки запроса (${error.runtimeType})');
      await _failRequest(
        request,
        HttpStatus.internalServerError,
        'Internal relay error',
      );
    }
  }

  Future<void> _failRequest(
    HttpRequest request,
    int statusCode,
    String message,
  ) async {
    try {
      final response = request.response;
      try {
        response.statusCode = statusCode;
        response.headers.contentType = ContentType.text;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.write(message);
      } catch (_) {
        // Заголовки уже отправлены или сокет отсоединён.
      }
      try {
        await response.close();
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _jsonResponse(
    HttpResponse response,
    Object body, {
    int statusCode = HttpStatus.ok,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(body));
    await response.close();
  }

  Future<void> _textResponse(
    HttpResponse response,
    String body, {
    int statusCode = HttpStatus.ok,
    ContentType? contentType,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = contentType ?? ContentType.text;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(body);
    await response.close();
  }

  void _reject(String reason) {
    _rejected[reason] = (_rejected[reason] ?? 0) + 1;
  }

  Future<void> _rejectHttp(
    HttpRequest request,
    String reason,
    int statusCode,
    String message,
  ) async {
    _reject(reason);
    await _textResponse(request.response, message, statusCode: statusCode);
  }

  int _uptimeSeconds() {
    final started = _startedAt;
    if (started == null) {
      return 0;
    }
    final seconds = _now().difference(started).inSeconds;
    return seconds < 0 ? 0 : seconds;
  }

  String _metricsText() {
    final readyValue = ready ? 1 : 0;
    final drainingValue = _draining ? 1 : 0;
    final buffer = StringBuffer()
      ..writeln('# HELP lansync_relay_rooms Ожидающие комнаты (пары).')
      ..writeln('# TYPE lansync_relay_rooms gauge')
      ..writeln('lansync_relay_rooms ${_rooms.length}')
      ..writeln(
        '# HELP lansync_relay_waiting_endpoints Устройства, ожидающие партнёра.',
      )
      ..writeln('# TYPE lansync_relay_waiting_endpoints gauge')
      ..writeln('lansync_relay_waiting_endpoints $waitingEndpointCount')
      ..writeln(
        '# HELP lansync_relay_active_connections Активные WebSocket-соединения.',
      )
      ..writeln('# TYPE lansync_relay_active_connections gauge')
      ..writeln('lansync_relay_active_connections $activeConnections')
      ..writeln(
        '# HELP lansync_relay_active_sockets Открытые WebSocket-сокеты.',
      )
      ..writeln('# TYPE lansync_relay_active_sockets gauge')
      ..writeln('lansync_relay_active_sockets $activeSockets')
      ..writeln(
        '# HELP lansync_relay_active_pairs Установленные пары (сессии).',
      )
      ..writeln('# TYPE lansync_relay_active_pairs gauge')
      ..writeln('lansync_relay_active_pairs $activePairs')
      ..writeln(
        '# HELP lansync_relay_connections_total Всего WebSocket-подключений.',
      )
      ..writeln('# TYPE lansync_relay_connections_total counter')
      ..writeln('lansync_relay_connections_total $_connectionsTotal')
      ..writeln('# HELP lansync_relay_frames_forwarded_total Переслано кадров.')
      ..writeln('# TYPE lansync_relay_frames_forwarded_total counter')
      ..writeln('lansync_relay_frames_forwarded_total $_framesForwarded')
      ..writeln(
        '# HELP lansync_relay_bytes_forwarded_total Переслано байт (payload).',
      )
      ..writeln('# TYPE lansync_relay_bytes_forwarded_total counter')
      ..writeln('lansync_relay_bytes_forwarded_total $_bytesForwarded')
      ..writeln('# HELP lansync_relay_uptime_seconds Время работы сервера.')
      ..writeln('# TYPE lansync_relay_uptime_seconds gauge')
      ..writeln('lansync_relay_uptime_seconds ${_uptimeSeconds()}')
      ..writeln(
        '# HELP lansync_relay_ready Готовность принимать новые подключения (1/0).',
      )
      ..writeln('# TYPE lansync_relay_ready gauge')
      ..writeln('lansync_relay_ready $readyValue')
      ..writeln(
        '# HELP lansync_relay_draining Плавная остановка сервера (1/0).',
      )
      ..writeln('# TYPE lansync_relay_draining gauge')
      ..writeln('lansync_relay_draining $drainingValue')
      ..writeln(
        '# HELP lansync_relay_rooms_expired_total Комнаты, закрытые по idle TTL.',
      )
      ..writeln('# TYPE lansync_relay_rooms_expired_total counter')
      ..writeln('lansync_relay_rooms_expired_total $_roomsExpiredTotal')
      ..writeln(
        '# HELP lansync_relay_backpressure_closed_total Пары, закрытые из-за медленного потребителя.',
      )
      ..writeln('# TYPE lansync_relay_backpressure_closed_total counter')
      ..writeln(
        'lansync_relay_backpressure_closed_total $_backpressureClosedTotal',
      )
      ..writeln(
        '# HELP lansync_relay_frame_timeouts_total Частичные кадры, закрытые по таймауту сборки.',
      )
      ..writeln('# TYPE lansync_relay_frame_timeouts_total counter')
      ..writeln('lansync_relay_frame_timeouts_total $_frameTimeoutsTotal')
      ..writeln(
        '# HELP lansync_relay_rejected_total Отклонённые запросы по причине.',
      )
      ..writeln('# TYPE lansync_relay_rejected_total counter');
    final keys = _rejected.keys.toList(growable: false)..sort();
    for (final reason in keys) {
      buffer.writeln(
        'lansync_relay_rejected_total{reason="$reason"} ${_rejected[reason]}',
      );
    }
    buffer
      ..writeln(
        '# HELP lansync_relay_auth_required Требуется ли токен доступа на /ws (1/0).',
      )
      ..writeln('# TYPE lansync_relay_auth_required gauge')
      ..writeln('lansync_relay_auth_required ${authRequired ? 1 : 0}')
      ..writeln(
        '# HELP lansync_relay_auth_failures_total Отклонённые токены доступа по причине.',
      )
      ..writeln('# TYPE lansync_relay_auth_failures_total counter');
    final authKeys = _authFailures.keys.toList(growable: false)..sort();
    for (final reason in authKeys) {
      buffer.writeln(
        'lansync_relay_auth_failures_total{reason="$reason"} '
        '${_authFailures[reason]}',
      );
    }
    return buffer.toString();
  }

  Map<String, Object> _healthJson() {
    final isReady = ready;
    final isDraining = _draining || _stopping;
    return <String, Object>{
      'status': isReady ? 'ok' : (isDraining ? 'draining' : 'not_ready'),
      'ready': isReady,
      'draining': isDraining,
      'uptimeSeconds': _uptimeSeconds(),
      'rooms': _rooms.length,
      'waitingEndpoints': waitingEndpointCount,
      'activeConnections': activeConnections,
      'activeSockets': activeSockets,
      'activePairs': activePairs,
      'connectionsTotal': _connectionsTotal,
      'framesForwarded': _framesForwarded,
      'bytesForwarded': _bytesForwarded,
      'roomsExpiredTotal': _roomsExpiredTotal,
      'backpressureClosedTotal': _backpressureClosedTotal,
      'frameTimeoutsTotal': _frameTimeoutsTotal,
      'reservedConnections': _reservedConnections,
      'maxFrameBytes': maxFrameBytes,
      'maxRooms': maxRooms,
      'maxEndpointIdLength': maxEndpointIdLength,
      'maxConnectionsPerIp': maxConnectionsPerIp,
      'maxRoomsPerIp': maxRoomsPerIp,
      'maxConnectionsTotal': maxConnectionsTotal,
      'maxBufferedBytes': maxBufferedBytes,
      'roomIdleTtlSeconds': roomIdleTtl.inSeconds,
      'sweepIntervalSeconds': sweepInterval.inSeconds,
      'shutdownGraceSeconds': shutdownGracePeriod.inSeconds,
      'partialFrameTimeoutMs': partialFrameTimeout.inMilliseconds,
      'trustProxyHeaders': trustProxyHeaders,
      'authRequired': authRequired,
      'authFailuresTotal': _authFailures.values.fold<int>(
        0,
        (sum, value) => sum + value,
      ),
    };
  }

  String _clientIp(HttpRequest request) {
    final remote = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    if (!trustProxyHeaders) {
      return remote;
    }
    final forwarded = request.headers['x-forwarded-for'];
    if (forwarded == null || forwarded.isEmpty) {
      return remote;
    }
    String? firstNonEmpty;
    for (final headerValue in forwarded) {
      for (final part in headerValue.split(',')) {
        final candidate = part.trim();
        if (candidate.isNotEmpty) {
          firstNonEmpty = candidate;
          break;
        }
      }
      if (firstNonEmpty != null) {
        break;
      }
    }
    if (firstNonEmpty == null) {
      return remote;
    }
    final parsed = InternetAddress.tryParse(firstNonEmpty);
    if (parsed == null) {
      // Некорректный X-Forwarded-For не доверяем: учитываем реальный peer.
      return remote;
    }
    return parsed.address;
  }

  void _decrementMap(Map<String, int> map, String key) {
    final value = map[key];
    if (value == null) {
      return;
    }
    if (value <= 1) {
      map.remove(key);
    } else {
      map[key] = value - 1;
    }
  }

  _RelayAuthFailure? _verifyAccessToken(
    HttpRequest request,
    Map<String, String> query,
    String self,
    String peer,
  ) {
    final queryToken = (query['token'] ?? '').trim();
    var headerToken = '';
    final authorization = request.headers['authorization'];
    if (authorization != null) {
      if (authorization.length > 1) {
        return const _RelayAuthFailure(
          'malformed',
          HttpStatus.unauthorized,
          'Invalid Authorization header',
        );
      }
      final rawHeader = authorization.single.trim();
      if (rawHeader.isNotEmpty) {
        final lower = rawHeader.toLowerCase();
        if (!lower.startsWith('bearer ')) {
          return const _RelayAuthFailure(
            'malformed',
            HttpStatus.unauthorized,
            'Authorization must use Bearer token',
          );
        }
        headerToken = rawHeader.substring(7).trim();
      }
    }
    if (queryToken.isNotEmpty &&
        headerToken.isNotEmpty &&
        queryToken != headerToken) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Conflicting access tokens',
      );
    }
    final token = queryToken.isNotEmpty ? queryToken : headerToken;
    if (token.isEmpty) {
      return const _RelayAuthFailure(
        'missing',
        HttpStatus.unauthorized,
        'Access token required',
      );
    }
    final parts = token.split('.');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    final payloadBytes = _tryDecodeRelayBase64Url(parts[0]);
    final signature = _tryDecodeRelayBase64Url(parts[1]);
    if (payloadBytes == null || signature == null || signature.length != 64) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(utf8.decode(payloadBytes));
      if (decoded is! Map) {
        throw const FormatException('payload');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    const allowedKeys = <String>{
      'v',
      'self',
      'peer',
      'room',
      'iat',
      'exp',
      'nonce',
      'jti',
    };
    if (payload.keys.any((key) => !allowedKeys.contains(key)) ||
        payload.length != allowedKeys.length) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    final v = payload['v'];
    final iat = payload['iat'];
    final exp = payload['exp'];
    final tokenSelf = payload['self'];
    final tokenPeer = payload['peer'];
    final room = payload['room'];
    final nonce = payload['nonce'];
    final jti = payload['jti'];
    if (v is! int ||
        iat is! int ||
        exp is! int ||
        tokenSelf is! String ||
        tokenPeer is! String ||
        room is! String ||
        nonce is! String ||
        jti is! String ||
        tokenSelf.trim().isEmpty ||
        tokenPeer.trim().isEmpty ||
        room.trim().isEmpty ||
        nonce.trim().isEmpty ||
        jti.trim().isEmpty) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    if (v != 1) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Unsupported access token version',
      );
    }
    if (exp <= iat) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Malformed access token',
      );
    }
    final canonical = jsonEncode(<String, dynamic>{
      'exp': exp,
      'iat': iat,
      'jti': jti.trim(),
      'nonce': nonce.trim(),
      'peer': tokenPeer.trim(),
      'room': room.trim(),
      'self': tokenSelf.trim(),
      'v': v,
    });
    final canonicalBytes = utf8.encode(canonical);
    if (!_relayBytesEqual(canonicalBytes, payloadBytes)) {
      return const _RelayAuthFailure(
        'malformed',
        HttpStatus.unauthorized,
        'Non-canonical access token',
      );
    }
    var signatureValid = false;
    for (final publicKey in _authPublicKeys) {
      if (verifyEd25519Signature(
        message: canonicalBytes,
        signature: signature,
        publicKey: publicKey,
      )) {
        signatureValid = true;
        break;
      }
    }
    if (!signatureValid) {
      return const _RelayAuthFailure(
        'bad_signature',
        HttpStatus.unauthorized,
        'Invalid access token signature',
      );
    }
    final nowSeconds = _now().millisecondsSinceEpoch ~/ 1000;
    if (nowSeconds >= exp) {
      return const _RelayAuthFailure(
        'expired',
        HttpStatus.unauthorized,
        'Access token expired',
      );
    }
    if (iat > nowSeconds + 300) {
      return const _RelayAuthFailure(
        'not_yet_valid',
        HttpStatus.unauthorized,
        'Access token issued in the future',
      );
    }
    if (tokenSelf.trim() != self || tokenPeer.trim() != peer) {
      return const _RelayAuthFailure(
        'device_mismatch',
        HttpStatus.forbidden,
        'Access token is bound to another device',
      );
    }
    final expectedRoom = (<String>[self, peer]..sort()).join('|');
    if (room.trim() != expectedRoom) {
      return const _RelayAuthFailure(
        'room_mismatch',
        HttpStatus.forbidden,
        'Access token is bound to another room',
      );
    }
    return null;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final String path;
    Map<String, String>? wsQuery;
    try {
      final uri = request.uri;
      path = uri.path;
      if (path == '/ws') {
        try {
          wsQuery = uri.queryParameters;
        } catch (_) {
          wsQuery = null;
        }
      }
    } catch (_) {
      _reject('invalid_peer');
      await _failRequest(request, HttpStatus.badRequest, 'Bad request');
      return;
    }
    if (request.method == 'GET' && path == '/health') {
      await _jsonResponse(request.response, _healthJson());
      return;
    }
    if (request.method == 'GET' && path == '/readyz') {
      if (ready) {
        await _jsonResponse(request.response, <String, Object>{
          'status': 'ready',
        });
      } else {
        await _jsonResponse(request.response, <String, Object>{
          'status': (_draining || _stopping) ? 'draining' : 'not_ready',
        }, statusCode: HttpStatus.serviceUnavailable);
      }
      return;
    }
    if (request.method == 'GET' && path == '/metrics') {
      await _textResponse(
        request.response,
        _metricsText(),
        contentType: ContentType('text', 'plain', charset: 'utf-8'),
      );
      return;
    }
    if (path != '/ws') {
      _reject('not_found');
      await _textResponse(
        request.response,
        'LAN Sync relay: /ws?self=<id>&peer=<id>, /health, /readyz, /metrics',
        statusCode: HttpStatus.notFound,
      );
      return;
    }
    if (_draining || _stopping) {
      await _rejectHttp(
        request,
        'draining',
        HttpStatus.serviceUnavailable,
        'Relay is shutting down',
      );
      return;
    }
    if (wsQuery == null) {
      await _rejectHttp(
        request,
        'invalid_peer',
        HttpStatus.badRequest,
        'Invalid query string encoding',
      );
      return;
    }
    final upgrade = _checkUpgrade(request);
    if (upgrade.error == 'upgrade_required') {
      await _rejectHttp(
        request,
        'upgrade_required',
        HttpStatus.badRequest,
        'WebSocket upgrade required',
      );
      return;
    }
    if (upgrade.error != null) {
      await _rejectHttp(
        request,
        'upgrade_failed',
        HttpStatus.badRequest,
        'Invalid WebSocket upgrade headers',
      );
      return;
    }
    final self = (wsQuery['self'] ?? '').trim();
    final peer = (wsQuery['peer'] ?? '').trim();
    if (self.isEmpty || peer.isEmpty || self == peer) {
      await _rejectHttp(
        request,
        'invalid_peer',
        HttpStatus.badRequest,
        'Query parameters self and peer are required and must differ',
      );
      return;
    }
    if (!_validEndpointId(self) || !_validEndpointId(peer)) {
      await _rejectHttp(
        request,
        'invalid_id',
        HttpStatus.badRequest,
        'self and peer must be 1..$maxEndpointIdLength chars of [A-Za-z0-9._:-]',
      );
      return;
    }
    if (authRequired) {
      final failure = _verifyAccessToken(request, wsQuery, self, peer);
      if (failure != null) {
        _authFailures[failure.reason] =
            (_authFailures[failure.reason] ?? 0) + 1;
        _log('relay: отклонён токен доступа (${failure.reason})');
        await _rejectHttp(
          request,
          'auth_failed',
          failure.statusCode,
          failure.message,
        );
        return;
      }
    }

    final ip = _clientIp(request);
    final totalConnections = _connections.length + _reservedConnections;
    if (totalConnections >= maxConnectionsTotal) {
      await _rejectHttp(
        request,
        'too_many_connections',
        HttpStatus.serviceUnavailable,
        'Relay is busy: too many connections',
      );
      return;
    }
    final ipConnections =
        (_connectionsByIp[ip] ?? 0) + (_reservedByIp[ip] ?? 0);
    if (ipConnections >= maxConnectionsPerIp) {
      await _rejectHttp(
        request,
        'ip_connection_limit',
        HttpStatus.tooManyRequests,
        'Too many connections from this IP',
      );
      return;
    }

    final roomKey = (<String>[self, peer]..sort()).join('|');
    final existingRoom = _rooms[roomKey];
    _RelayConnection? partner;
    if (existingRoom != null) {
      for (final item in existingRoom) {
        if (!item.closed &&
            item.inRoom &&
            item.selfId == peer &&
            item.peerId == self) {
          partner = item;
          break;
        }
      }
    }
    final predictsPartner = partner != null;
    final replacesSameIp =
        existingRoom != null &&
        existingRoom.any((item) => item.selfId == self && item.remoteIp == ip);
    final isNewRoom = existingRoom == null || existingRoom.isEmpty;
    final needRoomSlot = !predictsPartner && !replacesSameIp;
    final needNewRoomSlot = needRoomSlot && isNewRoom;
    if (needRoomSlot) {
      if (needNewRoomSlot && _rooms.length + _reservedRooms >= maxRooms) {
        await _rejectHttp(
          request,
          'too_many_rooms',
          HttpStatus.serviceUnavailable,
          'Relay is busy: too many waiting rooms',
        );
        return;
      }
      if ((_roomsByIp[ip] ?? 0) + (_reservedRoomsByIp[ip] ?? 0) >=
          maxRoomsPerIp) {
        await _rejectHttp(
          request,
          'ip_room_limit',
          HttpStatus.tooManyRequests,
          'Too many waiting rooms from this IP',
        );
        return;
      }
    }

    final pending = _reservePending(
      ip,
      roomSlot: needRoomSlot,
      newRoomSlot: needNewRoomSlot,
    );
    final _RelaySocket socket;
    try {
      socket = await _RelaySocket.accept(
        request,
        key: upgrade.key!,
        maxMessageBytes: maxFrameBytes,
        pingInterval: pingInterval > Duration.zero ? pingInterval : null,
        partialFrameTimeout: partialFrameTimeout,
      );
    } catch (_) {
      _releasePending(pending);
      _reject('upgrade_failed');
      await _failRequest(
        request,
        HttpStatus.badRequest,
        'WebSocket upgrade failed',
      );
      _maybeCompleteDrain();
      return;
    }

    try {
      if (_draining ||
          _stopping ||
          _server == null ||
          pending.epoch != _reservationEpoch) {
        _reject('draining');
        unawaited(
          socket.close(1001, 'server shutting down').catchError((_) {}),
        );
        return;
      }

      _connectionsTotal++;
      final connection = _RelayConnection(
        selfId: self,
        peerId: peer,
        roomKey: roomKey,
        remoteIp: ip,
        socket: socket,
      );
      _connections[socket] = connection;
      _allSockets.add(socket);
      _connectionsByIp[ip] = (_connectionsByIp[ip] ?? 0) + 1;

      socket.start(
        onMessage: (data) => _handleMessage(connection, data),
        onOversizedMessage: () => _handleOversizedFrame(connection),
        onFrameTimeout: () => _handleFrameTimeout(connection),
        onActivity: () => _handleSocketActivity(connection),
        onClosed: (code, reason) => _handleConnectionClosed(connection),
      );

      // Заменяем старое ожидающее соединение того же устройства в комнате.
      final roomBeforePair = _rooms[roomKey];
      if (roomBeforePair != null) {
        final replaced = roomBeforePair
            .where((item) => item.selfId == self)
            .toList(growable: false);
        for (final old in replaced) {
          _detachWaiting(old);
          unawaited(_closeSocket(old.socket, 4000, 'replaced'));
        }
      }

      final roomNow = _rooms[roomKey];
      final partnerNow = roomNow
          ?.where(
            (item) =>
                !item.closed &&
                item.inRoom &&
                item.selfId == peer &&
                item.peerId == self,
          )
          .firstOrNull;
      if (partnerNow == null) {
        final roomAfterReplace = _rooms[roomKey];
        final isNewRoomNow =
            roomAfterReplace == null || roomAfterReplace.isEmpty;
        if (isNewRoomNow && !pending.newRoomSlot && _rooms.length >= maxRooms) {
          _reject('too_many_rooms');
          unawaited(_closeSocket(socket, 1013, 'too many rooms'));
          return;
        }
        if (!pending.roomSlot && (_roomsByIp[ip] ?? 0) >= maxRoomsPerIp) {
          _reject('ip_room_limit');
          unawaited(_closeSocket(socket, 1008, 'too many rooms'));
          return;
        }
        _addWaiting(connection);
        _log('relay: ожидание партнёра');
        return;
      }
      _formPair(partnerNow, connection);
      _log('relay: пара установлена');
    } finally {
      _releasePending(pending);
      _maybeCompleteDrain();
    }
  }

  _UpgradeCheck _checkUpgrade(HttpRequest request) {
    final connection = request.headers['connection'];
    final upgrade = request.headers['upgrade'];
    final version = request.headers['sec-websocket-version'];
    final keys = request.headers['sec-websocket-key'];
    // HttpHeaders.value()/WebSocketTransformer.isUpgradeRequest() бросают
    // HttpException при дублирующихся заголовках — читаем списки значений.
    for (final values in <List<String>?>[connection, upgrade, version, keys]) {
      if (values != null && values.length > 1) {
        return const _UpgradeCheck.failed('upgrade_failed');
      }
    }
    if (request.method != 'GET' ||
        connection == null ||
        connection.isEmpty ||
        upgrade == null ||
        upgrade.isEmpty) {
      return const _UpgradeCheck.failed('upgrade_required');
    }
    final tokens = connection.single
        .split(',')
        .map((token) => token.trim().toLowerCase())
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    final upgradeTokenCount = tokens
        .where((token) => token == 'upgrade')
        .length;
    if (upgradeTokenCount == 0) {
      return const _UpgradeCheck.failed('upgrade_required');
    }
    if (upgradeTokenCount > 1) {
      return const _UpgradeCheck.failed('upgrade_failed');
    }
    if (upgrade.single.trim().toLowerCase() != 'websocket') {
      return const _UpgradeCheck.failed('upgrade_required');
    }
    if (version == null ||
        version.length != 1 ||
        version.single.trim() != '13') {
      return const _UpgradeCheck.failed('upgrade_failed');
    }
    if (keys == null || keys.length != 1) {
      return const _UpgradeCheck.failed('upgrade_failed');
    }
    final key = keys.single.trim();
    if (key.isEmpty) {
      return const _UpgradeCheck.failed('upgrade_failed');
    }
    try {
      final decoded = base64.decode(key);
      if (decoded.length != 16) {
        return const _UpgradeCheck.failed('upgrade_failed');
      }
    } catch (_) {
      return const _UpgradeCheck.failed('upgrade_failed');
    }
    return _UpgradeCheck.ok(key);
  }

  _PendingUpgrade _reservePending(
    String ip, {
    required bool roomSlot,
    required bool newRoomSlot,
  }) {
    final pending = _PendingUpgrade(
      epoch: _reservationEpoch,
      ip: ip,
      roomSlot: roomSlot,
      newRoomSlot: newRoomSlot,
    );
    _reservedConnections++;
    _reservedByIp[ip] = (_reservedByIp[ip] ?? 0) + 1;
    if (roomSlot) {
      _reservedRoomsByIp[ip] = (_reservedRoomsByIp[ip] ?? 0) + 1;
    }
    if (newRoomSlot) {
      _reservedRooms++;
    }
    return pending;
  }

  void _releasePending(_PendingUpgrade pending) {
    if (pending.released) {
      return;
    }
    pending.released = true;
    if (pending.epoch != _reservationEpoch) {
      return;
    }
    if (_reservedConnections > 0) {
      _reservedConnections--;
    }
    _decrementMap(_reservedByIp, pending.ip);
    if (pending.roomSlot) {
      _decrementMap(_reservedRoomsByIp, pending.ip);
    }
    if (pending.newRoomSlot && _reservedRooms > 0) {
      _reservedRooms--;
    }
  }

  void _addWaiting(_RelayConnection connection) {
    final now = _now();
    connection.createdAt = now;
    connection.lastActivityAt = now;
    connection.inRoom = true;
    final room = _rooms.putIfAbsent(
      connection.roomKey,
      () => <_RelayConnection>[],
    );
    room.add(connection);
    _roomsByIp[connection.remoteIp] =
        (_roomsByIp[connection.remoteIp] ?? 0) + 1;
  }

  void _detachWaiting(_RelayConnection connection) {
    if (!connection.inRoom) {
      return;
    }
    connection.inRoom = false;
    final room = _rooms[connection.roomKey];
    if (room != null) {
      room.remove(connection);
      if (room.isEmpty && identical(_rooms[connection.roomKey], room)) {
        _rooms.remove(connection.roomKey);
      }
    }
    _decrementMap(_roomsByIp, connection.remoteIp);
  }

  void _formPair(_RelayConnection waiting, _RelayConnection incoming) {
    _detachWaiting(waiting);
    final pair = _RelayPair(waiting, incoming);
    waiting.pair = pair;
    incoming.pair = pair;
    waiting.partner = incoming;
    incoming.partner = waiting;
    _pairs.add(pair);
  }

  Future<void> _closeSocket(
    _RelaySocket socket, [
    int code = 1000,
    String reason = 'peer closed',
  ]) async {
    try {
      await socket.close(code, reason);
    } catch (_) {}
  }

  void _handleSocketActivity(_RelayConnection connection) {
    if (connection.closed || !connection.inRoom) {
      return;
    }
    connection.lastActivityAt = _now();
  }

  void _handleFrameTimeout(_RelayConnection connection) {
    if (connection.closed) {
      return;
    }
    _frameTimeoutsTotal++;
    _reject('frame_timeout');
    final pair = connection.pair;
    if (pair != null) {
      _terminatePair(pair, 1008, 'frame timeout');
      return;
    }
    if (connection.inRoom) {
      _detachWaiting(connection);
    }
    unawaited(_closeSocket(connection.socket, 1008, 'frame timeout'));
  }

  void _handleMessage(_RelayConnection connection, dynamic data) {
    if (connection.closed) {
      return;
    }
    final partner = connection.partner;
    final pair = connection.pair;
    if (partner == null || pair == null) {
      if (connection.inRoom) {
        connection.lastActivityAt = _now();
      }
      return;
    }
    final length = switch (data) {
      List<int>() => data.length,
      String() => utf8.encode(data).length,
      _ => 0,
    };
    if (length > maxFrameBytes) {
      _handleOversizedFrame(connection);
      return;
    }
    final target = partner.socket;
    if (target.readyState != _RelaySocket.open) {
      return;
    }
    if (target.bufferedAmount > maxBufferedBytes) {
      _backpressureClosedTotal++;
      _reject('slow_consumer');
      _terminatePair(pair, 1013, 'slow consumer');
      return;
    }
    target.add(data);
    _framesForwarded++;
    _bytesForwarded += length;
  }

  void _handleOversizedFrame(_RelayConnection connection) {
    if (connection.closed || connection.oversizedHandled) {
      return;
    }
    connection.oversizedHandled = true;
    _reject('frame_too_large');
    final pair = connection.pair;
    if (pair != null) {
      _terminatePair(pair, 1009, 'frame too large');
      return;
    }
    _detachWaiting(connection);
    unawaited(_closeSocket(connection.socket, 1009, 'frame too large'));
  }

  void _terminatePair(_RelayPair pair, int code, String reason) {
    if (!_pairs.remove(pair)) {
      return;
    }
    for (final connection in <_RelayConnection>[pair.a, pair.b]) {
      connection.pair = null;
      connection.partner = null;
    }
    unawaited(_closeSocket(pair.a.socket, code, reason));
    unawaited(_closeSocket(pair.b.socket, code, reason));
  }

  void _handleConnectionClosed(_RelayConnection connection) {
    if (connection.closed) {
      return;
    }
    connection.closed = true;
    _allSockets.remove(connection.socket);
    _connections.remove(connection.socket);
    _decrementMap(_connectionsByIp, connection.remoteIp);
    if (connection.inRoom) {
      _detachWaiting(connection);
    }
    final pair = connection.pair;
    final partner = connection.partner;
    connection.pair = null;
    connection.partner = null;
    if (partner != null) {
      partner.pair = null;
      partner.partner = null;
    }
    if (pair != null && _pairs.remove(pair)) {
      final other = identical(pair.a, connection) ? pair.b : pair.a;
      other.pair = null;
      other.partner = null;
      if (!other.closed) {
        unawaited(_closeSocket(other.socket, 1000, 'peer closed'));
      }
    }
    _maybeCompleteDrain();
  }

  /// Закрывает ожидающие комнаты, которые бездействуют дольше [roomIdleTtl].
  ///
  /// Возвращает число истёкших комнат. Можно передать [now] для
  /// детерминированных тестов (иначе используется [clock]).
  int sweepIdleRooms([DateTime? now]) {
    final current = (now ?? _now()).toUtc();
    var expiredRooms = 0;
    for (final entry in _rooms.entries.toList(growable: false)) {
      final roomKey = entry.key;
      final expired = <_RelayConnection>[];
      for (final connection in entry.value.toList(growable: false)) {
        final last = connection.lastActivityAt ?? connection.createdAt;
        if (last == null) {
          continue;
        }
        if (current.difference(last) >= roomIdleTtl) {
          expired.add(connection);
        }
      }
      if (expired.isEmpty) {
        continue;
      }
      for (final connection in expired) {
        _detachWaiting(connection);
        unawaited(_closeSocket(connection.socket, 4001, 'idle timeout'));
      }
      if (!_rooms.containsKey(roomKey)) {
        expiredRooms++;
      }
    }
    if (expiredRooms > 0) {
      _roomsExpiredTotal += expiredRooms;
      _log('relay: истекло ожидание комнат: $expiredRooms');
    }
    return expiredRooms;
  }

  void _maybeCompleteDrain() {
    final completer = _drainCompleter;
    if (completer == null || completer.isCompleted) {
      return;
    }
    if (_connections.isEmpty &&
        _allSockets.isEmpty &&
        _reservedConnections == 0) {
      completer.complete();
    }
  }

  /// Идемпотентная плавная остановка: /readyz → 503, новые /ws → 503,
  /// ожидающие и пары закрываются кодом 1001, ожидание завершения до [grace]
  /// (по умолчанию [shutdownGracePeriod]), затем принудительное закрытие.
  Future<void> beginShutdown({Duration? grace}) {
    final existing = _shutdownFuture;
    if (existing != null) {
      return existing;
    }
    _draining = true;
    _stopping = true;
    final future = _runShutdown(grace ?? shutdownGracePeriod);
    _shutdownFuture = future;
    return future;
  }

  Future<void> _runShutdown(Duration grace) async {
    _draining = true;
    _stopping = true;
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _drainCompleter = Completer<void>();

    for (final room in _rooms.values.toList(growable: false)) {
      for (final connection in room.toList(growable: false)) {
        _detachWaiting(connection);
        unawaited(
          _closeSocket(connection.socket, 1001, 'server shutting down'),
        );
      }
    }
    for (final pair in _pairs.toList(growable: false)) {
      _terminatePair(pair, 1001, 'server shutting down');
    }
    for (final connection in _connections.values.toList(growable: false)) {
      if (!connection.closed && connection.pair == null && !connection.inRoom) {
        unawaited(
          _closeSocket(connection.socket, 1001, 'server shutting down'),
        );
      }
    }

    _maybeCompleteDrain();
    final drain = _drainCompleter;
    if (drain != null && !drain.isCompleted && grace > Duration.zero) {
      await drain.future.timeout(grace, onTimeout: () {});
    }

    for (final connection in _connections.values.toList(growable: false)) {
      connection.socket.destroy();
      _handleConnectionClosed(connection);
    }
    _connections.clear();
    _allSockets.clear();
    _rooms.clear();
    _pairs.clear();
    _connectionsByIp.clear();
    _roomsByIp.clear();
    _reservedByIp.clear();
    _reservedRoomsByIp.clear();
    // Новая эпоха: in-flight upgrade старой эпохи не должен трогать счётчики
    // и попасть в остановленный сервер.
    _reservationEpoch++;
    _reservedConnections = 0;
    _reservedRooms = 0;
    _drainCompleter = null;

    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
    _startedAt = null;
    _draining = false;
    _stopping = false;
  }

  /// Совместимая жёсткая остановка (grace = 0).
  Future<void> stop() => beginShutdown(grace: Duration.zero);
}

// ---------------------------------------------------------------------------
// Точка входа
// ---------------------------------------------------------------------------

Future<void> main(List<String> args) async {
  final result = parseRelayConfig(
    environment: Platform.environment,
    args: args,
  );
  if (result.showHelp) {
    stdout.write(relayUsage);
    return;
  }
  if (result.error != null) {
    stderr.writeln('relay: ${result.error}');
    stderr.writeln('Run with --help for usage.');
    exit(2);
  }
  final config = result.config!;
  final relay = RelayServer.fromConfig(
    config,
    onLog: (message) => stdout.writeln(message),
  );
  try {
    await relay.start();
  } catch (error) {
    stderr.writeln('relay: failed to start: $error');
    exit(1);
  }

  var shuttingDown = false;
  Future<void> handleSignal(ProcessSignal signal) async {
    if (shuttingDown) {
      stderr.writeln('relay: got $signal again, exiting immediately');
      exit(0);
    }
    shuttingDown = true;
    stdout.writeln('relay: got $signal, graceful shutdown...');
    try {
      await relay.beginShutdown();
    } catch (error) {
      stderr.writeln('relay: shutdown error: $error');
    }
    exit(0);
  }

  void watchSignal(ProcessSignal signal) {
    try {
      signal.watch().listen((event) {
        unawaited(handleSignal(event));
      });
    } catch (_) {
      // На Windows некоторые сигналы (например SIGTERM) не поддерживаются.
    }
  }

  watchSignal(ProcessSignal.sigint);
  if (!Platform.isWindows) {
    watchSignal(ProcessSignal.sigterm);
  }
  await Completer<void>().future;
}
