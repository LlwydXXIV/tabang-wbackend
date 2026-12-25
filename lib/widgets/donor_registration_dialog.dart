import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'package:material_ui/material_ui.dart';

import '../core/app_repo.dart';
import '../core/eligibility.dart';
import '../core/manila_calendar.dart';
import '../core/models.dart';
import '../core/pdf_export.dart';
import '../core/repository.dart';
import '../theme.dart';
import 'common.dart';
import 'tabang_pdf_preview_page.dart';
import 'tabang_dropdown.dart';

class _DonorRegistrationAttachment {
  const _DonorRegistrationAttachment({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
  });

  final Uint8List bytes;
  final String fileName;
  final String mimeType;
}

/// Donor registration interest.
///
/// Registration is finished face-to-face: the chapter fills in the PRC Blood
/// Donor Interview Sheet, runs the physical examination, blood typing and
/// screening, and only then issues (or renews) the donor card. So this dialog
/// does not ask the medical questions — it only tells the chapter who is
/// coming, whether they already hold a card, and when they plan to visit.
Future<bool> showDonorRegistrationDialog(
  BuildContext context,
  AppUser user, {
  DonorApplication? application,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _DonorRegistrationDialog(
      user: user,
      application: application,
    ),
  );
  return result ?? false;
}

class _DonorRegistrationDialog extends StatefulWidget {
  const _DonorRegistrationDialog({required this.user, this.application});

  final AppUser user;
  final DonorApplication? application;

  @override
  State<_DonorRegistrationDialog> createState() =>
      _DonorRegistrationDialogState();
}

class _DonorRegistrationDialogState extends State<_DonorRegistrationDialog> {
  final _cardNumber = TextEditingController();
  final _note = TextEditingController();
  final _weight = TextEditingController();

  /// Null until the applicant picks one of the two paths.
  bool? _hasCard;
  BloodType? _bloodType;
  DateTime? _birthDate;
  DateTime? _preferredVisit;
  bool _submitting = false;
  bool _statusIsError = true;
  String _busyLabel = 'Saving…';
  String? _error;
  final Map<String, _DonorRegistrationAttachment> _selectedDocuments = {};
  List<DonorRegistrationDocument> _savedDocuments = const [];

  DateTime _manilaToday() => manilaToday();

  bool _isBeforeManilaToday(DateTime value) => isBeforeManilaToday(value);

  @override
  void initState() {
    super.initState();
    final application = widget.application;
    _bloodType = widget.user.bloodType;
    _birthDate = widget.user.birthDate;
    _weight.text = widget.user.weightKg?.toString() ?? '';
    if (application != null && !application.isCancelled) {
      _hasCard = application.hasExistingCard;
      _cardNumber.text = application.cardNumber ?? '';
      final savedVisit = application.preferredVisit;
      _preferredVisit = savedVisit != null && _isBeforeManilaToday(savedVisit)
          ? null
          : savedVisit;
      if (savedVisit != null && _preferredVisit == null) {
        _error =
            'The saved planned visit date has passed and was cleared. Choose a new date if needed.';
        _statusIsError = false;
      }
      _note.text = application.note ?? '';
    }
    unawaited(_restoreSavedDraft());
    unawaited(_restoreSavedDocuments());
  }

  Future<void> _restoreSavedDraft() async {
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      final draft = await backend.getDonorRegistrationDraft();
      if (!mounted || draft == null) return;
      setState(() {
        _hasCard = draft['hasExistingCard'] as bool?;
        _cardNumber.text = draft['cardNumber'] as String? ?? '';
        _note.text = draft['note'] as String? ?? '';
        _weight.text = draft['weightKg'] as String? ?? _weight.text;
        final bloodTypeName = draft['bloodType'] as String?;
        if (bloodTypeName != null) {
          for (final value in BloodType.values) {
            if (value.name == bloodTypeName) {
              _bloodType = value;
              break;
            }
          }
        }
        final birthDate = DateTime.tryParse(draft['birthDate'] as String? ?? '');
        final savedVisit = DateTime.tryParse(draft['preferredVisit'] as String? ?? '');
        final preferredVisit = savedVisit != null && _isBeforeManilaToday(savedVisit)
            ? null
            : savedVisit;
        _birthDate = birthDate ?? _birthDate;
        _preferredVisit = preferredVisit;
        if (savedVisit != null && preferredVisit == null) {
          _statusIsError = false;
          _error =
              'The planned visit date saved in this draft has passed and was cleared. Choose a new date if needed.';
        }
      });
    } catch (error) {
      debugPrint('Could not restore donor registration draft: $error');
    }
  }

  Future<void> _restoreSavedDocuments() async {
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      final documents = await backend.donorRegistrationDocuments(widget.user.id);
      if (!mounted) return;
      setState(() => _savedDocuments = documents);
    } catch (error) {
      debugPrint('Could not restore donor registration documents: $error');
    }
  }

  Future<void> _pickDocument(String kind) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
        setState(() {
        _statusIsError = true;
        _error = 'Documents must be non-empty and 8 MB or smaller.';
      });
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
        setState(() {
        _statusIsError = true;
        _error = 'Choose a PDF, JPG, or PNG document.';
      });
        return;
      }
      setState(() {
        _selectedDocuments[kind] = _DonorRegistrationAttachment(
          bytes: bytes,
          fileName: file.name,
          mimeType: mimeType,
        );
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusIsError = true;
        _error = 'Could not read the selected document: $error';
      });
    }
  }

  Future<void> _uploadSelectedDocuments() async {
    if (_selectedDocuments.isEmpty) return;
    final backend = AppRepository.supabase;
    if (backend == null) {
      throw StateError('Connect to the chapter service before uploading documents.');
    }
    for (final entry in _selectedDocuments.entries.toList(growable: false)) {
      final selected = entry.value;
      final uploaded = await backend.uploadDonorRegistrationDocument(
        userId: widget.user.id,
        documentKind: entry.key,
        fileName: selected.fileName,
        mimeType: selected.mimeType,
        bytes: selected.bytes,
      );
      if (!mounted) return;
      setState(() {
        _savedDocuments = [
          ..._savedDocuments.where((item) => item.kind != uploaded.kind),
          uploaded,
        ];
        _selectedDocuments.remove(entry.key);
        _statusIsError = false;
        _error = '${uploaded.kind} uploaded successfully.';
      });
    }
  }

  Future<bool> _removeDocument(String kind) async {
    final selected = _selectedDocuments[kind];
    if (selected != null) {
      if (!mounted) return false;
      setState(() {
        _selectedDocuments.remove(kind);
        _error = '${kind == 'government_id' ? 'Government/school ID' : 'PRC donor card'} removed from this draft.';
        _statusIsError = false;
      });
      return true;
    }

    final matching = _savedDocuments.where((document) => document.kind == kind);
    if (matching.isEmpty) return false;
    final document = matching.first;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove uploaded document?'),
        content: Text('Remove "${document.fileName}" from your donor registration? You can upload a replacement later.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep document'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove document'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    final backend = AppRepository.supabase;
    if (backend == null) {
      setState(() {
        _statusIsError = true;
        _error = 'The document service is unavailable.';
      });
      return false;
    }
    setState(() {
      _submitting = true;
      _busyLabel = 'Removing document…';
      _statusIsError = false;
      _error = null;
    });
    try {
      await backend.deleteDonorRegistrationDocument(document);
      if (!mounted) return false;
      setState(() {
        _savedDocuments = _savedDocuments
            .where((item) => item.id != document.id)
            .toList(growable: false);
        _submitting = false;
        _statusIsError = false;
        _error = '${document.fileName} removed. Upload a replacement if it is still required.';
      });
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() {
        _submitting = false;
        _statusIsError = true;
        _error = 'Could not remove ${document.fileName}: $error';
      });
      return false;
    }
  }

  Future<void> _previewDocument(String kind) async {
    try {
      Uint8List? bytes;
      String fileName;
      String mimeType;
      final selected = _selectedDocuments[kind];
      if (selected != null) {
        bytes = selected.bytes;
        fileName = selected.fileName;
        mimeType = selected.mimeType;
      } else {
        final saved = _savedDocuments.where((item) => item.kind == kind);
        if (saved.isEmpty) return;
        final document = saved.first;
        final backend = AppRepository.supabase;
        if (backend == null) throw StateError('Document service is unavailable.');
        bytes = await backend.downloadDonorRegistrationDocument(document.storagePath);
        fileName = document.fileName;
        mimeType = document.mimeType;
      }
      if (!mounted || bytes.isEmpty) return;
      final pdfBytes = mimeType == 'application/pdf'
          ? bytes
          : await buildImageAttachmentPdfBytes(bytes: bytes, fileName: fileName);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabangPdfPreviewPage(
            title: fileName,
            buildBytes: () async => pdfBytes,
            onRemove: widget.application?.status == DonorApplicationStatus.verified
                ? null
                : () => _removeDocument(kind),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not preview document: $error')),
      );
    }
  }

  List<String> _missingRegistrationRequirements() {
    final missing = <String>[];
    if (_hasCard == null) missing.add('Choose whether you already have a PRC donor card');
    if (_birthDate == null) {
      missing.add('Date of birth');
    } else {
      final age = _age;
      if (age != null &&
          (age < EligibilityEngine.minimumAge || age > EligibilityEngine.maximumAge)) {
        missing.add('Age must be within the chapter registration range');
      }
    }
    final weight = double.tryParse(_weight.text.trim());
    if (weight == null || weight < EligibilityEngine.minimumWeightKg) {
      missing.add('Weight in kilograms');
    }
    final hasGovernmentId = _selectedDocuments.containsKey('government_id') ||
        _savedDocuments.any((document) => document.kind == 'government_id' && document.hasPreview);
    if (!hasGovernmentId) missing.add('Government or school ID upload');
    if (_hasCard == true) {
      final hasDonorCard = _selectedDocuments.containsKey('prc_donor_card') ||
          _savedDocuments.any(
            (document) => document.kind == 'prc_donor_card' && document.hasPreview,
          );
      if (!hasDonorCard) missing.add('PRC donor card copy');
      if (_cardNumber.text.trim().isEmpty) missing.add('PRC donor card number');
    }
    return missing;
  }

  Future<bool> _saveDraft() async {
    final backend = AppRepository.supabase;
    if (backend == null) {
      setState(() {
        _statusIsError = true;
        _error = 'Connect to the internet to securely save this draft.';
      });
      return false;
    }
    setState(() {
      _submitting = true;
      _busyLabel = 'Uploading documents…';
      _statusIsError = false;
      _error = null;
    });
    try {
      await _uploadSelectedDocuments();
      if (mounted) setState(() => _busyLabel = 'Saving draft…');
      final saved = await backend.saveDonorRegistrationDraft({
        'hasExistingCard': _hasCard,
        'cardNumber': _cardNumber.text.trim(),
        'bloodType': _bloodType?.name,
        'birthDate': _birthDate?.toIso8601String(),
        'weightKg': _weight.text.trim(),
        'preferredVisit': _preferredVisit?.toIso8601String(),
        'note': _note.text.trim(),
      });
      if (!saved) throw StateError('The draft was not saved.');
      if (!mounted) return false;
      setState(() {
        _submitting = false;
        _statusIsError = false;
        _error = 'Draft saved securely. You can continue later without submitting.';
      });
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() {
        _submitting = false;
        _statusIsError = true;
        _error = 'Could not save your draft: $error';
      });
      return false;
    }
  }

  @override
  void dispose() {
    _cardNumber.dispose();
    _note.dispose();
    _weight.dispose();
    super.dispose();
  }

  /// Birth date and weight are the two eligibility inputs the chapter cannot
  /// verify remotely; collecting them here means a donor verified from the
  /// queue can actually be matched instead of failing on missing weight.
  Future<void> _pickBirthDate() async {
    final now = _manilaToday();
    final picked = await showDatePicker(
      context: context,
      initialDate: _birthDate ?? DateTime(now.year - 25, now.month, now.day),
      firstDate: DateTime(now.year - 66, 1, 1),
      lastDate: now,
      helpText: 'Your date of birth',
    );
    if (picked != null) setState(() => _birthDate = picked);
  }

  int? get _age {
    final dob = _birthDate;
    if (dob == null) return null;
    final now = _manilaToday();
    var years = now.year - dob.year;
    if (now.month < dob.month ||
        (now.month == dob.month && now.day < dob.day)) {
      years--;
    }
    return years;
  }

  Future<void> _pickVisit() async {
    final now = _manilaToday();
    final picked = await showDatePicker(
      context: context,
      initialDate: _preferredVisit ?? now.add(const Duration(days: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 120)),
      helpText: 'When do you plan to visit the chapter?',
    );
    if (picked != null) setState(() => _preferredVisit = picked);
  }

  Future<void> _submit() async {
    final preferredVisit = _preferredVisit;
    if (preferredVisit != null && _isBeforeManilaToday(preferredVisit)) {
      setState(() {
        _preferredVisit = null;
        _submitting = false;
        _statusIsError = false;
        _error =
            'The planned visit date has passed and was cleared. Choose today or a later date if you want to include a visit date.';
      });
      return;
    }
    final missing = _missingRegistrationRequirements();
    if (missing.isNotEmpty) {
      final saved = await _saveDraft();
      if (!mounted) return;
      setState(() {
        _statusIsError = !saved;
        _error = saved
            ? 'Registration was not submitted. Your progress was saved as a draft. '
                'Complete: ${missing.join('; ')}.'
            : 'Registration was not submitted. Complete: ${missing.join('; ')}. '
                'Draft saving failed; check the connection and try Save draft again.';
      });
      return;
    }
    if (_hasCard == null) {
      setState(() {
        _statusIsError = true;
        _error = 'Choose whether you already have a donor card.';
      });
      return;
    }
    final age = _age;
    if (age == null) {
      setState(() {
        _statusIsError = true;
        _error = 'Add your date of birth.';
      });
      return;
    }
    if (age < EligibilityEngine.minimumAge ||
        age > EligibilityEngine.maximumAge) {
      setState(() {
        _statusIsError = true;
        _error =
            'Donors must be between ${EligibilityEngine.minimumAge} and '
            '${EligibilityEngine.maximumAge} years old.';
      });
      return;
    }
    final weight = double.tryParse(_weight.text.trim());
    if (weight == null) {
      setState(() {
        _statusIsError = true;
        _error = 'Add your weight in kilograms.';
      });
      return;
    }
    if (weight < EligibilityEngine.minimumWeightKg) {
      setState(() {
        _statusIsError = true;
        _error =
            'Donors must weigh at least '
            '${EligibilityEngine.minimumWeightKg.toStringAsFixed(0)} kg.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _busyLabel = _selectedDocuments.isEmpty
          ? 'Sending to chapter…'
          : 'Uploading documents…';
      _statusIsError = false;
      _error = null;
    });

    // Device clocks can differ slightly from the database clock at Manila
    // midnight. A visit date is optional, so if PostgreSQL rejects it as
    // already past, retry the same registration once without that date.
    var expiredVisitDateOmitted = false;
    final liveRepository = AppRepository.supabase;
    if (liveRepository != null) {
      try {
        await _uploadSelectedDocuments();
        if (mounted) setState(() => _busyLabel = 'Sending to chapter…');
        Future<void> submitLiveRegistration(DateTime? visitDate) async {
          await liveRepository.submitDonorApplicationLive(
            hasExistingCard: _hasCard!,
            cardNumber: (_hasCard! && _cardNumber.text.trim().isNotEmpty)
                ? _cardNumber.text.trim()
                : null,
            bloodType: _bloodType,
            birthDate: _birthDate!,
            weightKg: weight,
            preferredVisit: visitDate,
            note: _note.text.trim().isEmpty ? null : _note.text.trim(),
          );
        }

        try {
          await submitLiveRegistration(_preferredVisit);
        } catch (error) {
          final isExpiredVisitDate =
              error.toString().toLowerCase().contains('preferred_visit_in_past');
          if (!isExpiredVisitDate || _preferredVisit == null) rethrow;

          expiredVisitDateOmitted = true;
          if (mounted) {
            setState(() {
              _preferredVisit = null;
              _busyLabel = 'Retrying without the expired visit date…';
              _statusIsError = false;
              _error =
                  'The selected visit date passed while the form was open. '
                  'That optional date was cleared; your registration is being submitted.';
            });
          }
          await submitLiveRegistration(null);
        }
      } catch (error) {
        if (!mounted) return;
        final rawError = error.toString().toLowerCase();
        final friendlyError = switch (true) {
          _ when rawError.contains('preferred_visit_in_past') =>
            'The planned visit date is earlier than today in Philippine time. '
                'The date has been cleared; choose today or a later date and submit again.',
          _ when rawError.contains('government_or_school_id_required') =>
            'Upload a valid government or school ID before submitting.',
          _ when rawError.contains('prc_donor_card_document_and_number_required') =>
            'Upload your PRC donor card and enter its card number, or change your answer to indicate that you do not have a donor card.',
          _ when rawError.contains('donor_age_out_of_range') =>
            'The date of birth does not meet the chapter donor age requirements.',
          _ when rawError.contains('donor_weight_out_of_range') =>
            'The recorded weight does not meet the chapter donor eligibility requirements.',
          _ when rawError.contains('donor_registration_not_allowed') =>
            'This account is not eligible to submit a new donor registration.',
          _ => 'Registration could not be submitted: $error',
        };
        setState(() {
          _submitting = false;
          if (rawError.contains('preferred_visit_in_past')) {
            _preferredVisit = null;
          }
          _statusIsError = true;
          _error = friendlyError;
        });
        return;
      }
    } else {
      await _uploadSelectedDocuments();
      final application = TabangRepository.instance.submitDonorApplication(
        userId: widget.user.id,
        hasExistingCard: _hasCard!,
        cardNumber: (_hasCard! && _cardNumber.text.trim().isNotEmpty)
            ? _cardNumber.text.trim()
            : null,
        bloodType: _bloodType,
        birthDate: _birthDate,
        weightKg: weight,
        preferredVisit: _preferredVisit,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
      );

      if (!mounted) return;
      if (application == null) {
        setState(() {
          _submitting = false;
          _statusIsError = true;
          _error = 'This account cannot register as a donor right now.';
        });
        return;
      }
    }

    final backend = AppRepository.supabase;
    if (backend != null) {
      try {
        await backend.deleteDonorRegistrationDraft();
      } catch (error) {
        debugPrint('Could not clear submitted donor registration draft: $error');
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          expiredVisitDateOmitted
              ? 'Donor registration submitted. The expired optional visit date was omitted, and the chapter review queue has been notified.'
              : 'Donor registration submitted. The chapter review queue has been notified.',
        ),
      ),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final hasCard = _hasCard;
    final statusLabel = _error == null
        ? null
        : _statusIsError
        ? 'Needs attention'
        : _error!.toLowerCase().contains('draft')
        ? 'Draft saved'
        : _error!.toLowerCase().contains('uploaded')
        ? 'Uploaded'
        : 'Saved';

    return AlertDialog(
      title: Text(widget.application == null ? 'Register as a blood donor' : 'Update donor registration'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Donor registration is completed in person at the Philippine '
                'Red Cross — Davao del Sur Chapter in Digos City. The '
                'interview, physical examination, blood typing and screening '
                'all happen there, and the chapter issues or renews your donor '
                'card afterwards.',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: context.textMuted,
                ),
              ),
              const SizedBox(height: TabangSpace.lg),
              Text(
                'Do you already have a PRC donor card?',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              _choice(
                context,
                selected: hasCard == true,
                icon: Icons.badge_outlined,
                title: 'Yes, I have a donor card',
                subtitle: 'Staff verifies the card and your details on site.',
                onTap: () => setState(() => _hasCard = true),
              ),
              const SizedBox(height: TabangSpace.sm),
              _choice(
                context,
                selected: hasCard == false,
                icon: Icons.person_add_alt_1_outlined,
                title: 'No, I need a new donor card',
                subtitle:
                    'The chapter walks you through the first-time process.',
                onTap: () => setState(() => _hasCard = false),
              ),
              if (hasCard == true) ...[
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: _cardNumber,
                  decoration: const InputDecoration(
                    labelText: 'PRC donor card number',
                    prefixIcon: Icon(Icons.numbers_outlined, size: 18),
                    helperText: 'Required when you already have a PRC donor card',
                    isDense: true,
                  ),
                ),
              ],
              const SizedBox(height: TabangSpace.md),
              Text(
                'Registration documents',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: TabangSpace.xs),
              Text(
                'Upload a government or school ID. If you already have a PRC donor card, upload its copy and enter the card number. '
                'The interview, physical examination, blood typing and screening are completed at the chapter.',
                style: TextStyle(fontSize: 11.5, height: 1.4, color: context.textMuted),
              ),
              const SizedBox(height: TabangSpace.sm),
              _registrationDocumentTile(
                context,
                kind: 'government_id',
                title: 'Government or school ID',
                required: true,
              ),
              if (hasCard == true)
                _registrationDocumentTile(
                  context,
                  kind: 'prc_donor_card',
                  title: 'PRC donor card copy',
                  required: true,
                ),
              const SizedBox(height: TabangSpace.md),
              TabangDropdown<BloodType?>(

                initialValue: _bloodType,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Blood type (if you know it)',
                  helperText:
                      'The chapter types your blood during screening if not',
                  prefixIcon: Icon(Icons.water_drop_outlined, size: 18),
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<BloodType?>(
                    value: null,
                    child: Text("I don't know yet"),
                  ),
                  ...BloodType.values.map(
                    (t) => DropdownMenuItem<BloodType?>(
                      value: t,
                      child: Text(t.label),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _bloodType = v),
              ),
              const SizedBox(height: TabangSpace.md),
              InkWell(
                borderRadius: BorderRadius.circular(TabangRadius.sm),
                onTap: _pickBirthDate,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Date of birth',
                    helperText: 'Donors must be 18–65 years old',
                    prefixIcon: Icon(Icons.cake_outlined, size: 18),
                    suffixIcon: Icon(Icons.calendar_today_outlined, size: 16),
                    isDense: true,
                  ),
                  child: Text(
                    _birthDate == null
                        ? 'Pick your birth date'
                        : '${formatDate(_birthDate!)}'
                              '${_age == null ? '' : ' · $_age years old'}',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: _birthDate == null
                          ? context.textMuted
                          : context.textColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              TextField(
                controller: _weight,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Weight in kilograms',
                  helperText: 'Donors must weigh at least 50 kg',
                  prefixIcon: Icon(Icons.monitor_weight_outlined, size: 18),
                  isDense: true,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              InkWell(
                borderRadius: BorderRadius.circular(TabangRadius.sm),
                onTap: _pickVisit,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Planned visit (optional)',
                    helperText: 'Tells the chapter which day to expect you',
                    prefixIcon: Icon(Icons.event_available_outlined, size: 18),
                    suffixIcon: Icon(Icons.calendar_today_outlined, size: 16),
                    isDense: true,
                  ),
                  child: Text(
                    _preferredVisit == null
                        ? 'Pick a day'
                        : formatDate(_preferredVisit!),
                    style: TextStyle(
                      fontSize: 13.5,
                      color: _preferredVisit == null
                          ? context.textMuted
                          : context.textColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              TextField(
                controller: _note,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Note for chapter staff (optional)',
                  hintText: 'Anything they should know before you arrive',
                  isDense: true,
                ),
              ),
              const SizedBox(height: TabangSpace.lg),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(TabangSpace.md),
                decoration: BoxDecoration(
                  color: context.surfaceAlt,
                  borderRadius: BorderRadius.circular(TabangRadius.sm),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bring these to the chapter',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final requirement in kDonorRequirements)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.check_circle_outline,
                              size: 15,
                              color: TabangColors.crimson,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                requirement,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.4,
                                  color: context.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: TabangSpace.md),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    StatusPill(
                      statusLabel!,
                      tone: _statusIsError ? Tone.danger : Tone.success,
                      dense: true,
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _statusIsError
                              ? TabangColors.danger
                              : TabangColors.success,
                        ),
                      ),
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
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).pop(false),
          child: const Text('Close'),
        ),
        TextButton.icon(
          onPressed: _submitting ? null : () => _saveDraft(),
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('Save draft'),
        ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.send_outlined, size: 17),
          label: Text(_submitting ? _busyLabel : 'Send to chapter'),
        ),
      ],
    );
  }

  Widget _registrationDocumentTile(
    BuildContext context, {
    required String kind,
    required String title,
    required bool required,
  }) {
    final selected = _selectedDocuments[kind];
    DonorRegistrationDocument? saved;
    for (final document in _savedDocuments) {
      if (document.kind == kind && document.hasPreview) {
        saved = document;
        break;
      }
    }
    final fileName = selected?.fileName ?? saved?.fileName;
    final attached = fileName != null;
    return Container(
      margin: const EdgeInsets.only(bottom: TabangSpace.xs),
      padding: const EdgeInsets.symmetric(
        horizontal: TabangSpace.sm,
        vertical: TabangSpace.xs,
      ),
      decoration: BoxDecoration(
        color: attached
            ? TabangColors.success.withValues(alpha: 0.06)
            : context.surfaceAlt,
        borderRadius: BorderRadius.circular(TabangRadius.sm),
        border: Border.all(color: attached ? TabangColors.success.withValues(alpha: 0.35) : context.border),
      ),
      child: Row(
        children: [
          Icon(
            attached ? Icons.verified_outlined : Icons.upload_file_outlined,
            size: 19,
            color: attached ? TabangColors.success : context.textMuted,
          ),
          const SizedBox(width: TabangSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: context.textColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  attached
                      ? fileName
                      : required ? 'Required before submitting' : 'Optional',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: context.textMuted),
                ),
              ],
            ),
          ),
          if (attached) ...[
            IconButton(
              tooltip: 'Preview $title',
              onPressed: _submitting ? null : () => _previewDocument(kind),
              icon: const Icon(Icons.visibility_outlined, size: 17),
            ),
            if (widget.application?.status != DonorApplicationStatus.verified)
              IconButton(
                tooltip: 'Remove $title',
                onPressed: _submitting ? null : () => _removeDocument(kind),
                icon: const Icon(Icons.delete_outline, size: 17),
              ),
          ],
          TextButton.icon(
            onPressed: _submitting ? null : () => _pickDocument(kind),
            icon: const Icon(Icons.attach_file, size: 16),
            label: Text(attached ? 'Replace' : 'Upload'),
          ),
        ],
      ),
    );
  }

  Widget _choice(
    BuildContext context, {
    required bool selected,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(TabangRadius.sm),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(TabangSpace.md),
        decoration: BoxDecoration(
          color: selected
              ? (context.isDark
                    ? TabangColors.crimson.withValues(alpha: 0.14)
                    : TabangColors.crimsonSoft.withValues(alpha: 0.6))
              : Colors.transparent,
          borderRadius: BorderRadius.circular(TabangRadius.sm),
          border: Border.all(
            color: selected ? TabangColors.crimson : context.border,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? TabangColors.crimson : context.textMuted,
            ),
            const SizedBox(width: TabangSpace.sm),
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
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: context.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 18,
              color: selected ? TabangColors.crimson : context.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
