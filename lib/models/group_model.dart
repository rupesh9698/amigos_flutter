import '../services/secure_media.dart';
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

  /// People who left or were removed (and were not added back). They keep
  /// the chat, read-only, like WhatsApp.
  final List<String> pastMembers;

  /// Who joined, left or was removed, oldest first: the banners in the chat.
  final List<GroupEvent> events;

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
    this.pastMembers = const [],
    this.events = const [],
  });

  bool isPastMember(String uid) =>
      !members.contains(uid) && pastMembers.contains(uid);

  /// When [uid] last left or was removed (null while a member).
  GroupEvent? exitOf(String uid) {
    if (members.contains(uid)) return null;
    for (final e in events.reversed) {
      if (e.uid == uid && e.isExit) return e;
    }
    return null;
  }

  /// When the group last had something for [uid] (ms): a message while
  /// they are in it, or a join / leave they may see.
  int lastActivityFor(String uid) {
    final seen = eventsFor(uid);
    final event = seen.isEmpty ? 0 : seen.last.at;
    if (!isMember(uid)) return event;
    final message = lastMessage.isEmpty
        ? 0
        : (lastMessageTime?.millisecondsSinceEpoch ?? 0);
    return message > event ? message : event;
  }

  /// The events [uid] may see: all of them for a member; for someone who
  /// left, only up to the moment they left. Becoming an admin is told only
  /// to the person it happened to, like WhatsApp.
  List<GroupEvent> eventsFor(String uid) {
    final exit = exitOf(uid);
    return [
      for (final e in events)
        if ((exit == null || e.at <= exit.at) &&
            (!e.isAdminChange || e.uid == uid))
          e,
    ];
  }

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
      image: SecureMedia.readPhoto(map),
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
      pastMembers: List<String>.from(map['pastMembers'] ?? const []),
      events: GroupEvent.listFrom([
        ...?(map['events'] is List ? map['events'] as List : null),
        // In a list of their own: apps before 1.5.1 would show these as
        // "added".
        ...?(map['adminEvents'] is List ? map['adminEvents'] as List : null),
      ]),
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
      ...SecureMedia.photoFields(image, oldField: 'image', isNew: true),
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

/// Something that happened to the member list, shown as a banner in the
/// chat ("Asha left", "You removed Ravi").
class GroupEvent {
  /// 'created', 'added', 'joined' (invite link), 'left', 'removed',
  /// 'admin' or 'unadmin' (made / no longer an admin).
  final String type;

  /// Who joined / left / was removed.
  final String uid;

  /// Who did it ('' for joined / left).
  final String by;

  /// When, in ms since epoch.
  final int at;

  const GroupEvent({
    required this.type,
    required this.uid,
    this.by = '',
    required this.at,
  });

  bool get isExit => type == 'left' || type == 'removed';
  bool get isAdminChange => type == 'admin' || type == 'unadmin';

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(at);

  Map<String, dynamic> toMap() => {'t': type, 'u': uid, 'by': by, 'at': at};

  static List<GroupEvent> listFrom(Object? raw) {
    if (raw is! List) return const [];
    final out = <GroupEvent>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final type = e['t'], uid = e['u'], at = e['at'];
      if (type is! String || uid is! String || at is! num) continue;
      out.add(
        GroupEvent(
          type: type,
          uid: uid,
          by: e['by'] is String ? e['by'] as String : '',
          at: at.toInt(),
        ),
      );
    }
    // Same moment (a new group): "created" before "added".
    out.sort((a, b) {
      final byTime = a.at.compareTo(b.at);
      if (byTime != 0) return byTime;
      return (a.type == 'created' ? 0 : 1) - (b.type == 'created' ? 0 : 1);
    });
    return out;
  }
}
