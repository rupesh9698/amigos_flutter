import '../../widgets/common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/user_model.dart';
import '../../services/app_settings.dart';
import '../../services/firestore_service.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';

/// Picks friends: several (close friends) or one (a mention sticker).
class FriendPickerScreen extends StatefulWidget {
  final String title;
  final bool multi;
  final Set<String> initial;

  const FriendPickerScreen({
    super.key,
    required this.title,
    this.multi = true,
    this.initial = const {},
  });

  /// Edits the close friends list (saved on Done).
  static Future<void> editCloseFriends(BuildContext context) async {
    final picked = await Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => FriendPickerScreen(
          title: 'Close friends'.tr,
          initial: AppSettings.instance.closeFriends,
        ),
      ),
    );
    if (picked != null) await AppSettings.instance.setCloseFriends(picked);
  }

  /// One friend, or null.
  static Future<UserModel?> pickOne(BuildContext context, String title) async {
    final picked = await Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => FriendPickerScreen(title: title, multi: false),
      ),
    );
    if (picked == null || picked.isEmpty) return null;
    return FirestoreService().getUser(picked.first);
  }

  @override
  State<FriendPickerScreen> createState() => _FriendPickerScreenState();
}

class _FriendPickerScreenState extends State<FriendPickerScreen> {
  late final Set<String> _picked = {...widget.initial};
  final String _me = FirebaseAuth.instance.currentUser?.uid ?? '';
  String _query = '';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.multi)
            TextButton(
              onPressed: () => Navigator.pop(context, _picked),
              child: Text(
                '${'Done'.tr}${_picked.isEmpty ? '' : ' (${_picked.length})'}',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              decoration: InputDecoration(
                hintText: 'Search friends'.tr,
                prefixIcon: const Icon(Icons.search_rounded),
                filled: true,
                fillColor: AppColors.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: StreamBuilder<List<String>>(
              stream: FirestoreService().streamFriendIds(_me),
              builder: (context, snap) {
                final ids = snap.data;
                if (ids == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (ids.isEmpty) {
                  return Center(
                    child: Text(
                      'Add friends first.'.tr,
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  );
                }
                return ListView.builder(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.paddingOf(context).bottom + 16,
                  ),
                  itemCount: ids.length,
                  itemBuilder: (_, i) => UserBuilder(
                    uid: ids[i],
                    builder: (context, user) {
                      if (user == null) return const SizedBox(height: 64);
                      final match =
                          _query.isEmpty ||
                          user.name.toLowerCase().contains(_query) ||
                          user.username.toLowerCase().contains(_query);
                      if (!match) return const SizedBox.shrink();
                      final on = _picked.contains(user.uid);
                      return ListCard(
                        child: ListTile(
                          leading: AppAvatar(
                            imageUrl: user.profilePic,
                            name: user.name,
                            radius: 22,
                          ),
                          title: Text(user.name),
                          subtitle: Text('@${user.username}'),
                          trailing: widget.multi
                              ? Checkbox(
                                  value: on,
                                  activeColor: AppColors.primary,
                                  onChanged: (_) => _toggle(user.uid),
                                )
                              : null,
                          onTap: () => widget.multi
                              ? _toggle(user.uid)
                              : Navigator.pop(context, {user.uid}),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _toggle(String uid) => setState(
    () => _picked.contains(uid) ? _picked.remove(uid) : _picked.add(uid),
  );
}
