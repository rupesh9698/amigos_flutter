import '../common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../services/app_settings.dart';
import '../chat/conversation_tile.dart' show UserBuilder;
import '../common/animations.dart';

/// "People you may know": friends of friends, most mutual friends first.
class SuggestionsSection extends StatefulWidget {
  final String me;
  final List<String> friends;

  /// People already asked (sent or received requests) are left out.
  final Set<String> pending;

  const SuggestionsSection({
    super.key,
    required this.me,
    required this.friends,
    this.pending = const {},
  });

  @override
  State<SuggestionsSection> createState() => _SuggestionsSectionState();
}

class _SuggestionsSectionState extends State<SuggestionsSection> {
  static const int _maxFriendsChecked = 25;
  static const int _maxShown = 15;

  List<({String uid, int mutual})>? _list;
  String _loadedFor = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeLoad();
  }

  @override
  void didUpdateWidget(SuggestionsSection old) {
    super.didUpdateWidget(old);
    _maybeLoad();
  }

  void _maybeLoad() {
    final key = (widget.friends.toList()..sort()).join(',');
    if (key == _loadedFor) return;
    _loadedFor = key;
    _load();
  }

  Future<void> _load() async {
    final mine = widget.friends.toSet();
    final counts = <String, int>{};
    final db = FirebaseFirestore.instance;
    await Future.wait(
      widget.friends.take(_maxFriendsChecked).map((f) async {
        try {
          final snap = await db
              .collection('friends')
              .doc(f)
              .collection('list')
              .limit(200)
              .get();
          for (final d in snap.docs) {
            counts[d.id] = (counts[d.id] ?? 0) + 1;
          }
        } catch (_) {}
      }),
    );
    final blocked = AppSettings.instance.blocked;
    final list =
        counts.entries
            .where(
              (e) =>
                  e.key != widget.me &&
                  !mine.contains(e.key) &&
                  !blocked.contains(e.key) &&
                  !widget.pending.contains(e.key),
            )
            .map((e) => (uid: e.key, mutual: e.value))
            .toList()
          ..sort((a, b) => b.mutual.compareTo(a.mutual));
    if (mounted) setState(() => _list = list.take(_maxShown).toList());
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'People you may know'.tr,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
        ),
        for (final s in list)
          UserBuilder(
            uid: s.uid,
            builder: (context, user) => ListCard(
              child: ListTile(
                leading: AppAvatar(
                  imageUrl: user?.profilePic,
                  name: user?.name ?? '',
                  radius: 22,
                ),
                title: Text(user?.name ?? '…'),
                subtitle: Text(
                  s.mutual == 1
                      ? '1 ${'mutual friend'.tr}'
                      : '${s.mutual} ${'mutual friends'.tr}',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.pushNamed(
                  context,
                  AppRoutes.otherUserProfile,
                  arguments: s.uid,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
