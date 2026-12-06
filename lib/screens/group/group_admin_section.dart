import '../../services/live_query.dart';
import 'dart:math';

import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/group_model.dart';
import '../../services/deep_links.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';
import '../../widgets/common/qr_sheet.dart';

/// Group info, admins only: who may send / edit, approving new members, the
/// invite link (with QR) and pending join requests.
class GroupAdminSection extends StatelessWidget {
  final GroupModel group;
  const GroupAdminSection({super.key, required this.group});

  DocumentReference<Map<String, dynamic>> get _doc =>
      FirebaseFirestore.instance.collection('groups').doc(group.id);

  static String _newCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    final r = Random.secure();
    return List.generate(12, (_) => chars[r.nextInt(chars.length)]).join();
  }

  Future<void> _set(BuildContext context, String field, bool value) async {
    try {
      await _doc.update({field: value});
    } catch (_) {
      if (context.mounted) {
        showAppSnack(context, 'Something went wrong.'.tr, error: true);
      }
    }
  }

  Future<void> _showLink(BuildContext context) async {
    var code = group.inviteCode;
    if (code.isEmpty) {
      code = _newCode();
      await _doc.update({'inviteCode': code});
    }
    if (!context.mounted) return;
    await showQrSheet(
      context,
      title: 'Group invite link'.tr,
      subtitle: 'Anyone with this link or QR code can join this group.'.tr,
      link: DeepLinks.group(code),
      extra: [
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: () async {
            await _doc.update({'inviteCode': _newCode()});
            if (context.mounted) {
              Navigator.pop(context);
              showAppSnack(context, 'Old link reset'.tr);
            }
          },
          icon: const Icon(Icons.refresh_rounded),
          label: Text('Reset link'.tr),
        ),
        TextButton.icon(
          onPressed: () async {
            await _doc.update({'inviteCode': ''});
            if (context.mounted) {
              Navigator.pop(context);
              showAppSnack(context, 'Invite link turned off'.tr);
            }
          },
          icon: const Icon(Icons.link_off_rounded, color: AppColors.error),
          label: Text(
            'Turn off link'.tr,
            style: const TextStyle(color: AppColors.error),
          ),
        ),
      ],
    );
  }

  Future<void> _approve(String uid, bool accept) async {
    final batch = FirebaseFirestore.instance.batch();
    if (accept) {
      batch.update(_doc, {
        'members': FieldValue.arrayUnion([uid]),
        'pastMembers': FieldValue.arrayRemove([uid]),
        'events': FieldValue.arrayUnion([
          GroupEvent(
            type: 'added',
            uid: uid,
            by: FirebaseAuth.instance.currentUser?.uid ?? '',
            at: DateTime.now().millisecondsSinceEpoch,
          ).toMap(),
        ]),
        'unreadCount.$uid': 0,
      });
    }
    batch.delete(_doc.collection('requests').doc(uid));
    await batch.commit();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              child: Text(
                'Group settings'.tr,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.campaign_outlined),
              title: Text('Only admins can send messages'.tr),
              value: group.onlyAdminsSend,
              onChanged: (v) => _set(context, 'onlyAdminsSend', v),
            ),
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.edit_note_rounded),
              title: Text('Only admins can edit group info'.tr),
              subtitle: Text('Name, photo, description and pins'.tr),
              value: group.onlyAdminsEdit,
              onChanged: (v) => _set(context, 'onlyAdminsEdit', v),
            ),
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.how_to_reg_outlined),
              title: Text('Approve new members'.tr),
              subtitle: Text('People joining by link need an admin'.tr),
              value: group.approveMembers,
              onChanged: (v) => _set(context, 'approveMembers', v),
            ),
            ListTile(
              leading: const Icon(Icons.qr_code_2_rounded),
              title: Text('Invite link and QR code'.tr),
              subtitle: Text(
                group.inviteCode.isEmpty
                    ? 'Off'.tr
                    : DeepLinks.group(group.inviteCode),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _showLink(context),
            ),
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _doc.collection('requests').live(),
              builder: (context, snap) {
                final requests = snap.data?.docs ?? const [];
                if (requests.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                      child: Text(
                        '${'Asked to join'.tr} (${requests.length})',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    for (final r in requests)
                      UserBuilder(
                        uid: r.id,
                        builder: (context, user) => ListTile(
                          leading: AppAvatar(
                            imageUrl: user?.profilePic,
                            name: user?.name ?? '',
                            radius: 20,
                          ),
                          title: Text(user?.name ?? ''),
                          subtitle: Text(user?.handle ?? ''),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Decline'.tr,
                                icon: const Icon(
                                  Icons.close_rounded,
                                  color: AppColors.error,
                                ),
                                onPressed: () => _approve(r.id, false),
                              ),
                              IconButton(
                                tooltip: 'Accept'.tr,
                                icon: const Icon(
                                  Icons.check_rounded,
                                  color: AppColors.success,
                                ),
                                onPressed: () => _approve(r.id, true),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
