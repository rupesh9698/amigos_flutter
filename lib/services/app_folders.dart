import 'dart:io';

import 'package:amigos_native/amigos_native.dart';
import 'package:flutter/foundation.dart';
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

  static Directory? _root;

  static Future<Directory> root() async {
    final cached = _root;
    if (cached != null) return cached;
    Directory? base;
    if (Platform.isAndroid) {
      // Asked of a plugin, which also runs behind a notification with the
      // app closed. (The activity used to be asked; with no activity there,
      // photos were saved in the app's private folder, where the opened app
      // never looked: "Photo not available".)
      final path = await AmigosNative.mediaDir();
      if (path != null && path.isNotEmpty) base = Directory(path);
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

  static Future<void>? _rescue;

  /// Moves media that earlier versions saved in the app's private folder
  /// (see [root]) to where it belongs, so those messages show again.
  static Future<void> rescueMisplaced() => _rescue ??= _rescueMisplaced();

  static Future<void> _rescueMisplaced() async {
    if (!Platform.isAndroid) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final wrong = Directory(p.join(docs.path, 'Amigos', 'Media'));
      final right = await media();
      if (!await wrong.exists() || p.equals(wrong.path, right.path)) return;
      await for (final e in wrong.list(recursive: true, followLinks: false)) {
        if (e is! File || e.path.endsWith('.part')) continue;
        if (p.basename(e.path) == '.nomedia') continue;
        try {
          final target = File(
            p.join(right.path, p.relative(e.path, from: wrong.path)),
          );
          // Never over another file.
          if (await target.exists()) continue;
          await target.parent.create(recursive: true);
          // Another volume, so it is copied; under a temporary name until
          // it is all there.
          final tmp = await e.copy('${target.path}.part');
          await tmp.rename(target.path);
          await e.delete();
        } catch (err) {
          debugPrint('could not move a media file: $err');
        }
      }
    } catch (e) {
      debugPrint('media rescue failed: $e');
    }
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
