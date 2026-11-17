import 'app_settings.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/friend_request_model.dart';
import '../models/user_model.dart';
import '../models/chat_model.dart';
import '../models/group_model.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models/notification_model.dart';
import 'chat_repository.dart';
import 'user_cache.dart';

class FirestoreService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  FirebaseFirestore get db => _db;

  // ─── Users ────────────────────────────────────────────────────────────────

  /// Served from [UserCache] — one read per user instead of one per row.
  Future<UserModel?> getUser(String uid) => UserCache.instance.get(uid);

  /// Stream a user document (live updates)
  Stream<UserModel?> streamUser(String uid) {
    return _db.collection('users').doc(uid).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      final user = UserModel.fromMap(snap.data()!, uid);
      UserCache.instance.put(user);
      return user;
    });
  }

  /// Update profile picture URL
  Future<void> updateProfilePicture(String uid, String url) async {
    await _db.collection('users').doc(uid).update({'profilePic': url});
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
        .snapshots()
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
    final id = _requestId(senderId, receiverId);
    final batch = _db.batch();

    // Create the friend request
    batch.set(_db.collection('friendRequests').doc(id), {
      'senderId': senderId,
      'receiverId': receiverId,
      'status': 'pending',
      'timestamp': FieldValue.serverTimestamp(),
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
    batch.set(_db.collection('chats').doc(chatId), {
      'participants': [senderId, receiverId],
      'lastMessage': '',
      'lastMessageTime': Timestamp.now(),
      'lastMessageSenderId': '',
      'unreadCount': {senderId: 0, receiverId: 0},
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
        .snapshots()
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
        .snapshots()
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
        .snapshots()
        .map((snap) => snap.docs.map((doc) => doc.id).toList());
  }

  /// Get friend UserModels as a stream
  Stream<List<UserModel>> streamFriends(String userId) {
    return streamFriendIds(userId).asyncMap((ids) async {
      if (ids.isEmpty) return [];
      final futures = ids.map((id) => getUser(id));
      final users = await Future.wait(futures);
      return users.whereType<UserModel>().toList();
    });
  }

  /// Stream all pending requests sent by a user
  Stream<List<FriendRequestModel>> streamSentRequests(String userId) {
    return _db
        .collection('friendRequests')
        .where('senderId', isEqualTo: userId)
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => FriendRequestModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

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

    // Delete the chat document from chat list
    final chatId = getChatId(userA, userB);
    batch.delete(_db.collection('chats').doc(chatId));

    // Clean up friend request docs (both directions, ignore if missing)
    final idAB = _requestId(userA, userB);
    final idBA = _requestId(userB, userA);
    batch.delete(_db.collection('friendRequests').doc(idAB));
    batch.delete(_db.collection('friendRequests').doc(idBA));

    await batch.commit();

    // Delete messages subcollection (Firestore batch can't delete subcollections)
    // Do this after batch so unfriend itself doesn't fail if messages are missing
    await _deleteMessagesSubcollection(chatId);
    try {
      await ChatRepository.instance.clearConversation(chatId);
    } catch (_) {}
  }

  Future<void> _deleteMessagesSubcollection(String chatId) async {
    const batchSize = 100;
    final ref = _db.collection('messages').doc(chatId).collection('msgs');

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
        .snapshots()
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
    await _db.collection('chats').doc(chatId).update({
      'hiddenFor': FieldValue.arrayUnion([userId]),
      'unreadCount.$userId': 0,
    });
    // The history lives on this phone — removing the chat clears it here.
    await ChatRepository.instance.clearConversation(chatId);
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
      'image': imageUrl,
      'createdBy': creatorUid,
      'createdAt': FieldValue.serverTimestamp(),
      'admins': [creatorUid],
      'members': allMembers,
      'lastMessage': '',
      'lastMessageTime': Timestamp.now(),
      'lastMessageSenderId': '',
      'unreadCount': unreadCount,
    });

    return docRef.id;
  }

  /// Stream all groups the user is a member of
  Stream<List<GroupModel>> streamUserGroups(String userId) {
    return _db
        .collection('groups')
        .where('members', arrayContains: userId)
        .orderBy('lastMessageTime', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => GroupModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Stream a single group document
  Stream<GroupModel?> streamGroup(String groupId) {
    return _db.collection('groups').doc(groupId).snapshots().map((snap) {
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
    if (imageUrl != null) updates['image'] = imageUrl;
    await _db.collection('groups').doc(groupId).update(updates);
  }

  /// Add members to a group
  Future<void> addGroupMembers({
    required String groupId,
    required List<String> newMemberUids,
  }) async {
    final updates = <String, dynamic>{
      'members': FieldValue.arrayUnion(newMemberUids),
    };
    // Initialize unread count for new members
    for (final uid in newMemberUids) {
      updates['unreadCount.$uid'] = 0;
    }
    await _db.collection('groups').doc(groupId).update(updates);
  }

  /// Remove a member from a group
  Future<void> removeGroupMember({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'members': FieldValue.arrayRemove([memberUid]),
      'admins': FieldValue.arrayRemove([memberUid]),
    });
  }

  /// Make a member admin
  Future<void> makeGroupAdmin({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'admins': FieldValue.arrayUnion([memberUid]),
    });
  }

  /// Remove admin role from a member
  Future<void> removeGroupAdmin({
    required String groupId,
    required String memberUid,
  }) async {
    await _db.collection('groups').doc(groupId).update({
      'admins': FieldValue.arrayRemove([memberUid]),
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

  /// Leave a group (non-admin member)
  Future<void> leaveGroup({
    required String groupId,
    required String userId,
  }) async {
    await removeGroupMember(groupId: groupId, memberUid: userId);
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
        .snapshots()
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

  /// Unread notification count stream
  Stream<int> streamUnreadNotificationCount(String userId) {
    return _db
        .collection('notifications')
        .doc(userId)
        .collection('list')
        .where('read', isEqualTo: false)
        .snapshots()
        .map((snap) => snap.docs.length);
  }

  Stream<int> streamFriendsCount(String userId) {
    return _db
        .collection('friends')
        .doc(userId)
        .collection('list')
        .snapshots()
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
