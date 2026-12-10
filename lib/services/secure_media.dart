import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;

import '../config/cache_config.dart';
import 'background.dart';
import 'e2e/e2e_service.dart';

/// Profile photos, group photos and stories are kept encrypted in Storage.
///
/// Each file gets its own random AES-GCM key. The key travels with the
/// file's address in one string, the "reference":
///
///     enc1:<base64url key>:<download URL>
///
/// stored in Firestore (`photo` on users and groups, `media` / `thumb` on
/// stories), where the rules decide who may read it. Anyone who gets hold
/// of the Storage file alone (a leaked link, the bucket) sees only noise.
///
/// Profile photos, group photos and stories are only ever encrypted: a
/// plain download URL (from versions before encryption) is treated as no
/// picture at all.
class SecureMedia {
  SecureMedia._();

  static const String _prefix = 'enc1:';

  static bool isEncrypted(String ref) => ref.startsWith(_prefix);

  /// The Firestore fields for a profile or group picture: the encrypted
  /// reference in `photo` (empty for none). On an existing document the
  /// field of the unencrypted era ([oldField]: `profilePic` / `image`) is
  /// removed; leave [isNew] on for new documents (add / set without merge,
  /// where a removal is not allowed).
  static Map<String, dynamic> photoFields(
    String ref, {
    required String oldField,
    bool isNew = false,
  }) => {
    'photo': isEncrypted(ref) ? ref : '',
    if (!isNew) oldField: FieldValue.delete(),
  };

  /// The picture of a user or group document: its encrypted `photo`, else
  /// none.
  static String readPhoto(Map<String, dynamic> map) {
    final p = map['photo'];
    return p is String && isEncrypted(p) ? p : '';
  }

  /// The download URL inside [ref] (or [ref] itself when it is plain).
  static String urlOf(String ref) {
    if (!isEncrypted(ref)) return ref;
    final i = ref.indexOf(':', _prefix.length);
    return i < 0 ? '' : ref.substring(i + 1);
  }

  static Uint8List? _keyOf(String ref) {
    if (!isEncrypted(ref)) return null;
    final i = ref.indexOf(':', _prefix.length);
    if (i < 0) return null;
    try {
      return base64Url.decode(ref.substring(_prefix.length, i));
    } catch (_) {
      return null;
    }
  }

  /// Encrypts [bytes], uploads them to [path] and returns the reference.
  static Future<String> upload(
    Uint8List bytes,
    String path, {
    void Function(double progress)? onProgress,
  }) async {
    final key = E2eService.newMediaKey();
    final sealed = await sealMediaInBackground(key, bytes);
    final ref = FirebaseStorage.instance.ref(path);
    final task = ref.putData(
      sealed,
      SettableMetadata(contentType: 'application/octet-stream'),
    );
    StreamSubscription<TaskSnapshot>? sub;
    if (onProgress != null) {
      sub = task.snapshotEvents.listen((s) {
        if (s.totalBytes > 0) onProgress(s.bytesTransferred / s.totalBytes);
      }, onError: (_) {});
    }
    try {
      await task;
    } finally {
      await sub?.cancel();
    }
    final url = await ref.getDownloadURL();
    // No ':' can appear in base64url, so the first one after the key
    // always starts the URL.
    final out = '$_prefix${base64Url.encode(key)}:$url';
    // The uploader sees the new picture at once, without downloading back
    // what it has just sent...
    if (bytes.length <= 2 * 1024 * 1024) {
      _memory[out] = bytes;
      _memoryBytes += bytes.length;
    }
    // ...also after the app restarts: the encrypted copy goes into the disk
    // cache too (memory alone was gone after a restart).
    try {
      await _cacheFor(out, story: path.startsWith('story'))
          .putFile(url, sealed, key: _cacheKey(out), fileExtension: 'enc')
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // Only a shortcut: it is downloaded when first needed instead.
    }
    return out;
  }

  static Future<String> uploadFile(
    File file,
    String path, {
    void Function(double progress)? onProgress,
  }) async => upload(await file.readAsBytes(), path, onProgress: onProgress);

  // ── Reading ────────────────────────────────────────────────────────────

  /// Small pictures (avatars, story covers) kept decrypted in memory.
  static final LinkedHashMap<String, Uint8List> _memory = LinkedHashMap();
  static int _memoryBytes = 0;
  static const int _memoryLimit = 24 * 1024 * 1024;
  static final Map<String, Future<Uint8List>> _loading = {};

  static CacheManager _cacheFor(String ref, {bool story = false}) =>
      story ? StoryCacheManager.instance : ProfileCacheManager.instance;

  /// The decrypted bytes of [ref]. The encrypted file is cached on disk
  /// (it is useless without the key); small results stay in memory.
  static String _cacheKey(String ref) =>
      sha1.convert(utf8.encode(ref)).toString();

  static Future<Uint8List> bytes(String ref, {bool story = false}) {
    final hit = _memory.remove(ref);
    if (hit != null) {
      _memory[ref] = hit; // most recently used last
      return SynchronousFuture(hit);
    }
    return _loading[ref] ??= _load(ref, story).whenComplete(() {
      // A block body: an arrow would return the removed Future (this very
      // one), and whenComplete waits for a returned Future, for ever.
      _loading.remove(ref);
    });
  }

  /// Tries a couple of times before giving up: a picture that failed once
  /// (a weak signal at start-up, a cut connection) must not stay missing.
  static Future<Uint8List> _load(String ref, bool story) async {
    Object error = StateError('not loaded');
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(seconds: attempt * 3));
      }
      try {
        return await _loadOnce(ref, story);
      } on StateError catch (e) {
        _log(ref, attempt, e);
        rethrow; // a bad reference stays bad
      } on HttpException catch (e) {
        _log(ref, attempt, e);
        // Gone or not allowed: asking again will not help.
        if (e.message.startsWith('HTTP 4')) rethrow;
        error = e;
      } catch (e) {
        _log(ref, attempt, e);
        error = e;
      }
    }
    throw error;
  }

  /// One line per failed try, naming the file only by a short fingerprint:
  /// the reference holds the key, and the URL a download token.
  static void _log(String ref, int attempt, Object e) {
    final what = _clean(e is HttpException ? e.message : '$e');
    final id = _cacheKey(ref).substring(0, 8);
    debugPrint(
      'SecureMedia: $id try ${attempt + 1} failed: '
      '${e.runtimeType}: ${what.length > 160 ? what.substring(0, 160) : what}',
    );
  }

  /// Error text without any URL (download tokens) in it.
  static String _clean(String text) =>
      text.replaceAll(RegExp(r'https?://\S+'), '<url>');

  static Future<Uint8List> _loadOnce(String ref, bool story) async {
    final url = urlOf(ref);
    if (!isEncrypted(ref) || url.isEmpty) {
      throw StateError('bad media reference');
    }
    // Keyed by the whole reference: a re-uploaded photo keeps its path and
    // download URL but has a new key, so a URL key would hand back the old
    // file and the new key could not open it.
    final cache = _cacheFor(ref, story: story);
    final cacheKey = _cacheKey(ref);
    final data = await _sealed(cache, url, cacheKey);
    final key = _keyOf(ref);
    if (key == null) throw StateError('bad media reference');
    final Uint8List plain;
    try {
      plain = await openMediaInBackground(key, data);
    } catch (_) {
      // A file that cannot be opened must not stay cached under this
      // reference, or the picture would stay broken for good: the next try
      // downloads it again.
      await cache.removeFile(cacheKey).catchError((_) {});
      rethrow;
    }
    if (plain.length <= 2 * 1024 * 1024) {
      _memory[ref] = plain;
      _memoryBytes += plain.length;
      while (_memoryBytes > _memoryLimit && _memory.isNotEmpty) {
        final first = _memory.keys.first;
        _memoryBytes -= _memory.remove(first)!.length;
      }
    }
    return plain;
  }

  /// No data for this long: the connection is stuck, start again.
  static const Duration _stall = Duration(seconds: 20);

  /// The encrypted file of [url]: from the disk cache, else downloaded.
  ///
  /// Downloaded here rather than by the cache manager: its download has no
  /// timeout, and one stuck connection (common on mobile networks) kept the
  /// picture loading for ever, as every later try joined the same request.
  static Future<Uint8List> _sealed(
    CacheManager cache,
    String url,
    String cacheKey,
  ) async {
    try {
      // Bounded: a cache that does not answer must not keep the picture
      // loading for ever (it is simply downloaded instead).
      final hit = await cache
          .getFileFromCache(cacheKey)
          .timeout(const Duration(seconds: 5));
      if (hit != null && await hit.file.exists()) {
        return await hit.file.readAsBytes();
      }
    } catch (_) {
      // Broken or slow cache entry: download again.
    }
    Object error = StateError('download failed');
    for (var attempt = 0; attempt < 3; attempt++) {
      final client = http.Client();
      try {
        final res = await client
            .send(http.Request('GET', Uri.parse(url)))
            .timeout(_stall);
        if (res.statusCode != 200) {
          throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
        }
        final out = BytesBuilder(copy: false);
        await for (final chunk in res.stream.timeout(_stall)) {
          out.add(chunk);
        }
        final data = out.takeBytes();
        unawaited(
          cache
              .putFile(url, data, key: cacheKey, fileExtension: 'enc')
              .then((_) {}, onError: (_) {}),
        );
        return data;
      } on HttpException catch (e) {
        error = e;
        // Gone or not allowed: trying again will not help.
        if (!e.message.startsWith('HTTP 5')) break;
      } catch (e) {
        error = e;
      } finally {
        client.close();
      }
      await Future<void>.delayed(Duration(seconds: 1 + attempt * 2));
    }
    throw error;
  }

  /// A decrypted copy of [ref] in the app's private temporary folder (for
  /// the video player, which needs a file).
  static Future<File> file(String ref, {String ext = 'mp4'}) async {
    final url = urlOf(ref);
    final key = _keyOf(ref);
    if (!isEncrypted(ref) || url.isEmpty || key == null) {
      throw StateError('bad media reference');
    }
    final dir = Directory('${Directory.systemTemp.path}/secure_media');
    await dir.create(recursive: true);
    final name = _cacheKey(ref);
    final out = File('${dir.path}/$name.$ext');
    if (await out.exists() && await out.length() > 0) return out;
    final sealed = await _sealed(
      StoryCacheManager.instance,
      url,
      _cacheKey(ref),
    );
    final plain = await openMediaInBackground(key, sealed);
    await out.writeAsBytes(plain, flush: true);
    return out;
  }

  /// An ImageProvider for the encrypted [ref] (decoded at about [width]
  /// pixels when given: avatars need no full-size picture in memory).
  static ImageProvider image(String ref, {bool story = false, int? width}) =>
      SecureImageProvider(ref, story: story, width: width);
}

/// Loads, decrypts and decodes an `enc1:` reference.
///
/// A picture that could not be loaded is dropped from Flutter's image cache
/// straight away. Otherwise the failure stayed cached for the rest of the
/// session, and every avatar showing that person kept showing initials
/// even once the connection was fine again.
@immutable
class SecureImageProvider extends ImageProvider<SecureImageProvider> {
  final String ref;
  final bool story;

  /// Decode so the shorter side is about this many pixels (null: full size).
  final int? width;
  const SecureImageProvider(this.ref, {this.story = false, this.width});

  @override
  Future<SecureImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    SecureImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      _decode(decode).catchError((Object e, StackTrace st) {
        // After this frame: the cache is still adding the entry now.
        scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
        Error.throwWithStackTrace(e, st);
      }),
    );
  }

  Future<ImageInfo> _decode(ImageDecoderCallback decode) async {
    final data = await SecureMedia.bytes(ref, story: story);
    final buffer = await ui.ImmutableBuffer.fromUint8List(data);
    final w = width;
    final codec = await decode(
      buffer,
      getTargetSize: w == null
          ? null
          : (iw, ih) => iw <= ih
                ? ui.TargetImageSize(width: w < iw ? w : null)
                : ui.TargetImageSize(height: w < ih ? w : null),
    );
    final frame = await codec.getNextFrame();
    return ImageInfo(image: frame.image);
  }

  @override
  bool operator ==(Object other) =>
      other is SecureImageProvider &&
      other.ref == ref &&
      other.story == story &&
      other.width == width;

  @override
  int get hashCode => Object.hash(ref, story, width);
}

/// Drop-in for CachedNetworkImage that also shows encrypted references.
class SecureNetworkImage extends StatelessWidget {
  final String imageUrl;
  final BoxFit? fit;
  final double? width;
  final double? height;
  final bool story;
  final CacheManager? cacheManager;
  final WidgetBuilder? placeholder;
  final WidgetBuilder? errorWidget;

  const SecureNetworkImage({
    super.key,
    required this.imageUrl,
    this.fit,
    this.width,
    this.height,
    this.story = false,
    this.cacheManager,
    this.placeholder,
    this.errorWidget,
  });

  @override
  Widget build(BuildContext context) {
    if (!SecureMedia.isEncrypted(imageUrl)) {
      return CachedNetworkImage(
        imageUrl: imageUrl,
        fit: fit,
        width: width,
        height: height,
        cacheManager: cacheManager,
        placeholder: placeholder == null ? null : (c, _) => placeholder!(c),
        errorWidget: errorWidget == null ? null : (c, _, _) => errorWidget!(c),
      );
    }
    return Builder(
      builder: (c) => RetryingSecureImage(
        ref: imageUrl,
        story: story,
        fit: fit ?? BoxFit.cover,
        width: width,
        height: height,
        placeholder: placeholder?.call(c) ?? const SizedBox.shrink(),
        error: errorWidget?.call(c),
      ),
    );
  }
}

/// An encrypted picture (profile, group, story) that keeps trying.
///
/// While it loads, and if it fails, [placeholder] shows. A failed picture
/// is tried again after 10 s, 30 s and then every minute while it is on
/// screen, so a weak connection at start-up no longer leaves someone
/// without their photo until the app is restarted.
class RetryingSecureImage extends StatefulWidget {
  final String ref;
  final double? width;
  final double? height;
  final int? decodeWidth;
  final BoxFit fit;
  final bool story;
  final Widget placeholder;

  /// Shown instead of [placeholder] once loading has failed (defaults to
  /// [placeholder]).
  final Widget? error;

  /// Told when the picture is on screen (story viewer: start the timer);
  /// may be told more than once.
  final VoidCallback? onShown;

  /// Told when loading failed (story viewer: move on).
  final VoidCallback? onFailed;

  const RetryingSecureImage({
    super.key,
    required this.ref,
    required this.placeholder,
    this.width,
    this.height,
    this.decodeWidth,
    this.fit = BoxFit.cover,
    this.story = false,
    this.error,
    this.onShown,
    this.onFailed,
  });

  @override
  State<RetryingSecureImage> createState() => _RetryingSecureImageState();
}

class _RetryingSecureImageState extends State<RetryingSecureImage> {
  int _attempt = 0;
  Timer? _retry;

  @override
  void didUpdateWidget(RetryingSecureImage old) {
    super.didUpdateWidget(old);
    if (old.ref != widget.ref) {
      _retry?.cancel();
      _retry = null;
      _attempt = 0;
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  void _failed() {
    if (_retry != null) return;
    widget.onFailed?.call();
    final wait = switch (_attempt) {
      0 => 10,
      1 => 30,
      _ => 60,
    };
    _retry = Timer(Duration(seconds: wait), () {
      _retry = null;
      // The failed picture has already left the image cache: a new Image
      // loads it again.
      if (mounted) setState(() => _attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Image(
      key: ValueKey(_attempt),
      image: SecureImageProvider(
        widget.ref,
        story: widget.story,
        width: widget.decodeWidth,
      ),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, sync) {
        if (frame == null && !sync) return widget.placeholder;
        final shown = widget.onShown;
        if (shown != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) shown();
          });
        }
        return child;
      },
      errorBuilder: (context, error, stack) {
        if (_retry == null) {
          final id = SecureMedia._cacheKey(widget.ref).substring(0, 8);
          final text = SecureMedia._clean('$error');
          debugPrint(
            'SecureMedia: $id not shown (round ${_attempt + 1}): '
            '${error.runtimeType}: '
            '${text.length > 160 ? text.substring(0, 160) : text}',
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _failed();
        });
        return widget.error ?? widget.placeholder;
      },
    );
  }
}
