import 'live_query.dart';
import 'secure_media.dart';
import 'app_settings.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';
import '../models/friend_request_model.dart';
import '../models/user_model.dart';
import '../models/chat_model.dart';
import '../models/group_model.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models/notification_model.dart';
import 'chat_repository.dart';
import 'notification_service.dart';
import 'user_cache.dart';

class FirestoreService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  FirebaseFirestore get db => _db;

  // ─── Users ────────────────────────────────────────────────────────────────

  /// Served from [UserCache] — one read per user instead of one per row.
  Future<UserModel?> getUser(String uid) => UserCache.instance.get(uid);

  /// Stream a user document (live updates)
  Stream<UserModel?> streamUser(String uid) {
    return _db.collection('users').doc(uid).live().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      final user = UserModel.fromMap(snap.data()!, uid);
      UserCache.instance.put(user);
      return user;
    });
  }

  /// Update profile picture URL
  Future<void> updateProfilePicture(String uid, String url) async {
    await _db
        .collection('users')
        .doc(uid)
        .update(SecureMedia.photoFields(url, oldField: 'profilePic'));
  }

  /// Update online status
  Future<void> setOnlineStatus(String uid, bool isOnline) async {
    // Privacy → "Last seen and online" off: publish nothing at all.
    if (!AppSettings.instance.showLastSeen) return;
    try {
      await _db.collection('users').doc(uid).update({
        'online': isOnline,
        'lastSeen': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // signed out / offline / document not created yet
    }
  }

  /// Update FCM token for push notifications
  Future<void> updateFcmToken(String uid, String token) async {
    await _db.collection('users').doc(uid).set({
      'fcmToken': token,
      'platform': defaultTargetPlatform.name,
    }, SetOptions(merge: true));
  }

  /// Get all users except current user (for Users fragment)
  Stream<List<UserModel>> streamAllUsers(String currentUid) {
    return _db
        .collection('users')
        .where('profileComplete', isEqualTo: true)
        .live()
        .map(
          (snap) => snap.docs.where((doc) => doc.id != currentUid).map((doc) {
            final user = UserModel.fromMap(doc.data(), doc.id);
            UserCache.instance.put(user);
            return user;
          }).toList(),
        );
  }

  // ─── Friend Requests ──────────────────────────────────────────────────────

  // Document ID convention: senderId_receiverId — makes lookups O(1)
  String _requestId(String senderId, String receiverId) =>
      '${senderId}_$receiverId';

  /// Send a friend request
  Future<void> sendFriendRequest({
    required String senderId,
    required String receiverId,
  }) async {
    // Not while either of us has blocked the other (the server checks too).
    if (AppSettings.instance.blocked.contains(receiverId)) {
      throw const FriendRequestBlocked(byMe: true);
    }
    final them = await _db.collection('users').doc(receiverId).get();
    final theirBlocked = List<String>.from(them.data()?['blocked'] ?? const []);
    if (theirBlocked.contains(senderId)) {
      throw const FriendRequestBlocked(byMe: false);
    }
    final id = _requestId(senderId, receiverId);
    final batch = _db.batch();

    // Who is asking, copied onto the request: the receiver's list can show
    // it straight away, without waiting for a separate profile read (which,
    // opened from a notification on a cold start, may not get through).
    final me = await UserCache.instance.get(senderId).catchError((_) => null);

    // Create the friend request
    batch.set(_db.collection('friendRequests').doc(id), {
      'senderId': senderId,
      'receiverId': receiverId,
      'status': 'pending',
      'timestamp': FieldValue.serverTimestamp(),
      if (me != null) ...{
        'senderName': me.name,
        'senderUsername': me.username,
        // A photo shown to friends only stays hidden: they are not one yet.
        if (!me.photoFriendsOnly) 'senderPhoto': me.profilePic,
      },
    });

    // Create notification for the receiver
    final notifRef = _db
        .collection('notifications')
        .doc(receiverId)
        .collection('list')
        .doc();
    batch.set(notifRef, {
      'type': 'friendRequest',
      'fromUserId': senderId,
      'message': 'sent you a friend request',
      'read': false,
      'createdAt': FieldValue.serverTimestamp(),
    });

    await batch.commit();
  }

  /// Cancel a sent friend request
  Future<void> cancelFriendRequest({
    required String senderId,
    required String receiverId,
  }) async {
    final id = _requestId(senderId, receiverId);
    await _db.collection('friendRequests').doc(id).delete();
  }

  /// Accept a received friend request
  Future<void> acceptFriendRequest({
    required String senderId,
    required String receiverId,
  }) async {
    NotificationService.instance.clearFriendRequest(senderId).ignore();
    final batch = _db.batch();

    // Update request status
    final requestId = _requestId(senderId, receiverId);
    batch.update(_db.collection('friendRequests').doc(requestId), {
      'status': 'accepted',
    });

    // Add each user to the other's friends list
    batch.set(
      _db
          .collection('friends')
          .doc(receiverId)
          .collection('list')
          .doc(senderId),
      {'since': FieldValue.serverTimestamp()},
    );
    batch.set(
      _db
          .collection('friends')
          .doc(senderId)
          .collection('list')
          .doc(receiverId),
      {'since': FieldValue.serverTimestamp()},
    );

    final chatId = getChatId(senderId, receiverId);
    final chatRef = _db.collection('chats').doc(chatId);
    // Friends again after an unfriend: the chat and its messages are still
    // there, so keep its last message (blanking it showed "Say hello" in
    // the chat list over a whole conversation).
    var chatExists = false;
    try {
      chatExists = (await chatRef.get()).exists;
    } catch (_) {}
    batch.set(chatRef, {
      'participants': [senderId, receiverId],
      if (!chatExists) ...{
        'lastMessage': '',
        'lastMessageTime': Timestamp.now(),
        'lastMessageSenderId': '',
        'unreadCount': {senderId: 0, receiverId: 0},
      },
    }, SetOptions(merge: true));

    // Notify the original sender that their request was accepted
    final notifRef = _db
        .collection('notifications')
        .doc(senderId)
        .collection('list')
        .doc();
    batch.set(notifRef, {
      'type': 'friendRequestAccepted',
      'fromUserId': receiverId,
      'message': 'accepted your friend request',
      'read': false,
      'createdAt': FieldValue.serverTimestamp(),
    });

    await batch.commit();
  }

  /// Reject a received friend request
  Future<void> rejectFriendRequest({
    required String senderId,
    required String receiverId,
  }) async {
    NotificationService.instance.clearFriendRequest(senderId).ignore();
    final id = _requestId(senderId, receiverId);
    await _db.collection('friendRequests').doc(id).delete();
  }

  /// Stream all pending requests received by a user
  Stream<List<FriendRequestModel>> streamReceivedRequests(String userId) {
    return _db
        .collection('friendRequests')
        .where('receiverId', isEqualTo: userId)
        .where('status', isEqualTo: 'pending')
        .orderBy('timestamp', descending: true)
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => FriendRequestModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Stream the friend request status between two specific users.
  /// Returns null if no request exists.
  Stream<FriendRequestModel?> streamRequestBetween({
    required String userA,
    required String userB,
  }) {
    final idAB = _requestId(userA, userB);
    final idBA = _requestId(userB, userA);

    // Query only the 2 specific documents by ID — no full collection scan
    return _db
        .collection('friendRequests')
        .where(FieldPath.documentId, whereIn: [idAB, idBA])
        .live()
        .map((snap) {
          if (snap.docs.isEmpty) return null;
          final doc = snap.docs.first;
          return FriendRequestModel.fromMap(doc.data(), doc.id);
        });
  }

  // ─── Friends ──────────────────────────────────────────────────────────────

  /// Check if two users are friends (one-time read)
  Future<bool> areFriends(String userA, String userB) async {
    final doc = await _db
        .collection('friends')
        .doc(userA)
        .collection('list')
        .doc(userB)
        .get();
    return doc.exists;
  }

  /// Stream list of friend UIDs for a user
  Stream<List<String>> streamFriendIds(String userId) {
    return _db
        .collection('friends')
        .doc(userId)
        .collection('list')
        .live()
        .map((snap) => snap.docs.map((doc) => doc.id).toList());
  }

  /// Friends as a live list, as they become known: at once everyone this
  /// phone has saved, then everyone from the server. (Waiting for every
  /// profile from the server first left lists empty for up to a minute on a
  /// cold start, e.g. "Share → Amigos" said "No chats found".)
  ///
  /// Early lists can be incomplete: for a one-off complete list use
  /// [getFriends].
  Stream<List<UserModel>> streamFriends(String userId) =>
      streamFriendIds(userId).switchMap(_friendsFor);

  Stream<List<UserModel>> _friendsFor(List<String> ids) async* {
    if (ids.isEmpty) {
      yield <UserModel>[];
      return;
    }
    final cache = UserCache.instance;
    final saved = await Future.wait(ids.map(cache.saved));
    final known = <String, UserModel>{for (final u in saved.nonNulls) u.uid: u};
    List<UserModel> inOrder() => [for (final id in ids) ?known[id]];
    if (known.isNotEmpty) yield inOrder();
    if (known.length == ids.length && ids.every(cache.isFresh)) return;
    final fresh = await Future.wait(ids.map(getUser));
    for (final u in fresh) {
      if (u != null) known[u.uid] = u;
    }
    yield inOrder();
  }

  /// Every friend, once (for pickers that read the list a single time).
  Future<List<UserModel>> getFriends(String userId) async {
    final ids = await streamFriendIds(userId).first;
    final users = await Future.wait(ids.map(getUser));
    return users.whereType<UserModel>().toList();
  }

  /// Stream all pending requests sent by a user
  Stream<List<FriendRequestModel>> streamSentRequests(String userId) {
    return _db
        .collection('friendRequests')
        .where('senderId', isEqualTo: userId)
        .where('status', isEqualTo: 'pending')
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => FriendRequestModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Block [other]: like "Remove friend" (the chat and its history stay on
  /// both phones and in both chat lists) and, on top of that, neither can
  /// send the other a friend request, message or call, and they no longer
  /// see my photo, online status, last seen or stories. Unblocking does not
  /// make us friends again.
  Future<void> block({required String me, required String other}) async {
    // First, so the server refuses their requests from this moment.
    await AppSettings.instance.setBlocked(other, true);
    await unfriend(userA: me, userB: other);
  }

  Future<void> unblock(String other) =>
      AppSettings.instance.setBlocked(other, false);

  /// Remove a friend (unfriend)
  Future<void> unfriend({required String userA, required String userB}) async {
    final batch = _db.batch();

    // Remove from each other's friends list
    batch.delete(
      _db.collection('friends').doc(userA).collection('list').doc(userB),
    );
    batch.delete(
      _db.collection('friends').doc(userB).collection('list').doc(userA),
    );

    // The chat and its history stay on both phones (and in both chat
    // lists); without the friendship nothing new can be sent or called
    // (the server rules check it).

    // Clean up friend request docs (both directions, ignore if missing)
    final idAB = _requestId(userA, userB);
    final idBA = _requestId(userB, userA);
    batch.delete(_db.collection('friendRequests').doc(idAB));
    batch.delete(_db.collection('friendRequests').doc(idBA));

    await batch.commit();
  }

  // ─── Chats ────────────────────────────────────────────────────────────────

  /// Deterministic chat ID derived from both UIDs (alphabetically sorted)
  String getChatId(String uid1, String uid2) {
    final sorted = [uid1, uid2]..sort();
    return '${sorted[0]}_${sorted[1]}';
  }

  /// Stream all chats for a user, ordered by most recent
  Stream<List<ChatModel>> streamUserChats(String userId) {
    return _db
        .collection('chats')
        .where('participants', arrayContains: userId)
        .orderBy('lastMessageTime', descending: true)
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => ChatModel.fromMap(doc.data(), doc.id))
              .where((chat) => !chat.hiddenFor.contains(userId))
              .toList(),
        );
  }

  /// Reset unread count when user opens a chat
  Future<void> markChatAsRead({
    required String chatId,
    required String userId,
  }) async {
    try {
      await _db.collection('chats').doc(chatId).update({
        'unreadCount.$userId': 0,
      });
    } catch (_) {
      // Chat document may not exist yet (no messages sent)
    }
  }

  /// Delete chat from current user's list only (not the other user's)
  Future<void> deleteChatForUser({
    required String chatId,
    required String userId,
  }) async {
    // The history lives on this phone: removing the chat clears it here.
    // First: offline the write below waits, and a history left behind came
    // back with the next backup.
    await ChatRepository.instance.clearConversation(chatId);
    await _db.collection('chats').doc(chatId).update({
      'hiddenFor': FieldValue.arrayUnion([userId]),
      'unreadCount.$userId': 0,
    });
  }

  // ─── Groups ───────────────────────────────────────────────────────────────

  /// Derive a deterministic AES key for a group using group ID
  String getGroupEncryptionKey(String groupId) {
    // Use first 32 chars — same approach as 1-to-1 chats
    final input = '${groupId}_amigos_group_e2e';
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return base64.encode(digest.bytes).substring(0, 32);
  }

  /// Create a new group
  Future<String> createGroup({
    required String creatorUid,
    required String name,
    required String description,
    required String imageUrl,
    required List<String> memberUids,
  }) async {
    final allMembers = {creatorUid, ...memberUids}.toList();

    // Initial unread count map — all zeros
    final unreadCount = {for (final uid in allMembers) uid: 0};

    final docRef = await _db.collection('groups').add({
      'name': name.trim(),
      'description': description.trim(),
      ...SecureMedia.photoFields(imageUrl, oldField: 'image', isNew: true),
      'createdBy': creatorUid,
      'createdAt': FieldValue.serverTimestamp(),
      'admins': [creatorUid],
      'members': allMembers,
      'lastMessage': '',
      'lastMessageTime': Timestamp.now(),
      'lastMessageSenderId': '',
      'unreadCount': unreadCount,
      // "Test created this group", then "Test added Vijaya" for each.
      'events': [
        _groupEvent('created', creatorUid, creatorUid),
        for (final uid in allMembers)
          if (uid != creatorUid) _groupEvent('added', uid, creatorUid),
      ],
    });

    return docRef.id;
  }

  /// Stream all groups the user is a member of
  Stream<List<GroupModel>> streamUserGroups(String userId) {
    return _db
        .collection('groups')
        .where('members', arrayContains: userId)
        .orderBy('lastMessageTime', descending: true)
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => GroupModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Stream a single group document
  Stream<GroupModel?> streamGroup(String groupId) {
    return _db.collection('groups').doc(groupId).live().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return GroupModel.fromMap(snap.data()!, snap.id);
    });
  }

  /// Mark group chat as read
  Future<void> markGroupAsRead({
    required String groupId,
    required String userId,
  }) async {
    try {
      await _db.collection('groups').doc(groupId).update({
        'unreadCount.$userId': 0,
      });
    } catch (_) {}
  }

  /// Get a group document once
  Future<GroupModel?> getGroup(String groupId) async {
    final doc = await _db.collection('groups').doc(groupId).get();
    if (!doc.exists || doc.data() == null) return null;
    return GroupModel.fromMap(doc.data()!, doc.id);
  }

  /// Update group details (name, description, image)
  Future<void> updateGroup({
    required String groupId,
    String? name,
    String? description,
    String? imageUrl,
  }) async {
    final updates = <String, dynamic>{};
    if (name != null) updates['name'] = name.trim();
    if (description != null) updates['description'] = description.trim();
    if (imageUrl != null) {
      updates.addAll(SecureMedia.photoFields(imageUrl, oldField: 'image'));
    }
    await _db.collection('groups').doc(groupId).update(updates);
  }

  /// A member-list banner ("Asha left") for the group's `events`.
  static Map<String, dynamic> _groupEvent(String type, String uid, String by) =>
      GroupEvent(
        type: type,
        uid: uid,
        by: by,
        at: DateTime.now().millisecondsSinceEpoch,
      ).toMap();

  static String get _myUid => FirebaseAuth.instance.currentUser?.uid ?? '';

  /// Add members to a group (also brings back people who had left).
  Future<void> addGroupMembers({
    required String groupId,
    required List<String> newMemberUids,
  }) async {
    final by = _myUid;
    final updates = <String, dynamic>{
      'members': FieldValue.arrayUnion(newMemberUids),
      'pastMembers': FieldValue.arrayRemove(newMemberUids),
      'events': FieldValue.arrayUnion([
        for (final uid in newMemberUids) _groupEvent('added', uid, by),
      ]),
    };
    // Initialize unread count for new members
    for (final uid in newMemberUids) {
      updates['unreadCount.$uid'] = 0;
    }
    await _db.collection('groups').doc(groupId).update(updates);
  }

  /// An admin removes someone. They keep the chat (read-only) and get
  /// nothing new: no messages, notifications or calls.
  Future<void> removeGroupMember({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'members': FieldValue.arrayRemove([memberUid]),
      'admins': FieldValue.arrayRemove([memberUid]),
      'pastMembers': FieldValue.arrayUnion([memberUid]),
      'events': FieldValue.arrayUnion([
        _groupEvent('removed', memberUid, _myUid),
      ]),
      'unreadCount.$memberUid': FieldValue.delete(),
    });
  }

  /// Make a member admin
  Future<void> makeGroupAdmin({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'admins': FieldValue.arrayUnion([memberUid]),
      'adminEvents': FieldValue.arrayUnion([
        _groupEvent('admin', memberUid, _myUid),
      ]),
    });
  }

  /// Remove admin role from a member
  Future<void> removeGroupAdmin({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'admins': FieldValue.arrayRemove([memberUid]),
      'adminEvents': FieldValue.arrayUnion([
        _groupEvent('unadmin', memberUid, _myUid),
      ]),
    });
  }

  /// Delete entire group
  Future<void> deleteGroup(String groupId) async {
    // Messages first: they can only be read (to find them) while the group
    // still exists. Not fatal: the group goes either way.
    try {
      await _deleteGroupMessages(groupId).timeout(const Duration(seconds: 20));
    } catch (e) {
      debugPrint('group messages not cleared: $e');
    }
    await _db.collection('groups').doc(groupId).delete();
    try {
      await ChatRepository.instance.clearConversation(groupId);
    } catch (_) {}
  }

  Future<void> _deleteGroupMessages(String groupId) async {
    const batchSize = 100;
    final ref = _db.collection('groupMessages').doc(groupId).collection('msgs');
    while (true) {
      final snap = await ref.limit(batchSize).get();
      if (snap.docs.isEmpty) break;
      final batch = _db.batch();
      for (final doc in snap.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
      if (snap.docs.length < batchSize) break;
    }
  }

  /// Leave a group. The chat stays on this phone, read-only (like
  /// WhatsApp); nothing new arrives. The only admin names [newAdmin] first
  /// (the app asks), unless nobody else is left.
  Future<void> leaveGroup({
    required GroupModel group,
    required String userId,
    String? newAdmin,
  }) async {
    final updates = <String, dynamic>{
      'members': FieldValue.arrayRemove([userId]),
      'pastMembers': FieldValue.arrayUnion([userId]),
      'events': FieldValue.arrayUnion([_groupEvent('left', userId, '')]),
      'unreadCount.$userId': FieldValue.delete(),
    };
    if (group.isAdmin(userId)) {
      // One write: the new admin is in before this one is out.
      updates['admins'] = [
        for (final a in group.admins)
          if (a != userId) a,
        if (newAdmin != null && !group.admins.contains(newAdmin)) newAdmin,
      ];
      if (newAdmin != null && !group.admins.contains(newAdmin)) {
        updates['adminEvents'] = FieldValue.arrayUnion([
          _groupEvent('admin', newAdmin, userId),
        ]);
      }
    }
    await _db.collection('groups').doc(group.id).update(updates);
    try {
      await NotificationService.instance.clearConversationNotifications(
        group.id,
      );
    } catch (_) {}
  }

  /// Groups [userId] left or was removed from (shown read-only).
  Stream<List<GroupModel>> streamPastGroups(String userId) {
    return _db
        .collection('groups')
        .where('pastMembers', arrayContains: userId)
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => GroupModel.fromMap(doc.data(), doc.id))
              .where((g) => !g.isMember(userId))
              .toList(),
        );
  }

  /// "Delete" on a group in the chat list: its messages go from this
  /// phone and it leaves the list. A member stays in the group, and the
  /// next message (or being added back) brings it back, without the old
  /// history.
  Future<void> deleteGroupForMe(GroupModel group, String userId) async {
    await AppSettings.instance.clearGroup(group.id);
    try {
      await ChatRepository.instance.clearConversation(group.id);
    } catch (_) {}
    try {
      await NotificationService.instance.clearConversationNotifications(
        group.id,
      );
    } catch (_) {}
    if (group.isMember(userId)) {
      await markGroupAsRead(groupId: group.id, userId: userId);
    }
  }

  // ─── Notifications ────────────────────────────────────────────────────────

  /// Stream notifications for a user
  Stream<List<NotificationModel>> streamNotifications(String userId) {
    return _db
        .collection('notifications')
        .doc(userId)
        .collection('list')
        .orderBy('createdAt', descending: true)
        .limit(50)
        .live()
        .map(
          (snap) => snap.docs
              .map((doc) => NotificationModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Mark all notifications as read
  Future<void> markAllNotificationsRead(String userId) async {
    final snap = await _db
        .collection('notifications')
        .doc(userId)
        .collection('list')
        .where('read', isEqualTo: false)
        .get();

    final batch = _db.batch();
    for (final doc in snap.docs) {
      batch.update(doc.reference, {'read': true});
    }
    await batch.commit();
  }

  /// Deletes every notification of [userId] (the whole list, not only the
  /// 50 the screen shows), in batches.
  Future<void> clearAllNotifications(String userId) async {
    final list = _db.collection('notifications').doc(userId).collection('list');
    while (true) {
      final snap = await list
          .limit(400)
          .get(const GetOptions(source: Source.server));
      if (snap.docs.isEmpty) break;
      final batch = _db.batch();
      for (final doc in snap.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
      if (snap.docs.length < 400) break;
    }
  }

  /// Unread notification count stream
  Stream<int> streamUnreadNotificationCount(String userId) {
    return _db
        .collection('notifications')
        .doc(userId)
        .collection('list')
        .where('read', isEqualTo: false)
        .live()
        .map((snap) => snap.docs.length);
  }

  Stream<int> streamFriendsCount(String userId) {
    return _db
        .collection('friends')
        .doc(userId)
        .collection('list')
        .live()
        .map((snap) => snap.docs.length);
  }
}

/// Reports about users (reviewed from the Firebase console).
extension ReportsApi on FirestoreService {
  Future<void> reportUser({
    required String reporterId,
    required String reportedId,
    required String reason,
  }) async {
    await db.collection('reports').add({
      'reporterId': reporterId,
      'reportedId': reportedId,
      'reason': reason,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }
}

/// A friend request that cannot be sent because one of the two blocked the
/// other.
class FriendRequestBlocked implements Exception {
  /// I blocked them (unblock first); otherwise they blocked me.
  final bool byMe;
  const FriendRequestBlocked({required this.byMe});

  String get message => byMe
      ? 'Unblock this person to send a friend request'
      : "You can't send a friend request to this person";
}
