import '../../widgets/common/list_card.dart';
import '../../services/location_access.dart';
import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../services/app_settings.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';

/// People using Amigos nearby (about 5 km), to add as friends in person.
///
/// Only while this screen is open: this phone shares a rough position
/// (an area about 5 km wide, never the exact spot) and it is removed again
/// on leaving. Others see no distance closer than "under 1 km".
class NearbyScreen extends StatefulWidget {
  const NearbyScreen({super.key});

  @override
  State<NearbyScreen> createState() => _NearbyScreenState();
}

class _NearbyScreenState extends State<NearbyScreen> {
  static const Duration _fresh = Duration(minutes: 15);
  static const double _radiusKm = 5;

  final String _me = FirebaseAuth.instance.currentUser?.uid ?? '';
  final _db = FirebaseFirestore.instance;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;
  Timer? _refresh;
  Position? _here;
  String _status = '';
  List<({String uid, double km})>? _people;

  @override
  void initState() {
    super.initState();
    // After the first frame: it may show a dialog.
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _refresh?.cancel();
    // Leaving: nobody can find this phone any more.
    _db.collection('nearby').doc(_me).delete().catchError((_) {});
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _status = 'Finding your location…'.tr);
    final ready = await LocationAccess.ensure(
      context,
      why: 'Turn on location to find people nearby.'.tr,
    );
    if (!mounted) return;
    if (!ready) {
      setState(() => _status = 'Location permission is needed.'.tr);
      return;
    }
    try {
      _here = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not get your location.'.tr);
      return;
    }
    await _announce();
    _listen();
    // Stay findable while the screen is open.
    _refresh = Timer.periodic(const Duration(minutes: 5), (_) => _announce());
  }

  Future<void> _announce() async {
    final here = _here;
    if (here == null) return;
    // Rounded to ~1 km: enough for "nearby", not a precise position.
    await _db.collection('nearby').doc(_me).set({
      'gh': geohash(here.latitude, here.longitude, 5),
      'lat': double.parse(here.latitude.toStringAsFixed(2)),
      'lng': double.parse(here.longitude.toStringAsFixed(2)),
      'at': FieldValue.serverTimestamp(),
    });
  }

  void _listen() {
    final here = _here!;
    // This cell and the eight around it (a cell is about 5 × 5 km).
    final cells = <String>{
      for (final dy in [-0.045, 0.0, 0.045])
        for (final dx in [-0.045, 0.0, 0.045])
          geohash(here.latitude + dy, here.longitude + dx, 5),
    };
    _sub = _db
        .collection('nearby')
        .where('gh', whereIn: cells.toList())
        .snapshots()
        .listen(
          (snap) {
            final now = DateTime.now();
            final blocked = AppSettings.instance.blocked;
            final people = <({String uid, double km})>[];
            for (final d in snap.docs) {
              if (d.id == _me || blocked.contains(d.id)) continue;
              final at = (d.data()['at'] as Timestamp?)?.toDate();
              if (at == null || now.difference(at) > _fresh) continue;
              final km =
                  Geolocator.distanceBetween(
                    here.latitude,
                    here.longitude,
                    (d.data()['lat'] as num).toDouble(),
                    (d.data()['lng'] as num).toDouble(),
                  ) /
                  1000;
              if (km <= _radiusKm) people.add((uid: d.id, km: km));
            }
            people.sort((a, b) => a.km.compareTo(b.km));
            if (mounted) setState(() => _people = people);
          },
          onError: (_) {
            if (mounted) setState(() => _status = 'Something went wrong.'.tr);
          },
        );
  }

  String _distance(double km) =>
      km < 1 ? 'Under 1 km'.tr : '${km.toStringAsFixed(0)} km';

  @override
  Widget build(BuildContext context) {
    final people = _people;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('People nearby'.tr)),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(Icons.near_me_rounded, color: AppColors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'People nearby can see you only while this screen is open.'
                        .tr,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: people == null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 12),
                        Text(
                          _status,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  )
                : people.isEmpty
                ? EmptyState(
                    icon: Icons.radar_rounded,
                    title: 'Nobody nearby yet'.tr,
                    message:
                        'Ask your friend to open People nearby on their phone too.'
                            .tr,
                  )
                : ListView.builder(
                    itemCount: people.length,
                    itemBuilder: (_, i) => UserBuilder(
                      uid: people[i].uid,
                      builder: (context, user) => ListCard(
                        child: ListTile(
                          leading: AppAvatar(
                            imageUrl: user?.profilePic,
                            name: user?.name ?? '',
                            radius: 22,
                          ),
                          title: Text(user?.name ?? '…'),
                          subtitle: Text(
                            '${user?.handle ?? ''}  ·  ${_distance(people[i].km)}',
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => Navigator.pushNamed(
                            context,
                            AppRoutes.otherUserProfile,
                            arguments: people[i].uid,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Standard geohash of a point, [precision] characters long.
String geohash(double lat, double lng, int precision) {
  const base32 = '0123456789bcdefghjkmnpqrstuvwxyz';
  var latLo = -90.0, latHi = 90.0, lngLo = -180.0, lngHi = 180.0;
  final out = StringBuffer();
  var bit = 0, ch = 0;
  var even = true;
  while (out.length < precision) {
    if (even) {
      final mid = (lngLo + lngHi) / 2;
      if (lng >= mid) {
        ch = (ch << 1) | 1;
        lngLo = mid;
      } else {
        ch = ch << 1;
        lngHi = mid;
      }
    } else {
      final mid = (latLo + latHi) / 2;
      if (lat >= mid) {
        ch = (ch << 1) | 1;
        latLo = mid;
      } else {
        ch = ch << 1;
        latHi = mid;
      }
    }
    even = !even;
    if (++bit == 5) {
      out.write(base32[ch]);
      bit = 0;
      ch = 0;
    }
  }
  return out.toString();
}
