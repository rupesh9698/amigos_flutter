import 'dart:io';

import '../widgets/chat/chat_wallpaper.dart';
import '../l10n/l10n.dart';
import '../config/app_colors.dart';
import 'package:flutter/material.dart';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A chat folder the user made ("Family", "Work"): a name and the chats
/// and groups in it. Shown as a tab next to All · Unread · Favourites.
class ChatFolder {
  final String id;
  final String name;
  final Set<String> chats;

  const ChatFolder({required this.id, required this.name, required this.chats});

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'chats': chats.toList(),
  };

  static ChatFolder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'];
    if (id is! String || name is! String || name.trim().isEmpty) return null;
    return ChatFolder(
      id: id,
      name: name,
      chats: Set<String>.from((raw['chats'] as List?) ?? const []),
    );
  }
}

/// When media may download by itself.
enum AutoDownload { always, wifiOnly, never }

/// Who may see something of mine.
enum Audience { everyone, friends }

/// Everything the user can choose in Settings, plus per-chat choices
/// (pinned / archived / muted / locked chats, unsent drafts).
///
/// Stored on the phone. The few choices other people's phones or the server
/// must respect — muted chats, blocked users, last-seen / photo visibility —
/// are also mirrored onto the user's profile document.
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  late SharedPreferences _prefs;
  String _uid = '';

  // ── Device-wide ────────────────────────────────────────────────────────────
  bool onboardingDone = false;
  double fontScale = 1.0;
  int wallpaper = 0; // index into [wallpapers]

  /// A photo chosen as the wallpaper of every chat (over [wallpaper]).
  ChatWallpaper? wallpaperPhoto;
  bool enterToSend = false;
  ThemeMode themeMode = ThemeMode.system;

  /// `system`, `en`, `hi` or `mr`.
  String language = 'system';
  AutoDownload photos = AutoDownload.always;
  AutoDownload videos = AutoDownload.wifiOnly;

  /// Ask for fingerprint / face / PIN when the app is opened.
  bool appLock = false;

  // ── Per account ────────────────────────────────────────────────────────────
  bool readReceipts = true;
  bool showLastSeen = true;
  Audience photoAudience = Audience.everyone;
  Set<String> pinned = {};
  Set<String> archived = {};

  /// Groups deleted from this phone's chat list → when (ms). Hidden until
  /// something newer happens in them (a message, being added back); what
  /// came before stays deleted.
  Map<String, int> clearedGroups = {};

  /// Chats and groups marked as favourites (the Favourites filter).
  Set<String> favourites = {};

  /// The user's own chat folders, in tab order.
  List<ChatFolder> folders = [];

  /// Most folders one can make (tabs beyond this get unwieldy).
  static const int maxFolders = 10;

  /// People who see "close friends" stories.
  Set<String> closeFriends = {};

  /// People whose stories are hidden from the Story tab.
  Set<String> mutedStories = {};

  /// People who never see this user online or their last seen.
  Set<String> hideOnlineFrom = {};
  Set<String> muted = {};
  Set<String> blocked = {};

  /// Chats hidden behind fingerprint / face / PIN.
  Set<String> locked = {};
  Map<String, String> drafts = {};

  /// Chat themes chosen per chat (index into ChatTheme.all).
  Map<String, int> chatThemes = {};

  /// Wallpapers chosen for one chat or group (over the common one).
  Map<String, ChatWallpaper> chatWallpapers = {};

  static const int maxPinned = 3;

  /// Chat background choices (0 = the default soft tint).
  static const List<int> wallpapers = [
    0xFFF0EDFA, // lavender (default)
    0xFFFFFFFF, // white
    0xFFEAF6F0, // mint
    0xFFFDF1E7, // peach
    0xFFE8F1FB, // sky
    0xFFFBEAF0, // rose
    0xFFF3F0E6, // sand
    0xFFE9EBEF, // slate
  ];

  static const List<double> fontScales = [0.9, 1.0, 1.15, 1.3];

  /// Loads device-wide settings. Call once before `runApp`.
  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    onboardingDone = _prefs.getBool('onboarding_done') ?? false;
    fontScale = _prefs.getDouble('font_scale') ?? 1.0;
    wallpaper = (_prefs.getInt('wallpaper') ?? 0).clamp(
      0,
      wallpapers.length - 1,
    );
    wallpaperPhoto = _wallpaperFrom(_prefs.getString('wallpaper_photo'));
    enterToSend = _prefs.getBool('enter_to_send') ?? false;
    language = _prefs.getString('language') ?? 'system';
    L10n.use(language);
    themeMode = switch (_prefs.getString('theme_mode')) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };
    photos = _auto(_prefs.getString('auto_photos'), AutoDownload.always);
    videos = _auto(_prefs.getString('auto_videos'), AutoDownload.wifiOnly);
    appLock = _prefs.getBool('app_lock') ?? false;
  }

  static AutoDownload _auto(String? name, AutoDownload fallback) => AutoDownload
      .values
      .firstWhere((v) => v.name == name, orElse: () => fallback);

  /// Loads the signed-in account's own choices.
  Future<void> bindUser(String uid) async {
    if (_uid == uid) return;
    _uid = uid;
    await _prefs.reload();
    readReceipts = _prefs.getBool('read_receipts_$uid') ?? true;
    showLastSeen = _prefs.getBool('show_last_seen_$uid') ?? true;
    photoAudience = _prefs.getString('photo_audience_$uid') == 'friends'
        ? Audience.friends
        : Audience.everyone;
    pinned = _set('pinned_$uid');
    archived = _set('archived_$uid');
    clearedGroups = {};
    try {
      final raw = _prefs.getString('clearedGroups_$uid');
      if (raw != null) {
        (jsonDecode(raw) as Map).forEach((k, v) {
          if (v is num) clearedGroups[k as String] = v.toInt();
        });
      }
    } catch (_) {}
    favourites = _set('favourites_$uid');
    folders = _readFolders(_prefs.getString('folders_$uid'));
    closeFriends = _set('closeFriends_$uid');
    mutedStories = _set('mutedStories_$uid');
    hideOnlineFrom = _set('hideOnlineFrom_$uid');
    muted = _set('muted_$uid');
    blocked = _set('blocked_$uid');
    locked = _set('locked_$uid');
    final rawThemes = _prefs.getString('chat_themes_$uid');
    chatThemes = rawThemes == null
        ? {}
        : Map<String, int>.from(jsonDecode(rawThemes) as Map);
    chatWallpapers = {};
    try {
      final raw = _prefs.getString('chat_wallpapers_$uid');
      if (raw != null) {
        (jsonDecode(raw) as Map).forEach((k, v) {
          final wp = ChatWallpaper.fromJson(v);
          if (wp != null) chatWallpapers[k as String] = wp;
        });
      }
    } catch (_) {}
    final rawDrafts = _prefs.getString('drafts_$uid');
    drafts = rawDrafts == null
        ? {}
        : Map<String, String>.from(jsonDecode(rawDrafts) as Map);
    notifyListeners();
  }

  /// Background isolates (push handler) read the latest values from disk.
  Future<void> reloadForBackground(String uid) async {
    _prefs = await SharedPreferences.getInstance();
    await _prefs.reload();
    _uid = uid;
    muted = _set('muted_$uid');
    blocked = _set('blocked_$uid');
    locked = _set('locked_$uid');
    readReceipts = _prefs.getBool('read_receipts_$uid') ?? true;
    photos = _auto(_prefs.getString('auto_photos'), AutoDownload.always);
    videos = _auto(_prefs.getString('auto_videos'), AutoDownload.wifiOnly);
  }

  void unbind() {
    _uid = '';
    pinned = {};
    archived = {};
    clearedGroups = {};
    favourites = {};
    folders = [];
    closeFriends = {};
    mutedStories = {};
    hideOnlineFrom = {};
    muted = {};
    blocked = {};
    locked = {};
    drafts = {};
    chatThemes = {};
  }

  Set<String> _set(String key) => (_prefs.getStringList(key) ?? []).toSet();

  static List<ChatFolder> _readFolders(Object? raw) {
    try {
      final list = raw is String ? jsonDecode(raw) : raw;
      if (list is! List) return [];
      return [for (final f in list) ?ChatFolder.fromJson(f)];
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveFolders() => _prefs.setString(
    'folders_$_uid',
    jsonEncode([for (final f in folders) f.toJson()]),
  );

  /// Adds [folder], or replaces the one with its id.
  Future<void> saveFolder(ChatFolder folder) async {
    final i = folders.indexWhere((f) => f.id == folder.id);
    i < 0 ? folders.add(folder) : folders[i] = folder;
    await _saveFolders();
    notifyListeners();
  }

  Future<void> deleteFolder(String id) async {
    folders.removeWhere((f) => f.id == id);
    await _saveFolders();
    notifyListeners();
  }

  /// Puts [convId] in or takes it out of folder [folderId].
  Future<void> setInFolder(String folderId, String convId, bool inside) async {
    final i = folders.indexWhere((f) => f.id == folderId);
    if (i < 0) return;
    final chats = {...folders[i].chats};
    inside ? chats.add(convId) : chats.remove(convId);
    folders[i] = ChatFolder(
      id: folders[i].id,
      name: folders[i].name,
      chats: chats,
    );
    await _saveFolders();
    notifyListeners();
  }

  DocumentReference<Map<String, dynamic>> get _profile =>
      FirebaseFirestore.instance.collection('users').doc(_uid);

  Future<void> _mirror(Map<String, dynamic> fields) async {
    if (_uid.isEmpty) return;
    try {
      await _profile.set(fields, SetOptions(merge: true));
    } catch (e) {
      debugPrint('settings mirror failed: $e');
    }
  }

  // ── Setters ────────────────────────────────────────────────────────────────

  Future<void> completeOnboarding() async {
    onboardingDone = true;
    await _prefs.setBool('onboarding_done', true);
    notifyListeners();
  }

  Future<void> setFontScale(double value) async {
    fontScale = value;
    await _prefs.setDouble('font_scale', value);
    notifyListeners();
  }

  Future<void> setLanguage(String choice) async {
    language = choice;
    L10n.use(choice);
    await _prefs.setString('language', choice);
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    await _prefs.setString('theme_mode', mode.name);
    notifyListeners();
  }

  /// The colour of wallpaper [index] for the current theme: the pastel
  /// choices are deepened in dark mode so text stays readable.
  static Color wallpaperColor(int index) {
    final base = Color(wallpapers[index.clamp(0, wallpapers.length - 1)]);
    if (!AppColors.dark) return base;
    return index == 0
        ? AppColors.chatBackground
        : Color.lerp(base, const Color(0xFF000000), 0.84)!;
  }

  Future<void> setWallpaper(int index) async {
    wallpaper = index;
    await _prefs.setInt('wallpaper', index);
    notifyListeners();
  }

  static ChatWallpaper? _wallpaperFrom(String? raw) {
    if (raw == null) return null;
    try {
      return ChatWallpaper.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// The common wallpaper, when the user picked one (the default soft tint
  /// does not count).
  ChatWallpaper? get commonWallpaper =>
      wallpaperPhoto ??
      (wallpaper == 0 ? null : ChatWallpaper.color(wallpaper));

  /// What a chat shows: its own wallpaper, else the common one, else null
  /// (then its theme's background or the default tint).
  ChatWallpaper? wallpaperFor(String convId) =>
      chatWallpapers[convId] ?? commonWallpaper;

  /// Sets the common wallpaper; null puts the default back.
  Future<void> setCommonWallpaper(ChatWallpaper? wp) async {
    final old = wallpaperPhoto;
    if (wp == null || !wp.isPhoto) {
      wallpaperPhoto = null;
      await _prefs.remove('wallpaper_photo');
      wallpaper = wp?.color ?? 0;
      await _prefs.setInt('wallpaper', wallpaper);
    } else {
      wallpaperPhoto = wp;
      await _prefs.setString('wallpaper_photo', jsonEncode(wp.toJson()));
    }
    _dropPhoto(old);
    notifyListeners();
  }

  /// Sets (or with null, removes) the wallpaper of one chat or group.
  Future<void> setChatWallpaper(String convId, ChatWallpaper? wp) async {
    final old = chatWallpapers[convId];
    wp == null ? chatWallpapers.remove(convId) : chatWallpapers[convId] = wp;
    await _prefs.setString(
      'chat_wallpapers_$_uid',
      jsonEncode(chatWallpapers.map((k, v) => MapEntry(k, v.toJson()))),
    );
    _dropPhoto(old);
    notifyListeners();
  }

  /// Deletes a wallpaper photo nothing uses any more.
  void _dropPhoto(ChatWallpaper? old) {
    final path = old?.path;
    if (path == null) return;
    final used =
        wallpaperPhoto?.path == path ||
        chatWallpapers.values.any((w) => w.path == path);
    if (!used) {
      File(path).delete().catchError((_) => File(path));
    }
  }

  Future<void> setEnterToSend(bool value) async {
    enterToSend = value;
    await _prefs.setBool('enter_to_send', value);
    notifyListeners();
  }

  Future<void> setAutoDownload({
    AutoDownload? photos,
    AutoDownload? videos,
  }) async {
    if (photos != null) {
      this.photos = photos;
      await _prefs.setString('auto_photos', photos.name);
    }
    if (videos != null) {
      this.videos = videos;
      await _prefs.setString('auto_videos', videos.name);
    }
    notifyListeners();
  }

  Future<void> setReadReceipts(bool value) async {
    readReceipts = value;
    await _prefs.setBool('read_receipts_$_uid', value);
    notifyListeners();
  }

  Future<void> setShowLastSeen(bool value) async {
    showLastSeen = value;
    await _prefs.setBool('show_last_seen_$_uid', value);
    notifyListeners();
    // Hidden: stop advertising presence at all.
    await _mirror({
      'hideLastSeen': !value,
      if (!value) 'online': false,
      if (!value) 'lastSeen': FieldValue.delete(),
    });
  }

  Future<void> setPhotoAudience(Audience value) async {
    photoAudience = value;
    await _prefs.setString('photo_audience_$_uid', value.name);
    notifyListeners();
    await _mirror({'photoVisibility': value.name});
  }

  Future<void> _saveSet(String name, Set<String> values) =>
      _prefs.setStringList('${name}_$_uid', values.toList());

  /// Returns false if the pin limit is reached.
  Future<bool> togglePinned(String convId) async {
    if (!pinned.remove(convId)) {
      if (pinned.length >= maxPinned) return false;
      pinned.add(convId);
    }
    await _saveSet('pinned', pinned);
    notifyListeners();
    return true;
  }

  Future<void> setArchived(String convId, bool value) async {
    value ? archived.add(convId) : archived.remove(convId);
    if (value) pinned.remove(convId);
    await _saveSet('archived', archived);
    await _saveSet('pinned', pinned);
    notifyListeners();
  }

  /// "Delete" on a group in the chat list: off this phone until it has
  /// something new.
  Future<void> clearGroup(String groupId) async {
    clearedGroups[groupId] = DateTime.now().millisecondsSinceEpoch;
    pinned.remove(groupId);
    await _prefs.setString('clearedGroups_$_uid', jsonEncode(clearedGroups));
    await _saveSet('pinned', pinned);
    notifyListeners();
  }

  /// From a backup: the groups deleted from the chat list by then
  /// ([cleared]) stay deleted. Those it has messages of from before they
  /// were deleted here ([oldest]: group → time of its oldest message) are
  /// being brought back.
  Future<void> restoreCleared(
    Map<String, int> cleared,
    Map<String, int> oldest,
  ) async {
    clearedGroups = mergeCleared(clearedGroups, cleared, oldest);
    await _prefs.setString('clearedGroups_$_uid', jsonEncode(clearedGroups));
    notifyListeners();
  }

  @visibleForTesting
  static Map<String, int> mergeCleared(
    Map<String, int> here,
    Map<String, int> backup,
    Map<String, int> oldest,
  ) {
    final all = {...here};
    backup.forEach((id, at) {
      if (at > (all[id] ?? 0)) all[id] = at;
    });
    all.removeWhere((id, at) {
      final first = oldest[id];
      return first != null && first <= at;
    });
    return all;
  }

  Future<void> setCloseFriends(Set<String> uids) async {
    closeFriends = {...uids};
    await _saveSet('closeFriends', closeFriends);
    notifyListeners();
  }

  Future<void> setStoriesMuted(String uid, bool muted) async {
    muted ? mutedStories.add(uid) : mutedStories.remove(uid);
    await _saveSet('mutedStories', mutedStories);
    notifyListeners();
  }

  Future<void> setFavourite(String convId, bool value) async {
    value ? favourites.add(convId) : favourites.remove(convId);
    await _saveSet('favourites', favourites);
    notifyListeners();
  }

  Future<void> setMuted(String convId, bool value) async {
    value ? muted.add(convId) : muted.remove(convId);
    await _saveSet('muted', muted);
    notifyListeners();
    // The server skips pushes for muted chats (this also covers iOS, where
    // the app cannot silence a push itself).
    await _mirror({
      'muted': value
          ? FieldValue.arrayUnion([convId])
          : FieldValue.arrayRemove([convId]),
    });
  }

  /// Hides (or shows again) this user's online status from [otherUid].
  Future<void> setHideOnlineFrom(String otherUid, bool value) async {
    value ? hideOnlineFrom.add(otherUid) : hideOnlineFrom.remove(otherUid);
    await _saveSet('hideOnlineFrom', hideOnlineFrom);
    notifyListeners();
    await _mirror({
      'hideOnlineFrom': value
          ? FieldValue.arrayUnion([otherUid])
          : FieldValue.arrayRemove([otherUid]),
    });
  }

  Future<void> setBlocked(String otherUid, bool value) async {
    value ? blocked.add(otherUid) : blocked.remove(otherUid);
    await _saveSet('blocked', blocked);
    notifyListeners();
    await _mirror({
      'blocked': value
          ? FieldValue.arrayUnion([otherUid])
          : FieldValue.arrayRemove([otherUid]),
    });
  }

  /// Pulls the mirrored lists back down (new phone / reinstall).
  Future<void> syncFromProfile() async {
    if (_uid.isEmpty) return;
    try {
      final data = (await _profile.get()).data();
      if (data == null) return;
      blocked = Set<String>.from(data['blocked'] ?? const []);
      muted = Set<String>.from(data['muted'] ?? const []);
      await _saveSet('blocked', blocked);
      await _saveSet('muted', muted);
      hideOnlineFrom = Set<String>.from(data['hideOnlineFrom'] ?? const []);
      await _saveSet('hideOnlineFrom', hideOnlineFrom);
      if (data['hideLastSeen'] == true) {
        showLastSeen = false;
        await _prefs.setBool('show_last_seen_$_uid', false);
      }
      if (data['photoVisibility'] == 'friends') {
        photoAudience = Audience.friends;
        await _prefs.setString('photo_audience_$_uid', 'friends');
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setAppLock(bool value) async {
    appLock = value;
    await _prefs.setBool('app_lock', value);
    notifyListeners();
  }

  Future<void> setLocked(String convId, bool value) async {
    value ? locked.add(convId) : locked.remove(convId);
    if (value) {
      pinned.remove(convId);
      await _saveSet('pinned', pinned);
    }
    await _saveSet('locked', locked);
    notifyListeners();
  }

  // ── Backup of the settings themselves ──────────────────────────────────────

  Map<String, dynamic> exportMap() => {
    'fontScale': fontScale,
    'wallpaper': wallpaper,
    'enterToSend': enterToSend,
    'photos': photos.name,
    'videos': videos.name,
    'readReceipts': readReceipts,
    'pinned': pinned.toList(),
    'archived': archived.toList(),
    'favourites': favourites.toList(),
    'folders': [for (final f in folders) f.toJson()],
    'closeFriends': closeFriends.toList(),
    'mutedStories': mutedStories.toList(),
    'muted': muted.toList(),
    'locked': locked.toList(),
  };

  Future<void> importMap(Map<String, dynamic> map) async {
    try {
      if (map['fontScale'] is num) {
        await setFontScale((map['fontScale'] as num).toDouble());
      }
      if (map['wallpaper'] is int) {
        await setWallpaper(
          (map['wallpaper'] as int).clamp(0, wallpapers.length - 1),
        );
      }
      if (map['enterToSend'] is bool) {
        await setEnterToSend(map['enterToSend'] as bool);
      }
      await setAutoDownload(
        photos: _auto(map['photos'] as String?, photos),
        videos: _auto(map['videos'] as String?, videos),
      );
      if (map['readReceipts'] is bool) {
        await setReadReceipts(map['readReceipts'] as bool);
      }
      pinned = Set<String>.from(map['pinned'] ?? pinned);
      archived = Set<String>.from(map['archived'] ?? archived);
      favourites = Set<String>.from(map['favourites'] ?? favourites);
      if (map['folders'] is List) {
        folders = _readFolders(map['folders']);
        await _saveFolders();
      }
      closeFriends = Set<String>.from(map['closeFriends'] ?? closeFriends);
      mutedStories = Set<String>.from(map['mutedStories'] ?? mutedStories);
      locked = Set<String>.from(map['locked'] ?? locked);
      await _saveSet('pinned', pinned);
      await _saveSet('archived', archived);
      await _saveSet('favourites', favourites);
      await _saveSet('closeFriends', closeFriends);
      await _saveSet('mutedStories', mutedStories);
      await _saveSet('locked', locked);
      for (final id in List<String>.from(map['muted'] ?? const [])) {
        if (!muted.contains(id)) await setMuted(id, true);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('settings restore skipped: $e');
    }
  }

  String draftFor(String convId) => drafts[convId] ?? '';

  /// Sets (or with null, resets to the default) the theme of one chat.
  Future<void> setChatTheme(String convId, int? index) async {
    index == null ? chatThemes.remove(convId) : chatThemes[convId] = index;
    await _prefs.setString('chat_themes_$_uid', jsonEncode(chatThemes));
    notifyListeners();
  }

  Future<void> setDraft(String convId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      if (drafts.remove(convId) == null) return;
    } else {
      if (drafts[convId] == text) return;
      drafts[convId] = text;
    }
    await _prefs.setString('drafts_$_uid', jsonEncode(drafts));
    notifyListeners();
  }

  // ── Auto-download decision ─────────────────────────────────────────────────

  Future<bool> mayAutoDownload({required bool video}) async {
    final rule = video ? videos : photos;
    if (rule == AutoDownload.always) return true;
    if (rule == AutoDownload.never) return false;
    try {
      final result = await Connectivity().checkConnectivity();
      return result.contains(ConnectivityResult.wifi) ||
          result.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }
}
