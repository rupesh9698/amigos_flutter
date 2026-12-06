import 'live_query.dart';
import 'secure_media.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/message_model.dart';
import '../models/post_model.dart';

import 'app_settings.dart';
import 'chat_repository.dart';

/// Why a reply or like could not be delivered to the story's owner.
class StoryChatUnavailable implements Exception {
  const StoryChatUnavailable();
}

/// Stories.
///
/// * A story is visible to friends in the Story tab for 24 hours.
/// * Its owner may keep it on their profile afterwards; otherwise it is
///   deleted (hidden by the app at once, removed from the server by the
///   hourly clean-up function).
/// * Likes are private: `posts/{id}/likes/{uid}` can be read only by the
///   person who liked and by the story's owner, so nobody else sees a count.
/// * Replies and likes reach the owner as end-to-end encrypted chat messages,
///   so nobody else sees them either.
class StoryService {
  StoryService._();
  static final StoryService instance = StoryService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  String get _me => FirebaseAuth.instance.currentUser?.uid ?? '';

  CollectionReference<Map<String, dynamic>> get _posts =>
      _db.collection('stories');

  CollectionReference<Map<String, dynamic>> _likes(String postId) =>
      _posts.doc(postId).collection('likes');

  CollectionReference<Map<String, dynamic>> _views(String postId) =>
      _posts.doc(postId).collection('views');

  static List<PostModel> _parse(QuerySnapshot<Map<String, dynamic>> snap) =>
      snap.docs.map((d) => PostModel.fromMap(d.data(), d.id)).toList();

  // ── Creating ───────────────────────────────────────────────────────────────

  /// Shares a story. [mediaUrl] for a photo / video, or [text] (with a
  /// background and font) for a text story. Close friends only: [allowed]
  /// is the list at the time of posting.
  Future<String> create({
    String mediaUrl = '',
    String description = '',
    bool isVideo = false,
    required bool keep,
    String? thumbnailUrl,
    String text = '',
    int bg = 0,
    int font = 0,
    bool closeFriends = false,
    List<String> allowed = const [],
    List<StorySticker> stickers = const [],

    /// Encrypted music clip and the song's name.
    String music = '',
    String musicName = '',
  }) async {
    // Photos and videos are uploaded encrypted (see SecureMedia); the key
    // travels in `media` / `thumb`, readable only as the rules allow.
    final hasMedia = mediaUrl.isNotEmpty;
    if (hasMedia && !SecureMedia.isEncrypted(mediaUrl)) {
      throw ArgumentError('story media must be encrypted');
    }
    final ref = await _posts.add({
      'userId': _me,
      if (hasMedia) ...{
        'media': mediaUrl,
        'mediaVideo': isVideo,
        if (thumbnailUrl != null && SecureMedia.isEncrypted(thumbnailUrl))
          'thumb': thumbnailUrl,
      } else ...{
        'text': text.trim(),
        'bg': bg,
        'font': font,
      },
      'description': description.trim(),
      'keep': keep,
      'audience': closeFriends ? 'close' : 'friends',
      if (closeFriends) 'allowed': allowed,
      if (stickers.isNotEmpty) 'stickers': stickers,
      if (SecureMedia.isEncrypted(music)) ...{
        'music': music,
        'musicName': musicName.trim(),
      },
      // Only stories that are not kept carry a deletion time; the clean-up
      // function removes exactly the documents that have one.
      if (!keep)
        'deleteAt': Timestamp.fromDate(DateTime.now().add(PostModel.life)),
      'createdAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Live poll votes of [storyId] (voter uid → option).
  Stream<Map<String, int>> votes(String storyId) =>
      _posts.doc(storyId).live().map((d) {
        final raw = (d.data()?['votes'] as Map?) ?? const {};
        return {
          for (final e in raw.entries)
            e.key.toString(): (e.value as num).toInt(),
        };
      });

  /// Answers a poll sticker.
  Future<void> vote(PostModel story, int option) =>
      _posts.doc(story.id).update({'votes.$_me': option});

  /// Keep a story on the profile after its 24 hours, or let it go.
  Future<void> setKeep(PostModel post, bool keep) =>
      _posts.doc(post.id).update({
        'keep': keep,
        'deleteAt': keep
            ? FieldValue.delete()
            : Timestamp.fromDate(post.expiresAt),
      });

  Future<void> delete(PostModel post) async {
    try {
      final batch = _db.batch();
      for (final rows in [
        await _likes(post.id).get(),
        await _views(post.id).get(),
      ]) {
        for (final doc in rows.docs) {
          batch.delete(doc.reference);
        }
      }
      await batch.commit();
    } catch (_) {
      // The clean-up function sweeps leftovers.
    }
    await _posts.doc(post.id).delete();
    for (final url in [post.imageUrl, post.thumbnailUrl, post.music]) {
      if (url == null || url.isEmpty) continue;
      try {
        await FirebaseStorage.instance
            .refFromURL(SecureMedia.urlOf(url))
            .delete();
      } catch (_) {}
    }
  }

  // ── Reading ────────────────────────────────────────────────────────────────

  /// Live stories (last 24 hours) of [uids], newest first: those shared with
  /// all friends, plus close-friends stories that include this user, plus
  /// this user's own.
  Stream<List<PostModel>> feed(List<String> uids) {
    final ids = uids.toSet().toList();
    if (ids.isEmpty) return Stream.value(const []);
    final since = Timestamp.fromDate(DateTime.now().subtract(PostModel.life));

    // `whereIn` takes at most 30 values: one query per 30 people, merged.
    final queries = <Query<Map<String, dynamic>>>[
      for (var i = 0; i < ids.length; i += 30)
        _posts
            .where(
              'userId',
              whereIn: ids.sublist(
                i,
                i + 30 > ids.length ? ids.length : i + 30,
              ),
            )
            .where('audience', isEqualTo: 'friends')
            .where('createdAt', isGreaterThan: since)
            .orderBy('createdAt', descending: true),
      // Close-friends stories this user is allowed to see.
      _posts
          .where('allowed', arrayContains: _me)
          .where('createdAt', isGreaterThan: since)
          .orderBy('createdAt', descending: true),
      // This user's own (any audience).
      _posts
          .where('userId', isEqualTo: _me)
          .where('createdAt', isGreaterThan: since)
          .orderBy('createdAt', descending: true),
    ];
    final latest = List<List<PostModel>?>.filled(queries.length, null);
    final subs = <StreamSubscription<dynamic>>[];
    late final StreamController<List<PostModel>> out;

    void emit() {
      if (latest.any((l) => l == null)) return;
      final byId = <String, PostModel>{
        for (final l in latest)
          for (final p in l!)
            if (ids.contains(p.userId)) p.id: p,
      };
      out.add(
        byId.values.toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
      );
    }

    out = StreamController<List<PostModel>>(
      onListen: () {
        for (var i = 0; i < queries.length; i++) {
          subs.add(
            queries[i].live().listen((snap) {
              latest[i] = _parse(snap);
              emit();
            }, onError: out.addError),
          );
        }
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
      },
    );
    return out.stream;
  }

  /// Everything of [uid] that belongs on their profile: live stories and the
  /// ones they kept. Newest first.
  Stream<List<PostModel>> ofUser(String uid) {
    var query = _posts.where('userId', isEqualTo: uid);
    // Someone else's profile: only stories shared with all friends.
    if (uid != _me) query = query.where('audience', isEqualTo: 'friends');
    return query
        .orderBy('createdAt', descending: true)
        .live()
        .map((snap) => _parse(snap).where((p) => p.onProfile).toList());
  }

  /// Several stories by id (highlights), in the given order.
  Future<List<PostModel>> byIds(List<String> ids) async {
    final out = <PostModel>[];
    for (final id in ids) {
      try {
        final doc = await _posts.doc(id).get();
        final data = doc.data();
        if (data != null) out.add(PostModel.fromMap(data, doc.id));
      } catch (_) {
        // Deleted, or not shared with this user.
      }
    }
    return out;
  }

  // ── Highlights ─────────────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _highlights(String uid) =>
      _db.collection('highlights').doc(uid).collection('list');

  Stream<List<Highlight>> highlightsOf(String uid) => _highlights(uid)
      .orderBy('createdAt', descending: true)
      .live()
      .map((snap) => snap.docs.map(Highlight.fromDoc).toList());

  /// Adds [story] to the highlight [title] (created if new). Highlights need
  /// the story to stay, so it is kept on the profile.
  Future<void> addToHighlight(PostModel story, String title) async {
    if (!story.keep) await setKeep(story, true);
    final existing = await _highlights(
      _me,
    ).where('title', isEqualTo: title).limit(1).get();
    if (existing.docs.isNotEmpty) {
      await existing.docs.first.reference.update({
        'storyIds': FieldValue.arrayUnion([story.id]),
        'cover': story.isText ? '' : story.coverUrl,
      });
    } else {
      await _highlights(_me).add({
        'title': title.trim(),
        'storyIds': [story.id],
        'cover': story.isText ? '' : story.coverUrl,
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> deleteHighlight(String id) => _highlights(_me).doc(id).delete();

  Stream<PostModel?> one(String postId) =>
      _posts.doc(postId).live().map((snap) {
        final data = snap.data();
        return data == null ? null : PostModel.fromMap(data, snap.id);
      });

  // ── Views (private: only the owner sees who viewed) ───────────────────────

  /// Stories this app already counted a view for (one write per story).
  final Set<String> _seen = {};

  /// Stories the user has looked at on this phone (drives the ring colour on
  /// chat avatars: coloured = something new, grey = all seen).
  final ValueNotifier<Set<String>> seenIds = ValueNotifier(const {});
  bool _seenLoaded = false;

  Future<void> loadSeen() async {
    if (_seenLoaded || _me.isEmpty) return;
    _seenLoaded = true;
    final prefs = await SharedPreferences.getInstance();
    seenIds.value = (prefs.getStringList('story_seen_$_me') ?? const [])
        .toSet();
  }

  Future<void> _rememberSeen(String id) async {
    if (seenIds.value.contains(id)) return;
    final next = {...seenIds.value, id};
    seenIds.value = next;
    final prefs = await SharedPreferences.getInstance();
    // Stories live a day: the last few hundred ids are plenty.
    final list = next.toList();
    await prefs.setStringList(
      'story_seen_$_me',
      list.length > 400 ? list.sublist(list.length - 400) : list,
    );
  }

  /// Forget the previous account's state.
  void reset() {
    _seen.clear();
    _seenLoaded = false;
    seenIds.value = const {};
  }

  /// Counts the signed-in user as having seen [post] (not for one's own).
  void markSeen(PostModel post) {
    if (post.userId == _me || _me.isEmpty || !post.isLive) return;
    unawaited(_rememberSeen(post.id));
    countView(post);
  }

  /// Saves the view the owner counts, once per story, without greying the
  /// ring (a story seen in the feed still waits to be watched full screen).
  void countView(PostModel post) {
    if (post.userId == _me || _me.isEmpty || !post.isLive) return;
    if (!_seen.add(post.id)) return;
    _views(
      post.id,
    ).doc(_me).set({'at': FieldValue.serverTimestamp()}).catchError((Object e) {
      _seen.remove(post.id); // try again next time it is shown
      debugPrint('story view not recorded: $e');
    });
  }

  /// Who viewed [post], newest first. Only its owner may read this.
  Stream<List<String>> viewers(PostModel post) => _views(post.id)
      .orderBy('at', descending: true)
      .live()
      .map(
        (snap) => snap.docs
            .map((d) => d.id)
            .where((id) => id != post.userId)
            .toList(),
      );

  // ── Likes (private) ────────────────────────────────────────────────────────

  Stream<bool> likedByMe(String postId) =>
      _likes(postId).doc(_me).live().map((d) => d.exists);

  /// Who liked [post]. Only its owner is allowed to read this.
  Stream<List<String>> likers(PostModel post) =>
      _likes(post.id).live().map((snap) => snap.docs.map((d) => d.id).toList());

  /// Likes or unlikes [post]. The first like also tells the owner in chat.
  Future<void> setLiked(PostModel post, bool liked) async {
    final ref = _likes(post.id).doc(_me);
    if (!liked) {
      await ref.delete();
      return;
    }
    await ref.set({'at': FieldValue.serverTimestamp()});
    if (post.userId == _me) return;
    // Liking it means it was seen: counted as a view, which an unlike
    // does not take back.
    countView(post);

    // Once per story, however often the heart is toggled.
    final prefs = await SharedPreferences.getInstance();
    final key = 'story_like_told_$_me';
    final told = prefs.getStringList(key) ?? [];
    if (told.contains(post.id)) return;
    try {
      await _toChat(post, '❤️ Liked your story', like: true);
      told.add(post.id);
      if (told.length > 300) told.removeRange(0, told.length - 300);
      await prefs.setStringList(key, told);
    } catch (e) {
      debugPrint('story like message not sent: $e');
    }
  }

  // ── Replies (private, in chat) ─────────────────────────────────────────────

  /// Sends [text] to the story's owner as a chat message that quotes the
  /// story. Throws [StoryChatUnavailable] if they cannot be messaged.
  Future<void> reply(PostModel post, String text) => _toChat(post, text.trim());

  /// A quick emoji reaction: arrives in the owner's chat like a reply (with
  /// the story shown above it), so older app versions show it too.
  Future<void> react(PostModel post, String emoji) =>
      _toChat(post, emoji, reaction: emoji);

  Future<void> _toChat(
    PostModel post,
    String text, {
    bool like = false,
    String? reaction,
  }) async {
    final owner = post.userId;
    if (owner.isEmpty ||
        owner == _me ||
        AppSettings.instance.blocked.contains(owner) ||
        !await ChatRepository.instance.canMessage(owner)) {
      throw const StoryChatUnavailable();
    }
    await ChatRepository.instance.send(
      convId: ChatRepository.chatIdFor(_me, owner),
      isGroup: false,
      recipients: [owner],
      type: MessageType.text,
      text: text,
      // Shown above the message in the chat (see `StoryQuote`).
      extra: {
        'story': {
          'id': post.id,
          'u': post.coverUrl,
          'v': post.isVideo,
          if (post.isText) ...{
            't': post.text.length > 80 ? post.text.substring(0, 80) : post.text,
            'bg': post.bgColor,
            'f': post.font,
          },
          'like': ?(like ? true : null),
          'r': ?reaction,
        },
      },
    );
  }
}

/// A named collection of kept stories on a profile.
class Highlight {
  final String id;
  final String title;
  final List<String> storyIds;
  final String cover;
  const Highlight({
    required this.id,
    required this.title,
    required this.storyIds,
    required this.cover,
  });

  factory Highlight.fromDoc(QueryDocumentSnapshot<Map<String, dynamic>> d) =>
      Highlight(
        id: d.id,
        title: (d.data()['title'] ?? '').toString(),
        storyIds: List<String>.from(d.data()['storyIds'] ?? const []),
        cover: (d.data()['cover'] ?? '').toString(),
      );
}
