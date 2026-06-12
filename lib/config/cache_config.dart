import 'package:flutter_cache_manager/flutter_cache_manager.dart';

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
