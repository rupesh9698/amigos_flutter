import 'package:flutter/services.dart';

/// System bar styles without colours.
///
/// Flutter's ready-made `SystemUiOverlayStyle.light` / `.dark` paint the
/// navigation bar black, which makes Android call `setNavigationBarColor`:
/// deprecated from Android 15, where every app is drawn edge-to-edge and the
/// bars are transparent. These only choose light or dark icons.
class SystemBars {
  SystemBars._();

  /// Light (white) icons, for dark backgrounds.
  static const SystemUiOverlayStyle light = SystemUiOverlayStyle(
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarIconBrightness: Brightness.light,
  );

  /// Dark icons, for light backgrounds.
  static const SystemUiOverlayStyle dark = SystemUiOverlayStyle(
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarIconBrightness: Brightness.dark,
  );
}
