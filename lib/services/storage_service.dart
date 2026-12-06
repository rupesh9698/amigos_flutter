import 'dart:async';
import 'secure_media.dart';
import 'e2e/chunked_media.dart';
import 'background.dart';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_compress/video_compress.dart';

import 'e2e/e2e_service.dart';

/// Where a large upload keeps its progress between tries, so a broken
/// upload (poor network, app closed) carries on instead of starting over.
class UploadMemory {
  final Future<String?> Function() read;
  final Future<void> Function(String? value) write;
  const UploadMemory({required this.read, required this.write});
}

class StorageService {
  final FirebaseStorage _storage = FirebaseStorage.instance;
  final Uuid _uuid = const Uuid();

  // ─── Upload Profile Picture ───────────────────────────────────────────────
  Future<String> uploadProfilePicture({
    required File imageFile,
    required String userId,
  }) async {
    final compressed = await _compressImage(imageFile);
    // Encrypted; the key lives in the profile document (see SecureMedia).
    // A new file (and so a new address) for every photo: overwriting one
    // fixed file paired phones still holding the old key with the new
    // file, which they could not open (a grey circle instead of a photo).
    return SecureMedia.uploadFile(
      compressed,
      'profile_pictures/$userId/${DateTime.now().millisecondsSinceEpoch}.enc',
    );
  }

  /// One photo per person: once the profile points at [keep], every other
  /// file in [userId]'s photo folder goes (earlier photos, and leftovers of
  /// uploads that were never saved). Call only after the profile is saved.
  ///
  /// The profile itself decides what stays (not only [keep]: another save
  /// may have finished after this one), and files from the last 10 minutes
  /// are left alone, since they may belong to a save still in progress. They
  /// go at the next photo change.
  Future<void> deleteOtherProfilePictures(
    String userId,
    String keep, {
    bool removed = false,
  }) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .get(const GetOptions(source: Source.server));
      final saved = SecureMedia.readPhoto(doc.data() ?? const {});
      final keepPaths = <String>{
        for (final ref in {keep, saved})
          if (SecureMedia.urlOf(ref).isNotEmpty)
            _storage.refFromURL(SecureMedia.urlOf(ref)).fullPath,
      };
      final recent = DateTime.now()
          .subtract(const Duration(minutes: 10))
          .millisecondsSinceEpoch;
      final files = await _storage.ref('profile_pictures/$userId').listAll();
      for (final f in files.items) {
        if (keepPaths.contains(f.fullPath)) continue;
        // Named <milliseconds>.enc when uploaded.
        final made = int.tryParse(f.name.split('.').first);
        // The photo was removed and the profile has none: nothing recent is
        // waiting to be used either, so every file goes.
        final all = removed && saved.isEmpty;
        if (!all && (made == null || made > recent)) continue;
        await f.delete().catchError((_) {});
      }
    } catch (_) {
      // Tidying only: the next photo change tries again.
    }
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

    /// Large files only: lets a later try resume this upload.
    UploadMemory? memory,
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

    // Large file: encrypt piece by piece into a file and upload that, so
    // the phone never holds the whole file in memory.
    if (memory != null) {
      return _uploadLargeResumable(
        file: file,
        folder: folder,
        chatId: chatId,
        key: mediaKey,
        memory: memory,
        onProgress: onProgress,
      );
    }
    final tmpDir = await getTemporaryDirectory();
    final sealed = File(path.join(tmpDir.path, '${_uuid.v4()}.enc'));
    try {
      await ChunkedMedia.seal(file, sealed, mediaKey);
      final ref = _storage.ref().child('$folder/$chatId/${_uuid.v4()}.enc');
      await _putFile(ref, sealed, onProgress);
      return (url: await ref.getDownloadURL(), key: base64.encode(mediaKey));
    } finally {
      try {
        if (sealed.existsSync()) await sealed.delete();
      } catch (_) {}
    }
  }

  Future<void> _putFile(
    Reference ref,
    File file,
    Function(double progress)? onProgress,
  ) async {
    final task = ref.putFile(
      file,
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
  }

  /// Piece size for resumable uploads (a multiple of 256 KiB).
  static const int _piece = 8 * 1024 * 1024;

  /// A large encrypted file through Storage's resumable upload protocol.
  /// The sealed file, its key and the upload session are remembered in
  /// [memory]: a later try (even after the app restarts) asks the server
  /// how much it already has and sends only the rest.
  Future<({String url, String key})> _uploadLargeResumable({
    required File file,
    required String folder,
    required String chatId,
    required Uint8List key,
    required UploadMemory memory,
    Function(double progress)? onProgress,
  }) async {
    Map<String, dynamic>? state;
    try {
      final raw = await memory.read();
      if (raw != null) state = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {}
    File? sealed = state == null ? null : File('${state['f']}');
    if (state == null || !sealed!.existsSync()) {
      final dir = Directory(
        path.join((await getApplicationSupportDirectory()).path, 'uploads'),
      );
      await dir.create(recursive: true);
      // Leftovers of uploads that never finished (message deleted, …).
      final old = DateTime.now().subtract(const Duration(days: 7));
      try {
        for (final f in dir.listSync().whereType<File>()) {
          if (f.statSync().modified.isBefore(old)) f.deleteSync();
        }
      } catch (_) {}
      sealed = File(path.join(dir.path, '${_uuid.v4()}.enc'));
      await ChunkedMedia.seal(file, sealed, key);
      state = {
        'f': sealed.path,
        'n': '$folder/$chatId/${_uuid.v4()}.enc',
        'k': base64.encode(key),
      };
      await memory.write(jsonEncode(state));
    }
    final name = state['n'] as String;
    final keyText = state['k'] as String;
    final ref = _storage.ref(name);

    Future<void> done() async {
      await memory.write(null);
      try {
        if (sealed!.existsSync()) await sealed.delete();
      } catch (_) {}
    }

    try {
      await _resumableSend(sealed, name, state, memory, onProgress);
    } on _NoResumable catch (e) {
      // The server would not take it this way: a plain upload instead.
      debugPrint('resumable upload unavailable: ${e.reason}');
      await _putFile(ref, sealed, onProgress);
    }
    final url = await ref.getDownloadURL();
    await done();
    return (url: url, key: keyText);
  }

  Future<Map<String, String>> _restHeaders() async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (token == null) throw const _NoResumable('signed out');
    String? appCheck;
    try {
      appCheck = await FirebaseAppCheck.instance.getToken();
    } catch (_) {}
    return {
      'Authorization': 'Firebase $token',
      'X-Firebase-AppCheck': ?appCheck,
      'X-Goog-Upload-Protocol': 'resumable',
    };
  }

  Future<void> _resumableSend(
    File sealed,
    String name,
    Map<String, dynamic> state,
    UploadMemory memory,
    Function(double progress)? onProgress,
  ) async {
    final size = await sealed.length();
    final bucket = _storage.bucket;
    var session = state['u'] as String?;
    var offset = 0;
    var fresh = false;

    if (session != null) {
      // How much does the server have already?
      final r = await http
          .post(
            Uri.parse(session),
            headers: {
              ...await _restHeaders(),
              'X-Goog-Upload-Command': 'query',
            },
          )
          .timeout(const Duration(seconds: 30));
      final status = r.headers['x-goog-upload-status'];
      if (r.statusCode == 200 && status == 'final') return;
      if (r.statusCode == 200 && status == 'active') {
        offset =
            int.tryParse(r.headers['x-goog-upload-size-received'] ?? '') ?? 0;
      } else {
        session = null; // expired or unknown: start a new one
      }
    }

    if (session == null) {
      final uri = Uri.https(
        'firebasestorage.googleapis.com',
        '/v0/b/$bucket/o',
        {'name': name},
      );
      final r = await http
          .post(
            uri,
            headers: {
              ...await _restHeaders(),
              'X-Goog-Upload-Command': 'start',
              'X-Goog-Upload-Header-Content-Length': '$size',
              'X-Goog-Upload-Header-Content-Type': 'application/octet-stream',
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode({
              'name': name,
              'contentType': 'application/octet-stream',
            }),
          )
          .timeout(const Duration(seconds: 30));
      session = r.headers['x-goog-upload-url'];
      if (r.statusCode != 200 || session == null) {
        throw _NoResumable('start ${r.statusCode}');
      }
      state['u'] = session;
      await memory.write(jsonEncode(state));
      fresh = true;
    }

    final raf = await sealed.open();
    try {
      while (offset < size) {
        final length = (size - offset) < _piece ? size - offset : _piece;
        final last = offset + length >= size;
        await raf.setPosition(offset);
        final bytes = await raf.read(length);
        onProgress?.call(offset / size);
        final r = await http
            .post(
              Uri.parse(session),
              headers: {
                ...await _restHeaders(),
                'X-Goog-Upload-Command': last ? 'upload, finalize' : 'upload',
                'X-Goog-Upload-Offset': '$offset',
              },
              body: bytes,
            )
            .timeout(const Duration(minutes: 2));
        if (r.statusCode == 403 && fresh && offset == 0) {
          throw _NoResumable('upload ${r.statusCode}');
        }
        if (r.statusCode != 200) {
          throw HttpException('resumable upload ${r.statusCode}');
        }
        offset += length;
      }
      onProgress?.call(1);
    } finally {
      await raf.close();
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
    return SecureMedia.uploadFile(compressed, 'group_pictures/$groupId.enc');
  }

  // ─── Delete File by URL ───────────────────────────────────────────────────
  Future<void> deleteFileByUrl(String url) async {
    try {
      final ref = _storage.refFromURL(SecureMedia.urlOf(url));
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

/// The resumable protocol is not usable here (fall back to a plain upload).
class _NoResumable implements Exception {
  final String reason;
  const _NoResumable(this.reason);
}
