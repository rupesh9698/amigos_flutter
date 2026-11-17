import 'dart:convert';
import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// An account kept on this phone for switching.
class SavedAccount {
  final String uid;
  final String name;
  final String username;
  final String photo;
  final String phone;

  const SavedAccount({
    required this.uid,
    required this.name,
    required this.username,
    required this.photo,
    required this.phone,
  });

  Map<String, dynamic> toJson() => {
    'uid': uid,
    'name': name,
    'username': username,
    'photo': photo,
    'phone': phone,
  };

  factory SavedAccount.fromJson(Map<String, dynamic> j) => SavedAccount(
    uid: (j['uid'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    username: (j['username'] ?? '').toString(),
    photo: (j['photo'] ?? '').toString(),
    phone: (j['phone'] ?? '').toString(),
  );
}

/// Why switching to a saved account did not work.
enum SwitchFailure {
  /// Another phone signed in to it since: the SMS code is needed.
  replaced,

  /// This phone's key is gone or unknown: the SMS code is needed.
  notSaved,

  /// No connection (or the server failed): try again.
  network,
}

class SwitchException implements Exception {
  final SwitchFailure reason;
  const SwitchException(this.reason);
}

/// Several accounts on one phone ("Switch account").
///
/// Each account's chats, keys and settings already live in their own files
/// on the phone (see `LocalDb`), so switching only has to change who is
/// signed in. When an account signs in, the phone registers a random secret
/// with the `accountSwitch` function (kept in the Keystore / Keychain here;
/// the server keeps only a hash). Switching back trades it for a sign-in
/// token, as long as no other phone has taken the account since. Logging out
/// (rather than switching) removes the account from this phone.
class AccountsService {
  AccountsService._();
  static final AccountsService instance = AccountsService._();

  static const String _listKey = 'saved_accounts_v1';
  static const String _installKey = 'install_id_v1';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  final FirebaseFunctions _functions = FirebaseFunctions.instance;

  HttpsCallable get _fn => _functions.httpsCallable(
    'accountSwitch',
    options: HttpsCallableOptions(timeout: const Duration(seconds: 20)),
  );

  /// The saved accounts, for the login screen (kept up to date).
  final ValueNotifier<List<SavedAccount>> accounts = ValueNotifier(const []);

  String? _install;

  /// A random id for this installation of the app.
  Future<String> installId() async {
    if (_install != null) return _install!;
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_installKey);
    if (id == null || id.length < 8) {
      id = const Uuid().v4();
      await prefs.setString(_installKey, id);
    }
    return _install = id;
  }

  Future<List<SavedAccount>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_listKey);
    var list = <SavedAccount>[];
    if (raw != null) {
      try {
        list = (jsonDecode(raw) as List)
            .map((e) => SavedAccount.fromJson(Map<String, dynamic>.from(e)))
            .where((a) => a.uid.isNotEmpty)
            .toList();
      } catch (_) {}
    }
    accounts.value = list;
    return list;
  }

  Future<void> _save(List<SavedAccount> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _listKey,
      jsonEncode(list.map((a) => a.toJson()).toList()),
    );
    accounts.value = List.unmodifiable(list);
  }

  String _secretKey(String uid) => 'acct_secret_$uid';

  /// Keeps the signed-in account on this phone (call once signed in with a
  /// complete profile). Registers this phone's key the first time.
  Future<void> remember({
    required String name,
    required String username,
    required String photo,
  }) async {
    // The list first (local, instant), the key after (a server call).
    await rememberLocal(name: name, username: username, photo: photo);
    await ensureKey();
  }

  /// Puts the signed-in account in the list on this phone, without any
  /// network: it is listed on the login screen even if the key below never
  /// gets registered (then it needs the SMS code). Empty fields keep what
  /// was saved before.
  Future<void> rememberLocal({
    String name = '',
    String username = '',
    String photo = '',
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final uid = user.uid;
    final list = [...await load()];
    final old = list.where((a) => a.uid == uid).firstOrNull;
    list.removeWhere((a) => a.uid == uid);
    list.insert(
      0,
      SavedAccount(
        uid: uid,
        name: name.isNotEmpty ? name : (old?.name ?? ''),
        username: username.isNotEmpty ? username : (old?.username ?? ''),
        photo: photo.isNotEmpty ? photo : (old?.photo ?? ''),
        phone: user.phoneNumber ?? old?.phone ?? '',
      ),
    );
    await _save(list);
  }

  /// Registers this phone's key for the signed-in account (once), so it can
  /// be switched back to without an SMS code.
  Future<void> ensureKey() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final uid = user.uid;
    try {
      var secret = await _secure.read(key: _secretKey(uid));
      if (secret == null) {
        secret = _newSecret();
        await _fn.call({
          'action': 'register',
          'device': await installId(),
          'secret': secret,
        });
        await _secure.write(key: _secretKey(uid), value: secret);
      }
    } catch (e) {
      // Not fatal: the account can still be switched to with the SMS code.
      debugPrint('saved account key not registered: $e');
    }
  }

  /// Removes [uid] from this phone (on logout). Call while still signed in
  /// as [uid] so the server forgets this phone's key too.
  Future<void> forget(String uid) async {
    try {
      if (FirebaseAuth.instance.currentUser?.uid == uid) {
        await _fn.call({'action': 'forget', 'device': await installId()});
      }
    } catch (_) {}
    try {
      await _secure.delete(key: _secretKey(uid));
    } catch (_) {}
    final list = [...await load()]..removeWhere((a) => a.uid == uid);
    await _save(list);
  }

  /// Whether [uid] can be switched to without an SMS code.
  Future<bool> hasKey(String uid) async {
    try {
      return await _secure.read(key: _secretKey(uid)) != null;
    } catch (_) {
      return false;
    }
  }

  /// Signs in to the saved account [uid] (nobody else must be signed in).
  /// Throws [SwitchException].
  Future<void> signIn(String uid) async {
    String? secret;
    try {
      secret = await _secure.read(key: _secretKey(uid));
    } catch (_) {}
    if (secret == null) throw const SwitchException(SwitchFailure.notSaved);
    String token;
    try {
      final result = await _fn.call({
        'action': 'token',
        'uid': uid,
        'device': await installId(),
        'secret': secret,
      });
      token = (result.data as Map)['token'] as String;
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'failed-precondition') {
        await _dropKey(uid);
        throw const SwitchException(SwitchFailure.replaced);
      }
      if (e.code == 'permission-denied') {
        await _dropKey(uid);
        throw const SwitchException(SwitchFailure.notSaved);
      }
      throw const SwitchException(SwitchFailure.network);
    } catch (_) {
      throw const SwitchException(SwitchFailure.network);
    }
    try {
      await FirebaseAuth.instance
          .signInWithCustomToken(token)
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const SwitchException(SwitchFailure.network);
    }
  }

  /// The key no longer works: the account stays listed, but needs the SMS
  /// code next time (a new key is registered after that sign-in).
  Future<void> _dropKey(String uid) async {
    try {
      await _secure.delete(key: _secretKey(uid));
    } catch (_) {}
  }

  static String _newSecret() {
    final r = Random.secure();
    return base64UrlEncode(List<int>.generate(32, (_) => r.nextInt(256)));
  }
}
