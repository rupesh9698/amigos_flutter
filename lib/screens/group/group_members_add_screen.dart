import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../config/app_colors.dart';
import '../../models/group_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../widgets/common/custom_button.dart';
import '../../widgets/common/friend_picker.dart';

/// Adds friends to a group: search by name or username and pick one or
/// many (works with thousands of friends).
class GroupMembersAddScreen extends StatefulWidget {
  const GroupMembersAddScreen({super.key});

  @override
  State<GroupMembersAddScreen> createState() => _GroupMembersAddScreenState();
}

class _GroupMembersAddScreenState extends State<GroupMembersAddScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  List<UserModel> _friends = [];
  Set<String> _selectedUids = {};
  bool _loadingFriends = true;
  bool _isAdding = false;
  late String _groupId;
  bool _initialized = false;

  Future<void> _loadData(GroupModel group) async {
    if (_initialized) return;
    _initialized = true;

    final friends = await _firestoreService.streamFriends(_currentUid).first;

    // People already in the group are not offered.
    final eligible =
        friends.where((f) => !group.members.contains(f.uid)).toList()..sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );

    if (mounted) {
      setState(() {
        _friends = eligible;
        _loadingFriends = false;
      });
    }
  }

  Future<void> _handleAdd() async {
    if (_selectedUids.isEmpty) {
      _showSnack('Select at least one friend to add.'.tr);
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
        _selectedUids.length == 1
            ? '1 member added'.tr
            : '${_selectedUids.length} ${'members added'.tr}',
      );
      Navigator.pop(context);
    } catch (e) {
      _showSnack('Failed to add members. Please try again.'.tr);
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
        appBar: AppBar(title: Text('Add Members'.tr)),
        body: Center(child: Text('Group not found.'.tr)),
      );
    }

    _groupId = groupId;

    return StreamBuilder<GroupModel?>(
      stream: _firestoreService.streamGroup(groupId),
      builder: (context, snap) {
        if (snap.data == null) {
          return Scaffold(
            appBar: AppBar(title: Text('Add Members'.tr)),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        _loadData(snap.data!);

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
            title: Text(
              _selectedUids.isEmpty
                  ? 'Add Members'.tr
                  : '${_selectedUids.length} ${'selected'.tr}',
            ),
          ),
          body: Column(
            children: [
              Expanded(
                child: _loadingFriends
                    ? const Center(child: CircularProgressIndicator())
                    : FriendPicker(
                        friends: _friends,
                        selected: _selectedUids,
                        emptyText:
                            'All your friends are\nalready in this group.'.tr,
                        onChanged: (s) => setState(() => _selectedUids = s),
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
                    text: _selectedUids.length == 1
                        ? 'Add 1 member'.tr
                        : '${'Add'.tr} ${_selectedUids.length} ${'members'.tr}',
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
