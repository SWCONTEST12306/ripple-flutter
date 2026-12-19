import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_comparison.dart';
import 'package:ripple_app/features/itinerary/energy_plot.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/plan_preview.dart';
import 'package:ripple_app/features/itinerary/review_page.dart';

import 'energy_test.dart' show MemoryEnergy;

void main() {
  const planner = Planner();
  final demo = planner.example();
  final rows = [demo.first.reschedule(start: 880), ...demo.skip(1)];
  final analysis = planner.analyze(rows);
  final options = planner.options(rows, analysis);

  Future<void> mount(WidgetTester t, {bool reduced = false}) async {
    await t.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [energyStoreProvider.overrideWithValue(MemoryEnergy())],
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(360, 740),
              disableAnimations: reduced,
            ),
            child: ReviewPage(
              day: DateTime(2050),
              plan: SavedPlan(rows),
              analysis: analysis,
              options: options,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  test(
    'plot uses measured workload and preserves order on the non-linear scale',
    () {
      final curve = EnergyForecast(const EnergyProfile(), rows, const {});
      expect(curve.loadAt(800, null), 0);
      expect(curve.loadAt(920, null), greaterThan(0));
      expect(energyHeight(0), 0);
      expect(energyHeight(100), 1);
      expect(
        energyHeight(60) - energyHeight(40),
        greaterThan(energyHeight(20)),
      );
      for (var n = 1; n <= 100; n++) {
        expect(energyHeight(n), greaterThan(energyHeight(n - 1)));
      }
    },
  );

  testWidgets(
    'preview cycles, pauses, changes options, and uses one opt-in graph',
    (t) async {
      await mount(t);
      expect(find.byType(EnergyComparison), findsNothing);
      expect(find.text('调整后'), findsOneWidget);
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(find.text('调整前'), findsOneWidget);
      await t.tap(find.byTooltip('暂停演示'));
      await t.pump(const Duration(seconds: 4));
      expect(find.text('调整前'), findsOneWidget);
      await t.tap(find.text('考虑精力'));
      await t.pumpAndSettle();
      expect(find.byType(EnergyPlot), findsOneWidget);
      final radios = find.byType(RadioListTile<ReplanOption>);
      for (final radio in [radios.first, radios.last]) {
        final plan = t.widget<RadioListTile<ReplanOption>>(radio).value;
        await t.ensureVisible(radio);
        await t.pumpAndSettle();
        await t.tap(radio);
        await t.pumpAndSettle();
        expect(
          t.widget<PlanPreview>(find.byType(PlanPreview)).option,
          same(plan),
        );
        expect(
          t
              .widget<EnergyComparison>(find.byType(EnergyComparison))
              .change
              .tasks,
          same(plan.tasks),
        );
        expect(find.byType(EnergyPlot), findsOneWidget);
      }
      await t.tap(find.text('考虑精力'));
      await t.pumpAndSettle();
      expect(find.byType(EnergyPlot), findsNothing);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认并更新行程'))
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'reduced motion and opt-in AI preserve candidate facts and selection',
    (t) async {
      const channel = MethodChannel('ripple/event-analysis');
      final messenger = t.binding.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'planSummaries');
        final drafts = [for (final o in options) planSentence(rows, o)];
        expect(call.arguments, {'drafts': drafts});
        return jsonEncode({
          'summaries': [
            for (final s in drafts)
              s
                  .replaceFirst('等朋友一起', '和朋友一起')
                  .replaceFirst('15:00', calls == 1 ? '13:00' : '15:00'),
          ],
        });
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await mount(t, reduced: true);
      await t.pump(const Duration(seconds: 4));
      expect(find.byTooltip('暂停演示'), findsNothing);
      expect(find.text('调整后'), findsOneWidget);
      expect(calls, 0);
      await t.tap(find.text('AI 简述'));
      await t.pumpAndSettle();
      expect(find.textContaining('等朋友一起，'), findsOneWidget);
      expect(find.textContaining('13:00'), findsNothing);
      await t.tap(find.text('AI 简述'));
      await t.pumpAndSettle();
      expect(find.textContaining('和朋友一起，15:00'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认并更新行程'))
            .onPressed,
        isNull,
      );
    },
  );
}
