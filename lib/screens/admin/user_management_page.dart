import '../../core/app_repo.dart';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/auth.dart';
import '../../core/eligibility.dart';
import '../../core/document_permissions.dart';
import '../../core/models.dart';
import '../../core/manila_calendar.dart';
import '../../core/pdf_export.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/layout.dart';
import '../../widgets/common.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/photo.dart';
import '../donor/chat_page.dart';
import 'chat_moderation_page.dart';
import '../../widgets/tabang_dropdown.dart';
import '../../widgets/tabang_pdf_preview_page.dart';

/// User management for chapter staff.
///
/// Staff can review and approve donor applications, issue warnings, suspend
/// and reinstate accounts, and record donations. Verification is only available
/// through an active donor application. Role authorization is enforced
/// here as well as in the shell: staff cannot manage their own account or any
/// staff/admin account. Only an admin can manage another staff member. Actions
/// mutate the shared repository, so a suspension immediately removes that donor
/// from the directory and from eligibility.
class UserManagementPage extends StatefulWidget {
  const UserManagementPage({
    super.key,
    required this.currentUser,
    this.onOpenMessages,
  });

  final AppUser currentUser;

  /// Opens the shell's Messages tab on one conversation. When null (a hosted
  /// page in tests) the page falls back to pushing its own chat route.
  final ValueChanged<String>? onOpenMessages;

  @override
  State<UserManagementPage> createState() => _UserManagementPageState();
}

class _UserManagementPageState extends State<UserManagementPage> {
  final TabangRepository _repo = TabangRepository.instance;
  final TextEditingController _search = TextEditingController();
  final ValueNotifier<int> _profileRevision = ValueNotifier<int>(0);

  List<AppUser>? _liveUsers;
  List<DonorApplication> _liveApplications = const [];
  final Map<String, List<AccountWarning>> _liveWarningsByUser = {};
  final Map<String, List<ActivityEvent>> _liveActivityByUser = {};
  bool _loading = true;
  bool _loadInFlight = false;
  bool _reloadQueued = false;
  String? _loadError;
  Future<void> Function()? _detachStaffData;

  int _section = 0;
  AccountStatus? _statusFilter;
  UserRole? _roleFilter;
  String _query = '';

  @override
  void initState() {
    super.initState();
    if (!AppRepository.isLive) _repo.addListener(_refresh);

    if (AppRepository.isLive) {
      _detachStaffData = AppRepository.supabase!.listenToStaffUserData(() {
        if (mounted) _queueUsersReload();
      });
    }

    _loadUsers();
  }

  void _queueUsersReload() {
    if (!mounted) return;
    if (_loadInFlight) {
      _reloadQueued = true;
      return;
    }
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    if (!AppRepository.isLive) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (_loadInFlight) {
      _reloadQueued = true;
      return;
    }

    _loadInFlight = true;
    if (mounted) {
      setState(() {
        _loading = _liveUsers == null;
        _loadError = null;
      });
    }
    try {
      final backend = AppRepository.supabase;
      if (backend == null) {
        throw StateError('The Supabase connection is unavailable.');
      }
      final results = await Future.wait([
        backend.getAllUsers(),
        backend.donorApplicationsForStaff(),
      ]);
      final users = results[0] as List<AppUser>;
      final applications = results[1] as List<DonorApplication>;
      if (mounted) {
        setState(() {
          _liveUsers = users;
          // Keep the complete registration history visible. Staff/admin
          // must be able to correct verified and rejected applications too.
          _liveApplications = applications
              .where((application) => !application.isCancelled)
              .toList(growable: false);
          _loadError = null;
          _loading = false;
        });
        _profileRevision.value++;
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to load users and donor registrations: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _loadError =
              'Could not refresh accounts. Your last loaded data is still shown.';
          _loading = false;
        });
      }
    } finally {
      _loadInFlight = false;
      if (mounted && _reloadQueued) {
        _reloadQueued = false;
        _loadUsers();
      }
    }
  }

  @override
  void dispose() {
    if (!AppRepository.isLive) _repo.removeListener(_refresh);

    final detachStaffData = _detachStaffData;
    _detachStaffData = null;
    if (detachStaffData != null) {
      detachStaffData().ignore();
    }

    _search.dispose();
    _profileRevision.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  AppUser? _userById(String userId) {
    if (AppRepository.isLive) {
      for (final user in _liveUsers ?? const <AppUser>[]) {
        if (user.id == userId) return user;
      }
      return null;
    }
    return _repo.userById(userId);
  }

  bool _matchesUser(AppUser user, {AccountStatus? status, UserRole? role}) {
    if (status != null && user.status != status) return false;
    if (role != null && user.role != role) return false;
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      final matches =
          user.fullName.toLowerCase().contains(q) ||
          user.alias.toLowerCase().contains(q) ||
          user.email.toLowerCase().contains(q) ||
          user.barangay.toLowerCase().contains(q);
      if (!matches) return false;
    }
    return true;
  }

  int _userCount(
    List<AppUser> sourceUsers, {
    AccountStatus? status,
    UserRole? role,
  }) {
    return sourceUsers
        .where((u) => _matchesUser(u, status: status, role: role))
        .length;
  }

  /// Self-service and privilege escalation guard.
  ///
  /// A staff account must never be able to suspend, warn, verify or record a
  /// donation for itself, another staff account, or an admin. An admin can
  /// manage staff and community accounts but still cannot act on itself.
  bool _canManage(AppUser user) {
    if (user.id == widget.currentUser.id) return false;
    switch (widget.currentUser.role) {
      case UserRole.admin:
        return true;
      case UserRole.staff:
        return user.role == UserRole.user ||
            user.role == UserRole.donor ||
            user.role == UserRole.recipient;
      case UserRole.user:
      case UserRole.donor:
      case UserRole.recipient:
        return false;
    }
  }

  String? _protectedLabel(AppUser user) {
    if (user.id == widget.currentUser.id) return 'This is you';
    if (!_canManage(user)) return 'Protected';
    return null;
  }

  /// Walk-in account creation.
  ///
  /// Every field is a fixed choice or an obvious text box, matching the same
  /// registration data. Role options follow the privilege rules: staff may
  /// create community accounts, and only an admin sees the staff option.
  void _showCreateUserDialog(BuildContext context) {
    if (AppRepository.isLive) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text(
            'Live account provisioning must be completed through the '
            'authorized Supabase account workflow.',
          ),
        ),
      );
      return;
    }
    final actor = _repo.userById(widget.currentUser.id) ?? widget.currentUser;
    final formKey = GlobalKey<FormState>();
    final firstNameController = TextEditingController();
    final middleNameController = TextEditingController();
    final lastNameController = TextEditingController();
    final aliasController = TextEditingController();
    final emailController = TextEditingController();
    final phoneController = TextEditingController();
    final weightController = TextEditingController();

    var role = UserRole.donor;
    var barangay = DigosBarangays.all.first;
    BloodType? bloodType;
    DateTime? birthDate;
    String? error;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final isDonor = role == UserRole.donor;
          return AlertDialog(
            title: const Text('Create account'),
            content: SizedBox(
              width: 460,
              child: Form(
                key: formKey,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'For walk-in donors and patient representatives. '
                        'TABANG generates a temporary password and shows it '
                        'once for you to hand over.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.5,
                          color: context.textMuted,
                        ),
                      ),
                      const SizedBox(height: TabangSpace.lg),
                      TabangDropdown<UserRole>(
                        initialValue: role,
                        decoration: const InputDecoration(labelText: 'Role'),
                        items: [
                          const DropdownMenuItem(
                            value: UserRole.donor,
                            child: Text('Voluntary Donor'),
                          ),
                          const DropdownMenuItem(
                            value: UserRole.recipient,
                            child: Text('Recipient / Patient Representative'),
                          ),
                          if (actor.role == UserRole.admin)
                            const DropdownMenuItem(
                              value: UserRole.staff,
                              child: Text('Clinical Personnel'),
                            ),
                        ],
                        onChanged: (v) => setDialogState(() {
                          role = v ?? UserRole.donor;
                          error = null;
                        }),
                      ),
                      const SizedBox(height: TabangSpace.md),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: firstNameController,
                              textCapitalization: TextCapitalization.words,
                              decoration: const InputDecoration(
                                labelText: 'First name',
                              ),
                              validator: (v) => (v == null || v.trim().isEmpty)
                                  ? 'Enter the first name'
                                  : null,
                            ),
                          ),
                          const SizedBox(width: TabangSpace.md),
                          Expanded(
                            child: TextFormField(
                              controller: lastNameController,
                              textCapitalization: TextCapitalization.words,
                              decoration: const InputDecoration(
                                labelText: 'Last name',
                              ),
                              validator: (v) => (v == null || v.trim().isEmpty)
                                  ? 'Enter the last name'
                                  : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: middleNameController,
                        textCapitalization: TextCapitalization.words,
                        decoration: const InputDecoration(
                          labelText: 'Middle name (optional)',
                          helperText: 'Leave blank if none',
                        ),
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: aliasController,
                        decoration: const InputDecoration(
                          labelText: 'Account nickname',
                          helperText:
                              'Unique account nickname. Other users see the role ID by default; '
                              'public real-name display is controlled in Settings.',
                        ),
                        validator: (v) {
                          final alias = v?.trim() ?? '';
                          if (alias.length < 2) return 'Choose a nickname';
                          final middle = middleNameController.text.trim();
                          final fullName = [
                            firstNameController.text.trim(),
                            if (middle.isNotEmpty) middle,
                            lastNameController.text.trim(),
                          ].where((part) => part.isNotEmpty).join(' ');
                          if (alias.toLowerCase() == fullName.toLowerCase()) {
                            return 'Use a nickname, not the full name';
                          }
                          if (!AppRepository.isLive && _repo.isAliasTaken(alias)) {
                            return 'That nickname is already taken';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: emailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(
                          labelText: 'Email address',
                        ),
                        validator: (v) =>
                            RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                                .hasMatch(v?.trim() ?? '')
                            ? null
                            : 'Enter a valid email',
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: phoneController,
                        keyboardType: TextInputType.phone,
                        decoration: const InputDecoration(
                          labelText: 'Contact number',
                        ),
                        validator: (v) => (v == null || v.trim().length < 7)
                            ? 'Enter a contact number'
                            : null,
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TabangDropdown<String>(
                        initialValue: barangay,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Barangay',
                        ),
                        items: DigosBarangays.all
                            .map(
                              (b) => DropdownMenuItem(value: b, child: Text(b)),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => barangay = v ?? barangay),
                      ),
                      if (isDonor) ...[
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
                          onChanged: (v) => setDialogState(() => bloodType = v),
                          validator: (v) =>
                              v == null ? 'Select the blood type' : null,
                        ),
                        const SizedBox(height: TabangSpace.md),
                        TextFormField(
                          readOnly: true,
                          decoration: const InputDecoration(
                            labelText: 'Birth date',
                            suffixIcon: Icon(Icons.event_outlined, size: 18),
                          ),
                          controller: TextEditingController(
                            text: birthDate == null
                                ? ''
                                : formatDate(birthDate!),
                          ),
                          onTap: () async {
                            final now = DateTime.now();
                            final picked = await showDatePicker(
                              context: dialogContext,
                              initialDate: DateTime(
                                now.year - 25,
                                now.month,
                                now.day,
                              ),
                              firstDate: DateTime(now.year - 100),
                              lastDate: now,
                            );
                            if (picked != null) {
                              setDialogState(() => birthDate = picked);
                            }
                          },
                          validator: (_) => birthDate == null
                              ? 'Select the birth date'
                              : null,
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
                            final weight = double.tryParse(v?.trim() ?? '');
                            if (weight == null || weight < 20 || weight > 300) {
                              return 'Enter a weight between 20 and 300 kg';
                            }
                            return null;
                          },
                        ),
                      ],
                      if (error != null) ...[
                        const SizedBox(height: TabangSpace.md),
                        Text(
                          error!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: TabangColors.danger,
                          ),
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
                onPressed: () {
                  if (!formKey.currentState!.validate()) return;
                  final result = AuthService.instance.adminCreateUser(
                    actorId: actor.id,
                    firstName: firstNameController.text.trim(),
                    middleName: middleNameController.text.trim(),
                    lastName: lastNameController.text.trim(),
                    alias: aliasController.text.trim(),
                    email: emailController.text.trim(),
                    phone: phoneController.text.trim(),
                    barangay: barangay,
                    role: role,
                    bloodType: isDonor ? bloodType : null,
                    birthDate: isDonor ? birthDate : null,
                    weightKg: isDonor
                        ? double.tryParse(weightController.text.trim())
                        : null,
                  );
                  if (!result.ok) {
                    setDialogState(() => error = result.error);
                    return;
                  }
                  Navigator.pop(dialogContext);
                  _showCredentialsDialog(context, result);
                },
                child: const Text('Create account'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showCredentialsDialog(BuildContext context, ManagedUserResult result) {
    final user = result.user!;
    final credentials =
        'Email: ${user.email}\nTemporary password: ${result.password}';

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Account created'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${user.fullName} · ${user.alias}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(TabangSpace.md),
                decoration: BoxDecoration(
                  color: context.surfaceAlt,
                  borderRadius: BorderRadius.circular(TabangRadius.sm),
                ),
                child: SelectableText(
                  credentials,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              Text(
                'This password is shown once and is stored only as a hash. '
                'Ask the user to change it after signing in.',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: context.textMuted,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: credentials));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const TabangSnackBar(content: Text('Credentials copied.')),
                );
              }
            },
            icon: const Icon(Icons.copy_all_outlined, size: 15),
            label: const Text('Copy'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (AppRepository.isLive && _liveUsers == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 34),
              const SizedBox(height: TabangSpace.sm),
              const Text(
                'Live accounts could not be loaded',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                _loadError ?? 'Supabase did not return account records.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: context.textMuted,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              OutlinedButton.icon(
                onPressed: _loadUsers,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final sourceUsers = AppRepository.isLive
        ? _liveUsers!
        : _repo.users;

    return _buildPage(context, sourceUsers);
  }

  Widget _buildPage(BuildContext context, List<AppUser> sourceUsers) {
    final users = sourceUsers
        .where((u) => _matchesUser(u, status: _statusFilter, role: _roleFilter))
        .toList();
    final pending = sourceUsers
        .where((u) => u.status == AccountStatus.unverified)
        .length;

    // Accounts and Moderation are two tabs of one destination: staff discipline
    // an account where they see it, so the moderation queue no longer needs its
    // own sidebar entry.
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            context.pagePadding.left,
            context.pagePadding.top,
            context.pagePadding.right,
            TabangSpace.sm,
          ),
          child: SizedBox(
            width: double.infinity,
            child: DropdownButtonFormField<int>(
              initialValue: _section,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Management section',
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: TabangSpace.md,
                  vertical: TabangSpace.sm,
                ),
              ),
              items: const [
                DropdownMenuItem(
                  value: 0,
                  child: Row(
                    children: [
                      Icon(Icons.people_outline, size: 17),
                      SizedBox(width: TabangSpace.sm),
                      Text('Accounts'),
                    ],
                  ),
                ),
                DropdownMenuItem(
                  value: 1,
                  child: Row(
                    children: [
                      Icon(Icons.gavel_outlined, size: 17),
                      SizedBox(width: TabangSpace.sm),
                      Text('Moderation'),
                    ],
                  ),
                ),
              ],
              onChanged: (value) {
                if (value != null && value != _section) {
                  setState(() => _section = value);
                }
              },
            ),
          ),
        ),
        Expanded(
          child: _section == 0
              ? _buildAccounts(
                  context,
                  users,
                  pending,
                  sourceUsers,
                ) // <-- added sourceUsers
              : ChatModerationPage(
                  currentUser: widget.currentUser,
                  embedded: true,
                ),
        ),
      ],
    );
  }

  Widget _buildAccounts(
    BuildContext context,
    List<AppUser> users,
    int pending,
    List<AppUser> sourceUsers,
  ) {
    return SingleChildScrollView(
      padding: context.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeader(
            title: 'User management',
            subtitle:
                'Verify donors, issue warnings and manage account standing.',
            actions: [
              if (AppRepository.isLive)
                IconButton(
                  tooltip: 'Refresh accounts',
                  onPressed: _loadInFlight ? null : _loadUsers,
                  icon: _loadInFlight && _liveUsers != null
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              if (!AppRepository.isLive)
                OutlinedButton.icon(
                  onPressed: () => _showCreateUserDialog(context),
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 15),
                  label: const Text('Create user'),
                ),
              if (pending > 0)
                StatusPill(
                  '$pending awaiting verification',
                  tone: Tone.warning,
                  icon: Icons.pending_outlined,
                ),
            ],
          ),
          if (AppRepository.isLive && _loadError != null && _liveUsers != null)
            Padding(
              padding: const EdgeInsets.only(top: TabangSpace.sm),
              child: SurfaceCard(
                child: Row(
                  children: [
                    const Icon(
                      Icons.cloud_off_outlined,
                      color: TabangColors.danger,
                      size: 16,
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: Text(
                        _loadError!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textMuted,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _loadInFlight ? null : _loadUsers,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: TabangSpace.xl),

          // Donor registrations submitted from Donor Hub. They are a different
          // queue from account status: the applicant is already a user, staff
          // just has to verify the blood card before they can donate.
          if ((AppRepository.isLive
                  ? _liveApplications
                  : _repo.openDonorApplications)
              .isNotEmpty) ...[
            _buildApplicationsCard(
              context,
              AppRepository.isLive
                  ? _liveApplications
                  : _repo.openDonorApplications,
            ),
            const SizedBox(height: TabangSpace.lg),
          ],

          TabangFilterBar(
            search: TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              style: const TextStyle(fontSize: 12.5),
              decoration: InputDecoration(
                hintText: 'Name, account nickname, email, barangay',
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 17),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 15),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
            trailing: const HelpTip(
              title: 'User filters',
              message:
                  'Search matches the legal name, account nickname, email or '
                  'barangay.\n\n'
                  'Status separates unverified, verified, warned and suspended '
                  'accounts. Role separates community users, donors, recipients, '
                  'staff and admins.\n\n'
                  'Counts beside each option show how many accounts match the '
                  'other active filter.',
            ),
            filters: [
              TabangDropdown<AccountStatus?>(
                initialValue: _statusFilter,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Status',
                  isDense: true,
                ),
                style: TextStyle(fontSize: 12.5, color: context.textColor),
                items: [
                  const DropdownMenuItem<AccountStatus?>(
                    value: null,
                    child: Text('All statuses'),
                  ),
                  ...AccountStatus.values.map(
                    (s) => DropdownMenuItem<AccountStatus?>(
                      value: s,
                      child: Text(s.label),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _statusFilter = v),
                countFor: (value) =>
                    _userCount(sourceUsers, status: value, role: _roleFilter),
              ),
              TabangDropdown<UserRole?>(
                initialValue: _roleFilter,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Role',
                  isDense: true,
                ),
                style: TextStyle(fontSize: 12.5, color: context.textColor),
                items: [
                  const DropdownMenuItem<UserRole?>(
                    value: null,
                    child: Text('All roles'),
                  ),
                  ...UserRole.values.map(
                    (r) => DropdownMenuItem<UserRole?>(
                      value: r,
                      child: Text(r.label),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _roleFilter = v),
                countFor: (value) =>
                    _userCount(sourceUsers, status: _statusFilter, role: value),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.lg),

          if (users.isEmpty)
            const EmptyState(
              icon: Icons.people_outline,
              title: 'No users match these filters',
            )
          else
            ...users.map(
              (u) => Padding(
                padding: const EdgeInsets.only(bottom: TabangSpace.md),
                child: _buildUserCard(context, u),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildApplicationsCard(
    BuildContext context,
    List<DonorApplication> applications,
  ) {
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.how_to_reg_outlined,
                size: 18,
                color: TabangColors.crimson,
              ),
              const SizedBox(width: TabangSpace.sm),
              Expanded(
                child: Text(
                  'Donor registrations',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: context.textColor,
                  ),
                ),
              ),
              StatusPill(
                '${applications.length}',
                tone: Tone.warning,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'This list includes pending, document-requested, verified and rejected '
            'registrations. Staff/admin can still correct the submitted details '
            'and uploaded documents after a decision. Only pending applications '
            'can be verified; complete the in-person screening first.',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: context.textMuted,
            ),
          ),
          const SizedBox(height: TabangSpace.md),
          for (final application in applications)
            _applicationRow(context, application),
        ],
      ),
    );
  }

  Widget _applicationRow(BuildContext context, DonorApplication application) {
    final user = _userById(application.userId);

    return Container(
      margin: const EdgeInsets.only(bottom: TabangSpace.sm),
      padding: const EdgeInsets.all(TabangSpace.md),
      decoration: BoxDecoration(
        color: context.surfaceAlt,
        borderRadius: BorderRadius.circular(TabangRadius.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              BloodTypeChip(user?.bloodType ?? BloodType.oPos, size: 30),
              const SizedBox(width: TabangSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user?.fullName ?? application.userId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    Text(
                      '${user?.alias ?? ''} · ${user?.role.label ?? 'Account'} applicant · '
                      'form ${application.id} · ${formatRelative(application.submittedAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: context.textMuted),
                    ),
                  ],
                ),
              ),
              StatusPill(
                application.status.label,
                tone: switch (application.status) {
                  DonorApplicationStatus.pending => Tone.warning,
                  DonorApplicationStatus.documentsRequested => Tone.info,
                  DonorApplicationStatus.verified => Tone.success,
                  DonorApplicationStatus.rejected => Tone.danger,
                },
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            application.hasExistingCard
                ? 'Already has a PRC donor card'
                      '${application.cardNumber == null ? '' : ' · ${application.cardNumber}'}'
                      ' — verify the card on site'
                : 'Needs a new donor card — full first-time process on site',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: context.textMuted,
            ),
          ),
          if (application.preferredVisit != null)
            Text(
              'Plans to visit ${formatDate(application.preferredVisit!)}',
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: context.textMuted,
              ),
            ),
          if (application.note != null && application.note!.isNotEmpty)
            Text(
              'Note: ${application.note}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: context.textMuted,
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: TabangSpace.sm,
            runSpacing: TabangSpace.sm,
            children: [
              if (application.status == DonorApplicationStatus.pending) ...[
                FilledButton.icon(
                  onPressed: () => _decideApplication(
                    context,
                    application,
                    DonorApplicationStatus.verified,
                    note: 'Verified at the chapter.',
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(
                      horizontal: TabangSpace.md,
                    ),
                  ),
                  icon: const Icon(Icons.verified_outlined, size: 16),
                  label: const Text('Verify donor'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _decideApplication(
                    context,
                    application,
                    DonorApplicationStatus.documentsRequested,
                    note: 'Please present your ID and complete the screening.',
                    requestedDocuments: kDonorRequirements,
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(
                      horizontal: TabangSpace.md,
                    ),
                  ),
                  icon: const Icon(Icons.request_page_outlined, size: 16),
                  label: const Text('Request documents'),
                ),
              ],
              OutlinedButton.icon(
                onPressed: () => _editDonorApplication(context, application),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Edit registration'),
              ),
              TextButton.icon(
                onPressed: () => _showApplicationDetails(context, application),
                icon: const Icon(Icons.article_outlined, size: 16),
                label: const Text('View form'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _decideApplication(
    BuildContext context,
    DonorApplication application,
    DonorApplicationStatus status, {
    String? note,
    List<String>? requestedDocuments,
  }) async {
    try {
      if (AppRepository.isLive) {
        final changed = await AppRepository.supabase!.decideDonorApplication(
          applicationId: application.id,
          status: status,
          note: note,
          requestedDocuments: requestedDocuments,
        );
        if (!changed) {
          throw StateError('The donor application was not updated.');
        }
        await _loadUsers();
      } else {
        _repo.setDonorApplicationStatus(
          application.userId,
          status,
          note: note,
          requestedDocuments: requestedDocuments,
        );
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            status == DonorApplicationStatus.verified
                ? 'Donor verified. They can donate from their next eligible date.'
                : 'Applicant notified: ${status.label.toLowerCase()}.',
          ),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update donor registration: $error'),
        ),
      );
    }
  }

  List<TabangPdfField> _donorApplicationPdfFields(
    DonorApplication application,
    AppUser? user, {
    required List<DonorRegistrationDocument> documents,
    required List<String> missing,
  }) {
    final governmentId = documents.where((document) =>
        document.kind == 'government_id' && document.hasPreview);
    final donorCard = documents.where((document) =>
        document.kind == 'prc_donor_card' && document.hasPreview);
    return [
      TabangPdfField('Applicant', user?.fullName ?? ''),
      TabangPdfField('Public account ID', user?.publicHandle ?? user?.mapHandle ?? ''),
      TabangPdfField('Account nickname', user?.alias ?? ''),
      TabangPdfField('Email', user?.email ?? ''),
      TabangPdfField('Contact number', user?.phone ?? ''),
      TabangPdfField('Barangay', user?.barangay ?? ''),
      TabangPdfField(
        'Blood type',
        user?.bloodType?.label ?? 'Not known yet — chapter screening',
        requiredForExport: false,
      ),
      TabangPdfField('Date of birth', user?.birthDate == null ? '' : formatDate(user!.birthDate!)),
      TabangPdfField('Weight (kg)', user?.weightKg == null ? '' : user!.weightKg!.toStringAsFixed(1)),
      TabangPdfField('Existing PRC donor card', application.hasExistingCard ? 'Yes' : 'No'),
      TabangPdfField(
        'Donor card number',
        application.cardNumber ?? '',
        requiredForExport: application.hasExistingCard,
      ),
      TabangPdfField(
        'Government or school ID attachment',
        governmentId.isEmpty ? '' : governmentId.first.fileName,
      ),
      TabangPdfField(
        'PRC donor card attachment',
        donorCard.isEmpty
            ? (application.hasExistingCard ? '' : 'Not applicable')
            : donorCard.first.fileName,
        requiredForExport: application.hasExistingCard,
      ),
      TabangPdfField(
        'Preferred visit',
        application.preferredVisit == null ? '' : formatDate(application.preferredVisit!),
        requiredForExport: false,
      ),
      TabangPdfField('Submitted', formatDateTime(application.submittedAt)),
      TabangPdfField('Current status', application.status.label),
      TabangPdfField('Applicant note', application.note ?? '', requiredForExport: false),
      TabangPdfField(
        'Documents requested',
        application.requestedDocuments.isEmpty ? 'None' : application.requestedDocuments.join('\n'),
        requiredForExport: false,
      ),
      TabangPdfField('Staff note', application.staffNote ?? '', requiredForExport: false),
      TabangPdfField(
        'Missing requirements / follow-up',
        missing.isEmpty ? 'None' : missing.join('\n'),
        requiredForExport: false,
      ),
      const TabangPdfField('Card inspected in person', 'To be completed by authorized chapter staff', requiredForExport: false),
      const TabangPdfField('Screening completed', 'To be completed by authorized chapter staff', requiredForExport: false),
      const TabangPdfField('Verification decision', 'To be completed by authorized chapter staff', requiredForExport: false),
      const TabangPdfField('Verified by / signature', '', requiredForExport: false),
      const TabangPdfField('Date and time', '', requiredForExport: false),
    ];
  }

  Future<Uint8List> _buildDonorApplicationPdfPacket(
    DonorApplication application,
    AppUser? user,
    List<DonorRegistrationDocument> documents,
    List<String> missing,
  ) async {
    final cover = await buildTabangFormPdfBytes(
      title: 'Donor registration verification',
      subtitle: 'Staff copy · Application ${application.id} · Uploaded documents follow',
      fields: _donorApplicationPdfFields(
        application,
        user,
        documents: documents,
        missing: missing,
      ),
    );
    final attachments = <Uint8List>[];
    final backend = AppRepository.supabase;
    for (final document in documents) {
      if (!document.hasPreview) continue;
      if (backend == null) throw StateError('The private donor document service is unavailable.');
      final bytes = await backend.downloadDonorRegistrationDocument(document.storagePath);
      if (bytes.isEmpty) throw StateError('The attachment ${document.fileName} is empty.');
      if (document.mimeType == 'application/pdf') {
        attachments.add(bytes);
      } else {
        attachments.add(await buildImageAttachmentPdfBytes(
          bytes: bytes,
          fileName: document.fileName,
        ));
      }
    }
    if (attachments.isEmpty) return cover;
    return mergeTabangPdfPacket(coverPdf: cover, attachmentPdfs: attachments);
  }

  Future<void> _previewDonorApplicationForm(
    BuildContext context,
    DonorApplication application,
    AppUser? user,
    List<DonorRegistrationDocument> documents,
    List<String> missing,
  ) async {
    final bytes = await _buildDonorApplicationPdfPacket(application, user, documents, missing);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TabangPdfPreviewPage(
          title: 'Donor registration preview',
          buildBytes: () async => bytes,
        ),
      ),
    );
  }

  Future<void> _printDonorApplicationForm(
    BuildContext context,
    DonorApplication application,
    AppUser? user,
    List<DonorRegistrationDocument> documents,
    List<String> missing,
  ) async {
    if (!canExportDonorApplicationPdf(
      widget.currentUser.role,
      user,
      application,
      documents: documents,
    )) {
      await _previewDonorApplicationForm(context, application, user, documents, missing);
      return;
    }
    final bytes = await _buildDonorApplicationPdfPacket(application, user, documents, missing);
    if (!context.mounted) return;
    await printTabangPdfBytes(
      bytes: bytes,
      fileName: 'tabang-donor-registration-${application.id}.pdf',
    );
  }

  Future<bool> _previewDonorRegistrationDocument(
    BuildContext context,
    DonorRegistrationDocument document, {
    Future<bool> Function()? onRemove,
  }) async {
    try {
      final backend = AppRepository.supabase;
      if (backend == null) throw StateError('The document service is unavailable.');
      final bytes = await backend.downloadDonorRegistrationDocument(document.storagePath);
      final pdfBytes = document.mimeType == 'application/pdf'
          ? bytes
          : await buildImageAttachmentPdfBytes(bytes: bytes, fileName: document.fileName);
      if (!context.mounted) return false;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabangPdfPreviewPage(
            title: document.fileName,
            buildBytes: () async => pdfBytes,
            onRemove: onRemove,
          ),
        ),
      );
      return true;
    } catch (error) {
      if (!context.mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not preview document: $error')),
      );
      return false;
    }
  }

  Future<bool> _removeDonorRegistrationDocument(
    BuildContext context,
    DonorRegistrationDocument document,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove uploaded document?'),
        content: Text('Remove "${document.fileName}" from this donor registration?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return false;
    final backend = AppRepository.supabase;
    if (backend == null) throw StateError('The document service is unavailable.');
    await backend.deleteDonorRegistrationDocument(document);
    return true;
  }

  Future<DonorRegistrationDocument?> _replaceDonorRegistrationDocument(
    BuildContext context,
    DonorApplication application,
    String kind,
  ) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
      );
      if (file == null || !context.mounted) return null;
      final bytes = await file.readAsBytes();
      if (!context.mounted) return null;
      if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
        throw ArgumentError('Choose a non-empty file no larger than 8 MB.');
      }
      final extension = file.name.split('.').last.toLowerCase();
      final mimeType = switch (extension) {
        'pdf' => 'application/pdf',
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        _ => '',
      };
      if (mimeType.isEmpty) throw ArgumentError('Choose a PDF, JPG, or PNG file.');

      final previewBytes = mimeType == 'application/pdf'
          ? bytes
          : await buildImageAttachmentPdfBytes(bytes: bytes, fileName: file.name);
      if (!context.mounted) return null;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabangPdfPreviewPage(
            title: 'Preview replacement · ${file.name}',
            buildBytes: () async => previewBytes,
          ),
        ),
      );
      if (!context.mounted) return null;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace uploaded document?'),
          content: Text(
            'The preview was shown. Replace the existing '
            '${kind == 'government_id' ? 'government/school ID' : 'PRC donor card'} '
            'with "${file.name}"?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Keep existing')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirm replacement')),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return null;
      final backend = AppRepository.supabase;
      if (backend == null) throw StateError('The document service is unavailable.');
      final uploaded = await backend.uploadDonorRegistrationDocument(
        userId: application.userId,
        documentKind: kind,
        fileName: file.name,
        mimeType: mimeType,
        bytes: bytes,
      );
      if (!context.mounted) return null;
      await _loadUsers();
      if (!context.mounted) return uploaded;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Updated ${file.name}. The applicant was notified.')),
      );
      return uploaded;
    } catch (error) {
      if (!context.mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not update document: $error')),
      );
      return null;
    }
  }

  bool _canCreateDonorRegistration(AppUser user) {
    return user.status != AccountStatus.suspended &&
        !user.role.isAdminSide &&
        (user.role == UserRole.user ||
            user.role == UserRole.recipient ||
            user.role == UserRole.donor);
  }

  Future<void> _createDonorApplication(
    BuildContext context,
    AppUser user,
  ) async {
    try {
      final backend = AppRepository.supabase;
      if (backend == null) {
        throw StateError('The donor registration service is unavailable.');
      }
      final application = await backend.adminCreateDonorApplication(
        userId: user.id,
      );
      await _loadUsers();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text(
            'Donor registration record opened. Review the information and required documents before verification.',
          ),
        ),
      );
      await _showApplicationDetails(context, application);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not open donor registration: $error'),
        ),
      );
    }
  }

  Future<void> _editDonorApplication(
    BuildContext context,
    DonorApplication application,
  ) async {
    final cardNumber = TextEditingController(text: application.cardNumber ?? '');
    final note = TextEditingController(text: application.note ?? '');
    final staffNote = TextEditingController(text: application.staffNote ?? '');
    var hasCard = application.hasExistingCard;
    var preferredVisit = application.preferredVisit;
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Edit donor registration'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: hasCard,
                      title: const Text('Applicant already has a PRC donor card'),
                      onChanged: (value) => setDialogState(() => hasCard = value),
                    ),
                    if (hasCard)
                      TextField(controller: cardNumber, decoration: const InputDecoration(labelText: 'PRC donor card number')),
                    const SizedBox(height: TabangSpace.sm),
                    Wrap(
                      spacing: TabangSpace.sm,
                      runSpacing: TabangSpace.xs,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () async {
                            final today = manilaToday();
                            final existingVisit = preferredVisit;
                            final initialVisit = existingVisit == null ||
                                    isBeforeManilaToday(existingVisit)
                                ? today
                                : DateUtils.dateOnly(existingVisit);
                            final picked = await showDatePicker(
                              context: dialogContext,
                              initialDate: initialVisit,
                              firstDate: today,
                              lastDate: today.add(const Duration(days: 120)),
                            );
                            if (picked != null) {
                              setDialogState(() => preferredVisit = picked);
                            }
                          },
                          icon: const Icon(Icons.calendar_today_outlined, size: 16),
                          label: Text(
                            preferredVisit == null
                                ? 'Set preferred visit'
                                : 'Visit: ${formatDate(preferredVisit!)}',
                          ),
                        ),
                        if (preferredVisit != null)
                          TextButton.icon(
                            onPressed: () =>
                                setDialogState(() => preferredVisit = null),
                            icon: const Icon(Icons.close, size: 15),
                            label: const Text('Clear date'),
                          ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    TextField(controller: note, maxLines: 3, maxLength: 1000, decoration: const InputDecoration(labelText: 'Applicant note')),
                    const SizedBox(height: TabangSpace.sm),
                    TextField(controller: staffNote, maxLines: 3, maxLength: 1000, decoration: const InputDecoration(labelText: 'Staff note')),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Save changes')),
            ],
          ),
        ),
      );
      if (saved != true || !context.mounted) return;
      final backend = AppRepository.supabase;
      if (backend == null) throw StateError('The live donor registration service is unavailable.');
      final changed = await backend.adminUpdateDonorApplication(
        applicationId: application.id,
        hasExistingCard: hasCard,
        cardNumber: hasCard ? cardNumber.text.trim() : null,
        preferredVisit: preferredVisit,
        note: note.text.trim().isEmpty ? null : note.text.trim(),
        staffNote: staffNote.text.trim().isEmpty ? null : staffNote.text.trim(),
      );
      if (!changed) throw StateError('The donor registration was not updated.');
      await _loadUsers();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(content: Text('Registration updated. The applicant was notified.')),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not edit registration: $error')),
      );
    } finally {
      cardNumber.dispose();
      note.dispose();
      staffNote.dispose();
    }
  }

  Future<Uint8List> _buildMemberProfilePdfPacket(AppUser user) async {
    final application = _applicationForUser(user.id);
    final backend = AppRepository.supabase;
    var documents = <DonorRegistrationDocument>[];
    String? documentLoadError;
    if (AppRepository.isLive && backend != null) {
      try {
        documents = await backend.donorRegistrationDocuments(user.id);
      } catch (error) {
        documentLoadError = error.toString();
      }
    }

    DonorRegistrationDocument? documentOfKind(String kind) {
      for (final document in documents) {
        if (document.kind == kind && document.hasPreview) return document;
      }
      return null;
    }

    final governmentId = documentOfKind('government_id');
    final prcCard = documentOfKind('prc_donor_card');
    final requiresPrcCard = application?.hasExistingCard == true;
    final requiredDocumentsPresent = application != null &&
        governmentId != null &&
        (!requiresPrcCard || prcCard != null);

    final attachmentPdfs = <Uint8List>[];
    final attachmentErrors = <String>[];
    if (backend != null) {
      for (final document in documents.where((item) => item.hasPreview)) {
        try {
          final bytes = await backend.downloadDonorRegistrationDocument(
            document.storagePath,
          );
          if (document.mimeType == 'application/pdf' ||
              document.fileName.toLowerCase().endsWith('.pdf')) {
            attachmentPdfs.add(bytes);
          } else {
            attachmentPdfs.add(
              await buildImageAttachmentPdfBytes(
                bytes: bytes,
                fileName: document.fileName,
              ),
            );
          }
        } catch (error) {
          attachmentErrors.add(document.fileName);
        }
      }
    }

    final documentsComplete = requiredDocumentsPresent &&
        documentLoadError == null &&
        attachmentErrors.isEmpty;
    final fields = [
      ...memberProfilePdfFields(user),
      TabangPdfField(
        'Donor registration status',
        application?.status.label ?? 'No donor registration on file',
        requiredForExport: false,
      ),
      TabangPdfField(
        'Document completeness',
        documentsComplete ? 'COMPLETE' : 'INCOMPLETE',
        requiredForExport: false,
      ),
      TabangPdfField(
        'Government ID document',
        governmentId?.fileName ?? '',
      ),
      TabangPdfField(
        'Government ID status',
        governmentId == null ? 'MISSING — upload required' : 'Uploaded',
        requiredForExport: false,
      ),
      TabangPdfField(
        'PRC donor card document',
        prcCard?.fileName ?? '',
        requiredForExport: false,
      ),
      TabangPdfField(
        'PRC donor card status',
        !requiresPrcCard
            ? 'Not applicable'
            : prcCard == null
            ? 'MISSING — applicant indicated an existing donor card'
            : 'Uploaded',
        requiredForExport: false,
      ),
      if (documentLoadError != null)
        TabangPdfField(
          'Document retrieval',
          'Could not load uploaded documents: $documentLoadError',
          requiredForExport: false,
        ),
      if (attachmentErrors.isNotEmpty)
        TabangPdfField(
          'Documents not attached',
          attachmentErrors.join(', '),
          requiredForExport: false,
        ),
    ];

    final coverPdf = await buildTabangFormPdfBytes(
      title: 'TABANG Member Profile and Documents',
      subtitle:
          'Confidential member profile and donor registration document packet. Missing documents are shown as blank sections with their required status.',
      fields: fields,
    );
    if (attachmentPdfs.isEmpty) return coverPdf;

    try {
      return await mergeTabangPdfPacket(
        coverPdf: coverPdf,
        attachmentPdfs: attachmentPdfs,
      );
    } catch (error) {
      final fallbackFields = [
        for (final field in fields)
          if (field.label != 'Document completeness') field,
        TabangPdfField(
          'Document completeness',
          'INCOMPLETE — uploaded document pages could not be merged',
          requiredForExport: false,
        ),
        TabangPdfField(
          'Attachment preview error',
          error.toString(),
          requiredForExport: false,
        ),
      ];
      final fallbackPdf = await buildTabangFormPdfBytes(
        title: 'TABANG Member Profile and Documents',
        subtitle:
            'Uploaded document pages could not be merged into this preview. See the document names and completeness status below.',
        fields: fallbackFields,
      );
      return fallbackPdf;
    }
  }

  void _previewMemberProfile(BuildContext context, AppUser user) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TabangPdfPreviewPage(
          title: 'Member document preview',
          buildBytes: () => _buildMemberProfilePdfPacket(user),
        ),
      ),
    );
  }

  Widget _memberProfilePdfAction(
    BuildContext context,
    AppUser user, {
    bool compact = false,
  }) {
    final canExport = canExportMemberProfileDocument(
      widget.currentUser.role,
      user,
    );
    final missing = missingMemberProfileInformation(user);
    final label = canExport ? 'Print / Save PDF' : 'Preview only';
    return Tooltip(
      message: canExport
          ? 'All required profile information is present.'
          : 'Missing required information: ${missing.join(', ')}. '
              'The document can only be previewed.',
      child: OutlinedButton.icon(
        onPressed: () {
          if (canExport) {
            _printMemberProfile(context, user);
          } else {
            _previewMemberProfile(context, user);
          }
        },
        icon: Icon(
          canExport ? Icons.picture_as_pdf_outlined : Icons.visibility_outlined,
          size: compact ? 14 : 15,
        ),
        label: Text(label),
        style: compact
            ? OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: TabangSpace.md,
                  vertical: TabangSpace.sm,
                ),
              )
            : null,
      ),
    );
  }

  Future<void> _showApplicationDetails(
    BuildContext context,
    DonorApplication application,
  ) async {
    final user = _userById(application.userId);
    var documents = <DonorRegistrationDocument>[];
    final reviewedDocumentIds = <String>{};
    final previewedDocumentIds = <String>{};
    var informationConfirmed = false;
    String? documentsError;
    if (AppRepository.isLive) {
      try {
        documents = await AppRepository.supabase!.donorRegistrationDocuments(application.userId);
      } catch (error) {
        documentsError = 'Could not load uploaded documents: $error';
      }
    }
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final missingInformation = missingDonorApplicationInformation(
            user,
            application,
            documents: documents,
          );
          final reviewableDocuments = documents
              .where((document) => document.hasPreview)
              .toList(growable: false);
          final unreviewedDocuments = reviewableDocuments
              .where((document) => !reviewedDocumentIds.contains(document.id))
              .toList(growable: false);
          final missing = [
            ...missingInformation,
            ...unreviewedDocuments.map(
              (document) => 'Review and confirm: ${document.fileName}',
            ),
            if (!informationConfirmed) 'Confirm applicant information review',
            if (documentsError != null) 'Uploaded documents could not be loaded',
          ];
          final baseCanExport = canExportDonorApplicationPdf(
            widget.currentUser.role,
            user,
            application,
            documents: documents,
          );
          final canExport = baseCanExport &&
              unreviewedDocuments.isEmpty &&
              informationConfirmed &&
              documentsError == null;
          return AlertDialog(
            title: Text('Donor form ${application.id}'),
            content: SizedBox(
              width: 560,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (canExport) ...[
                          const Icon(
                            Icons.verified_rounded,
                            color: TabangColors.success,
                            size: 17,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: _applicationDetail(
                            dialogContext,
                            'Applicant',
                            user?.fullName ?? application.userId,
                          ),
                        ),
                      ],
                    ),
                    _applicationDetail(dialogContext, 'Alias', user?.alias ?? '—'),
                    _applicationDetail(dialogContext, 'Email', user?.email ?? '—'),
                    _applicationDetail(dialogContext, 'Contact', user?.phone ?? '—'),
                    _applicationDetail(dialogContext, 'Barangay', user?.barangay ?? '—'),
                    _applicationDetail(dialogContext, 'Blood type', user?.bloodType?.label ?? 'Not known yet'),
                    _applicationDetail(dialogContext, 'Date of birth', user?.birthDate == null ? 'Missing' : formatDate(user!.birthDate!)),
                    _applicationDetail(dialogContext, 'Weight', user?.weightKg == null ? 'Missing' : '${user!.weightKg!.toStringAsFixed(1)} kg'),
                    _applicationDetail(
                      dialogContext,
                      'Donor card',
                      application.hasExistingCard
                          ? 'Has a card${application.cardNumber == null ? '' : ' · ${application.cardNumber}'}'
                          : 'Needs a new card',
                    ),
                    _applicationDetail(
                      dialogContext,
                      'Planned visit',
                      application.preferredVisit == null ? 'Not set' : formatDate(application.preferredVisit!),
                    ),
                    if (application.note != null && application.note!.isNotEmpty)
                      _applicationDetail(dialogContext, 'Applicant note', application.note!),
                    _applicationDetail(dialogContext, 'Submitted', formatRelative(application.submittedAt)),
                    _applicationDetail(dialogContext, 'Status', application.status.label),
                    const SizedBox(height: 8),
                    Text(
                      'Medical screening, examination and blood typing are completed in person at the chapter.',
                      style: TextStyle(fontSize: 12, height: 1.45, color: dialogContext.textMuted),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Uploaded registration documents',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: dialogContext.textColor),
                    ),
                    const SizedBox(height: 6),
                    if (documentsError != null)
                      Text(documentsError!, style: const TextStyle(color: TabangColors.danger, fontSize: 12)),
                    for (final kind in const ['government_id', 'prc_donor_card'])
                      Builder(builder: (context) {
                        DonorRegistrationDocument? document;
                        for (final item in documents) {
                          if (item.kind == kind && item.hasPreview) {
                            document = item;
                            break;
                          }
                        }
                        final requiredDocument =
                            kind == 'government_id' ||
                            (kind == 'prc_donor_card' && application.hasExistingCard);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Icon(
                                document == null ? Icons.error_outline : Icons.verified_outlined,
                                size: 18,
                                color: document == null ? TabangColors.danger : TabangColors.success,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(requiredDocument ? 'Government / school ID' : 'PRC donor card',
                                      style: TextStyle(fontSize: 12, color: dialogContext.textColor, fontWeight: FontWeight.w700)),
                                    Text(document?.fileName ??
                                        (requiredDocument ? 'Required · Missing' : 'Optional · Not supplied'),
                                      maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11, color: dialogContext.textMuted)),
                                  ],
                                ),
                              ),
                              if (document != null) ...[
                                IconButton(
                                  tooltip: 'Preview ${document.fileName}',
                                  onPressed: () async {
                                    final didPreview =
                                        await _previewDonorRegistrationDocument(
                                      dialogContext,
                                      document!,
                                      onRemove: () async {
                                        final removed =
                                            await _removeDonorRegistrationDocument(
                                          dialogContext,
                                          document!,
                                        );
                                        if (removed && dialogContext.mounted) {
                                          setDialogState(() {
                                            documents.removeWhere(
                                              (item) => item.id == document!.id,
                                            );
                                            reviewedDocumentIds.remove(document!.id);
                                            previewedDocumentIds.remove(document!.id);
                                            documentsError = null;
                                          });
                                        }
                                        return removed;
                                      },
                                    );
                                    if (didPreview &&
                                        dialogContext.mounted &&
                                        documents.any((item) => item.id == document!.id)) {
                                      setDialogState(
                                        () => previewedDocumentIds.add(document!.id),
                                      );
                                    }
                                  },
                                  icon: const Icon(Icons.visibility_outlined, size: 17),
                                ),
                                if (AppRepository.isLive &&
                                    canPrintMemberDocuments(widget.currentUser.role))
                                  IconButton(
                                    tooltip: 'Remove ${document.fileName}',
                                    onPressed: () async {
                                      try {
                                        final removed = await _removeDonorRegistrationDocument(
                                          dialogContext,
                                          document!,
                                        );
                                        if (removed && dialogContext.mounted) {
                                          setDialogState(() {
                                            documents.removeWhere(
                                              (item) => item.id == document!.id,
                                            );
                                            reviewedDocumentIds.remove(document!.id);
                                            previewedDocumentIds.remove(document!.id);
                                            documentsError = null;
                                          });
                                        }
                                      } catch (error) {
                                        if (!dialogContext.mounted) return;
                                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                                          TabangSnackBar(
                                            content: Text('Could not remove document: $error'),
                                          ),
                                        );
                                      }
                                    },
                                    icon: const Icon(Icons.delete_outline, size: 17),
                                  ),
                                Tooltip(
                                  message: !previewedDocumentIds.contains(document.id)
                                      ? 'Preview the document before confirming'
                                      : reviewedDocumentIds.contains(document.id)
                                          ? 'Document reviewed'
                                          : 'Confirm this document was reviewed',
                                  child: Checkbox(
                                    value: reviewedDocumentIds.contains(document.id),
                                    onChanged: previewedDocumentIds.contains(document.id)
                                        ? (value) => setDialogState(() {
                                              if (value == true) {
                                                reviewedDocumentIds.add(document!.id);
                                              } else {
                                                reviewedDocumentIds.remove(document!.id);
                                              }
                                            })
                                        : null,
                                  ),
                                ),
                              ],
                              if (AppRepository.isLive && canPrintMemberDocuments(widget.currentUser.role))
                                TextButton(
                                  onPressed: () async {
                                    final updated = await _replaceDonorRegistrationDocument(dialogContext, application, kind);
                                    if (updated != null && dialogContext.mounted) {
                                      setDialogState(() {
                                        documents = [
                                          ...documents.where((item) => item.kind != kind),
                                          updated,
                                        ];
                                        documentsError = null;
                                        reviewedDocumentIds.remove(updated.id);
                                        previewedDocumentIds.remove(updated.id);
                                      });
                                    }
                                  },
                                  child: Text(document == null ? 'Upload' : 'Replace'),
                                ),
                            ],
                          ),
                        );
                      }),
                    if (application.requestedDocuments.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('Requested by chapter staff',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: dialogContext.textColor)),
                      for (final item in application.requestedDocuments)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text('• $item', style: TextStyle(fontSize: 12, color: dialogContext.textMuted)),
                        ),
                    ],
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: informationConfirmed,
                      onChanged: (value) => setDialogState(
                        () => informationConfirmed = value ?? false,
                      ),
                      title: const Text(
                        'I reviewed and confirmed all applicant information.',
                        style: TextStyle(fontSize: 12),
                      ),
                      subtitle: const Text(
                        'Compare the profile and application details with the submitted documents before confirming.',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(TabangSpace.sm),
                      decoration: BoxDecoration(
                        color: canExport ? TabangColors.success.withValues(alpha: 0.07) : dialogContext.surfaceAlt,
                        borderRadius: BorderRadius.circular(TabangRadius.sm),
                        border: Border.all(color: dialogContext.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(canExport ? Icons.verified_rounded : Icons.visibility_outlined,
                                size: 16, color: canExport ? TabangColors.success : dialogContext.textMuted),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  canExport
                                      ? 'All information and documents reviewed and confirmed.'
                                      : 'Preview only · Missing or unconfirmed requirements',
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: dialogContext.textColor),
                                ),
                              ),
                            ],
                          ),
                          if (!canExport)
                            for (final item in missing)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text('• $item', style: TextStyle(fontSize: 11, color: dialogContext.textMuted)),
                              ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
              if (canPrintMemberDocuments(widget.currentUser.role))
                TextButton.icon(
                  onPressed: () async {
                    try {
                      if (canExport) {
                        await _printDonorApplicationForm(dialogContext, application, user, documents, missing);
                      } else {
                        await _previewDonorApplicationForm(dialogContext, application, user, documents, missing);
                      }
                    } catch (error) {
                      if (!dialogContext.mounted) return;
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        TabangSnackBar(content: Text('Could not create preview: $error')),
                      );
                    }
                  },
                  icon: Icon(canExport ? Icons.picture_as_pdf_outlined : Icons.visibility_outlined, size: 16),
                  label: Text(canExport ? 'Print / Save PDF' : 'Preview PDF'),
                ),
              if (canPrintMemberDocuments(widget.currentUser.role))
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    _editDonorApplication(context, application);
                  },
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Edit information'),
                ),
              if (user != null && _canManage(user))
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    _editUserProfile(context, user);
                  },
                  icon: const Icon(Icons.manage_accounts_outlined, size: 16),
                  label: const Text('Edit applicant profile'),
                ),
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _decideApplication(context, application, DonorApplicationStatus.rejected,
                    note: 'Not accepted at this time.');
                },
                child: const Text('Not accepted', style: TextStyle(color: TabangColors.danger)),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _applicationDetail(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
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

  DonorApplication? _applicationForUser(String userId) {
    final applications = AppRepository.isLive
        ? _liveApplications
        : _repo.donorApplications;
    for (final application in applications) {
      if (application.userId == userId) return application;
    }
    return null;
  }

  List<String> _missingProfileFields(AppUser user) {
    final missing = <String>[];
    if (user.fullName.trim().isEmpty) missing.add('full name');
    if (user.email.trim().isEmpty) missing.add('email');
    if (user.phone.trim().isEmpty) missing.add('contact number');
    if (user.barangay.trim().isEmpty) missing.add('barangay');
    if (user.role == UserRole.donor) {
      if (user.bloodType == null) missing.add('blood type');
      if (user.birthDate == null) missing.add('date of birth');
      if (user.weightKg == null) missing.add('weight');
    }
    return missing;
  }

  Widget _buildUserCard(BuildContext context, AppUser user) {
    final eligibility = EligibilityEngine.evaluate(user);
    final isDonor = user.role == UserRole.donor;
    final donorApplication = _applicationForUser(user.id);
    final registrationMissing = AppRepository.isLive &&
        !user.role.isAdminSide &&
        (user.role == UserRole.user ||
            user.role == UserRole.recipient ||
            isDonor) &&
        donorApplication == null;

    return SurfaceCard(
      onTap: () => _showUserDetails(context, user),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipOval(
                child: SizedBox(
                  width: 38,
                  height: 38,
                  child: TabangPhoto(
                    user.photoAsset,
                    semanticLabel: '${user.alias} profile photo',
                    creditLabel: user.alias,
                    fallbackIcon: Icons.person_outline,
                    fallbackIconSize: 18,
                  ),
                ),
              ),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Wrap, not Row: on a phone the pills drop to the next
                    // line instead of squeezing the name to one character.
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          user.fullName,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: context.textColor,
                          ),
                        ),
                        StatusPill(
                          user.status.label,
                          tone: toneForAccount(user.status),
                          dense: true,
                        ),
                        StatusPill(
                          user.role.label,
                          tone: Tone.neutral,
                          dense: true,
                        ),
                        if (registrationMissing)
                          const StatusPill(
                            'No donor registration',
                            tone: Tone.warning,
                            dense: true,
                          ),
                        if (_missingProfileFields(user).isNotEmpty)
                          StatusPill(
                            'Profile incomplete',
                            tone: Tone.warning,
                            dense: true,
                          ),
                        if (user.warningCount > 0)
                          StatusPill(
                            '${user.warningCount} warning'
                            '${user.warningCount == 1 ? '' : 's'}',
                            tone: Tone.warning,
                            dense: true,
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${user.alias} · ${user.email} · ${user.barangay}',
                      style: TextStyle(fontSize: 12, color: context.textMuted),
                    ),
                    if (_missingProfileFields(user).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          'Missing: ${_missingProfileFields(user).join(', ')}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: TabangColors.danger,
                          ),
                        ),
                      ),
                    if (isDonor) ...[
                      const SizedBox(height: 3),
                      Wrap(
                        spacing: TabangSpace.sm,
                        runSpacing: 2,
                        children: [
                          if (user.bloodType != null)
                            Text(
                              user.bloodType!.label,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: TabangColors.crimson,
                              ),
                            ),
                          if (user.weightKg != null)
                            Text(
                              '${user.weightKg!.toStringAsFixed(0)} kg',
                              style: TextStyle(
                                fontSize: 11,
                                color: context.textMuted,
                              ),
                            ),
                          Text(
                            '${user.totalDonations} donations · '
                            'RBC: ${eligibility.summary}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: eligibility.isEligible
                                  ? TabangColors.success
                                  : context.textMuted,
                            ),
                          ),
                          if (user.lastDonationComponent != null)
                            Text(
                              'last: ${user.lastDonationComponent!.label}',
                              style: TextStyle(
                                fontSize: 11,
                                color: context.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (user.suspensionReason != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        'Reason: ${user.suspensionReason}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: TabangColors.danger,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.md),
          _buildActions(context, user),
        ],
      ),
    );
  }

  Future<void> _printMemberProfile(BuildContext context, AppUser user) async {
    if (!canPrintMemberDocuments(widget.currentUser.role)) return;
    if (!canExportMemberProfileDocument(widget.currentUser.role, user)) {
      _previewMemberProfile(context, user);
      return;
    }
    try {
      final bytes = await _buildMemberProfilePdfPacket(user);
      await printTabangPdfBytes(
        bytes: bytes,
        fileName: 'tabang-member-${user.id}.pdf',
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not prepare the PDF: $error')),
      );
    }
  }
  Widget _buildActions(BuildContext context, AppUser user) {
    if (user.id == widget.currentUser.id) {
      return const StatusPill('This is you', tone: Tone.neutral, dense: true);
    }

    final protected = _protectedLabel(user);
    final isDonor = user.role == UserRole.donor;
    final canRecord =
        isDonor &&
        user.status != AccountStatus.suspended &&
        user.status != AccountStatus.unverified;

    final mayFlag = user.id != widget.currentUser.id &&
        (!user.role.isAdminSide ||
            widget.currentUser.role == UserRole.admin);
    final donorApplication = _applicationForUser(user.id);
    final actions = <Widget>[
      _messageButton(context, user),
      if (_canManage(user))
        OutlinedButton.icon(
          onPressed: () => _editUserProfile(context, user),
          icon: const Icon(Icons.manage_accounts_outlined, size: 14),
          label: const Text('Edit profile'),
        ),
      if (AppRepository.isLive &&
          _canManage(user) &&
          donorApplication != null)
        OutlinedButton.icon(
          onPressed: () => _editDonorApplication(context, donorApplication),
          icon: const Icon(Icons.assignment_outlined, size: 14),
          label: const Text('Edit donor registration'),
        ),
      if (AppRepository.isLive &&
          _canManage(user) &&
          donorApplication == null &&
          _canCreateDonorRegistration(user))
        OutlinedButton.icon(
          onPressed: () => _createDonorApplication(context, user),
          icon: const Icon(Icons.post_add_outlined, size: 14),
          label: const Text('Create donor registration'),
        ),
      if (canPrintMemberDocuments(widget.currentUser.role))
        _memberProfilePdfAction(context, user, compact: true),
      if (mayFlag)
        OutlinedButton.icon(
          onPressed: () => _showFlagUserDialog(context, user),
          icon: const Icon(Icons.flag_outlined, size: 14),
          label: const Text('Flag account'),
          style: OutlinedButton.styleFrom(
            foregroundColor: TabangColors.danger,
            padding: const EdgeInsets.symmetric(
              horizontal: TabangSpace.md,
              vertical: TabangSpace.sm,
            ),
          ),
        ),
      if (protected != null)
        StatusPill(protected, tone: Tone.neutral, dense: true)
      else ...[
        if (canRecord && !AppRepository.isLive)
          OutlinedButton.icon(
            onPressed: () => _recordDonation(context, user),
            icon: const Icon(Icons.bloodtype_outlined, size: 14),
            label: const Text('Record donation'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: TabangSpace.md,
                vertical: TabangSpace.sm,
              ),
            ),
          ),
        if (isDonor && !AppRepository.isLive)
          OutlinedButton.icon(
            onPressed: () => _editDonationWindow(context, user),
            icon: const Icon(Icons.event_repeat_outlined, size: 14),
            label: const Text('Donation window'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: TabangSpace.md,
                vertical: TabangSpace.sm,
              ),
            ),
          ),
        if (isDonor && !AppRepository.isLive)
          OutlinedButton.icon(
            onPressed: () => _editDonationTypes(context, user),
            icon: const Icon(Icons.category_outlined, size: 14),
            label: const Text('Donation types'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: TabangSpace.md,
                vertical: TabangSpace.sm,
              ),
            ),
          ),
        if (user.status == AccountStatus.unverified ||
            (user.role == UserRole.donor && !user.bloodCardVerified))
          StatusPill(
            user.role == UserRole.donor
                ? 'Review donor application'
                : 'Donor application required',
            tone: Tone.info,
            dense: true,
          ),
        if (!user.role.isAdminSide &&
            user.status == AccountStatus.verified &&
            user.bloodCardVerified)
          OutlinedButton.icon(
            onPressed: () => _unverifyUser(context, user),
            icon: const Icon(Icons.badge_outlined, size: 14),
            label: const Text('Unverify'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: TabangSpace.md,
                vertical: TabangSpace.sm,
              ),
            ),
          ),
        // Warn and Suspend are issued from Moderation (the Users page has a
        // Moderation tab), so a mis-tap on an unrelated account row cannot
        // discipline someone. Removing a warning is the lenient direction, so
        // it stays available here where staff can see the account's record.
        if (user.warningCount > 0 && !AppRepository.isLive)
          OutlinedButton.icon(
            onPressed: () => _removeLatestWarning(context, user),
            icon: const Icon(Icons.undo, size: 14),
            label: const Text('Remove warning'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: TabangSpace.md,
                vertical: TabangSpace.sm,
              ),
            ),
          ),
        if (user.status == AccountStatus.suspended)
          const StatusPill('Suspended', tone: Tone.danger, dense: true),
      ],
    ];

    return Wrap(
      spacing: TabangSpace.sm,
      runSpacing: TabangSpace.sm,
      children: actions,
    );
  }

  Future<void> _showFlagUserDialog(
    BuildContext context,
    AppUser user,
  ) async {
    const reasons = [
      'Paid blood solicitation',
      'Spam or scam',
      'Harassment or bullying',
      'Fake donor or recipient profile',
      'Other',
    ];
    final detailsController = TextEditingController();
    String? reason;
    String? error;
    bool submitting = false;

    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text('Flag ${user.alias}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Choose a reason. The report is sent privately to the '
                  'chapter moderation queue.',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: TabangSpace.md),
                RadioGroup<String>(
                  groupValue: reason,
                  onChanged: (value) {
                    if (submitting || value == null) return;
                    setDialogState(() => reason = value);
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final item in reasons)
                        RadioListTile<String>(
                          value: item,
                          enabled: !submitting,
                          title: Text(
                            item,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: detailsController,
                  enabled: !submitting,
                  maxLength: 2000,
                  maxLines: 3,
                  minLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Details (optional)',
                    alignLabelWithHint: true,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: TabangSpace.sm),
                  Text(
                    error!,
                    style: const TextStyle(
                      color: TabangColors.danger,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting
                  ? null
                  : () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: reason == null || submitting
                  ? null
                  : () async {
                      setDialogState(() {
                        submitting = true;
                        error = null;
                      });
                      try {
                        final details = detailsController.text.trim();
                        if (AppRepository.isLive) {
                          final backend = AppRepository.supabase;
                          if (backend == null) {
                            throw StateError('The TABANG backend is unavailable.');
                          }
                          await backend.submitUserReport(
                            reportedUserId: user.id,
                            reason: reason!,
                            details: details.isEmpty ? null : details,
                          );
                        } else {
                          _repo.submitReport(
                            reporterId: widget.currentUser.id,
                            reportedUserId: user.id,
                            reason: reason!,
                            details: details,
                          );
                        }
                        if (!dialogContext.mounted) return;
                        Navigator.pop(dialogContext, true);
                      } catch (submissionError) {
                        if (!dialogContext.mounted) return;
                        setDialogState(() {
                          submitting = false;
                          error = 'The report was not submitted. '
                              '${submissionError.toString()}';
                        });
                      }
                    },
              icon: submitting
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.flag_outlined, size: 15),
              label: const Text('Submit flag'),
            ),
          ],
        ),
      ),
    );

    detailsController.dispose();
    if (submitted != true || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        TabangSnackBar(
          content: Text('Account report submitted for ${user.alias}.'),
        ),
      );
  }

  /// Removes the newest warning from an account after a confirmation that shows
  /// exactly which message is being taken off and the new active count.
  Future<void> _removeLatestWarning(BuildContext context, AppUser user) async {
    final warnings = _repo.warningsFor(user.id);
    if (warnings.isEmpty) return;
    final latest = warnings.first;
    final next = (user.warningCount - 1).clamp(0, 3);
    final ok = await confirmAction(
      context,
      title: 'Remove a warning from ${user.alias}?',
      message:
          'The most recent warning is removed and the active count drops to '
          '$next of 3.'
          '${user.status == AccountStatus.suspended ? ' The warning suspension is lifted.' : ''}'
          '\n\nWarning ${latest.level}: ${latest.message}',
      confirmLabel: 'Remove warning',
    );
    if (!ok || !context.mounted) return;
    final removed = _repo.revokeWarning(
      user.id,
      actorId: widget.currentUser.id,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          removed
              ? 'Warning removed from ${user.alias}. '
                    'Active warnings: $next of 3.'
              : 'No warning could be removed.',
        ),
      ),
    );
  }

  Future<void> _unverifyUser(BuildContext context, AppUser user) async {
    final ok = await confirmAction(
      context,
      title: 'Unverify ${user.alias}?',
      message:
          'The blood card returns to the review queue and the account becomes '
          'Unverified. ${user.alias} will not appear in the donor directory or '
          'accept new requests until staff verify the card again.',
      confirmLabel: 'Unverify',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final changed = AppRepository.isLive
        ? await AppRepository.supabase!.unverifyDonorCard(user.id)
        : _repo.unverifyUser(user.id);

    if (changed && AppRepository.isLive) {
      await _loadUsers();
    }

    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          changed
              ? '${user.alias} returned to unverified review.'
              : 'Could not unverify ${user.alias}.',
        ),
      ),
    );
  }

  Widget _messageButton(BuildContext context, AppUser user) {
    return OutlinedButton.icon(
      onPressed: () => _openConversation(context, user),
      icon: const Icon(Icons.chat_bubble_outline, size: 14),
      label: const Text('Message'),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: TabangSpace.md,
          vertical: TabangSpace.sm,
        ),
      ),
    );
  }

  Future<void> _openConversation(
    BuildContext context,
    AppUser user,
  ) async {
    try {
      final String threadId;
      if (AppRepository.isLive) {
        final repository = AppRepository.supabase;
        if (repository == null) {
          throw StateError('Supabase is unavailable.');
        }
        threadId = await repository.getOrCreateChatThread(
          otherUserId: user.id,
        );
      } else {
        final thread = _repo.startConversation(
          initiatorId: widget.currentUser.id,
          otherId: user.id,
        );
        if (thread == null) {
          throw StateError(
            'That conversation cannot be opened. The account may be blocked.',
          );
        }
        threadId = thread.id;
      }

      if (!context.mounted) return;
      // The shell owns the Messages tab: hand the thread over so the chat opens
      // there with the same UI staff get from the rail.
      final openInShell = widget.onOpenMessages;
      if (openInShell != null) {
        openInShell(threadId);
        return;
      }

      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
            appBar: AppBar(
              title: Text('Message ${user.alias}'),
              leading: const BackButton(),
            ),
            body: DecoratedBox(
              decoration: BoxDecoration(gradient: TabangGradients.page(context)),
              child: ChatPage(
                user: widget.currentUser,
                allowNewConversation: true,
                initialThreadId: threadId,
              ),
            ),
          ),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not open conversation: $error')),
      );
    }
  }

  Future<void> _editUserProfile(BuildContext context, AppUser user) async {
    final formKey = GlobalKey<FormState>();
    final firstNameController = TextEditingController(text: user.firstName);
    final middleNameController = TextEditingController(
      text: user.middleName ?? '',
    );
    final lastNameController = TextEditingController(text: user.lastName);
    final aliasController = TextEditingController(text: user.alias);
    final phoneController = TextEditingController(text: user.phone);
    final weightController = TextEditingController(
      text: user.weightKg?.toString() ?? '',
    );

    var barangay = user.barangay;
    BloodType? bloodType = user.bloodType;
    DateTime? birthDate = user.birthDate;
    bool isSaving = false;
    bool dialogClosing = false;

    final barangayOptions = DigosBarangays.all.contains(user.barangay)
        ? DigosBarangays.all
        : [...DigosBarangays.all, user.barangay];

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Edit ${user.alias}'),
          content: SizedBox(
            width: 460,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: firstNameController,
                      decoration: const InputDecoration(
                        labelText: 'First name',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? 'Enter first name'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: middleNameController,
                      decoration: const InputDecoration(
                        labelText: 'Middle name (optional)',
                      ),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: lastNameController,
                      decoration: const InputDecoration(labelText: 'Last name'),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? 'Enter last name'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: aliasController,
                      decoration: const InputDecoration(labelText: 'Nickname'),
                      validator: (v) => (v?.trim().length ?? 0) < 2
                          ? 'Nickname must have at least 2 characters'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Contact number',
                      ),
                      validator: (v) => (v?.trim().length ?? 0) < 7
                          ? 'Enter a valid contact number'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<String>(
                      initialValue: barangay,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Barangay'),
                      items: barangayOptions
                          .map(
                            (b) => DropdownMenuItem(value: b, child: Text(b)),
                          )
                          .toList(),
                      onChanged: (v) =>
                          setDialogState(() => barangay = v ?? barangay),
                    ),
                    if (user.role == UserRole.donor) ...[
                      const SizedBox(height: TabangSpace.md),
                      TabangDropdown<BloodType?>(
                        initialValue: bloodType,
                        decoration: const InputDecoration(
                          labelText: 'Blood type',
                        ),
                        items: [
                          const DropdownMenuItem<BloodType?>(
                            value: null,
                            child: Text('Not recorded'),
                          ),
                          ...BloodType.values.map(
                            (t) => DropdownMenuItem<BloodType?>(
                              value: t,
                              child: Text(t.label),
                            ),
                          ),
                        ],
                        onChanged: (v) => setDialogState(() => bloodType = v),
                      ),
                      const SizedBox(height: TabangSpace.md),
                      Text(
                        'Birth date',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: dialogContext.textMuted,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: isSaving
                                  ? null
                                  : () async {
                                      final now = DateTime.now();
                                      final picked = await showDatePicker(
                                        context: dialogContext,
                                        initialDate:
                                            birthDate ??
                                            DateTime(
                                              now.year - 25,
                                              now.month,
                                              now.day,
                                            ),
                                        firstDate: DateTime(now.year - 100),
                                        lastDate: now,
                                      );
                                      if (picked != null) {
                                        setDialogState(
                                          () => birthDate = picked,
                                        );
                                      }
                                    },
                              icon: const Icon(
                                Icons.calendar_today_outlined,
                                size: 16,
                              ),
                              label: Text(
                                birthDate == null
                                    ? 'Not recorded'
                                    : formatDate(birthDate!),
                              ),
                            ),
                          ),
                          if (birthDate != null)
                            TextButton(
                              onPressed: isSaving
                                  ? null
                                  : () =>
                                        setDialogState(() => birthDate = null),
                              child: const Text('Clear'),
                            ),
                        ],
                      ),
                      const SizedBox(height: TabangSpace.md),
                      TextFormField(
                        controller: weightController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Weight (kg)',
                          helperText: 'Leave blank if not recorded',
                        ),
                        validator: (v) {
                          final raw = v?.trim() ?? '';
                          if (raw.isEmpty) return null;

                          final weight = double.tryParse(raw);
                          if (weight == null || weight <= 0 || weight > 300) {
                            return 'Enter a valid weight';
                          }
                          return null;
                        },
                      ),
                    ],
                    const SizedBox(height: TabangSpace.md),
                    Text(
                      'Changing blood type will reset blood-card verification '
                      'and return the donor to review.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: dialogContext.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;

                      setDialogState(() => isSaving = true);

                      final middleName = middleNameController.text.trim();
                      final weightRaw = weightController.text.trim();
                      final weight = weightRaw.isEmpty
                          ? null
                          : double.tryParse(weightRaw);

                      final bloodTypeChanged = user.bloodType != bloodType;

                      final updated = user.copyWith(
                        firstName: firstNameController.text.trim(),
                        middleName: middleName.isEmpty ? null : middleName,
                        clearMiddleName: middleName.isEmpty,
                        lastName: lastNameController.text.trim(),
                        alias: aliasController.text.trim(),
                        phone: phoneController.text.trim(),
                        barangay: barangay,
                        bloodType: bloodType,
                        clearBloodType: bloodType == null,
                        birthDate: birthDate,
                        clearBirthDate: birthDate == null,
                        weightKg: weight,
                        clearWeightKg: weight == null,
                        status:
                            bloodTypeChanged &&
                                user.status == AccountStatus.verified
                            ? AccountStatus.unverified
                            : null,
                        bloodCardVerified: bloodTypeChanged ? false : null,
                      );

                      try {
                        bool changed;

                        if (AppRepository.isLive) {
                          changed = await AppRepository.supabase!
                              .adminUpdateProfile(updated);

                          if (changed) await _loadUsers();
                        } else {
                          _repo.updateUser(updated);
                          _repo.logProfileActivity(
                            userId: user.id,
                            kind: ActivityKind.profile,
                            summary: 'Updated profile details',
                          );
                          changed = true;
                        }

                        if (!dialogContext.mounted) return;
                        dialogClosing = true;
                        Navigator.pop(dialogContext);

                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            TabangSnackBar(
                              content: Text(
                                !changed
                                    ? 'No profile changes to save.'
                                    : bloodTypeChanged
                                    ? 'Profile updated. Blood card returned to review.'
                                    : 'Profile updated successfully.',
                              ),
                            ),
                          );
                        }
                      } catch (e) {
                        if (!dialogContext.mounted) return;
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          TabangSnackBar(
                            content: Text('Profile update failed: $e'),
                          ),
                        );
                      } finally {
                        if (dialogContext.mounted && !dialogClosing) {
                          setDialogState(() => isSaving = false);
                        }
                      }
                    },
              child: isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save changes'),
            ),
          ],
        ),
      ),
    );
  }

  /// Staff-only detail sheet. Shows the full account record, including contact
  /// details and the live donation window, without exposing it to the directory.
  Future<void> _showUserDetails(
    BuildContext context,
    AppUser initialUser,
  ) async {
    if (AppRepository.isLive) {
      try {
        final backend = AppRepository.supabase!;
        final results = await Future.wait([
          backend.accountWarningsFor(initialUser.id),
          backend.activityForUser(initialUser.id),
        ]);
        if (!mounted || !context.mounted) return;
        setState(() {
          _liveWarningsByUser[initialUser.id] =
              results[0] as List<AccountWarning>;
          _liveActivityByUser[initialUser.id] =
              results[1] as List<ActivityEvent>;
        });
      } catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          TabangSnackBar(
            content: Text('Could not load account history: $error'),
          ),
        );
      }
    }

    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          return ValueListenableBuilder<int>(
            valueListenable: _profileRevision,
            builder: (dialogContext, revision, child) {
              final liveUsers = _liveUsers;

              final live = AppRepository.isLive && liveUsers != null
                  ? liveUsers.firstWhere(
                      (candidate) => candidate.id == initialUser.id,
                      orElse: () => initialUser,
                    )
                  : _repo.userById(initialUser.id) ?? initialUser;

              final user = live;
              final eligibility = EligibilityEngine.evaluate(user);
              final isDonor = user.role == UserRole.donor;
              final other = user.id == widget.currentUser.id;

              return AlertDialog(
                title: Row(
                  children: [
                    ClipOval(
                      child: SizedBox(
                        width: 38,
                        height: 38,
                        child: TabangPhoto(
                          user.photoAsset,
                          semanticLabel: '${user.alias} profile photo',
                          creditLabel: user.alias,
                          fallbackIcon: Icons.person_outline,
                          fallbackIconSize: 18,
                        ),
                      ),
                    ),
                    const SizedBox(width: TabangSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user.fullName,
                            style: const TextStyle(fontSize: 15),
                          ),
                          Text(
                            '${user.alias} · ${user.role.label}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w400,
                              color: dialogContext.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                content: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 460,
                    maxHeight: 460,
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            StatusPill(
                              user.status.label,
                              tone: toneForAccount(user.status),
                              dense: true,
                            ),
                            StatusPill(
                              user.role.label,
                              tone: Tone.neutral,
                              dense: true,
                            ),
                            if (live.warningCount > 0)
                              StatusPill(
                                '${live.warningCount} of 3 warnings',
                                tone: Tone.warning,
                                dense: true,
                              ),
                          ],
                        ),
                        const SizedBox(height: TabangSpace.md),
                        _detailRow(dialogContext, 'Email', user.email),
                        _detailRow(dialogContext, 'Phone', user.phone),
                        _detailRow(dialogContext, 'Barangay', user.barangay),
                        _detailRow(
                          dialogContext,
                          'Registered',
                          formatDate(user.registeredOn),
                        ),
                        if (isDonor) ...[
                          const Divider(height: TabangSpace.xl),
                          _detailRow(
                            dialogContext,
                            'Blood type',
                            user.bloodType?.label ?? 'Not recorded',
                          ),
                          _detailRow(
                            dialogContext,
                            'Birth date',
                            user.birthDate == null
                                ? 'Not recorded'
                                : formatDate(user.birthDate!),
                          ),
                          _detailRow(
                            dialogContext,
                            'Weight',
                            user.weightKg == null
                                ? 'Not recorded'
                                : '${user.weightKg!.toStringAsFixed(0)} kg',
                          ),
                          _detailRow(
                            dialogContext,
                            'Donations',
                            '${user.totalDonations}',
                          ),
                          _detailRow(
                            dialogContext,
                            'Last donation',
                            user.lastDonationDate == null
                                ? 'None recorded'
                                : formatDate(user.lastDonationDate!),
                          ),
                          _detailRow(
                            dialogContext,
                            'Component',
                            user.lastDonationComponent?.label ?? 'Not recorded',
                          ),
                          _detailRow(
                            dialogContext,
                            'Blood card',
                            user.bloodCardVerified
                                ? 'Verified'
                                : 'Not verified',
                          ),
                          _detailRow(
                            dialogContext,
                            'Directory',
                            user.isAvailable ? 'Visible' : 'Hidden by donor',
                          ),
                          _detailRow(
                            dialogContext,
                            'Donation types',
                            user.allowedComponents == null
                                ? 'All types allowed'
                                : user.allowedComponents!
                                      .map((component) => component.label)
                                      .join(', '),
                          ),
                          _detailRow(
                            dialogContext,
                            'Eligibility',
                            eligibility.summary,
                          ),
                        ],
                        if (user.suspensionReason != null) ...[
                          const Divider(height: TabangSpace.xl),
                          _detailRow(
                            dialogContext,
                            'Suspension reason',
                            user.suspensionReason!,
                          ),
                        ],
                        ..._warningLines(
                          dialogContext,
                          live,
                          onChanged: () => setDialogState(() {}),
                        ),
                        const Divider(height: TabangSpace.xl),
                        Text(
                          'Recent activity',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: dialogContext.textColor,
                          ),
                        ),
                        const SizedBox(height: TabangSpace.sm),
                        ..._activityLines(dialogContext, user),
                        const SizedBox(height: TabangSpace.md),
                        Text(
                          'Contact details and this record are visible to chapter '
                          'staff and administrators only.',
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.45,
                            color: dialogContext.textMuted,
                          ),
                        ),
                        // The actions live in the body as a wrapped row instead of
                        // the AlertDialog action bar: four buttons could not fit on
                        // one line at this width and the overflow bar stacked them
                        // right-aligned, which read as broken.
                        if (canPrintMemberDocuments(widget.currentUser.role))
                          _memberProfilePdfAction(dialogContext, user),
                        if (!other) ...[
                          const SizedBox(height: TabangSpace.md),
                          Wrap(
                            spacing: TabangSpace.sm,
                            runSpacing: TabangSpace.sm,
                            children: [
                              if (_canManage(user))
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    _editUserProfile(context, user);
                                  },
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 15,
                                  ),
                                  label: const Text('Edit Profile'),
                                ),
                              OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(dialogContext);
                                  _openConversation(context, user);
                                },
                                icon: const Icon(
                                  Icons.chat_bubble_outline,
                                  size: 15,
                                ),
                                label: const Text('Message'),
                              ),
                              if (!user.role.isAdminSide &&
                                  user.status == AccountStatus.verified &&
                                  user.bloodCardVerified)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    _unverifyUser(context, user);
                                  },
                                  icon: const Icon(
                                    Icons.badge_outlined,
                                    size: 15,
                                  ),
                                  label: const Text('Unverify'),
                                ),
                              if (isDonor)
                                ElevatedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    _editDonationWindow(context, user);
                                  },
                                  icon: const Icon(
                                    Icons.event_repeat_outlined,
                                    size: 15,
                                  ),
                                  label: const Text('Donation window'),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Close'),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// Staff-facing warning history inside the account record, with a control to
  /// remove a specific warning. Removing one steps the active ladder down, so a
  /// warning issued by mistake does not sit on the account forever.
  List<Widget> _warningLines(
    BuildContext context,
    AppUser user, {
    required VoidCallback onChanged,
  }) {
    if (AppRepository.isLive) {
      final warnings = _liveWarningsByUser[user.id] ?? const [];
      if (warnings.isEmpty && user.warningCount == 0) return const [];
      if (warnings.isEmpty) {
        return [
          const Divider(height: TabangSpace.xl),
          Text(
            'Active warning count: ${user.warningCount}. No active warning '
            'records were returned.',
            style: TextStyle(fontSize: 12, color: context.textMuted),
          ),
        ];
      }
      return [
        const Divider(height: TabangSpace.xl),
        Text(
          'Moderation warnings · ${user.warningCount} of 3 active',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: context.textColor,
          ),
        ),
        const SizedBox(height: TabangSpace.sm),
        for (final warning in warnings)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: TabangSpace.sm),
            padding: const EdgeInsets.all(TabangSpace.sm),
            decoration: BoxDecoration(
              color: context.warningBg,
              borderRadius: BorderRadius.circular(TabangRadius.xs),
              border: Border.all(
                color: TabangColors.warning.withValues(alpha: 0.28),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Warning ${warning.level} of 3',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: context.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  warning.message,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: context.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${warning.issuedByAlias} · ${formatDateTime(warning.issuedAt)}',
                  style: TextStyle(fontSize: 11, color: context.textMuted),
                ),
              ],
            ),
          ),
      ];
    }
    final warnings = _repo.warningsFor(user.id);
    if (warnings.isEmpty) return const [];
    return [
      const Divider(height: TabangSpace.xl),
      Text(
        'Moderation warnings · ${user.warningCount} of 3 active',
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: context.textColor,
        ),
      ),
      const SizedBox(height: TabangSpace.sm),
      for (final warning in warnings)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: TabangSpace.sm),
          padding: const EdgeInsets.all(TabangSpace.sm),
          decoration: BoxDecoration(
            color: context.warningBg,
            borderRadius: BorderRadius.circular(TabangRadius.xs),
            border: Border.all(
              color: TabangColors.warning.withValues(alpha: 0.28),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Warning ${warning.level} of 3',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        _revokeWarning(context, user, warning, onChanged),
                    icon: const Icon(Icons.undo, size: 14),
                    label: const Text('Remove'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                ],
              ),
              Text(
                warning.message,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${warning.issuedByAlias} · ${formatDateTime(warning.issuedAt)}',
                style: TextStyle(fontSize: 11, color: context.textMuted),
              ),
            ],
          ),
        ),
    ];
  }

  void _revokeWarning(
    BuildContext context,
    AppUser user,
    AccountWarning warning,
    VoidCallback onChanged,
  ) {
    final next = (user.warningCount - 1).clamp(0, 3);
    final removed = _repo.revokeWarning(
      warning.userId,
      warningId: warning.id,
      actorId: widget.currentUser.id,
    );
    if (!removed) return;
    onChanged();
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          'Warning ${warning.level} removed from ${user.alias}. '
          'Active warnings: $next of 3.',
        ),
      ),
    );
  }

  List<Widget> _activityLines(BuildContext context, AppUser user) {
    if (AppRepository.isLive) {
      final events = (_liveActivityByUser[user.id] ?? const [])
          .take(4)
          .toList(growable: false);
      if (events.isEmpty) {
        return [
          Text(
            'No recorded activity yet.',
            style: TextStyle(fontSize: 12, color: context.textMuted),
          ),
        ];
      }
      return [
        for (final event in events)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.history, size: 13, color: context.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: event.summary,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: context.textColor,
                          ),
                        ),
                        TextSpan(
                          text: ' · ${formatRelative(event.at)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ];
    }
    final events = _repo.activityFor(user.id).take(4).toList(growable: false);
    if (events.isEmpty) {
      return [
        Text(
          'No recorded activity yet.',
          style: TextStyle(fontSize: 12, color: context.textMuted),
        ),
      ];
    }
    return [
      for (final event in events)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.history, size: 13, color: context.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: event.summary,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: context.textColor,
                        ),
                      ),
                      TextSpan(
                        text: ' · ${formatRelative(event.at)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  Widget _detailRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 128,
            child: Text(
              label,
              style: TextStyle(fontSize: 11.5, color: context.textMuted),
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

  void _editDonationWindow(BuildContext context, AppUser user) {
    var date = user.lastDonationDate ?? DateTime.now();
    var component = user.lastDonationComponent ?? BloodComponent.packedRbc;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Donation window · ${user.alias}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Use this after a transfusion or late data entry. It moves '
                  'the cooldown anchor without counting another donation.',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: TabangSpace.md),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: dialogContext,
                      initialDate: date,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (picked != null) {
                      setDialogState(() => date = picked);
                    }
                  },
                  icon: const Icon(Icons.calendar_today_outlined, size: 15),
                  label: Text('Last donation: ${formatDate(date)}'),
                ),
                const SizedBox(height: TabangSpace.sm),
                TabangDropdown<BloodComponent>(
                  initialValue: component,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Component donated',
                  ),
                  items: BloodComponent.values
                      .map(
                        (c) => DropdownMenuItem(value: c, child: Text(c.label)),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => component = value ?? component),
                ),
                const SizedBox(height: TabangSpace.sm),
                Text(
                  '${EligibilityEngine.cooldownFor(component)}-day cooldown '
                  'applies to ${component.label.toLowerCase()}.',
                  style: TextStyle(
                    fontSize: 11,
                    color: dialogContext.textMuted,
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
            ElevatedButton(
              onPressed: () async {
                try {
                  final bool changed;
                  if (AppRepository.isLive) {
                    changed = await AppRepository.supabase!
                        .updateDonationWindowLive(
                          userId: user.id,
                          lastDonationDate: date,
                          component: component,
                        );
                    if (changed) await _loadUsers();
                  } else {
                    _repo.updateDonationWindow(
                      user.id,
                      lastDonationDate: date,
                      component: component,
                    );
                    changed = true;
                  }
                  if (!dialogContext.mounted) return;
                  if (!changed) {
                    throw StateError('The donation window was not updated.');
                  }
                  Navigator.pop(dialogContext);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(
                      content: Text('Donation window updated for ${user.alias}.'),
                    ),
                  );
                } catch (error) {
                  if (!dialogContext.mounted) return;
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    TabangSnackBar(
                      content: Text('Could not update donation window: $error'),
                    ),
                  );
                }
              },
              child: const Text('Update window'),
            ),
          ],
        ),
      ),
    );
  }

  /// Staff decide which components a donor may give. Selecting everything
  /// clears the limit; the donor's Donor Hub then locks the components that
  /// were turned off.
  void _editDonationTypes(BuildContext context, AppUser user) {
    final current =
        user.allowedComponents ??
        List<BloodComponent>.of(BloodComponent.values);
    final selected = <BloodComponent>{...current};

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Donation types · ${user.alias}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Choose the components this donor may give. Everything else '
                  'is shown as unavailable in their Donor Hub eligibility and '
                  'is excluded from matching.',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: TabangSpace.xs),
                for (final component in BloodComponent.values)
                  CheckboxListTile(
                    value: selected.contains(component),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      component.label,
                      style: const TextStyle(fontSize: 13),
                    ),
                    onChanged: (on) => setDialogState(() {
                      if (on == true) {
                        selected.add(component);
                      } else if (selected.length > 1) {
                        // Keep at least one type open: an empty list would
                        // silently lock the donor out of every donation.
                        selected.remove(component);
                      }
                    }),
                  ),
                Text(
                  selected.length == BloodComponent.values.length
                      ? 'All types allowed — no staff limit.'
                      : 'Limited to ${selected.length} of '
                            '${BloodComponent.values.length} types.',
                  style: TextStyle(
                    fontSize: 11,
                    color: dialogContext.textMuted,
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
            ElevatedButton(
              onPressed: () async {
                try {
                  final components = selected.toList(growable: false);
                  final bool ok;
                  if (AppRepository.isLive) {
                    ok = await AppRepository.supabase!.setDonorComponentsLive(
                      userId: user.id,
                      components: components,
                    );
                    if (ok) await _loadUsers();
                  } else {
                    ok = _repo.setDonorComponents(
                      user.id,
                      components: components,
                      actorId: widget.currentUser.id,
                    );
                  }
                  if (!dialogContext.mounted) return;
                  if (!ok) {
                    throw StateError('The donation types were not updated.');
                  }
                  Navigator.pop(dialogContext);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(
                      content: Text(
                        'Donation types updated for ${user.alias}.',
                      ),
                    ),
                  );
                } catch (error) {
                  if (!dialogContext.mounted) return;
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    TabangSnackBar(
                      content: Text('Could not update donation types: $error'),
                    ),
                  );
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  void _recordDonation(BuildContext context, AppUser user) {
    var component = BloodComponent.packedRbc;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Record donation for ${user.fullName}?'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This records a completed donation today, increments the '
                  'donation count and starts the component-specific cooldown. '
                  'It does not change blood-bank inventory; add the unit '
                  'separately in inventory management.',
                  style: TextStyle(fontSize: 12.5, height: 1.55),
                ),
                const SizedBox(height: TabangSpace.md),
                TabangDropdown<BloodComponent>(
                  initialValue: component,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Component donated',
                  ),
                  items: BloodComponent.values
                      .map(
                        (c) => DropdownMenuItem(value: c, child: Text(c.label)),
                      )
                      .toList(),
                  onChanged: (v) =>
                      setDialogState(() => component = v ?? component),
                ),
                const SizedBox(height: TabangSpace.sm),
                Text(
                  '${EligibilityEngine.cooldownFor(component)}-day cooldown '
                  'will apply to ${component.label.toLowerCase()}.',
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                try {
                  final bool recorded;
                  if (AppRepository.isLive) {
                    recorded = await AppRepository.supabase!.recordDonationLive(
                      userId: user.id,
                      component: component,
                    );
                    if (recorded) await _loadUsers();
                  } else {
                    _repo.recordDonation(user.id, component: component);
                    recorded = true;
                  }
                  if (!dialogContext.mounted) return;
                  if (!recorded) {
                    throw StateError('The donation was not recorded.');
                  }
                  Navigator.pop(dialogContext);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(
                      content: Text(
                        'Donation recorded for ${user.alias}. Cooldown updated.',
                      ),
                    ),
                  );
                } catch (error) {
                  if (!dialogContext.mounted) return;
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    TabangSnackBar(
                      content: Text('Could not record donation: $error'),
                    ),
                  );
                }
              },
              child: const Text('Record donation'),
            ),
          ],
        ),
      ),
    );
  }

  /// A warning is a recorded moderation decision, not a repeatable tap.
  /// Staff enter the reason, the count is capped at three, and the account is
  /// suspended automatically on the third. Suspended accounts cannot be warned
  /// again until they are reinstated, which resets the count.
}
