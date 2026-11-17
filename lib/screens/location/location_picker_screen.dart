import 'package:amigos/l10n/l10n.dart';
import '../../services/location_access.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../config/app_colors.dart';
import '../../widgets/common/animations.dart';
import 'map_tiles.dart';

/// What the user chose on the picker.
class LocationPick {
  final double lat;
  final double lng;

  /// Set when "Share live location" was chosen: how long to share for.
  final Duration? liveFor;

  /// The phone's real position (live sharing starts from here).
  final Position? position;

  const LocationPick({
    required this.lat,
    required this.lng,
    this.liveFor,
    this.position,
  });
}

/// Map for choosing a place to send, or starting a live location share.
/// Move the map under the pin to pick somewhere other than where you are.
class LocationPickerScreen extends StatefulWidget {
  /// Name of the chat, for the confirmation text.
  final String chatName;

  const LocationPickerScreen({super.key, required this.chatName});

  /// Makes sure Location is on and allowed (asks to turn it on first).
  static Future<bool> ensurePermission(BuildContext context) =>
      LocationAccess.ensure(
        context,
        why: 'Turn on location to share where you are.'.tr,
      );

  @override
  State<LocationPickerScreen> createState() => _LocationPickerScreenState();
}

class _LocationPickerScreenState extends State<LocationPickerScreen> {
  final MapController _map = MapController();
  Position? _me;
  LatLng? _center;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _locate();
  }

  Future<void> _locate() async {
    setState(() => _failed = false);
    try {
      // A recent fix first so the map appears at once, then a precise one.
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted && _me == null) _show(last, move: false);
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      if (mounted) _show(position, move: true);
    } catch (_) {
      if (mounted && _me == null) setState(() => _failed = true);
    }
  }

  void _show(Position position, {required bool move}) {
    final point = LatLng(position.latitude, position.longitude);
    final first = _me == null;
    setState(() {
      _me = position;
      _center ??= point;
    });
    if (move && !first) {
      _center = point;
      _map.move(point, 16);
    }
  }

  void _backToMe() {
    final me = _me;
    if (me == null) return;
    final point = LatLng(me.latitude, me.longitude);
    setState(() => _center = point);
    _map.move(point, 16);
  }

  void _sendPlace() {
    final c = _center;
    if (c == null) return;
    Navigator.pop(context, LocationPick(lat: c.latitude, lng: c.longitude));
  }

  Future<void> _shareLive() async {
    final me = _me;
    if (me == null) return;
    final length = await showModalBottomSheet<Duration>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 4),
              child: Text(
                'Share live location for'.tr,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
              child: Text(
                'People in this chat see where you are as you move, until '
                        'the time is up or you stop sharing.'
                    .tr,
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
            ),
            for (final (duration, label) in [
              (const Duration(minutes: 15), '15 minutes'.tr),
              (const Duration(hours: 1), '1 hour'.tr),
              (const Duration(hours: 8), '8 hours'.tr),
            ])
              ListTile(
                leading: const Icon(
                  Icons.timer_outlined,
                  color: AppColors.primary,
                ),
                title: Text(label),
                onTap: () => Navigator.pop(ctx, duration),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (length == null || !mounted) return;
    Navigator.pop(
      context,
      LocationPick(
        lat: me.latitude,
        lng: me.longitude,
        liveFor: length,
        position: me,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final center = _center;
    return Scaffold(
      appBar: AppBar(title: Text('Send location'.tr)),
      body: center == null
          ? Center(
              child: _failed
                  ? EmptyState(
                      icon: Icons.location_off_outlined,
                      title: 'Could not get your location'.tr,
                      message: 'Check that Location is on and try again.'.tr,
                    )
                  : const CircularProgressIndicator(),
            )
          : Column(
              children: [
                Expanded(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      FlutterMap(
                        mapController: _map,
                        options: MapOptions(
                          initialCenter: center,
                          initialZoom: 16,
                          onPositionChanged: (camera, _) =>
                              _center = camera.center,
                        ),
                        children: [
                          mapTiles(
                            dark:
                                Theme.of(context).brightness == Brightness.dark,
                          ),
                          if (_me != null)
                            MarkerLayer(
                              markers: [
                                Marker(
                                  point: LatLng(_me!.latitude, _me!.longitude),
                                  width: 22,
                                  height: 22,
                                  child: const MyPositionDot(),
                                ),
                              ],
                            ),
                          mapAttribution(),
                        ],
                      ),
                      // The pin stays in the middle; the map moves under it.
                      const IgnorePointer(
                        child: Padding(
                          padding: EdgeInsets.only(bottom: 44),
                          child: Icon(
                            Icons.location_on_rounded,
                            size: 48,
                            color: Color(0xFFE5534B),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 14,
                        bottom: 14,
                        child: FloatingActionButton.small(
                          heroTag: 'picker_me',
                          onPressed: _backToMe,
                          tooltip: 'My location'.tr,
                          child: const Icon(Icons.my_location_rounded),
                        ),
                      ),
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _sendPlace,
                          icon: const Icon(Icons.send_rounded, size: 20),
                          label: Text('Send this location'.tr),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _me == null ? null : _shareLive,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(double.infinity, 50),
                          ),
                          icon: const Icon(Icons.share_location_rounded),
                          label: Text('Share live location'.tr),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
