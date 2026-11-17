import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../local_db.dart';
import 'signal_protocol.dart';

/// What a message looks like once it has been sealed for its recipients.
class SealedMessage {
  /// AES-256-GCM ciphertext of the message payload.
  final String body;

  /// The payload key, wrapped separately for each recipient with that
  /// recipient's Double Ratchet session.
  final Map<String, String> keys;

  /// Recipients who have not published encryption keys yet.
  final List<String> withoutKeys;

  const SealedMessage(this.body, this.keys, this.withoutKeys);
}

/// Owns this install's identity keys and the per-peer sessions, and turns
/// message payloads into ciphertext (and back).
///
/// Private keys and session state live only in the on-device database; the
/// only thing uploaded is the public key bundle on the user's profile.
class E2eService {
  E2eService._();
  static final E2eService instance = E2eService._();

  static const String _identityKey = 'e2e_identity_v1';
  static const String _publishedKey = 'e2e_published_id';
  static const Duration _bundleTtl = Duration(minutes: 2);

  final LocalDb _db = LocalDb.instance;
  final FirebaseFirestore _fs = FirebaseFirestore.instance;

  IdentityKeys? _identity;
  String? _identityUid;
  Future<IdentityKeys>? _flight;

  final Map<String, PublicBundle?> _bundles = {};
  final Map<String, DateTime> _bundleAt = {};

  void reset() {
    _identity = null;
    _identityUid = null;
    _bundles.clear();
    _bundleAt.clear();
  }

  // ── My keys ────────────────────────────────────────────────────────────────

  /// Loads (or, on first run, creates) this install's keys and makes sure the
  /// public half is published. The database of [uid] must be open.
  Future<IdentityKeys> identity(String uid) {
    final cached = _identity;
    if (cached != null && _identityUid == uid) return Future.value(cached);
    return _flight ??= _loadIdentity(uid).whenComplete(() => _flight = null);
  }

  Future<IdentityKeys> _loadIdentity(String uid) async {
    IdentityKeys keys;
    final stored = await _db.getValue(_identityKey);
    if (stored != null) {
      keys = IdentityKeys.deserialize(stored);
    } else {
      keys = await IdentityKeys.generate();
      await _db.setValue(_identityKey, keys.serialize());
    }
    _identity = keys;
    _identityUid = uid;

    if (await _db.getValue(_publishedKey) != keys.id) {
      try {
        await _fs.collection('users').doc(uid).set({
          'e2e': keys.publicBundle.toJson(),
        }, SetOptions(merge: true));
        await _db.setValue(_publishedKey, keys.id);
      } catch (e) {
        debugPrint('publishing encryption keys failed (will retry): $e');
      }
    }
    return keys;
  }

  // ── Other people's public keys ─────────────────────────────────────────────

  /// Feed in a bundle seen on a live profile stream (free and always fresh).
  void prime(String uid, Object? rawBundle) {
    _bundles[uid] = PublicBundle.tryParse(rawBundle);
    _bundleAt[uid] = DateTime.now();
  }

  Future<PublicBundle?> bundleOf(String uid, {bool refresh = false}) async {
    final at = _bundleAt[uid];
    if (!refresh &&
        at != null &&
        DateTime.now().difference(at) < _bundleTtl &&
        _bundles[uid] != null) {
      return _bundles[uid];
    }
    try {
      final doc = await _fs.collection('users').doc(uid).get();
      prime(uid, doc.data()?['e2e']);
    } catch (_) {
      // offline: fall back to whatever we knew
    }
    return _bundles[uid];
  }

  // ── Sealing / opening ──────────────────────────────────────────────────────

  /// Encrypts [payload] once with a random key and wraps that key for every
  /// recipient. [messageId] is bound into the ciphertext so a message cannot
  /// be replayed under another id.
  Future<SealedMessage> seal({
    required String myUid,
    required String messageId,
    required Map<String, dynamic> payload,
    required List<String> recipients,
  }) async {
    final me = await identity(myUid);
    final contentKey = randomBytes(32);
    final body = await sealBytes(
      contentKey,
      utf8.encode(jsonEncode(payload)),
      aad: utf8.encode(messageId),
    );

    final keys = <String, String>{};
    final missing = <String>[];
    for (final uid in recipients) {
      final bundle = await bundleOf(uid);
      if (bundle == null) {
        missing.add(uid);
        continue;
      }
      try {
        // Read-modify-write of the ratchet state inside one database
        // transaction: the UI isolate and a background isolate (push /
        // notification reply) must never advance the same session twice.
        final envelope = await _db.withSessions(
          uid,
          (sessions) => sessions.encrypt(me, bundle, contentKey),
        );
        keys[uid] = jsonEncode(envelope);
      } on E2eException catch (e) {
        debugPrint('cannot encrypt for $uid: $e');
        missing.add(uid);
      }
    }
    return SealedMessage(b64(body), keys, missing);
  }

  /// Opens a message sealed by [senderUid]. Throws [E2eException] if it was
  /// not meant for us or cannot be authenticated.
  Future<Map<String, dynamic>> open({
    required String myUid,
    required String senderUid,
    required String messageId,
    required String body,
    required Object? wrappedKey,
  }) async {
    if (wrappedKey is! String) {
      throw const E2eException('Message was not addressed to this device');
    }
    final me = await identity(myUid);
    final envelope = Map<String, dynamic>.from(jsonDecode(wrappedKey) as Map);
    final contentKey = await _db.withSessions(
      senderUid,
      (sessions) => sessions.decrypt(me, envelope),
    );
    final plain = await openBytes(
      contentKey,
      unb64(body),
      aad: utf8.encode(messageId),
    );
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(plain)) as Map);
  }

  /// The 60-digit code both people can compare, or null if either side has
  /// no keys yet.
  Future<String?> securityCode(String myUid, String peerUid) async {
    final me = await identity(myUid);
    final peer = await bundleOf(peerUid);
    if (peer == null) return null;
    return safetyNumber(me.identityDh.public, peer.identityDh);
  }

  // ── Media ──────────────────────────────────────────────────────────────────

  static Uint8List newMediaKey() => randomBytes(32);

  /// Encrypts a file's bytes (run inside `Isolate.run` for anything large).
  static Future<Uint8List> sealMedia(Uint8List key, Uint8List bytes) =>
      sealBytes(key, bytes);

  static Future<Uint8List> openMedia(Uint8List key, Uint8List sealed) =>
      openBytes(key, sealed);
}
