import 'package:cloud_firestore/cloud_firestore.dart';

enum MessageType { text, image, gif, sticker, video }

class MessageModel {
  final String id;
  final String senderId;
  final String content;
  final MessageType type;
  final String? imageUrl;
  final String? thumbnailUrl;
  final DateTime timestamp;
  final bool isRead;

  // ── Reply fields ───────────────────────────────────────────────────────────
  final String? replyToId;
  final String? replyToContent; // encrypted — same key as chat
  final String? replyToSenderId;
  final MessageType? replyToType;

  MessageModel({
    required this.id,
    required this.senderId,
    required this.content,
    required this.type,
    this.imageUrl,
    this.thumbnailUrl,
    required this.timestamp,
    this.isRead = false,
    this.replyToId,
    this.replyToContent,
    this.replyToSenderId,
    this.replyToType,
  });

  bool get hasReply => replyToId != null && replyToContent != null;

  factory MessageModel.fromMap(Map<String, dynamic> map, String id) {
    return MessageModel(
      id: id,
      senderId: map['senderId'] ?? '',
      content: map['content'] ?? '',
      type: MessageType.values.firstWhere(
        (e) => e.name == (map['type'] ?? 'text'),
        orElse: () => MessageType.text,
      ),
      imageUrl: map['imageUrl'],
      thumbnailUrl: map['thumbnailUrl'],
      timestamp: map['timestamp'] != null
          ? (map['timestamp'] as Timestamp).toDate()
          : DateTime.now(),
      isRead: map['isRead'] ?? false,
      replyToId: map['replyToId'],
      replyToContent: map['replyToContent'],
      replyToSenderId: map['replyToSenderId'],
      replyToType: map['replyToType'] != null
          ? MessageType.values.firstWhere(
              (e) => e.name == map['replyToType'],
              orElse: () => MessageType.text,
            )
          : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'senderId': senderId,
      'content': content,
      'type': type.name,
      if (imageUrl != null) 'imageUrl': imageUrl,
      if (thumbnailUrl != null) 'thumbnailUrl': thumbnailUrl,
      'timestamp': Timestamp.fromDate(timestamp),
      'isRead': isRead,
      if (replyToId != null) 'replyToId': replyToId,
      if (replyToContent != null) 'replyToContent': replyToContent,
      if (replyToSenderId != null) 'replyToSenderId': replyToSenderId,
      if (replyToType != null) 'replyToType': replyToType!.name,
    };
  }
}
