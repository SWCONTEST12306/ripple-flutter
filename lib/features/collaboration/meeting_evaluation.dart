import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../itinerary/energy_store.dart';
import '../itinerary/habit_store.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'meeting_advisor.dart';

typedef MeetingInputs = ({EnergyInput energy, HabitPreference habit});

final meetingInputsProvider = FutureProvider.autoDispose
    .family<MeetingInputs, DateTime>((ref, day) async {
      final (profile, log, memory, habits) = await (
        ref.watch(energyProfileProvider.future),
        ref.watch(energyFeedbackProvider(day).future),
        ref.watch(energyMemoryProvider(day).future),
        ref.watch(habitMemoryProvider.future),
      ).wait;
      final now = DateTime.now();
      return (
        energy: EnergyInput(
          profile,
          log.general,
          specific: log.specific,
          memory: memory,
          from: microStartMinute(day, now),
        ),
        habit: habits.learn(today: planDay(now), target: day),
      );
    });

typedef SlotEvaluator = Future<Map<int, SlotPlan>> Function(SlotRequest);
final slotEvaluatorProvider = Provider<SlotEvaluator>(
  (ref) =>
      (request) =>
          compute(evaluateSlots, request, debugLabel: 'Meeting options'),
);
