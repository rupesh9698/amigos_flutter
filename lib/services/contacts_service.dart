import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/user_model.dart';
import 'contact_names.dart';
import 'user_cache.dart';
import 'username_service.dart';

enum ContactsAccess { granted, notAsked, denied, blocked }

/// Finds which people in the phone's address book are on Amigos.
///
/// Phone numbers never leave the device in readable form: each is turned
/// into a one-way fingerprint and only fingerprints are compared with the
/// ones on user profiles. Nothing about the address book is uploaded. The
/// names people have in it are used in the app (see [ContactNames]) and
/// stay on this phone too.
class ContactsService {
  ContactsService._();
  static final ContactsService instance = ContactsService._();

  static const Duration _cacheFor = Duration(hours: 12);

  String get _uid => FirebaseAuth.instance.currentUser!.uid;

  Future<ContactsAccess> access() async {
    final status = await Permission.contacts.status;
    if (status.isGranted || status.isLimited) return ContactsAccess.granted;
    if (status.isPermanentlyDenied || status.isRestricted) {
      return ContactsAccess.blocked;
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('contacts_asked') == true
        ? ContactsAccess.denied
        : ContactsAccess.notAsked;
  }

  /// Shows the system permission prompt.
  Future<ContactsAccess> request() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('contacts_asked', true);
    final status = await Permission.contacts.request();
    if (status.isGranted || status.isLimited) {
      unawaited(sync());
      return ContactsAccess.granted;
    }
    return status.isPermanentlyDenied
        ? ContactsAccess.blocked
        : ContactsAccess.denied;
  }

  /// Country calling code of the signed-in user (e.g. `+91`), used to
  /// complete contact numbers saved without one.
  static String? _myCountryCode(int nationalLength) {
    final mine = FirebaseAuth.instance.currentUser?.phoneNumber;
    if (mine == null || !mine.startsWith('+')) return null;
    final digits = mine.substring(1);
    if (digits.length <= nationalLength) return null;
    return '+${digits.substring(0, digits.length - nationalLength)}';
  }

  /// Best-effort conversion of an address-book number to `+<country><number>`.
  @visibleForTesting
  static String? toE164(String raw, String? countryCode, int nationalLength) {
    var value = raw.trim();
    if (value.isEmpty) return null;
    final plus = value.startsWith('+');
    value = value.replaceAll(RegExp(r'\D'), '');
    if (value.isEmpty) return null;
    if (plus) return '+$value';
    if (value.startsWith('00')) return '+${value.substring(2)}';
    if (countryCode == null) return null;

    final cc = countryCode.substring(1);
    // Local number with a trunk "0" in front.
    if (value.startsWith('0')) value = value.replaceFirst(RegExp(r'^0+'), '');
    if (value.length == nationalLength) return '$countryCode$value';
    // Country code typed without the "+".
    if (value.startsWith(cc) && value.length == cc.length + nationalLength) {
      return '+$value';
    }
    return null;
  }

  /// How long local numbers are here.
  static const int _nationalLength = 10;

  /// A number as someone wrote it, in international form (null: no phone
  /// number).
  static String? international(String raw) =>
      toE164(raw, _myCountryCode(_nationalLength), _nationalLength);

  // ── The address book ───────────────────────────────────────────────────────

  AppLifecycleListener? _lifecycle;
  StreamSubscription<void>? _bookChanges;
  Timer? _syncSoon;
  bool _syncing = false;
  bool _syncAgain = false;

  /// Someone is signed in: their contacts' names are used from now on.
  /// The address book is read once, a moment after the app has started,
  /// and again only when it changes.
  Future<void> start(String uid) async {
    await ContactNames.load(uid);
    // Back from the phone's settings, contacts may be allowed now.
    _lifecycle ??= AppLifecycleListener(
      onResume: () {
        if (!ContactNames.hasBook) _later(const Duration(seconds: 1));
      },
    );
    _later(const Duration(seconds: 3));
  }

  void stop() {
    _syncSoon?.cancel();
    _bookChanges?.cancel();
    _bookChanges = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    ContactNames.reset();
  }

  void _later(Duration wait) {
    _syncSoon?.cancel();
    _syncSoon = Timer(wait, () => unawaited(sync()));
  }

  /// Reads the address book for the names people go by in the app.
  Future<void> sync() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      if (await access() != ContactsAccess.granted) {
        ContactNames.useBook(null);
        return;
      }
      // The phone reports a change several times over (accounts syncing).
      _bookChanges ??= FlutterContacts.onDatabaseChange.listen(
        (_) => _later(const Duration(seconds: 4)),
        onError: (Object _) {},
      );
      await _readBook();
    } catch (e) {
      debugPrint('contacts not read: $e');
    } finally {
      _syncing = false;
      if (_syncAgain) {
        _syncAgain = false;
        _later(const Duration(seconds: 1));
      }
    }
  }

  /// The whole address book, as fingerprint → name.
  Future<Map<String, String>> _readBook() async {
    final uid = _uid;
    final contacts = await FlutterContacts.getAll(
      properties: {ContactProperty.phone},
    );
    final numbers = <(String, String)>[
      for (final contact in contacts)
        for (final phone in contact.phones) ...[
          (contact.displayName ?? '', phone.normalizedNumber ?? ''),
          (contact.displayName ?? '', phone.number),
        ],
    ];
    // Away from the screen's own thread: there can be thousands.
    final book = await compute(fingerprintBook, (
      numbers,
      _myCountryCode(_nationalLength),
      _nationalLength,
    ));
    if (FirebaseAuth.instance.currentUser?.uid == uid) {
      ContactNames.useBook({
        for (final e in book.entries)
          if (_isName(e.value)) e.key: e.value,
      });
    }
    return book;
  }

  /// Not just a number saved without a name.
  static bool _isName(String name) =>
      name.isNotEmpty && !RegExp(r'^[\d\s+()\-.]+$').hasMatch(name);

  /// (contact name, number) pairs as fingerprint → name; the first name
  /// wins if a number is saved twice.
  @visibleForTesting
  static Map<String, String> fingerprintBook(
    (List<(String, String)>, String?, int) book,
  ) {
    final (numbers, countryCode, nationalLength) = book;
    final out = <String, String>{};
    for (final (name, number) in numbers) {
      final e164 = toE164(number, countryCode, nationalLength);
      if (e164 == null) continue;
      out.putIfAbsent(UsernameService.phoneHash(e164), () => name.trim());
    }
    return out;
  }

  // ── People on Amigos ───────────────────────────────────────────────────────

  final Map<String, (String?, DateTime)> _byNumber = {};

  /// Who on Amigos has this number (international form), or null. Throws
  /// when it could not be looked up.
  Future<UserModel?> userWithNumber(String e164) async {
    final known = _byNumber[e164];
    if (known != null &&
        DateTime.now().difference(known.$2) < const Duration(minutes: 10)) {
      final uid = known.$1;
      return uid == null ? null : UserCache.instance.get(uid);
    }
    final snap = await FirebaseFirestore.instance
        .collection('users')
        .where('phoneHash', isEqualTo: UsernameService.phoneHash(e164))
        .limit(1)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 10));
    final doc = snap.docs.firstOrNull;
    final user = doc == null ? null : UserModel.fromMap(doc.data(), doc.id);
    if (user != null) UserCache.instance.put(user);
    // Set up half way: not on Amigos yet.
    final found = user != null && user.profileName.isNotEmpty ? user : null;
    _byNumber[e164] = (found?.uid, DateTime.now());
    return found;
  }

  /// The name this number has in the contacts, if any.
  static String? contactName(String e164) =>
      ContactNames.ofHash(UsernameService.phoneHash(e164));

  /// People from the address book who use Amigos (never includes yourself).
  /// Results are cached for a while; pass [refresh] to look again now.
  Future<List<UserModel>> friendsOnAmigos({bool refresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = 'contacts_matches_$_uid';
    final cachedAt = prefs.getInt('${cacheKey}_at') ?? 0;
    final fresh =
        DateTime.now().millisecondsSinceEpoch - cachedAt <
        _cacheFor.inMilliseconds;

    List<String> uids;
    final cached = prefs.getString(cacheKey);
    if (!refresh && fresh && cached != null) {
      uids = List<String>.from(jsonDecode(cached) as List);
    } else {
      uids = await _match();
      await prefs.setString(cacheKey, jsonEncode(uids));
      await prefs.setInt(
        '${cacheKey}_at',
        DateTime.now().millisecondsSinceEpoch,
      );
    }

    final users = await Future.wait(uids.map(UserCache.instance.get));
    return users.whereType<UserModel>().where((u) => u.name.isNotEmpty).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<List<String>> _match() async {
    final hashes = (await _readBook()).keys;
    if (hashes.isEmpty) return [];

    final db = FirebaseFirestore.instance;
    final list = hashes.toList();
    final found = <String>{};
    // Firestore allows 30 values per "in" query.
    final lookups = <Future<void>>[];
    for (var i = 0; i < list.length; i += 30) {
      final chunk = list.sublist(
        i,
        i + 30 > list.length ? list.length : i + 30,
      );
      lookups.add(
        db
            .collection('users')
            .where('phoneHash', whereIn: chunk)
            .get()
            .then((snap) {
              for (final doc in snap.docs) {
                if (doc.id != _uid) {
                  found.add(doc.id);
                  UserCache.instance.put(UserModel.fromMap(doc.data(), doc.id));
                }
              }
            })
            .catchError((Object e) {
              debugPrint('contact lookup failed: $e');
            }),
      );
      // Keep it gentle on slow connections: 8 lookups at a time.
      if (lookups.length == 8) {
        await Future.wait(lookups);
        lookups.clear();
      }
    }
    await Future.wait(lookups);
    return found.toList();
  }
}
