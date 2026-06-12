import 'package:cloud_firestore/cloud_firestore.dart';

class NotificationModel {
  final String id;
  final String
  type; // like, comment, friendRequest, friendRequestAccepted, message, newPost
  final String fromUserId;
  final String? postId;
  final String message;
  final bool read;
  final DateTime createdAt;

  NotificationModel({
    required this.id,
    required this.type,
    required this.fromUserId,
    this.postId,
    required this.message,
    required this.read,
    required this.createdAt,
  });

  factory NotificationModel.fromMap(Map<String, dynamic> map, String id) {
    return NotificationModel(
      id: id,
      type: map['type'] ?? '',
      fromUserId: map['fromUserId'] ?? '',
      postId: map['postId'],
      message: map['message'] ?? '',
      read: map['read'] ?? false,
      createdAt: map['createdAt'] != null
          ? (map['createdAt'] as Timestamp).toDate()
          : DateTime.now(),
    );
  }
}
