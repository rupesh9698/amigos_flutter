import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the people on Amigos are called in this phone's address book. Like
/// WhatsApp, someone saved in the contacts goes by that name everywhere in
/// the app (`UserModel.name` asks here) instead of the one they chose.
///
/// Nothing is looked up for it: the app already has people's profiles, and
/// each carries the one-way fingerprint of its owner's number. The address
/// book is read in the background (see `ContactsService`), fingerprinted
/// the same way, and compared on the phone.
class ContactNames {
  ContactNames._();

  /// Bumped when someone's name changes: the app redraws once.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static String _me = '';

  /// uid → (fingerprint of their number, name in the contacts). Kept on
  /// the phone, so names are right from the first moment.
  static Map<String, (String, String)> _names = {};

  /// uid → fingerprint of their number, for every profile seen.
  static final Map<String, String> _hashes = {};

  /// Fingerprint → name, for the whole address book (null: not read yet).
  /// Only held in memory.
  static Map<String, String>? _book;

  static Timer? _pending;

  /// The contact name of [uid], or null if they are not in the contacts.
  static String? of(String uid) => _names[uid]?.$2;

  /// The contact name for the number with this fingerprint.
  static String? ofHash(String hash) => _book?[hash];

  static bool get hasBook => _book != null;

  static String _key(String uid) => 'contact_names_$uid';

  /// Reads the names saved on this phone for the account [me].
  static Future<void> load(String me) async {
    if (me.isEmpty) return;
    // Already there, and newer than what is saved.
    if (_me == me && _book != null) return;
    if (_me.isNotEmpty && _me != me) _clear();
    _me = me;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(me));
      if (raw == null || _me != me || _book != null) return;
      final next = <String, (String, String)>{};
      for (final e in (jsonDecode(raw) as Map).entries) {
        final v = e.value;
        if (v is List && v.length == 2) {
          next['${e.key}'] = ('${v[0]}', '${v[1]}');
        }
      }
      if (mapEquals(next, _names)) return;
      _names = next;
      revision.value++;
    } catch (e) {
      debugPrint('contact names not loaded: $e');
    }
  }

  /// A profile was read: [phoneHash] as it says.
  static void seen(String uid, Object? phoneHash) {
    if (phoneHash is! String || phoneHash.isEmpty) return;
    _hashes[uid] = phoneHash;
    if (_book != null && _apply(uid, phoneHash)) _changed();
  }

  /// The address book as it is now (fingerprint → name); null when the app
  /// may not read it (any more).
  static void useBook(Map<String, String>? book) {
    _book = book;
    var changed = false;
    if (book == null) {
      changed = _names.isNotEmpty;
      _names = {};
    } else {
      final hashes = {
        for (final e in _names.entries) e.key: e.value.$1,
        ..._hashes,
      };
      for (final e in hashes.entries) {
        if (_apply(e.key, e.value)) changed = true;
      }
    }
    if (changed) _changed();
  }

  /// True if [uid]'s name is another one now.
  static bool _apply(String uid, String hash) {
    if (uid == _me) return false;
    final name = _book?[hash];
    final old = _names[uid];
    if (name == null) return _names.remove(uid) != null;
    if (old != null && old.$1 == hash && old.$2 == name) return false;
    _names[uid] = (hash, name);
    return old?.$2 != name;
  }

  /// Many profiles can arrive together: saved and shown once.
  static void _changed() {
    _pending ??= Timer(const Duration(milliseconds: 250), () async {
      _pending = null;
      revision.value++;
      final me = _me;
      if (me.isEmpty) return;
      final raw = jsonEncode({
        for (final e in _names.entries) e.key: [e.value.$1, e.value.$2],
      });
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_key(me), raw);
      } catch (_) {}
    });
  }

  static void _clear() {
    _pending?.cancel();
    _pending = null;
    _names = {};
    _hashes.clear();
    _book = null;
  }

  /// Signed out.
  static void reset() {
    _clear();
    _me = '';
    revision.value++;
  }

  @visibleForTesting
  static void useForTest(String me) {
    _clear();
    _me = me;
  }
}
