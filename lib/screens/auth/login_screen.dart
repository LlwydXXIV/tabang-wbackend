import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../../core/app_repo.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/photo.dart';
import 'register_screen.dart';

/// Sign-in screen.
///
/// Replaces the previous role dropdown, which navigated to the admin
/// dashboard on the strength of a selected string. Credentials are now
/// verified by [AuthService] before any session exists.
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _scrollController = ScrollController();

  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final repository = AppRepository.supabase;

      if (repository == null) {
        throw StateError('Supabase is not initialized.');
      }

      await repository.signInWithPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );

      if (!mounted) return;
      setState(() => _busy = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: [
          // Brand panel — hidden on narrow layouts.
          if (MediaQuery.sizeOf(context).width >= 900)
            const Expanded(flex: 5, child: _BrandPanel()),
          Expanded(
            flex: 4,
            child: Container(
              color: context.surface,
              child: Center(
                child: ScrollConfiguration(
                  // The app-wide Material scroll behaviour adds a persistent
                  // browser-style scrollbar on desktop web, which turns the
                  // phone login into a narrow strip with a stray rail down the
                  // edge. Use a transient, slim thumb instead.
                  behavior: const _LoginScrollBehavior(),
                  child: Scrollbar(
                    key: const ValueKey('loginScrollbar'),
                    controller: _scrollController,
                    thickness: 4,
                    radius: const Radius.circular(TabangRadius.pill),
                    interactive: false,
                    child: SingleChildScrollView(
                      key: const ValueKey('loginScrollView'),
                      controller: _scrollController,
                      padding: const EdgeInsets.all(TabangSpace.xxl),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 380),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _buildHeader(context),
                              const SizedBox(height: TabangSpace.xl),
                              if (_error != null) ...[
                                _buildError(context, _error!),
                                const SizedBox(height: TabangSpace.lg),
                              ],
                              TextFormField(
                                controller: _emailController,
                                keyboardType: TextInputType.emailAddress,
                                autofillHints: const [AutofillHints.email],
                                decoration: const InputDecoration(
                                  labelText: 'Email address',
                                  prefixIcon: Icon(
                                    Icons.alternate_email,
                                    size: 18,
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return 'Enter your email address';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: TabangSpace.md),
                              TextFormField(
                                controller: _passwordController,
                                obscureText: _obscure,
                                autofillHints: const [AutofillHints.password],
                                onFieldSubmitted: (_) => _submit(),
                                decoration: InputDecoration(
                                  labelText: 'Password',
                                  prefixIcon: const Icon(
                                    Icons.lock_outline,
                                    size: 18,
                                  ),
                                  suffixIcon: IconButton(
                                    icon: Icon(
                                      _obscure
                                          ? Icons.visibility_outlined
                                          : Icons.visibility_off_outlined,
                                      size: 18,
                                    ),
                                    onPressed: () =>
                                        setState(() => _obscure = !_obscure),
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.isEmpty) {
                                    return 'Enter your password';
                                  }
                                  return null;
                                },
                              ),
                              if (kDebugMode) ...[
                                const SizedBox(height: TabangSpace.sm),
                                _buildDemoAccountShortcuts(context),
                              ],
                              const SizedBox(height: TabangSpace.xl),
                              SizedBox(
                                height: 46,
                                child: ElevatedButton(
                                  onPressed: _busy ? null : _submit,
                                  child: _busy
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text('Sign in'),
                                ),
                              ),
                              const SizedBox(height: TabangSpace.md),
                              Row(
                                children: [
                                  const Expanded(child: Divider()),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: TabangSpace.md,
                                    ),
                                    child: Text(
                                      'or',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: context.textMuted,
                                      ),
                                    ),
                                  ),
                                  const Expanded(child: Divider()),
                                ],
                              ),
                              const SizedBox(height: TabangSpace.md),
                              SizedBox(
                                height: 46,
                                child: OutlinedButton.icon(
                                  onPressed: _busy ? null : _signInWithGoogle,
                                  icon: const Icon(
                                    Icons.g_mobiledata,
                                    size: 22,
                                  ),
                                  label: const Text('Continue with Google'),
                                ),
                              ),
                              const SizedBox(height: TabangSpace.xl),
                              // Wraps instead of overflowing when the phone
                              // window leaves only ~296 px for the form.
                              Wrap(
                                alignment: WrapAlignment.center,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    'No account yet?',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: context.textMuted,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) =>
                                              const RegisterScreen(),
                                        ),
                                      );
                                    },
                                    child: const Text('Create one'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDemoAccountShortcuts(BuildContext context) {
    return ExpansionTile(
      key: const ValueKey('loginDemoAccountShortcuts'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      leading: Icon(
        Icons.science_outlined,
        size: 19,
        color: context.textMuted,
      ),
      title: const Text(
        'DEMO ACCOUNTS',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
      ),
      subtitle: const Text(
        'Prefill a test login; Supabase authentication still applies.',
        style: TextStyle(fontSize: 11.5),
      ),
      children: [
        for (final account in _demoAccounts)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 8, right: 4),
            title: Text(
              account.name,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${account.role} · ${account.email}',
              style: const TextStyle(fontSize: 11),
            ),
            trailing: const Icon(Icons.north_west, size: 16),
            onTap: () => _fillDemoAccount(account),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
          child: Text(
            'These shortcuts only fill the form. The matching accounts must '
            'exist in Supabase Auth.',
            style: TextStyle(
              fontSize: 10.5,
              height: 1.4,
              color: context.textMuted,
            ),
          ),
        ),
      ],
    );
  }

  void _fillDemoAccount(_DemoAccount account) {
    _emailController.text = account.email;
    _passwordController.text = account.password;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _obscure = true;
    });
  }

  Widget _buildHeader(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const TabangLogo(size: 52),
            // The wordmark sits closer to the mark than the standard gutter;
            // [kTabangWordmarkGap] matches the shell headers exactly.
            const SizedBox(width: kTabangWordmarkGap),
            Text(
              'TABANG',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.4,
                color: context.textColor,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        const PhotoCredit('assets/branding/app_icon.png'),
        const SizedBox(height: TabangSpace.xl),
        Text(
          'Sign in',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: context.textColor,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Centralized donor management for Digos City.',
          style: TextStyle(fontSize: 12.5, color: context.textMuted),
        ),
      ],
    );
  }

  Widget _buildError(BuildContext context, String message) {
    return Container(
      padding: const EdgeInsets.all(TabangSpace.md),
      decoration: BoxDecoration(
        color: context.dangerBg,
        borderRadius: BorderRadius.circular(TabangRadius.sm),
        border: Border.all(color: TabangColors.danger.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 16, color: TabangColors.danger),
          const SizedBox(width: TabangSpace.sm),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 12,
                color: TabangColors.danger,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _signInWithGoogle() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final repository = AppRepository.supabase;

      if (repository == null) {
        throw StateError('Supabase is not initialized.');
      }

      await repository.signInWithGoogle();

      if (!mounted) return;
      setState(() => _busy = false);
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _busy = false;
        _error = 'Google sign-in could not be started. Please try again.';
      });
    }
  }
}

const List<_DemoAccount> _demoAccounts = [
  _DemoAccount(
    name: 'Juan Dela Cruz',
    role: 'Donor',
    email: 'juan.delacruz@tabang.app',
    password: 'donor1234',
  ),
  _DemoAccount(
    name: 'Tere Santos',
    role: 'Donor',
    email: 'tere.santos@tabang.app',
    password: 'donor1234',
  ),
  _DemoAccount(
    name: 'Rafael Mendoza',
    role: 'Inactive donor',
    email: 'rafael.mendoza@tabang.app',
    password: 'donor1234',
  ),
  _DemoAccount(
    name: 'Maria Santos',
    role: 'Recipient',
    email: 'maria.santos@tabang.app',
    password: 'recipient1234',
  ),
  _DemoAccount(
    name: 'Community account',
    role: 'Community',
    email: 'community@tabang.app',
    password: 'community1234',
  ),
  _DemoAccount(
    name: 'Marco Villanueva',
    role: 'Staff',
    email: 'marco.villanueva@tabang.app',
    password: 'staff1234',
  ),
  _DemoAccount(
    name: 'Administrator',
    role: 'Admin',
    email: 'admin@tabang.app',
    password: 'admin1234',
  ),
];

class _DemoAccount {
  const _DemoAccount({
    required this.name,
    required this.role,
    required this.email,
    required this.password,
  });

  final String name;
  final String role;
  final String email;
  final String password;
}

/// Suppresses the persistent Material scrollbar
///
/// The form still scrolls normally (wheel, drag and the transient [Scrollbar]
/// around the view), but desktop-web builds no longer reserve a visible rail
/// down the right edge when the window is phone-sized.
class _LoginScrollBehavior extends MaterialScrollBehavior {
  const _LoginScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Left-hand brand panel.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            TabangColors.crimsonDark,
            TabangColors.crimson,
            Color(0xFF6E1512),
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const TabangPhoto(
            'assets/images/hero_donation.jpg',
            alignment: Alignment.centerRight,
            semanticLabel: 'A donor giving blood at a community drive',
            creditLabel: 'Community blood donation',
            fallbackIcon: Icons.volunteer_activism_outlined,
            fallbackIconSize: 96,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomLeft,
                end: Alignment.topRight,
                colors: [
                  TabangColors.crimsonDark.withValues(alpha: 0.98),
                  TabangColors.crimsonDark.withValues(alpha: 0.88),
                  TabangColors.crimson.withValues(alpha: 0.58),
                ],
                stops: const [0, 0.55, 1],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(TabangSpace.xxxl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),
                const Icon(Icons.water_drop, color: Colors.white, size: 46),
                const SizedBox(height: TabangSpace.xl),
                const Text(
                  'Your single bag of blood\ncan save up to three lives.',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    height: 1.22,
                    letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: TabangSpace.lg),
                Text(
                  'TABANG connects voluntary donors with patients across the 26 '
                  'barangays of Digos City — with tokenized identities, enforced '
                  'donation cooldowns, and ABO/Rh compatibility matching.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 13,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: TabangSpace.xxl),
                const Row(
                  children: [
                    _Stat(value: '26', label: 'Barangays'),
                    SizedBox(width: TabangSpace.xxl),
                    _Stat(value: '8', label: 'Blood types'),
                    SizedBox(width: TabangSpace.xxl),
                    _Stat(value: '12 wk', label: 'Cooldown'),
                  ],
                ),
                const Spacer(),
                Text(
                  'Cor Jesu College · Digos City · 2026',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.62),
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 4),
                const PhotoCredit(
                  'assets/images/hero_donation.jpg',
                  onImage: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.65),
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
