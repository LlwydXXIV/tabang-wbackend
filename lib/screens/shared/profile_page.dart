import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:printing/printing.dart';

import '../../core/models.dart';
import '../../core/pdf_export.dart';
import '../../core/app_repo.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/account_warning.dart';
import '../../widgets/chapter_identity.dart';
import '../../widgets/layout.dart';
import '../../widgets/common.dart';
import '../../widgets/photo.dart';
import '../../widgets/tabang_dropdown.dart';

/// Donor / recipient profile.
///
/// Shows the signed-in user's own record: donation history, eligibility
/// status with the live cooldown countdown, and editable contact details.
/// The previous build hardcoded one demo name for every user.
class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.user,
    this.onUserUpdated,
  });

  final AppUser user;
  final ValueChanged<AppUser>? onUserUpdated;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final TabangRepository _repo = TabangRepository.instance;
  AppUser? _profileOverride;

  @override
  void initState() {
    super.initState();
    _repo.addListener(_refresh);
  }

  @override
  void dispose() {
    _repo.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  AppUser get _user {
    // In live mode, the authenticated profile passed by the root shell is the
    // source of truth. The in-memory repository may contain demo records with
    // the same identity key but incomplete name fields; preferring it here
    // makes a real user's first and last name disappear from this screen.
    final override = _profileOverride;
    if (override != null) return override;
    if (AppRepository.isLive) return widget.user;
    return _repo.userById(widget.user.id) ?? widget.user;
  }

  @override
  void didUpdateWidget(covariant ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.id != widget.user.id) {
      _profileOverride = null;
    }
  }


  void _previewMemberPdf(BuildContext context, AppUser user) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (previewContext) => Scaffold(
          appBar: AppBar(title: const Text('Member document preview')),
          body: PdfPreview(
            build: (_) => buildMemberProfilePdfBytes(user),
            canChangePageFormat: false,
            canChangeOrientation: false,
            allowPrinting: false,
            allowSharing: false,
            maxPageWidth: 760,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = _user;
    final isDonor = user.role == UserRole.donor;
    final fullName = user.fullName.trim();
    final alias = user.alias.trim();
    final profileHandle = fullName.isNotEmpty
        ? fullName
        : alias.isNotEmpty
        ? '@$alias'
        : 'Account';
    final warnings = _repo.warningsFor(user.id);

    return SingleChildScrollView(
      padding: context.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeader(
            title: 'Profile',
            subtitle: 'Your account, donation history and eligibility.',
            actions: [

              OutlinedButton.icon(
                onPressed: () => _showAvatarPicker(context, user),
                icon: const Icon(Icons.face_outlined, size: 15),
                label: const Text('Change avatar'),
              ),
              OutlinedButton.icon(
                onPressed: () => _showEditDialog(context),
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text('Edit profile'),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.xl),

          // Identity card
          SurfaceCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: 'Change profile photo',
                  child: InkWell(
                    onTap: () => _showAvatarPicker(context, user),
                    borderRadius: BorderRadius.circular(34),
                    child: Stack(
                      children: [
                        ClipOval(
                          child: SizedBox(
                            width: 60,
                            height: 60,
                            child: TabangPhoto(
                              user.photoAsset,
                              semanticLabel: '${user.alias} profile photo',
                              creditLabel: user.alias,
                              fallbackIcon: Icons.person_outline,
                              fallbackIconSize: 26,
                            ),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              color: TabangColors.crimson,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: context.surface,
                                width: 2,
                              ),
                            ),
                            child: const Icon(
                              Icons.edit,
                              size: 11,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (user.warningCount > 0)
                          Positioned(
                            right: 0,
                            top: 0,
                            child: Tooltip(
                              message:
                                  '${user.warningCount} active account '
                                  'warning${user.warningCount == 1 ? '' : 's'}',
                              child: Container(
                                width: 18,
                                height: 18,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: warningInk(context),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: context.surface,
                                    width: 2,
                                  ),
                                ),
                                child: const Icon(
                                  Icons.priority_high_rounded,
                                  size: 11,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: TabangSpace.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profileHandle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          color: context.textColor,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        user.role.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: context.textMuted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        user.email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: context.textMuted,
                        ),
                      ),
                      if (isDonor && user.bloodType != null) ...[
                        const SizedBox(height: TabangSpace.sm),
                        BloodTypeChip(user.bloodType!, size: 34),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: TabangSpace.sm),
                StatusPill(
                  user.status.label,
                  tone: toneForAccount(user.status),
                  dense: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: TabangSpace.lg),

          if (!user.role.isAdminSide) ...[
            SurfaceCard(
              child: Row(
                children: [
                  const Icon(
                    Icons.picture_as_pdf_outlined,
                    color: TabangColors.crimson,
                    size: 25,
                  ),
                  const SizedBox(width: TabangSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Member PDF',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: context.textColor,
                          ),
                        ),
                        Text(
                          'Preview your TABANG profile document.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _previewMemberPdf(context, user),
                    icon: const Icon(Icons.visibility_outlined, size: 15),
                    label: const Text('Preview PDF'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: TabangSpace.lg),
          ],

          if (user.warningCount > 0) ...[
            AccountWarningNotice(user: user, warnings: warnings),
            const SizedBox(height: TabangSpace.lg),
          ],

          _buildAccountStanding(context, user, warnings),
          const SizedBox(height: TabangSpace.lg),

          if (user.role.isAdminSide) ...[
            _buildChapterAffiliationCard(context, user),
            const SizedBox(height: TabangSpace.lg),
          ],

          if (isDonor) ...[
            _buildStatsRow(context, user),
            const SizedBox(height: TabangSpace.lg),
          ],

          _buildDetailsCard(context, user),
          const SizedBox(height: TabangSpace.lg),
          _buildPrivacyCard(context, user),
        ],
      ),
    );
  }

  /// The account's moderation standing: status, active ladder and every
  /// warning message. This used to live in Settings, but it belongs on the page
  /// that already shows the account's own record and the warning banner.
  Widget _buildAccountStanding(
    BuildContext context,
    AppUser user,
    List<AccountWarning> warnings,
  ) {
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Account standing'),
          Text(
            warnings.isEmpty
                ? 'No moderation warnings are on this account.'
                : 'The warnings on this account, why they were issued and '
                      'what happens next.',
            style: TextStyle(fontSize: 12, color: context.textMuted),
          ),
          const SizedBox(height: TabangSpace.md),
          _detailRow(context, 'Status', user.status.label),
          _detailRow(context, 'Active warnings', '${user.warningCount} of 3'),
          if (warnings.isEmpty)
            Text(
              'No warning messages have been recorded. Keep your contact '
              'details current and cancel a booked slot if you cannot attend.',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: context.textMuted,
              ),
            )
          else ...[
            const SizedBox(height: TabangSpace.xs),
            for (final warning in warnings)
              AccountWarningTile(warning: warning),
            if (user.warningCount > 0) ...[
              const SizedBox(height: TabangSpace.xs),
              const WarningGuidance(
                title: 'What another warning would mean',
                lines: warningConsequences,
                icon: Icons.shield_outlined,
              ),
              const SizedBox(height: TabangSpace.sm),
              const WarningGuidance(
                title: 'What you can do now',
                lines: warningNextSteps,
                icon: Icons.check_circle_outline,
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// Privacy & data moved here from Settings: this is the page that shows the
  /// account's own record, so the explanation of what other people can see
  /// belongs beside it.
  Widget _buildPrivacyCard(BuildContext context, AppUser user) {
    final publicIdentityNote = user.showRealName
        ? 'Your chosen username is visible on supported public identity surfaces.'
        : 'Other people currently see your role ID, ${user.mapHandle}. This is the default setting.';
    return SurfaceCard(
      padding: const EdgeInsets.all(TabangSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Privacy & data'),
          const SizedBox(height: TabangSpace.xs),
          Text(
            'Aligned with RA 10173 (Data Privacy Act).',
            style: TextStyle(fontSize: 12, color: context.textMuted),
          ),
          const SizedBox(height: TabangSpace.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.shield_outlined, size: 15, color: context.textMuted),
              const SizedBox(width: TabangSpace.sm),
              Expanded(
                child: Text(
                  'Your profile keeps your name private. $publicIdentityNote '
                  'You can change this in Settings. When public username sharing '
                  'is off, a mutual reveal can still share your real name in that '
                  'conversation. Phone numbers and other private contact details '
                  'always require bilateral consent.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: context.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.md),
          _detailRow(context, 'Your name', user.fullName),
          _detailRow(context, 'Public identity', user.mapHandle),
          _detailRow(context, 'Account nickname', user.alias),
          _detailRow(context, 'Account type', user.role.label),
          _detailRow(
            context,
            'Visibility',
            user.isAvailable
                ? 'Listed in the donor directory'
                : 'Hidden from the donor directory',
          ),
          const SizedBox(height: TabangSpace.sm),
          Text(
            'Your account, requests, inventory and messages are stored in the '
            'live TABANG backend. This deployment does not synchronize with '
            'hospital EHRs, blood-bank instruments or Philippine Red Cross systems.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.55,
              color: context.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  /// Staff and admin are the people behind the chapter account. The card makes
  /// that official identity explicit: user-facing replies are posted as the
  /// organization, not as a personal alias.
  Widget _buildChapterAffiliationCard(BuildContext context, AppUser user) {
    return SurfaceCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ChapterMark(size: 42),
          const SizedBox(width: TabangSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        TabangRepository.chapterName,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: context.textColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    const VerifiedBadge(size: 15),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${user.role.label} · ${TabangRepository.chapterSubtitle}',
                  style: TextStyle(fontSize: 12, color: context.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  'Replies you send in chapter threads are posted under this '
                  'organization identity. On other supported public surfaces, '
                  'your display name follows the privacy setting in Settings.',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: context.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Donation summary tiles.
  ///
  /// Four tiles used to be forced into a single Row, which crushed each one to
  /// ~85 px on a phone and clipped the values. They now wrap two-up on
  /// narrow screens and four-up once there is room.
  Widget _buildStatsRow(BuildContext context, AppUser user) {
    final tiles = <Widget>[
      MetricTile(
        label: 'Total donations',
        value: '${user.totalDonations}',
        icon: Icons.favorite_outline,
        tone: Tone.brand,
      ),
      MetricTile(
        label: 'Last donated',
        value: user.lastDonationDate == null
            ? '—'
            : formatDate(user.lastDonationDate!),
        icon: Icons.event_outlined,
        tone: Tone.info,
      ),
      MetricTile(
        label: 'Warnings',
        value: '${user.warningCount}',
        icon: Icons.flag_outlined,
        tone: user.warningCount == 0 ? Tone.success : Tone.warning,
      ),
      MetricTile(
        label: 'Blood card',
        value: user.bloodCardVerified ? 'Verified' : 'Pending',
        icon: Icons.badge_outlined,
        tone: user.bloodCardVerified ? Tone.success : Tone.info,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = TabangSpace.md;
        final columns = constraints.maxWidth >= 720 ? 4 : 2;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final tile in tiles) SizedBox(width: width, child: tile),
          ],
        );
      },
    );
  }

  Widget _buildDetailsCard(BuildContext context, AppUser user) {
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Account details',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: context.textColor,
            ),
          ),
          const SizedBox(height: TabangSpace.md),
          _detailRow(context, 'Contact number', user.phone),
          _detailRow(context, 'Barangay', user.barangay),
          if (user.bloodType != null)
            _detailRow(context, 'Blood type', user.bloodType!.label),
          if (user.role == UserRole.donor && user.weightKg != null)
            _detailRow(
              context,
              'Weight',
              '${user.weightKg!.toStringAsFixed(1)} kg',
            ),
          if (user.birthDate != null)
            _detailRow(
              context,
              'Birth date',
              '${formatDate(user.birthDate!)}'
                  '${user.age != null ? ' (${user.age} years)' : ''}',
            ),
          _detailRow(context, 'Registered', formatDate(user.registeredOn)),
          if (user.suspensionReason != null)
            _detailRow(context, 'Suspension reason', user.suspensionReason!),
          const SizedBox(height: TabangSpace.xs),
          Text(
            'Your public name setting is separate from contact sharing. Your '
            'phone number and other private contact details are shared only '
            'after both people accept an identity reveal in Messages.',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: context.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: context.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: context.textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Separate avatar sets keep chapter staff visually distinct from community
  /// accounts. The current photo is always included so an older choice remains
  /// visible and selectable.
  List<String> _avatarOptions(AppUser user) {
    final assets = <String>[
      for (
        var i = user.role.isAdminSide ? 37 : 1;
        i <= (user.role.isAdminSide ? 48 : 36);
        i++
      )
        'assets/images/avatars/avatar_${i.toString().padLeft(3, '0')}.png',
    ];
    final current = user.photoAsset;
    if (current != null && !assets.contains(current)) {
      assets.insert(0, current);
    }
    return assets;
  }

  void _showAvatarPicker(BuildContext context, AppUser user) {
    final assets = _avatarOptions(user);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose your profile photo'),
        // A fixed box keeps AlertDialog's intrinsic-width pass away from the
        // scrollable grid, which does not support intrinsic dimensions.
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 48)
              .clamp(220, 430)
              .toDouble(),
          height: (MediaQuery.sizeOf(dialogContext).height * 0.48)
              .clamp(180, 330)
              .toDouble(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user.role.isAdminSide
                    ? 'Chapter staff and administrators pick from a separate '
                          'set so internal accounts are easy to recognise.'
                    : 'Pick the illustration other members see beside your '
                          'alias. Your real photo is never required.',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: dialogContext.textMuted,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => _pickAndUploadProfilePhoto(
                    context,
                    user,
                    pickerContext: dialogContext,
                  ),
                  icon: const Icon(Icons.upload_outlined, size: 17),
                  label: const Text('Upload a photo'),
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 66,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemCount: assets.length,
                  itemBuilder: (context, i) {
                    final asset = assets[i];
                    final selected = asset == user.photoAsset;
                    return Tooltip(
                      message: selected ? 'Current photo' : 'Use this photo',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(40),
                        onTap: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final updated = user.copyWith(photoAsset: asset);
                          if (AppRepository.isLive) {
                            try {
                              final saved = await AppRepository.supabase!
                                  .updateOwnProfilePhoto(asset);
                              if (!mounted || !dialogContext.mounted) return;
                              setState(() => _profileOverride = saved);
                              widget.onUserUpdated?.call(saved);
                              Navigator.pop(dialogContext);
                              messenger.showSnackBar(
                                const TabangSnackBar(
                                  content: Text('Profile picture updated.'),
                                ),
                              );
                            } catch (error) {
                              messenger.showSnackBar(
                                TabangSnackBar(
                                  content: Text(
                                    'Could not update profile picture: $error',
                                  ),
                                ),
                              );
                            }
                            return;
                          }
                          _repo.updateUser(updated);
                          widget.onUserUpdated?.call(updated);
                          _repo.logProfileActivity(
                            userId: user.id,
                            kind: ActivityKind.avatar,
                            summary: 'Changed their profile photo',
                          );
                          Navigator.pop(dialogContext);
                          messenger.showSnackBar(
                            const TabangSnackBar(
                              content: Text('Profile photo updated.'),
                            ),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: selected
                                ? TabangColors.crimsonSoft
                                : Colors.transparent,
                            border: Border.all(
                              color: selected
                                  ? TabangColors.crimson
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: ClipOval(
                            child: TabangPhoto(
                              asset,
                              semanticLabel: 'Profile photo option ${i + 1}',
                              creditLabel: 'TABANG bundled avatar',
                              fallbackIcon: Icons.person_outline,
                              fallbackIconSize: 20,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndUploadProfilePhoto(
    BuildContext context,
    AppUser user, {
    required BuildContext pickerContext,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (!mounted || file == null) return;
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty) {
        throw StateError('The selected image could not be read.');
      }
      if (bytes.length > 5 * 1024 * 1024) {
        throw ArgumentError('Choose an image smaller than 5 MB.');
      }
      final extension = (file.extension ?? '').toLowerCase();
      if (!const {'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
        throw ArgumentError('Choose a JPG, PNG or WebP image.');
      }
      if (!context.mounted) return;
      final cropped = await _showPhotoCropper(context, bytes);
      if (cropped == null || !mounted || !pickerContext.mounted) return;
      if (!AppRepository.isLive) {
        throw StateError(
          'Photo uploads require a connected TABANG account. You can still '
          'choose one of the bundled profile illustrations in demo mode.',
        );
      }

      final storagePath = await AppRepository.supabase!.uploadProfilePhoto(
        bytes: cropped,
        extension: 'png',
        contentType: 'image/png',
      );
      final saved = await AppRepository.supabase!.updateOwnProfilePhoto(
        storagePath,
      );
      if (!mounted) return;
      setState(() => _profileOverride = saved);
      widget.onUserUpdated?.call(saved);
      if (pickerContext.mounted) Navigator.pop(pickerContext);
      messenger.showSnackBar(
        const TabangSnackBar(content: Text('Profile photo uploaded.')),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        TabangSnackBar(content: Text('Photo upload failed: $error')),
      );
    }
  }

  Future<Uint8List?> _showPhotoCropper(
    BuildContext context,
    Uint8List bytes,
  ) {
    final boundaryKey = GlobalKey();
    return showDialog<Uint8List>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Position your profile photo'),
        content: SizedBox(
          width: MediaQuery.sizeOf(dialogContext).width.clamp(220, 300).toDouble(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Pinch or scroll to zoom, then drag to position the part '
                'you want in the square.',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 16),
              Center(
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: ClipRect(
                    child: SizedBox(
                      width: 220,
                      height: 220,
                      child: InteractiveViewer(
                        constrained: false,
                        minScale: 0.6,
                        maxScale: 3.5,
                        boundaryMargin: const EdgeInsets.all(150),
                        child: Image.memory(
                          bytes,
                          width: 320,
                          height: 320,
                          fit: BoxFit.cover,
                          filterQuality: FilterQuality.high,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () async {
              try {
                final renderObject =
                    boundaryKey.currentContext?.findRenderObject();
                if (renderObject is! RenderRepaintBoundary) {
                  throw StateError('The photo crop preview is not ready.');
                }
                final image = await renderObject.toImage(pixelRatio: 2);
                final data = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                image.dispose();
                if (data == null) {
                  throw StateError('Could not create the cropped image.');
                }
                if (dialogContext.mounted) {
                  Navigator.pop(
                    dialogContext,
                    data.buffer.asUint8List(
                      data.offsetInBytes,
                      data.lengthInBytes,
                    ),
                  );
                }
              } catch (error) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    TabangSnackBar(content: Text('Could not crop image: $error')),
                  );
                }
              }
            },
            icon: const Icon(Icons.check, size: 16),
            label: const Text('Use photo'),
          ),
        ],
      ),
    );
  }

  void _showEditDialog(BuildContext context) {
    final formKey = GlobalKey<FormState>();
    final user = _user;

    final firstNameController = TextEditingController(text: user.firstName);
    final middleNameController = TextEditingController(
      text: user.middleName ?? '',
    );
    final lastNameController = TextEditingController(text: user.lastName);
    final aliasController = TextEditingController(text: user.alias);
    final phoneController = TextEditingController(text: user.phone);
    final weightController = TextEditingController(
      text: user.weightKg?.toStringAsFixed(1) ?? '',
    );
    var barangay = user.barangay;
    var bloodType = user.bloodType;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Edit profile'),
          content: SizedBox(
            width: 420,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Builder(
                      builder: (context) {
                        final firstNameField = TextFormField(
                          controller: firstNameController,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(
                            labelText: 'First name',
                            helperText:
                                'Public-name visibility is controlled separately in Settings',
                          ),
                          validator: (v) => (v == null || v.trim().isEmpty)
                              ? 'Enter your first name'
                              : null,
                        );
                        final lastNameField = TextFormField(
                          controller: lastNameController,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(
                            labelText: 'Last name',
                          ),
                          validator: (v) => (v == null || v.trim().isEmpty)
                              ? 'Enter your last name'
                              : null,
                        );

                        return Column(
                          children: [
                            firstNameField,
                            const SizedBox(height: TabangSpace.md),
                            lastNameField,
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: middleNameController,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Middle name (optional)',
                        helperText: 'Leave blank if you have none',
                      ),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: aliasController,
                      decoration: const InputDecoration(
                        labelText: 'Alias',
                        helperText:
                            'Your account nickname; public identity is controlled in Settings',
                      ),
                      validator: (v) => (v == null || v.trim().length < 2)
                          ? 'Choose an alias'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Contact number',
                        helperText:
                            'Shared only after a mutual identity reveal',
                      ),
                      validator: (v) => (v == null || v.trim().length < 7)
                          ? 'Enter a contact number'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<String>(
                      initialValue: barangay,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Barangay'),
                      items: DigosBarangays.all
                          .map(
                            (b) => DropdownMenuItem(value: b, child: Text(b)),
                          )
                          .toList(),
                      onChanged: (v) =>
                          setDialogState(() => barangay = v ?? barangay),
                    ),
                    if (user.role == UserRole.donor) ...[
                      const SizedBox(height: TabangSpace.md),
                      TabangDropdown<BloodType>(
                        initialValue: bloodType,
                        decoration: const InputDecoration(
                          labelText: 'Blood type',
                        ),
                        items: BloodType.values
                            .map(
                              (t) => DropdownMenuItem(
                                value: t,
                                child: Text(t.label),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => bloodType = v ?? bloodType),
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: weightController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Weight (kg)',
                          helperText: 'At least 50 kg is required to donate',
                        ),
                        validator: (v) {
                          if (user.role != UserRole.donor) return null;
                          final weight = double.tryParse(v?.trim() ?? '');
                          if (weight == null) return 'Enter your weight';
                          if (weight < 20 || weight > 300) {
                            return 'Enter a weight between 20 and 300 kg';
                          }
                          return null;
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final newFirst = firstNameController.text.trim();
                final newMiddle = middleNameController.text.trim();
                final newLast = lastNameController.text.trim();
                final newAlias = aliasController.text.trim();
                final newPhone = phoneController.text.trim();
                final newWeight = user.role == UserRole.donor
                    ? double.tryParse(weightController.text.trim())
                    : null;
                final typeChanged =
                    user.role == UserRole.donor && bloodType != user.bloodType;

                // The audit entry names the fields, so the console can show
                // what changed instead of just "profile updated".
                final changed = <String>[
                  if (newFirst != user.firstName) 'first name',
                  if (newMiddle != (user.middleName ?? '')) 'middle name',
                  if (newLast != user.lastName) 'last name',
                  if (newAlias != user.alias) 'alias',
                  if (newPhone != user.phone) 'contact number',
                  if (barangay != user.barangay) 'barangay',
                  if (bloodType != user.bloodType) 'blood type',
                  if (user.role == UserRole.donor && newWeight != user.weightKg)
                    'weight',
                ];

                final updated = user.copyWith(
                  firstName: newFirst,
                  middleName: newMiddle.isEmpty ? null : newMiddle,
                  clearMiddleName: newMiddle.isEmpty,
                  lastName: newLast,
                  alias: newAlias,
                  phone: newPhone,
                  barangay: barangay,
                  bloodType: bloodType,
                  weightKg: newWeight,
                  status: typeChanged ? AccountStatus.unverified : null,
                  bloodCardVerified: typeChanged ? false : null,
                );

                if (AppRepository.isLive) {
                  try {
                    final saved = await AppRepository.supabase!
                        .updateOwnProfile(updated);
                    if (!mounted || !dialogContext.mounted) return;
                    setState(() => _profileOverride = saved);
                    widget.onUserUpdated?.call(saved);
                    Navigator.pop(dialogContext);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const TabangSnackBar(
                        content: Text('Profile details updated.'),
                      ),
                    );
                  } catch (error) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      TabangSnackBar(
                        content: Text('Profile update failed: $error'),
                      ),
                    );
                  }
                  return;
                }

                _repo.updateUser(updated);
                widget.onUserUpdated?.call(updated);
                _repo.logProfileActivity(
                  userId: user.id,
                  kind: ActivityKind.profile,
                  summary: changed.isEmpty
                      ? 'Saved profile details'
                      : 'Updated ${changed.join(', ')}',
                );
                Navigator.pop(dialogContext);
                if (typeChanged) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const TabangSnackBar(
                      content: Text(
                        'Blood type changed. Your blood card must be '
                        're-verified by chapter staff before matching.',
                      ),
                    ),
                  );
                }
              },
              child: const Text('Save changes'),
            ),
          ],
        ),
      ),
    );
  }
}
