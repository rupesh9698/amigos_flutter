import '../../../widgets/profile/contacts_friends_section.dart';
import '../../../widgets/profile/suggestions_section.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../../widgets/common/animations.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/user_model.dart';
import '../../../models/friend_request_model.dart';
import '../../../services/firestore_service.dart';
import '../../../services/invite.dart';
import '../../../widgets/common/phone_number.dart';
import '../../../widgets/common/user_list_tile.dart';

class UsersFragment extends StatefulWidget {
  const UsersFragment({super.key});

  @override
  State<UsersFragment> createState() => _UsersFragmentState();
}

class _UsersFragmentState extends State<UsersFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  // Made once: a new stream on every rebuild would start again from nothing
  // (and the Friend Requests count would blink out while typing).
  late final Stream<List<FriendRequestModel>> _received = _firestoreService
      .streamReceivedRequests(_currentUid);
  late final Stream<List<FriendRequestModel>> _receivedForList =
      _firestoreService.streamReceivedRequests(_currentUid);
  late final Stream<List<FriendRequestModel>> _sent = _firestoreService
      .streamSentRequests(_currentUid);
  late final Stream<List<String>> _friendIds = _firestoreService
      .streamFriendIds(_currentUid);
  late final Stream<List<UserModel>> _allUsers = _firestoreService
      .streamAllUsers(_currentUid);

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
        try {
          await _firestoreService.sendFriendRequest(
            senderId: _currentUid,
            receiverId: user.uid,
          );
          _showSnack('Friend request sent to ${user.name}');
        } on FriendRequestBlocked catch (e) {
          _showSnack(e.message.tr);
        }
        break;

      case FriendStatus.requestSent:
        final confirm = await _showConfirmDialog(
          title: 'Cancel Request'.tr,
          content: 'Cancel your friend request to ${user.name}?',
          confirmText: 'Cancel Request'.tr,
        );
        if (confirm == true) {
          await _firestoreService.cancelFriendRequest(
            senderId: _currentUid,
            receiverId: user.uid,
          );
          _showSnack('Request cancelled'.tr);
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
            child: Text('No'.tr),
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
              hintText: 'Search by username or number'.tr,
              prefixIcon: Icon(Icons.search, color: AppColors.textSecondary),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(Icons.clear, color: AppColors.textSecondary),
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
            stream: _received,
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
                      Expanded(
                        child: Text(
                          'Friend Requests'.tr,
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
            stream: _friendIds,
            builder: (context, friendSnap) {
              final friendIds = friendSnap.data ?? [];

              return StreamBuilder<List<FriendRequestModel>>(
                stream: _receivedForList,
                builder: (context, receivedSnap) {
                  final receivedRequests = receivedSnap.data ?? [];

                  return StreamBuilder<List<FriendRequestModel>>(
                    stream: _sent,
                    builder: (context, sentSnap) {
                      final sentRequests = sentSnap.data ?? [];

                      return StreamBuilder<List<UserModel>>(
                        stream: _allUsers,
                        builder: (context, usersSnap) {
                          if (usersSnap.connectionState ==
                              ConnectionState.waiting) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }

                          if (usersSnap.hasError) {
                            return Center(
                              child: Text('Something went wrong.'.tr),
                            );
                          }

                          var users = usersSnap.data ?? [];

                          // Not searching: only people from the phone's
                          // contacts and people you may know (friends of
                          // friends). Anyone else is found by username.
                          if (_searchQuery.trim().isEmpty) {
                            return ListView(
                              padding: EdgeInsets.only(
                                bottom:
                                    MediaQuery.paddingOf(context).bottom + 16,
                              ),
                              children: [
                                const ContactsFriendsSection(),
                                SuggestionsSection(
                                  me: _currentUid,
                                  friends: friendIds,
                                  pending: {
                                    for (final r in receivedRequests)
                                      r.senderId,
                                    for (final r in sentRequests) r.receiverId,
                                  },
                                ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    24,
                                    20,
                                    24,
                                    0,
                                  ),
                                  child: Text(
                                    'Looking for someone else? Search their '
                                            'username above, or scan their QR code.'
                                        .tr,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            );
                          }

                          // A whole phone number: whoever has it.
                          final number = Invite.numberIn(_searchQuery);
                          if (number != null) {
                            return ListView(
                              children: [
                                NumberSearchResult(
                                  key: ValueKey(number),
                                  number: number,
                                ),
                              ],
                            );
                          }

                          // Apply search filter
                          if (_searchQuery.isNotEmpty) {
                            users = users
                                .where(
                                  (u) => u.username.contains(
                                    _searchQuery.trim().replaceFirst(
                                      RegExp('^@'),
                                      '',
                                    ),
                                  ),
                                )
                                .toList();
                          }

                          if (users.isEmpty) {
                            return Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.search_off,
                                    size: 48,
                                    color: AppColors.textSecondary,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    _searchQuery.isNotEmpty
                                        ? 'No users match "$_searchQuery"'
                                        : 'No users registered yet'.tr,
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          return ListView.separated(
                            padding: EdgeInsets.only(
                              bottom: MediaQuery.paddingOf(context).bottom + 16,
                            ),
                            itemCount: users.length,
                            separatorBuilder: (_, _) => const SizedBox.shrink(),
                            itemBuilder: (context, index) {
                              final user = users[index];
                              final status = _resolveFriendStatus(
                                friendIds,
                                receivedRequests,
                                sentRequests,
                                user.uid,
                              );

                              return FadeSlideIn(
                                key: ValueKey(user.uid),
                                index: index,
                                child: UserListTile(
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
                                ),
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
