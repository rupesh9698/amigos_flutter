import 'package:cloud_firestore/cloud_firestore.dart';

enum StoryMediaType { image, video }

class StoryItemModel {
  final String id;
  final String mediaUrl;
  final String? thumbnailUrl;
  final StoryMediaType mediaType;
  final DateTime createdAt;
  final DateTime expiresAt;
  final List<String> viewedBy;
  final int duration; // seconds: 5 for image, actual for video (max 15)

  StoryItemModel({
    required this.id,
    required this.mediaUrl,
    this.thumbnailUrl,
    required this.mediaType,
    required this.createdAt,
    required this.expiresAt,
    required this.viewedBy,
    this.duration = 5,
  });

  bool get isExpired => DateTime.now().isAfter(expiresAt);
  bool isViewedBy(String uid) => viewedBy.contains(uid);

  factory StoryItemModel.fromMap(Map<String, dynamic> map, String id) {
    return StoryItemModel(
      id: id,
      mediaUrl: map['mediaUrl'] ?? '',
      thumbnailUrl: map['thumbnailUrl'],
      mediaType: map['mediaType'] == 'video'
          ? StoryMediaType.video
          : StoryMediaType.image,
      createdAt: (map['createdAt'] as Timestamp).toDate(),
      expiresAt: (map['expiresAt'] as Timestamp).toDate(),
      viewedBy: List<String>.from(map['viewedBy'] ?? []),
      duration: map['duration'] ?? 5,
    );
  }

  Map<String, dynamic> toMap() => {
    'mediaUrl': mediaUrl,
    if (thumbnailUrl != null) 'thumbnailUrl': thumbnailUrl,
    'mediaType': mediaType.name,
    'createdAt': Timestamp.fromDate(createdAt),
    'expiresAt': Timestamp.fromDate(expiresAt),
    'viewedBy': viewedBy,
    'duration': duration,
  };
}

class StoryModel {
  final String userId;
  final List<StoryItemModel> items;

  StoryModel({required this.userId, required this.items});

  List<StoryItemModel> get activeItems =>
      items.where((s) => !s.isExpired).toList();

  bool allViewedBy(String uid) {
    final active = activeItems;
    if (active.isEmpty) return false;
    return active.every((s) => s.isViewedBy(uid));
  }

  bool get hasActiveStories => activeItems.isNotEmpty;
}
