import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import '../../config/app_colors.dart';
import '../../models/story_model.dart';
import '../../services/story_service.dart';

class AddStoryScreen extends StatefulWidget {
  const AddStoryScreen({super.key});

  @override
  State<AddStoryScreen> createState() => _AddStoryScreenState();
}

class _AddStoryScreenState extends State<AddStoryScreen> {
  final ImagePicker _picker = ImagePicker();
  final StoryService _storyService = StoryService();

  File? _selectedFile;
  bool _isVideo = false;
  VideoPlayerController? _videoController;
  bool _isUploading = false;
  double _uploadProgress = -1;
  String _uploadLabel = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _showPickerSheet());
  }

  @override
  void dispose() {
    _videoController?.pause();
    _videoController?.dispose();
    _videoController = null;
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        maxWidth: 1080,
        maxHeight: 1920,
        imageQuality: 90,
      );

      if (picked == null) {
        if (_selectedFile == null) {
          if (mounted) Navigator.pop(context);
        } else {
          // Resume existing video preview
          if (_isVideo) _videoController?.play();
        }
        return;
      }

      setState(() {
        _selectedFile = File(picked.path);
        _isVideo = false;
      });
    } catch (_) {
      _showSnack('Failed to pick image.');
      if (mounted) Navigator.pop(context);
    }
  }

  Future<void> _pickVideo(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickVideo(
        source: source,
        maxDuration: const Duration(seconds: 30),
      );

      if (picked == null) {
        if (_selectedFile == null) {
          if (mounted) Navigator.pop(context);
        } else {
          if (_isVideo) _videoController?.play();
        }
        return;
      }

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
    } catch (_) {
      _showSnack('Failed to pick video.');
      if (mounted) Navigator.pop(context);
    }
  }

  void _showPickerSheet() {
    _videoController?.pause();
    showModalBottomSheet(
      context: context,
      isDismissible: true,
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
                'Add to Your Story',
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
                title: const Text('Choose Video from Gallery (max 30s)'),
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

  Future<void> _handleShare() async {
    if (_selectedFile == null) return;

    setState(() {
      _isUploading = true;
      _uploadProgress = -1;
      _uploadLabel = _isVideo ? 'Preparing video...' : 'Uploading image...';
    });

    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      int duration = 5;
      if (_isVideo && _videoController != null) {
        duration = _videoController!.value.duration.inSeconds.clamp(1, 15);
      }

      final urls = await _storyService.uploadStoryMedia(
        file: _selectedFile!,
        userId: uid,
        isVideo: _isVideo,
        onCompressing: () {
          if (mounted) {
            setState(() {
              _uploadProgress = -1;
              _uploadLabel = 'Compressing video...';
            });
          }
        },
        onProgress: (p) {
          if (mounted) {
            setState(() {
              _uploadProgress = p;
              _uploadLabel = _isVideo ? 'Uploading video...' : 'Uploading image...';
            });
          }
        },
      );

      await _storyService.addStory(
        userId: uid,
        mediaUrl: urls['mediaUrl']!,
        thumbnailUrl: urls['thumbnailUrl'],
        mediaType: _isVideo ? StoryMediaType.video : StoryMediaType.image,
        duration: duration,
      );

      if (!mounted) return;
      _showSnack('Story shared!');
      Navigator.pop(context);
    } catch (e) {
      _showSnack('Failed to share story: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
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
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // ── Media preview ──────────────────────────────────────────────
          if (_selectedFile != null)
            _isVideo && _videoController?.value.isInitialized == true
                ? Center(
                    child: AspectRatio(
                      aspectRatio: _videoController!.value.aspectRatio,
                      child: VideoPlayer(_videoController!),
                    ),
                  )
                : Image.file(_selectedFile!, fit: BoxFit.contain)
          else
            const Center(child: CircularProgressIndicator(color: Colors.white)),

          // ── Top controls ───────────────────────────────────────────────
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            left: 8,
            right: 8,
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white, size: 28),
                  onPressed: () => Navigator.pop(context),
                  style: IconButton.styleFrom(backgroundColor: Colors.black38),
                ),
                const Spacer(),
                if (_selectedFile != null)
                  IconButton(
                    icon: const Icon(Icons.photo_library, color: Colors.white),
                    onPressed: _showPickerSheet,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black38,
                    ),
                    tooltip: 'Change media',
                  ),
              ],
            ),
          ),

          // ── Share button ───────────────────────────────────────────────
          if (_selectedFile != null && !_isUploading)
            Positioned(
              bottom: MediaQuery.of(context).padding.bottom + 24,
              right: 24,
              child: GestureDetector(
                onTap: _handleShare,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFE040FB), Color(0xFFFF6D00)],
                    ),
                    borderRadius: BorderRadius.circular(30),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.purple.withValues(alpha: 0.4),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Share Story',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      SizedBox(width: 8),
                      Icon(Icons.send, color: Colors.white, size: 20),
                    ],
                  ),
                ),
              ),
            ),

          // ── Upload overlay ─────────────────────────────────────────────
          if (_isUploading)
            Container(
              color: Colors.black.withValues(alpha: 0.6),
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
                      Text(
                        _uploadLabel.isEmpty ? 'Sharing Story...' : _uploadLabel,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                      const SizedBox(height: 16),
                      if (_uploadProgress >= 0) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: _uploadProgress,
                            minHeight: 6,
                            backgroundColor: AppColors.divider,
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
