import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/material.dart';

class PermissionService {
  /// Request microphone for voice calls
  static Future<bool> requestMicrophonePermission(BuildContext context) async {
    final statuses = await [
      Permission.microphone,
      // Lets the call list Bluetooth headsets (Android 12+ "Nearby devices").
      // Optional: without it the sound still plays, just not choosable.
      Permission.bluetoothConnect,
    ].request();
    final status = statuses[Permission.microphone] ?? PermissionStatus.denied;

    if (status.isPermanentlyDenied && context.mounted) {
      await _showSettingsDialog(
        context,
        'Microphone Permission',
        'Microphone access is required for calls. Please enable it in Settings.',
      );
      return false;
    }

    return status.isGranted;
  }

  /// Request camera + microphone for video calls
  static Future<bool> requestCameraAndMicPermission(
    BuildContext context,
  ) async {
    final statuses = await [
      Permission.camera,
      Permission.microphone,
      Permission.bluetoothConnect,
    ].request();

    final cameraGranted = statuses[Permission.camera]?.isGranted ?? false;
    final micGranted = statuses[Permission.microphone]?.isGranted ?? false;

    if ((!cameraGranted || !micGranted) && context.mounted) {
      if (statuses[Permission.camera]?.isPermanentlyDenied == true ||
          statuses[Permission.microphone]?.isPermanentlyDenied == true) {
        await _showSettingsDialog(
          context,
          'Permissions Required',
          'Camera and microphone access are required for video calls. Please enable them in Settings.',
        );
      }
      return false;
    }

    return true;
  }

  static Future<void> _showSettingsDialog(
    BuildContext context,
    String title,
    String message,
  ) async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              openAppSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }
}
