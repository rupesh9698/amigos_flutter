import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/user_model.dart';
import '../../../models/friend_request_model.dart';
import '../../../services/firestore_service.dart';
import '../../../widgets/common/user_list_tile.dart';

class UsersFragment extends StatefulWidget {
  const UsersFragment({super.key});

  @override
  State<UsersFragment> createState() => _UsersFragmentState();
}

class _UsersFragmentState extends State<UsersFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ─── Determine friend status for a given user ─────────────────────────────
  FriendStatus _resolveFriendStatus(
    List<String> friendIds,
    List<FriendRequestModel> receivedRequests,
    List<FriendRequestModel> sentRequests,
    String otherUid,
  ) {
    if (friendIds.contains(otherUid)) return FriendStatus.friend;

    final received = receivedRequests.any((r) => r.senderId == otherUid);
    if (received) return FriendStatus.requestReceived;

    final sent = sentRequests.any((r) => r.receiverId == otherUid);
    if (sent) return FriendStatus.requestSent;

    return FriendStatus.none;
  }

  // ─── Handle tap on action chip ────────────────────────────────────────────
  Future<void> _handleAction(UserModel user, FriendStatus status) async {
    switch (status) {
      case FriendStatus.none:
        await _firestoreService.sendFriendRequest(
          senderId: _currentUid,
          receiverId: user.uid,
        );
        _showSnack('Friend request sent to ${user.name}');
        break;

      case FriendStatus.requestSent:
        final confirm = await _showConfirmDialog(
          title: 'Cancel Request',
          content: 'Cancel your friend request to ${user.name}?',
          confirmText: 'Cancel Request',
        );
        if (confirm == true) {
          await _firestoreService.cancelFriendRequest(
            senderId: _currentUid,
            receiverId: user.uid,
          );
          _showSnack('Request cancelled');
        }
        break;

      case FriendStatus.requestReceived:
        // Quick accept from the users list
        await _firestoreService.acceptFriendRequest(
          senderId: user.uid,
          receiverId: _currentUid,
        );
        _showSnack('You are now friends with ${user.name}!');
        break;

      case FriendStatus.friend:
        // Tapping "Friends" chip does nothing here — manage from profile
        break;
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(12),
      ),
    );
  }

  Future<bool?> _showConfirmDialog({
    required String title,
    required String content,
    required String confirmText,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              confirmText,
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // ── Search Bar ──────────────────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _searchController,
            onChanged: (val) =>
                setState(() => _searchQuery = val.toLowerCase()),
            decoration: InputDecoration(
              hintText: 'Search users...',
              prefixIcon: const Icon(
                Icons.search,
                color: AppColors.textSecondary,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(
                        Icons.clear,
                        color: AppColors.textSecondary,
                      ),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
            ),
          ),
        ),

        // ── Friend Requests Button ──────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: StreamBuilder<List<FriendRequestModel>>(
            stream: _firestoreService.streamReceivedRequests(_currentUid),
            builder: (context, snapshot) {
              final pendingCount = snapshot.data?.length ?? 0;

              return InkWell(
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.friendRequest),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.person_add_outlined,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'Friend Requests',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (pendingCount > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '$pendingCount',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right, color: AppColors.primary),
                    ],
                  ),
                ),
              );
            },
          ),
        ),

        const Divider(height: 16),

        // ── Users List ──────────────────────────────────────────────────────
        Expanded(
          child: StreamBuilder<List<String>>(
            stream: _firestoreService.streamFriendIds(_currentUid),
            builder: (context, friendSnap) {
              final friendIds = friendSnap.data ?? [];

              return StreamBuilder<List<FriendRequestModel>>(
                stream: _firestoreService.streamReceivedRequests(_currentUid),
                builder: (context, receivedSnap) {
                  final receivedRequests = receivedSnap.data ?? [];

                  return StreamBuilder<List<FriendRequestModel>>(
                    stream: _firestoreService.streamSentRequests(_currentUid),
                    builder: (context, sentSnap) {
                      final sentRequests = sentSnap.data ?? [];

                      return StreamBuilder<List<UserModel>>(
                        stream: _firestoreService.streamAllUsers(_currentUid),
                        builder: (context, usersSnap) {
                          if (usersSnap.connectionState ==
                              ConnectionState.waiting) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }

                          if (usersSnap.hasError) {
                            return const Center(
                              child: Text('Something went wrong.'),
                            );
                          }

                          var users = usersSnap.data ?? [];

                          // Apply search filter
                          if (_searchQuery.isNotEmpty) {
                            users = users
                                .where(
                                  (u) =>
                                      u.name.toLowerCase().contains(
                                        _searchQuery,
                                      ) ||
                                      u.email.toLowerCase().contains(
                                        _searchQuery,
                                      ),
                                )
                                .toList();
                          }

                          if (users.isEmpty) {
                            return Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(
                                    Icons.search_off,
                                    size: 48,
                                    color: AppColors.textSecondary,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    _searchQuery.isNotEmpty
                                        ? 'No users match "$_searchQuery"'
                                        : 'No users registered yet',
                                    style: const TextStyle(
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          return ListView.separated(
                            itemCount: users.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1, indent: 72),
                            itemBuilder: (context, index) {
                              final user = users[index];
                              final status = _resolveFriendStatus(
                                friendIds,
                                receivedRequests,
                                sentRequests,
                                user.uid,
                              );

                              return UserListTile(
                                user: user,
                                friendStatus: status,
                                onTap: () {
                                  Navigator.pushNamed(
                                    context,
                                    AppRoutes.otherUserProfile,
                                    arguments: user.uid,
                                  );
                                },
                                onActionPressed: () =>
                                    _handleAction(user, status),
                              );
                            },
                          );
                        },
                      );
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
