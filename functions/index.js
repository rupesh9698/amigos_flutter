const functions = require("firebase-functions/v1");
const admin = require("firebase-admin");
const { AccessToken } = require("livekit-server-sdk");

admin.initializeApp();
const db = admin.firestore();

// LiveKit credentials come ONLY from the environment (functions/.env, which is
// git-ignored). Never hard-code them here — this file is committed.
const LIVEKIT_API_KEY = process.env.LIVEKIT_API_KEY;
const LIVEKIT_API_SECRET = process.env.LIVEKIT_API_SECRET;
const LIVEKIT_URL = process.env.LIVEKIT_URL;

async function userName(uid) {
  const doc = await db.collection("users").doc(uid).get();
  const data = doc.data();
  return data && data.name ? data.name : "Someone";
}

// ─── Helper: send a push to one user ────────────────────────────────────────
// Android gets a data-only message (the app draws the notification itself so
// it can stack messages and offer inline reply). iOS cannot reliably wake an
// app for data-only pushes, so it also gets a visible APNs alert.
async function sendNotificationToUser(userId, title, body, data = {}, opts = {}) {
  try {
    const userDoc = await db.collection("users").doc(userId).get();
    if (!userDoc.exists) return;
    const user = userDoc.data();
    const fcmToken = user.fcmToken;
    if (!fcmToken || fcmToken.trim() === "") return;

    // The recipient's own choices: muted chats and blocked people never
    // produce a push (this is what makes mute work on iOS too).
    // ...unless they were @-mentioned (or @everyone) in a group.
    if (
      opts.convId &&
      !opts.mentioned &&
      (user.muted || []).includes(opts.convId)
    ) {
      return;
    }
    if (opts.blockable && (user.blocked || []).includes(opts.blockable)) {
      return;
    }

    const stringData = {};
    for (const [key, value] of Object.entries(data)) {
      if (value !== undefined && value !== null) stringData[key] = String(value);
    }
    stringData["_title"] = title;
    stringData["_body"] = body;

    const message = {
      token: fcmToken,
      data: stringData,
      android: { priority: "high" },
    };
    if (opts.ttlMs) message.android.ttl = opts.ttlMs;

    if (user.platform === "iOS" && !opts.silent) {
      const aps = {
        "alert": { title: title, body: body },
        "sound": "default",
        "mutable-content": 1,
      };
      if (opts.threadId) aps["thread-id"] = opts.threadId;
      if (opts.category) aps["category"] = opts.category;
      message.apns = {
        headers: { "apns-priority": "10" },
        payload: { aps: aps },
      };
    } else if (user.platform === "iOS") {
      message.apns = {
        headers: { "apns-priority": "5", "apns-push-type": "background" },
        payload: { aps: { "content-available": 1 } },
      };
    }

    await admin.messaging().send(message);
  } catch (error) {
    // The app was uninstalled or the token rotated — stop pushing to it.
    if (
      error.code === "messaging/registration-token-not-registered" ||
      error.code === "messaging/invalid-registration-token"
    ) {
      await db
        .collection("users")
        .doc(userId)
        .update({ fcmToken: "" })
        .catch(() => {});
    }
    console.error(`Failed to send to ${userId}:`, error.message);
  }
}

// Messages are end-to-end encrypted: only the recipient's phone can read
// them. The app replaces this placeholder with the real text after
// decrypting.
function describeMessage() {
  return "New message";
}

// ─── Friend Request Sent ─────────────────────────────────────────────────────
exports.onFriendRequestSent = functions.firestore
  .document("friendRequests/{requestId}")
  .onCreate(async (snap) => {
    const data = snap.data();
    const senderDoc = await db.collection("users").doc(data.senderId).get();
    const sender = senderDoc.data() || {};
    const senderName = sender.name || "Someone";

    // Copy who is asking onto the request (older apps don't), so the
    // receiver's list shows it without a separate profile read.
    if (!data.senderName && sender.name) {
      // Encrypted photos only ("enc1:…").
      const photo = sender.photoVisibility === "friends" ? "" :
        (String(sender.photo || "").startsWith("enc1:") ? sender.photo : "");
      await snap.ref.update({
        senderName: sender.name,
        senderUsername: sender.username || "",
        ...(photo ? {senderPhoto: photo} : {}),
      }).catch((e) => console.error("sender copy failed", e));
    }

    await sendNotificationToUser(
      data.receiverId,
      "Friend Request",
      `${senderName} sent you a friend request`,
      { type: "friendRequest", fromUserId: data.senderId },
    );
  });

// ─── Friend Request Accepted ─────────────────────────────────────────────────
exports.onFriendRequestUpdated = functions.firestore
  .document("friendRequests/{requestId}")
  .onUpdate(async (change) => {
    const after = change.after.data();
    const before = change.before.data();
    if (before.status === after.status) return;
    if (after.status !== "accepted") return;

    const acceptorName = await userName(after.receiverId);
    await sendNotificationToUser(
      after.senderId,
      "Friend Request Accepted",
      `${acceptorName} accepted your friend request`,
      { type: "friendRequestAccepted", fromUserId: after.receiverId },
    );
  });

// ─── New Chat Message (relay document created) ───────────────────────────────
exports.onNewMessage = functions.firestore
  .document("messages/{chatId}/msgs/{messageId}")
  .onCreate(async (snap, context) => {
    const message = snap.data();
    // "Delete for everyone" and reactions / edits / poll votes are control
    // messages: nobody is notified about them.
    if (!message || message.type === "revoke" || message.ctl === true) return;
    // Story likes show up in the chat but never push.
    if (message.quiet === true) return;

    const chatId = context.params.chatId;
    const senderId = message.senderId;

    let receiverId = null;
    if (Array.isArray(message.pendingFor) && message.pendingFor.length > 0) {
      receiverId = message.pendingFor[0];
    } else {
      const chatDoc = await db.collection("chats").doc(chatId).get();
      if (!chatDoc.exists) return;
      receiverId = (chatDoc.data().participants || []).find(
        (id) => id !== senderId,
      );
    }
    if (!receiverId) return;

    const senderName = await userName(senderId);
    const body = describeMessage();

    await sendNotificationToUser(
      receiverId,
      senderName,
      body,
      {
        type: "message",
        chatId: chatId,
        fromUserId: senderId,
        senderName: senderName,
        messageId: context.params.messageId,
      },
      {
        threadId: chatId,
        category: "chat_message",
        convId: chatId,
        blockable: senderId,
      },
    );
  });

// ─── New Group Message ───────────────────────────────────────────────────────
exports.onNewGroupMessage = functions.firestore
  .document("groupMessages/{groupId}/msgs/{messageId}")
  .onCreate(async (snap, context) => {
    const message = snap.data();
    if (!message || message.type === "revoke" || message.ctl === true) return;

    const groupId = context.params.groupId;
    const senderId = message.senderId;

    const groupDoc = await db.collection("groups").doc(groupId).get();
    if (!groupDoc.exists) return;
    const groupData = groupDoc.data();
    const groupName = groupData.name || "Group";
    // Only people in the group now: someone who left or was removed gets
    // nothing, even if the sender's phone still listed them.
    const members = groupData.members || [];
    if (!members.includes(senderId)) return;
    const recipients = (
      Array.isArray(message.pendingFor) && message.pendingFor.length > 0 ?
        message.pendingFor :
        members
    ).filter((uid) => uid !== senderId && members.includes(uid));

    const senderName = await userName(senderId);
    const body = describeMessage();

    const mentions = Array.isArray(message.mentions) ? message.mentions : [];
    await Promise.all(
      recipients.map((uid) => {
        const mentioned = mentions.includes("*") || mentions.includes(uid);
        return sendNotificationToUser(
          uid,
          mentioned ?
            `${senderName} mentioned you in ${groupName}` :
            `${senderName} in ${groupName}`,
          body,
          {
            type: "groupMessage",
            groupId: groupId,
            fromUserId: senderId,
            senderName: senderName,
            groupName: groupName,
            messageId: context.params.messageId,
            // Lets the app show it even when this group is muted.
            mentioned: mentioned ? "true" : undefined,
          },
          {
            threadId: groupId,
            category: "chat_message",
            convId: groupId,
            mentioned: mentioned,
          },
        );
      }),
    );
  });

// ─── Member Added to Group ───────────────────────────────────────────────────
exports.onGroupMemberAdded = functions.firestore
  .document("groups/{groupId}")
  .onUpdate(async (change, context) => {
    const beforeMembers = change.before.data().members || [];
    const after = change.after.data();
    const afterMembers = after.members || [];
    // Cheap exit for the common case (message / receipt updates).
    if (afterMembers.length <= beforeMembers.length) return;

    const newMembers = afterMembers.filter(
      (uid) => !beforeMembers.includes(uid),
    );
    if (newMembers.length === 0) return;

    const groupName = after.name || "a group";
    await Promise.all(
      newMembers.map((uid) =>
        sendNotificationToUser(
          uid,
          "Added to Group",
          `You were added to ${groupName}`,
          { type: "groupAdded", groupId: context.params.groupId },
        ),
      ),
    );
  });

// ─── Story created (notify the friends who may see it) ──────────────────────────────────────
exports.onStoryCreated = functions.firestore
  .document("stories/{storyId}")
  .onCreate(async (snap, context) => {
    try {
      const post = snap.data();
      const posterId = post.userId;
      if (!posterId) return;

      const posterName = await userName(posterId);
      const friendsSnap = await db
        .collection("friends")
        .doc(posterId)
        .collection("list")
        .get();
      if (friendsSnap.empty) return;

      // Close friends only: tell just the people it was shared with.
      const allowed = post.audience === "close" ?
        new Set(post.allowed || []) : null;
      // People tagged with a mention sticker get a stronger message.
      const mentioned = new Set((post.stickers || [])
        .filter((s) => s && s.t === "mention" && s.u)
        .map((s) => s.u));
      const audience = friendsSnap.docs
        .map((d) => d.id)
        .filter((id) => !allowed || allowed.has(id));

      await Promise.all(
        audience.map(async (friendId) => {
          const tagged = mentioned.has(friendId);
          await db
            .collection("notifications")
            .doc(friendId)
            .collection("list")
            .add({
              type: "newStory",
              fromUserId: posterId,
              postId: context.params.storyId,
              message: tagged ?
                "mentioned you in their story" : "shared a new story",
              read: false,
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
            });
          return sendNotificationToUser(
            friendId,
            posterName,
            tagged ? "Mentioned you in their story" : "Shared a new story",
            {
              type: "newStory",
              fromUserId: posterId,
              postId: context.params.storyId,
            },
          );
        }),
      );
    } catch (error) {
      console.error("Error in onPostCreated:", error);
    }
  });

// Story likes notify nobody: the liker's app drops a quiet "Liked your
// story" message into the chat (no push, see onNewMessage).

// ─── Generate LiveKit Token ───────────────────────────────────────────────────
// Also in Mumbai, next to the LiveKit server: a call no longer waits on a
// round trip to the USA. us-central1 stays for app 1.4.0, which calls it.
exports.getLiveKitToken = functions
  .region("us-central1", "asia-south1")
  .https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError(
      "unauthenticated",
      "Must be logged in",
    );
  }
  if (!LIVEKIT_API_KEY || !LIVEKIT_API_SECRET || !LIVEKIT_URL) {
    console.error("LiveKit env vars are missing (functions/.env)");
    throw new functions.https.HttpsError(
      "failed-precondition",
      "Calling is not configured on the server",
    );
  }

  const uid = context.auth.uid;
  const roomName = data.roomName;
  const participantName = data.participantName || "User";
  if (!roomName) {
    throw new functions.https.HttpsError(
      "invalid-argument",
      "roomName is required",
    );
  }

  // A group's voice room ("room_<groupId>"): any member may join.
  if (roomName.startsWith("room_")) {
    const groupId = roomName.slice(5);
    const group = groupId && !groupId.includes("/") ?
      await db.collection("groups").doc(groupId).get() :
      null;
    const members = group && group.exists ? group.get("members") : null;
    if (!Array.isArray(members) || !members.includes(uid)) {
      throw new functions.https.HttpsError(
        "permission-denied",
        "You are not in this group",
      );
    }
    return roomToken(uid, participantName, roomName);
  }

  // Only people who are actually part of the call may join its room.
  const callSnap = await db
    .collection("calls")
    .where("roomName", "==", roomName)
    .limit(1)
    .get();
  if (callSnap.empty) {
    throw new functions.https.HttpsError("not-found", "Call not found");
  }
  const call = callSnap.docs[0].data();
  const allowed =
    call.callerId === uid ||
    call.receiverId === uid ||
    (Array.isArray(call.receiverIds) && call.receiverIds.includes(uid));
  if (!allowed) {
    throw new functions.https.HttpsError(
      "permission-denied",
      "You are not part of this call",
    );
  }

  return roomToken(uid, participantName, roomName);
});

/** A LiveKit token for [uid] to join [roomName]. */
function roomToken(uid, participantName, roomName) {
  try {
    const at = new AccessToken(LIVEKIT_API_KEY, LIVEKIT_API_SECRET, {
      identity: uid,
      name: participantName,
      ttl: 2 * 60 * 60, // seconds (livekit-server-sdk v1)
    });
    at.addGrant({
      roomJoin: true,
      room: roomName,
      canPublish: true,
      canSubscribe: true,
      // Lets a phone tell the others "… is recording" (participant
      // attributes).
      canUpdateOwnMetadata: true,
    });
    return { token: at.toJwt(), url: LIVEKIT_URL };
  } catch (error) {
    console.error("Token generation error:", error);
    throw new functions.https.HttpsError(
      "internal",
      "Failed to generate token",
    );
  }
}

// ─── Incoming Call Notification ──────────────────────────────────────────────
exports.onIncomingCall = functions.firestore
  .document("calls/{callId}")
  .onCreate(async (snap, context) => {
    const call = snap.data();
    if (!call || call.status !== "ringing") return;

    const callerId = call.callerId;
    const callerName = await userName(callerId);
    const label = call.type === "video" ? "Video call" : "Voice call";
    const base = {
      type: "incoming_call",
      callId: context.params.callId,
      callerId: callerId,
      fromUserId: callerId,
      callerName: callerName,
      callType: call.type,
      roomName: call.roomName,
    };
    // A ring that arrives a minute late is worse than no ring. A 1:1 call
    // from someone the recipient blocked does not ring at all.
    const opts = { ttlMs: 45000 };
    if (!call.isGroup) opts.blockable = callerId;

    if (!call.isGroup) {
      await sendNotificationToUser(
        call.receiverId,
        callerName,
        `Incoming ${label.toLowerCase()}`,
        base,
        opts,
      );
      return;
    }

    const groupDoc = await db.collection("groups").doc(call.groupId).get();
    if (!groupDoc.exists) return;
    const group = groupDoc.data();
    await Promise.all(
      (group.members || [])
        .filter((uid) => uid !== callerId)
        .map((uid) =>
          sendNotificationToUser(
            uid,
            callerName,
            `Incoming ${label.toLowerCase()} · ${group.name}`,
            {
              ...base,
              groupId: call.groupId,
              groupName: group.name,
              isGroup: "true",
            },
            opts,
          ),
        ),
    );
  });

// ─── Call Status Changed ──────────────────────────────────────────────────────
// Stops the ringing notification on the callee's phone once the call is no
// longer ringing, and raises a "missed call" if the caller gave up.
exports.onCallStatusChanged = functions.firestore
  .document("calls/{callId}")
  .onUpdate(async (change, context) => {
    const before = change.before.data();
    const after = change.after.data();
    if (before.status === after.status) return;
    if (before.status !== "ringing") return;

    const missed = after.status === "ended" || after.status === "missed";
    const callerName = missed ? await userName(after.callerId) : "";
    const payload = {
      type: "call_ended",
      callId: context.params.callId,
      callerId: after.callerId,
      callerName: callerName,
      callType: after.type || "voice",
      missed: missed ? "true" : "false",
    };

    let targets = [];
    if (!after.isGroup) {
      targets = [after.receiverId];
    } else if (after.status === "ended") {
      targets = (after.receiverIds || []).filter(
        (uid) => uid !== after.callerId,
      );
    }
    await Promise.all(
      targets
        .filter(Boolean)
        .map((uid) =>
          sendNotificationToUser(uid, "", "", payload, {
            silent: true,
            ttlMs: 60000,
          }),
        ),
    );
  });

// ─── Housekeeping ─────────────────────────────────────────────────────────────
// Messages live on the phones. The relay only holds what has not been
// delivered yet; anything nobody collected within 30 days expires (the same
// rule WhatsApp uses), and finished call documents are removed.
async function deleteQuery(query) {
  let total = 0;
  // eslint-disable-next-line no-constant-condition
  while (true) {
    const snap = await query.limit(300).get();
    if (snap.empty) break;
    const batch = db.batch();
    snap.docs.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
    total += snap.size;
    if (snap.size < 300) break;
  }
  return total;
}

// ─── Chat media: delete once everyone has it ────────────────────────────────
// mediaRelay/{file} lists who still has to download a chat file. Recipients
// take themselves off after downloading; when nobody is left, the file is
// deleted from Storage (the phones keep their own copies).
exports.onMediaRelayDone = functions.firestore
  .document("mediaRelay/{id}")
  .onWrite(async (change) => {
    if (!change.after.exists) return;
    const data = change.after.data();
    const pending = data.pending || [];
    if (pending.length > 0) return;
    const path = data.path || "";
    // Only relayed chat files, never stories or profile photos.
    if (!path.startsWith("chat_images/") && !path.startsWith("chat_videos/")) {
      return;
    }
    try {
      await admin.storage().bucket().file(path).delete();
    } catch (error) {
      if (error.code !== 404) {
        console.error("onMediaRelayDone: could not delete", path, error);
        return; // keep the record; the daily clean-up retries via age
      }
    }
    await change.after.ref.delete();
  });

// ─── Call links ─────────────────────────────────────────────────────────────
// Anyone signed in with the link may join: they are added to the call's
// receiverIds, which is what getLiveKitToken checks.
exports.joinCallLink = functions.https.onCall(async (data, context) => {
  const uid = context.auth && context.auth.uid;
  if (!uid) {
    throw new functions.https.HttpsError("unauthenticated", "Sign in first");
  }
  const code = String((data && data.code) || "").trim();
  if (!/^[a-z0-9]{6,32}$/.test(code)) {
    throw new functions.https.HttpsError("invalid-argument", "Bad link");
  }
  const found = await db
    .collection("calls")
    .where("linkCode", "==", code)
    .limit(1)
    .get();
  if (found.empty) {
    throw new functions.https.HttpsError("not-found", "Link not found");
  }
  const doc = found.docs[0];
  const call = doc.data();
  const until = call.expiresAt && call.expiresAt.toMillis();
  if (!call.isLink || (until && until < Date.now())) {
    throw new functions.https.HttpsError("not-found", "Link expired");
  }
  if (call.callerId !== uid) {
    await doc.ref.update({
      receiverIds: admin.firestore.FieldValue.arrayUnion(uid),
    });
  }
  return {
    id: doc.id,
    callerId: call.callerId,
    receiverIds: [...(call.receiverIds || []), uid],
    isGroup: true,
    isLink: true,
    linkCode: code,
    type: call.type,
    status: "accepted",
    roomName: call.roomName,
  };
});

// ─── Group invite links ─────────────────────────────────────────────────────
// action "info": what the link leads to (name, photo, member count).
// action "join": joins (or asks the admins, when approval is on).
// The server checks the code, so knowing a group's id is not enough to join.
exports.groupInvite = functions.https.onCall(async (data, context) => {
  const uid = context.auth && context.auth.uid;
  if (!uid) {
    throw new functions.https.HttpsError("unauthenticated", "Sign in first");
  }
  const code = String((data && data.code) || "").trim();
  if (!/^[A-Za-z0-9]{6,32}$/.test(code)) {
    throw new functions.https.HttpsError("invalid-argument", "Bad link");
  }
  const found = await db
    .collection("groups")
    .where("inviteCode", "==", code)
    .limit(1)
    .get();
  if (found.empty) {
    throw new functions.https.HttpsError("not-found", "Link reset or expired");
  }
  const doc = found.docs[0];
  const g = doc.data();
  const members = g.members || [];
  const info = {
    groupId: doc.id,
    name: g.name || "",
    image: g.image || "",
    // Encrypted group photo (newer app versions read this first).
    photo: g.photo || "",
    description: g.description || "",
    memberCount: members.length,
    approveMembers: g.approveMembers === true,
    isMember: members.includes(uid),
  };
  if (data.action !== "join" || info.isMember) return info;

  if (g.approveMembers === true) {
    await doc.ref.collection("requests").doc(uid).set({
      at: admin.firestore.FieldValue.serverTimestamp(),
    });
    return { ...info, requested: true };
  }
  await doc.ref.update({
    members: admin.firestore.FieldValue.arrayUnion(uid),
    pastMembers: admin.firestore.FieldValue.arrayRemove(uid),
    // "Asha joined using this group's invite link" in the chat.
    events: admin.firestore.FieldValue.arrayUnion({
      t: "joined",
      u: uid,
      by: "",
      at: Date.now(),
    }),
    [`unreadCount.${uid}`]: 0,
  });
  return { ...info, isMember: true };
});

// ─── Scheduled messages ─────────────────────────────────────────────────────
// The app seals a scheduled message when it is written and parks it in
// scheduledMessages/{id}. Every minute, the ones that are due are moved into
// the normal relay (which also sends the push) and the chat list updated.
exports.sendScheduledMessages = functions.pubsub
  .schedule("every 1 minutes")
  .onRun(async () => {
    const due = await db
      .collection("scheduledMessages")
      .where("sendAt", "<=", admin.firestore.Timestamp.now())
      .limit(200)
      .get();
    for (const doc of due.docs) {
      const s = doc.data();
      try {
        const batch = db.batch();
        const relay = s.isGroup
          ? db.collection("groupMessages").doc(s.convId).collection("msgs")
          : db.collection("messages").doc(s.convId).collection("msgs");
        const now = admin.firestore.FieldValue.serverTimestamp();
        batch.set(relay.doc(doc.id), {
          ...s.relay,
          timestamp: now,
          expireAt: admin.firestore.Timestamp.fromMillis(
            Date.now() + 30 * 24 * 60 * 60 * 1000,
          ),
        });
        const summary = {
          lastMessage: "[e2e]",
          lastMessageTime: now,
          lastMessageSenderId: s.senderId,
          lastMessageClientTs: s.relay.clientTs || Date.now(),
        };
        let recipients = s.recipients || [];
        if (s.isGroup) {
          // Left / removed since it was scheduled: it is not sent, and
          // nobody outside the group is counted.
          const g = await db.collection("groups").doc(s.convId).get();
          const members = (g.exists && g.get("members")) || [];
          if (!members.includes(s.senderId)) {
            await doc.ref.delete();
            continue;
          }
          recipients = recipients.filter((r) => members.includes(r));
        }
        if (s.isGroup) {
          const update = { ...summary };
          for (const r of recipients) {
            update[`unreadCount.${r}`] =
              admin.firestore.FieldValue.increment(1);
          }
          batch.update(db.collection("groups").doc(s.convId), update);
        } else {
          const unread = {};
          for (const r of recipients) {
            unread[r] = admin.firestore.FieldValue.increment(1);
          }
          batch.set(
            db.collection("chats").doc(s.convId),
            {
              ...summary,
              participants: [s.senderId, ...recipients],
              unreadCount: unread,
              hiddenFor: admin.firestore.FieldValue.arrayRemove(
                s.senderId,
                ...recipients,
              ),
            },
            { merge: true },
          );
        }
        batch.delete(doc.ref);
        await batch.commit();
      } catch (error) {
        console.error("sendScheduledMessages:", doc.id, error);
      }
    }
    return null;
  });

exports.cleanupRelay = functions
  .runWith({ timeoutSeconds: 300, memory: "256MB" })
  .pubsub.schedule("every 24 hours")
  .onRun(async () => {
    const now = admin.firestore.Timestamp.now();
    let removed = 0;

    // "People nearby" entries left behind by a phone that was switched off
    // while the screen was open.
    removed += await deleteQuery(
      db.collection("nearby").where("at", "<",
        admin.firestore.Timestamp.fromMillis(Date.now() - 6 * 3600 * 1000)),
    );

    // Relay documents carry `expireAt` (30 days).
    const chats = await db.collection("chats").select().get();
    for (const chat of chats.docs) {
      removed += await deleteQuery(
        db
          .collection("messages")
          .doc(chat.id)
          .collection("msgs")
          .where("expireAt", "<", now),
      );
    }
    const groups = await db.collection("groups").select().get();
    for (const group of groups.docs) {
      removed += await deleteQuery(
        db
          .collection("groupMessages")
          .doc(group.id)
          .collection("msgs")
          .where("expireAt", "<", now),
      );
    }

    const dayAgo = admin.firestore.Timestamp.fromMillis(
      Date.now() - 24 * 60 * 60 * 1000,
    );
    const calls = await deleteQuery(
      db.collection("calls").where("createdAt", "<", dayAgo),
    );

    // Chat photos, videos, voice notes and documents are only a relay too:
    // they stay on the phones. Files older than 30 days are removed from
    // Storage (WhatsApp does the same); a phone that never fetched one by
    // then can no longer download it.
    // Tracking records of files nobody fetched within 30 days (the files
    // themselves are removed just below).
    const staleRelays = await db
      .collection("mediaRelay")
      .where(
        "updatedAt",
        "<",
        admin.firestore.Timestamp.fromMillis(
          Date.now() - 30 * 24 * 60 * 60 * 1000,
        ),
      )
      .limit(400)
      .get();
    await Promise.all(staleRelays.docs.map((d) => d.ref.delete()));

    let files = 0;
    try {
      const bucket = admin.storage().bucket();
      const cutoff = Date.now() - 30 * 24 * 60 * 60 * 1000;
      for (const prefix of ["chat_images/", "chat_videos/"]) {
        let query = { prefix, maxResults: 500, autoPaginate: false };
        while (query) {
          const [list, next] = await bucket.getFiles(query);
          for (const file of list) {
            const created = Date.parse(file.metadata.timeCreated || "");
            if (created && created < cutoff) {
              await file.delete().catch(() => {});
              files++;
            }
          }
          query = next;
        }
      }
    } catch (error) {
      console.error("cleanupRelay: media sweep failed", error);
    }

    console.log(
      `cleanupRelay: ${removed} expired messages, ${calls} calls, ` +
        `${files} media files`,
    );
    return null;
  });

// Encrypted media references look like "enc1:<key>:<download URL>"; this
// gives the download URL (or the plain URL unchanged).
function plainUrl(ref) {
  if (typeof ref !== "string" || !ref) return "";
  if (!ref.startsWith("enc1:")) return ref;
  const i = ref.indexOf(":", 5);
  return i < 0 ? "" : ref.slice(i + 1);
}

// ─── Auto-delete expired stories ─────────────────────────────────────────────
exports.deleteExpiredStories = functions
  .runWith({ timeoutSeconds: 300, memory: "256MB" })
  .pubsub
  .schedule("every 1 hours")
  .onRun(async () => {
    const now = admin.firestore.Timestamp.now();
    const bucket = admin.storage().bucket();

    const deleteFile = async (url) => {
      url = plainUrl(url);
      if (!url) return;
      try {
        const path = decodeURIComponent(url.split("/o/")[1].split("?")[0]);
        await bucket
          .file(path)
          .delete()
          .catch(() => {});
      } catch (_) {
        // malformed URL — nothing to delete
      }
    };

    // Stories whose 24 hours are over and that were not kept on the profile.
    // Only those carry `deleteAt`; kept stories (and old posts) have none.
    const expired = await db
      .collection("stories")
      .where("deleteAt", "<=", now)
      .limit(300)
      .get();
    for (const doc of expired.docs) {
      const data = doc.data();
      await deleteFile(data.imageUrl);
      await deleteFile(data.thumbnailUrl);
      // Encrypted stories (newer app versions).
      await deleteFile(data.media);
      // A story's music clip.
      await deleteFile(data.music);
      await deleteFile(data.thumb);
      for (const sub of ["likes", "views"]) {
        const rows = await doc.ref.collection(sub).get();
        await Promise.all(rows.docs.map((d) => d.ref.delete()));
      }
      await doc.ref.delete();
    }
    console.log(`deleteExpiredStories: removed ${expired.size} stories`);

    // Once a day (first run after midnight UTC): story files that no story
    // uses any more (upload finished but the story was never posted, or the
    // file could not be deleted with its story).
    if (new Date().getUTCHours() === 0) {
      let orphans = 0;
      try {
        const cutoff = Date.now() - 48 * 60 * 60 * 1000;
        const byUser = new Map();
        let query = { prefix: "story_images/", maxResults: 500, autoPaginate: false };
        while (query) {
          const [list, next] = await bucket.getFiles(query);
          for (const file of list) {
            const created = Date.parse(file.metadata.timeCreated || "");
            if (!created || created > cutoff) continue;
            const uid = file.name.split("/")[1];
            if (!uid) continue;
            if (!byUser.has(uid)) byUser.set(uid, []);
            byUser.get(uid).push(file);
          }
          query = next;
        }
        for (const [uid, files] of byUser) {
          const stories = await db
            .collection("stories")
            .where("userId", "==", uid)
            .select("imageUrl", "thumbnailUrl", "media", "thumb", "music")
            .get();
          const used = new Set();
          for (const d of stories.docs) {
            for (const raw of [
              d.get("imageUrl"), d.get("thumbnailUrl"), d.get("media"), d.get("thumb"),
              d.get("music"),
            ]) {
              const url = plainUrl(raw);
              if (!url || !url.includes("/o/")) continue;
              used.add(decodeURIComponent(url.split("/o/")[1].split("?")[0]));
            }
          }
          for (const file of files) {
            if (used.has(file.name)) continue;
            await file.delete().catch(() => {});
            orphans++;
          }
        }
      } catch (error) {
        console.error("deleteExpiredStories: orphan sweep failed", error);
      }
      console.log(`deleteExpiredStories: removed ${orphans} unused story files`);
    }

    return null;
  });

// ── Two-step verification PIN ───────────────────────────────────────────────
// The PIN is only ever compared here: security/{uid} is closed to clients.
// Actions: status, set {pin}, disable {pin}, verify {pin}, forgot,
// setEmail {pin, email}, removeEmail {pin}, recoverStart, recoverFinish.
// Five wrong PINs lock checking for an hour. "Forgot" lets the PIN be
// removed after seven days, so an owner who forgets it is never locked out
// for good, while someone holding a stolen SIM has to wait a week.
//
// Recovery email (optional, set with the PIN). The address is NOT put on
// the user's own sign-in account (changing an account's email makes
// Firebase sign it out everywhere). It lives on a separate holder account
// "recovery_<uid>" that nobody signs in to; Firebase's own verification
// email, sent by the server, proves the address is real. Forgot PIN marks
// it unverified again and sends a new link; once that link has been opened
// (within an hour) the PIN is removed at once. The phone holding the
// account is alerted when this starts, so a stolen SIM alone is not enough.
const crypto = require("crypto");
const PIN_RESET_WAIT_MS = 7 * 24 * 60 * 60 * 1000;
const RECOVER_WINDOW_MS = 60 * 60 * 1000;
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

function maskEmail(email) {
  const [user, domain] = String(email).split("@");
  if (!domain) return "";
  const keep = user.slice(0, Math.min(2, Math.max(1, user.length - 1)));
  return `${keep}${"•".repeat(Math.min(6, Math.max(2, user.length - keep.length)))}@${domain}`;
}

const recoveryUid = (uid) => `recovery_${uid}`;

/** Calls the Identity Toolkit REST API as the project (admin rights). */
async function identityToolkit(path, body) {
  const { access_token: token } =
    await admin.app().options.credential.getAccessToken();
  const project = process.env.GCLOUD_PROJECT ||
    JSON.parse(process.env.FIREBASE_CONFIG || "{}").projectId;
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/projects/${project}/${path}`,
    {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
    },
  );
  const json = await res.json().catch(() => ({}));
  if (!res.ok) {
    throw new Error((json.error && json.error.message) || `HTTP ${res.status}`);
  }
  return json;
}

/**
 * Points the holder account at [email] (unverified) and has Firebase email
 * it a verification link. Throws HttpsError("already-exists") if another
 * account uses the address.
 */
async function sendRecoveryLink(uid, email) {
  const rid = recoveryUid(uid);
  try {
    await admin.auth().updateUser(rid, {
      email, emailVerified: false, disabled: false,
    });
  } catch (e) {
    if (e.code === "auth/user-not-found") {
      try {
        await admin.auth().createUser({ uid: rid, email, emailVerified: false });
      } catch (err) {
        if (err.code === "auth/email-already-exists") {
          throw new functions.https.HttpsError("already-exists", "email-used");
        }
        throw err;
      }
    } else if (e.code === "auth/email-already-exists") {
      throw new functions.https.HttpsError("already-exists", "email-used");
    } else {
      throw e;
    }
  }
  try {
    // Firebase sends a verification email only for a signed-in account, so
    // the server signs in as the holder for this one call.
    const key = process.env.AUTH_API_KEY;
    const signIn = await fetch(
      "https://identitytoolkit.googleapis.com/v1/" +
        `accounts:signInWithCustomToken?key=${key}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          token: await admin.auth().createCustomToken(rid),
          returnSecureToken: true,
        }),
      },
    ).then((r) => r.json());
    if (!signIn.idToken) {
      throw new Error((signIn.error && signIn.error.message) || "no id token");
    }
    const sent = await fetch(
      `https://identitytoolkit.googleapis.com/v1/accounts:sendOobCode?key=${key}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          requestType: "VERIFY_EMAIL",
          idToken: signIn.idToken,
        }),
      },
    ).then((r) => r.json());
    if (sent.error) throw new Error(sent.error.message);
  } catch (e) {
    console.error("recovery email not sent", e.message);
    throw new functions.https.HttpsError("unavailable", "email-not-sent");
  }
}

/** True once the link sent to [email] has been opened. */
async function recoveryVerified(uid, email) {
  const user = await admin.auth().getUser(recoveryUid(uid)).catch(() => null);
  return !!(user && user.emailVerified && user.email === email);
}

/**
 * Forgets the recovery email: deletes the holder account, and takes any
 * email off the user's own sign-in account.
 */
async function dropRecovery(uid) {
  await admin.auth().deleteUser(recoveryUid(uid)).catch(() => {});
  const user = await admin.auth().getUser(uid).catch(() => null);
  if (user && user.email) {
    await identityToolkit("accounts:update", {
      localId: uid,
      deleteAttribute: ["EMAIL"],
    }).catch((e) => console.log("account email not removed", e.message));
  }
}

async function securityAlert(uid, title, body) {
  try {
    const user = (await db.collection("users").doc(uid).get()).data() || {};
    if (!user.fcmToken) return;
    await admin.messaging().send({
      token: user.fcmToken,
      data: { type: "security_alert", at: String(Date.now()) },
      notification: { title, body },
      android: {
        priority: "high",
        notification: { channelId: "amigos_security" },
      },
    });
  } catch (e) {
    console.log("security alert not sent", e.message);
  }
}

function pinHash(uid, pin, salt) {
  return crypto
    .pbkdf2Sync(`${uid}:${pin}`, salt, 120000, 32, "sha256")
    .toString("hex");
}

exports.twoStep = functions.https.onCall(async (data, context) => {
  const uid = context.auth && context.auth.uid;
  if (!uid) {
    throw new functions.https.HttpsError("unauthenticated", "Sign in first");
  }
  const action = String((data && data.action) || "status");
  const pin = String((data && data.pin) || "");
  const ref = db.collection("security").doc(uid);
  const snap = await ref.get();
  const sec = snap.data() || {};
  const enabled = !!sec.hash;
  const now = Date.now();
  const resetAt = sec.resetAt ? sec.resetAt.toMillis() : 0;

  // The recovery email counts once its link has been opened.
  let emailVerified = !!sec.emailVerified;
  if (sec.recoveryEmail && !emailVerified && !sec.recoverAt &&
    await recoveryVerified(uid, sec.recoveryEmail)) {
    emailVerified = true;
    await ref.set({ emailVerified: true }, { merge: true });
  }

  if (action === "status") {
    return {
      enabled,
      resetAt: resetAt || null,
      canReset: enabled && resetAt > 0 && now >= resetAt,
      email: sec.recoveryEmail ? maskEmail(sec.recoveryEmail) : null,
      emailVerified,
    };
  }

  if (action === "recoverStart") {
    if (!enabled) return { enabled: false };
    if (!sec.recoveryEmail || !emailVerified) {
      throw new functions.https.HttpsError("failed-precondition", "no-email");
    }
    // A fresh link must be opened: the address counts as verified again
    // only when it is.
    await sendRecoveryLink(uid, sec.recoveryEmail);
    await ref.set({
      recoverAt: admin.firestore.Timestamp.fromMillis(now),
    }, { merge: true });
    await securityAlert(
      uid,
      "PIN removal requested",
      "Someone asked to remove your Amigos two-step PIN by email. If this " +
        "wasn't you, don't open the email link.",
    );
    return { enabled: true, email: maskEmail(sec.recoveryEmail) };
  }

  if (action === "recoverFinish") {
    if (!enabled) return { removed: true };
    const started = sec.recoverAt ? sec.recoverAt.toMillis() : 0;
    if (!started || now - started > RECOVER_WINDOW_MS) {
      throw new functions.https.HttpsError("deadline-exceeded", "expired");
    }
    if (!(await recoveryVerified(uid, sec.recoveryEmail))) {
      return { removed: false };
    }
    await ref.delete();
    await dropRecovery(uid);
    return { removed: true };
  }

  if (action === "forgot") {
    if (!enabled) return { enabled: false };
    if (resetAt > 0 && now >= resetAt) {
      await ref.delete();
      await dropRecovery(uid);
      return { enabled: false, removed: true };
    }
    const at = resetAt || now + PIN_RESET_WAIT_MS;
    if (!resetAt) {
      await ref.set({
        resetAt: admin.firestore.Timestamp.fromMillis(at),
      }, { merge: true });
    }
    return { enabled: true, resetAt: at };
  }

  const lockedUntil = sec.lockedUntil ? sec.lockedUntil.toMillis() : 0;
  if (lockedUntil > now) {
    throw new functions.https.HttpsError(
      "resource-exhausted", "Too many tries", { lockedUntil });
  }

  const check = async () => {
    if (!enabled) return true;
    if (pinHash(uid, pin, sec.salt) === sec.hash) {
      await ref.set({
        tries: 0,
        lockedUntil: admin.firestore.FieldValue.delete(),
        resetAt: admin.firestore.FieldValue.delete(),
      }, { merge: true });
      return true;
    }
    const tries = (sec.tries || 0) + 1;
    await ref.set({
      tries: tries >= 5 ? 0 : tries,
      ...(tries >= 5 ? {
        lockedUntil: admin.firestore.Timestamp.fromMillis(now + 3600 * 1000),
      } : {}),
    }, { merge: true });
    return false;
  };

  if (action === "verify") {
    return { ok: await check() };
  }

  if (action === "set") {
    if (!/^[0-9]{6}$/.test(String((data && data.newPin) || ""))) {
      throw new functions.https.HttpsError("invalid-argument", "6 digits");
    }
    // Changing an existing PIN needs the old one.
    if (enabled && !(await check())) return { ok: false };
    const salt = crypto.randomBytes(16).toString("hex");
    // Merged: a recovery email set earlier stays.
    await ref.set({
      hash: pinHash(uid, String(data.newPin), salt),
      salt,
      tries: 0,
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      resetAt: admin.firestore.FieldValue.delete(),
      recoverAt: admin.firestore.FieldValue.delete(),
      lockedUntil: admin.firestore.FieldValue.delete(),
    }, { merge: true });
    return { ok: true };
  }

  if (action === "setEmail") {
    if (!enabled) {
      throw new functions.https.HttpsError("failed-precondition", "no-pin");
    }
    const email = String((data && data.email) || "").trim().toLowerCase();
    if (!EMAIL_RE.test(email) || email.length > 200) {
      throw new functions.https.HttpsError("invalid-argument", "email");
    }
    if (!(await check())) return { ok: false };
    // Never on the user's own account (that would sign it out).
    await dropRecovery(uid);
    await sendRecoveryLink(uid, email);
    await ref.set({
      recoveryEmail: email,
      emailVerified: false,
      recoverAt: admin.firestore.FieldValue.delete(),
    }, { merge: true });
    return { ok: true, email: maskEmail(email) };
  }

  if (action === "resendEmail") {
    if (!sec.recoveryEmail) {
      throw new functions.https.HttpsError("failed-precondition", "no-email");
    }
    if (emailVerified) return { ok: true, verified: true };
    await sendRecoveryLink(uid, sec.recoveryEmail);
    return { ok: true };
  }

  if (action === "removeEmail") {
    if (!(await check())) return { ok: false };
    await dropRecovery(uid);
    await ref.set({
      recoveryEmail: admin.firestore.FieldValue.delete(),
      emailVerified: admin.firestore.FieldValue.delete(),
      recoverAt: admin.firestore.FieldValue.delete(),
    }, { merge: true });
    return { ok: true };
  }

  if (action === "disable") {
    if (!(await check())) return { ok: false };
    await ref.delete();
    await dropRecovery(uid);
    return { ok: true };
  }

  throw new functions.https.HttpsError("invalid-argument", "Unknown action");
});

// ── Login alerts ────────────────────────────────────────────────────────────
// When the account signs in on another phone, the phone that held the seat
// is told, by push, where and when (it is signed out at the same moment).
exports.onSessionChanged = functions.firestore
  .document("users/{uid}")
  .onUpdate(async (change) => {
    const before = change.before.data() || {};
    const after = change.after.data() || {};
    if (!before.session || before.session === after.session) return;
    // The same phone signing in again (e.g. switching accounts back).
    if (before.sessionInstall && before.sessionInstall === after.sessionInstall) {
      return;
    }
    const token = before.fcmToken;
    if (!token) return;
    const device = String(after.sessionDevice || "another phone");
    try {
      await admin.messaging().send({
        token,
        data: {
          type: "login_alert",
          device,
          at: String(Date.now()),
        },
        notification: {
          title: "New sign-in to your Amigos account",
          body: `Signed in on ${device}. This phone was signed out. ` +
            "If this wasn't you, sign in again and turn on two-step PIN.",
        },
        android: {
          priority: "high",
          notification: { channelId: "amigos_security" },
        },
      });
    } catch (e) {
      console.log("login alert not sent", e.message);
    }
  });

// ── Switch account ──────────────────────────────────────────────────────────
// A phone can keep several accounts and switch between them without a new
// SMS code. When an account signs in, the phone registers a random secret
// (only its SHA-256 is stored, in accountKeys/{uid}, closed to clients).
// To switch back later it trades {uid, device, secret} for a sign-in token.
// That works only while this phone still holds the account's seat: once
// another phone has signed in (users/{uid}.sessionInstall changed), the
// saved account needs the SMS code again. The app asks for the two-step
// PIN after switching, like after an SMS sign-in.
//
// createCustomToken needs the functions' service account to hold the
// "Service Account Token Creator" role (see the release notes).
const MAX_SAVED_PHONES = 5;

function keyHash(uid, device, secret) {
  return crypto
    .createHash("sha256")
    .update(`${uid}:${device}:${secret}`)
    .digest("hex");
}

exports.accountSwitch = functions.https.onCall(async (data, context) => {
  const action = String((data && data.action) || "");
  const device = String((data && data.device) || "").slice(0, 64);
  const secret = String((data && data.secret) || "");
  if (!device || device.length < 8) {
    throw new functions.https.HttpsError("invalid-argument", "device");
  }

  if (action === "register" || action === "forget") {
    const uid = context.auth && context.auth.uid;
    if (!uid) {
      throw new functions.https.HttpsError("unauthenticated", "Sign in first");
    }
    const ref = db.collection("accountKeys").doc(uid);
    if (action === "forget") {
      await ref.set({
        [`devices.${device}`]: admin.firestore.FieldValue.delete(),
      }, { merge: true }).catch(() => {});
      return { ok: true };
    }
    if (secret.length < 32) {
      throw new functions.https.HttpsError("invalid-argument", "secret");
    }
    const snap = await ref.get();
    const devices = { ...((snap.data() || {}).devices || {}) };
    devices[device] = {
      hash: keyHash(uid, device, secret),
      at: admin.firestore.Timestamp.now(),
    };
    // Keep the most recent few phones only.
    const ids = Object.keys(devices).sort(
      (a, b) => devices[b].at.toMillis() - devices[a].at.toMillis(),
    );
    for (const id of ids.slice(MAX_SAVED_PHONES)) delete devices[id];
    await ref.set({ devices });
    return { ok: true };
  }

  if (action === "token") {
    const uid = String((data && data.uid) || "");
    if (!uid || secret.length < 32) {
      throw new functions.https.HttpsError("invalid-argument", "uid");
    }
    const [keys, user] = await Promise.all([
      db.collection("accountKeys").doc(uid).get(),
      db.collection("users").doc(uid).get(),
    ]);
    const entry = ((keys.data() || {}).devices || {})[device];
    const expected = entry && entry.hash;
    const given = keyHash(uid, device, secret);
    if (
      !expected ||
      expected.length !== given.length ||
      !crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(given))
    ) {
      throw new functions.https.HttpsError("permission-denied", "not-saved");
    }
    // Another phone has signed in since: this one must use the SMS code.
    const seat = (user.data() || {}).sessionInstall;
    if (seat && seat !== device) {
      throw new functions.https.HttpsError("failed-precondition", "replaced");
    }
    const token = await admin.auth().createCustomToken(uid);
    return { token };
  }

  throw new functions.https.HttpsError("invalid-argument", "action");
});

// ── Delete account ──────────────────────────────────────────────────────────
// Settings → Delete account. Removes everything the server holds about the
// caller: profile, username, friends and requests, stories (and their
// files), my likes / views on others' stories, highlights, notifications,
// group memberships and join requests, live location shares, chat relays
// still waiting, saved-phone keys, PIN, and finally the sign-in itself. Messages
// already delivered live only on people's phones and are not reachable.
// The two-step PIN is checked here when it is on.
exports.deleteAccount = functions
  .runWith({ timeoutSeconds: 300, memory: "512MB" })
  .https.onCall(async (data, context) => {
    const uid = context.auth && context.auth.uid;
    if (!uid) {
      throw new functions.https.HttpsError("unauthenticated", "Sign in first");
    }
    const sec = (await db.collection("security").doc(uid).get()).data() || {};
    if (sec.hash) {
      const pin = String((data && data.pin) || "");
      if (pinHash(uid, pin, sec.salt) !== sec.hash) {
        throw new functions.https.HttpsError("permission-denied", "pin");
      }
    }
    const bucket = admin.storage().bucket();
    const del = (ref) => ref.delete().catch(() => {});

    // Deletes those of [refs] that exist (one read per 100, no blind writes).
    const deleteExisting = async (refs) => {
      for (let i = 0; i < refs.length; i += 100) {
        const snaps = await db.getAll(...refs.slice(i, i + 100));
        await Promise.all(snaps.filter((d) => d.exists).map((d) => del(d.ref)));
      }
    };

    // Friends (both directions) and friend requests.
    const friends = await db.collection("friends").doc(uid).collection("list").get();
    for (const f of friends.docs) {
      await del(db.collection("friends").doc(f.id).collection("list").doc(uid));
      await del(f.ref);
    }
    await del(db.collection("friends").doc(uid));
    await deleteQuery(db.collection("friendRequests").where("senderId", "==", uid));
    await deleteQuery(db.collection("friendRequests").where("receiverId", "==", uid));

    // Stories, their likes / views, and the files.
    const stories = await db.collection("stories").where("userId", "==", uid).get();
    for (const s of stories.docs) {
      for (const sub of ["likes", "views"]) {
        await deleteQuery(s.ref.collection(sub));
      }
      await del(s.ref);
    }
    await bucket.deleteFiles({ prefix: `story_images/${uid}/` }).catch(() => {});

    // My likes and views on other people's stories (kept stories stay past
    // 24 hours, and so would these). Their ids are my uid.
    const allStories = await db.collection("stories").select().get();
    await deleteExisting(allStories.docs.flatMap((d) => [
      d.ref.collection("likes").doc(uid),
      d.ref.collection("views").doc(uid),
    ]));
    await deleteQuery(db.collection("highlights").doc(uid).collection("list"));
    await deleteQuery(db.collection("notifications").doc(uid).collection("list"));

    // Requests to join groups I am not in yet.
    const allGroups = await db.collection("groups").select().get();
    await deleteExisting(
      allGroups.docs.map((d) => d.ref.collection("requests").doc(uid)),
    );

    // Groups: leave every group (a group left empty is removed, with its
    // photo). My live location share in each goes too.
    const groups = await db.collection("groups")
      .where("members", "array-contains", uid).get();
    for (const g of groups.docs) {
      await del(db.collection("liveLocations").doc(g.id)
        .collection("shares").doc(uid));
      const members = (g.get("members") || []).filter((m) => m !== uid);
      if (members.length === 0) {
        await deleteQuery(db.collection("groupMessages").doc(g.id).collection("msgs"));
        await deleteQuery(g.ref.collection("requests"));
        await deleteQuery(db.collection("liveLocations").doc(g.id).collection("shares"));
        for (const ext of ["enc", "jpg"]) {
          await bucket.file(`group_pictures/${g.id}.${ext}`).delete().catch(() => {});
        }
        await del(g.ref);
        continue;
      }
      const admins = (g.get("admins") || []).filter((m) => m !== uid);
      await g.ref.update({
        members,
        admins: admins.length ? admins : [members[0]],
      }).catch(() => {});
    }

    // One-to-one chats: relays not yet collected, and the chat entries.
    const chats = await db.collection("chats")
      .where("participants", "array-contains", uid).get();
    for (const c of chats.docs) {
      await deleteQuery(db.collection("messages").doc(c.id).collection("msgs"));
      await del(db.collection("liveLocations").doc(c.id)
        .collection("shares").doc(uid));
      await del(c.ref);
    }
    await deleteQuery(db.collection("scheduledMessages").where("senderId", "==", uid));

    // Username, profile photo, small per-user documents.
    await deleteQuery(db.collection("usernames").where("uid", "==", uid));
    // Every photo they ever saved: profile_pictures/<uid>/<time>.enc (plus
    // the single files older versions wrote).
    await bucket.deleteFiles({prefix: `profile_pictures/${uid}/`})
      .catch(() => {});
    await bucket.file(`profile_pictures/${uid}.jpg`).delete().catch(() => {});
    await bucket.file(`profile_pictures/${uid}.enc`).delete().catch(() => {});
    for (const col of ["nearby", "security", "accountKeys"]) {
      await del(db.collection(col).doc(uid));
    }
    await del(db.collection("users").doc(uid));

    // The recovery email's holder account goes too.
    await admin.auth().deleteUser(recoveryUid(uid)).catch(() => {});
    // The sign-in last. If it cannot be removed the app must hear so (and
    // can try again: everything above is safe to repeat), not be told the
    // account is gone while it can still be signed into.
    try {
      await admin.auth().deleteUser(uid);
    } catch (e) {
      if (e.code !== "auth/user-not-found") {
        console.error("deleteAccount: auth user not removed", e.message);
        throw new functions.https.HttpsError(
          "internal",
          "The sign-in could not be removed",
        );
      }
    }
    console.log(`deleteAccount: removed ${uid}`);
    return { ok: true };
  });
