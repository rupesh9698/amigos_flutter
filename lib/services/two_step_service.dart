import 'package:cloud_functions/cloud_functions.dart';

/// Two-step verification: a 6-digit PIN asked when the account signs in on
/// a new phone. The PIN is checked by the `twoStep` function; its hash never
/// reaches any phone.
class TwoStepService {
  TwoStepService._();
  static final TwoStepService instance = TwoStepService._();

  final HttpsCallable _fn = FirebaseFunctions.instance.httpsCallable(
    'twoStep',
    options: HttpsCallableOptions(timeout: const Duration(seconds: 20)),
  );

  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    final result = await _fn.call<Map<String, dynamic>>(data);
    return Map<String, dynamic>.from(result.data as Map);
  }

  /// Whether a PIN is set; `resetAt` (ms) when a forgotten PIN can go;
  /// the recovery email (masked) and whether its link was opened.
  Future<
    ({
      bool enabled,
      DateTime? resetAt,
      bool canReset,
      String? email,
      bool emailVerified,
    })
  >
  status() async {
    final r = await _call({'action': 'status'});
    final at = r['resetAt'];
    return (
      enabled: r['enabled'] == true,
      resetAt: at is num
          ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
          : null,
      canReset: r['canReset'] == true,
      email: r['email'] as String?,
      emailVerified: r['emailVerified'] == true,
    );
  }

  /// Sets (or replaces) the recovery email; needs the PIN. The server
  /// emails the verification link. False if the PIN was wrong. Throws
  /// [RecoveryEmailTaken] if another account already uses the address, or
  /// [RecoveryEmailNotSent] if the email could not be sent.
  Future<bool> setEmail(String pin, String email) async {
    try {
      final r = await _call({'action': 'setEmail', 'pin': pin, 'email': email});
      return r['ok'] == true;
    } on FirebaseFunctionsException catch (e) {
      throw _emailError(e);
    }
  }

  static Object _emailError(FirebaseFunctionsException e) => switch (e.code) {
    'already-exists' => const RecoveryEmailTaken(),
    'unavailable' => const RecoveryEmailNotSent(),
    'resource-exhausted' => const TwoStepLocked(null),
    _ => e,
  };

  /// Sends the verification link for the saved recovery email again.
  Future<void> resendEmailLink() async {
    try {
      await _call({'action': 'resendEmail'});
    } on FirebaseFunctionsException catch (e) {
      throw _emailError(e);
    }
  }

  Future<bool> removeEmail(String pin) async {
    final r = await _call({'action': 'removeEmail', 'pin': pin});
    return r['ok'] == true;
  }

  /// Forgot PIN, by email: a fresh link goes to the recovery email. Returns
  /// the masked address, or null if there is no PIN any more.
  Future<String?> recoverStart() async {
    try {
      final r = await _call({'action': 'recoverStart'});
      if (r['enabled'] != true) return null;
      return r['email'] as String?;
    } on FirebaseFunctionsException catch (e) {
      throw _emailError(e);
    }
  }

  /// True once the emailed link has been opened: the PIN is gone. Throws
  /// [RecoveryExpired] if the link is more than an hour old.
  Future<bool> recoverFinish() async {
    try {
      final r = await _call({'action': 'recoverFinish'});
      return r['removed'] == true;
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'deadline-exceeded') throw const RecoveryExpired();
      rethrow;
    }
  }

  /// True when [pin] is right. Throws [TwoStepLocked] after too many tries.
  Future<bool> verify(String pin) async {
    try {
      final r = await _call({'action': 'verify', 'pin': pin});
      return r['ok'] == true;
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'resource-exhausted') {
        final until = (e.details is Map)
            ? (e.details as Map)['lockedUntil']
            : null;
        throw TwoStepLocked(
          until is num
              ? DateTime.fromMillisecondsSinceEpoch(until.toInt())
              : null,
        );
      }
      rethrow;
    }
  }

  /// Sets (or changes, with [oldPin]) the PIN.
  Future<bool> set(String newPin, {String oldPin = ''}) async {
    final r = await _call({'action': 'set', 'newPin': newPin, 'pin': oldPin});
    return r['ok'] == true;
  }

  Future<bool> disable(String pin) async {
    final r = await _call({'action': 'disable', 'pin': pin});
    return r['ok'] == true;
  }

  /// Starts (or, once seven days have passed, completes) removing a
  /// forgotten PIN. Returns null once removed, else when it can be removed.
  Future<DateTime?> forgot() async {
    final r = await _call({'action': 'forgot'});
    if (r['enabled'] != true) return null;
    final at = r['resetAt'];
    return at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : null;
  }
}

class TwoStepLocked implements Exception {
  final DateTime? until;
  const TwoStepLocked(this.until);
}

class RecoveryEmailTaken implements Exception {
  const RecoveryEmailTaken();
}

class RecoveryExpired implements Exception {
  const RecoveryExpired();
}

class RecoveryEmailNotSent implements Exception {
  const RecoveryEmailNotSent();
}
