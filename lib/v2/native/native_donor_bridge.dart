/// FFI-мост к нативной библиотеке `lansync_native` (Rust cdylib), собранной
/// на донорских open-source крейтах: `arboard` (буфер обмена),
/// `sysinfo` (телеметрия), `notify` (горячие папки), `self_replace`
/// (атомарная замена бинарника).
///
/// Библиотека собирается `cargo build --release -p lansync-native` и
/// упаковывается рядом с исполняемым файлом Windows (`lansync_native.dll`).
/// На платформах без собранной библиотеки мост возвращает `null` из
/// [tryOpen], и вызывающий код использует Dart-реализацию — без имитации.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _VersionNative = Pointer<Utf8> Function();
typedef _VersionDart = Pointer<Utf8> Function();

typedef _BufferCallNative = IntPtr Function(Pointer<Utf8>, IntPtr);
typedef _BufferCallDart = int Function(Pointer<Utf8>, int);

typedef _ClipboardWriteNative = Int32 Function(Pointer<Uint8>, IntPtr);
typedef _ClipboardWriteDart = int Function(Pointer<Uint8>, int);

/// Снимок телеметрии от Rust `sysinfo`-адаптера.
class NativeTelemetry {
  const NativeTelemetry({
    required this.cpuUsagePercent,
    required this.memoryTotalBytes,
    required this.memoryUsedBytes,
    required this.memoryUsedPercent,
    required this.diskFreeBytes,
    required this.diskTotalBytes,
    required this.diskFreePercent,
    required this.processCount,
  });

  final double cpuUsagePercent;
  final int memoryTotalBytes;
  final int memoryUsedBytes;
  final double memoryUsedPercent;
  final int diskFreeBytes;
  final int diskTotalBytes;
  final double diskFreePercent;
  final int processCount;

  factory NativeTelemetry.fromJson(Map<String, dynamic> json) {
    double asDouble(Object? value) =>
        value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
    int asInt(Object? value) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    return NativeTelemetry(
      cpuUsagePercent: asDouble(json['cpu_usage_percent']),
      memoryTotalBytes: asInt(json['memory_total_bytes']),
      memoryUsedBytes: asInt(json['memory_used_bytes']),
      memoryUsedPercent: asDouble(json['memory_used_percent']),
      diskFreeBytes: asInt(json['disk_free_bytes']),
      diskTotalBytes: asInt(json['disk_total_bytes']),
      diskFreePercent: asDouble(json['disk_free_percent']),
      processCount: asInt(json['process_count']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'cpu_usage_percent': cpuUsagePercent,
    'memory_total_bytes': memoryTotalBytes,
    'memory_used_bytes': memoryUsedBytes,
    'memory_used_percent': memoryUsedPercent,
    'disk_free_bytes': diskFreeBytes,
    'disk_total_bytes': diskTotalBytes,
    'disk_free_percent': diskFreePercent,
    'process_count': processCount,
  };
}

/// Обёртка над C ABI `lansync_native`.
class NativeDonorBridge {
  NativeDonorBridge._(DynamicLibrary library)
    : _version = library.lookupFunction<_VersionNative, _VersionDart>(
        'lansync_native_version',
      ),
      _telemetry = library.lookupFunction<_BufferCallNative, _BufferCallDart>(
        'lansync_native_telemetry_json',
      ),
      _clipboardRead = library
          .lookupFunction<_BufferCallNative, _BufferCallDart>(
            'lansync_native_clipboard_read',
          ),
      _clipboardWrite = library
          .lookupFunction<_ClipboardWriteNative, _ClipboardWriteDart>(
            'lansync_native_clipboard_write',
          );

  final _VersionDart _version;
  final _BufferCallDart _telemetry;
  final _BufferCallDart _clipboardRead;
  final _ClipboardWriteDart _clipboardWrite;

  static const int _initialBufferBytes = 16 * 1024;
  static const int _maxBufferBytes = 16 * 1024 * 1024;

  /// Открывает библиотеку из стандартных мест; `null` — библиотека не собрана.
  static NativeDonorBridge? tryOpen({
    List<String>? searchPaths,
    DynamicLibrary? libraryOverride,
  }) {
    if (libraryOverride != null) {
      try {
        return NativeDonorBridge._(libraryOverride);
      } catch (_) {
        return null;
      }
    }
    for (final path in searchPaths ?? defaultSearchPaths()) {
      try {
        // Android: системный загрузчик находит .so в lib/<abi>/ APK по имени
        // (jniLibs), поэтому для голого имени проверка File не нужна.
        final isBareName = !path.contains('/') && !path.contains('\\');
        if (!isBareName) {
          final file = File(path);
          if (!file.existsSync()) {
            continue;
          }
          return NativeDonorBridge._(DynamicLibrary.open(file.absolute.path));
        }
        return NativeDonorBridge._(DynamicLibrary.open(path));
      } catch (_) {
        // Пробуем следующее место; ошибка загрузки не должна ронять приложение.
      }
    }
    return null;
  }

  /// Стандартные места поиска нативной библиотеки (для диагностики/тестов).
  static List<String> defaultSearchPaths() => _defaultSearchPaths();

  static List<String> _defaultSearchPaths() {
    if (Platform.isAndroid) {
      // Библиотека упаковывается в APK (src/main/jniLibs/<abi>/liblansync_native.so).
      return const <String>['liblansync_native.so'];
    }
    final separator = Platform.pathSeparator;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final cwd = Directory.current.path;
    if (Platform.isWindows) {
      return <String>[
        '$exeDir${separator}lansync_native.dll',
        '$cwd${separator}rust${separator}target${separator}release${separator}lansync_native.dll',
        '$cwd${separator}rust${separator}target${separator}debug${separator}lansync_native.dll',
      ];
    }
    return <String>[
      '$exeDir${separator}liblansync_native.so',
      '$cwd${separator}rust${separator}target${separator}release${separator}liblansync_native.so',
      '$cwd${separator}rust${separator}target${separator}debug${separator}liblansync_native.so',
    ];
  }

  /// Версия нативной библиотеки (например, `lansync-native/1.0.0`).
  String get version => _version().toDartString();

  String _readBuffer(int Function(Pointer<Utf8>, int) call) {
    var capacity = _initialBufferBytes;
    while (capacity <= _maxBufferBytes) {
      final buffer = calloc<Uint8>(capacity + 1).cast<Utf8>();
      try {
        final result = call(buffer, capacity);
        if (result >= 0) {
          return utf8.decode(
            buffer.cast<Uint8>().asTypedList(result),
            allowMalformed: false,
          );
        }
        final needed = -result - 1;
        if (needed <= capacity || needed > _maxBufferBytes) {
          throw StateError('Нативный вызов вернул ошибку ($result)');
        }
        capacity = needed;
      } finally {
        calloc.free(buffer);
      }
    }
    throw StateError('Превышен лимит буфера нативного моста');
  }

  /// Телеметрия CPU/RAM/дисков/процессов из Rust `sysinfo`.
  NativeTelemetry? telemetry() {
    try {
      final json = _readBuffer(_telemetry);
      final decoded = jsonDecode(json);
      if (decoded is Map) {
        return NativeTelemetry.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Чтение системного буфера обмена через Rust `arboard`.
  String? readClipboardText() {
    try {
      return _readBuffer(_clipboardRead);
    } catch (_) {
      return null;
    }
  }

  /// Запись системного буфера обмена через Rust `arboard`.
  bool writeClipboardText(String text) {
    if (text.isEmpty || utf8.encode(text).length > _maxBufferBytes) {
      return false;
    }
    final bytes = utf8.encode(text);
    final pointer = calloc<Uint8>(bytes.length);
    try {
      pointer.asTypedList(bytes.length).setAll(0, bytes);
      return _clipboardWrite(pointer, bytes.length) == 0;
    } catch (_) {
      return false;
    } finally {
      calloc.free(pointer);
    }
  }
}
