import 'e2e/chunked_media.dart';
import 'background.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_compress/video_compress.dart';

import 'e2e/e2e_service.dart';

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

  /// Compress and upload a chat image, reporting progress (0..1).
  /// Returns the download URL and the compressed file that was uploaded so
  /// the sender can keep it on the device.
  Future<({String url, File file})> uploadChatImageWithProgress({
    required File imageFile,
    required String chatId,
    Function(double progress)? onProgress,
  }) async {
    final compressed = await _compressImage(imageFile, quality: 82);
    final ref = _storage.ref().child('chat_images/$chatId/${_uuid.v4()}.jpg');
    final task = ref.putFile(
      compressed,
      SettableMetadata(contentType: 'image/jpeg'),
    );
    final sub = task.snapshotEvents.listen((snap) {
      if (snap.totalBytes > 0) {
        onProgress?.call(snap.bytesTransferred / snap.totalBytes);
      }
    }, onError: (_) {});
    try {
      await task;
    } finally {
      await sub.cancel();
    }
    return (url: await ref.getDownloadURL(), file: compressed);
  }

  // ─── End-to-end encrypted chat media ──────────────────────────────────────
  // The file is encrypted on the phone with a random key; only ciphertext is
  // uploaded. The key travels inside the (encrypted) message, never to us.

  /// Compress a picture the same way as before, without uploading it.
  Future<File> compressImageForChat(File file) =>
      _compressImage(file, quality: 82);

  /// Shrink a video for sending (falls back to the original on failure).
  Future<File> compressVideoForChat(File videoFile) async {
    try {
      await VideoCompress.cancelCompression();
    } catch (_) {}
    try {
      final originalSize = await videoFile.length();
      if (originalSize <= 5 * 1024 * 1024) return videoFile;
      final info = await VideoCompress.compressVideo(
        videoFile.path,
        quality: VideoQuality.LowQuality,
        deleteOrigin: false,
        includeAudio: true,
        frameRate: 24,
      );
      final out = info?.file;
      if (out != null && await out.length() < originalSize) return out;
    } catch (_) {}
    return videoFile;
  }

  /// A JPEG of the video's first frame, about 512 px on its short side.
  Future<Uint8List?> _videoFrame(String videoPath, {int quality = 70}) async {
    final frame = await VideoCompress.getByteThumbnail(
      videoPath,
      quality: 90,
      position: -1,
    );
    if (frame == null || frame.isEmpty) return null;
    try {
      return await FlutterImageCompress.compressWithList(
        frame,
        minWidth: 512,
        minHeight: 512,
        quality: quality,
        format: CompressFormat.jpeg,
      );
    } catch (_) {
      return frame;
    }
  }

  Future<Uint8List?> videoThumbnailBytes(String videoPath) async {
    try {
      return await _videoFrame(videoPath, quality: 70);
    } catch (_) {
      return null;
    }
  }

  /// Encrypts [bytes] with [key] and uploads the ciphertext.
  Future<String> uploadEncryptedBytes({
    required Uint8List bytes,
    required Uint8List key,
    required String folder,
    required String chatId,
    Function(double progress)? onProgress,
  }) async {
    // Off the UI thread: AES-GCM over a whole video takes a moment.
    final sealed = await sealMediaInBackground(key, bytes);
    final ref = _storage.ref().child('$folder/$chatId/${_uuid.v4()}.enc');
    final task = ref.putData(
      sealed,
      SettableMetadata(contentType: 'application/octet-stream'),
    );
    final sub = task.snapshotEvents.listen((snap) {
      if (snap.totalBytes > 0) {
        onProgress?.call(snap.bytesTransferred / snap.totalBytes);
      }
    }, onError: (_) {});
    try {
      await task;
    } finally {
      await sub.cancel();
    }
    return ref.getDownloadURL();
  }

  /// Encrypts and uploads a file. Returns its URL and the base64 key.
  Future<({String url, String key})> uploadEncryptedFile({
    required File file,
    required String folder,
    required String chatId,
    Uint8List? key,
    Function(double progress)? onProgress,
  }) async {
    final mediaKey = key ?? E2eService.newMediaKey();
    if (await file.length() < ChunkedMedia.threshold) {
      final url = await uploadEncryptedBytes(
        bytes: await file.readAsBytes(),
        key: mediaKey,
        folder: folder,
        chatId: chatId,
        onProgress: onProgress,
      );
      return (url: url, key: base64.encode(mediaKey));
    }

    // Large file: encrypt piece by piece into a temporary file and upload
    // that, so the phone never holds the whole file in memory.
    final tmpDir = await getTemporaryDirectory();
    final sealed = File(path.join(tmpDir.path, '${_uuid.v4()}.enc'));
    try {
      await ChunkedMedia.seal(file, sealed, mediaKey);
      final ref = _storage.ref().child('$folder/$chatId/${_uuid.v4()}.enc');
      final task = ref.putFile(
        sealed,
        SettableMetadata(contentType: 'application/octet-stream'),
      );
      final sub = task.snapshotEvents.listen((snap) {
        if (snap.totalBytes > 0) {
          onProgress?.call(snap.bytesTransferred / snap.totalBytes);
        }
      }, onError: (_) {});
      try {
        await task;
      } finally {
        await sub.cancel();
      }
      return (url: await ref.getDownloadURL(), key: base64.encode(mediaKey));
    } finally {
      try {
        if (sealed.existsSync()) await sealed.delete();
      } catch (_) {}
    }
  }

  // ─── Upload Post Image ────────────────────────────────────────────────────
  Future<String> uploadPostImage({
    required File imageFile,
    required String userId,
  }) async {
    final compressed = await _compressImage(imageFile, quality: 75);
    final fileName = '${_uuid.v4()}.jpg';
    final ref = _storage.ref().child('story_images/$userId/$fileName');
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
    try {
      final dir = await getTemporaryDirectory();
      final targetPath = path.join(
        dir.path,
        '${path.basenameWithoutExtension(file.path)}_${_uuid.v4().substring(0, 8)}_c.jpg',
      );

      final result = await FlutterImageCompress.compressAndGetFile(
        file.absolute.path,
        targetPath,
        quality: quality,
        minWidth: 1600,
        minHeight: 1600,
        format: CompressFormat.jpeg,
      );

      // If compression somehow fails, return original
      return result != null ? File(result.path) : file;
    } catch (_) {
      return file;
    }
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

    /// Storage folder (stories use `story_images`, readable by friends).
    String folder = 'chat_videos',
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
      final ref = _storage.ref().child('$folder/$chatId/$fileName');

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
        final ref = _storage.ref().child('$folder/$chatId/$fileName');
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
    String folder = 'chat_videos',
  }) async {
    try {
      final thumbnailBytes = await _videoFrame(videoPath, quality: 75);

      if (thumbnailBytes == null) return null;

      // Upload thumbnail
      final fileName = '${_uuid.v4()}_thumb.jpg';
      final ref = _storage.ref().child('$folder/$chatId/$fileName');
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
