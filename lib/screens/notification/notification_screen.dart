import 'package:amigos/l10n/l10n.dart';
import '../../widgets/common/animations.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/notification_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';

class NotificationScreen extends StatefulWidget {
  const NotificationScreen({super.key});

  @override
  State<NotificationScreen> createState() => _NotificationScreenState();
}

class _NotificationScreenState extends State<NotificationScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  final Map<String, UserModel> _userCache = {};

  Future<UserModel?> _getUser(String uid) async {
    if (_userCache.containsKey(uid)) return _userCache[uid];
    final user = await _firestoreService.getUser(uid);
    if (user != null) _userCache[uid] = user;
    return user;
  }

  IconData _iconForType(String type) {
    switch (type) {
      case 'like':
        return Icons.favorite;
      case 'comment':
        return Icons.chat_bubble;
      case 'friendRequest':
        return Icons.person_add;
      case 'friendRequestAccepted':
        return Icons.people;
      case 'message':
        return Icons.message;
      case 'newStory':
        return Icons.photo;
      case 'groupMessage':
        return Icons.group;
      case 'groupAdded':
        return Icons.group_add;
      default:
        return Icons.notifications;
    }
  }

  Color _colorForType(String type) {
    switch (type) {
      case 'like':
        return Colors.red;
      case 'comment':
        return AppColors.primary;
      case 'friendRequest':
        return AppColors.online;
      case 'friendRequestAccepted':
        return AppColors.online;
      case 'message':
        return AppColors.primary;
      case 'newStory':
        return Colors.orange;
      case 'groupMessage':
        return Colors.teal;
      case 'groupAdded':
        return Colors.teal;
      default:
        return AppColors.textSecondary;
    }
  }

  void _handleNotificationTap(BuildContext context, NotificationModel notif) {
    switch (notif.type) {
      case 'like':
      case 'comment':
        if (notif.postId != null) {
          Navigator.pushNamed(
            context,
            AppRoutes.postDetails,
            arguments: notif.postId,
          );
        }
        break;
      case 'friendRequest':
        Navigator.pushNamed(context, AppRoutes.friendRequest);
        break;
      case 'friendRequestAccepted':
        Navigator.pushNamed(
          context,
          AppRoutes.otherUserProfile,
          arguments: notif.fromUserId,
        );
        break;
      case 'message':
        Navigator.pushNamed(
          context,
          AppRoutes.chat,
          arguments: notif.fromUserId,
        );
        break;
      case 'newStory':
        Navigator.pushNamed(
          context,
          AppRoutes.otherUserProfile,
          arguments: notif.fromUserId,
        );
        break;
    }
  }

  @override
  void initState() {
    super.initState();
    // Mark all as read when screen opens
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _firestoreService.markAllNotificationsRead(_currentUid);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Notifications'.tr)),
      body: StreamBuilder<List<NotificationModel>>(
        stream: _firestoreService.streamNotifications(_currentUid),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final notifications = snapshot.data ?? [];

          if (notifications.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.notifications_none,
                    size: 72,
                    color: AppColors.textSecondary.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No Notifications Yet'.tr,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Activity from friends will appear here.'.tr,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            );
          }

          return ListView.separated(
            itemCount: notifications.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
            itemBuilder: (context, index) {
              final notif = notifications[index];

              return FadeSlideIn(
                key: ValueKey(notif.id),
                index: index,
                child: FutureBuilder<UserModel?>(
                  future: _getUser(notif.fromUserId),
                  builder: (context, userSnap) {
                    final user = userSnap.data;

                    return InkWell(
                      onTap: () => _handleNotificationTap(context, notif),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        color: notif.read
                            ? AppColors.surface
                            : AppColors.primary.withValues(alpha: 0.05),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Avatar with notification icon badge
                            Stack(
                              children: [
                                CircleAvatar(
                                  radius: 24,
                                  backgroundColor: AppColors.primary.withValues(
                                    alpha: 0.15,
                                  ),
                                  backgroundImage:
                                      (user?.profilePic.isNotEmpty ?? false)
                                      ? CachedNetworkImageProvider(
                                          user!.profilePic,
                                        )
                                      : null,
                                  child: (user?.profilePic.isEmpty ?? true)
                                      ? Text(
                                          user?.name.isNotEmpty == true
                                              ? user!.name[0].toUpperCase()
                                              : '?',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: AppColors.primary,
                                          ),
                                        )
                                      : null,
                                ),
                                Positioned(
                                  bottom: 0,
                                  right: 0,
                                  child: Container(
                                    padding: const EdgeInsets.all(3),
                                    decoration: BoxDecoration(
                                      color: _colorForType(notif.type),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 1.5,
                                      ),
                                    ),
                                    child: Icon(
                                      _iconForType(notif.type),
                                      color: Colors.white,
                                      size: 10,
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(width: 12),

                            // Content
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  RichText(
                                    text: TextSpan(
                                      children: [
                                        TextSpan(
                                          text: '${user?.name ?? 'Someone'} ',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 14,
                                            color: AppColors.textPrimary,
                                          ),
                                        ),
                                        TextSpan(
                                          text: notif.message,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: AppColors.textPrimary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _formatTime(notif.createdAt),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Unread dot
                            if (!notif.read)
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: AppColors.primary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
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
    if (diff.inSeconds < 60) return 'Just now'.tr;
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('MMM d').format(dateTime);
  }
}
