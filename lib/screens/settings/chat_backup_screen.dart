import 'package:amigos/l10n/l10n.dart';
import '../../widgets/common/restore_progress.dart' show askBackupPassword;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../services/backup_service.dart';
import '../../services/chat_repository.dart';
import '../../services/local_db.dart';
import '../../widgets/common/animations.dart';

/// Settings → Chat backup. Backups go to the user's own Google Drive (or a
/// file they keep wherever they like) — never to Amigos' servers.
class ChatBackupScreen extends StatefulWidget {
  const ChatBackupScreen({super.key});

  @override
  State<ChatBackupScreen> createState() => _ChatBackupScreenState();
}

class _ChatBackupScreenState extends State<ChatBackupScreen> {
  final BackupService _backup = BackupService.instance;

  String? _email;
  BackupInfo? _drive;
  bool _loadingInfo = true;
  String? _infoError;
  bool _auto = false;
  bool _hasPassword = false;
  Set<String> _parts = {};
  int _messagesOnPhone = 0;
  int _mediaBytes = 0;

  String? _busyLabel;
  bool get _busy => _busyLabel != null;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      await ChatRepository.instance.ensureReady();
      final count = await LocalDb.instance.messageCount();
      final media = await ChatRepository.instance.mediaBytes();
      final auto = await _backup.autoBackupEnabled();
      final email = await _backup.connectedEmail();
      final hasPassword = await _backup.hasPassword();
      final parts = await _backup.included();
      if (mounted) {
        setState(() {
          _messagesOnPhone = count;
          _mediaBytes = media;
          _auto = auto;
          _email = email;
          _hasPassword = hasPassword;
          _parts = parts;
        });
      }
      final drive = email == null ? null : await _backup.driveInfo();
      if (mounted) {
        setState(() {
          _drive = drive;
          _infoError = null;
          _loadingInfo = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingInfo = false;
          _infoError = 'Could not check Google Drive'.tr;
        });
      }
    }
  }

  /// Runs [action] behind the busy overlay and reports the outcome.
  Future<void> _run(String label, Future<String?> Function() action) async {
    if (_busy) return;
    setState(() => _busyLabel = label);
    try {
      final message = await action();
      if (mounted && message != null) {
        showAppSnack(context, message, success: true);
      }
    } on FormatException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    } on StateError catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    } catch (e) {
      debugPrint('backup action failed: $e');
      if (mounted) {
        showAppSnack(
          context,
          'Something went wrong. Check your connection and try again.'.tr,
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyLabel = null);
        _refresh();
      }
    }
  }

  void _status(String text) {
    if (mounted && _busy) setState(() => _busyLabel = text);
  }

  static const Map<String, (IconData, String, String)> _partInfo = {
    'chats': (Icons.forum_outlined, 'Chats', 'All your messages'),
    'photos': (Icons.photo_outlined, 'Photos', 'Pictures in your chats'),
    'videos': (
      Icons.videocam_outlined,
      'Videos',
      'Can make the backup much larger',
    ),
    'stickers': (
      Icons.emoji_emotions_outlined,
      'Stickers and GIFs',
      'Stickers and GIFs in your chats',
    ),
    'settings': (
      Icons.settings_outlined,
      'Settings',
      'Wallpaper, font size, pinned, muted and archived chats',
    ),
  };

  Future<void> _connect() => _run('Connecting…'.tr, () async {
    final email = await _backup.connect();
    return 'Connected to $email';
  });

  Future<void> _disconnect() async {
    final ok = await _confirm(
      'Disconnect Google account?'.tr,
      'Automatic backups stop. The backup already in your Google Drive is '
      'kept.',
      'Disconnect'.tr,
    );
    if (ok) {
      await _run('Disconnecting…'.tr, () async {
        await _backup.disconnect();
        return null;
      });
    }
  }

  Future<void> _backUpNow() => _run('Backing up…'.tr, () async {
    if (_parts.isEmpty) return 'Choose at least one thing to back up'.tr;
    final info = await _backup.backupToDrive(onStatus: _status);
    return info.mediaFiles > 0
        ? 'Backed up ${info.messages} messages and ${info.mediaFiles} '
              'media files'
        : 'Backed up ${info.messages} messages to Google Drive';
  });

  /// Restores with [attempt]; if the backup is password-locked and this
  /// phone does not hold the key, asks for the password and tries again.
  Future<void> _restoreWith(
    Future<int> Function(String? password) attempt,
  ) async {
    String? password;
    var wrong = false;
    while (true) {
      var needPassword = false;
      await _run('Restoring…'.tr, () async {
        try {
          final added = await attempt(password);
          return added == 0
              ? 'Everything in the backup is already on this phone'.tr
              : 'Restored $added messages';
        } on BackupPasswordRequired catch (e) {
          needPassword = true;
          wrong = e.wrong;
          return null;
        }
      });
      if (!needPassword || !mounted) return;
      // Asked again (with "wrong password") until right or cancelled.
      password = await askBackupPassword(context, wrong: wrong);
      if (password == null || password.isEmpty) return;
    }
  }

  Future<void> _restoreDrive() async {
    final ok = await _confirm(
      'Restore from Google Drive?'.tr,
      'Messages from your backup are added to this phone. Nothing already '
      'here is removed or replaced.',
      'Restore'.tr,
    );
    if (ok) {
      await _restoreWith(
        (pw) => _backup.restoreFromDrive(password: pw, onStatus: _status),
      );
    }
  }

  Future<void> _restoreFile() async {
    Uint8List? bytes;
    try {
      bytes = await _backup.pickBackupFile();
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not open that file'.tr, error: true);
      }
    }
    final data = bytes;
    if (data == null) return;
    await _restoreWith((pw) => _backup.restoreBytes(data, password: pw));
  }

  Future<void> _export() => _run('Preparing file…'.tr, () async {
    if (_messagesOnPhone == 0) return 'There are no messages to export yet'.tr;
    await _backup.exportToFile();
    return null;
  });

  Future<void> _togglePassword(bool enable) async {
    if (!enable) {
      final ok = await _confirm(
        'Remove backup password?'.tr,
        'New backups will no longer be locked with your password.'.tr,
        'Remove'.tr,
      );
      if (!ok) return;
      await _backup.setPassword(null);
    } else {
      final kind = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.password_rounded),
                title: Text('Use a password'.tr),
                subtitle: Text('Something you remember'.tr),
                onTap: () => Navigator.pop(sheet, 'password'),
              ),
              ListTile(
                leading: const Icon(Icons.key_rounded),
                title: Text('Use a 64-digit encryption key'.tr),
                subtitle: Text('Strongest. Save it somewhere safe'.tr),
                onTap: () => Navigator.pop(sheet, 'key'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (kind == null) return;
      if (kind == 'key') {
        final key = BackupService.newDigitKey();
        if (!await _showKey(key)) return;
        await _run('Securing…'.tr, () async {
          await _backup.setPassword(key);
          return 'Key set. Back up now to protect your backup with it.'.tr;
        });
        _refresh();
        return;
      }
      final password = await _askPassword(
        title: 'Create a backup password'.tr,
        hint:
            'At least 8 characters. You will need it to restore on a new '
            'phone. If you forget it, the backup cannot be opened by anyone.',
        confirm: true,
      );
      if (password == null) return;
      await _run('Securing…'.tr, () async {
        await _backup.setPassword(password);
        return 'Password set. Back up now to protect your backup with it.'.tr;
      });
    }
    _refresh();
  }

  /// Shows the new key; true once the user says it is saved.
  Future<bool> _showKey(String key) async {
    final grouped = [
      for (var i = 0; i < key.length; i += 4) key.substring(i, i + 4),
    ].join(' ');
    var saved = false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Your 64-digit key'.tr),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'You need this key to restore your chats on a new phone. '
                        'Nobody else has it — if you lose it, the backup cannot '
                        'be opened.'
                    .tr,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  grouped,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 16,
                    height: 1.6,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: grouped));
                  showAppSnack(context, 'Copied'.tr);
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: Text('Copy'.tr),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: saved,
                onChanged: (v) => setLocal(() => saved = v == true),
                title: Text('I saved my key'.tr),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel'.tr),
            ),
            FilledButton(
              onPressed: saved ? () => Navigator.pop(ctx, true) : null,
              child: Text('Turn on'.tr),
            ),
          ],
        ),
      ),
    );
    return ok == true;
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<String?> _askPassword({
    required String title,
    required String hint,
    bool confirm = false,
  }) {
    final first = TextEditingController();
    final second = TextEditingController();
    String? error;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                hint,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: first,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: confirm
                      ? 'Password'.tr
                      : 'Password or 64-digit key'.tr,
                ),
              ),
              if (confirm) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: second,
                  obscureText: true,
                  decoration: InputDecoration(hintText: 'Repeat password'.tr),
                ),
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: const TextStyle(
                      color: AppColors.error,
                      fontSize: 13,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel'.tr),
            ),
            TextButton(
              onPressed: () {
                final value = first.text;
                if (confirm && value.length < 8) {
                  setLocal(() => error = 'Use at least 8 characters'.tr);
                } else if (confirm && value != second.text) {
                  setLocal(() => error = 'The passwords do not match'.tr);
                } else if (value.isEmpty) {
                  setLocal(() => error = 'Enter the password'.tr);
                } else {
                  Navigator.pop(ctx, value);
                }
              },
              child: Text('Continue'.tr),
            ),
          ],
        ),
      ),
    );
  }

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String get _driveStatus {
    if (_email == null) {
      return 'Connect your Google account to keep a backup in your own '
          'Google Drive.';
    }
    if (_infoError != null) return _infoError!;
    final drive = _drive;
    if (drive == null) return 'No backup yet'.tr;
    return 'Last backup: ${DateFormat('d MMM yyyy, h:mm a').format(drive.at)}\n'
        '${drive.messages} messages · ${_size(drive.bytes)}'
        '${drive.passwordProtected ? ' · password protected' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final connected = _email != null;

    return Scaffold(
      appBar: AppBar(title: Text('Chat backup'.tr)),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // ── Where your chats live ──────────────────────────────────
              FadeSlideIn(
                child: _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _SectionTitle(
                        icon: Icons.smartphone_rounded,
                        title: 'Your chats are stored on this phone'.tr,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Messages are end-to-end encrypted and kept here, not '
                        'on our servers. Back them up to your own Google '
                        'account so you can get them back on a new phone.',
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.45,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          _Stat(
                            label: 'Messages'.tr,
                            value: NumberFormat.decimalPattern().format(
                              _messagesOnPhone,
                            ),
                          ),
                          const SizedBox(width: 10),
                          _Stat(
                            label: 'Media saved'.tr,
                            value: _size(_mediaBytes),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // ── Google Drive ───────────────────────────────────────────
              FadeSlideIn(
                index: 1,
                child: _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(
                        icon: Icons.add_to_drive_rounded,
                        title: 'Google Drive',
                      ),
                      if (connected)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: AppColors.surfaceTint,
                            child: Icon(
                              Icons.account_circle_outlined,
                              color: AppColors.primary,
                            ),
                          ),
                          title: Text(
                            _email!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text('Google account'.tr),
                          trailing: TextButton(
                            onPressed: _busy ? null : _disconnect,
                            child: Text('Disconnect'.tr),
                          ),
                        ),
                      const SizedBox(height: 6),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: _loadingInfo
                            ? const Skeleton(
                                key: ValueKey('loading'),
                                width: 190,
                                height: 14,
                              )
                            : Text(
                                _driveStatus,
                                key: ValueKey(_driveStatus),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.45,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                      ),
                      const SizedBox(height: 14),
                      if (!connected)
                        ElevatedButton.icon(
                          onPressed: _busy ? null : _connect,
                          icon: const Icon(Icons.login_rounded, size: 20),
                          label: Text('Connect Google account'.tr),
                        )
                      else ...[
                        ElevatedButton.icon(
                          onPressed: _busy ? null : _backUpNow,
                          icon: const Icon(Icons.backup_outlined, size: 20),
                          label: Text('Back up now'.tr),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _busy || _drive == null
                                ? null
                                : _restoreDrive,
                            icon: const Icon(Icons.restore_rounded, size: 20),
                            label: Text('Restore from Google Drive'.tr),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                          ),
                        ),
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          value: _auto,
                          onChanged: _busy
                              ? null
                              : (v) async {
                                  setState(() => _auto = v);
                                  await _backup.setAutoBackup(v);
                                },
                          title: Text('Back up automatically'.tr),
                          subtitle: Text('Once a day, when you open Amigos'.tr),
                        ),
                      ],
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        value: _hasPassword,
                        onChanged: _busy ? null : _togglePassword,
                        title: Text('Protect with a password or key'.tr),
                        subtitle: const Text(
                          'End-to-end encrypted backup: without the password '
                          'nobody can read it, not even Google or us',
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // ── What to back up ────────────────────────────────────────
              FadeSlideIn(
                index: 2,
                child: _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _SectionTitle(
                        icon: Icons.checklist_rounded,
                        title: 'What to back up'.tr,
                      ),
                      const SizedBox(height: 4),
                      for (final part in BackupService.parts)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          secondary: Icon(
                            _partInfo[part]!.$1,
                            color: AppColors.primary,
                          ),
                          title: Text(_partInfo[part]!.$2.tr),
                          subtitle: Text(_partInfo[part]!.$3.tr),
                          value: _parts.contains(part),
                          onChanged: _busy
                              ? null
                              : (v) async {
                                  setState(
                                    () => v
                                        ? _parts.add(part)
                                        : _parts.remove(part),
                                  );
                                  await _backup.setIncluded(part, v);
                                },
                        ),
                      // Only one profile photo per user, so no switch: the
                      // latest photo and the highlights are always kept.
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: Icon(
                          Icons.account_circle_outlined,
                          color: AppColors.primary,
                        ),
                        title: Text('Profile photo and highlights'.tr),
                        subtitle: Text(
                          'Always included: your latest profile photo and '
                                  'your story highlights'
                              .tr,
                        ),
                        trailing: Icon(
                          Icons.check_circle_rounded,
                          color: AppColors.primary,
                          size: 22,
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          'Only what is switched on is kept in your Google '
                          'Drive backup. Media you switch off is removed from '
                          'it at the next backup.',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // ── File backup ────────────────────────────────────────────
              FadeSlideIn(
                index: 2,
                child: _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _SectionTitle(
                        icon: Icons.folder_zip_outlined,
                        title: 'Backup file'.tr,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Save a copy to iCloud Drive, your computer or '
                        'anywhere else you like.',
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.45,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.ios_share_rounded),
                        title: Text('Save a backup file'.tr),
                        onTap: _busy ? null : _export,
                      ),
                      const Divider(),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.file_open_outlined),
                        title: Text('Restore from a file'.tr),
                        onTap: _busy ? null : _restoreFile,
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 16),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  'Backups can only be restored into your own Amigos account. '
                  'Media you did not back up is downloaded again when you open '
                  'it, while it is still available.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),

          if (_busy)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.35),
                child: Center(
                  child: _Card(
                    width: 240,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 46,
                          height: 46,
                          child: CircularProgressIndicator(strokeWidth: 4),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _busyLabel ?? '',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;
  final double? width;
  const _Card({required this.child, this.width});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: child,
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;
  const _SectionTitle({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: AppColors.primary, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
