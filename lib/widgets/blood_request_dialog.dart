import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_repo.dart';

import '../core/models.dart';
import '../core/digos_geodata.dart';
import '../core/pdf_export.dart';
import '../core/repository.dart';
import '../theme.dart';
import 'common.dart';
import 'offline_status_banner.dart';
import 'tabang_dropdown.dart';
import 'request_document_list.dart';
import 'tabang_pdf_preview_page.dart';

/// Shared recipient request dialog.
///
/// Submission is a formal request, not an instant reservation: the requester
/// uploads the documents the chapter reviews, books one of the published
/// blood-bank slots, and decides whether the request may also be posted to the
/// donor network. Chapter staff then verify or reject it before any donor is
/// asked to respond. Keeping the dialog in one place means the Blood Bank and
/// Requests surfaces cannot drift apart, and there is no separate appointment
/// flow — the booked slot is part of this request.

/// Plain-language meaning of each urgency level, shown under the selector.
String _urgencyBlurb(RequestUrgency urgency) {
  switch (urgency) {
    case RequestUrgency.critical:
      return 'Critical — the patient needs units now. The chapter releases '
          'stock or confirms a donor as soon as possible, usually within '
          'minutes to a few hours.';
    case RequestUrgency.urgent:
      return 'Urgent — needed within 24–48 hours. The chapter schedules the '
          'next available slot or drive for this patient.';
    case RequestUrgency.routine:
      return 'Routine — planned use, usually three or more days away, such as '
          'a scheduled surgery.';
  }
}

Future<void> showBloodRequestDialog(
  BuildContext context,
  AppUser user, {
  BloodComponent? initialComponent,
  BloodType? initialBloodType,
}) async {
  final repo = TabangRepository.instance;
  final liveRepo = AppRepository.supabase;

  if (AppRepository.isLive &&
      !await showInternetRequiredDialog(
        context,
        action: 'check live blood-bank stock and start a blood request',
      )) {
    return;
  }

  if (liveRepo == null) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text('The live backend is not available. Please try again.'),
      ),
    );
    return;
  }

  final formKey = GlobalKey<FormState>();
  final patientController = TextEditingController();
  final unitsController = TextEditingController(text: '1');
  final noteController = TextEditingController();

  var bloodType = initialBloodType ?? user.bloodType ?? BloodType.oPos;
  var component = initialComponent ?? BloodComponent.packedRbc;
  var urgency = RequestUrgency.urgent;
  var barangay =
      DigosBarangays.canonical(user.barangay) ?? DigosBarangays.all.first;

  List<String> facilityNames;
  if (AppRepository.isLive) {
    try {
      final facilities = await liveRepo.facilities();
      facilityNames = facilities
          .map((row) => (row['name'] as String?)?.trim() ?? '')
          .where((name) => name.isNotEmpty)
          .toSet()
          .toList(growable: false)
        ..sort();
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not load participating facilities: $error'),
        ),
      );
      return;
    }
  } else {
    facilityNames = DigosFacilities.names;
  }

  if (facilityNames.isEmpty) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text(
          'No participating facilities are configured. Please contact the chapter.',
        ),
      ),
    );
    return;
  }

  var hospital = facilityNames.first;

  // Actual files attached by the requester, keyed by document kind. Nothing
  // is pre-ticked: a checkbox is not evidence, so every required document
  // starts empty and submission waits for the real upload.
  final documents = <String, RequestDocument>{};

  late int initialAvailableUnits;

  try {
    initialAvailableUnits = await liveRepo.compatibleAvailableUnitCount(
      recipientType: bloodType,
      component: component,
    );
  } catch (_) {
    if (!context.mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text('Could not check blood-bank inventory. Try again.'),
      ),
    );
    return;
  }

  var availableUnits = initialAvailableUnits;
  var checkingStock = false;
  var stockCheckError = false;
  var submitting = false;
  var printingDraft = false;
  var stockCheckGeneration = 0;

  var postToDonors = true;

  final slots = repo.bloodBankSlots(days: 14);
  DateTime? scheduledFor = slots.isEmpty ? null : slots.first;

  if (!context.mounted) return;

  await showDialogAndWaitForTransition<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final unitsNeeded = int.tryParse(unitsController.text.trim()) ?? 1;
        final hasStock = availableUnits >= unitsNeeded;
        final hasAnyStock = availableUnits > 0;

        final slotDays = <DateTime>[];
        for (final slot in slots) {
          final day = DateTime(slot.year, slot.month, slot.day);
          if (!slotDays.any(
            (existing) =>
                existing.year == day.year &&
                existing.month == day.month &&
                existing.day == day.day,
          )) {
            slotDays.add(day);
          }
        }
        final selectedDay = scheduledFor == null
            ? null
            : DateTime(
                scheduledFor!.year,
                scheduledFor!.month,
                scheduledFor!.day,
              );
        final hours = slots
            .where(
              (slot) =>
                  selectedDay != null &&
                  slot.year == selectedDay.year &&
                  slot.month == selectedDay.month &&
                  slot.day == selectedDay.day,
            )
            .map((slot) => slot.hour)
            .toList(growable: false);

        final hasRequiredDocuments = RequestDocuments.required.every(
          (kind) => documents[kind]?.hasFile ?? false,
        );
        final needsDonorNetwork = !hasStock;
        final canSubmit =
            hasRequiredDocuments &&
            scheduledFor != null &&
            !checkingStock &&
            !stockCheckError &&
            (!needsDonorNetwork || postToDonors) &&
            !submitting;

        Future<void> refreshStock() async {
          final generation = ++stockCheckGeneration;
          final selectedBloodType = bloodType;
          final selectedComponent = component;

          setDialogState(() {
            checkingStock = true;
            stockCheckError = false;
          });

          try {
            final count = await liveRepo.compatibleAvailableUnitCount(
              recipientType: selectedBloodType,
              component: selectedComponent,
            );

            if (!dialogContext.mounted || generation != stockCheckGeneration) {
              return;
            }

            setDialogState(() {
              availableUnits = count;
              checkingStock = false;
              stockCheckError = false;
            });
          } catch (_) {
            if (!dialogContext.mounted || generation != stockCheckGeneration) {
              return;
            }

            setDialogState(() {
              checkingStock = false;
              stockCheckError = true;
            });
          }
        }

        /// Opens the platform file picker and stores the chosen file for
        /// [kind]. Kept inside the builder so it can call [setDialogState].
        Future<void> pickDocument(String kind) async {
          try {
            final file = await FilePicker.pickFile(
              type: FileType.custom,
              allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
            );
            if (file == null) return;
            final length = await file.length() ?? 0;
            if (length > 8 * 1024 * 1024) {
              if (!dialogContext.mounted) return;
              ScaffoldMessenger.of(dialogContext).showSnackBar(
                const TabangSnackBar(
                  content: Text('Attachments must be 8 MB or smaller.'),
                ),
              );
              return;
            }
            final bytes = await file.readAsBytes();
            if (!dialogContext.mounted) return;
            setDialogState(() {
              documents[kind] = RequestDocument(
                kind: kind,
                fileName: file.name,
                bytes: bytes,
                sizeBytes: bytes.length,
              );
            });
          } catch (_) {
            if (!dialogContext.mounted) return;
            ScaffoldMessenger.of(dialogContext).showSnackBar(
              const TabangSnackBar(
                content: Text(
                  'The file picker could not be opened on this device.',
                ),
              ),
            );
          }
        }

        Future<void> previewDocument(String kind) async {
          final document = documents[kind];
          final bytes = document?.bytes;
          if (document == null || bytes == null || bytes.isEmpty) return;

          try {
            final pdfBytes = document.fileName.toLowerCase().endsWith('.pdf')
                ? bytes
                : await buildImageAttachmentPdfBytes(
                    bytes: bytes,
                    fileName: document.fileName,
                  );
            if (!dialogContext.mounted) return;
            await Navigator.of(dialogContext).push(
              MaterialPageRoute<void>(
                builder: (_) => TabangPdfPreviewPage(
                  title: document.fileName,
                  buildBytes: () async => pdfBytes,
                  onRemove: () async {
                    if (!dialogContext.mounted) return false;
                    setDialogState(() => documents.remove(kind));
                    return true;
                  },
                ),
              ),
            );
          } catch (error) {
            if (!dialogContext.mounted) return;
            ScaffoldMessenger.of(dialogContext).showSnackBar(
              TabangSnackBar(
                content: Text('Could not preview ${document.fileName}: $error'),
              ),
            );
          }
        }

        List<TabangPdfField> draftPdfFields() {
          final attachmentSummary = documents.entries
              .map((entry) => '${entry.key}: ${entry.value.fileName}')
              .join('\n');
          return [
            TabangPdfField('Requester', user.fullName),
            TabangPdfField('Contact number', user.phone),
            TabangPdfField('Patient reference', patientController.text),
            TabangPdfField('Participating facility', hospital),
            TabangPdfField('Barangay', barangay),
            TabangPdfField('Blood type', bloodType.label),
            TabangPdfField('Component', component.label),
            TabangPdfField('Units requested', unitsController.text),
            TabangPdfField('Urgency', urgency.name),
            TabangPdfField(
              'Booked slot',
              scheduledFor == null ? '' : formatDateTime(scheduledFor!),
            ),
            TabangPdfField(
              'Post to donor network',
              postToDonors ? 'Yes' : 'No',
            ),
            TabangPdfField(
              'Compatible units seen at print time',
              '$availableUnits',
            ),
            TabangPdfField(
              'Clinical note',
              noteController.text,
              requiredForExport: false,
            ),
            TabangPdfField('Attached documents', attachmentSummary),
            for (final requiredDocument in RequestDocuments.required)
              TabangPdfField(
                requiredDocument,
                documents[requiredDocument]?.hasPreview == true
                    ? 'Attached: ${documents[requiredDocument]!.fileName}'
                    : '',
              ),
          ];
        }

        final missingDraftFields =
            missingRequiredTabangPdfFields(draftPdfFields());
        final canExportDraftPdf = missingDraftFields.isEmpty;

        Future<void> printDraft() async {
          if (printingDraft) return;
          setDialogState(() => printingDraft = true);
          try {
            final fields = draftPdfFields();
            final missingFields = missingRequiredTabangPdfFields(fields);
            if (missingFields.isNotEmpty) {
              Navigator.of(dialogContext).push(
                MaterialPageRoute<void>(
                  builder: (_) => TabangPdfPreviewPage(
                    title: 'Blood request preview',
                    buildBytes: () => buildTabangFormPdfBytes(
                      title: 'Blood request form',
                      subtitle:
                          'Requester copy · Draft only · Not a confirmation of release',
                      fields: fields,
                    ),
                  ),
                ),
              );
              return;
            }

            await printTabangFormPdf(
              title: 'Blood request form',
              subtitle:
                  'Requester copy · Draft only · Not a confirmation of release',
              fileName: 'tabang-blood-request.pdf',
              fields: fields,
            );
          } catch (error) {
            if (!dialogContext.mounted) return;
            ScaffoldMessenger.of(dialogContext).showSnackBar(
              TabangSnackBar(
                content: Text('Could not prepare the PDF: $error'),
              ),
            );
          } finally {
            if (dialogContext.mounted) {
              setDialogState(() => printingDraft = false);
            }
          }
        }

        Future<void> submit() async {
          if (submitting || !formKey.currentState!.validate()) return;
          if (!canSubmit) return;
          if (AppRepository.isLive &&
              !await showInternetRequiredDialog(
                dialogContext,
                action: 'upload request documents and submit the blood request',
              )) {
            return;
          }

          setDialogState(() => submitting = true);

          try {
            final created = await liveRepo.submitBloodRequest(
              patientAlias: patientController.text.trim(),
              bloodType: bloodType,
              component: component,
              unitsNeeded: int.parse(unitsController.text.trim()),
              hospital: hospital,
              barangay: barangay,
              urgency: urgency,
              note: noteController.text.trim().isEmpty
                  ? null
                  : noteController.text.trim(),
              documents: documents.values.toList(growable: false),
              scheduledFor: scheduledFor!,
              postToDonorNetwork: postToDonors,
            );

            if (!dialogContext.mounted) return;

            Navigator.pop(dialogContext);

            ScaffoldMessenger.of(context).showSnackBar(
              TabangSnackBar(
                content: Text(
                  'Request ${created.id} submitted. Chapter staff will '
                  'verify the documents before it is posted.',
                ),
              ),
            );
          } catch (error) {
            if (!dialogContext.mounted) return;

            setDialogState(() => submitting = false);

            final raw = error.toString();
            final message =
                raw.contains('insufficient_stock_donor_network_required')
                ? 'There are not enough compatible units. Enable donor '
                      'network posting to continue.'
                : raw.contains('outside_blood_bank_schedule') ||
                      raw.contains('invalid_schedule')
                ? 'That appointment slot is no longer valid. Choose '
                      'another slot.'
                : raw.contains('document_upload_missing')
                ? 'A document upload could not be verified. Attach the '
                      'documents again.'
                : raw.contains('not_authenticated') ||
                      raw.contains('authentication_required')
                ? 'Your session has expired. Sign in again.'
                : raw.contains('request_not_allowed')
                ? 'Your account is not allowed to submit blood requests.'
                : raw.contains('invalid_request_location')
                ? 'The selected hospital or barangay is no longer available.'
                : raw.contains('required_documents_missing')
                ? 'Attach all three required documents before submitting.'
                : raw.contains('invalid_request_details')
                ? 'Some request details are invalid. Review the form and try again.'
                : 'The request could not be submitted. Please check your '
                      'connection and try again.';

            ScaffoldMessenger.of(dialogContext)
                .showSnackBar(TabangSnackBar(content: Text(message)));
          }
        }

        return AlertDialog(
          title: const Text('Post a blood request'),
          content: SizedBox(
            width: 480,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: patientController,
                      decoration: const InputDecoration(
                        labelText: 'Patient reference',
                        helperText: 'Use a token, not the real patient name',
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Enter a patient reference'
                          : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<String>(
                      initialValue: hospital,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Participating facility',
                      ),
                      items: facilityNames
                          .map(
                            (h) => DropdownMenuItem(
                              value: h,
                              child: Text(h, overflow: TextOverflow.ellipsis),
                            ),
                          )
                          .toList(),
                      onChanged: (v) =>
                          setDialogState(() => hospital = v ?? hospital),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    Row(
                      children: [
                        Expanded(
                          child: TabangDropdown<BloodType>(
                            initialValue: bloodType,
                            isExpanded: true,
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
                            onChanged: (v) {
                              if (v == null || submitting) return;
                              setDialogState(() => bloodType = v);
                              refreshStock();
                            },
                          ),
                        ),
                        const SizedBox(width: TabangSpace.md),
                        Expanded(
                          child: TextFormField(
                            controller: unitsController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Units',
                            ),
                            onChanged: (_) => setDialogState(() {}),
                            validator: (v) {
                              final n = int.tryParse(v ?? '');
                              if (n == null || n < 1) return 'Min 1';
                              if (n > 20) return 'Max 20';
                              return null;
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.md),
                    Row(
                      children: [
                        Expanded(
                          child: TabangDropdown<BloodComponent>(
                            initialValue: component,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Component',
                            ),
                            items: BloodComponent.values
                                .map(
                                  (c) => DropdownMenuItem(
                                    value: c,
                                    child: Text(
                                      c.label,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) {
                              if (v == null || submitting) return;
                              setDialogState(() => component = v);
                              refreshStock();
                            },
                          ),
                        ),
                        const SizedBox(width: TabangSpace.md),
                        Expanded(
                          child: TabangDropdown<RequestUrgency>(
                            initialValue: urgency,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Urgency',
                            ),
                            items: RequestUrgency.values
                                .map(
                                  (u) => DropdownMenuItem(
                                    value: u,
                                    child: Text(u.label),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) =>
                                setDialogState(() => urgency = v ?? urgency),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _urgencyBlurb(urgency),
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: dialogContext.textMuted,
                      ),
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
                    const SizedBox(height: TabangSpace.lg),
                    Text(
                      'Required documents',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: dialogContext.textColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Attach the actual files — PDF or photo, up to 8 MB each. '
                      'Chapter staff check these before the request reaches the '
                      'blood bank or the donor network.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: dialogContext.textMuted,
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    for (final document in RequestDocuments.all)
                      _DocumentUploadTile(
                        kind: document,
                        required: document != RequestDocuments.typingResult,
                        document: documents[document],
                        onPick: () => pickDocument(document),
                        onPreview: () => previewDocument(document),
                        onRemove: () =>
                            setDialogState(() => documents.remove(document)),
                      ),
                    if (!hasRequiredDocuments)
                      const Text(
                        'Attach all three required files before submitting.',
                        style: TextStyle(
                          fontSize: 11,
                          color: TabangColors.danger,
                        ),
                      ),
                    const SizedBox(height: TabangSpace.lg),
                    Text(
                      'Blood-bank schedule',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: dialogContext.textColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Slots follow the chapter schedule: Mon–Fri '
                      '8–11 AM and 1–3 PM, Sat 8–11 AM. Staff can adjust the '
                      'slot when they verify the request.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: dialogContext.textMuted,
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    if (slotDays.isEmpty)
                      const Text(
                        'No published slots are open right now.',
                        style: TextStyle(
                          fontSize: 12,
                          color: TabangColors.danger,
                        ),
                      )
                    else
                      // Plain dropdowns, not form fields: both values derive
                      // from `scheduledFor`, so picking a new day must
                      // immediately rebuild the Time list for that day (a
                      // FormField keeps its old value and could offer an hour
                      // that day does not publish).
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                labelText: 'Day',
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<DateTime>(
                                  value: selectedDay,
                                  isExpanded: true,
                                  isDense: true,
                                  items: slotDays
                                      .map(
                                        (day) => DropdownMenuItem(
                                          value: day,
                                          child: Text(
                                            _formatSlotDay(day),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (day) => setDialogState(() {
                                    if (day == null) return;
                                    final firstHour = slots.firstWhere(
                                      (slot) =>
                                          slot.year == day.year &&
                                          slot.month == day.month &&
                                          slot.day == day.day,
                                    );
                                    scheduledFor = firstHour;
                                  }),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: TabangSpace.md),
                          Expanded(
                            flex: 2,
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                labelText: 'Time',
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<int>(
                                  value:
                                      scheduledFor != null &&
                                          hours.contains(scheduledFor!.hour)
                                      ? scheduledFor!.hour
                                      : null,
                                  isExpanded: true,
                                  isDense: true,
                                  items: hours
                                      .map(
                                        (hour) => DropdownMenuItem(
                                          value: hour,
                                          child: Text(_formatSlotHour(hour)),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (hour) => setDialogState(() {
                                    if (hour == null || selectedDay == null) {
                                      return;
                                    }
                                    scheduledFor = DateTime(
                                      selectedDay.year,
                                      selectedDay.month,
                                      selectedDay.day,
                                      hour,
                                    );
                                  }),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: TabangSpace.lg),
                    Container(
                      padding: const EdgeInsets.all(TabangSpace.sm),
                      decoration: BoxDecoration(
                        color: stockCheckError
                            ? TabangColors.warning.withValues(alpha: 0.10)
                            : hasStock
                            ? TabangColors.success.withValues(alpha: 0.08)
                            : TabangColors.warning.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(TabangRadius.xs),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            stockCheckError
                                ? Icons.warning_amber_outlined
                                : checkingStock
                                ? Icons.sync
                                : hasStock
                                ? Icons.inventory_2_outlined
                                : Icons.people_outline,
                            size: 15,
                            color: hasStock && !stockCheckError
                                ? TabangColors.success
                                : TabangColors.warning,
                          ),
                          const SizedBox(width: TabangSpace.sm),
                          Expanded(
                            child: Text(
                              stockCheckError
                                  ? 'Could not check inventory. Please try changing the '
                                        'blood type or component to retry.'
                                  : checkingStock
                                  ? 'Checking compatible blood-bank inventory...'
                                  : hasStock
                                  ? '$availableUnits compatible '
                                        '${component.label.toLowerCase()} units in stock. '
                                        'The blood bank can process this request after verification.'
                                  : hasAnyStock
                                  ? 'Only $availableUnits compatible '
                                        '${component.label.toLowerCase()} units are available, '
                                        'but $unitsNeeded are needed. Enable donor network posting '
                                        'to cover the shortage.'
                                  : 'No compatible '
                                        '${component.label.toLowerCase()} stock right now. '
                                        'The request must be posted to the donor network.',
                              style: const TextStyle(
                                fontSize: 11.5,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: TabangSpace.sm),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: postToDonors,
                      onChanged: (value) =>
                          setDialogState(() => postToDonors = value ?? false),
                      title: const Text(
                        'Post to the donor network too',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      subtitle: const Text(
                        'If the blood bank cannot cover it, eligible donors '
                        'can offer to donate. Turn this off for a blood-bank '
                        'request only.',
                        style: TextStyle(fontSize: 10.5),
                      ),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: noteController,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Clinical note (optional)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            Tooltip(
              message: canExportDraftPdf
                  ? 'All required request details and attachments are present.'
                  : 'Missing information: ${missingDraftFields.join(', ')}. Preview only.',
              child: TextButton.icon(
                onPressed: submitting || printingDraft ? null : printDraft,
                icon: Icon(
                  canExportDraftPdf
                      ? Icons.picture_as_pdf_outlined
                      : Icons.visibility_outlined,
                  size: 16,
                ),
                label: Text(
                  printingDraft
                      ? 'Preparing PDF…'
                      : canExportDraftPdf
                      ? 'Print / Save PDF'
                      : 'Preview only',
                ),
              ),
            ),
            ElevatedButton.icon(
              onPressed: canSubmit ? submit : null,
              icon: const Icon(Icons.fact_check_outlined, size: 16),
              label: const Text('Submit for verification'),
            ),
          ],
        );
      },
    ),
  );
  patientController.dispose();
  unitsController.dispose();
  noteController.dispose();
}

class _RequestEditAttachment {
  const _RequestEditAttachment({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
  });

  final Uint8List bytes;
  final String fileName;
  final String mimeType;
}

/// Lets the owner correct request details and attachments while the request
/// is awaiting chapter review. Rejected and staff-reviewed requests are locked.
Future<bool> showEditBloodRequestDialog(
  BuildContext context,
  AppUser user,
  BloodRequest request,
) async {
  if (!AppRepository.isLive ||
      request.requesterId != user.id ||
      request.status != RequestStatus.pendingReview) {
    return false;
  }

  final backend = AppRepository.supabase;
  if (backend == null) return false;
  if (!await showInternetRequiredDialog(
    context,
    action: 'edit your pending blood request',
  )) {
    return false;
  }

  List<String> facilities;
  try {
    final rows = await backend.facilities();
    facilities = rows
        .map((row) => (row['name'] as String?)?.trim() ?? '')
        .where((name) => name.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
  } catch (error) {
    if (!context.mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(content: Text('Could not load facilities: $error')),
    );
    return false;
  }
  if (!context.mounted || facilities.isEmpty) return false;

  final repo = TabangRepository.instance;
  final slots = repo.bloodBankSlots(days: 14)
      .where((slot) => slot.isAfter(DateTime.now()))
      .toList(growable: false);
  if (slots.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text('No future blood-bank slots are currently available.'),
      ),
    );
    return false;
  }

  final patientController = TextEditingController(text: request.patientAlias);
  final unitsController = TextEditingController(
    text: request.unitsNeeded.toString(),
  );
  final noteController = TextEditingController(text: request.note ?? '');
  final formKey = GlobalKey<FormState>();

  var hospital = facilities.contains(request.hospital)
      ? request.hospital
      : facilities.first;
  final barangays = DigosGeoData.buildBarangays()
      .map((feature) => feature.name)
      .toList(growable: false);
  var barangay = barangays.contains(request.barangay)
      ? request.barangay
      : barangays.first;
  var bloodType = request.bloodType;
  var component = request.component;
  var urgency = request.urgency;
  var scheduledFor = slots.firstWhere(
    (slot) =>
        request.scheduledFor != null &&
        slot.year == request.scheduledFor!.toLocal().year &&
        slot.month == request.scheduledFor!.toLocal().month &&
        slot.day == request.scheduledFor!.toLocal().day &&
        slot.hour == request.scheduledFor!.toLocal().hour,
    orElse: () => slots.first,
  );
  var postToDonors = request.postToDonorNetwork;
  var saving = false;

  List<RequestDocument> loadedDocuments;
  try {
    loadedDocuments = await backend.requestDocuments(request.id);
  } catch (error) {
    if (!context.mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(content: Text('Could not load request documents: $error')),
    );
    return false;
  }
  if (!context.mounted) return false;
  final existingDocuments = <String, RequestDocument>{
    for (final document in loadedDocuments) document.kind: document,
  };
  final selectedAttachments = <String, _RequestEditAttachment>{};
  final removedDocumentKinds = <String>{};

  try {
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          RequestDocument? visibleDocument(String kind) {
            final selected = selectedAttachments[kind];
            if (selected != null) {
              return RequestDocument(
                kind: kind,
                fileName: selected.fileName,
                bytes: selected.bytes,
                sizeBytes: selected.bytes.length,
              );
            }
            if (removedDocumentKinds.contains(kind)) return null;
            return existingDocuments[kind];
          }

          Future<void> pickDocument(String kind) async {
            try {
              final file = await FilePicker.pickFile(
                type: FileType.custom,
                allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
              );
              if (file == null) return;
              final bytes = await file.readAsBytes();
              if (!dialogContext.mounted) return;
              if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const TabangSnackBar(
                    content: Text('Documents must be non-empty and 8 MB or smaller.'),
                  ),
                );
                return;
              }
              final extension = file.name.split('.').last.toLowerCase();
              final mimeType = switch (extension) {
                'pdf' => 'application/pdf',
                'jpg' || 'jpeg' => 'image/jpeg',
                'png' => 'image/png',
                _ => '',
              };
              if (mimeType.isEmpty) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const TabangSnackBar(
                    content: Text('Choose a PDF, JPG, or PNG document.'),
                  ),
                );
                return;
              }
              setDialogState(() {
                selectedAttachments[kind] = _RequestEditAttachment(
                  bytes: bytes,
                  fileName: file.name,
                  mimeType: mimeType,
                );
                removedDocumentKinds.remove(kind);
              });
            } catch (error) {
              if (!dialogContext.mounted) return;
              ScaffoldMessenger.of(dialogContext).showSnackBar(
                TabangSnackBar(
                  content: Text('Could not open the selected document: $error'),
                ),
              );
            }
          }

          Future<bool> removeDocument(String kind) async {
            final document = visibleDocument(kind);
            if (document == null) return false;
            final confirmed = await showDialog<bool>(
              context: dialogContext,
              builder: (confirmContext) => AlertDialog(
                title: const Text('Remove request document?'),
                content: Text(
                  'Remove "${document.fileName}" from this request? '
                  'Required documents must be replaced before the request can be saved.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(confirmContext, false),
                    child: const Text('Keep document'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(confirmContext, true),
                    child: const Text('Remove document'),
                  ),
                ],
              ),
            );
            if (confirmed != true || !dialogContext.mounted) return false;
            setDialogState(() {
              selectedAttachments.remove(kind);
              if (existingDocuments.containsKey(kind)) {
                removedDocumentKinds.add(kind);
              } else {
                removedDocumentKinds.remove(kind);
              }
            });
            return true;
          }

          Future<void> previewDocument(String kind) async {
            final document = visibleDocument(kind);
            if (document == null) return;
            try {
              Uint8List bytes;
              final selected = selectedAttachments[kind];
              if (selected != null) {
                bytes = selected.bytes;
              } else if (document.bytes != null) {
                bytes = document.bytes!;
              } else if (document.storagePath != null) {
                bytes = await backend.downloadRequestDocument(
                  document.storagePath!,
                );
              } else {
                throw StateError('The original document is unavailable.');
              }
              final pdfBytes = document.fileName.toLowerCase().endsWith('.pdf')
                  ? bytes
                  : await buildImageAttachmentPdfBytes(
                      bytes: bytes,
                      fileName: document.fileName,
                    );
              if (!dialogContext.mounted) return;
              await Navigator.of(dialogContext).push(
                MaterialPageRoute<void>(
                  builder: (_) => TabangPdfPreviewPage(
                    title: document.fileName,
                    buildBytes: () async => pdfBytes,
                    onRemove: () => removeDocument(kind),
                  ),
                ),
              );
            } catch (error) {
              if (!dialogContext.mounted) return;
              ScaffoldMessenger.of(dialogContext).showSnackBar(
                TabangSnackBar(
                  content: Text('Could not preview ${document.fileName}: $error'),
                ),
              );
            }
          }

          return AlertDialog(
          title: const Text('Edit blood request'),
          content: SizedBox(
            width: 480,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'You can edit this request while it is awaiting review and replace or remove uploaded documents. All three required documents must remain attached. Once staff review the request, editing is locked.',
                      style: TextStyle(fontSize: 12, height: 1.45),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: patientController,
                      decoration: const InputDecoration(
                        labelText: 'Patient reference',
                      ),
                      validator: (value) =>
                          value == null || value.trim().length < 2
                              ? 'Enter at least 2 characters'
                              : value.trim().length > 80
                                  ? 'Use at most 80 characters'
                                  : null,
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<String>(
                      initialValue: hospital,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Participating facility',
                      ),
                      items: facilities
                          .map((name) => DropdownMenuItem(
                                value: name,
                                child: Text(name, overflow: TextOverflow.ellipsis),
                              ))
                          .toList(),
                      onChanged: (value) =>
                          setDialogState(() => hospital = value ?? hospital),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<String>(
                      initialValue: barangay,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Barangay'),
                      items: barangays
                          .map((name) => DropdownMenuItem(
                                value: name,
                                child: Text(name),
                              ))
                          .toList(),
                      onChanged: (value) =>
                          setDialogState(() => barangay = value ?? barangay),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    Row(
                      children: [
                        Expanded(
                          child: TabangDropdown<BloodType>(
                            initialValue: bloodType,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Blood type'),
                            items: BloodType.values
                                .map((type) => DropdownMenuItem(
                                      value: type,
                                      child: Text(type.label),
                                    ))
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setDialogState(() => bloodType = value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: TabangSpace.sm),
                        Expanded(
                          child: TabangDropdown<BloodComponent>(
                            initialValue: component,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Component'),
                            items: BloodComponent.values
                                .map((value) => DropdownMenuItem(
                                      value: value,
                                      child: Text(value.label),
                                    ))
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setDialogState(() => component = value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.md),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: unitsController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Units'),
                            validator: (value) {
                              final units = int.tryParse(value ?? '');
                              if (units == null || units < 1 || units > 20) {
                                return 'Enter 1–20';
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(width: TabangSpace.sm),
                        Expanded(
                          child: TabangDropdown<RequestUrgency>(
                            initialValue: urgency,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Urgency'),
                            items: RequestUrgency.values
                                .map((value) => DropdownMenuItem(
                                      value: value,
                                      child: Text(value.label),
                                    ))
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setDialogState(() => urgency = value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TabangDropdown<DateTime>(
                      initialValue: scheduledFor,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Booked slot'),
                      items: slots
                          .map((slot) => DropdownMenuItem(
                                value: slot,
                                child: Text(formatDateTime(slot)),
                              ))
                          .toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() => scheduledFor = value);
                        }
                      },
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextFormField(
                      controller: noteController,
                      maxLines: 3,
                      maxLength: 1000,
                      decoration: const InputDecoration(
                        labelText: 'Clinical note (optional)',
                        alignLabelWithHint: true,
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: postToDonors,
                      onChanged: (value) =>
                          setDialogState(() => postToDonors = value ?? false),
                      title: const Text('Allow donor-network posting'),
                      subtitle: const Text(
                        'Required when compatible blood-bank stock cannot cover the request.',
                      ),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    Text(
                      'Request documents',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(height: TabangSpace.xs),
                    for (final kind in RequestDocuments.all)
                      _DocumentUploadTile(
                        kind: kind,
                        required: RequestDocuments.required.contains(kind),
                        document: visibleDocument(kind),
                        onPick: () => unawaited(pickDocument(kind)),
                        onPreview: () => unawaited(previewDocument(kind)),
                        onRemove: () => unawaited(removeDocument(kind)),
                      ),
                    const SizedBox(height: TabangSpace.xs),
                    Text(
                      'All three required documents must be attached before you can save this edit.',
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        color: context.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;
                      final missingDocuments = RequestDocuments.required
                          .where(
                            (kind) =>
                                !selectedAttachments.containsKey(kind) &&
                                (!existingDocuments.containsKey(kind) ||
                                    removedDocumentKinds.contains(kind)),
                          )
                          .toList(growable: false);
                      if (missingDocuments.isNotEmpty) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          TabangSnackBar(
                            content: Text(
                              'Attach or replace the required documents: ${missingDocuments.join('; ')}.',
                            ),
                          ),
                        );
                        return;
                      }
                      final documentChanges = selectedAttachments.isNotEmpty ||
                          removedDocumentKinds.isNotEmpty;
                      setDialogState(() => saving = true);
                      try {
                        for (final entry in selectedAttachments.entries.toList()) {
                          final uploaded = await backend.requesterReplaceRequestDocument(
                            request: request,
                            documentKind: entry.key,
                            fileName: entry.value.fileName,
                            mimeType: entry.value.mimeType,
                            bytes: entry.value.bytes,
                          );
                          if (!dialogContext.mounted) return;
                          setDialogState(() {
                            existingDocuments[entry.key] = uploaded;
                            selectedAttachments.remove(entry.key);
                            removedDocumentKinds.remove(entry.key);
                          });
                        }
                        for (final kind in removedDocumentKinds.toList()) {
                          final existing = existingDocuments[kind];
                          if (existing != null) {
                            await backend.removeOwnRequestDocument(existing);
                          }
                          if (!dialogContext.mounted) return;
                          setDialogState(() {
                            existingDocuments.remove(kind);
                            removedDocumentKinds.remove(kind);
                          });
                        }
                        final updated = await backend.updateRequesterBloodRequest(
                          requestId: request.id,
                          patientAlias: patientController.text.trim(),
                          bloodType: bloodType,
                          component: component,
                          unitsNeeded: int.parse(unitsController.text.trim()),
                          hospital: hospital,
                          barangay: barangay,
                          urgency: urgency,
                          scheduledFor: scheduledFor,
                          note: noteController.text,
                          postToDonorNetwork: postToDonors,
                        );
                        if (!dialogContext.mounted) return;
                        if (!updated && !documentChanges) {
                          throw StateError('No request details changed.');
                        }
                        Navigator.pop(dialogContext, true);
                      } catch (error) {
                        if (!dialogContext.mounted) return;
                        setDialogState(() => saving = false);
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          TabangSnackBar(
                            content: Text('Could not update request: $error'),
                          ),
                        );
                      }
                    },
              icon: saving
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)
                    )
                  : const Icon(Icons.save_outlined, size: 17),
              label: Text(saving ? 'Saving…' : 'Save changes'),
            ),
          ],
        );
        },
      ),
    );
    return saved == true;
  } finally {
    patientController.dispose();
    unitsController.dispose();
    noteController.dispose();
  }
}

/// One attachment row in the request dialog.
///
/// Shows the file actually chosen, not a checkbox: the requester can attach,
/// replace or remove each document before submitting.
class _DocumentUploadTile extends StatelessWidget {
  const _DocumentUploadTile({
    required this.kind,
    required this.required,
    required this.document,
    required this.onPick,
    required this.onPreview,
    required this.onRemove,
  });

  final String kind;
  final bool required;
  final RequestDocument? document;
  final VoidCallback onPick;
  final VoidCallback onPreview;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final document = this.document;
    final attached = document?.hasFile ?? false;
    return Container(
      margin: const EdgeInsets.only(bottom: TabangSpace.xs),
      padding: const EdgeInsets.symmetric(
        horizontal: TabangSpace.sm,
        vertical: 7,
      ),
      decoration: BoxDecoration(
        color: attached
            ? TabangColors.success.withValues(alpha: 0.06)
            : Colors.transparent,
        border: Border.all(
          color: attached
              ? TabangColors.success.withValues(alpha: 0.45)
              : context.border,
        ),
        borderRadius: BorderRadius.circular(TabangRadius.xs),
      ),
      child: Row(
        children: [
          if (attached)
            Expanded(
              child: RequestDocumentRow(
                document: document!,
                dense: true,
              ),
            )
          else ...[
            Icon(
              Icons.upload_file_outlined,
              size: 18,
              color: context.textMuted,
            ),
            const SizedBox(width: TabangSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    kind,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    required
                        ? 'Required — attach a PDF or photo'
                        : 'Optional — only when the hospital asks for it',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: context.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (attached) ...[
            IconButton(
              tooltip: 'Preview uploaded document',
              visualDensity: VisualDensity.compact,
              onPressed: onPreview,
              icon: const Icon(Icons.visibility_outlined, size: 16),
            ),
            IconButton(
              tooltip: 'Remove attachment',
              visualDensity: VisualDensity.compact,
              onPressed: onRemove,
              icon: const Icon(Icons.close, size: 16),
            ),
          ],
          TextButton(
            onPressed: onPick,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(
              attached ? 'Replace' : 'Attach',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatSlotDay(DateTime day) {
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${weekdays[day.weekday - 1]}, ${months[day.month - 1]} ${day.day}';
}

String _formatSlotHour(int hour) {
  final period = hour >= 12 ? 'PM' : 'AM';
  final display = hour > 12 ? hour - 12 : hour;
  return '$display:00 $period';
}
