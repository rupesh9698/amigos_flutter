import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// A GIF from the search.
class GifResult {
  final String id;
  final String previewUrl; // small, for the grid
  final String url; // what is sent
  final double aspect;

  const GifResult({
    required this.id,
    required this.previewUrl,
    required this.url,
    required this.aspect,
  });
}

/// GIF search through KLIPY (free; Tenor's API closed on 30 June 2026).
///
/// The API key is not in the app: it is read from the Firestore document
/// `app_config/keys`, field `klipy`, so it can be changed without an update.
/// Get a free key at klipy.com/developers.
class GifService {
  GifService._();
  static final GifService instance = GifService._();

  String? _key;

  Future<String?> _apiKey() async {
    if (_key != null) return _key;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('app_config')
          .doc('keys')
          .get();
      final key = (doc.data()?['klipy'] ?? '').toString().trim();
      if (key.isNotEmpty) _key = key;
    } catch (_) {}
    return _key;
  }

  Future<bool> get available async => await _apiKey() != null;

  /// KLIPY asks for a per-user id; a one-way hash, never the account id.
  String get _customer {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? 'anon';
    return sha256
        .convert(utf8.encode('amigos:$uid'))
        .toString()
        .substring(0, 24);
  }

  /// Trending GIFs when [query] is empty.
  Future<List<GifResult>> search(String query) async {
    final key = await _apiKey();
    if (key == null) return const [];
    final q = query.trim();
    final uri = Uri.https(
      'api.klipy.com',
      '/api/v1/$key/gifs/${q.isEmpty ? 'trending' : 'search'}',
      {
        'per_page': '40',
        'customer_id': _customer,
        'locale': 'en',
        'content_filter': 'medium',
        if (q.isNotEmpty) 'q': q,
      },
    );
    try {
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      final body = jsonDecode(res.body);
      final page = body is Map ? body['data'] : null;
      final items = page is Map ? page['data'] : page;
      if (items is! List) return const [];
      final out = <GifResult>[];
      for (final r in items) {
        if (r is! Map || r['type'] == 'ad') continue;
        final small = _pick(r, const ['xs', 'sm', 'md']);
        final big = _pick(r, const ['md', 'sm', 'hd']) ?? small;
        if (small == null || big == null) continue;
        final w = (small['width'] as num?)?.toDouble() ?? 1;
        final h = (small['height'] as num?)?.toDouble() ?? 1;
        out.add(
          GifResult(
            id: (r['slug'] ?? r['id'] ?? out.length).toString(),
            previewUrl: small['url'].toString(),
            url: big['url'].toString(),
            aspect: h == 0 ? 1 : w / h,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// The GIF file of one size from an item. Accepts both shapes KLIPY uses:
  /// `file.{size}.gif` and a flat `files.gif`.
  static Map? _pick(Map item, List<String> sizes) {
    final file = item['file'] ?? item['files'];
    if (file is! Map) return null;
    for (final size in sizes) {
      final s = file[size];
      if (s is Map && s['gif'] is Map && (s['gif'] as Map)['url'] != null) {
        return s['gif'] as Map;
      }
    }
    final flat = file['gif'];
    return flat is Map && flat['url'] != null ? flat : null;
  }

  /// Downloads a GIF so it can be sent end-to-end encrypted like any file
  /// (the other person's phone never contacts the GIF service).
  Future<File?> download(GifResult gif) async {
    final res = await http
        .get(Uri.parse(gif.url))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return null;
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/gif_${gif.id}.gif');
    await file.writeAsBytes(res.bodyBytes, flush: true);
    return file;
  }
}
