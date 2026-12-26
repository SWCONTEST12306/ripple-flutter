part of 'itinerary.dart';

class MicroPlan {
  MicroPlan(this.steps, this.scores);
  final List<MicroStep> steps;
  // Minimum forecast over each interval, including the new work itself.
  final Map<int, int> scores;

  List<int> get scheduled =>
      scores.keys.toList()
        ..sort((a, b) => steps[a].start!.compareTo(steps[b].start!));
  List<int> get pending => [
    for (final (i, step) in steps.indexed)
      if (!step.done && step.start == null) i,
  ];

  String reason(int i) {
    final step = steps[i];
    for (final n in step.after) {
      final parent = steps[n - 1];
      if (!parent.done && parent.start == null) return '前置的第 $n 步还没有时间';
    }
    return '剩余空档放不下连续 ${step.remaining} 分钟';
  }
}

/// Projects the scheduled workload onto the energy curve without charging
/// for both the original block and its constituent steps.
List<ItineraryTask> microWorkload(Iterable<ItineraryTask> tasks) => [
  for (final task in tasks)
    if (!task.steps.hasTimes)
      task
    else ...[
      // Preserve the original transfer even when the work is split up.
      if (task.after.isNotEmpty && task.transfer > 0)
        task.reschedule(duration: 0, steps: const []),
      for (final (i, step) in task.steps.indexed)
        if (step.start != null && !step.tomorrow)
          ItineraryTask(
            id: '${task.id}/step/$i',
            title: step.title,
            start: step.start!,
            duration: step.remaining,
            timing: Timing.fixed,
            location: '',
            energyOverride: step.energy,
          ),
    ],
];

class MicroPlanner {
  const MicroPlanner({this.preferredSlots = const {}});
  final Map<EnergyKind, HabitSlot> preferredSlots;

  /// All boundaries use half-open, local-day minute intervals. A flexible
  /// task can use its own block and other gaps between its dependencies.
  static List<bool> _free(List<ItineraryTask> tasks, ItineraryTask owner) {
    final movable = owner.timing == Timing.flexible;
    int from = movable ? 0 : owner.start;
    int until = movable ? minutesPerDay : owner.end;
    final free = List.filled(minutesPerDay, true);
    void block(int start, int end) {
      if (start < end) {
        free.fillRange(
          start.clamp(0, minutesPerDay),
          end.clamp(0, minutesPerDay),
          false,
        );
      }
    }

    for (final task in tasks) {
      if (task.after.isNotEmpty) block(task.start - task.transfer, task.start);
      if (task.id == owner.id) continue;
      if (owner.after.contains(task.id)) {
        from = max(from, task.end + owner.transfer);
      }
      if (task.after.contains(owner.id)) {
        until = min(until, task.start - task.transfer);
      }
      block(task.start, task.start + max(1, task.duration));
      for (final step in task.steps) {
        if (step.start != null && !step.tomorrow) block(step.start!, step.end!);
      }
    }
    block(0, from);
    block(until, minutesPerDay);
    return free;
  }

  /// Imports and ordinary edits may consume an earlier suggestion. Release
  /// only invalid times and their dependents; leave the checklist intact.
  static List<ItineraryTask> reconcile(Iterable<ItineraryTask> source) {
    final tasks = source.toList();
    for (final (index, task) in tasks.indexed) {
      if (!task.steps.hasTimes) continue;
      final free = _free(tasks, task);
      final checked = <MicroStep>[];
      for (final step in task.steps) {
        final start = step.start;
        if (start == null) {
          checked.add(step);
        } else if (step.tomorrow) {
          checked.add(
            canContinue(tasks, task) && step.end! <= 2 * minutesPerDay
                ? step
                : step.at(null, displaced: true),
          );
        } else if (start < 0 ||
            step.end! > minutesPerDay ||
            free.getRange(start, step.end!).contains(false)) {
          checked.add(step.at(null, displaced: true));
        } else {
          checked.add(step);
          free.fillRange(start, step.end!, false);
        }
      }
      final valid = checked.consistentTimes;
      if (valid.indexed.any((p) => p.$2.start != task.steps[p.$1].start)) {
        tasks[index] = task.reschedule(steps: valid);
      }
    }
    return tasks;
  }

  MicroPlan plan(
    List<ItineraryTask> tasks,
    ItineraryTask owner,
    EnergyInput input, {
    int from = 0,
  }) {
    final steps = owner.steps.untimed;
    final free = _free(tasks, owner);
    final profile = input.profile;
    final runs = List.filled(minutesPerDay + 1, 0);
    final earliest = max(from, input.from).clamp(0, minutesPerDay);
    for (int t = minutesPerDay - 1; t >= earliest; t--) {
      if (free[t] && profile.awake(t) && !profile.napping(t)) {
        runs[t] = 1 + runs[t + 1];
      }
    }
    final others = microWorkload(tasks.where((t) => t.id != owner.id));
    EnergyForecast forecast(List<MicroStep> assigned) => EnergyForecast(
      profile,
      [
        ...others,
        ...microWorkload([owner.reschedule(steps: assigned, duration: 0)]),
      ],
      input.feedback,
      specific: input.specific,
      memory: input.memory,
    );
    final base = forecast(steps);
    final todo = [
      for (final (i, s) in steps.indexed)
        if (!s.done) i,
    ];

    // Try different orders of independent steps. Dependencies are always
    // emitted first, including when a short dependent is ranked highly.
    List<int> orderBy(int Function(MicroStep) rank) {
      final ordered = <int>{};
      void include(int i) {
        if (steps[i].done || ordered.contains(i)) return;
        for (final n in steps[i].after) {
          include(n - 1);
        }
        ordered.add(i);
      }

      final sorted = [...todo]
        ..sort((a, b) {
          final cmp = rank(steps[a]).compareTo(rank(steps[b]));
          return cmp == 0 ? a.compareTo(b) : cmp;
        });
      for (final i in sorted) {
        include(i);
      }
      return ordered.toList();
    }

    final orders = [
      todo,
      orderBy((s) => s.remaining),
      orderBy((s) => -s.remaining),
      orderBy((s) => -s.energy.requiredEnergy),
      orderBy((s) => s.energy.requiredEnergy),
    ];
    final seen = <String>{};
    var best = MicroPlan(steps, {});
    int? bestCost;
    for (final order in orders) {
      if (!seen.add(order.join(','))) continue;
      final selected = <int>{};
      var cursor = earliest;
      for (final i in order) {
        final s = steps[i];
        if (s.after.any(
          (n) => !steps[n - 1].done && !selected.contains(n - 1),
        )) {
          continue;
        }
        var t = cursor;
        while (t < minutesPerDay && runs[t] < s.remaining) {
          t++;
        }
        if (t >= minutesPerDay) continue;
        selected.add(i);
        cursor = t + s.remaining;
      }
      if (selected.length < best.scores.length || selected.isEmpty) continue;

      // A backward pass reserves enough room for all selected successors.
      // An attractive late peak cannot strand the rest of the chain.
      final latest = <int, int>{};
      var end = minutesPerDay;
      for (final i in selected.toList().reversed) {
        final minutes = steps[i].remaining;
        var t = end - minutes;
        while (t >= 0 && runs[t] < minutes) {
          t--;
        }
        latest[i] = t;
        end = t;
      }

      final assigned = [...steps];
      cursor = earliest;
      int cost = 0;
      var curve = base;
      for (final i in selected) {
        final step = steps[i];
        final energy = step.energy;
        final target = energy.requiredEnergy;
        final preferred = preferredSlots[energy.kind];
        final minutes = step.remaining;
        final high = target >= EnergyLevel.high.target;
        // Compare the entire interval, not just the starting minute.
        final prefix = List.filled(latest[i]! + minutes + 1, 0);
        for (int t = cursor; t < prefix.length - 1; t++) {
          final value = curve.forTask(t, energy);
          prefix[t + 1] =
              prefix[t] +
              30 * max<int>(0, target - value) +
              (high ? 100 - value : 0);
        }
        int? cheapest;
        int bestStart = cursor;
        for (int t = cursor; t <= latest[i]!; t++) {
          if (runs[t] < minutes) continue;
          final match = (prefix[t + minutes] - prefix[t]) ~/ minutes;
          final gap = t == cursor || runs[t - 1] == 0;
          final fit = gap && runs[t] <= minutes + 10 ? 35 : 0;
          final penalty =
              // A soft preference, worth 15 hours of waiting.
              // Availability, dependency order and step count still come first.
              (preferred != null && HabitSlot.of(t) != preferred ? 180 : 0) +
              match * 10 +
              (t - cursor) ~/ 5 +
              (t % 5 == 0 || gap ? 0 : 6) -
              fit;
          if (cheapest == null || penalty < cheapest) {
            cheapest = penalty;
            bestStart = t;
          }
        }
        assigned[i] = step.at(bestStart);
        cursor = bestStart + minutes;
        cost += cheapest!;
        // Project the load of earlier steps before scoring the next one.
        // Bound the number of full-day simulations for long manual lists.
        if (selected.length <= 12 || i == selected.last) {
          curve = forecast(assigned);
        }
      }
      final scores = <int, int>{};
      for (final i in selected) {
        final s = assigned[i];
        var low = 100;
        for (int t = s.start!; t < s.end!; t++) {
          low = min(low, curve.forTask(t, s.energy));
        }
        scores[i] = low;
        cost += 500 * max(0, s.energy.requiredEnergy - low);
      }
      if (bestCost == null ||
          scores.length > best.scores.length ||
          cost < bestCost) {
        bestCost = cost;
        best = MicroPlan(assigned, scores);
      }
    }
    return best;
  }
}
