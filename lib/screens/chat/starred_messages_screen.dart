import 'package:amigos/l10n/l10n.dart';
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/firestore_service.dart';
import '../../services/user_cache.dart';
import '../../widgets/chat/message_bubble.dart';
import '../../widgets/common/animations.dart';

/// Starred messages, read straight from the on-device store.
class StarredMessagesScreen extends StatefulWidget {
  const StarredMessagesScreen({super.key});

  @override
  State<StarredMessagesScreen> createState() => _StarredMessagesScreenState();
}

class _StarredMessagesScreenState extends State<StarredMessagesScreen> {
  final ChatRepository _repo = ChatRepository.instance;
  final String _me = FirebaseAuth.instance.currentUser!.uid;

  List<MessageModel>? _messages;
  final Map<String, String> _titles = {};
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _repo.changes.listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await _repo.starredMessages();
    if (!mounted) return;
    setState(() => _messages = list);
    for (final m in list) {
      _resolveTitle(m);
    }
  }

  String _peerOf(MessageModel m) {
    final uids = m.convId.split('_');
    return uids.firstWhere((u) => u != _me, orElse: () => uids.first);
  }

  Future<void> _resolveTitle(MessageModel m) async {
    if (_titles.containsKey(m.convId)) return;
    _titles[m.convId] = '';
    String title;
    if (m.isGroup) {
      title = (await FirestoreService().getGroup(m.convId))?.name ?? 'Group';
    } else {
      title = (await UserCache.instance.get(_peerOf(m)))?.name ?? 'Chat'.tr;
    }
    if (mounted) setState(() => _titles[m.convId] = title);
  }

  /// Opens the chat at [m]. Back from there goes to the chat list, not
  /// back to this list (it replaces everything above the home screen).
  void _open(MessageModel m) {
    bool home(Route<dynamic> r) => r.isFirst;
    if (m.isGroup) {
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.groupChat,
        home,
        arguments: {'groupId': m.convId, 'scrollToMessageId': m.id},
      );
    } else {
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.chat,
        home,
        arguments: {'otherUid': _peerOf(m), 'scrollToMessageId': m.id},
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final messages = _messages;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Starred messages'.tr)),
      body: messages == null
          ? const Center(child: CircularProgressIndicator())
          : messages.isEmpty
          ? EmptyState(
              icon: Icons.star_outline_rounded,
              title: 'No starred messages'.tr,
              message:
                  'Long-press any message and tap the star to keep it handy here.'
                      .tr,
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 10),
              itemCount: messages.length,
              itemBuilder: (context, index) {
                final m = messages[index];
                final mine = m.senderId == _me;
                final title = _titles[m.convId] ?? '';

                return FadeSlideIn(
                  key: ValueKey(m.id),
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                    child: Material(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => _open(m),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      m.isGroup
                                          ? Icons.groups_rounded
                                          : Icons.person_rounded,
                                      size: 16,
                                      color: AppColors.primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        mine ? 'You · $title' : title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.primary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateFormat(
                                        'd MMM yyyy',
                                      ).format(m.timestamp),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Unstar'.tr,
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(
                                        Icons.star_rounded,
                                        color: Colors.amber,
                                        size: 22,
                                      ),
                                      onPressed: () =>
                                          _repo.setStarred(m, false),
                                    ),
                                  ],
                                ),
                              ),
                              // The real bubble, non-interactive: tapping the
                              // card jumps to it inside its chat.
                              IgnorePointer(
                                child: MessageBubble(
                                  message: m.copyWith(isStarred: false),
                                  isSent: mine,
                                  bubbleContext: context,
                                ),
                              ),
                            ],
                          ),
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
