import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// AES-CBC with PKCS7 padding, straight on pointycastle.
///
/// Used for backups and media files.
class AesCbc {
  AesCbc._();

  static final Random _random = Random.secure();

  static Uint8List randomIv() =>
      Uint8List.fromList(List<int>.generate(16, (_) => _random.nextInt(256)));

  static Uint8List encrypt(Uint8List data, Uint8List key, Uint8List iv) =>
      _run(true, data, key, iv);

  static Uint8List decrypt(Uint8List data, Uint8List key, Uint8List iv) =>
      _run(false, data, key, iv);

  static Uint8List _run(
    bool forEncryption,
    Uint8List data,
    Uint8List key,
    Uint8List iv,
  ) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    );
    cipher.init(
      forEncryption,
      PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
        ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
        null,
      ),
    );
    return cipher.process(data);
  }
}
