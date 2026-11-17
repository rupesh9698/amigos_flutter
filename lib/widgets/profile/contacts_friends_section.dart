import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../services/contacts_service.dart';
import '../common/animations.dart';

/// People tab: asks for contacts access and shows which of the user's
/// contacts are on Amigos.
class ContactsFriendsSection extends StatefulWidget {
  const ContactsFriendsSection({super.key});

  @override
  State<ContactsFriendsSection> createState() => _ContactsFriendsSectionState();
}

class _ContactsFriendsSectionState extends State<ContactsFriendsSection>
    with WidgetsBindingObserver {
  final ContactsService _contacts = ContactsService.instance;

  ContactsAccess? _access;
  List<UserModel>? _people;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from system settings: the permission may have changed.
    if (state == AppLifecycleState.resumed &&
        _access != ContactsAccess.granted) {
      _init(askIfNew: false);
    }
  }

  Future<void> _init({bool askIfNew = true}) async {
    var access = await _contacts.access();
    // First time on this screen: ask straight away, once.
    if (access == ContactsAccess.notAsked && askIfNew) {
      access = await _contacts.request();
    }
    if (!mounted) return;
    setState(() => _access = access);
    if (access == ContactsAccess.granted) _load();
  }

  Future<void> _allow() async {
    if (_access == ContactsAccess.blocked) {
      await openAppSettings();
      return;
    }
    final access = await _contacts.request();
    if (!mounted) return;
    setState(() => _access = access);
    if (access == ContactsAccess.granted) _load();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final people = await _contacts.friendsOnAmigos(refresh: refresh);
      if (mounted) setState(() => _people = people);
    } catch (_) {
      if (mounted) setState(() => _people ??= const []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (access == null) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: access == ContactsAccess.granted ? _granted() : _ask(access),
    );
  }

  Widget _ask(ContactsAccess access) {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.surfaceTint,
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.contacts_rounded, color: AppColors.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Find friends from your contacts'.tr,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 2),
              Text(
                'Your contacts stay on your phone. Numbers are never '
                'uploaded or shown to anyone.',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        TextButton(
          onPressed: _allow,
          child: Text(
            access == ContactsAccess.blocked ? 'Settings'.tr : 'Allow'.tr,
          ),
        ),
      ],
    );
  }

  Widget _granted() {
    final people = _people;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'From your contacts'.tr,
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: 'Check again'.tr,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh_rounded, size: 20),
                color: AppColors.textSecondary,
                onPressed: () => _load(refresh: true),
              ),
          ],
        ),
        if (people == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Skeleton(
                  width: 52,
                  height: 52,
                  borderRadius: BorderRadius.all(Radius.circular(26)),
                ),
                SizedBox(width: 14),
                Skeleton(
                  width: 52,
                  height: 52,
                  borderRadius: BorderRadius.all(Radius.circular(26)),
                ),
              ],
            ),
          )
        else if (people.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: 2, right: 8, bottom: 2),
            child: Text(
              'None of your contacts are on Amigos yet.'.tr,
              style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary),
            ),
          )
        else
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: people.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final user = people[index];
                return FadeSlideIn(
                  key: ValueKey(user.uid),
                  index: index,
                  from: const Offset(0.2, 0),
                  child: PressableScale(
                    onTap: () => Navigator.pushNamed(
                      context,
                      AppRoutes.otherUserProfile,
                      arguments: user.uid,
                    ),
                    child: SizedBox(
                      width: 68,
                      child: Column(
                        children: [
                          AppAvatar(
                            imageUrl: user.profilePic,
                            name: user.name,
                            radius: 28,
                            online: user.online,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            user.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
