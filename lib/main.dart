import 'dart:async';


import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/app_repo.dart';
import 'core/offline_sync_service.dart';
import 'core/session_persistence.dart';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show SystemNavigator;

import 'core/models.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/suspended_account_screen.dart';
import 'screens/donor/donor_shell.dart';
import 'screens/admin/admin_shell.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/layout.dart';
import 'widgets/offline_status_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prepareAppSessionForLaunch(Uri.base);

  await Supabase.initialize(
    url: 'https://wjmjicuoeazjpjjkrnmt.supabase.co',
    publishableKey: 'sb_publishable_VFqpJpbN0HAmZwBMXQYCOw_vbloxTa2',
    authOptions: tabangWebAuthOptions,
  );

  final client = Supabase.instance.client;
  if (kIsWeb) {
    final refreshToken = readTabAuthRefreshToken();
    if (refreshToken != null && refreshToken.isNotEmpty) {
      try {
        await client.auth.setSession(refreshToken);
      } catch (error) {
        writeTabAuthRefreshToken(null);
        debugPrint('Could not restore this tab session; showing sign-in: $error');
      }
    }
  }
  await AppRepository.initializeSupabase(client);

  runApp(const TabangApp());
}

/// Root widget.
///
/// Supabase's persisted session restores the authenticated dashboard after a
/// browser reload. Each account's last selected tab is restored from session
/// storage; signing out clears that navigation state so the next sign-in
/// starts at Home. The user's role selects the donor or admin shell.
class TabangApp extends StatefulWidget {
  const TabangApp({super.key});

  @override
  State<TabangApp> createState() => _TabangAppState();
}


class _TabangAppState extends State<TabangApp> {
  AppUser? _user;
  bool _sessionLoading = true;
  String? _sessionError;

  StreamSubscription? _authSubscription;
  int _authStateRevision = 0;
  bool _authenticatedThisLaunch = false;

  ThemeMode _themeMode = ThemeMode.light;
  bool _compactNav = false;
  bool _railPinned = true;

  @override
  void initState() {
    super.initState();

    final repository = AppRepository.supabase;

    if (repository == null) {
      _sessionLoading = false;
      _sessionError = 'Supabase is not initialized.';
      return;
    }

    // Supabase restores the browser's saved session on reload. Treat that
    // initial session exactly like a successful sign-in so the user returns
    // to the same role shell and the last selected tab.
    _authSubscription = repository.onAuthStateChange.listen(
      (event) async {
        if (kIsWeb) {
          writeTabAuthRefreshToken(repository.auth.currentSession?.refreshToken);
        }
        final revision = ++_authStateRevision;

        try {
          if (event.event == 'initialSession' && event.userId != null) {
            _authenticatedThisLaunch = true;
          }
          if (event.event == 'signedIn') {
            _authenticatedThisLaunch = true;
          }

          if (event.userId == null) {
            _authenticatedThisLaunch = false;
            clearAppNavigationState();
            await OfflineSyncService.instance.stop();
            if (!mounted || revision != _authStateRevision) return;
            setState(() {
              _applyUserDisplayPreferences(null);
              _user = null;
              _sessionLoading = false;
              _sessionError = null;
            });
            return;
          }

          // Ignore profile/token events until Supabase has announced either
          // a restored session or a sign-in event in this browser tab.
          if (!_authenticatedThisLaunch) return;

          // A previously authenticated account can render from its encrypted
          // local profile snapshot immediately. The network refresh then
          // reconciles server-side role, status and profile changes in place.
          final cachedUser = await repository.cachedCurrentUser();
          if (cachedUser != null) {
            if (!mounted || revision != _authStateRevision) return;
            if (cachedUser.status == AccountStatus.suspended) {
              await OfflineSyncService.instance.stop();
            } else {
              unawaited(
                OfflineSyncService.instance.start(
                  userId: cachedUser.id,
                  repository: repository,
                ),
              );
            }
            setState(() {
              _applyUserDisplayPreferences(cachedUser.id);
              _user = cachedUser;
              _sessionLoading = false;
              _sessionError = null;
            });
            unawaited(() async {
              try {
                final refreshedUser = await repository.fetchProfile();
                if (refreshedUser == null ||
                    !mounted ||
                    revision != _authStateRevision ||
                    repository.auth.currentUser?.id != event.userId) {
                  return;
                }
                setState(() {
                  _applyUserDisplayPreferences(refreshedUser.id);
                  _user = refreshedUser;
                  _sessionLoading = false;
                  _sessionError = null;
                });
              } catch (refreshError) {
                debugPrint(
                  'Background profile refresh failed; keeping the cached profile: $refreshError',
                );
              }
            }());
            return;
          }

          final user = await repository.currentUser();
          if (user != null && user.status != AccountStatus.suspended) {
            unawaited(OfflineSyncService.instance.start(
              userId: user.id,
              repository: repository,
            ));
          } else {
            await OfflineSyncService.instance.stop();
          }

          if (!mounted || revision != _authStateRevision) return;

          setState(() {
            _applyUserDisplayPreferences(user?.id);
            _user = user;
            _sessionLoading = false;
            _sessionError = null;
          });
        } catch (e) {
          if (!mounted || revision != _authStateRevision) return;
          setState(() {
            _applyUserDisplayPreferences(null);
            _user = null;
            _sessionLoading = false;
            _sessionError = e.toString();
          });
        }
      },
      onError: (Object error) {
        if (!mounted) return;
        // A failed silent refresh should return to the login screen, not trap
        // the user on a startup error page with stale session state.
        _authenticatedThisLaunch = false;
        setState(() {
          _applyUserDisplayPreferences(null);
          _user = null;
          _sessionLoading = false;
          _sessionError = null;
        });
      },
    );
  }

  void _applyUserDisplayPreferences(String? userId) {
    if (userId == null || userId.isEmpty) {
      _themeMode = ThemeMode.light;
      _compactNav = false;
      _railPinned = true;
      return;
    }

    _themeMode = switch (readUserPreferenceInt(userId, 'themeMode')) {
      0 => ThemeMode.system,
      2 => ThemeMode.dark,
      _ => ThemeMode.light,
    };
    final savedCompactNav = readUserPreferenceInt(userId, 'compactNav') == 1;
    final savedRailPinned = (readUserPreferenceInt(userId, 'railPinned') ?? 1) == 1;
    // Earlier builds allowed both preferences to be off. Treat that legacy
    // state as slim mode now that the sidebar has no hover or pin control.
    _compactNav = savedCompactNav || !savedRailPinned;
    _railPinned = !_compactNav;
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    unawaited(OfflineSyncService.instance.stop());
    super.dispose();
  }

  void _setThemeMode(ThemeMode mode) {
    final storedValue = switch (mode) {
      ThemeMode.system => 0,
      ThemeMode.light => 1,
      ThemeMode.dark => 2,
    };
    final userId = _user?.id;
    if (userId != null) {
      writeUserPreferenceInt(userId, 'themeMode', storedValue);
    }
    setState(() => _themeMode = mode);
  }

  void _setAuthenticatedUser(AppUser updated) {
    if (!mounted || _user?.id != updated.id) return;
    setState(() => _user = updated);
  }

  void _setCompactNav(bool value) {
    final userId = _user?.id;
    if (userId != null) {
      writeUserPreferenceInt(userId, 'compactNav', value ? 1 : 0);
      writeUserPreferenceInt(userId, 'railPinned', value ? 0 : 1);
    }
    setState(() {
      _compactNav = value;
      _railPinned = !value;
    });
  }

  void _setRailPinned(bool value) {
    final userId = _user?.id;
    if (userId != null) {
      writeUserPreferenceInt(userId, 'railPinned', value ? 1 : 0);
      writeUserPreferenceInt(userId, 'compactNav', value ? 0 : 1);
    }
    setState(() {
      _railPinned = value;
      _compactNav = !value;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TABANG',
      debugShowCheckedModeBanner: false,
      theme: TabangTheme.light,
      darkTheme: TabangTheme.dark,
      themeMode: _themeMode,
      themeAnimationDuration: const Duration(milliseconds: 420),
      themeAnimationCurve: Curves.easeInOutCubic,
      scrollBehavior: const TabangScrollBehavior(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final phoneScale = media.size.width < TabangBreakpoints.phone;
        // Reduce phone typography to 90% while preserving the user's chosen
        // system text scale. Tablet and desktop typography remain unchanged.
        final textScale = media.textScaler.scale(1) * (phoneScale ? 0.9 : 1);
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.linear(textScale)),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeInOutCubic,
            decoration: BoxDecoration(gradient: TabangGradients.page(context)),
            child: SafeArea(
              child: Column(
                children: [
                  const OfflineStatusBanner(),
                  Expanded(child: child ?? const SizedBox.shrink()),
                ],
              ),
            ),
          ),
        );
      },
      home: _sessionLoading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _sessionError != null
          ? Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_off_outlined, size: 42),
                      const SizedBox(height: 12),
                      const Text(
                        'Unable to load your account.',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text(_sessionError!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () {
                          _authenticatedThisLaunch = false;
                          setState(() {
                            _user = null;
                            _sessionLoading = false;
                            _sessionError = null;
                          });
                        },
                        child: const Text('Return to sign in'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : _buildHome(_user),
    );
  }

  Widget _buildHome(AppUser? user) {
    if (user == null) {
      return LoginScreen(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
      );
    }

    if (user.status == AccountStatus.suspended) {
      return SuspendedAccountScreen(user: user);
    }

    if (user.role.isAdminSide) {
      return _guardExit(
        AdminShell(
          user: user,
          onUserUpdated: _setAuthenticatedUser,
          themeMode: _themeMode,
          onThemeModeChanged: _setThemeMode,
          compactNav: _compactNav,
          onCompactNavChanged: _setCompactNav,
          railPinned: _railPinned,
          onRailPinnedChanged: _setRailPinned,
        ),
      );
    }

    return _guardExit(
      DonorShell(
        user: user,
        onUserUpdated: _setAuthenticatedUser,
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
        compactNav: _compactNav,
        onCompactNavChanged: _setCompactNav,
        railPinned: _railPinned,
        onRailPinnedChanged: _setRailPinned,
      ),
    );
  }

  Widget _guardExit(Widget shell) {
    if (kIsWeb ||
        MediaQuery.sizeOf(context).width >= TabangBreakpoints.navigationRail) {
      return shell;
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;

        final leave = await confirmAction(
          context,
          title: 'Exit app?',
          message:
              'You are about to close the app. You stay signed in on this '
              'device and can pick up where you left off.',
          confirmLabel: 'Leave',
        );

        if (leave) await SystemNavigator.pop();
      },
      child: shell,
    );
  }
}

/// Allows click-and-drag scrolling with a mouse or trackpad on every

/// Allows click-and-drag scrolling with a mouse or trackpad on every
/// scrollable, including the horizontal Discover rails. Flutter only enables
/// touch drags by default on web.
class TabangScrollBehavior extends MaterialScrollBehavior {
  const TabangScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}
