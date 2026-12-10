import 'live_query.dart';
import 'telemetry.dart';
import 'storage_service.dart';
import 'e2e/chunked_media.dart';
import 'app_folders.dart';
import 'background.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'media_relay.dart';
import '../models/message_model.dart';
import 'app_settings.dart';
import 'e2e/e2e_service.dart';
import 'e2e/signal_protocol.dart';
import 'local_db.dart';

/// WhatsApp-style messaging: the phone owns the history, Firebase is only the
/// post office.
///
///   send      → message is written to the local database first (shows up
///               instantly, even offline), then dropped into a Firestore
///               "relay" document addressed to the recipients (`pendingFor`).
///   receive   → each recipient's device copies the relay document into its
///               own database, removes itself from `pendingFor`, and the
///               document is deleted once nobody is waiting for it.
///   receipts  → devices publish "delivered up to" / "read up to" watermarks
///               on the chat document; ticks are computed from those.
class ChatRepository {
  ChatRepository._();
  static final ChatRepository instance = ChatRepository._();

  static const int _relayVersion = 2;

  /// Stored as the chat's `lastMessage` for encrypted messages: the server
  /// must not see the text, so lists read the preview from the device.
  static const String encryptedMarker = '[e2e]';
  static const Duration _relayTtl = Duration(days: 30);

  final FirebaseFirestore _fs = FirebaseFirestore.instance;
  final LocalDb _db = LocalDb.instance;

  final StreamController<String> _changes =
      StreamController<String>.broadcast();

  String? _uid;
  String? _mediaDir;
  String? _thumbDir;

  /// Where media lived before it moved to Android/media (read until moved).
  Future<void>? _readyFlight;

  final Map<String, Future<void>> _locks = {};
  final Map<String, int> _checkedAt = {};
  final Set<String> _live = {};
  final Set<String> _downloading = {};

  /// Downloads that failed lately: when, and whether the file is gone from
  /// the server for good (the sender has to send it again).
  final Map<String, ({DateTime at, bool gone})> _failed = {};
  final List<StreamSubscription> _autoSubs = [];

  String get uid => _uid ?? FirebaseAuth.instance.currentUser!.uid;

  /// Emits the id of a conversation whenever its local messages change
  /// (`*` = everything changed, e.g. after a restore).
  Stream<String> get changes => _changes.stream;

  Stream<void> watch(String convId) =>
      _changes.stream.where((c) => c == convId || c == '*');

  void _notify(String convId) {
    if (!_changes.isClosed) _changes.add(convId);
  }

  // ── Download state (for the bubbles) ───────────────────────────────────────

  bool get downloadingAny => _downloading.isNotEmpty;

  bool isDownloading(String id) => _downloading.contains(id);

  /// The file can no longer be fetched (deleted from the server).
  bool downloadGone(String id) => _failed[id]?.gone == true;

  /// Whether a bubble may start a download by itself: nothing is running and
  /// the last attempt did not fail in the past minute.
  bool mayAutoDownload(String id) {
    if (_downloading.contains(id)) return false;
    final f = _failed[id];
    if (f == null) return true;
    return !f.gone &&
        DateTime.now().difference(f.at) > const Duration(minutes: 1);
  }

  /// The connection is back: downloads that failed may try again.
  void retryFailedDownloads() {
    if (_failed.isEmpty) return;
    _failed.removeWhere((_, f) => !f.gone);
    _notify('*');
  }

  Timer? _reconnectRetry;

  /// The phone is online again. Right after a network switch the server is
  /// often not reachable yet (Wi-Fi still joining, DNS not ready), so a
  /// single try can fail at once and leave the message failed. Failed sends
  /// and downloads are tried now and twice more shortly after.
  void onBackOnline() {
    void attempt() {
      retryFailedDownloads();
      unawaited(resendFailed());
    }

    _reconnectRetry?.cancel();
    attempt();
    var rounds = 0;
    _reconnectRetry = Timer.periodic(const Duration(seconds: 12), (t) {
      if (++rounds >= 2) t.cancel();
      attempt();
    });
  }

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  /// Opens the signed-in user's database. Cheap to call repeatedly.
  Future<void> ensureReady() {
    final current = FirebaseAuth.instance.currentUser?.uid;
    if (current == null) return Future.error(StateError('Not signed in'));
    if (_uid == current && _db.isOpen && _mediaDir != null) {
      return Future.value();
    }
    return _readyFlight ??= _init(
      current,
    ).whenComplete(() => _readyFlight = null);
  }

  Future<void> _init(String uid) async {
    await _db.open(uid);
    _mediaDir = (await AppFolders.media()).path;
    _thumbDir = (await AppFolders.thumbs()).path;
    // Quick: there is nothing to move except once, after an update.
    await AppFolders.rescueMisplaced();
    _uid = uid;

    // Create / load this install's encryption keys and publish the public
    // half, so people can message us securely straight away.
    try {
      await E2eService.instance.identity(uid);
    } catch (e) {
      debugPrint('encryption keys not ready: $e');
    }
  }

  /// Keeps every conversation's local copy fresh while the app is open:
  /// whenever a chat/group document reports a newer message than we have,
  /// that conversation is pulled down.
  void startAutoSync({
    required Stream<Iterable<({String id, DateTime? lastMessageTime})>> chats,
    required Stream<Iterable<({String id, DateTime? lastMessageTime})>> groups,
  }) {
    stopAutoSync();
    _autoSubs.add(
      chats.listen((list) {
        for (final c in list) {
          _maybeSync(c.id, false, c.lastMessageTime);
        }
      }, onError: (_) {}),
    );
    _autoSubs.add(
      groups.listen((list) {
        for (final g in list) {
          _maybeSync(g.id, true, g.lastMessageTime);
        }
      }, onError: (_) {}),
    );
    unawaited(_afterStart());
  }

  void stopAutoSync() {
    for (final s in _autoSubs) {
      s.cancel();
    }
    _autoSubs.clear();
  }

  /// Call on logout so the next account starts clean.
  Future<void> reset() async {
    stopAutoSync();
    _checkedAt.clear();
    _live.clear();
    E2eService.instance.reset();
    _uid = null;
    _mediaDir = null;
    _thumbDir = null;
    await _db.close();
  }

  Future<void> _afterStart() async {
    try {
      await ensureReady();
      await reconcilePending();
      await purgeExpired();
      unawaited(resendFailed());
    } catch (e) {
      debugPrint('ChatRepository start: $e');
    }
  }

  // ── Firestore locations ────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _relay(
    String convId,
    bool isGroup,
  ) => _fs
      .collection(isGroup ? 'groupMessages' : 'messages')
      .doc(convId)
      .collection('msgs');

  DocumentReference<Map<String, dynamic>> _convDoc(
    String convId,
    bool isGroup,
  ) => _fs.collection(isGroup ? 'groups' : 'chats').doc(convId);

  static String chatIdFor(String a, String b) {
    final sorted = [a, b]..sort();
    return '${sorted[0]}_${sorted[1]}';
  }

  /// "Message yourself" (both halves of the id are the same person).
  static bool isSelfChat(String convId) {
    final ids = convId.split('_');
    return ids.length == 2 && ids[0] == ids[1];
  }

  /// A note to myself: it never leaves the phone (the Drive backup keeps it
  /// like any chat). Only the chat-list entry is on the server, with no
  /// content, so the chat shows in the list on this phone.
  Future<void> _keepSelf(MessageModel m) async {
    await _db.updateFields(m.id, {'status': MessageStatus.sent.index});
    _notify(m.convId);
    try {
      await _fs.collection('chats').doc(m.convId).set({
        'participants': [m.senderId],
        'lastMessage': '[note]',
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': m.senderId,
        'lastMessageClientTs': m.clientTs,
        'hiddenFor': FieldValue.delete(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('self chat entry: $e');
    }
  }

  // ── Reading (local only) ───────────────────────────────────────────────────

  Future<List<MessageModel>> page(
    String convId, {
    int limit = 60,
    int? beforeTs,
  }) async {
    await ensureReady();
    return _db.page(convId, limit: limit, beforeTs: beforeTs);
  }

  Future<List<MessageModel>> since(String convId, int sinceTs) async {
    await ensureReady();
    return _db.since(convId, sinceTs);
  }

  Future<MessageModel?> getMessage(String id) async {
    await ensureReady();
    return _db.getMessage(id);
  }

  Future<List<MessageModel>> search(String convId, String query) async {
    await ensureReady();
    return _db.search(convId, query.trim());
  }

  /// Newest message of a conversation, for chat-list previews.
  Future<MessageModel?> latest(String convId) async {
    await ensureReady();
    final rows = await _db.page(convId, limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// Whether [uid] has published encryption keys (can receive messages).
  Future<bool> canMessage(String uid) async =>
      await E2eService.instance.bundleOf(uid) != null;

  Future<List<MessageModel>> starredMessages() async {
    await ensureReady();
    return _db.starred();
  }

  // ── Sending ────────────────────────────────────────────────────────────────

  /// Stores a new outgoing message locally and starts pushing it to the relay.
  /// Returns as soon as it is on screen; delivery continues in the background.
  Future<MessageModel> send({
    required String convId,
    required bool isGroup,
    required List<String> recipients,
    required MessageType type,
    String text = '',
    String? mediaUrl,
    String? thumbnailUrl,
    File? localFile,

    /// Key of the encrypted media at [mediaUrl] (base64).
    String? mediaKey,

    /// Plain thumbnail bytes to keep on this device (videos).
    Uint8List? localThumbnail,

    /// Type-specific details (see [MessageModel.extra]).
    Map<String, dynamic> extra = const {},

    /// Disappearing messages: seconds until this message removes itself
    /// on every phone (0 = keep).
    int ttlSeconds = 0,
    MessageModel? replyTo,

    /// Wait until the server has it (used by notification replies, where the
    /// process may be torn down right after we return).
    bool waitForServer = false,

    /// Scheduled message: delivered by the server at this time.
    DateTime? sendAt,
  }) async {
    Telemetry.event('message_sent', {
      'type': type.name,
      'group': isGroup ? 1 : 0,
    });
    await ensureReady();
    final me = uid;
    final ref = _relay(convId, isGroup).doc();

    // Never sort a new message above one already on screen, even if this
    // phone's clock is a little behind the server's.
    var now = DateTime.now();
    final newest = await _db.page(convId, limit: 1);
    if (newest.isNotEmpty &&
        !now.isAfter(newest.first.timestamp) &&
        // A scheduled message waiting at the end does not count.
        newest.first.timestamp.difference(now) < const Duration(minutes: 1)) {
      now = newest.first.timestamp.add(const Duration(milliseconds: 1));
    }
    // Scheduled: it sits in the chat at the time it will be delivered.
    if (sendAt != null && sendAt.isAfter(now)) {
      now = sendAt;
      extra = {...extra, 'sched': sendAt.millisecondsSinceEpoch};
    }

    String? localName;
    if (localFile != null) {
      localName = await _keepLocalCopy(
        localFile,
        ref.id,
        type,
        viewOnce: extra['vo'] == true,
      );
    }
    if (localThumbnail != null) {
      try {
        await File(_thumbPath(ref.id)).writeAsBytes(localThumbnail);
      } catch (_) {}
    }

    final message = MessageModel(
      id: ref.id,
      convId: convId,
      isGroup: isGroup,
      senderId: me,
      // Text, or a photo / video's caption ('' for other media).
      content: type == MessageType.gif || type == MessageType.sticker
          ? ''
          : text.trim(),
      type: type,
      imageUrl: mediaUrl,
      thumbnailUrl: thumbnailUrl,
      localPath: localName,
      mediaKey: mediaKey,
      extra: extra,
      expiresAt: ttlSeconds > 0
          ? now.millisecondsSinceEpoch + ttlSeconds * 1000
          : null,
      timestamp: now,
      clientTs: now.millisecondsSinceEpoch,
      status: MessageStatus.sending,
      replyToId: replyTo?.id,
      replyToContent: replyTo == null
          ? null
          : replyTo.type == MessageType.text
          ? replyTo.content
          : replyTo.replyLabel,
      replyToSenderId: replyTo?.senderId,
      replyToType: replyTo?.type,
    );

    await _db.insertIfAbsent(message);
    _notify(convId);
    if (!isGroup && isSelfChat(convId)) {
      await _keepSelf(message);
      return await _db.getMessage(message.id) ?? message;
    }
    // Storage only relays the file: it is deleted once all of these have it.
    final others = recipients.where((r) => r != me);
    unawaited(MediaRelay.track(mediaUrl, others));
    unawaited(MediaRelay.track(thumbnailUrl, others));
    if (waitForServer) {
      await _push(
        message,
        recipients,
      ).timeout(const Duration(seconds: 20), onTimeout: () {});
      return await _db.getMessage(message.id) ?? message;
    }
    unawaited(_push(message, recipients));
    return message;
  }

  /// Cancels a scheduled message that has not gone out yet.
  Future<void> cancelScheduled(MessageModel m) async {
    try {
      await _fs.collection('scheduledMessages').doc(m.id).delete();
    } catch (_) {}
    await _db.markDeleted(m.id);
    await _db.deleteMessage(m.id);
    _notify(m.convId);
  }

  /// Moves a scheduled message that has not gone out yet to [at] (at or
  /// before now = "Send now"). The waiting copy is taken back and the
  /// message sealed again with its new time, so every phone (also older app
  /// versions) shows it as an ordinary message once it arrives.
  Future<void> reschedule(MessageModel m, DateTime at) async {
    await ensureReady();
    final now = DateTime.now();
    final sendNow = !at.isAfter(now.add(const Duration(seconds: 20)));
    final ms = (sendNow ? now : at).millisecondsSinceEpoch;
    final ref = _fs.collection('scheduledMessages').doc(m.id);
    // Taken back only if the server has not sent it in the meantime.
    final recipients = await _fs.runTransaction<List<String>?>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return null;
      tx.delete(ref);
      return List<String>.from(snap.data()?['recipients'] ?? const []);
    });
    if (recipients == null || recipients.isEmpty) return;
    final extra = {...m.extra}..remove('sched');
    if (!sendNow) extra['sched'] = ms;
    await _db.updateFields(m.id, {
      'ts': ms,
      'client_ts': ms,
      'extra': jsonEncode(extra),
      'status': 0,
    });
    _notify(m.convId);
    final fresh = await _db.getMessage(m.id);
    if (fresh != null) await _push(fresh, recipients);
  }

  /// This phone's scheduled messages that have not gone out yet, in [convId]
  /// (or in every chat), soonest first.
  Future<List<MessageModel>> scheduled([String? convId]) async {
    await ensureReady();
    final now = DateTime.now().millisecondsSinceEpoch;
    final rows = await _db.outgoingAfter(uid, now, convId: convId);
    return [
      for (final m in rows)
        if (m.extra['sched'] is int && (m.extra['sched'] as int) > now) m,
    ];
  }

  /// Re-sends a message whose upload failed.
  Future<void> retry(MessageModel message, List<String> recipients) async {
    await ensureReady();
    await _db.updateFields(message.id, {'status': 0});
    _notify(message.convId);
    unawaited(_push(message, recipients));
  }

  bool _resending = false;

  /// How often a failed message is tried again by itself before it waits
  /// for the user to tap it.
  static const int _maxAutoRetries = 6;

  /// Messages that could not be sent (no connection, an upload that broke
  /// off) go out again by themselves: when the connection comes back, when
  /// the app is opened and after a restart. Older than three days, or tried
  /// too often, they wait for the user to tap retry.
  Future<void> resendFailed() async {
    if (_resending) return;
    _resending = true;
    try {
      await ensureReady();
      final me = uid;
      final since = DateTime.now()
          .subtract(const Duration(days: 3))
          .millisecondsSinceEpoch;
      final failed = await _db.failedOutgoing(me, since);
      final groups = <String, List<String>?>{};
      for (final m in failed) {
        if (m.isDeleted) continue;
        final key = 'autoretry_${m.id}';
        final tries = int.tryParse(await _db.getValue(key) ?? '') ?? 0;
        if (tries >= _maxAutoRetries) continue;
        await _db.setValue(key, '${tries + 1}');
        final List<String>? recipients;
        if (m.isGroup) {
          recipients = groups.containsKey(m.convId)
              ? groups[m.convId]
              : groups[m.convId] = await _groupRecipients(m.convId, me);
        } else {
          recipients = m.convId.split('_').where((u) => u != me).toList();
        }
        if (recipients == null || recipients.isEmpty) continue;
        await _db.updateFields(m.id, {'status': 0});
        _notify(m.convId);
        // One at a time: a dozen uploads at once would all crawl.
        await _push(m, recipients);
      }
    } catch (e) {
      debugPrint('resend failed messages: $e');
    } finally {
      _resending = false;
    }
  }

  Future<List<String>?> _groupRecipients(String groupId, String me) async {
    try {
      final snap = await _convDoc(groupId, true).get();
      final members = List<String>.from(
        (snap.data()?['members'] as List?) ?? const [],
      );
      if (!members.contains(me)) return null; // left the group meanwhile
      return members.where((u) => u != me).toList();
    } catch (_) {
      return null;
    }
  }

  /// Upload progress of media being sent, by message id: 0..1 while
  /// uploading, below 0 while preparing (compressing). Absent when idle.
  final ValueNotifier<Map<String, double>> uploads = ValueNotifier(const {});

  /// Download progress of media being fetched, by message id: 0..1.
  /// Absent when idle (or before the size is known).
  final ValueNotifier<Map<String, double>> downloads = ValueNotifier(const {});

  void _setDownload(String id, double? value) {
    final now = downloads.value[id];
    // Whole percents only: a 40 MB file would otherwise rebuild the bubble
    // thousands of times.
    if (value != null && now != null && (value - now).abs() < 0.01) return;
    if (value == null && now == null) return;
    final next = {...downloads.value};
    value == null ? next.remove(id) : next[id] = value;
    downloads.value = next;
  }

  void _setUpload(String id, double? value) {
    final next = {...uploads.value};
    value == null ? next.remove(id) : next[id] = value;
    uploads.value = next;
  }

  static bool _carriesFile(MessageType t) =>
      t == MessageType.image ||
      t == MessageType.video ||
      t == MessageType.gif ||
      t == MessageType.sticker ||
      t == MessageType.audio ||
      t == MessageType.file;

  /// Media is shown in the chat straight away from the copy on this phone;
  /// here it is compressed (unless HD), encrypted and uploaded. A retry after
  /// a failure starts again from that saved copy.
  Future<MessageModel> _uploadIfNeeded(
    MessageModel m,
    List<String> recipients,
  ) async {
    if (!_carriesFile(m.type) || (m.imageUrl ?? '').isNotEmpty) return m;
    final local = localFilePath(m);
    if (local == null) throw StateError('The file is no longer on this phone');
    _setUpload(m.id, -1);
    try {
      final storage = StorageService();
      var file = File(local);
      final hd = m.extra['hd'] == true;
      final prepared = await _db.getValue('prepared_${m.id}') == '1';
      if (!hd && !prepared) {
        File? smaller;
        if (m.type == MessageType.image) {
          smaller = await storage.compressImageForChat(file);
        } else if (m.type == MessageType.video) {
          smaller = await storage.compressVideoForChat(file);
        }
        if (smaller != null && smaller.path != file.path) {
          await smaller.copy(local);
          file = File(local);
        }
        await _db.setValue('prepared_${m.id}', '1');
      }

      // One key protects the file and (for videos) its thumbnail.
      final key = E2eService.newMediaKey();
      final folder = m.type == MessageType.video
          ? 'chat_videos'
          : 'chat_images';
      _setUpload(m.id, 0);
      final sent = await storage.uploadEncryptedFile(
        file: file,
        folder: folder,
        chatId: m.convId,
        key: key,
        onProgress: (v) => _setUpload(m.id, v),
        memory: UploadMemory(
          read: () async {
            final v = await _db.getValue('upload_${m.id}');
            return (v == null || v.isEmpty) ? null : v;
          },
          write: (v) => _db.setValue('upload_${m.id}', v ?? ''),
        ),
      );
      // A resumed upload keeps the key it was sealed with.
      final fileKey = unb64(sent.key);
      String? thumbUrl;
      final thumb = localThumbPath(m);
      if (m.type == MessageType.video && thumb != null) {
        thumbUrl = await storage.uploadEncryptedBytes(
          bytes: await File(thumb).readAsBytes(),
          key: fileKey,
          folder: folder,
          chatId: m.convId,
        );
      }
      await _db.updateFields(m.id, {
        'media_url': sent.url,
        'media_key': sent.key,
        'thumb_url': ?thumbUrl,
      });
      // View once: not even the sender keeps a copy on the phone.
      if (m.extra['vo'] == true) {
        try {
          await File(local).delete();
        } catch (_) {}
        await _db.updateFields(m.id, {'local_path': null});
        await _deleteThumb(m.id);
      }
      // Storage only relays it: deleted once all recipients have it.
      final others = recipients.where((r) => r != m.senderId);
      unawaited(MediaRelay.track(sent.url, others));
      unawaited(MediaRelay.track(thumbUrl, others));
      return await _db.getMessage(m.id) ?? m;
    } finally {
      _setUpload(m.id, null);
    }
  }

  Future<void> _push(MessageModel m, List<String> allRecipients) async {
    // A group with nobody else left in it: like WhatsApp, the message is
    // kept here and counts as sent (there is no one to deliver it to).
    if (m.isGroup && allRecipients.isEmpty) {
      await _db.updateFields(m.id, {'status': 1});
      _notify(m.convId);
      return;
    }
    try {
      m = await _uploadIfNeeded(m, allRecipients);
      // End-to-end encryption: the payload is sealed with a one-off key, and
      // that key is wrapped for each recipient by their Double Ratchet
      // session. Firestore only ever stores ciphertext.
      final sealed = await E2eService.instance.seal(
        myUid: m.senderId,
        messageId: m.id,
        payload: m.toPayload(),
        recipients: allRecipients,
      );
      final recipients = sealed.keys.keys.toList();
      if (recipients.isEmpty) {
        // Nobody on the other side can decrypt yet (they have not opened the app since signing up).
        throw const E2eException('No recipient has encryption keys');
      }

      final relayDoc = <String, dynamic>{
        'senderId': m.senderId,
        'type': 'e2e',
        'body': sealed.body,
        'keys': sealed.keys,
        'v': _relayVersion,
        'clientTs': m.clientTs,
        'pendingFor': recipients,
        'mentions': ?(m.extra['mn'] is List ? m.extra['mn'] : null),
      };
      final sched = m.extra['sched'];
      if (sched is int &&
          DateTime.fromMillisecondsSinceEpoch(
            sched,
          ).isAfter(DateTime.now().add(const Duration(seconds: 20)))) {
        // Scheduled: the `sendScheduledMessages` function delivers it (and
        // updates the chat) at the chosen time; sealed already, so the
        // server never sees the text.
        await _fs.collection('scheduledMessages').doc(m.id).set({
          'senderId': m.senderId,
          'convId': m.convId,
          'isGroup': m.isGroup,
          'recipients': recipients,
          'sendAt': Timestamp.fromMillisecondsSinceEpoch(sched),
          'relay': relayDoc,
        });
        await _db.updateFields(m.id, {'status': 1});
        _notify(m.convId);
        return;
      }

      // Story likes arrive in the chat without a push notification.
      final quiet =
          m.extra['story'] is Map && (m.extra['story'] as Map)['like'] == true;
      final batch = _fs.batch();
      batch.set(_relay(m.convId, m.isGroup).doc(m.id), {
        'mentions': ?(m.extra['mn'] is List ? m.extra['mn'] : null),
        'quiet': ?(quiet ? true : null),
        'senderId': m.senderId,
        'type': 'e2e',
        'body': sealed.body,
        'keys': sealed.keys,
        'timestamp': FieldValue.serverTimestamp(),
        // Relay envelope
        'v': _relayVersion,
        'clientTs': m.clientTs,
        'pendingFor': recipients,
        'expireAt': Timestamp.fromDate(DateTime.now().add(_relayTtl)),
      });

      final summary = <String, dynamic>{
        'lastMessage': encryptedMarker,
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': m.senderId,
        'lastMessageClientTs': m.clientTs,
      };
      if (m.isGroup) {
        batch.update(_convDoc(m.convId, true), {
          ...summary,
          for (final r in recipients) 'unreadCount.$r': FieldValue.increment(1),
        });
      } else {
        batch.set(_convDoc(m.convId, false), {
          ...summary,
          'participants': [m.senderId, ...recipients],
          'unreadCount': {
            for (final r in recipients) r: FieldValue.increment(1),
          },
          // A new message brings the chat back for anyone who had removed it.
          'hiddenFor': FieldValue.arrayRemove([m.senderId, ...recipients]),
          'typing': {m.senderId: false},
        }, SetOptions(merge: true));
      }

      // Offline, this future simply waits — Firestore queues the write and
      // the bubble keeps its clock icon until the server has it.
      await batch.commit();
      await _db.updateFields(m.id, {'status': 1});
    } catch (e) {
      debugPrint('send failed: $e');
      await _db.updateFields(m.id, {'status': -1});
    }
    _notify(m.convId);
  }

  /// After a restart, messages that were still "sending" may in fact have
  /// reached the server (Firestore flushes its queue on its own).
  Future<void> reconcilePending() async {
    await ensureReady();
    final pending = await _db.pendingOutgoing(uid);
    final cutoff = DateTime.now().subtract(const Duration(seconds: 20));
    final touched = <String>{};
    for (final m in pending) {
      if (m.timestamp.isAfter(cutoff)) continue;
      try {
        final snap = await _relay(m.convId, m.isGroup).doc(m.id).get();
        if (snap.exists && snap.metadata.hasPendingWrites) continue; // queued
        if (snap.exists) {
          await _db.updateFields(m.id, {'status': 1});
        } else {
          // Not on the server and not queued: either already delivered and
          // cleaned up, or it never left.
          final conv = await _convDoc(m.convId, m.isGroup).get();
          final delivered = _intMap(conv.data()?['delivered']);
          final arrived = delivered.values.any((v) => v >= m.clientTs);
          await _db.updateFields(m.id, {'status': arrived ? 1 : -1});
        }
        touched.add(m.convId);
      } catch (_) {
        // offline — try again next launch
      }
    }
    touched.forEach(_notify);
  }

  // ── Receiving / sync ───────────────────────────────────────────────────────

  Future<void> _maybeSync(String convId, bool isGroup, DateTime? last) async {
    if (last == null || _live.contains(convId)) return;
    final stamp = last.microsecondsSinceEpoch;
    if (_checkedAt[convId] == stamp) return;
    _checkedAt[convId] = stamp;
    try {
      await ensureReady();
      if (stamp <= await _db.syncTs(convId)) return;
      await syncOnce(convId, isGroup);
    } catch (e) {
      _checkedAt.remove(convId);
      debugPrint('sync $convId failed: $e');
    }
  }

  Query<Map<String, dynamic>> _newerThan(
    String convId,
    bool isGroup,
    int watermarkMicros,
  ) {
    return _relay(convId, isGroup)
        .where(
          'timestamp',
          isGreaterThan: Timestamp.fromMicrosecondsSinceEpoch(watermarkMicros),
        )
        .orderBy('timestamp')
        .limitToLast(2000);
  }

  /// One-shot pull of everything on the relay we do not have yet.
  Future<void> syncOnce(String convId, bool isGroup) async {
    await ensureReady();
    final watermark = await _db.syncTs(convId);
    final snap = await _newerThan(convId, isGroup, watermark).get();
    await _ingest(convId, isGroup, snap.docs);
  }

  /// Live subscription used while a conversation is on screen.
  Future<StreamSubscription<void>> attachLive(
    String convId,
    bool isGroup,
  ) async {
    await ensureReady();
    _live.add(convId);
    final watermark = await _db.syncTs(convId);
    final sub = _newerThan(convId, isGroup, watermark).live().listen((snap) {
      final docs = snap.docChanges
          .where((c) => c.type != DocumentChangeType.removed)
          .map((c) => c.doc)
          .toList();
      if (docs.isNotEmpty) unawaited(_ingest(convId, isGroup, docs));
    }, onError: (e) => debugPrint('live $convId: $e'));
    return _LiveSubscription(sub, () => _live.remove(convId));
  }

  Future<void> _ingest(
    String convId,
    bool isGroup,
    List<DocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    // Serialise per conversation so the live listener and a one-shot sync
    // never interleave.
    final previous = _locks[convId] ?? Future<void>.value();
    final next = previous
        .catchError((_) {})
        .then((_) => _ingestLocked(convId, isGroup, docs));
    _locks[convId] = next;
    return next.whenComplete(() {
      if (identical(_locks[convId], next)) _locks.remove(convId);
    });
  }

  Future<void> _ingestLocked(
    String convId,
    bool isGroup,
    List<DocumentSnapshot<Map<String, dynamic>>> docs,
  ) async {
    final me = uid;

    var maxMicros = 0;
    var maxIncomingClientTs = 0;
    var changed = false;
    final acks = <DocumentSnapshot<Map<String, dynamic>>>[];
    final fresh = <MessageModel>[];

    for (final doc in docs) {
      final data = doc.data();
      if (data == null || doc.metadata.hasPendingWrites) continue;
      final ts = data['timestamp'];
      if (ts is! Timestamp) continue;
      if (ts.microsecondsSinceEpoch > maxMicros) {
        maxMicros = ts.microsecondsSinceEpoch;
      }

      final sender = (data['senderId'] ?? '') as String;
      final pendingFor = List<String>.from(data['pendingFor'] ?? const []);
      final awaitingMe = pendingFor.contains(me);

      // 1:1 messages from someone I blocked are dropped unseen.
      if (!isGroup &&
          sender != me &&
          AppSettings.instance.blocked.contains(sender)) {
        if (awaitingMe) acks.add(doc);
        continue;
      }

      if (data['type'] == 'revoke') {
        final target = await _db.getMessage((data['targetId'] ?? '') as String);
        if (target != null && target.senderId == sender && !target.isDeleted) {
          await _deleteLocalFile(target.localPath);
          await _db.markDeleted(target.id);
          changed = true;
        }
        if (awaitingMe) acks.add(doc);
        continue;
      }

      if (data['type'] == 'e2e') {
        final existing = await _db.getMessage(doc.id);
        if (sender == me) {
          // Our own message: the plain text is already in the local store
          // (we cannot — and need not — decrypt what we sealed for others).
          if (existing != null && existing.status != MessageStatus.sent) {
            await _db.updateFields(doc.id, {'status': 1});
            changed = true;
          }
          continue;
        }
        // Reactions, edits and poll votes: applied to an existing message
        // instead of becoming a message themselves.
        if (data['ctl'] == true) {
          if (!await _db.wasSeen(doc.id)) {
            try {
              final payload = await E2eService.instance.open(
                myUid: me,
                senderUid: sender,
                messageId: doc.id,
                body: (data['body'] ?? '') as String,
                wrappedKey: (data['keys'] as Map?)?[me],
              );
              if (await _applyControl(payload, sender, convId)) changed = true;
            } catch (e) {
              debugPrint('control ${doc.id} dropped: $e');
            }
            await _db.markSeen(doc.id);
          }
          if (awaitingMe) acks.add(doc);
          continue;
        }

        // This account has had it already (it stays on the server until
        // everyone in the group has it), and it is not here: deleted by the
        // user, or from before the app was installed again. Its keys are
        // used up; taking it in again only left "could not be opened".
        if (existing == null && !awaitingMe && data['pendingFor'] is List) {
          continue;
        }

        final clientTs =
            (data['clientTs'] as num?)?.toInt() ?? ts.millisecondsSinceEpoch;
        if (clientTs > maxIncomingClientTs) maxIncomingClientTs = clientTs;

        if (existing == null || existing.isUndecryptable) {
          MessageModel incoming;
          try {
            final payload = await E2eService.instance.open(
              myUid: me,
              senderUid: sender,
              messageId: doc.id,
              body: (data['body'] ?? '') as String,
              wrappedKey: (data['keys'] as Map?)?[me],
            );
            incoming = MessageModel.fromPayload(
              payload,
              doc.id,
              convId: convId,
              isGroup: isGroup,
              senderId: sender,
              timestamp: ts.toDate(),
              clientTs: clientTs,
            );
            await _db.upsert(incoming);
            changed = true;
            fresh.add(incoming);
          } catch (e) {
            debugPrint('could not decrypt ${doc.id}: $e');
            // A background isolate may be handling the very same message;
            // only leave a placeholder if it is still missing afterwards.
            await Future<void>.delayed(const Duration(milliseconds: 400));
            if (await _db.getMessage(doc.id) == null) {
              await _db.insertIfAbsent(
                MessageModel(
                  id: doc.id,
                  convId: convId,
                  isGroup: isGroup,
                  senderId: sender,
                  content: MessageModel.undecryptable,
                  type: MessageType.text,
                  timestamp: ts.toDate(),
                  clientTs: clientTs,
                ),
              );
            }
            changed = true;
          }
        }
        if (awaitingMe) acks.add(doc);
        continue;
      }

      // Anything else is not a message this app sends: just acknowledge it.
      if (awaitingMe) acks.add(doc);
    }

    if (maxMicros > 0) await _db.setSyncTs(convId, maxMicros);
    if (changed) _notify(convId);

    // Acknowledge: take ourselves off each envelope (deleting it when we were
    // the last one waiting) and publish the "delivered up to" watermark.
    if (acks.isNotEmpty || maxIncomingClientTs > 0) {
      try {
        final batch = _fs.batch();
        for (final doc in acks) {
          final others = List<String>.from(
            doc.data()?['pendingFor'] ?? const [],
          )..remove(me);
          if (others.isEmpty) {
            batch.delete(doc.reference);
          } else {
            batch.update(doc.reference, {
              'pendingFor': FieldValue.arrayRemove([me]),
            });
          }
        }
        if (maxIncomingClientTs > 0) {
          // The time goes with the watermark, for the sender's Message info.
          if (isGroup) {
            batch.update(_convDoc(convId, true), {
              'delivered.$me': maxIncomingClientTs,
              'deliveredAt.$me': FieldValue.serverTimestamp(),
            });
          } else {
            batch.set(_convDoc(convId, false), {
              'delivered': {me: maxIncomingClientTs},
              'deliveredAt': {me: FieldValue.serverTimestamp()},
            }, SetOptions(merge: true));
          }
        }
        await batch.commit();
      } catch (e) {
        // Not fatal: the message is safely on this device; the envelope is
        // cleaned up by its expiry instead.
        debugPrint('ack $convId failed: $e');
      }
    }

    // Keep photos / GIFs on the device so they open instantly and offline.
    for (final m in fresh) {
      // View once: fetched only when opened, straight into a temporary file
      // (never the gallery-visible media folder).
      if (m.extra['vo'] == true) continue;
      if (m.type == MessageType.image ||
          m.type == MessageType.gif ||
          m.type == MessageType.sticker) {
        // Respect "download photos on Wi-Fi only / never".
        if (await AppSettings.instance.mayAutoDownload(video: false)) {
          unawaited(downloadMedia(m));
        }
      } else if (m.type == MessageType.video && m.isEncryptedMedia) {
        unawaited(downloadThumbnail(m));
        if (await AppSettings.instance.mayAutoDownload(video: true)) {
          unawaited(downloadMedia(m));
        }
      } else if (m.type == MessageType.audio) {
        // Voice notes are small: always fetch so they play instantly.
        unawaited(downloadMedia(m));
      }
    }
  }

  // ── Receipts & presence ────────────────────────────────────────────────────

  final Map<String, int> _lastReadWritten = {};

  /// Publishes "I have read everything up to my newest received message" and
  /// clears my unread counter.
  Future<void> markRead(
    String convId,
    bool isGroup, {
    int currentUnread = 1,
    int alreadyPublished = 0,
  }) async {
    try {
      await ensureReady();
      final me = uid;
      final latest = await _db.latestIncomingClientTs(convId, me) ?? 0;
      final known = _lastReadWritten[convId] ?? alreadyPublished;
      if (currentUnread <= 0 && latest <= known) return;
      _lastReadWritten[convId] = latest;

      // Read receipts off: still clear my unread count and confirm delivery,
      // but do not tell the sender it was read.
      final tellRead = AppSettings.instance.readReceipts && latest > 0;
      final at = FieldValue.serverTimestamp();
      if (isGroup) {
        await _convDoc(convId, true).update({
          'unreadCount.$me': 0,
          if (tellRead) 'read.$me': latest,
          if (tellRead) 'readAt.$me': at,
          if (latest > 0) 'delivered.$me': latest,
        });
      } else {
        await _convDoc(convId, false).set({
          'unreadCount': {me: 0},
          if (tellRead) 'read': {me: latest},
          if (tellRead) 'readAt': {me: at},
          if (latest > 0) 'delivered': {me: latest},
        }, SetOptions(merge: true));
      }
    } catch (_) {
      // The chat document may not exist yet (no messages sent).
    }
  }

  /// 1:1 "typing…" flag on the chat document.
  Future<void> setTyping(String chatId, bool typing) async {
    try {
      await _convDoc(chatId, false).set({
        'typing': {uid: typing},
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Tick state of one of my messages given the conversation's watermarks.
  static MessageStatus receiptFor(
    MessageModel m, {
    required Iterable<String> others,
    required Map<String, int> delivered,
    required Map<String, int> read,
  }) {
    if (m.status == MessageStatus.sending || m.status == MessageStatus.failed) {
      return m.status;
    }
    if (others.isEmpty) return MessageStatus.sent;
    if (others.every((u) => (read[u] ?? 0) >= m.clientTs)) {
      return MessageStatus.read;
    }
    if (others.every(
      (u) => (delivered[u] ?? 0) >= m.clientTs || (read[u] ?? 0) >= m.clientTs,
    )) {
      return MessageStatus.delivered;
    }
    return MessageStatus.sent;
  }

  static Map<String, int> _intMap(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final e in raw.entries)
        if (e.value is num) e.key.toString(): (e.value as num).toInt(),
    };
  }

  static Map<String, int> intMap(Object? raw) => _intMap(raw);

  // ── Receipt times (Message info) ───────────────────────────────────────────
  //
  // The chat document only says how far each person has received / read
  // ("up to message X"), and when that last moved. This phone keeps a short
  // history of those moves per chat, so Message info can say when a given
  // message was delivered and read.

  static Map<String, DateTime> _timeMap(Object? raw) => {
    if (raw is Map)
      for (final e in raw.entries)
        if (e.value is Timestamp)
          e.key.toString(): (e.value as Timestamp).toDate(),
  };

  final Map<String, Map<String, dynamic>> _receiptHistory = {};

  Future<Map<String, dynamic>> _receipts(String convId) async {
    final cached = _receiptHistory[convId];
    if (cached != null) return cached;
    Map<String, dynamic> map = {};
    try {
      final raw = await _db.getValue('rcpt_$convId');
      if (raw != null) map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
    return _receiptHistory[convId] = map;
  }

  /// Records where the watermarks in a chat / group document stand now.
  Future<void> noteReceipts(String convId, Map<String, dynamic> doc) async {
    try {
      await ensureReady();
      final history = await _receipts(convId);
      final deliveredAt = _timeMap(doc['deliveredAt']);
      final readAt = _timeMap(doc['readAt']);
      var changed = false;
      void add(String who, String kind, int mark, DateTime? server) {
        final mine = Map<String, dynamic>.from(history[who] as Map? ?? {});
        final list = [
          for (final e in (mine[kind] as List?) ?? const [])
            if (e is List && e.length == 2) [e[0], e[1]],
        ];
        if (list.isNotEmpty && (list.last[0] as num) >= mark) return;
        list.add([mark, (server ?? DateTime.now()).millisecondsSinceEpoch]);
        if (list.length > 100) list.removeRange(0, list.length - 100);
        mine[kind] = list;
        history[who] = mine;
        changed = true;
      }

      _intMap(
        doc['delivered'],
      ).forEach((u, v) => add(u, 'd', v, deliveredAt[u]));
      _intMap(doc['read']).forEach((u, v) => add(u, 'r', v, readAt[u]));
      if (changed) await _db.setValue('rcpt_$convId', jsonEncode(history));
    } catch (e) {
      debugPrint('receipt history: $e');
    }
  }

  /// When [who] received and read message [m] (as far as this phone saw).
  Future<({DateTime? delivered, DateTime? read})> receiptTimes(
    MessageModel m,
    String who,
  ) async {
    await ensureReady();
    final mine = (await _receipts(m.convId))[who];
    DateTime? first(String kind) {
      if (mine is! Map) return null;
      for (final e in (mine[kind] as List?) ?? const []) {
        if (e is List && (e[0] as num) >= m.clientTs) {
          return DateTime.fromMillisecondsSinceEpoch((e[1] as num).toInt());
        }
      }
      return null;
    }

    final read = first('r');
    // Read means delivered too, even if the delivery was never seen.
    return (delivered: first('d') ?? read, read: read);
  }

  // ── Reactions, edits, poll votes (encrypted control messages) ─────────────

  static String _extensionOf(String name) {
    final ext = p.extension(name).toLowerCase();
    return RegExp(r'^\.[a-z0-9]{1,8}$').hasMatch(ext) ? ext : '.bin';
  }

  /// Applies a control payload to the message it targets. Returns true if
  /// anything changed.
  Future<bool> _applyControl(
    Map<String, dynamic> payload,
    String sender,
    String convId,
  ) async {
    final target = await _db.getMessage((payload['id'] ?? '') as String);
    if (target == null || target.convId != convId || target.isDeleted) {
      return false;
    }
    switch (payload['c']) {
      case 'react':
        final reactions = Map<String, String>.from(target.reactions);
        final emoji = payload['v'];
        if (emoji is String && emoji.isNotEmpty) {
          reactions[sender] = emoji;
        } else {
          reactions.remove(sender);
        }
        await _db.updateFields(target.id, {
          'reactions': reactions.isEmpty ? null : jsonEncode(reactions),
        });
        return true;
      case 'edit':
        // Only the author may change their own text message (or a photo /
        // video's caption).
        if (target.senderId != sender ||
            (target.type != MessageType.text &&
                target.type != MessageType.image &&
                target.type != MessageType.video)) {
          return false;
        }
        final text = ((payload['x'] ?? '') as String).trim();
        if (text.isEmpty) return false;
        await _db.updateFields(target.id, {'body': text, 'edited': 1});
        return true;
      case 'vote':
        if (target.type != MessageType.poll) return false;
        final votes = Map<String, List<int>>.from(target.votes);
        final picked = List<int>.from(payload['v'] as List? ?? const []);
        if (picked.isEmpty) {
          votes.remove(sender);
        } else {
          votes[sender] = picked;
        }
        await _db.updateFields(target.id, {
          'votes': votes.isEmpty ? null : jsonEncode(votes),
        });
        return true;
      case 'check':
        // A checklist item ticked (v: true) or unticked by [sender].
        if (!target.isChecklist) return false;
        final key = (payload['k'] ?? '').toString();
        if (!target.checklistItems.any((i) => i.key == key)) return false;
        final done = target.checklistDone;
        if (payload['v'] == true) {
          done[key] = sender;
        } else {
          done.remove(key);
        }
        await _db.updateFields(target.id, {
          'extra': jsonEncode({...target.extra, 'done': done}),
        });
        return true;
      case 'additem':
        // Anyone in the chat may add to a checklist.
        if (!target.isChecklist) return false;
        final key = (payload['k'] ?? '').toString();
        final text = (payload['x'] ?? '').toString().trim();
        final items = target.checklistItems;
        if (key.isEmpty ||
            text.isEmpty ||
            text.length > 200 ||
            items.length >= 100 ||
            items.any((i) => i.key == key)) {
          return false;
        }
        final next = [
          for (final i in items) {'k': i.key, 't': i.text},
          {'k': key, 't': text},
        ];
        await _db.updateFields(target.id, {
          'extra': jsonEncode({
            ...target.extra,
            'it': next,
            // What older apps show (as poll options).
            'o': [for (final i in next) i['t']],
          }),
        });
        return true;
      case 'opened':
        // A view-once photo / video was opened by [sender].
        if (target.extra['vo'] != true) return false;
        final openedBy = {
          ...List<String>.from(target.extra['ob'] as List? ?? const []),
          sender,
        }.toList();
        await _db.updateFields(target.id, {
          'extra': jsonEncode({
            ...target.extra,
            'opened': true,
            'ob': openedBy,
          }),
        });
        return true;
    }
    return false;
  }

  // ── View once ──────────────────────────────────────────────────────────────

  /// Decrypts a view-once photo / video into a temporary file (never into
  /// the media folder). Delete it with [closeViewOnce] after viewing.
  Future<File?> openViewOnce(
    MessageModel m, {
    void Function(double progress)? onProgress,
  }) async {
    await ensureReady();
    final url = m.imageUrl;
    final key = m.mediaKey;
    if (url == null || key == null || m.extra['opened'] == true) return null;
    final tmpDir = await getTemporaryDirectory();
    final enc = File(p.join(tmpDir.path, '${m.id}.vo.enc'));
    final out = File(
      p.join(
        tmpDir.path,
        '${m.id}.vo${m.type == MessageType.video ? '.mp4' : '.jpg'}',
      ),
    );
    try {
      if (!await _download(url, enc, onProgress: onProgress)) return null;
      final keyBytes = unb64(key);
      if (await ChunkedMedia.isChunked(enc)) {
        await ChunkedMedia.open(enc, out, keyBytes);
      } else {
        await out.writeAsBytes(
          await openMediaInBackground(keyBytes, await enc.readAsBytes()),
          flush: true,
        );
      }
      unawaited(MediaRelay.received(url, uid));
      unawaited(MediaRelay.received(m.thumbnailUrl, uid));
      return out;
    } finally {
      if (enc.existsSync()) await enc.delete();
    }
  }

  /// After viewing: the copy is destroyed, the message shows "Opened", and
  /// the sender (and other members) are told.
  Future<void> closeViewOnce(
    MessageModel m,
    File? viewed,
    List<String> recipients,
  ) async {
    try {
      if (viewed != null && viewed.existsSync()) await viewed.delete();
    } catch (_) {}
    await _deleteLocalFile(m.localPath);
    await _deleteThumb(m.id);
    await _db.updateFields(m.id, {
      'extra': jsonEncode({...m.extra, 'opened': true}),
      'local_path': null,
    });
    _notify(m.convId);
    await _sendControl(m, {'c': 'opened', 'id': m.id}, recipients);
  }

  // ── Shared media of one chat ───────────────────────────────────────────────

  Future<List<MessageModel>> mediaOf(
    String convId,
    Set<MessageType> types,
  ) async {
    await ensureReady();
    return _db.ofTypes(convId, types.map((t) => t.name).toList());
  }

  // ── Shared albums (groups) ────────────────────────────────────────────────
  //
  // An album is a message (`extra.kind = 'galbum'`, its title in `t`); a
  // photo added to it is an ordinary photo message carrying the album's id
  // in `extra.gal`, so it travels, downloads and backs up like any photo.

  Future<List<MessageModel>> albumsOf(String convId) async {
    await ensureReady();
    return _db.withExtra(convId, '"kind":"galbum"');
  }

  Future<List<MessageModel>> albumPhotos(String convId, String albumId) async {
    await ensureReady();
    final all = await _db.withExtra(
      convId,
      '"gal":"$albumId"',
      types: const ['image', 'video'],
    );
    return all.where((m) => m.extra['vo'] != true).toList();
  }

  Future<List<MessageModel>> linksOf(String convId) async {
    await ensureReady();
    return _db.withLinks(convId);
  }

  /// Applies [payload] here straight away, then sends it — sealed like any
  /// message — to the other participants.
  Future<void> _sendControl(
    MessageModel target,
    Map<String, dynamic> payload,
    List<String> recipients,
  ) async {
    await ensureReady();
    final me = uid;
    if (await _applyControl(payload, me, target.convId)) {
      _notify(target.convId);
    }
    // Notes to myself: nobody else to tell.
    if (!target.isGroup && isSelfChat(target.convId)) return;
    try {
      final ref = _relay(target.convId, target.isGroup).doc();
      final sealed = await E2eService.instance.seal(
        myUid: me,
        messageId: ref.id,
        payload: payload,
        recipients: recipients,
      );
      if (sealed.keys.isEmpty) return;
      await ref.set({
        'senderId': me,
        'type': 'e2e',
        // Not a message: no push notification, no unread count.
        'ctl': true,
        'body': sealed.body,
        'keys': sealed.keys,
        'timestamp': FieldValue.serverTimestamp(),
        'v': _relayVersion,
        'clientTs': DateTime.now().millisecondsSinceEpoch,
        'pendingFor': sealed.keys.keys.toList(),
        'expireAt': Timestamp.fromDate(DateTime.now().add(_relayTtl)),
      });
    } catch (e) {
      debugPrint('control send failed: $e');
    }
  }

  /// Sets (or with null, removes) my emoji reaction on a message.
  Future<void> react(
    MessageModel message,
    String? emoji,
    List<String> recipients,
  ) => _sendControl(message, {
    'c': 'react',
    'id': message.id,
    'v': emoji,
  }, recipients);

  /// Changes the text of one of my own messages for everyone.
  Future<void> editMessage(
    MessageModel message,
    String newText,
    List<String> recipients,
  ) => _sendControl(message, {
    'c': 'edit',
    'id': message.id,
    'x': newText.trim(),
  }, recipients);

  /// Ticks / unticks one item of a shared checklist.
  Future<void> checkItem(
    MessageModel list,
    String key,
    bool done,
    List<String> recipients,
  ) => _sendControl(list, {
    'c': 'check',
    'id': list.id,
    'k': key,
    'v': done,
  }, recipients);

  /// Adds an item to a shared checklist.
  Future<void> addChecklistItem(
    MessageModel list,
    String text,
    List<String> recipients,
  ) => _sendControl(list, {
    'c': 'additem',
    'id': list.id,
    'k': DateTime.now().microsecondsSinceEpoch.toRadixString(36),
    'x': text.trim(),
  }, recipients);

  /// Casts (or with an empty list, withdraws) my vote in a poll.
  Future<void> vote(
    MessageModel poll,
    List<int> choices,
    List<String> recipients,
  ) => _sendControl(poll, {
    'c': 'vote',
    'id': poll.id,
    'v': choices,
  }, recipients);

  // ── Disappearing messages ──────────────────────────────────────────────────

  /// Sets the chat-wide timer (seconds; 0 turns it off). New messages from
  /// everyone in the chat then remove themselves after that long.
  Future<void> setDisappearing(String convId, bool isGroup, int seconds) async {
    if (isGroup) {
      await _convDoc(convId, true).update({'ttl': seconds});
    } else {
      await _convDoc(
        convId,
        false,
      ).set({'ttl': seconds}, SetOptions(merge: true));
    }
  }

  /// Removes messages whose timer has run out. Returns how many.
  Future<int> purgeExpired() async {
    try {
      await ensureReady();
      final gone = await _db.expired();
      if (gone.isEmpty) return 0;
      final convs = <String>{};
      for (final m in gone) {
        await _deleteLocalFile(m.localPath);
        await _deleteThumb(m.id);
        convs.add(m.convId);
      }
      await _db.deleteMessages(gone.map((m) => m.id));
      convs.forEach(_notify);
      return gone.length;
    } catch (_) {
      return 0;
    }
  }

  // ── Search and storage ─────────────────────────────────────────────────────

  Future<List<MessageModel>> searchAll(String query) async {
    await ensureReady();
    return _db.searchAll(query.trim());
  }

  /// Space used on this phone, per conversation.
  Future<List<({String convId, bool isGroup, int messages, int bytes})>>
  storageUsage() async {
    await ensureReady();
    final usage = await _db.usageByConversation();
    final out = <({String convId, bool isGroup, int messages, int bytes})>[];
    for (final entry in usage.entries) {
      var bytes = 0;
      for (final name in entry.value.files) {
        try {
          final f = File(p.join(_mediaDir!, name));
          if (f.existsSync()) bytes += f.lengthSync();
        } catch (_) {}
      }
      final thumbs = Directory(_mediaDir!);
      // (thumbnails are tiny; not counted per chat)
      if (!thumbs.existsSync()) continue;
      out.add((
        convId: entry.key,
        isGroup: entry.value.isGroup,
        messages: entry.value.messages,
        bytes: bytes,
      ));
    }
    out.sort((a, b) => b.bytes.compareTo(a.bytes));
    return out;
  }

  /// Every file kept on this phone for a message, with its size.
  Future<List<StoredFile>> storedFiles() async {
    await ensureReady();
    final out = <StoredFile>[];
    for (final row in await _db.localFiles()) {
      final name = row['local_path'] as String;
      final file = File(p.join(_mediaDir!, name));
      int bytes;
      try {
        if (!file.existsSync()) continue;
        bytes = file.lengthSync();
      } catch (_) {
        continue;
      }
      out.add(
        StoredFile(
          id: row['id'] as String,
          convId: row['conv_id'] as String,
          isGroup: (row['is_group'] as int? ?? 0) == 1,
          type: MessageModel.parseType(row['type']),
          path: file.path,
          bytes: bytes,
          time: DateTime.fromMillisecondsSinceEpoch(row['ts'] as int),
          starred: (row['starred'] as int? ?? 0) == 1,
        ),
      );
    }
    out.sort((a, b) => b.bytes.compareTo(a.bytes));
    return out;
  }

  /// Removes these files from this phone (the messages stay; media can be
  /// downloaded again while the server still has it).
  Future<void> freeFiles(Iterable<StoredFile> files) async {
    await ensureReady();
    final list = files.toList();
    for (final f in list) {
      try {
        final file = File(f.path);
        if (file.existsSync()) await file.delete();
      } catch (_) {}
    }
    await _db.clearLocalPathsOf([for (final f in list) f.id]);
    for (final conv in {for (final f in list) f.convId}) {
      _notify(conv);
    }
  }

  /// Space used outside chat media: the chat database, video thumbnails
  /// and the story cache.
  Future<({int database, int thumbnails, int stories})> otherUsage() async {
    await ensureReady();
    Future<int> dirSize(String? path) async {
      if (path == null) return 0;
      var total = 0;
      try {
        await for (final e in Directory(path).list(recursive: true)) {
          if (e is File) total += await e.length();
        }
      } catch (_) {}
      return total;
    }

    var database = 0;
    try {
      final f = File(await LocalDb.pathFor(uid));
      if (f.existsSync()) database = f.lengthSync();
      final wal = File('${f.path}-wal');
      if (wal.existsSync()) database += wal.lengthSync();
    } catch (_) {}
    return (
      database: database,
      thumbnails: await dirSize(_thumbDir),
      stories: await dirSize((await AppFolders.story()).path),
    );
  }

  /// Empties the story cache (stories are fetched again when shown).
  Future<void> clearStoryCache() async {
    try {
      final dir = await AppFolders.story();
      await for (final e in dir.list()) {
        if (e is File && !e.path.endsWith('.nomedia')) await e.delete();
      }
    } catch (_) {}
  }

  /// Frees the photos / videos / files of one conversation. The messages
  /// stay, and media can be downloaded again while it is still on the server.
  Future<void> clearMedia(String convId) async {
    await ensureReady();
    final usage = await _db.usageByConversation();
    for (final name in usage[convId]?.files ?? const <String>[]) {
      await _deleteLocalFile(name);
    }
    await _db.clearLocalPaths(convId);
    _notify(convId);
  }

  // ── Star / delete ──────────────────────────────────────────────────────────

  Future<void> setStarred(MessageModel m, bool starred) async {
    await ensureReady();
    await _db.setStarred(m.id, starred);
    _notify(m.convId);
  }

  /// Removes messages from this device only.
  Future<void> deleteForMe(Iterable<MessageModel> messages) async {
    await ensureReady();
    final convs = <String>{};
    for (final m in messages) {
      await _deleteLocalFile(m.localPath);
      await _deleteThumb(m.id);
      convs.add(m.convId);
    }
    await _db.deleteMessages(messages.map((m) => m.id));
    convs.forEach(_notify);
  }

  /// Removes my own messages for every participant.
  Future<void> deleteForEveryone(
    Iterable<MessageModel> messages,
    List<String> recipients,
  ) async {
    await ensureReady();
    final me = uid;
    for (final m in messages.where((m) => m.senderId == me)) {
      await _deleteLocalFile(m.localPath);
      await _deleteThumb(m.id);
      await _db.markDeleted(m.id);
      _notify(m.convId);
      try {
        final relay = _relay(m.convId, m.isGroup);
        final batch = _fs.batch();
        // Still undelivered? Take the original off the relay…
        batch.delete(relay.doc(m.id));
        // …and tell devices that already have it to drop it.
        batch.set(relay.doc(), {
          'senderId': me,
          'type': 'revoke',
          'targetId': m.id,
          'content': '',
          'timestamp': FieldValue.serverTimestamp(),
          'v': _relayVersion,
          'clientTs': DateTime.now().millisecondsSinceEpoch,
          'pendingFor': recipients,
          'expireAt': Timestamp.fromDate(DateTime.now().add(_relayTtl)),
        });
        await batch.commit();
      } catch (e) {
        debugPrint('revoke failed: $e');
      }
      for (final url in [m.imageUrl, m.thumbnailUrl]) {
        if (url != null && url.contains('firebasestorage')) {
          try {
            await FirebaseStorage.instance.refFromURL(url).delete();
          } catch (_) {}
        }
      }
    }
  }

  /// Clears a whole conversation from this device.
  Future<void> clearConversation(String convId) async {
    await ensureReady();
    await _db.deleteConversation(convId);
    _notify(convId);
  }

  /// Sub-folder of Amigos/Media for a kind of message (like WhatsApp's
  /// "WhatsApp Images", "WhatsApp Voice Notes", …).
  static final math.Random _nameRandom = math.Random();

  /// A file name in the WhatsApp style, e.g. `IMG-20261116-4521312347.jpg`:
  /// kind, date (YYYYMMDD), then the second of the day (5 digits), the
  /// milliseconds (3) and two random digits. A name already used in
  /// [folder] gets new random digits.
  static String mediaFileName(MessageType type, String ext, String folder) {
    final prefix = switch (type) {
      MessageType.image => 'IMG',
      MessageType.video => 'VID',
      MessageType.audio => 'AUD',
      MessageType.gif || MessageType.sticker => 'STK',
      MessageType.file => 'DOC',
      _ => 'FILE',
    };
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final date = '${now.year}${two(now.month)}${two(now.day)}';
    final second = (now.hour * 3600 + now.minute * 60 + now.second)
        .toString()
        .padLeft(5, '0');
    final ms = now.millisecond.toString().padLeft(3, '0');
    for (var i = 0; ; i++) {
      final name =
          '$prefix-$date-$second$ms${two(_nameRandom.nextInt(100))}$ext';
      if (i >= 20 || !File(p.join(folder, name)).existsSync()) return name;
    }
  }

  /// Hidden from the gallery: view-once media waiting to be sent.
  static const String viewOnceFolder = '.ViewOnce';

  static String folderFor(MessageType type) => switch (type) {
    MessageType.image => 'Images',
    MessageType.video => 'Videos',
    MessageType.gif || MessageType.sticker => 'Stickers',
    MessageType.audio => 'Voice',
    MessageType.file => 'Documents',
    _ => 'Other',
  };

  // ── Media kept on the device ───────────────────────────────────────────────

  /// Folder holding this account's on-device media (null until ready).
  String? get mediaDirPath => _mediaDir;

  /// Absolute path of a message's on-device media file, if it exists.
  String? localFilePath(MessageModel m) {
    final name = m.localPath;
    final dir = _mediaDir;
    if (name == null || name.isEmpty || dir == null) return null;
    final path = p.join(dir, name);
    if (File(path).existsSync()) return path;
    return null;
  }

  Future<String?> _keepLocalCopy(
    File source,
    String id,
    MessageType type, {
    bool viewOnce = false,
  }) async {
    try {
      final ext = p.extension(source.path).isEmpty
          ? '.bin'
          : p.extension(source.path).toLowerCase();
      // Media/Images/<id>.jpg, Media/Voice/<id>.m4a, …  View once: a hidden
      // folder the gallery never scans (deleted as soon as it is sent).
      final sub = viewOnce ? viewOnceFolder : folderFor(type);
      final name = p.posix.join(
        sub,
        mediaFileName(type, ext, p.join(_mediaDir!, sub)),
      );
      final target = File(p.join(_mediaDir!, name));
      target.parent.createSync(recursive: true);
      if (viewOnce) {
        final marker = File(p.join(target.parent.path, '.nomedia'));
        if (!marker.existsSync()) marker.createSync();
      }
      await source.copy(target.path);
      return name;
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteThumb(String id) async {
    try {
      final f = File(_thumbPath(id));
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  Future<void> _deleteLocalFile(String? name) async {
    final dir = _mediaDir;
    if (name == null || name.isEmpty || dir == null) return;
    try {
      final f = File(p.join(dir, name));
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  String _thumbPath(String id) => p.join(_thumbDir!, '${id}_t.jpg');

  /// Absolute path of a message's on-device thumbnail (videos), if present.
  String? localThumbPath(MessageModel m) {
    if (_thumbDir == null) return null;
    final path = _thumbPath(m.id);
    if (File(path).existsSync()) return path;
    return null;
  }

  /// Folder of video thumbnails (inside the media folder, hidden).
  String? get thumbDirPath => _thumbDir;

  /// Downloads [url] into [target] as it arrives. False if it failed.
  static const Duration _connectTimeout = Duration(seconds: 25);

  /// No bytes for this long: the connection is dead, start again.
  static const Duration _stallTimeout = Duration(seconds: 30);

  /// Streams [url] into [target]. A connection that stalls is dropped and
  /// tried again (three attempts) instead of hanging forever, which used to
  /// leave a photo spinning until the app was restarted.
  /// Throws [MediaGoneException] when the file no longer exists.
  /// Downloads [url] into [target]. With [resume], bytes already in
  /// [target] (from an earlier, broken try) are kept and only the rest is
  /// asked for, so a large file on a poor network does not start over.
  Future<bool> _download(
    String url,
    File target, {
    void Function(double progress)? onProgress,
    bool resume = false,
  }) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(seconds: 2 * attempt * attempt));
      }
      final client = http.Client();
      IOSink? sink;
      try {
        final have = resume && target.existsSync() ? await target.length() : 0;
        final request = http.Request('GET', Uri.parse(url));
        if (have > 0) request.headers['Range'] = 'bytes=$have-';
        final response = await client.send(request).timeout(_connectTimeout);
        if (response.statusCode == 404 || response.statusCode == 403) {
          throw const MediaGoneException();
        }
        if (response.statusCode == 416) {
          // What we have does not fit the file (changed or already whole):
          // start clean.
          if (target.existsSync()) await target.delete();
          continue;
        }
        final partial = response.statusCode == 206 && have > 0;
        if (response.statusCode != 200 && !partial) continue;
        // Whole length of the file, if the server says.
        int? expected;
        if (partial) {
          final range = response.headers['content-range'] ?? '';
          expected = int.tryParse(range.split('/').last);
          if (expected == null && response.contentLength != null) {
            expected = have + response.contentLength!;
          }
        } else {
          expected = response.contentLength;
        }
        sink = target.openWrite(
          mode: partial ? FileMode.append : FileMode.write,
        );
        var received = partial ? have : 0;
        var stream = response.stream.timeout(_stallTimeout);
        final total = expected ?? 0;
        if (onProgress != null && total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
          stream = stream.map((chunk) {
            received += chunk.length;
            onProgress((received / total).clamp(0.0, 1.0));
            return chunk;
          });
        }
        await sink.addStream(stream);
        await sink.close();
        sink = null;
        if (expected != null && await target.length() != expected) {
          if (await target.length() > expected) await target.delete();
          continue;
        }
        return true;
      } on MediaGoneException {
        rethrow;
      } catch (e) {
        debugPrint('download attempt ${attempt + 1} failed: $e');
      } finally {
        try {
          await sink?.close();
        } catch (_) {}
        client.close();
      }
    }
    return false;
  }

  /// The partly downloaded (still encrypted) file of message [id]. Pieces
  /// left for more than a week are cleared on the way.
  Future<File> _partialFor(String id) async {
    final dir = Directory(p.join(_mediaDir!, '.partial'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    } else {
      final old = DateTime.now().subtract(const Duration(days: 7));
      try {
        for (final f in dir.listSync().whereType<File>()) {
          if (f.statSync().modified.isBefore(old)) f.deleteSync();
        }
      } catch (_) {}
    }
    return File(p.join(dir.path, '$id.enc'));
  }

  Future<Uint8List?> _fetch(String url) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(seconds: 2 * attempt * attempt));
      }
      try {
        final response = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 45));
        if (response.statusCode == 404 || response.statusCode == 403) {
          throw const MediaGoneException();
        }
        if (response.statusCode == 200) return response.bodyBytes;
      } on MediaGoneException {
        rethrow;
      } catch (e) {
        debugPrint('fetch attempt ${attempt + 1} failed: $e');
      }
    }
    return null;
  }

  /// Fetches and decrypts an encrypted video thumbnail (once).
  Future<String?> downloadThumbnail(MessageModel m) async {
    if (m.extra['vo'] == true) return null;
    final existing = localThumbPath(m);
    if (existing != null) return existing;
    final url = m.thumbnailUrl;
    final key = m.mediaKey;
    if (url == null || key == null || !url.startsWith('http')) return null;
    if (!_downloading.add('${m.id}_t')) return null;
    try {
      await ensureReady();
      final sealed = await _fetch(url);
      if (sealed == null) return null;
      final plain = await E2eService.openMedia(unb64(key), sealed);
      final path = _thumbPath(m.id);
      await File(path).writeAsBytes(plain);
      _notify(m.convId);
      if (m.senderId != uid) unawaited(MediaRelay.received(url, uid));
      return path;
    } catch (e) {
      // Including MediaGoneException: the bubble keeps its video icon.
      debugPrint('thumbnail download failed: $e');
      return null;
    } finally {
      _downloading.remove('${m.id}_t');
    }
  }

  /// Downloads a message's media into app storage (once) and remembers it.
  /// End-to-end encrypted media is decrypted on the way in, so the file on
  /// the device is the real photo / video.
  Future<String?> downloadMedia(
    MessageModel m, {
    void Function(double progress)? onProgress,
  }) async {
    // View once is opened with [openViewOnce] only.
    if (m.extra['vo'] == true) return null;
    final existing = localFilePath(m);
    if (existing != null) return existing;
    final running = _downloading.contains(m.id);
    if (!running) {
      _failed.remove(m.id);
      _notify(m.convId); // the bubble shows the spinner now
    }
    String? path;
    var gone = false;
    try {
      path = await _downloadMedia(m, onProgress: onProgress);
    } on MediaGoneException {
      gone = true;
    }
    if (path == null && !running && localFilePath(m) == null) {
      final fresh = await _db.getMessage(m.id);
      // Fetched meanwhile by the notification: show that copy.
      path = fresh == null ? null : localFilePath(fresh);
      if (path == null) _failed[m.id] = (at: DateTime.now(), gone: gone);
      _notify(m.convId); // spinner → picture / retry / "not available"
    }
    return path;
  }

  Future<String?> _downloadMedia(
    MessageModel m, {
    void Function(double progress)? onProgress,
  }) async {
    final existing = localFilePath(m);
    if (existing != null) return existing;
    final url = m.imageUrl;
    if (url == null || !url.startsWith('http')) return null;
    if (!_downloading.add(m.id)) {
      // Already running (e.g. auto-download): wait for that one.
      for (var i = 0; i < 240 && _downloading.contains(m.id); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      final fresh = await _db.getMessage(m.id);
      return fresh == null ? null : localFilePath(fresh);
    }
    void progress(double v) {
      onProgress?.call(v);
      _setDownload(m.id, v);
    }

    try {
      await ensureReady();
      final ext = switch (m.type) {
        MessageType.video => '.mp4',
        MessageType.gif => '.gif',
        MessageType.audio => '.m4a',
        MessageType.file => _extensionOf((m.extra['name'] ?? '') as String),
        _ => '.jpg',
      };
      final sub = folderFor(m.type);
      final name = p.posix.join(
        sub,
        mediaFileName(m.type, ext, p.join(_mediaDir!, sub)),
      );
      final target = File(p.join(_mediaDir!, name));
      target.parent.createSync(recursive: true);
      final tmp = File('${target.path}.part');
      if (tmp.existsSync()) await tmp.delete();

      final key = m.mediaKey;
      if (key != null && key.isNotEmpty) {
        // Straight to disk: a large document never sits in memory whole.
        // Kept under the message's id between tries, so a broken download
        // carries on where it stopped (even after the app restarts).
        final enc = await _partialFor(m.id);
        var done = false;
        try {
          if (!await _download(url, enc, onProgress: progress, resume: true)) {
            return null;
          }
          final keyBytes = unb64(key);
          if (await ChunkedMedia.isChunked(enc)) {
            await ChunkedMedia.open(enc, tmp, keyBytes);
          } else {
            // Single-piece format (everything under 20 MB).
            final plain = await openMediaInBackground(
              keyBytes,
              await enc.readAsBytes(),
            );
            await tmp.writeAsBytes(plain, flush: true);
          }
          done = true;
        } catch (_) {
          // Gone from the server, or bad bytes: the next try starts clean.
          done = true;
          rethrow;
        } finally {
          if (done && enc.existsSync()) await enc.delete();
        }
      } else {
        if (!await _download(url, tmp, onProgress: progress)) return null;
      }
      await tmp.rename(target.path);
      await _db.updateFields(m.id, {'local_path': name});
      _notify(m.convId);
      // On this phone now: the server copy can go once everyone has it.
      if (m.senderId != uid) {
        unawaited(MediaRelay.received(url, uid));
        unawaited(MediaRelay.received(m.thumbnailUrl, uid));
      }
      _failed.remove(m.id);
      return target.path;
    } on MediaGoneException {
      rethrow;
    } catch (e) {
      debugPrint('media download failed: $e');
      return null;
    } finally {
      _downloading.remove(m.id);
      _setDownload(m.id, null);
    }
  }

  /// Bytes used by media kept on this device.
  Future<int> mediaBytes() async {
    await ensureReady();
    var total = 0;
    try {
      await for (final e in Directory(_mediaDir!).list(recursive: true)) {
        if (e is File) total += await e.length();
      }
    } catch (_) {}
    return total;
  }

  /// Tells listeners that everything changed (after a restore).
  void notifyAll() => _notify('*');
}

class _LiveSubscription implements StreamSubscription<void> {
  final StreamSubscription<dynamic> _inner;
  final VoidCallback _onCancel;

  _LiveSubscription(this._inner, this._onCancel);

  @override
  Future<void> cancel() {
    _onCancel();
    return _inner.cancel();
  }

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture<E>(futureValue);

  @override
  bool get isPaused => _inner.isPaused;

  @override
  void onData(void Function(void data)? handleData) {}

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();
}

/// A message's file kept on this phone (Manage storage).
class StoredFile {
  final String id;
  final String convId;
  final bool isGroup;
  final MessageType type;
  final String path;
  final int bytes;
  final DateTime time;
  final bool starred;

  const StoredFile({
    required this.id,
    required this.convId,
    required this.isGroup,
    required this.type,
    required this.path,
    required this.bytes,
    required this.time,
    required this.starred,
  });
}

/// The file was deleted from the server (or its link revoked): it cannot be
/// downloaded any more and the sender has to send it again.
class MediaGoneException implements Exception {
  const MediaGoneException();
}
