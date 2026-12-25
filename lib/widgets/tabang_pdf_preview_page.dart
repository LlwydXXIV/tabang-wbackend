import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart';

/// Read-only PDF preview used when a form has missing required information.
class TabangPdfPreviewPage extends StatefulWidget {
  const TabangPdfPreviewPage({
    super.key,
    required this.title,
    required this.buildBytes,
  });

  final String title;
  final Future<Uint8List> Function() buildBytes;

  @override
  State<TabangPdfPreviewPage> createState() => _TabangPdfPreviewPageState();
}

class _TabangPdfPreviewPageState extends State<TabangPdfPreviewPage> {
  late final Future<Uint8List> _pdfBytes;

  @override
  void initState() {
    super.initState();
    // PdfPreview may request the same document more than once while laying out
    // pages. Cache the build so request attachments are downloaded and merged
    // only once per preview visit.
    _pdfBytes = widget.buildBytes();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: PdfPreview(
        build: (_) => _pdfBytes,
        canChangePageFormat: false,
        canChangeOrientation: false,
        allowPrinting: false,
        allowSharing: false,
        maxPageWidth: 760,
      ),
    );
  }
}
