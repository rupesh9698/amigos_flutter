import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_media.dart';
import 'user_cache.dart';

/// Version 1.4.0 kept profile and group photos unencrypted: a plain download
/// URL in `profilePic` (users) or `image` (groups). Since 1.5.0 only
/// encrypted photos are shown, so without this step a photo set in 1.4.0
/// would turn into initials after the update.
///
/// On the first start after the update the old photo is downloaded,
/// encrypted and saved the new way: your own profile photo, and the photo
/// of every group you are an admin of. It runs until it has succeeded once
/// for the account.
class PhotoMigration {
  PhotoMigration._();

  static bool _running = false;

  static Future<void> run(String uid) async {
    if (_running) return;
    _running = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final flag = 'photos_encrypted_$uid';
      if (prefs.getBool(flag) == true) return;
      final done = await _migrate(uid);
      if (done) await prefs.setBool(flag, true);
    } catch (e) {
      debugPrint('photo migration failed: $e');
    } finally {
      _running = false;
    }
  }

  /// True when nothing is left to move (or what is left can never be).
  static Future<bool> _migrate(String uid) async {
    final db = FirebaseFirestore.instance;
    var done = true;

    final me = await db
        .collection('users')
        .doc(uid)
        .get(const GetOptions(source: Source.server));
    final data = me.data() ?? const <String, dynamic>{};
    final oldPhoto = (data['profilePic'] ?? '').toString();
    if (SecureMedia.readPhoto(data).isEmpty && oldPhoto.startsWith('http')) {
      final bytes = await _download(oldPhoto);
      if (bytes == null) {
        done = false;
      } else if (bytes.isNotEmpty) {
        final ref = await SecureMedia.upload(
          bytes,
          'profile_pictures/$uid/${DateTime.now().millisecondsSinceEpoch}.enc',
        );
        await me.reference.update(
          SecureMedia.photoFields(ref, oldField: 'profilePic'),
        );
        UserCache.instance.invalidate();
      }
    }

    final groups = await db
        .collection('groups')
        .where('admins', arrayContains: uid)
        .get(const GetOptions(source: Source.server));
    for (final g in groups.docs) {
      final gd = g.data();
      final oldImage = (gd['image'] ?? '').toString();
      if (SecureMedia.readPhoto(gd).isNotEmpty ||
          !oldImage.startsWith('http')) {
        continue;
      }
      try {
        final bytes = await _download(oldImage);
        if (bytes == null) {
          done = false;
          continue;
        }
        if (bytes.isEmpty) continue;
        final ref = await SecureMedia.upload(
          bytes,
          'group_pictures/${g.id}.enc',
        );
        await g.reference.update(
          SecureMedia.photoFields(ref, oldField: 'image'),
        );
      } catch (e) {
        // Another admin may have changed it meanwhile; try again next start.
        debugPrint('group photo migration skipped: $e');
        done = false;
      }
    }
    return done;
  }

  /// The picture's bytes; empty when it no longer exists (nothing to move),
  /// null when it could not be fetched now (try again next start).
  static Future<Uint8List?> _download(String url) async {
    try {
      final res = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        return res.bodyBytes;
      }
      if (res.statusCode == 403 || res.statusCode == 404) {
        return Uint8List(0);
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
