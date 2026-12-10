import '../../../widgets/common/list_card.dart';
import '../../../widgets/call/start_call.dart';
import '../../../services/deep_links.dart';
import '../../../services/call_links.dart';
import 'dart:async';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/call_model.dart';
import '../../../services/call_log.dart';
import '../../../services/contact_names.dart';
import '../../../services/call_service.dart';
import '../../../services/firestore_service.dart';
import '../../../services/permission_service.dart';
import '../../../services/user_cache.dart';
import '../../../widgets/common/animations.dart';
import '../../call/outgoing_call_screen.dart';

/// Call history: who called, when, how long — with one tap to call back.
class CallsFragment extends StatefulWidget {
  const CallsFragment({super.key});

  @override
  CallsFragmentState createState() => CallsFragmentState();
}

class CallsFragmentState extends State<CallsFragment> {
  List<CallLogEntry>? _entries;
  final Map<String, ({String name, String? image})> _who = {};

  @override
  void initState() {
    super.initState();
    CallLog.changes.addListener(_load);
    ContactNames.revision.addListener(_rename);
    _load();
    _listenLinks();
  }

  @override
  void dispose() {
    CallLog.changes.removeListener(_load);
    ContactNames.revision.removeListener(_rename);
    _linksSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final entries = await CallLog.history();
    if (!mounted) return;
    setState(() => _entries = entries);
    for (final e in entries) {
      _resolve(e);
    }
  }

  /// Someone's name in the contacts changed.
  void _rename() {
    _who.clear();
    for (final e in _entries ?? const <CallLogEntry>[]) {
      _resolve(e);
    }
  }

  String _key(CallLogEntry e) => e.isGroup ? 'g:${e.groupId}' : 'u:${e.peer}';

  Future<void> _resolve(CallLogEntry e) async {
    final key = _key(e);
    if (_who.containsKey(key)) return;
    _who[key] = (name: '', image: null);
    if (e.isGroup) {
      final group = await FirestoreService().getGroup(e.groupId ?? '');
      _who[key] = (name: group?.name ?? 'Group', image: group?.image);
    } else {
      final user = await UserCache.instance.get(e.peer ?? '');
      _who[key] = (name: user?.name ?? 'Unknown'.tr, image: user?.profilePic);
    }
    if (mounted) setState(() {});
  }

  Future<void> _callBack(CallLogEntry e, {required bool video}) async {
    if (e.isGroup) {
      // Group calls start from the group chat.
      Navigator.pushNamed(context, AppRoutes.groupChat, arguments: e.groupId);
      return;
    }
    if (CallService.starting) return;
    final granted = video
        ? await PermissionService.requestCameraAndMicPermission(context)
        : await PermissionService.requestMicrophonePermission(context);
    if (!granted || !mounted) return;
    final peer =
        UserCache.instance.peek(e.peer ?? '') ??
        await UserCache.instance
            .get(e.peer ?? '')
            .timeout(const Duration(seconds: 8), onTimeout: () => null);
    if (!mounted) return;
    if (peer == null) {
      showAppSnack(context, 'Could not start the call'.tr, error: true);
      return;
    }
    final call = await startCallWithLoader(
      context,
      () => CallService().initiateCall(
        receiverId: peer.uid,
        type: video ? CallType.video : CallType.voice,
      ),
    );
    if (call == null) return;
    await CallLog.outgoing(call);
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OutgoingCallScreen(call: call, receiver: peer),
      ),
    );
  }

  static String _when(DateTime t) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = today.difference(day).inDays;
    final time = DateFormat('h:mm a').format(t);
    if (diff == 0) return 'Today, $time';
    if (diff == 1) return 'Yesterday, $time';
    if (diff < 7) return '${DateFormat('EEEE').format(t)}, $time';
    return '${DateFormat('d MMM').format(t)}, $time';
  }

  static String _duration(int seconds) {
    if (seconds <= 0) return '';
    final m = seconds ~/ 60, s = seconds % 60;
    return m > 0 ? ' · ${m}m ${s}s' : ' · ${s}s';
  }

  Future<void> confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Clear call history?'.tr),
        content: Text('This only removes the list on this phone.'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Clear'.tr),
          ),
        ],
      ),
    );
    if (ok == true) await CallLog.clear();
  }

  List<CallModel> _links = const [];
  StreamSubscription<List<CallModel>>? _linksSub;

  void _listenLinks() {
    _linksSub = CallService().myCallLinks().listen((links) {
      if (mounted) setState(() => _links = links);
    }, onError: (_) {});
  }

  Widget _linkTile(CallModel call) => ListCard(
    child: ListTile(
      leading: CircleAvatar(
        backgroundColor: AppColors.primary.withValues(alpha: 0.12),
        child: Icon(
          call.type == CallType.video
              ? Icons.videocam_rounded
              : Icons.link_rounded,
          color: AppColors.primary,
        ),
      ),
      title: Text(
        call.type == CallType.video
            ? 'Video call link'.tr
            : 'Voice call link'.tr,
      ),
      subtitle: Text(DeepLinks.call(call.linkCode), maxLines: 1),
      onTap: () => CallLinks.share(context, call),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Join now'.tr,
            icon: const Icon(Icons.call_rounded, color: AppColors.success),
            onPressed: () => CallLinks.join(context, call),
          ),
          IconButton(
            tooltip: 'Delete'.tr,
            icon: Icon(
              Icons.delete_outline_rounded,
              color: AppColors.textSecondary,
            ),
            onPressed: () => CallService().deleteCallLink(call.id),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    if (entries == null) {
      return ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 8),
        itemCount: 6,
        itemBuilder: (_, _) => const SkeletonListTile(),
      );
    }
    final links = _links;
    if (entries.isEmpty && links.isEmpty) {
      return EmptyState(
        icon: Icons.call_outlined,
        title: 'No calls yet'.tr,
        message:
            'Voice and video calls you make or receive will be listed here.'.tr,
        action: OutlinedButton.icon(
          onPressed: () => CallLinks.create(context),
          icon: const Icon(Icons.add_link_rounded),
          label: Text('Create call link'.tr),
        ),
      );
    }

    return ListView.builder(
      padding: EdgeInsets.only(
        top: 8,
        bottom: MediaQuery.paddingOf(context).bottom + 16,
      ),
      itemCount: _links.length + entries.length + 1,
      itemBuilder: (context, index) {
        // Active call links first.
        if (index < _links.length) return _linkTile(_links[index]);
        final rawIndex = index - _links.length;
        if (rawIndex == entries.length) {
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Center(
              child: TextButton.icon(
                onPressed: confirmClear,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: Text('Clear call history'.tr),
              ),
            ),
          );
        }
        final e = entries[rawIndex];
        final who = _who[_key(e)];
        final name = who?.name ?? '';
        final color = e.missed ? AppColors.error : AppColors.textSecondary;
        final label = switch (e.status) {
          'missed' => 'Missed'.tr,
          'declined' => e.outgoing ? 'Declined'.tr : 'You declined'.tr,
          'no_answer' => 'No answer'.tr,
          _ => e.outgoing ? 'Outgoing'.tr : 'Incoming'.tr,
        };

        return FadeSlideIn(
          key: ValueKey(e.id),
          index: rawIndex,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(18),
            ),
            child: ListTile(
              contentPadding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
              leading: AppAvatar(
                imageUrl: who?.image,
                name: name,
                radius: 25,
                fallbackIcon: e.isGroup ? Icons.groups_rounded : null,
              ),
              title: Text(
                name.isEmpty ? '…' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: e.missed ? AppColors.error : AppColors.textPrimary,
                ),
              ),
              subtitle: Row(
                children: [
                  Icon(
                    e.outgoing
                        ? Icons.call_made_rounded
                        : e.missed
                        ? Icons.call_missed_rounded
                        : Icons.call_received_rounded,
                    size: 15,
                    color: e.outgoing ? AppColors.success : color,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '$label · ${_when(e.time)}${_duration(e.durationSeconds)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              trailing: IconButton(
                tooltip: e.isVideo ? 'Video call'.tr : 'Voice call'.tr,
                icon: Icon(
                  e.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                  color: AppColors.primary,
                ),
                onPressed: () => _callBack(e, video: e.isVideo),
              ),
              onTap: () {
                if (e.isGroup) {
                  Navigator.pushNamed(
                    context,
                    AppRoutes.groupChat,
                    arguments: e.groupId,
                  );
                } else {
                  Navigator.pushNamed(
                    context,
                    AppRoutes.chat,
                    arguments: e.peer,
                  );
                }
              },
            ),
          ),
        );
      },
    );
  }
}
