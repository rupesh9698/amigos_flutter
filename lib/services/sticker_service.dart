import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:google_mlkit_subject_segmentation/google_mlkit_subject_segmentation.dart';
import 'package:path/path.dart' as p;

import 'app_folders.dart';

/// The user's own stickers, made from photos and kept on this phone in
/// Amigos/Media/Stickers/.Mine (hidden from the gallery).
class StickerService {
  StickerService._();
  static final StickerService instance = StickerService._();

  /// Changes whenever a sticker is added or removed.
  final ValueNotifier<int> changes = ValueNotifier(0);

  Future<Directory> _dir() async {
    final media = await AppFolders.media();
    final dir = Directory(p.join(media.path, 'Stickers', '.Mine'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final marker = File(p.join(dir.path, '.nomedia'));
    if (!marker.existsSync()) marker.createSync();
    return dir;
  }

  /// Newest first.
  Future<List<File>> mine() async {
    final dir = await _dir();
    final files =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.png') || f.path.endsWith('.webp'))
            .toList()
          ..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          );
    return files;
  }

  /// Makes a sticker from [photo] (already cropped square). On Android the
  /// background is removed on the phone (ML Kit, nothing is uploaded); where
  /// that is not available the photo is used as it is.
  Future<File> create(File photo, {bool removeBackground = true}) async {
    Uint8List? cutout;
    if (removeBackground && Platform.isAndroid) {
      final segmenter = SubjectSegmenter(
        options: SubjectSegmenterOptions(
          enableForegroundBitmap: true,
          enableForegroundConfidenceMask: false,
          enableMultipleSubjects: SubjectResultOptions(
            enableConfidenceMask: false,
            enableSubjectBitmap: false,
          ),
        ),
      );
      try {
        final result = await segmenter.processImage(
          InputImage.fromFilePath(photo.path),
        );
        cutout = result.foregroundBitmap;
      } catch (e) {
        debugPrint('sticker background removal failed: $e');
      } finally {
        await segmenter.close();
      }
    }

    // 512×512 PNG (transparent where the background was removed).
    final source = cutout ?? await photo.readAsBytes();
    final png = await FlutterImageCompress.compressWithList(
      source,
      minWidth: 512,
      minHeight: 512,
      format: CompressFormat.png,
    );
    final file = File(
      p.join(
        (await _dir()).path,
        '${DateTime.now().millisecondsSinceEpoch}.png',
      ),
    );
    await file.writeAsBytes(png, flush: true);
    changes.value++;
    return file;
  }

  /// Keeps a sticker someone sent (from its file on this phone).
  Future<void> save(File sticker) async {
    final target = File(
      p.join(
        (await _dir()).path,
        '${DateTime.now().millisecondsSinceEpoch}${p.extension(sticker.path).isEmpty ? '.png' : p.extension(sticker.path)}',
      ),
    );
    await sticker.copy(target.path);
    changes.value++;
  }

  Future<void> delete(File sticker) async {
    try {
      await sticker.delete();
    } catch (_) {}
    changes.value++;
  }
}
