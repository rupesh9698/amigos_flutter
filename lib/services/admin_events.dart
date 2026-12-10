import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/group_model.dart';
import 'chat_repository.dart';
import 'local_db.dart';

/// "You're now an admin" for changes that came without a banner of their
/// own: made with an older version of the app, or by the server (the only
/// admin deleted their account). Noticed on this phone, and kept here.
class AdminEvents {
  AdminEvents._();

  /// Counts up when there is a new one.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  static final Map<String, List<GroupEvent>> _found = {};

  /// What was last seen of each group, to not look it up every time.
  static final Map<String, (bool, bool, int)> _seen = {};
  static Future<void> _queue = Future.value();

  static List<GroupEvent> of(String me, String groupId) =>
      _found['$me $groupId'] ?? const [];

  /// [group] as it is now.
  static void note(GroupModel group, String me) {
    final now = (
      group.isMember(me),
      group.isAdmin(me),
      group.events.where((e) => e.isAdminChange && e.uid == me).length,
    );
    final key = '$me ${group.id}';
    if (_seen[key] == now) return;
    _seen[key] = now;
    _queue = _queue.then((_) => _note(key, group.id, me, now)).catchError((
      Object e,
    ) {
      _seen.remove(key);
      debugPrint('admin change: $e');
    });
  }

  static Future<void> _note(
    String key,
    String groupId,
    String me,
    (bool, bool, int) now,
  ) async {
    await ChatRepository.instance.ensureReady();
    final db = LocalDb.instance;
    if (db.uid != me) return;
    final kv = 'admin_$groupId';
    final saved = await db.getValue(kv);
    final old = saved == null ? null : jsonDecode(saved) as Map;
    final events = GroupEvent.listFrom(old?['events']);
    final change = missed(
      was: old?['admin'] as bool?,
      known: (old?['known'] as num?)?.toInt() ?? 0,
      member: now.$1,
      admin: now.$2,
      told: now.$3,
    );
    if (change != null) {
      events.add(
        GroupEvent(
          type: change,
          uid: me,
          at: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    final next = jsonEncode({
      // Out of the group: what one was there counts for nothing.
      'admin': now.$1 ? now.$2 : null,
      'known': now.$3,
      'events': [for (final e in events) e.toMap()],
    });
    if (next != saved) await db.setValue(kv, next);
    if (events.isNotEmpty && events.length != _found[key]?.length) {
      _found[key] = events;
      changes.value++;
    }
  }

  /// The banner missing for a change: [was] an admin (null: not known),
  /// with [known] banners in the group, and now [admin] with [told].
  @visibleForTesting
  static String? missed({
    required bool? was,
    required int known,
    required bool member,
    required bool admin,
    required int told,
  }) {
    if (!member || was == null || was == admin || told > known) return null;
    return admin ? 'admin' : 'unadmin';
  }
}
