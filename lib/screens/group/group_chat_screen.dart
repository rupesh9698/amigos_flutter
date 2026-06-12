import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:path_provider/path_provider.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/group_model.dart';
import '../../models/message_model.dart';
import '../../services/encryption_service.dart';
import '../../services/firestore_service.dart';
import '../../services/notification_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/chat/chat_input_bar.dart';
import '../../widgets/chat/message_bubble.dart';
import 'package:flutter/services.dart';
import '../shared/forward_message_screen.dart';
import '../chat/starred_messages_screen.dart';
import '../call/outgoing_call_screen.dart';
import '../../models/call_model.dart';
import '../../services/call_service.dart';
import '../../services/permission_service.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:uuid/uuid.dart';
import '../../widgets/chat/media_upload_progress.dart';

class GroupChatScreen extends StatefulWidget {
  const GroupChatScreen({super.key});

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();
  final ScrollController _scrollController = ScrollController();

  late final String _currentUid;
  late final String _groupId;
  late final String _groupKey;

  bool _isInitialized = false;
  bool _isSending = false;

  bool _isUploadingMedia = false;
  double _mediaUploadProgress = -1;
  String _mediaUploadLabel = 'Uploading...';
  bool _isUploadingImage = false;

  String? _scrollToMessageId;

  // ── Reply state ─────────────────────────────────────────────────────────────
  MessageModel? _replyingToMessage;
  String? _replyingToName;

  // ── Star cache ───────────────────────────────────────────────────────────────
  final Map<String, bool> _starredCache = {};

  List<MessageModel> _cachedMessages = [];
  final Map<String, String> _senderNameCache = {};

  // ── Message selection ────────────────────────────────────────────────────
  final Set<String> _selectedMessageIds = {};
  bool get _isSelecting => _selectedMessageIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _currentUid = FirebaseAuth.instance.currentUser!.uid;
  }

  void _initGroup(String groupId) {
    _groupId = groupId;
    _groupKey = _firestoreService.getGroupEncryptionKey(groupId);
    NotificationService.instance.currentOpenChatId = groupId;

    NotificationService.instance.dismissChatNotification(
      fromUserId: groupId,
      type: 'groupMessage',
    );

    _firestoreService.markGroupAsRead(groupId: groupId, userId: _currentUid);
  }

  @override
  void dispose() {
    NotificationService.instance.currentOpenChatId = null;
    _scrollController.dispose();
    super.dispose();
  }

  void _toggleSelect(MessageModel message) {
    setState(() {
      if (_selectedMessageIds.contains(message.id)) {
        _selectedMessageIds.remove(message.id);
      } else {
        _selectedMessageIds.add(message.id);
      }
    });
  }

  void _clearSelection() => setState(() => _selectedMessageIds.clear());

  Future<void> _deleteSelectedMessages() async {
    for (final id in _selectedMessageIds) {
      await _firestoreService.deleteMessage(
        chatId: _groupId,
        messageId: id,
        isGroup: true,
      );
    }
    _clearSelection();
  }

  // ── Send text ─────────────────────────────────────────────────────────────
  Future<void> _sendText(String text) async {
    if (text.trim().isEmpty || _isSending) return;
    final group = await _firestoreService.getGroup(_groupId);
    if (group == null) return;

    final encrypted = EncryptionService.encrypt(text.trim(), _groupKey);

    String? replyContent;
    if (_replyingToMessage != null) {
      if (_replyingToMessage!.type == MessageType.text) {
        replyContent = _replyingToMessage!.content; // encrypted
      } else {
        replyContent = _replyingToMessage!.imageUrl; // URL for media
      }
    }

    await _firestoreService.sendGroupMessage(
      groupId: _groupId,
      senderId: _currentUid,
      memberIds: group.members,
      content: encrypted,
      type: MessageType.text,
      replyToId: _replyingToMessage?.id,
      replyToContent: replyContent,
      replyToSenderId: _replyingToMessage?.senderId,
      replyToType: _replyingToMessage?.type,
    );

    if (mounted) {
      setState(() {
        _replyingToMessage = null;
        _replyingToName = null;
      });
    }
  }

  // ── Send image ────────────────────────────────────────────────────────────
  // REPLACE _handleImageTap:
  Future<void> _handleImageTap() async {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Attachment',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Icon(Icons.camera_alt, color: Colors.white),
                ),
                title: const Text('Take a Photo or Video'),
                onTap: () {
                  Navigator.pop(context);
                  _showCameraOptions();
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.secondary,
                  child: Icon(Icons.photo_library, color: Colors.white),
                ),
                title: const Text('Choose from Gallery'),
                onTap: () {
                  Navigator.pop(context);
                  _pickFromGallery();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCameraOptions() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Camera',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Icon(Icons.photo_camera, color: Colors.white),
                ),
                title: const Text('Take a Photo'),
                onTap: () {
                  Navigator.pop(context);
                  _pickAndSendImage(ImageSource.camera);
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Colors.deepPurple,
                  child: Icon(Icons.videocam, color: Colors.white),
                ),
                title: const Text('Record a Video'),
                onTap: () {
                  Navigator.pop(context);
                  _pickAndSendVideo(ImageSource.camera);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickFromGallery() async {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Gallery',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.secondary,
                  child: Icon(Icons.image, color: Colors.white),
                ),
                title: const Text('Choose a Photo'),
                onTap: () {
                  Navigator.pop(context);
                  _pickAndSendImage(ImageSource.gallery);
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Colors.deepOrange,
                  child: Icon(Icons.video_library, color: Colors.white),
                ),
                title: const Text('Choose a Video'),
                onTap: () {
                  Navigator.pop(context);
                  _pickAndSendVideo(ImageSource.gallery);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickAndSendVideo(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickVideo(
        source: source,
        maxDuration: const Duration(minutes: 5),
      );
      if (picked == null) return;

      setState(() {
        _isUploadingMedia = true;
        _mediaUploadProgress = -1;
        _mediaUploadLabel = 'Compressing video...';
        _isUploadingImage = false;
      });

      final group = await _firestoreService.getGroup(_groupId);
      if (group == null) return;

      final thumbnailUrl = await _storageService.generateVideoThumbnail(
        videoPath: picked.path,
        chatId: _groupId,
      );

      if (mounted) {
        setState(() {
          _mediaUploadProgress = 0;
          _mediaUploadLabel = 'Uploading video...';
        });
      }

      final videoUrl = await _storageService.uploadChatVideo(
        videoFile: File(picked.path),
        chatId: _groupId,
        onProgress: (progress) {
          if (mounted) setState(() => _mediaUploadProgress = progress);
        },
      );

      await _firestoreService.sendGroupMessage(
        groupId: _groupId,
        senderId: _currentUid,
        memberIds: group.members,
        content: '[Video]',
        type: MessageType.video,
        imageUrl: videoUrl,
        thumbnailUrl: thumbnailUrl,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to send video: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingMedia = false;
          _mediaUploadProgress = -1;
        });
      }
    }
  }

  Future<void> _pickAndSendImage(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 90,
      );
      if (picked == null) return;

      final cropped = await ImageCropper().cropImage(
        sourcePath: picked.path,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Image',
            toolbarColor: AppColors.primary,
            toolbarWidgetColor: Colors.white,
            statusBarLight: true,
            activeControlsWidgetColor: AppColors.primary,
            cropStyle: CropStyle.rectangle,
            lockAspectRatio: false,
          ),
        ],
      );
      if (cropped == null) return;

      setState(() {
        _isUploadingMedia = true;
        _mediaUploadProgress = 0;
        _mediaUploadLabel = 'Uploading image...';
        _isUploadingImage = true;
      });

      final group = await _firestoreService.getGroup(_groupId);
      if (group == null) return;

      final ref = FirebaseStorage.instance.ref().child(
        'chat_images/$_groupId/${const Uuid().v4()}.jpg',
      );

      final uploadTask = ref.putFile(
        File(cropped.path),
        SettableMetadata(contentType: 'image/jpeg'),
      );

      uploadTask.snapshotEvents.listen((snap) {
        if (snap.totalBytes > 0 && mounted) {
          setState(
            () =>
                _mediaUploadProgress = snap.bytesTransferred / snap.totalBytes,
          );
        }
      });

      await uploadTask;
      final imageUrl = await ref.getDownloadURL();

      await _firestoreService.sendGroupMessage(
        groupId: _groupId,
        senderId: _currentUid,
        memberIds: group.members,
        content: '[Image]',
        type: MessageType.image,
        imageUrl: imageUrl,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to send image: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingMedia = false;
          _mediaUploadProgress = -1;
          _isUploadingImage = false;
        });
      }
    }
  }

  // ── Handle GIF/sticker from keyboard ─────────────────────────────────────
  Future<void> _handleKeyboardMedia(KeyboardInsertedContent data) async {
    if (data.data == null) return;
    setState(() => _isSending = true);
    try {
      final group = await _firestoreService.getGroup(_groupId);
      if (group == null) return;

      final tempDir = await getTemporaryDirectory();
      final ext = data.mimeType.contains('gif') ? 'gif' : 'png';
      final file = File(
        '${tempDir.path}/keyboard_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await file.writeAsBytes(data.data!);

      final isGif = ext == 'gif';
      final imageUrl = isGif
          ? await _storageService.uploadChatGif(gifFile: file, chatId: _groupId)
          : await _storageService.uploadChatImage(
              imageFile: file,
              chatId: _groupId,
            );

      await _firestoreService.sendGroupMessage(
        groupId: _groupId,
        senderId: _currentUid,
        memberIds: group.members,
        content: '[Image]',
        type: isGif ? MessageType.gif : MessageType.image,
        imageUrl: imageUrl,
      );
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<String> _getSenderName(String uid) async {
    if (_senderNameCache.containsKey(uid)) {
      return _senderNameCache[uid]!;
    }
    final user = await _firestoreService.getUser(uid);
    final name = user?.name ?? 'Unknown';
    _senderNameCache[uid] = name;
    return name;
  }

  Future<void> _loadStarredStatus(List<MessageModel> messages) async {
    for (final msg in messages) {
      if (!_starredCache.containsKey(msg.id)) {
        final starred = await _firestoreService.isMessageStarred(
          userId: _currentUid,
          messageId: msg.id,
        );
        if (mounted) {
          setState(() => _starredCache[msg.id] = starred);
        }
      }
    }
  }

  Future<void> _handleMediaUrl(String url) async {
    setState(() => _isSending = true);
    try {
      final group = await _firestoreService.getGroup(_groupId);
      if (group == null) return;

      final isGif =
          url.toLowerCase().endsWith('.gif') ||
          url.toLowerCase().contains('tenor.com') ||
          url.toLowerCase().contains('giphy.com') ||
          url.toLowerCase().contains('media.tenor') ||
          url.toLowerCase().contains('i.giphy');

      await _firestoreService.sendGroupMessage(
        groupId: _groupId,
        senderId: _currentUid,
        memberIds: group.members,
        content: '[Image]',
        type: isGif ? MessageType.gif : MessageType.image,
        imageUrl: url,
      );
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _startGroupCall(GroupModel group, CallType type) async {
    bool granted;
    if (type == CallType.video) {
      granted = await PermissionService.requestCameraAndMicPermission(context);
    } else {
      granted = await PermissionService.requestMicrophonePermission(context);
    }

    if (!granted || !mounted) return;

    try {
      final call = await CallService().initiateGroupCall(
        groupId: group.id,
        type: type,
      );
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => OutgoingCallScreen(
            call: call,
            groupName: group.name,
            groupImage: group.image,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not start call: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ModalRoute.of(context)?.settings.arguments as String?;

    if (groupId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Group Chat')),
        body: const Center(child: Text('Group not found.')),
      );
    }

    if (!_isInitialized) {
      _isInitialized = true;
      final args = ModalRoute.of(context)?.settings.arguments;
      String groupId;
      String? scrollToId;

      if (args is Map) {
        groupId = args['groupId'] as String;
        scrollToId = args['scrollToMessageId'] as String?;
      } else {
        groupId = args as String;
      }

      _initGroup(groupId);

      if (scrollToId != null) {
        _scrollToMessageId = scrollToId;
      }
    }

    return StreamBuilder<GroupModel?>(
      stream: _firestoreService.streamGroup(groupId),
      builder: (context, groupSnap) {
        final group = groupSnap.data;

        return PopScope(
          canPop: !_isSelecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _isSelecting) _clearSelection();
          },
          child: Scaffold(
            backgroundColor: const Color(0xFFF0EBF8),
            appBar: _buildAppBar(group),
            body: Stack(
              children: [
                Column(
                  children: [
                    Expanded(
                      child: StreamBuilder<List<MessageModel>>(
                        stream: _firestoreService.streamGroupMessages(groupId),
                        builder: (context, msgSnap) {
                          if (msgSnap.connectionState ==
                                  ConnectionState.waiting &&
                              !msgSnap.hasData) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }
                          final messages = msgSnap.data ?? [];
                          _cachedMessages = messages;
                          _loadStarredStatus(messages);
                          if (messages.isEmpty) {
                            return Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.lock_outline,
                                    size: 40,
                                    color: AppColors.textSecondary.withValues(
                                      alpha: 0.4,
                                    ),
                                  ),
                                  const SizedBox(height: 12),

                                  Text(
                                    'Messages are end-to-end encrypted.\nSay hello to ${group?.name ?? 'the group'}! 👋',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: AppColors.textSecondary.withValues(
                                        alpha: 0.7,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _firestoreService.markGroupAsRead(
                              groupId: groupId,
                              userId: _currentUid,
                            );
                          });

                          return ListView.builder(
                            controller: _scrollController,
                            reverse: true,
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            itemCount: messages.length,
                            itemBuilder: (context, index) {
                              final message = messages[index];
                              final isSent = message.senderId == _currentUid;
                              final isSelected = _selectedMessageIds.contains(
                                message.id,
                              );

                              bool showTime = index == 0;

                              if (!showTime && index > 0) {
                                final diff = messages[index - 1].timestamp
                                    .difference(message.timestamp)
                                    .abs();
                                showTime = diff.inMinutes >= 5;
                              }

                              return GestureDetector(
                                onLongPress: () => _toggleSelect(
                                  message,
                                ), // ← was checking type, now all
                                onTap: _isSelecting
                                    ? () => _toggleSelect(message)
                                    : null,
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  color: isSelected
                                      ? AppColors.primary.withValues(
                                          alpha: 0.15,
                                        )
                                      : Colors.transparent,
                                  child: Row(
                                    mainAxisAlignment: isSent
                                        ? MainAxisAlignment.end
                                        : MainAxisAlignment.start,

                                    children: [
                                      if (_isSelecting)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            left: 8,
                                          ),
                                          child: Icon(
                                            isSelected
                                                ? Icons.check_circle
                                                : Icons.radio_button_unchecked,
                                            color: isSelected
                                                ? AppColors.primary
                                                : AppColors.textSecondary,
                                            size: 20,
                                          ),
                                        ),

                                      Flexible(
                                        child: !isSent
                                            ? FutureBuilder<String>(
                                                future: _getSenderName(
                                                  message.senderId,
                                                ),
                                                builder: (context, nameSnap) {
                                                  return MessageBubble(
                                                    message: message,
                                                    isSent: isSent,
                                                    chatKey: _groupKey,
                                                    bubbleContext: context,
                                                    showTime: showTime,
                                                    showSenderName: true,
                                                    senderName:
                                                        nameSnap.data ?? '...',

                                                    isStarred:
                                                        _starredCache[message
                                                            .id] ??
                                                        false,

                                                    thumbnailUrl:
                                                        message.thumbnailUrl,
                                                  );
                                                },
                                              )
                                            : MessageBubble(
                                                message: message,
                                                isSent: isSent,
                                                chatKey: _groupKey,
                                                bubbleContext: context,
                                                showTime: showTime,
                                                showSenderName: false,
                                                isStarred:
                                                    _starredCache[message.id] ??
                                                    false,
                                                thumbnailUrl:
                                                    message.thumbnailUrl,
                                              ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),

                    if (_isSending)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              'Sending...',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    ChatInputBar(
                      onSendText: _sendText,
                      onImageTap: _handleImageTap,
                      isEnabled: !_isSending,
                      chatKey: _groupKey,
                      onKeyboardMediaInserted: _handleKeyboardMedia,
                      onMediaUrlDetected: _handleMediaUrl,
                      replyMessage: _replyingToMessage,
                      replyToName: _replyingToName,
                      onCancelReply: () => setState(() {
                        _replyingToMessage = null;
                        _replyingToName = null;
                      }),
                    ),
                  ],
                ),
                if (_isUploadingMedia)
                  MediaUploadProgressOverlay(
                    progress: _mediaUploadProgress,
                    label: _mediaUploadLabel,
                    isImage: _isUploadingImage,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _buildAppBar(GroupModel? group) {
    if (_isSelecting) {
      final selectedMessages = _cachedMessages
          .where((m) => _selectedMessageIds.contains(m.id))
          .toList();
      final allOwn = selectedMessages.every((m) => m.senderId == _currentUid);
      final singleText =
          selectedMessages.length == 1 &&
          selectedMessages.first.type == MessageType.text;
      final canReply = selectedMessages.length == 1;
      final singleSelected = selectedMessages.length == 1;
      final isStarred = singleSelected
          ? (_starredCache[selectedMessages.first.id] ?? false)
          : false;

      return AppBar(
        backgroundColor: AppColors.primaryDark,
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: _clearSelection,
        ),
        title: Text('${_selectedMessageIds.length} selected'),
        actions: [
          // Copy — single text only
          if (singleText)
            IconButton(
              icon: const Icon(Icons.copy),
              tooltip: 'Copy',
              onPressed: () {
                final decrypted = EncryptionService.decrypt(
                  selectedMessages.first.content,
                  _groupKey,
                );
                Clipboard.setData(ClipboardData(text: decrypted));
                _clearSelection();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: const Text('Message copied'),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    margin: const EdgeInsets.all(12),
                    duration: const Duration(seconds: 1),
                  ),
                );
              },
            ),

          // Reply
          if (canReply)
            IconButton(
              icon: const Icon(Icons.reply),
              tooltip: 'Reply',
              onPressed: () async {
                final msg = selectedMessages.first;
                final sender = msg.senderId == _currentUid
                    ? 'You'
                    : (await _firestoreService.getUser(msg.senderId))?.name ??
                          'Unknown';
                setState(() {
                  _replyingToMessage = msg;
                  _replyingToName = sender;
                });
                _clearSelection();
              },
            ),

          // Forward
          IconButton(
            icon: const Icon(Icons.forward),
            tooltip: 'Forward',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ForwardMessageScreen(
                    messages: selectedMessages,
                    sourceChatKey: _groupKey,
                  ),
                ),
              );
              _clearSelection();
            },
          ),

          // Star / Unstar — single message
          if (singleSelected)
            IconButton(
              icon: Icon(
                isStarred ? Icons.star : Icons.star_border,
                color: isStarred ? Colors.amber : Colors.white,
              ),
              tooltip: isStarred ? 'Unstar' : 'Star',
              onPressed: () async {
                final msg = selectedMessages.first;
                if (isStarred) {
                  await _firestoreService.unstarMessage(
                    userId: _currentUid,
                    messageId: msg.id,
                  );
                  setState(() => _starredCache[msg.id] = false);
                } else {
                  await _firestoreService.starMessage(
                    userId: _currentUid,
                    message: msg,
                    chatId: _groupId,
                    isGroup: true,
                    chatName: group?.name ?? 'Group',
                  );
                  setState(() => _starredCache[msg.id] = true);
                }
                _clearSelection();
              },
            ),

          // Delete — own messages only
          if (allOwn)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete',
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Delete Messages'),
                    content: const Text('Delete selected messages?'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text(
                          'Delete',
                          style: TextStyle(color: AppColors.error),
                        ),
                      ),
                    ],
                  ),
                );
                if (confirm == true) await _deleteSelectedMessages();
              },
            ),
        ],
      );
    }

    // ── Normal AppBar ──────────────────────────────────────────────────────────
    return AppBar(
      titleSpacing: 0,
      title: GestureDetector(
        onTap: group == null
            ? null
            : () => Navigator.pushNamed(
                context,
                AppRoutes.groupInfo,
                arguments: group.id,
              ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppColors.primary.withValues(alpha: 0.2),
              backgroundImage: (group?.image.isNotEmpty ?? false)
                  ? CachedNetworkImageProvider(group!.image)
                  : null,
              child: (group?.image.isEmpty ?? true)
                  ? Text(
                      group?.name.isNotEmpty == true
                          ? group!.name[0].toUpperCase()
                          : '?',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    )
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    group?.name ?? 'Loading...',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    group == null ? '' : '${group.members.length} members',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (group != null) ...[
          IconButton(
            icon: const Icon(Icons.call, color: Colors.white),
            onPressed: () => _startGroupCall(group, CallType.voice),
            tooltip: 'Voice Call',
          ),
          IconButton(
            icon: const Icon(Icons.videocam, color: Colors.white),
            onPressed: () => _startGroupCall(group, CallType.video),
            tooltip: 'Video Call',
          ),
        ],
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert, color: Colors.white),
          onSelected: (value) {
            if (value == 'starred') {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const StarredMessagesScreen(),
                ),
              );
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'starred',
              child: Row(
                children: [
                  Icon(Icons.star_outline, color: AppColors.textSecondary),
                  SizedBox(width: 12),
                  Text('Starred Messages'),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
