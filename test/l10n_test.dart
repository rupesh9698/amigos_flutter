import 'package:amigos/config/app_colors.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:amigos/l10n/translations.dart';
import 'package:amigos/models/post_model.dart';
import 'package:amigos/models/user_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    L10n.lang = 'en';
    AppColors.dark = false;
  });

  test('English is the key and stays untouched', () {
    L10n.use('en');
    expect('Settings'.tr, 'Settings');
  });

  test('Hindi and Marathi come from the table', () {
    L10n.use('hi');
    expect('Settings'.tr, 'सेटिंग');
    L10n.use('mr');
    expect('Settings'.tr, 'सेटिंग्ज');
  });

  test('text without a translation falls back to English', () {
    L10n.use('mr');
    expect('Totally new sentence'.tr, 'Totally new sentence');
  });

  test('every phrase has both languages', () {
    for (final e in kTranslations.entries) {
      expect(e.value.length, 2, reason: e.key);
      expect(e.value[0].trim(), isNotEmpty, reason: e.key);
      expect(e.value[1].trim(), isNotEmpty, reason: e.key);
    }
  });

  test('theme colours follow the dark switch', () {
    final light = AppColors.surface;
    AppColors.dark = true;
    expect(AppColors.surface, isNot(light));
    expect(AppColors.textPrimary.computeLuminance(), greaterThan(0.5));
  });

  test('online needs a recent heartbeat, not just the flag', () {
    UserModel user(Duration ago) => UserModel(
      uid: 'u',
      name: 'Test',
      online: true,
      lastSeen: DateTime.now().subtract(ago),
      createdAt: DateTime.now(),
    );
    expect(user(const Duration(seconds: 30)).online, isTrue);
    // App was killed: the flag still says online, the heartbeat stopped.
    expect(user(const Duration(minutes: 10)).online, isFalse);
  });

  group('stories', () {
    PostModel story({required Duration age, required bool keep}) => PostModel(
      id: 's',
      userId: 'u',
      imageUrl: 'https://example.com/a.jpg',
      description: '',
      createdAt: DateTime.now().subtract(age),
      keep: keep,
    );

    test('a fresh story is in the Story tab and on the profile', () {
      final s = story(age: const Duration(hours: 2), keep: false);
      expect(s.isLive, isTrue);
      expect(s.onProfile, isTrue);
    });

    test('after 24 hours it leaves the Story tab', () {
      expect(story(age: const Duration(hours: 25), keep: true).isLive, isFalse);
      expect(
        story(age: const Duration(hours: 25), keep: false).isLive,
        isFalse,
      );
    });

    test('after 24 hours only kept stories stay on the profile', () {
      expect(
        story(age: const Duration(hours: 25), keep: true).onProfile,
        isTrue,
      );
      expect(
        story(age: const Duration(hours: 25), keep: false).onProfile,
        isFalse,
      );
    });

    test('stories are not kept unless chosen', () {
      final old = PostModel.fromMap({
        'userId': 'u',
        'imageUrl': 'x',
        'description': '',
      }, 'p');
      expect(old.keep, isFalse);
    });

    test('a video story is represented by its cover picture', () {
      final v = PostModel(
        id: 'v',
        userId: 'u',
        imageUrl: 'video.mp4',
        thumbnailUrl: 'cover.jpg',
        isVideo: true,
        description: '',
        createdAt: DateTime.now(),
      );
      expect(v.coverUrl, 'cover.jpg');
    });
  });
}
