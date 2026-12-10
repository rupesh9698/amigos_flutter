/// What users are told after an update, newest first.
///
/// Before a release, add an entry with [after] = the build number on the
/// Play Store now (the part after `+` in pubspec.yaml). Anyone coming from
/// that build or an older one sees it. Translate each line in
/// `lib/l10n/translations.dart`.
const List<({int after, List<String> lines})> kWhatsNew = [
  (
    after: 8,
    lines: [
      'Use Amigos during a call: mute or hang up from the bar at the top',
      'Keep watching a video call in a small window',
      'Make the small call window bigger or smaller',
      'See messages during a call and answer without leaving it',
      'See voice and video calls in the chat',
      'Pull down in Chats to see archived and locked chats',
      'People show with the name in your contacts',
      'Search a phone number to find or invite someone',
      'Photos opened from a notification no longer go missing',
      'See when an update is downloading and when it is ready',
    ],
  ),
];

/// What is new for someone who had build [before].
List<String> whatsNewSince(int before) => [
  for (final entry in kWhatsNew)
    if (entry.after >= before) ...entry.lines,
];
