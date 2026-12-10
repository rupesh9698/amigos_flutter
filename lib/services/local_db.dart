import 'dart:convert';
import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/message_model.dart';
import 'e2e/signal_protocol.dart';

/// The on-device message store (SQLite).
///
/// This is the source of truth for chat history — exactly like WhatsApp, the
/// server only holds a message until it has been delivered to the recipient's
/// phone. One database file per signed-in account.
class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();

  static const int _version = 4;

  /// Double Ratchet state per peer (end-to-end encryption).
  static const String _createSessions =
      'CREATE TABLE IF NOT EXISTS e2e_sessions '
      '(peer TEXT PRIMARY KEY, state TEXT NOT NULL)';

  /// Ids of relay documents that carried no message of their own (reactions,
  /// edits, poll votes) and have already been applied. Their one-time keys
  /// are gone, so they must never be processed twice.
  static const String _createSeen =
      'CREATE TABLE IF NOT EXISTS seen_ids '
      '(id TEXT PRIMARY KEY, ts INTEGER NOT NULL)';

  /// Call history (kept on the phone; the server forgets calls after a day).
  /// hidden: 1 = not shown in its chat any more, 2 = not in the Calls tab.
  static const String _createCalls =
      'CREATE TABLE IF NOT EXISTS calls ('
      'id TEXT PRIMARY KEY, peer TEXT, group_id TEXT, '
      'is_group INTEGER NOT NULL DEFAULT 0, type TEXT NOT NULL, '
      'direction TEXT NOT NULL, status TEXT NOT NULL, '
      'ts INTEGER NOT NULL, duration INTEGER NOT NULL DEFAULT 0, '
      'hidden INTEGER NOT NULL DEFAULT 0)';

  Database? _db;
  String? _uid;
  Future<Database>? _opening;

  String? get uid => _uid;
  bool get isOpen => _db != null;

  static Future<String> pathFor(String uid) async {
    final dir = await getDatabasesPath();
    return p.join(dir, 'amigos_$uid.db');
  }

  /// Opens (or switches to) the database of [uid].
  Future<Database> open(String uid) {
    if (_db != null && _uid == uid) return Future.value(_db!);
    return _opening ??= _open(uid).whenComplete(() => _opening = null);
  }

  Future<Database> _open(String uid) async {
    if (_db != null && _uid != uid) await close();
    final db = await openDatabase(
      await pathFor(uid),
      version: _version,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE messages (
            id TEXT PRIMARY KEY,
            conv_id TEXT NOT NULL,
            is_group INTEGER NOT NULL DEFAULT 0,
            sender_id TEXT NOT NULL,
            type TEXT NOT NULL DEFAULT 'text',
            body TEXT NOT NULL DEFAULT '',
            media_url TEXT,
            thumb_url TEXT,
            local_path TEXT,
            media_key TEXT,
            extra TEXT,
            reactions TEXT,
            votes TEXT,
            edited INTEGER NOT NULL DEFAULT 0,
            expires_at INTEGER,
            ts INTEGER NOT NULL,
            client_ts INTEGER NOT NULL,
            status INTEGER NOT NULL DEFAULT 1,
            starred INTEGER NOT NULL DEFAULT 0,
            deleted INTEGER NOT NULL DEFAULT 0,
            reply_to_id TEXT,
            reply_body TEXT,
            reply_sender_id TEXT,
            reply_type TEXT
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_messages_conv_ts ON messages (conv_id, ts DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_messages_starred ON messages (starred) WHERE starred = 1',
        );
        await db.execute('''
          CREATE TABLE conv_meta (
            conv_id TEXT PRIMARY KEY,
            sync_ts INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute(
          'CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
        );
        await db.execute(_createSessions);
        await db.execute(_createSeen);
        await db.execute(_createCalls);
      },
      onUpgrade: (db, from, _) async {
        if (from < 2) {
          await db.execute('ALTER TABLE messages ADD COLUMN media_key TEXT');
          await db.execute(_createSessions);
        }
        if (from < 3) {
          for (final column in const [
            'extra TEXT',
            'reactions TEXT',
            'votes TEXT',
            'edited INTEGER NOT NULL DEFAULT 0',
            'expires_at INTEGER',
          ]) {
            await db.execute('ALTER TABLE messages ADD COLUMN $column');
          }
          await db.execute(_createSeen);
          await db.execute(_createCalls);
        }
        // Before 3 the table did not exist: it was just made, complete.
        if (from == 3) {
          await db.execute(
            'ALTER TABLE calls ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0',
          );
        }
      },
    );
    _db = db;
    _uid = uid;
    return db;
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _uid = null;
    await db?.close();
  }

  Database get _d {
    final db = _db;
    if (db == null) throw StateError('LocalDb is not open');
    return db;
  }

  // ── Messages ───────────────────────────────────────────────────────────────

  /// Inserts a message. Returns false if a message with that id already
  /// existed (nothing is overwritten).
  Future<bool> insertIfAbsent(MessageModel m) async {
    final id = await _d.insert(
      'messages',
      m.toRow(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return id != 0;
  }

  Future<void> upsert(MessageModel m) async {
    await _d.insert(
      'messages',
      m.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Bulk insert used by sync and restore; existing ids are left untouched.
  Future<int> insertAllIfAbsent(Iterable<Map<String, Object?>> rows) async {
    var inserted = 0;
    await _d.transaction((txn) async {
      final batch = txn.batch();
      for (final row in rows) {
        batch.insert(
          'messages',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      final results = await batch.commit(continueOnError: true);
      inserted = results.where((r) => r is int && r != 0).length;
    });
    return inserted;
  }

  Future<MessageModel?> getMessage(String id) async {
    final rows = await _d.query(
      'messages',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : MessageModel.fromRow(rows.first);
  }

  /// The key of [uid]'s live-location share [sid] in [convId]: it arrived in
  /// their "live location" message.
  Future<String?> liveLocationKey(String convId, String uid, String sid) async {
    final rows = await _d.query(
      'messages',
      columns: ['extra'],
      where:
          "conv_id = ? AND sender_id = ? AND type = 'location' "
          'AND extra LIKE ?',
      whereArgs: [convId, uid, '%$sid%'],
      orderBy: 'ts DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    try {
      final extra = jsonDecode(rows.first['extra'] as String) as Map;
      return extra['sid'] == sid ? extra['k'] as String? : null;
    } catch (_) {
      return null;
    }
  }

  /// Newest first. Pass [beforeTs] to page further back.
  Future<List<MessageModel>> page(
    String convId, {
    int limit = 60,
    int? beforeTs,
  }) async {
    final rows = await _d.query(
      'messages',
      where: beforeTs == null ? 'conv_id = ?' : 'conv_id = ? AND ts < ?',
      whereArgs: beforeTs == null ? [convId] : [convId, beforeTs],
      orderBy: 'ts DESC, id DESC',
      limit: limit,
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// Everything from [sinceTs] to now, newest first (jump-to-message).
  Future<List<MessageModel>> since(String convId, int sinceTs) async {
    final rows = await _d.query(
      'messages',
      where: 'conv_id = ? AND ts >= ?',
      whereArgs: [convId, sinceTs],
      orderBy: 'ts DESC, id DESC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  Future<List<MessageModel>> search(String convId, String query) async {
    final like = '%${query.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final rows = await _d.query(
      'messages',
      where:
          "conv_id = ? AND deleted = 0 AND type = 'text' AND body LIKE ? ESCAPE '\\'",
      whereArgs: [convId, like],
      orderBy: 'ts DESC',
      limit: 200,
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// Messages of [types] in [convId], newest first (shared media screen).
  Future<List<MessageModel>> ofTypes(String convId, List<String> types) async {
    if (types.isEmpty) return const [];
    final rows = await _d.query(
      'messages',
      where:
          'conv_id = ? AND deleted = 0 AND type IN (${List.filled(types.length, '?').join(',')})',
      whereArgs: [convId, ...types],
      orderBy: 'ts DESC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// Messages of [convId] whose details contain [fragment] (an exact piece
  /// of their JSON, like `"kind":"galbum"`), newest first.
  Future<List<MessageModel>> withExtra(
    String convId,
    String fragment, {
    List<String> types = const [],
  }) async {
    // "!" escapes LIKE's wildcards (ids contain "_").
    final escaped = fragment
        .replaceAll('!', '!!')
        .replaceAll('%', '!%')
        .replaceAll('_', '!_');
    final typeFilter = types.isEmpty
        ? ''
        : ' AND type IN (${List.filled(types.length, '?').join(',')})';
    final rows = await _d.query(
      'messages',
      where:
          "conv_id = ? AND deleted = 0 AND extra LIKE ? ESCAPE '!'$typeFilter",
      whereArgs: [convId, '%$escaped%', ...types],
      orderBy: 'ts DESC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// Text messages containing a link, newest first.
  Future<List<MessageModel>> withLinks(String convId) async {
    final rows = await _d.query(
      'messages',
      where:
          "conv_id = ? AND deleted = 0 AND type = 'text' AND (body LIKE '%http://%' OR body LIKE '%https://%')",
      whereArgs: [convId],
      orderBy: 'ts DESC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  Future<void> deleteMessage(String id) =>
      _d.delete('messages', where: 'id = ?', whereArgs: [id]);

  Future<List<MessageModel>> starred() async {
    final rows = await _d.query(
      'messages',
      where: 'starred = 1 AND deleted = 0',
      orderBy: 'ts DESC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  Future<List<MessageModel>> pendingOutgoing(String myUid) async {
    final rows = await _d.query(
      'messages',
      where: 'status = 0 AND sender_id = ?',
      whereArgs: [myUid],
      orderBy: 'ts ASC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// My messages that failed to send, since [sinceMs], oldest first.
  Future<List<MessageModel>> failedOutgoing(String myUid, int sinceMs) async {
    final rows = await _d.query(
      'messages',
      where: 'status = -1 AND sender_id = ? AND deleted = 0 AND ts > ?',
      whereArgs: [myUid, sinceMs],
      orderBy: 'ts ASC',
      limit: 200,
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// My messages dated after [ms] (scheduled ones wait in the future).
  Future<List<MessageModel>> outgoingAfter(
    String myUid,
    int ms, {
    String? convId,
  }) async {
    final rows = await _d.query(
      'messages',
      where:
          'sender_id = ? AND deleted = 0 AND ts > ?'
          '${convId == null ? '' : ' AND conv_id = ?'}',
      whereArgs: [myUid, ms, ?convId],
      orderBy: 'ts ASC',
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  Future<int?> latestIncomingClientTs(String convId, String myUid) async {
    final rows = await _d.rawQuery(
      'SELECT MAX(client_ts) AS m FROM messages WHERE conv_id = ? AND sender_id != ?',
      [convId, myUid],
    );
    return rows.first['m'] as int?;
  }

  Future<void> updateFields(String id, Map<String, Object?> fields) async {
    if (fields.isEmpty) return;
    await _d.update('messages', fields, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> setStarred(String id, bool starred) =>
      updateFields(id, {'starred': starred ? 1 : 0});

  Future<void> setStarredMany(Iterable<String> ids) async {
    final batch = _d.batch();
    for (final id in ids) {
      batch.update(
        'messages',
        {'starred': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Turns a message into a "deleted" tombstone, dropping its content.
  Future<void> markDeleted(String id) => updateFields(id, {
    'deleted': 1,
    'body': '',
    'media_url': null,
    'thumb_url': null,
    'local_path': null,
    'starred': 0,
    'type': 'text',
  });

  Future<void> deleteMessages(Iterable<String> ids) async {
    final batch = _d.batch();
    for (final id in ids) {
      batch.delete('messages', where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> deleteConversation(String convId) async {
    await _d.delete('messages', where: 'conv_id = ?', whereArgs: [convId]);
    // Its calls go from the chat too, but stay in the Calls tab.
    await _d.rawUpdate(
      'UPDATE calls SET hidden = hidden | 1 WHERE group_id = ? '
      "OR (is_group = 0 AND IFNULL(peer, '') <> '' AND INSTR(?, peer) > 0)",
      [convId, convId],
    );
  }

  Future<int> messageCount() async {
    final rows = await _d.rawQuery('SELECT COUNT(*) AS c FROM messages');
    return (rows.first['c'] as int?) ?? 0;
  }

  // ── Per-conversation sync watermark ────────────────────────────────────────

  Future<int> syncTs(String convId) async {
    final rows = await _d.query(
      'conv_meta',
      columns: ['sync_ts'],
      where: 'conv_id = ?',
      whereArgs: [convId],
      limit: 1,
    );
    return rows.isEmpty ? 0 : (rows.first['sync_ts'] as int? ?? 0);
  }

  Future<void> setSyncTs(String convId, int ts) async {
    // Two plain statements instead of an UPSERT: Android 7–9 ship SQLite
    // versions that predate "ON CONFLICT ... DO UPDATE".
    await _d.rawInsert(
      'INSERT OR IGNORE INTO conv_meta (conv_id, sync_ts) VALUES (?, 0)',
      [convId],
    );
    await _d.rawUpdate(
      'UPDATE conv_meta SET sync_ts = ? WHERE conv_id = ? AND sync_ts < ?',
      [ts, convId, ts],
    );
  }

  // ── Already-applied control messages ───────────────────────────────────────

  Future<bool> wasSeen(String id) async {
    final rows = await _d.query(
      'seen_ids',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> markSeen(String id) async {
    await _d.insert('seen_ids', {
      'id': id,
      'ts': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    // Relay documents expire after 30 days; older ids can never come back.
    await _d.delete(
      'seen_ids',
      where: 'ts < ?',
      whereArgs: [
        DateTime.now()
            .subtract(const Duration(days: 45))
            .millisecondsSinceEpoch,
      ],
    );
  }

  // ── Disappearing messages ──────────────────────────────────────────────────

  /// Messages whose timer has run out.
  Future<List<MessageModel>> expired() async {
    final rows = await _d.query(
      'messages',
      where: 'expires_at IS NOT NULL AND expires_at <= ?',
      whereArgs: [DateTime.now().millisecondsSinceEpoch],
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  // ── Search / storage ───────────────────────────────────────────────────────

  /// Text search across every conversation.
  Future<List<MessageModel>> searchAll(String query) async {
    final like = '%${query.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final rows = await _d.query(
      'messages',
      where: "deleted = 0 AND type = 'text' AND body LIKE ? ESCAPE '\\'",
      whereArgs: [like],
      orderBy: 'ts DESC',
      limit: 300,
    );
    return rows.map(MessageModel.fromRow).toList();
  }

  /// Per conversation: message count and names of media files kept locally.
  Future<Map<String, ({int messages, List<String> files, bool isGroup})>>
  usageByConversation() async {
    final rows = await _d.rawQuery(
      'SELECT conv_id, is_group, local_path FROM messages',
    );
    final out = <String, ({int messages, List<String> files, bool isGroup})>{};
    for (final row in rows) {
      final id = row['conv_id'] as String;
      final current =
          out[id] ??
          (
            messages: 0,
            files: <String>[],
            isGroup: (row['is_group'] as int? ?? 0) == 1,
          );
      final path = row['local_path'] as String?;
      if (path != null && path.isNotEmpty) current.files.add(path);
      out[id] = (
        messages: current.messages + 1,
        files: current.files,
        isGroup: current.isGroup,
      );
    }
    return out;
  }

  /// Every message with a file on this phone (for Manage storage).
  Future<List<Map<String, Object?>>> localFiles() => _d.rawQuery(
    'SELECT id, conv_id, is_group, type, local_path, ts, starred '
    "FROM messages WHERE local_path IS NOT NULL AND local_path != ''",
  );

  /// Forgets the on-device files of these messages (messages stay).
  Future<void> clearLocalPathsOf(List<String> ids) async {
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      await _d.update(
        'messages',
        {'local_path': null},
        where: 'id IN (${List.filled(part.length, '?').join(',')})',
        whereArgs: part,
      );
    }
  }

  /// Forgets the on-device media files of a conversation (messages stay).
  Future<void> clearLocalPaths(String convId) async {
    await _d.update(
      'messages',
      {'local_path': null},
      where: 'conv_id = ?',
      whereArgs: [convId],
    );
  }

  // ── Call history ───────────────────────────────────────────────────────────

  /// A call already in the history is left as it is (an incoming call can
  /// be noted twice: by its push and by the app).
  Future<void> logCall(Map<String, Object?> row) async {
    await _d.insert('calls', row, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> updateCall(String id, Map<String, Object?> fields) async {
    await _d.update('calls', fields, where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Map<String, Object?>>> callHistory({int limit = 200}) => _d.query(
    'calls',
    where: 'hidden & 2 = 0',
    orderBy: 'ts DESC',
    limit: limit,
  );

  /// The calls of one chat, oldest first.
  Future<List<Map<String, Object?>>> chatCalls({
    String? peer,
    String? groupId,
  }) async {
    final rows = await _d.query(
      'calls',
      where: groupId != null
          ? 'group_id = ? AND hidden & 1 = 0'
          : 'is_group = 0 AND peer = ? AND hidden & 1 = 0',
      whereArgs: [groupId ?? peer],
      orderBy: 'ts DESC',
      limit: 300,
    );
    return rows.reversed.toList();
  }

  Future<void> hideChatCall(String id) =>
      _d.rawUpdate('UPDATE calls SET hidden = hidden | 1 WHERE id = ?', [id]);

  /// Empties the Calls tab; the chats keep their calls.
  Future<void> clearCallHistory() =>
      _d.rawUpdate('UPDATE calls SET hidden = hidden | 2');

  /// Every call still shown somewhere, for backups.
  Future<List<Map<String, Object?>>> exportCalls() =>
      _d.query('calls', where: 'hidden & 3 <> 3', orderBy: 'ts ASC');

  /// Calls from a backup; ones already on this phone are kept as they are.
  Future<void> importCalls(Iterable<Map<String, Object?>> rows) async {
    const columns = {
      'id',
      'peer',
      'group_id',
      'is_group',
      'type',
      'direction',
      'status',
      'ts',
      'duration',
      'hidden',
    };
    await _d.transaction((txn) async {
      final batch = txn.batch();
      for (final row in rows) {
        if (row['id'] is! String) continue;
        batch.insert('calls', {
          for (final e in row.entries)
            if (columns.contains(e.key)) e.key: e.value,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(continueOnError: true, noResult: true);
    });
  }

  // ── Encryption sessions ────────────────────────────────────────────────────

  /// Loads the sessions held with [peer], lets [action] use (and advance)
  /// them, and saves the result — all inside one write transaction, so two
  /// isolates can never fork the same ratchet. If [action] throws, nothing
  /// is saved.
  Future<T> withSessions<T>(
    String peer,
    Future<T> Function(PeerSessions sessions) action,
  ) {
    return _d.transaction((txn) async {
      final rows = await txn.query(
        'e2e_sessions',
        where: 'peer = ?',
        whereArgs: [peer],
        limit: 1,
      );
      final sessions = PeerSessions.deserialize(
        rows.isEmpty ? null : rows.first['state'] as String?,
      );
      final result = await action(sessions);
      await txn.insert('e2e_sessions', {
        'peer': peer,
        'state': sessions.serialize(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return result;
    });
  }

  // ── Small key/value store ──────────────────────────────────────────────────

  Future<String?> getValue(String key) async {
    final rows = await _d.query(
      'kv',
      where: 'k = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['v'] as String?;
  }

  Future<void> setValue(String key, String value) async {
    await _d.insert('kv', {
      'k': key,
      'v': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ── Backup / restore ───────────────────────────────────────────────────────

  Future<List<Map<String, Object?>>> exportMessages() =>
      _d.query('messages', orderBy: 'ts ASC');

  Future<List<Map<String, Object?>>> exportConvMeta() => _d.query('conv_meta');

  Future<void> importConvMeta(Iterable<Map<String, Object?>> rows) async {
    for (final row in rows) {
      final id = row['conv_id'] as String?;
      final ts = row['sync_ts'] as int?;
      if (id != null && ts != null) await setSyncTs(id, ts);
    }
  }
}
