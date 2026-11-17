import 'package:amigos/l10n/l10n.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/custom_button.dart';
import '../../widgets/common/custom_text_field.dart';
import '../../widgets/common/friend_picker.dart';
import '../../widgets/common/animations.dart' show AppAvatar;

class GroupCreateScreen extends StatefulWidget {
  const GroupCreateScreen({super.key});

  @override
  State<GroupCreateScreen> createState() => _GroupCreateScreenState();
}

class _GroupCreateScreenState extends State<GroupCreateScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descController = TextEditingController();

  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  File? _groupImage;
  List<UserModel> _friends = [];
  final Set<String> _selectedFriendUids = {};
  bool _isLoading = false;
  bool _loadingFriends = true;

  @override
  void initState() {
    super.initState();
    _loadFriends();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    super.dispose();
  }

  Future<void> _loadFriends() async {
    _firestoreService.streamFriends(_currentUid).first.then((friends) {
      if (mounted) {
        setState(() {
          _friends = friends;
          _loadingFriends = false;
        });
      }
    });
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
            toolbarTitle: 'Crop Group Photo'.tr,
            toolbarColor: AppColors.primary,
            toolbarWidgetColor: Colors.white,
            activeControlsWidgetColor: AppColors.primary,
            cropStyle: CropStyle.circle,
            lockAspectRatio: true,
          ),
        ],
      );

      if (cropped != null) {
        setState(() => _groupImage = File(cropped.path));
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
                'Group Photo'.tr,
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

  Future<void> _handleCreate() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedFriendUids.isEmpty) {
      _showSnack('Please add at least one member to the group.'.tr);
      return;
    }

    setState(() => _isLoading = true);

    try {
      String imageUrl = '';
      if (_groupImage != null) {
        // Upload with a temp ID — we'll rename after group is created
        imageUrl = await _storageService.uploadGroupPicture(
          imageFile: _groupImage!,
          groupId: 'temp_${DateTime.now().millisecondsSinceEpoch}',
        );
      }

      final groupId = await _firestoreService.createGroup(
        creatorUid: _currentUid,
        name: _nameController.text,
        description: _descController.text,
        imageUrl: imageUrl,
        memberUids: _selectedFriendUids.toList(),
      );

      if (!mounted) return;
      _showSnack('Group created successfully!'.tr);

      // Navigate to the new group chat
      Navigator.pushReplacementNamed(
        context,
        AppRoutes.groupChat,
        arguments: groupId,
      );
    } catch (e) {
      _showSnack('Failed to create group. Please try again.'.tr);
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

  /// Opens the search-first picker (handy with hundreds of friends).
  Future<void> _pickMembers() async {
    final picked = await Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => FriendPickerPage(
          friends: _friends,
          selected: _selectedFriendUids,
          title: 'Add Members'.tr,
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(
      () => _selectedFriendUids
        ..clear()
        ..addAll(picked),
    );
  }

  Widget _membersCard() {
    final chosen = _friends
        .where((f) => _selectedFriendUids.contains(f.uid))
        .toList();
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _pickMembers,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.person_add_alt_1_rounded,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      chosen.isEmpty
                          ? 'Search and choose friends'.tr
                          : 'Change members'.tr,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: AppColors.textSecondary,
                  ),
                ],
              ),
              if (chosen.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final f in chosen.take(30))
                      InputChip(
                        avatar: AppAvatar(
                          imageUrl: f.profilePic.isEmpty ? null : f.profilePic,
                          name: f.name,
                          radius: 12,
                        ),
                        label: Text(
                          f.name.isEmpty ? f.handle : f.name.split(' ').first,
                        ),
                        onDeleted: () =>
                            setState(() => _selectedFriendUids.remove(f.uid)),
                      ),
                    if (chosen.length > 30)
                      Chip(label: Text('+${chosen.length - 30}')),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('New Group'.tr)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Group Photo ──────────────────────────────────────────────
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
                        backgroundImage: _groupImage != null
                            ? FileImage(_groupImage!)
                            : null,
                        child: _groupImage == null
                            ? const Icon(
                                Icons.group,
                                size: 52,
                                color: AppColors.primary,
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
              Center(
                child: Text(
                  'Tap to add group photo (optional)'.tr,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),

              const SizedBox(height: 28),

              // ── Group Name ───────────────────────────────────────────────
              CustomTextField(
                label: 'Group Name'.tr,
                hint: 'Enter group name'.tr,
                controller: _nameController,
                prefixIcon: Icons.group_outlined,
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Please enter a group name'.tr;
                  }
                  if (value.trim().length < 2) {
                    return 'Name must be at least 2 characters'.tr;
                  }
                  return null;
                },
              ),

              const SizedBox(height: 16),

              // ── Description ──────────────────────────────────────────────
              CustomTextField(
                label: 'Description (optional)'.tr,
                hint: 'What is this group about?'.tr,
                controller: _descController,
                prefixIcon: Icons.description_outlined,
                maxLines: 2,
              ),

              const SizedBox(height: 28),

              // ── Add Members ──────────────────────────────────────────────
              Row(
                children: [
                  Text(
                    'Add Members'.tr,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  if (_selectedFriendUids.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '${_selectedFriendUids.length} selected',
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ),
                ],
              ),

              const SizedBox(height: 12),

              if (_loadingFriends)
                const Center(child: CircularProgressIndicator())
              else if (_friends.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    child: Text(
                      'No friends yet. Add friends first\nto create a group.'
                          .tr,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                )
              else
                _membersCard(),

              const SizedBox(height: 32),

              CustomButton(
                text: 'Create Group'.tr,
                isLoading: _isLoading,
                onPressed: _handleCreate,
              ),

              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
