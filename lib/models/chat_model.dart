import 'package:cloud_firestore/cloud_firestore.dart';

class ChatModel {
  final String id;
  final List<String> participants;
  final String lastMessage; // '' or the end-to-end marker
  final DateTime? lastMessageTime;
  final String lastMessageSenderId;
  final Map<String, int> unreadCount; // {uid: count}
  final List<String> hiddenFor;

  /// Sender-clock timestamp of the last message (for the chat-list tick).
  final int lastMessageClientTs;

  /// "Delivered up to" / "read up to" watermarks per participant.
  final Map<String, int> delivered;
  final Map<String, int> read;

  ChatModel({
    required this.id,
    required this.participants,
    required this.lastMessage,
    this.lastMessageTime,
    required this.lastMessageSenderId,
    required this.unreadCount,
    this.hiddenFor = const [],
    this.lastMessageClientTs = 0,
    this.delivered = const {},
    this.read = const {},
  });

  /// Get the other participant's UID (my own in "Message yourself").
  String otherUserId(String currentUid) {
    return participants.firstWhere(
      (id) => id != currentUid,
      orElse: () => isSelf ? currentUid : '',
    );
  }

  /// "Message yourself": a chat whose only participant is me.
  bool get isSelf {
    final ids = id.split('_');
    return ids.length == 2 && ids[0] == ids[1];
  }

  /// Unread count for a specific user
  int getUnreadCount(String uid) => unreadCount[uid] ?? 0;

  factory ChatModel.fromMap(Map<String, dynamic> map, String id) {
    return ChatModel(
      id: id,
      participants: List<String>.from(map['participants'] ?? []),
      lastMessage: map['lastMessage'] ?? '',
      lastMessageTime: map['lastMessageTime'] != null
          ? (map['lastMessageTime'] as Timestamp).toDate()
          : null,
      lastMessageSenderId: map['lastMessageSenderId'] ?? '',
      unreadCount: _ints(map['unreadCount']),
      hiddenFor: List<String>.from(map['hiddenFor'] ?? []),
      lastMessageClientTs: (map['lastMessageClientTs'] as num?)?.toInt() ?? 0,
      delivered: _ints(map['delivered']),
      read: _ints(map['read']),
    );
  }

  static Map<String, int> _ints(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final e in raw.entries)
        if (e.value is num) e.key.toString(): (e.value as num).toInt(),
    };
  }

  Map<String, dynamic> toMap() {
    return {
      'participants': participants,
      'lastMessage': lastMessage,
      'lastMessageTime': lastMessageTime != null
          ? Timestamp.fromDate(lastMessageTime!)
          : null,
      'lastMessageSenderId': lastMessageSenderId,
      'unreadCount': unreadCount,
      'hiddenFor': hiddenFor,
    };
  }
}
