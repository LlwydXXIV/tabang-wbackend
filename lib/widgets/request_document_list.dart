import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdfrx/pdfrx.dart';

import '../core/app_repo.dart';
import '../core/document_permissions.dart';
import '../core/models.dart';
import '../core/pdf_export.dart';
import '../theme.dart';
import 'common.dart';

/// Whether a request document can be previewed as an image.
bool isImageRequestDocument(RequestDocument document) {
  final name = document.fileName.toLowerCase();
  return name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.png');
}

/// Whether an attached request document is a PDF.
bool isPdfRequestDocument(RequestDocument document) =>
    document.fileName.toLowerCase().endsWith('.pdf');

/// Request files contain private member information. Export is available only
/// to authorized staff/admin accounts and only when an actual preview exists.
bool canPrintRequestDocument(AppUser? user, RequestDocument document) =>
    user != null &&
    canPrintMemberDocuments(user.role) &&
    document.kind.trim().isNotEmpty &&
    document.fileName.trim().isNotEmpty &&
    document.hasPreview;

/// A staff member must visually inspect the attachment and confirm it is
/// complete before the print / save action becomes available.
bool canPrintReviewedRequestDocument(
  AppUser? user,
  RequestDocument document, {
  required bool confirmedComplete,
}) =>
    confirmedComplete && canPrintRequestDocument(user, document);

/// Lists the files attached to a blood request.
///
/// Staff used to see only ticked checklist labels, which could not prove the
/// requester had sent anything. This renders the actual file name, size and,
/// when a preview is available, a thumbnail that opens full size. Seeded
/// requests use a bundled scan of the chapter copy instead of pretending to
/// have the original upload bytes.
class RequestDocumentList extends StatelessWidget {
  const RequestDocumentList({
    super.key,
    required this.documents,
    this.currentUser,
    this.dense = false,
    this.onReviewChanged,
    this.isDocumentReviewed,
    this.onReplace,
  });

  final List<RequestDocument> documents;

  /// Null is preview-only. Staff may mark an attachment complete only after
  /// visually reviewing it; printing then becomes available inside its preview.
  final AppUser? currentUser;
  final bool dense;
  final void Function(RequestDocument document, bool reviewed)? onReviewChanged;
  final bool Function(RequestDocument document)? isDocumentReviewed;
  final Future<void> Function(RequestDocument document)? onReplace;

  @override
  Widget build(BuildContext context) {
    if (documents.isEmpty) {
      return Text(
        'No documents attached.',
        style: TextStyle(fontSize: 12, color: context.textMuted),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final document in documents)
          Padding(
            padding: EdgeInsets.only(bottom: dense ? 4 : 6),
            child: RequestDocumentRow(
                document: document,
                currentUser: currentUser,
                dense: dense,
                onReviewChanged: onReviewChanged,
                isDocumentReviewed: isDocumentReviewed,
                onReplace: onReplace,
              ),
          ),
      ],
    );
  }
}

/// One attached file, with an inline preview when possible.
class RequestDocumentRow extends StatelessWidget {
  const RequestDocumentRow({
    super.key,
    required this.document,
    this.currentUser,
    this.dense = false,
    this.onReviewChanged,
    this.isDocumentReviewed,
    this.onReplace,
  });

  final RequestDocument document;
  final AppUser? currentUser;
  final bool dense;
  final void Function(RequestDocument document, bool reviewed)? onReviewChanged;
  final bool Function(RequestDocument document)? isDocumentReviewed;
  final Future<void> Function(RequestDocument document)? onReplace;

  bool get _canPrint => canPrintRequestDocument(currentUser, document);

  @override
  Widget build(BuildContext context) {
    final preview = _previewImage(document);
    final canOpen = preview != null ||
        document.storagePath != null ||
        (document.bytes != null && isPdfRequestDocument(document));
    final subtitle = document.hasFile
        ? '${document.fileName}'
              '${document.sizeLabel.isEmpty ? '' : ' · ${document.sizeLabel}'}'
        : '${document.fileName} · chapter copy';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (canOpen)
          TextButton(
            onPressed: () => _openDocument(context, preview),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            child: const Text('View', style: TextStyle(fontSize: 11)),
          )
        else
          _icon(context),
        if (onReplace != null && canPrintMemberDocuments(currentUser?.role ?? UserRole.user))
          TextButton(
            onPressed: () => onReplace!(document),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            child: const Text('Replace', style: TextStyle(fontSize: 11)),
          ),
        const SizedBox(width: TabangSpace.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                document.kind,
                style: TextStyle(
                  fontSize: dense ? 11.5 : 12.5,
                  fontWeight: FontWeight.w600,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: dense ? 10.5 : 11.5,
                  color: context.textMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Uploaded image bytes take priority; otherwise a bundled chapter scan.
  ImageProvider? _previewImage(RequestDocument document) {
    final bytes = document.bytes;
    if (bytes != null && isImageRequestDocument(document)) {
      return MemoryImage(bytes);
    }
    final asset = document.previewAsset;
    if (asset != null) return AssetImage(asset);
    return null;
  }

  Widget _icon(BuildContext context) {
    return Icon(
      document.hasPreview
          ? Icons.description_outlined
          : (document.hasFile
                ? Icons.description_outlined
                : Icons.verified_outlined),
      size: dense ? 16 : 18,
      color: document.hasPreview || document.hasFile
          ? TabangColors.crimson
          : TabangColors.success,
    );
  }

  Future<void> _openDocument(
    BuildContext context,
    ImageProvider? preview,
  ) async {
    final bytes = document.bytes;
    if (bytes != null && isPdfRequestDocument(document)) {
      _showPdfData(context, bytes);
      return;
    }
    if (preview != null && bytes != null) {
      _showPreview(context, preview);
      return;
    }
    final path = document.storagePath;
    if (path != null) {
      await _openStorageDocument(context, path);
      return;
    }
    if (preview != null) _showPreview(context, preview);
  }

  Future<void> _openStorageDocument(
    BuildContext context,
    String path,
  ) async {
    final repository = AppRepository.supabase;
    if (repository == null) return;

    try {
      final url = await repository.createRequestDocumentSignedUrl(path);
      if (!context.mounted) return;
      _showRemoteDocument(context, url);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text('Failed to retrieve the attached document.'),
        ),
      );
      debugPrint('Failed to retrieve request document: $error');
    }
  }

  Future<void> _printDocument(
    BuildContext context, {
    required bool confirmedComplete,
  }) async {
    if (!canPrintReviewedRequestDocument(
      currentUser,
      document,
      confirmedComplete: confirmedComplete,
    )) {
      return;
    }

    try {
      Uint8List? bytes = document.bytes;
      if (bytes == null && document.storagePath != null) {
        final repository = AppRepository.supabase;
        if (repository == null) {
          throw StateError('The TABANG document service is unavailable.');
        }
        bytes = await repository.downloadRequestDocument(document.storagePath!);
      }
      if (bytes == null && document.previewAsset != null) {
        final data = await rootBundle.load(document.previewAsset!);
        bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
      }
      if (bytes == null) {
        throw StateError('The original document is unavailable for printing.');
      }

      await printRequestDocumentPdf(
        bytes: bytes,
        fileName: document.fileName,
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          TabangSnackBar(
            content: Text('Could not print this document: $error'),
          ),
        );
    }
  }

  void _showPdfData(BuildContext context, List<int> bytes) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var confirmedComplete = isDocumentReviewed?.call(document) ?? false;
        final size = MediaQuery.sizeOf(dialogContext);
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => Dialog(
            insetPadding: const EdgeInsets.all(12),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: math.min(size.width - 24, 1100.0).toDouble(),
              height: math.min(size.height - 24, 900.0).toDouble(),
              child: Column(
                children: [
                  _viewerHeader(
                    dialogContext,
                    document.fileName,
                    confirmedComplete: confirmedComplete,
                  ),
                  _documentReviewBar(
                    dialogContext,
                    confirmedComplete: confirmedComplete,
                    onToggleComplete: () => setDialogState(() {
                      confirmedComplete = !confirmedComplete;
                      onReviewChanged?.call(document, confirmedComplete);
                    }),
                  ),
                  Expanded(
                    child: PdfViewer.data(
                      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
                      sourceName:
                          '${document.storagePath ?? document.fileName}-${document.sizeBytes}',
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showRemoteDocument(BuildContext context, String url) {
    final isPdf = isPdfRequestDocument(document);
    final isImage = isImageRequestDocument(document);
    if (!isPdf && !isImage) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text('This file type cannot be previewed in TABANG.'),
        ),
      );
      return;
    }

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var confirmedComplete = isDocumentReviewed?.call(document) ?? false;
        final size = MediaQuery.sizeOf(dialogContext);
        final viewerWidth = math.min(size.width - 24, 1100.0).toDouble();
        final viewerHeight = math.min(size.height - 24, 900.0).toDouble();
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => Dialog(
            insetPadding: const EdgeInsets.all(12),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: viewerWidth,
              height: viewerHeight,
              child: Column(
                children: [
                  _viewerHeader(
                    dialogContext,
                    document.fileName,
                    confirmedComplete: confirmedComplete,
                  ),
                  _documentReviewBar(
                    dialogContext,
                    confirmedComplete: confirmedComplete,
                    onToggleComplete: () => setDialogState(() {
                      confirmedComplete = !confirmedComplete;
                      onReviewChanged?.call(document, confirmedComplete);
                    }),
                  ),
                  Expanded(
                    child: isPdf
                        ? PdfViewer.uri(Uri.parse(url))
                        : InteractiveViewer(
                            minScale: 0.5,
                            maxScale: 5,
                            boundaryMargin: const EdgeInsets.all(48),
                            child: Center(
                              child: Image.network(
                                url,
                                width: viewerWidth - 32,
                                height: viewerHeight - 72,
                                fit: BoxFit.contain,
                                errorBuilder: (_, _, _) => const Padding(
                                  padding: EdgeInsets.all(TabangSpace.lg),
                                  child: Text(
                                    'This attachment could not be previewed.',
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _viewerHeader(
    BuildContext context,
    String title, {
    required bool confirmedComplete,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        TabangSpace.md,
        TabangSpace.sm,
        TabangSpace.sm,
        TabangSpace.sm,
      ),
      decoration: BoxDecoration(
        color: context.surface,
        border: Border(bottom: BorderSide(color: context.border)),
      ),
      child: Row(
        children: [
          const Icon(Icons.description_outlined, size: 18),
          const SizedBox(width: TabangSpace.sm),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (canPrintReviewedRequestDocument(
            currentUser,
            document,
            confirmedComplete: confirmedComplete,
          ))
            IconButton(
              tooltip: 'Print / Save as PDF',
              onPressed: () => _printDocument(
                context,
                confirmedComplete: confirmedComplete,
              ),
              icon: const Icon(Icons.print_outlined, size: 18),
            ),
          IconButton(
            tooltip: 'Close preview',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _documentReviewBar(
    BuildContext context, {
    required bool confirmedComplete,
    required VoidCallback onToggleComplete,
  }) {
    if (!_canPrint) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: TabangSpace.md,
        vertical: TabangSpace.xs,
      ),
      decoration: BoxDecoration(
        color: context.surface,
        border: Border(bottom: BorderSide(color: context.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              confirmedComplete
                  ? 'Information confirmed. Print / save is enabled.'
                  : 'Preview the file and confirm all required details, signatures and dates are present.',
              style: TextStyle(
                fontSize: 11,
                height: 1.35,
                color: context.textMuted,
              ),
            ),
          ),
          Tooltip(
            message:
                'Only confirm after checking the document itself and verifying all required information is present.',
            child: TextButton.icon(
              onPressed: onToggleComplete,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              icon: Icon(
                confirmedComplete
                    ? Icons.undo_outlined
                    : Icons.fact_check_outlined,
                size: 15,
              ),
              label: Text(confirmedComplete ? 'Undo' : 'Confirm info present'),
            ),
          ),
        ],
      ),
    );
  }

  void _showPreview(BuildContext context, ImageProvider preview) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var confirmedComplete = isDocumentReviewed?.call(document) ?? false;
        final size = MediaQuery.sizeOf(dialogContext);
        final viewerWidth = math.min(size.width - 24, 1100.0).toDouble();
        final viewerHeight = math.min(size.height - 24, 900.0).toDouble();
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => Dialog(
            insetPadding: const EdgeInsets.all(12),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: viewerWidth,
              height: viewerHeight,
              child: Column(
                children: [
                  _viewerHeader(
                    dialogContext,
                    document.fileName,
                    confirmedComplete: confirmedComplete,
                  ),
                  _documentReviewBar(
                    dialogContext,
                    confirmedComplete: confirmedComplete,
                    onToggleComplete: () => setDialogState(() {
                      confirmedComplete = !confirmedComplete;
                      onReviewChanged?.call(document, confirmedComplete);
                    }),
                  ),
                  Expanded(
                    child: InteractiveViewer(
                      minScale: 0.5,
                      maxScale: 6,
                      boundaryMargin: const EdgeInsets.all(48),
                      child: Center(
                        child: Image(
                          image: preview,
                          width: viewerWidth - 32,
                          height: viewerHeight - 72,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => const Padding(
                            padding: EdgeInsets.all(TabangSpace.lg),
                            child: Text(
                              'This attachment could not be previewed.',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
