import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pinput/pinput.dart';

import '../../config/app_colors.dart';
import '../../services/two_step_service.dart';
import '../../widgets/common/animations.dart';

/// Asks for the two-step PIN after the SMS code on a new phone. Pops with
/// true once it is right (or the PIN was removed after the 7-day wait).
class TwoStepCheckScreen extends StatefulWidget {
  const TwoStepCheckScreen({super.key});

  @override
  State<TwoStepCheckScreen> createState() => _TwoStepCheckScreenState();
}

class _TwoStepCheckScreenState extends State<TwoStepCheckScreen> {
  final _pin = TextEditingController();
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _check(String pin) async {
    if (pin.length != 6 || _busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final ok = await TwoStepService.instance.verify(pin);
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
        return;
      }
      HapticFeedback.heavyImpact();
      setState(() => _error = 'Wrong PIN. Try again.'.tr);
    } on TwoStepLocked catch (e) {
      final until = e.until;
      setState(
        () => _error = until == null
            ? 'Too many tries. Try again later.'.tr
            : '${'Too many tries. Try again at'.tr} ${DateFormat.jm().format(until)}',
      );
    } catch (_) {
      setState(() => _error = 'Check your connection and try again.'.tr);
    } finally {
      _pin.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Forgot PIN: by email at once when a confirmed recovery email is set,
  /// otherwise (or by choice) the 7-day wait.
  Future<void> _forgot() async {
    setState(() => _busy = true);
    String? email;
    try {
      final s = await TwoStepService.instance.status();
      if (s.emailVerified) email = s.email;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);
    if (email == null) return _forgotWait();
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.mark_email_read_rounded, size: 34),
        title: Text('Forgot PIN?'.tr),
        content: Text(
          '${'We can email a link to'.tr} $email. '
          '${'Open it, then come back here to remove the PIN.'.tr}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, 'wait'),
            child: Text('Wait 7 days instead'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, 'email'),
            child: Text('Send link'.tr),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'email') return _forgotByEmail();
    if (choice == 'wait') return _forgotWait();
  }

  Future<void> _forgotByEmail() async {
    setState(() => _busy = true);
    String? email;
    try {
      email = await TwoStepService.instance.recoverStart();
      if (email == null) {
        // No PIN any more.
        if (mounted) Navigator.pop(context, true);
        return;
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          'Could not send the email. Try again.'.tr,
          error: true,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final removed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _EmailLinkDialog(email: email!),
    );
    if (!mounted || removed != true) return;
    showAppSnack(context, 'Your PIN was removed.'.tr);
    Navigator.pop(context, true);
  }

  Future<void> _forgotWait() async {
    setState(() => _busy = true);
    try {
      final at = await TwoStepService.instance.forgot();
      if (!mounted) return;
      if (at == null) {
        showAppSnack(context, 'Your PIN was removed.'.tr);
        Navigator.pop(context, true);
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Forgot PIN?'.tr),
          content: Text(
            '${'For your safety the PIN can be removed after 7 days. Come back after'.tr} '
            '${DateFormat('d MMM, h:mm a').format(at)}.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: Text('OK'.tr)),
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Two-step verification'.tr)),
      body: SafeArea(
        // Centred on the whole width, whatever the screen size.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const SizedBox(height: 16),
                    Container(
                      width: 84,
                      height: 84,
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.lock_rounded,
                        size: 40,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      'Enter your 6-digit PIN'.tr,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'This account is protected with a PIN you created.'.tr,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 32),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Pinput(
                        length: 6,
                        defaultPinTheme: pinBoxTheme(),
                        focusedPinTheme: pinBoxTheme(focused: true),
                        separatorBuilder: (_) => const SizedBox(width: 10),
                        controller: _pin,
                        obscureText: true,
                        autofocus: true,
                        enabled: !_busy,
                        onCompleted: _check,
                      ),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      height: 28,
                      child: _busy
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.6,
                              ),
                            )
                          : Text(
                              _error,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: AppColors.error),
                            ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _busy ? null : _forgot,
                      child: Text('Forgot PIN?'.tr),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings → Two-step verification: turn on, change or turn off the PIN.
/// Waits for the emailed link to be opened; pops true once the PIN is gone.
class _EmailLinkDialog extends StatefulWidget {
  final String email;
  const _EmailLinkDialog({required this.email});

  @override
  State<_EmailLinkDialog> createState() => _EmailLinkDialogState();
}

class _EmailLinkDialogState extends State<_EmailLinkDialog> {
  bool _busy = false;
  String _note = '';

  Future<void> _continue() async {
    setState(() {
      _busy = true;
      _note = '';
    });
    try {
      final removed = await TwoStepService.instance.recoverFinish();
      if (!mounted) return;
      if (removed) {
        Navigator.pop(context, true);
        return;
      }
      setState(
        () => _note =
            "The link hasn't been opened yet. Open it in the "
                    'email, then tap Continue.'
                .tr,
      );
    } on RecoveryExpired {
      if (mounted) {
        setState(() => _note = 'This link has expired. Send a new one.'.tr);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _note = 'Check your connection and try again.'.tr);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resend() async {
    setState(() {
      _busy = true;
      _note = '';
    });
    try {
      await TwoStepService.instance.recoverStart();
      if (mounted) setState(() => _note = 'A new link was sent.'.tr);
    } catch (_) {
      if (mounted) {
        setState(
          () => _note = 'Could not send the email. Try again in a minute.'.tr,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.forward_to_inbox_rounded, size: 34),
      title: Text('Check your email'.tr),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${'We sent a link to'.tr} ${widget.email}. '
            '${'Open it (check Spam too), then tap Continue. The link works for one hour.'.tr}',
            textAlign: TextAlign.center,
          ),
          if (_note.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              _note,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (_busy) ...[
            const SizedBox(height: 14),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text('Cancel'.tr),
        ),
        TextButton(onPressed: _busy ? null : _resend, child: Text('Resend'.tr)),
        FilledButton(
          onPressed: _busy ? null : _continue,
          child: Text('Continue'.tr),
        ),
      ],
    );
  }
}

class TwoStepSettingsScreen extends StatefulWidget {
  const TwoStepSettingsScreen({super.key});

  @override
  State<TwoStepSettingsScreen> createState() => _TwoStepSettingsScreenState();
}

class _TwoStepSettingsScreenState extends State<TwoStepSettingsScreen> {
  bool? _enabled;
  bool _busy = false;
  String? _email;
  bool _emailVerified = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await TwoStepService.instance.status();
      if (mounted) {
        setState(() {
          _enabled = s.enabled;
          _email = s.email;
          _emailVerified = s.emailVerified;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _enabled = false);
      if (mounted) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      }
    }
  }

  /// A compact PIN dialog (an AlertDialog stretched the PIN boxes to the
  /// full screen height).
  Future<String?> _askPin(String title) => showDialog<String>(
    context: context,
    builder: (d) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.lock_rounded,
                color: AppColors.primary,
                size: 26,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 20),
            FittedBox(
              child: Pinput(
                length: 6,
                obscureText: true,
                autofocus: true,
                defaultPinTheme: pinBoxTheme(),
                focusedPinTheme: pinBoxTheme(focused: true),
                onCompleted: (v) => Navigator.pop(d, v),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(d),
                child: Text('Cancel'.tr),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _run(Future<bool> Function() job, String done) async {
    setState(() => _busy = true);
    try {
      final ok = await job();
      if (!mounted) return;
      showAppSnack(context, ok ? done : 'Wrong PIN. Try again.'.tr, error: !ok);
      await _load();
    } on TwoStepLocked {
      if (mounted) {
        showAppSnack(
          context,
          'Too many tries. Try again later.'.tr,
          error: true,
        );
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setNew({String oldPin = ''}) async {
    final a = await _askPin('Enter a new 6-digit PIN'.tr);
    if (a == null || !mounted) return;
    final b = await _askPin('Confirm your PIN'.tr);
    if (b == null || !mounted) return;
    if (a != b) {
      showAppSnack(context, "PINs don't match".tr, error: true);
      return;
    }
    await _run(
      () => TwoStepService.instance.set(a, oldPin: oldPin),
      'Two-step verification is on'.tr,
    );
  }

  Future<void> _change() async {
    final old = await _askPin('Enter your current PIN'.tr);
    if (old != null) await _setNew(oldPin: old);
  }

  Future<String?> _askEmail() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Recovery email'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'If you forget your PIN, a link sent here removes it straight '
                      'away instead of waiting 7 days.'
                  .tr,
              style: TextStyle(color: AppColors.textSecondary, height: 1.35),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              decoration: InputDecoration(
                hintText: 'you@example.com',
                prefixIcon: const Icon(Icons.alternate_email_rounded),
              ),
              onSubmitted: (v) => Navigator.pop(d, v.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, controller.text.trim()),
            child: Text('Next'.tr),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _setEmail() async {
    final email = await _askEmail();
    if (email == null || email.isEmpty || !mounted) return;
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(email)) {
      showAppSnack(context, 'Enter a valid email address'.tr, error: true);
      return;
    }
    final pin = await _askPin('Enter your PIN'.tr);
    if (pin == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await TwoStepService.instance.setEmail(pin, email);
      if (!mounted) return;
      showAppSnack(
        context,
        ok
            ? '${'We sent a link to'.tr} $email. ${'Open it to confirm.'.tr}'
            : 'Wrong PIN. Try again.'.tr,
        error: !ok,
      );
      await _load();
    } on RecoveryEmailTaken {
      if (mounted) {
        showAppSnack(
          context,
          'This email is used by another account.'.tr,
          error: true,
        );
      }
    } on RecoveryEmailNotSent {
      if (mounted) {
        showAppSnack(
          context,
          'Could not send the email. Try again in a minute.'.tr,
          error: true,
        );
      }
    } on TwoStepLocked {
      if (mounted) {
        showAppSnack(
          context,
          'Too many tries. Try again later.'.tr,
          error: true,
        );
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      }
    } finally {
      // Whatever happened, show what the server now has.
      if (mounted) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<void> _resendEmail() async {
    setState(() => _busy = true);
    try {
      await TwoStepService.instance.resendEmailLink();
      if (mounted) showAppSnack(context, 'A new link was sent.'.tr);
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          'Could not send the email. Try again in a minute.'.tr,
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeEmail() async {
    final pin = await _askPin('Enter your PIN to remove the email'.tr);
    if (pin == null) return;
    await _run(
      () => TwoStepService.instance.removeEmail(pin),
      'Recovery email removed'.tr,
    );
  }

  Widget _emailCard() {
    final email = _email;
    return Container(
      margin: const EdgeInsets.only(top: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.mail_lock_rounded,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recovery email'.tr,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      email ?? 'Not added'.tr,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (email != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: (_emailVerified ? Colors.green : Colors.orange)
                        .withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _emailVerified ? 'Confirmed'.tr : 'Not confirmed'.tr,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _emailVerified
                          ? Colors.green.shade400
                          : Colors.orange.shade400,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            email == null
                ? 'Add an email to remove a forgotten PIN at once, instead of '
                          'waiting 7 days.'
                      .tr
                : _emailVerified
                ? 'If you forget your PIN, a link sent here removes it.'.tr
                : 'Open the link we emailed you to confirm this address. '
                          'Check Spam too.'
                      .tr,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: _busy ? null : _setEmail,
                child: Text(email == null ? 'Add email'.tr : 'Change'.tr),
              ),
              if (email != null && !_emailVerified) ...[
                TextButton(
                  onPressed: _busy ? null : _resendEmail,
                  child: Text('Resend link'.tr),
                ),
                TextButton(
                  onPressed: _busy ? null : _load,
                  child: Text('I opened it'.tr),
                ),
              ],
              if (email != null)
                TextButton(
                  onPressed: _busy ? null : _removeEmail,
                  style: TextButton.styleFrom(foregroundColor: AppColors.error),
                  child: Text('Remove'.tr),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _turnOff() async {
    final pin = await _askPin('Enter your PIN to turn it off'.tr);
    if (pin == null) return;
    await _run(
      () => TwoStepService.instance.disable(pin),
      'Two-step verification is off'.tr,
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Two-step verification'.tr)),
      body: enabled == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Icon(
                  enabled
                      ? Icons.verified_user_rounded
                      : Icons.password_rounded,
                  size: 72,
                  color: AppColors.primary,
                ),
                const SizedBox(height: 16),
                Text(
                  'For extra security, a 6-digit PIN is asked whenever your '
                          'number is signed in on a new phone.'
                      .tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary, height: 1.4),
                ),
                const SizedBox(height: 28),
                if (!enabled)
                  FilledButton(
                    onPressed: _busy ? null : _setNew,
                    child: Text('Turn on'.tr),
                  )
                else ...[
                  OutlinedButton(
                    onPressed: _busy ? null : _change,
                    child: Text('Change PIN'.tr),
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: _busy ? null : _turnOff,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.error,
                    ),
                    child: Text('Turn off'.tr),
                  ),
                  _emailCard(),
                ],
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 20),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
    );
  }
}

/// The look of one PIN box.
PinTheme pinBoxTheme({bool focused = false}) => PinTheme(
  width: 46,
  height: 54,
  textStyle: TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w700,
    color: AppColors.textPrimary,
  ),
  decoration: BoxDecoration(
    color: AppColors.surfaceTint,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(
      color: focused ? AppColors.primary : AppColors.divider,
      width: focused ? 2 : 1,
    ),
  ),
);
