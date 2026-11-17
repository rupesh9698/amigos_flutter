import 'package:amigos/l10n/l10n.dart';
import '../../services/user_cache.dart';
import '../../services/username_service.dart';
import '../../widgets/common/username_field.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import '../../config/app_colors.dart';
import '../../models/user_model.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/custom_button.dart';
import 'package:cached_network_image/cached_network_image.dart';

class EditProfileScreen extends StatefulWidget {
  final UserModel user;

  const EditProfileScreen({super.key, required this.user});

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _displayController;

  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();

  File? _newImage;
  bool _isLoading = false;
  String? _usernameError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.user.username.isNotEmpty
          ? widget.user.username
          : UsernameService.suggest(widget.user.name),
    );
    _displayController = TextEditingController(text: widget.user.name);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _displayController.dispose();
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 90,
      );
      if (picked == null) return;

      final cropped = await ImageCropper().cropImage(
        sourcePath: picked.path,
        aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Photo'.tr,
            toolbarColor: AppColors.primary,
            toolbarWidgetColor: Colors.white,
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
      _showSnack('Failed to pick image.'.tr);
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
              Text(
                'Change Photo'.tr,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Icon(Icons.camera_alt, color: Colors.white),
                ),
                title: Text('Take a Photo'.tr),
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
                title: Text('Choose from Gallery'.tr),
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
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _usernameError = null;
    });

    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      String profilePicUrl = widget.user.profilePic;

      // Upload new photo if selected
      if (_newImage != null) {
        // Delete old photo if exists
        if (profilePicUrl.isNotEmpty) {
          await _storageService.deleteFileByUrl(profilePicUrl);
        }
        profilePicUrl = await _storageService.uploadProfilePicture(
          imageFile: _newImage!,
          userId: uid,
        );
      }

      await UsernameService.saveProfile(
        uid: uid,
        username: _nameController.text,
        displayName: _displayController.text,
        profilePic: profilePicUrl,
      );
      UserCache.instance.clear();

      if (!mounted) return;
      _showSnack('Profile updated successfully!'.tr);
      Navigator.pop(context);
    } on UsernameTakenException {
      if (mounted) {
        setState(() => _usernameError = 'Already taken. Try another one'.tr);
      }
    } catch (e, stack) {
      debugPrint('profile update failed: $e\n$stack');
      _showSnack(UsernameService.describeError(e));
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
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Edit Profile'.tr)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              // ── Profile Picture ────────────────────────────────────────
              GestureDetector(
                onTap: _showImageSourceSheet,
                child: Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    CircleAvatar(
                      radius: 56,
                      backgroundColor: AppColors.primary.withValues(
                        alpha: 0.15,
                      ),
                      backgroundImage: _newImage != null
                          ? FileImage(_newImage!) as ImageProvider
                          : (widget.user.profilePic.isNotEmpty
                                ? CachedNetworkImageProvider(
                                    widget.user.profilePic,
                                  )
                                : null),
                      child:
                          (_newImage == null && widget.user.profilePic.isEmpty)
                          ? Text(
                              widget.user.name.isNotEmpty
                                  ? widget.user.name[0].toUpperCase()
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

              const SizedBox(height: 8),
              Text(
                'Tap to change photo'.tr,
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),

              const SizedBox(height: 32),

              TextFormField(
                controller: _displayController,
                textCapitalization: TextCapitalization.words,
                maxLength: 30,
                validator: (v) => UsernameService.validateDisplayName(v)?.tr,
                decoration: InputDecoration(
                  labelText: 'Name'.tr,
                  hintText: 'Your name'.tr,
                  helperText:
                      'Shown to your friends. You can change it any time.'.tr,
                  prefixIcon: const Icon(Icons.badge_outlined),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 16),

              UsernameField(
                controller: _nameController,
                uid: widget.user.uid,
                forcedError: _usernameError,
              ),

              const SizedBox(height: 32),

              CustomButton(
                text: 'Save Changes'.tr,
                isLoading: _isLoading,
                onPressed: _handleSave,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
