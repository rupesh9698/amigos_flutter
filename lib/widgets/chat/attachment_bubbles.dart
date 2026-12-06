import '../../services/transcription_service.dart';
import 'package:intl/intl.dart';
import '../../screens/location/location_map_screen.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import '../../services/document_opener.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/voice_player.dart';
import '../common/animations.dart';

/// Bubble contents for the non-text, non-picture message types: voice
/// message, document, location, shared contact and poll.
class AttachmentBody extends StatelessWidget {
  final MessageModel message;
  final bool isSent;

  /// Time + ticks row supplied by the bubble.
  final Widget footer;
  final Widget? senderLabel;
  final String myUid;
  final ValueChanged<List<int>>? onVote;
  final ValueChanged<Map<String, dynamic>>? onChecklist;

  const AttachmentBody({
    super.key,
    required this.message,
    required this.isSent,
    required this.footer,
    required this.myUid,
    this.senderLabel,
    this.onVote,
    this.onChecklist,
  });

  Color get _fg => isSent ? Colors.white : AppColors.textPrimary;
  Color get _soft =>
      isSent ? Colors.white.withValues(alpha: 0.75) : AppColors.textSecondary;
  Color get _tint =>
      isSent ? Colors.white.withValues(alpha: 0.18) : AppColors.surfaceTint;
  Color get _accent => isSent ? Colors.white : AppColors.primary;

  @override
  Widget build(BuildContext context) {
    final Widget body = switch (message.type) {
      MessageType.audio => _VoiceBody(
        message: message,
        fg: _fg,
        soft: _soft,
        accent: _accent,
        tint: _tint,
      ),
      MessageType.file => _FileBody(
        message: message,
        fg: _fg,
        soft: _soft,
        tint: _tint,
        accent: _accent,
      ),
      MessageType.location => _location(context),
      MessageType.contact => _contact(context),
      MessageType.poll => message.isChecklist ? _checklist() : _poll(),
      _ => Text(message.content, style: TextStyle(color: _fg)),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      // As wide as the card's content, not the whole bubble width (the
      // right-aligned time would otherwise stretch every card).
      child: IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ?senderLabel,
            body,
            const SizedBox(height: 3),
            Align(alignment: Alignment.centerRight, child: footer),
          ],
        ),
      ),
    );
  }

  // ── Location ───────────────────────────────────────────────────────────────
  Widget _location(BuildContext context) {
    final lat = (message.extra['lat'] as num?)?.toDouble();
    final lng = (message.extra['lng'] as num?)?.toDouble();
    final live = message.extra['live'] == true;
    final until = DateTime.fromMillisecondsSinceEpoch(
      (message.extra['until'] as num?)?.toInt() ?? 0,
    );
    final liveNow = live && until.isAfter(DateTime.now());
    return GestureDetector(
      onTap: lat == null || lng == null
          ? null
          : () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => LocationMapScreen(
                  convId: message.convId,
                  // A live share shows people, not a fixed pin.
                  lat: live ? null : lat,
                  lng: live ? null : lng,
                ),
              ),
            ),
      child: SizedBox(
        width: 230,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A drawn "map" tile: no third-party map service is contacted,
            // so opening the chat never reveals the location to anyone else.
            Container(
              height: 110,
              // Keep the drawn roads inside the tile's rounded corners.
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFFDFF3E4), Color(0xFFCFE6F7)],
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CustomPaint(
                    size: const Size(230, 110),
                    painter: _RoadsPainter(),
                  ),
                  Icon(
                    live
                        ? Icons.share_location_rounded
                        : Icons.location_on_rounded,
                    color: live && !liveNow
                        ? const Color(0xFF8A8A99)
                        : const Color(0xFFE5534B),
                    size: 44,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              live ? 'Live location'.tr : 'Location'.tr,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: _fg,
              ),
            ),
            Text(
              live
                  ? (liveNow
                        ? '${'Live until'.tr} '
                              '${DateFormat('h:mm a').format(until)}'
                              '  ·  ${'Tap to see the map'.tr}'
                        : 'Live location ended'.tr)
                  : 'Tap to see the map'.tr,
              style: TextStyle(fontSize: 12, color: _soft),
            ),
          ],
        ),
      ),
    );
  }

  // ── Contact ────────────────────────────────────────────────────────────────
  Widget _contact(BuildContext context) {
    final name = (message.extra['name'] ?? 'Contact'.tr).toString();
    final phones = List<String>.from(message.extra['phones'] ?? const []);
    return GestureDetector(
      onTap: phones.isEmpty
          ? null
          : () => _showContactActions(context, name, phones),
      child: SizedBox(
        width: 220,
        child: Row(
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: _tint,
              child: Icon(Icons.person_rounded, color: _accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: _fg,
                    ),
                  ),
                  Text(
                    phones.isEmpty
                        ? 'No number'.tr
                        : phones.length == 1
                        ? phones.first
                        : '${phones.first} +${phones.length - 1}',
                    style: TextStyle(fontSize: 13, color: _soft),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _showContactActions(
    BuildContext context,
    String name,
    List<String> phones,
  ) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                name,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
            ),
            for (final phone in phones)
              ListTile(
                leading: const Icon(Icons.call_outlined),
                title: Text(phone),
                trailing: IconButton(
                  tooltip: 'Copy'.tr,
                  icon: const Icon(Icons.copy_rounded, size: 20),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: phone));
                    Navigator.pop(ctx);
                    showAppSnack(context, 'Number copied'.tr);
                  },
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  launchUrl(Uri(scheme: 'tel', path: phone));
                },
              ),
            ListTile(
              leading: const Icon(Icons.person_add_alt_1_outlined),
              title: Text('Add to contacts'.tr),
              onTap: () async {
                Navigator.pop(ctx);
                try {
                  // The phone's own "new contact" screen, pre-filled.
                  await FlutterContacts.native.showCreator(
                    contact: Contact(
                      name: Name(first: name),
                      phones: [for (final p in phones) Phone(number: p)],
                    ),
                  );
                } catch (_) {
                  if (context.mounted) {
                    showAppSnack(
                      context,
                      'Could not open your contacts app'.tr,
                      error: true,
                    );
                  }
                }
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── Checklist ──────────────────────────────────────────────────────────────
  Widget _checklist() {
    final title = (message.extra['q'] ?? message.content).toString();
    final items = message.checklistItems;
    final done = message.checklistDone;
    final finished = items.where((i) => done.containsKey(i.key)).length;
    return SizedBox(
      width: 250,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.checklist_rounded, size: 20, color: _accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: _fg,
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Text(
              '$finished / ${items.length} ${'done'.tr}',
              style: TextStyle(fontSize: 12, color: _soft),
            ),
          ),
          for (final item in items)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onChecklist == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onChecklist!({
                        'c': 'check',
                        'k': item.key,
                        'v': !done.containsKey(item.key),
                      });
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      done.containsKey(item.key)
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 21,
                      color: done.containsKey(item.key) ? _accent : _soft,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        item.text,
                        style: TextStyle(
                          fontSize: 14.5,
                          color: done.containsKey(item.key) ? _soft : _fg,
                          decoration: done.containsKey(item.key)
                              ? TextDecoration.lineThrough
                              : null,
                          decorationColor: _soft,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (onChecklist != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onChecklist!({'c': 'add'}),
              child: Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: Row(
                  children: [
                    Icon(Icons.add_rounded, size: 21, color: _accent),
                    const SizedBox(width: 9),
                    Text(
                      'Add item'.tr,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: _accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Poll ───────────────────────────────────────────────────────────────────
  Widget _poll() {
    final question = (message.extra['q'] ?? message.content).toString();
    final options = List<String>.from(message.extra['o'] ?? const []);
    final multi = message.extra['m'] == true;
    final mine = message.votes[myUid] ?? const <int>[];
    final counts = List<int>.filled(options.length, 0);
    for (final picks in message.votes.values) {
      for (final i in picks) {
        if (i >= 0 && i < counts.length) counts[i]++;
      }
    }
    final voters = message.votes.length;
    final top = counts.fold<int>(0, (a, b) => a > b ? a : b);

    return SizedBox(
      width: 250,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: _fg,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              multi ? 'Choose one or more'.tr : 'Choose one'.tr,
              style: TextStyle(fontSize: 12, color: _soft),
            ),
          ),
          for (var i = 0; i < options.length; i++)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onVote == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      final next = List<int>.of(mine);
                      if (next.contains(i)) {
                        next.remove(i);
                      } else if (multi) {
                        next.add(i);
                      } else {
                        next
                          ..clear()
                          ..add(i);
                      }
                      onVote!(next..sort());
                    },
              child: Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(
                          mine.contains(i)
                              ? (multi
                                    ? Icons.check_box_rounded
                                    : Icons.radio_button_checked_rounded)
                              : (multi
                                    ? Icons.check_box_outline_blank_rounded
                                    : Icons.radio_button_off_rounded),
                          size: 20,
                          color: mine.contains(i) ? _accent : _soft,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            options[i],
                            style: TextStyle(fontSize: 14.5, color: _fg),
                          ),
                        ),
                        PopSwitcher(
                          child: Text(
                            '${counts[i]}',
                            key: ValueKey(counts[i]),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: _fg,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: voters == 0 ? 0 : counts[i] / voters),
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, _) => LinearProgressIndicator(
                          value: value,
                          minHeight: 6,
                          backgroundColor: _tint,
                          valueColor: AlwaysStoppedAnimation(
                            counts[i] == top && top > 0
                                ? _accent
                                : _accent.withValues(alpha: 0.55),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Text(
            voters == 0
                ? 'No votes yet'.tr
                : '$voters ${voters == 1 ? 'person' : 'people'} voted',
            style: TextStyle(fontSize: 12, color: _soft),
          ),
        ],
      ),
    );
  }
}

/// A few soft "streets" behind the location pin.
class _RoadsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final road = Paint()
      ..color = Colors.white.withValues(alpha: 0.85)
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawLine(
        Offset(-10, size.height * 0.3),
        Offset(size.width + 10, size.height * 0.62),
        road,
      )
      ..drawLine(
        Offset(size.width * 0.28, -10),
        Offset(size.width * 0.42, size.height + 10),
        road,
      )
      ..drawLine(
        Offset(size.width * 0.72, -10),
        Offset(size.width * 0.6, size.height + 10),
        road..strokeWidth = 4,
      );
  }

  @override
  bool shouldRepaint(_RoadsPainter oldDelegate) => false;
}

// ── Voice message ─────────────────────────────────────────────────────────────

class _VoiceBody extends StatelessWidget {
  final MessageModel message;
  final Color fg, soft, accent, tint;

  const _VoiceBody({
    required this.message,
    required this.fg,
    required this.soft,
    required this.accent,
    required this.tint,
  });

  static const double _waveWidth = 236 - 42 - 10;

  static String _clock(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final repo = ChatRepository.instance;
    final path = repo.localFilePath(message);
    final total = Duration(
      milliseconds: (message.extra['d'] as num?)?.toInt() ?? 0,
    );
    final bars = List<double>.from(
      (message.extra['w'] as List?)?.map((e) => (e as num).toDouble()) ??
          const <double>[],
    );
    // Not on the phone yet: fetch it (it is small) and show a spinner.
    if (path == null) repo.downloadMedia(message);

    return ValueListenableBuilder<VoiceState>(
      valueListenable: VoicePlayer.instance.state,
      builder: (context, state, _) {
        final active = state.messageId == message.id;
        final length = active && state.duration > Duration.zero
            ? state.duration
            : total;
        final progress = active && length.inMilliseconds > 0
            ? (state.position.inMilliseconds / length.inMilliseconds).clamp(
                0.0,
                1.0,
              )
            : 0.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 236,
              child: Row(
                children: [
                  PressableScale(
                    onTap: path == null
                        ? null
                        : () => VoicePlayer.instance.toggle(
                            message.id,
                            path,
                            label: message.senderId,
                            convId: message.convId,
                          ),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: tint,
                        shape: BoxShape.circle,
                      ),
                      child: path == null
                          ? Padding(
                              padding: const EdgeInsets.all(12),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: accent,
                              ),
                            )
                          : PopSwitcher(
                              child: Icon(
                                active && state.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                key: ValueKey(active && state.playing),
                                color: accent,
                                size: 28,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Waveform — tap or drag to seek. A fixed width
                        // (the row is 236: button 42, gap 10): the bubble
                        // sizes itself with IntrinsicWidth, which a
                        // LayoutBuilder can't answer (in debug builds that
                        // left the whole chat blank).
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: !active
                              ? null
                              : (d) => VoicePlayer.instance.seek(
                                  message.id,
                                  length *
                                      (d.localPosition.dx / _waveWidth).clamp(
                                        0.0,
                                        1.0,
                                      ),
                                ),
                          child: CustomPaint(
                            size: const Size(_waveWidth, 30),
                            painter: _WavePainter(
                              bars: bars,
                              progress: progress,
                              played: accent,
                              rest: soft.withValues(alpha: 0.45),
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Text(
                              _clock(active ? state.position : length),
                              style: TextStyle(fontSize: 11.5, color: soft),
                            ),
                            const Spacer(),
                            if (active)
                              GestureDetector(
                                onTap: VoicePlayer.instance.cycleSpeed,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tint,
                                    borderRadius: BorderRadius.circular(9),
                                  ),
                                  child: Text(
                                    '${state.speed == state.speed.roundToDouble() ? state.speed.toInt() : state.speed}×',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: fg,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (path != null)
              _Transcript(
                messageId: message.id,
                path: path,
                fg: fg,
                soft: soft,
              ),
          ],
        );
      },
    );
  }
}

/// "Transcribe" under a voice message, then the text (made on the phone).
class _Transcript extends StatelessWidget {
  final String messageId;
  final String path;
  final Color fg, soft;
  const _Transcript({
    required this.messageId,
    required this.path,
    required this.fg,
    required this.soft,
  });

  /// Picks the language to transcribe in again (when the detected one was
  /// wrong).
  Future<void> _pickLanguage(BuildContext context, String current) async {
    final code = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Language of this voice message'.tr,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final e in TranscriptionService.languages.entries)
              ListTile(
                title: Text(e.value.tr),
                trailing: e.key == current
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(sheet, e.key),
              ),
          ],
        ),
      ),
    );
    if (code == null || code == current || !context.mounted) return;
    await _start(context, lang: code);
  }

  Future<void> _start(BuildContext context, {String lang = 'auto'}) async {
    final service = TranscriptionService.instance;
    if (!await service.modelReady()) {
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Transcribe voice messages'.tr),
          content: Text(
            'Voice messages are turned into text on your phone; nothing is '
                    'uploaded. This needs a one-time download of about 150 MB.'
                .tr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Download'.tr),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
      // Progress in a dialog (it keeps going in the background if hidden;
      // the notification shows it too).
      final download = service.downloadModel();
      final ready = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          download.then(
            (_) {
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            onError: (Object _) {
              if (ctx.mounted) Navigator.pop(ctx, false);
            },
          );
          return AlertDialog(
            title: Text('Downloading…'.tr),
            content: ValueListenableBuilder<double?>(
              valueListenable: service.downloadProgress,
              builder: (_, v, _) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: v,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  const SizedBox(height: 10),
                  Text(v == null ? '…' : '${(v * 100).round()}%'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Hide'.tr),
              ),
            ],
          );
        },
      );
      if (ready == false && context.mounted) {
        showAppSnack(
          context,
          'Download failed. Check your connection and try again.'.tr,
          error: true,
        );
        return;
      }
      // Hidden: the voice note is transcribed when the download finishes.
      if (ready == null) {
        try {
          await download;
        } catch (_) {
          return;
        }
      }
    }
    final text = await service.transcribe(messageId, path, lang: lang);
    if (text == null && context.mounted) {
      showAppSnack(
        context,
        'Could not transcribe this message'.tr,
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = TranscriptionService.instance;
    return ValueListenableBuilder<int>(
      valueListenable: service.changes,
      builder: (context, _, _) => FutureBuilder<String?>(
        future: service.cached(messageId),
        builder: (context, snap) {
          final text = snap.data;
          if (text != null) {
            return Container(
              width: 236,
              margin: const EdgeInsets.only(top: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    text.isEmpty ? '…' : text,
                    style: TextStyle(fontSize: 13.5, color: fg, height: 1.3),
                  ),
                  ValueListenableBuilder<Set<String>>(
                    valueListenable: service.busy,
                    builder: (context, busy, _) => busy.contains(messageId)
                        ? Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Transcribing…'.tr,
                              style: TextStyle(fontSize: 11.5, color: soft),
                            ),
                          )
                        : FutureBuilder<({String code, bool auto})?>(
                            future: service.language(messageId),
                            builder: (context, l) {
                              final lang = l.data;
                              final code = lang?.code ?? 'auto';
                              final name =
                                  TranscriptionService.languages[code] ??
                                  'Detect automatically';
                              return InkWell(
                                onTap: () => _pickLanguage(context, code),
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.translate_rounded,
                                        size: 13,
                                        color: soft,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          code == 'auto'
                                              ? 'Change language'.tr
                                              : (lang?.auto ?? false)
                                              ? '${name.tr} · ${'detected'.tr}'
                                              : name.tr,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: soft,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.arrow_drop_down_rounded,
                                        size: 16,
                                        color: soft,
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          }
          return ValueListenableBuilder<Set<String>>(
            valueListenable: service.busy,
            builder: (context, busy, _) => busy.contains(messageId)
                ? Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: soft,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Transcribing…'.tr,
                          style: TextStyle(fontSize: 12, color: soft),
                        ),
                      ],
                    ),
                  )
                : InkWell(
                    onTap: () => _start(context),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 2),
                      child: Text(
                        'Transcribe'.tr,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: soft,
                        ),
                      ),
                    ),
                  ),
          );
        },
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  final List<double> bars;
  final double progress;
  final Color played, rest;

  _WavePainter({
    required this.bars,
    required this.progress,
    required this.played,
    required this.rest,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const count = 40;
    final gap = size.width / count;
    final paint = Paint()
      ..strokeWidth = gap * 0.55
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < count; i++) {
      // Resample whatever was recorded onto a fixed number of bars.
      final level = bars.isEmpty
          ? 0.25
          : bars[(i * bars.length / count).floor().clamp(0, bars.length - 1)];
      final h = (4 + (size.height - 6) * level).clamp(4.0, size.height);
      final x = gap * (i + 0.5);
      paint.color = (i + 0.5) / count <= progress ? played : rest;
      canvas.drawLine(
        Offset(x, (size.height - h) / 2),
        Offset(x, (size.height + h) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.progress != progress || old.bars != bars || old.played != played;
}

// ── Document ──────────────────────────────────────────────────────────────────

class _FileBody extends StatefulWidget {
  final MessageModel message;
  final Color fg, soft, tint, accent;

  const _FileBody({
    required this.message,
    required this.fg,
    required this.soft,
    required this.tint,
    required this.accent,
  });

  @override
  State<_FileBody> createState() => _FileBodyState();
}

class _FileBodyState extends State<_FileBody> {
  bool _busy = false;

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static IconData _iconFor(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    return switch (ext) {
      'pdf' => Icons.picture_as_pdf_rounded,
      'doc' || 'docx' || 'txt' || 'rtf' => Icons.description_rounded,
      'xls' || 'xlsx' || 'csv' => Icons.table_chart_rounded,
      'ppt' || 'pptx' => Icons.slideshow_rounded,
      'zip' || 'rar' || '7z' => Icons.folder_zip_rounded,
      'mp3' || 'wav' || 'm4a' || 'ogg' => Icons.audio_file_rounded,
      'apk' => Icons.android_rounded,
      _ => Icons.insert_drive_file_rounded,
    };
  }

  Future<void> _open() async {
    if (_busy) return;
    final repo = ChatRepository.instance;
    var path = repo.localFilePath(widget.message);
    if (path == null) {
      setState(() => _busy = true);
      path = await repo.downloadMedia(widget.message);
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (path == null) {
      showAppSnack(context, 'Could not download the file'.tr, error: true);
      return;
    }
    await DocumentOpener.open(
      context,
      path: path,
      name: (widget.message.extra['name'] ?? '').toString(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = (widget.message.extra['name'] ?? 'Document'.tr).toString();
    final size = (widget.message.extra['size'] as num?)?.toInt() ?? 0;
    final local = ChatRepository.instance.localFilePath(widget.message) != null;

    return GestureDetector(
      onTap: _open,
      child: SizedBox(
        width: 236,
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: widget.tint,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(_iconFor(name), color: widget.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: widget.fg,
                    ),
                  ),
                  Text(
                    '${_size(size)}${local ? ' · Tap to open' : ''}',
                    style: TextStyle(fontSize: 12, color: widget.soft),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            ListenableBuilder(
              listenable: Listenable.merge([
                ChatRepository.instance.uploads,
                ChatRepository.instance.downloads,
              ]),
              builder: (context, _) {
                final repo = ChatRepository.instance;
                final id = widget.message.id;
                // Being sent: the upload ring is drawn over this spot.
                if (repo.uploads.value.containsKey(id)) {
                  return const SizedBox(width: 44, height: 44);
                }
                final p = repo.downloads.value[id];
                if (p != null || _busy || repo.isDownloading(id)) {
                  return SizedBox(
                    width: 40,
                    height: 40,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          width: 34,
                          height: 34,
                          child: CircularProgressIndicator(
                            value: p?.clamp(0.02, 1.0),
                            strokeWidth: 2.4,
                            color: widget.accent,
                            backgroundColor: widget.accent.withValues(
                              alpha: 0.18,
                            ),
                          ),
                        ),
                        if (p != null)
                          Text(
                            '${(p * 100).floor()}%',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: widget.fg,
                            ),
                          ),
                      ],
                    ),
                  );
                }
                if (!local) {
                  return Icon(Icons.download_rounded, color: widget.accent);
                }
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ── Link preview ──────────────────────────────────────────────────────────────

/// Card shown above a text message whose link had a title to show.
class LinkPreviewCard extends StatelessWidget {
  final Map<String, dynamic> preview;
  final bool isSent;

  const LinkPreviewCard({
    super.key,
    required this.preview,
    required this.isSent,
  });

  @override
  Widget build(BuildContext context) {
    final url = (preview['u'] ?? '').toString();
    final title = (preview['t'] ?? '').toString();
    final description = (preview['d'] ?? '').toString();
    final host = Uri.tryParse(url)?.host.replaceFirst('www.', '') ?? '';
    final fg = isSent ? Colors.white : AppColors.textPrimary;
    final soft = isSent
        ? Colors.white.withValues(alpha: 0.75)
        : AppColors.textSecondary;

    return GestureDetector(
      onTap: () {
        final uri = Uri.tryParse(url);
        if (uri != null) {
          launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(
          color: isSent
              ? Colors.white.withValues(alpha: 0.16)
              : AppColors.surfaceTint,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
            if (description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: soft),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  Icon(Icons.link_rounded, size: 14, color: soft),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: soft),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
