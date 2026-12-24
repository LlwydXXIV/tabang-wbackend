import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// A label/value pair in a printable TABANG form.
class TabangPdfField {
  const TabangPdfField(this.label, this.value);

  final String label;
  final String value;
}

/// Builds a paginated A4 form and opens the platform print / Save as PDF flow.
/// Callers must pass only data the current user is authorized to export.
Future<void> printTabangFormPdf({
  required String title,
  required List<TabangPdfField> fields,
  String? subtitle,
  required String fileName,
}) async {
  final document = pw.Document(
    title: title,
    author: 'TABANG',
    subject: 'TABANG form export',
  );

  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(38, 42, 38, 42),
      maxPages: 12,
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
              style: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.red900,
                letterSpacing: 1.2,
              ),
            ),
            pw.Text(
              'CONFIDENTIAL FORM',
              style: pw.TextStyle(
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
              'Generated: ' + DateTime.now().toLocal().toString(),
              style: const pw.TextStyle(fontSize: 8),
            ),
            pw.Text(
              'Page ' +
                  context.pageNumber.toString() +
                  ' of ' +
                  context.pagesCount.toString(),
              style: const pw.TextStyle(fontSize: 8),
            ),
          ],
        ),
      ),
      build: (context) => [
        pw.SizedBox(height: 16),
        pw.Text(
          title,
          style: pw.TextStyle(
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
                      style: pw.TextStyle(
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
          style: pw.TextStyle(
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

  final bytes = await document.save();
  await Printing.layoutPdf(
    name: fileName,
    onLayout: (_) async => bytes,
  );
}
