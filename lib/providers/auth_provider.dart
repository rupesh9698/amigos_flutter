import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/auth_service.dart';
import 'dart:async';

enum AuthStatus {
  initial,
  loading,
  codeSent,
  authenticated,
  unauthenticated,
  error,
}

class AuthProvider extends ChangeNotifier {
  final AuthService _authService = AuthService();

  AuthStatus _status = AuthStatus.initial;
  String _errorMessage = '';
  User? _currentUser;
  String _verificationId = '';
  int? _resendToken;

  AuthStatus get status => _status;
  String get errorMessage => _errorMessage;
  User? get currentUser => _currentUser;
  String get verificationId => _verificationId;

  AuthProvider() {
    _authService.authStateChanges.listen((user) {
      _currentUser = user;
      if (user != null) {
        _status = AuthStatus.authenticated;
      } else {
        _status = AuthStatus.unauthenticated;
      }
      notifyListeners();
    });
  }

  /// Send OTP
  Future<bool> sendOtp({
    required String phoneNumber,
    bool isResend = false,
  }) async {
    _setLoading();
    final completer = Completer<bool>();

    await _authService.verifyPhoneNumber(
      phoneNumber: phoneNumber,
      resendToken: isResend ? _resendToken : null,
      verificationCompleted: (credential) async {
        // Auto-verification (instant SMS detection on Android)
        try {
          await FirebaseAuth.instance.signInWithCredential(credential);
          _status = AuthStatus.authenticated;
          notifyListeners();
          if (!completer.isCompleted) completer.complete(true);
        } catch (e) {
          if (!completer.isCompleted) completer.complete(false);
        }
      },
      verificationFailed: (error) {
        _setError(error);
        if (!completer.isCompleted) completer.complete(false);
      },
      codeSent: (verificationId, resendToken) {
        _verificationId = verificationId;
        _resendToken = resendToken;
        _status = AuthStatus.codeSent;
        _errorMessage = '';
        notifyListeners();
        if (!completer.isCompleted) completer.complete(true);
      },
      codeAutoRetrievalTimeout: (verificationId) {
        _verificationId = verificationId;
        // Don't complete here — codeSent already completed
      },
    );

    return completer.future;
  }

  /// Verify OTP
  Future<bool> verifyOtp(String otp) async {
    _setLoading();
    try {
      await _authService.signInWithOtp(
        verificationId: _verificationId,
        otp: otp,
      );
      _status = AuthStatus.authenticated;
      notifyListeners();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    }
  }

  Future<bool> checkProfileComplete() async {
    return await _authService.isProfileComplete();
  }

  Future<void> logout() async {
    await _authService.signOut();
  }

  void clearError() {
    _errorMessage = '';
    notifyListeners();
  }

  void _setLoading() {
    _status = AuthStatus.loading;
    _errorMessage = '';
    notifyListeners();
  }

  void _setError(String message) {
    _status = AuthStatus.error;
    _errorMessage = message;
    notifyListeners();
  }
}
