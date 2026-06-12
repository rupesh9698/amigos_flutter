import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  User? get currentUser => _auth.currentUser;
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // ─── Phone Auth ───────────────────────────────────────────────────────────

  /// Send OTP to phone number
  Future<void> verifyPhoneNumber({
    required String phoneNumber,
    required Function(PhoneAuthCredential) verificationCompleted,
    required Function(String) verificationFailed,
    required Function(String verificationId, int? resendToken) codeSent,
    required Function(String) codeAutoRetrievalTimeout,
    int? resendToken,
  }) async {
    await _auth.verifyPhoneNumber(
      phoneNumber: phoneNumber,
      timeout: const Duration(seconds: 60),
      forceResendingToken: resendToken,
      verificationCompleted: verificationCompleted,
      verificationFailed: (FirebaseAuthException e) {
        verificationFailed(_handlePhoneError(e));
      },
      codeSent: codeSent,
      codeAutoRetrievalTimeout: codeAutoRetrievalTimeout,
    );
  }

  /// Verify OTP and sign in
  Future<UserCredential> signInWithOtp({
    required String verificationId,
    required String otp,
  }) async {
    try {
      final credential = PhoneAuthProvider.credential(
        verificationId: verificationId,
        smsCode: otp,
      );
      final userCredential = await _auth.signInWithCredential(credential);

      // Create Firestore document if new user
      if (userCredential.additionalUserInfo?.isNewUser == true) {
        await _createNewUserDocument(userCredential.user!);
      } else {
        // Update online status for returning user
        await _setOnlineStatus(userCredential.user!.uid, true);
      }

      return userCredential;
    } on FirebaseAuthException catch (e) {
      throw _handlePhoneError(e);
    }
  }

  /// Create initial user document for new phone auth user
  Future<void> _createNewUserDocument(User user) async {
    await _firestore.collection('users').doc(user.uid).set({
      'email': '',
      'name': '',
      'phone': user.phoneNumber ?? '',
      'profilePic': '',
      'online': true,
      'lastSeen': FieldValue.serverTimestamp(),
      'fcmToken': '',
      'publicKey': '',
      'createdAt': FieldValue.serverTimestamp(),
      'profileComplete': false,
    });
  }

  /// Check if user profile is complete
  Future<bool> isProfileComplete() async {
    if (currentUser == null) return false;
    final doc = await _firestore
        .collection('users')
        .doc(currentUser!.uid)
        .get();
    if (!doc.exists) return false;
    return doc.data()?['profileComplete'] ?? false;
  }

  /// Sign out
  Future<void> signOut() async {
    if (currentUser != null) {
      try {
        // Clear FCM token so no notifications after logout
        await _firestore.collection('users').doc(currentUser!.uid).update({
          'fcmToken': '',
          'online': false,
          'lastSeen': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
    await FirebaseMessaging.instance
        .deleteToken(); // invalidate token on device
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

  Future<void> setupForDebug() async {
    await FirebaseAuth.instance.setSettings(
      appVerificationDisabledForTesting: true,
    );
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
        return 'Session expired. Please request a new OTP.';
      case 'network-request-failed':
        return 'Network error. Check your internet connection.';
      default:
        return 'Something went wrong. Please try again. (${e.code})';
    }
  }
}
