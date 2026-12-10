import '../../widgets/common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/firestore_service.dart';
import '../../services/invite.dart';
import '../../widgets/common/phone_number.dart';
import '../../services/user_cache.dart';
import '../../widgets/common/animations.dart';

/// Search every chat at once. Works offline: it searches the messages stored
/// on this phone.
class GlobalSearchScreen extends StatefulWidget {
  const GlobalSearchScreen({super.key});

  @override
  State<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends State<GlobalSearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final String _me = FirebaseAuth.instance.currentUser!.uid;
  final Map<String, String> _titles = {};
  List<MessageModel> _results = const [];
  Timer? _debounce;
  String _query = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), () async {
      final q = value.trim();
      final results = q.length < 2
          ? const <MessageModel>[]
          : await ChatRepository.instance.searchAll(q);
      if (!mounted) return;
      setState(() {
        _query = q;
        _results = results;
      });
      for (final m in results) {
        _resolveTitle(m);
      }
    });
  }

  String _peerOf(MessageModel m) =>
      m.convId.split('_').firstWhere((u) => u != _me, orElse: () => m.convId);

  Future<void> _resolveTitle(MessageModel m) async {
    if (_titles.containsKey(m.convId)) return;
    _titles[m.convId] = '';
    final title = m.isGroup
        ? (await FirestoreService().getGroup(m.convId))?.name ?? 'Group'
        : (await UserCache.instance.get(_peerOf(m)))?.name ?? 'Chat'.tr;
    if (mounted) setState(() => _titles[m.convId] = title);
  }

  void _open(MessageModel m) {
    if (m.isGroup) {
      Navigator.pushNamed(
        context,
        AppRoutes.groupChat,
        arguments: {'groupId': m.convId, 'scrollToMessageId': m.id},
      );
    } else {
      Navigator.pushNamed(
        context,
        AppRoutes.chat,
        arguments: {'otherUid': _peerOf(m), 'scrollToMessageId': m.id},
      );
    }
  }

  /// The matching part of the message in bold.
  Widget _highlighted(String text) {
    final lower = text.toLowerCase();
    final at = lower.indexOf(_query.toLowerCase());
    final style = TextStyle(fontSize: 14.5, color: AppColors.textPrimary);
    if (at < 0) {
      return Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    // Keep the match visible in long messages.
    final start = at > 40 ? at - 30 : 0;
    final shown = (start > 0 ? '…' : '') + text.substring(start);
    final offset = at - start + (start > 0 ? 1 : 0);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: shown.substring(0, offset)),
          TextSpan(
            text: shown.substring(offset, offset + _query.length),
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.primary,
            ),
          ),
          TextSpan(text: shown.substring(offset + _query.length)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _numberResult(String number) =>
      NumberSearchResult(key: ValueKey(number), number: number);

  @override
  Widget build(BuildContext context) {
    // A whole phone number: whoever has it, on Amigos or not.
    final number = Invite.numberIn(_query);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _controller,
          autofocus: true,
          onChanged: _onChanged,
          textInputAction: TextInputAction.search,
          cursorColor: AppColors.primary,
          style: TextStyle(color: AppColors.onAppBar, fontSize: 16.5),
          decoration: InputDecoration(
            hintText: 'Search all chats…'.tr,
            hintStyle: TextStyle(color: AppColors.textSecondary),
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
          ),
        ),
        actions: [
          if (_controller.text.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: () {
                _controller.clear();
                _onChanged('');
              },
            ),
        ],
      ),
      body: _query.length < 2
          ? EmptyState(
              icon: Icons.search_rounded,
              title: 'Search your messages'.tr,
              message: 'Find anything said in any chat on this phone.'.tr,
            )
          : _results.isEmpty && number != null
          ? ListView(children: [_numberResult(number)])
          : _results.isEmpty
          ? EmptyState(
              icon: Icons.search_off_rounded,
              title: 'Nothing found'.tr,
              message: 'Try a different word.'.tr,
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _results.length + (number == null ? 0 : 1),
              separatorBuilder: (_, _) => const SizedBox.shrink(),
              itemBuilder: (context, row) {
                if (number != null && row == 0) return _numberResult(number);
                final m = _results[number == null ? row : row - 1];
                return ListCard(
                  child: ListTile(
                    tileColor: AppColors.surface,
                    leading: CircleAvatar(
                      backgroundColor: AppColors.surfaceTint,
                      child: Icon(
                        m.isGroup ? Icons.groups_rounded : Icons.person_rounded,
                        color: AppColors.primary,
                      ),
                    ),
                    title: Text(
                      _titles[m.convId] ?? '',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                    subtitle: _highlighted(m.content),
                    trailing: Text(
                      DateFormat('d MMM').format(m.timestamp),
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    onTap: () => _open(m),
                  ),
                );
              },
            ),
    );
  }
}
