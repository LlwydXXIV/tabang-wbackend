import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart';

/// Read-only PDF preview used when a form has missing required information.
class TabangPdfPreviewPage extends StatefulWidget {
  const TabangPdfPreviewPage({
    super.key,
    required this.title,
    required this.buildBytes,
    this.onRemove,
  });

  final String title;
  final Future<Uint8List> Function() buildBytes;

  /// Optional source-document removal action. A successful removal closes
  /// this preview; callers own confirmation and persistence.
  final Future<bool> Function()? onRemove;

  @override
  State<TabangPdfPreviewPage> createState() => _TabangPdfPreviewPageState();
}

class _TabangPdfPreviewPageState extends State<TabangPdfPreviewPage> {
  late final Future<Uint8List> _pdfBytes;
  bool _removing = false;

  Future<void> _removeSourceDocument() async {
    final remove = widget.onRemove;
    if (remove == null || _removing) return;
    setState(() => _removing = true);
    try {
      final removed = await remove();
      if (removed && mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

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
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.onRemove != null)
            IconButton(
              tooltip: 'Remove uploaded document',
              onPressed: _removing ? null : _removeSourceDocument,
              icon: _removing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline),
            ),
        ],
      ),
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
