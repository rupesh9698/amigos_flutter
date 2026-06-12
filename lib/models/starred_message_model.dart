import 'package:cloud_firestore/cloud_firestore.dart';
import 'message_model.dart';

class StarredMessageModel {
  final String id;
  final String chatId;
  final String messageId;
  final String content; // encrypted
  final MessageType type;
  final String? imageUrl;
  final String senderId;
  final bool isGroup;
  final String chatName; // user name or group name for display
  final DateTime originalTimestamp;
  final DateTime starredAt;

  StarredMessageModel({
    required this.id,
    required this.chatId,
    required this.messageId,
    required this.content,
    required this.type,
    this.imageUrl,
    required this.senderId,
    required this.isGroup,
    required this.chatName,
    required this.originalTimestamp,
    required this.starredAt,
  });

  factory StarredMessageModel.fromMap(Map<String, dynamic> map, String id) {
    return StarredMessageModel(
      id: id,
      chatId: map['chatId'] ?? '',
      messageId: map['messageId'] ?? '',
      content: map['content'] ?? '',
      type: MessageType.values.firstWhere(
        (e) => e.name == (map['type'] ?? 'text'),
        orElse: () => MessageType.text,
      ),
      imageUrl: map['imageUrl'],
      senderId: map['senderId'] ?? '',
      isGroup: map['isGroup'] ?? false,
      chatName: map['chatName'] ?? '',
      originalTimestamp: map['originalTimestamp'] != null
          ? (map['originalTimestamp'] as Timestamp).toDate()
          : DateTime.now(),
      starredAt: map['starredAt'] != null
          ? (map['starredAt'] as Timestamp).toDate()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'chatId': chatId,
      'messageId': messageId,
      'content': content,
      'type': type.name,
      if (imageUrl != null) 'imageUrl': imageUrl,
      'senderId': senderId,
      'isGroup': isGroup,
      'chatName': chatName,
      'originalTimestamp': Timestamp.fromDate(originalTimestamp),
      'starredAt': Timestamp.fromDate(starredAt),
    };
  }
}
