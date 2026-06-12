import 'dart:async';
import 'package:flutter/material.dart';
import 'package:pinput/pinput.dart';
import 'package:provider/provider.dart';
import 'package:sms_autofill/sms_autofill.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../providers/auth_provider.dart';

class OtpScreen extends StatefulWidget {
  const OtpScreen({super.key});

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> with CodeAutoFill {
  final TextEditingController _pinController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  late String _phoneNumber;
  late String _displayNumber;

  bool _isVerifying = false;
  int _resendCountdown = 60;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _startCountdown();
    Future.delayed(const Duration(milliseconds: 300), _listenForSms);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args =
        ModalRoute.of(context)?.settings.arguments as Map<String, String>?;
    _phoneNumber = args?['phoneNumber'] ?? '';
    _displayNumber = args?['displayNumber'] ?? _phoneNumber;
  }

  void _listenForSms() async {
    try {
      await SmsAutoFill().listenForCode();
    } catch (e) {
      debugPrint('SMS autofill error: $e');
    }
  }

  @override
  void codeUpdated() {
    // Called automatically when any 6-digit code SMS arrives
    if (!mounted) return;
    final receivedCode = code;
    if (receivedCode != null && receivedCode.length == 6) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _pinController.setText(receivedCode);
          _verifyOtp(receivedCode);
        }
      });
    }
  }

  void _startCountdown() {
    _resendCountdown = 60;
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
    setState(() {});

    final authProvider = context.read<AuthProvider>();
    final success = await authProvider.sendOtp(
      phoneNumber: _phoneNumber,
      isResend: true,
    );

    if (!mounted) return;

    if (success) {
      _startCountdown();
      _listenForSms();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('OTP sent successfully'),
          backgroundColor: AppColors.online,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          margin: const EdgeInsets.all(12),
        ),
      );
    } else if (authProvider.errorMessage.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(authProvider.errorMessage),
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          margin: const EdgeInsets.all(12),
        ),
      );
    }
  }

  Future<void> _verifyOtp(String otp) async {
    if (otp.length != 6 || _isVerifying) return;

    setState(() => _isVerifying = true);
    FocusScope.of(context).unfocus();

    final authProvider = context.read<AuthProvider>();
    final success = await authProvider.verifyOtp(otp);

    if (!mounted) return;
    setState(() => _isVerifying = false);

    if (success) {
      // Check if profile is complete
      final isComplete = await authProvider.checkProfileComplete();
      if (!mounted) return;

      if (isComplete) {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.main,
          (route) => false,
        );
      } else {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.information,
          (route) => false,
        );
      }
    } else {
      // Wrong OTP — clear and show error
      _pinController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(authProvider.errorMessage),
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          margin: const EdgeInsets.all(12),
        ),
      );
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _pinController.dispose();
    _focusNode.dispose();
    SmsAutoFill().unregisterListener();
    super.dispose();
  }

  // ── Pinput themes ──────────────────────────────────────────────────────────
  PinTheme get _defaultTheme => PinTheme(
    width: 52,
    height: 58,
    textStyle: const TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w700,
      color: AppColors.textPrimary,
    ),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: AppColors.divider, width: 1.5),
      borderRadius: BorderRadius.circular(12),
    ),
  );

  PinTheme get _focusedTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: AppColors.primary, width: 2),
      borderRadius: BorderRadius.circular(12),
      boxShadow: [
        BoxShadow(
          color: AppColors.primary.withValues(alpha: 0.15),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
      ],
    ),
  );

  PinTheme get _submittedTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: AppColors.primary.withValues(alpha: 0.08),
      border: Border.all(
        color: AppColors.primary.withValues(alpha: 0.4),
        width: 1.5,
      ),
      borderRadius: BorderRadius.circular(12),
    ),
  );

  PinTheme get _errorTheme => _defaultTheme.copyWith(
    decoration: BoxDecoration(
      color: AppColors.error.withValues(alpha: 0.05),
      border: Border.all(color: AppColors.error, width: 1.5),
      borderRadius: BorderRadius.circular(12),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.primary,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(height: 24),

              // Lock icon
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.lock_outline,
                  color: AppColors.primary,
                  size: 40,
                ),
              ),

              const SizedBox(height: 24),

              const Text(
                'Verify Phone Number',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),

              const SizedBox(height: 10),

              RichText(
                textAlign: TextAlign.center,
                text: TextSpan(
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textSecondary,
                  ),
                  children: [
                    const TextSpan(text: 'We sent a 6-digit OTP to\n'),
                    TextSpan(
                      text: _displayNumber,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 40),

              // ── Pinput OTP Input ─────────────────────────────────────
              Pinput(
                length: 6,
                controller: _pinController,
                focusNode: _focusNode,
                autofocus: true,
                defaultPinTheme: _defaultTheme,
                focusedPinTheme: _focusedTheme,
                submittedPinTheme: _submittedTheme,
                errorPinTheme: _errorTheme,
                keyboardType: TextInputType.number,
                pinputAutovalidateMode: PinputAutovalidateMode.onSubmit,
                showCursor: true,
                onCompleted: _verifyOtp,
              ),

              const SizedBox(height: 40),

              // ── Verify Button ────────────────────────────────────────
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  onPressed: _isVerifying
                      ? null
                      : () => _verifyOtp(_pinController.text),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isVerifying
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2.5,
                          ),
                        )
                      : const Text(
                          'Verify OTP',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),

              const SizedBox(height: 28),

              // ── Resend OTP ───────────────────────────────────────────
              Consumer<AuthProvider>(
                builder: (context, auth, _) {
                  final loading = auth.status == AuthStatus.loading;

                  return Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        "Didn't receive the OTP? ",
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 14,
                        ),
                      ),
                      GestureDetector(
                        onTap: (_resendCountdown == 0 && !loading)
                            ? _handleResendOtp
                            : null,
                        child: loading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.primary,
                                ),
                              )
                            : Text(
                                _resendCountdown > 0
                                    ? 'Resend in ${_resendCountdown}s'
                                    : 'Resend OTP',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: _resendCountdown == 0
                                      ? AppColors.primary
                                      : AppColors.textSecondary,
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
