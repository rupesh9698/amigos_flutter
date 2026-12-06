import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../config/app_colors.dart';
import '../../services/secure_media.dart';

/// Music on a story: a song from the phone, of which a 15-second part plays
/// while the story shows. Only that part is uploaded (encrypted, like the
/// story's photo), so nothing else of the file leaves the phone.
class StoryMusic {
  /// How long the clip (and a photo / text story with music) lasts.
  static const Duration clip = Duration(seconds: 15);

  final String path;
  final String name;
  final Duration start;
  final Duration length;

  const StoryMusic({
    required this.path,
    required this.name,
    required this.start,
    required this.length,
  });

  StoryMusic copyWith({Duration? start}) => StoryMusic(
    path: path,
    name: name,
    start: start ?? this.start,
    length: length,
  );

  /// Lets the user pick a song and the part of it to use.
  static Future<StoryMusic?> pick(
    BuildContext context, {
    StoryMusic? current,
  }) async {
    var music = current;
    if (music == null) {
      final picked = await FilePicker.pickFiles(type: FileType.audio);
      final path = picked.isEmpty ? null : picked.first.path;
      if (path == null || !context.mounted) return null;
      final length = await _lengthOf(path);
      if (!context.mounted) return null;
      if (length == null || length < const Duration(seconds: 3)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('That song could not be opened'.tr)),
        );
        return null;
      }
      music = StoryMusic(
        path: path,
        name: p.basenameWithoutExtension(path),
        start: Duration.zero,
        length: length,
      );
    }
    return showModalBottomSheet<StoryMusic>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _ClipChooser(music: music!),
    );
  }

  static Future<Duration?> _lengthOf(String path) async {
    final player = AudioPlayer();
    try {
      await player.setSource(DeviceFileSource(path));
      return await player.getDuration().timeout(const Duration(seconds: 8));
    } catch (_) {
      return null;
    } finally {
      await player.dispose();
    }
  }

  /// The chosen part as a small AAC file.
  Future<File?> cut() async {
    final dir = await getTemporaryDirectory();
    final out = p.join(
      dir.path,
      'story_music_${DateTime.now().millisecondsSinceEpoch}.m4a',
    );
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-ss',
      (start.inMilliseconds / 1000).toStringAsFixed(2),
      '-t',
      '${clip.inSeconds}',
      '-i',
      path,
      '-vn',
      '-c:a',
      'aac',
      '-b:a',
      '128k',
      // A gentle fade out at the end of the clip.
      '-af',
      'afade=t=out:st=${clip.inSeconds - 1}:d=1',
      out,
    ]);
    if (!ReturnCode.isSuccess(await session.getReturnCode())) return null;
    final file = File(out);
    return await file.exists() ? file : null;
  }
}

class _ClipChooser extends StatefulWidget {
  final StoryMusic music;
  const _ClipChooser({required this.music});

  @override
  State<_ClipChooser> createState() => _ClipChooserState();
}

class _ClipChooserState extends State<_ClipChooser> {
  final AudioPlayer _player = AudioPlayer();
  late Duration _start = widget.music.start;
  bool _playing = false;
  Timer? _stopAt;

  Duration get _maxStart {
    final max = widget.music.length - StoryMusic.clip;
    return max.isNegative ? Duration.zero : max;
  }

  @override
  void dispose() {
    _stopAt?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _preview() async {
    _stopAt?.cancel();
    if (_playing) {
      await _player.stop();
      if (mounted) setState(() => _playing = false);
      return;
    }
    await _player.play(DeviceFileSource(widget.music.path), position: _start);
    if (!mounted) return;
    setState(() => _playing = true);
    _stopAt = Timer(StoryMusic.clip, () async {
      await _player.stop();
      if (mounted) setState(() => _playing = false);
    });
  }

  static String _mmss(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final end = _start + StoryMusic.clip;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.music_note_rounded, color: AppColors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.music.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Slide to choose the 15 seconds that play with your story.'.tr,
              style: TextStyle(color: AppColors.textSecondary),
            ),
            Slider(
              value: _start.inMilliseconds.toDouble(),
              max: _maxStart.inMilliseconds.toDouble().clamp(1, double.infinity),
              onChanged: _maxStart == Duration.zero
                  ? null
                  : (v) => setState(
                      () => _start = Duration(milliseconds: v.round()),
                    ),
              onChangeEnd: (_) async {
                if (_playing) {
                  await _player.stop();
                  _playing = false;
                  await _preview();
                }
              },
            ),
            Row(
              children: [
                Text('${_mmss(_start)} – ${_mmss(end)}'),
                const Spacer(),
                TextButton.icon(
                  onPressed: _preview,
                  icon: Icon(
                    _playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  ),
                  label: Text(_playing ? 'Stop'.tr : 'Listen'.tr),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () =>
                    Navigator.pop(context, widget.music.copyWith(start: _start)),
                child: Text('Use this part'.tr),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Plays a story's music (encrypted clip) in the viewer.
class StoryMusicPlayback {
  final AudioPlayer _player = AudioPlayer();
  String? _ref;
  bool _disposed = false;

  /// Downloads (if needed) and starts [ref] from the beginning.
  Future<void> start(String ref) async {
    _ref = ref;
    await _player.stop();
    try {
      // Decrypted into a private file (kept in the media cache).
      final file = await SecureMedia.file(
        ref,
        ext: 'm4a',
      ).timeout(const Duration(seconds: 20));
      // Another story may be showing by now.
      if (_disposed || _ref != ref) return;
      await _player.play(DeviceFileSource(file.path));
    } catch (e) {
      debugPrint('story music unavailable: $e');
    }
  }

  Future<void> pause() async {
    if (_ref != null) await _player.pause();
  }

  Future<void> resume() async {
    if (_ref != null) await _player.resume();
  }

  Future<void> stop() async {
    _ref = null;
    await _player.stop();
  }

  Future<void> dispose() async {
    _disposed = true;
    _ref = null;
    await _player.dispose();
  }
}
