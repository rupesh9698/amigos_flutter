import 'session_service.dart';
import 'username_service.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  User? get currentUser => _auth.currentUser;
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // ─── Phone Auth ───────────────────────────────────────────────────────────

  static bool? _fromPlay;

  /// Firebase checks the app with Play Integrity, which rejects builds Play
  /// did not install (emulator, adb, a shared APK: error 17028 "not
  /// authorized"). Those prove themselves with reCAPTCHA instead.
  Future<void> _useRecaptchaOutsidePlay() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (_fromPlay != null) return;
    try {
      _fromPlay =
          await const MethodChannel(
            'amigos/pip',
          ).invokeMethod<bool>('fromPlayStore') ??
          true;
    } catch (_) {
      _fromPlay = true;
    }
    if (_fromPlay == false) {
      await _auth.setSettings(forceRecaptchaFlow: true);
    }
  }

  /// Send OTP to phone number
  Future<void> verifyPhoneNumber({
    required String phoneNumber,
    required Function(PhoneAuthCredential) verificationCompleted,
    required Function(String) verificationFailed,
    required Function(String verificationId, int? resendToken) codeSent,
    required Function(String) codeAutoRetrievalTimeout,
    int? resendToken,
  }) async {
    await _useRecaptchaOutsidePlay();
    await _auth.verifyPhoneNumber(
      phoneNumber: phoneNumber,
      // 0 turns off Firebase's own SMS auto-retrieval: the OTP screen reads
      // the SMS itself (SmsCodeReader: Retriever + User Consent). Both at
      // once crashed the app when the SMS arrived: the User Consent
      // broadcast carries no message text, and Firebase's receiver for the
      // same broadcast reads that missing text (seen on Realme, Android 16).
      // Instant verification without an SMS still works.
      timeout: Duration.zero,
      forceResendingToken: resendToken,
      verificationCompleted: verificationCompleted,
      // verificationFailed: (FirebaseAuthException e) {
      //   debugPrint('========== FIREBASE AUTH ERROR ==========');
      //   debugPrint('Code: ${e.code}');
      //   debugPrint('Message: ${e.message}');
      //   debugPrint('Plugin: ${e.plugin}');
      //   debugPrint('=========================================');
      //
      //   verificationFailed('${e.code}: ${e.message}');
      // },
      verificationFailed: (FirebaseAuthException e) {
        verificationFailed(_handlePhoneError(e));
      },
      codeSent: codeSent,
      codeAutoRetrievalTimeout: codeAutoRetrievalTimeout,
    );
  }

  /// Redeem a phone credential (typed OTP or Android auto-verification) and
  /// make sure the user's Firestore document exists.
  Future<UserCredential> signInWithPhoneCredential(
    PhoneAuthCredential credential,
  ) async {
    try {
      final userCredential = await _auth.signInWithCredential(credential);
      await ensureUserDocument();
      return userCredential;
    } on FirebaseAuthException catch (e) {
      throw _handlePhoneError(e);
    }
  }

  /// Creates the user document on first login (or if it went missing) and
  /// marks a returning user online. Safe to call repeatedly.
  Future<void> ensureUserDocument() async {
    final user = currentUser;
    if (user == null) return;
    try {
      final ref = _firestore.collection('users').doc(user.uid);
      final doc = await ref.get();
      if (!doc.exists) {
        await ref.set({
          'name': '',
          'username': '',
          if ((user.phoneNumber ?? '').isNotEmpty)
            'phoneHash': UsernameService.phoneHash(user.phoneNumber!),
          'photo': '',
          'online': true,
          'lastSeen': FieldValue.serverTimestamp(),
          'fcmToken': '',
          'publicKey': '',
          'createdAt': FieldValue.serverTimestamp(),
          'profileComplete': false,
        });
      } else {
        await _setOnlineStatus(user.uid, true);
      }
    } catch (_) {
      // Offline / transient: AuthWrapper re-checks the profile on next launch.
    }
  }

  /// Check if user profile is complete
  Future<bool> isProfileComplete() async {
    if (currentUser == null) return false;
    final doc = await _firestore
        .collection('users')
        .doc(currentUser!.uid)
        .get();
    if (!doc.exists) return false;
    return doc.data()?['profileComplete'] == true;
  }

  /// Sign out
  ///
  /// [replaced]: another phone signed in to this account. The profile then
  /// belongs to that phone (its push token, its online state), so nothing
  /// is written to it.
  Future<void> signOut({bool replaced = false}) async {
    final uid = currentUser?.uid;
    if (uid != null) await SessionService.forget(uid);
    if (currentUser != null && !replaced) {
      try {
        // Clear FCM token so no notifications after logout
        await _firestore.collection('users').doc(currentUser!.uid).update({
          'fcmToken': '',
          'online': false,
          'lastSeen': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
    try {
      // Invalidate the push token on this device.
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
    await _auth.signOut();
  }

  Future<void> _setOnlineStatus(String uid, bool isOnline) async {
    try {
      await _firestore.collection('users').doc(uid).update({
        'online': isOnline,
        'lastSeen': FieldValue.serverTimestamp(),
      });
    } catch (_) {}
  }

  String _handlePhoneError(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-phone-number':
        return 'Invalid phone number. Please check and try again.';
      case 'invalid-verification-code':
        return 'Incorrect OTP. Please try again.';
      case 'code-expired':
        return 'OTP has expired. Please request a new one.';
      case 'too-many-requests':
        return 'Too many attempts. Please try again later.';
      case 'quota-exceeded':
        return 'SMS quota exceeded. Please try again later.';
      case 'session-expired':
        return 'This code was already used or has expired. Tap Resend OTP.';
      case 'invalid-verification-id':
      case 'missing-verification-id':
        return 'Session expired. Please request a new OTP.';
      case 'missing-client-identifier':
      case 'app-not-authorized':
      case 'invalid-app-credential':
        return 'This build is not authorised for phone sign-in. '
            'Add its SHA-1/SHA-256 in the Firebase console.';
      case 'network-request-failed':
        return 'Network error. Check your internet connection.';
      default:
        return 'Something went wrong. Please try again. (${e.code})';
    }
  }
}
