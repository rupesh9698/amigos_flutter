import 'dart:io';

import 'package:flutter/services.dart';

/// Android helpers for chat notifications (no-ops elsewhere). Every call
/// is best-effort: a failure only means a plainer notification.
class AmigosNative {
  AmigosNative._();

  static const MethodChannel _channel = MethodChannel('amigos/native');

  /// Publishes a conversation shortcut [id] (use it as the notification's
  /// shortcutId) with the person's [name] and round photo [iconPath].
  static Future<bool> pushConversation({
    required String id,
    required String name,
    String? iconPath,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('pushConversation', {
            'id': id,
            'name': name,
            'icon': iconPath,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// The phone's `Android/media/<package>` folder; works in every isolate.
  static Future<String?> mediaDir() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('mediaDir');
    } catch (_) {
      return null;
    }
  }

  static Future<void> removeConversation(String id) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('removeConversation', {'id': id});
    } catch (_) {}
  }

  /// Turns the screen off while the phone is held to the ear (on = true),
  /// like a normal phone call. Turn it off again when the call ends or the
  /// speaker / video is on.
  static Future<void> proximityScreenOff(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('proximity', {'on': on});
    } catch (_) {}
  }

  /// Offers the file at [path] (inside the cache's `open/` folder) to the
  /// apps that can open a [mime] file. False if no app can.
  static Future<bool> openFile(String path, String mime) async {
    if (!Platform.isAndroid) return false;
    try {
      final r = await _channel.invokeMethod<String>('openFile', {
        'path': path,
        'mime': mime,
      });
      return r == 'done';
    } catch (_) {
      return false;
    }
  }

  /// Page count and page sizes of a PDF, or null if it cannot be read
  /// (password-protected or damaged).
  static Future<({int pages, List<double> ratios})?> pdfInfo(
    String path,
  ) async {
    if (!Platform.isAndroid) return null;
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('pdfInfo', {
        'path': path,
      });
      if (r == null) return null;
      final w = List<int>.from(r['widths'] as List);
      final h = List<int>.from(r['heights'] as List);
      return (
        pages: r['pages'] as int,
        ratios: [
          for (var i = 0; i < w.length; i++) h[i] / (w[i] == 0 ? 1 : w[i]),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  /// Renders PDF page [index] (0-based) [width] pixels wide into the PNG
  /// file [out]. Returns [out], or null.
  static Future<String?> pdfPage(
    String path,
    int index,
    int width,
    String out,
  ) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('pdfPage', {
        'path': path,
        'index': index,
        'width': width,
        'out': out,
      });
    } catch (_) {
      return null;
    }
  }

  /// A content:// address the system UI may read, for a file inside the
  /// cache's `notif/` folder. Null if not possible.
  static Future<String?> contentUri(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('contentUri', {'path': path});
    } catch (_) {
      return null;
    }
  }

  /// Trims / crops / rotates / mutes the video at [input] into [output]
  /// (H.264 MP4). [crop] is left, top, right, bottom as fractions (0..1) of
  /// the upright picture before rotating; [rotate] is 0, 90, 180 or 270
  /// degrees clockwise. Returns [output], or throws on failure.
  static Future<String> editVideo({
    required String input,
    required String output,
    int startMs = 0,
    int endMs = -1,
    int rotate = 0,
    List<double> crop = const [0, 0, 1, 1],
    bool mute = false,
  }) async {
    if (!Platform.isAndroid) throw UnsupportedError('Android only');
    final r = await _channel.invokeMethod<String>('editVideo', {
      'input': input,
      'output': output,
      'startMs': startMs,
      'endMs': endMs,
      'rotate': rotate,
      'left': crop[0],
      'top': crop[1],
      'right': crop[2],
      'bottom': crop[3],
      'mute': mute,
    });
    if (r == null) throw StateError('Video export failed');
    return r;
  }

  /// Size as shown, length and a strip of [count] small JPEG frames of a
  /// video, for the trim bar of the video editor.
  static Future<VideoInfo?> videoFrames(
    String path, {
    int count = 8,
    int height = 96,
  }) async {
    if (!Platform.isAndroid) return null;
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>(
        'videoFrames',
        {'path': path, 'count': count, 'height': height},
      );
      if (m == null) return null;
      return VideoInfo(
        duration: Duration(milliseconds: (m['durationMs'] as num?)?.toInt() ?? 0),
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
        frames: [
          for (final f in (m['frames'] as List? ?? const []))
            if (f is Uint8List) f,
        ],
      );
    } catch (_) {
      return null;
    }
  }

  /// What another app shared to Amigos and is waiting to be sent, as JSON
  /// (`files`: [{path, name, mime}], `text`, `subject`), or null. Taking it
  /// removes it.
  static Future<String?> takeShare() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('takeShare');
    } catch (_) {
      return null;
    }
  }
}

/// Facts about a video from [AmigosNative.videoFrames].
class VideoInfo {
  final Duration duration;

  /// As shown on screen (after the file's rotation).
  final int width;
  final int height;
  final List<Uint8List> frames;

  const VideoInfo({
    required this.duration,
    required this.width,
    required this.height,
    required this.frames,
  });
}
