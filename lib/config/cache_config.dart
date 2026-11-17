import 'dart:io' as io;

import 'package:file/file.dart' hide FileSystem;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../services/app_folders.dart';

/// Keeps a cache's files in a folder of Amigos/Media instead of the app's
/// hidden temporary storage.
class _FolderFileSystem implements FileSystem {
  final Future<io.Directory> Function() _folder;
  _FolderFileSystem(this._folder);

  @override
  Future<File> createFile(String name) async {
    final dir = const LocalFileSystem().directory((await _folder()).path);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.childFile(name);
  }
}

/// General image cache (link previews, older unencrypted media, …).
class AmigosImageCacheManager {
  static const key = 'amigos_image_cache';

  static CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 500,
      repo: JsonCacheInfoRepository(databaseName: key),
      fileService: HttpFileService(),
    ),
  );
}

/// Stories: Amigos/Media/.Story (hidden from the gallery). Kept for two
/// days: a story is in the Story tab for one, plus slack for kept ones.
class StoryCacheManager {
  static const key = 'amigos_story_cache';

  static final CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 2),
      maxNrOfCacheObjects: 300,
      repo: JsonCacheInfoRepository(databaseName: key),
      fileSystem: _FolderFileSystem(AppFolders.story),
      fileService: HttpFileService(),
    ),
  );
}

/// Profile photos: kept in the app's private cache only (never in the
/// phone's shared storage, where file managers and other apps could copy
/// them).
class ProfileCacheManager {
  static const key = 'amigos_profile_cache_v2';

  static final CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 30),
      maxNrOfCacheObjects: 400,
      repo: JsonCacheInfoRepository(databaseName: key),
      fileService: HttpFileService(),
    ),
  );
}
