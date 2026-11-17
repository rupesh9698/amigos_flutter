import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// End-to-end encryption core, following the Signal protocol design that
/// WhatsApp uses:
///
///  * every install owns long-term identity keys that never leave the phone;
///  * two people agree on a shared secret with **X3DH** (an asynchronous
///    Diffie-Hellman handshake that works while the other side is offline);
///  * every message is then encrypted with a fresh key from the
///    **Double Ratchet**, so stealing one key reveals neither earlier
///    messages (forward secrecy) nor, after the next reply, later ones
///    (post-compromise security).
///
/// The server only ever sees ciphertext. This file is pure Dart with no I/O,
/// so it can be unit-tested and used from any isolate.

final X25519 _x25519 = X25519();
final Ed25519 _ed25519 = Ed25519();
final Hmac _hmac = Hmac.sha256();
final AesGcm _aesGcm = AesGcm.with256bits();

String b64(List<int> bytes) => base64.encode(bytes);
Uint8List unb64(String text) => base64.decode(text);

Uint8List _concat(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final p in parts) {
    out.add(p);
  }
  return out.toBytes();
}

Future<Uint8List> _hkdf(
  List<int> ikm, {
  required List<int> salt,
  required String info,
  required int length,
}) async {
  final key = await Hkdf(
    hmac: _hmac,
    outputLength: length,
  ).deriveKey(secretKey: SecretKey(ikm), nonce: salt, info: utf8.encode(info));
  return Uint8List.fromList(await key.extractBytes());
}

Future<Uint8List> _mac(List<int> key, List<int> data) async {
  final mac = await _hmac.calculateMac(data, secretKey: SecretKey(key));
  return Uint8List.fromList(mac.bytes);
}

/// An X25519 key pair kept as raw bytes (easy to store and to move between
/// isolates).
class DhKeyPair {
  final Uint8List private;
  final Uint8List public;
  const DhKeyPair(this.private, this.public);

  static Future<DhKeyPair> generate() async {
    final pair = await _x25519.newKeyPair();
    final pub = await pair.extractPublicKey();
    return DhKeyPair(
      Uint8List.fromList(await pair.extractPrivateKeyBytes()),
      Uint8List.fromList(pub.bytes),
    );
  }

  Future<Uint8List> dh(List<int> theirPublic) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: SimpleKeyPairData(
        private,
        publicKey: SimplePublicKey(public, type: KeyPairType.x25519),
        type: KeyPairType.x25519,
      ),
      remotePublicKey: SimplePublicKey(theirPublic, type: KeyPairType.x25519),
    );
    return Uint8List.fromList(await shared.extractBytes());
  }

  Map<String, dynamic> toJson() => {'s': b64(private), 'p': b64(public)};
  factory DhKeyPair.fromJson(Map<String, dynamic> j) =>
      DhKeyPair(unb64(j['s'] as String), unb64(j['p'] as String));
}

/// What a user publishes so others can start an encrypted session with them.
class PublicBundle {
  /// Changes whenever the keys do (reinstall / new phone).
  final String id;
  final Uint8List identityDh; // X25519 identity key
  final Uint8List identitySign; // Ed25519 identity key
  final Uint8List signedPreKey; // X25519
  final Uint8List signature; // Ed25519(identityDh || signedPreKey)

  const PublicBundle({
    required this.id,
    required this.identityDh,
    required this.identitySign,
    required this.signedPreKey,
    required this.signature,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'ik': b64(identityDh),
    'sik': b64(identitySign),
    'spk': b64(signedPreKey),
    'sig': b64(signature),
  };

  static PublicBundle? tryParse(Object? raw) {
    if (raw is! Map) return null;
    try {
      return PublicBundle(
        id: raw['id'] as String,
        identityDh: unb64(raw['ik'] as String),
        identitySign: unb64(raw['sik'] as String),
        signedPreKey: unb64(raw['spk'] as String),
        signature: unb64(raw['sig'] as String),
      );
    } catch (_) {
      return null;
    }
  }

  /// True if the pre-key really was signed by this identity.
  Future<bool> verify() async {
    try {
      return await _ed25519.verify(
        _concat([identityDh, signedPreKey]),
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(identitySign, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }
}

/// This install's private keys. Generated once, stored only on the device.
class IdentityKeys {
  final String id;
  final DhKeyPair identityDh;
  final Uint8List signSeed; // Ed25519 private seed
  final Uint8List signPublic;
  final DhKeyPair signedPreKey;
  final Uint8List signature;

  const IdentityKeys({
    required this.id,
    required this.identityDh,
    required this.signSeed,
    required this.signPublic,
    required this.signedPreKey,
    required this.signature,
  });

  static Future<IdentityKeys> generate() async {
    final identityDh = await DhKeyPair.generate();
    final signedPreKey = await DhKeyPair.generate();
    final signPair = await _ed25519.newKeyPair();
    final signPublic = (await signPair.extractPublicKey()).bytes;
    final signature = await _ed25519.sign(
      _concat([identityDh.public, signedPreKey.public]),
      keyPair: signPair,
    );
    final idSource = await Sha256().hash(
      _concat([identityDh.public, signedPreKey.public]),
    );
    return IdentityKeys(
      id: b64(idSource.bytes.sublist(0, 9)),
      identityDh: identityDh,
      signSeed: Uint8List.fromList(await signPair.extractPrivateKeyBytes()),
      signPublic: Uint8List.fromList(signPublic),
      signedPreKey: signedPreKey,
      signature: Uint8List.fromList(signature.bytes),
    );
  }

  PublicBundle get publicBundle => PublicBundle(
    id: id,
    identityDh: identityDh.public,
    identitySign: signPublic,
    signedPreKey: signedPreKey.public,
    signature: signature,
  );

  String serialize() => jsonEncode({
    'id': id,
    'ik': identityDh.toJson(),
    'ss': b64(signSeed),
    'sp': b64(signPublic),
    'spk': signedPreKey.toJson(),
    'sig': b64(signature),
  });

  factory IdentityKeys.deserialize(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    return IdentityKeys(
      id: j['id'] as String,
      identityDh: DhKeyPair.fromJson(Map<String, dynamic>.from(j['ik'] as Map)),
      signSeed: unb64(j['ss'] as String),
      signPublic: unb64(j['sp'] as String),
      signedPreKey: DhKeyPair.fromJson(
        Map<String, dynamic>.from(j['spk'] as Map),
      ),
      signature: unb64(j['sig'] as String),
    );
  }
}

class E2eException implements Exception {
  final String message;
  const E2eException(this.message);
  @override
  String toString() => 'E2eException: $message';
}

/// One Double Ratchet session with one peer.
class RatchetSession {
  static const int _maxSkip = 1000;
  static const int _maxStoredSkipped = 2000;

  /// The peer bundle this session was built against.
  final String peerBundleId;
  final Uint8List peerIdentityDh;

  /// Associated data: both identity keys, initiator first.
  final Uint8List ad;

  Uint8List rootKey;
  DhKeyPair dhSelf;
  Uint8List? dhRemote;
  Uint8List? chainSend;
  Uint8List? chainRecv;
  int nSend;
  int nRecv;
  int prevSendCount;

  /// Sent with every message until the peer has answered once, so they can
  /// build the matching session however many of our first messages they miss.
  Map<String, dynamic>? pendingPreKey;

  /// Keys for messages that were skipped (arrive later / out of order).
  final Map<String, String> skipped;

  /// For sessions the peer started: the one-off handshake key it was built
  /// from. A replayed handshake must not be allowed to build a second session.
  final String? originKey;

  RatchetSession._({
    required this.peerBundleId,
    required this.peerIdentityDh,
    required this.ad,
    required this.rootKey,
    required this.dhSelf,
    required this.dhRemote,
    required this.chainSend,
    required this.chainRecv,
    required this.nSend,
    required this.nRecv,
    required this.prevSendCount,
    required this.pendingPreKey,
    required this.skipped,
    this.originKey,
  });

  // ── X3DH ───────────────────────────────────────────────────────────────────

  static Future<Uint8List> _x3dhSecret(List<Uint8List> dhOutputs) => _hkdf(
    _concat([List<int>.filled(32, 0xFF), ...dhOutputs]),
    salt: List<int>.filled(32, 0),
    info: 'Amigos_X3DH_v1',
    length: 32,
  );

  static Future<(Uint8List, Uint8List)> _kdfRoot(
    Uint8List rootKey,
    Uint8List dhOut,
  ) async {
    final out = await _hkdf(
      dhOut,
      salt: rootKey,
      info: 'Amigos_Ratchet_v1',
      length: 64,
    );
    return (out.sublist(0, 32), out.sublist(32));
  }

  /// We start the conversation (the peer may be offline).
  static Future<RatchetSession> initiate(
    IdentityKeys me,
    PublicBundle peer,
  ) async {
    if (!await peer.verify()) {
      throw const E2eException('Peer key bundle failed verification');
    }
    final ephemeral = await DhKeyPair.generate();
    final secret = await _x3dhSecret([
      await me.identityDh.dh(peer.signedPreKey),
      await ephemeral.dh(peer.identityDh),
      await ephemeral.dh(peer.signedPreKey),
    ]);

    final dhSelf = await DhKeyPair.generate();
    final (root, chain) = await _kdfRoot(
      secret,
      await dhSelf.dh(peer.signedPreKey),
    );

    return RatchetSession._(
      peerBundleId: peer.id,
      peerIdentityDh: peer.identityDh,
      ad: _concat([me.identityDh.public, peer.identityDh]),
      rootKey: root,
      dhSelf: dhSelf,
      dhRemote: peer.signedPreKey,
      chainSend: chain,
      chainRecv: null,
      nSend: 0,
      nRecv: 0,
      prevSendCount: 0,
      pendingPreKey: {
        'ik': b64(me.identityDh.public),
        'ek': b64(ephemeral.public),
        'b': peer.id, // which of the peer's bundles we used
        'f': me.id, // our own bundle id
      },
      skipped: {},
    );
  }

  /// The peer started the conversation; [preKey] came with their message.
  static Future<RatchetSession> respond(
    IdentityKeys me,
    Map<String, dynamic> preKey,
  ) async {
    if (preKey['b'] != me.id) {
      throw const E2eException('Message was encrypted for older keys');
    }
    final theirIdentity = unb64(preKey['ik'] as String);
    final theirEphemeral = unb64(preKey['ek'] as String);
    final secret = await _x3dhSecret([
      await me.signedPreKey.dh(theirIdentity),
      await me.identityDh.dh(theirEphemeral),
      await me.signedPreKey.dh(theirEphemeral),
    ]);

    return RatchetSession._(
      peerBundleId: (preKey['f'] ?? '') as String,
      peerIdentityDh: theirIdentity,
      ad: _concat([theirIdentity, me.identityDh.public]),
      rootKey: secret,
      dhSelf: me.signedPreKey,
      dhRemote: null,
      chainSend: null,
      chainRecv: null,
      nSend: 0,
      nRecv: 0,
      prevSendCount: 0,
      pendingPreKey: null,
      skipped: {},
      originKey: preKey['ek'] as String,
    );
  }

  // ── Double Ratchet ─────────────────────────────────────────────────────────

  static Future<(Uint8List, Uint8List)> _kdfChain(Uint8List chain) async =>
      (await _mac(chain, const [0x02]), await _mac(chain, const [0x01]));

  static Uint8List _headerBytes(Map<String, dynamic> header) =>
      Uint8List.fromList(
        utf8.encode('${header['dh']}|${header['pn']}|${header['n']}'),
      );

  Future<SecretBox> _seal(
    Uint8List messageKey,
    List<int> plain,
    Uint8List header,
  ) async {
    final keys = await _hkdf(
      messageKey,
      salt: List<int>.filled(32, 0),
      info: 'Amigos_Msg_v1',
      length: 44,
    );
    return _aesGcm.encrypt(
      plain,
      secretKey: SecretKey(keys.sublist(0, 32)),
      nonce: keys.sublist(32),
      aad: _concat([ad, header]),
    );
  }

  Future<Uint8List> _open(
    Uint8List messageKey,
    Uint8List cipherAndTag,
    Uint8List header,
  ) async {
    if (cipherAndTag.length < 16) throw const E2eException('Truncated');
    final keys = await _hkdf(
      messageKey,
      salt: List<int>.filled(32, 0),
      info: 'Amigos_Msg_v1',
      length: 44,
    );
    final split = cipherAndTag.length - 16;
    try {
      final plain = await _aesGcm.decrypt(
        SecretBox(
          cipherAndTag.sublist(0, split),
          nonce: keys.sublist(32),
          mac: Mac(cipherAndTag.sublist(split)),
        ),
        secretKey: SecretKey(keys.sublist(0, 32)),
        aad: _concat([ad, header]),
      );
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError {
      throw const E2eException('Authentication failed');
    }
  }

  /// Encrypts [plain]; returns the envelope to send. Mutates this session.
  Future<Map<String, dynamic>> encrypt(List<int> plain) async {
    final chain = chainSend;
    if (chain == null) {
      throw const E2eException('Session cannot send yet');
    }
    final (nextChain, messageKey) = await _kdfChain(chain);
    final header = <String, dynamic>{
      'dh': b64(dhSelf.public),
      'pn': prevSendCount,
      'n': nSend,
    };
    final box = await _seal(messageKey, plain, _headerBytes(header));
    chainSend = nextChain;
    nSend++;
    return {
      'h': header,
      'c': b64(_concat([box.cipherText, box.mac.bytes])),
      'p': ?pendingPreKey,
    };
  }

  /// Decrypts an envelope. Mutates this session only on success — callers
  /// should still work on a [clone] when trying several sessions.
  Future<Uint8List> decrypt(Map<String, dynamic> envelope) async {
    final header = Map<String, dynamic>.from(envelope['h'] as Map);
    final cipher = unb64(envelope['c'] as String);
    final headerBytes = _headerBytes(header);
    final theirDh = header['dh'] as String;
    final n = (header['n'] as num).toInt();
    final pn = (header['pn'] as num).toInt();

    // A message whose key we set aside earlier.
    final skippedKey = skipped['$theirDh|$n'];
    if (skippedKey != null) {
      final plain = await _open(unb64(skippedKey), cipher, headerBytes);
      skipped.remove('$theirDh|$n');
      return plain;
    }

    final current = dhRemote;
    if (current == null || b64(current) != theirDh) {
      // The peer moved to a new ratchet key: finish their old chain, then
      // turn the DH ratchet.
      await _skipTo(pn);
      await _dhRatchet(unb64(theirDh));
    }
    await _skipTo(n);

    final (nextChain, messageKey) = await _kdfChain(chainRecv!);
    final plain = await _open(messageKey, cipher, headerBytes);
    chainRecv = nextChain;
    nRecv++;
    // They have clearly received our first message(s).
    pendingPreKey = null;
    return plain;
  }

  Future<void> _skipTo(int until) async {
    final chain = chainRecv;
    if (chain == null) return;
    if (until - nRecv > _maxSkip) {
      throw const E2eException('Too many skipped messages');
    }
    var c = chain;
    final remote = b64(dhRemote!);
    while (nRecv < until) {
      final (next, messageKey) = await _kdfChain(c);
      skipped['$remote|$nRecv'] = b64(messageKey);
      c = next;
      nRecv++;
    }
    chainRecv = c;
    while (skipped.length > _maxStoredSkipped) {
      skipped.remove(skipped.keys.first);
    }
  }

  Future<void> _dhRatchet(Uint8List theirDh) async {
    prevSendCount = nSend;
    nSend = 0;
    nRecv = 0;
    dhRemote = theirDh;
    final (root1, recv) = await _kdfRoot(rootKey, await dhSelf.dh(theirDh));
    chainRecv = recv;
    dhSelf = await DhKeyPair.generate();
    final (root2, send) = await _kdfRoot(root1, await dhSelf.dh(theirDh));
    rootKey = root2;
    chainSend = send;
  }

  // ── Persistence ────────────────────────────────────────────────────────────

  Map<String, dynamic> toJson() => {
    'pb': peerBundleId,
    'pi': b64(peerIdentityDh),
    'ad': b64(ad),
    'rk': b64(rootKey),
    'ds': dhSelf.toJson(),
    'dr': dhRemote == null ? null : b64(dhRemote!),
    'cs': chainSend == null ? null : b64(chainSend!),
    'cr': chainRecv == null ? null : b64(chainRecv!),
    'ns': nSend,
    'nr': nRecv,
    'pn': prevSendCount,
    'pp': pendingPreKey,
    'sk': skipped,
    'ok': originKey,
  };

  factory RatchetSession.fromJson(Map<String, dynamic> j) => RatchetSession._(
    peerBundleId: j['pb'] as String,
    peerIdentityDh: unb64(j['pi'] as String),
    ad: unb64(j['ad'] as String),
    rootKey: unb64(j['rk'] as String),
    dhSelf: DhKeyPair.fromJson(Map<String, dynamic>.from(j['ds'] as Map)),
    dhRemote: j['dr'] == null ? null : unb64(j['dr'] as String),
    chainSend: j['cs'] == null ? null : unb64(j['cs'] as String),
    chainRecv: j['cr'] == null ? null : unb64(j['cr'] as String),
    nSend: (j['ns'] as num).toInt(),
    nRecv: (j['nr'] as num).toInt(),
    prevSendCount: (j['pn'] as num).toInt(),
    pendingPreKey: j['pp'] == null
        ? null
        : Map<String, dynamic>.from(j['pp'] as Map),
    skipped: Map<String, String>.from(j['sk'] as Map? ?? const {}),
    originKey: j['ok'] as String?,
  );

  RatchetSession clone() => RatchetSession.fromJson(
    jsonDecode(jsonEncode(toJson())) as Map<String, dynamic>,
  );
}

/// All sessions we hold with one peer: the one we send on, plus a few older
/// ones kept so late messages (and the "both started at once" case) still
/// decrypt.
class PeerSessions {
  static const int _maxArchived = 3;

  RatchetSession? current;
  final List<RatchetSession> archived;

  PeerSessions({this.current, List<RatchetSession>? archived})
    : archived = archived ?? [];

  String serialize() => jsonEncode({
    'c': current?.toJson(),
    'a': [for (final s in archived) s.toJson()],
  });

  factory PeerSessions.deserialize(String? text) {
    if (text == null || text.isEmpty) return PeerSessions();
    final j = jsonDecode(text) as Map<String, dynamic>;
    return PeerSessions(
      current: j['c'] == null
          ? null
          : RatchetSession.fromJson(Map<String, dynamic>.from(j['c'] as Map)),
      archived: [
        for (final s in (j['a'] as List? ?? const []))
          RatchetSession.fromJson(Map<String, dynamic>.from(s as Map)),
      ],
    );
  }

  void _promote(RatchetSession session) {
    final old = current;
    if (old != null) {
      archived.insert(0, old);
      while (archived.length > _maxArchived) {
        archived.removeLast();
      }
    }
    current = session;
  }

  /// Encrypts for the peer, starting a new session when there is none or
  /// when the peer's keys changed (reinstall / new phone).
  Future<Map<String, dynamic>> encrypt(
    IdentityKeys me,
    PublicBundle peer,
    List<int> plain,
  ) async {
    var session = current;
    if (session == null ||
        session.peerBundleId != peer.id ||
        session.chainSend == null) {
      session = await RatchetSession.initiate(me, peer);
      _promote(session);
    }
    return session.encrypt(plain);
  }

  /// Decrypts an envelope from the peer, trying every session we hold and
  /// creating one if the envelope carries a handshake.
  Future<Uint8List> decrypt(
    IdentityKeys me,
    Map<String, dynamic> envelope,
  ) async {
    final candidates = <RatchetSession>[?current, ...archived];
    for (final session in candidates) {
      final trial = session.clone();
      try {
        final plain = await trial.decrypt(envelope);
        // Commit the advanced state in place of the one we tried.
        if (identical(session, current)) {
          current = trial;
        } else {
          archived[archived.indexOf(session)] = trial;
        }
        return plain;
      } on E2eException {
        // try the next one
      } catch (_) {
        // malformed for this session — try the next one
      }
    }

    final preKey = envelope['p'];
    if (preKey is Map) {
      // We already built a session from this exact handshake and it could not
      // decrypt: this is a replay (or a duplicate), not a new conversation.
      if (candidates.any((s) => s.originKey == preKey['ek'])) {
        throw const E2eException('Message was already processed');
      }
      final session = await RatchetSession.respond(
        me,
        Map<String, dynamic>.from(preKey),
      );
      final plain = await session.decrypt(envelope);
      _promote(session);
      return plain;
    }
    throw const E2eException('No session could decrypt this message');
  }
}

// ── Payload and media encryption (one random key per message / file) ─────────

Uint8List randomBytes(int length) =>
    Uint8List.fromList(SecretKeyData.random(length: length).bytes);

/// AES-256-GCM: returns nonce(12) || ciphertext || tag(16).
Future<Uint8List> sealBytes(
  List<int> key,
  List<int> plain, {
  List<int> aad = const [],
}) async {
  final nonce = randomBytes(12);
  final box = await _aesGcm.encrypt(
    plain,
    secretKey: SecretKey(key),
    nonce: nonce,
    aad: aad,
  );
  return _concat([nonce, box.cipherText, box.mac.bytes]);
}

Future<Uint8List> openBytes(
  List<int> key,
  Uint8List sealed, {
  List<int> aad = const [],
}) async {
  if (sealed.length < 28) throw const E2eException('Truncated');
  try {
    final plain = await _aesGcm.decrypt(
      SecretBox(
        sealed.sublist(12, sealed.length - 16),
        nonce: sealed.sublist(0, 12),
        mac: Mac(sealed.sublist(sealed.length - 16)),
      ),
      secretKey: SecretKey(key),
      aad: aad,
    );
    return Uint8List.fromList(plain);
  } on SecretBoxAuthenticationError {
    throw const E2eException('Authentication failed');
  }
}

/// The 60-digit "security code" two people can compare to be sure nobody is
/// sitting in the middle. Same value on both phones.
Future<String> safetyNumber(List<int> identityA, List<int> identityB) async {
  final a = b64(identityA), b = b64(identityB);
  final ordered = a.compareTo(b) <= 0
      ? [identityA, identityB]
      : [identityB, identityA];
  var digest = _concat(ordered);
  for (var i = 0; i < 1000; i++) {
    digest = Uint8List.fromList((await Sha512().hash(digest)).bytes);
  }
  final groups = <String>[];
  for (var i = 0; i < 12; i++) {
    var value = 0;
    for (var k = 0; k < 5; k++) {
      value = (value << 8) | digest[i * 5 + k];
    }
    groups.add((value % 100000).toString().padLeft(5, '0'));
  }
  return groups.join(' ');
}
