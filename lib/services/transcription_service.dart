import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:whisper_ggml/whisper_ggml.dart';

import 'local_db.dart';
import 'notification_service.dart';

/// Voice messages turned into text, entirely on the phone (OpenAI's Whisper
/// model running locally, nothing is uploaded). The model (~75 MB) is
/// downloaded once, with progress shown in the app and as a notification;
/// transcripts are kept on the phone.
class TranscriptionService {
  TranscriptionService._();
  static final TranscriptionService instance = TranscriptionService._();

  /// "base" tells languages apart far better than "tiny" (which often
  /// wrote Hindi or Marathi speech out as another language).
  static const WhisperModel _model = WhisperModel.base;

  /// A complete base model is about 148 MB; anything much smaller is a
  /// broken download (or an error page).
  static const int _minModelBytes = 120 * 1024 * 1024;

  /// Languages a voice note can be transcribed in ("auto" = detect).
  static const Map<String, String> languages = {
    'auto': 'Detect automatically',
    'en': 'English',
    'hi': 'Hindi',
    'mr': 'Marathi',
    'gu': 'Gujarati',
    'bn': 'Bengali',
    'pa': 'Punjabi',
    'ta': 'Tamil',
    'te': 'Telugu',
    'kn': 'Kannada',
    'ml': 'Malayalam',
    'ur': 'Urdu',
  };

  /// The language a transcript is written in, from its script (and, for
  /// Devanagari, common words that tell Marathi from Hindi).
  static String detectLanguage(String text) {
    final counts = <String, int>{};
    for (final r in text.runes) {
      final code = switch (r) {
        >= 0x0900 && <= 0x097F => 'deva',
        >= 0x0980 && <= 0x09FF => 'bn',
        >= 0x0A00 && <= 0x0A7F => 'pa',
        >= 0x0A80 && <= 0x0AFF => 'gu',
        >= 0x0B80 && <= 0x0BFF => 'ta',
        >= 0x0C00 && <= 0x0C7F => 'te',
        >= 0x0C80 && <= 0x0CFF => 'kn',
        >= 0x0D00 && <= 0x0D7F => 'ml',
        >= 0x0600 && <= 0x06FF => 'ur',
        >= 0x41 && <= 0x5A || >= 0x61 && <= 0x7A => 'en',
        _ => null,
      };
      if (code != null) counts[code] = (counts[code] ?? 0) + 1;
    }
    if (counts.isEmpty) return 'auto';
    final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
    if (top.key != 'deva') return top.key;
    final words = text.split(RegExp(r'[\s,.!?।]+')).toSet();
    const marathi = {
      'आहे',
      'आहेत',
      'नाही',
      'मी',
      'तू',
      'तुम्ही',
      'काय',
      'आणि',
      'मला',
      'तुला',
      'होते',
      'होता',
      'आम्ही',
      'करतो',
      'करते',
      'झाले',
      'केले',
      'पण',
      'खूप',
      'कसे',
      'कधी',
      'इथे',
      'तिथे',
      'आता',
    };
    const hindi = {
      'है',
      'हैं',
      'नहीं',
      'मैं',
      'तुम',
      'आप',
      'क्या',
      'और',
      'मुझे',
      'तुम्हें',
      'था',
      'थी',
      'हम',
      'करता',
      'करती',
      'हुआ',
      'किया',
      'लेकिन',
      'बहुत',
      'कैसे',
      'कब',
      'यहाँ',
      'वहाँ',
      'अब',
      'के',
      'की',
      'का',
    };
    final mr = words.where(marathi.contains).length;
    final hi = words.where(hindi.contains).length;
    return mr > hi ? 'mr' : 'hi';
  }

  final WhisperController _whisper = WhisperController();

  /// Transcripts being worked on, by message id.
  final ValueNotifier<Set<String>> busy = ValueNotifier(const {});

  /// Bumped when a transcript is stored, so bubbles can rebuild.
  final ValueNotifier<int> changes = ValueNotifier(0);

  /// Model download progress (0–1) while it runs, else null.
  final ValueNotifier<double?> downloadProgress = ValueNotifier(null);

  Future<void>? _downloading;

  Future<File> _modelFile() async => File(await _whisper.getPath(_model));

  Future<bool> modelReady() async {
    try {
      final f = await _modelFile();
      return f.existsSync() && f.lengthSync() >= _minModelBytes;
    } catch (_) {
      return false;
    }
  }

  /// Downloads the model (once; a second call joins the running one).
  /// Throws if it fails.
  Future<void> downloadModel() {
    return _downloading ??= _download().whenComplete(() => _downloading = null);
  }

  Future<void> _download() async {
    final target = await _modelFile();
    target.parent.createSync(recursive: true);
    final part = File('${target.path}.part');
    final client = http.Client();
    downloadProgress.value = 0;
    var lastShown = -1;
    try {
      final response = await client.send(http.Request('GET', _model.modelUri));
      if (response.statusCode != 200) {
        throw HttpException('model download: HTTP ${response.statusCode}');
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = part.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) {
            final f = received / total;
            downloadProgress.value = f;
            final percent = (f * 100).floor();
            // The notification is updated every 2 %, not on every chunk.
            if (percent ~/ 2 != lastShown) {
              lastShown = percent ~/ 2;
              unawaited(
                NotificationService.instance.showDownloadProgress(percent),
              );
            }
          }
        }
      } finally {
        await sink.close();
      }
      if (part.lengthSync() < _minModelBytes) {
        throw const FileSystemException('model download incomplete');
      }
      if (target.existsSync()) target.deleteSync();
      await part.rename(target.path);
      // The older, smaller model is not needed any more.
      try {
        final old = File(await _whisper.getPath(WhisperModel.tiny));
        if (old.path != target.path && old.existsSync()) old.deleteSync();
      } catch (_) {}
      await NotificationService.instance.showDownloadProgress(null, done: true);
    } catch (e) {
      debugPrint('whisper model download failed: $e');
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
      await NotificationService.instance.showDownloadProgress(
        null,
        failed: true,
      );
      rethrow;
    } finally {
      client.close();
      downloadProgress.value = null;
    }
  }

  Future<String?> cached(String messageId) =>
      LocalDb.instance.getValue('tr_$messageId');

  /// The language code of a stored transcript, and whether it was
  /// detected (true) or picked by the user (false).
  Future<({String code, bool auto})?> language(String messageId) async {
    final v = await LocalDb.instance.getValue('trl_$messageId');
    if (v == null || v.isEmpty) return null;
    final auto = v.startsWith('auto:');
    return (code: auto ? v.substring(5) : v, auto: auto);
  }

  /// Transcribes the voice note at [audioPath]. Returns null on failure.
  /// [lang] is a code from [languages]; "auto" lets Whisper detect it, a
  /// code redoes the transcript in that language.
  Future<String?> transcribe(
    String messageId,
    String audioPath, {
    String lang = 'auto',
  }) async {
    final existing = lang == 'auto' ? await cached(messageId) : null;
    if (existing != null) return existing;
    if (busy.value.contains(messageId)) return null;
    busy.value = {...busy.value, messageId};
    // Worked on in a temporary folder: the converted WAV must not land
    // next to the voice note (music apps would list it).
    File? work;
    try {
      if (!await modelReady()) await downloadModel();
      final tmp = await getTemporaryDirectory();
      work = File(p.join(tmp.path, 'tr_$messageId${p.extension(audioPath)}'));
      await File(audioPath).copy(work.path);
      final result = await _whisper.transcribe(
        model: _model,
        audioPath: work.path,
        // Whisper recognises the language itself (English, Hindi, Marathi…)
        // unless the user picked one.
        lang: lang,
      );
      final text = result?.transcription.text.trim();
      if (text == null) return null;
      await LocalDb.instance.setValue('tr_$messageId', text);
      await LocalDb.instance.setValue(
        'trl_$messageId',
        lang == 'auto' ? 'auto:${detectLanguage(text)}' : lang,
      );
      changes.value++;
      return text;
    } catch (e) {
      debugPrint('transcription failed: $e');
      return null;
    } finally {
      for (final f in [work, if (work != null) File('${work.path}.wav')]) {
        try {
          if (f != null && f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
      busy.value = {...busy.value}..remove(messageId);
    }
  }
}
