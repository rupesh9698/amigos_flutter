import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// What the single shared voice-message player is doing.
class VoiceState {
  final String? messageId;
  final bool playing;
  final Duration position;
  final Duration duration;
  final double speed;

  /// Who sent it ("Rupesh", "You") and in which chat: for the mini player
  /// that keeps showing it after leaving the chat.
  final String label;
  final String convId;

  const VoiceState({
    this.label = '',
    this.convId = '',
    this.messageId,
    this.playing = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.speed = 1.0,
  });

  VoiceState copyWith({
    String? messageId,
    bool? playing,
    Duration? position,
    Duration? duration,
    double? speed,
  }) => VoiceState(
    label: label,
    convId: convId,
    messageId: messageId ?? this.messageId,
    playing: playing ?? this.playing,
    position: position ?? this.position,
    duration: duration ?? this.duration,
    speed: speed ?? this.speed,
  );
}

/// One player for all voice messages, so starting one stops the other and
/// every bubble can show the same progress.
class VoicePlayer {
  VoicePlayer._();
  static final VoicePlayer instance = VoicePlayer._();

  static const List<double> speeds = [1.0, 1.5, 2.0];

  final ValueNotifier<VoiceState> state = ValueNotifier(const VoiceState());
  AudioPlayer? _player;
  final List<StreamSubscription<dynamic>> _subs = [];

  AudioPlayer _ensure() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    // Keep playing with the screen off or the app in the background, and
    // let other apps' sounds duck rather than stop it.
    unawaited(
      player.setAudioContext(
        AudioContextConfig(
          stayAwake: true,
          focus: AudioContextConfigFocus.gain,
        ).build(),
      ),
    );
    _subs
      ..add(
        player.onPositionChanged.listen(
          (p) => state.value = state.value.copyWith(position: p),
        ),
      )
      ..add(
        player.onDurationChanged.listen(
          (d) => state.value = state.value.copyWith(duration: d),
        ),
      )
      ..add(
        player.onPlayerStateChanged.listen(
          (s) => state.value = state.value.copyWith(
            playing: s == PlayerState.playing,
          ),
        ),
      )
      ..add(
        player.onPlayerComplete.listen(
          (_) => state.value = VoiceState(speed: state.value.speed),
        ),
      );
    return _player = player;
  }

  /// Plays [path], or pauses / resumes if it is the current message.
  Future<void> toggle(
    String messageId,
    String path, {
    String label = '',
    String convId = '',
  }) async {
    final player = _ensure();
    final current = state.value;
    try {
      if (current.messageId == messageId) {
        current.playing ? await player.pause() : await player.resume();
        return;
      }
      await player.stop();
      state.value = VoiceState(
        messageId: messageId,
        speed: current.speed,
        label: label,
        convId: convId,
      );
      await player.play(DeviceFileSource(path));
      await player.setPlaybackRate(current.speed);
    } catch (e) {
      debugPrint('voice playback failed: $e');
      state.value = VoiceState(speed: current.speed);
    }
  }

  Future<void> pause() async {
    try {
      await _player?.pause();
    } catch (_) {}
  }

  Future<void> resume() async {
    try {
      await _player?.resume();
    } catch (_) {}
  }

  Future<void> seek(String messageId, Duration to) async {
    if (state.value.messageId != messageId) return;
    try {
      await _player?.seek(to);
    } catch (_) {}
  }

  /// 1× → 1.5× → 2× → 1×
  Future<void> cycleSpeed() async {
    final next =
        speeds[(speeds.indexOf(state.value.speed) + 1) % speeds.length];
    state.value = state.value.copyWith(speed: next);
    try {
      await _player?.setPlaybackRate(next);
    } catch (_) {}
  }

  Future<void> stop() async {
    try {
      await _player?.stop();
    } catch (_) {}
    state.value = VoiceState(speed: state.value.speed);
  }
}
