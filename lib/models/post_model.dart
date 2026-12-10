import 'package:cloud_firestore/cloud_firestore.dart';

import '../services/secure_media.dart';

/// A sticker placed on a story.
///
///   {t: 'poll', q: 'Pizza?', o: ['Yes', 'No']}
///   {t: 'question', q: 'Ask me anything'}
///   {t: 'location', n: 'Pune'}
///   {t: 'mention', u: 'UID', n: '@rupesh'}
typedef StorySticker = Map<String, dynamic>;

/// A story: a photo, video or text shared with friends (or close friends).
///
/// It shows in friends' Story tab for 24 hours. After that it is deleted,
/// unless its owner chose to keep it on their profile ([keep]).
class PostModel {
  /// How long a story stays in the Story tab.
  static const Duration life = Duration(hours: 24);

  /// Backgrounds of text stories.
  static const List<int> textBackgrounds = [
    0xFF6C63FF,
    0xFFFF7AA2,
    0xFF00A884,
    0xFFF5A524,
    0xFF1B1B2F,
    0xFF2F80ED,
    0xFFE5534B,
    0xFF8E44AD,
  ];

  /// Fonts of text stories: 0 bold, 1 serif, 2 handwriting-like, 3 mono.
  static const int fontCount = 4;

  final String id;
  final String userId;
  final String imageUrl;
  final String description;

  /// Text story (no photo / video).
  final String text;
  final int bg;
  final int font;

  final DateTime createdAt;
  final bool isVideo;
  final String? thumbnailUrl;

  /// Stay on the owner's profile after the 24 hours are over.
  final bool keep;

  /// 'friends' or 'close' (only [allowed] see it).
  final String audience;
  final List<String> allowed;

  final List<StorySticker> stickers;

  /// Poll answers: voter uid → option index.
  final Map<String, int> votes;

  /// Music: an encrypted 15-second clip (see SecureMedia) and the song's
  /// name; '' without music.
  final String music;
  final String musicName;

  PostModel({
    required this.id,
    required this.userId,
    required this.imageUrl,
    required this.description,
    required this.createdAt,
    this.text = '',
    this.bg = 0,
    this.font = 0,
    this.isVideo = false,
    this.thumbnailUrl,
    this.keep = false,
    this.audience = 'friends',
    this.allowed = const [],
    this.stickers = const [],
    this.votes = const {},
    this.music = '',
    this.musicName = '',
  });

  bool get hasMusic => music.isNotEmpty;

  bool get isText => imageUrl.isEmpty && text.isNotEmpty;
  bool get closeFriendsOnly => audience == 'close';

  DateTime get expiresAt => createdAt.add(life);

  /// Still inside its 24 hours (shown in the Story tab).
  bool get isLive => DateTime.now().isBefore(expiresAt);

  /// Shown on the owner's profile: while live, and afterwards if kept.
  bool get onProfile => keep || isLive;

  /// The picture that stands for this story (the video's cover for videos).
  String get coverUrl => isVideo ? (thumbnailUrl ?? '') : imageUrl;

  int get bgColor => textBackgrounds[bg.clamp(0, textBackgrounds.length - 1)];

  factory PostModel.fromMap(Map<String, dynamic> map, String id) {
    // Photo / video stories are always encrypted: their media is in `media`
    // (and a video's cover in `thumb`). Anything else is a text story.
    final raw = map['media'];
    final media = raw is String && SecureMedia.isEncrypted(raw) ? raw : '';
    final rawThumb = map['thumb'];
    final thumb = rawThumb is String && SecureMedia.isEncrypted(rawThumb)
        ? rawThumb
        : null;
    return PostModel(
      id: id,
      userId: map['userId'] ?? '',
      imageUrl: media,
      description: map['description'] ?? '',
      text: media.isEmpty ? (map['text'] ?? '').toString() : '',
      bg: (map['bg'] as num?)?.toInt() ?? 0,
      font: (map['font'] as num?)?.toInt() ?? 0,
      createdAt: map['createdAt'] != null
          ? (map['createdAt'] as Timestamp).toDate()
          : DateTime.now(),
      isVideo: media.isNotEmpty && map['mediaVideo'] == true,
      thumbnailUrl: thumb,
      keep: map['keep'] == true,
      audience: (map['audience'] ?? 'friends').toString(),
      allowed: List<String>.from(map['allowed'] ?? const []),
      stickers: [
        for (final s in (map['stickers'] as List? ?? const []))
          if (s is Map) Map<String, dynamic>.from(s),
      ],
      votes: {
        for (final e in ((map['votes'] as Map?) ?? const {}).entries)
          if (e.value is num) e.key.toString(): (e.value as num).toInt(),
      },
      music: map['music'] is String && SecureMedia.isEncrypted(map['music'])
          ? map['music'] as String
          : '',
      musicName: (map['musicName'] ?? '').toString(),
    );
  }
}
