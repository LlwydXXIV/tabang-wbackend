import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/document_permissions.dart';
import 'package:tabang/core/models.dart';

void main() {
  group('member document print permissions', () {
    test('staff and administrators can print donor/recipient documents', () {
      expect(canPrintMemberDocuments(UserRole.staff), isTrue);
      expect(canPrintMemberDocuments(UserRole.admin), isTrue);
    });

    test('community users, donors and recipients cannot print documents', () {
      expect(canPrintMemberDocuments(UserRole.user), isFalse);
      expect(canPrintMemberDocuments(UserRole.donor), isFalse);
      expect(canPrintMemberDocuments(UserRole.recipient), isFalse);
    });
  });
}
