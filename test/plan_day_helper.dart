import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/day_picker.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

// Keep every sample start in the future, including on late-evening test runs.
Future<void> selectTomorrow(WidgetTester tester) async {
  final today = planDay(DateTime.now());
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  await tester.tap(find.widgetWithText(TextButton, planDayLabel(today)));
  await tester.pumpAndSettle();
  final calendar = tester.element(find.byType(CalendarDatePicker));
  Navigator.of(calendar).pop(tomorrow);
  await tester.pumpAndSettle();
  expect(find.text(planDayLabel(tomorrow)), findsOneWidget);
}
