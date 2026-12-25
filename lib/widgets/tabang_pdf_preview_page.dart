import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart';

/// Read-only PDF preview used when a form has missing required information.
class TabangPdfPreviewPage extends StatelessWidget {
  const TabangPdfPreviewPage({
    super.key,
    required this.title,
    required this.buildBytes,
  });

  final String title;
  final Future<Uint8List> Function() buildBytes;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: PdfPreview(
        build: (_) => buildBytes(),
        canChangePageFormat: false,
        canChangeOrientation: false,
        allowPrinting: false,
        allowSharing: false,
        maxPageWidth: 760,
      ),
    );
  }
}
