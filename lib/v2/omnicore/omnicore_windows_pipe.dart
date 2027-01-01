/// Windows named-pipe транспорт `OmniCoreHostService` через `dart:ffi`.
///
/// `CreateFileW` открывает `\\.\pipe\OmniCoreHost_v1` в синхронном режиме.
/// Синхронный handle Windows сериализует операции, поэтому вместо блокирующего
/// `ReadFile` транспорт опрашивает `PeekNamedPipe` (таймер 3 мс) и читает
/// `ReadFile` только при наличии готовых байтов; запись `WriteFile` идёт из
/// того же изолята — взаимная блокировка чтения/записи исключена.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:omnicore_sdk/omnicore_sdk.dart';

import 'omnicore_ipc_client.dart';

// --- Kernel32 FFI bindings -------------------------------------------------

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Utf16> lpFileName,
  Uint32 dwDesiredAccess,
  Uint32 dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  Uint32 dwCreationDisposition,
  Uint32 dwFlagsAndAttributes,
  IntPtr hTemplateFile,
);
typedef _CreateFileWDart = int Function(
  Pointer<Utf16> lpFileName,
  int dwDesiredAccess,
  int dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  int dwCreationDisposition,
  int dwFlagsAndAttributes,
  int hTemplateFile,
);

typedef _ReadFileNative = Int32 Function(
  IntPtr hFile,
  Pointer<Uint8> lpBuffer,
  Uint32 nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);
typedef _ReadFileDart = int Function(
  int hFile,
  Pointer<Uint8> lpBuffer,
  int nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);

typedef _PeekNamedPipeNative = Int32 Function(
  IntPtr hNamedPipe,
  Pointer<Void> lpBuffer,
  Uint32 nBufferSize,
  Pointer<Uint32> lpBytesRead,
  Pointer<Uint32> lpTotalBytesAvail,
  Pointer<Uint32> lpBytesLeftThisMessage,
);
typedef _PeekNamedPipeDart = int Function(
  int hNamedPipe,
  Pointer<Void> lpBuffer,
  int nBufferSize,
  Pointer<Uint32> lpBytesRead,
  Pointer<Uint32> lpTotalBytesAvail,
  Pointer<Uint32> lpBytesLeftThisMessage,
);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

const int _genericRead = 0x80000000;
const int _genericWrite = 0x40000000;
const int _openExisting = 3;
const int _invalidHandle = -1;
const int _readChunkBytes = 16 * 1024;
const Duration _pollInterval = Duration(milliseconds: 3);

class _Kernel32 {
  _Kernel32._();

  static final DynamicLibrary _lib = DynamicLibrary.open('kernel32.dll');

  static final _CreateFileWDart createFileW = _lib
      .lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');

  static final _ReadFileDart readFile = _lib
      .lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');

  static final _ReadFileDart writeFile = _lib
      .lookupFunction<_ReadFileNative, _ReadFileDart>('WriteFile');

  static final _PeekNamedPipeDart peekNamedPipe = _lib
      .lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
        'PeekNamedPipe',
      );

  static final _CloseHandleDart closeHandle = _lib
      .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');

  static final _GetLastErrorDart getLastError = _lib
      .lookupFunction<_GetLastErrorNative, _GetLastErrorDart>('GetLastError');
}

/// Транспорт named pipe Windows для JSON-RPC клиента `OmniCoreHostService`.
class OmniCoreWindowsPipeTransport implements OmniCoreIpcTransport {
  OmniCoreWindowsPipeTransport({this.pipeName = OmniCoreContractV1.pipeName});

  final String pipeName;
  final StreamController<List<int>> _incoming =
      StreamController<List<int>>.broadcast();

  int _handle = 0;
  Timer? _pollTimer;
  Pointer<Uint8> _readBuffer = nullptr;
  Pointer<Uint32> _readCounter = nullptr;
  Pointer<Uint32> _peekAvailable = nullptr;
  bool _connected = false;
  bool _closed = false;

  @override
  Stream<List<int>> get incoming => _incoming.stream;

  @override
  bool get isConnected => _connected && !_closed;

  @override
  Future<void> connect() async {
    if (_closed) {
      throw const OmniCoreTransportException('Транспорт уже закрыт');
    }
    if (_connected) {
      return;
    }
    if (!Platform.isWindows) {
      throw const OmniCoreTransportException(
        'OmniCore named pipe доступен только на Windows',
      );
    }
    final pathPtr = pipeName.toNativeUtf16();
    try {
      final handle = _Kernel32.createFileW(
        pathPtr,
        _genericRead | _genericWrite,
        0,
        nullptr,
        _openExisting,
        0,
        0,
      );
      if (handle == _invalidHandle) {
        final errorCode = _Kernel32.getLastError();
        throw OmniCoreTransportException(
          'Не удалось подключиться к $pipeName (Windows error $errorCode)',
        );
      }
      _handle = handle;
    } finally {
      calloc.free(pathPtr);
    }
    _readBuffer = calloc<Uint8>(_readChunkBytes);
    _readCounter = calloc<Uint32>(1);
    _peekAvailable = calloc<Uint32>(1);
    _connected = true;
    _pollTimer = Timer.periodic(_pollInterval, (_) => _pollOnce());
  }

  void _pollOnce() {
    if (!isConnected || _handle == 0) {
      return;
    }
    try {
      while (true) {
        final peek = _Kernel32.peekNamedPipe(
          _handle,
          nullptr,
          0,
          nullptr,
          _peekAvailable,
          nullptr,
        );
        if (peek == 0) {
          _markDisconnected(
            OmniCoreTransportException(
              'Named pipe закрыт (Windows error ${_Kernel32.getLastError()})',
            ),
          );
          return;
        }
        final available = _peekAvailable.value;
        if (available <= 0) {
          return;
        }
        final toRead = available < _readChunkBytes
            ? available
            : _readChunkBytes;
        final ok = _Kernel32.readFile(
          _handle,
          _readBuffer,
          toRead,
          _readCounter,
          nullptr,
        );
        if (ok == 0) {
          _markDisconnected(
            OmniCoreTransportException(
              'ReadFile не выполнен (Windows error ${_Kernel32.getLastError()})',
            ),
          );
          return;
        }
        final count = _readCounter.value;
        if (count <= 0) {
          return;
        }
        final chunk = Uint8List.fromList(_readBuffer.asTypedList(count));
        if (!_incoming.isClosed) {
          _incoming.add(chunk);
        }
        if (count < toRead) {
          return;
        }
      }
    } catch (error) {
      _markDisconnected(
        OmniCoreTransportException('Ошибка чтения pipe: $error'),
      );
    }
  }

  void _markDisconnected(Object error) {
    _connected = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_incoming.isClosed) {
      _incoming.addError(error);
    }
  }

  @override
  Future<void> send(List<int> frame) async {
    if (!isConnected || _handle == 0) {
      throw const OmniCoreTransportException('Нет соединения с OmniCore IPC');
    }
    if (frame.isEmpty) {
      throw const OmniCoreTransportException('Пустой кадр недопустим');
    }
    final buffer = calloc<Uint8>(frame.length);
    final written = calloc<Uint32>(1);
    try {
      buffer.asTypedList(frame.length).setAll(0, frame);
      final ok = _Kernel32.writeFile(
        _handle,
        buffer,
        frame.length,
        written,
        nullptr,
      );
      if (ok == 0 || written.value != frame.length) {
        final code = _Kernel32.getLastError();
        throw OmniCoreTransportException(
          'WriteFile не выполнен (Windows error $code, '
          'записано ${written.value} из ${frame.length})',
        );
      }
    } finally {
      calloc.free(buffer);
      calloc.free(written);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _connected = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    final handle = _handle;
    _handle = 0;
    if (handle != 0) {
      try {
        _Kernel32.closeHandle(handle);
      } catch (_) {
        // Handle мог быть уже закрыт системой.
      }
    }
    final readBuffer = _readBuffer;
    if (readBuffer != nullptr) {
      calloc.free(readBuffer);
      _readBuffer = nullptr;
    }
    final readCounter = _readCounter;
    if (readCounter != nullptr) {
      calloc.free(readCounter);
      _readCounter = nullptr;
    }
    final peekAvailable = _peekAvailable;
    if (peekAvailable != nullptr) {
      calloc.free(peekAvailable);
      _peekAvailable = nullptr;
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Фабрика Windows-транспорта для [OmniCoreIpcClient] / резолвера режима.
OmniCoreTransportFactory windowsPipeTransportFactory({
  String pipeName = OmniCoreContractV1.pipeName,
}) {
  return () => OmniCoreWindowsPipeTransport(pipeName: pipeName);
}
