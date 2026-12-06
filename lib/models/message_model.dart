import 'dart:convert';

enum MessageType {
  text,
  image,
  gif,
  sticker,
  video,
  audio, // voice message
  file, // document
  location,
  contact,
  poll,
}

/// Where one of *my* messages is on its way to the other side.
enum MessageStatus { sending, sent, delivered, read, failed }

/// A chat message as it lives on this device.
///
/// Messages are stored in the on-device database in plain text (the same way
/// WhatsApp keeps its local store); they are only encrypted while in transit
/// through Firestore. [content] is therefore always readable text here.
class MessageModel {
  final String id;
  final String convId;
  final bool isGroup;
  final String senderId;
  final String content; // the text, or a photo / video caption
  final MessageType type;
  final String? imageUrl; // remote media URL (image / gif / video)
  final String? thumbnailUrl;
  final String? localPath; // media saved on this device, if any

  /// Key (base64) of end-to-end encrypted media. The file at [imageUrl]
  /// is ciphertext and only becomes viewable once decrypted on-device.
  final String? mediaKey;
  final DateTime timestamp;

  /// The sender's own clock when the message was written. Delivery / read
  /// receipts are expressed in this clock so devices never compare two
  /// different clocks.
  final int clientTs;
  final MessageStatus status;
  final bool isStarred;

  /// "This message was deleted" tombstone.
  final bool isDeleted;

  /// Type-specific details (file name and size, voice-note length, map
  /// position, shared contact, poll question and options, link preview…).
  final Map<String, dynamic> extra;

  /// Emoji reactions: uid → emoji.
  final Map<String, String> reactions;

  /// Poll votes: uid → chosen option indexes.
  final Map<String, List<int>> votes;

  /// The sender changed the text after sending.
  final bool isEdited;

  /// Disappearing message: when it removes itself (ms since epoch).
  final int? expiresAt;

  // ── Reply fields ───────────────────────────────────────────────────────────
  final String? replyToId;
  final String? replyToContent; // plain text, or a media URL
  final String? replyToSenderId;
  final MessageType? replyToType;

  const MessageModel({
    required this.id,
    this.convId = '',
    this.isGroup = false,
    required this.senderId,
    required this.content,
    required this.type,
    this.imageUrl,
    this.thumbnailUrl,
    this.localPath,
    this.mediaKey,
    required this.timestamp,
    int? clientTs,
    this.status = MessageStatus.sent,
    this.isStarred = false,
    this.isDeleted = false,
    this.extra = const {},
    this.reactions = const {},
    this.votes = const {},
    this.isEdited = false,
    this.expiresAt,
    this.replyToId,
    this.replyToContent,
    this.replyToSenderId,
    this.replyToType,
  }) : clientTs = clientTs ?? 0;

  bool get hasReply => replyToId != null && replyToContent != null;

  /// A shared checklist (sent as a poll, so older apps still show its
  /// items): `extra` has `cl: true`, `it` = [{k, t}] and `done` = {k: uid}.
  bool get isChecklist => type == MessageType.poll && extra['cl'] == true;

  /// The checklist's items: (key, text), in the order they were added.
  List<({String key, String text})> get checklistItems => [
    for (final e in (extra['it'] as List? ?? const []))
      if (e is Map && e['k'] != null)
        (key: e['k'].toString(), text: (e['t'] ?? '').toString()),
  ];

  /// Item key → who ticked it.
  Map<String, String> get checklistDone => {
    for (final e in ((extra['done'] as Map?) ?? const {}).entries)
      e.key.toString(): e.value.toString(),
  };

  /// Photo / GIF / sticker / video — shown as a picture in the bubble.
  bool get isMedia =>
      type == MessageType.image ||
      type == MessageType.gif ||
      type == MessageType.sticker ||
      type == MessageType.video;

  /// Has a file on the server that must be fetched to be used.
  bool get hasAttachment =>
      isMedia || type == MessageType.audio || type == MessageType.file;
  bool get isEncryptedMedia => mediaKey != null && mediaKey!.isNotEmpty;

  /// Shown in place of a message this device could not decrypt.
  static const String undecryptable =
      '\u{1F512} This message could not be decrypted on this device.';
  bool get isUndecryptable => content == undecryptable;

  /// Kept for older call sites: a message counts as read once its status says so.
  bool get isRead => status == MessageStatus.read;

  /// One-line description for chat lists, reply banners and notifications.
  String get preview {
    if (isDeleted) return 'This message was deleted';
    switch (type) {
      case MessageType.text:
        return content;
      case MessageType.image:
        return content.trim().isEmpty ? '📷 Photo' : '📷 ${content.trim()}';
      case MessageType.gif:
        return '🎞 GIF';
      case MessageType.sticker:
        return '😊 Sticker';
      case MessageType.video:
        return content.trim().isEmpty ? '🎥 Video' : '🎥 ${content.trim()}';
      case MessageType.audio:
        return '🎤 Voice message';
      case MessageType.file:
        return '📄 ${extra['name'] ?? 'Document'}';
      case MessageType.location:
        return '📍 Location';
      case MessageType.contact:
        return '👤 ${extra['name'] ?? 'Contact'}';
      case MessageType.poll:
        if (isChecklist) return '📋 ${extra['q'] ?? 'Checklist'}';
        return '📊 ${extra['q'] ?? 'Poll'}';
    }
  }

  /// How a reply quotes this message (no emoji: the quote has its own
  /// icon): "Photo", "Aadhaar.pdf", "Daddy", the poll question…
  String get replyLabel {
    switch (type) {
      case MessageType.text:
        return content;
      case MessageType.image:
        return content.trim().isEmpty ? 'Photo' : content.trim();
      case MessageType.gif:
        return 'GIF';
      case MessageType.sticker:
        return 'Sticker';
      case MessageType.video:
        return content.trim().isEmpty ? 'Video' : content.trim();
      case MessageType.audio:
        return 'Voice message';
      case MessageType.file:
        return (extra['name'] ?? 'Document').toString();
      case MessageType.location:
        return extra['live'] == true ? 'Live location' : 'Location';
      case MessageType.contact:
        return (extra['name'] ?? 'Contact').toString();
      case MessageType.poll:
        return (extra['q'] ?? 'Poll').toString();
    }
  }

  static MessageType parseType(Object? value) {
    return MessageType.values.firstWhere(
      (e) => e.name == (value ?? 'text'),
      orElse: () => MessageType.text,
    );
  }

  MessageModel copyWith({
    String? content,
    String? localPath,
    DateTime? timestamp,
    MessageStatus? status,
    bool? isStarred,
    bool? isDeleted,
    Map<String, String>? reactions,
    Map<String, List<int>>? votes,
    bool? isEdited,
    int? expiresAt,
  }) {
    return MessageModel(
      id: id,
      convId: convId,
      isGroup: isGroup,
      senderId: senderId,
      content: content ?? this.content,
      type: type,
      imageUrl: imageUrl,
      thumbnailUrl: thumbnailUrl,
      localPath: localPath ?? this.localPath,
      mediaKey: mediaKey,
      timestamp: timestamp ?? this.timestamp,
      clientTs: clientTs,
      status: status ?? this.status,
      isStarred: isStarred ?? this.isStarred,
      isDeleted: isDeleted ?? this.isDeleted,
      extra: extra,
      reactions: reactions ?? this.reactions,
      votes: votes ?? this.votes,
      isEdited: isEdited ?? this.isEdited,
      expiresAt: expiresAt ?? this.expiresAt,
      replyToId: replyToId,
      replyToContent: replyToContent,
      replyToSenderId: replyToSenderId,
      replyToType: replyToType,
    );
  }

  // ── Local database row ─────────────────────────────────────────────────────

  factory MessageModel.fromRow(Map<String, Object?> row) {
    final ts = (row['ts'] as int?) ?? 0;
    return MessageModel(
      id: row['id'] as String,
      convId: (row['conv_id'] as String?) ?? '',
      isGroup: (row['is_group'] as int? ?? 0) == 1,
      senderId: (row['sender_id'] as String?) ?? '',
      content: (row['body'] as String?) ?? '',
      type: parseType(row['type']),
      imageUrl: row['media_url'] as String?,
      thumbnailUrl: row['thumb_url'] as String?,
      localPath: row['local_path'] as String?,
      mediaKey: row['media_key'] as String?,
      timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
      clientTs: (row['client_ts'] as int?) ?? ts,
      status: _statusFromInt(row['status'] as int? ?? 1),
      isStarred: (row['starred'] as int? ?? 0) == 1,
      isDeleted: (row['deleted'] as int? ?? 0) == 1,
      extra: _map(row['extra']),
      reactions: _map(
        row['reactions'],
      ).map((k, v) => MapEntry(k, v.toString())),
      votes: _map(
        row['votes'],
      ).map((k, v) => MapEntry(k, List<int>.from(v as List))),
      isEdited: (row['edited'] as int? ?? 0) == 1,
      expiresAt: row['expires_at'] as int?,
      replyToId: row['reply_to_id'] as String?,
      replyToContent: row['reply_body'] as String?,
      replyToSenderId: row['reply_sender_id'] as String?,
      replyToType: row['reply_type'] == null
          ? null
          : parseType(row['reply_type']),
    );
  }

  Map<String, Object?> toRow() {
    return {
      'id': id,
      'conv_id': convId,
      'is_group': isGroup ? 1 : 0,
      'sender_id': senderId,
      'type': type.name,
      'body': content,
      'media_url': imageUrl,
      'thumb_url': thumbnailUrl,
      'local_path': localPath,
      'media_key': mediaKey,
      'ts': timestamp.millisecondsSinceEpoch,
      'client_ts': clientTs == 0 ? timestamp.millisecondsSinceEpoch : clientTs,
      'status': _statusToInt(status),
      'starred': isStarred ? 1 : 0,
      'deleted': isDeleted ? 1 : 0,
      'extra': extra.isEmpty ? null : jsonEncode(extra),
      'reactions': reactions.isEmpty ? null : jsonEncode(reactions),
      'votes': votes.isEmpty ? null : jsonEncode(votes),
      'edited': isEdited ? 1 : 0,
      'expires_at': expiresAt,
      'reply_to_id': replyToId,
      'reply_body': replyToContent,
      'reply_sender_id': replyToSenderId,
      'reply_type': replyToType?.name,
    };
  }

  static Map<String, dynamic> _map(Object? raw) {
    if (raw is! String || raw.isEmpty) return const {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return const {};
    }
  }

  static MessageStatus _statusFromInt(int v) {
    switch (v) {
      case 0:
        return MessageStatus.sending;
      case -1:
        return MessageStatus.failed;
      default:
        return MessageStatus.sent;
    }
  }

  static int _statusToInt(MessageStatus s) {
    switch (s) {
      case MessageStatus.sending:
        return 0;
      case MessageStatus.failed:
        return -1;
      case MessageStatus.sent:
      case MessageStatus.delivered:
      case MessageStatus.read:
        return 1;
    }
  }

  // ── End-to-end encrypted payload ───────────────────────────────────────────

  /// The JSON that gets encrypted. Everything about the message is in here;
  /// the server sees none of it.
  Map<String, dynamic> toPayload() => {
    't': type.name,
    'x': content,
    'u': ?imageUrl,
    'tu': ?thumbnailUrl,
    'k': ?mediaKey,
    if (extra.isNotEmpty) 'e': extra,
    if (expiresAt != null)
      'ex': ((expiresAt! - timestamp.millisecondsSinceEpoch) / 1000).round(),
    if (replyToId != null)
      'r': {
        'i': replyToId,
        'b': replyToContent ?? '',
        's': replyToSenderId,
        't': replyToType?.name,
      },
  };

  factory MessageModel.fromPayload(
    Map<String, dynamic> payload,
    String id, {
    required String convId,
    required bool isGroup,
    required String senderId,
    required DateTime timestamp,
    required int clientTs,
  }) {
    final reply = payload['r'];
    return MessageModel(
      id: id,
      convId: convId,
      isGroup: isGroup,
      senderId: senderId,
      content: (payload['x'] ?? '') as String,
      type: parseType(payload['t']),
      imageUrl: payload['u'] as String?,
      thumbnailUrl: payload['tu'] as String?,
      mediaKey: payload['k'] as String?,
      extra: payload['e'] is Map
          ? Map<String, dynamic>.from(payload['e'] as Map)
          : const {},
      timestamp: timestamp,
      clientTs: clientTs,
      status: MessageStatus.sent,
      expiresAt: payload['ex'] is num
          ? timestamp.millisecondsSinceEpoch +
                ((payload['ex'] as num) * 1000).round()
          : null,
      replyToId: reply is Map ? reply['i'] as String? : null,
      replyToContent: reply is Map ? (reply['b'] ?? '') as String : null,
      replyToSenderId: reply is Map ? reply['s'] as String? : null,
      replyToType: reply is Map && reply['t'] != null
          ? parseType(reply['t'])
          : null,
    );
  }
}
