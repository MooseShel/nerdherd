import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:nerd_herd/models/user_profile.dart';
import 'package:nerd_herd/requests_page.dart';
import 'package:nerd_herd/connections_page.dart';
import 'package:nerd_herd/settings_page.dart';
import 'package:nerd_herd/schedule_page.dart';
import 'package:nerd_herd/services/logger_service.dart';
import 'package:nerd_herd/university/university_selection_page.dart';
import 'package:nerd_herd/conversations_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nerd_herd/providers/wallet_provider.dart';
import 'package:nerd_herd/providers/user_profile_provider.dart';
import 'package:nerd_herd/providers/university_provider.dart';
import 'package:nerd_herd/wallet_page.dart';
import 'package:intl/intl.dart';
import 'package:nerd_herd/reviews/reviews_history_page.dart';
import 'package:nerd_herd/business/business_dashboard_page.dart';

final supabase = Supabase.instance.client;

class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  final _nameController = TextEditingController();
  final _intentController = TextEditingController();
  final _classesController = TextEditingController(); // Comma separated
  final _avatarController = TextEditingController();
  final _hourlyRateController = TextEditingController();
  final _bioController = TextEditingController();
  bool _isTutor = false;
  bool _isBusinessOwner = false; // NEW
  bool _isLoading = true;
  int _connectionCount = 0;
  int _pendingRequestCount = 0;
  final ImagePicker _picker = ImagePicker();
  String? _verificationDocUrl;
  String _verificationStatus = 'pending';
  bool _docChanged = false; // Track if new doc uploaded
  DateTime? _tutorFeeAgreedAt;
  double _averageRating = 0.0;
  int _reviewCount = 0;
  double _studyStyleSocial = 0.5;
  double _studyStyleTemporal = 0.5;
  bool _useUniversityTheme = true;

  @override
  void initState() {
    super.initState();
    _loadProfile();
    _fetchConnectionCount();
    _fetchPendingRequestCount();
  }

  Future<void> _loadProfile() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    if (mounted) setState(() => _isLoading = true);

    try {
      final data = await supabase
          .from('profiles')
          .select()
          .eq('user_id', user.id)
          .single();

      final profile = UserProfile.fromJson(data);

      _nameController.text = profile.fullName ?? '';
      _intentController.text = profile.intentTag ?? '';
      _classesController.text = profile.currentClasses.join(', ');
      _avatarController.text = profile.avatarUrl ?? '';
      _bioController.text = profile.bio ?? '';
      if (profile.hourlyRate != null) {
        _hourlyRateController.text = profile.hourlyRate.toString();
      }
      setState(() {
        _isTutor = profile.isTutor;
        _isBusinessOwner = profile.isBusinessOwner; // NEW
        _verificationDocUrl = profile.verificationDocumentUrl;
        _verificationStatus = profile.verificationStatus;
        _studyStyleSocial = profile.studyStyleSocial;
        _studyStyleTemporal = profile.studyStyleTemporal;
        _tutorFeeAgreedAt = profile.tutorFeeAgreedAt;
        _useUniversityTheme = profile.useUniversityTheme;
        _averageRating = profile.averageRating ?? 0.0;
        _reviewCount = profile.reviewCount ?? 0;
      });
    } catch (e) {
      if (mounted) {
        _showSnack('Could not load profile. Please refresh.', isError: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _pickImage() async {
    try {
      final XFile? image = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 800,
        maxHeight: 800,
        imageQuality: 80,
      );
      if (image == null || !mounted) return;

      await _uploadImage(image);
    } catch (e) {
      if (mounted) {
        _showSnack('Could not pick image. Please try again.', isError: true);
      }
    }
  }

  Future<void> _uploadImage(XFile image) async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    setState(() => _isLoading = true);

    try {
      final bytes = await image.readAsBytes();
      final fileExt = image.path.split('.').last;
      final fileName =
          '${user.id}/${DateTime.now().millisecondsSinceEpoch}.$fileExt';

      await supabase.storage.from('avatars').uploadBinary(
            fileName,
            bytes,
            fileOptions: FileOptions(contentType: image.mimeType),
          );

      final imageUrl = supabase.storage.from('avatars').getPublicUrl(fileName);

      if (!mounted) return;
      setState(() {
        _avatarController.text = imageUrl;
      });

      if (mounted) {
        _showSnack('Image uploaded! Remember to Save.', isError: false);
      }
    } catch (e) {
      if (mounted) {
        final msg = e.toString();
        // Show the raw error to help debugging
        _showSnack('Upload failed: $msg', isError: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveProfile() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    // 1. Validation Logic
    // 1. Validation Logic
    // Intent is optional for Business Owners
    final intent = _intentController.text.trim();
    if (intent.isEmpty && !_isBusinessOwner) {
      _showSnack('Please enter your Status/Intent (e.g., "Studying Calculus").',
          isError: true);
      return;
    }

    final avatarUrl = _avatarController.text.trim();
    if (avatarUrl.isEmpty) {
      _showSnack('Profile picture not found. Please upload a photo.',
          isError: true);
      return;
    }

    setState(() => _isLoading = true);

    // Parse classes
    final classesList = _classesController.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    try {
      await supabase.from('profiles').upsert({
        'user_id': user.id,
        'full_name': _nameController.text.trim(),
        'intent_tag': intent,
        'current_classes': classesList,
        'is_tutor': _isTutor,
        // Serendipity is always-on, no need to save enabled status
        'avatar_url': avatarUrl,
        'bio': _bioController.text.trim(),
        'hourly_rate': _isTutor && _hourlyRateController.text.isNotEmpty
            ? int.tryParse(_hourlyRateController.text.trim())
            : null,
        'verification_document_url': _verificationDocUrl,
        // We don't reset status here, but we could if doc changes.
        // For now, let's just keep it as is.
        'study_style_social': _studyStyleSocial,
        'study_style_temporal': _studyStyleTemporal,
        'tutor_fee_agreed_at': _tutorFeeAgreedAt?.toIso8601String(),
        'use_university_theme': _useUniversityTheme,
        'last_updated': DateTime.now().toIso8601String(),
      });

      // Trigger Email Notification if new doc uploaded
      if (_docChanged && _isTutor && _verificationDocUrl != null) {
        try {
          await supabase.functions.invoke('notify-admin', body: {
            'type': 'tutor_verification',
            'payload': {
              'user_id': user.id,
              'full_name': _nameController.text.trim(),
              'verification_doc_url': _verificationDocUrl,
            }
          });
          logger.info('✅ Verification email triggered');
        } catch (e) {
          logger.warning('⚠️ Failed to trigger verification email: $e');
        }
      }

      if (mounted) {
        _showSnack('Profile saved successfully!', isError: false);
      }

      // 2. Embedding generation runs server-side (Gemini key never ships in
      // the app). The function reads the saved bio/intent for the signed-in
      // user and stores the vector itself.
      try {
        if (_bioController.text.isNotEmpty || intent.isNotEmpty) {
          await supabase.functions.invoke('generate-profile-embedding');
          logger.info("✅ Profile embedding refreshed.");
        }
      } catch (e) {
        logger.warning("⚠️ Failed to generate embedding: $e");
      }

      if (mounted) {
        // Force refresh of the profile provider to get the new embedding
        ref.invalidate(myProfileProvider);
        Navigator.pop(context); // Return to map
      }
    } catch (e) {
      if (mounted) {
        _showSnack('Save failed: ${e.toString()}', isError: true);
        logger.error('Error saving profile', error: e);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _fetchConnectionCount() async {
    final myId = supabase.auth.currentUser?.id;
    if (myId == null) return;

    try {
      final data = await supabase
          .from('connections')
          .select('id')
          .or('user_id_1.eq.$myId,user_id_2.eq.$myId');

      if (!mounted) return;
      setState(() {
        _connectionCount = data.length;
      });
    } catch (e) {
      logger.error("Error fetching connection count", error: e);
    }
  }

  Future<void> _fetchPendingRequestCount() async {
    final myId = supabase.auth.currentUser?.id;
    if (myId == null) return;

    try {
      final data = await supabase
          .from('collab_requests')
          .select('id')
          .eq('receiver_id', myId)
          .eq('status', 'pending');

      if (!mounted) return;
      setState(() {
        _pendingRequestCount = data.length;
      });
    } catch (e) {
      logger.error("Error fetching request count", error: e);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError
            ? Theme.of(context).colorScheme.error
            : Theme.of(context).colorScheme.tertiary,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _showHelpDialog() async {
    final subjectController = TextEditingController();
    final messageController = TextEditingController();

    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Help Center'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('How can we help you today?'),
            const SizedBox(height: 16),
            TextField(
              controller: subjectController,
              decoration: const InputDecoration(
                  labelText: 'Subject', hintText: 'Bug, Billing, etc.'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: messageController,
              decoration: const InputDecoration(
                  labelText: 'Message', hintText: 'Describe your issue...'),
              maxLines: 4,
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).primaryColor,
                foregroundColor: Colors.white),
            child: const Text('Submit Ticket'),
          ),
        ],
      ),
    );

    if (result == true &&
        subjectController.text.isNotEmpty &&
        messageController.text.isNotEmpty) {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      try {
        await supabase.from('support_tickets').insert({
          'user_id': user.id,
          'subject': subjectController.text.trim(),
          'message': messageController.text.trim(),
          'status': 'open',
        });
        if (mounted) {
          _showSnack('Support ticket submitted! We will contact you soon.',
              isError: false);
        }
      } catch (e) {
        if (mounted) _showSnack('Error submitting ticket: $e', isError: true);
      }
    }
  }

  Future<void> _pickVerificationDoc() async {
    try {
      // Verification documents need to stay legible, so allow a bit more
      // resolution/quality than regular photos.
      final XFile? image = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
        imageQuality: 85,
      );
      if (image == null || !mounted) return;

      final user = supabase.auth.currentUser;
      if (user == null) return;

      setState(() => _isLoading = true);

      final bytes = await image.readAsBytes();
      final fileExt = image.path.split('.').last;
      final fileName =
          '${user.id}/verification_${DateTime.now().millisecondsSinceEpoch}.$fileExt';

      await supabase.storage.from('verification_docs').uploadBinary(
            fileName,
            bytes,
            fileOptions: FileOptions(contentType: image.mimeType),
          );

      // Private bucket: store the object path; admins resolve a signed URL.
      final docUrl = fileName;

      if (!mounted) return;
      setState(() {
        _verificationDocUrl = docUrl;
        _verificationStatus = 'pending'; // Reset status if new doc uploaded
        _docChanged = true;
      });

      if (mounted) {
        _showSnack('Verification document uploaded! Remember to Save.',
            isError: false);
      }
    } catch (e) {
      if (mounted) _showSnack('Upload failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _showTutorDisclosure() async {
    final theme = Theme.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: theme.cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Icon(Icons.info_outline, color: Colors.amber),
            SizedBox(width: 12),
            Text('Tutor Platform Fee'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'To help maintain Nerd Herd and provide secure payments, a platform fee is applied to tutor transactions:',
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
              ),
              child: Column(
                children: [
                  _buildFeeRow('Tutor Payout', '80%'),
                  const Divider(height: 24),
                  _buildFeeRow('Platform Fee', '20%'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'By enabling Tutor Mode, you agree to these terms and confirm that you have read our pricing policy.',
              style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: TextStyle(color: theme.hintColor)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('I Agree & Continue'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (mounted) {
        setState(() {
          _isTutor = true;
          _tutorFeeAgreedAt = DateTime.now();
        });
      }
    } else {
      if (mounted) {
        setState(() {
          _isTutor = false;
        });
      }
    }
  }

  Widget _buildFeeRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
        Text(value,
            style: const TextStyle(
                color: Colors.amber,
                fontWeight: FontWeight.bold,
                fontSize: 18)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final myUniAsync = ref.watch(myUniversityProvider);
    final myUni = myUniAsync.value;
    final useUniTheme = _useUniversityTheme;

    final uniColor = (useUniTheme && myUni?.primaryColorInt != null)
        ? Color(myUni!.primaryColorInt!)
        : theme.primaryColor;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text('Edit Profile',
            style: theme.textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.bold, color: uniColor)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(Icons.settings, color: theme.iconTheme.color),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const SettingsPage()),
              );
            },
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Avatar Section
                  Center(
                    child: Stack(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: (_isTutor
                                        ? Colors.amber
                                        : theme.primaryColor)
                                    .withValues(alpha: 0.2),
                                blurRadius: 20,
                                spreadRadius: 5,
                              )
                            ],
                          ),
                          child: CircleAvatar(
                            radius: 60,
                            backgroundColor: theme.cardTheme.color,
                            backgroundImage: _avatarController.text.isNotEmpty
                                ? CachedNetworkImageProvider(
                                    _avatarController.text)
                                : null,
                            child: _avatarController.text.isEmpty
                                ? Icon(Icons.person,
                                    size: 60,
                                    color: theme.iconTheme.color
                                        ?.withValues(alpha: 0.5))
                                : null,
                          ),
                        ),
                        Positioned(
                          bottom: 0,
                          right: 0,
                          child: InkWell(
                            onTap: _pickImage,
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: theme.primaryColor,
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: theme.scaffoldBackgroundColor,
                                    width: 2),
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
                  const SizedBox(height: 10),
                  Center(
                    child: TextButton(
                      onPressed: _pickImage,
                      child: Text("Change Photo",
                          style: TextStyle(color: uniColor)),
                    ),
                  ),
                  if (_reviewCount > 0) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: Colors.amber.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.star,
                                color: Colors.amber, size: 16),
                            const SizedBox(width: 4),
                            Text(
                              _averageRating.toStringAsFixed(1),
                              style: const TextStyle(
                                  color: Colors.amber,
                                  fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              "($_reviewCount Reviews)",
                              style: TextStyle(
                                  color: theme.textTheme.bodySmall?.color,
                                  fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),

                  _buildLabel(context, 'Full Name'),
                  _buildTextField(context,
                      controller: _nameController, hint: 'e.g. John Doe'),
                  const SizedBox(height: 20),

                  const SizedBox(height: 20),

                  // Business Dashboard Button
                  if (_isBusinessOwner) ...[
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (context) =>
                                    const BusinessDashboardPage()),
                          );
                        },
                        icon: const Icon(Icons.business_center),
                        label: const Text("Business Dashboard"),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.all(16),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],

                  // Business Owner Check
                  if (!_isBusinessOwner) ...[
                    _buildLabel(context, 'Status / Intent'),
                    _buildTextField(context,
                        controller: _intentController,
                        hint: 'e.g. Studying Calculus'),
                    const SizedBox(height: 20),
                    _buildLabel(context, 'Current Classes'),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextField(
                            context,
                            controller: _classesController,
                            hint: 'No classes imported',
                            readOnly: true,
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.school),
                          color: uniColor,
                          tooltip: 'Import from University',
                          onPressed: () async {
                            // Navigate to University Selection
                            await Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) =>
                                        const UniversitySelectionPage()));
                            // Refresh profile on return to seeing updated classes
                            _loadProfile();
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Use Campus Branding',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        Switch(
                          value: _useUniversityTheme,
                          onChanged: (val) {
                            setState(() => _useUniversityTheme = val);
                          },
                          activeThumbColor: uniColor,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      "Toggle this to use university colors (like UH Red) or return to original app colors.",
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'I am a Tutor',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        Switch(
                          value: _isTutor,
                          onChanged: (val) {
                            if (val) {
                              _showTutorDisclosure();
                            } else {
                              setState(() => _isTutor = false);
                            }
                          },
                          activeThumbColor: Colors.amber,
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (_isTutor) ...[
                      const SizedBox(height: 20),
                      _buildLabel(context, 'Hourly Rate (\$/hr)'),
                      _buildTextField(context,
                          controller: _hourlyRateController,
                          hint: 'e.g. 25',
                          keyboardType: TextInputType.number),
                      const SizedBox(height: 24),
                      _buildLabel(context, 'Tutor Verification'),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: theme.cardTheme.color,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: theme.dividerColor.withValues(alpha: 0.1)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              "To be verified, please upload one of the following:",
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                                "• University Transcript (Official/Unofficial)"),
                            const Text("• Student ID Card"),
                            const Text("• Degree/Certification"),
                            const SizedBox(height: 12),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Status:',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: (_verificationStatus == 'verified'
                                            ? Colors.green
                                            : _verificationStatus == 'rejected'
                                                ? Colors.red
                                                : Colors.orange)
                                        .withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    _verificationStatus.toUpperCase(),
                                    style: TextStyle(
                                      color: _verificationStatus == 'verified'
                                          ? Colors.green
                                          : _verificationStatus == 'rejected'
                                              ? Colors.red
                                              : Colors.orange,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (_verificationDocUrl != null) ...[
                              const Text('Verification Document:',
                                  style: TextStyle(fontSize: 12)),
                              const SizedBox(height: 8),
                              const Row(
                                children: [
                                  Icon(Icons.verified_user_outlined, size: 18),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                        'Uploaded privately. Only you and admins can view it.',
                                        style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: _pickVerificationDoc,
                                icon: const Icon(Icons.upload_file),
                                label: Text(_verificationDocUrl == null
                                    ? 'Upload ID / Certificate'
                                    : 'Update Document'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ], // End if (!_isBusinessOwner)

                  if (!_isBusinessOwner) ...[
                    const SizedBox(height: 32),
                    _buildLabel(context, 'Study Buddy "Vibe" (Nerd Match)'),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: theme.cardTheme.color,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                            color: theme.dividerColor.withValues(alpha: 0.1)),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.person, size: 20),
                              const SizedBox(width: 8),
                              const Text('Quiet'),
                              Expanded(
                                child: Slider(
                                  value: _studyStyleSocial,
                                  onChanged: (val) =>
                                      setState(() => _studyStyleSocial = val),
                                ),
                              ),
                              const Text('Social'),
                              const SizedBox(width: 8),
                              const Icon(Icons.groups, size: 20),
                            ],
                          ),
                          Row(
                            children: [
                              const Icon(Icons.wb_sunny, size: 20),
                              const SizedBox(width: 8),
                              const Text('Early Bird'),
                              Expanded(
                                child: Slider(
                                  value: _studyStyleTemporal,
                                  onChanged: (val) =>
                                      setState(() => _studyStyleTemporal = val),
                                ),
                              ),
                              const Text('Night Owl'),
                              const SizedBox(width: 8),
                              const Icon(Icons.nightlight_round, size: 20),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 20),
                  _buildLabel(context, 'Bio / About Me'),
                  _buildTextField(context,
                      controller: _bioController,
                      hint: 'Tell others about yourself...',
                      maxLines: 4),

                  const SizedBox(height: 32),

                  // Wallet Button (Keep for everyone)
                  Consumer(
                    builder: (context, ref, child) {
                      final balanceAsync = ref.watch(walletBalanceProvider);
                      return _buildMenuButton(
                        context,
                        icon: Icons.account_balance_wallet_outlined,
                        label: "My Wallet",
                        count: balanceAsync.maybeWhen(
                          data: (val) => null, // We'll show text instead
                          orElse: () => null,
                        ),
                        trailing: balanceAsync.when(
                          data: (val) => Text(
                            "\$${NumberFormat('#,##0.00').format(val)}",
                            style: TextStyle(
                              color: theme.colorScheme.tertiary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          loading: () => const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          error: (_, __) => const Text("\$ --"),
                        ),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (context) => const WalletPage()),
                          );
                        },
                      );
                    },
                  ),

                  // Student Features (Hide for Business)
                  if (!_isBusinessOwner) ...[
                    const SizedBox(height: 16),
                    // My Connections Button
                    _buildMenuButton(
                      context,
                      icon: Icons.people,
                      label: "My Connections",
                      count: _connectionCount,
                      countColor: theme.primaryColor,
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const ConnectionsPage()),
                        );
                        _fetchConnectionCount();
                      },
                    ),

                    const SizedBox(height: 16),

                    // Requests Button
                    _buildMenuButton(
                      context,
                      icon: Icons.notifications_active,
                      label: "Manage Requests",
                      count: _pendingRequestCount,
                      countColor: theme.colorScheme.error,
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const RequestsPage()),
                        );
                        _fetchPendingRequestCount();
                      },
                    ),

                    const SizedBox(height: 16),

                    // My Chats Button
                    _buildMenuButton(
                      context,
                      icon: Icons.chat_bubble_outline,
                      label: "My Chats",
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const ConversationsPage()),
                        );
                      },
                    ),

                    const SizedBox(height: 16),

                    // My Schedule Button
                    _buildMenuButton(
                      context,
                      icon: Icons.calendar_today,
                      label: "My Schedule",
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const SchedulePage()),
                        );
                      },
                    ),

                    const SizedBox(height: 16),

                    // My Reviews Button
                    _buildMenuButton(
                      context,
                      icon: Icons.history_edu,
                      label: "My Reviews",
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const ReviewsHistoryPage()),
                        );
                      },
                    ),
                  ],

                  const SizedBox(height: 16),

                  // Manage Education Button
                  if (!_isBusinessOwner)
                    _buildMenuButton(
                      context,
                      icon: Icons.school,
                      label: "Manage Education",
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) =>
                                  const UniversitySelectionPage()),
                        );
                        _loadProfile();
                      },
                    ),

                  const SizedBox(height: 16),

                  // Help Center Button
                  _buildMenuButton(
                    context,
                    icon: Icons.help_outline,
                    label: "Help Center",
                    onTap: _showHelpDialog,
                  ),

                  const SizedBox(height: 32),

                  // Save Button
                  SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: FilledButton(
                      onPressed: _saveProfile,
                      style: FilledButton.styleFrom(
                        backgroundColor: uniColor,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                      child: const Text('Save Changes',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white)),
                    ),
                  ),

                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }

  Widget _buildTextField(BuildContext context,
      {required TextEditingController controller,
      required String hint,
      TextInputType? keyboardType,
      int maxLines = 1,
      bool readOnly = false,
      Function(String)? onChanged}) {
    final theme = Theme.of(context);
    return TextField(
      controller: controller,
      readOnly: readOnly,
      keyboardType: keyboardType,
      maxLines: maxLines,
      onChanged: onChanged,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(
            color: theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.5)),
        filled: true,
        fillColor:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide:
              BorderSide(color: theme.dividerColor.withValues(alpha: 0.1)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: theme.primaryColor, width: 1.5),
        ),
      ),
    );
  }

  Widget _buildLabel(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.primaryColor,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildMenuButton(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    int? count,
    Color? countColor,
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.2)),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        child: Row(
          children: [
            Icon(icon, color: theme.iconTheme.color),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label,
                  style: TextStyle(color: theme.textTheme.bodyLarge?.color)),
            ),
            if (count != null && count > 0) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: countColor?.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: countColor ?? Colors.grey)),
                child: Text(
                  '$count',
                  style: TextStyle(
                    color: countColor,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
            if (trailing != null) trailing,
            if (trailing == null)
              Icon(Icons.chevron_right,
                  size: 16,
                  color: theme.iconTheme.color?.withValues(alpha: 0.3)),
          ],
        ),
      ),
    );
  }
}
