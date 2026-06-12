const functions = require("firebase-functions/v1");
const admin = require("firebase-admin");
const { AccessToken } = require("livekit-server-sdk");
admin.initializeApp();

const db = admin.firestore();
const CryptoJS = require("crypto-js");

const LIVEKIT_API_KEY = process.env.LIVEKIT_API_KEY || "NGlDg7wU04dAOYpO66q4";
const LIVEKIT_API_SECRET =
  process.env.LIVEKIT_API_SECRET ||
  "Z+bV4N2Imj8S/u0DcGcPaJb0MNeSxA8oy0G8GTRY9aI=";
const LIVEKIT_URL = process.env.LIVEKIT_URL || "ws://80.225.237.212:7880";

// Derive the same chat key as Flutter does
function deriveChatKey(uid1, uid2) {
  const sorted = [uid1, uid2].sort();
  const input = `${sorted[0]}_${sorted[1]}_amigos_e2e`;
  const hash = CryptoJS.SHA256(input);
  const base64 = CryptoJS.enc.Base64.stringify(hash);
  return base64.substring(0, 32);
}

function deriveGroupKey(groupId) {
  const input = `${groupId}_amigos_group_e2e`;
  const hash = CryptoJS.SHA256(input);
  const base64 = CryptoJS.enc.Base64.stringify(hash);
  return base64.substring(0, 32);
}

function decryptMessage(encryptedText, keyString) {
  try {
    if (!encryptedText.includes(":")) return null;
    const parts = encryptedText.split(":");
    if (parts.length !== 2) return null;
    const iv = CryptoJS.enc.Base64.parse(parts[0]);
    const key = CryptoJS.enc.Utf8.parse(
      keyString.substring(0, 32).padEnd(32, " "),
    );
    const decrypted = CryptoJS.AES.decrypt(parts[1], key, {
      iv: iv,
      mode: CryptoJS.mode.CBC,
      padding: CryptoJS.pad.Pkcs7,
    });
    return decrypted.toString(CryptoJS.enc.Utf8) || null;
  } catch (e) {
    return null;
  }
}

// ─── Helper: send FCM to a user ─────────────────────────────────────────────
async function sendNotificationToUser(
  userId,
  title,
  body,
  data = {},
  imageUrl = null,
) {
  try {
    const userDoc = await db.collection("users").doc(userId).get();
    if (!userDoc.exists) return;
    const fcmToken = userDoc.data().fcmToken;
    if (!fcmToken || fcmToken.trim() === "") return;

    const stringData = {};
    for (const [key, value] of Object.entries(data)) {
      stringData[key] = String(value);
    }

    // Add display data to the data payload (no notification field)
    stringData["_title"] = title;
    stringData["_body"] = body;
    if (imageUrl) stringData["_imageUrl"] = imageUrl;

    const message = {
      token: fcmToken,
      // NO 'notification' field — prevents Android from auto-showing
      data: stringData,
      android: {
        priority: "high",
        // No notification here either
      },
    };

    await admin.messaging().send(message);
  } catch (error) {
    console.error(`Failed to send to ${userId}:`, error.message);
  }
}

// ─── Friend Request Sent ─────────────────────────────────────────────────────
exports.onFriendRequestSent = functions.firestore
  .document("friendRequests/{requestId}")
  .onCreate(async (snap) => {
    const data = snap.data();
    const senderId = data.senderId;
    const receiverId = data.receiverId;

    const senderDoc = await db.collection("users").doc(senderId).get();
    const senderName =
      senderDoc.data() && senderDoc.data().name
        ? senderDoc.data().name
        : "Someone";

    await sendNotificationToUser(
      receiverId,
      "Friend Request",
      `${senderName} sent you a friend request`,
      { type: "friendRequest", fromUserId: senderId },
    );
  });

// ─── Friend Request Accepted ─────────────────────────────────────────────────
exports.onFriendRequestUpdated = functions.firestore
  .document("friendRequests/{requestId}")
  .onUpdate(async (change) => {
    const after = change.after.data();
    const before = change.before.data();

    // Only trigger when status changes to accepted
    if (before.status === after.status) return;
    if (after.status !== "accepted") return;

    const acceptorDoc = await db
      .collection("users")
      .doc(after.receiverId)
      .get();
    const acceptorName =
      acceptorDoc.data() && acceptorDoc.data().name
        ? acceptorDoc.data().name
        : "Someone";

    await sendNotificationToUser(
      after.senderId,
      "Friend Request Accepted",
      `${acceptorName} accepted your friend request`,
      { type: "friendRequestAccepted", fromUserId: after.receiverId },
    );
  });

// ─── New Chat Message ────────────────────────────────────────────────────────
exports.onNewMessage = functions.firestore
  .document("messages/{chatId}/msgs/{messageId}")
  .onCreate(async (snap, context) => {
    const message = snap.data();
    const chatId = context.params.chatId;
    const senderId = message.senderId;

    const chatDoc = await db.collection("chats").doc(chatId).get();
    if (!chatDoc.exists) return;

    const participants = chatDoc.data().participants;
    const receiverId = participants.find((id) => id !== senderId);
    if (!receiverId) return;

    const senderDoc = await db.collection("users").doc(senderId).get();
    const senderName =
      senderDoc.data() && senderDoc.data().name
        ? senderDoc.data().name
        : "Someone";

    // Build notification body
    let body = "Sent you a message";
    let imageUrl = null;

    const msgType = message.type || "text";

    if (msgType === "text") {
      // Decrypt the message
      const chatKey = deriveChatKey(senderId, receiverId);
      const decrypted = decryptMessage(message.content, chatKey);
      if (decrypted) body = decrypted;
    } else if (msgType === "image") {
      body = "📷 Sent you a photo";
      imageUrl = message.imageUrl || null;
    } else if (msgType === "gif") {
      body = "🎞 Sent you a GIF";
      imageUrl = message.imageUrl || null;
    } else if (msgType === "video") {
      body = "🎥 Sent you a video";
      imageUrl = message.thumbnailUrl || null; // video thumbnail
    } else if (msgType === "sticker") {
      body = "😊 Sent you a sticker";
    }

    await sendNotificationToUser(
      receiverId,
      senderName,
      body,
      {
        type: "message",
        chatId: chatId,
        fromUserId: senderId,
      },
      imageUrl,
    );
  });

// ─── New Group Message ───────────────────────────────────────────────────────
exports.onNewGroupMessage = functions.firestore
  .document("groupMessages/{groupId}/msgs/{messageId}")
  .onCreate(async (snap, context) => {
    const message = snap.data();
    const groupId = context.params.groupId;
    const senderId = message.senderId;

    const groupDoc = await db.collection("groups").doc(groupId).get();
    if (!groupDoc.exists) return;

    const groupData = groupDoc.data();
    const members = groupData.members || [];
    const groupName = groupData.name || "Group";

    const senderDoc = await db.collection("users").doc(senderId).get();
    const senderName =
      senderDoc.data() && senderDoc.data().name
        ? senderDoc.data().name
        : "Someone";

    const msgType = message.type || "text";
    let body = "Sent a message";
    let imageUrl = null;

    if (msgType === "text") {
      const groupKey = deriveGroupKey(groupId);
      const decrypted = decryptMessage(message.content, groupKey);
      if (decrypted) body = decrypted;
    } else if (msgType === "image") {
      body = "📷 Sent a photo";
      imageUrl = message.imageUrl || null;
    } else if (msgType === "gif") {
      body = "🎞 Sent a GIF";
      imageUrl = message.imageUrl || null;
    } else if (msgType === "video") {
      body = "🎥 Sent a video";
      imageUrl = message.thumbnailUrl || null;
    } else if (msgType === "sticker") {
      body = "😊 Sent a sticker";
    }

    const title = `${senderName} in ${groupName}`;
    const sendPromises = members
      .filter((uid) => uid !== senderId)
      .map((uid) =>
        sendNotificationToUser(
          uid,
          title,
          body,
          {
            type: "groupMessage",
            groupId: groupId,
            fromUserId: senderId,
          },
          imageUrl,
        ),
      );

    await Promise.all(sendPromises);
  });

// ─── Member Added to Group ───────────────────────────────────────────────────
exports.onGroupMemberAdded = functions.firestore
  .document("groups/{groupId}")
  .onUpdate(async (change, context) => {
    const before = change.before.data();
    const after = change.after.data();
    const groupId = context.params.groupId;

    // Find newly added members
    const beforeMembers = before.members || [];
    const afterMembers = after.members || [];
    const newMembers = afterMembers.filter(
      (uid) => !beforeMembers.includes(uid),
    );

    if (newMembers.length === 0) return;

    const groupName = after.name || "a group";

    const sendPromises = newMembers.map((uid) =>
      sendNotificationToUser(
        uid,
        "Added to Group",
        `You were added to ${groupName}`,
        { type: "groupAdded", groupId: groupId },
      ),
    );

    await Promise.all(sendPromises);
  });

// ─── Post Created (notify all friends) ──────────────────────────────────────
exports.onPostCreated = functions.firestore
  .document("posts/{postId}")
  .onCreate(async (snap, context) => {
    try {
      const post = snap.data();
      const posterId = post.userId;
      if (!posterId) return;

      const posterDoc = await db.collection("users").doc(posterId).get();
      if (!posterDoc.exists) return;
      const posterName = posterDoc.data().name || "Someone";

      // Get friends list
      const friendsSnap = await db
        .collection("friends")
        .doc(posterId)
        .collection("list")
        .get();

      if (friendsSnap.empty) {
        console.log("No friends found for user:", posterId);
        return;
      }

      console.log(`Sending post notification to ${friendsSnap.size} friends`);

      const sendPromises = friendsSnap.docs.map(async (friendDoc) => {
        const friendId = friendDoc.id;

        // Save in-app notification
        await db
          .collection("notifications")
          .doc(friendId)
          .collection("list")
          .add({
            type: "newPost",
            fromUserId: posterId,
            postId: context.params.postId,
            message: "shared a new post",
            read: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          });

        // Send push notification
        return sendNotificationToUser(
          friendId,
          `${posterName} posted`,
          "Shared a new post",
          {
            type: "newPost",
            fromUserId: posterId,
            postId: context.params.postId,
          },
        );
      });

      await Promise.all(sendPromises);
      console.log("Post notifications sent successfully");
    } catch (error) {
      console.error("Error in onPostCreated:", error);
    }
  });

// ─── Post Liked ──────────────────────────────────────────────────────────────
exports.onPostLiked = functions.firestore
  .document("posts/{postId}")
  .onUpdate(async (change, context) => {
    const before = change.before.data();
    const after = change.after.data();

    const beforeLikes = before.likes || [];
    const afterLikes = after.likes || [];

    // Someone liked (array grew)
    if (afterLikes.length <= beforeLikes.length) return;

    // Find who just liked
    const newLiker = afterLikes.find((uid) => !beforeLikes.includes(uid));
    if (!newLiker) return;

    const postOwnerId = after.userId;

    // Don't notify if you liked your own post
    if (newLiker === postOwnerId) return;

    const likerDoc = await db.collection("users").doc(newLiker).get();
    const likerName =
      likerDoc.data() && likerDoc.data().name
        ? likerDoc.data().name
        : "Someone";

    // Save notification to Firestore
    await db
      .collection("notifications")
      .doc(postOwnerId)
      .collection("list")
      .add({
        type: "like",
        fromUserId: newLiker,
        postId: context.params.postId,
        message: "liked your post",
        read: false,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      });

    await sendNotificationToUser(postOwnerId, likerName, "liked your post", {
      type: "like",
      fromUserId: newLiker,
      postId: context.params.postId,
    });
  });

// ─── Post Commented ──────────────────────────────────────────────────────────
exports.onCommentAdded = functions.firestore
  .document("comments/{postId}/list/{commentId}")
  .onCreate(async (snap, context) => {
    const comment = snap.data();
    const commenterId = comment.userId;
    const postId = context.params.postId;

    // Get post owner
    const postDoc = await db.collection("posts").doc(postId).get();
    if (!postDoc.exists) return;

    const postOwnerId = postDoc.data().userId;

    // Don't notify if you commented on your own post
    if (commenterId === postOwnerId) return;

    const commenterDoc = await db.collection("users").doc(commenterId).get();
    const commenterName =
      commenterDoc.data() && commenterDoc.data().name
        ? commenterDoc.data().name
        : "Someone";

    // Save notification
    await db
      .collection("notifications")
      .doc(postOwnerId)
      .collection("list")
      .add({
        type: "comment",
        fromUserId: commenterId,
        postId: postId,
        message: "commented on your post",
        read: false,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      });

    await sendNotificationToUser(
      postOwnerId,
      commenterName,
      "commented on your post",
      { type: "comment", fromUserId: commenterId, postId: postId },
    );
  });

// ─── Generate LiveKit Token ───────────────────────────────────────────────────
exports.getLiveKitToken = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError(
      "unauthenticated",
      "Must be logged in",
    );
  }

  const roomName = data.roomName;
  const participantName = data.participantName;

  if (!roomName || !participantName) {
    throw new functions.https.HttpsError(
      "invalid-argument",
      "roomName and participantName are required",
    );
  }

  try {
    const { AccessToken } = require("livekit-server-sdk");

    const at = new AccessToken(LIVEKIT_API_KEY, LIVEKIT_API_SECRET, {
      identity: context.auth.uid,
      name: participantName,
      ttl: 3600, // 1 hour in seconds (v1.x uses number, not string)
    });

    at.addGrant({
      roomJoin: true,
      room: roomName,
      canPublish: true,
      canSubscribe: true,
    });

    const token = at.toJwt(); // sync in v1.x

    return {
      token: token,
      url: LIVEKIT_URL,
    };
  } catch (error) {
    console.error("Token generation error:", error);
    throw new functions.https.HttpsError(
      "internal",
      "Failed to generate token: " + error.message,
    );
  }
});

// ─── Incoming Call Notification ──────────────────────────────────────────────
exports.onIncomingCall = functions.firestore
  .document("calls/{callId}")
  .onCreate(async (snap, context) => {
    const call = snap.data();
    if (!call || call.status !== "ringing") return;

    const callerId = call.callerId;
    const receiverId = call.receiverId; // uid for 1:1, null for group
    const isGroup = call.isGroup || false;

    const callerDoc = await db.collection("users").doc(callerId).get();
    const callerName =
      callerDoc.data() && callerDoc.data().name
        ? callerDoc.data().name
        : "Someone";

    const callType = call.type === "video" ? "📹 Video Call" : "📞 Voice Call";

    if (!isGroup) {
      // 1:1 call
      await sendNotificationToUser(
        receiverId,
        `${callType} from ${callerName}`,
        "Tap to answer",
        {
          type: "incoming_call",
          callId: context.params.callId,
          callerId: callerId,
          callerName: callerName,
          callType: call.type,
          roomName: call.roomName,
        },
      );
    } else {
      // Group call — notify all members except caller
      const groupDoc = await db.collection("groups").doc(call.groupId).get();
      if (!groupDoc.exists) return;
      const members = groupDoc.data().members || [];

      const sendPromises = members
        .filter((uid) => uid !== callerId)
        .map((uid) =>
          sendNotificationToUser(
            uid,
            `${callType} from ${callerName}`,
            `In ${groupDoc.data().name}`,
            {
              type: "incoming_call",
              callId: context.params.callId,
              callerId: callerId,
              callerName: callerName,
              callType: call.type,
              roomName: call.roomName,
              groupId: call.groupId,
              isGroup: "true",
            },
          ),
        );
      await Promise.all(sendPromises);
    }
  });

// ─── Call Status Changed ──────────────────────────────────────────────────────
exports.onCallStatusChanged = functions.firestore
  .document("calls/{callId}")
  .onUpdate(async (change, context) => {
    const before = change.before.data();
    const after = change.after.data();

    // Only react to status changes
    if (before.status === after.status) return;

    // Auto-delete ended/declined calls after 60 seconds
    if (["ended", "declined", "missed"].includes(after.status)) {
      await new Promise((resolve) => setTimeout(resolve, 60000));
      await change.after.ref.delete().catch(() => {});
    }
  });

// ─── Auto-delete expired stories ─────────────────────────────────────────────
exports.deleteExpiredStories = functions.pubsub
  .schedule("every 1 hours")
  .onRun(async () => {
    const now = admin.firestore.Timestamp.now();
    const bucket = admin.storage().bucket();

    // Get all users who have stories
    const usersSnap = await db.collection("stories").get();

    for (const userDoc of usersSnap.docs) {
      const userId = userDoc.id;
      const itemsSnap = await db
        .collection("stories")
        .doc(userId)
        .collection("items")
        .where("expiresAt", "<=", now)
        .get();

      for (const itemDoc of itemsSnap.docs) {
        const data = itemDoc.data();

        // Delete media from Storage
        if (data.mediaUrl) {
          try {
            const mediaPath = decodeURIComponent(
              data.mediaUrl.split("/o/")[1].split("?")[0],
            );
            await bucket
              .file(mediaPath)
              .delete()
              .catch(() => {});
          } catch (_) {}
        }

        if (data.thumbnailUrl) {
          try {
            const thumbPath = decodeURIComponent(
              data.thumbnailUrl.split("/o/")[1].split("?")[0],
            );
            await bucket
              .file(thumbPath)
              .delete()
              .catch(() => {});
          } catch (_) {}
        }

        // Delete Firestore document
        await itemDoc.ref.delete();
        console.log(
          `Deleted expired story item ${itemDoc.id} for user ${userId}`,
        );
      }
    }

    console.log("Expired story cleanup complete");
    return null;
  });
