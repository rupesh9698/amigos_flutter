import '../services/reminder_service.dart';
import '../services/story_service.dart';
import '../services/live_location_service.dart';
import '../services/relationships.dart';
import '../services/app_settings.dart';
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/chat_repository.dart';
import '../services/notification_service.dart';
import '../services/user_cache.dart';
import '../services/voice_room_service.dart';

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

  /// True while a verifyPhoneNumber request is waiting for its first callback.
  bool _sendingOtp = false;

  /// The single in-flight sign-in. A phone credential can only be redeemed
  /// once — a second attempt with the same code fails with `session-expired`,
  /// so every path (manual entry, SMS autofill, Firebase auto-verification)
  /// funnels through this one future.
  Future<bool>? _signInFlight;

  /// The code Firebase read from the SMS by itself (Android only). The OTP
  /// screen shows it in the PIN boxes so the user sees what happened.
  final ValueNotifier<String?> autoRetrievedCode = ValueNotifier<String?>(null);

  AuthStatus get status => _status;
  String get errorMessage => _errorMessage;
  User? get currentUser => _currentUser;
  String get verificationId => _verificationId;
  bool get isSignedIn => _authService.currentUser != null;

  AuthProvider() {
    _authService.authStateChanges.listen((user) {
      _currentUser = user;
      if (user != null) {
        _status = AuthStatus.authenticated;
        Relationships.start(user.uid);
      } else if (_status != AuthStatus.loading &&
          _status != AuthStatus.codeSent) {
        // Don't knock an in-progress login back to "unauthenticated".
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
    // Two overlapping requests create two server sessions; the code from one
    // SMS then gets checked against the other session and is rejected.
    if (_sendingOtp) return false;
    _sendingOtp = true;
    // SignInFlow.finish releases this once signed in.
    _holdRouting = true;
    _setLoading();

    if (!isResend) {
      _verificationId = '';
      _resendToken = null;
    }
    autoRetrievedCode.value = null;

    final completer = Completer<bool>();
    void finish(bool ok) {
      _sendingOtp = false;
      if (!completer.isCompleted) completer.complete(ok);
    }

    try {
      await _authService.verifyPhoneNumber(
        phoneNumber: phoneNumber,
        resendToken: isResend ? _resendToken : null,
        verificationCompleted: (credential) async {
          // Android read the SMS for us. Show the code, then sign in — once.
          final sms = credential.smsCode;
          if (sms != null && sms.isNotEmpty) autoRetrievedCode.value = sms;
          final ok = await _signIn(credential);
          finish(ok);
        },
        verificationFailed: (error) {
          _setError(error);
          finish(false);
        },
        codeSent: (verificationId, resendToken) {
          _verificationId = verificationId;
          _resendToken = resendToken;
          if (_status != AuthStatus.authenticated) {
            _status = AuthStatus.codeSent;
            _errorMessage = '';
            notifyListeners();
          }
          finish(true);
        },
        codeAutoRetrievalTimeout: (verificationId) {
          // Don't overwrite a valid verificationId we already have from codeSent
          if (_verificationId.isEmpty) _verificationId = verificationId;
        },
      );
    } catch (e) {
      _setError('Could not send the code. Please try again.');
      finish(false);
    }

    // Safety net: never let the UI hang forever if Firebase never calls back.
    return completer.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        _sendingOtp = false;
        if (_status == AuthStatus.loading) {
          _setError(
            'Request timed out. Please check your connection and try again.',
          );
        }
        return false;
      },
    );
  }

  /// Verify the OTP the user typed (or that SMS autofill supplied).
  Future<bool> verifyOtp(String otp) async {
    // Firebase may already have signed us in from the same SMS.
    if (_authService.currentUser != null) {
      await _authService.ensureUserDocument();
      _markAuthenticated();
      return true;
    }
    final inFlight = _signInFlight;
    if (inFlight != null) return inFlight;

    if (_verificationId.isEmpty) {
      _setError('Session expired. Please request a new OTP.');
      return false;
    }

    return _signIn(
      PhoneAuthProvider.credential(
        verificationId: _verificationId,
        smsCode: otp,
      ),
    );
  }

  Future<bool> _signIn(PhoneAuthCredential credential) {
    return _signInFlight ??= () async {
      _setLoading();
      try {
        await _authService.signInWithPhoneCredential(credential);
        _markAuthenticated();
        return true;
      } catch (e) {
        // The code was consumed by a parallel path that did succeed.
        if (_authService.currentUser != null) {
          _markAuthenticated();
          return true;
        }
        _setError(e is String ? e : 'Something went wrong. Please try again.');
        return false;
      } finally {
        _signInFlight = null;
      }
    }();
  }

  Future<bool> checkProfileComplete() async {
    return await _authService.isProfileComplete();
  }

  Future<void> logout({bool replaced = false}) async {
    _verificationId = '';
    _resendToken = null;
    autoRetrievedCode.value = null;
    // Before signing out: the share documents can only be removed while
    // still signed in.
    await LiveLocationService.instance.stopAll().catchError((_) {});
    await _authService.signOut(replaced: replaced);
    // The next account must not see this one's chats, cache or notifications.
    await ChatRepository.instance.reset();
    UserCache.instance.clear();
    StoryService.instance.reset();
    ReminderService.instance.reset();
    unawaited(VoiceRoomService.instance.leave());
    AppSettings.instance.unbind();
    Relationships.reset();
    await NotificationService.instance.cancelAll();
  }

  void clearError() {
    _errorMessage = '';
    notifyListeners();
  }

  /// Signed in another way (a saved account on this phone).
  void markSignedIn() => _markAuthenticated();

  /// True while a sign-in is being finished (PIN, seat, first screen). The
  /// root screen then keeps showing the login screen instead of jumping to
  /// the chats the moment Firebase signs in, which would cut the flow off
  /// (and skip the two-step PIN).
  bool get holdRouting => _holdRouting;
  bool _holdRouting = false;

  void setHoldRouting(bool hold) {
    if (_holdRouting == hold) return;
    _holdRouting = hold;
    notifyListeners();
  }

  void _markAuthenticated() {
    // This phone takes the account's seat (SessionService.claim) only after
    // the two-step PIN, in the OTP screen: a wrong PIN must not sign the
    // owner's phone out.
    _status = AuthStatus.authenticated;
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
