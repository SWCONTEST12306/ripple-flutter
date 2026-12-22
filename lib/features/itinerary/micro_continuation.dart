part of 'itinerary.dart';

bool canContinue(List<ItineraryTask> tasks, ItineraryTask owner) =>
    owner.timing == Timing.flexible &&
    !tasks.any((t) => t.after.contains(owner.id));

/// A view of a prior checklist. The destination day never stores a copy.
class CarriedStep {
  const CarriedStep(this.owner, this.index);
  final ItineraryTask owner;
  final int index;
  MicroStep get step => owner.steps[index];
  int get start => step.start! - minutesPerDay;
  ItineraryTask get block => ItineraryTask(
    id: '\u0000carry/${owner.id}/$index',
    title: step.title,
    start: start,
    duration: step.remaining,
    location: '',
    timing: Timing.fixed,
    energyOverride: step.energy,
  );

  bool conflicts(List<ItineraryTask> tasks) {
    final end = start + step.remaining;
    for (final task in tasks) {
      final occupied = task.start - (task.after.isEmpty ? 0 : task.transfer);
      if (occupied < end && start < task.start + max(1, task.duration)) {
        return true;
      }
      for (final s in task.steps) {
        if (s.start != null && s.start! < end && start < s.end!) return true;
      }
    }
    return false;
  }
}

List<CarriedStep> carriedSteps(Iterable<ItineraryTask> tasks) => [
  for (final task in tasks)
    for (final (i, step) in task.steps.indexed)
      if (step.tomorrow) CarriedStep(task, i),
];

extension MicroContinuation on MicroPlanner {
  // First fill the owner's day. A step placed there counts as satisfied only
  // while solving the next day, never in the persisted progress record.
  MicroPlan continuePlan({
    required ItineraryTask owner,
    required List<ItineraryTask> today,
    required EnergyInput energy,
    required int from,
    List<ItineraryTask> previous = const [],
    List<ItineraryTask>? tomorrow,
    EnergyInput? nextEnergy,
    int nextFrom = 0,
  }) {
    final first = plan(
      [...today, for (final incoming in carriedSteps(previous)) incoming.block],
      owner,
      energy,
      from: from,
    );
    if (first.pending.isEmpty ||
        tomorrow == null ||
        nextEnergy == null ||
        !canContinue(today, owner) ||
        nextFrom >= minutesPerDay) {
      return first;
    }
    final nextOwner = ItineraryTask(
      id: '\u0000continuation/${owner.id}',
      title: owner.title,
      start: 0,
      duration: 0,
      location: '',
      timing: Timing.flexible,
      steps: [
        for (final s in first.steps)
          if (s.start != null)
            MicroStep(s.title, s.minutes, s.energy, after: s.after, done: true)
          else
            s,
      ],
    );
    var earliest = nextFrom;
    for (final parent in today.where((t) => owner.after.contains(t.id))) {
      earliest = max(earliest, parent.end + owner.transfer - minutesPerDay);
    }
    final next = plan(
      [
        ...tomorrow,
        for (final incoming in carriedSteps(today))
          if (incoming.owner.id != owner.id) incoming.block,
      ],
      nextOwner,
      nextEnergy,
      from: earliest,
    );
    final steps = [...first.steps];
    for (final i in next.scheduled) {
      steps[i] = steps[i].at(minutesPerDay + next.steps[i].start!);
    }
    return MicroPlan(steps, {...first.scores, ...next.scores});
  }
}
