import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/message_model.dart';
import 'app_folders.dart';
import 'chat_repository.dart';

/// Records a call on this phone (Android).
///
/// WebRTC's recorder takes one audio side per file, so two run together:
/// the other person (their video when there is one, plus what is played
/// back) and this phone's microphone. When recording stops they are mixed
/// into one file in Amigos/Media/Calls: a video (.mp4) for video calls,
/// sound only (.m4a, AAC) for voice calls, so voice recordings are not
/// listed with the phone's videos.
class CallRecorder {
  rtc.MediaRecorder? _remote;
  rtc.MediaRecorder? _mic;
  String? _remotePath;
  String? _micPath;
  bool _video = false;
  DateTime? _startedAt;

  bool get recording => _remote != null;
  DateTime? get startedAt => _startedAt;

  static bool get supported => Platform.isAndroid;

  /// [videoTrack]: the other person's video, or null for a voice call.
  Future<void> start({rtc.MediaStreamTrack? videoTrack}) async {
    if (!supported || recording) return;
    _video = videoTrack != null;
    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    _remotePath = p.join(tmp.path, 'call_${stamp}_remote.mp4');
    _micPath = p.join(tmp.path, 'call_${stamp}_mic.mp4');

    final remote = rtc.MediaRecorder();
    await remote.start(
      _remotePath!,
      videoTrack: videoTrack,
      audioChannel: rtc.RecorderAudioChannel.OUTPUT,
    );
    _remote = remote;
    try {
      final mic = rtc.MediaRecorder();
      await mic.start(_micPath!, audioChannel: rtc.RecorderAudioChannel.INPUT);
      _mic = mic;
    } catch (e) {
      // Some phones allow one recorder only: keep the other side at least.
      debugPrint('microphone recording unavailable: $e');
      _micPath = null;
    }
    _startedAt = DateTime.now();
  }

  /// Stops and saves. Returns the saved file, or null if nothing was kept.
  Future<File?> stop() async {
    final remote = _remote, mic = _mic;
    _remote = null;
    _mic = null;
    _startedAt = null;
    if (remote == null) return null;
    try {
      await remote.stop();
    } catch (_) {}
    try {
      await mic?.stop();
    } catch (_) {}

    final media = await AppFolders.media();
    final dir = Directory(p.join(media.path, 'Calls'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final video = _video;
    // Same style as chat media, e.g. CALL-20261116-4521312347.m4a.
    final name = ChatRepository.mediaFileName(
      video ? MessageType.video : MessageType.audio,
      video ? '.mp4' : '.m4a',
      dir.path,
    ).replaceFirst(RegExp(r'^[A-Z]+-'), 'CALL-');
    final out = p.join(dir.path, name);

    final remotePath = _remotePath!, micPath = _micPath;
    final hasMic = micPath != null && File(micPath).existsSync();
    try {
      // Both voices into one track; a video call keeps its picture as it
      // is, a voice call keeps the sound only.
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-i',
        remotePath,
        if (hasMic) ...['-i', micPath],
        if (hasMic) ...[
          '-filter_complex',
          '[0:a][1:a]amix=inputs=2:duration=longest[a]',
        ],
        if (video) ...['-map', '0:v?', '-c:v', 'copy'] else '-vn',
        '-map',
        hasMic ? '[a]' : '0:a?',
        '-c:a',
        'aac',
        '-b:a',
        '128k',
        out,
      ]);
      if (ReturnCode.isSuccess(await session.getReturnCode())) {
        return File(out);
      }
      debugPrint('call recording mix failed, keeping one side');
      if (video) {
        await File(remotePath).copy(out);
        return File(out);
      }
      return null;
    } finally {
      for (final path in [remotePath, ?micPath]) {
        try {
          final f = File(path);
          if (f.existsSync()) await f.delete();
        } catch (_) {}
      }
    }
  }
}
