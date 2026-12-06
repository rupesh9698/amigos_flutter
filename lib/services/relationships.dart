import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'live_query.dart';

/// Who the signed-in user is and who their friends are — kept in memory so
/// profile data can be filtered the moment it is read (e.g. a profile photo
/// set to "only friends" is simply not there for anyone else).
///
/// Started as soon as someone is signed in (not only by the home screen),
/// so screens opened straight from a notification or a share also know.
class Relationships {
  Relationships._();

  static String myUid = '';
  static Set<String> friends = {};

  /// The friend list has arrived at least once (until then, "not in the
  /// list" does not mean "not a friend").
  static bool loaded = false;

  /// Bumps whenever the friend list changes: widgets that show profiles
  /// rebuild, so a friends-only photo appears once the list has arrived.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;

  static bool isFriendOrMe(String uid) => uid == myUid || friends.contains(uid);

  /// Follows [uid]'s friend list. Cheap to call again for the same user.
  static void start(String uid) {
    if (uid.isEmpty || (uid == myUid && _sub != null)) return;
    _sub?.cancel();
    myUid = uid;
    loaded = false;
    _sub = FirebaseFirestore.instance
        .collection('friends')
        .doc(uid)
        .collection('list')
        .live()
        .listen((snap) {
          final next = snap.docs.map((d) => d.id).toSet();
          final first = !loaded;
          loaded = true;
          if (first ||
              next.length != friends.length ||
              !next.containsAll(friends)) {
            friends = next;
            revision.value++;
          }
        }, onError: (_) {});
  }

  static void reset() {
    _sub?.cancel();
    _sub = null;
    myUid = '';
    friends = {};
    loaded = false;
    revision.value++;
  }
}
