import 'package:amigos/l10n/l10n.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../config/app_colors.dart';
import '../common/animations.dart';

/// A recorded voice message, ready to send.
class VoiceRecording {
  final File file;
  final int durationMs;

  /// Loudness samples (0..1) for drawing the waveform.
  final List<double> waveform;
  const VoiceRecording(this.file, this.durationMs, this.waveform);
}

/// Opens the recorder. Returns the recording, or null if cancelled.
Future<VoiceRecording?> showVoiceRecorder(BuildContext context) {
  return showModalBottomSheet<VoiceRecording>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => const _VoiceRecorderSheet(),
  );
}

class _VoiceRecorderSheet extends StatefulWidget {
  const _VoiceRecorderSheet();

  @override
  State<_VoiceRecorderSheet> createState() => _VoiceRecorderSheetState();
}

class _VoiceRecorderSheetState extends State<_VoiceRecorderSheet> {
  static const int _maxSeconds = 300;

  final AudioRecorder _recorder = AudioRecorder();
  final List<double> _levels = [];
  StreamSubscription<Amplitude>? _ampSub;
  Timer? _clock;
  DateTime? _startedAt;
  String? _path;
  String? _error;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      if (!await _recorder.hasPermission()) {
        setState(
          () => _error =
              'Microphone access is needed to record a voice message.'.tr,
        );
        return;
      }
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      // Speech-quality mono AAC: clear voice, tiny files.
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 32000,
          sampleRate: 22050,
          numChannels: 1,
          noiseSuppress: true,
          echoCancel: true,
        ),
        path: path,
      );
      HapticFeedback.mediumImpact();
      _path = path;
      _startedAt = DateTime.now();
      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen((amp) {
            // dBFS (about −45…0) → 0…1
            final level = ((amp.current + 45) / 45).clamp(0.04, 1.0);
            if (mounted) setState(() => _levels.add(level));
          });
      _clock = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!mounted) return;
        setState(() {});
        if (_elapsed.inSeconds >= _maxSeconds) _finish(send: true);
      });
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Could not start recording on this phone.'.tr);
      }
    }
  }

  Duration get _elapsed => _startedAt == null
      ? Duration.zero
      : DateTime.now().difference(_startedAt!);

  Future<void> _finish({required bool send}) async {
    if (_finishing) return;
    _finishing = true;
    _clock?.cancel();
    await _ampSub?.cancel();
    final duration = _elapsed;
    String? path;
    try {
      path = send ? await _recorder.stop() : null;
      if (!send) await _recorder.cancel();
    } catch (_) {}
    path ??= send ? _path : null;

    if (!mounted) return;
    if (!send || path == null || duration.inMilliseconds < 700) {
      // Too short to be deliberate.
      try {
        final leftover = _path;
        if (leftover != null && File(leftover).existsSync()) {
          File(leftover).deleteSync();
        }
      } catch (_) {}
      Navigator.pop(context);
      return;
    }
    Navigator.pop(
      context,
      VoiceRecording(File(path), duration.inMilliseconds, _compact(_levels)),
    );
  }

  /// At most 48 bars, whatever the length of the recording.
  static List<double> _compact(List<double> levels) {
    const bars = 48;
    if (levels.length <= bars) return List.of(levels);
    final out = <double>[];
    final step = levels.length / bars;
    for (var i = 0; i < bars; i++) {
      final from = (i * step).floor();
      final to = ((i + 1) * step).ceil().clamp(from + 1, levels.length);
      var peak = 0.0;
      for (var k = from; k < to; k++) {
        if (levels[k] > peak) peak = levels[k];
      }
      out.add(double.parse(peak.toStringAsFixed(2)));
    }
    return out;
  }

  @override
  void dispose() {
    _clock?.cancel();
    _ampSub?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  String get _time {
    final s = _elapsed.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final recent = _levels.length > 44
        ? _levels.sublist(_levels.length - 44)
        : _levels;

    return PopScope(
      canPop: false,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: _error != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.mic_off_rounded,
                      size: 40,
                      color: AppColors.error,
                    ),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 14),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text('Close'.tr),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const _BlinkingDot(),
                        const SizedBox(width: 10),
                        Text(
                          _time,
                          style: const TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    // Live waveform
                    SizedBox(
                      height: 56,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          for (final level in recent)
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              margin: const EdgeInsets.symmetric(
                                horizontal: 1.5,
                              ),
                              width: 3.5,
                              height: 6 + 50 * level,
                              decoration: BoxDecoration(
                                color: AppColors.primary,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        TextButton.icon(
                          onPressed: () => _finish(send: false),
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: Text('Cancel'.tr),
                          style: TextButton.styleFrom(
                            foregroundColor: AppColors.error,
                          ),
                        ),
                        const Spacer(),
                        PressableScale(
                          onTap: () => _finish(send: true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 13,
                            ),
                            decoration: BoxDecoration(
                              gradient: AppColors.brandGradient,
                              borderRadius: BorderRadius.circular(26),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Send'.tr,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(width: 8),
                                Icon(
                                  Icons.send_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _BlinkingDot extends StatefulWidget {
  const _BlinkingDot();

  @override
  State<_BlinkingDot> createState() => _BlinkingDotState();
}

class _BlinkingDotState extends State<_BlinkingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.25, end: 1).animate(_c),
      child: Container(
        width: 12,
        height: 12,
        decoration: const BoxDecoration(
          color: AppColors.error,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
