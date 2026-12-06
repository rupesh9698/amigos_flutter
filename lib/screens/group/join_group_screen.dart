import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../widgets/common/animations.dart';

/// Opened from a group invite link or QR code: shows the group and lets the
/// user join (or ask to join, when the admins approve members).
class JoinGroupScreen extends StatefulWidget {
  final String code;
  const JoinGroupScreen({super.key, required this.code});

  @override
  State<JoinGroupScreen> createState() => _JoinGroupScreenState();
}

class _JoinGroupScreenState extends State<JoinGroupScreen> {
  Map<String, dynamic>? _info;
  String? _error;
  bool _busy = false;

  HttpsCallable get _call =>
      FirebaseFunctions.instance.httpsCallable('groupInvite');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await _call.call({'code': widget.code, 'action': 'info'});
      if (mounted) setState(() => _info = Map<String, dynamic>.from(res.data));
    } on FirebaseFunctionsException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.code == 'not-found'
              ? 'This invite link was reset or no longer works.'.tr
              : 'Could not open this invite.'.tr,
        );
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open this invite.'.tr);
    }
  }

  Future<void> _join() async {
    setState(() => _busy = true);
    try {
      final res = await _call.call({'code': widget.code, 'action': 'join'});
      final data = Map<String, dynamic>.from(res.data);
      if (!mounted) return;
      if (data['requested'] == true) {
        setState(() => _info = data);
        showAppSnack(context, 'Request sent to the group admins'.tr);
        return;
      }
      Navigator.pushReplacementNamed(
        context,
        AppRoutes.groupChat,
        arguments: data['groupId'],
      );
    } catch (_) {
      if (mounted) showAppSnack(context, 'Could not join'.tr, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return Scaffold(
      appBar: AppBar(title: Text('Group invite'.tr)),
      body: Center(
        child: _error != null
            ? EmptyState(
                icon: Icons.link_off_rounded,
                title: _error!,
                message: 'Ask a group member for a new link.'.tr,
              )
            : info == null
            ? const CircularProgressIndicator()
            : Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppAvatar(
                      imageUrl: (info['photo'] as String?)?.isNotEmpty == true
                          ? info['photo'] as String
                          : info['image'] as String?,
                      name: (info['name'] ?? '') as String,
                      radius: 46,
                      fallbackIcon: Icons.groups_rounded,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      (info['name'] ?? '') as String,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${info['memberCount']} ${'members'.tr}',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    if (((info['description'] ?? '') as String).isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        info['description'] as String,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 28),
                    if (info['isMember'] == true)
                      FilledButton(
                        onPressed: () => Navigator.pushReplacementNamed(
                          context,
                          AppRoutes.groupChat,
                          arguments: info['groupId'],
                        ),
                        child: Text('Open group'.tr),
                      )
                    else if (info['requested'] == true)
                      Text(
                        'Waiting for an admin to approve you'.tr,
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    else
                      FilledButton(
                        onPressed: _busy ? null : _join,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(200, 50),
                        ),
                        child: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Text(
                                info['approveMembers'] == true
                                    ? 'Ask to join'.tr
                                    : 'Join group'.tr,
                              ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
