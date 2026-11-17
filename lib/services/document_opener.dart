import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../screens/chat/pdf_viewer_screen.dart';
import '../widgets/common/animations.dart' show showAppSnack;

/// Opens a received (or sent) document:
///  - PDFs in Amigos itself (Android's own PDF renderer: works on every
///    phone, also ones with no PDF app installed);
///  - anything else in the apps that can open it ("Open with"), under its
///    real name; if none can, the share sheet (e.g. to Drive or Files).
class DocumentOpener {
  DocumentOpener._();

  static const Map<String, String> _types = {
    '.pdf': 'application/pdf',
    '.doc': 'application/msword',
    '.docx':
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    '.xls': 'application/vnd.ms-excel',
    '.xlsx':
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    '.ppt': 'application/vnd.ms-powerpoint',
    '.pptx':
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    '.odt': 'application/vnd.oasis.opendocument.text',
    '.ods': 'application/vnd.oasis.opendocument.spreadsheet',
    '.odp': 'application/vnd.oasis.opendocument.presentation',
    '.rtf': 'application/rtf',
    '.txt': 'text/plain',
    '.csv': 'text/csv',
    '.html': 'text/html',
    '.htm': 'text/html',
    '.xml': 'text/xml',
    '.json': 'application/json',
    '.epub': 'application/epub+zip',
    '.zip': 'application/zip',
    '.rar': 'application/vnd.rar',
    '.7z': 'application/x-7z-compressed',
    '.apk': 'application/vnd.android.package-archive',
    '.mp3': 'audio/mpeg',
    '.m4a': 'audio/mp4',
    '.wav': 'audio/wav',
    '.ogg': 'audio/ogg',
    '.mp4': 'video/mp4',
    '.mkv': 'video/x-matroska',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.png': 'image/png',
    '.webp': 'image/webp',
    '.gif': 'image/gif',
    '.vcf': 'text/x-vcard',
  };

  static String mimeOf(String name) =>
      _types[p.extension(name).toLowerCase()] ?? '*/*';

  /// [path] is the file on this phone, [name] its real name.
  static Future<void> open(
    BuildContext context, {
    required String path,
    required String name,
  }) async {
    if (!File(path).existsSync()) {
      showAppSnack(context, 'This file is no longer on this phone'.tr);
      return;
    }
    final display = name.isEmpty ? p.basename(path) : name;
    if (mimeOf(display) == 'application/pdf' && Platform.isAndroid) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(path: path, name: display),
        ),
      );
      return;
    }
    await openElsewhere(context, path: path, name: display);
  }

  /// "Open with" another app; the share sheet if no app can open it.
  static Future<void> openElsewhere(
    BuildContext context, {
    required String path,
    required String name,
  }) async {
    final copy = await namedCopy(path, name);
    final opened = await AmigosNative.openFile(copy, mimeOf(name));
    if (opened || !context.mounted) return;
    final share = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.insert_drive_file_outlined, size: 34),
        title: Text('No app can open this file'.tr),
        content: Text(
          'Share it to another app (like Drive or Files) to open or save it.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text('Share'.tr),
          ),
        ],
      ),
    );
    if (share == true) await shareFile(path, name);
  }

  static Future<void> shareFile(String path, String name) async {
    try {
      final copy = await namedCopy(path, name);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(copy, mimeType: mimeOf(name))]),
      );
    } catch (_) {}
  }

  /// A copy under the file's real name in cache/open/ (the folder other
  /// apps may be given). Reused while it is still there.
  static Future<String> namedCopy(String path, String name) async {
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'open'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    final target = File(
      p.join(dir.path, safe.isEmpty ? p.basename(path) : safe),
    );
    final source = File(path);
    if (!target.existsSync() || target.lengthSync() != source.lengthSync()) {
      await source.copy(target.path);
    }
    return target.path;
  }
}
