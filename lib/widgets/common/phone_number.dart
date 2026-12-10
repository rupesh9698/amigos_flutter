import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../services/contacts_service.dart';
import '../../services/invite.dart';
import 'animations.dart';
import 'list_card.dart';

/// A phone number was tapped in a message: the profile of whoever has it,
/// or, if they are not on Amigos, what else can be done with it.
Future<void> openPhoneNumber(BuildContext context, String raw) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final user = await showDialog<UserModel>(
    context: context,
    builder: (_) => _NumberDialog(raw: raw),
  );
  if (user == null || !context.mounted) return;
  _openProfile(context, user.uid);
}

void _openProfile(BuildContext context, String uid) {
  if (uid == FirebaseAuth.instance.currentUser?.uid) {
    showAppSnack(context, 'This is your own number'.tr);
    return;
  }
  Navigator.pushNamed(context, AppRoutes.otherUserProfile, arguments: uid);
}

class _NumberDialog extends StatefulWidget {
  final String raw;
  const _NumberDialog({required this.raw});

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final String? _e164 = ContactsService.international(widget.raw);
  late final String _number =
      _e164 ?? widget.raw.replaceAll(RegExp(r'[^\d+]'), '');

  bool _looking = true;

  /// Asked, and nobody on Amigos has it. (False when it could not be
  /// looked up, offline for example.)
  bool _notHere = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  Future<void> _look() async {
    final e164 = _e164;
    if (e164 != null) {
      try {
        final user = await ContactsService.instance.userWithNumber(e164);
        if (!mounted) return;
        if (user != null) {
          Navigator.pop(context, user);
          return;
        }
        _notHere = true;
      } catch (_) {}
    }
    if (mounted) setState(() => _looking = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_looking) {
      return const Center(child: CircularProgressIndicator());
    }
    final e164 = _e164;
    final contact = e164 == null ? null : ContactsService.contactName(e164);
    final shown = Invite.pretty(_number);

    // The dialog is gone by then: the page under it reports any problem.
    final page = Navigator.of(context);
    Widget option(
      IconData icon,
      String label,
      Future<void> Function(BuildContext, String) action,
    ) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      leading: Icon(icon, color: AppColors.primary),
      title: Text(label),
      onTap: () {
        final under = page.context;
        page.pop();
        unawaited(action(under, _number));
      },
    );

    return Dialog(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 10),
              child: Text(
                !_notHere
                    ? contact ?? shown
                    : contact == null
                    ? "This phone number isn't on Amigos".tr
                    : "{name} isn't on Amigos".tr.replaceAll('{name}', contact),
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            option(Icons.call_outlined, '${'Dial'.tr} $shown', Invite.dial),
            if (contact == null)
              option(
                Icons.person_add_alt_1_outlined,
                'Add to contacts'.tr,
                Invite.addToContacts,
              ),
            if (_notHere)
              option(Icons.sms_outlined, 'Invite to Amigos'.tr, Invite.sms),
          ],
        ),
      ),
    );
  }
}

/// A search for a whole phone number: whoever has it, or an invitation for
/// them. Give it a key of the [number] (international form).
class NumberSearchResult extends StatefulWidget {
  final String number;
  const NumberSearchResult({super.key, required this.number});

  @override
  State<NumberSearchResult> createState() => _NumberSearchResultState();
}

class _NumberSearchResultState extends State<NumberSearchResult> {
  Timer? _wait;
  bool _looking = true;
  bool _failed = false;
  UserModel? _user;

  @override
  void initState() {
    super.initState();
    // Still typing, perhaps.
    _wait = Timer(const Duration(milliseconds: 350), _look);
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    if (_failed) {
      setState(() {
        _failed = false;
        _looking = true;
      });
    }
    UserModel? user;
    var failed = false;
    try {
      user = await ContactsService.instance.userWithNumber(widget.number);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _user = user;
      _failed = failed;
      _looking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          child: Text(
            'People'.tr,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: AppColors.primary,
              letterSpacing: 0.3,
            ),
          ),
        ),
        ListCard(child: _tile(context)),
      ],
    );
  }

  Widget _tile(BuildContext context) {
    final number = widget.number;
    final shown = Invite.pretty(number);
    final user = _user;
    const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 4);
    const bold = TextStyle(fontWeight: FontWeight.w600);

    if (user != null) {
      return ListTile(
        contentPadding: padding,
        leading: AppAvatar(
          imageUrl: user.profilePic,
          name: user.name,
          radius: 24,
        ),
        title: Text(
          user.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: bold,
        ),
        subtitle: Text(user.handle.isEmpty ? shown : user.handle),
        trailing: Icon(
          Icons.chevron_right_rounded,
          color: AppColors.textSecondary,
        ),
        onTap: () => _openProfile(context, user.uid),
      );
    }

    final name = ContactsService.contactName(number);
    return ListTile(
      contentPadding: padding,
      leading: AppAvatar(
        imageUrl: null,
        name: name ?? '',
        radius: 24,
        fallbackIcon: name == null ? Icons.person_rounded : null,
      ),
      title: Text(
        name ?? shown,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: bold,
      ),
      subtitle: _looking
          ? Text('Looking on Amigos…'.tr)
          : _failed
          ? Text('Check your connection and try again.'.tr)
          : Text(name == null ? 'Not on Amigos yet'.tr : shown),
      trailing: _looking
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : _failed
          ? IconButton(
              tooltip: 'Try again'.tr,
              icon: const Icon(Icons.refresh_rounded),
              color: AppColors.primary,
              onPressed: _look,
            )
          : TextButton(
              onPressed: () => Invite.sms(context, number),
              child: Text('Invite'.tr),
            ),
      onTap: _looking || _failed
          ? null
          : () => openPhoneNumber(context, number),
    );
  }
}
