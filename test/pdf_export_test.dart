import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/pdf_export.dart';

void main() {
  group('TABANG PDF export field validation', () {
    test('a missing required field is reported by label', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Member name', 'Jordan Santos'),
        TabangPdfField('Contact number', ''),
      ]);

      expect(missing, ['Contact number']);
    });

    test('an intentionally optional blank field does not block export', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Member name', 'Jordan Santos'),
        TabangPdfField('Clinical note', '', requiredForExport: false),
      ]);

      expect(missing, isEmpty);
    });

    test('whitespace-only required values count as missing', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Hospital', '   '),
      ]);

      expect(missing, ['Hospital']);
    });
  });
}
