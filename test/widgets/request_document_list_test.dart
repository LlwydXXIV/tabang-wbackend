import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/widgets/request_document_list.dart';

void main() {
  group('request document preview type detection', () {
    test('recognizes supported image extensions case-insensitively', () {
      for (final name in ['scan.jpg', 'scan.JPEG', 'scan.PNG']) {
        expect(
          isImageRequestDocument(
            RequestDocument(kind: 'ID', fileName: name),
          ),
          isTrue,
          reason: name,
        );
      }
    });

    test('recognizes PDF attachments case-insensitively', () {
      for (final name in ['request.pdf', 'REQUEST.PDF']) {
        expect(
          isPdfRequestDocument(
            RequestDocument(kind: 'Request', fileName: name),
          ),
          isTrue,
          reason: name,
        );
      }
    });

    test('does not classify unsupported files as images or PDFs', () {
      final document = RequestDocument(
        kind: 'Other',
        fileName: 'notes.docx',
      );
      expect(isImageRequestDocument(document), isFalse);
      expect(isPdfRequestDocument(document), isFalse);
    });
  });
}
