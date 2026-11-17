import 'dart:async';
import '../../widgets/common/blocking_loader.dart';
import '../../widgets/common/list_card.dart';
import '../../services/telemetry.dart';
import 'storage_screen.dart';
import '../../services/accounts_service.dart';
import '../../services/account_deletion.dart';
import '../auth/two_step_screen.dart';
import '../post/friend_picker_screen.dart';
import 'package:amigos/l10n/l10n.dart';
import '../main/fragments/chat_fragment.dart' show openLockedChats;
import '../../services/app_lock.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../providers/auth_provider.dart' as ap;
import '../../services/app_settings.dart';
import '../../services/user_cache.dart';
import '../../widgets/common/animations.dart';
import '../profile/edit_profile_screen.dart';

// ── Shared building blocks ───────────────────────────────────────────────────

class SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
            child: Text(
              title.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Material(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const Divider(indent: 56, height: 1),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? color;

  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final tint = color ?? AppColors.primary;
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: tint, size: 20),
      ),
      title: Text(title, style: TextStyle(color: color)),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing:
          trailing ??
          (onTap == null
              ? null
              : Icon(Icons.chevron_right_rounded, color: AppColors.offline)),
    );
  }
}

String _themeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.dark => 'Dark'.tr,
  ThemeMode.light => 'Light'.tr,
  ThemeMode.system => 'Same as phone'.tr,
};

Future<T?> _pickOne<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required T current,
}) {
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
          ),
          for (final (value, label) in options)
            ListTile(
              leading: Icon(
                value == current
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: value == current ? AppColors.primary : null,
              ),
              title: Text(label),
              onTap: () => Navigator.pop(ctx, value),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

// ── Settings ─────────────────────────────────────────────────────────────────

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  static String _autoLabel(AutoDownload v) => switch (v) {
    AutoDownload.always => 'Wi-Fi and mobile data'.tr,
    AutoDownload.wifiOnly => 'Wi-Fi only'.tr,
    AutoDownload.never => 'Never'.tr,
  };

  static List<(AutoDownload, String)> get _autoOptions => [
    (AutoDownload.always, 'Wi-Fi and mobile data'.tr),
    (AutoDownload.wifiOnly, 'Wi-Fi only'.tr),
    (AutoDownload.never, 'Never'.tr),
  ];

  static String _fontLabel(double v) => switch (v) {
    < 1.0 => 'Small'.tr,
    1.0 => 'Medium'.tr,
    < 1.2 => 'Large'.tr,
    _ => 'Extra large'.tr,
  };

  /// Turning the lock on or off needs the owner's fingerprint — otherwise
  /// anyone holding the unlocked phone could switch it off.
  Future<void> _toggleAppLock(
    BuildContext context,
    AppSettings settings,
    bool enable,
  ) async {
    if (!await AppLock.isAvailable()) {
      if (context.mounted) {
        showAppSnack(
          context,
          'Set up a screen lock (PIN, fingerprint or face) on this phone first'
              .tr,
        );
      }
      return;
    }
    final ok = await AppLock.authenticate(
      enable ? 'Turn on app lock'.tr : 'Turn off app lock'.tr,
    );
    if (ok) await settings.setAppLock(enable);
  }

  Future<void> _logout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Log out?'.tr),
        content: Text(
          'Your chats stay on this phone, but this account is removed from '
                  'the accounts list here: signing in again needs the SMS '
                  'code. To use another account and come back, choose Switch '
                  'account instead.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Log out'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) await AccountsService.instance.forget(uid);
    if (!context.mounted) return;
    await context.read<ap.AuthProvider>().logout();
    if (context.mounted) {
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.login,
        (route) => false,
      );
    }
  }

  /// Other accounts kept on this phone, and "Add account". This account
  /// stays saved, so switching back needs no SMS code.
  Future<void> _switchAccount(BuildContext context) async {
    final me = FirebaseAuth.instance.currentUser?.uid;
    final accounts = AccountsService.instance;
    // Listed on this phone straight away, from what is already on screen
    // (no network): the login screen shows it under "Continue as" even on a
    // slow connection.
    final cached = me == null ? null : UserCache.instance.peek(me);
    await accounts.rememberLocal(
      name: cached?.name ?? '',
      username: cached?.username ?? '',
      photo: cached?.profilePic ?? '',
    );
    // The key (switching back without an SMS code) needs this sign-in, so
    // it is registered now, while the sheet is open.
    final keying = accounts.ensureKey();
    if (me != null) {
      unawaited(() async {
        try {
          final fresh = await UserCache.instance
              .get(me)
              .timeout(const Duration(seconds: 10));
          if (fresh == null || FirebaseAuth.instance.currentUser?.uid != me) {
            return;
          }
          await accounts.rememberLocal(
            name: fresh.name,
            username: fresh.username,
            photo: fresh.profilePic,
          );
        } catch (_) {}
      }());
    }
    final all = await accounts.load();
    if (!context.mounted) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Switch account'.tr,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final a in all)
              ListTile(
                leading: AppAvatar(
                  imageUrl: a.photo.isEmpty ? null : a.photo,
                  name: a.name,
                  radius: 22,
                ),
                title: Text(a.name.isEmpty ? a.phone : a.name),
                subtitle: Text(
                  a.uid == me
                      ? 'Signed in now'.tr
                      : (a.username.isEmpty ? a.phone : '@${a.username}'),
                ),
                trailing: a.uid == me
                    ? const Icon(
                        Icons.check_circle_rounded,
                        color: AppColors.primary,
                      )
                    : null,
                onTap: a.uid == me ? null : () => Navigator.pop(sheet, a.uid),
              ),
            ListTile(
              leading: CircleAvatar(
                radius: 22,
                backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                child: const Icon(Icons.add_rounded, color: AppColors.primary),
              ),
              title: Text('Add account'.tr),
              subtitle: Text('Sign in with another phone number'.tr),
              onTap: () => Navigator.pop(sheet, ''),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    final auth = context.read<ap.AuthProvider>();
    final navigator = Navigator.of(context);
    // Signing out can take a moment (the key, push token, last seen): a
    // loader shows that something is happening.
    showBlockingLoader(
      context,
      icon: choice.isEmpty
          ? Icons.person_add_alt_1_rounded
          : Icons.switch_account_rounded,
      title: choice.isEmpty ? 'Adding account…'.tr : 'Switching account…'.tr,
      subtitle: 'Your chats stay safe on this phone.'.tr,
    );
    await keying.timeout(const Duration(seconds: 15), onTimeout: () {});
    // This account stays in the list; only who is signed in changes.
    try {
      await auth.logout().timeout(const Duration(seconds: 20));
    } catch (_) {}
    navigator.pushNamedAndRemoveUntil(
      AppRoutes.login,
      (route) => false,
      arguments: choice.isEmpty ? null : {'switchTo': choice},
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    return Scaffold(
      appBar: AppBar(title: Text('Settings'.tr)),
      body: ListView(
        padding: EdgeInsets.only(
          top: 6,
          bottom: 28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          // ── Account ────────────────────────────────────────────────────
          SettingsSection(
            title: 'Account'.tr,
            children: [
              // Live from the profile: on a fresh start nothing is cached
              // yet, so the name and photo arrive a moment later.
              StreamBuilder<UserModel?>(
                stream: UserCache.instance.watch(uid),
                initialData: UserCache.instance.peek(uid),
                builder: (context, snap) {
                  final me = snap.data ?? UserCache.instance.peek(uid);
                  return ListTile(
                    // Same right edge as the other rows, so the arrows line up.
                    contentPadding: const EdgeInsets.fromLTRB(16, 8, 24, 8),
                    leading: AppAvatar(
                      imageUrl: me?.profilePic,
                      name: me?.name ?? '',
                      radius: 26,
                    ),
                    title: me == null
                        ? Container(
                            height: 16,
                            width: 120,
                            alignment: Alignment.centerLeft,
                            decoration: BoxDecoration(
                              color: AppColors.divider,
                              borderRadius: BorderRadius.circular(6),
                            ),
                          )
                        : Text(
                            me.name,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                    subtitle: Text(me?.handle ?? ''),
                    trailing: Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.offline,
                    ),
                    onTap: me == null
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => EditProfileScreen(user: me),
                            ),
                          ),
                  );
                },
              ),
              SettingsTile(
                icon: Icons.password_rounded,
                title: 'Two-step verification'.tr,
                subtitle: 'A PIN asked when you sign in on a new phone'.tr,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const TwoStepSettingsScreen(),
                  ),
                ),
              ),
              SettingsTile(
                icon: Icons.lock_outline_rounded,
                title: 'Privacy'.tr,
                subtitle: 'Last seen, read receipts, profile photo, blocked'.tr,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const PrivacySettingsScreen(),
                  ),
                ),
              ),
            ],
          ),

          // ── Chats ──────────────────────────────────────────────────────
          SettingsSection(
            title: 'Appearance'.tr,
            children: [
              SettingsTile(
                icon: Icons.translate_rounded,
                title: 'App language'.tr,
                subtitle: L10n.names[settings.language]!.tr,
                onTap: () async {
                  final picked = await _pickOne<String>(
                    context,
                    title: 'App language'.tr,
                    current: settings.language,
                    options: [
                      for (final e in L10n.names.entries) (e.key, e.value.tr),
                    ],
                  );
                  if (picked != null) await settings.setLanguage(picked);
                },
              ),
              SettingsTile(
                icon: Icons.dark_mode_outlined,
                title: 'Theme'.tr,
                subtitle: _themeLabel(settings.themeMode),
                onTap: () async {
                  final picked = await _pickOne<ThemeMode>(
                    context,
                    title: 'Theme'.tr,
                    current: settings.themeMode,
                    options: [
                      for (final m in const [
                        ThemeMode.system,
                        ThemeMode.light,
                        ThemeMode.dark,
                      ])
                        (m, _themeLabel(m)),
                    ],
                  );
                  if (picked != null) await settings.setThemeMode(picked);
                },
              ),
              SettingsTile(
                icon: Icons.wallpaper_rounded,
                title: 'Chat wallpaper'.tr,
                trailing: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: AppSettings.wallpaperColor(settings.wallpaper),
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.divider),
                  ),
                ),
                onTap: () => _pickWallpaper(context, settings),
              ),
              SettingsTile(
                icon: Icons.format_size_rounded,
                title: 'Font size'.tr,
                subtitle: _fontLabel(settings.fontScale),
                onTap: () async {
                  final picked = await _pickOne<double>(
                    context,
                    title: 'Font size'.tr,
                    current: settings.fontScale,
                    options: [
                      for (final v in AppSettings.fontScales)
                        (v, _fontLabel(v)),
                    ],
                  );
                  if (picked != null) await settings.setFontScale(picked);
                },
              ),
            ],
          ),

          // ── Chats ──────────────────────────────────────────────────────
          SettingsSection(
            title: 'Chats'.tr,
            children: [
              SettingsTile(
                icon: Icons.keyboard_return_rounded,
                title: 'Enter key sends'.tr,
                subtitle: settings.enterToSend
                    ? 'Enter sends the message'.tr
                    : 'Enter starts a new line'.tr,
                trailing: Switch.adaptive(
                  value: settings.enterToSend,
                  onChanged: settings.setEnterToSend,
                ),
                onTap: () => settings.setEnterToSend(!settings.enterToSend),
              ),
              SettingsTile(
                icon: Icons.cloud_upload_outlined,
                title: 'Chat backup'.tr,
                subtitle: 'Back up to your Google Drive'.tr,
                onTap: () => Navigator.pushNamed(context, AppRoutes.chatBackup),
              ),
            ],
          ),

          // ── Security ───────────────────────────────────────────────────
          SettingsSection(
            title: 'Security'.tr,
            children: [
              SettingsTile(
                icon: Icons.fingerprint_rounded,
                title: 'App lock'.tr,
                subtitle: settings.appLock
                    ? 'Fingerprint, face or PIN is needed to open Amigos'.tr
                    : 'Off'.tr,
                trailing: Switch.adaptive(
                  value: settings.appLock,
                  onChanged: (v) => _toggleAppLock(context, settings, v),
                ),
                onTap: () =>
                    _toggleAppLock(context, settings, !settings.appLock),
              ),
              SettingsTile(
                icon: Icons.lock_outline_rounded,
                title: 'Locked chats'.tr,
                subtitle: settings.locked.isEmpty
                    ? 'Lock a chat from its menu to hide it here'.tr
                    : '${settings.locked.length}',
                onTap: () => openLockedChats(context),
              ),
            ],
          ),

          // ── Storage and data ───────────────────────────────────────────
          SettingsSection(
            title: 'Storage and data'.tr,
            children: [
              SettingsTile(
                icon: Icons.pie_chart_outline_rounded,
                title: 'Manage storage'.tr,
                subtitle: 'See what each chat uses on this phone'.tr,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const StorageScreen()),
                ),
              ),
              SettingsTile(
                icon: Icons.photo_outlined,
                title: 'Download photos'.tr,
                subtitle: _autoLabel(settings.photos),
                onTap: () async {
                  final picked = await _pickOne<AutoDownload>(
                    context,
                    title: 'Download photos automatically'.tr,
                    current: settings.photos,
                    options: _autoOptions,
                  );
                  if (picked != null) {
                    await settings.setAutoDownload(photos: picked);
                  }
                },
              ),
              SettingsTile(
                icon: Icons.videocam_outlined,
                title: 'Download videos'.tr,
                subtitle: _autoLabel(settings.videos),
                onTap: () async {
                  final picked = await _pickOne<AutoDownload>(
                    context,
                    title: 'Download videos automatically'.tr,
                    current: settings.videos,
                    options: _autoOptions,
                  );
                  if (picked != null) {
                    await settings.setAutoDownload(videos: picked);
                  }
                },
              ),
            ],
          ),

          // ── About ──────────────────────────────────────────────────────
          SettingsSection(
            title: 'About'.tr,
            children: [
              FutureBuilder<PackageInfo>(
                future: PackageInfo.fromPlatform(),
                builder: (context, snap) => SettingsTile(
                  icon: Icons.info_outline_rounded,
                  title: 'Amigos',
                  subtitle: snap.hasData
                      ? 'Version ${snap.data!.version} (${snap.data!.buildNumber})'
                      : '',
                ),
              ),
              SettingsTile(
                icon: Icons.switch_account_rounded,
                title: 'Switch account'.tr,
                subtitle: 'Use another account on this phone'.tr,
                onTap: () => _switchAccount(context),
              ),
              SettingsTile(
                icon: Icons.delete_forever_rounded,
                title: 'Delete account'.tr,
                subtitle: 'Permanently remove your account and data'.tr,
                color: AppColors.error,
                onTap: () => AccountDeletion.start(context),
              ),
              SettingsTile(
                icon: Icons.logout_rounded,
                title: 'Log out'.tr,
                color: AppColors.error,
                trailing: const SizedBox.shrink(),
                onTap: () => _logout(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _pickWallpaper(BuildContext context, AppSettings settings) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Chat wallpaper'.tr,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 14,
                runSpacing: 14,
                children: [
                  for (var i = 0; i < AppSettings.wallpapers.length; i++)
                    PressableScale(
                      onTap: () {
                        settings.setWallpaper(i);
                        Navigator.pop(ctx);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: 62,
                        height: 92,
                        decoration: BoxDecoration(
                          color: AppSettings.wallpaperColor(i),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: settings.wallpaper == i
                                ? AppColors.primary
                                : AppColors.divider,
                            width: settings.wallpaper == i ? 2.5 : 1,
                          ),
                        ),
                        child: settings.wallpaper == i
                            ? const Icon(
                                Icons.check_circle_rounded,
                                color: AppColors.primary,
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Privacy ──────────────────────────────────────────────────────────────────

class PrivacySettingsScreen extends StatelessWidget {
  const PrivacySettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();

    return Scaffold(
      appBar: AppBar(title: Text('Privacy'.tr)),
      body: ListView(
        padding: EdgeInsets.only(
          top: 6,
          bottom: 28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          SettingsSection(
            title: 'Who can see my info'.tr,
            children: [
              SettingsTile(
                icon: Icons.schedule_rounded,
                title: 'Last seen and online'.tr,
                subtitle: settings.showLastSeen
                    ? 'Shown to others'.tr
                    : 'Hidden from everyone'.tr,
                trailing: Switch.adaptive(
                  value: settings.showLastSeen,
                  onChanged: settings.setShowLastSeen,
                ),
                onTap: () => settings.setShowLastSeen(!settings.showLastSeen),
              ),
              SettingsTile(
                icon: Icons.account_circle_outlined,
                title: 'Profile photo'.tr,
                subtitle: settings.photoAudience == Audience.everyone
                    ? 'Everyone'.tr
                    : 'Only friends'.tr,
                onTap: () async {
                  final picked = await _pickOne<Audience>(
                    context,
                    title: 'Who can see my profile photo'.tr,
                    current: settings.photoAudience,
                    options: [
                      (Audience.everyone, 'Everyone'.tr),
                      (Audience.friends, 'Only friends'.tr),
                    ],
                  );
                  if (picked != null) await settings.setPhotoAudience(picked);
                },
              ),
            ],
          ),
          SettingsSection(
            title: 'Messaging'.tr,
            children: [
              SettingsTile(
                icon: Icons.done_all_rounded,
                title: 'Read receipts'.tr,
                subtitle: settings.readReceipts
                    ? 'Others see when you have read their messages'.tr
                    : "Others can't tell when you have read their messages",
                trailing: Switch.adaptive(
                  value: settings.readReceipts,
                  onChanged: settings.setReadReceipts,
                ),
                onTap: () => settings.setReadReceipts(!settings.readReceipts),
              ),
              SettingsTile(
                icon: Icons.block_rounded,
                title: 'Blocked people'.tr,
                subtitle: settings.blocked.isEmpty
                    ? 'None'.tr
                    : '${settings.blocked.length}',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const BlockedUsersScreen()),
                ),
              ),
            ],
          ),
          SettingsSection(
            title: 'Stories'.tr,
            children: [
              SettingsTile(
                icon: Icons.stars_rounded,
                title: 'Close friends'.tr,
                subtitle: settings.closeFriends.isEmpty
                    ? 'Pick who sees your close friends stories'.tr
                    : '${settings.closeFriends.length}',
                onTap: () => FriendPickerScreen.editCloseFriends(context),
              ),
              SettingsTile(
                icon: Icons.notifications_off_outlined,
                title: 'Muted stories'.tr,
                subtitle: settings.mutedStories.isEmpty
                    ? 'None'.tr
                    : '${settings.mutedStories.length}',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MutedStoriesScreen()),
                ),
              ),
            ],
          ),
          SettingsSection(
            title: 'Diagnostics'.tr,
            children: [
              StatefulBuilder(
                builder: (context, setLocal) => SettingsTile(
                  icon: Icons.insights_rounded,
                  title: 'Help improve Amigos'.tr,
                  subtitle:
                      'Send crash reports and anonymous usage counts. No '
                              'names, numbers or messages.'
                          .tr,
                  trailing: Switch.adaptive(
                    value: Telemetry.enabled,
                    onChanged: (v) async {
                      await Telemetry.setEnabled(v);
                      setLocal(() {});
                    },
                  ),
                  onTap: () async {
                    await Telemetry.setEnabled(!Telemetry.enabled);
                    setLocal(() {});
                  },
                ),
              ),
            ],
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(24, 4, 24, 0),
            child: Text(
              'Your phone number is never shown to anyone. Messages and calls '
              'are end-to-end encrypted.',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// People whose stories are hidden from the Story tab.
class MutedStoriesScreen extends StatelessWidget {
  const MutedStoriesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final muted = settings.mutedStories.toList();
    return Scaffold(
      appBar: AppBar(title: Text('Muted stories'.tr)),
      body: muted.isEmpty
          ? EmptyState(
              icon: Icons.notifications_off_outlined,
              title: 'No muted stories'.tr,
              message: 'Mute someone from the menu on their story.'.tr,
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: muted.length,
              itemBuilder: (context, i) => FutureBuilder<UserModel?>(
                future: UserCache.instance.get(muted[i]),
                builder: (context, snap) => ListCard(
                  child: ListTile(
                    leading: AppAvatar(
                      imageUrl: snap.data?.profilePic,
                      name: snap.data?.name ?? '',
                      radius: 22,
                    ),
                    title: Text(snap.data?.name ?? '…'),
                    subtitle: Text(snap.data?.handle ?? ''),
                    trailing: TextButton(
                      onPressed: () =>
                          settings.setStoriesMuted(muted[i], false),
                      child: Text('Unmute'.tr),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class BlockedUsersScreen extends StatelessWidget {
  const BlockedUsersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final blocked = settings.blocked.toList();

    return Scaffold(
      appBar: AppBar(title: Text('Blocked people'.tr)),
      body: blocked.isEmpty
          ? EmptyState(
              icon: Icons.block_rounded,
              title: 'Nobody is blocked'.tr,
              message:
                  'Block someone from their profile or from the chat menu. '
                  "They won't be able to message or call you.",
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: blocked.length,
              itemBuilder: (context, i) => FutureBuilder<UserModel?>(
                future: UserCache.instance.get(blocked[i]),
                builder: (context, snap) => ListCard(
                  child: ListTile(
                    leading: AppAvatar(
                      imageUrl: snap.data?.profilePic,
                      name: snap.data?.name ?? '',
                      radius: 22,
                    ),
                    title: Text(snap.data?.name ?? '…'),
                    subtitle: Text(snap.data?.handle ?? ''),
                    trailing: TextButton(
                      onPressed: () => settings.setBlocked(blocked[i], false),
                      child: Text('Unblock'.tr),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
