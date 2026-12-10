import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/common/animations.dart';
import 'contacts_service.dart';

/// Things to do with a phone number: invite its owner by SMS, dial it,
/// save it.
class Invite {
  Invite._();

  static const String _store =
      'https://play.google.com/store/apps/details?id=com.chat.amigos';

  /// The international number in [query] if the whole of it is a phone
  /// number (a search for someone by number), else null.
  static String? numberIn(String query) {
    final q = query.trim();
    if (!RegExp(r'^\+?[\d\s\-().]{8,22}$').hasMatch(q)) return null;
    final e164 = ContactsService.international(q);
    final digits = (e164 ?? '').length - 1;
    return digits >= 8 && digits <= 15 ? e164 : null;
  }

  /// "+919860860145" as "+91 98608 60145".
  static String pretty(String e164) {
    final india = RegExp(r'^\+91(\d{5})(\d{5})$').firstMatch(e164);
    return india == null ? e164 : '+91 ${india.group(1)} ${india.group(2)}';
  }

  /// Opens the phone's SMS app with the invitation written; the user
  /// sends it.
  static Future<void> sms(BuildContext context, String number) {
    final text =
        "${"Let's chat on Amigos! It's free for private messages and calls. Get it here:".tr}"
        ' $_store';
    // Not Uri(queryParameters:), which writes spaces as "+".
    return _open(
      context,
      Uri.parse('sms:$number?body=${Uri.encodeComponent(text)}'),
    );
  }

  static Future<void> dial(BuildContext context, String number) =>
      _open(context, Uri(scheme: 'tel', path: number));

  /// The phone's own "new contact" page, with the number filled in.
  static Future<void> addToContacts(BuildContext context, String number) async {
    try {
      await FlutterContacts.native.showCreator(
        contact: Contact(phones: [Phone(number: number)]),
      );
    } catch (_) {
      if (context.mounted) _failed(context);
    }
  }

  static Future<void> _open(BuildContext context, Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (context.mounted) _failed(context);
  }

  static void _failed(BuildContext context) =>
      showAppSnack(context, 'No app on this phone can do that'.tr, error: true);
}
