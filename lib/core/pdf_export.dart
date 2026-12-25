import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:pdfrx/pdfrx.dart' as pdfrx;

import 'models.dart';

Future<pw.ThemeData>? _tabangPdfThemeFuture;
Future<void>? _pdfrxInitialization;

Future<pw.ThemeData> _loadTabangPdfTheme() {
  return _tabangPdfThemeFuture ??= _buildTabangPdfTheme();
}

Future<pw.ThemeData> _buildTabangPdfTheme() async {
  try {
    final fonts = await Future.wait([
      PdfGoogleFonts.notoSansRegular(),
      PdfGoogleFonts.notoSansBold(),
      PdfGoogleFonts.notoSansSymbols2Regular(),
    ]);
    final theme = pw.ThemeData.withFont(
      base: fonts[0],
      bold: fonts[1],
      fontFallback: [fonts[2], fonts[0]],
    );
    // Also provide the Unicode theme to other PDF documents created by the
    // printing package, not only TABANG form PDFs.
    pw.ThemeData.buildThemeData = () => theme;
    return theme;
  } catch (_) {
    // Keep PDF generation available offline. Do not cache the fallback so a
    // later online attempt can load and embed the Unicode fonts.
    _tabangPdfThemeFuture = null;
    return pw.ThemeData.base();
  }
}

Future<void> _ensurePdfrxInitialized() {
  return _pdfrxInitialization ??= pdfrx.pdfrxFlutterInitialize();
}

/// A label/value pair in a printable TABANG form.
class TabangPdfField {
  const TabangPdfField(
    this.label,
    this.value, {
    this.requiredForExport = true,
  });

  final String label;
  final String value;

  /// False for optional notes or fields intentionally completed by staff
  /// after a printed form is reviewed.
  final bool requiredForExport;
}

/// Returns the labels of required fields that have not been supplied.
List<String> missingRequiredTabangPdfFields(List<TabangPdfField> fields) =>
    fields
        .where((field) => field.requiredForExport && field.value.trim().isEmpty)
        .map((field) => field.label)
        .toList(growable: false);

/// Builds a paginated A4 form and opens the platform print / Save as PDF flow.
/// Callers must pass only data the current user is authorized to export.
Future<Uint8List> buildTabangFormPdfBytes({
  required String title,
  required List<TabangPdfField> fields,
  String? subtitle,
  String? barcodeData,
}) async {
  final document = pw.Document(
    title: title,
    author: 'TABANG',
    subject: 'TABANG form export',
  );

  document.addPage(
    pw.MultiPage(
      theme: await _loadTabangPdfTheme(),
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(38, 42, 38, 42),
      maxPages: 100,
      header: (context) => pw.Container(
        padding: const pw.EdgeInsets.only(bottom: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.6),
          ),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'TABANG',
              style: const pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.red900,
                letterSpacing: 1.2,
              ),
            ),
            pw.Text(
              'CONFIDENTIAL FORM',
              style: const pw.TextStyle(
                fontSize: 8,
                color: PdfColors.grey700,
                letterSpacing: 0.8,
              ),
            ),
          ],
        ),
      ),
      footer: (context) => pw.Container(
        padding: const pw.EdgeInsets.only(top: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            top: pw.BorderSide(color: PdfColors.grey400, width: 0.6),
          ),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Generated: ${DateTime.now().toLocal()}',
              style: const pw.TextStyle(fontSize: 8),
            ),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 8),
            ),
          ],
        ),
      ),
      build: (context) => [
        pw.SizedBox(height: 16),
        pw.Text(
          title,
          style: const pw.TextStyle(
            fontSize: 19,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.grey900,
          ),
        ),
        if (subtitle != null && subtitle.trim().isNotEmpty) ...[
          pw.SizedBox(height: 5),
          pw.Text(
            subtitle.trim(),
            style: const pw.TextStyle(
              fontSize: 9.5,
              color: PdfColors.grey700,
            ),
          ),
        ],
        if (barcodeData != null && barcodeData.trim().isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.BarcodeWidget(
            barcode: pw.Barcode.code128(),
            data: barcodeData.trim(),
            width: 260,
            height: 54,
            drawText: false,
          ),
          pw.SizedBox(height: 3),
          pw.Text(
            barcodeData.trim(),
            style: const pw.TextStyle(fontSize: 9, letterSpacing: 1),
          ),
        ],
        pw.SizedBox(height: 18),
        pw.Table(
          border: pw.TableBorder.all(
            color: PdfColors.grey300,
            width: 0.6,
          ),
          columnWidths: const {
            0: pw.FlexColumnWidth(0.34),
            1: pw.FlexColumnWidth(0.66),
          },
          children: [
            for (final field in fields)
              pw.TableRow(
                verticalAlignment: pw.TableCellVerticalAlignment.middle,
                children: [
                  pw.Container(
                    color: PdfColors.grey100,
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 8,
                    ),
                    child: pw.Text(
                      field.label,
                      style: const pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey800,
                      ),
                    ),
                  ),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 8,
                    ),
                    child: pw.Text(
                      field.value.trim().isEmpty
                          ? 'Not provided'
                          : field.value.trim(),
                      style: const pw.TextStyle(
                        fontSize: 9.5,
                        color: PdfColors.grey900,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
        pw.SizedBox(height: 20),
        pw.Text(
          'Important',
          style: const pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.grey800,
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          'This printout is for review and record-keeping. It does not replace '
          'identity checks, donor screening, blood typing, cross-matching, '
          'clinical approval or the official records maintained by authorized '
          'chapter personnel.',
          style: const pw.TextStyle(
            fontSize: 8.5,
            color: PdfColors.grey700,
          ),
        ),
      ],
    ),
  );

  return document.save();
}

Future<void> printTabangFormPdf({
  required String title,
  required List<TabangPdfField> fields,
  String? subtitle,
  String? barcodeData,
  required String fileName,
}) async {
  final missingFields = missingRequiredTabangPdfFields(fields);
  if (missingFields.isNotEmpty) {
    throw StateError(
      'This document is preview-only because required information is missing: '
      '${missingFields.join(', ')}.',
    );
  }

  final bytes = await buildTabangFormPdfBytes(
    title: title,
    fields: fields,
    subtitle: subtitle,
    barcodeData: barcodeData,
  );
  await Printing.layoutPdf(
    name: fileName,
    onLayout: (_) async => bytes,
  );
}

/// Required inventory fields for a blood-unit register export.
List<TabangPdfField> bloodUnitPdfFields(BloodUnit unit) => [
  TabangPdfField('Barcode', unit.barcode),
  TabangPdfField('Blood type', unit.bloodType.label),
  TabangPdfField('Component', unit.component.label),
  TabangPdfField(
    'Storage location',
    unit.storageBay.trim().toLowerCase() == 'unassigned'
        ? ''
        : unit.storageBay,
  ),
  TabangPdfField(
    'Inventory status',
    unit.effectiveStatus(DateTime.now()).label,
  ),
  TabangPdfField('Collected on', unit.collectedOn.toLocal().toString()),
  TabangPdfField('Expires on', unit.expiresOn.toLocal().toString()),
  TabangPdfField(
    'Reservation note',
    unit.reservationNote ?? '',
    requiredForExport: false,
  ),
];

/// Blood-unit PDF with a standards-compliant Code 128 barcode image.
Future<Uint8List> buildBloodUnitPdfBytes(BloodUnit unit) {
  final fields = bloodUnitPdfFields(unit);
  final missing = missingRequiredTabangPdfFields(fields);
  return buildTabangFormPdfBytes(
    title: 'TABANG Blood Unit Record',
    subtitle: 'Individual inventory record · confidential staff document',
    fields: [
      ...fields,
      TabangPdfField(
        'Missing requirements / follow-up',
        missing.isEmpty ? 'None' : missing.join('; '),
        requiredForExport: false,
      ),
    ],
    barcodeData: unit.barcode,
  );
}

Future<void> printBloodUnitPdf(BloodUnit unit) async {
  final missing = missingRequiredTabangPdfFields(bloodUnitPdfFields(unit));
  if (missing.isNotEmpty) {
    throw StateError('Preview only. Missing: ${missing.join(', ')}.');
  }
  final bytes = await buildBloodUnitPdfBytes(unit);
  await Printing.layoutPdf(
    name: 'tabang-blood-unit-${unit.barcode}.pdf',
    onLayout: (_) async => bytes,
  );
}

/// Required request fields for a staff request-register export.
List<TabangPdfField> bloodRequestPdfFields(BloodRequest request) => [
  TabangPdfField('Request ID', request.id),
  TabangPdfField('Patient reference', request.patientAlias),
  TabangPdfField('Blood type', request.bloodType.label),
  TabangPdfField('Component', request.component.label),
  TabangPdfField('Units needed', request.unitsNeeded.toString()),
  TabangPdfField('Hospital', request.hospital),
  TabangPdfField('Barangay', request.barangay),
  TabangPdfField('Urgency', request.urgency.label),
  TabangPdfField('Request status', request.status.label),
  TabangPdfField('Request source', request.source.label),
  TabangPdfField('Submitted on', request.createdAt.toLocal().toString()),
  TabangPdfField(
    'Booked slot',
    request.scheduledFor?.toLocal().toString() ?? '',
    requiredForExport: false,
  ),
  TabangPdfField(
    'Review note',
    request.reviewNote ?? '',
    requiredForExport: false,
  ),
  TabangPdfField(
    'Attached documents',
    request.documents
        .map((document) => '${document.kind}: ${document.fileName}')
        .join('; '),
    requiredForExport: false,
  ),
];

/// Builds a staff request packet whose required-document fields remain blank
/// until each attached file has been opened and explicitly confirmed.
List<TabangPdfField> bloodRequestReviewPacketFields(
  BloodRequest request, {
  AppUser? requester,
  List<RequestDocument>? documents,
  Set<String> reviewedDocumentKinds = const <String>{},
}) {
  const prefix = 'Required document: ';
  return bloodRequestDetailPdfFields(
    request,
    requester: requester,
    documents: documents,
  ).map((field) {
    // The requester form requires a published slot. Older requests without
    // one stay preview-only until chapter staff complete that detail.
    if (field.label == 'Booked slot' && field.value.trim().isEmpty) {
      return TabangPdfField(field.label, '');
    }
    if (!field.label.startsWith(prefix)) return field;
    final kind = field.label.substring(prefix.length);
    if (!reviewedDocumentKinds.contains(kind)) {
      return TabangPdfField(field.label, '');
    }
    return field;
  }).toList(growable: false);
}

/// Request PDF fields include the requester profile shown in staff details.
List<TabangPdfField> bloodRequestDetailPdfFields(
  BloodRequest request, {
  AppUser? requester,
  List<RequestDocument>? documents,
}) {
  final attachments = documents ?? request.documents;
  return [
    ...bloodRequestPdfFields(request),
    TabangPdfField('Requester full name', requester?.fullName ?? ''),
    TabangPdfField('Requester username', requester?.alias ?? ''),
    TabangPdfField('Requester email', requester?.email ?? ''),
    TabangPdfField('Requester contact number', requester?.phone ?? ''),
    TabangPdfField('Requester barangay', requester?.barangay ?? ''),
    for (final kind in RequestDocuments.required)
      TabangPdfField(
        'Required document: $kind',
        attachments.any((document) => document.kind == kind && document.hasPreview)
            ? attachments.firstWhere((document) => document.kind == kind && document.hasPreview).fileName
            : '',
      ),
  ];
}

/// A booked-slot export requires all request details plus an actual slot time.
List<TabangPdfField> bookedSlotPdfFields(BloodRequest request) => [
  ...bloodRequestPdfFields(
    request,
  ).where((field) => field.label != 'Booked slot'),
  TabangPdfField(
    'Booked slot',
    request.scheduledFor?.toLocal().toString() ?? '',
  ),
];

/// Booked-slot packet fields include the requester profile and required files,
/// but require an actual selected slot time.
List<TabangPdfField> bookedSlotDetailPdfFields(
  BloodRequest request, {
  AppUser? requester,
  List<RequestDocument>? documents,
}) => [
  ...bloodRequestDetailPdfFields(
    request,
    requester: requester,
    documents: documents,
  ).where((field) => field.label != 'Booked slot'),
  TabangPdfField(
    'Booked slot',
    request.scheduledFor?.toLocal().toString() ?? '',
  ),
];

/// Required and optional fields that appear in a member-profile PDF.
List<TabangPdfField> memberProfilePdfFields(AppUser user) => [
  TabangPdfField(
    'Member name',
    user.firstName.trim().isNotEmpty && user.lastName.trim().isNotEmpty
        ? user.fullName
        : '',
  ),
  TabangPdfField('Account username', user.alias),
  TabangPdfField('Public identifier', user.stablePublicHandle),
  TabangPdfField('Account type', user.role.label),
  TabangPdfField('Account status', user.status.label),
  TabangPdfField('Email', user.email),
  TabangPdfField('Contact number', user.phone),
  TabangPdfField('Barangay', user.barangay),
  TabangPdfField('Registered', user.registeredOn.toLocal().toString()),
  if (user.bloodType != null || user.role == UserRole.donor)
    TabangPdfField(
      'Blood type',
      user.bloodType?.label ?? '',
      requiredForExport: user.role == UserRole.donor,
    ),
  if (user.role == UserRole.donor) ...[
    TabangPdfField(
      'Blood donor card',
      user.bloodCardVerified ? 'Verified by chapter staff' : 'Not verified',
    ),
    TabangPdfField(
      'Availability',
      user.isAvailable ? 'Available' : 'Not available',
    ),
    TabangPdfField(
      'Total recorded donations',
      user.totalDonations.toString(),
    ),
    TabangPdfField(
      'Last donation',
      user.lastDonationDate?.toLocal().toString() ?? 'None recorded',
    ),
  ],
];

/// Builds the read-only profile document used by member and staff previews.
Future<Uint8List> buildMemberProfilePdfBytes(AppUser user) {
  return buildTabangFormPdfBytes(
    title: 'TABANG Member Profile',
    subtitle:
        'Member-provided account information. This document is not a medical clearance or donor eligibility certificate.',
    fields: memberProfilePdfFields(user),
  );
}

/// Opens print / Save as PDF only after all required profile fields are present.
Future<void> printMemberProfilePdf(AppUser user) async {
  await printTabangFormPdf(
    title: 'TABANG Member Profile',
    subtitle:
        'Member-provided account information. This document is not a medical clearance or donor eligibility certificate.',
    fields: memberProfilePdfFields(user),
    fileName: 'tabang-member.pdf',
  );
}

/// Combines a generated request form with the original uploaded PDF pages.
/// Image attachments are converted to PDF pages before this function is called.
Future<Uint8List> mergeTabangPdfPacket({
  required Uint8List coverPdf,
  required List<Uint8List> attachmentPdfs,
}) async {
  await _ensurePdfrxInitialized();
  final sources = <pdfrx.PdfDocument>[];
  pdfrx.PdfDocument? output;
  try {
    sources.add(await pdfrx.PdfDocument.openData(coverPdf));
    for (final bytes in attachmentPdfs) {
      sources.add(await pdfrx.PdfDocument.openData(bytes));
    }
    output = await pdfrx.PdfDocument.createNew(sourceName: 'tabang-request-packet.pdf');
    output.pages = sources.expand((document) => document.pages).toList();
    return await output.encodePdf();
  } finally {
    if (output != null) await output.dispose();
    for (final source in sources) {
      await source.dispose();
    }
  }
}

/// Converts an uploaded JPG/PNG into a one-page PDF ready for a request packet.
Future<Uint8List> buildImageAttachmentPdfBytes({
  required Uint8List bytes,
  required String fileName,
}) async {
  final image = pw.MemoryImage(bytes);
  final document = pw.Document(title: fileName, author: 'TABANG');
  document.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(22),
    build: (_) => pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
  ));
  return document.save();
}

/// Sends an already-built PDF packet to the platform's print / Save as PDF sheet.
Future<void> printTabangPdfBytes({
  required Uint8List bytes,
  required String fileName,
}) async {
  if (bytes.isEmpty) throw StateError('The PDF packet is empty.');
  await Printing.layoutPdf(
    name: fileName,
    onLayout: (_) async => bytes,
  );
}

/// Prints a private request attachment without altering an uploaded PDF.
/// Uploaded images are placed on an A4 page for the same print / Save as PDF
/// workflow used for native PDF attachments.
Future<void> printRequestDocumentPdf({
  required List<int> bytes,
  required String fileName,
}) async {
  final data = Uint8List.fromList(bytes);
  final lowerName = fileName.toLowerCase();

  if (lowerName.endsWith('.pdf')) {
    await Printing.layoutPdf(
      name: fileName,
      onLayout: (_) async => data,
    );
    return;
  }

  final isSupportedImage = lowerName.endsWith('.jpg') ||
      lowerName.endsWith('.jpeg') ||
      lowerName.endsWith('.png');
  if (!isSupportedImage) {
    throw UnsupportedError(
      'Only PDF, JPG, JPEG and PNG documents can be printed.',
    );
  }

  final document = pw.Document(
    title: fileName,
    author: 'TABANG',
    subject: 'Confidential member document',
  );
  final image = pw.MemoryImage(data);
  document.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      build: (_) => pw.Center(
        child: pw.Image(image, fit: pw.BoxFit.contain),
      ),
    ),
  );

  final outputName = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
  final pdfBytes = await document.save();
  await Printing.layoutPdf(
    name: '$outputName.pdf',
    onLayout: (_) async => pdfBytes,
  );
}
