import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/eligibility.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/widgets/donor_list_card.dart';

void main() {
  final donor = AppUser(
    id: 'donor-1',
    firstName: '',
    lastName: '',
    alias: 'Donor #0001',
    email: '',
    phone: '',
    barangay: '',
    role: UserRole.donor,
    registeredOn: DateTime(2025),
    bloodType: BloodType.oPos,
    directoryIsEligible: true,
    donationHistoryAvailable: false,
  );

  testWidgets('omits donation claims when history is absent', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DonorListCard(
            donor: donor,
            eligibility: EligibilityEngine.evaluate(donor),
          ),
        ),
      ),
    );

    expect(find.text('0 donations'), findsNothing);
    expect(find.text('First-time donor'), findsNothing);
  });

  testWidgets('shows donation history when the data source provides it', (
    tester,
  ) async {
    final donorWithHistory = donor.copyWith(
      totalDonations: 3,
      lastDonationDate: DateTime(2025, 6, 1),
      donationHistoryAvailable: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DonorListCard(
            donor: donorWithHistory,
            eligibility: EligibilityEngine.evaluate(donorWithHistory),
          ),
        ),
      ),
    );

    expect(find.text('3 donations'), findsOneWidget);
    expect(find.textContaining('Last '), findsOneWidget);
  });
}
