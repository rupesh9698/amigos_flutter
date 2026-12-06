import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/permission_service.dart';
import '../../services/user_cache.dart';
import '../../services/voice_room_service.dart';
import '../../widgets/common/animations.dart';
import '../call/active_call_screen.dart' show ActiveCallScreenState;

/// Joins (if needed) and shows a group's voice room.
Future<void> openVoiceRoom(
  BuildContext context, {
  required String groupId,
  required String groupName,
}) async {
  final service = VoiceRoomService.instance;
  if (service.groupId != groupId) {
    if (ActiveCallScreenState.activeInstance != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Finish your call first'.tr)));
      return;
    }
    if (!await PermissionService.requestMicrophonePermission(context)) return;
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    unawaited(
      service.join(groupId, groupName).catchError((Object _) {
        messenger.showSnackBar(
          SnackBar(content: Text('Could not join the voice room'.tr)),
        );
      }),
    );
  }
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => VoiceRoomScreen(groupId: groupId, groupName: groupName),
    ),
  );
}

class VoiceRoomScreen extends StatefulWidget {
  final String groupId;
  final String groupName;

  const VoiceRoomScreen({
    super.key,
    required this.groupId,
    required this.groupName,
  });

  @override
  State<VoiceRoomScreen> createState() => _VoiceRoomScreenState();
}

class _VoiceRoomScreenState extends State<VoiceRoomScreen> {
  final VoiceRoomService _service = VoiceRoomService.instance;

  /// Who is talking changes all the time: redraw a few times a second.
  Timer? _tick;

  /// Seen this phone in the room (so leaving it closes the screen).
  bool _wasIn = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_changed);
    _tick = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _changed(),
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    _service.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // Left (here, from the notification or dropped): close the screen.
    final inside = _service.groupId == widget.groupId;
    if (inside) _wasIn = true;
    if (_wasIn && !inside) {
      _tick?.cancel();
      Navigator.maybePop(context);
      return;
    }
    setState(() {});
  }

  Future<void> _leave() async {
    await _service.leave();
  }

  static IconData _outputIcon(String id) {
    if (id.startsWith('bt')) return Icons.bluetooth_audio_rounded;
    if (id.startsWith('wired')) return Icons.headphones_rounded;
    if (id == 'speaker') return Icons.volume_up_rounded;
    return Icons.phone_in_talk_rounded;
  }

  /// With a headset connected: choose where the sound goes; otherwise the
  /// button just flips between the speaker and the earpiece.
  Future<void> _pickOutput() async {
    final headsets = _service.outputs
        .where((o) => o.kind == 'bt' || o.kind == 'wired')
        .toList();
    if (headsets.isEmpty) {
      await _service.toggleSpeaker();
      return;
    }
    final choices = [
      for (final h in headsets)
        (
          id: h.id,
          label: h.name.isNotEmpty
              ? h.name
              : (h.kind == 'bt' ? 'Bluetooth'.tr : 'Headset'.tr),
        ),
      (id: 'earpiece', label: 'Phone'.tr),
      (id: 'speaker', label: 'Speaker'.tr),
    ];
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in choices)
              ListTile(
                leading: Icon(_outputIcon(c.id)),
                title: Text(c.label),
                trailing: c.id == _service.route
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(sheet, c.id),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (id != null) await _service.selectOutput(id);
  }

  @override
  Widget build(BuildContext context) {
    final people = _service.people;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.groupName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              _service.connecting
                  ? 'Connecting…'.tr
                  : '${'Voice room'.tr} · ${people.length} '
                        '${people.length == 1 ? 'person'.tr : 'people'.tr}',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
      body: _service.connecting && people.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 140),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.8,
              ),
              itemCount: people.length,
              itemBuilder: (_, i) => _Person(
                uid: people[i].uid,
                speaking: people[i].speaking,
                muted: people[i].muted,
                isMe: i == 0,
              ),
            ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _RoundButton(
                icon: _outputIcon(_service.route),
                label: _service.outputLabel.tr,
                onTap: _pickOutput,
              ),
              _RoundButton(
                icon: _service.muted
                    ? Icons.mic_off_rounded
                    : Icons.mic_rounded,
                label: _service.muted ? 'Unmute'.tr : 'Mute'.tr,
                active: _service.muted,
                onTap: _service.active ? _service.toggleMute : null,
              ),
              _RoundButton(
                icon: Icons.call_end_rounded,
                label: 'Leave'.tr,
                color: Colors.red,
                onTap: _leave,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Person extends StatelessWidget {
  final String uid;
  final bool speaking;
  final bool muted;
  final bool isMe;

  const _Person({
    required this.uid,
    required this.speaking,
    required this.muted,
    required this.isMe,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: UserCache.instance.watch(uid),
      initialData: UserCache.instance.peek(uid),
      builder: (context, snap) {
        final user = snap.data;
        final name = isMe ? 'You'.tr : (user?.name ?? '');
        return Column(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: speaking && !muted
                          ? AppColors.primary
                          : Colors.transparent,
                      width: 3,
                    ),
                  ),
                  child: AppAvatar(
                    imageUrl: user?.profilePic,
                    name: user?.name ?? '',
                    radius: 34,
                  ),
                ),
                if (muted)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: CircleAvatar(
                      radius: 12,
                      backgroundColor: AppColors.surface,
                      child: const Icon(
                        Icons.mic_off_rounded,
                        size: 15,
                        color: Colors.red,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        );
      },
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool active;

  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = color ?? (active ? AppColors.primary : AppColors.surfaceTint);
    final fg = color != null || active ? Colors.white : AppColors.textPrimary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: bg,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 62,
              height: 62,
              child: Icon(icon, color: fg, size: 28),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(fontSize: 12.5)),
      ],
    );
  }
}

/// The bar at the top of a group chat while people are in its voice room.
class VoiceRoomBanner extends StatelessWidget {
  final String groupId;
  final String groupName;

  const VoiceRoomBanner({
    super.key,
    required this.groupId,
    required this.groupName,
  });

  @override
  Widget build(BuildContext context) {
    final service = VoiceRoomService.instance;
    return StreamBuilder<List<String>>(
      stream: service.watch(groupId),
      builder: (context, snap) {
        return ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            final inside = service.groupId == groupId;
            final count = snap.data?.length ?? 0;
            if (count == 0 && !inside) return const SizedBox.shrink();
            return Material(
              color: AppColors.primary.withValues(alpha: 0.12),
              child: InkWell(
                onTap: () => openVoiceRoom(
                  context,
                  groupId: groupId,
                  groupName: groupName,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.graphic_eq_rounded,
                        color: AppColors.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          inside
                              ? 'You are in the voice room'.tr
                              : '$count ${'in voice room'.tr}',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        inside ? 'Open'.tr : 'Join'.tr,
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
