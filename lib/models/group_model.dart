import 'package:cloud_firestore/cloud_firestore.dart';

class GroupModel {
  final String id;
  final String name;
  final String description;
  final String image;
  final String createdBy;
  final DateTime createdAt;
  final List<String> admins;
  final List<String> members;
  final String lastMessage;
  final DateTime? lastMessageTime;
  final String lastMessageSenderId;
  final Map<String, int> unreadCount;
  final int lastMessageClientTs;
  final Map<String, int> delivered;
  final Map<String, int> read;

  /// Admin settings.
  final bool onlyAdminsSend;
  final bool onlyAdminsEdit;
  final bool approveMembers;

  /// Invite link code ("" = no link).
  final String inviteCode;

  /// Pinned message ids (newest first, at most 3).
  final List<String> pinned;

  GroupModel({
    required this.id,
    required this.name,
    required this.description,
    required this.image,
    required this.createdBy,
    required this.createdAt,
    required this.admins,
    required this.members,
    required this.lastMessage,
    this.lastMessageTime,
    required this.lastMessageSenderId,
    required this.unreadCount,
    this.lastMessageClientTs = 0,
    this.delivered = const {},
    this.read = const {},
    this.onlyAdminsSend = false,
    this.onlyAdminsEdit = false,
    this.approveMembers = false,
    this.inviteCode = '',
    this.pinned = const [],
  });

  bool canSend(String uid) =>
      isMember(uid) && (!onlyAdminsSend || isAdmin(uid));
  bool canEditInfo(String uid) =>
      isMember(uid) && (!onlyAdminsEdit || isAdmin(uid));

  bool isAdmin(String uid) => admins.contains(uid);
  bool isMember(String uid) => members.contains(uid);
  int getUnreadCount(String uid) => unreadCount[uid] ?? 0;

  factory GroupModel.fromMap(Map<String, dynamic> map, String id) {
    return GroupModel(
      id: id,
      name: map['name'] ?? '',
      description: map['description'] ?? '',
      image: map['image'] ?? '',
      createdBy: map['createdBy'] ?? '',
      createdAt: map['createdAt'] != null
          ? (map['createdAt'] as Timestamp).toDate()
          : DateTime.now(),
      admins: List<String>.from(map['admins'] ?? []),
      members: List<String>.from(map['members'] ?? []),
      lastMessage: map['lastMessage'] ?? '',
      lastMessageTime: map['lastMessageTime'] != null
          ? (map['lastMessageTime'] as Timestamp).toDate()
          : null,
      lastMessageSenderId: map['lastMessageSenderId'] ?? '',
      unreadCount: _ints(map['unreadCount']),
      lastMessageClientTs: (map['lastMessageClientTs'] as num?)?.toInt() ?? 0,
      delivered: _ints(map['delivered']),
      read: _ints(map['read']),
      onlyAdminsSend: map['onlyAdminsSend'] == true,
      onlyAdminsEdit: map['onlyAdminsEdit'] == true,
      approveMembers: map['approveMembers'] == true,
      inviteCode: (map['inviteCode'] ?? '').toString(),
      pinned: List<String>.from(map['pinned'] ?? const []),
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
      'name': name,
      'description': description,
      'image': image,
      'createdBy': createdBy,
      'createdAt': Timestamp.fromDate(createdAt),
      'admins': admins,
      'members': members,
      'lastMessage': lastMessage,
      'lastMessageTime': lastMessageTime != null
          ? Timestamp.fromDate(lastMessageTime!)
          : null,
      'lastMessageSenderId': lastMessageSenderId,
      'unreadCount': unreadCount,
    };
  }
}
