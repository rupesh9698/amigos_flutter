import 'secure_media.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config/app_colors.dart';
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

  /// The photo at [url]; without one the first letter of [name], like the
  /// app's own lists; without a letter the app's icon.
  static Future<String?> picture(String? url, String name) async =>
      await avatar(url) ?? await initial(name) ?? await appIcon();

  /// The letter that stands for [name], or null: a phone number or an
  /// emoji has none.
  @visibleForTesting
  static String? letterOf(String name) {
    final text = name.trim();
    if (text.isEmpty) return null;
    final first = text.characters.first;
    return RegExp(r'^[\p{L}\p{N}]', unicode: true).hasMatch(first)
        ? first.toUpperCase()
        : null;
  }

  /// A round picture with the first letter of [name].
  static Future<String?> initial(String name) async {
    final letter = letterOf(name);
    if (letter == null) return null;
    try {
      final file = File(p.join((await _dir()).path, 'lt_${_hash(letter)}.png'));
      if (file.existsSync() && file.lengthSync() > 0) return file.path;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const size = Size(_avatarSize * 1.0, _avatarSize * 1.0);
      canvas.drawOval(
        Offset.zero & size,
        Paint()
          ..isAntiAlias = true
          ..shader = AppColors.brandGradient.createShader(Offset.zero & size),
      );
      final text = TextPainter(
        text: TextSpan(
          text: letter,
          style: const TextStyle(
            color: Color(0xFFFFFFFF),
            fontSize: _avatarSize * 0.46,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(
        canvas,
        size.center(Offset(-text.width / 2, -text.height / 2)),
      );
      text.dispose();
      final png = await _png(recorder);
      if (png == null) return null;
      await file.writeAsBytes(png, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// The app's icon, round.
  static Future<String?> appIcon() async {
    try {
      final file = File(p.join((await _dir()).path, 'app_icon.png'));
      if (file.existsSync() && file.lengthSync() > 0) return file.path;
      final logo = await rootBundle.load('assets/icon/app_logo.png');
      final round = await _circle(logo.buffer.asUint8List());
      if (round == null) return null;
      await file.writeAsBytes(round, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  static Future<List<int>?> _png(ui.PictureRecorder recorder) async {
    final image = await recorder.endRecording().toImage(
      _avatarSize,
      _avatarSize,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return png?.buffer.asUint8List();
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
    final png = await _png(recorder);
    image.dispose();
    return png;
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
