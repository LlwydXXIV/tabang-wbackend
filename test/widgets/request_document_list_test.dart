import 'dart:typed_data';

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
      const document = RequestDocument(
        kind: 'Other',
        fileName: 'notes.docx',
      );
      expect(isImageRequestDocument(document), isFalse);
      expect(isPdfRequestDocument(document), isFalse);
    });
  });

  group('request document print permissions', () {
    AppUser member(UserRole role) => AppUser(
      id: 'member-1',
      firstName: 'Sample',
      lastName: 'Member',
      alias: 'sample.member',
      email: 'sample@example.test',
      phone: '',
      barangay: 'Zone 1',
      role: role,
      registeredOn: DateTime(2026, 1, 1),
    );

    final document = RequestDocument(
      kind: 'Hospital request',
      fileName: 'request.pdf',
      bytes: Uint8List.fromList([1, 2, 3]),
    );

    test('staff and admins can print an available request document', () {
      expect(canPrintRequestDocument(member(UserRole.staff), document), isTrue);
      expect(canPrintRequestDocument(member(UserRole.admin), document), isTrue);
    });

    test('a staff member must confirm completeness before printing', () {
      expect(
        canPrintReviewedRequestDocument(
          member(UserRole.staff),
          document,
          confirmedComplete: false,
        ),
        isFalse,
      );
      expect(
        canPrintReviewedRequestDocument(
          member(UserRole.staff),
          document,
          confirmedComplete: true,
        ),
        isTrue,
      );
    });

    test('missing document metadata keeps the print action disabled', () {
      final missingName = RequestDocument(
        kind: 'Hospital request',
        fileName: '',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      expect(
        canPrintRequestDocument(member(UserRole.staff), missingName),
        isFalse,
      );
    });

    test('empty document bytes do not count as a preview', () {
      final emptyDocument = RequestDocument(
        kind: 'Hospital request',
        fileName: 'request.pdf',
        bytes: Uint8List(0),
      );
      expect(
        canPrintRequestDocument(member(UserRole.staff), emptyDocument),
        isFalse,
      );
    });

    test('community users cannot print private request documents', () {
      expect(canPrintRequestDocument(member(UserRole.user), document), isFalse);
      expect(canPrintRequestDocument(member(UserRole.donor), document), isFalse);
      expect(canPrintRequestDocument(member(UserRole.recipient), document), isFalse);
      expect(canPrintRequestDocument(null, document), isFalse);
    });

    test('staff cannot print a missing document preview', () {
      const missing = RequestDocument(kind: 'ID', fileName: 'id.pdf');
      expect(canPrintRequestDocument(member(UserRole.staff), missing), isFalse);
    });
  });
}
