import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/user_model.dart';
import 'user_cache.dart';
import 'username_service.dart';

enum ContactsAccess { granted, notAsked, denied, blocked }

/// Finds which people in the phone's address book are on Amigos.
///
/// Phone numbers never leave the device in readable form: each is turned
/// into a one-way fingerprint and only fingerprints are compared with the
/// ones on user profiles. Nothing about the address book is uploaded.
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
    if (status.isGranted || status.isLimited) return ContactsAccess.granted;
    return status.isPermanentlyDenied
        ? ContactsAccess.blocked
        : ContactsAccess.denied;
  }

  /// Country calling code of the signed-in user (e.g. `+91`), used to
  /// complete contact numbers saved without one.
  String? _myCountryCode(int nationalLength) {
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
    final contacts = await FlutterContacts.getAll(
      properties: {ContactProperty.phone},
    );

    // The user's own number tells us how long local numbers are here.
    const nationalLength = 10;
    final countryCode = _myCountryCode(nationalLength);

    final hashes = <String>{};
    for (final contact in contacts) {
      for (final phone in contact.phones) {
        final e164 =
            toE164(phone.normalizedNumber ?? '', countryCode, nationalLength) ??
            toE164(phone.number, countryCode, nationalLength);
        if (e164 != null) hashes.add(UsernameService.phoneHash(e164));
      }
    }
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
