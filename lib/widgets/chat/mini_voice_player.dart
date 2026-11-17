import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/voice_player.dart';
import 'conversation_tile.dart' show UserBuilder;

/// A slim bar for the voice message that keeps playing after leaving its
/// chat: who sent it, progress, speed, pause and close.
class MiniVoicePlayer extends StatelessWidget {
  /// Hide the bar for this conversation (its bubble already shows it).
  final String? hideForConvId;

  const MiniVoicePlayer({super.key, this.hideForConvId});

  static String _clock(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final me = FirebaseAuth.instance.currentUser?.uid;
    return ValueListenableBuilder<VoiceState>(
      valueListenable: VoicePlayer.instance.state,
      builder: (context, state, _) {
        final visible =
            state.messageId != null &&
            (hideForConvId == null || state.convId != hideForConvId);
        return AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          child: !visible
              ? const SizedBox(width: double.infinity)
              : Container(
                  margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                  padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => state.playing
                            ? VoicePlayer.instance.pause()
                            : VoicePlayer.instance.resume(),
                        icon: Icon(
                          state.playing
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_fill_rounded,
                          color: AppColors.primary,
                          size: 34,
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            UserBuilder(
                              uid: state.label,
                              builder: (context, user) => Text(
                                state.label == me
                                    ? 'You'.tr
                                    : (user?.name ?? 'Voice message'.tr),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                minHeight: 3,
                                value: state.duration.inMilliseconds == 0
                                    ? 0
                                    : (state.position.inMilliseconds /
                                              state.duration.inMilliseconds)
                                          .clamp(0.0, 1.0),
                                backgroundColor: AppColors.divider,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${_clock(state.position)} / ${_clock(state.duration)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: VoicePlayer.instance.cycleSpeed,
                        child: Text(
                          '${state.speed == state.speed.roundToDouble() ? state.speed.toInt() : state.speed}×',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close'.tr,
                        onPressed: VoicePlayer.instance.stop,
                        icon: Icon(
                          Icons.close_rounded,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}
