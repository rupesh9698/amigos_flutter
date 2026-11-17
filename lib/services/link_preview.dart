import 'dart:convert';

import 'package:http/http.dart' as http;

/// Builds a small preview (title, description) for the first link in a
/// message.
///
/// It is fetched by the **sender's** phone and travels inside the encrypted
/// message, so the people receiving it never contact the website just by
/// seeing the preview.
class LinkPreview {
  LinkPreview._();

  static final RegExp _url = RegExp(r'https?://[^\s]+', caseSensitive: false);

  static String? firstUrl(String text) => _url.firstMatch(text)?.group(0);

  /// Returns `{u, t, d}` or null (no link, no title, too slow, …).
  static Future<Map<String, dynamic>?> fetch(String text) async {
    final url = firstUrl(text);
    if (url == null) return null;
    try {
      final uri = Uri.parse(url);
      final client = http.Client();
      try {
        final request = http.Request('GET', uri)
          ..followRedirects = true
          ..headers['User-Agent'] =
              'Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120 Mobile Safari/537.36'
          ..headers['Accept'] = 'text/html';
        final response = await client
            .send(request)
            .timeout(const Duration(milliseconds: 2500));
        if (response.statusCode != 200) return null;
        final type = response.headers['content-type'] ?? '';
        if (!type.contains('html')) return null;

        // The tags we need are in <head>: read at most ~120 KB.
        final bytes = <int>[];
        await for (final chunk in response.stream.timeout(
          const Duration(milliseconds: 2500),
        )) {
          bytes.addAll(chunk);
          if (bytes.length > 120000) break;
        }
        final html = utf8.decode(bytes, allowMalformed: true);

        final title = _clean(
          _meta(html, 'og:title') ??
              _meta(html, 'twitter:title') ??
              RegExp(
                r'<title[^>]*>([^<]*)</title>',
                caseSensitive: false,
              ).firstMatch(html)?.group(1),
        );
        if (title.isEmpty) return null;
        final description = _clean(
          _meta(html, 'og:description') ?? _meta(html, 'description'),
        );
        return {
          'u': url,
          't': title.length > 120 ? '${title.substring(0, 120)}…' : title,
          if (description.isNotEmpty)
            'd': description.length > 200
                ? '${description.substring(0, 200)}…'
                : description,
        };
      } finally {
        client.close();
      }
    } catch (_) {
      return null;
    }
  }

  static String? _meta(String html, String name) {
    final escaped = RegExp.escape(name);
    final a = RegExp(
      '<meta[^>]+(?:property|name)=["\']$escaped["\'][^>]*content=["\']([^"\']*)["\']',
      caseSensitive: false,
    ).firstMatch(html);
    if (a != null) return a.group(1);
    return RegExp(
      '<meta[^>]+content=["\']([^"\']*)["\'][^>]*(?:property|name)=["\']$escaped["\']',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
  }

  static String _clean(String? raw) {
    if (raw == null) return '';
    return raw
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
