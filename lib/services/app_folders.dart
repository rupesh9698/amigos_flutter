import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Where Amigos keeps files on the phone, the way WhatsApp does:
///
/// ```
/// Android/media/com.chat.amigos/Amigos/
///   Media/
///     Images/ Videos/ Stickers/ Voice/ Documents/   from chats
///     Profile/    profile photos (hidden from the gallery)
///     .Story/     story cache, cleared after two days
///     .Thumbs/    video thumbnails (hidden from the gallery)
///   Databases/    daily encrypted copy of the chat history
///   Backups/      encrypted copy of the app's settings
/// ```
///
/// `Android/media/<package>` needs no storage permission, and it is kept when
/// the app is uninstalled, so a reinstall can restore from it. On iOS (and
/// if anything goes wrong) the same layout lives in the app's own documents.
class AppFolders {
  AppFolders._();

  static const MethodChannel _channel = MethodChannel('amigos/pip');
  static Directory? _root;

  static Future<Directory> root() async {
    final cached = _root;
    if (cached != null) return cached;
    Directory? base;
    if (Platform.isAndroid) {
      try {
        final path = await _channel.invokeMethod<String>('mediaDir');
        if (path != null && path.isNotEmpty) base = Directory(path);
      } catch (e) {
        debugPrint('media folder unavailable: $e');
      }
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'Amigos'));
    try {
      dir.createSync(recursive: true);
    } catch (e) {
      // Shared storage not mounted: fall back to private storage.
      debugPrint('cannot create ${dir.path}: $e');
      final docs = await getApplicationDocumentsDirectory();
      return _root = Directory(p.join(docs.path, 'Amigos'))
        ..createSync(recursive: true);
    }
    return _root = dir;
  }

  static Future<Directory> _sub(String name, {bool hidden = false}) async {
    final dir = Directory(p.join((await root()).path, name));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    if (hidden) {
      final marker = File(p.join(dir.path, '.nomedia'));
      if (!marker.existsSync()) marker.createSync();
    }
    return dir;
  }

  static Future<Directory> media() => _sub('Media');

  /// Video thumbnails: kept out of the phone's gallery.
  static Future<Directory> thumbs() =>
      _sub(p.join('Media', '.Thumbs'), hidden: true);

  /// Story photos and videos, cached while they are in the Story tab.
  static Future<Directory> story() =>
      _sub(p.join('Media', '.Story'), hidden: true);

  static Future<Directory> databases() => _sub('Databases', hidden: true);

  static Future<Directory> backups() => _sub('Backups', hidden: true);
}
