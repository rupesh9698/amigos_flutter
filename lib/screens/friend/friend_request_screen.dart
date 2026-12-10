import '../../widgets/common/animations.dart';
import '../../widgets/common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/friend_request_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../services/user_cache.dart';

class FriendRequestScreen extends StatefulWidget {
  const FriendRequestScreen({super.key});

  @override
  State<FriendRequestScreen> createState() => _FriendRequestScreenState();
}

class _FriendRequestScreenState extends State<FriendRequestScreen> {
  final Map<String, Stream<UserModel?>> _senders = {};

  /// The sender's profile: one read that waits for sign-in, then live.
  Stream<UserModel?> _senderOf(String uid) => _senders[uid] ??= () async* {
    final first = await UserCache.instance.get(uid);
    if (first != null) yield first;
    yield* UserCache.instance.watch(uid);
  }().asBroadcastStream();

  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  // Track which requests are being processed to show per-item loading
  final Set<String> _processingIds = {};

  Future<void> _accept(FriendRequestModel request) async {
    setState(() => _processingIds.add(request.id));
    try {
      await _firestoreService.acceptFriendRequest(
        senderId: request.senderId,
        receiverId: _currentUid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Friend request accepted!'.tr),
            backgroundColor: AppColors.online,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            margin: const EdgeInsets.all(12),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _processingIds.remove(request.id));
    }
  }

  Future<void> _reject(FriendRequestModel request) async {
    setState(() => _processingIds.add(request.id));
    try {
      await _firestoreService.rejectFriendRequest(
        senderId: request.senderId,
        receiverId: _currentUid,
      );
    } finally {
      if (mounted) setState(() => _processingIds.remove(request.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Friend Requests'.tr)),
      body: StreamBuilder<List<FriendRequestModel>>(
        stream: _firestoreService.streamReceivedRequests(_currentUid),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final requests = snapshot.data ?? [];

          if (requests.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.person_add_disabled_outlined,
                    size: 72,
                    color: AppColors.textSecondary.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No Pending Requests'.tr,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'When someone sends you a friend\nrequest it will appear here.'
                        .tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: requests.length,
            separatorBuilder: (_, _) => const SizedBox.shrink(),
            itemBuilder: (context, index) {
              final request = requests[index];
              final isProcessing = _processingIds.contains(request.id);

              return StreamBuilder<UserModel?>(
                // Live: fills in as soon as the profile can be read, also
                // when the screen was opened straight from a notification.
                stream: _senderOf(request.senderId),
                initialData: UserCache.instance.peek(request.senderId),
                builder: (context, userSnap) {
                  // Until the profile itself arrives, the copy saved on the
                  // request (always there once the request is).
                  final user = userSnap.data ?? request.senderPreview;

                  return ListCard(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      onTap: () => Navigator.pushNamed(
                        context,
                        AppRoutes.otherUserProfile,
                        arguments: request.senderId,
                      ),
                      leading: AppAvatar(
                        imageUrl: user?.profilePic,
                        name: user?.name ?? '',
                        radius: 28,
                      ),
                      title: Text(
                        user?.name ?? 'Loading...'.tr,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        user?.handle ?? '',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      trailing: isProcessing
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Reject button
                                IconButton(
                                  onPressed: () => _reject(request),
                                  icon: const Icon(Icons.close),
                                  style: IconButton.styleFrom(
                                    backgroundColor: AppColors.error.withValues(
                                      alpha: 0.1,
                                    ),
                                    foregroundColor: AppColors.error,
                                  ),
                                  tooltip: 'Reject'.tr,
                                ),
                                const SizedBox(width: 8),
                                // Accept button
                                IconButton(
                                  onPressed: () => _accept(request),
                                  icon: const Icon(Icons.check),
                                  style: IconButton.styleFrom(
                                    backgroundColor: AppColors.online
                                        .withValues(alpha: 0.1),
                                    foregroundColor: AppColors.online,
                                  ),
                                  tooltip: 'Accept'.tr,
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
      ),
    );
  }
}
