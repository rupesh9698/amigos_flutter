import '../../widgets/common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../widgets/common/animations.dart';

/// Friends of [userId]. Your own list is always available; someone else's is
/// only shown when the two of you are friends.
class FriendsListScreen extends StatefulWidget {
  final String userId;
  final String? title;

  const FriendsListScreen({super.key, required this.userId, this.title});

  @override
  State<FriendsListScreen> createState() => _FriendsListScreenState();
}

class _FriendsListScreenState extends State<FriendsListScreen> {
  final FirestoreService _firestore = FirestoreService();
  final String _me = FirebaseAuth.instance.currentUser!.uid;
  late final Future<bool> _allowed = widget.userId == _me
      ? Future.value(true)
      : _firestore.areFriends(_me, widget.userId);
  late final Stream<List<UserModel>> _friends = _firestore.streamFriends(
    widget.userId,
  );
  String _query = '';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? 'Friends'.tr)),
      body: FutureBuilder<bool>(
        future: _allowed,
        builder: (context, allowed) {
          if (!allowed.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (allowed.data != true) {
            return EmptyState(
              icon: Icons.lock_outline_rounded,
              title: 'Friends only'.tr,
              message:
                  "You can see someone's friends once you are friends with "
                  'them.',
            );
          }
          return StreamBuilder<List<UserModel>>(
            stream: _friends,
            builder: (context, snap) {
              if (!snap.hasData) {
                return ListView.builder(
                  itemCount: 6,
                  itemBuilder: (_, _) => const SkeletonListTile(),
                );
              }
              // A copy: the stream may hand over a fixed (const) list, and
              // sorting that throws, which shows as a blank grey page.
              final all = [...snap.data!]
                ..sort(
                  (a, b) =>
                      a.name.toLowerCase().compareTo(b.name.toLowerCase()),
                );
              if (all.isEmpty) {
                return EmptyState(
                  icon: Icons.people_outline_rounded,
                  title: 'No friends yet'.tr,
                  message: 'Find people in the People tab and add them.'.tr,
                );
              }
              final shown = _query.isEmpty
                  ? all
                  : all.where((u) => u.matches(_query)).toList();

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                    child: TextField(
                      onChanged: (v) =>
                          setState(() => _query = v.trim().toLowerCase()),
                      decoration: InputDecoration(
                        hintText: 'Search ${all.length} friends',
                        prefixIcon: const Icon(Icons.search_rounded),
                        isDense: true,
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.only(bottom: 16),
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final user = shown[i];
                        return FadeSlideIn(
                          key: ValueKey(user.uid),
                          index: i,
                          child: ListCard(
                            child: ListTile(
                              leading: AppAvatar(
                                imageUrl: user.profilePic,
                                name: user.name,
                                radius: 24,
                                online: user.online,
                              ),
                              title: Text(user.name),
                              subtitle: Text(user.handle),
                              trailing: user.uid == _me
                                  ? Text(
                                      'You'.tr,
                                      style: TextStyle(
                                        color: AppColors.textSecondary,
                                      ),
                                    )
                                  : Icon(
                                      Icons.chevron_right_rounded,
                                      color: AppColors.offline,
                                    ),
                              onTap: user.uid == _me
                                  ? null
                                  : () => Navigator.pushNamed(
                                      context,
                                      AppRoutes.otherUserProfile,
                                      arguments: user.uid,
                                    ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
