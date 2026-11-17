import 'dart:convert';

import 'package:amigos/services/e2e/signal_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> _send(
  PeerSessions from,
  IdentityKeys fromKeys,
  PublicBundle to,
  String text,
) async {
  // Round-trip through JSON like the real wire does.
  return jsonEncode(await from.encrypt(fromKeys, to, utf8.encode(text)));
}

Future<String> _recv(PeerSessions at, IdentityKeys keys, String wire) async {
  final plain = await at.decrypt(
    keys,
    Map<String, dynamic>.from(jsonDecode(wire) as Map),
  );
  return utf8.decode(plain);
}

void main() {
  late IdentityKeys alice, bob;

  setUp(() async {
    alice = await IdentityKeys.generate();
    bob = await IdentityKeys.generate();
  });

  test('bundle signature verifies, and a tampered bundle does not', () async {
    expect(await bob.publicBundle.verify(), isTrue);
    final forged = PublicBundle(
      id: bob.id,
      identityDh: bob.identityDh.public,
      identitySign: bob.signPublic,
      signedPreKey: alice.signedPreKey.public, // swapped in by an attacker
      signature: bob.signature,
    );
    expect(await forged.verify(), isFalse);
    expect(
      () => RatchetSession.initiate(alice, forged),
      throwsA(isA<E2eException>()),
    );
  });

  test('conversation in both directions, across many ratchet turns', () async {
    final a = PeerSessions(), b = PeerSessions();
    for (var round = 0; round < 6; round++) {
      for (var i = 0; i < 3; i++) {
        final w = await _send(a, alice, bob.publicBundle, 'a$round.$i');
        expect(await _recv(b, bob, w), 'a$round.$i');
      }
      for (var i = 0; i < 2; i++) {
        final w = await _send(b, bob, alice.publicBundle, 'b$round.$i');
        expect(await _recv(a, alice, w), 'b$round.$i');
      }
    }
  });

  test('messages arriving out of order or late still decrypt', () async {
    final a = PeerSessions(), b = PeerSessions();
    final w0 = await _send(a, alice, bob.publicBundle, 'zero');
    final w1 = await _send(a, alice, bob.publicBundle, 'one');
    final w2 = await _send(a, alice, bob.publicBundle, 'two');
    expect(await _recv(b, bob, w2), 'two');
    expect(await _recv(b, bob, w0), 'zero');

    // Bob replies (ratchet turns), then Alice's old message finally lands.
    final r = await _send(b, bob, alice.publicBundle, 'reply');
    expect(await _recv(a, alice, r), 'reply');
    final w3 = await _send(a, alice, bob.publicBundle, 'three');
    expect(await _recv(b, bob, w3), 'three');
    expect(await _recv(b, bob, w1), 'one');
  });

  test('a message cannot be decrypted twice (keys are deleted)', () async {
    final a = PeerSessions(), b = PeerSessions();
    final w = await _send(a, alice, bob.publicBundle, 'once');
    expect(await _recv(b, bob, w), 'once');
    expect(() => _recv(b, bob, w), throwsA(isA<E2eException>()));
  });

  test(
    'tampered ciphertext is rejected and does not break the session',
    () async {
      final a = PeerSessions(), b = PeerSessions();
      final w = await _send(a, alice, bob.publicBundle, 'hello');
      final env = Map<String, dynamic>.from(jsonDecode(w) as Map);
      final bytes = unb64(env['c'] as String);
      bytes[0] ^= 0x01;
      final bad = jsonEncode({...env, 'c': b64(bytes)});
      expect(() => _recv(b, bob, bad), throwsA(isA<E2eException>()));
      // The genuine message still works afterwards.
      expect(await _recv(b, bob, w), 'hello');
    },
  );

  test('state survives being saved and loaded between every message', () async {
    var a = PeerSessions(), b = PeerSessions();
    for (var i = 0; i < 5; i++) {
      final w = await _send(a, alice, bob.publicBundle, 'x$i');
      a = PeerSessions.deserialize(a.serialize());
      expect(await _recv(b, bob, w), 'x$i');
      b = PeerSessions.deserialize(b.serialize());
      final r = await _send(b, bob, alice.publicBundle, 'y$i');
      b = PeerSessions.deserialize(b.serialize());
      expect(await _recv(a, alice, r), 'y$i');
      a = PeerSessions.deserialize(a.serialize());
    }
    final restored = IdentityKeys.deserialize(alice.serialize());
    expect(restored.publicBundle.toJson(), alice.publicBundle.toJson());
  });

  test('both sides starting at the same time still converge', () async {
    final a = PeerSessions(), b = PeerSessions();
    final fromA = await _send(a, alice, bob.publicBundle, 'hi from a');
    final fromB = await _send(b, bob, alice.publicBundle, 'hi from b');
    expect(await _recv(b, bob, fromA), 'hi from a');
    expect(await _recv(a, alice, fromB), 'hi from b');
    for (var i = 0; i < 4; i++) {
      final w = await _send(a, alice, bob.publicBundle, 'a$i');
      expect(await _recv(b, bob, w), 'a$i');
      final r = await _send(b, bob, alice.publicBundle, 'b$i');
      expect(await _recv(a, alice, r), 'b$i');
    }
  });

  test('peer reinstalls (new keys): a new session replaces the old', () async {
    final a = PeerSessions();
    var b = PeerSessions();
    expect(
      await _recv(b, bob, await _send(a, alice, bob.publicBundle, 'before')),
      'before',
    );

    // Bob reinstalls: fresh keys, no session state.
    final bob2 = await IdentityKeys.generate();
    b = PeerSessions();
    final w = await _send(a, alice, bob2.publicBundle, 'after');
    expect(await _recv(b, bob2, w), 'after');
    final r = await _send(b, bob2, alice.publicBundle, 'got it');
    expect(await _recv(a, alice, r), 'got it');
  });

  test('someone else cannot read the message', () async {
    final a = PeerSessions(), eve = PeerSessions();
    final eveKeys = await IdentityKeys.generate();
    final w = await _send(a, alice, bob.publicBundle, 'private');
    expect(() => _recv(eve, eveKeys, w), throwsA(isA<E2eException>()));
  });

  test('payload sealing round-trips and authenticates', () async {
    final key = randomBytes(32);
    final sealed = await sealBytes(key, utf8.encode('data'), aad: [1, 2]);
    expect(utf8.decode(await openBytes(key, sealed, aad: [1, 2])), 'data');
    expect(
      () => openBytes(key, sealed, aad: [9]),
      throwsA(isA<E2eException>()),
    );
    expect(
      () => openBytes(randomBytes(32), sealed, aad: [1, 2]),
      throwsA(isA<E2eException>()),
    );
  });

  test(
    'safety number is identical on both phones and changes with keys',
    () async {
      final ab = await safetyNumber(
        alice.identityDh.public,
        bob.identityDh.public,
      );
      final ba = await safetyNumber(
        bob.identityDh.public,
        alice.identityDh.public,
      );
      expect(ab, ba);
      expect(ab.replaceAll(' ', '').length, 60);
      final other = await IdentityKeys.generate();
      expect(
        await safetyNumber(alice.identityDh.public, other.identityDh.public),
        isNot(ab),
      );
    },
  );
}
