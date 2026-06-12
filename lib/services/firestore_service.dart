import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/cupertino.dart';
import '../models/friend_request_model.dart';
import '../models/post_model.dart';
import '../models/user_model.dart';
import '../models/chat_model.dart';
import '../models/message_model.dart';
import '../models/group_model.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models/comment_model.dart';
import '../models/notification_model.dart';
import '../models/starred_message_model.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:cached_network_image/cached_network_image.dart';

class FirestoreService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  FirebaseFirestore get db => _db;

  // ─── Users ────────────────────────────────────────────────────────────────

  /// Save full user profile (called from InformationScreen)
  Future<void> saveUserProfile({
    required String uid,
    required String name,
    String email = '',
    String profilePic = '',
    String publicKey = '',
  }) async {
    // Get phone from Firebase Auth (set during phone login)
    final phone = FirebaseAuth.instance.currentUser?.phoneNumber ?? '';

    await _db.collection('users').doc(uid).update({
      'name': name.trim(),
      'phone': phone, // from Firebase Auth
      'email': email.trim(), // optional, entered by user
      'profilePic': profilePic,
      'publicKey': publicKey,
      'profileComplete': true,
      'online': true,
      'lastSeen': FieldValue.serverTimestamp(),
    });
  }

  /// Get a single user document as a UserModel
  Future<UserModel?> getUser(String uid) async {
    final doc = await _db.collection('users').doc(uid).get();
    if (!doc.exists || doc.data() == null) return null;
    return UserModel.fromMap(doc.data()!, uid);
  }

  /// Stream a user document (live updates)
  Stream<UserModel?> streamUser(String uid) {
    return _db.collection('users').doc(uid).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return UserModel.fromMap(snap.data()!, uid);
    });
  }

  /// Update profile picture URL
  Future<void> updateProfilePicture(String uid, String url) async {
    await _db.collection('users').doc(uid).update({'profilePic': url});
  }

  /// Update online status
  Future<void> setOnlineStatus(String uid, bool isOnline) async {
    await _db.collection('users').doc(uid).update({
      'online': isOnline,
      'lastSeen': FieldValue.serverTimestamp(),
    });
  }

  /// Update FCM token for push notifications
  Future<void> updateFcmToken(String uid, String token) async {
    await _db.collection('users').doc(uid).update({'fcmToken': token});
  }

  /// Get all users except current user (for Users fragment)
  Stream<List<UserModel>> streamAllUsers(String currentUid) {
    return _db
        .collection('users')
        .where('profileComplete', isEqualTo: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .where((doc) => doc.id != currentUid)
              .map((doc) => UserModel.fromMap(doc.data(), doc.id))
              .toList(),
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

  // ─── Posts ────────────────────────────────────────────────────────────────

  /// Create a new post
  Future<void> createPost({
    required String userId,
    required String imageUrl,
    required String description,
    bool isVideo = false,
    String? thumbnailUrl,
  }) async {
    await _db.collection('posts').add({
      'userId': userId,
      'imageUrl': imageUrl,
      'description': description.trim(),
      'isVideo': isVideo,
      'thumbnailUrl': ?thumbnailUrl,
      'likes': [],
      'commentCount': 0,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  /// Stream posts for home feed — own posts + friends' posts.
  /// Firestore doesn't support OR queries across different fields so we
  /// fetch by list of UIDs (current user + friend IDs).
  Stream<List<PostModel>> streamHomeFeedPosts({
    required String currentUid,
    required List<String> friendIds,
  }) {
    // Combine self + friends, max 10 per Firestore 'whereIn' limit
    final uids = {currentUid, ...friendIds}.toList();

    // Firestore whereIn supports max 30 items — chunk if needed
    if (uids.isEmpty) return Stream.value([]);

    return _db
        .collection('posts')
        .where('userId', whereIn: uids.take(30).toList())
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => PostModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Stream posts for a specific user's profile
  Stream<List<PostModel>> streamUserPosts(String userId) {
    return _db
        .collection('posts')
        .where('userId', isEqualTo: userId)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => PostModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Toggle like on a post
  Future<void> toggleLike({
    required String postId,
    required String userId,
    required bool isLiked,
  }) async {
    await _db.collection('posts').doc(postId).update({
      'likes': isLiked
          ? FieldValue.arrayRemove([userId])
          : FieldValue.arrayUnion([userId]),
    });
  }

  /// Delete a post
  Future<void> deletePost(String postId) async {
    await _db.collection('posts').doc(postId).delete();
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

  /// Send a message and update the chat document atomically
  Future<void> sendMessage({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String content,
    required MessageType type,
    String? imageUrl,
    String? thumbnailUrl,
    String? replyToId,
    String? replyToContent,
    String? replyToSenderId,
    MessageType? replyToType,
  }) async {
    final batch = _db.batch();
    final msgRef = _db
        .collection('messages')
        .doc(chatId)
        .collection('msgs')
        .doc();
    batch.set(msgRef, {
      'senderId': senderId,
      'content': content,
      'type': type.name,
      'imageUrl': ?imageUrl,
      'thumbnailUrl': ?thumbnailUrl,
      'timestamp': FieldValue.serverTimestamp(),
      'isRead': false,
      'replyToId': ?replyToId,
      'replyToContent': ?replyToContent,
      'replyToSenderId': ?replyToSenderId,
      if (replyToType != null) 'replyToType': replyToType.name,
    });
    final chatRef = _db.collection('chats').doc(chatId);
    batch.set(chatRef, {
      'participants': [senderId, receiverId],
      'lastMessage': content,
      'lastMessageTime': FieldValue.serverTimestamp(),
      'lastMessageSenderId': senderId,
      'unreadCount': {receiverId: FieldValue.increment(1)},
      'hiddenFor': FieldValue.arrayRemove([senderId]),
    }, SetOptions(merge: true));
    await batch.commit();
  }

  /// Stream messages for a chat — newest first (list is reversed in UI)
  Stream<List<MessageModel>> streamMessages(String chatId) {
    return _db
        .collection('messages')
        .doc(chatId)
        .collection('msgs')
        .orderBy('timestamp', descending: true)
        .limit(100)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => MessageModel.fromMap(doc.data(), doc.id))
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

  /// Stream group messages
  Stream<List<MessageModel>> streamGroupMessages(String groupId) {
    return _db
        .collection('groupMessages')
        .doc(groupId)
        .collection('msgs')
        .orderBy('timestamp', descending: true)
        .limit(100)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => MessageModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Send a group message
  Future<void> sendGroupMessage({
    required String groupId,
    required String senderId,
    required List<String> memberIds,
    required String content,
    required MessageType type,
    String? imageUrl,
    String? thumbnailUrl,
    String? replyToId,
    String? replyToContent,
    String? replyToSenderId,
    MessageType? replyToType,
  }) async {
    final batch = _db.batch();
    final msgRef = _db
        .collection('groupMessages')
        .doc(groupId)
        .collection('msgs')
        .doc();
    batch.set(msgRef, {
      'senderId': senderId,
      'content': content,
      'type': type.name,
      'imageUrl': ?imageUrl,
      'thumbnailUrl': ?thumbnailUrl,
      'timestamp': FieldValue.serverTimestamp(),
      'isRead': false,
      'replyToId': ?replyToId,
      'replyToContent': ?replyToContent,
      'replyToSenderId': ?replyToSenderId,
      if (replyToType != null) 'replyToType': replyToType.name,
    });
    final unreadUpdate = <String, dynamic>{};
    for (final uid in memberIds) {
      if (uid != senderId) {
        unreadUpdate['unreadCount.$uid'] = FieldValue.increment(1);
      }
    }
    batch.update(_db.collection('groups').doc(groupId), {
      'lastMessage': content,
      'lastMessageTime': FieldValue.serverTimestamp(),
      'lastMessageSenderId': senderId,
      ...unreadUpdate,
    });
    await batch.commit();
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
    // Delete group document
    await _db.collection('groups').doc(groupId).delete();
    // Delete all group messages
    await _deleteGroupMessages(groupId);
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

  // ─── Comments ─────────────────────────────────────────────────────────────

  /// Stream comments for a post
  Stream<List<CommentModel>> streamComments(String postId) {
    return _db
        .collection('comments')
        .doc(postId)
        .collection('list')
        .orderBy('createdAt', descending: false)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => CommentModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Add a comment
  Future<void> addComment({
    required String postId,
    required String userId,
    required String text,
  }) async {
    final batch = _db.batch();

    final commentRef = _db
        .collection('comments')
        .doc(postId)
        .collection('list')
        .doc();

    batch.set(commentRef, {
      'userId': userId,
      'text': text.trim(),
      'createdAt': FieldValue.serverTimestamp(),
      'replyCount': 0,
    });

    // Increment post comment count
    batch.update(_db.collection('posts').doc(postId), {
      'commentCount': FieldValue.increment(1),
    });

    await batch.commit();
  }

  /// Delete a comment
  Future<void> deleteComment({
    required String postId,
    required String commentId,
  }) async {
    final batch = _db.batch();

    batch.delete(
      _db.collection('comments').doc(postId).collection('list').doc(commentId),
    );

    batch.update(_db.collection('posts').doc(postId), {
      'commentCount': FieldValue.increment(-1),
    });

    await batch.commit();
  }

  /// Stream replies for a comment
  Stream<List<CommentModel>> streamReplies({
    required String postId,
    required String commentId,
  }) {
    return _db
        .collection('comments')
        .doc(postId)
        .collection('list')
        .doc(commentId)
        .collection('replies')
        .orderBy('createdAt', descending: false)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => CommentModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Add a reply to a comment
  Future<void> addReply({
    required String postId,
    required String commentId,
    required String userId,
    required String text,
  }) async {
    final batch = _db.batch();

    final replyRef = _db
        .collection('comments')
        .doc(postId)
        .collection('list')
        .doc(commentId)
        .collection('replies')
        .doc();

    batch.set(replyRef, {
      'userId': userId,
      'text': text.trim(),
      'createdAt': FieldValue.serverTimestamp(),
    });

    // Increment reply count on comment
    batch.update(
      _db.collection('comments').doc(postId).collection('list').doc(commentId),
      {'replyCount': FieldValue.increment(1)},
    );

    await batch.commit();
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

  Future<PostModel?> getPostById(String postId) async {
    final doc = await _db.collection('posts').doc(postId).get();
    if (!doc.exists || doc.data() == null) return null;
    return PostModel.fromMap(doc.data()!, doc.id);
  }

  /// Stream a single post document (for real-time updates)
  Stream<PostModel?> streamPost(String postId) {
    return _db.collection('posts').doc(postId).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return PostModel.fromMap(snap.data()!, snap.id);
    });
  }

  // ─── Starred Messages ─────────────────────────────────────────────────────
  Future<void> starMessage({
    required String userId,
    required MessageModel message,
    required String chatId,
    required bool isGroup,
    required String chatName,
  }) async {
    // Ensure parent document exists for collectionGroup queries
    await _db.collection('starredMessages').doc(userId).set({
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    final contentToStore = message.type == MessageType.video
        ? (message.thumbnailUrl ?? message.content)
        : message.content;

    await _db
        .collection('starredMessages')
        .doc(userId)
        .collection('list')
        .doc(message.id)
        .set({
      'chatId': chatId,
      'messageId': message.id,
      'content': contentToStore,
      'type': message.type.name,
      if (message.imageUrl != null) 'imageUrl': message.imageUrl,
      'senderId': message.senderId,
      'isGroup': isGroup,
      'chatName': chatName,
      'originalTimestamp': Timestamp.fromDate(message.timestamp),
      'starredAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> unstarMessage({
    required String userId,
    required String messageId,
  }) async {
    await _db
        .collection('starredMessages')
        .doc(userId)
        .collection('list')
        .doc(messageId)
        .delete();
  }

  Future<bool> isMessageStarred({
    required String userId,
    required String messageId,
  }) async {
    final doc = await _db
        .collection('starredMessages')
        .doc(userId)
        .collection('list')
        .doc(messageId)
        .get();
    return doc.exists;
  }

  Stream<List<StarredMessageModel>> streamStarredMessages(String userId) {
    return _db
        .collection('starredMessages')
        .doc(userId)
        .collection('list')
        .orderBy('starredAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => StarredMessageModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  // ─── Forward Message ──────────────────────────────────────────────────────

  /// Forward a message to a 1-to-1 chat
  Future<void> forwardMessageToChat({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String content, // re-encrypted by caller
    required MessageType type,
    String? imageUrl,
  }) async {
    await sendMessage(
      chatId: chatId,
      senderId: senderId,
      receiverId: receiverId,
      content: content,
      type: type,
      imageUrl: imageUrl,
    );
  }

  /// Forward a message to a group
  Future<void> forwardMessageToGroup({
    required String groupId,
    required String senderId,
    required List<String> memberIds,
    required String content,
    required MessageType type,
    String? imageUrl,
  }) async {
    await sendGroupMessage(
      groupId: groupId,
      senderId: senderId,
      memberIds: memberIds,
      content: content,
      type: type,
      imageUrl: imageUrl,
    );
  }

  /// Delete a single message from Firestore and all users' starred messages
  Future<void> deleteMessage({
    required String chatId,
    required String messageId,
    required bool isGroup,
  }) async {
    DocumentSnapshot msgDoc;
    if (isGroup) {
      msgDoc = await _db
          .collection('groupMessages')
          .doc(chatId)
          .collection('msgs')
          .doc(messageId)
          .get();
    } else {
      msgDoc = await _db
          .collection('messages')
          .doc(chatId)
          .collection('msgs')
          .doc(messageId)
          .get();
    }

    final msgData = msgDoc.data() as Map<String, dynamic>?;
    final imageUrl = msgData?['imageUrl'] as String?;
    final thumbnailUrl = msgData?['thumbnailUrl'] as String?;

    await msgDoc.reference.delete();

    // Delete from Firebase Storage
    if (imageUrl != null && imageUrl.isNotEmpty) {
      try {
        await FirebaseStorage.instance.refFromURL(imageUrl).delete();
      } catch (_) {}
      // Evict from image cache so UI updates immediately
      await CachedNetworkImage.evictFromCache(imageUrl);
    }
    if (thumbnailUrl != null && thumbnailUrl.isNotEmpty) {
      try {
        await FirebaseStorage.instance.refFromURL(thumbnailUrl).delete();
      } catch (_) {}
      await CachedNetworkImage.evictFromCache(thumbnailUrl);
    }

    // Delete from all users' starred messages
    _deleteFromAllStarred(messageId);
  }

  /// Delete from ALL users' starred messages using collectionGroup
  Future<void> _deleteFromAllStarred(String messageId) async {
    try {
      // Use collectionGroup to find exactly this messageId across all users
      final snap = await _db
          .collectionGroup('list')
          .where(FieldPath.documentId, isEqualTo: messageId)
          .get();

      if (snap.docs.isEmpty) {
        debugPrint('_deleteFromAllStarred: no starred entries for $messageId');
        return;
      }

      final batch = _db.batch();
      for (final doc in snap.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
      debugPrint('_deleteFromAllStarred: deleted ${snap.docs.length} entries');
    } catch (e) {
      debugPrint('_deleteFromAllStarred error: $e');
    }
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
