import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../services/call_log.dart';

/// A voice or video call, shown among the messages of its chat: which way
/// it went, how it ended and how long it took. Tap it to call again.
class CallBubble extends StatelessWidget {
  final CallLogEntry call;

  /// The call is going on right now.
  final bool ongoing;

  /// Who started it (calls in a group that someone else started).
  final String? callerName;

  /// Colours of the chat's theme, else the app's own.
  final Gradient? sentGradient;
  final Color? receivedColor;

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const CallBubble({
    super.key,
    required this.call,
    this.ongoing = false,
    this.callerName,
    this.sentGradient,
    this.receivedColor,
    this.onTap,
    this.onLongPress,
  });

  static final DateFormat _time = DateFormat('h:mm a');

  bool get _sent => call.outgoing;
  bool get _missed => call.missed && !ongoing;

  String get _title => _missed
      ? (call.isVideo ? 'Missed video call'.tr : 'Missed voice call'.tr)
      : call.isVideo
      ? 'Video call'.tr
      : 'Voice call'.tr;

  String get _detail {
    if (ongoing) return 'Ongoing'.tr;
    switch (call.status) {
      case 'missed':
        return onTap == null ? '' : 'Tap to call back'.tr;
      case 'declined':
        return _sent ? 'Declined'.tr : 'You declined'.tr;
      case 'no_answer':
        return 'No answer'.tr;
      default:
        return durationLabel(call.durationSeconds);
    }
  }

  /// "45 sec", "12 min", "1 hr 5 min"; '' for a call of no known length.
  static String durationLabel(int seconds) {
    if (seconds <= 0) return '';
    if (seconds < 60) return '$seconds ${'sec'.tr}';
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '$minutes ${'min'.tr}';
    final rest = minutes % 60;
    final hours = '${minutes ~/ 60} ${'hr'.tr}';
    return rest == 0 ? hours : '$hours $rest ${'min'.tr}';
  }

  @override
  Widget build(BuildContext context) {
    final fg = _sent ? Colors.white : AppColors.textPrimary;
    final faint = _sent
        ? Colors.white.withValues(alpha: 0.75)
        : AppColors.textSecondary;
    final detail = _detail;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(18),
      topRight: const Radius.circular(18),
      bottomLeft: Radius.circular(_sent ? 18 : 5),
      bottomRight: Radius.circular(_sent ? 5 : 18),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Align(
        alignment: _sent ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 212,
            maxWidth: MediaQuery.sizeOf(context).width * 0.78,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _sent
                  ? null
                  : (receivedColor ?? AppColors.chatBubbleReceived),
              gradient: _sent
                  ? (sentGradient ?? AppColors.brandGradient)
                  : null,
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: radius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                child: IntrinsicWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9, 12, 7),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (callerName != null) ...[
                          Text(
                            callerName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.primary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Row(
                          children: [
                            _icon(),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _title,
                                    style: TextStyle(
                                      color: fg,
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      height: 1.25,
                                    ),
                                  ),
                                  if (detail.isNotEmpty)
                                    Text(
                                      detail,
                                      style: TextStyle(
                                        color: faint,
                                        fontSize: 13.5,
                                        height: 1.3,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            _time.format(call.time),
                            style: TextStyle(color: faint, fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _icon() {
    final Color circle;
    final Color color;
    if (_missed) {
      circle = AppColors.error.withValues(alpha: 0.14);
      color = AppColors.error;
    } else if (_sent) {
      circle = Colors.black.withValues(alpha: 0.28);
      color = Colors.white;
    } else {
      circle = AppColors.primary.withValues(alpha: 0.14);
      color = AppColors.primary;
    }
    return Container(
      width: 42,
      height: 42,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: circle, shape: BoxShape.circle),
      child: _missed
          ? Icon(
              call.isVideo
                  ? Icons.missed_video_call_rounded
                  : Icons.phone_missed_rounded,
              color: color,
              size: 23,
            )
          : call.isVideo
          // A camera with the call's direction beside it.
          ? Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(Icons.videocam_rounded, color: color, size: 25),
                Positioned(
                  top: -5,
                  right: -5,
                  child: Icon(
                    _sent ? Icons.north_east_rounded : Icons.south_west_rounded,
                    color: color,
                    size: 12,
                  ),
                ),
              ],
            )
          : Icon(
              _sent
                  ? Icons.phone_forwarded_rounded
                  : Icons.phone_callback_rounded,
              color: color,
              size: 22,
            ),
    );
  }
}
