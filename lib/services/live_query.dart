import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Firestore listeners that come back by themselves.
///
/// A Firestore listener that gets an error is finished for good. Opened
/// from a notification or a share, the app's first reads can be refused for
/// a moment (sign-in and App Check are still being restored), so every
/// list that started then stayed empty, or showed old data, until the app
/// was restarted. These listeners try again with a growing pause instead.
extension LiveQuery<T> on Query<T> {
  Stream<QuerySnapshot<T>> live() => retryingStream(snapshots);
}

extension LiveDocument<T> on DocumentReference<T> {
  Stream<DocumentSnapshot<T>> live() => retryingStream(snapshots);
}

/// "Not allowed" only gets a few tries (about a minute): after that it is a
/// real answer, not a start-up hiccup, and the caller hears about it.
const int _deniedTries = 6;

/// Resubscribes to [open] whenever it fails, waiting 1, 2, 4… up to 30
/// seconds between attempts. A value that arrives resets the count.
Stream<S> retryingStream<S>(Stream<S> Function() open) {
  late final StreamController<S> out;
  StreamSubscription<S>? sub;
  Timer? wait;
  var failures = 0;
  var denied = 0;
  var closed = false;

  void start() {
    if (closed) return;
    sub = open().listen(
      (value) {
        // Only an answer from the server proves access: a listener that is
        // refused still hands out its cached copy first, and counting that
        // as success retried a refused listener every second for ever
        // (a group you had left).
        final cached =
            (value is QuerySnapshot && value.metadata.isFromCache) ||
            (value is DocumentSnapshot && value.metadata.isFromCache);
        if (!cached) {
          failures = 0;
          denied = 0;
        }
        out.add(value);
      },
      onError: (Object e, StackTrace st) {
        sub?.cancel();
        sub = null;
        if (closed) return;
        final code = e is FirebaseException ? e.code : '';
        if (code == 'permission-denied' || code == 'unauthenticated') {
          if (++denied > _deniedTries) {
            out.addError(e, st);
            return;
          }
        }
        final seconds = math.min(30, 1 << math.min(failures, 5));
        failures++;
        debugPrint('listener failed ($code), retrying in ${seconds}s');
        wait = Timer(Duration(seconds: seconds), start);
      },
      onDone: () {
        if (!closed) out.close();
      },
    );
  }

  out = StreamController<S>(
    onListen: start,
    onPause: () => sub?.pause(),
    onResume: () => sub?.resume(),
    onCancel: () async {
      closed = true;
      wait?.cancel();
      await sub?.cancel();
    },
  );
  return out.stream;
}
