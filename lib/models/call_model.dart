import 'package:cloud_firestore/cloud_firestore.dart';

enum CallType { voice, video }

enum CallStatus { ringing, accepted, declined, ended, missed }

class CallModel {
  final String id;
  final String callerId;
  final String? receiverId; // null for group calls
  final String? groupId; // set for group calls
  final bool isGroup;
  final CallType type;
  final CallStatus status;
  final String roomName;
  final DateTime createdAt;
  final List<String> receiverIds;

  /// A call link: anyone with the link joins; leaving never ends it.
  final bool isLink;
  final String linkCode;

  /// A phone of the person called has shown the call (it is really
  /// ringing there, not just sent). Apps before 1.5.0 never say so.
  final bool rang;

  CallModel({
    required this.id,
    required this.callerId,
    this.receiverId,
    this.groupId,
    required this.isGroup,
    required this.type,
    required this.status,
    required this.roomName,
    required this.createdAt,
    this.receiverIds = const [],
    this.isLink = false,
    this.linkCode = '',
    this.rang = false,
  });

  factory CallModel.fromMap(Map<String, dynamic> map, String id) {
    return CallModel(
      id: id,
      callerId: map['callerId'] ?? '',
      receiverId: map['receiverId'],
      groupId: map['groupId'],
      isGroup: map['isGroup'] ?? false,
      type: map['type'] == 'video' ? CallType.video : CallType.voice,
      status: CallStatus.values.firstWhere(
        (e) => e.name == (map['status'] ?? 'ringing'),
        orElse: () => CallStatus.ringing,
      ),
      roomName: map['roomName'] ?? '',
      createdAt: map['createdAt'] != null
          ? (map['createdAt'] as Timestamp).toDate()
          : DateTime.now(),
      receiverIds: List<String>.from(map['receiverIds'] ?? []),
      isLink: map['isLink'] == true,
      linkCode: (map['linkCode'] ?? '').toString(),
      rang: map['rangAt'] != null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'callerId': callerId,
      if (receiverId != null) 'receiverId': receiverId,
      if (groupId != null) 'groupId': groupId,
      'isGroup': isGroup,
      'type': type.name,
      'status': status.name,
      'roomName': roomName,
      'createdAt': Timestamp.fromDate(createdAt),
      if (receiverIds.isNotEmpty) 'receiverIds': receiverIds,
    };
  }
}
