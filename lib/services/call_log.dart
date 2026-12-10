import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../models/call_model.dart';
import 'chat_repository.dart';
import 'local_db.dart';

/// One row of the call history.
class CallLogEntry {
  final String id;

  /// The other person's uid; for a call that came in from a group, who
  /// started it.
  final String? peer;
  final String? groupId;
  final bool isGroup;
  final bool isVideo;
  final bool outgoing;

  /// `answered`, `missed`, `declined` or `no_answer`.
  final String status;
  final DateTime time;
  final int durationSeconds;

  const CallLogEntry({
    required this.id,
    required this.peer,
    required this.groupId,
    required this.isGroup,
    required this.isVideo,
    required this.outgoing,
    required this.status,
    required this.time,
    required this.durationSeconds,
  });

  bool get missed => !outgoing && status == 'missed';
  bool get answered => status == 'answered';

  factory CallLogEntry.fromRow(Map<String, Object?> row) => CallLogEntry(
    id: row['id'] as String,
    peer: row['peer'] as String?,
    groupId: row['group_id'] as String?,
    isGroup: (row['is_group'] as int? ?? 0) == 1,
    isVideo: row['type'] == 'video',
    outgoing: row['direction'] == 'out',
    status: (row['status'] ?? '') as String,
    time: DateTime.fromMillisecondsSinceEpoch(row['ts'] as int? ?? 0),
    durationSeconds: row['duration'] as int? ?? 0,
  );
}

/// Call history, kept on the phone (the server forgets a call a day after it
/// ends). Every method is safe to call at any time and never throws.
class CallLog {
  CallLog._();

  /// Bumped whenever the history changes, so the Calls tab can refresh.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<void> _run(Future<void> Function(LocalDb db) action) async {
    try {
      if (FirebaseAuth.instance.currentUser == null) return;
      await ChatRepository.instance.ensureReady();
      await action(LocalDb.instance);
      changes.value++;
    } catch (e) {
      debugPrint('call log: $e');
    }
  }

  static Future<void> _add(CallModel call, {required bool outgoing}) {
    final me = FirebaseAuth.instance.currentUser?.uid;
    return _run(
      (db) => db.logCall({
        'id': call.id,
        'peer': call.callerId != me
            ? call.callerId
            : (call.isGroup ? null : call.receiverId),
        'group_id': call.groupId,
        'is_group': call.isGroup ? 1 : 0,
        'type': call.type.name,
        'direction': outgoing ? 'out' : 'in',
        // Until someone picks up, this is what the call amounts to.
        'status': outgoing ? 'no_answer' : 'missed',
        'ts': DateTime.now().millisecondsSinceEpoch,
        'duration': 0,
      }),
    );
  }

  static Future<void> outgoing(CallModel call) => _add(call, outgoing: true);

  static Future<void> incoming(CallModel call) => _add(call, outgoing: false);

  static Future<void> answered(String callId) =>
      _run((db) => db.updateCall(callId, {'status': 'answered'}));

  static Future<void> declined(String callId) =>
      _run((db) => db.updateCall(callId, {'status': 'declined'}));

  static Future<void> ended(String callId, int seconds) => _run(
    (db) => db.updateCall(callId, {'status': 'answered', 'duration': seconds}),
  );

  static Future<List<CallLogEntry>> history() async {
    try {
      await ChatRepository.instance.ensureReady();
      final rows = await LocalDb.instance.callHistory();
      return rows.map(CallLogEntry.fromRow).toList();
    } catch (_) {
      return const [];
    }
  }

  /// The calls of one chat (with [peer], or of the group), oldest first.
  static Future<List<CallLogEntry>> ofChat({
    String? peer,
    String? groupId,
  }) async {
    try {
      await ChatRepository.instance.ensureReady();
      final rows = await LocalDb.instance.chatCalls(
        peer: peer,
        groupId: groupId,
      );
      return rows.map(CallLogEntry.fromRow).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Takes a call out of its chat (it stays in the Calls tab).
  static Future<void> hideInChat(String id) =>
      _run((db) => db.hideChatCall(id));

  static Future<void> clear() => _run((db) => db.clearCallHistory());
}
