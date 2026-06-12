import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/group_model.dart';
import '../../../services/encryption_service.dart';
import '../../../services/firestore_service.dart';
import '../../../widgets/chat/image_preview_dialog.dart';

class GroupChatFragment extends StatefulWidget {
  const GroupChatFragment({super.key});

  @override
  State<GroupChatFragment> createState() => _GroupChatFragmentState();
}

class _GroupChatFragmentState extends State<GroupChatFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      floatingActionButton: FloatingActionButton(
        onPressed: () => Navigator.pushNamed(context, AppRoutes.groupCreate),
        backgroundColor: AppColors.primary,
        child: const Icon(Icons.group_add, color: Colors.white),
      ),
      body: StreamBuilder<List<GroupModel>>(
        stream: _firestoreService.streamUserGroups(_currentUid),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final groups = snapshot.data ?? [];

          if (groups.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.group_outlined,
                    size: 72,
                    color: AppColors.textSecondary.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'No Groups Yet',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Tap + to create a new group.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            );
          }

          return ListView.separated(
            itemCount: groups.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 80),
            itemBuilder: (context, index) {
              final group = groups[index];
              final unreadCount = group.getUnreadCount(_currentUid);

              // Decrypt last message preview
              String lastMessagePreview = '';
              if (group.lastMessage.isNotEmpty) {
                if (group.lastMessage == '[Image]') {
                  lastMessagePreview = '📷 Image';
                } else if (group.lastMessage == '[Video]') {
                  lastMessagePreview = '🎥 Video';
                } else {
                  final key = _firestoreService.getGroupEncryptionKey(group.id);
                  lastMessagePreview = EncryptionService.decrypt(
                    group.lastMessage,
                    key,
                  );
                }
              }

              return ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                onTap: () => Navigator.pushNamed(
                  context,
                  AppRoutes.groupChat,
                  arguments: group.id,
                ),
                leading: GestureDetector(
                  onTap: group.image.isNotEmpty
                      ? () => Navigator.of(context).push(
                    PageRouteBuilder(
                      opaque: true,
                      barrierColor: Colors.black,
                      pageBuilder: (_, _, _) => ImagePreviewDialog(
                        imageUrl: group.image,
                        isGif: false,
                      ),
                      transitionsBuilder: (_, animation, _, child) =>
                          FadeTransition(opacity: animation, child: child),
                    ),
                  )
                      : null,
                  child: CircleAvatar(
                    radius: 28,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                    backgroundImage: group.image.isNotEmpty
                        ? CachedNetworkImageProvider(group.image)
                        : null,
                    child: group.image.isEmpty
                        ? Text(
                      group.name.isNotEmpty
                          ? group.name[0].toUpperCase()
                          : '?',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                    )
                        : null,
                  ),
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        group.name,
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
                    if (group.lastMessageTime != null)
                      Text(
                        _formatTime(group.lastMessageTime!),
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
                    if (group.lastMessageSenderId == _currentUid)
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
                            ? 'No messages yet'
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
              );
            },
          );
        },
      ),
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
