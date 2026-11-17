import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/user_model.dart';
import 'animations.dart' show AppAvatar;

/// Search-first friend picker for groups: with hundreds or thousands of
/// friends, nobody wants to scroll a full list. Type a name or username,
/// tap to select one or many (or "Select all" for every match); selected
/// people stay visible as chips at the top.
class FriendPicker extends StatefulWidget {
  final List<UserModel> friends;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  /// Shown when [friends] is empty.
  final String emptyText;

  const FriendPicker({
    super.key,
    required this.friends,
    required this.selected,
    required this.onChanged,
    required this.emptyText,
  });

  @override
  State<FriendPicker> createState() => _FriendPickerState();
}

class _FriendPickerState extends State<FriendPicker> {
  final TextEditingController _search = TextEditingController();
  late Set<String> _selected = {...widget.selected};
  bool _browseAll = false;

  late Map<String, UserModel> _byUid = {
    for (final f in widget.friends) f.uid: f,
  };

  @override
  void didUpdateWidget(FriendPicker old) {
    super.didUpdateWidget(old);
    if (!identical(old.friends, widget.friends)) {
      _byUid = {for (final f in widget.friends) f.uid: f};
    }
    if (!identical(old.selected, widget.selected)) {
      _selected = {...widget.selected};
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String get _query => _search.text.trim().toLowerCase().replaceAll('@', '');

  List<UserModel> get _matches {
    final q = _query;
    if (q.isEmpty) return _browseAll ? widget.friends : const [];
    return widget.friends
        .where(
          (f) =>
              f.name.toLowerCase().contains(q) ||
              f.username.toLowerCase().contains(q),
        )
        .toList();
  }

  void _toggle(String uid) {
    setState(() {
      if (!_selected.remove(uid)) _selected.add(uid);
    });
    widget.onChanged({..._selected});
  }

  void _setAll(List<UserModel> list, bool on) {
    setState(() {
      for (final f in list) {
        on ? _selected.add(f.uid) : _selected.remove(f.uid);
      }
    });
    widget.onChanged({..._selected});
  }

  @override
  Widget build(BuildContext context) {
    if (widget.friends.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            widget.emptyText,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
      );
    }
    final matches = _matches;
    final allPicked =
        matches.isNotEmpty && matches.every((f) => _selected.contains(f.uid));
    final chosen = [
      for (final uid in _selected)
        if (_byUid[uid] != null) _byUid[uid]!,
    ];

    return Column(
      children: [
        // ── Search ──────────────────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _search,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Search by name or username'.tr,
              prefixIcon: Icon(Icons.search, color: AppColors.textSecondary),
              suffixIcon: _search.text.isNotEmpty
                  ? IconButton(
                      icon: Icon(Icons.clear, color: AppColors.textSecondary),
                      onPressed: () => setState(_search.clear),
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
            ),
          ),
        ),

        // ── Selected people ─────────────────────────────────────────────
        if (chosen.isNotEmpty)
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: chosen.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, i) {
                final f = chosen[i];
                return InputChip(
                  avatar: AppAvatar(
                    imageUrl: f.profilePic.isEmpty ? null : f.profilePic,
                    name: f.name,
                    radius: 12,
                  ),
                  label: Text(
                    f.name.isEmpty ? f.handle : f.name.split(' ').first,
                  ),
                  onDeleted: () => _toggle(f.uid),
                );
              },
            ),
          ),

        // ── Result header ───────────────────────────────────────────────
        if (matches.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${matches.length} ${(matches.length == 1 ? 'friend' : 'friends').tr}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _setAll(matches, !allPicked),
                  child: Text(allPicked ? 'Clear'.tr : 'Select all'.tr),
                ),
              ],
            ),
          ),

        // ── Results ─────────────────────────────────────────────────────
        Expanded(
          child: matches.isEmpty
              ? _hint()
              : ListView.builder(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: matches.length,
                  itemBuilder: (context, i) {
                    final f = matches[i];
                    final on = _selected.contains(f.uid);
                    return ListTile(
                      onTap: () => _toggle(f.uid),
                      leading: AppAvatar(
                        imageUrl: f.profilePic.isEmpty ? null : f.profilePic,
                        name: f.name,
                        radius: 22,
                      ),
                      title: Text(
                        f.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        f.handle,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      trailing: Checkbox(
                        value: on,
                        shape: const CircleBorder(),
                        onChanged: (_) => _toggle(f.uid),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _hint() {
    final searching = _query.isNotEmpty;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(32),
      children: [
        Icon(
          Icons.person_search_rounded,
          size: 56,
          color: AppColors.textSecondary.withValues(alpha: 0.4),
        ),
        const SizedBox(height: 12),
        Text(
          searching
              ? '${'No friends match'.tr} "${_search.text.trim()}"'
              : 'Search for friends by name or username to add them.'.tr,
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.textSecondary),
        ),
        if (!searching) ...[
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: () => setState(() => _browseAll = true),
              child: Text('${'Show all'.tr} (${widget.friends.length})'),
            ),
          ),
        ],
      ],
    );
  }
}

/// [FriendPicker] on its own page; pops with the chosen uids ("Done").
class FriendPickerPage extends StatefulWidget {
  final List<UserModel> friends;
  final Set<String> selected;
  final String title;

  const FriendPickerPage({
    super.key,
    required this.friends,
    required this.selected,
    required this.title,
  });

  @override
  State<FriendPickerPage> createState() => _FriendPickerPageState();
}

class _FriendPickerPageState extends State<FriendPickerPage> {
  late Set<String> _picked = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          _picked.isEmpty ? widget.title : '${_picked.length} ${'selected'.tr}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _picked),
            child: Text('Done'.tr),
          ),
        ],
      ),
      body: FriendPicker(
        friends: widget.friends,
        selected: _picked,
        emptyText: 'No friends yet. Add friends first\nto create a group.'.tr,
        onChanged: (s) => setState(() => _picked = s),
      ),
    );
  }
}
