import 'package:material_ui/material_ui.dart';

import '../core/app_repo.dart';
import '../core/chat_workspace_filter.dart';
import '../core/models.dart';
import '../theme.dart';
import 'common.dart';
import 'offline_status_banner.dart';
import 'tabang_dropdown.dart';

/// Opens the community-to-administrator system issue form.
///
/// This uses the same administrator-only Project Reports inbox as staff
/// reports, while chapter assistance remains in the separate FAQ & Needs flow.
Future<void> showAdminSystemIssueReportDialog({
  required BuildContext context,
  required AppUser user,
}) async {
  if (!canSubmitAdminSystemReport(user.role)) return;

  if (!AppRepository.isLive) {
    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text('Admin reports require an active TABANG connection.'),
      ),
    );
    return;
  }
  if (!await showInternetRequiredDialog(
    context,
    action: 'send a system report to TABANG administrators',
  )) {
    return;
  }
  if (!context.mounted) return;

  const categories = <String>[
    'System issue',
    'Data correction',
    'Feedback or suggestion',
    'Report a problem',
  ];
  final controller = TextEditingController();
  var category = categories.first;
  String? error;

  final submitted = await showDialogAndWaitForTransition<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: const Text('Report to administrators'),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: MediaQuery.of(dialogContext).size.height * 0.62,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Describe a TABANG system problem, incorrect data, or an '
                  'improvement suggestion. This private report is visible only '
                  'to administrators in Messages → System Reports & Issues.',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: TabangSpace.md),
                TabangDropdown<String>(
                  initialValue: category,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Report category',
                    isDense: true,
                  ),
                  items: [
                    for (final value in categories)
                      DropdownMenuItem(value: value, child: Text(value)),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => category = value ?? category),
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: controller,
                  minLines: 3,
                  maxLines: 5,
                  maxLength: 3900,
                  decoration: const InputDecoration(
                    labelText: 'Describe the issue',
                    hintText:
                        'Include what happened and which part of TABANG is affected.',
                    isDense: true,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: TabangSpace.sm),
                  Text(
                    error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: TabangColors.danger,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () {
              if (controller.text.trim().length < 5) {
                setDialogState(
                  () => error = 'Please provide at least five characters.',
                );
                return;
              }
              Navigator.pop(dialogContext, true);
            },
            icon: const Icon(Icons.send_outlined, size: 16),
            label: const Text('Send report'),
          ),
        ],
      ),
    ),
  );

  final message = controller.text.trim();
  controller.dispose();
  if (submitted != true || !context.mounted) return;

  try {
    final backend = AppRepository.supabase;
    if (backend == null) {
      throw StateError('The TABANG backend is unavailable.');
    }
    await backend.submitProjectFeedback(category: category, message: message);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const TabangSnackBar(
          content: Text('Your report was sent to TABANG administrators.'),
        ),
      );
  } catch (exception) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        TabangSnackBar(
          content: Text('Your report was not sent: $exception'),
        ),
      );
  }
}
