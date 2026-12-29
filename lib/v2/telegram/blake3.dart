/// Компактная чистая Dart-реализация BLAKE3-256 (стандартный хеш, без keyed/
/// derive-режимов). Используется для целостности чанков Telegram-моста.
library;

import 'dart:typed_data';

const int _blockLen = 64;
const int _chunkLen = 1024;

const int _flagChunkStart = 1 << 0;
const int _flagChunkEnd = 1 << 1;
const int _flagParent = 1 << 2;
const int _flagRoot = 1 << 3;

const List<int> _iv = <int>[
  0x6A09E667,
  0xBB67AE85,
  0x3C6EF372,
  0xA54FF53A,
  0x510E527F,
  0x9B05688C,
  0x1F83D9AB,
  0x5BE0CD19,
];

const List<int> _msgPermutation = <int>[
  2,
  6,
  3,
  10,
  7,
  0,
  4,
  13,
  1,
  11,
  12,
  5,
  9,
  14,
  15,
  8,
];

int _rotr(int value, int shift) =>
    ((value >> shift) | (value << (32 - shift))) & 0xffffffff;

void _g(Uint32List state, int a, int b, int c, int d, int mx, int my) {
  state[a] = (state[a] + state[b] + mx) & 0xffffffff;
  state[d] = _rotr(state[d] ^ state[a], 16);
  state[c] = (state[c] + state[d]) & 0xffffffff;
  state[b] = _rotr(state[b] ^ state[c], 12);
  state[a] = (state[a] + state[b] + my) & 0xffffffff;
  state[d] = _rotr(state[d] ^ state[a], 8);
  state[c] = (state[c] + state[d]) & 0xffffffff;
  state[b] = _rotr(state[b] ^ state[c], 7);
}

Uint32List _wordsFromBytes(List<int> bytes) {
  final words = Uint32List(16);
  final length = bytes.length < 64 ? bytes.length : 64;
  for (var i = 0; i < length; i++) {
    words[i >> 2] |= (bytes[i] & 0xff) << ((i & 3) * 8);
  }
  return words;
}

Uint32List _compress(
  Uint32List cv,
  Uint32List blockWords,
  int counter,
  int blockLength,
  int flags,
) {
  final state = Uint32List(16);
  state[0] = cv[0];
  state[1] = cv[1];
  state[2] = cv[2];
  state[3] = cv[3];
  state[4] = cv[4];
  state[5] = cv[5];
  state[6] = cv[6];
  state[7] = cv[7];
  state[8] = _iv[0];
  state[9] = _iv[1];
  state[10] = _iv[2];
  state[11] = _iv[3];
  state[12] = counter & 0xffffffff;
  state[13] = (counter >> 32) & 0xffffffff;
  state[14] = blockLength & 0xffffffff;
  state[15] = flags & 0xffffffff;

  final m = Uint32List.fromList(blockWords);
  final permuted = Uint32List(16);
  for (var round = 0; round < 7; round++) {
    _g(state, 0, 4, 8, 12, m[0], m[1]);
    _g(state, 1, 5, 9, 13, m[2], m[3]);
    _g(state, 2, 6, 10, 14, m[4], m[5]);
    _g(state, 3, 7, 11, 15, m[6], m[7]);
    _g(state, 0, 5, 10, 15, m[8], m[9]);
    _g(state, 1, 6, 11, 12, m[10], m[11]);
    _g(state, 2, 7, 8, 13, m[12], m[13]);
    _g(state, 3, 4, 9, 14, m[14], m[15]);
    if (round < 6) {
      for (var i = 0; i < 16; i++) {
        permuted[i] = m[_msgPermutation[i]];
      }
      m.setAll(0, permuted);
    }
  }

  final output = Uint32List(16);
  for (var i = 0; i < 8; i++) {
    output[i] = state[i] ^ state[i + 8];
    output[i + 8] = state[i + 8] ^ cv[i];
  }
  return output;
}

class _Output {
  _Output({
    required this.inputCv,
    required this.blockWords,
    required this.counter,
    required this.blockLen,
    required this.flags,
  });

  final Uint32List inputCv;
  final Uint32List blockWords;
  final int counter;
  final int blockLen;
  final int flags;

  Uint32List chainingValue() {
    final words = _compress(inputCv, blockWords, counter, blockLen, flags);
    return Uint32List.fromList(words.sublist(0, 8));
  }

  Uint8List rootOutputBytes(int length) {
    final out = Uint8List(length);
    var outputBlockCounter = 0;
    var offset = 0;
    final block = Uint8List(64);
    final view = ByteData.sublistView(block);
    while (offset < length) {
      final words = _compress(
        inputCv,
        blockWords,
        outputBlockCounter,
        blockLen,
        flags | _flagRoot,
      );
      for (var i = 0; i < 16; i++) {
        view.setUint32(i * 4, words[i], Endian.little);
      }
      final remaining = length - offset;
      final take = remaining < 64 ? remaining : 64;
      out.setRange(offset, offset + take, block);
      offset += take;
      outputBlockCounter++;
    }
    return out;
  }
}

class _ChunkState {
  _ChunkState({required this.chunkCounter})
    : cv = Uint32List.fromList(_iv),
      block = Uint8List(_blockLen);

  Uint32List cv;
  int chunkCounter;
  final Uint8List block;
  int blockLen = 0;
  int blocksCompressed = 0;

  int get length => _blockLen * blocksCompressed + blockLen;

  int get _startFlag => blocksCompressed == 0 ? _flagChunkStart : 0;

  void update(Uint8List input, int start, int end) {
    var position = start;
    while (position < end) {
      if (blockLen == _blockLen) {
        final words = _wordsFromBytes(block);
        final output = _Output(
          inputCv: Uint32List.fromList(cv),
          blockWords: words,
          counter: chunkCounter,
          blockLen: blockLen,
          // Промежуточный блок чанка: CHUNK_END ставится только последнему.
          flags: _startFlag,
        );
        cv = output.chainingValue();
        blocksCompressed++;
        block.fillRange(0, _blockLen, 0);
        blockLen = 0;
      }
      final want = _blockLen - blockLen;
      final remaining = end - position;
      final take = want < remaining ? want : remaining;
      block.setRange(blockLen, blockLen + take, input, position);
      blockLen += take;
      position += take;
    }
  }

  _Output output() {
    return _Output(
      inputCv: Uint32List.fromList(cv),
      blockWords: _wordsFromBytes(block),
      counter: chunkCounter,
      blockLen: blockLen,
      flags: _startFlag | _flagChunkEnd,
    );
  }
}

_Output _parentOutput(Uint32List leftCv, Uint32List rightCv) {
  final blockWords = Uint32List(16);
  blockWords.setRange(0, 8, leftCv);
  blockWords.setRange(8, 16, rightCv);
  return _Output(
    inputCv: Uint32List.fromList(_iv),
    blockWords: blockWords,
    counter: 0,
    blockLen: _blockLen,
    flags: _flagParent,
  );
}

Uint32List _parentCv(Uint32List leftCv, Uint32List rightCv) =>
    _parentOutput(leftCv, rightCv).chainingValue();

/// Инкрементальное хеширование BLAKE3-256.
class Blake3Hasher {
  _ChunkState _chunk = _ChunkState(chunkCounter: 0);
  final List<Uint32List> _cvStack = <Uint32List>[];
  int _chunkCounter = 0;

  /// Добавляет данные (можно вызывать многократно).
  void update(List<int> data) {
    if (data.isEmpty) {
      return;
    }
    final input = data is Uint8List ? data : Uint8List.fromList(data);
    var position = 0;
    while (position < input.length) {
      if (_chunk.length == _chunkLen) {
        final chunkCv = _chunk.output().chainingValue();
        _addChunkCv(chunkCv, _chunkCounter + 1);
        _chunkCounter++;
        _chunk = _ChunkState(chunkCounter: _chunkCounter);
      }
      final want = _chunkLen - _chunk.length;
      final remaining = input.length - position;
      final take = want < remaining ? want : remaining;
      _chunk.update(input, position, position + take);
      position += take;
    }
  }

  void _addChunkCv(Uint32List newCv, int totalChunks) {
    var cv = newCv;
    var total = totalChunks;
    while (total & 1 == 0) {
      final left = _cvStack.removeLast();
      cv = _parentCv(left, cv);
      total >>= 1;
    }
    _cvStack.add(cv);
  }

  /// Возвращает BLAKE3-дайджест (по умолчанию 32 байта).
  Uint8List digest([int length = 32]) {
    if (length < 1 || length > 1024) {
      throw ArgumentError.value(length, 'length', 'допустимо 1..1024');
    }
    var output = _chunk.output();
    var remaining = _cvStack.length;
    while (remaining > 0) {
      remaining--;
      output = _parentOutput(_cvStack[remaining], output.chainingValue());
    }
    return output.rootOutputBytes(length);
  }
}

/// BLAKE3-256 от массива байт.
Uint8List blake3Bytes(List<int> data) {
  final hasher = Blake3Hasher();
  hasher.update(data);
  return hasher.digest(32);
}

/// BLAKE3-256 в hex (нижний регистр).
String blake3Hex(List<int> data) => bytesToHex(blake3Bytes(data));

/// Байты в hex (нижний регистр).
String bytesToHex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Разбор hex-строки (регистр не важен); нечётная длина/невалидные символы —
/// [FormatException].
Uint8List hexToBytes(String hex) {
  if (hex.length.isOdd) {
    throw const FormatException('Hex-строка должна иметь чётную длину');
  }
  final result = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < result.length; i++) {
    final byte = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) {
      throw FormatException('Некорректный hex на позиции ${i * 2}');
    }
    result[i] = byte;
  }
  return result;
}
