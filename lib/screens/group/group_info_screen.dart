import '../../widgets/common/list_card.dart';
import '../../widgets/common/blocking_loader.dart';
import 'group_admin_section.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/group_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';

class GroupInfoScreen extends StatefulWidget {
  const GroupInfoScreen({super.key});

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  // ── Snackbar ──────────────────────────────────────────────────────────────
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

  // ── Delete group (admin only) ─────────────────────────────────────────────
  Future<void> _handleDeleteGroup(String groupId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete Group'.tr),
        content: Text(
          'This will permanently delete the group and all its messages for everyone. This cannot be undone.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    _leaving = true;
    // A small "Deleting…" dialog while it runs, then back to the chats.
    final navigator = Navigator.of(context);
    final closeLoader = showBlockingLoader(
      context,
      icon: Icons.delete_outline_rounded,
      title: 'Deleting group…'.tr,
    );
    Object? error;
    try {
      await _firestoreService
          .deleteGroup(groupId)
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      error = e;
    }
    if (error != null) {
      _leaving = false;
      closeLoader();
      if (mounted) {
        _showSnack('Could not delete the group. Try again.'.tr);
      }
      return;
    }
    navigator.popUntil((route) => route.isFirst);
  }

  /// Set while this screen is leaving because the group is gone (deleted
  /// here or by another admin), so it is left only once.
  bool _leaving = false;

  void _groupGone() {
    if (_leaving) return;
    _leaving = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  /// The group was loaded once (null afterwards means it was deleted).
  bool _hadGroup = false;

  // ── Leave group (non-admin) ───────────────────────────────────────────────
  Future<void> _handleLeaveGroup(String groupId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Leave Group'.tr),
        content: Text('Are you sure you want to leave this group?'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Leave'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    await _firestoreService.leaveGroup(groupId: groupId, userId: _currentUid);
    if (!mounted) return;
    Navigator.popUntil(context, (route) => route.isFirst);
  }

  // ── Member popup (admin only) ─────────────────────────────────────────────
  Future<void> _showMemberPopup({
    required GroupModel group,
    required UserModel member,
  }) async {
    // Can't manage yourself
    if (member.uid == _currentUid) return;
    // Only admins can manage
    if (!group.isAdmin(_currentUid)) return;

    final isAlreadyAdmin = group.isAdmin(member.uid);

    await showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Member name header
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: AppColors.primary.withValues(
                        alpha: 0.15,
                      ),
                      backgroundImage: member.profilePic.isNotEmpty
                          ? CachedNetworkImageProvider(member.profilePic)
                          : null,
                      child: member.profilePic.isEmpty
                          ? Text(
                              member.name.isNotEmpty
                                  ? member.name[0].toUpperCase()
                                  : '?',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppColors.primary,
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        member.name,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(),

              // Make/Remove admin
              ListTile(
                leading: Icon(
                  isAlreadyAdmin
                      ? Icons.remove_moderator_outlined
                      : Icons.admin_panel_settings_outlined,
                  color: isAlreadyAdmin
                      ? AppColors.textSecondary
                      : AppColors.primary,
                ),
                title: Text(
                  isAlreadyAdmin ? 'Remove Admin'.tr : 'Make Admin'.tr,
                  style: TextStyle(
                    color: isAlreadyAdmin
                        ? AppColors.textSecondary
                        : AppColors.primary,
                  ),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  if (isAlreadyAdmin) {
                    await _firestoreService.removeGroupAdmin(
                      groupId: group.id,
                      memberUid: member.uid,
                    );
                    _showSnack('${member.name} is no longer an admin.');
                  } else {
                    await _firestoreService.makeGroupAdmin(
                      groupId: group.id,
                      memberUid: member.uid,
                    );
                    _showSnack('${member.name} is now an admin.');
                  }
                },
              ),

              // Remove from group
              ListTile(
                leading: const Icon(
                  Icons.remove_circle_outline,
                  color: AppColors.error,
                ),
                title: Text(
                  'Remove from Group'.tr,
                  style: TextStyle(color: AppColors.error),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: Text('Remove Member'.tr),
                      content: Text('Remove ${member.name} from the group?'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: Text('Cancel'.tr),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: Text(
                            'Remove'.tr,
                            style: TextStyle(color: AppColors.error),
                          ),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    await _firestoreService.removeGroupMember(
                      groupId: group.id,
                      memberUid: member.uid,
                    );
                    _showSnack('${member.name} removed from group.');
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ModalRoute.of(context)?.settings.arguments as String?;

    if (groupId == null) {
      return Scaffold(
        appBar: AppBar(title: Text('Group Info'.tr)),
        body: Center(child: Text('Group not found.'.tr)),
      );
    }

    return StreamBuilder<GroupModel?>(
      stream: _firestoreService.streamGroup(groupId),
      builder: (context, groupSnap) {
        final group = groupSnap.data;

        // Deleted (here or elsewhere): back to the chats, not a spinner.
        if (group == null &&
            _hadGroup &&
            groupSnap.hasData == false &&
            groupSnap.connectionState == ConnectionState.active) {
          _groupGone();
        }
        if (group != null) _hadGroup = true;

        if (group == null) {
          return Scaffold(
            appBar: AppBar(title: Text('Group Info'.tr)),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        final isAdmin = group.isAdmin(_currentUid);
        // Sort: admins first, then rest
        final sortedMembers = [...group.members];

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
            title: Text('Group Info'.tr),
            actions: [
              // Everyone may edit, unless admins turned that off.
              if (group.canEditInfo(_currentUid))
                IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: 'Edit Group'.tr,
                  onPressed: () => Navigator.pushNamed(
                    context,
                    AppRoutes.groupEdit,
                    arguments: group.id,
                  ),
                ),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              // ── Group Header ─────────────────────────────────────────────
              SliverToBoxAdapter(
                child: Container(
                  color: AppColors.surface,
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      // Group image
                      CircleAvatar(
                        radius: 52,
                        backgroundColor: AppColors.primary.withValues(
                          alpha: 0.15,
                        ),
                        backgroundImage: group.image.isNotEmpty
                            ? CachedNetworkImageProvider(group.image)
                            : null,
                        child: group.image.isEmpty
                            ? Text(
                                group.name.isNotEmpty
                                    ? group.name[0].toUpperCase()
                                    : '?',
                                style: const TextStyle(
                                  fontSize: 40,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.primary,
                                ),
                              )
                            : null,
                      ),

                      const SizedBox(height: 12),

                      // Group name
                      Text(
                        group.name,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary,
                        ),
                        textAlign: TextAlign.center,
                      ),

                      if (group.description.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          group.description,
                          style: TextStyle(
                            fontSize: 14,
                            color: AppColors.textSecondary,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],

                      const SizedBox(height: 12),

                      // Created date
                      Text(
                        'Created ${DateFormat('MMM d, yyyy').format(group.createdAt)}',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textSecondary,
                        ),
                      ),

                      const SizedBox(height: 24),

                      // ── Admin action buttons ────────────────────────────
                      if (isAdmin) ...[
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => Navigator.pushNamed(
                                  context,
                                  AppRoutes.groupMembersAdd,
                                  arguments: group.id,
                                ),
                                icon: const Icon(
                                  Icons.person_add_outlined,
                                  size: 18,
                                ),
                                label: Text('Add Members'.tr),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppColors.primary,
                                  side: const BorderSide(
                                    color: AppColors.primary,
                                  ),
                                  minimumSize: const Size(0, 44),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _handleDeleteGroup(group.id),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                ),
                                label: Text('Delete Group'.tr),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppColors.error,
                                  side: const BorderSide(
                                    color: AppColors.error,
                                  ),
                                  minimumSize: const Size(0, 44),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ] else ...[
                        // Non-admin can only leave
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () => _handleLeaveGroup(group.id),
                            icon: const Icon(Icons.exit_to_app, size: 18),
                            label: Text('Leave Group'.tr),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.error,
                              side: const BorderSide(color: AppColors.error),
                              minimumSize: const Size(0, 44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // ── Admin settings, invite link, join requests ───────────────
              if (isAdmin)
                SliverToBoxAdapter(child: GroupAdminSection(group: group)),

              // ── Members Header ───────────────────────────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Row(
                    children: [
                      Text(
                        '${group.members.length} Members',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // ── Members List ─────────────────────────────────────────────
              SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  // Admins first
                  final admins = sortedMembers
                      .where((uid) => group.isAdmin(uid))
                      .toList();
                  final nonAdmins = sortedMembers
                      .where((uid) => !group.isAdmin(uid))
                      .toList();
                  final ordered = [...admins, ...nonAdmins];
                  final uid = ordered[index];

                  return FutureBuilder<UserModel?>(
                    future: _firestoreService.getUser(uid),
                    builder: (context, userSnap) {
                      final user = userSnap.data;
                      final memberIsAdmin = group.isAdmin(uid);

                      return ListCard(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          onTap: isAdmin && uid != _currentUid
                              ? () => _showMemberPopup(
                                  group: group,
                                  member:
                                      user ??
                                      UserModel(
                                        uid: uid,
                                        name: uid,
                                        createdAt: DateTime.now(),
                                      ),
                                )
                              : null,
                          leading: CircleAvatar(
                            radius: 24,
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
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primary,
                                    ),
                                  )
                                : null,
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  uid == _currentUid
                                      ? '${user?.name ?? 'You'} (You)'
                                      : user?.name ?? 'Loading...'.tr,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w500,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              if (memberIsAdmin)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.primary.withValues(
                                      alpha: 0.1,
                                    ),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Admin'.tr,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            user?.handle ?? '',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          trailing: isAdmin && uid != _currentUid
                              ? Icon(
                                  Icons.more_vert,
                                  color: AppColors.textSecondary,
                                )
                              : null,
                        ),
                      );
                    },
                  );
                }, childCount: group.members.length),
              ),

              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
        );
      },
    );
  }
}
