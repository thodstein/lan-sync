/// Ограничение скорости передачи: Token Bucket.
library;

import 'dart:async';
import 'dart:math' as math;

/// Token Bucket rate limiter с настраиваемым лимитом в байтах в секунду.
///
/// Лимит 0 (или отрицательный) означает «без ограничения».
class TokenBucketRateLimiter {
  TokenBucketRateLimiter({required int bytesPerSecond, int? burstCapacityBytes})
    : bytesPerSecond = bytesPerSecond,
      _capacity = bytesPerSecond <= 0
          ? 0
          : (burstCapacityBytes ?? bytesPerSecond).clamp(
              bytesPerSecond,
              1 << 40,
            ),
      _tokens = bytesPerSecond <= 0
          ? 0
          : math.min(
              (burstCapacityBytes ?? bytesPerSecond).toDouble(),
              math.max(4096.0, bytesPerSecond * 0.1),
            ) {
    _stopwatch.start();
  }

  /// Лимит из настроек приложения (МБ/с, 0 = без лимита).
  factory TokenBucketRateLimiter.fromMegabytesPerSecond(
    int megabytesPerSecond,
  ) {
    if (megabytesPerSecond <= 0) {
      return TokenBucketRateLimiter(bytesPerSecond: 0);
    }
    return TokenBucketRateLimiter(
      bytesPerSecond: megabytesPerSecond * 1024 * 1024,
    );
  }

  final int bytesPerSecond;
  final int _capacity;
  final Stopwatch _stopwatch = Stopwatch();
  double _tokens;
  Duration _lastRefill = Duration.zero;

  bool get isLimited => bytesPerSecond > 0;

  double get _capacityDouble => _capacity.toDouble();

  void _refill() {
    final now = _stopwatch.elapsed;
    final elapsed = now - _lastRefill;
    _lastRefill = now;
    if (elapsed <= Duration.zero) {
      return;
    }
    final added =
        elapsed.inMicroseconds *
        bytesPerSecond /
        Duration.microsecondsPerSecond;
    _tokens = math.min(_capacityDouble, _tokens + added);
  }

  /// Ожидает, пока в ведре появится достаточно токенов для [bytes] байт.
  Future<void> consume(int bytes) async {
    if (bytes <= 0 || bytesPerSecond <= 0) {
      return;
    }
    var remaining = bytes.toDouble();
    final slice = math.max(1.0, _capacityDouble * 0.25);
    while (remaining > 0) {
      _refill();
      final take = math.min(remaining, slice);
      if (_tokens >= take) {
        _tokens -= take;
        remaining -= take;
        continue;
      }
      final missing = take - _tokens;
      final waitMicros =
          (missing * Duration.microsecondsPerSecond / bytesPerSecond).ceil();
      await Future<void>.delayed(
        Duration(microseconds: math.max(1000, waitMicros)),
      );
    }
  }

  /// Сбрасывает ведро (например, при смене лимита).
  void reset() {
    _tokens = math.min(_capacityDouble, math.max(4096.0, bytesPerSecond * 0.1));
    _lastRefill = _stopwatch.elapsed;
  }
}

/// Абстракция ограничителя для тестируемости.
abstract class BandwidthLimiter {
  Future<void> consume(int bytes);
  bool get isLimited;
}

class TokenBucketBandwidthLimiterAdapter implements BandwidthLimiter {
  TokenBucketBandwidthLimiterAdapter(this._bucket);

  final TokenBucketRateLimiter _bucket;

  @override
  Future<void> consume(int bytes) => _bucket.consume(bytes);

  @override
  bool get isLimited => _bucket.isLimited;
}
