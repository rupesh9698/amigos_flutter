import 'dart:io';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_compress/video_compress.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

class StorageService {
  final FirebaseStorage _storage = FirebaseStorage.instance;
  final Uuid _uuid = const Uuid();

  // ─── Upload Profile Picture ───────────────────────────────────────────────
  Future<String> uploadProfilePicture({
    required File imageFile,
    required String userId,
  }) async {
    final compressed = await _compressImage(imageFile);
    final ref = _storage.ref().child('profile_pictures/$userId.jpg');
    await ref.putFile(compressed);
    return await ref.getDownloadURL();
  }

  // ─── Upload Chat Image ────────────────────────────────────────────────────
  Future<String> uploadChatImage({
    required File imageFile,
    required String chatId,
  }) async {
    final compressed = await _compressImage(imageFile);
    final fileName = '${_uuid.v4()}.jpg';
    final ref = _storage.ref().child('chat_images/$chatId/$fileName');
    await ref.putFile(compressed);
    return await ref.getDownloadURL();
  }

  // ─── Upload Post Image ────────────────────────────────────────────────────
  Future<String> uploadPostImage({
    required File imageFile,
    required String userId,
  }) async {
    final compressed = await _compressImage(imageFile, quality: 75);
    final fileName = '${_uuid.v4()}.jpg';
    final ref = _storage.ref().child('post_images/$userId/$fileName');
    await ref.putFile(compressed);
    return await ref.getDownloadURL();
  }

  // ─── Upload Group Picture ─────────────────────────────────────────────────
  Future<String> uploadGroupPicture({
    required File imageFile,
    required String groupId,
  }) async {
    final compressed = await _compressImage(imageFile);
    final ref = _storage.ref().child('group_pictures/$groupId.jpg');
    await ref.putFile(compressed);
    return await ref.getDownloadURL();
  }

  // ─── Delete File by URL ───────────────────────────────────────────────────
  Future<void> deleteFileByUrl(String url) async {
    try {
      final ref = _storage.refFromURL(url);
      await ref.delete();
    } catch (_) {
      // File may not exist, ignore
    }
  }

  // ─── Compress Image ───────────────────────────────────────────────────────
  // Reduces file size before uploading — saves Firebase Storage quota
  Future<File> _compressImage(File file, {int quality = 85}) async {
    final dir = await getTemporaryDirectory();
    final targetPath = path.join(
      dir.path,
      '${path.basenameWithoutExtension(file.path)}_compressed.jpg',
    );

    final result = await FlutterImageCompress.compressAndGetFile(
      file.absolute.path,
      targetPath,
      quality: quality,
      format: CompressFormat.jpeg,
    );

    // If compression somehow fails, return original
    return result != null ? File(result.path) : file;
  }

  /// Upload GIF without compression (preserves animation)
  Future<String> uploadChatGif({
    required File gifFile,
    required String chatId,
  }) async {
    final fileName = '${_uuid.v4()}.gif';
    final ref = _storage.ref().child('chat_images/$chatId/$fileName');
    await ref.putFile(gifFile, SettableMetadata(contentType: 'image/gif'));
    return await ref.getDownloadURL();
  }

  /// Compress and upload a video for chat
  Future<String> uploadChatVideo({
    required File videoFile,
    required String chatId,
    Function(double progress)? onProgress,
  }) async {
    try {
      // Cancel any existing compression first
      await VideoCompress.cancelCompression();
    } catch (_) {}

    try {
      // Check original file size
      final originalSize = await videoFile.length();

      File fileToUpload = videoFile;

      // Only compress if file is larger than 5MB
      if (originalSize > 5 * 1024 * 1024) {
        final info = await VideoCompress.compressVideo(
          videoFile.path,
          quality:
              VideoQuality.LowQuality, // ← LowQuality gives better compression
          deleteOrigin: false,
          includeAudio: true,
          frameRate: 24,
        );

        if (info != null && info.file != null) {
          final compressedSize = await info.file!.length();
          // Only use compressed if it's actually smaller
          if (compressedSize < originalSize) {
            fileToUpload = info.file!;
          }
        }
      }

      final fileName = '${_uuid.v4()}.mp4';
      final ref = _storage.ref().child('chat_videos/$chatId/$fileName');

      final uploadTask = ref.putFile(
        fileToUpload,
        SettableMetadata(contentType: 'video/mp4'),
      );

      if (onProgress != null) {
        uploadTask.snapshotEvents.listen((snap) {
          if (snap.totalBytes > 0) {
            onProgress(snap.bytesTransferred / snap.totalBytes);
          }
        });
      }

      await uploadTask;
      return await ref.getDownloadURL();
    } catch (e) {
      // If compression fails entirely, upload original
      if (e.toString().contains('compression')) {
        await VideoCompress.cancelCompression();
        final fileName = '${_uuid.v4()}.mp4';
        final ref = _storage.ref().child('chat_videos/$chatId/$fileName');
        await ref.putFile(
          videoFile,
          SettableMetadata(contentType: 'video/mp4'),
        );
        return await ref.getDownloadURL();
      }
      rethrow;
    }
  }

  /// Generate thumbnail from video file
  Future<String?> generateVideoThumbnail({
    required String videoPath,
    required String chatId,
  }) async {
    try {
      final thumbnailBytes = await VideoThumbnail.thumbnailData(
        video: videoPath,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 512,
        quality: 75,
      );

      if (thumbnailBytes == null) return null;

      // Upload thumbnail
      final fileName = '${_uuid.v4()}_thumb.jpg';
      final ref = _storage.ref().child('chat_videos/$chatId/$fileName');
      await ref.putData(
        thumbnailBytes,
        SettableMetadata(contentType: 'image/jpeg'),
      );
      return await ref.getDownloadURL();
    } catch (_) {
      return null;
    }
  }
}
