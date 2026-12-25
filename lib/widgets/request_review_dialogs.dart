import 'package:material_ui/material_ui.dart';

import '../core/app_repo.dart';
import '../core/eligibility.dart';
import '../core/document_permissions.dart';
import '../core/models.dart';
import '../core/pdf_export.dart';
import '../core/repository.dart';
import '../theme.dart';
import 'common.dart';
import 'request_document_list.dart';
import 'tabang_pdf_preview_page.dart';

/// Demo-mode notification. Live chat methods are not implemented yet.
void notifyRequester(TabangRepository repo, BloodRequest request, String text) {
  repo.startConversation(
    initiatorId: TabangRepository.chapterAccountId,
    otherId: request.requesterId,
    firstMessage: text,
  );
}

/// Staff verification for a submitted blood request.
Future<void> showVerifyRequestDialog(
  BuildContext context,
  BloodRequest request, {
  required AppUser actor,
  Future<void> Function()? onSuccess,
}) async {
  if (!canPrintMemberDocuments(actor.role)) return;

  final demoRepo = TabangRepository.instance;
  final liveRepo = AppRepository.supabase;
  var assignable = <BloodUnit>[];
  String? inventoryLookupError;

  if (request.source == RequestSource.bloodBank) {
    if (AppRepository.isLive) {
      try {
        final now = DateTime.now();
        final liveUnits = await liveRepo!.getAllUnits();
        assignable = liveUnits
            .where(
              (unit) =>
                  unit.component == request.component &&
                  unit.isUsableAt(now) &&
                  Compatibility.canDonateComponentTo(
                    unit.bloodType,
                    request.bloodType,
                    request.component,
                  ),
            )
            .take(request.unitsNeeded)
            .toList(growable: false);
      } catch (error) {
        inventoryLookupError = error.toString();
      }
    } else {
      assignable = demoRepo
          .compatibleUnitsFor(
            recipientType: request.bloodType,
            component: request.component,
          )
          .take(request.unitsNeeded)
          .toList(growable: false);
    }
  }

  if (!context.mounted) return;
  final missingRequestDocuments = RequestDocuments.required
      .where(
        (requiredDocument) => !request.documents.any(
          (document) =>
              document.kind == requiredDocument && document.hasPreview,
        ),
      )
      .toList(growable: false);
  final canVerify = missingRequestDocuments.isEmpty &&
      (request.source != RequestSource.bloodBank ||
          assignable.length == request.unitsNeeded);
  final attachedFiles = request.documents
      .map((document) => '${document.kind}: ${document.fileName}')
      .join('\n');
  final verificationFields = <TabangPdfField>[
    TabangPdfField('Request ID', request.id),
    TabangPdfField('Patient reference', request.patientAlias),
    TabangPdfField('Blood type', request.bloodType.label),
    TabangPdfField('Component', request.component.label),
    TabangPdfField('Units requested', '${request.unitsNeeded}'),
    TabangPdfField('Hospital', request.hospital),
    TabangPdfField('Barangay', request.barangay),
    TabangPdfField('Urgency', request.urgency.name),
    TabangPdfField('Source', request.source.name),
    TabangPdfField(
      'Booked slot',
      request.scheduledFor == null
          ? ''
          : formatDateTime(request.scheduledFor!),
      requiredForExport: false,
    ),
    TabangPdfField('Submitted', formatDateTime(request.createdAt)),
    TabangPdfField(
      'Donor network posting',
      request.postToDonorNetwork ? 'Yes' : 'No',
    ),
    TabangPdfField(
      'Clinical note',
      request.note ?? '',
      requiredForExport: false,
    ),
    TabangPdfField('Attached files', attachedFiles),
    for (final requiredDocument in RequestDocuments.required)
      TabangPdfField(
        requiredDocument,
        request.documents.any(
          (document) =>
              document.kind == requiredDocument && document.hasPreview,
        )
            ? 'Attached'
            : '',
      ),
    TabangPdfField(
      'Compatible units available for assignment',
      assignable.map((unit) => unit.barcode).join(', '),
      requiredForExport: false,
    ),
    TabangPdfField('Verified by', actor.fullName),
    TabangPdfField('Staff account ID', actor.publicHandle ?? actor.mapHandle),
    const TabangPdfField(
      'Document check',
      'To be completed by authorized chapter staff',
      requiredForExport: false,
    ),
    const TabangPdfField(
      'Verification decision',
      'To be completed by authorized chapter staff',
      requiredForExport: false,
    ),
    const TabangPdfField('Staff signature', '', requiredForExport: false),
    const TabangPdfField('Date and time', '', requiredForExport: false),
  ];
  final missingVerificationFields =
      missingRequiredTabangPdfFields(verificationFields);
  final canExportVerificationForm = missingVerificationFields.isEmpty;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      var busy = false;
      var printingForm = false;

      return StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Verify request ${request.id}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Open the attached files and check the booked slot. '
                    'Donors are never asked before verification.',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: dialogContext.textMuted,
                    ),
                  ),
                  const SizedBox(height: TabangSpace.md),
                  Text(
                    'Attached documents',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  RequestDocumentList(
                    documents: request.documents,
                    currentUser: actor,
                    dense: true,
                  ),
                  if (missingRequestDocuments.isNotEmpty) ...[
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      'Verification is disabled. Missing required documents: '
                      '${missingRequestDocuments.join(', ')}.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.orange,
                      ),
                    ),
                  ],
                  if (request.scheduledFor != null) ...[
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      'Booked slot: ${formatDateTime(request.scheduledFor!)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (assignable.isNotEmpty) ...[
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      'Holds attached on approval: '
                      '${assignable.map((unit) => unit.barcode).join(', ')}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ],
                  if (request.source == RequestSource.bloodBank &&
                      assignable.length < request.unitsNeeded) ...[
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      inventoryLookupError != null
                          ? 'Could not load live inventory. Verification is '
                                'disabled until inventory can be checked. '
                                '$inventoryLookupError'
                          : 'Only ${assignable.length} of '
                                '${request.unitsNeeded} compatible, available '
                                '${request.component.label.toLowerCase()} '
                                'units could be assigned. Verification is '
                                'disabled until the full quantity is available.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.orange,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            TextButton.icon(
              onPressed: busy || printingForm
                  ? null
                  : () {
                      Navigator.of(dialogContext).push(
                        MaterialPageRoute<void>(
                          builder: (_) => TabangPdfPreviewPage(
                            title: 'Blood request verification preview',
                            buildBytes: () => buildTabangFormPdfBytes(
                              title: 'Blood request verification',
                              subtitle: 'Staff copy · Request ${request.id}',
                              fields: verificationFields,
                            ),
                          ),
                        ),
                      );
                    },
              icon: const Icon(Icons.visibility_outlined, size: 16),
              label: const Text('Preview form'),
            ),
            Tooltip(
              message: canExportVerificationForm
                  ? 'All required request information is present.'
                  : 'Print / Save PDF is unavailable. Missing: '
                    '${missingVerificationFields.join(', ')}.',
              child: TextButton.icon(
                onPressed: busy || printingForm || !canExportVerificationForm
                    ? null
                    : () async {
                        setDialogState(() => printingForm = true);
                        try {
                          await printTabangFormPdf(
                            title: 'Blood request verification',
                            subtitle: 'Staff copy · Request ${request.id}',
                            fileName: 'tabang-request-verification.pdf',
                            fields: verificationFields,
                          );
                        } catch (error) {
                          if (dialogContext.mounted) {
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              TabangSnackBar(
                                content: Text(
                                  'Could not prepare the verification PDF: $error',
                                ),
                              ),
                            );
                          }
                        } finally {
                          if (dialogContext.mounted) {
                            setDialogState(() => printingForm = false);
                          }
                        }
                      },
                icon: Icon(
                  printingForm
                      ? Icons.hourglass_top_outlined
                      : Icons.picture_as_pdf_outlined,
                  size: 16,
                ),
                label: Text(
                  printingForm ? 'Preparing PDF…' : 'Print / Save PDF',
                ),
              ),
            ),
            FilledButton(
              onPressed: busy || !canVerify
                  ? null
                  : () async {
                      setDialogState(() => busy = true);

                      var ok = false;
                      String? errorMessage;

                      try {
                        if (AppRepository.isLive) {
                          ok = await liveRepo!.verifyRequest(
                            request.id,
                            actorId: actor.id,
                            unitIds: assignable
                                .map((unit) => unit.barcode)
                                .toList(growable: false),
                          );
                        } else {
                          ok = demoRepo.verifyRequest(
                            request.id,
                            actorId: actor.id,
                            unitIds: assignable
                                .map((unit) => unit.barcode)
                                .toList(),
                          );
                        }
                      } catch (error) {
                        errorMessage = error.toString();
                      }

                      if (ok) {
                        await onSuccess?.call();
                      }

                      if (!dialogContext.mounted) return;
                      Navigator.pop(dialogContext);

                      if (!context.mounted) return;

                      if (ok && !AppRepository.isLive) {
                        notifyRequester(
                          demoRepo,
                          request,
                          'Your request ${request.id} '
                          '(${request.bloodType.label} '
                          '${request.component.label}) has been verified. '
                          '${request.scheduledFor == null ? 'The chapter will confirm the details here.' : 'Your appointment is confirmed; please open Requests for the details.'}',
                        );
                      }

                      ScaffoldMessenger.of(context).showSnackBar(
                        TabangSnackBar(
                          content: Text(
                            ok
                                ? 'Request ${request.id} verified and opened.'
                                : errorMessage != null
                                ? 'Verification failed: $errorMessage'
                                : 'Could not verify ${request.id}. '
                                      'Check its status and permissions.',
                          ),
                          action: ok && !AppRepository.isLive
                              ? SnackBarAction(
                                  label: 'Undo',
                                  onPressed: () {
                                    final reverted = demoRepo
                                        .revertRequestVerification(
                                          request.id,
                                          actorId: actor.id,
                                        );

                                    ScaffoldMessenger.of(context).showSnackBar(
                                      TabangSnackBar(
                                        content: Text(
                                          reverted
                                              ? 'Verification undone; '
                                                    '${request.id} is back in review.'
                                              : 'Could not undo verification.',
                                        ),
                                      ),
                                    );
                                  },
                                )
                              : null,
                        ),
                      );
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Verify and open'),
            ),
          ],
        ),
      );
    },
  );
}

/// Reject a submitted request with a reason the requester can read.
Future<void> showRejectRequestDialog(
  BuildContext context,
  BloodRequest request, {
  required AppUser actor,
  Future<void> Function()? onSuccess,
}) {
  final demoRepo = TabangRepository.instance;
  final liveRepo = AppRepository.supabase;
  final reasonController = TextEditingController();
  final allowUndo = request.isAwaitingReview && !AppRepository.isLive;

  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      var busy = false;

      return StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Reject request ${request.id}'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  request.isAwaitingReview
                      ? 'The requester sees this reason, so be specific '
                            'about the document or detail that needs fixing.'
                      : 'This request is already '
                            '${request.status.label.toLowerCase()}. '
                            'Rejecting it closes the request. The requester '
                            'sees this reason.',
                  style: const TextStyle(fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: reasonController,
                  autofocus: true,
                  maxLines: 3,
                  maxLength: 1000,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: 'Reason for rejection',
                    hintText: 'e.g. No transfusion slip attached yet',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final reason = reasonController.text.trim();

                      if (reason.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const TabangSnackBar(
                            content: Text('Please enter a rejection reason.'),
                          ),
                        );
                        return;
                      }

                      setDialogState(() => busy = true);

                      var ok = false;
                      String? errorMessage;

                      try {
                        if (AppRepository.isLive) {
                          ok = await liveRepo!.rejectRequest(
                            request.id,
                            actorId: actor.id,
                            reason: reason,
                          );
                        } else {
                          ok = demoRepo.rejectRequest(
                            request.id,
                            actorId: actor.id,
                            reason: reason,
                          );
                        }
                      } catch (error) {
                        errorMessage = error.toString();
                      }

                      if (ok) {
                        await onSuccess?.call();
                      }

                      if (!dialogContext.mounted) return;
                      Navigator.pop(dialogContext);

                      if (!context.mounted) return;

                      if (ok && !AppRepository.isLive) {
                        notifyRequester(
                          demoRepo,
                          request,
                          request.isAwaitingReview
                              ? 'Your request ${request.id} was reviewed '
                                    'and could not be approved. Reason: $reason'
                              : 'Your request ${request.id} was closed '
                                    'after review. Reason: $reason',
                        );
                      }

                      ScaffoldMessenger.of(context).showSnackBar(
                        TabangSnackBar(
                          content: Text(
                            ok
                                ? 'Request ${request.id} rejected.'
                                : errorMessage != null
                                ? 'Rejection failed: $errorMessage'
                                : 'Could not reject ${request.id}. '
                                      'Check its status and permissions.',
                          ),
                  
                          action: ok && allowUndo
                              ? SnackBarAction(
                                  label: 'Undo',
                                  onPressed: () {
                                    final undone = demoRepo.undoRejectRequest(
                                      request.id,
                                      actorId: actor.id,
                                    );

                                    ScaffoldMessenger.of(context).showSnackBar(
                                      TabangSnackBar(
                                        content: Text(
                                          undone
                                              ? 'Request ${request.id} is '
                                                    'back in the review queue.'
                                              : 'That rejection can no longer '
                                                    'be undone.',
                                        ),
                                      ),
                                    );
                                  },
                                )
                              : null,
                        ),
                      );
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Reject request'),
            ),
          ],
        ),
      );
    },
  ).whenComplete(reasonController.dispose);
}
