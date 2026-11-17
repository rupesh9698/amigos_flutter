import 'list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/user_model.dart';
import '../chat/image_preview_dialog.dart';

enum FriendStatus { none, requestSent, requestReceived, friend }

class UserListTile extends StatelessWidget {
  final UserModel user;
  final FriendStatus friendStatus;
  final VoidCallback? onTap;
  final VoidCallback? onActionPressed;
  final bool showOnlineStatus;
  final Widget? trailing;

  const UserListTile({
    super.key,
    required this.user,
    this.friendStatus = FriendStatus.none,
    this.onTap,
    this.onActionPressed,
    this.showOnlineStatus = true,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return ListCard(
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: Stack(
          children: [
            // Avatar
            GestureDetector(
              onTap: user.profilePic.isNotEmpty
                  ? () => Navigator.of(context).push(
                      PageRouteBuilder(
                        opaque: true,
                        barrierColor: Colors.black,
                        pageBuilder: (_, _, _) => ImagePreviewDialog(
                          imageUrl: user.profilePic,
                          isGif: false,
                          protected: true,
                        ),
                        transitionsBuilder: (_, animation, _, child) =>
                            FadeTransition(opacity: animation, child: child),
                      ),
                    )
                  : null,
              child: CircleAvatar(
                radius: 26,
                backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                backgroundImage: user.profilePic.isNotEmpty
                    ? CachedNetworkImageProvider(user.profilePic)
                    : null,
                child: user.profilePic.isEmpty
                    ? Text(
                        user.name.isNotEmpty ? user.name[0].toUpperCase() : '?',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: AppColors.primary,
                        ),
                      )
                    : null,
              ),
            ),

            // Online indicator dot
            if (showOnlineStatus)
              Positioned(
                bottom: 0,
                right: 0,
                child: Container(
                  width: 13,
                  height: 13,
                  decoration: BoxDecoration(
                    color: user.online ? AppColors.online : AppColors.offline,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                ),
              ),
          ],
        ),

        title: Text(
          user.name,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 15,
            color: AppColors.textPrimary,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),

        subtitle: Text(
          user.handle,
          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),

        trailing: trailing ?? _buildActionButton(),
      ),
    );
  }

  Widget? _buildActionButton() {
    if (onActionPressed == null) return null;

    switch (friendStatus) {
      case FriendStatus.friend:
        return _ActionChip(
          label: 'Friends'.tr,
          icon: Icons.check,
          color: AppColors.online,
          onPressed: onActionPressed,
        );

      case FriendStatus.requestSent:
        return _ActionChip(
          label: 'Requested'.tr,
          icon: Icons.schedule,
          color: AppColors.textSecondary,
          onPressed: onActionPressed,
        );

      case FriendStatus.requestReceived:
        return _ActionChip(
          label: 'Accept'.tr,
          icon: Icons.person_add,
          color: AppColors.primary,
          onPressed: onActionPressed,
        );

      case FriendStatus.none:
        return _ActionChip(
          label: 'Add'.tr,
          icon: Icons.person_add_outlined,
          color: AppColors.primary,
          onPressed: onActionPressed,
        );
    }
  }
}

class _ActionChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;

  const _ActionChip({
    required this.label,
    required this.icon,
    required this.color,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
