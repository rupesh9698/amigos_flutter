import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/group_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../widgets/common/custom_button.dart';

class GroupMembersAddScreen extends StatefulWidget {
  const GroupMembersAddScreen({super.key});

  @override
  State<GroupMembersAddScreen> createState() => _GroupMembersAddScreenState();
}

class _GroupMembersAddScreenState extends State<GroupMembersAddScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  List<UserModel> _friends = [];
  final Set<String> _selectedUids = {};
  bool _loadingFriends = true;
  bool _isAdding = false;
  String _searchQuery = '';
  late String _groupId;
  bool _initialized = false;

  Future<void> _loadData(GroupModel group) async {
    if (_initialized) return;
    _initialized = true;

    final friends = await _firestoreService.streamFriends(_currentUid).first;

    // Filter out people already in the group
    final eligible = friends
        .where((f) => !group.members.contains(f.uid))
        .toList();

    if (mounted) {
      setState(() {
        _friends = eligible;
        _loadingFriends = false;
      });
    }
  }

  Future<void> _handleAdd() async {
    if (_selectedUids.isEmpty) {
      _showSnack('Select at least one friend to add.');
      return;
    }

    setState(() => _isAdding = true);

    try {
      await _firestoreService.addGroupMembers(
        groupId: _groupId,
        newMemberUids: _selectedUids.toList(),
      );

      if (!mounted) return;
      _showSnack(
        '${_selectedUids.length} member${_selectedUids.length > 1 ? 's' : ''} added!',
      );
      Navigator.pop(context);
    } catch (e) {
      _showSnack('Failed to add members. Please try again.');
    } finally {
      if (mounted) setState(() => _isAdding = false);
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

  @override
  Widget build(BuildContext context) {
    final groupId = ModalRoute.of(context)?.settings.arguments as String?;

    if (groupId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Add Members')),
        body: const Center(child: Text('Group not found.')),
      );
    }

    _groupId = groupId;

    return StreamBuilder<GroupModel?>(
      stream: _firestoreService.streamGroup(groupId),
      builder: (context, snap) {
        if (snap.data == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Add Members')),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        _loadData(snap.data!);

        final filtered = _friends
            .where(
              (f) =>
                  f.name.toLowerCase().contains(_searchQuery.toLowerCase()) ||
                  f.email.toLowerCase().contains(_searchQuery.toLowerCase()),
            )
            .toList();

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
            title: Text(
              _selectedUids.isEmpty
                  ? 'Add Members'
                  : '${_selectedUids.length} selected',
            ),
          ),
          body: Column(
            children: [
              // ── Search ──────────────────────────────────────────────
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextField(
                  onChanged: (val) => setState(() => _searchQuery = val),
                  decoration: InputDecoration(
                    hintText: 'Search friends...',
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
                            onPressed: () => setState(() => _searchQuery = ''),
                          )
                        : null,
                    contentPadding: const EdgeInsets.symmetric(vertical: 0),
                  ),
                ),
              ),

              // ── Friends list ─────────────────────────────────────────
              Expanded(
                child: _loadingFriends
                    ? const Center(child: CircularProgressIndicator())
                    : filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.person_search,
                              size: 56,
                              color: AppColors.textSecondary.withValues(
                                alpha: 0.4,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _friends.isEmpty
                                  ? 'All your friends are\nalready in this group.'
                                  : 'No friends match\n"$_searchQuery"',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 72),
                        itemBuilder: (context, index) {
                          final friend = filtered[index];
                          final isSelected = _selectedUids.contains(friend.uid);

                          return ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            onTap: () {
                              setState(() {
                                if (isSelected) {
                                  _selectedUids.remove(friend.uid);
                                } else {
                                  _selectedUids.add(friend.uid);
                                }
                              });
                            },
                            leading: CircleAvatar(
                              radius: 24,
                              backgroundColor: AppColors.primary.withValues(
                                alpha: 0.15,
                              ),
                              backgroundImage: friend.profilePic.isNotEmpty
                                  ? CachedNetworkImageProvider(
                                      friend.profilePic,
                                    )
                                  : null,
                              child: friend.profilePic.isEmpty
                                  ? Text(
                                      friend.name.isNotEmpty
                                          ? friend.name[0].toUpperCase()
                                          : '?',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.primary,
                                      ),
                                    )
                                  : null,
                            ),
                            title: Text(
                              friend.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 15,
                              ),
                            ),
                            subtitle: Text(
                              friend.email,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            trailing: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: isSelected
                                    ? AppColors.primary
                                    : Colors.transparent,
                                border: Border.all(
                                  color: isSelected
                                      ? AppColors.primary
                                      : AppColors.divider,
                                  width: 2,
                                ),
                              ),
                              child: isSelected
                                  ? const Icon(
                                      Icons.check,
                                      color: Colors.white,
                                      size: 16,
                                    )
                                  : null,
                            ),
                          );
                        },
                      ),
              ),

              // ── Add button ───────────────────────────────────────────
              if (_selectedUids.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(
                    left: 16,
                    right: 16,
                    top: 12,
                    bottom: MediaQuery.of(context).padding.bottom + 12,
                  ),
                  child: CustomButton(
                    text:
                        'Add ${_selectedUids.length} Member${_selectedUids.length > 1 ? 's' : ''}',
                    isLoading: _isAdding,
                    onPressed: _handleAdd,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
