import 'package:amigos/models/post_model.dart';
import 'package:amigos/services/secure_media.dart';
import 'package:amigos/widgets/chat/chat_wallpaper.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const url =
      'https://firebasestorage.googleapis.com/v0/b/x/o/a%2Fb.enc?alt=media&token=t';
  const ref = 'enc1:AAAA-_bb:$url';

  test('references keep the download URL after the key', () {
    expect(SecureMedia.isEncrypted(ref), isTrue);
    expect(SecureMedia.urlOf(ref), url);
    expect(SecureMedia.isEncrypted(url), isFalse);
  });

  test('photos are written to `photo` only; the old field goes', () {
    final f = SecureMedia.photoFields(ref, oldField: 'profilePic');
    expect(f['photo'], ref);
    expect(f['profilePic'], isA<FieldValue>());
    // A plain URL is never stored as a photo.
    expect(SecureMedia.photoFields(url, oldField: 'profilePic')['photo'], '');
    // New documents: no removal (not allowed in add / set without merge).
    final created = SecureMedia.photoFields(
      ref,
      oldField: 'image',
      isNew: true,
    );
    expect(created, {'photo': ref});
  });

  test('only an encrypted `photo` is read', () {
    expect(SecureMedia.readPhoto({'photo': ref, 'profilePic': ''}), ref);
    expect(SecureMedia.readPhoto({'profilePic': url}), '');
    expect(SecureMedia.readPhoto({'photo': url}), '');
    expect(SecureMedia.readPhoto({}), '');
  });

  test('stories read only encrypted media', () {
    final s = PostModel.fromMap({
      'userId': 'u',
      'media': ref,
      'mediaVideo': true,
      'thumb': ref,
    }, 's');
    expect(s.imageUrl, ref);
    expect(s.isVideo, isTrue);
    expect(s.isText, isFalse);
    expect(s.coverUrl, ref);

    final old = PostModel.fromMap({
      'userId': 'u',
      'imageUrl': url,
      'isVideo': true,
    }, 'o');
    expect(old.imageUrl, '');
    expect(old.isVideo, isFalse);

    final text = PostModel.fromMap({'userId': 'u', 'text': 'Hi', 'bg': 2}, 't');
    expect(text.isText, isTrue);
    expect(text.text, 'Hi');
  });

  test('wallpapers survive a round trip', () {
    final photo = ChatWallpaper.fromJson(
      const ChatWallpaper.photo(
        '/w.jpg',
        scale: 2,
        dx: -0.5,
        dy: -0.25,
      ).toJson(),
    )!;
    expect(photo.isPhoto, isTrue);
    expect(photo.scale, 2);
    expect(photo.dx, -0.5);
    expect(
      ChatWallpaper.fromJson(const ChatWallpaper.color(3).toJson())!.color,
      3,
    );
    expect(ChatWallpaper.fromJson('junk'), isNull);
  });
}
