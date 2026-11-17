import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:country_picker/country_picker.dart';
import 'package:sms_autofill/sms_autofill.dart';
import 'package:provider/provider.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../providers/auth_provider.dart';
import '../../services/accounts_service.dart';
import '../../services/sign_in_flow.dart';
import '../../widgets/common/animations.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _phoneController = TextEditingController();
  Country _selectedCountry = Country(
    phoneCode: '91',
    countryCode: 'IN',
    e164Sc: 0,
    geographic: true,
    level: 1,
    name: 'India',
    example: '9123456789',
    displayName: 'India',
    displayNameNoCountryCode: 'India',
    e164Key: '',
  );

  bool _isLoading = false;

  /// The saved account being switched to (shows a spinner on its row).
  String? _switching;
  bool _argsRead = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_argsRead) return;
    _argsRead = true;
    // "Switch account" from Settings lands here with the chosen account.
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map && args['switchTo'] is String) {
      final uid = args['switchTo'] as String;
      WidgetsBinding.instance.addPostFrameCallback((_) => _switchTo(uid));
    }
  }

  /// Signs in to a saved account: no SMS code, but the two-step PIN if it
  /// has one.
  Future<void> _switchTo(String uid) async {
    if (_switching != null || _isLoading) return;
    setState(() => _switching = uid);
    final auth = context.read<AuthProvider>();
    // Keep this screen up when Firebase signs in, so the PIN and the rest
    // of the sign-in run here (SignInFlow.finish releases it).
    auth.setHoldRouting(true);
    try {
      await AccountsService.instance.signIn(uid);
      if (!mounted) return;
      auth.markSignedIn();
      await SignInFlow.finish(context, savedAccount: true);
    } on SwitchException catch (e) {
      auth.setHoldRouting(false);
      if (!mounted) return;
      final account = AccountsService.instance.accounts.value
          .where((a) => a.uid == uid)
          .firstOrNull;
      if (e.reason == SwitchFailure.network) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      } else {
        showAppSnack(
          context,
          e.reason == SwitchFailure.replaced
              ? 'This account was used on another phone. Sign in with the SMS code.'
                    .tr
              : 'Sign in with the SMS code to use this account again.'.tr,
        );
        _fillPhone(account?.phone ?? '');
      }
    } catch (e) {
      auth.setHoldRouting(false);
      debugPrint('switch account failed: $e');
      if (mounted) {
        showAppSnack(
          context,
          'Check your connection and try again.'.tr,
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _switching = null);
    }
  }

  /// Puts a saved account's number in the field (Indian numbers only; the
  /// country stays as picked otherwise).
  void _fillPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return;
    final national = digits.startsWith(_selectedCountry.phoneCode)
        ? digits.substring(_selectedCountry.phoneCode.length)
        : digits;
    setState(() => _phoneController.text = national);
  }

  Future<void> _removeSaved(SavedAccount a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Remove from this phone?'.tr),
        content: Text(
          '${a.name.isEmpty ? a.phone : a.name} ${'will need the SMS code to sign in again. Chats stay on this phone.'.tr}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text('Remove'.tr),
          ),
        ],
      ),
    );
    if (ok == true) await AccountsService.instance.forget(a.uid);
  }

  /// "+91 98765 43210" → "+91 ••••• 43210": enough to tell accounts apart
  /// on a shared screen without showing the whole number.
  static String _maskPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 6) return phone;
    final last = digits.substring(digits.length - 4);
    final cc = phone.startsWith('+') && digits.length > 10
        ? '+${digits.substring(0, digits.length - 10)} '
        : '';
    return '$cc••••• $last';
  }

  Widget _savedAccounts() {
    return ValueListenableBuilder<List<SavedAccount>>(
      valueListenable: AccountsService.instance.accounts,
      builder: (context, list, _) {
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Continue as'.tr,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Tap an account to sign in. No SMS code needed.'.tr,
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: AppColors.divider),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      for (var i = 0; i < list.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 78,
                            color: AppColors.divider,
                          ),
                        _accountRow(list[i]),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _accountRow(SavedAccount a) {
    final busy = _switching == a.uid;
    final name = a.name.isNotEmpty
        ? a.name
        : (a.username.isNotEmpty ? '@${a.username}' : _maskPhone(a.phone));
    return InkWell(
      onTap: _switching == null ? () => _switchTo(a.uid) : null,
      onLongPress: _switching == null ? () => _removeSaved(a) : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: _switching == null || busy ? 1 : 0.45,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
          child: Row(
            children: [
              // Avatar with a brand-coloured ring.
              Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      AppColors.primary,
                      AppColors.primary.withValues(alpha: 0.45),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.surface,
                  ),
                  child: AppAvatar(
                    imageUrl: a.photo.isEmpty ? null : a.photo,
                    name: a.name,
                    radius: 24,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (a.username.isNotEmpty && a.name.isNotEmpty)
                          '@${a.username}',
                        if (a.phone.isNotEmpty) _maskPhone(a.phone),
                      ].join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  ),
                )
              else ...[
                PopupMenuButton<String>(
                  enabled: _switching == null,
                  tooltip: 'More'.tr,
                  icon: Icon(
                    Icons.more_vert_rounded,
                    color: AppColors.textSecondary,
                  ),
                  onSelected: (_) => _removeSaved(a),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'remove',
                      child: Row(
                        children: [
                          Icon(
                            Icons.person_remove_outlined,
                            size: 20,
                            color: AppColors.error,
                          ),
                          const SizedBox(width: 10),
                          Text('Remove from this phone'.tr),
                        ],
                      ),
                    ),
                  ],
                ),
                Container(
                  width: 32,
                  height: 32,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.primary.withValues(alpha: 0.12),
                  ),
                  child: const Icon(
                    Icons.arrow_forward_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    // The phone number popup only when there is no saved account to pick.
    AccountsService.instance.load().then((list) {
      if (!mounted || list.isNotEmpty) return;
      Future.delayed(const Duration(milliseconds: 500), _showPhoneHint);
    });
  }

  @override
  void dispose() {
    _phoneController.dispose();
    super.dispose();
  }

  /// Show Google phone number hint picker
  Future<void> _showPhoneHint() async {
    try {
      final phone = await SmsAutoFill().hint;
      if (phone == null || phone.isEmpty || !mounted) return;

      final digits = phone.replaceAll(RegExp(r'\D'), '');
      final last10 = digits.length >= 10
          ? digits.substring(digits.length - 10)
          : digits;

      if (last10.isEmpty) return;

      _phoneController.value = TextEditingValue(
        text: last10,
        selection: TextSelection.collapsed(offset: last10.length),
      );
      setState(() {});

      if (_isIndia && last10.length == 10 && !_isLoading) {
        // slight delay so the field visibly shows the number before sending
        await Future.delayed(const Duration(milliseconds: 200));
        if (mounted) _handleSendOtp();
      }
    } catch (e) {
      debugPrint('Phone hint error: $e');
    }
  }

  String get _digits => _phoneController.text.trim();

  String get _fullPhoneNumber => '+${_selectedCountry.phoneCode}$_digits';

  bool get _isIndia => _selectedCountry.phoneCode == '91';

  /// India is exactly 10 digits; elsewhere accept the E.164 range.
  bool get _isPhoneValid => _isIndia
      ? _digits.length == 10
      : _digits.length >= 6 && _digits.length <= 14;

  Future<void> _handleSendOtp() async {
    if (_isLoading) return;
    if (!_isPhoneValid) {
      showAppSnack(
        context,
        'Please enter a valid phone number'.tr,
        error: true,
      );
      return;
    }

    setState(() => _isLoading = true);
    FocusScope.of(context).unfocus();

    final authProvider = context.read<AuthProvider>();
    authProvider.clearError();

    final phone = _fullPhoneNumber;
    final display = '+${_selectedCountry.phoneCode} $_digits';
    final success = await authProvider.sendOtp(phoneNumber: phone);

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (authProvider.status == AuthStatus.authenticated) {
      // Verified instantly (Android read the SMS before we got here): the
      // two-step PIN still applies.
      if (!mounted) return;
      await SignInFlow.finish(context);
    } else if (success) {
      Navigator.pushNamed(
        context,
        AppRoutes.otp,
        arguments: {'phoneNumber': phone, 'displayNumber': display},
      );
    } else if (authProvider.errorMessage.isNotEmpty) {
      showAppSnack(context, authProvider.errorMessage, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 36),

              // Logo
              Center(
                child: FadeSlideIn(
                  child: Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      gradient: AppColors.brandGradient,
                      borderRadius: BorderRadius.circular(28),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.32),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    // The real app logo (it already includes its own background).
                    clipBehavior: Clip.antiAlias,
                    child: Image.asset(
                      'assets/icon/app_logo.png',
                      fit: BoxFit.cover,
                      cacheWidth: 300,
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 28),

              Center(
                child: FadeSlideIn(
                  index: 1,
                  child: Text(
                    'Welcome to Amigos'.tr,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: FadeSlideIn(
                  index: 2,
                  child: Text(
                    'Chat, call and share with your friends'.tr,
                    style: TextStyle(
                      fontSize: 14.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 36),

              // ── Accounts already on this phone ─────────────────────────
              _savedAccounts(),
              ValueListenableBuilder<List<SavedAccount>>(
                valueListenable: AccountsService.instance.accounts,
                builder: (context, list, _) => list.isEmpty
                    ? const SizedBox(height: 12)
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Row(
                          children: [
                            Expanded(child: Divider(color: AppColors.divider)),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: Text(
                                'Or add another account'.tr,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                            Expanded(child: Divider(color: AppColors.divider)),
                          ],
                        ),
                      ),
              ),

              FadeSlideIn(
                index: 3,
                child: Text(
                  'Your phone number'.tr,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // ── Phone Number Input ─────────────────────────────────────
              FadeSlideIn(
                index: 4,
                child: Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: Row(
                    children: [
                      InkWell(
                        borderRadius: const BorderRadius.horizontal(
                          left: Radius.circular(16),
                        ),
                        onTap: _isLoading
                            ? null
                            : () {
                                showCountryPicker(
                                  context: context,
                                  showPhoneCode: true,
                                  onSelect: (Country country) {
                                    setState(() => _selectedCountry = country);
                                  },
                                  countryListTheme: CountryListThemeData(
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(26),
                                    ),
                                    inputDecoration: InputDecoration(
                                      prefixIcon: const Icon(Icons.search),
                                      hintText: 'Search country'.tr,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                  ),
                                );
                              },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 16,
                          ),
                          child: Row(
                            children: [
                              Text(
                                _selectedCountry.flagEmoji,
                                style: const TextStyle(fontSize: 22),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '+${_selectedCountry.phoneCode}',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: AppColors.textSecondary,
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(width: 1, height: 28, color: AppColors.divider),
                      Expanded(
                        child: TextField(
                          controller: _phoneController,
                          enabled: !_isLoading,
                          keyboardType: TextInputType.phone,
                          autofillHints: const [
                            AutofillHints.telephoneNumberNational,
                          ],
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(
                              _isIndia ? 10 : 14,
                            ),
                          ],
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: AppColors.textPrimary,
                          ),
                          onChanged: (val) {
                            setState(() {});
                            // India: numbers are always 10 digits, so send as
                            // soon as the last digit lands.
                            if (_isIndia && val.trim().length == 10) {
                              _handleSendOtp();
                            }
                          },
                          onSubmitted: (_) => _handleSendOtp(),
                          decoration: InputDecoration(
                            hintText: 'Phone number'.tr,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 16,
                            ),
                            suffixIcon: _digits.isNotEmpty && !_isLoading
                                ? IconButton(
                                    icon: Icon(
                                      Icons.cancel_rounded,
                                      color: AppColors.offline,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      _phoneController.clear();
                                      setState(() {});
                                    },
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 10),
              Text(
                "We'll text you a 6-digit code to verify it's you.",
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),

              const SizedBox(height: 28),

              // ── Send OTP Button ────────────────────────────────────────
              FadeSlideIn(
                index: 5,
                child: AnimatedOpacity(
                  opacity: _isPhoneValid || _isLoading ? 1.0 : 0.55,
                  duration: const Duration(milliseconds: 200),
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _handleSendOtp,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      child: _isLoading
                          ? const SizedBox(
                              key: ValueKey('loading'),
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2.5,
                              ),
                            )
                          : Row(
                              key: ValueKey('label'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Continue'.tr),
                                SizedBox(width: 8),
                                Icon(Icons.arrow_forward_rounded, size: 20),
                              ],
                            ),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 28),

              Center(
                child: Text(
                  'By continuing, you agree to our Terms of Service\nand Privacy Policy.'
                      .tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AppColors.textSecondary.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
