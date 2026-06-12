import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:video_player/video_player.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:uuid/uuid.dart';
import '../../config/app_colors.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/custom_button.dart';

class AddPostScreen extends StatefulWidget {
  const AddPostScreen({super.key});

  @override
  State<AddPostScreen> createState() => _AddPostScreenState();
}

class _AddPostScreenState extends State<AddPostScreen> {
  final _descriptionController = TextEditingController();
  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();
  final Uuid _uuid = const Uuid();

  File? _selectedFile;
  bool _isVideo = false;
  VideoPlayerController? _videoController;
  bool _isLoading = false;
  double _uploadProgress = -1;
  String _uploadLabel = '';

  @override
  void dispose() {
    _descriptionController.dispose();
    _videoController?.dispose();
    super.dispose();
  }

  // ── Pick Image ────────────────────────────────────────────────────────────
  Future<void> _pickImage(ImageSource source) async {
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
        aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Image',
            toolbarColor: AppColors.primary,
            toolbarWidgetColor: Colors.white,
            statusBarLight: true,
            activeControlsWidgetColor: AppColors.primary,
            cropStyle: CropStyle.rectangle,
            lockAspectRatio: true,
          ),
        ],
      );

      if (cropped != null) {
        _videoController?.dispose();
        _videoController = null;
        setState(() {
          _selectedFile = File(cropped.path);
          _isVideo = false;
        });
      }
    } catch (e) {
      _showSnack('Failed to pick image.');
    }
  }

  // ── Pick Video ────────────────────────────────────────────────────────────
  Future<void> _pickVideo(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickVideo(
        source: source,
        maxDuration: const Duration(minutes: 10),
      );
      if (picked == null) return;

      final file = File(picked.path);
      _videoController?.dispose();
      _videoController = VideoPlayerController.file(file);
      await _videoController!.initialize();
      _videoController!.setLooping(true);
      _videoController!.play();

      setState(() {
        _selectedFile = file;
        _isVideo = true;
      });
    } catch (e) {
      _showSnack('Failed to pick video.');
    }
  }

  void _showMediaSourceSheet() {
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
                'Add to Post',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Icon(Icons.camera_alt, color: Colors.white),
                ),
                title: const Text('Take a Photo'),
                onTap: () {
                  Navigator.pop(context);
                  _pickImage(ImageSource.camera);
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
                  _pickVideo(ImageSource.camera);
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.secondary,
                  child: Icon(Icons.image, color: Colors.white),
                ),
                title: const Text('Choose Photo from Gallery'),
                onTap: () {
                  Navigator.pop(context);
                  _pickImage(ImageSource.gallery);
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Colors.deepOrange,
                  child: Icon(Icons.video_library, color: Colors.white),
                ),
                title: const Text('Choose Video from Gallery'),
                onTap: () {
                  Navigator.pop(context);
                  _pickVideo(ImageSource.gallery);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Upload & Post ─────────────────────────────────────────────────────────
  Future<void> _handlePost() async {
    if (_selectedFile == null) {
      _showSnack('Please select a photo or video.');
      return;
    }

    setState(() {
      _isLoading = true;
      _uploadProgress = -1;
      _uploadLabel = _isVideo ? 'Compressing video...' : 'Uploading...';
    });

    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      String mediaUrl = '';
      String? thumbnailUrl;

      if (_isVideo) {
        // Generate thumbnail
        thumbnailUrl = await _storageService.generateVideoThumbnail(
          videoPath: _selectedFile!.path,
          chatId: 'posts_$uid',
        );

        setState(() {
          _uploadProgress = 0;
          _uploadLabel = 'Uploading video...';
        });

        // Upload video with progress
        mediaUrl = await _storageService.uploadChatVideo(
          videoFile: _selectedFile!,
          chatId: 'posts_$uid',
          onProgress: (p) {
            if (mounted) setState(() => _uploadProgress = p);
          },
        );
      } else {
        setState(() {
          _uploadProgress = 0;
          _uploadLabel = 'Uploading image...';
        });

        // Upload image
        final ref = FirebaseStorage.instance.ref().child(
          'post_images/$uid/${_uuid.v4()}.jpg',
        );
        final task = ref.putFile(
          _selectedFile!,
          SettableMetadata(contentType: 'image/jpeg'),
        );
        task.snapshotEvents.listen((snap) {
          if (snap.totalBytes > 0 && mounted) {
            setState(
              () => _uploadProgress = snap.bytesTransferred / snap.totalBytes,
            );
          }
        });
        await task;
        mediaUrl = await ref.getDownloadURL();
      }

      await _firestoreService.createPost(
        userId: uid,
        imageUrl: mediaUrl,
        description: _descriptionController.text,
        isVideo: _isVideo,
        thumbnailUrl: thumbnailUrl,
      );

      if (!mounted) return;
      _showSnack('Post shared successfully!');
      Navigator.pop(context);
    } catch (e) {
      _showSnack('Failed to share post. Please try again.');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _uploadProgress = -1;
        });
      }
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('New Post'),
        actions: [
          TextButton(
            onPressed: _isLoading ? null : _handlePost,
            child: _isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    'Share',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
          ),
        ],
      ),
      body: Stack(
        children: [
          SingleChildScrollView(
            child: Column(
              children: [
                GestureDetector(
                  onTap: _showMediaSourceSheet,
                  child: _selectedFile == null
                      ? Container(
                          width: double.infinity,
                          height: MediaQuery.of(context).size.width,
                          color: Colors.black,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 72,
                                color: Colors.white.withValues(alpha: 0.6),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Tap to add photo or video',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.6),
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Required',
                                style: TextStyle(
                                  color: AppColors.error.withValues(alpha: 0.8),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        )
                      : _isVideo
                      ? Container(
                          width: double.infinity,
                          color: Colors.black,
                          child: _videoController?.value.isInitialized == true
                              ? AspectRatio(
                                  aspectRatio:
                                      _videoController!.value.aspectRatio,
                                  child: VideoPlayer(_videoController!),
                                )
                              : const SizedBox(
                                  height: 200,
                                  child: Center(
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                        )
                      : SizedBox(
                          width: double.infinity,
                          height: MediaQuery.of(context).size.width,
                          child: Image.file(_selectedFile!, fit: BoxFit.cover),
                        ),
                ),

                if (_selectedFile != null) ...[
                  TextButton.icon(
                    onPressed: _showMediaSourceSheet,
                    icon: const Icon(Icons.edit, size: 16),
                    label: const Text('Change'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primary,
                    ),
                  ),
                ],

                // ── Caption ───────────────────────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: TextField(
                    controller: _descriptionController,
                    maxLines: 4,
                    maxLength: 500,
                    decoration: InputDecoration(
                      hintText: 'Write a caption... (optional)',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppColors.divider),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: AppColors.primary,
                          width: 2,
                        ),
                      ),
                      filled: true,
                      fillColor: Colors.white,
                    ),
                  ),
                ),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: CustomButton(
                    text: 'Share Post',
                    isLoading: _isLoading,
                    onPressed: _handlePost,
                  ),
                ),
                const SizedBox(height: 32),
              ],
            ),
          ),

          // ── Upload Progress Overlay ───────────────────────────────────
          if (_isLoading)
            Container(
              color: Colors.black.withValues(alpha: 0.4),
              child: Center(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 48),
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isVideo ? Icons.videocam : Icons.image,
                        color: AppColors.primary,
                        size: 36,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _uploadLabel,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (_uploadProgress >= 0) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: _uploadProgress,
                            minHeight: 6,
                            backgroundColor: AppColors.divider.withValues(
                              alpha: 0.5,
                            ),
                            valueColor: const AlwaysStoppedAnimation(
                              AppColors.primary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${(_uploadProgress * 100).toStringAsFixed(0)}%',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ] else
                        const CircularProgressIndicator(
                          color: AppColors.primary,
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
