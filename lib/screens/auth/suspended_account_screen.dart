import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/models.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

/// Restricted landing page for an authenticated account that is suspended.
/// No donor, recipient, staff or admin workspace is accessible from this page.
class SuspendedAccountScreen extends StatefulWidget {
  const SuspendedAccountScreen({super.key, required this.user});

  final AppUser user;

  @override
  State<SuspendedAccountScreen> createState() => _SuspendedAccountScreenState();
}

class _SuspendedAccountScreenState extends State<SuspendedAccountScreen> {
  bool _sendingReview = false;
  bool _reviewRequested = false;
  bool _signingOut = false;

  Future<void> _requestReview() async {
    if (_sendingReview || _reviewRequested) return;
    setState(() => _sendingReview = true);
    try {
      final backend = AppRepository.supabase;
      if (backend == null) {
        throw StateError('The account review service is unavailable.');
      }
      final sent = await backend.requestSuspensionReview(
        message: 'Please review my suspended account and advise what is needed for reinstatement.',
      );
      if (!mounted) return;
      if (!sent) {
        throw StateError('No active chapter staff/admin account could be notified.');
      }
      setState(() => _reviewRequested = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text('Your account review request was sent to chapter staff/admins.'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not request an account review: $error')),
      );
    } finally {
      if (mounted) setState(() => _sendingReview = false);
    }
  }

  Future<void> _signOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    try {
      await AppRepository.supabase?.auth.signOut();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not sign out: $error')),
      );
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.user.firstName.trim().isNotEmpty
        ? widget.user.firstName.trim()
        : widget.user.alias;
    final reason = widget.user.suspensionReason?.trim();
    final reviewActionLabel = widget.user.role.isAdminSide
        ? 'Notify administrators'
        : 'Notify chapter staff/admins';
    final reviewAudience = widget.user.role.isAdminSide
        ? 'Administrators can review the suspension and decide whether to reinstate the account.'
        : 'Chapter staff/admins can review the reports and suspension reason. Authorized staff can reinstate the account or escalate the case to an administrator.';

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(TabangSpace.lg),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(TabangSpace.xl),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(TabangRadius.lg),
                border: Border.all(color: TabangColors.danger.withValues(alpha: 0.35)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline,
                    size: 42,
                    color: TabangColors.danger,
                  ),
                  const SizedBox(height: TabangSpace.md),
                  const StatusPill('Account suspended', tone: Tone.danger),
                  const SizedBox(height: TabangSpace.md),
                  Text(
                    'Hello, $name.',
                    style: TextStyle(
                      color: context.textColor,
                      fontSize: 23,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: TabangSpace.sm),
                  Text(
                    'Your TABANG account is currently suspended. Access to donor, recipient and chapter features is paused while the account status is reviewed.',
                    style: TextStyle(
                      color: context.textMuted,
                      fontSize: 13,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: TabangSpace.lg),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(TabangSpace.md),
                    decoration: BoxDecoration(
                      color: context.surfaceAlt,
                      borderRadius: BorderRadius.circular(TabangRadius.md),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Reason recorded by the chapter',
                          style: TextStyle(
                            color: context.textColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          reason == null || reason.isEmpty
                              ? 'No specific reason was recorded. Request a review to ask the chapter for clarification.'
                              : reason,
                          style: TextStyle(
                            color: context.textMuted,
                            fontSize: 12.5,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: TabangSpace.lg),
                  Text(
                    'What happens next?',
                    style: TextStyle(
                      color: context.textColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    reviewAudience,
                    style: TextStyle(
                      color: context.textMuted,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: TabangSpace.lg),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _sendingReview || _reviewRequested
                          ? null
                          : _requestReview,
                      icon: _sendingReview
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(
                              _reviewRequested
                                  ? Icons.check_circle_outline
                                  : Icons.notifications_active_outlined,
                              size: 17,
                            ),
                      label: Text(
                        _sendingReview
                            ? 'Sending request…'
                            : _reviewRequested
                            ? 'Review request sent'
                            : reviewActionLabel,
                      ),
                    ),
                  ),
                  const SizedBox(height: TabangSpace.xs),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: _signingOut ? null : _signOut,
                      child: Text(_signingOut ? 'Signing out…' : 'Sign out'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
