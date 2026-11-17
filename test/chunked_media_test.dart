import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:amigos/services/e2e/chunked_media.dart';
import 'package:amigos/services/e2e/signal_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('amc'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<Uint8List> roundTrip(Uint8List data, Uint8List key) async {
    final src = File('${dir.path}/plain')..writeAsBytesSync(data);
    final enc = File('${dir.path}/enc');
    final out = File('${dir.path}/out');
    await ChunkedMedia.seal(src, enc, key);
    expect(await ChunkedMedia.isChunked(enc), isTrue);
    await ChunkedMedia.open(enc, out, key);
    return out.readAsBytesSync();
  }

  test('large files survive the round trip', () async {
    final rnd = Random(7);
    final data = Uint8List.fromList(
      List.generate(
        ChunkedMedia.chunkSize * 2 + 12345,
        (_) => rnd.nextInt(256),
      ),
    );
    final key = randomBytes(32);
    expect(await roundTrip(data, key), data);
  });

  test('a file of exactly one chunk, and an empty one', () async {
    final key = randomBytes(32);
    final one = Uint8List(ChunkedMedia.chunkSize)..fillRange(0, 10, 3);
    expect(await roundTrip(one, key), one);
    expect(await roundTrip(Uint8List(0), key), isEmpty);
  });

  test('a cut-short file is rejected', () async {
    final key = randomBytes(32);
    final data = Uint8List(ChunkedMedia.chunkSize * 2 + 5);
    final src = File('${dir.path}/plain')..writeAsBytesSync(data);
    final enc = File('${dir.path}/enc');
    await ChunkedMedia.seal(src, enc, key);
    final bytes = enc.readAsBytesSync();
    // Drop the last chunk: the one before it was not sealed as "last".
    final cut = File('${dir.path}/cut')
      ..writeAsBytesSync(
        bytes.sublist(0, 8 + 2 * (ChunkedMedia.chunkSize + 28)),
      );
    expect(
      () => ChunkedMedia.open(cut, File('${dir.path}/out'), key),
      throwsA(anything),
    );
  });

  test('the wrong key cannot open it', () async {
    final src = File('${dir.path}/plain')..writeAsBytesSync([1, 2, 3]);
    final enc = File('${dir.path}/enc');
    await ChunkedMedia.seal(src, enc, randomBytes(32));
    expect(
      () => ChunkedMedia.open(enc, File('${dir.path}/out'), randomBytes(32)),
      throwsA(anything),
    );
  });
}
