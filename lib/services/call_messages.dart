import 'dart:async';

/// A message that arrived while a call fills the screen.
class CallMessage {
  final String id;
  final String convId;
  final bool isGroup;

  /// The person, or the group.
  final String title;

  /// In a group, who wrote it; else ''.
  final String sender;
  final String text;

  /// Files on this phone: the (round) photo of the chat, and a small
  /// picture of what was sent.
  final String? avatar;
  final String? picture;

  /// The push it came with: where a tap goes and a reply is sent.
  final Map<String, dynamic> data;

  const CallMessage({
    required this.id,
    required this.convId,
    required this.isGroup,
    required this.title,
    this.sender = '',
    required this.text,
    this.avatar,
    this.picture,
    this.data = const {},
  });
}

/// Hands messages that arrive during a call to the call screen, which shows
/// them at the top (see `CallMessageBanner`).
class CallMessages {
  CallMessages._();

  static final StreamController<CallMessage> _arrivals =
      StreamController<CallMessage>.broadcast();

  static Stream<CallMessage> get arrivals => _arrivals.stream;

  static void add(CallMessage message) => _arrivals.add(message);
}
