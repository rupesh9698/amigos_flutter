import 'dart:io' show Platform;
import '../../config/system_bars.dart';
import 'package:amigos/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pinput/pinput.dart';
import 'package:provider/provider.dart';

import '../../config/app_colors.dart';
import '../../providers/auth_provider.dart';
import '../../services/sign_in_flow.dart';
import '../../widgets/common/animations.dart';

class OtpScreen extends StatefulWidget {
  const OtpScreen({super.key});

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  static const MethodChannel _native = MethodChannel('amigos/pip');

  static const int _resendSeconds = 60;

  final TextEditingController _pinController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  String _phoneNumber = '';
  String _displayNumber = '';
  bool _argsRead = false;

  bool _isVerifying = false;
  bool _navigated = false;
  bool _hasError = false;
  bool _autoFilled = false;

  int _resendCountdown = _resendSeconds;
  Timer? _countdownTimer;

  AuthProvider? _auth;

  @override
  void initState() {
    super.initState();
    _startCountdown();
    _startSmsListener();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_argsRead) {
      _argsRead = true;
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is Map) {
        _phoneNumber = (args['phoneNumber'] ?? '').toString();
        _displayNumber = (args['displayNumber'] ?? _phoneNumber).toString();
      }
    }
    if (_auth == null) {
      _auth = context.read<AuthProvider>();
      _auth!.addListener(_onAuthChanged);
      _auth!.autoRetrievedCode.addListener(_onFirebaseAutoCode);
      // Firebase may have finished before this screen was even built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _onFirebaseAutoCode();
        _onAuthChanged();
      });
    }
  }

  // ── Reading the SMS (Android) ──────────────────────────────────────────────
  // Silent SMS Retriever when the SMS carries the app hash, otherwise SMS
  // User Consent: Android asks once to share that one message. (Firebase
  // dropped the hash from its SMS when the Play listing got a longer name,
  // so the retriever alone no longer worked.)
  int _smsWait = 0;

  Future<void> _startSmsListener() async {
    if (!Platform.isAndroid) return;
    final wait = ++_smsWait;
    try {
      final message = await _native.invokeMethod<String>('readSmsCode');
      if (!mounted || wait != _smsWait || message == null) return;
      final match = RegExp(r'(?<!\d)\d{6}(?!\d)').firstMatch(message);
      if (match != null) _applyAutoCode(match.group(0)!);
    } catch (e) {
      debugPrint('SMS reader: $e');
    }
  }

  /// Firebase's own instant verification read the SMS.
  void _onFirebaseAutoCode() {
    final sms = _auth?.autoRetrievedCode.value;
    if (!mounted || sms == null || sms.length != 6) return;
    if (_pinController.text != sms) {
      setState(() => _autoFilled = true);
      _pinController.setText(sms);
    }
  }

  void _applyAutoCode(String digits) {
    if (_navigated) return;
    setState(() {
      _autoFilled = true;
      _hasError = false;
    });
    if (_pinController.text != digits) {
      // Pinput fires onCompleted → _verifyOtp.
      _pinController.setText(digits);
    } else {
      _verifyOtp(digits);
    }
  }

  /// If sign-in completes by any route while we're on screen, move on.
  void _onAuthChanged() {
    if (!mounted || _navigated) return;
    if (_auth?.status == AuthStatus.authenticated && _auth!.isSignedIn) {
      _goNext();
    }
  }

  // ── Countdown ──────────────────────────────────────────────────────────────
  void _startCountdown() {
    _resendCountdown = _resendSeconds;
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_resendCountdown > 0) {
          _resendCountdown--;
        } else {
          timer.cancel();
        }
      });
    });
  }

  Future<void> _handleResendOtp() async {
    if (_resendCountdown > 0) return;

    _pinController.clear();
    setState(() {
      _hasError = false;
      _autoFilled = false;
    });

    final auth = _auth!;
    final success = await auth.sendOtp(
      phoneNumber: _phoneNumber,
      isResend: true,
    );
    if (!mounted || _navigated) return;

    if (success) {
      _startCountdown();
      _startSmsListener();
      if (auth.status != AuthStatus.authenticated) {
        showAppSnack(context, 'A new code is on its way'.tr, success: true);
        _focusNode.requestFocus();
      }
    } else if (auth.errorMessage.isNotEmpty) {
      showAppSnack(context, auth.errorMessage, error: true);
    }
  }

  // ── Verify ─────────────────────────────────────────────────────────────────
  Future<void> _verifyOtp(String otp) async {
    if (otp.length != 6 || _isVerifying || _navigated) return;

    setState(() {
      _isVerifying = true;
      _hasError = false;
    });
    FocusScope.of(context).unfocus();

    final auth = _auth!;
    final success = await auth.verifyOtp(otp);
    if (!mounted || _navigated) return;

    if (success) {
      await _goNext();
      return;
    }

    HapticFeedback.heavyImpact();
    setState(() {
      _isVerifying = false;
      _hasError = true;
      _autoFilled = false;
    });
    _pinController.clear();
    _focusNode.requestFocus();
    showAppSnack(
      context,
      auth.errorMessage.isEmpty
          ? 'Could not verify the code. Please try again.'.tr
          : auth.errorMessage,
      error: true,
    );
  }

  Future<void> _goNext() async {
    if (_navigated) return;
    _navigated = true;
    if (mounted) setState(() => _isVerifying = true);

    // Two-step PIN first: only then does this phone take the account's seat
    // (which signs any other phone out). Then straight to the chats when
    // this phone already has the account, else profile setup.
    if (!await SignInFlow.finish(context)) {
      _navigated = false;
      if (mounted) setState(() => _isVerifying = false);
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    _auth?.removeListener(_onAuthChanged);
    _auth?.autoRetrievedCode.removeListener(_onFirebaseAutoCode);
    _countdownTimer?.cancel();
    _smsWait++;
    if (Platform.isAndroid) {
      _native.invokeMethod<void>('cancelSmsCode').catchError((_) {});
    }
    _pinController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // ── Pinput themes ──────────────────────────────────────────────────────────
  PinTheme get _defaultTheme => PinTheme(
    width: 50,
    height: 58,
    textStyle: TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w700,
      color: AppColors.textPrimary,
    ),
    decoration: BoxDecoration(
      color: AppColors.surface,
      border: Border.all(color: AppColors.divider, width: 1.4),
      borderRadius: BorderRadius.circular(14),
    ),
  );

  PinTheme get _focusedTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: AppColors.surface,
      border: Border.all(color: AppColors.primary, width: 2),
      borderRadius: BorderRadius.circular(14),
      boxShadow: [
        BoxShadow(
          color: AppColors.primary.withValues(alpha: 0.18),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    ),
  );

  PinTheme get _submittedTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: AppColors.surfaceTint,
      border: Border.all(
        color: AppColors.primary.withValues(alpha: 0.45),
        width: 1.4,
      ),
      borderRadius: BorderRadius.circular(14),
    ),
  );

  PinTheme get _errorTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: AppColors.error.withValues(alpha: 0.06),
      border: Border.all(color: AppColors.error, width: 1.6),
      borderRadius: BorderRadius.circular(14),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final canResend = _resendCountdown == 0;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.textPrimary,
        systemOverlayStyle: SystemBars.dark,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: _isVerifying ? null : () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            children: [
              const SizedBox(height: 12),

              FadeSlideIn(
                child: Container(
                  width: 88,
                  height: 88,
                  decoration: const BoxDecoration(
                    gradient: AppColors.brandGradient,
                    shape: BoxShape.circle,
                  ),
                  child: PopSwitcher(
                    child: Icon(
                      _autoFilled || _navigated
                          ? Icons.verified_user_rounded
                          : Icons.sms_outlined,
                      key: ValueKey(_autoFilled || _navigated),
                      color: Colors.white,
                      size: 40,
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 24),

              FadeSlideIn(
                index: 1,
                child: Text(
                  'Enter the code'.tr,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),

              const SizedBox(height: 10),

              FadeSlideIn(
                index: 2,
                child: Text.rich(
                  TextSpan(
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.5,
                      color: AppColors.textSecondary,
                    ),
                    children: [
                      TextSpan(text: 'We sent a 6-digit code to\n'.tr),
                      TextSpan(
                        text: _displayNumber,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  textAlign: TextAlign.center,
                ),
              ),

              const SizedBox(height: 36),

              FadeSlideIn(
                index: 3,
                child: Pinput(
                  length: 6,
                  controller: _pinController,
                  focusNode: _focusNode,
                  autofocus: true,
                  enabled: !_isVerifying,
                  forceErrorState: _hasError,
                  defaultPinTheme: _defaultTheme,
                  focusedPinTheme: _focusedTheme,
                  submittedPinTheme: _submittedTheme,
                  errorPinTheme: _errorTheme,
                  keyboardType: TextInputType.number,
                  // iOS offers the code from Messages above the keyboard.
                  autofillHints: const [AutofillHints.oneTimeCode],
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  hapticFeedbackType: HapticFeedbackType.lightImpact,
                  pinAnimationType: PinAnimationType.scale,
                  showCursor: true,
                  onChanged: (_) {
                    if (_hasError) setState(() => _hasError = false);
                  },
                  onCompleted: _verifyOtp,
                ),
              ),

              const SizedBox(height: 14),

              // Status line under the boxes
              SizedBox(
                height: 22,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: _isVerifying
                      ? const SizedBox.shrink(key: ValueKey('verifying'))
                      : Row(
                          key: ValueKey('waiting'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Waiting to detect the SMS automatically'.tr,
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            SizedBox(width: 6),
                            TypingDots(size: 4),
                          ],
                        ),
                ),
              ),

              const SizedBox(height: 28),

              FadeSlideIn(
                index: 4,
                child: ElevatedButton(
                  // Kept enabled while verifying (so it keeps its colour);
                  // the spinner inside shows the work and taps are ignored.
                  onPressed: () {
                    if (_isVerifying) return;
                    if (_pinController.text.length == 6) {
                      _verifyOtp(_pinController.text);
                    } else {
                      setState(() => _hasError = true);
                      showAppSnack(
                        context,
                        'Enter all 6 digits of the code'.tr,
                        error: true,
                      );
                    }
                  },
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: _isVerifying
                        ? const SizedBox(
                            key: ValueKey('busy'),
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.6,
                              color: Colors.white,
                            ),
                          )
                        : Text('Verify'.tr, key: const ValueKey('label')),
                  ),
                ),
              ),

              const SizedBox(height: 24),

              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    "Didn't get the code? ",
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 14,
                    ),
                  ),
                  GestureDetector(
                    onTap: canResend && !_isVerifying ? _handleResendOtp : null,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: Text(
                        canResend
                            ? 'Resend OTP'.tr
                            : 'Resend in ${_resendCountdown}s',
                        key: ValueKey(canResend),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: canResend
                              ? AppColors.primary
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 16),

              TextButton(
                onPressed: _isVerifying ? null : () => Navigator.pop(context),
                child: Text('Wrong number? Change it'.tr),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
