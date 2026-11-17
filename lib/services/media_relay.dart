import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';

/// Chat media on Firebase Storage is only a relay, like the messages: once
/// everyone it was sent to has it on their phone, it is deleted.
///
/// Each uploaded file has a record `mediaRelay/{file}` listing who still has
/// to download it. Sending (or forwarding) adds the recipients; each
/// recipient's app takes itself off the list after a successful download.
/// When the list is empty, the `onMediaRelayDone` Cloud Function deletes the
/// file. Files nobody fetches are removed by the daily clean-up after 30 days.
///
/// The record is keyed by the file, not the message, so a forwarded copy
/// (which reuses the same file) keeps it alive until its own recipients have
/// it too.
class MediaRelay {
  MediaRelay._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// The Storage path of a chat file, or null for anything that is not a
  /// relayed chat file (stories, profile photos, links…).
  static String? pathOf(String? url) {
    if (url == null || !url.contains('firebasestorage')) return null;
    try {
      final path = FirebaseStorage.instance.refFromURL(url).fullPath;
      return path.startsWith('chat_images/') || path.startsWith('chat_videos/')
          ? path
          : null;
    } catch (_) {
      return null;
    }
  }

  static DocumentReference<Map<String, dynamic>> _doc(String path) =>
      _db.collection('mediaRelay').doc(path.replaceAll('/', '__'));

  /// [recipients] still have to download the file at [url].
  static Future<void> track(String? url, Iterable<String> recipients) async {
    final path = pathOf(url);
    final who = recipients.toSet().toList();
    if (path == null || who.isEmpty) return;
    try {
      await _doc(path).set({
        'path': path,
        'pending': FieldValue.arrayUnion(who),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      // Not fatal: the 30-day clean-up still removes the file.
      debugPrint('media relay not tracked: $e');
    }
  }

  /// This user ([uid]) now has the file at [url] on their phone.
  static Future<void> received(String? url, String uid) async {
    final path = pathOf(url);
    if (path == null || uid.isEmpty) return;
    try {
      await _doc(path).update({
        'pending': FieldValue.arrayRemove([uid]),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // No record (older message, already deleted…): nothing to do.
    }
  }
}
