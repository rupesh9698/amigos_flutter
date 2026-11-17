import 'dart:io';

import 'package:flutter/foundation.dart';

import 'signal_protocol.dart';

/// End-to-end encryption for large files, a piece at a time.
///
/// Small media is sealed in one go (AES-256-GCM over the whole file). That
/// needs the whole file in memory, which a phone cannot do for a 1 GB
/// document. Large files use this format instead:
///
/// ```
/// "AMC1" | chunk size (4 bytes, big-endian)
/// then per chunk:  nonce(12) | ciphertext | tag(16)
/// ```
///
/// Every chunk is AES-256-GCM with the same media key and a fresh nonce; its
/// position and whether it is the last one are bound in as associated data,
/// so chunks cannot be reordered, dropped or the file cut short unnoticed.
class ChunkedMedia {
  ChunkedMedia._();

  static const List<int> magic = [0x41, 0x4D, 0x43, 0x31]; // "AMC1"
  static const int chunkSize = 1024 * 1024;
  static const int _overhead = 12 + 16;

  /// Files at least this big are sealed in chunks. Smaller ones keep the
  /// single-piece format that every app version can open.
  static const int threshold = 20 * 1024 * 1024;

  static Uint8List _aad(int index, bool last) {
    final b = ByteData(5)
      ..setUint32(0, index)
      ..setUint8(4, last ? 1 : 0);
    return b.buffer.asUint8List();
  }

  /// Whether [file] starts with the chunked header.
  static Future<bool> isChunked(File file) async {
    final raf = await file.open();
    try {
      final head = await raf.read(4);
      return listEquals(head, magic);
    } finally {
      await raf.close();
    }
  }

  /// Encrypts [source] into [target], off the UI thread.
  static Future<void> seal(File source, File target, Uint8List key) =>
      compute(_sealJob, (source.path, target.path, key));

  /// Decrypts [source] (chunked format) into [target], off the UI thread.
  static Future<void> open(File source, File target, Uint8List key) =>
      compute(_openJob, (source.path, target.path, key));
}

Future<void> _sealJob((String, String, Uint8List) a) async {
  final input = await File(a.$1).open();
  final output = await File(a.$2).open(mode: FileMode.write);
  try {
    final length = await input.length();
    final header = ByteData(8)..setUint32(4, ChunkedMedia.chunkSize);
    final headerBytes = header.buffer.asUint8List()
      ..setRange(0, 4, ChunkedMedia.magic);
    await output.writeFrom(headerBytes);

    var index = 0;
    var done = 0;
    // An empty file still gets one (empty, final) chunk.
    do {
      final plain = await input.read(ChunkedMedia.chunkSize);
      done += plain.length;
      final last = done >= length;
      final sealed = await sealBytes(
        a.$3,
        plain,
        aad: ChunkedMedia._aad(index, last),
      );
      await output.writeFrom(sealed);
      index++;
    } while (done < length);
  } finally {
    await input.close();
    await output.close();
  }
}

Future<void> _openJob((String, String, Uint8List) a) async {
  final input = await File(a.$1).open();
  final output = await File(a.$2).open(mode: FileMode.write);
  try {
    final length = await input.length();
    final header = await input.read(8);
    if (header.length < 8 ||
        !listEquals(header.sublist(0, 4), ChunkedMedia.magic)) {
      throw const E2eException('Not a chunked media file');
    }
    final chunk = ByteData.sublistView(header).getUint32(4);
    final sealedChunk = chunk + ChunkedMedia._overhead;
    var position = 8;
    var index = 0;
    var sawLast = false;
    while (position < length) {
      final piece = await input.read(sealedChunk);
      position += piece.length;
      final last = position >= length;
      final plain = await openBytes(
        a.$3,
        piece,
        aad: ChunkedMedia._aad(index, last),
      );
      await output.writeFrom(plain);
      sawLast = last;
      index++;
    }
    if (!sawLast) throw const E2eException('Truncated media file');
  } finally {
    await input.close();
    await output.close();
  }
}
