import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_routes.dart';
import '../providers/auth_provider.dart' as ap;
import '../screens/auth/two_step_screen.dart';
import 'accounts_service.dart';
import 'firestore_service.dart';
import 'local_db.dart';
import 'notification_service.dart';
import 'session_service.dart';
import 'two_step_service.dart';

/// What happens right after Firebase has signed someone in (SMS code,
/// instant verification or a saved account): the two-step PIN, taking the
/// account's seat on this phone, then the right first screen.
class SignInFlow {
  SignInFlow._();

  /// Runs the steps and opens the next screen. Returns false (and signs out
  /// again) if the PIN was not given.
  ///
  /// [savedAccount]: an account kept on this phone ("Continue as" / Switch
  /// account). It is only kept once its profile is finished, so it goes
  /// straight to the chats, never to profile setup.
  static Future<bool> finish(
    BuildContext context, {
    bool savedAccount = false,
  }) async {
    final auth = context.read<ap.AuthProvider>();
    // The root screen stays on the login screen until this is done.
    auth.setHoldRouting(true);
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return false;
      if (!await passTwoStep(context)) return false;
      // The seat write is applied on the phone at once; the server copy
      // follows. Never keep the user waiting on it.
      await SessionService.claim(
        uid,
      ).timeout(const Duration(seconds: 8), onTimeout: () {});
      final route = savedAccount ? AppRoutes.main : await routeFor(uid);
      if (route == AppRoutes.main) {
        // On the login screen's "Continue as" from now on, whatever the
        // network does next (a new profile is added once it is finished).
        await AccountsService.instance.rememberLocal();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('restore_offered_$uid', true);
      }
      final nav = context.mounted
          ? Navigator.of(context)
          : NotificationService.navigatorKey.currentState;
      nav?.pushNamedAndRemoveUntil(route, (r) => false);
      return true;
    } finally {
      auth.setHoldRouting(false);
    }
  }

  /// True when there is no PIN, or the right one was given. Otherwise the
  /// user is signed out again.
  static Future<bool> passTwoStep(BuildContext context) async {
    // Taken now: the context may be gone after the awaits below.
    final auth = context.read<ap.AuthProvider>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    bool enabled;
    try {
      enabled = (await TwoStepService.instance.status().timeout(
        const Duration(seconds: 25),
      )).enabled;
    } on FirebaseFunctionsException catch (e) {
      // Not deployed yet: nobody can have set a PIN.
      if (e.code == 'not-found' || e.code == 'unimplemented') return true;
      _offline(messenger);
      await auth.logout();
      return false;
    } catch (_) {
      _offline(messenger);
      await auth.logout();
      return false;
    }
    if (!enabled) return true;
    final nav = context.mounted
        ? Navigator.of(context)
        : NotificationService.navigatorKey.currentState;
    if (nav == null) {
      await auth.logout();
      return false;
    }
    final ok = await nav.push<bool>(
      MaterialPageRoute(builder: (_) => const TwoStepCheckScreen()),
    );
    if (ok == true) return true;
    // Backed out: do not stay signed in without the PIN.
    await auth.logout();
    return false;
  }

  /// The main screen when this phone already has the account (its chats
  /// and a finished profile); otherwise profile setup ("Welcome back" with
  /// the restore offer, or a new profile).
  static Future<String> routeFor(String uid) async {
    try {
      // This phone already holds the account's chats: it was set up here.
      if (File(await LocalDb.pathFor(uid)).existsSync()) return AppRoutes.main;
      final user = await FirestoreService()
          .getUser(uid)
          .timeout(const Duration(seconds: 10));
      if (user != null && user.username.isNotEmpty) return AppRoutes.main;
    } catch (_) {}
    return AppRoutes.information;
  }

  static void _offline(ScaffoldMessengerState? messenger) =>
      messenger?.showSnackBar(
        SnackBar(content: Text('Check your connection and try again.'.tr)),
      );
}
