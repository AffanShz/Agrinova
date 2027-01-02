import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:agrinova/core/constants/colors.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/utils/security_validators.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  /// Returns `true` only when [candidatePath] is a file located strictly inside
  /// [appDocsDirPath] with an app-managed `user_avatar` filename.
  /// Never returns `true` for gallery files or paths outside app documents.
  @visibleForTesting
  static bool isAppManagedAvatarPath(
    String? candidatePath,
    String appDocsDirPath,
  ) {
    if (candidatePath == null || candidatePath.trim().isEmpty) return false;
    final sep = Platform.pathSeparator;
    final normalizedDir = Directory(appDocsDirPath).absolute.path;
    final dirPrefix =
        normalizedDir.endsWith(sep) ? normalizedDir : '$normalizedDir$sep';
    final normalizedCandidate = File(candidatePath).absolute.path;
    if (!normalizedCandidate.startsWith(dirPrefix)) return false;

    final relative = normalizedCandidate.substring(dirPrefix.length);
    // Must be a direct child file inside appDocsDirPath (no traversal/subdirs)
    if (relative.isEmpty || relative.contains(sep) || relative.contains('..')) {
      return false;
    }
    return relative.startsWith('user_avatar');
  }

  /// Writes [bytes] to a unique timestamped avatar file in [appDocsDirPath]
  /// and returns the new file path.
  @visibleForTesting
  static Future<String> writeManagedAvatarFile({
    required Uint8List bytes,
    required String ext,
    required String appDocsDirPath,
    int? timestampMs,
  }) async {
    final ts = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    final safeExt = (ext == 'png' || ext == 'webp') ? ext : 'jpg';
    final sep = Platform.pathSeparator;
    final dirPath = appDocsDirPath.endsWith(sep)
        ? appDocsDirPath.substring(0, appDocsDirPath.length - sep.length)
        : appDocsDirPath;
    final avatarFile = File('$dirPath${sep}user_avatar_$ts.$safeExt');
    await avatarFile.writeAsBytes(bytes, flush: true);
    return avatarFile.path;
  }

  /// Deletes [previousPath] ONLY if it is an app-managed avatar inside
  /// [appDocsDirPath] and different from [newPath]. Never touches gallery files.
  @visibleForTesting
  static Future<bool> deletePreviousManagedAvatar({
    required String? previousPath,
    required String newPath,
    required String appDocsDirPath,
  }) async {
    if (!isAppManagedAvatarPath(previousPath, appDocsDirPath)) {
      return false;
    }
    final prevAbs = File(previousPath!).absolute.path;
    final newAbs = File(newPath).absolute.path;
    if (prevAbs == newAbs) return false;

    final prevFile = File(prevAbs);
    if (await prevFile.exists()) {
      await prevFile.delete();
      return true;
    }
    return false;
  }

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final CacheService _cacheService = CacheService();
  final TextEditingController _nameController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String? _imagePath;
  Uint8List? _pendingImageBytes;
  String? _pendingImageExt;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    AppLogger().debug('Agrinova', "ProfileScreen: initState called");
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      final profile = _cacheService.getUserProfile();
      setState(() {
        _nameController.text = profile['name'] ?? '';
        _imagePath = profile['imagePath'];
      });
    } catch (e) {
      AppLogger().warning('ProfileScreen', 'Error loading profile', e);
    }
  }

  Future<void> _pickImage() async {
    try {
      final XFile? image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 50,
        maxWidth: 1080,
        maxHeight: 1080,
      );

      if (image != null) {
        final file = File(image.path);
        final length = await file.length();
        SecurityValidators.validateImageFileSize(
          length,
          maxBytes: SecurityValidators.maxProfileImageBytes,
        );
        final bytes = await file.readAsBytes();
        final verifiedMime = SecurityValidators.validateImageBytes(
          bytes,
          maxBytes: SecurityValidators.maxProfileImageBytes,
          allowHeic: false,
        );
        final ext = verifiedMime == 'image/png'
            ? 'png'
            : (verifiedMime == 'image/webp' ? 'webp' : 'jpg');

        // Preview from memory only; do not write to disk until user taps Save.
        if (!mounted) return;
        setState(() {
          _pendingImageBytes = bytes;
          _pendingImageExt = ext;
        });
      }
    } on FormatException catch (e) {
      AppLogger().warning('ProfileScreen', 'Invalid avatar image selected', e);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } catch (e) {
      AppLogger().warning('ProfileScreen', 'Error picking avatar image', e);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('profile.image_error'.tr())),
      );
    }
  }

  Future<void> _saveProfile() async {
    final safeName = SecurityValidators.sanitizeUserText(
      _nameController.text,
      maxLength: 80,
    );
    if (safeName.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('profile.name_hint'.tr()),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    String? newlyWrittenPath;
    String? docsDirPath;
    final previousImagePath = _imagePath;
    String? finalImagePath = _imagePath;

    try {
      if (_pendingImageBytes != null) {
        final docsDir = await getApplicationDocumentsDirectory();
        docsDirPath = docsDir.path;
        newlyWrittenPath = await ProfileScreen.writeManagedAvatarFile(
          bytes: _pendingImageBytes!,
          ext: _pendingImageExt ?? 'jpg',
          appDocsDirPath: docsDirPath,
        );
        finalImagePath = newlyWrittenPath;
      }

      await _cacheService.saveUserProfile(
        name: safeName,
        imagePath: finalImagePath,
      );

      if (newlyWrittenPath != null && docsDirPath != null) {
        try {
          await ProfileScreen.deletePreviousManagedAvatar(
            previousPath: previousImagePath,
            newPath: newlyWrittenPath,
            appDocsDirPath: docsDirPath,
          );
        } catch (e) {
          AppLogger().warning(
            'ProfileScreen',
            'Failed to clean up previous managed avatar',
            e,
          );
        }
        _imagePath = newlyWrittenPath;
        _pendingImageBytes = null;
        _pendingImageExt = null;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('profile.save_success'.tr()),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (newlyWrittenPath != null) {
        try {
          final orphan = File(newlyWrittenPath);
          if (await orphan.exists()) {
            await orphan.delete();
          }
        } catch (_) {}
      }
      AppLogger().warning('ProfileScreen', 'Error saving profile', e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('profile.save_error'.tr()),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    AppLogger().debug('Agrinova', "ProfileScreen: build called");
    
    // Determine image provider safely: prefer in-memory preview for unsaved picks.
    ImageProvider? imageProvider;
    if (_pendingImageBytes != null) {
      imageProvider = MemoryImage(_pendingImageBytes!);
    } else if (_imagePath != null && _imagePath!.isNotEmpty) {
      final file = File(_imagePath!);
      if (file.existsSync()) {
        imageProvider = FileImage(file);
      }
    }

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          'profile.edit_title'.tr(),
          style: const TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
        centerTitle: true,
        backgroundColor: Colors.white,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Center(
              child: Stack(
                children: [
                  CircleAvatar(
                    radius: 60,
                    backgroundColor: Colors.grey.shade200,
                    backgroundImage: imageProvider,
                    // Use onBackgroundImageError to handle missing files gracefully
                    onBackgroundImageError: imageProvider != null
                        ? (exception, stackTrace) {
                            AppLogger().debug('Agrinova', "Profile Image Error: $exception");
                          }
                        : null,
                    child: imageProvider == null
                        ? const Icon(Icons.person, size: 60, color: Colors.grey)
                        : null,
                  ),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: GestureDetector(
                      onTap: _pickImage,
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.primaryGreen,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: const Icon(
                          Icons.camera_alt,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 32),
            TextField(
              controller: _nameController,
              maxLength: 80,
              decoration: InputDecoration(
                labelText: 'profile.name_label'.tr(),
                hintText: 'profile.name_hint'.tr(),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                prefixIcon: const Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isLoading ? null : _saveProfile,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  elevation: 0,
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : Text(
                        'profile.save_button'.tr(),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
