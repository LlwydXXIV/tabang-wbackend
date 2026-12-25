import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabang/widgets/common.dart';

void main() {
  testWidgets(
    'dialog waits for its reverse transition before releasing its controller',
    (tester) async {
      final controller = TextEditingController();
      var dialogCompleted = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  await showDialogAndWaitForTransition<void>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      content: TextField(controller: controller),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  );
                  controller.dispose();
                  dialogCompleted = true;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);

      await tester.tap(find.text('Close'));
      await tester.pump();
      expect(dialogCompleted, isFalse);

      await tester.pumpAndSettle();
      await tester.pump();
      expect(dialogCompleted, isTrue);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
