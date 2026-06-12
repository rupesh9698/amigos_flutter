import 'dart:io';
import 'package:amigos/widgets/chat/media_upload_progress.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../../services/encryption_service.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/chat/chat_input_bar.dart';
import '../../widgets/chat/message_bubble.dart';
import 'package:path_provider/path_provider.dart';
import '../../services/notification_service.dart';
import 'package:flutter/services.dart';
import '../shared/forward_message_screen.dart';
import 'starred_messages_screen.dart';
import '../call/outgoing_call_screen.dart';
import '../../models/call_model.dart';
import '../../services/call_service.dart';
import '../../services/permission_service.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:uuid/uuid.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();
  final ScrollController _scrollController = ScrollController();
  final Set<String> _selectedMessageIds = {};
  bool get _isSelectingMessages => _selectedMessageIds.isNotEmpty;
  List<MessageModel> _cachedMessages = [];

  late final String _currentUid;
  late final String _otherUid;
  late final String _chatId;
  late final String _chatKey;

  bool _isSending = false;

  bool _isUploadingMedia = false;
  double _mediaUploadProgress = -1;
  String _mediaUploadLabel = 'Uploading...';
  bool _isUploadingImage = false;

  String? _scrollToMessageId;
  final Map<String, GlobalKey> _messageKeys = {};

  // ── Reply state ─────────────────────────────────────────────────────────────
  MessageModel? _replyingToMessage;
  String? _replyingToName;

  // ── Star cache ───────────────────────────────────────────────────────────────
  final Map<String, bool> _starredCache = {};

  @override
  void initState() {
    super.initState();
    _currentUid = FirebaseAuth.instance.currentUser!.uid;
  }

  // Called after first build when we have route args
  void _initChat(String otherUid) {
    _otherUid = otherUid;
    _chatId = _firestoreService.getChatId(_currentUid, otherUid);
    _chatKey = EncryptionService.deriveChatKey(_currentUid, otherUid);
    NotificationService.instance.currentOpenChatId = _chatId;

    // Dismiss any notification from this user
    NotificationService.instance.dismissChatNotification(
      fromUserId: otherUid,
      type: 'message',
    );

    _firestoreService.markChatAsRead(chatId: _chatId, userId: _currentUid);
  }

  void _toggleMessageSelect(MessageModel message) {
    setState(() {
      if (_selectedMessageIds.contains(message.id)) {
        _selectedMessageIds.remove(message.id);
      } else {
        _selectedMessageIds.add(message.id);
      }
    });
  }

  void _clearMessageSelection() {
    setState(() => _selectedMessageIds.clear());
  }

  // ─── Send text message ────────────────────────────────────────────────────
  Future<void> _sendText(String text) async {
    if (text.trim().isEmpty || _isSending) return;

    final encrypted = EncryptionService.encrypt(text.trim(), _chatKey);

    // For media replies, store the imageUrl (not encrypted content)
    String? replyContent;
    if (_replyingToMessage != null) {
      if (_replyingToMessage!.type == MessageType.text) {
        replyContent = _replyingToMessage!.content; // encrypted
      } else {
        replyContent = _replyingToMessage!.imageUrl; // URL for media
      }
    }

    await _firestoreService.sendMessage(
      chatId: _chatId,
      senderId: _currentUid,
      receiverId: _otherUid,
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

  // ─── Send image message ───────────────────────────────────────────────────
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

      // Show compression phase
      setState(() {
        _isUploadingMedia = true;
        _mediaUploadProgress = -1;
        _mediaUploadLabel = 'Compressing video...';
        _isUploadingImage = false;
      });

      final thumbnailUrl = await _storageService.generateVideoThumbnail(
        videoPath: picked.path,
        chatId: _chatId,
      );

      // Switch to upload phase
      if (mounted) {
        setState(() {
          _mediaUploadProgress = 0;
          _mediaUploadLabel = 'Uploading video...';
        });
      }

      final videoUrl = await _storageService.uploadChatVideo(
        videoFile: File(picked.path),
        chatId: _chatId,
        onProgress: (progress) {
          if (mounted) setState(() => _mediaUploadProgress = progress);
        },
      );

      await _firestoreService.sendMessage(
        chatId: _chatId,
        senderId: _currentUid,
        receiverId: _otherUid,
        content: '[Video]',
        type: MessageType.video,
        imageUrl: videoUrl,
        thumbnailUrl: thumbnailUrl,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to send video: $e'),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            margin: const EdgeInsets.all(12),
          ),
        );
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

  Future<void> _handleKeyboardMedia(KeyboardInsertedContent data) async {
    if (data.data == null) return;
    setState(() => _isSending = true);
    try {
      // Save bytes to temp file then upload
      final tempDir = await getTemporaryDirectory();
      final ext = data.mimeType.contains('gif') ? 'gif' : 'png';
      final file = File(
        '${tempDir.path}/keyboard_media_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await file.writeAsBytes(data.data!);

      final isGif = data.mimeType.contains('gif');
      final imageUrl = isGif
          ? await _storageService.uploadChatGif(gifFile: file, chatId: _chatId)
          : await _storageService.uploadChatImage(
              imageFile: file,
              chatId: _chatId,
            );

      await _firestoreService.sendMessage(
        chatId: _chatId,
        senderId: _currentUid,
        receiverId: _otherUid,
        content: '[Image]',
        type: isGif ? MessageType.gif : MessageType.image,
        imageUrl: imageUrl,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to send media from keyboard')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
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

      // Show upload progress overlay
      setState(() {
        _isUploadingMedia = true;
        _mediaUploadProgress = 0;
        _mediaUploadLabel = 'Uploading image...';
        _isUploadingImage = true;
      });

      final ref = FirebaseStorage.instance.ref().child(
        'chat_images/$_chatId/${const Uuid().v4()}.jpg',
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

      await _firestoreService.sendMessage(
        chatId: _chatId,
        senderId: _currentUid,
        receiverId: _otherUid,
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

  Future<void> _deleteSelectedMessages() async {
    for (final id in _selectedMessageIds) {
      await _firestoreService.deleteMessage(
        chatId: _chatId,
        messageId: id,
        isGroup: false,
      );
    }
    _clearMessageSelection();
  }

  Future<void> _handleMediaUrl(String url) async {
    setState(() => _isSending = true);
    try {
      final isGif =
          url.toLowerCase().endsWith('.gif') ||
          url.toLowerCase().contains('tenor.com') ||
          url.toLowerCase().contains('giphy.com') ||
          url.toLowerCase().contains('media.tenor') ||
          url.toLowerCase().contains('i.giphy');

      await _firestoreService.sendMessage(
        chatId: _chatId,
        senderId: _currentUid,
        receiverId: _otherUid,
        content: '[Image]',
        type: isGif ? MessageType.gif : MessageType.image,
        imageUrl: url, // use the URL directly — no need to re-upload
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Failed to send media.')));
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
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

  Future<void> _startCall(UserModel user, CallType type) async {
    // Request permissions before starting
    bool granted;
    if (type == CallType.video) {
      granted = await PermissionService.requestCameraAndMicPermission(context);
    } else {
      granted = await PermissionService.requestMicrophonePermission(context);
    }

    if (!granted) return;
    if (!mounted) return;

    try {
      final call = await CallService().initiateCall(
        receiverId: user.uid,
        type: type,
      );
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => OutgoingCallScreen(call: call, receiver: user),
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
  void dispose() {
    NotificationService.instance.currentOpenChatId = null;
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final otherUid = ModalRoute.of(context)?.settings.arguments as String?;

    if (otherUid == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Chat')),
        body: const Center(child: Text('User not found.')),
      );
    }

    // Init once using a flag
    if (!_isInitialized) {
      _isInitialized = true;
      final args = ModalRoute.of(context)?.settings.arguments;
      String otherUid;
      String? scrollToId;

      if (args is Map) {
        otherUid = args['otherUid'] as String;
        scrollToId = args['scrollToMessageId'] as String?;
      } else {
        // Plain String argument (from chat list tap)
        otherUid = args as String;
      }

      _initChat(otherUid);

      if (scrollToId != null) {
        _scrollToMessageId = scrollToId;
        // Will scroll when the message key is built
      }
    }

    return PopScope(
      canPop: !_isSelectingMessages,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isSelectingMessages) {
          _clearMessageSelection();
        }
      },
      child: StreamBuilder<UserModel?>(
        stream: _firestoreService.streamUser(otherUid),
        builder: (context, userSnap) {
          final otherUser = userSnap.data;

          return Scaffold(
            backgroundColor: const Color(0xFFF0EBF8),
            appBar: _buildAppBar(otherUser),
            body: Stack(
              children: [
                Column(
                  children: [
                    // ── Messages List ────────────────────────────────────────────
                    Expanded(
                      child: StreamBuilder<List<MessageModel>>(
                        stream: _firestoreService.streamMessages(_chatId),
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
                                    'Messages are end-to-end encrypted.\nSay hello to ${otherUser?.name ?? 'your friend'}! 👋',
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

                          // Mark as read when new messages arrive
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _firestoreService.markChatAsRead(
                              chatId: _chatId,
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
                              final isHighlighted =
                                  _scrollToMessageId == message.id;
                              final messageKey = _messageKeys.putIfAbsent(
                                message.id,
                                () => GlobalKey(),
                              );

                              const bool showTime = true;

                              // When the highlighted message is built, scroll to it
                              if (isHighlighted) {
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (_scrollController.hasClients) {
                                    // Scroll to approximate position
                                    final totalItems = messages.length;
                                    final itemIndex = messages.indexWhere(
                                      (m) => m.id == _scrollToMessageId,
                                    );
                                    if (itemIndex >= 0) {
                                      // ListView is reversed, so index from bottom
                                      final reversedIndex =
                                          totalItems - 1 - itemIndex;
                                      _scrollController.animateTo(
                                        reversedIndex *
                                            80.0, // approximate item height
                                        duration: const Duration(
                                          milliseconds: 500,
                                        ),
                                        curve: Curves.easeOut,
                                      );
                                      // Clear highlight after 2 seconds
                                      Future.delayed(
                                        const Duration(seconds: 2),
                                        () {
                                          if (mounted) {
                                            setState(
                                              () => _scrollToMessageId = null,
                                            );
                                          }
                                        },
                                      );
                                    }
                                  }
                                });
                              }

                              if (_scrollToMessageId == message.id) {
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  final ctx = messageKey.currentContext;
                                  if (ctx != null) {
                                    Scrollable.ensureVisible(
                                      ctx,
                                      duration: const Duration(
                                        milliseconds: 600,
                                      ),
                                      curve: Curves.easeOut,
                                      alignment: 0.5,
                                    );
                                    Future.delayed(
                                      const Duration(seconds: 2),
                                      () {
                                        if (mounted) {
                                          setState(
                                            () => _scrollToMessageId = null,
                                          );
                                        }
                                      },
                                    );
                                  }
                                });
                              }

                              return AnimatedContainer(
                                key: messageKey,
                                duration: const Duration(milliseconds: 300),
                                color: (_scrollToMessageId == message.id)
                                    ? AppColors.primary.withValues(alpha: 0.18)
                                    : Colors.transparent,
                                child: GestureDetector(
                                  onLongPress: () =>
                                      _toggleMessageSelect(message),
                                  onTap: _isSelectingMessages
                                      ? () => _toggleMessageSelect(message)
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
                                        // Selection checkmark
                                        if (_isSelectingMessages)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              left: 8,
                                            ),
                                            child: Icon(
                                              isSelected
                                                  ? Icons.check_circle
                                                  : Icons
                                                        .radio_button_unchecked,
                                              color: isSelected
                                                  ? AppColors.primary
                                                  : AppColors.textSecondary,
                                              size: 20,
                                            ),
                                          ),
                                        Flexible(
                                          child: MessageBubble(
                                            message: message,
                                            isSent: isSent,
                                            chatKey: _chatKey,
                                            bubbleContext: context,
                                            showTime: showTime,
                                            isStarred:
                                                _starredCache[message.id] ??
                                                false,
                                            thumbnailUrl: message.thumbnailUrl,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),

                    // ── Sending indicator ─────────────────────────────────────────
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

                    // ── Input Bar ────────────────────────────────────────────────
                    ChatInputBar(
                      onSendText: _sendText,
                      onImageTap: _handleImageTap,
                      isEnabled: !_isSending && !_isUploadingMedia,
                      chatKey: _chatKey,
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
          );
        },
      ),
    );
  }

  bool _isInitialized = false;

  PreferredSizeWidget _buildAppBar(UserModel? user) {
    if (_isSelectingMessages) {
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
          onPressed: _clearMessageSelection,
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
                  _chatKey,
                );
                Clipboard.setData(ClipboardData(text: decrypted));
                _clearMessageSelection();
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
                _clearMessageSelection();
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
                    sourceChatKey: _chatKey,
                  ),
                ),
              );
              _clearMessageSelection();
            },
          ),

          // Star / Unstar — single message only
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
                  final otherUser = await _firestoreService.getUser(_otherUid);
                  await _firestoreService.starMessage(
                    userId: _currentUid,
                    message: msg,
                    chatId: _chatId,
                    isGroup: false,
                    chatName: otherUser?.name ?? 'Chat',
                  );
                  setState(() => _starredCache[msg.id] = true);
                }
                _clearMessageSelection();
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
                    content: Text(
                      'Delete ${_selectedMessageIds.length} message${_selectedMessageIds.length > 1 ? 's' : ''}?',
                    ),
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
        onTap: user == null
            ? null
            : () => Navigator.pushNamed(
                context,
                AppRoutes.otherUserProfile,
                arguments: user.uid,
              ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppColors.primary.withValues(alpha: 0.2),
              backgroundImage: (user?.profilePic.isNotEmpty ?? false)
                  ? CachedNetworkImageProvider(user!.profilePic)
                  : null,
              child: (user?.profilePic.isEmpty ?? true)
                  ? Text(
                      user?.name.isNotEmpty == true
                          ? user!.name[0].toUpperCase()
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
                    user?.name ?? 'Loading...',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    user == null
                        ? ''
                        : user.online
                        ? 'Online'
                        : 'Offline',
                    style: TextStyle(
                      fontSize: 12,
                      color: user?.online == true
                          ? const Color(0xFFB9F6CA)
                          : Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (user != null) ...[
          IconButton(
            icon: const Icon(Icons.call, color: Colors.white),
            onPressed: () => _startCall(user, CallType.voice),
            tooltip: 'Voice Call',
          ),
          IconButton(
            icon: const Icon(Icons.videocam, color: Colors.white),
            onPressed: () => _startCall(user, CallType.video),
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
