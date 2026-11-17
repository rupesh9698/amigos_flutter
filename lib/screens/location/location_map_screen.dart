import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:share_plus/share_plus.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/app_colors.dart';
import '../../models/user_model.dart';
import '../../services/live_location_service.dart';
import '../../services/location_access.dart';
import '../../services/user_cache.dart';
import '../../widgets/common/animations.dart';
import 'map_tiles.dart';

/// The in-app map: a place someone sent, and / or everyone who is sharing
/// their live location in this conversation right now (you included).
class LocationMapScreen extends StatefulWidget {
  final String convId;

  /// A fixed place to show (a "location" message). Null for live only.
  final double? lat;
  final double? lng;

  /// Who sent the fixed place.
  final String placeLabel;

  const LocationMapScreen({
    super.key,
    required this.convId,
    this.lat,
    this.lng,
    this.placeLabel = '',
  });

  @override
  State<LocationMapScreen> createState() => _LocationMapScreenState();
}

class _LocationMapScreenState extends State<LocationMapScreen> {
  final MapController _map = MapController();
  final String _me = FirebaseAuth.instance.currentUser?.uid ?? '';
  final Map<String, UserModel?> _people = {};

  StreamSubscription<List<LivePoint>>? _sub;
  List<LivePoint> _points = const [];
  bool _loaded = false;
  bool _fitted = false;
  Timer? _clock;

  /// Where this phone is (after "my location" was tapped).
  LatLng? _here;
  bool _locating = false;
  bool _dark = false;
  bool _darkSet = false;

  Future<void> _locate() async {
    setState(() => _locating = true);
    try {
      if (!await LocationAccess.ensure(context)) return;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      ).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      final here = LatLng(pos.latitude, pos.longitude);
      setState(() => _here = here);
      _map.move(here, _map.camera.zoom < 15 ? 16 : _map.camera.zoom);
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not get your location.'.tr, error: true);
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _zoom(double by) => _map.move(
    _map.camera.center,
    (_map.camera.zoom + by).clamp(3, 19).toDouble(),
  );

  String _distanceTo(LatLng p) {
    final here = _here;
    if (here == null) return '';
    final m = Geolocator.distanceBetween(
      here.latitude,
      here.longitude,
      p.latitude,
      p.longitude,
    );
    return m < 1000
        ? '${m.round()} m ${'away'.tr}'
        : '${(m / 1000).toStringAsFixed(m < 10000 ? 1 : 0)} km ${'away'.tr}';
  }

  void _directions(LatLng p) => launchUrl(
    Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${p.latitude},${p.longitude}',
    ),
    mode: LaunchMode.externalApplication,
  );

  void _share(LatLng p) => SharePlus.instance.share(
    ShareParams(
      text:
          'https://www.google.com/maps/search/?api=1'
          '&query=${p.latitude},${p.longitude}',
    ),
  );

  void _copy(LatLng p) {
    Clipboard.setData(
      ClipboardData(
        text:
            '${p.latitude.toStringAsFixed(6)}, '
            '${p.longitude.toStringAsFixed(6)}',
      ),
    );
    showAppSnack(context, 'Copied'.tr);
  }

  Widget _placeCard(LatLng p) {
    final away = _distanceTo(p);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.location_on_rounded, color: Color(0xFFE5534B)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.placeLabel.isEmpty
                            ? 'Shared location'.tr
                            : widget.placeLabel,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15.5,
                        ),
                      ),
                      Text(
                        away.isNotEmpty
                            ? away
                            : '${p.latitude.toStringAsFixed(5)}, '
                                  '${p.longitude.toStringAsFixed(5)}',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _directions(p),
                    icon: const Icon(Icons.directions_rounded),
                    label: Text('Directions'.tr),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Share'.tr,
                  onPressed: () => _share(p),
                  icon: const Icon(Icons.share_rounded),
                ),
                IconButton.filledTonal(
                  tooltip: 'Copy'.tr,
                  onPressed: () => _copy(p),
                  icon: const Icon(Icons.copy_rounded),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  LatLng? get _place => widget.lat == null || widget.lng == null
      ? null
      : LatLng(widget.lat!, widget.lng!);

  @override
  void initState() {
    super.initState();
    _sub = LiveLocationService.instance
        .watch(widget.convId)
        .listen(
          (points) {
            if (!mounted) return;
            setState(() {
              _points = points;
              _loaded = true;
            });
            for (final p in points) {
              if (_people.containsKey(p.uid)) continue;
              _people[p.uid] = null;
              UserCache.instance.get(p.uid).then((user) {
                if (mounted) setState(() => _people[p.uid] = user);
              });
            }
            _fitOnce();
          },
          onError: (_) {
            if (mounted) setState(() => _loaded = true);
          },
        );
    // "Updated 2 min ago" and expiry move on even when nobody moves.
    _clock = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _clock?.cancel();
    super.dispose();
  }

  List<LivePoint> get _live =>
      _points.where((p) => p.until.isAfter(DateTime.now())).toList();

  /// First time people appear: frame everyone (and the place) together.
  void _fitOnce() {
    if (_fitted) return;
    final all = [?_place, for (final p in _live) LatLng(p.lat, p.lng)];
    if (all.isEmpty) return;
    _fitted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (all.length == 1) {
        _map.move(all.first, 16);
      } else {
        _map.fitCamera(
          CameraFit.coordinates(
            coordinates: all,
            padding: const EdgeInsets.fromLTRB(60, 90, 60, 90),
            maxZoom: 17,
          ),
        );
      }
    });
  }

  String _name(String uid) =>
      uid == _me ? 'You'.tr : (_people[uid]?.name ?? '');

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 45) return 'Updated just now'.tr;
    if (d.inMinutes < 60) return 'Updated ${d.inMinutes.clamp(1, 59)} min ago';
    return 'Updated ${DateFormat('h:mm a').format(t)}';
  }

  void _openExternal(LatLng p) => launchUrl(
    Uri.parse(
      'https://www.google.com/maps/search/?api=1'
      '&query=${p.latitude},${p.longitude}',
    ),
    mode: LaunchMode.externalApplication,
  );

  Future<void> _stopSharing() async {
    await LiveLocationService.instance.stop(widget.convId);
    if (mounted) showAppSnack(context, 'Live location stopped'.tr);
  }

  @override
  Widget build(BuildContext context) {
    final place = _place;
    final live = _live;
    final sharing = LiveLocationService.instance.isSharing(widget.convId);
    final start =
        place ??
        (live.isNotEmpty ? LatLng(live.first.lat, live.first.lng) : null);
    if (!_darkSet) {
      _darkSet = true;
      _dark = Theme.of(context).brightness == Brightness.dark;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(place != null ? 'Location'.tr : 'Live location'.tr),
        actions: [
          if (place != null)
            IconButton(
              icon: const Icon(Icons.open_in_new_rounded),
              tooltip: 'Open in Maps'.tr,
              onPressed: () => _openExternal(place),
            ),
        ],
      ),
      body: start == null
          ? Center(
              child: _loaded
                  ? EmptyState(
                      icon: Icons.location_off_outlined,
                      title: 'Live location ended'.tr,
                      message:
                          'Nobody is sharing their live location in this chat '
                                  'right now.'
                              .tr,
                    )
                  : const CircularProgressIndicator(),
            )
          : Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      FlutterMap(
                        mapController: _map,
                        options: MapOptions(
                          initialCenter: start,
                          initialZoom: 15,
                        ),
                        children: [
                          mapTiles(dark: _dark),
                          MarkerLayer(
                            markers: [
                              if (_here != null)
                                Marker(
                                  point: _here!,
                                  width: 22,
                                  height: 22,
                                  child: const MyPositionDot(),
                                ),
                              if (place != null)
                                Marker(
                                  point: place,
                                  width: 48,
                                  height: 48,
                                  alignment: Alignment.topCenter,
                                  child: const Icon(
                                    Icons.location_on_rounded,
                                    size: 48,
                                    color: Color(0xFFE5534B),
                                  ),
                                ),
                              for (final p in live)
                                Marker(
                                  point: LatLng(p.lat, p.lng),
                                  width: 120,
                                  height: 68,
                                  child: PersonMarker(
                                    name: _name(p.uid),
                                    imageUrl: _people[p.uid]?.profilePic,
                                    isMe: p.uid == _me,
                                  ),
                                ),
                            ],
                          ),
                          mapAttribution(),
                        ],
                      ),
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: Column(
                          children: [
                            MapButton(
                              icon: _dark
                                  ? Icons.light_mode_rounded
                                  : Icons.dark_mode_rounded,
                              tooltip: 'Map style'.tr,
                              onPressed: () => setState(() => _dark = !_dark),
                            ),
                            MapButton(
                              icon: Icons.add_rounded,
                              tooltip: 'Zoom in'.tr,
                              onPressed: () => _zoom(1),
                            ),
                            MapButton(
                              icon: Icons.remove_rounded,
                              tooltip: 'Zoom out'.tr,
                              onPressed: () => _zoom(-1),
                            ),
                            MapButton(
                              icon: Icons.my_location_rounded,
                              tooltip: 'My location'.tr,
                              busy: _locating,
                              onPressed: _locate,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (place != null) _placeCard(place),
                if (live.isNotEmpty || sharing)
                  SafeArea(
                    top: false,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 230),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        children: [
                          for (final p in live)
                            ListTile(
                              dense: true,
                              leading: AppAvatar(
                                imageUrl: _people[p.uid]?.profilePic,
                                name: _name(p.uid),
                                radius: 18,
                              ),
                              title: Text(_name(p.uid)),
                              subtitle: Text(
                                '${_ago(p.updatedAt)}  ·  '
                                '${'Until'.tr} '
                                '${DateFormat('h:mm a').format(p.until)}',
                              ),
                              trailing: p.uid == _me
                                  ? TextButton(
                                      onPressed: _stopSharing,
                                      child: Text(
                                        'Stop sharing'.tr,
                                        style: const TextStyle(
                                          color: AppColors.error,
                                        ),
                                      ),
                                    )
                                  : null,
                              onTap: () => _map.move(LatLng(p.lat, p.lng), 17),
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
