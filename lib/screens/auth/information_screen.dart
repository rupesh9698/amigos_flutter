import '../../services/secure_media.dart';
import '../../models/user_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../widgets/common/restore_progress.dart';
import '../../services/restore_task.dart';
import '../../services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'package:amigos/l10n/l10n.dart';
import '../../widgets/common/animations.dart';
import '../../services/user_cache.dart';
import '../../services/username_service.dart';
import '../../widgets/common/username_field.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../screens/shared/image_crop_screen.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/custom_button.dart';

class InformationScreen extends StatefulWidget {
  const InformationScreen({super.key});

  @override
  State<InformationScreen> createState() => _InformationScreenState();
}

class _InformationScreenState extends State<InformationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _displayController = TextEditingController();

  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _picker = ImagePicker();

  File? _selectedImage;
  bool _isLoading = false;
  String _errorMessage = '';
  String? _usernameError;
  String _existingPic = '';

  /// This phone number already has an Amigos profile (new phone / reinstall).
  bool _returning = false;
  bool _connecting = false;

  /// A backup was found in Android/media/…/Amigos/Databases.
  bool _phoneBackup = false;

  @override
  void initState() {
    super.initState();
    _prefill();
    RestoreTask.instance.state.addListener(_onRestoreState);
    RestoreTask.instance.profile.addListener(_onBackupProfile);
    BackupService.instance.phoneBackup().then((file) {
      if (mounted && file != null) setState(() => _phoneBackup = true);
    });
  }

  /// The backup has been opened: fill in what it remembers about this
  /// account, unless the user has already typed something.
  void _onBackupProfile() {
    final p = RestoreTask.instance.profile.value;
    if (p == null || !mounted) return;
    final name = (p['name'] ?? '').toString();
    final username = (p['username'] ?? '').toString();
    // 'photo' (older backups: 'profilePic'); only an encrypted photo opens.
    final raw = (p['photo'] ?? p['profilePic'] ?? '').toString();
    final pic = SecureMedia.isEncrypted(raw) ? raw : '';
    setState(() {
      if (_displayController.text.trim().isEmpty && name.isNotEmpty) {
        _displayController.text = name;
      }
      if (_nameController.text.trim().isEmpty && username.isNotEmpty) {
        _nameController.text = username;
      }
      // The restore re-uploads the backed-up photo when the profile's own
      // no longer opens; that new reference replaces the old one.
      if (_selectedImage == null &&
          pic.isNotEmpty &&
          (_existingPic.isEmpty || p['photoRestored'] == true)) {
        _existingPic = pic;
      }
      if (username.isNotEmpty) _returning = true;
    });
  }

  // ── Restore from Google Drive (keeps running after Continue) ──────────────

  void _onRestoreState() {
    if (RestoreTask.instance.state.value?.needsPassword == true && mounted) {
      _askBackupPassword();
    }
  }

  bool _asking = false;

  Future<void> _askBackupPassword() async {
    if (_asking) return;
    _asking = true;
    try {
      await resumeRestoreWithPassword(context);
    } finally {
      _asking = false;
    }
  }

  Future<void> _startRestore() async {
    setState(() => _connecting = true);
    try {
      await BackupService.instance.connect();
      final info = await BackupService.instance.driveInfo();
      if (!mounted) return;
      if (info == null) {
        showAppSnack(context, 'No backup found in this Google account'.tr);
        return;
      }
      unawaited(RestoreTask.instance.start());
    } catch (e) {
      debugPrint('restore connect failed: $e');
      if (mounted) {
        showAppSnack(context, 'Could not check Google Drive'.tr, error: true);
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  /// People upgrading from the display-name version keep their photo and
  /// get their old name offered as a starting point.
  Future<void> _prefill() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    // Straight from the server: a fresh login must not be answered from an
    // empty cache.
    UserModel? user;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.server));
      final data = doc.data();
      if (data != null) user = UserModel.fromMap(data, uid);
    } catch (e) {
      debugPrint('profile read failed: $e');
      user = await _firestoreService.getUser(uid);
    }
    // The backup may already have filled these in.
    _onBackupProfile();
    final found = user;
    if (!mounted || found == null) return;
    setState(() {
      if (found.profilePic.isNotEmpty) _existingPic = found.profilePic;
      _returning = found.username.isNotEmpty || _returning;
    });
    // Coming back on a new phone: everything is filled in already.
    if (_nameController.text.isEmpty) {
      _nameController.text = found.username.isNotEmpty
          ? found.username
          : UsernameService.suggest(found.name);
    }
    if (_displayController.text.isEmpty) _displayController.text = found.name;
    // The restore offer is on this screen; no need to ask again later.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('restore_offered_$uid', true);
  }

  @override
  void dispose() {
    RestoreTask.instance.state.removeListener(_onRestoreState);
    RestoreTask.instance.profile.removeListener(_onBackupProfile);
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

      if (!mounted) return;
      final croppedFile = await cropImage(
        context,
        path: picked.path,
        aspect: 1,
        circle: true,
        title: 'Crop Photo'.tr,
      );

      if (croppedFile != null) {
        setState(() => _selectedImage = File(croppedFile.path));
      }
    } catch (e) {
      _showError('Failed to pick image. Please try again.'.tr);
    }
  }

  void _showImageSourceSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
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
                'Select Photo'.tr,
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
    // A second tap that lands before the button shows its spinner would run
    // the whole save again: two uploads, and each one's clean-up deleting
    // the other's photo; two pops closing the screen underneath as well.
    if (_isLoading) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _errorMessage = '';
      _usernameError = null;
    });

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw Exception('Not logged in');

      String profilePicUrl = _existingPic;
      var photoFailed = false;
      if (_selectedImage != null) {
        try {
          profilePicUrl = await _storageService.uploadProfilePicture(
            imageFile: _selectedImage!,
            userId: user.uid,
          );
        } catch (e) {
          // Keep going: the username matters more than the photo, which can
          // be added later from Edit profile.
          debugPrint('profile photo upload failed: $e');
          photoFailed = true;
        }
      }

      await UsernameService.saveProfile(
        uid: user.uid,
        username: _nameController.text,
        displayName: _displayController.text,
        profilePic: profilePicUrl,
      );
      UserCache.instance.invalidate();
      // A replaced photo's old file is no longer needed.
      if (_existingPic != profilePicUrl) {
        _storageService
            .deleteOtherProfilePictures(user.uid, profilePicUrl)
            .ignore();
      }

      if (!mounted) return;
      if (photoFailed) {
        showAppSnack(
          context,
          "Saved, but the photo couldn't be uploaded. Add it from Edit profile.",
        );
      }
      Navigator.pushReplacementNamed(context, AppRoutes.main);
    } on UsernameTakenException {
      if (mounted) {
        setState(() => _usernameError = 'Already taken. Try another one'.tr);
      }
    } catch (e, stack) {
      debugPrint('profile save failed: $e\n$stack');
      _showError(UsernameService.describeError(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showError(String msg) => setState(() => _errorMessage = msg);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const SizedBox(height: 16),

                Text(
                  _returning ? 'Welcome back'.tr : 'Set up your profile'.tr,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _returning
                      ? 'Check your details, restore your chats if you have a '
                                'backup, and continue.'
                            .tr
                      : 'This is how friends find and see you on Amigos.'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    color: AppColors.textSecondary,
                  ),
                ),

                const SizedBox(height: 32),

                // ── Profile Picture ──────────────────────────────────
                GestureDetector(
                  onTap: _showImageSourceSheet,
                  child: Stack(
                    alignment: Alignment.bottomRight,
                    children: [
                      CircleAvatar(
                        radius: 60,
                        backgroundColor: AppColors.primary.withValues(
                          alpha: 0.1,
                        ),
                        backgroundImage: _selectedImage != null
                            ? FileImage(_selectedImage!) as ImageProvider
                            : _existingPic.isNotEmpty
                            ? SecureMedia.image(_existingPic)
                            : null,
                        child: _selectedImage == null && _existingPic.isEmpty
                            ? const Icon(
                                Icons.person,
                                size: 60,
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
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Tap to add photo (optional)'.tr,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),

                const SizedBox(height: 32),

                // Error
                if (_errorMessage.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: AppColors.error.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: AppColors.error,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _errorMessage,
                            style: const TextStyle(color: AppColors.error),
                          ),
                        ),
                      ],
                    ),
                  ),

                TextFormField(
                  controller: _displayController,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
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
                  uid: FirebaseAuth.instance.currentUser?.uid ?? '',
                  forcedError: _usernameError,
                ),

                const SizedBox(height: 24),

                // ── Restore chats ────────────────────────────────────
                ValueListenableBuilder<RestoreState?>(
                  valueListenable: RestoreTask.instance.state,
                  builder: (context, restore, _) {
                    if (restore != null && !restore.needsPassword) {
                      return const RestoreProgress();
                    }
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceTint,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Restore your chats?'.tr,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'If you backed up to Google Drive before, bring '
                                    'your chats back now. It carries on in the '
                                    'background while you continue.'
                                .tr,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _connecting ? null : _startRestore,
                            icon: _connecting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.cloud_download_outlined),
                            label: Text('Restore from Google Drive'.tr),
                          ),
                          if (_phoneBackup) ...[
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _connecting
                                  ? null
                                  : () => RestoreTask.instance.startFromPhone(),
                              icon: const Icon(Icons.phone_android_rounded),
                              label: Text('Restore from this phone'.tr),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),

                const SizedBox(height: 28),

                CustomButton(
                  text: 'Continue'.tr,
                  isLoading: _isLoading,
                  onPressed: _handleSave,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
