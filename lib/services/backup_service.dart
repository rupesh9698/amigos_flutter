import 'app_folders.dart';
import 'user_cache.dart';
import 'background.dart';
import 'app_settings.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as cg;
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'aes_cbc.dart';
import 'chat_repository.dart';
import 'local_db.dart';

class BackupInfo {
  final DateTime at;
  final int bytes;
  final int messages;
  final bool passwordProtected;
  final int mediaFiles;
  const BackupInfo({
    required this.at,
    required this.bytes,
    required this.messages,
    this.passwordProtected = false,
    this.mediaFiles = 0,
  });
}

/// The backup is protected with a password this phone does not know.
class BackupPasswordRequired implements Exception {
  /// A password was given, but it was not the right one.
  final bool wrong;
  const BackupPasswordRequired({this.wrong = false});
}

/// Chat backup, the WhatsApp way: history lives on the phone, and the user
/// keeps a copy in **their own Google Drive** (the app's private, hidden
/// folder there — it does not count as files they can see or share, and we
/// never see it). Nothing is stored on Amigos' servers.
///
/// Optionally the backup is locked with a password only the user knows, so
/// not even Google can read it. A backup file can also be saved anywhere.
class BackupService {
  BackupService._();
  static final BackupService instance = BackupService._();

  /// Backed-up file name → its message id, from the last restored backup.
  final Map<String, String> _mediaOwners = {};

  /// Access to the app's own hidden Drive folder only — not the user's files.
  static const String _driveScope =
      'https://www.googleapis.com/auth/drive.appdata';
  static const String _driveFileName = 'amigos-chats.amgbk';
  static const String _driveApi = 'https://www.googleapis.com/drive/v3/files';
  static const String _driveUpload =
      'https://www.googleapis.com/upload/drive/v3/files';

  static const String _magic = 'AMGBK2';
  static const int _pbkdf2Iterations = 150000;
  static const Duration _autoInterval = Duration(hours: 24);

  bool _googleReady = false;
  GoogleSignInAccount? _account;

  String get _uid => FirebaseAuth.instance.currentUser!.uid;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  // ── Settings ───────────────────────────────────────────────────────────────

  Future<bool> autoBackupEnabled() async =>
      (await _prefs).getBool('backup_auto_enabled_$_uid') ?? false;

  Future<void> setAutoBackup(bool enabled) async =>
      (await _prefs).setBool('backup_auto_enabled_$_uid', enabled);

  Future<DateTime?> lastBackupAt() async {
    final ms = (await _prefs).getInt('backup_last_at_$_uid');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Daily background backup, if the user switched it on and a Google
  /// account is already connected (never prompts).
  Future<void> autoBackupIfDue() async {
    try {
      if (!await autoBackupEnabled()) return;
      final last = await lastBackupAt();
      if (last != null && DateTime.now().difference(last) < _autoInterval) {
        return;
      }
      await ChatRepository.instance.ensureReady();
      if (await LocalDb.instance.messageCount() == 0) return;
      // On the phone first (Android/media/…/Amigos/Databases), like
      // WhatsApp's daily local backup; then Google Drive if connected.
      await backupToPhone();
      if (await _token(interactive: false) == null) return;
      await backupToDrive();
    } catch (e) {
      debugPrint('auto backup skipped: $e');
    }
  }

  // ── On the phone: Databases / Backups folders ────────────────────────────

  static const String _localName = 'amigos-backup.amgbk';
  static const int _keepDays = 7;

  /// Writes today's encrypted chat backup to Amigos/Databases (plus a dated
  /// copy; the last [_keepDays] are kept) and the settings to Amigos/Backups.
  Future<void> backupToPhone() async {
    final built = await _buildFile();
    try {
      final dbDir = await AppFolders.databases();
      final day = DateTime.now().toIso8601String().substring(0, 10);
      await built.file.copy(p.join(dbDir.path, 'amigos-backup-$day.amgbk'));
      await built.file.copy(p.join(dbDir.path, _localName));
      final dated =
          dbDir
              .listSync()
              .whereType<File>()
              .where((f) => p.basename(f.path).startsWith('amigos-backup-'))
              .toList()
            ..sort((a, b) => b.path.compareTo(a.path));
      for (final old in dated.skip(_keepDays)) {
        await old.delete();
      }

      final settings = utf8.encode(
        jsonEncode({'uid': _uid, 'settings': AppSettings.instance.exportMap()}),
      );
      final sealed = await aesSealInBackground(
        Uint8List.fromList(settings),
        _accountKey(),
      );
      final backups = await AppFolders.backups();
      await File(
        p.join(backups.path, 'settings.amgbk'),
      ).writeAsBytes(sealed, flush: true);
    } finally {
      _tryDelete(built.file);
    }
  }

  /// The latest backup kept on this phone, if there is one for this account
  /// (it survives reinstalling the app).
  Future<File?> phoneBackup() async {
    try {
      final file = File(
        p.join((await AppFolders.databases()).path, _localName),
      );
      return file.existsSync() ? file : null;
    } catch (_) {
      return null;
    }
  }

  // ── What goes into the backup ──────────────────────────────────────────────

  /// The things the user can choose to back up.
  static const List<String> parts = [
    'chats',
    'photos',
    'videos',
    'stickers',
    'settings',
  ];

  static const Set<String> _defaultParts = {
    'chats',
    'photos',
    'stickers',
    'settings',
  };

  Future<Set<String>> included() async {
    final saved = (await _prefs).getStringList('backup_parts_$_uid');
    return saved == null ? {..._defaultParts} : saved.toSet();
  }

  Future<void> setIncluded(String part, bool value) async {
    final current = await included();
    value ? current.add(part) : current.remove(part);
    await (await _prefs).setStringList('backup_parts_$_uid', current.toList());
  }

  /// Which backup part a message's media belongs to (null = not backed up).
  static String? _partOf(Object? type) => switch (type) {
    'image' => 'photos',
    'video' => 'videos',
    'gif' || 'sticker' => 'stickers',
    _ => null,
  };

  // ── Backup password (optional) ─────────────────────────────────────────────

  Future<bool> hasPassword() async =>
      (await _prefs).getString('backup_pw_key_$_uid') != null;

  /// Sets (or, with null, removes) the backup password. Only a key derived
  /// from it is kept on this phone; the password itself is not stored.
  Future<void> setPassword(String? password) async {
    final prefs = await _prefs;
    if (password == null || password.isEmpty) {
      await prefs.remove('backup_pw_key_$_uid');
      await prefs.remove('backup_pw_salt_$_uid');
      return;
    }
    final salt = AesCbc.randomIv();
    final key = await _deriveKey(password, salt);
    await prefs.setString('backup_pw_key_$_uid', base64.encode(key));
    await prefs.setString('backup_pw_salt_$_uid', base64.encode(salt));
  }

  /// A new 64-digit encryption key (about 212 bits), used in place of a
  /// password.
  static String newDigitKey() {
    final r = Random.secure();
    return List.generate(64, (_) => r.nextInt(10)).join();
  }

  /// "1234 5678 …" typed with spaces or dashes counts as the bare 64 digits.
  static String _normalise(String password) {
    final digits = password.replaceAll(RegExp(r'[\s-]'), '');
    return RegExp(r'^\d{64}$').hasMatch(digits) ? digits : password;
  }

  static Future<Uint8List> _deriveKey(String password, Uint8List salt) {
    password = _normalise(password);
    // Deliberately slow (PBKDF2) so guessing passwords is expensive; run it
    // off the UI thread.
    return compute(_deriveKeyJob, (password, salt, _pbkdf2Iterations));
  }

  // ── Google account ─────────────────────────────────────────────────────────

  Future<void> _initGoogle() async {
    if (_googleReady) return;
    await GoogleSignIn.instance.initialize();
    _googleReady = true;
  }

  /// Email of the Google account backups go to, or null if none is connected.
  Future<String?> connectedEmail() async =>
      (await _prefs).getString('backup_google_email_$_uid');

  /// Asks the user to pick a Google account and allow access to the app's
  /// private Drive folder. Returns the account's email.
  Future<String> connect() async {
    await _initGoogle();
    final account = await GoogleSignIn.instance.authenticate(
      scopeHint: const [_driveScope],
    );
    await account.authorizationClient.authorizeScopes(const [_driveScope]);
    _account = account;
    await (await _prefs).setString('backup_google_email_$_uid', account.email);
    return account.email;
  }

  Future<void> disconnect() async {
    await (await _prefs).remove('backup_google_email_$_uid');
    _account = null;
    try {
      await _initGoogle();
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  /// A Drive access token. Non-interactive calls return null rather than
  /// showing any Google UI.
  Future<String?> _token({required bool interactive}) async {
    if (await connectedEmail() == null && !interactive) return null;
    await _initGoogle();

    var account = _account;
    if (account == null) {
      try {
        account = await GoogleSignIn.instance
            .attemptLightweightAuthentication();
      } catch (_) {}
      if (account == null) {
        if (!interactive) return null;
        await connect();
        account = _account;
      }
      _account = account;
    }
    if (account == null) return null;

    final client = account.authorizationClient;
    final granted = await client.authorizationForScopes(const [_driveScope]);
    if (granted != null) return granted.accessToken;
    if (!interactive) return null;
    return (await client.authorizeScopes(const [_driveScope])).accessToken;
  }

  Future<String> _requireToken() async {
    final token = await _token(interactive: true);
    if (token == null) throw StateError('Google Drive is not connected');
    return token;
  }

  // ── Google Drive ───────────────────────────────────────────────────────────

  Future<Map<String, dynamic>?> _findDriveFile(String token) async {
    final uri = Uri.parse(_driveApi).replace(
      queryParameters: {
        'spaces': 'appDataFolder',
        'q': "name = '$_driveFileName' and trashed = false",
        'orderBy': 'modifiedTime desc',
        'pageSize': '1',
        'fields': 'files(id,size,modifiedTime,appProperties)',
      },
    );
    final res = await http.get(uri, headers: _auth(token));
    _check(res, 'find backup');
    final files = (jsonDecode(res.body)['files'] as List?) ?? const [];
    return files.isEmpty ? null : Map<String, dynamic>.from(files.first as Map);
  }

  static Map<String, String> _auth(String token) => {
    'Authorization': 'Bearer $token',
  };

  static void _check(http.Response res, String what) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    if (res.statusCode == 403 && res.body.contains('accessNotConfigured')) {
      throw StateError(
        'Google Drive API is not enabled for this app yet (developer setup).',
      );
    }
    throw HttpException('Drive $what failed (${res.statusCode})');
  }

  /// Details of the backup in the connected Google account, or null if there
  /// is none (or no account is connected). Never prompts.
  Future<BackupInfo?> driveInfo() async {
    final token = await _token(interactive: false);
    if (token == null) return null;
    final file = await _findDriveFile(token);
    if (file == null) return null;
    final props = Map<String, dynamic>.from(
      (file['appProperties'] as Map?) ?? const {},
    );
    return BackupInfo(
      at:
          DateTime.tryParse(
            (file['modifiedTime'] ?? '') as String,
          )?.toLocal() ??
          DateTime.now(),
      bytes: int.tryParse('${file['size'] ?? 0}') ?? 0,
      messages: int.tryParse('${props['messages'] ?? 0}') ?? 0,
      passwordProtected: props['locked'] == '1',
    );
  }

  /// Uploads [bytes] as [name] into the app's private Drive folder,
  /// replacing the file [existingId] if given.
  Future<void> _uploadToDrive(
    String token, {
    required String name,
    required Uint8List bytes,
    String? existingId,
    Map<String, String> properties = const {},
  }) async {
    final metadata = <String, dynamic>{
      if (properties.isNotEmpty) 'appProperties': properties,
      if (existingId == null) 'name': name,
      if (existingId == null) 'parents': ['appDataFolder'],
    };
    // Resumable upload: metadata first, then the bytes to the session URL.
    final start =
        http.Request(
            existingId == null ? 'POST' : 'PATCH',
            Uri.parse(
              '$_driveUpload${existingId == null ? '' : '/$existingId'}'
              '?uploadType=resumable',
            ),
          )
          ..headers.addAll({
            ..._auth(token),
            'Content-Type': 'application/json; charset=UTF-8',
            'X-Upload-Content-Type': 'application/octet-stream',
            'X-Upload-Content-Length': '${bytes.length}',
          })
          ..body = jsonEncode(metadata);
    final session = await http.Response.fromStream(await start.send());
    _check(session, 'start upload');
    final location = session.headers['location'];
    if (location == null) throw const HttpException('Drive upload refused');
    final put = await http.put(
      Uri.parse(location),
      headers: {'Content-Type': 'application/octet-stream'},
      body: bytes,
    );
    _check(put, 'upload');
  }

  /// Media files already in the Drive backup: name → file id.
  Future<Map<String, String>> _listDriveMedia(String token) async {
    final found = <String, String>{};
    String? page;
    do {
      final uri = Uri.parse(_driveApi).replace(
        queryParameters: {
          'spaces': 'appDataFolder',
          'q': "name contains '$_mediaPrefix' and trashed = false",
          'pageSize': '1000',
          'fields': 'nextPageToken,files(id,name)',
          'pageToken': ?page,
        },
      );
      final res = await http.get(uri, headers: _auth(token));
      _check(res, 'list media');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      for (final f in (body['files'] as List? ?? const [])) {
        final name = (f['name'] ?? '') as String;
        if (name.startsWith(_mediaPrefix)) {
          found[name.substring(_mediaPrefix.length)] = f['id'] as String;
        }
      }
      page = body['nextPageToken'] as String?;
    } while (page != null);
    return found;
  }

  static const String _mediaPrefix = 'm_';

  /// The key new backups are encrypted with (the password key if one is set).
  Future<Uint8List> _currentKey() async {
    final stored = (await _prefs).getString('backup_pw_key_$_uid');
    return stored == null ? _accountKey() : base64.decode(stored);
  }

  /// Backs up what the user selected. [onStatus] reports progress in words.
  Future<BackupInfo> backupToDrive({
    void Function(String status)? onStatus,
  }) async {
    final token = await _requireToken();
    final include = await included();
    onStatus?.call('Preparing backup…');
    final built = await _buildFile(include: include);
    try {
      final bytes = await built.file.readAsBytes();
      final existing = await _findDriveFile(token);
      onStatus?.call('Uploading chats…');
      await _uploadToDrive(
        token,
        name: _driveFileName,
        bytes: bytes,
        existingId: existing?['id'] as String?,
        properties: {
          'messages': '${built.messages}',
          'locked': built.locked ? '1' : '0',
        },
      );

      final media = await _syncMediaToDrive(token, include, onStatus);

      final now = DateTime.now();
      await (await _prefs).setInt(
        'backup_last_at_$_uid',
        now.millisecondsSinceEpoch,
      );
      return BackupInfo(
        at: now,
        bytes: bytes.length,
        messages: built.messages,
        passwordProtected: built.locked,
        mediaFiles: media,
      );
    } finally {
      _tryDelete(built.file);
    }
  }

  /// Makes the Drive copy of the media match the user's selection: uploads
  /// selected files that are missing, removes ones no longer selected.
  /// Each file is encrypted separately, so only new media is ever uploaded.
  Future<int> _syncMediaToDrive(
    String token,
    Set<String> include,
    void Function(String status)? onStatus,
  ) async {
    final dir = ChatRepository.instance.mediaDirPath;
    if (dir == null) return 0;

    // Local media of the selected kinds (plus video thumbnails).
    final wanted = <String>{};
    for (final row in await LocalDb.instance.exportMessages()) {
      final name = row['local_path'] as String?;
      final part = _partOf(row['type']);
      if (name == null || name.isEmpty || part == null) continue;
      if (!include.contains(part)) continue;
      if (!File(p.join(dir, name)).existsSync()) continue;
      wanted.add(name);
      // Thumbnails sit in the hidden ".Thumbs" folder inside Media.
      final thumb = '.Thumbs/${row['id']}_t.jpg';
      if (part == 'videos' && File(p.join(dir, thumb)).existsSync()) {
        wanted.add(thumb);
      }
    }

    final onDrive = await _listDriveMedia(token);
    final key = await _currentKey();

    final missing = wanted.where((n) => !onDrive.containsKey(n)).toList();
    for (var i = 0; i < missing.length; i++) {
      onStatus?.call('Uploading media ${i + 1} of ${missing.length}…');
      try {
        final plain = await File(p.join(dir, missing[i])).readAsBytes();
        final sealed = await aesSealInBackground(plain, key);
        await _uploadToDrive(
          token,
          name: '$_mediaPrefix${missing[i]}',
          bytes: sealed,
        );
      } catch (e) {
        debugPrint('media backup skipped (${missing[i]}): $e');
      }
    }

    // No longer selected (or deleted on the phone): remove from the backup.
    final stale = onDrive.keys.where((n) => !wanted.contains(n)).toList();
    for (final name in stale) {
      try {
        await http.delete(
          Uri.parse('$_driveApi/${onDrive[name]}'),
          headers: _auth(token),
        );
      } catch (_) {}
    }
    return wanted.length;
  }

  /// Merges the Drive backup into this phone. Returns messages added.
  /// Throws [BackupPasswordRequired] if it is locked with a password this
  /// phone does not have — call again with [password].
  Future<int> restoreFromDrive({
    String? password,
    void Function(Map<String, dynamic> profile)? onProfile,
    void Function(String status)? onStatus,
  }) async {
    final token = await _requireToken();
    final file = await _findDriveFile(token);
    if (file == null) throw const FormatException('No backup found in Drive');
    onStatus?.call('Downloading chats…');
    final res = await http.get(
      Uri.parse('$_driveApi/${file['id']}?alt=media'),
      headers: _auth(token),
    );
    _check(res, 'download');
    final result = await _restoreWithKey(
      res.bodyBytes,
      password: password,
      onProfile: onProfile,
    );

    // Photos / videos / stickers that were backed up come back too.
    await ChatRepository.instance.ensureReady();
    final dir = ChatRepository.instance.mediaDirPath;
    if (dir != null) {
      final onDrive = await _listDriveMedia(token);
      final names = onDrive.keys.toList();
      for (var i = 0; i < names.length; i++) {
        final name = names[i];
        final target = File(p.join(dir, name));
        try {
          if (!target.existsSync()) {
            onStatus?.call('Restoring media ${i + 1} of ${names.length}…');
            final media = await http.get(
              Uri.parse('$_driveApi/${onDrive[name]}?alt=media'),
              headers: _auth(token),
            );
            if (media.statusCode != 200 || media.bodyBytes.length < 17) {
              continue;
            }
            final sealed = media.bodyBytes;
            final key = result.key;
            final plain = await aesOpenInBackground(sealed, key);
            target.parent.createSync(recursive: true);
            await target.writeAsBytes(plain, flush: true);
          }
          // Tell the message its file is here again.
          final owner = _mediaOwners[name];
          if (owner != null) {
            await LocalDb.instance.updateFields(owner, {'local_path': name});
          }
        } catch (e) {
          debugPrint('media restore skipped ($name): $e');
        }
      }
      ChatRepository.instance.notifyAll();
    }
    return result.added;
  }

  // ── Backup file (save anywhere) ────────────────────────────────────────────

  /// Opens the share sheet with a backup file the user can store anywhere.
  Future<void> exportToFile() async {
    final built = await _buildFile(name: 'amigos-backup-${_stamp()}.amgbk');
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(built.file.path)],
        subject: 'Amigos chat backup',
        text: 'Amigos chat backup (${built.messages} messages)',
      ),
    );
  }

  /// Lets the user pick a backup file and returns its bytes (null if they
  /// cancelled). Pass them to [restoreBytes].
  Future<Uint8List?> pickBackupFile() async {
    final picked = await FilePicker.pickFiles(type: FileType.any);
    final path = picked.isEmpty ? null : picked.first.path;
    return path == null ? null : File(path).readAsBytes();
  }

  Future<int> restoreBytes(
    Uint8List bytes, {
    String? password,
    void Function(Map<String, dynamic> profile)? onProfile,
  }) async => (await _restoreWithKey(
    bytes,
    password: password,
    onProfile: onProfile,
  )).added;

  // ── Packing ────────────────────────────────────────────────────────────────

  /// Used when no password is set: keeps the file from being casually
  /// readable, but anyone who knows the account id could derive it. The
  /// password option is the one that gives real secrecy.
  Uint8List _accountKey() => Uint8List.fromList(
    sha256.convert(utf8.encode('amigos_backup_v1_$_uid')).bytes,
  );

  Future<({File file, int messages, bool locked})> _buildFile({
    String? name,
    Set<String>? include,
  }) async {
    final parts = include ?? await included();
    await ChatRepository.instance.ensureReady();
    // Plain maps: the rows cross an isolate boundary below.
    final messages = [
      if (parts.contains('chats'))
        for (final row in await LocalDb.instance.exportMessages())
          Map<String, Object?>.from(row),
    ];
    final meta = [
      for (final row in await LocalDb.instance.exportConvMeta())
        Map<String, Object?>.from(row),
    ];
    // Name, username and photo come back first on a new phone (they fill the
    // sign-up screen while the messages are still restoring).
    final me = await UserCache.instance.get(_uid);
    final payload = <String, Object?>{
      if (me != null)
        'profile': {
          'name': me.name,
          'username': me.username,
          'profilePic': me.profilePic,
        },
      'version': 2,
      'uid': _uid,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'messages': messages,
      'convMeta': meta,
      if (parts.contains('settings'))
        'settings': AppSettings.instance.exportMap(),
    };

    final prefs = await _prefs;
    final storedKey = prefs.getString('backup_pw_key_$_uid');
    final storedSalt = prefs.getString('backup_pw_salt_$_uid');
    final locked = storedKey != null && storedSalt != null;
    final key = locked ? base64.decode(storedKey) : _accountKey();
    final salt = locked ? base64.decode(storedSalt) : Uint8List(16);
    final iv = AesCbc.randomIv();

    // JSON + gzip + AES off the UI thread: big histories would otherwise jank.
    final bytes = await compute(_packJob, (payload, key, iv, salt, locked));

    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, name ?? 'backup_${_stamp()}.amgbk'));
    await file.writeAsBytes(bytes, flush: true);
    return (file: file, messages: messages.length, locked: locked);
  }

  // Layout: magic(6) | locked(1) | salt(16) | iv(16) | AES-CBC(gzip(json))
  static Uint8List _pack(
    Map<String, Object?> payload,
    Uint8List key,
    Uint8List iv,
    Uint8List salt,
    bool locked,
  ) {
    final zipped = gzip.encode(utf8.encode(jsonEncode(payload)));
    final cipher = AesCbc.encrypt(Uint8List.fromList(zipped), key, iv);
    return Uint8List.fromList([
      ...ascii.encode(_magic),
      locked ? 1 : 0,
      ...salt,
      ...iv,
      ...cipher,
    ]);
  }

  static Map<String, dynamic> _decode(
    Uint8List cipher,
    Uint8List key,
    Uint8List iv,
  ) {
    final plain = AesCbc.decrypt(cipher, key, iv);
    return Map<String, dynamic>.from(
      jsonDecode(utf8.decode(gzip.decode(plain))) as Map,
    );
  }

  Future<({int added, Uint8List key})> _restoreWithKey(
    Uint8List bytes, {
    String? password,
    void Function(Map<String, dynamic> profile)? onProfile,
  }) async {
    const m = 6;
    if (bytes.length < m + 33) {
      throw const FormatException('Not an Amigos backup file');
    }
    final magic = ascii.decode(bytes.sublist(0, m), allowInvalid: true);

    Uint8List key, iv, cipher;
    var locked = false;
    if (magic == _magic) {
      locked = bytes[m] == 1;
      final salt = bytes.sublist(m + 1, m + 17);
      iv = bytes.sublist(m + 17, m + 33);
      cipher = bytes.sublist(m + 33);
      if (!locked) {
        key = _accountKey();
      } else if (password != null && password.isNotEmpty) {
        key = await _deriveKey(password, salt);
      } else {
        final prefs = await _prefs;
        final storedKey = prefs.getString('backup_pw_key_$_uid');
        if (storedKey == null ||
            prefs.getString('backup_pw_salt_$_uid') != base64.encode(salt)) {
          throw const BackupPasswordRequired();
        }
        key = base64.decode(storedKey);
      }
    } else {
      throw const FormatException('Not an Amigos backup file');
    }

    final Map<String, dynamic> data;
    try {
      data = await compute(_decodeJob, (cipher, key, iv));
    } catch (_) {
      // Ask again rather than failing.
      if (locked && password != null && password.isNotEmpty) {
        throw const BackupPasswordRequired(wrong: true);
      }
      throw FormatException(
        locked
            ? 'Wrong password, or the backup is damaged'
            : 'This backup belongs to a different account or is damaged',
      );
    }
    if (data['uid'] != _uid) {
      throw const FormatException('This backup belongs to a different account');
    }
    final profile = data['profile'];
    if (profile is Map) onProfile?.call(Map<String, dynamic>.from(profile));

    await ChatRepository.instance.ensureReady();
    // Which message each backed-up file belongs to (files are named by
    // date, not by message, so the restore below needs this).
    _mediaOwners.clear();
    final rows = (data['messages'] as List)
        .map((e) => Map<String, Object?>.from(e as Map))
        .map((row) {
          final name = row['local_path'];
          if (name is String && name.isNotEmpty) {
            _mediaOwners[name] = row['id'] as String;
          }
          // Media files are per-device; they are fetched again on demand.
          return row..['local_path'] = null;
        })
        .toList();
    final added = await LocalDb.instance.insertAllIfAbsent(rows);
    await LocalDb.instance.importConvMeta(
      ((data['convMeta'] as List?) ?? const []).map(
        (e) => Map<String, Object?>.from(e as Map),
      ),
    );
    ChatRepository.instance.notifyAll();

    final savedSettings = data['settings'];
    if (savedSettings is Map) {
      await AppSettings.instance.importMap(
        Map<String, dynamic>.from(savedSettings),
      );
    }

    // A chat the user had deleted is only hidden on the server side
    // (`hiddenFor`). Restoring its messages must bring it back into the list.
    final restoredChats = <String>{
      for (final row in rows)
        if ((row['is_group'] ?? 0) == 0 && row['conv_id'] is String)
          row['conv_id'] as String,
    };
    await Future.wait([
      for (final chatId in restoredChats)
        FirebaseFirestore.instance
            .collection('chats')
            .doc(chatId)
            .update({
              'hiddenFor': FieldValue.arrayRemove([_uid]),
            })
            // Chat no longer exists (e.g. unfriended): nothing to unhide.
            .catchError((Object _) {}),
    ]);
    return (added: added, key: key);
  }

  static String _stamp() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${two(n.month)}${two(n.day)}-${two(n.hour)}${two(n.minute)}';
  }

  void _tryDelete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }
}

// Top-level so `compute` sends only these values to the background isolate.

Future<Uint8List> _deriveKeyJob((String, Uint8List, int) a) async {
  final key = await cg.Pbkdf2(
    macAlgorithm: cg.Hmac.sha256(),
    iterations: a.$3,
    bits: 256,
  ).deriveKey(secretKey: cg.SecretKey(utf8.encode(a.$1)), nonce: a.$2);
  return Uint8List.fromList(await key.extractBytes());
}

Uint8List _packJob(
  (Map<String, Object?>, Uint8List, Uint8List, Uint8List, bool) a,
) => BackupService._pack(a.$1, a.$2, a.$3, a.$4, a.$5);

Map<String, dynamic> _decodeJob((Uint8List, Uint8List, Uint8List) a) =>
    BackupService._decode(a.$1, a.$2, a.$3);
