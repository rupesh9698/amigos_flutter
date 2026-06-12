import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/group_model.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../../services/encryption_service.dart';
import '../../services/firestore_service.dart';

class ForwardMessageScreen extends StatefulWidget {
  final List<MessageModel> messages;
  final String sourceChatKey;

  const ForwardMessageScreen({
    super.key,
    required this.messages,
    required this.sourceChatKey,
  });

  @override
  State<ForwardMessageScreen> createState() => _ForwardMessageScreenState();
}

class _ForwardMessageScreenState extends State<ForwardMessageScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  List<UserModel> _friends = [];
  List<GroupModel> _groups = [];
  final Set<String> _selectedIds = {}; // uid or groupId
  final Set<String> _selectedTypes = {}; // 'user' or 'group'
  bool _loading = true;
  bool _sending = false;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final friends = await _firestoreService.streamFriends(_currentUid).first;
    final groups = await _firestoreService.streamUserGroups(_currentUid).first;
    if (mounted) {
      setState(() {
        _friends = friends;
        _groups = groups;
        _loading = false;
      });
    }
  }

  void _toggleSelection(String id, String type) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        _selectedTypes.remove('$type:$id');
      } else {
        _selectedIds.add(id);
        _selectedTypes.add('$type:$id');
      }
    });
  }

  Future<void> _handleForward() async {
    if (_selectedIds.isEmpty) return;
    setState(() => _sending = true);

    try {
      for (final entry in _selectedTypes) {
        final parts = entry.split(':');
        final type = parts[0];
        final id = parts.sublist(1).join(':');

        for (final message in widget.messages) {
          if (type == 'user') {
            final chatId = _firestoreService.getChatId(_currentUid, id);
            final newKey = EncryptionService.deriveChatKey(_currentUid, id);

            // Decrypt from source then re-encrypt for target
            String content = message.content;
            if (message.type == MessageType.text &&
                message.content != '[Image]') {
              final decrypted = EncryptionService.decrypt(
                message.content,
                widget.sourceChatKey,
              );
              content = EncryptionService.encrypt(decrypted, newKey);
            }

            await _firestoreService.forwardMessageToChat(
              chatId: chatId,
              senderId: _currentUid,
              receiverId: id,
              content: content,
              type: message.type,
              imageUrl: message.imageUrl,
            );
          } else if (type == 'group') {
            final group = _groups.firstWhere(
              (g) => g.id == id,
              orElse: () => _groups.first,
            );
            final groupKey = _firestoreService.getGroupEncryptionKey(id);

            String content = message.content;
            if (message.type == MessageType.text &&
                message.content != '[Image]') {
              final decrypted = EncryptionService.decrypt(
                message.content,
                widget.sourceChatKey,
              );
              content = EncryptionService.encrypt(decrypted, groupKey);
            }

            await _firestoreService.forwardMessageToGroup(
              groupId: id,
              senderId: _currentUid,
              memberIds: group.members,
              content: content,
              type: message.type,
              imageUrl: message.imageUrl,
            );
          }
        }
      }

      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Forwarded to ${_selectedIds.length} chat${_selectedIds.length > 1 ? 's' : ''}',
          ),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          margin: const EdgeInsets.all(12),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to forward message.')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredFriends = _friends
        .where(
          (f) =>
              f.name.toLowerCase().contains(_searchQuery) ||
              f.email.toLowerCase().contains(_searchQuery),
        )
        .toList();
    final filteredGroups = _groups
        .where((g) => g.name.toLowerCase().contains(_searchQuery))
        .toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          _selectedIds.isEmpty
              ? 'Forward to'
              : '${_selectedIds.length} selected',
        ),
        actions: [
          if (_selectedIds.isNotEmpty)
            _sending
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: _handleForward,
                    tooltip: 'Send',
                  ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // ── Search ────────────────────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: TextField(
                    onChanged: (val) =>
                        setState(() => _searchQuery = val.toLowerCase()),
                    decoration: InputDecoration(
                      hintText: 'Search chats...',
                      prefixIcon: const Icon(
                        Icons.search,
                        color: AppColors.textSecondary,
                      ),
                      contentPadding: const EdgeInsets.symmetric(vertical: 0),
                    ),
                  ),
                ),

                // ── List ──────────────────────────────────────────────
                Expanded(
                  child: ListView(
                    children: [
                      if (filteredFriends.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Text(
                            'Friends',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        ...filteredFriends.map((friend) {
                          final isSelected = _selectedIds.contains(friend.uid);
                          return _ForwardTile(
                            name: friend.name,
                            subtitle: friend.email,
                            imageUrl: friend.profilePic,
                            isSelected: isSelected,
                            onTap: () => _toggleSelection(friend.uid, 'user'),
                          );
                        }),
                      ],
                      if (filteredGroups.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: Text(
                            'Groups',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        ...filteredGroups.map((group) {
                          final isSelected = _selectedIds.contains(group.id);
                          return _ForwardTile(
                            name: group.name,
                            subtitle: '${group.members.length} members',
                            imageUrl: group.image,
                            isSelected: isSelected,
                            isGroup: true,
                            onTap: () => _toggleSelection(group.id, 'group'),
                          );
                        }),
                      ],
                      if (filteredFriends.isEmpty && filteredGroups.isEmpty)
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(32),
                            child: Text(
                              'No chats found.',
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _ForwardTile extends StatelessWidget {
  final String name;
  final String subtitle;
  final String imageUrl;
  final bool isSelected;
  final bool isGroup;
  final VoidCallback onTap;

  const _ForwardTile({
    required this.name,
    required this.subtitle,
    required this.imageUrl,
    required this.isSelected,
    required this.onTap,
    this.isGroup = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      onTap: onTap,
      leading: CircleAvatar(
        radius: 24,
        backgroundColor: AppColors.primary.withValues(alpha: 0.15),
        backgroundImage: imageUrl.isNotEmpty
            ? CachedNetworkImageProvider(imageUrl)
            : null,
        child: imageUrl.isEmpty
            ? (isGroup
                  ? Icon(Icons.group, color: AppColors.primary)
                  : Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                    ))
            : null,
      ),
      title: Text(
        name,
        style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 15),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
      trailing: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: isSelected ? AppColors.primary : Colors.transparent,
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.divider,
            width: 2,
          ),
        ),
        child: isSelected
            ? const Icon(Icons.check, color: Colors.white, size: 16)
            : null,
      ),
    );
  }
}
