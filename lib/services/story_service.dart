import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:video_compress/video_compress.dart';
import 'package:video_thumbnail/video_thumbnail.dart';
import '../models/story_model.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';

class StoryService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseStorage _storage = FirebaseStorage.instance;
  final Uuid _uuid = const Uuid();

  // ── Upload story media ─────────────────────────────────────────────────────
  Future<Map<String, String?>> uploadStoryMedia({
    required File file,
    required String userId,
    required bool isVideo,
    Function(double)? onProgress,
    VoidCallback? onCompressing,
  }) async {
    final fileName = _uuid.v4();
    String mediaUrl = '';
    String? thumbnailUrl;

    if (isVideo) {
      onCompressing?.call();
      // existing video compression code unchanged
      try {
        await VideoCompress.cancelCompression();
      } catch (_) {}
      final compressed = await VideoCompress.compressVideo(
        file.path,
        quality: VideoQuality.MediumQuality,
        deleteOrigin: false,
        includeAudio: true,
      );
      final fileToUpload =
          (compressed?.file != null &&
              (await compressed!.file!.length()) < (await file.length()))
          ? compressed.file!
          : file;

      final ref = _storage.ref().child('stories/$userId/$fileName.mp4');
      final task = ref.putFile(
        fileToUpload,
        SettableMetadata(contentType: 'video/mp4'),
      );
      if (onProgress != null) {
        task.snapshotEvents.listen((s) {
          if (s.totalBytes > 0) onProgress(s.bytesTransferred / s.totalBytes);
        });
      }
      await task;
      mediaUrl = await ref.getDownloadURL();

      final thumbBytes = await VideoThumbnail.thumbnailData(
        video: file.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 512,
        quality: 75,
      );
      if (thumbBytes != null) {
        final thumbRef = _storage.ref().child(
          'stories/$userId/${fileName}_thumb.jpg',
        );
        await thumbRef.putData(
          thumbBytes,
          SettableMetadata(contentType: 'image/jpeg'),
        );
        thumbnailUrl = await thumbRef.getDownloadURL();
      }
    } else {
      // ── Compress image before upload ────────────────────────────────
      final originalSize = await file.length();
      File fileToUpload = file;

      if (originalSize > 500 * 1024) {
        // compress if > 500KB
        try {
          final compressed = await FlutterImageCompress.compressAndGetFile(
            file.path,
            '${file.parent.path}/${fileName}_compressed.jpg',
            quality: 80,
            minWidth: 1080,
            minHeight: 1920,
            keepExif: false,
          );
          if (compressed != null) {
            final compressedSize = await compressed.length();
            if (compressedSize < originalSize) {
              fileToUpload = File(compressed.path);
            }
          }
        } catch (_) {}
      }

      final ref = _storage.ref().child('stories/$userId/$fileName.jpg');
      final task = ref.putFile(
        fileToUpload,
        SettableMetadata(contentType: 'image/jpeg'),
      );
      if (onProgress != null) {
        task.snapshotEvents.listen((s) {
          if (s.totalBytes > 0) onProgress(s.bytesTransferred / s.totalBytes);
        });
      }
      await task;
      mediaUrl = await ref.getDownloadURL();
    }

    return {'mediaUrl': mediaUrl, 'thumbnailUrl': thumbnailUrl};
  }

  // ── Add a story item ───────────────────────────────────────────────────────
  Future<void> addStory({
    required String userId,
    required String mediaUrl,
    String? thumbnailUrl,
    required StoryMediaType mediaType,
    int duration = 5,
  }) async {
    final now = DateTime.now();
    final expiresAt = now.add(const Duration(hours: 24));

    await _db.collection('stories').doc(userId).set({
      'userId': userId,
      'updatedAt': Timestamp.fromDate(now),
    }, SetOptions(merge: true));

    await _db.collection('stories').doc(userId).collection('items').add({
      'mediaUrl': mediaUrl,
      'thumbnailUrl': ?thumbnailUrl,
      'mediaType': mediaType.name,
      'createdAt': Timestamp.fromDate(now),
      'expiresAt': Timestamp.fromDate(expiresAt),
      'viewedBy': [],
      'duration': duration,
    });
  }

  // ── Mark story as viewed ───────────────────────────────────────────────────
  Future<void> markViewed({
    required String storyUserId,
    required String storyItemId,
    required String viewerId,
  }) async {
    await _db
        .collection('stories')
        .doc(storyUserId)
        .collection('items')
        .doc(storyItemId)
        .update({
          'viewedBy': FieldValue.arrayUnion([viewerId]),
        });
  }

  /// Stream stories for a single user
  Stream<StoryModel> streamUserStory(String userId) {
    final now = Timestamp.fromDate(DateTime.now());

    return _db
        .collection('stories')
        .doc(userId)
        .collection('items')
        .where('expiresAt', isGreaterThan: now)
        .orderBy('expiresAt')
        .orderBy('createdAt')
        .snapshots()
        .handleError((error) {
          // Index not ready yet — return empty
          debugPrint('Story stream error for $userId: $error');
        })
        .map(
          (snap) => StoryModel(
            userId: userId,
            items: snap.docs
                .map((doc) => StoryItemModel.fromMap(doc.data(), doc.id))
                .where((s) => !s.isExpired)
                .toList(),
          ),
        );
  }

  // ── Stream only current user's stories ────────────────────────────────────
  Stream<StoryModel> streamMyStory(String userId) {
    return _db
        .collection('stories')
        .doc(userId)
        .collection('items')
        .where('expiresAt', isGreaterThan: Timestamp.fromDate(DateTime.now()))
        .orderBy('expiresAt')
        .orderBy('createdAt')
        .snapshots()
        .map(
          (snap) => StoryModel(
            userId: userId,
            items: snap.docs
                .map((doc) => StoryItemModel.fromMap(doc.data(), doc.id))
                .where((s) => !s.isExpired)
                .toList(),
          ),
        );
  }

  // ── Delete a story item ────────────────────────────────────────────────────
  Future<void> deleteStoryItem({
    required String userId,
    required String storyItemId,
    required String mediaUrl,
    String? thumbnailUrl,
  }) async {
    await _db
        .collection('stories')
        .doc(userId)
        .collection('items')
        .doc(storyItemId)
        .delete();

    try {
      await _storage.refFromURL(mediaUrl).delete();
    } catch (_) {}
    if (thumbnailUrl != null) {
      try {
        await _storage.refFromURL(thumbnailUrl).delete();
      } catch (_) {}
    }
  }
}
