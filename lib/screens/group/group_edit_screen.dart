import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/group_model.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/custom_button.dart';
import '../../widgets/common/custom_text_field.dart';

class GroupEditScreen extends StatefulWidget {
  const GroupEditScreen({super.key});

  @override
  State<GroupEditScreen> createState() => _GroupEditScreenState();
}

class _GroupEditScreenState extends State<GroupEditScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();

  late TextEditingController _nameController;
  late TextEditingController _descController;

  File? _newImage;
  bool _isLoading = false;
  bool _initialized = false;
  late GroupModel _group;

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    super.dispose();
  }

  void _initialize(GroupModel group) {
    if (_initialized) return;
    _initialized = true;
    _group = group;
    _nameController = TextEditingController(text: group.name);
    _descController = TextEditingController(text: group.description);
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 90,
      );
      if (picked == null) return;

      final cropped = await ImageCropper().cropImage(
        sourcePath: picked.path,
        aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Group Photo',
            toolbarColor: AppColors.primary,
            toolbarWidgetColor: Colors.white,
            statusBarColor: AppColors.primaryDark,
            activeControlsWidgetColor: AppColors.primary,
            cropStyle: CropStyle.circle,
            lockAspectRatio: true,
          ),
        ],
      );

      if (cropped != null) {
        setState(() => _newImage = File(cropped.path));
      }
    } catch (e) {
      _showSnack('Failed to pick image.');
    }
  }

  void _showImageSourceSheet() {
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
                'Change Group Photo',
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
                  backgroundColor: AppColors.secondary,
                  child: Icon(Icons.photo_library, color: Colors.white),
                ),
                title: const Text('Choose from Gallery'),
                onTap: () {
                  Navigator.pop(context);
                  _pickImage(ImageSource.gallery);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleSave() async {
    if (_nameController.text.trim().isEmpty) {
      _showSnack('Group name cannot be empty.');
      return;
    }

    setState(() => _isLoading = true);

    try {
      String? newImageUrl;

      if (_newImage != null) {
        // Delete old image if exists
        if (_group.image.isNotEmpty) {
          await _storageService.deleteFileByUrl(_group.image);
        }
        newImageUrl = await _storageService.uploadGroupPicture(
          imageFile: _newImage!,
          groupId: _group.id,
        );
      }

      await _firestoreService.updateGroup(
        groupId: _group.id,
        name: _nameController.text,
        description: _descController.text,
        imageUrl: newImageUrl,
      );

      if (!mounted) return;
      _showSnack('Group updated successfully!');
      Navigator.pop(context);
    } catch (e) {
      _showSnack('Failed to update group. Please try again.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ModalRoute.of(context)?.settings.arguments as String?;

    if (groupId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Edit Group')),
        body: const Center(child: Text('Group not found.')),
      );
    }

    return StreamBuilder<GroupModel?>(
      stream: _firestoreService.streamGroup(groupId),
      builder: (context, snap) {
        if (snap.data == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Edit Group')),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        _initialize(snap.data!);

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(title: const Text('Edit Group')),
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Column(
              children: [
                // ── Group Photo ────────────────────────────────────────
                Center(
                  child: GestureDetector(
                    onTap: _showImageSourceSheet,
                    child: Stack(
                      alignment: Alignment.bottomRight,
                      children: [
                        CircleAvatar(
                          radius: 52,
                          backgroundColor: AppColors.primary.withValues(
                            alpha: 0.15,
                          ),
                          backgroundImage: _newImage != null
                              ? FileImage(_newImage!) as ImageProvider
                              : (_group.image.isNotEmpty
                                    ? CachedNetworkImageProvider(_group.image)
                                    : null),
                          child: (_newImage == null && _group.image.isEmpty)
                              ? Text(
                                  _group.name.isNotEmpty
                                      ? _group.name[0].toUpperCase()
                                      : '?',
                                  style: const TextStyle(
                                    fontSize: 40,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.primary,
                                  ),
                                )
                              : null,
                        ),
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.camera_alt,
                            color: Colors.white,
                            size: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 8),
                const Center(
                  child: Text(
                    'Tap to change photo',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),

                const SizedBox(height: 28),

                // ── Name ──────────────────────────────────────────────
                CustomTextField(
                  label: 'Group Name',
                  hint: 'Enter group name',
                  controller: _nameController,
                  prefixIcon: Icons.group_outlined,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Group name cannot be empty';
                    }
                    return null;
                  },
                ),

                const SizedBox(height: 16),

                // ── Description ───────────────────────────────────────
                CustomTextField(
                  label: 'Description (optional)',
                  hint: 'What is this group about?',
                  controller: _descController,
                  prefixIcon: Icons.description_outlined,
                  maxLines: 2,
                ),

                const SizedBox(height: 32),

                CustomButton(
                  text: 'Save Changes',
                  isLoading: _isLoading,
                  onPressed: _handleSave,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
