import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;

class EncryptionService {
  /// Derive a deterministic AES-256 key from two user UIDs.
  /// Both users independently compute the same key — no key exchange needed.
  /// Messages are encrypted at rest in Firestore.
  static String deriveChatKey(String uid1, String uid2) {
    final sorted = [uid1, uid2]..sort();
    final input = '${sorted[0]}_${sorted[1]}_amigos_e2e';
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    // Use first 32 chars of base64-encoded hash as AES-256 key
    return base64.encode(digest.bytes).substring(0, 32);
  }

  // ADD if not present:
  static String deriveGroupKey(String groupId) {
    final input = '${groupId}_amigos_group_e2e';
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return base64.encode(digest.bytes).substring(0, 32);
  }

  /// Encrypt plaintext using AES-CBC with a random IV.
  /// Returns 'base64IV:base64CipherText'
  static String encrypt(String plainText, String keyString) {
    try {
      final key = enc.Key.fromUtf8(keyString.padRight(32).substring(0, 32));
      final iv = enc.IV.fromSecureRandom(16);
      final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
      final encrypted = encrypter.encrypt(plainText, iv: iv);
      return '${base64.encode(iv.bytes)}:${encrypted.base64}';
    } catch (_) {
      // Fallback: return plaintext (should never happen)
      return plainText;
    }
  }

  /// Decrypt a message encrypted by [encrypt].
  static String decrypt(String encryptedText, String keyString) {
    try {
      if (!encryptedText.contains(':')) return encryptedText;
      final parts = encryptedText.split(':');
      if (parts.length != 2) return encryptedText;
      final iv = enc.IV.fromBase64(parts[0]);
      final key = enc.Key.fromUtf8(keyString.padRight(32).substring(0, 32));
      final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
      return encrypter.decrypt64(parts[1], iv: iv);
    } catch (_) {
      return encryptedText;
    }
  }
}
