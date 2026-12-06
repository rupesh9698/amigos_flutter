import 'package:cloud_firestore/cloud_firestore.dart';

import 'user_model.dart';

enum FriendRequestStatus { pending, accepted, rejected }

class FriendRequestModel {
  final String id;
  final String senderId;
  final String receiverId;
  final FriendRequestStatus status;
  final DateTime timestamp;

  /// The sender's name, username and photo as they were when the request was
  /// sent (empty on requests from older app versions).
  final String senderName;
  final String senderUsername;
  final String senderPhoto;

  FriendRequestModel({
    required this.id,
    required this.senderId,
    required this.receiverId,
    required this.status,
    required this.timestamp,
    this.senderName = '',
    this.senderUsername = '',
    this.senderPhoto = '',
  });

  /// A stand-in profile built from the copy on the request, shown until the
  /// sender's real profile has been read. Null when the request has none.
  UserModel? get senderPreview => senderName.isEmpty
      ? null
      : UserModel(
          uid: senderId,
          name: senderName,
          username: senderUsername,
          profilePic: senderPhoto,
          createdAt: timestamp,
        );

  factory FriendRequestModel.fromMap(Map<String, dynamic> map, String id) {
    return FriendRequestModel(
      id: id,
      senderId: map['senderId'] ?? '',
      receiverId: map['receiverId'] ?? '',
      status: FriendRequestStatus.values.firstWhere(
        (e) => e.name == (map['status'] ?? 'pending'),
        orElse: () => FriendRequestStatus.pending,
      ),
      timestamp: map['timestamp'] != null
          ? (map['timestamp'] as Timestamp).toDate()
          : DateTime.now(),
      senderName: (map['senderName'] ?? '').toString(),
      senderUsername: (map['senderUsername'] ?? '').toString(),
      senderPhoto: (map['senderPhoto'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'senderId': senderId,
      'receiverId': receiverId,
      'status': status.name,
      'timestamp': Timestamp.fromDate(timestamp),
      if (senderName.isNotEmpty) 'senderName': senderName,
      if (senderUsername.isNotEmpty) 'senderUsername': senderUsername,
      if (senderPhoto.isNotEmpty) 'senderPhoto': senderPhoto,
    };
  }
}
