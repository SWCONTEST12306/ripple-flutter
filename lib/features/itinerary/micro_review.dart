import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'energy_store.dart';
import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

typedef MicroRequest = ({
  DateTime day,
  ItineraryTask original,
  List<MicroStep> steps,
  bool allowNext,
});

class MicroReview {
  MicroReview(
    this.result,
    this.days,
    this.energy,
    this.fallback,
    this.canSpill,
    this.preferredSlots,
  );
  final MicroPlan result;
  final Map<EnergyKind, HabitSlot> preferredSlots;
  final Map<DateTime, SavedPlan> days;
  final EnergyInput energy;
  final bool fallback, canSpill;
}

DateTime adjacentDay(DateTime day, int offset) =>
    DateTime(day.year, day.month, day.day + offset);

// Preview and progress advice share the same immutable draft and day snapshots.
final microReviewProvider = Provider.autoDispose
    .family<AsyncValue<MicroReview>, MicroRequest>((ref, request) {
      final day = request.day;
      final previous = adjacentDay(day, -1);
      final next = adjacentDay(day, 1);
      final now = DateTime.now();
      int from(DateTime date) =>
          microStartMinute(date, now) + (date == planDay(now) ? 1 : 0);
      final current = ref.watch(itineraryProvider(day));
      final prior = ref.watch(itineraryProvider(previous));
      final energy = ref.watch(energyInputProvider(day));
      final owner = request.original.reschedule(steps: request.steps);
      final canSpill =
          canContinue(current.asData?.value.tasks ?? const [], owner) &&
          !next.isBefore(planDay(now));
      final useNext = canSpill && request.allowNext;
      final following = useNext ? ref.watch(itineraryProvider(next)) : null;
      final nextEnergy = useNext ? ref.watch(energyInputProvider(next)) : null;
      final inputs = {day: current, previous: prior, next: ?following};
      for (final state in inputs.values) {
        if (state.hasError) return AsyncError(state.error!, state.stackTrace!);
        if (state.isLoading) return const AsyncLoading();
      }
      if (energy == null || (useNext && nextEnergy == null)) {
        return const AsyncLoading();
      }
      final days = inputs.map((d, p) => MapEntry(d, p.requireValue));
      final habits = ref.watch(habitMemoryProvider);
      if (habits.isLoading) return const AsyncLoading();
      final memory = habits.asData?.value;
      final preferred = memory != null && memory.enabled
          ? memory.manual
          : const <EnergyKind, HabitSlot>{};
      final result = MicroPlanner(preferredSlots: preferred).continuePlan(
        owner: owner,
        today: days[day]!.tasks,
        energy: energy,
        from: from(day),
        previous: days[previous]!.tasks,
        tomorrow: days[next]?.tasks,
        nextEnergy: nextEnergy,
        nextFrom: from(next),
      );
      return AsyncData(
        MicroReview(
          result,
          days,
          energy,
          energy.fallback || (nextEnergy?.fallback ?? false),
          canSpill,
          preferred,
        ),
      );
    });
