import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/chat_model.dart';
import '../../../models/user_model.dart';
import '../../../services/encryption_service.dart';
import '../../../services/firestore_service.dart';

class ChatFragment extends StatefulWidget {
  final Function(Set<String> selected) onSelectionChanged;

  const ChatFragment({super.key, required this.onSelectionChanged});

  @override
  ChatFragmentState createState() => ChatFragmentState();
}

class ChatFragmentState extends State<ChatFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  final Set<String> _selectedChatIds = {};
  bool get _isSelecting => _selectedChatIds.isNotEmpty;

  void _toggleSelect(String chatId) {
    setState(() {
      if (_selectedChatIds.contains(chatId)) {
        _selectedChatIds.remove(chatId);
      } else {
        _selectedChatIds.add(chatId);
      }
    });
    widget.onSelectionChanged(Set.from(_selectedChatIds));
  }

  // Called by MainScreen when X is pressed
  void clearSelection() {
    setState(() => _selectedChatIds.clear());
    widget.onSelectionChanged({});
  }

  // Called by MainScreen delete button
  Future<void> deleteSelected(Set<String> ids) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Conversations'),
        content: Text(
          'Delete ${ids.length} conversation${ids.length > 1 ? 's' : ''}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    for (final chatId in ids) {
      await _firestoreService.deleteChatForUser(
        chatId: chatId,
        userId: _currentUid,
      );
    }

    clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ChatModel>>(
      stream: _firestoreService.streamUserChats(_currentUid),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        final chats = snapshot.data ?? [];

        if (chats.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.chat_bubble_outline,
                  size: 72,
                  color: AppColors.textSecondary.withValues(alpha: 0.4),
                ),
                const SizedBox(height: 16),
                const Text(
                  'No Conversations Yet',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Add friends to start chatting.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ),
          );
        }

        return ListView.separated(
          itemCount: chats.length,
          separatorBuilder: (_, _) => const Divider(height: 1, indent: 80),
          itemBuilder: (context, index) {
            final chat = chats[index];
            final otherUid = chat.otherUserId(_currentUid);
            final unreadCount = chat.getUnreadCount(_currentUid);
            final isSelected = _selectedChatIds.contains(chat.id);

            return FutureBuilder<UserModel?>(
              future: _firestoreService.getUser(otherUid),
              builder: (context, userSnap) {
                final user = userSnap.data;

                String lastMessagePreview = '';
                if (chat.lastMessage.isNotEmpty) {
                  if (chat.lastMessage == '[Image]') {
                    lastMessagePreview = '📷 Image';
                  } else if (chat.lastMessage == '[Video]') {
                    lastMessagePreview = '🎥 Video';
                  } else {
                    final key = EncryptionService.deriveChatKey(
                      _currentUid,
                      otherUid,
                    );
                    lastMessagePreview = EncryptionService.decrypt(
                      chat.lastMessage,
                      key,
                    );
                  }
                }

                return AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  color: isSelected
                      ? AppColors.primary.withValues(alpha: 0.12)
                      : Colors.white,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    onLongPress: () => _toggleSelect(chat.id),
                    onTap: () {
                      if (_isSelecting) {
                        _toggleSelect(chat.id);
                      } else {
                        Navigator.pushNamed(
                          context,
                          AppRoutes.chat,
                          arguments: otherUid,
                        );
                      }
                    },
                    leading: Stack(
                      children: [
                        if (isSelected)
                          Container(
                            width: 56,
                            height: 56,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check,
                              color: Colors.white,
                              size: 28,
                            ),
                          )
                        else
                          CircleAvatar(
                            radius: 28,
                            backgroundColor: AppColors.primary.withValues(
                              alpha: 0.15,
                            ),
                            backgroundImage:
                                (user?.profilePic.isNotEmpty ?? false)
                                ? CachedNetworkImageProvider(user!.profilePic)
                                : null,
                            child: (user?.profilePic.isEmpty ?? true)
                                ? Text(
                                    user?.name.isNotEmpty == true
                                        ? user!.name[0].toUpperCase()
                                        : '?',
                                    style: const TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primary,
                                    ),
                                  )
                                : null,
                          ),
                        if (!isSelected && user != null)
                          Positioned(
                            bottom: 0,
                            right: 0,
                            child: Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                color: user.online
                                    ? AppColors.online
                                    : AppColors.offline,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            user?.name ?? 'Loading...',
                            style: TextStyle(
                              fontWeight: unreadCount > 0
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              fontSize: 15,
                              color: AppColors.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (chat.lastMessageTime != null)
                          Text(
                            _formatTime(chat.lastMessageTime!),
                            style: TextStyle(
                              fontSize: 12,
                              color: unreadCount > 0
                                  ? AppColors.primary
                                  : AppColors.textSecondary,
                              fontWeight: unreadCount > 0
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                      ],
                    ),
                    subtitle: Row(
                      children: [
                        if (chat.lastMessageSenderId == _currentUid)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.done_all,
                              size: 14,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        Expanded(
                          child: Text(
                            lastMessagePreview.isEmpty
                                ? 'Say hello! 👋'
                                : lastMessagePreview,
                            style: TextStyle(
                              fontSize: 13,
                              color: unreadCount > 0
                                  ? AppColors.textPrimary
                                  : AppColors.textSecondary,
                              fontWeight: unreadCount > 0
                                  ? FontWeight.w500
                                  : FontWeight.normal,
                              fontStyle: lastMessagePreview.isEmpty
                                  ? FontStyle.italic
                                  : FontStyle.normal,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (unreadCount > 0)
                          Container(
                            margin: const EdgeInsets.only(left: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              unreadCount > 99 ? '99+' : '$unreadCount',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  String _formatTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);
    if (diff.inDays == 0) return DateFormat('h:mm a').format(dateTime);
    if (diff.inDays == 1) return 'Yesterday';
    if (diff.inDays < 7) return DateFormat('EEE').format(dateTime);
    return DateFormat('dd/MM/yy').format(dateTime);
  }
}
