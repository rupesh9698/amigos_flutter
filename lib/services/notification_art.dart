import 'secure_media.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/message_model.dart';
import 'app_settings.dart';
import 'chat_repository.dart';

/// Pictures for chat notifications: round profile photos and a small copy
/// of a photo / video frame / sticker. Kept in the app's private cache
/// (`cache/notif/`), the only folder the system UI is allowed to read.
/// Everything is best-effort: null means "show it without a picture".
class NotificationArt {
  NotificationArt._();

  static const int _avatarSize = 192;
  static const int _previewSize = 720;

  static Future<Directory> _dir() async {
    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'notif'),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Deletes every cached notification picture.
  static Future<void> clear() async {
    try {
      final dir = Directory(
        p.join((await getTemporaryDirectory()).path, 'notif'),
      );
      if (dir.existsSync()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  static String _hash(String s) =>
      sha1.convert(utf8.encode(s)).toString().substring(0, 16);

  /// A round PNG of the photo at [url] (cached per photo). Null if there is
  /// no photo or it cannot be fetched quickly.
  static Future<String?> avatar(String? url) async {
    // Profile photos are always encrypted (see SecureMedia).
    if (url == null || !SecureMedia.isEncrypted(url)) return null;
    try {
      final file = File(p.join((await _dir()).path, 'av_${_hash(url)}.png'));
      if (file.existsSync() && file.lengthSync() > 0) return file.path;
      final List<int> bytes = await SecureMedia.bytes(
        url,
      ).timeout(const Duration(seconds: 10));
      final round = await _circle(bytes);
      if (round == null) return null;
      await file.writeAsBytes(round, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  static Future<List<int>?> _circle(List<int> bytes) async {
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(bytes),
      targetWidth: _avatarSize,
      targetHeight: _avatarSize,
    );
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const size = Size(_avatarSize * 1.0, _avatarSize * 1.0);
    canvas.clipPath(Path()..addOval(Offset.zero & size));
    paintImage(
      canvas: canvas,
      rect: Offset.zero & size,
      image: image,
      fit: BoxFit.cover,
    );
    final out = await recorder.endRecording().toImage(_avatarSize, _avatarSize);
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    out.dispose();
    return png?.buffer.asUint8List();
  }

  /// A small copy of [m]'s picture (photo, video frame or sticker) for the
  /// expanded notification. Only
  /// when the user's auto-download setting allows fetching it now; never
  /// for view-once media.
  static Future<String?> preview(MessageModel m) async {
    if (m.extra['vo'] == true || m.isDeleted) return null;
    try {
      final repo = ChatRepository.instance;
      String? source;
      switch (m.type) {
        case MessageType.image:
        case MessageType.sticker:
          source = repo.localFilePath(m);
          if (source == null &&
              await AppSettings.instance.mayAutoDownload(video: false)) {
            source = await repo
                .downloadMedia(m)
                .timeout(const Duration(seconds: 15));
          }
        case MessageType.video:
          source =
              repo.localThumbPath(m) ??
              await repo
                  .downloadThumbnail(m)
                  .timeout(const Duration(seconds: 10));
        default:
          return null;
      }
      if (source == null || !File(source).existsSync()) return null;
      final target = p.join((await _dir()).path, 'pv_${m.id}.jpg');
      if (!File(target).existsSync()) {
        final small = await FlutterImageCompress.compressAndGetFile(
          source,
          target,
          minWidth: _previewSize,
          minHeight: _previewSize,
          quality: 80,
          format: CompressFormat.jpeg,
        );
        if (small == null) return null;
      }
      return target;
    } catch (_) {
      return null;
    }
  }

  /// Removes previews older than two days (avatars are kept: they are
  /// reused for every message).
  static Future<void> tidy() async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 2));
      for (final f in (await _dir()).listSync()) {
        if (f is File &&
            p.basename(f.path).startsWith('pv_') &&
            f.lastModifiedSync().isBefore(cutoff)) {
          f.deleteSync();
        }
      }
    } catch (_) {}
  }
}
