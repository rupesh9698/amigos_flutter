import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import 'package:firebase_auth/firebase_auth.dart';

class PostLikedByScreen extends StatelessWidget {
  const PostLikedByScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final postId = ModalRoute.of(context)?.settings.arguments as String?;
    final firestoreService = FirestoreService();

    return Scaffold(
      appBar: AppBar(title: const Text('Liked By')),
      backgroundColor: AppColors.background,
      body: FutureBuilder(
        future: firestoreService.getPostById(postId ?? ''),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final post = snap.data;
          if (post == null || post.likes.isEmpty) {
            return const Center(
              child: Text(
                'No likes yet.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: post.likes.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
            itemBuilder: (context, index) {
              final uid = post.likes[index];

              return FutureBuilder<UserModel?>(
                future: firestoreService.getUser(uid),
                builder: (context, userSnap) {
                  final user = userSnap.data;

                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    onTap: () {
                      final currentUid = FirebaseAuth.instance.currentUser?.uid;
                      if (uid == currentUid) {
                        // Tapping own entry — do nothing or show a toast
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text("That's you!"),
                            behavior: SnackBarBehavior.floating,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            margin: const EdgeInsets.all(12),
                            duration: const Duration(seconds: 1),
                          ),
                        );
                        return;
                      }
                      Navigator.pushNamed(
                        context,
                        AppRoutes.otherUserProfile,
                        arguments: uid,
                      );
                    },
                    leading: CircleAvatar(
                      radius: 24,
                      backgroundColor: AppColors.primary.withValues(
                        alpha: 0.15,
                      ),
                      backgroundImage: (user?.profilePic.isNotEmpty ?? false)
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
                    title: Text(
                      user?.name ?? 'Loading...',
                      style: const TextStyle(
                        fontWeight: FontWeight.w500,
                        fontSize: 15,
                      ),
                    ),
                    subtitle: Text(
                      user?.email ?? '',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    trailing: const Icon(
                      Icons.favorite,
                      color: Colors.red,
                      size: 20,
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
