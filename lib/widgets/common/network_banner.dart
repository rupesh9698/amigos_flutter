import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/chat_repository.dart';
import '../../services/local_db.dart';

/// A thin bar while the phone is offline: "Waiting for network", plus how
/// many messages are queued (they send by themselves once back online).
class NetworkBanner extends StatefulWidget {
  /// Only count messages of this chat (inside a conversation).
  final String? convId;
  const NetworkBanner({super.key, this.convId});

  /// True while the phone has no network at all (any banner keeps it
  /// current). The chat header uses it so it doesn't claim the other person
  /// is "online" when this phone can't know.
  static final ValueNotifier<bool> offline = ValueNotifier(false);

  @override
  State<NetworkBanner> createState() => _NetworkBannerState();
}

class _NetworkBannerState extends State<NetworkBanner> {
  StreamSubscription<List<ConnectivityResult>>? _sub;
  Timer? _count;
  bool _offline = false;
  int _queued = 0;

  @override
  void initState() {
    super.initState();
    Connectivity().checkConnectivity().then(_onChange, onError: (_) {});
    _sub = Connectivity().onConnectivityChanged.listen(
      _onChange,
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _count?.cancel();
    super.dispose();
  }

  void _onChange(List<ConnectivityResult> results) {
    final offline =
        results.isEmpty || results.every((r) => r == ConnectivityResult.none);
    NetworkBanner.offline.value = offline;
    if (!mounted || offline == _offline) return;
    // Back online: failed sends and downloads try again.
    if (!offline && _offline) ChatRepository.instance.onBackOnline();
    setState(() => _offline = offline);
    _count?.cancel();
    if (offline) {
      _countQueued();
      _count = Timer.periodic(
        const Duration(seconds: 4),
        (_) => _countQueued(),
      );
    }
  }

  Future<void> _countQueued() async {
    final me = FirebaseAuth.instance.currentUser?.uid;
    if (me == null) return;
    try {
      final pending = await LocalDb.instance.pendingOutgoing(me);
      final n = pending
          .where(
            (m) =>
                m.extra['sched'] == null &&
                (widget.convId == null || m.convId == widget.convId),
          )
          .length;
      if (mounted && n != _queued) setState(() => _queued = n);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      child: !_offline
          ? const SizedBox(width: double.infinity)
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: AppColors.warning.withValues(alpha: 0.16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.cloud_off_rounded,
                    size: 16,
                    color: AppColors.textPrimary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      _queued == 0
                          ? 'Waiting for network…'.tr
                          : '${'Waiting for network…'.tr} · $_queued '
                                '${_queued == 1 ? 'message queued'.tr : 'messages queued'.tr}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
