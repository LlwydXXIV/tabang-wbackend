import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/offline_sync_service.dart';
import '../../core/models.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/layout.dart';
import '../../widgets/common.dart';
import '../../widgets/offline_status_banner.dart';

/// Settings.
///
/// Notification and privacy preferences are stored on the signed-in user
/// record, so they survive page changes and are visible to the rest of the app.
/// The donor-directory switch is the same `isAvailable` flag used by
/// eligibility and request matching; the barangay switch controls whether the
/// donor's barangay is shown in the directory. The notification switches drive
/// the in-app summaries shown on the Home dashboard.
///
/// Guides and About live in their own destination (About & Help). They are not
/// buried here as a single "Show the welcome guide" tile.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.user,
    this.onUserUpdated,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.compactNav = false,
    this.onCompactNavChanged,
    this.railPinned = true,
    this.onRailPinnedChanged,
  });

  final AppUser user;
  final ValueChanged<AppUser>? onUserUpdated;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  /// Slim-rail preference owned by the root app and scoped to this account.
  final bool compactNav;
  final ValueChanged<bool>? onCompactNavChanged;

  /// Whether desktop sidebars stay expanded instead of opening on hover.
  final bool railPinned;
  final ValueChanged<bool>? onRailPinnedChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TabangRepository _repo = TabangRepository.instance;

  /// Local mirrors of the preference props.
  ///
  /// Settings can be pushed as a standalone route (phone header), where the
  /// route's widget instance is not rebuilt when the root preferences change.
  /// Mirroring the values here makes every switch respond immediately, and
  /// [didUpdateWidget] keeps the page in sync when the shell does rebuild it.
  late ThemeMode _themeMode = widget.themeMode;
  late bool _compactNav = widget.compactNav;
  late bool _railPinned = widget.railPinned;
  AppUser? _userOverride;
  bool _savingProfile = false;

  @override
  void initState() {
    super.initState();
    _repo.addListener(_refresh);
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.user, widget.user)) {
      _userOverride = widget.user;
    }
    if (oldWidget.themeMode != widget.themeMode) _themeMode = widget.themeMode;
    if (oldWidget.compactNav != widget.compactNav) {
      _compactNav = widget.compactNav;
    }
    if (oldWidget.railPinned != widget.railPinned) {
      _railPinned = widget.railPinned;
    }
  }

  @override
  void dispose() {
    _repo.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  AppUser get _user =>
      _userOverride ?? _repo.userById(widget.user.id) ?? widget.user;

  void _showSettingsMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(TabangSnackBar(content: Text(message)));
  }

  Future<void> _saveProfilePatch({
    required Map<String, dynamic> patch,
    required AppUser optimisticUser,
  }) async {
    if (_savingProfile) return;
    final previousUser = _user;
    setState(() {
      _savingProfile = true;
      _userOverride = optimisticUser;
    });

    try {
      var updatedUser = optimisticUser;
      if (AppRepository.isLive) {
        final queued = await OfflineSyncService.instance.saveProfilePatch(patch);
        if (!queued) {
          updatedUser =
              await AppRepository.supabase?.currentUser() ?? optimisticUser;
        }
        if (!mounted) return;
        setState(() => _userOverride = updatedUser);
        widget.onUserUpdated?.call(updatedUser);
        _showSettingsMessage(
          queued
              ? 'Saved securely. This preference will sync when the connection returns.'
              : 'Preference saved to your TABANG account.',
        );
      } else {
        _repo.updateUser(optimisticUser);
        widget.onUserUpdated?.call(optimisticUser);
        _showSettingsMessage('Preference updated.');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _userOverride = previousUser);
      _showSettingsMessage('Could not save this preference: $error');
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<void> _setPublicIdentityVisibility(bool value) async {
    final previousUser = _user;
    if (_savingProfile) return;
    setState(() {
      _savingProfile = true;
      _userOverride = previousUser.copyWith(showRealName: value);
    });

    try {
      AppUser updatedUser;
      if (AppRepository.isLive) {
        if (!await showInternetRequiredDialog(
          context,
          action: 'update your public identity visibility',
        )) {
          if (mounted) setState(() => _userOverride = previousUser);
          return;
        }
        final backend = AppRepository.supabase;
        if (backend == null) {
          throw StateError('The TABANG backend is unavailable.');
        }
        updatedUser = await backend.setPublicIdentityVisibility(value);
      } else {
        updatedUser = previousUser.copyWith(
          showRealName: value,
          publicDisplayName: value ? previousUser.alias : previousUser.publicHandle,
        );
        _repo.updateUser(updatedUser);
      }
      if (!mounted) return;
      setState(() => _userOverride = updatedUser);
      widget.onUserUpdated?.call(updatedUser);
      _showSettingsMessage(
        value
            ? 'Your username is now visible on public identity surfaces.'
            : 'Your public identity now uses ${updatedUser.publicHandle ?? updatedUser.mapHandle}.',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _userOverride = previousUser);
      _showSettingsMessage('Could not update public identity: $error');
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<void> _setDonorAvailability(bool value) async {
    final user = _user;
    try {
      AppUser updatedUser;
      if (AppRepository.isLive) {
        if (!await showInternetRequiredDialog(
          context,
          action: 'update your donor-directory availability',
        )) {
          return;
        }
        updatedUser =
            await AppRepository.supabase!.setDonorAvailabilityLive(value);
      } else {
        _repo.setDonorAvailability(user.id, value);
        updatedUser =
            _repo.userById(user.id) ?? user.copyWith(isAvailable: value);
      }
      if (!mounted) return;
      setState(() => _userOverride = updatedUser);
      widget.onUserUpdated?.call(updatedUser);
      _showSettingsMessage(
        value
            ? 'You are visible as available in the donor directory.'
            : 'You are hidden from the donor directory.',
      );
    } catch (error) {
      _showSettingsMessage('Could not update donor availability: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = _user;
    return SingleChildScrollView(
      padding: context.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The help button is a single compact control, so it rides on the
          // title row at every width instead of dropping under the title on a
          // phone the way a full action row would.
          const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: PageHeader(
                  title: 'Settings',
                  subtitle: 'Appearance, notifications, privacy and account controls.',
                ),
              ),
              SizedBox(width: TabangSpace.sm),
              HelpTip(
                title: 'About these settings',
                message:
                    'Notification and privacy preferences save to your TABANG account. '
                    'Appearance and navigation choices are saved separately for each TABANG account in this browser session. '
                    'Guides, FAQs and image credits are available under About & Help.',
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.xl),

          _section(
            context,
            'Appearance',
            'Choose how TABANG displays for this account on this device.',
            help:
                'Light is the default. Dark applies to this account for this browser session. '
                'The map follows the selected appearance automatically.',
            children: [
              _themeOption(
                context,
                ThemeMode.light,
                Icons.light_mode_outlined,
                'Light',
                'Default · warm surfaces and dark text',
              ),
              _themeOption(
                context,
                ThemeMode.dark,
                Icons.dark_mode_outlined,
                'Dark',
                'Use TABANG’s dark slate theme',
              ),
              _themeOption(
                context,
                ThemeMode.system,
                Icons.brightness_auto_outlined,
                'System',
                'Follow your device appearance setting',
              ),
              const SizedBox(height: TabangSpace.md),
              // The sidebar pin lives in the rail header; this switch only
              // decides how the rail looks. Turning slim rails on also unpins
              // the sidebar, so the two controls can never contradict each
              // other, and pinning the sidebar turns slim rails back off.
              _switchRow(
                context,
                'Slim navigation rails',
                'Hide the names under icons on the bottom bar, and keep the '
                    'side rail at icon width. Pin the sidebar open with the '
                    'pin in its header.',
                _compactNav,
                (value) {
                  setState(() {
                    _compactNav = value;
                    if (value) _railPinned = false;
                  });
                  widget.onCompactNavChanged?.call(value);
                  if (value) widget.onRailPinnedChanged?.call(false);
                },
              ),
              if (MediaQuery.sizeOf(context).width >=
                  TabangBreakpoints.navigationRail)
                _switchRow(
                  context,
                  'Keep sidebar expanded',
                  'Keep the full navigation rail open instead of opening it on hover.',
                  _railPinned,
                  (value) {
                    setState(() {
                      _railPinned = value;
                      if (value) _compactNav = false;
                    });
                    widget.onRailPinnedChanged?.call(value);
                    if (value) widget.onCompactNavChanged?.call(false);
                  },
                ),
            ],
          ),
          const SizedBox(height: TabangSpace.lg),

          _section(
            context,
            'Notifications',
            'What TABANG should summarise for you.',
            help:
                'Choose which updates appear in your Home summary. Turning a '
                'category off hides it immediately.',
            children: [
              _switchRow(
                context,
                'Blood request alerts',
                'Show compatible requests and donor responses in my summary',
                user.notifyRequests,
                _savingProfile
                    ? null
                    : (v) => _saveProfilePatch(
                          patch: {'notify_requests': v},
                          optimisticUser: user.copyWith(notifyRequests: v),
                        ),
              ),
              _switchRow(
                context,
                'Chat messages',
                'Show conversation updates in my summary',
                user.notifyChat,
                _savingProfile
                    ? null
                    : (v) => _saveProfilePatch(
                          patch: {'notify_chat': v},
                          optimisticUser: user.copyWith(notifyChat: v),
                        ),
              ),
              _switchRow(
                context,
                'News and drives',
                'Show upcoming blood drives and campaigns in my summary',
                user.notifyNews,
                _savingProfile
                    ? null
                    : (v) => _saveProfilePatch(
                          patch: {'notify_news': v},
                          optimisticUser: user.copyWith(notifyNews: v),
                        ),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.lg),

          _section(
            context,
            'Privacy & directory',
            'Control what other community members can see.',
            help:
                'Your username is private by default. Turn on public username sharing only '
                'when you want other people to see it. Otherwise, public surfaces use your '
                'role-based ID. Barangay sharing reveals only the barangay name, never a street address.',
            children: [
              _switchRow(
                context,
                'Show my username publicly',
                user.showRealName
                    ? 'Other people see your chosen username on supported public identity surfaces.'
                    : 'Other people see ${user.publicHandle ?? user.mapHandle}. Your username stays private until you opt in.',
                user.showRealName,
                _savingProfile ? null : _setPublicIdentityVisibility,
              ),
              _switchRow(
                context,
                'Share my barangay',
                'Show my barangay on the public donor directory and map.',
                user.shareBarangay,
                _savingProfile
                    ? null
                    : (v) => _saveProfilePatch(
                          patch: {'share_barangay': v},
                          optimisticUser: user.copyWith(shareBarangay: v),
                        ),
              ),
              if (user.role == UserRole.donor)
                _switchRow(
                  context,
                  'Available for donation requests',
                  'Show my donor profile as available. Eligibility and cooldown rules still apply.',
                  user.isAvailable,
                  _setDonorAvailability,
                ),
            ],
          ),
          const SizedBox(height: TabangSpace.lg),

          _section(
            context,
            'Account',
            'Session and identity details.',
            children: [
              _dataRow(context, 'Email', user.email),
              _dataRow(context, 'Registered', formatDate(user.registeredOn)),

            ],
          ),
          const SizedBox(height: TabangSpace.xl),
          Center(
            child: Text(
              AppRepository.isLive
                  ? 'TABANG · Cor Jesu College · Digos City · 2026\n'
                      'Supabase account connected · external hospital systems are not linked.'
                  : 'TABANG · Cor Jesu College · Digos City · 2026\n'
                      'Local preview mode · changes stay on this device.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                height: 1.7,
                color: context.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    String subtitle, {
    required List<Widget> children,
    String? help,
  }) {
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: context.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (help != null) HelpTip(title: title, message: help),
            ],
          ),
          const SizedBox(height: TabangSpace.lg),
          ...children,
        ],
      ),
    );
  }

  Widget _dataRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 124,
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

  Widget _themeOption(
    BuildContext context,
    ThemeMode mode,
    IconData icon,
    String title,
    String subtitle,
  ) {
    final selected = _themeMode == mode;
    return InkWell(
      borderRadius: BorderRadius.circular(TabangRadius.sm),
      onTap: () {
        setState(() => _themeMode = mode);
        widget.onThemeModeChanged(mode);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(
          horizontal: TabangSpace.sm,
          vertical: TabangSpace.sm,
        ),
        margin: const EdgeInsets.only(bottom: 4),
        decoration: BoxDecoration(
          color: selected
              ? (context.isDark
                    ? TabangColors.crimson.withValues(alpha: 0.16)
                    : TabangColors.crimsonSoft)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(TabangRadius.sm),
          border: Border.all(
            color: selected
                ? TabangColors.crimson.withValues(alpha: 0.35)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : context.textMuted,
            ),
            const SizedBox(width: TabangSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: context.textColor,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: context.textMuted),
                  ),
                ],
              ),
            ),
            RadioGroup<ThemeMode>(
              groupValue: _themeMode,
              onChanged: (v) {
                if (v == null) return;
                setState(() => _themeMode = v);
                widget.onThemeModeChanged(v);
              },
              child: Radio<ThemeMode>(value: mode),
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchRow(
    BuildContext context,
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool>? onChanged,
  ) {
    // The whole row is the hit target: users tap the label, not just the
    // little switch, and a disabled row gives no feedback at all.
    return InkWell(
      borderRadius: BorderRadius.circular(TabangRadius.sm),
      onTap: onChanged == null ? null : () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: context.textColor,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: context.textMuted),
                  ),
                ],
              ),
            ),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}
