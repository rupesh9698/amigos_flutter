import 'package:flutter/foundation.dart';

import 'aes_cbc.dart';
import 'e2e/e2e_service.dart';

// Heavy crypto, run off the UI thread.
//
// These go through `compute` with top-level functions on purpose. A closure
// handed straight to `Isolate.run` carries along every variable its
// surrounding method keeps for other closures (progress callbacks, widgets…),
// and the isolate then refuses to start because those cannot be sent.

Future<Uint8List> sealMediaInBackground(Uint8List key, Uint8List bytes) =>
    compute(_sealMedia, (key, bytes));

Future<Uint8List> openMediaInBackground(Uint8List key, Uint8List sealed) =>
    compute(_openMedia, (key, sealed));

/// AES-CBC with a fresh IV; returns `iv | ciphertext`.
Future<Uint8List> aesSealInBackground(Uint8List plain, Uint8List key) =>
    compute(_aesSeal, (plain, key, AesCbc.randomIv()));

/// Reverses [aesSealInBackground].
Future<Uint8List> aesOpenInBackground(Uint8List sealed, Uint8List key) =>
    compute(_aesOpen, (sealed, key));

Future<Uint8List> _sealMedia((Uint8List, Uint8List) a) =>
    E2eService.sealMedia(a.$1, a.$2);

Future<Uint8List> _openMedia((Uint8List, Uint8List) a) =>
    E2eService.openMedia(a.$1, a.$2);

Uint8List _aesSeal((Uint8List, Uint8List, Uint8List) a) =>
    Uint8List.fromList([...a.$3, ...AesCbc.encrypt(a.$1, a.$2, a.$3)]);

Uint8List _aesOpen((Uint8List, Uint8List) a) => Uint8List.fromList(
  AesCbc.decrypt(a.$1.sublist(16), a.$2, a.$1.sublist(0, 16)),
);
