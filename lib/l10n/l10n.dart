import 'dart:ui' show PlatformDispatcher;

import 'translations.dart';

/// App language. The English text in the code is the key; Hindi and Marathi
/// come from [kTranslations]. Anything without a translation stays English.
class L10n {
  /// The language in use: `en`, `hi` or `mr`.
  static String lang = 'en';

  /// Choices offered in Settings (`system` follows the phone).
  static const Map<String, String> names = {
    'system': 'Same as phone',
    'en': 'English',
    'hi': 'हिन्दी',
    'mr': 'मराठी',
  };

  /// Switches to [choice] (`system`, `en`, `hi` or `mr`).
  static void use(String choice) {
    final code = choice == 'system'
        ? PlatformDispatcher.instance.locale.languageCode
        : choice;
    lang = (code == 'hi' || code == 'mr') ? code : 'en';
  }

  static String tr(String english) {
    if (lang == 'en') return english;
    final found = kTranslations[english];
    if (found == null) return english;
    return found[lang == 'hi' ? 0 : 1];
  }
}

extension Translated on String {
  /// This text in the app's current language.
  String get tr => L10n.tr(this);
}
