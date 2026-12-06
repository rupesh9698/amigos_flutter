import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// The "tring-tring" a caller hears while the other phone rings.
///
/// Played through the call audio path (earpiece, or the headset if one is
/// connected), quietly, on a loop, until the call is answered or ends.
class Ringback {
  Ringback._();

  static AudioPlayer? _player;

  static Future<void> start({bool speaker = false}) async {
    if (_player != null) return;
    final player = AudioPlayer(playerId: 'ringback');
    _player = player;
    try {
      await player.setAudioContext(
        AudioContext(
          android: AudioContextAndroid(
            isSpeakerphoneOn: speaker,
            stayAwake: false,
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.voiceCommunicationSignalling,
            audioFocus: AndroidAudioFocus.gainTransient,
          ),
          iOS: AudioContextIOS(
            category: AVAudioSessionCategory.playAndRecord,
            options: const {AVAudioSessionOptions.allowBluetooth},
          ),
        ),
      );
      await player.setReleaseMode(ReleaseMode.loop);
      await player.setVolume(0.6);
      if (_player != player) return; // stopped while getting ready
      await player.play(AssetSource('sounds/ringback.wav'));
    } catch (e) {
      debugPrint('ringback: $e');
    }
  }

  static Future<void> stop() async {
    final player = _player;
    _player = null;
    if (player == null) return;
    try {
      await player.stop();
      await player.dispose();
    } catch (_) {}
  }
}
